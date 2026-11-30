import QtQuick
import Quickshell
import "goose-style"

// For tests/test_notify.py (the shell's own files are copied beside it): the dock's notification bell on a stand-in
// model, in a FloatingWindow of a real Quickshell (offscreen). The dot says notifications arrived hidden since the
// center was last opened: it shows while `arrivedHidden`, goes when the center opens and stays gone once it closes.
// Then the center's two switches: "Do not disturb" and, right under it, "Show banners while gaming", which asks the
// model to flip the setting (goose-notify keeps it and tells the model back), flips at once and settles on the
// model's value; and the header says why banners are quiet (or not) while a game is fullscreen.
// Logs PASS and FAIL lines, then ALL PASSED or FAILED n.
FloatingWindow {
    id: win
    visible: true
    implicitWidth: 600
    implicitHeight: 300
    color: "#101214"

    property int failures: 0
    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }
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
    function dot() { return find(center, "notificationBellDot"); }
    function findText(item, text) {
        if (!item) return null;
        if (item.text === text && item.visible) return item;
        const kids = item.data || item.children || [];
        for (let i = 0; i < kids.length; ++i) {
            const hit = findText(kids[i], text);
            if (hit) return hit;
        }
        return null;
    }
    function quietSwitch() { return find(center, "notificationQuietSwitch"); }
    function gameSwitch() { return find(center, "notificationGameSwitch"); }

    QtObject {
        id: stub
        property bool enabled: true
        property bool viewing: false
        property bool presentation: false
        property bool gaming: false
        property var entries: []
        property var modes: []
        property string error: ""
        property bool loading: false
        property bool manualQuiet: false
        property bool gameBanners: false
        property int bannerToggles: 0
        property bool quiet: false
        property string reason: "Banners on"
        property bool arrivedHidden: true
        signal invokeFinished(int id, string action, string result)
        // What the real model does when the center opens: the dot goes.
        onViewingChanged: if (viewing) arrivedHidden = false
        function invoke(id, action) { return true; }
        function dismiss(id) {}
        function toggle() {}
        function toggleGameBanners() { bannerToggles++; }
        function refresh() {}
    }
    Item {
        anchors.fill: parent
        NotificationCenter {
            id: center
            x: 100
            y: 100
            model: stub
        }
    }

    property int at: 0
    readonly property var steps: [
        () => check("the dot shows while notifications arrived hidden", dot().visible, true),
        () => center.openHistory(),
        () => check("the center is open and the model heard it", [stub.viewing, center.popupVisible], [true, true]),
        () => check("opening the center took the dot away", [stub.arrivedHidden, dot().visible], [false, false]),
        () => center.closePopover(false),
        () => check("it stays gone once the center closes", [center.popupVisible, dot().visible], [false, false]),
        () => stub.arrivedHidden = true,
        () => check("a new hidden arrival puts it back", dot().visible, true),
        () => { stub.arrivedHidden = false; },
        () => check("and it goes when seen elsewhere", dot().visible, false),
        () => center.openHistory(),
        () => check("the game switch sits right under Do not disturb, with its words",
                    [!!gameSwitch(), gameSwitch() && gameSwitch().text, gameSwitch() && gameSwitch().description,
                     !!quietSwitch(), gameSwitch() && quietSwitch() && gameSwitch().y > quietSwitch().y
                        && gameSwitch().y - (quietSwitch().y + quietSwitch().height) < quietSwitch().height / 2],
                    [true, "Show banners while gaming", "Banners pop up over a fullscreen game. Do not disturb still silences them.",
                     true, true]),
        () => check("it starts off", [gameSwitch().checked, quietSwitch().checked], [false, false]),
        () => gameSwitch().clicked(),
        () => check("a click asks the model once and flips at once", [stub.bannerToggles, gameSwitch().checked], [1, true]),
        () => check("Do not disturb is untouched", quietSwitch().checked, false),
        () => { stub.gameBanners = true; },
        () => check("it stays on once the model says so", gameSwitch().checked, true),
        () => { stub.gaming = true; stub.reason = "Gaming · banners still show"; },
        () => check("the header says banners still show while gaming", !!findText(center, "Gaming · banners still show"), true),
        () => gameSwitch().clicked(),
        () => check("a second click asks again and flips back", [stub.bannerToggles, gameSwitch().checked], [2, false]),
        () => { stub.gameBanners = false; stub.reason = "Gaming · routine banners are quiet"; },
        () => check("it settles on the model's value", gameSwitch().checked, false),
        () => check("and the header says routine banners are quiet", !!findText(center, "Gaming · routine banners are quiet"), true),
        () => { stub.gameBanners = true; stub.gaming = false; },
        () => check("a change that came from elsewhere shows", gameSwitch().checked, true),
        () => center.closePopover(false)
    ]
    Timer {
        interval: 250
        running: true
        repeat: true
        onTriggered: {
            if (win.at >= win.steps.length) {
                stop();
                console.log(win.failures === 0 ? "ALL PASSED" : "FAILED " + win.failures);
                Qt.exit(win.failures === 0 ? 0 : 1);
                return;
            }
            win.steps[win.at++]();
        }
    }
}
