pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import "goose-style"
import "WindowGroups.js" as WindowGroups
import "SteamApps.js" as Steam
import "Minimized.js" as Minimized

// Running apps that are not pinned, one button per app. An app with several
// windows opens a chooser above its button (WindowChooser: a menu-style list of its windows).
// When more apps run than `capacity` buttons fit, the last slot is "+N": a
// chooser listing every window of the apps that did not fit.
// `windows` includes the ones minimized from this workspace. A click on a window
// restores it when it is minimized, minimizes it when it has the focus and focuses
// it otherwise (Minimized.dockAction); `activateWindow` carries the focus to decide by.
Item {
    id: taskbar
    property var windows: []
    property var workspace: null
    property bool panelVisible: true
    // Where the island sits in the dock: an open chooser follows the buttons when it moves.
    property real islandX: 0
    // The focused window's address, "" when no window has the focus (shell.qml).
    property string focusedAddress: ""
    // Whole buttons the dock has room for (the overflow button takes one).
    property int capacity: 7
    readonly property bool chooserVisible: popup.visible
    signal activateWindow(var window, string focused)
    property var pinnedPatterns: []
    readonly property var allGroups: WindowGroups.build(windows,
        appId => Steam.appName(DesktopEntries.applications.values, appId, id => DesktopEntries.heuristicLookup(id)))
    readonly property var groups: allGroups.filter(group => !pinnedPatterns.some(pattern => matches(group, pattern)))
    readonly property bool overflowing: groups.length > Math.max(1, capacity)
    readonly property var shownGroups: overflowing ? groups.slice(0, Math.max(0, capacity - 1)) : groups
    readonly property var hiddenGroups: overflowing ? groups.slice(shownGroups.length) : []
    readonly property string overflowKey: "overflow:"
    readonly property var overflowGroup: ({
        key: overflowKey,
        name: "More windows",
        windows: hiddenGroups.reduce((all, group) => all.concat(group.windows), [])
    })
    readonly property int buttonCount: shownGroups.length + (overflowing ? 1 : 0)
    implicitWidth: Math.max(0, buttonCount * (Theme.controlLg + Theme.s1) - Theme.s1)
    implicitHeight: Theme.controlLg
    property string openGroupKey: ""
    readonly property var currentGroup: openGroupKey === overflowKey ? (overflowing ? overflowGroup : null)
        : allGroups.find(group => group.key === openGroupKey) || null
    readonly property var chooserWindows: currentGroup ? currentGroup.windows : []
    // The focus the dock goes by. The open chooser holds the keyboard, which Hyprland can report as
    // no focused window at all, so while it is open the dock keeps the focus the chooser opened with:
    // for the Ember bar, the rows' check and verbs, and what a click does.
    property string chooserFocus: ""
    readonly property string shownFocus: popup.visible ? chooserFocus : focusedAddress
    // A click decides with the focus as it was when the pointer went down on the button
    // (notePress); a click with no press before it (a screen reader's) reads it then.
    property var pressFocus: null

    onWorkspaceChanged: popup.visible = false
    onPanelVisibleChanged: if (!panelVisible) popup.visible = false

    function matches(group, pattern): bool {
        return new RegExp(pattern, "i").test(WindowGroups.identity(group.windows[0]));
    }
    function groupForPattern(pattern): var {
        return allGroups.find(group => matches(group, pattern)) || null;
    }
    function openPinned(pattern, button, focused): bool {
        const group = groupForPattern(pattern);
        if (!group) return false;
        openGroup(group, button, focused);
        return true;
    }

    function notePress(): void {
        pressFocus = shownFocus;
    }
    function forgetPress(): void {
        pressFocus = null;
    }
    function takePressFocus(): string {
        const focused = pressFocus !== null ? pressFocus : shownFocus;
        pressFocus = null;
        return focused;
    }

    function choose(window, focused): void {
        popup.visible = false;
        // Recheck membership in case a window closed/moved while the chooser was open.
        if (window && windows.indexOf(window) !== -1)
            activateWindow(window, focused);
    }
    function openGroup(group, button, focused): void {
        if (group.windows.length === 1) {
            choose(group.windows[0], focused);
            return;
        }
        const close = popup.visible && openGroupKey === group.key;
        popup.visible = false;
        if (close)
            return;
        openGroupKey = group.key;
        chooserFocus = focused;
        popup.anchorButton = button;
        popup.place();
        // The focused window's row is lit first (a minimized window never has the focus).
        popup.currentIndex = Math.max(0, group.windows.findIndex(window => !Minimized.isMinimized(window)
            && Minimized.sameAddress(window.address, focused)));
        popup.visible = true;
    }

    Row {
        id: groupsRow
        height: parent.height
        spacing: Theme.s1
        Repeater {
            model: taskbar.shownGroups
            PanelButton {
                id: groupButton
                required property var modelData
                readonly property var summary: Minimized.summary(modelData.windows, modelData.name, taskbar.shownFocus)
                width: Theme.controlLg
                height: Theme.controlLg
                appId: WindowGroups.identity(modelData.windows[0])
                applicationIcon: true
                running: true
                count: summary.count
                minimizedCount: summary.minimized
                hint: summary.hint
                active: summary.active
                held: popup.visible && taskbar.openGroupKey === modelData.key
                onPressed: taskbar.notePress()
                onCanceled: taskbar.forgetPress()
                onClicked: taskbar.openGroup(modelData, groupButton, taskbar.takePressFocus())
            }
        }
        PanelButton {
            id: overflowButton
            objectName: "runningOverflow"
            visible: taskbar.overflowing
            width: Theme.controlLg
            height: Theme.controlLg
            label: "+" + taskbar.hiddenGroups.length
            monospaced: true
            active: Minimized.summary(taskbar.overflowGroup.windows, "", taskbar.shownFocus).active
            showIndicator: active
            held: popup.visible && taskbar.openGroupKey === taskbar.overflowKey
            hint: taskbar.hiddenGroups.length + (taskbar.hiddenGroups.length === 1 ? " more app" : " more apps")
                + " · " + taskbar.hiddenGroups.map(group => group.name).join(", ") + " · Click to choose a window"
            onPressed: taskbar.notePress()
            onCanceled: taskbar.forgetPress()
            onClicked: taskbar.openGroup(taskbar.overflowGroup, overflowButton, taskbar.takePressFocus())
        }
    }


    // The chooser above the button: an app's windows, or every window of the apps that did not fit.
    WindowChooser {
        id: popup
        anchorItem: taskbar
        followX: taskbar.islandX + taskbar.x
        heading: taskbar.currentGroup ? taskbar.currentGroup.name : "Windows"
        windows: taskbar.chooserWindows
        focusedAddress: taskbar.chooserFocus
        onChosen: window => taskbar.choose(window, taskbar.chooserFocus)
    }
}
