pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// One dense row of a data table (the Task Manager's apps and processes): a name with an icon, an
// optional status, then fixed-width numeric cells. It is the one kit row shorter than 44px
// (Theme.rowDense, 36), allowed only in data tables where the number of rows is the point.
//     GooseTableRow {
//         iconName: "globe"; title: "Firefox"; subtitle: "3 windows"
//         expandable: true; expanded: open; onToggled: open = !open
//         statusWidth: GooseMetrics.px(128)
//         status: GooseBadge { text: "Working"; tone: "accent"; dot: true; size: "sm" }
//         cells: [{text: "12%", width: GooseMetrics.px(72), heat: 0.12},
//                 {text: "1.4 GB", width: GooseMetrics.px(88), heat: 0.02},
//                 {text: "4.1 MB/s", width: GooseMetrics.px(88)}]
//         current: list.currentIndex === index
//     }
// title is fontBody; subtitle follows it inline in textSubtle and elides first (the title keeps its
//   room). iconName shows a bare icon (iconTone "neutral" | accent | success | warning | danger | info).
// indent: levels of nesting, Theme.s6 each. expandable shows a chevron (chevron-right, chevron-down
//   while expanded) that emits toggled() (AbstractButton's own signal; the row is never checkable,
//   so nothing else raises it); a click anywhere else is the row's clicked(). A table
//   where only some rows expand sets reserveDisclosure: true on all of them, so the icons keep
//   one left edge.
// cells: [{text, width, align, heat, muted, strong}], one per column after the name and status. width in px
//   (the header's column widths), align "right" (default) or "left", muted textSubtle instead of
//   textMuted, strong Theme.text in weightMedium (a word whose size is the point, such as a "High"
//   cost: a figure that is a word steps in weight, never in a heat tint). Text is tabular and elides; "" shows nothing, never a dash. Assign a fresh array when
//   cells change. Every row of a table passes the same widths in the same order as its GooseTableHeader.
//   Heat is one rule: a neutral tint behind the figure whose strength is the share of the machine
//   (heat 0..1, the absolute share, never scaled to the busiest row). Steps: under 5% none, 5% the
//   hover tint, 25% the press tint, 50% a stronger tint (and the figure turns Theme.text). An idle
//   machine shows no tint. Never a status colour.
// status: a slot right after the name, statusWidth px wide (0: as wide as its content), for a badge
//   or a spinner and label. Declared children, like GooseRow's trailing. statusText says it in
//   words for screen readers (a badge that shows only an icon, or a dot): it is read after the
//   subtitle.
// trailing: a slot after the last cell, trailingWidth px wide (0: no slot), for a control that belongs to
//   the row, not to a figure: a bare GooseSwitch, a lock icon, a small button. Declared children, vertically
//   centred, the first one at the slot's start. The header gives it a column with the same width (an empty
//   label, sortable: false). A press on a control in it is the control's own; the rest of the row still
//   raises clicked().
// current is the table's keyboard cursor: the nav item's pill and an Ember bar (as GooseRow
//   current). dimmed fades the name and the figures to 60% (a task being ended), still readable; the
//   status slot stays at full strength, because it says what is happening.
// inert is a row that stays in place but is over (the Task Manager's "Closed" placeholder): the name
//   and figures fade as for dimmed, the status slot stays at full strength (it is what the row says now),
//   and the row takes no hover, press, click, context menu, Enter or disclosure press. It is not
//   `enabled: false`, which would fade the status too (about 2.4:1) and hide the row from the
//   accessibility tree as unavailable: an inert row is still read, with its status.
// subtleTitle draws the name in textMuted: a row that is there only for context (the ancestors of a search
//   match in a tree), quieter than the matches without fading the whole row.
// Hover tints the row; there are no separators. A right click (or the Menu key, Shift+F10 when the
//   row has focus) emits contextMenuRequested(x, y) in the row's coordinates: menu.popup(row, x, y).
// A row takes no keyboard focus by default (focusPolicy: Qt.NoFocus): the list drives `current`
//   with the arrow keys, as the launcher does. Set focusPolicy for one that should be a tab stop.
// It does no sibling scanning and has no per-row timers, so a list of hundreds stays cheap.
AbstractButton {
    id: row

    property string iconName
    property string iconTone: "neutral"     // neutral | accent | success | warning | danger | info
    property string title
    property string subtitle                // inline after the title, textSubtle, elides first
    property int indent: 0                  // nesting levels, Theme.s6 each
    property bool expandable: false         // shows the disclosure chevron
    property bool expanded: false
    property bool reserveDisclosure: false  // keep the chevron's room on rows that don't expand
    property bool current: false            // the table's keyboard cursor
    property bool dimmed: false             // a row being ended: the row fades
    property bool inert: false              // a row that stays in place but is over: faded, status at full strength, no input
    property bool subtleTitle: false        // a row that is only context (an ancestor of a search match): its name in textMuted
    property var cells: []                  // [{text, width, align, heat, muted, strong}]
    property alias status: statusSlot.data
    property alias trailing: trailingSlot.data
    property real trailingWidth: 0          // px; 0: no trailing column
    property string statusText              // the status in words (screen readers; read after the subtitle)
    property real statusWidth: 0            // px; 0: as wide as the status content
    property string previewState: ""        // "" | "hover" | "pressed" | "focus" (galleries)
    signal contextMenuRequested(real x, real y)

    readonly property bool faded: dimmed || inert
    readonly property bool showHover: enabled && !inert && (hovered || previewState === "hover")
    readonly property bool showPressed: enabled && !inert && (down || previewState === "pressed")
    readonly property bool showFocus: visualFocus || previewState === "focus"
    readonly property bool hasDisclosure: expandable || reserveDisclosure
    readonly property real disclosureWidth: Theme.iconSm
    readonly property string cellText: {
        const list = cells || []
        const out = []
        for (let i = 0; i < list.length; ++i)
            if (list[i] && list[i].text)
                out.push(list[i].text)
        return out.join(", ")
    }

    implicitHeight: Theme.rowDense
    implicitWidth: content.implicitWidth + leftPadding + rightPadding
    width: parent ? parent.width : implicitWidth
    padding: 0
    // Labels start on the table's content edge (Theme.s3); the cells end Theme.s1 in, with their own inset.
    leftPadding: Theme.s3 + indent * Theme.s6
    rightPadding: Theme.s1
    hoverEnabled: true
    focusPolicy: Qt.NoFocus
    opacity: enabled ? 1 : Theme.disabledOpacity

    Accessible.role: Accessible.Row
    Accessible.name: [title, subtitle, statusText, cellText].filter(part => part && part.length > 0).join(", ")
    Accessible.description: expandable ? (expanded ? "Expanded" : "Collapsed") : ""
    Accessible.selectable: current
    Accessible.selected: current

    Keys.onReturnPressed: if (!row.inert) row.clicked()
    Keys.onEnterPressed: if (!row.inert) row.clicked()
    Keys.onMenuPressed: if (!row.inert) row.contextMenuRequested(row.width / 2, row.height)
    Keys.onPressed: event => {
        if (!row.inert && event.key === Qt.Key_F10 && (event.modifiers & Qt.ShiftModifier)) {
            event.accepted = true
            row.contextMenuRequested(row.width / 2, row.height)
        }
    }

    // An inert row swallows the mouse, so the button underneath never raises clicked().
    MouseArea {
        anchors.fill: parent
        z: 10
        enabled: row.inert
        acceptedButtons: Qt.AllButtons
    }

    TapHandler {
        enabled: !row.inert
        acceptedButtons: Qt.RightButton
        onTapped: point => row.contextMenuRequested(point.position.x, point.position.y)
    }

    background: Item {
        Rectangle {
            id: tint
            x: Theme.s1
            width: parent.width - 2 * x
            height: parent.height
            radius: Theme.radiusSm
            // Tints of one warm white (as GooseNavItem), so colour animations never dip.
            color: row.current ? Theme.alpha(Theme.text, row.showPressed ? 0.15 : 0.12)
                 : row.showPressed ? Theme.pressTint : row.showHover ? Theme.hoverTint : Theme.clear
            Behavior on color {
                enabled: Theme.motion
                ColorAnimation { duration: Theme.durFast }
            }

            // The cursor's mark on the pill's leading edge (as GooseRow and GooseNavItem).
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: GooseMetrics.px(3)
                height: Theme.s4
                radius: width / 2
                color: Theme.accent
                opacity: row.current ? 1 : 0
                Behavior on opacity {
                    enabled: Theme.motion
                    NumberAnimation { duration: Theme.durFast }
                }
            }
        }
    }

    // The ring follows the row's pill (inset by Theme.s1 at each end), inside it.
    Item {
        id: pill
        x: Theme.s1
        width: row.width - 2 * Theme.s1
        height: row.height
    }
    GooseFocusRing {
        target: pill
        radius: Theme.radiusSm
        offset: -Theme.focusWidth
        shown: row.showFocus
    }

    contentItem: RowLayout {
        id: content
        spacing: 0

        // Disclosure: a 28x28 target around a 16px chevron, centred on it (it reaches into the row's
        // left padding), with a hover and press tint.
        Item {
            visible: row.hasDisclosure
            Layout.preferredWidth: row.disclosureWidth + Theme.s2
            Layout.preferredHeight: row.height
            Layout.alignment: Qt.AlignVCenter

            GooseIcon {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                visible: row.expandable
                name: row.expanded ? "chevron-down" : "chevron-right"
                size: row.disclosureWidth
                stroke: Theme.iconStroke
                color: Theme.textSubtle
            }
            Rectangle {
                x: disclosureArea.x
                y: disclosureArea.y
                width: disclosureArea.width
                height: disclosureArea.height
                radius: Theme.radiusSm
                color: disclosureArea.pressed ? Theme.pressTint : disclosureArea.containsMouse ? Theme.hoverTint : Theme.clear
                z: -1
            }
            MouseArea {
                id: disclosureArea
                x: Math.round((row.disclosureWidth - width) / 2)
                anchors.verticalCenter: parent.verticalCenter
                width: Theme.controlSm
                height: Theme.controlSm
                enabled: row.expandable && !row.inert
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton
                onClicked: row.toggled()
            }
        }

        // Icon, title and subtitle share one box; the subtitle takes what the title leaves.
        Item {
            id: nameBox
            Layout.fillWidth: true
            Layout.preferredHeight: row.height
            Layout.minimumWidth: 0
            opacity: row.faded ? 1 - Theme.disabledOpacity : 1
            Behavior on opacity {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durBase }
            }

            GooseIcon {
                id: icon
                visible: row.iconName.length > 0
                anchors.verticalCenter: parent.verticalCenter
                name: row.iconName
                size: Theme.iconMd
                stroke: Theme.iconStroke
                color: row.iconTone === "neutral" ? Theme.textMuted
                       : row.iconTone === "accent" ? Theme.accentText : Theme.tone(row.iconTone)
            }
            Text {
                id: titleText
                x: icon.visible ? icon.width + Theme.s3 : 0
                width: Math.min(Math.ceil(implicitWidth), Math.max(0, nameBox.width - x))
                anchors.verticalCenter: parent.verticalCenter
                text: row.title
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                color: row.subtleTitle ? Theme.textMuted : Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontBody
            }
            Text {
                id: subtitleText
                x: titleText.x + titleText.width + Theme.s2
                width: Math.max(0, nameBox.width - x)
                // A sliver of room would show only an ellipsis or "PID ...": it shows when it fits
                // whole, or in a 96px strip at least.
                visible: text.length > 0 && width >= Math.min(implicitWidth, GooseMetrics.px(96))
                anchors.verticalCenter: parent.verticalCenter
                text: row.subtitle
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                color: Theme.textSubtle
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
            }
        }

        // The status slot. It stays present (never hidden), so a status that shows later finds its place.
        Item {
            id: statusBox
            Layout.preferredWidth: row.statusWidth > 0 ? row.statusWidth : statusSlot.implicitWidth
            Layout.minimumWidth: row.statusWidth > 0 ? row.statusWidth : 0
            Layout.preferredHeight: row.height
            // A fixed column starts at the header's cell edge; a content-wide slot keeps a gap after the name.
            Layout.leftMargin: row.statusWidth <= 0 && statusSlot.implicitWidth > 0 ? Theme.s2 : 0
            RowLayout {
                id: statusSlot
                x: row.statusWidth > 0 ? Theme.s2 : 0
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(implicitWidth, Math.max(0, parent.width - x))
                spacing: Theme.s2
            }
        }

        // One fixed-width column per cell. The count changes rarely, so a tick that only changes
        // text and heat updates these delegates in place.
        Repeater {
            model: row.cells ? row.cells.length : 0
            delegate: Item {
                id: cell
                required property int index
                readonly property var spec: (row.cells && row.cells[index]) || ({})
                readonly property bool alignLeft: spec.align === "left"
                readonly property real heat: Math.max(0, Math.min(1, Number(spec.heat) || 0))
                Layout.preferredWidth: spec.width > 0 ? spec.width : 0
                Layout.minimumWidth: spec.width > 0 ? spec.width : 0
                Layout.preferredHeight: row.height
                opacity: row.faded ? 1 - Theme.disabledOpacity : 1
                Behavior on opacity {
                    enabled: Theme.motion
                    NumberAnimation { duration: Theme.durBase }
                }

                // Heat: a neutral tint behind the figure in steps of its share (5 / 25 / 50%), never a
                // status colour. An idle machine shows none.
                Rectangle {
                    anchors.fill: parent
                    anchors.topMargin: Theme.s1
                    anchors.bottomMargin: Theme.s1
                    anchors.leftMargin: Theme.s1
                    radius: Theme.radiusXs
                    visible: cell.heat >= 0.05
                    color: cell.heat >= 0.5 ? Theme.alpha(Theme.text, 0.14)
                         : cell.heat >= 0.25 ? Theme.pressTint : Theme.hoverTint
                }
                Text {
                    anchors.fill: parent
                    leftPadding: Theme.s2
                    rightPadding: Theme.s2
                    text: cell.spec.text || ""
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    horizontalAlignment: cell.alignLeft ? Text.AlignLeft : Text.AlignRight
                    verticalAlignment: Text.AlignVCenter
                    color: cell.spec.muted ? Theme.textSubtle : (cell.spec.strong || cell.heat >= 0.25) ? Theme.text : Theme.textMuted
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                    font.weight: cell.spec.strong ? Theme.weightMedium : Theme.weightRegular
                    font.features: { "tnum": 1 }
                }
            }
        }

        // The trailing slot: a control that belongs to the row (a switch, a lock), after the last cell.
        Item {
            visible: row.trailingWidth > 0
            Layout.preferredWidth: row.trailingWidth
            Layout.minimumWidth: row.trailingWidth
            Layout.preferredHeight: row.height
            RowLayout {
                id: trailingSlot
                anchors.verticalCenter: parent.verticalCenter
                x: Theme.s2
                width: Math.max(0, parent.width - x - Theme.s1)
                spacing: Theme.s2
            }
        }
    }
}
