//@ pragma IconTheme GoOSe-Lucide
pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import Quickshell.Io
import "PanelVisibility.js" as PanelVisibility
import "Minimized.js" as Minimized
import "Notes.js" as Notes

ShellRoot {
    id: root
    // uwsm-app is the client of uwsm's app daemon (started at login): the same scope and slice as
    // `uwsm app --`, without a Python start for every launch (about 28 ms against 78 ms).
    function launch(command: list<string>): void {
        Quickshell.execDetached(["/usr/bin/uwsm-app", "--"].concat(command));
    }
    // The windows on a workspace, read from each window's own workspace. Quickshell removes a window from
    // a workspace's list only when it is moved or closed, so after desktop-workspaces swap renumbers
    // workspaces in place the lists would still hold the other workspace's windows.
    function appsOn(workspace): var {
        return workspace ? Hyprland.toplevels.values.filter(window => window.workspace === workspace) : [];
    }
    // A click on a window in the dock (Minimized.dockAction): a minimized window comes back, the
    // focused one is minimized and any other gets the focus. `focused` is the focused window's address
    // as it was when the click began. A minimized window is never focused here: Hyprland would show
    // the hidden workspace it is on.
    function focusWindow(window, focused): void {
        const action = Minimized.dockAction(window, focused === undefined ? root.focusedAddress : focused);
        if (action !== "focus") {
            root.minimizeCall(action, window);
        } else if (window.wayland) {
            window.wayland.activate();
        } else if (/^(0x)?[a-fA-F0-9]+$/.test(window.address)) {
            let address = window.address.startsWith("0x") ? window.address : "0x" + window.address;
            if (Hyprland.usingLua)
                Hyprland.dispatch('hl.dsp.focus({window="address:' + address + '"})');
            else
                Hyprland.dispatch("focuswindow address:" + address);
        }
    }
    // Minimizes or restores `window` through window-minimize.lua, which only the Lua config has.
    function minimizeCall(op: string, window): void {
        const call = Minimized.luaCall(op, window ? window.address : "");
        if (Hyprland.usingLua && call !== "")
            Hyprland.dispatch(call);
    }
    // Pointer telemetry comes from the compositor; no proximity input surface.
    property real pointerX: -100000
    property real pointerY: -100000
    property var switcherAddresses: []
    property string switcherSelected: ""
    property string switcherMonitor: ""
    // The window whose mouse Super+Escape released (mouse-escape.lua), "" while none is: a fullscreen
    // game then reveals the dock from the edge as a fullscreen app does, until it takes the mouse back.
    property string releasedWindow: ""
    // Super+N (desktop-controls.lua): the dock's Notes menu on the focused screen, over anything.
    signal notesRequested(string screenName)
    GlobalShortcut {
        appid: "goose-dock"
        name: "notes"
        description: "Notes menu in the dock"
        onPressed: {
            const monitor = Hyprland.focusedMonitor;
            if (monitor) root.notesRequested(monitor.name);
        }
    }
    // The focused window's address (bare hex, as Quickshell writes it), "" while no window has the
    // focus. Quickshell ignores Hyprland's empty activewindowv2, so Hyprland.activeToplevel (and each
    // window's `activated`) keeps the last window after the focus went nowhere, as it does when the
    // last window on a workspace is minimized.
    property string focusedAddress: ""
    Component.onCompleted: focusedAddress = Hyprland.activeToplevel ? Minimized.bare(Hyprland.activeToplevel.address) : ""
    property bool smartHideDock: true
    FileView {
        path: "/home/xhr1s/.config/xhr1s-desktop/dock.json"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            try { root.smartHideDock = JSON.parse(text()).mode !== "always"; }
            catch (error) { root.smartHideDock = true; }
        }
        onLoadFailed: root.smartHideDock = true
    }
    SystemClock { id: clock; precision: SystemClock.Minutes }
    CalendarAgendaModel { id: calendarModel }
    NotificationModel {
        id: notifications
        presentation: utilityModel.presentationActive
        gaming: Quickshell.screens.some(screen => {
            const monitor = Hyprland.monitorFor(screen);
            const workspace = monitor ? monitor.activeWorkspace : null;
            return PanelVisibility.mode(root.appsOn(workspace), Hyprland.activeToplevel,
                {x: screen.x, y: screen.y, width: screen.width, height: screen.height}, 84, root.smartHideDock) === "game-fullscreen";
        })
    }
    SystemFeedback { id: feedback }
    IpcHandler {
        target: "feedback"
        function indicate(kind: string, value: int, muted: bool): void {
            const monitor = Hyprland.focusedMonitor;
            feedback.screen = Quickshell.screens.find(screen => monitor && screen.name === monitor.name) || Quickshell.screens[0];
            feedback.indicate(kind, value, muted);
        }
    }
    // `quickshell ipc --path ~/.config/quickshell call shell reload` reloads the shell from disk.
    // goose-deploy calls it after content-only changes to this directory's QML. A reload never
    // sees a new QML file, a JS file or goose-style's own files (reached through its folder), so
    // for those goose-deploy restarts the shell instead and waits for this `shell` target.
    // Deferred, so the call returns before the shell answering it is replaced.
    Timer { id: reloadLater; interval: 0; onTriggered: Quickshell.reload(false) }
    IpcHandler {
        target: "shell"
        function reload(): void { reloadLater.restart(); }
    }
    PowerState { id: powerModel }
    AgentStatusModel { id: agentStatusModel }
    BackgroundAppsModel { id: backgroundAppsModel; onLaunch: command => root.launch(command) }
    DesktopUtilitiesModel { id: utilityModel; onLaunch: command => root.launch(command) }
    // The notes behind the Notes button: it reads the notes when a browser opens, and the note windows from here.
    NotesModel { id: notesModel; windows: Hyprland.toplevels.values }
    // Messenger's open conversations behind the dock's bubbles: one parked request to Messenger's core, shared by
    // every screen's dock. A click on a bead shows the conversation in Messenger (the core starts the app when it
    // is closed) and brings Messenger's window forward from here: the click has no activation token for the
    // app's own set_focus. The window is focused, never minimized (focusWindow(window, "") as the Notes button).
    GaggleBeadsModel {
        id: gaggleBeads
        windows: Hyprland.toplevels.values
        onFocusWindowRequested: window => root.focusWindow(window, "")
        onRefreshWindowsRequested: Hyprland.refreshToplevels()
    }

    // Native IPC snapshots are refreshed only after window/workspace events.
    // Coalesce event bursts; no steady-state timer or hyprctl subprocess.
    Timer {
        id: windowRefresh
        interval: 80
        onTriggered: Hyprland.refreshToplevels()
    }
    Timer {
        id: windowSettle
        interval: 750
        onTriggered: Hyprland.refreshToplevels()
    }
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (event.name === "custom" && event.data.startsWith("goose-panel-pointer:")) {
                const xy = event.data.slice(20).split(",");
                root.pointerX = Number(xy[0]); root.pointerY = Number(xy[1]);
            }
            if (event.name === "custom" && event.data.startsWith("goose-switcher:")) {
                const fields = event.data.slice(15).split(";");
                root.switcherMonitor = fields[0] || "";
                root.switcherSelected = fields[1] || "";
                root.switcherAddresses = fields[2] ? fields[2].split(",") : [];
            }
            if (event.name === "custom" && event.data.startsWith("goose-mouse-release-started:"))
                root.releasedWindow = event.data.slice(28);
            if (event.name === "custom" && (event.data === "goose-mouse-release-resumed" || event.data === "goose-mouse-release-cancelled"))
                root.releasedWindow = "";
            if (event.name === "activewindowv2")
                root.focusedAddress = Minimized.bare(event.data);
            // desktop-workspaces swap renumbers workspaces in place, an event Quickshell has no handler for:
            // it keeps the old ids, screens and active workspaces until they are read again.
            if (event.name === "changeworkspaceid") {
                Hyprland.refreshMonitors();
                Hyprland.refreshWorkspaces();
            }
            if (/^(openwindow|closewindow|activewindowv2|fullscreen|changefloatingmode|movewindowv2|workspacev2|focusedmonv2|activespecialv2|monitoraddedv2|monitorremoved|configreloaded|windowtitlev2|changeworkspaceid|destroyworkspacev2)$/.test(event.name)) {
                windowRefresh.restart();
                windowSettle.restart();
            }
        }
    }

    Variants {
        model: Quickshell.screens
        Scope {
            id: screenScope
            required property var modelData
            readonly property var edgeRegions: PanelVisibility.edgeRegions(modelData.width,
                {x: dock.workspaceSurface.x, width: dock.workspaceSurface.width},
                {x: dock.mainSurface.x, width: dock.mainSurface.width},
                {x: dock.statusSurface.x, width: dock.statusSurface.width},
                {x: dock.beadsSurface.x, width: dock.beadsSurface.width})
            // Only the painted indicator's horizontal span can reveal an island.
            // The wider regions above merely decide which proximity cue to show.
            readonly property var revealRegions: [leftHint, centerHint, rightHint, beadsHint].map((hint, index) => {
                const segment = screenScope.edgeRegions[index];
                const indicatorX = Math.round(hint.x + (hint.width - hint.indicatorWidth) / 2);
                const x = Math.max(segment.x, indicatorX);
                const end = Math.min(segment.x + segment.width, indicatorX + hint.indicatorWidth);
                return {name: segment.name, x: x, width: Math.max(0, end - x)};
            })
            readonly property string proximitySegment: PanelVisibility.proximitySegment(
                root.pointerX - modelData.x, root.pointerY - modelData.y,
                modelData.width, modelData.height, edgeRegions)
            WindowSwitcher {
                screen: screenScope.modelData
                addresses: root.switcherAddresses
                selectedAddress: root.switcherSelected
                visible: addresses.length > 0 && screen && screen.name === root.switcherMonitor
            }
            PanelWindow {
                // Reservation survives smart hiding; revealing never resizes apps.
                screen: screenScope.modelData
                anchors { bottom: true; left: true; right: true }
                implicitHeight: 1
                color: "transparent"
                mask: Region {}
                visible: panel.displayMode === "normal" || panel.displayMode === "app-maximized"
                exclusiveZone: PanelVisibility.reservation(panel.displayMode,
                    root.appsOn(panel.workspace), Hyprland.activeToplevel,
                    dock.islandHeight, dock.edgeClearance)
                WlrLayershell.namespace: "xhr1s-panel-reservation"
                WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            }
            PanelReveal {
                id: leftReveal
                mode: panel.displayMode
                contextKey: String(panel.workspace ? panel.workspace.id : "")
                edgeHovered: leftEdgeHover.hovered
                panelHovered: dock.workspaceHovered || leftBridgeHover.hovered
                popupOpen: dock.workspacePopupOpen
            }
            PanelReveal {
                id: centerReveal
                mode: panel.displayMode
                contextKey: leftReveal.contextKey
                edgeHovered: centerEdgeHover.hovered
                panelHovered: dock.mainHovered || centerBridgeHover.hovered
                popupOpen: dock.mainPopupOpen
            }
            // The Messenger beads join the dock's modes as a fourth segment: in a fullscreen or maximized app (or a
            // game whose mouse Super+Escape released) the edge reveals them with the islands; in game-fullscreen
            // nothing shows and nothing takes input, as for the islands. Their reveal's popup is the "+N" list (it grabs, like an
            // island's); the hover card takes no input and no grab.
            PanelReveal {
                id: beadsReveal
                mode: panel.displayMode
                contextKey: leftReveal.contextKey
                edgeHovered: beadsEdgeHover.hovered
                panelHovered: dock.beadsHovered || beadsBridgeHover.hovered
                popupOpen: dock.beadsPopupOpen
            }
            // Super+N on this screen: summon the status island, then open the menu once the panel is
            // really on screen (a popover needs its parent surface) and the island has risen into place
            // (the popover lines up with it). Elsewhere it closes.
            property bool notesWanted: false
            function openWantedNotes(): void {
                if (!notesWanted || !panel.backingWindowVisible || !dock.statusVisible
                    || dock.statusSurface.y !== dock.islandTop) return;
                notesWanted = false;
                if (!dock.notesOpen) dock.toggleNotes();
            }
            Connections {
                target: root
                function onNotesRequested(screenName) {
                    if (screenName !== screenScope.modelData.name) {
                        dock.closeNotes();
                    } else if (dock.notesOpen) {
                        dock.toggleNotes();
                    } else {
                        rightReveal.summoned = true;
                        screenScope.notesWanted = true;
                        Qt.callLater(screenScope.openWantedNotes);
                    }
                }
            }
            Connections {
                target: panel
                function onBackingWindowVisibleChanged() { Qt.callLater(screenScope.openWantedNotes); }
            }
            Connections {
                target: dock.statusSurface
                enabled: screenScope.notesWanted
                function onYChanged() { Qt.callLater(screenScope.openWantedNotes); }
            }
            PanelReveal {
                id: rightReveal
                mode: panel.displayMode
                contextKey: leftReveal.contextKey
                edgeHovered: rightEdgeHover.hovered
                panelHovered: dock.statusHovered || rightBridgeHover.hovered
                popupOpen: dock.statusPopupOpen
            }

            PanelWindow {
                id: panel
                property var monitor: Hyprland.monitorFor(screen)
                property var workspace: monitor ? monitor.activeWorkspace : null
                readonly property var screenGeometry: ({
                    x: screen ? screen.x : 0, y: screen ? screen.y : 0,
                    width: screen ? screen.width : 0, height: screen ? screen.height : 0
                })
                // Maximized smart-hide mode overlays the app and reserves no area,
                // so native maximize can follow the full display geometry.
                // Apply policy after metadata bindings settle; reservations may
                // synchronously update maximized-window geometry.
                property string displayMode: "normal"
                onRequestedDisplayModeChanged: modeSettle.restart()
                Component.onCompleted: modeSettle.restart()
                Timer {
                    id: modeSettle
                    interval: 0
                    onTriggered: if (panel.displayMode !== panel.requestedDisplayMode)
                        panel.displayMode = panel.requestedDisplayMode
                }
                readonly property string requestedDisplayMode: PanelVisibility.mode(
                    root.appsOn(workspace), Hyprland.activeToplevel,
                    screenGeometry, 84, root.smartHideDock, root.releasedWindow)
                screen: screenScope.modelData
                anchors { bottom: true; left: true; right: true }
                implicitWidth: screenScope.modelData.width
                implicitHeight: dock.implicitHeight
                color: "transparent"
                exclusionMode: ExclusionMode.Ignore
                exclusiveZone: 0
                WlrLayershell.namespace: "xhr1s-panel"
                // Over a fullscreen game the panel shows only when a shortcut summons an island.
                WlrLayershell.layer: panel.displayMode === "normal" ? WlrLayer.Top : WlrLayer.Overlay
                WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
                visible: leftReveal.panelVisible || centerReveal.panelVisible || rightReveal.panelVisible
                    || (beadsReveal.panelVisible && dock.beadsPlaces > 0)
                // Hidden islands have zero input area. Visible islands get a
                // narrow bridge to the bottom edge, so crossing the gap is reliable.
                mask: Region {
                    x: dock.workspaceSurface.x; y: dock.workspaceSurface.y
                    width: leftReveal.panelVisible ? dock.workspaceSurface.width : 0
                    height: leftReveal.overlay ? dock.height - y : dock.workspaceSurface.height
                    radius: leftReveal.overlay ? 0 : dock.islandRadius
                    Region {
                        x: dock.mainSurface.x; y: dock.mainSurface.y
                        width: centerReveal.panelVisible ? dock.mainSurface.width : 0
                        height: centerReveal.overlay ? dock.height - y : dock.mainSurface.height
                        radius: centerReveal.overlay ? 0 : dock.islandRadius
                    }
                    Region {
                        x: dock.statusSurface.x; y: dock.statusSurface.y
                        width: rightReveal.panelVisible ? dock.statusSurface.width : 0
                        height: rightReveal.overlay ? dock.height - y : dock.statusSurface.height
                        radius: rightReveal.overlay ? 0 : dock.islandRadius
                    }
                    // The Messenger beads take input where a bead is drawn (and its ring), nowhere else: the
                    // wallpaper between them is free desktop. Behind the edge reveal they also get a bridge to the
                    // bottom edge, as an island has.
                    GaggleBeadRegion { place: 0; strip: dock.beadsSurface; active: beadsReveal.panelVisible }
                    GaggleBeadRegion { place: 1; strip: dock.beadsSurface; active: beadsReveal.panelVisible }
                    GaggleBeadRegion { place: 2; strip: dock.beadsSurface; active: beadsReveal.panelVisible }
                    GaggleBeadRegion { place: 3; strip: dock.beadsSurface; active: beadsReveal.panelVisible }
                    GaggleBeadRegion { place: 4; strip: dock.beadsSurface; active: beadsReveal.panelVisible }
                    GaggleBeadRegion { place: 5; strip: dock.beadsSurface; active: beadsReveal.panelVisible }
                    Region {
                        x: dock.beadsSurface.x - dock.beadsSurface.hitMargin; y: dock.beadsSurface.y - dock.beadsSurface.hitMargin
                        width: beadsReveal.overlay && beadsReveal.panelVisible && dock.beadsPlaces > 0 ? dock.beadsSurface.width + 2 * dock.beadsSurface.hitMargin : 0
                        height: dock.height - y
                    }
                }
                Item {
                    x: dock.workspaceSurface.x; y: dock.workspaceSurface.y + dock.workspaceSurface.height
                    width: dock.workspaceSurface.width; height: Math.max(0, dock.height - y)
                    visible: leftReveal.overlay && leftReveal.panelVisible
                    HoverHandler { id: leftBridgeHover }
                }
                Item {
                    x: dock.mainSurface.x; y: dock.mainSurface.y + dock.mainSurface.height
                    width: dock.mainSurface.width; height: Math.max(0, dock.height - y)
                    visible: centerReveal.overlay && centerReveal.panelVisible
                    HoverHandler { id: centerBridgeHover }
                }
                Item {
                    x: dock.statusSurface.x; y: dock.statusSurface.y + dock.statusSurface.height
                    width: dock.statusSurface.width; height: Math.max(0, dock.height - y)
                    visible: rightReveal.overlay && rightReveal.panelVisible
                    HoverHandler { id: rightBridgeHover }
                }
                Item {
                    x: dock.beadsSurface.x - dock.beadsSurface.hitMargin; y: dock.beadsSurface.y + dock.beadsSurface.height
                    width: dock.beadsSurface.width + 2 * dock.beadsSurface.hitMargin; height: Math.max(0, dock.height - y)
                    visible: beadsReveal.overlay && beadsReveal.panelVisible && dock.beadsPlaces > 0
                    HoverHandler { id: beadsBridgeHover }
                }
                DesktopDock {
                    id: dock
                    // An unmapped PanelWindow can have a zero-sized content item.
                    // Edge triggers must retain the same layout while it is hidden.
                    width: screenScope.modelData.width
                    height: implicitHeight
                    workspaces: Hyprland.workspaces.values.filter(ws => ws.monitor === panel.monitor && !ws.name.startsWith("special:"))
                    currentWorkspace: panel.workspace
                    // The workspace's windows and the ones minimized from it, without the note windows (the
                    // Notes button has them). The panel's visibility (above) keeps to appsOn(): a minimized
                    // window must not hide or show the dock.
                    windows: Notes.withoutNotes(Minimized.dockWindows(Hyprland.toplevels.values, panel.workspace))
                    focusedAddress: root.focusedAddress
                    panelVisible: panel.visible
                    workspaceVisible: leftReveal.panelVisible
                    mainVisible: centerReveal.panelVisible
                    statusVisible: rightReveal.panelVisible
                    beadsVisible: beadsReveal.panelVisible
                    notifications: notifications
                    utilities: utilityModel
                    calendar: calendarModel
                    powerState: powerModel
                    agentStatus: agentStatusModel
                    backgroundApps: backgroundAppsModel
                    notes: notesModel
                    beads: gaggleBeads
                    timeText: Qt.formatDateTime(clock.date, "HH:mm")
                    dateHint: Qt.formatDateTime(clock.date, "dddd, d MMMM yyyy")
                    onLaunch: command => root.launch(command)
                    onActivateWindow: (window, focused) => root.focusWindow(window, focused)
                    onActivateWorkspace: workspace => workspace.activate()
                }
            }
            RecordingBadge {
                screen: screenScope.modelData
                utilities: utilityModel
                panelVisible: rightReveal.panelVisible
            }
            Loader {
                id: voiceIndicatorLoader
                active: false
                Component.onCompleted: {
                    setSource(Qt.resolvedUrl("VoiceIndicator.qml"), {
                        "screen": screenScope.modelData,
                        "utilities": utilityModel
                    });
                    active = true;
                }
            }
            Loader {
                id: liveTalkLoader
                active: false
                Component.onCompleted: {
                    setSource(Qt.resolvedUrl("LiveTalkPanel.qml"), {
                        "screen": screenScope.modelData,
                        "utilities": utilityModel
                    });
                    active = true;
                }
            }
            PanelWindow {
                id: proximityHints
                screen: panel.screen
                anchors { bottom: true; left: true; right: true }
                implicitWidth: screenScope.modelData.width
                implicitHeight: 12
                color: "transparent"
                exclusionMode: ExclusionMode.Ignore
                exclusiveZone: 0
                mask: Region {} // Painted cue only: all application input passes through.
                WlrLayershell.namespace: "xhr1s-panel-hints"
                WlrLayershell.layer: WlrLayer.Overlay
                WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
                // Stays mapped while the dock is up. Hyprland hands the keyboard back to the focused window whenever
                // a layer unmaps, and that ends an open dock popover's grab: leaving the edge for the popover closed it.
                visible: leftReveal.overlay && (screenScope.proximitySegment !== "" || panel.visible)
                PanelHint {
                    id: leftHint
                    x: dock.workspaceSurface.x + (dock.workspaceSurface.width - width) / 2
                    y: 1
                    active: !leftReveal.panelVisible && screenScope.proximitySegment === "left"
                }
                PanelHint {
                    id: centerHint
                    x: dock.mainSurface.x + (dock.mainSurface.width - width) / 2
                    y: 1
                    active: !centerReveal.panelVisible && screenScope.proximitySegment === "center"
                }
                PanelHint {
                    id: rightHint
                    x: dock.statusSurface.x + (dock.statusSurface.width - width) / 2
                    y: 1
                    active: !rightReveal.panelVisible && screenScope.proximitySegment === "right"
                }
                PanelHint {
                    id: beadsHint
                    x: dock.beadsSurface.x + (dock.beadsSurface.width - width) / 2
                    y: 1
                    active: !beadsReveal.panelVisible && screenScope.proximitySegment === "beads"
                }
            }
            PanelWindow {
                id: edgeSensor
                screen: panel.screen
                anchors { bottom: true; left: true; right: true }
                implicitWidth: screenScope.modelData.width
                implicitHeight: 2
                color: "transparent"
                exclusionMode: ExclusionMode.Ignore
                exclusiveZone: 0
                WlrLayershell.namespace: "xhr1s-panel-edge"
                WlrLayershell.layer: WlrLayer.Overlay
                WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
                visible: leftReveal.edgeVisible
                mask: Region {
                    x: screenScope.revealRegions[0].x; width: screenScope.revealRegions[0].width; height: 2
                    Region { x: screenScope.revealRegions[1].x; width: screenScope.revealRegions[1].width; height: 2 }
                    Region { x: screenScope.revealRegions[2].x; width: screenScope.revealRegions[2].width; height: 2 }
                    Region { x: screenScope.revealRegions[3].x; width: screenScope.revealRegions[3].width; height: 2 }
                }
                Item {
                    x: screenScope.revealRegions[0].x; width: screenScope.revealRegions[0].width; height: 2
                    HoverHandler { id: leftEdgeHover; acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad }
                }
                Item {
                    x: screenScope.revealRegions[1].x; width: screenScope.revealRegions[1].width; height: 2
                    HoverHandler { id: centerEdgeHover; acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad }
                }
                Item {
                    x: screenScope.revealRegions[2].x; width: screenScope.revealRegions[2].width; height: 2
                    HoverHandler { id: rightEdgeHover; acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad }
                }
                Item {
                    x: screenScope.revealRegions[3].x; width: screenScope.revealRegions[3].width; height: 2
                    HoverHandler { id: beadsEdgeHover; acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad }
                }
            }

        }
    }
}
