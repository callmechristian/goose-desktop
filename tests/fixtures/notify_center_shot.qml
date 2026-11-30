import QtQuick
import Quickshell
import "goose-style"

// A render of the dock's notification center for tests/notify_center_shots.py: the real NotificationCenter on a stand-in
// model, open, with a few history rows. The environment says what it shows: SHOT_GAMING, SHOT_BANNERS ("Show banners while
// gaming") and SHOT_DND, each 1 or 0, and SHOT_DEST (the PNG to write). The popover is its own window, so its card is grabbed.
FloatingWindow {
    id: win
    visible: true
    implicitWidth: 560
    implicitHeight: 700
    color: Theme.bg

    readonly property bool gaming: Quickshell.env("SHOT_GAMING") === "1"
    readonly property bool banners: Quickshell.env("SHOT_BANNERS") === "1"
    readonly property bool dnd: Quickshell.env("SHOT_DND") === "1"
    readonly property string dest: Quickshell.env("SHOT_DEST") || ""

    function find(item, name) {
        if (!item) return null;
        if (item.objectName === name) return item;
        const kids = item.data || item.children || [];
        for (let i = 0; i < kids.length; ++i) {
            const hit = find(kids[i], name);
            if (hit) return hit;
        }
        return null;
    }

    QtObject {
        id: stub
        property bool enabled: true
        property bool viewing: false
        property bool presentation: false
        readonly property bool gaming: win.gaming
        readonly property bool gameBanners: win.banners
        readonly property bool manualQuiet: win.dnd
        readonly property bool quiet: manualQuiet || (gaming && !gameBanners)
        readonly property string reason: gaming ? (gameBanners && !manualQuiet ? "Gaming · banners still show" : "Gaming · routine banners are quiet")
                                                : manualQuiet ? "Do not disturb · critical alerts still show" : "Banners on"
        property var modes: []
        property string error: ""
        property bool loading: false
        property bool arrivedHidden: false
        readonly property double nowSeconds: Math.floor(Date.now() / 1000)
        property var entries: [
            {id: 3, active: true, app: "Mail", summary: "Invoice is ready", body: "Your invoice for October is attached.", icon: "mail-unread",
             critical: false, time: nowSeconds - 240, actions: [], suppressed: win.gaming && !win.banners},
            {id: 2, active: false, app: "Mail", summary: "Welcome", body: "Thanks for signing up.", icon: "mail-unread",
             critical: false, time: nowSeconds - 3600, actions: [], opens: true},
            {id: 1, active: true, app: "Updates", summary: "Disk space is low", body: "Less than 2 GB left on /home.", icon: "dialog-warning",
             critical: true, time: nowSeconds - 7200, actions: []}
        ]
        signal invokeFinished(int id, string action, string result)
        function invoke(id, action) { return true; }
        function openSender(id) { return true; }   // (the expired row for id 2 is clickable: it opens its app)
        function dismiss(id) {}
        function toggle() {}
        function toggleGameBanners() {}
        function refresh() {}
    }
    NotificationCenter {
        id: center
        x: 40
        y: 40
        model: stub
    }
    Timer {
        interval: 600
        running: true
        onTriggered: {
            center.openHistory();
            grab.start();
        }
    }
    Timer {
        id: grab
        interval: 1500
        onTriggered: {
            const card = win.find(center, "notificationCard");
            if (!card || win.dest === "") { console.log("SHOT_FAILED no card"); Qt.exit(1); return; }
            card.grabToImage(result => {
                result.saveToFile(win.dest);
                console.log("SHOT_DONE " + win.dest);
                Qt.exit(0);
            });
        }
    }
}
