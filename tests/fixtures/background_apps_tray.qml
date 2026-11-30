import QtQuick
import QtQuick.Controls
import "BackgroundApps.js" as Apps

// For tests/test_background_apps_ui.py: the real BackgroundAppsModel (not in test mode) on a PRIVATE session bus. A
// stand-in helper feeds it apps; a mock StatusNotifierItem with a dbusmenu registers with the watcher the model creates
// by using SystemTray. What the model reads of the tray, what Open and Quit do with it and how it restarts a helper
// that died are checked here; the mock's own log (what it was asked) is checked by the test.
ApplicationWindow {
    id: win
    visible: true
    width: 200
    height: 100
    property int failures: 0
    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected)) console.log("PASS " + name);
        else { failures++; console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected)); }
    }
    BackgroundAppsModel {
        id: feed
        helper: "FAKE_HELPER"
        onLaunch: command => console.log("LAUNCH " + JSON.stringify(command))
    }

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
        poll.left = s.ms || 10000;
        poll.start();
    }
    Timer {
        id: poll
        interval: 50
        repeat: true
        property var condition: null
        property var verify: null
        property string name: ""
        property int left: 0
        onTriggered: {
            left -= interval;
            let ok = false;
            try { ok = condition(); } catch (e) { console.log("ERR " + e); ok = false; }
            if (ok || left <= 0) {
                stop();
                if (!ok) { win.failures++; console.log("FAIL " + name + ": timed out waiting"); }
                else if (verify) verify();
                win.next();
            }
        }
    }

    Component.onCompleted: {
        steps = [
            {name: "the helper's snapshot arrives", run: function () {},
             until: function () { return feed.apps.length === 2; },
             verify: function () { win.check("two apps", feed.apps.map(a => a.name), ["Steam", "Docker Engine"]); win.check("connected", feed.connected, true); }},
            {name: "the mock tray item shows up", run: function () {},
             until: function () { return feed.trayItems.length > 0; },
             verify: function () {
                 const item = feed.trayItems[0];
                 console.log("TRAYITEM " + JSON.stringify({id: item.id, title: item.title, icon: item.icon, hasMenu: item.hasMenu, onlyMenu: item.onlyMenu,
                             status: item.status, category: item.category, tooltipTitle: item.tooltipTitle}));
                 win.check("one item", feed.trayItems.length, 1);
                 win.check("it is matched to Steam", Object.keys(feed.trayByKey), ["scope:steam"]);
                 win.check("and Open can use it", feed.hasTray("scope:steam"), true);
             }},
            {name: "its menu loads", run: function () {},
             until: function () { return feed.menuEntries("scope:steam").length > 0; },
             verify: function () {
                 const entries = feed.menuEntries("scope:steam");
                 console.log("ENTRIES " + JSON.stringify(entries.map(e => ({text: e.text, enabled: e.enabled, isSeparator: e.isSeparator,
                             hasChildren: e.hasChildren, buttonType: e.buttonType, checkState: e.checkState, icon: e.icon}))));
                 win.check("the entries", entries.map(e => e.isSeparator ? "-" : e.text), ["Store", "Library", "-", "Friends", "Online", "Away", "-", "Big Picture", "Exit Steam"]);
                 win.check("its own quit entry is found", feed.quitEntry("scope:steam").text, "Exit Steam");
                 const items = Apps.menuItems(entries, feed.quitEntry("scope:steam"));
                 win.check("the more menu's items", items.map(i => i.separator ? "-" : i.text + (i.checkable ? (i.checked ? " [x]" : " [ ]") : "") + (i.enabled ? "" : " (off)")),
                           ["Store", "Library", "-", "Online [x]", "Away [ ]", "-", "Big Picture (off)"]);
             }},
            // Steam's real item is an Ayatana AppIndicator, which has no Activate: Open starts the desktop entry, and the
            // mock (which has one, to show it) is never activated.
            {name: "open through the desktop entry", run: function () { win.check("the way", feed.open("scope:steam"), "desktop"); }},
            {name: "quit through the tray's own entry", run: function () { win.check("the route", feed.quit("scope:steam", false), "tray"); },
             until: function () { return feed.requests["scope:steam"] !== undefined; },
             verify: function () { win.check("it waits", feed.requests["scope:steam"].via, "tray"); }},
            {name: "docker asks first", run: function () { win.check("the route", feed.quit("unit:docker.service", false), "ask"); }},
            {name: "docker stops through the helper", run: function () { win.check("the route", feed.quit("unit:docker.service", true), "helper"); },
             until: function () { return feed.errors["unit:docker.service"] !== undefined; },
             verify: function () {
                 win.check("a refusal comes back as the row's error", feed.errors["unit:docker.service"], "Couldn't stop Docker Engine. Pretend refusal.");
                 win.check("and the wait ends", feed.requests["unit:docker.service"], undefined);
             }},
            {name: "the helper dies", run: function () { win.check("the command went", feed.send({op: "die"}), true); },
             until: function () { return !feed.connected; },
             verify: function () {
                 win.check("the model notices", [feed.connected, feed.process.running], [false, false]);
                 win.check("the list stays for now", feed.apps.length, 2);
                 win.check("a quit that cannot be sent says so", [feed.quit("unit:docker.service", true), feed.errors["unit:docker.service"]],
                           ["", "The background apps list is restarting. Try again in a moment."]);
             }},
            {name: "the helper comes back", run: function () {}, ms: 6000,
             until: function () { return feed.connected; },
             verify: function () { win.check("a second run said hello", [feed.connected, feed.failures], [true, 1]); win.check("and the list is whole", feed.apps.length, 2); }},
            {name: "the app quits its tray icon", run: function () {}, ms: 20000,
             until: function () { return feed.trayItems.length === 0; },
             verify: function () {
                 win.check("no tray item", [feed.trayItems.length, Object.keys(feed.trayByKey)], [0, []]);
                 win.check("Open falls back to the desktop entry", feed.hasTray("scope:steam"), false);
                 win.check("its menu is gone", feed.menuEntries("scope:steam"), []);
                 win.check("no quit entry", feed.quitEntry("scope:steam"), null);
             }}
        ];
        next();
    }
    Timer { interval: 80000; running: true; onTriggered: { console.log("FAIL the scenario did not finish"); Qt.exit(2); } }
}
