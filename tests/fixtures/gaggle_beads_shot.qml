import QtQuick
import Quickshell
import "goose-style"
import "Minimized.js" as Minimized
import "GaggleBeads.js" as Beads

// A render of the dock with the Messenger beads, for tests/gaggle_beads_shots.py: the real DesktopDock (its islands with the
// workspaces, pins, running apps and the status icons) on a busy wallpaper at the width WIDTH, the beads in the free space
// between the left and the center island, the hover card up over the second bead. The photo is served by the fake core
// (the signed link, as live); its first bead has a photo, the others initials. The python side takes the screenshot
// of the private display when this prints READY, and the fixture quits by itself.
FloatingWindow {
    id: win
    visible: true
    implicitWidth: WIDTH
    implicitHeight: 360
    color: "#0b0c0d"

    readonly property var two: ({id: 2, name: "2", active: true})
    readonly property real dockY: height - dock.height
    component FakeWindow: QtObject {
        property string address: ""
        property string app: ""
        property string title: ""
        property var workspace: win.two
        property var wayland: null
        readonly property var lastIpcObject: ({address: "0x" + address, class: app, initialClass: app, mapped: true, hidden: false,
                                               workspace: {id: workspace.id, name: workspace.name}})
    }
    FakeWindow { id: w1; address: "a1"; app: "foot"; title: "Terminal" }
    FakeWindow { id: w2; address: "a2"; app: "zen"; title: "Browser" }
    FakeWindow { id: w3; address: "a3"; app: "thunar"; title: "Files" }
    FakeWindow { id: w4; address: "a4"; app: "gaggle"; title: "Gaggle" }

    Image {
        anchors.fill: parent
        source: "file://WALLPAPER"
        fillMode: Image.PreserveAspectCrop
    }
    QtObject {
        id: notificationStub
        property bool quiet: false
        property string reason: ""
        property bool presentation: false
        property bool manualQuiet: false
        property bool viewing: false
        property var entries: []
        signal invokeFinished(int id, string action, string result)
        function refresh() {}
        function toggle() {}
        function dismiss(id) {}
    }
    BackgroundAppsModel { id: feedApps; testMode: true }
    DesktopUtilitiesModel { id: utilities; watchEnabled: false }
    CalendarAgendaModel { id: agenda }
    GaggleBeadsModel { id: beads; testMode: true }
    DesktopDock {
        id: dock
        y: win.dockY
        width: win.width
        height: implicitHeight
        utilities: utilities
        notifications: notificationStub
        calendar: agenda
        backgroundApps: feedApps
        beads: beads
        workspaces: [{id: 1, name: "1", active: false}, {id: 2, name: "2", active: true}, {id: 3, name: "3", active: false}, {id: 4, name: "4", active: false}]
        currentWorkspace: win.two
        windows: Minimized.dockWindows([w1, w2, w3, w4], win.two)
        focusedAddress: "a2"
        timeText: "12:07"
        dateHint: "Thursday, 5 November 2026"
    }

    Timer {
        interval: 700
        running: true
        onTriggered: {
            beads.api = {addr: "127.0.0.1:CORE_PORT", token: "not-used"};
            beads.receive(ITEMS);
            hover.start();
        }
    }
    Timer {
        id: hover
        interval: 900
        onTriggered: {
            const places = dock.beadsSurface;
            if (HOVER >= 0)
                places.hoveredBead = places.beadAt(HOVER);
            ready.start();
        }
    }
    Timer {
        id: ready
        interval: 1400
        onTriggered: {
            // Under a bare Xvfb a transparent popup is black: its content is grabbed with its alpha, and the python side puts it back.
            const popup = dock.beadsSurface.previewPopup;
            if (popup.visible && popup.stage)
                popup.stage.grabToImage(result => { result.saveToFile("CARD_PNG"); console.log("READY"); });
            else
                console.log("READY");
        }
    }
    Timer { interval: 9000; running: true; onTriggered: Qt.quit() }
}
