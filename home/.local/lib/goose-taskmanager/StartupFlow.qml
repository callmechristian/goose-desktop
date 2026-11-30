pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "StartupModel.js" as SM
import "style"

// What a click on the Startup or Services page shows: StartupLogic (the requests: the switch, Start /
// Stop / Restart, Repair, the answers and the words afterwards) with the row menu, the question before
// something risky and the log sheet on top. The pages own the rows and the cursor.
StartupLogic {
    id: flow

    readonly property bool dialogOpen: confirm.visible || journal.visible
    readonly property bool menuOpen: menu.visible

    onConfirmRequested: words => {
        confirm.title = words.title;
        confirm.text = words.text;
        confirm.acceptText = words.acceptText;
        confirm.tone = words.tone;
        confirm.iconName = words.iconName;
        confirm.open();
    }
    onJournalRequested: journal.open()

    // ---- The row menu

    function openMenu(row, source, x, y) {
        if (!row || row.kind === "header")
            return;
        flow.menuRow = row;
        menu.popup(source, x, y);
    }

    // Menu groups, in order: the note, the switch, the actions, the log and path. A separator means
    // "before group k" and shows only when an earlier group has something visible.
    GooseMenu {
        id: menu
        readonly property var row: flow.menuRow || SM.blankRow()
        readonly property string note: menu.row.locked && menu.row.lockReason !== "" ? menu.row.lockReason
                                       : menu.row.canRepair ? menu.row.skipReason : ""
        readonly property bool hasNote: note !== ""
        readonly property bool hasSwitch: menu.row.canToggle && !menu.row.locked && !flow.systemScope
        readonly property bool hasActions: !flow.systemScope && (menu.row.canStart || menu.row.canStop
                                                                  || menu.row.canRestart || menu.row.canRepair)
        readonly property bool hasInfo: menu.row.hasJournal || menu.row.sourcePath !== ""
        GooseMenuItem {
            visible: menu.hasNote
            note: true
            text: menu.note
            iconName: menu.row.locked ? "lock-keyhole" : "triangle-alert"
        }
        GooseMenuSeparator { visible: menu.hasNote && (menu.hasSwitch || menu.hasActions || menu.hasInfo) }
        GooseMenuItem {
            visible: menu.hasSwitch
            text: menu.row.enabled ? "Don't start at login" : "Start at login"
            iconName: "power"
            enabled: !menu.row.busy
            onTriggered: flow.toggle(menu.row, !menu.row.enabled)
        }
        GooseMenuSeparator { visible: menu.hasActions && menu.hasSwitch }
        GooseMenuItem {
            visible: menu.row.canStart && !flow.systemScope
            text: "Start now"
            iconName: "play"
            onTriggered: flow.unitAction(menu.row, "start")
        }
        GooseMenuItem {
            visible: menu.row.canStop && !flow.systemScope
            text: menu.row.source === "hyprland" ? "Stop now" : "Stop"
            iconName: "circle-stop"
            onTriggered: flow.unitAction(menu.row, "stop")
        }
        GooseMenuItem {
            visible: menu.row.canRestart && !flow.systemScope
            text: "Restart"
            iconName: "refresh-cw"
            onTriggered: flow.unitAction(menu.row, "restart")
        }
        GooseMenuItem {
            visible: menu.row.canRepair && !flow.systemScope
            text: "Repair"
            iconName: "wrench"
            onTriggered: flow.repair(menu.row)
        }
        GooseMenuSeparator { visible: menu.hasInfo && (menu.hasSwitch || menu.hasActions) }
        GooseMenuItem {
            visible: menu.row.hasJournal
            text: "Show log"
            iconName: "file-text"
            onTriggered: flow.showJournal(menu.row)
        }
        GooseMenuItem {
            visible: menu.row.sourcePath !== ""
            text: "Copy file path"
            iconName: "copy"
            onTriggered: flow.copyRequested(menu.row.sourceAbs !== "" ? menu.row.sourceAbs : menu.row.sourcePath, "the file path")
        }
    }

    // ---- Dialogs

    GooseDialog {
        id: confirm
        onAccepted: flow.confirmAccepted()
        onRejected: flow.confirmRejected()
    }

    // The log: a centred modal sheet with the service's name, newest line at the bottom (it opens there).
    GoosePopup {
        id: journal
        modal: true
        placement: "center"
        showClose: true
        title: flow.journalTitle
        subtitle: (flow.journalUnit !== "" ? flow.journalUnit + " \u00b7 " : "")
                  + (flow.journalLoading ? "Reading the last 200 lines" : "Newest at the bottom")
        preferredWidth: GooseMetrics.px(680)
        onOpened: {
            flow.journalStick = true;
            stickTimer.restart();
            Qt.callLater(flow.scrollJournalToEnd);
        }
        footer: [
            GooseButton {
                text: "Copy"
                variant: "secondary"
                iconName: "copy"
                enabled: !flow.journalLoading && flow.journalBody !== ""
                onClicked: flow.copyRequested(flow.journalBody, "the log")
            }
        ]
        ScrollView {
            id: journalScroll
            Layout.fillWidth: true
            Layout.preferredHeight: GooseMetrics.px(320)
            GooseTextArea {
                id: journalArea
                readOnly: true
                mono: true
                wrapMode: TextEdit.WrapAtWordBoundaryOrAnywhere
                minimumLines: 4
                text: flow.journalBody
                Accessible.name: flow.journalTitle + " log"
                onTextChanged: {
                    flow.journalStick = true;
                    stickTimer.restart();
                    Qt.callLater(flow.scrollJournalToEnd);
                }
            }
        }
    }

    // The newest line is the one a person came for: the log opens at its end. The text lays out a moment
    // after it arrives, so the view follows its growing height for a short while.
    property bool journalStick: false
    function scrollJournalToEnd() {
        const view = journalScroll.contentItem as Flickable;
        if (view)
            view.contentY = Math.max(0, view.contentHeight - view.height);
    }
    Timer {
        id: stickTimer
        interval: 400
        onTriggered: flow.journalStick = false
    }
    Connections {
        target: journalScroll.contentItem
        ignoreUnknownSignals: true
        function onContentHeightChanged() {
            if (flow.journalStick)
                flow.scrollJournalToEnd();
        }
    }
}
