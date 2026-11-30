import QtQuick
import Quickshell
import "goose-style"

// For tests/test_background_apps_ui.py (the shell's own files are copied beside it): the dock's slot with its real
// PopupWindow, in a FloatingWindow of a real Quickshell (offscreen), and the model in test mode. The slot is not on a
// dock here, so the island is a property that the fixture moves (in the dock it is the left island, whose x stays; the slot moves in it as workspaces come and go). Logs PASS and FAIL lines, then ALL PASSED or FAILED n.
FloatingWindow {
    id: win
    visible: true
    implicitWidth: 700
    implicitHeight: 300
    color: "#101214"

    property int failures: 0
    readonly property var steam: ({key: "scope:steam", name: "Steam", icon: "steam", desktop: "steam.desktop", kind: "app",
        unit: "x.scope", procs: 17, mem: 1073741824, since: 1759700000, subtitle: "No window · 1.0 GB", quit: "steam", open: "desktop",
        tray_hint: ["steam", "Steam"]})
    readonly property var docker: ({key: "unit:docker.service", name: "Docker Engine", icon: "container", desktop: "", kind: "service",
        unit: "docker.service", procs: 5, mem: 136314880, since: 1759700100, subtitle: "No containers running · 130 MB",
        quit: "unit", open: null, tray_hint: []})

    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }
    function snapshot(apps) { feed.receive(JSON.stringify({type: "apps", seq: 1, apps: apps})); }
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
    function button() { return find(slot, "backgroundAppsButton"); }
    function strip() { return find(slot, "backgroundAppsStrip"); }

    BackgroundAppsModel {
        id: feed
        testMode: true
    }
    Item {
        anchors.fill: parent
        Row {
            x: 100
            y: 150
            spacing: 10
            Rectangle { width: 30; height: 40; color: "#335" }
            BackgroundApps {
                id: slot
                model: feed
            }
        }
    }

    // Steps run one after the other; each waits for its condition (at most 6 s) before the next.
    property var steps: []
    property int at: 0
    function next() {
        if (at >= steps.length) {
            console.log(failures === 0 ? "ALL PASSED" : "FAILED " + failures);
            Qt.exit(failures === 0 ? 0 : 1);
            return;
        }
        const s = steps[at++];
        s.run();
        poll.condition = s.until || function () { return true; };
        poll.verify = s.verify;
        poll.name = s.name;
        poll.left = 6000;
        poll.start();
    }
    Timer {
        id: poll
        interval: 25
        repeat: true
        property var condition: null
        property var verify: null
        property string name: ""
        property int left: 0
        onTriggered: {
            left -= interval;
            let ok = false;
            try { ok = condition(); } catch (e) { ok = false; }
            if (ok || left <= 0) {
                stop();
                if (!ok) { win.failures++; console.log("FAIL " + name + ": timed out waiting"); }
                else if (verify) {
                    try { verify(); } catch (e) { win.failures++; console.log("FAIL " + name + ": " + e); }
                }
                win.next();
            }
        }
    }

    Component.onCompleted: {
        steps = [
            {name: "nothing runs", run: function () {},
             verify: function () { check("no slot", [slot.shown, slot.visible], [false, false]); }},
            {name: "steam arrives", run: function () { snapshot([win.steam]); },
             until: function () { return slot.shown; },
             verify: function () { check("the slot shows its icon", [slot.visible, slot.cluster.icons.length, slot.cluster.more], [true, 1, 0]); }},
            {name: "a press scales the icons in", run: function () {
                 button().previewState = "pressed";
             },
             until: function () { return Math.abs(strip().scale - 0.92) < 0.002; },
             verify: function () {
                 check("pressed icons are 0.92", Math.round(strip().scale * 100), 92);
                 button().previewState = "";
             }},
            {name: "and out again", run: function () {},
             until: function () { return strip().scale === 1; }},
            {name: "the popover opens", run: function () { slot.openPopover(); },
             until: function () { return slot.popupVisible; },
             verify: function () { check("it is open", slot.popupVisible, true); }},
            {name: "the slot moves under it", run: function () { slot.x += 12; slot.islandX = 40; },
             verify: function () { check("the card is still open (its anchor was asked to follow)", slot.popupVisible, true); }},
            {name: "the last app quits under the open card", run: function () { snapshot([]); },
             until: function () { return feed.apps.length === 0; },
             verify: function () {
                 check("the slot stays under its card: the island must not shrink", [slot.shown, slot.visible, slot.popupVisible], [true, true, true]);
                 check("with the icon it had, not an empty button", [slot.cluster.icons.length, slot.cluster.icons[0].name], [1, "Steam"]);
             }},
            {name: "the card closes", run: function () { slot.closePopover(false); },
             until: function () { return !slot.popupVisible; },
             verify: function () { check("now the slot goes", [slot.shown, slot.visible], [false, false]); }},
            {name: "two apps are back", run: function () { snapshot([win.steam, win.docker]); },
             until: function () { return slot.shown; },
             verify: function () { check("shown again, with both", [slot.visible, slot.cluster.icons.map(app => app.name)], [true, ["Steam", "Docker Engine"]]); }},
            {name: "a click on the slot opens the card and a second one closes it", run: function () { button().clicked(); },
             until: function () { return slot.popupVisible; },
             verify: function () {
                 button().clicked();
             }},
            {name: "it closes", run: function () {},
             until: function () { return !slot.popupVisible; },
             verify: function () { check("the slot stays for the apps that run", slot.shown, true); }}
        ];
        next();
    }
    Timer { interval: 60000; running: true; onTriggered: { console.log("FAIL the scenario did not finish"); Qt.exit(2); } }
}
