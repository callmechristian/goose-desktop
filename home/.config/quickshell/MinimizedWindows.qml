pragma ComponentBehavior: Bound
import QtQuick
import "goose-style"
import "WindowGroups.js" as WindowGroups
import "Minimized.js" as Minimized

// The dock's slot for the windows minimized from this workspace, at the end of the center island after
// the running apps. One button per window, the most recently minimized first: its app icon faded, the
// minimize glyph in the corner and a hollow ring under it, so it never reads as a running app. A click
// restores the window. When more are minimized than `capacity` buttons fit, the last button is "+N" and
// opens a chooser (WindowChooser) of the windows that did not fit; "+N" carries the minimize glyph too, so
// the slot never has a button that could be taken for a running app's. The slot is empty, and the island
// leaves it out with its divider, while nothing is minimized. The buttons are kept while the windows
// behind them stay the same (Minimized.keepSplit), through the title changes that refresh the list.
// `windows` is the dock's (it includes the minimized ones, Minimized.dockWindows); `activateWindow`
// carries the focus as the dock's other buttons do, and shell.qml's focusWindow() restores the window.
Item {
    id: slot
    property var windows: []
    property var workspace: null
    property bool panelVisible: true
    // Where the island sits in the dock: an open chooser follows the slot when it moves.
    property real islandX: 0
    // The focused window's address, "" when no window has the focus (shell.qml).
    property string focusedAddress: ""
    // Whole buttons the dock has room for (the overflow button takes one).
    property int capacity: Minimized.SLOT_MAX
    // How many windows are minimized, whatever the room: the island budgets its width from this.
    readonly property var all: Minimized.minimizedHere(windows, workspace)
    readonly property int total: all.length
    // What the buttons show; replaced only when that changes.
    property var split: Minimized.splitSlot([], capacity)
    readonly property var nextSplit: Minimized.splitSlot(all, capacity)
    onNextSplitChanged: split = Minimized.keepSplit(split, nextSplit)
    Component.onCompleted: split = nextSplit
    readonly property bool shown: total > 0
    readonly property bool chooserVisible: popup.visible
    // Faded, not disabled: the window is one click away.
    readonly property real fadedOpacity: 0.55
    signal activateWindow(var window, string focused)
    implicitWidth: Math.max(0, split.buttons * (Theme.controlLg + Theme.s1) - Theme.s1)
    implicitHeight: Theme.controlLg
    visible: shown

    onWorkspaceChanged: popup.visible = false
    onPanelVisibleChanged: if (!panelVisible) popup.visible = false

    function restore(window): void {
        popup.visible = false;
        // Recheck membership in case the window closed or came back while the chooser was open.
        if (window && windows.indexOf(window) !== -1)
            activateWindow(window, focusedAddress);
    }
    function toggleOverflow(): void {
        const close = popup.visible;
        popup.visible = false;
        if (close)
            return;
        popup.anchorButton = overflowButton;
        popup.place();
        popup.currentIndex = 0;
        popup.visible = true;
    }

    Row {
        height: parent.height
        spacing: Theme.s1
        Repeater {
            model: slot.split.shown
            PanelButton {
                id: windowButton
                required property var modelData
                width: Theme.controlLg
                height: Theme.controlLg
                appId: WindowGroups.identity(modelData)
                applicationIcon: true
                running: true
                count: 1
                minimizedCount: 1
                badgeIcon: "minimize-2"
                contentOpacity: windowButton.hoverActive || windowButton.pressActive ? 1 : slot.fadedOpacity
                hint: Minimized.minimizedHint(modelData)
                onClicked: slot.restore(modelData)
            }
        }
        PanelButton {
            id: overflowButton
            objectName: "minimizedOverflow"
            visible: slot.split.overflowing
            width: Theme.controlLg
            height: Theme.controlLg
            label: "+" + slot.split.hidden.length
            monospaced: true
            showIndicator: false
            badgeIcon: "minimize-2"
            held: popup.visible
            hint: Minimized.overflowHint(slot.split.hidden, slot.split.shown.length === 0)
            onClicked: slot.toggleOverflow()
        }
    }

    // The windows behind "+N": all of them minimized, so Enter restores.
    WindowChooser {
        id: popup
        anchorItem: slot
        followX: slot.islandX + slot.x
        heading: "Minimized windows"
        subtitle: slot.split.hidden.length + " windows"
        windows: slot.split.hidden
        focusedAddress: slot.focusedAddress
        onChosen: window => slot.restore(window)
    }
}
