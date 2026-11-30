pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "Model.js" as Model
import "style"

// Details of the task under the cursor: what it is, where it came from, what it uses. Docked beside
// the table (TaskManager, from px(1000) wide) or inside a GoosePopup on the row (narrower). It holds no
// state of its own: TaskManager passes the row (a Model flat row) and the sampler's reply, asks the
// sampler again when the cursor moves or every few seconds, and does what the buttons ask.
//
//   Identity   when it started, its process ID, what started it, the program and its folder
//   Resources  memory (the fair share, PSS), swap, threads, open files, disk and network, priority
//   <device>   one section per GPU it uses, titled by the device: its use and memory, then the engines (render, video, copy)
//   Origin     the systemd unit
// A group shows its processes, windows, memory and the biggest members. The reply never carries the
// process environment, and nothing in this panel asks for it. Text comes from the sampler already
// cleaned, and is drawn as plain text. A figure the sampler did not give is left out, never a dash.
//
// Docked (`compact`, `showHeader`): one line per fact, paths cut in the middle with the whole value in a
// tooltip, the actions at the bottom. In a popup (`showHeader: false`, `showActions: false`): the
// two-column FactsGrid, and the popup's footer carries the actions (TaskManager), so they never scroll away.
// Why End task is not offered (a protected task, someone else's) and what ending a tree row does are
// said in the panel either way, above the actions.
//   DetailsPanel { row: tm.detailsRow; details: tm.detailsData; fmt: tm.fmt }
ColumnLayout {
    id: panel

    property var row: null                  // the task: a Model flat row, or null
    property var details: null              // the sampler's reply for it, or null while it loads
    property var fmt: ({})                  // {bytes, rate, percent, duration, relativeTime}
    property double nowSec: 0               // the clock of the reply (epoch seconds), for "Started ... ago"
    property bool tree: false               // Processes as a tree: the menu's note about ending one process
    property bool tcpOnly: false            // the helper counts TCP only: the network figures say so
    property bool showHeader: true          // docked: the panel's own title and close; a popup has its own
    property bool showActions: true         // docked: End task and Force quit here; a popup has them in its footer
    property bool compact: false            // docked: one line per fact

    signal closeRequested()
    signal endRequested()
    signal forceRequested()
    signal copyRequested(string text)

    readonly property bool hasRow: row !== null && row.kind !== "header"
    readonly property bool failed: details !== null && details !== undefined && details.ok === false
    // The task is over: the row is a "Closed" placeholder, or the sampler says it is gone. The notice
    // shows, and the actions go with the content.
    readonly property bool closed: hasRow && (row.gone === true || (failed && details.error === "gone"))
    readonly property var menu: Model.menuState(row, {tree: tree})
    readonly property bool ready: details !== null && details !== undefined && details.ok !== false
    readonly property var sections: ready ? Model.detailsFacts(details, row, fmt, nowSec, {tcpOnly: tcpOnly}) : []

    spacing: Theme.s3
    Accessible.role: Accessible.Pane
    Accessible.name: "Details"

    // ---- Header
    RowLayout {
        visible: panel.showHeader
        Layout.fillWidth: true
        spacing: Theme.s2

        GooseIcon {
            visible: panel.hasRow
            name: panel.hasRow ? panel.row.iconName : ""
            size: Theme.iconMd
            stroke: Theme.iconStroke
            color: Theme.textMuted
            Layout.alignment: Qt.AlignVCenter
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 0
            Text {
                Layout.fillWidth: true
                text: panel.hasRow ? Model.displayName(panel.row) : "Details"
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontBody
                font.weight: Theme.weightMedium
            }
            Text {
                Layout.fillWidth: true
                visible: text.length > 0
                text: panel.hasRow ? panel.row.sub : ""
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.textSubtle
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
            }
        }
        GooseIconButton {
            iconName: "x"
            hint: "Close details"
            size: "sm"
            onClicked: panel.closeRequested()
        }
    }

    // ---- Nothing to show: no task under the cursor, or it closed
    GooseNotice {
        Layout.fillWidth: true
        visible: !panel.hasRow || panel.closed || panel.failed
        tone: "neutral"
        size: "sm"
        text: !panel.hasRow ? "Select a task to see its details."
              : panel.closed ? "This task has closed."
              : panel.failed ? Model.detailsError(panel.details.error) : ""
    }

    // ---- Popup: the same two notes sit above the facts, where they are seen without scrolling
    GooseNotice {
        Layout.fillWidth: true
        visible: !panel.showActions && panel.hasRow && !panel.closed && panel.menu.reason.length > 0
        style: "inline"
        size: "sm"
        iconName: "shield"
        text: panel.menu.reason
    }
    GooseNotice {
        Layout.fillWidth: true
        visible: !panel.showActions && panel.hasRow && !panel.closed && panel.menu.note.length > 0
        style: "inline"
        size: "sm"
        tone: "info"
        iconName: "info"
        text: panel.menu.note
    }

    // ---- Content
    Flickable {
        id: flick
        // Docked it takes the height and scrolls; in a popup the popup scrolls and this is its content's height.
        Layout.fillWidth: true
        Layout.fillHeight: panel.showHeader
        Layout.preferredHeight: panel.showHeader ? -1 : body.implicitHeight
        visible: panel.hasRow && !panel.closed && !panel.failed
        contentWidth: width
        contentHeight: body.implicitHeight
        clip: true
        interactive: panel.showHeader && contentHeight > height
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: GooseScrollBar {}

        ColumnLayout {
            id: body
            width: flick.width
            spacing: Theme.s1

            // Loading: the shape of a section.
            Column {
                Layout.fillWidth: true
                visible: !panel.ready
                spacing: Theme.s3
                GooseSkeleton { width: parent.width * 0.4; height: Theme.s3 }
                GooseSkeleton { width: parent.width; height: Theme.s3 }
                GooseSkeleton { width: parent.width * 0.7; height: Theme.s3 }
                GooseSkeleton { width: parent.width * 0.5; height: Theme.s3 }
            }

            Repeater {
                model: panel.sections.length
                delegate: ColumnLayout {
                    id: block
                    required property int index
                    readonly property var section: panel.sections[index] || ({title: "", facts: []})
                    Layout.fillWidth: true
                    spacing: 0
                    // One left edge: the title and the facts start together (no label indent).
                    GooseSectionHeader {
                        Layout.fillWidth: true
                        style: "label"
                        indent: 0
                        first: block.index === 0
                        title: block.section.title
                    }
                    // Its own width from the panel: a long value (a path) must not widen the grid.
                    Item {
                        Layout.fillWidth: true
                        implicitWidth: 0
                        implicitHeight: grid.implicitHeight
                        FactsGrid {
                            id: grid
                            width: parent.width
                            compact: panel.compact
                            facts: block.section.facts
                        }
                    }
                }
            }
        }
    }

    // Docked with nothing to scroll (a notice only): the notice stays under the header and the
    // actions at the bottom, instead of the whole stack centring in the card.
    Item {
        Layout.fillWidth: true
        Layout.fillHeight: true
        visible: panel.showHeader && !flick.visible
    }

    // ---- Why the actions are off, and what ending this row does (the row menu's own notes)
    GooseNotice {
        Layout.fillWidth: true
        visible: panel.showActions && panel.hasRow && !panel.closed && panel.menu.reason.length > 0
        style: "inline"
        size: "sm"
        iconName: "shield"
        text: panel.menu.reason
    }
    GooseNotice {
        Layout.fillWidth: true
        visible: panel.showActions && panel.hasRow && !panel.closed && panel.menu.note.length > 0
        style: "inline"
        size: "sm"
        tone: "info"
        iconName: "info"
        text: panel.menu.note
    }

    // ---- Actions: the same rules as the row's menu. Docked only: a popup keeps them in its footer.
    RowLayout {
        Layout.fillWidth: true
        visible: panel.showActions && panel.hasRow && !panel.closed
        spacing: Theme.s2

        GooseButton {
            size: "sm"
            iconName: "circle-x"
            text: "End task"
            enabled: panel.menu.canEnd
            onClicked: panel.endRequested()
        }
        // Not red: the danger tone is in the dialog this opens.
        GooseButton {
            size: "sm"
            variant: "ghost"
            iconName: "circle-stop"
            text: "Force quit"
            enabled: panel.menu.canForce
            onClicked: panel.forceRequested()
        }
        Item { Layout.fillWidth: true }
        GooseButton {
            visible: panel.menu.copyCmd
            size: "sm"
            variant: "ghost"
            iconName: "copy"
            text: "Copy command line"
            display: AbstractButton.IconOnly
            onClicked: panel.copyRequested(panel.row.cmd)
        }
    }
}
