pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import "goose-style"
import "Notes.js" as Notes

// The Notes button in the dock's status island, right after the desktop tools: a notebook that opens the
// notes browser (NotesPanel) above the island, lined up with the island's right edge like the other status
// popovers. Note windows are not running apps: they have no button in the dock's center island and no tile in
// Alt+Tab, so this is where they are. A quiet mark under the icon says how many are open (a dot each, a hollow
// ring for a minimized one, as an app's button marks its windows). Its tooltip: "Notes" and what is
// open. The card reads the notes only while it is open (NotesModel.openView).
Item {
    id: slot
    property var model: null                    // NotesModel
    property bool panelVisible: true
    // The island the popover lines up with (its right edge); the button otherwise.
    property Item popupAnchor: null
    // The workspace this dock is on: a note with a window here is "on screen".
    property var workspace: null
    readonly property var counts: model !== null ? model.counts : Notes.counts([])
    readonly property bool popupVisible: popup.visible
    // The model counts a browser only while its card is open.
    property bool viewing: false
    signal windowRequested(var window)          // show this note's window (restore, focus, change workspace)
    signal launchRequested(var command)         // run this command (open a note, new note, all notes)
    implicitWidth: button.implicitWidth
    implicitHeight: button.implicitHeight
    onPanelVisibleChanged: if (!panelVisible) closePopover(false)
    Component.onDestruction: release()

    function openPopover(): void {
        if (popup.visible) frame.enter();
        else popup.visible = true;
    }
    // Animated closes fade out; hiding with the dock is immediate.
    function closePopover(animated): void {
        if (!popup.visible) return;
        if (animated) frame.leave();
        else popup.visible = false;
    }
    function togglePopover(): void {
        if (popup.visible && !frame.leaving) closePopover(true);
        else openPopover();
    }
    function release(): void {
        if (!viewing) return;
        viewing = false;
        if (model !== null) model.closeView();
    }

    PanelButton {
        id: button
        objectName: "notesButton"
        anchors.fill: parent
        iconName: "notebook-pen"
        held: popup.visible && !frame.leaving
        // The marks under the icon: open note windows as dots, minimized ones as rings.
        running: slot.counts.open > 0
        count: slot.counts.open
        minimizedCount: slot.counts.minimized
        hint: Notes.buttonHint(slot.counts)
        onClicked: if (slot.panelVisible) slot.togglePopover()
    }

    PopupWindow {
        id: popup
        objectName: "notesPopup"
        visible: false
        grabFocus: true
        anchor.item: slot.popupAnchor || button
        // The anchor rect stays inside the panel window: its right edge is the
        // island's right edge plus the shadow room (the screen edge at most).
        anchor.rect.x: slot.popupAnchor ? slot.popupAnchor.width + frame.sideRoom - 1 : 0
        anchor.rect.y: frame.bottomRoom - (slot.popupAnchor ? Theme.s2 : Theme.s3)
        anchor.rect.width: 1
        anchor.rect.height: 1
        // Quickshell's qmltypes leave PopupAnchor's flags untyped, so qmllint cannot check these three.
        // qmllint disable missing-type
        anchor.edges: slot.popupAnchor ? Edges.Top | Edges.Right : Edges.Top | Edges.Left
        anchor.gravity: slot.popupAnchor ? Edges.Top | Edges.Left : Edges.Top | Edges.Right
        anchor.adjustment: PopupAdjustment.SlideX | PopupAdjustment.FlipY
        // qmllint enable missing-type
        implicitWidth: frame.implicitWidth
        implicitHeight: frame.implicitHeight
        color: "transparent"
        // Input only where the card rests, never following the entrance transform.
        mask: Region { item: frame.restItem }
        onVisibleChanged: {
            if (visible) {
                if (!slot.viewing && slot.model !== null) {
                    slot.viewing = true;
                    slot.model.openView();
                }
                frame.enter();
                Qt.callLater(() => panel.reset());
            } else {
                slot.release();
            }
        }
        // Enter: a fade, a 6px rise and 0.98 -> 1 over durBase; leave: a fade over durFast.
        GoosePopoverFrame {
            id: frame
            anchors.fill: parent
            onLeaveFinished: popup.visible = false
            NotesPanel {
                id: panel
                x: frame.sideRoom
                y: frame.topRoom
                feed: slot.model
                workspace: slot.workspace
                shown: popup.visible
                screenWidth: popup.screen ? popup.screen.width : GooseMetrics.px(1280)
                onCloseRequested: animated => slot.closePopover(animated)
                // The card gets out of the way first, then the window is asked for (as the dock's chooser does).
                onWindowRequested: window => {
                    slot.closePopover(false);
                    slot.windowRequested(window);
                }
                onLaunchRequested: command => {
                    slot.closePopover(false);
                    slot.launchRequested(command);
                }
            }
        }
    }
}
