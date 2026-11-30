import QtQuick
import Quickshell
import "goose-style"
import "Minimized.js" as Minimized
import "GaggleBeads.js" as Beads

// For tests/gaggle_beads_pointer.py: the real DesktopDock with the Messenger beads on a private Xvfb (xcb), driven by a REAL pointer
// (XTest events from python), so the hover, the left, right and middle clicks, the right-click menu and the "+N" list run through Qt's
// own pointer handlers and the popups' own grab. The model is in test mode (it asks nobody). The fixture prints what python needs to aim and to judge:
//   POS <name> <x> <y>        screen coordinates of the middle of a bead, "+N" (printed at READY and when the list opens), of a menu row
//                             (menu_<id>) when the menu opens
//   ASKED <what> <body>       the model was asked ("open", "close", "popout", "read", ...); `body` is the body of the request, or null
//   STATE {...}               the menu's and the list's visibility, the hover and the keys in order (printed on change)
//   LISTED / LISTPNG          the "+N" list is up (POS row<i>, rowx<i>, closeall follow) and its picture, grabbed with its alpha, is saved
//   MENUED / MENUPNG          the bubble menu is up (POS menu_<id> follow) and its picture is saved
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
        property var workspace: win.two
        property var wayland: null
        readonly property var lastIpcObject: ({address: "0x" + address, class: app, initialClass: app, mapped: true, hidden: false,
                                               workspace: {id: workspace.id, name: workspace.name}})
    }
    FakeWindow { id: w1; address: "a1"; app: "foot" }
    FakeWindow { id: w2; address: "a2"; app: "zen" }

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
    GaggleBeadsModel {
        id: beads
        testMode: true
        onAsked: what => console.log("ASKED " + what + " " + JSON.stringify(what === "close" ? beads.lastClose
            : (what === "open" || beads.sent.length === 0 ? null : beads.sent[beads.sent.length - 1].body)))
    }
    // The reveal shell.qml binds for the beads (normal mode).
    PanelReveal { id: beadsReveal; mode: "normal"; panelHovered: dock.beadsHovered; popupOpen: dock.beadsPopupOpen }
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
        beadsVisible: beadsReveal.panelVisible
        workspaces: [{id: 1, name: "1", active: false}, {id: 2, name: "2", active: true}, {id: 3, name: "3", active: false}]
        currentWorkspace: win.two
        windows: Minimized.dockWindows([w1, w2], win.two)
        focusedAddress: "a2"
        timeText: "12:07"
        dateHint: "Thursday, 5 November 2026"
    }

    readonly property var slot: dock.beadsSurface
    function findAll(root, match) {
        const out = [], seen = [], stack = [root];
        while (stack.length > 0) {
            const item = stack.pop();
            if (!item || seen.indexOf(item) !== -1)
                continue;
            seen.push(item);
            if (match(item))
                out.push(item);
            for (const key of ["contentItem", "data", "children"]) {
                const kids = item[key];
                if (kids && typeof kids === "object" && typeof kids.length === "number") {
                    for (let i = 0; i < kids.length; ++i)
                        stack.push(kids[i]);
                } else if (kids && typeof kids === "object")
                    stack.push(kids);
            }
        }
        return out;
    }
    function beadItems() {
        return findAll(slot, item => item.hidden !== undefined && item.ringed !== undefined && item.interactive === true)
            .sort((a, b) => a.mapToItem(dock, 0, 0).x - b.mapToItem(dock, 0, 0).x);
    }
    function rows() {
        return findAll(slot.overflowPopup, item => item.objectName === "overflowRow" && item.bead !== undefined && item.bead !== null)
            .sort((a, b) => a.mapToItem(null, 0, 0).y - b.mapToItem(null, 0, 0).y);
    }
    function centre(item) {
        const p = item.mapToGlobal(item.width / 2, item.height / 2);
        return Math.round(p.x) + " " + Math.round(p.y);
    }
    function corner(item) {
        const p = item.mapToGlobal(0, 0);
        return Math.round(p.x) + " " + Math.round(p.y);
    }
    function positions() {
        const beadList = beadItems();
        for (let i = 0; i < beadList.length; ++i)
            console.log("POS " + (beadList[i].overflow ? "more" : "bead" + i) + " " + centre(beadList[i]));
    }
    function menuPositions() {
        const rows = findAll(slot.menuWindow, item => typeof item.objectName === "string" && item.objectName.indexOf("beadMenu_") === 0);
        for (const row of rows)
            console.log("POS menu_" + row.objectName.substring(9) + " " + centre(row));
    }
    function listPositions() {
        const list = rows();
        for (let i = 0; i < list.length; ++i) {
            console.log("POS row" + i + " " + centre(list[i]));
            console.log("POS rowx" + i + " " + centre(findAll(list[i], item => item.objectName === "overflowClose")[0]));
        }
        console.log("POS closeall " + centre(findAll(slot.overflowPopup, item => item.objectName === "overflowCloseAll")[0]));
    }

    property string lastState: ""
    Timer {
        interval: 40
        repeat: true
        running: true
        onTriggered: {
            const beadList = win.beadItems();
            const state = JSON.stringify({menu: slot.menuWindow.visible, menuKey: slot.menuKey, list: slot.overflowPopup.visible, ovMenu: slot.overflowCard.menuShown, hover: slot.hovered,
                                          marked: beadList.map(b => b.mark !== null), keys: slot.items.map(i => i.key)});
            if (state !== win.lastState) {
                win.lastState = state;
                console.log("STATE " + state);
            }
        }
    }
    Timer {
        interval: 700
        running: true
        onTriggered: {
            beads.receive(ITEMS);
            ready.start();
        }
    }
    Timer {
        id: ready
        interval: 900
        onTriggered: {
            win.positions();
            console.log("READY");
            watch.start();
        }
    }
    Timer {
        id: watch
        interval: 150
        repeat: true
        property bool listed: false
        onTriggered: {
            if (slot.overflowPopup.visible && !listed && win.rows().length > 0) {
                listed = true;
                win.listPositions();
                console.log("LISTED");
                // Under a bare Xvfb a transparent popup is black: its content is grabbed with its alpha for the render.
                console.log("POS listwin " + win.corner(slot.overflowStage));
                slot.overflowStage.grabToImage(result => { result.saveToFile("LIST_PNG"); console.log("LISTPNG"); });
            } else if (!slot.overflowPopup.visible) {
                listed = false;
            }
        }
    }
    // The bubble menu, the same way, each time it comes up: once its rows have stopped moving (the layout of the last row settles a tick
    // after the first exists).
    Timer {
        interval: 150
        repeat: true
        running: true
        property bool listed: false
        property string last: ""
        onTriggered: {
            const rows = slot.menuWindow.visible ? win.findAll(slot.menuWindow, item => typeof item.objectName === "string" && item.objectName.indexOf("beadMenu_") === 0) : [];
            if (rows.length === 0) {
                listed = false;
                last = "";
                return;
            }
            const sig = slot.menuKey + ":" + rows.map(r => r.objectName + win.centre(r)).sort().join();
            if (!listed && sig === last) {
                listed = true;
                win.menuPositions();
                console.log("POS menuwin " + win.corner(slot.menuStage));
                console.log("MENUED");
                slot.menuStage.grabToImage(result => { result.saveToFile("MENU_PNG"); console.log("MENUPNG"); });
            }
            last = sig;
        }
    }
    // A row's menu inside the "+N" card (a page of it): where its rows are.
    Timer {
        interval: 150
        repeat: true
        running: true
        property bool listed: false
        onTriggered: {
            const rows = slot.overflowPopup.visible && slot.overflowCard.menuShown
                ? win.findAll(slot.overflowPopup, item => typeof item.objectName === "string" && item.objectName.indexOf("beadMenu_") === 0) : [];
            if (rows.length > 0 && !listed) {
                listed = true;
                for (const row of rows)
                    console.log("POS ov" + row.objectName.substring(9) + " " + win.centre(row));
                console.log("OVMENU");
                slot.overflowStage.grabToImage(result => { result.saveToFile("OV_PNG"); console.log("OVPNG"); });
            } else if (rows.length === 0) {
                listed = false;
            }
        }
    }
    // The hover card, grabbed the same way, the first time it is up.
    Timer {
        interval: 150
        repeat: true
        running: true
        property bool saved: false
        onTriggered: {
            const popup = slot.previewPopup;
            if (!saved && popup.visible && popup.stage) {
                saved = true;
                console.log("POS cardwin " + win.corner(popup.stage));
                popup.stage.grabToImage(result => { result.saveToFile("CARD_PNG"); console.log("CARDPNG"); });
            }
        }
    }
    Timer { interval: 120000; running: true; onTriggered: Qt.quit() }
}
