pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "goose-style"
import "Minimized.js" as Minimized
import "GaggleBeads.js" as Beads

// The bottom dock: three floating islands on the panel window.
//   left    the goose mark (applications), the workspaces and the apps in the background
//   center  the command menu, pinned apps, other running apps and the windows minimized from this workspace
//   right   live activity, desktop tools, notes, notifications, GoOSe, status, the clock
// Note windows are not running apps: shell.qml leaves them out of `windows` (so they are neither running
// nor minimized apps here), and the Notes button in the right island is where they are (its popover is a
// browser of every note).
// Islands are Theme.surface with a hairline and a level-1 shadow, radiusLg,
// holding 40px buttons 4px in (concentric radiusMd corners).
Item {
    id: dock
    property var workspaces: []
    property var currentWorkspace: null
    property var windows: []
    // The focused window's address, "" when no window has the focus (shell.qml).
    property string focusedAddress: ""
    property var notifications: null
    required property var utilities
    required property var calendar
    property var powerState: null
    property var agentStatus: null
    property var backgroundApps: null
    property var notes: null                    // NotesModel: the Notes button and its browser
    property var beads: null                    // GaggleBeadsModel: the active Gaggle conversations as bubbles
    property string timeText: ""
    property string dateHint: ""
    property bool panelVisible: true
    property bool workspaceVisible: true
    property bool mainVisible: true
    property bool statusVisible: true
    property bool beadsVisible: true
    readonly property bool workspaceHovered: workspaceHover.hovered
    readonly property bool mainHovered: mainHover.hovered
    readonly property bool statusHovered: statusHover.hovered
    readonly property bool workspacePopupOpen: backgroundSlot.popupVisible
    readonly property bool mainPopupOpen: tasks.chooserVisible || minimizedSlot.chooserVisible
    readonly property bool statusPopupOpen: utilityControls.popupVisible || notesControls.popupVisible || notificationCenter.popupVisible
        || calendarControls.popupVisible

    readonly property bool popupOpen: workspacePopupOpen || mainPopupOpen || statusPopupOpen
    // Super+N (shell.qml) opens and closes the Notes menu, as a click on its button does.
    readonly property bool notesOpen: notesControls.popupVisible
    function toggleNotes(): void { if (statusVisible) notesControls.togglePopover(); }
    function closeNotes(): void { notesControls.closePopover(true); }
    readonly property bool hovered: workspaceHover.hovered || mainHover.hovered || statusHover.hovered || beadsHovered
    // The Messenger beads sit on the wallpaper between the left and the center island: no island, no surface of
    // their own. They are centred in the free space there, which grows and shrinks as workspaces and running
    // apps come and go, and give up beads (then "+N") rather than touch an island: one window gap to each.
    readonly property int beadSize: islandHeight - itemGap
    readonly property real beadsFrom: workspaceIsland.x + workspaceIsland.width + edgeClearance
    readonly property real beadsRoom: Math.max(0, mainIsland.x - edgeClearance - beadsFrom)
    readonly property bool beadsHovered: beadsSlot.hovered
    // The "+N" list is open: it holds the beads' reveal (a fullscreen app's edge reveal) like an island's popup does.
    readonly property bool beadsPopupOpen: beadsSlot.popupVisible
    // How many places the beads take (0: nothing is active, so no size and no input).
    readonly property int beadsPlaces: beadsSlot.places
    property alias beadsSurface: beadsSlot
    property alias workspaceSurface: workspaceIsland
    property alias mainSurface: mainIsland
    property alias statusSurface: statusIsland
    property alias calendarControl: calendarControls
    signal launch(list<string> command)
    signal activateWindow(var window, string focused)
    signal activateWorkspace(var workspace)
    readonly property int controlSize: Theme.controlLg
    readonly property int islandPadding: Theme.s1
    readonly property int islandHeight: controlSize + 2 * islandPadding
    readonly property int islandRadius: Theme.radiusLg
    // Room above the islands for their shadow.
    readonly property int islandTop: Theme.s2
    // Window-gap standard: the island sits one gap above the screen edge.
    readonly property int edgeClearance: GooseMetrics.gap
    readonly property int itemGap: Theme.s1
    readonly property int workspaceWidth: Theme.space(8)
    // A divider takes its hairline, s1 on each side and the row gaps around it.
    readonly property int dividerSpan: Theme.hairline + 2 * Theme.s1 + 2 * itemGap
    implicitHeight: islandTop + islandHeight + edgeClearance

    readonly property var pins: [
        {name: "Command menu", hint: "Command menu · Super+Space", icon: "search", app: "", pattern: "", command: ["/home/xhr1s/.local/bin/desktop-commands", "--notify-errors", "menu"]},
        {name: "Terminal", hint: "Terminal · Super+Enter", icon: "terminal", app: "foot", pattern: "^(foot|footclient|org\\.codeberg\\.dnkl\\.foot)$", command: ["foot"]},
        {name: "Files", hint: "Files · Super+E", icon: "folder", app: "thunar", pattern: "^(thunar|org\\.xfce\\.thunar)$", command: ["/home/xhr1s/.local/bin/thunar"]},
        {name: "Zen", hint: "Zen · Super+B", icon: "globe", app: "zen", pattern: "^(zen|zen-browser|app\\.zen_browser\\.zen)$", command: ["/home/xhr1s/.local/bin/zen"]},
        {name: "Images", hint: "Images · Swayimg", icon: "image", app: "swayimg", pattern: "^(swayimg)$", command: ["/home/xhr1s/.local/bin/desktop-images"]}
    ]

    component Island: Item {
        id: island
        // Entry only: hide and input removal remain immediate for fullscreen games.
        onVisibleChanged: {
            entrance.stop(); y = dock.islandTop;
            if (visible && Theme.motion) entrance.start();
        }
        NumberAnimation {
            id: entrance
            target: island
            property: "y"
            from: dock.islandTop + dock.edgeClearance
            to: dock.islandTop
            duration: Theme.durBase
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Theme.easeEmphasized
        }
        height: dock.islandHeight
        y: dock.islandTop
        GooseShadow {
            anchors.fill: parent
            radius: dock.islandRadius
            level: 1
        }
        Rectangle {
            anchors.fill: parent
            radius: dock.islandRadius
            color: Theme.surface
            // The hairline is drawn over the opaque fill (as kit panels do), so
            // the edge reads the same over any window, never the shadow through it.
            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                color: "transparent"
                border.width: Theme.hairline
                border.color: Theme.line
            }
        }
    }
    component Divider: Rectangle {
        implicitWidth: Theme.hairline
        implicitHeight: Theme.s5
        Layout.alignment: Qt.AlignVCenter
        Layout.leftMargin: Theme.s1
        Layout.rightMargin: Theme.s1
        color: Theme.line
    }

    Island {
        id: workspaceIsland
        visible: dock.workspaceVisible
        x: dock.edgeClearance
        width: workspaceRow.implicitWidth + 2 * dock.islandPadding
        HoverHandler { id: workspaceHover; acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad }
        RowLayout {
            id: workspaceRow
            anchors { fill: parent; margins: dock.islandPadding }
            spacing: dock.itemGap
            PanelButton {
                iconName: "goose"
                iconSize: Theme.iconXl
                brand: true
                hint: "GoOSe applications · Super+D"
                onClicked: dock.launch(["/home/xhr1s/.local/bin/desktop-commands", "--notify-errors", "apps"])
            }
            Divider { visible: dock.workspaces.length > 0 }
            ListView {
                id: workspaceButtons
                visible: dock.workspaces.length > 0
                Layout.preferredWidth: Math.min(6 * dock.workspaceWidth + 5 * dock.itemGap, contentWidth)
                Layout.preferredHeight: dock.controlSize
                orientation: ListView.Horizontal
                spacing: dock.itemGap
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                model: dock.workspaces
                currentIndex: model.findIndex(ws => ws.active)
                onCurrentIndexChanged: Qt.callLater(() => {
                    if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain);
                })
                delegate: PanelButton {
                    required property var modelData
                    width: dock.workspaceWidth
                    height: dock.controlSize
                    label: String(modelData.id)
                    monospaced: true
                    labelSize: Theme.fontBody
                    selected: modelData.active
                    toggles: true
                    showIndicator: false
                    hint: "Workspace " + modelData.id + (modelData.name !== String(modelData.id) ? " · " + modelData.name : "")
                    onClicked: dock.activateWorkspace(modelData)
                }
                WheelHandler {
                    target: null
                    onWheel: event => {
                        const delta = event.angleDelta.y || event.angleDelta.x;
                        workspaceButtons.contentX = Math.max(0, Math.min(workspaceButtons.contentWidth - workspaceButtons.width, workspaceButtons.contentX - delta));
                        event.accepted = true;
                    }
                }
            }
            Divider { visible: backgroundSlot.shown }
            // Apps that run without a window; the slot is out of the row while there are none.
            BackgroundApps {
                id: backgroundSlot
                objectName: "backgroundApps"
                Layout.preferredHeight: dock.controlSize
                model: dock.backgroundApps
                panelVisible: dock.workspaceVisible
                islandX: workspaceIsland.x
            }
        }
    }
    // Messenger's open conversations as bubbles, centred between the left and the center island. The island
    // geometry (above) does not depend on them, and their room is read from the islands as they are laid
    // out, shown or not, so the screen-edge segments stay where they are while the dock is hidden.
    GaggleBeads {
        id: beadsSlot
        objectName: "gaggleBeads"
        model: dock.beads
        available: dock.beadsRoom
        beadSize: dock.beadSize
        panelVisible: dock.beadsVisible
        x: Beads.centre(dock.beadsFrom, dock.beadsFrom + dock.beadsRoom, width)
        y: dock.islandTop + (dock.islandHeight - dock.beadSize) / 2
    }
    Island {
        id: mainIsland
        visible: dock.mainVisible
        readonly property real availableWidth: Math.max(dock.controlSize, statusIsland.x - workspaceIsland.x - workspaceIsland.width - 2 * dock.edgeClearance)
        readonly property real pinnedWidth: dock.pins.length * dock.controlSize + Math.max(0, dock.pins.length - 1) * dock.itemGap
        // The minimized windows come after the running apps and are budgeted before them, so on a
        // narrow screen the running apps give up their slots first and the minimized windows stay (as
        // many buttons as fit after the pins, at most Minimized.SLOT_MAX).
        readonly property int minimizedSlots: Minimized.fitSlots(minimizedSlot.total,
            availableWidth - 2 * dock.islandPadding - pinnedWidth - dock.dividerSpan, dock.controlSize, dock.itemGap)
        readonly property real minimizedWidth: minimizedSlots > 0
            ? dock.dividerSpan + minimizedSlots * dock.controlSize + (minimizedSlots - 1) * dock.itemGap : 0
        // Running apps get whole buttons only (at most seven): with too many, the
        // last one becomes "+N"; with no room at all, only the pins show.
        readonly property int runningSlots: tasks.groups.length === 0 ? 0 : Math.max(0, Math.min(7, tasks.groups.length,
            Math.floor((availableWidth - 2 * dock.islandPadding - pinnedWidth - minimizedWidth - dock.dividerSpan + dock.itemGap)
                       / (dock.controlSize + dock.itemGap))))
        readonly property real runningWidth: runningSlots > 0 ? runningSlots * dock.controlSize + (runningSlots - 1) * dock.itemGap : 0
        width: Math.min(2 * dock.islandPadding + pinnedWidth + minimizedWidth
                        + (runningSlots > 0 ? dock.dividerSpan + runningWidth : 0), availableWidth)
        x: Math.max(workspaceIsland.x + workspaceIsland.width + dock.edgeClearance,
                    Math.min((dock.width - width) / 2, statusIsland.x - width - dock.edgeClearance))
        HoverHandler { id: mainHover; acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad }
        RowLayout {
            anchors { fill: parent; margins: dock.islandPadding }
            spacing: dock.itemGap
            ListView {
                id: pinnedView
                Layout.preferredWidth: Math.min(mainIsland.pinnedWidth, mainIsland.width - 2 * dock.islandPadding - mainIsland.minimizedWidth)
                Layout.preferredHeight: dock.controlSize
                orientation: ListView.Horizontal
                spacing: dock.itemGap
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                model: dock.pins
                delegate: PanelButton {
                    id: pinButton
                    required property var modelData
                    readonly property var group: modelData.pattern ? tasks.groupForPattern(modelData.pattern) : null
                    // Its windows as a running app's button shows them (Taskbar), the pin's own hint first.
                    readonly property var summary: group ? Minimized.summary(group.windows, group.name, tasks.shownFocus) : null
                    width: dock.controlSize
                    height: dock.controlSize
                    iconName: modelData.icon
                    iconSize: Theme.iconXl
                    appId: modelData.app
                    applicationIcon: modelData.app.length > 0
                    running: group !== null
                    count: summary ? summary.count : 0
                    minimizedCount: summary ? summary.minimized : 0
                    active: summary ? summary.active : false
                    held: tasks.chooserVisible && group !== null && tasks.openGroupKey === group.key
                    hint: modelData.hint + (summary ? " · " + summary.detail : "")
                    onPressed: tasks.notePress()
                    onCanceled: tasks.forgetPress()
                    onClicked: {
                        const focused = tasks.takePressFocus();
                        if (!modelData.pattern || !tasks.openPinned(modelData.pattern, pinButton, focused))
                            dock.launch(modelData.command);
                    }
                }
                WheelHandler {
                    target: null
                    onWheel: event => {
                        const delta = event.angleDelta.y || event.angleDelta.x;
                        pinnedView.contentX = Math.max(0, Math.min(pinnedView.contentWidth - pinnedView.width, pinnedView.contentX - delta));
                        event.accepted = true;
                    }
                }
            }
            Divider { visible: mainIsland.runningSlots > 0 }
            Taskbar {
                id: tasks
                objectName: "runningApps"
                Layout.preferredWidth: mainIsland.runningWidth
                Layout.preferredHeight: dock.controlSize
                visible: mainIsland.runningSlots > 0
                capacity: mainIsland.runningSlots
                windows: dock.windows
                focusedAddress: dock.focusedAddress
                workspace: dock.currentWorkspace
                panelVisible: dock.mainVisible
                islandX: mainIsland.x
                pinnedPatterns: dock.pins.filter(pin => pin.pattern.length > 0).map(pin => pin.pattern)
                onActivateWindow: (window, focused) => dock.activateWindow(window, focused)
            }
            Divider { visible: mainIsland.minimizedSlots > 0 }
            MinimizedWindows {
                id: minimizedSlot
                objectName: "minimizedWindows"
                Layout.preferredHeight: dock.controlSize
                visible: mainIsland.minimizedSlots > 0
                capacity: mainIsland.minimizedSlots
                windows: dock.windows
                workspace: dock.currentWorkspace
                focusedAddress: dock.focusedAddress
                panelVisible: dock.mainVisible
                islandX: mainIsland.x
                onActivateWindow: (window, focused) => dock.activateWindow(window, focused)
            }
        }
    }
    Island {
        id: statusIsland
        visible: dock.statusVisible
        width: statusRow.implicitWidth + 2 * dock.islandPadding
        x: dock.width - width - dock.edgeClearance
        HoverHandler { id: statusHover; acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad }
        RowLayout {
            id: statusRow
            anchors.centerIn: parent
            spacing: dock.itemGap
            DesktopUtilities {
                id: utilityControls
                utilities: dock.utilities
                notifications: dock.notifications
                powerState: dock.powerState
                workspace: dock.currentWorkspace
                panelVisible: dock.statusVisible
                popupAnchor: statusIsland
                onLaunch: command => dock.launch(command)
            }
            // Notes: a browser of every note, and the way to a note window (they have no place among the apps).
            // A click on a note with a window shows it (restored when minimized, focused otherwise: never
            // minimized, whatever has the focus); a closed one is opened by the Notes app where the focus is.
            NotesSlot {
                id: notesControls
                objectName: "notesSlot"
                visible: dock.notes !== null
                model: dock.notes
                panelVisible: dock.statusVisible
                popupAnchor: statusIsland
                workspace: dock.currentWorkspace
                onWindowRequested: window => dock.activateWindow(window, "")
                onLaunchRequested: command => dock.launch(command)
            }
            NotificationCenter {
                id: notificationCenter
                model: dock.notifications
                panelVisible: dock.statusVisible
                popupAnchor: statusIsland
            }
            AgentStatus { agent: dock.agentStatus; panelVisible: dock.statusVisible; onLaunch: command => dock.launch(command) }
            StatusIndicators { powerState: dock.powerState; onLaunch: command => dock.launch(command) }
            PanelButton {
                iconName: "settings-2"
                hint: "Settings · Super+,"
                onClicked: dock.launch(["/home/xhr1s/.config/hypr/desktop-menu"])
            }
            PanelButton {
                iconName: "lock-keyhole"
                hint: "Lock screen · Super+L"
                onClicked: dock.launch(["/home/xhr1s/.local/bin/desktop-lock"])
            }
            Divider {}
            // The clock opens the calendar and today's agenda.
            DesktopCalendar {
                id: calendarControls
                objectName: "desktopCalendar"
                model: dock.calendar
                panelVisible: dock.statusVisible
                popupAnchor: statusIsland
                timeText: dock.timeText
                dateText: dock.dateHint
                onOpenCalendar: day => dock.launch(["/home/xhr1s/.local/bin/desktop-calendar", "--date", day])
            }
        }
    }
}
