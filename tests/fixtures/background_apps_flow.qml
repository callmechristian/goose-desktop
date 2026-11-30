import QtQuick
import QtQuick.Controls
import "goose-style"

// For tests/test_background_apps_ui.py (the shell's own files are copied beside it): the popover's card and the model
// in test mode, driven the way a person would. Buttons are clicked, snapshots and answers arrive as the helper
// would send them, and a tray item and its menu are stand-ins. Logs PASS and FAIL lines, then ALL PASSED or FAILED n.
ApplicationWindow {
    id: win
    visible: true
    width: 520
    height: 520
    color: "#101214"

    property int failures: 0
    property var sent: []
    property var launched: []
    property var closes: []
    property var triggered: []
    property var activated: 0
    property int sentBefore: 0

    readonly property var steam: ({key: "scope:steam", name: "Steam", icon: "steam", desktop: "steam.desktop", kind: "app",
        unit: "x.scope", procs: 17, mem: 1073741824, since: 1759700000, subtitle: "No window · 1.0 GB", quit: "steam", open: "desktop",
        tray_hint: ["steam", "Steam"]})
    readonly property var docker: ({key: "unit:docker.service", name: "Docker Engine", icon: "container", desktop: "", kind: "service",
        unit: "docker.service", procs: 5, mem: 136314880, since: 1759700100, subtitle: "2 containers running · 130 MB",
        quit: "unit", open: null, tray_hint: []})

    // Compared as data, not as text: an object's key order is not part of what the helper is sent.
    function canon(value) {
        if (value === null || typeof value !== "object") return value;
        if (typeof value.length === "number") {     // an array, or the list type Qt 6.12 hands out
            var list = [];
            for (var i = 0; i < value.length; i++) list.push(canon(value[i]));
            return list;
        }
        var out = {};
        Object.keys(value).sort().forEach(function (key) { out[key] = canon(value[key]); });
        return out;
    }
    function check(name, actual, expected) {
        if (JSON.stringify(canon(actual)) === JSON.stringify(canon(expected)))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }
    function find(item, name) {
        if (!item) return null;
        if (item.objectName === name) return item;
        // Everything declared under it, items and popups alike.
        const kids = item.data || item.children || [];
        for (let i = 0; i < kids.length; ++i) {
            const hit = find(kids[i], name);
            if (hit) return hit;
        }
        return null;
    }
    function row(key) {
        for (let i = 0; i < panel.listView.count; ++i) {
            const item = panel.listView.itemAtIndex(i);
            if (item && item.key === key) return item;
        }
        return null;
    }
    function button(key, name) {
        const r = row(key);
        return r ? find(r, name) : null;
    }
    function snapshot(apps) { feed.receive(JSON.stringify({type: "apps", seq: 1, apps: apps})); }
    function entry(text, over) {
        return Object.assign({text: text, enabled: true, isSeparator: false, hasChildren: false, buttonType: 0, checkState: 0,
                              triggered: function () { win.triggered.push(text); }}, over || {});
    }

    BackgroundAppsModel {
        id: feed
        testMode: true
        onCommandSent: command => win.sent.push(command)
        onLaunch: command => win.launched.push(command)
    }
    BackgroundAppsPanel {
        id: panel
        x: 20
        y: 20
        feed: feed
        shown: true
        onCloseRequested: animated => win.closes.push(animated)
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
        waitFor(s.until || function () { return true; }, 6000, s.name, s.verify);
    }
    function waitFor(condition, ms, name, verify) {
        poll.condition = condition;
        poll.verify = verify;
        poll.name = name;
        poll.left = ms;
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
                else if (verify) verify();
                win.next();
            }
        }
    }

    Component.onCompleted: {
        steps = [
            {name: "start", run: function () { feed.receive('{"type":"hello","version":1}'); snapshot([win.steam, win.docker]); },
             until: function () { return panel.listView.count === 2 && win.row("scope:steam") !== null && win.row("unit:docker.service") !== null; },
             verify: function () {
                 win.check("the rows follow the snapshot", [panel.listView.count, win.row("scope:steam").view.phase, win.row("scope:steam").view.subtitle],
                           [2, "idle", "No window · 1.0 GB"]);
                 win.check("an app with a desktop entry can be opened", win.button("scope:steam", "backgroundOpen").visible, true);
                 win.check("a service cannot", win.button("unit:docker.service", "backgroundOpen").visible, false);
                 win.check("an app is quit and a service stopped", [win.button("scope:steam", "backgroundQuit").text, win.button("unit:docker.service", "backgroundQuit").text],
                           ["Quit", "Stop"]);
                 win.check("nothing waits, so the clock rests", feed.clock.running, false);
             }},
            {name: "docker asks first", run: function () { win.button("unit:docker.service", "backgroundQuit").click(); },
             until: function () { return win.row("unit:docker.service").view.phase === "asking"; },
             verify: function () {
                 const r = win.row("unit:docker.service");
                 win.check("nothing is sent before the answer", win.sent, []);
                 win.check("the question is in the row", r.view.subtitle, "Stop Docker Engine? 2 running containers will stop.");
                 win.check("Cancel and Stop are offered, Quit is not", [win.button(r.key, "backgroundCancel").visible, win.button(r.key, "backgroundAccept").visible,
                           win.button(r.key, "backgroundQuit") === null || !win.button(r.key, "backgroundQuit").visible], [true, true, true]);
                 win.check("Stop reads Stop", win.button(r.key, "backgroundAccept").text, "Stop");
             }},
            {name: "cancel", run: function () { win.button("unit:docker.service", "backgroundCancel").click(); },
             until: function () { return win.row("unit:docker.service").view.phase === "idle"; },
             verify: function () { win.check("cancel sends nothing", win.sent, []); }},
            {name: "ask again", run: function () { win.button("unit:docker.service", "backgroundQuit").click(); },
             until: function () { return win.row("unit:docker.service").view.phase === "asking"; }},
            {name: "dismissing (Escape) takes the question back", run: function () { panel.dismiss(); },
             until: function () { return win.row("unit:docker.service").view.phase === "idle"; },
             verify: function () { win.check("the popover stays open and nothing is sent", [win.closes, win.sent], [[], []]); }},
            {name: "dismissing again closes the popover", run: function () { panel.dismiss(); },
             until: function () { return win.closes.length > 0; },
             verify: function () { win.check("it asks to fade out", win.closes, [true]); win.closes = []; }},
            {name: "ask a third time", run: function () { win.button("unit:docker.service", "backgroundQuit").click(); },
             until: function () { return win.row("unit:docker.service").view.phase === "asking"; }},
            {name: "stop", run: function () { win.button("unit:docker.service", "backgroundAccept").click(); },
             until: function () { return win.row("unit:docker.service").view.phase === "quitting"; },
             verify: function () {
                 win.check("stop asks the helper to quit the unit", win.sent, [{op: "quit", key: "unit:docker.service"}]);
                 win.check("the row says Stopping and waits", [win.row("unit:docker.service").view.subtitle, win.button("unit:docker.service", "backgroundQuit").busy],
                           ["Stopping…", true]);
                 win.check("the request is remembered", feed.requests["unit:docker.service"].via, "helper");
                 win.check("the clock ticks while it can still run out", feed.clock.running, true);
             }},
            {name: "docker leaves", run: function () {
                 snapshot([win.steam]);
                 // Its request ended in the same update: the row must not look idle again while it fades out.
                 const docker = win.row("unit:docker.service");
                 win.check("the row that left says Closed at once", [docker.gone, docker.view.phase, docker.view.subtitle], [true, "closed", "Closed"]);
                 win.check("and offers nothing", [win.button(docker.key, "backgroundQuit").visible, win.button(docker.key, "backgroundMore").visible,
                           win.button(docker.key, "backgroundAccept").visible], [false, false, false]);
             },
             until: function () { return panel.listView.count === 1; },
             verify: function () {
                 win.check("the row went", [panel.listView.count, win.row("scope:steam") !== null], [1, true]);
                 win.check("its request ended", feed.requests["unit:docker.service"], undefined);
                 win.check("and the clock rests", feed.clock.running, false);
             }},
            {name: "steam quits", run: function () { win.button("scope:steam", "backgroundQuit").click(); },
             until: function () { return win.row("scope:steam").view.phase === "quitting"; },
             verify: function () { win.check("steam goes straight to the helper", win.sent[1], {op: "quit", key: "scope:steam"}); }},
            {name: "steam hangs", run: function () {
                 feed.requests = {"scope:steam": {op: "quit", via: "helper", at: Date.now() - 11000}};
                 feed.now = Date.now();
             },
             until: function () { return win.row("scope:steam").view.phase === "stuck"; },
             verify: function () {
                 win.check("it says Still running", win.row("scope:steam").view.subtitle, "Still running");
                 win.check("it offers Force quit", [win.button("scope:steam", "backgroundForce") !== null, win.button("scope:steam", "backgroundForce").text], [true, "Force quit"]);
                 win.check("a request that is stuck needs no clock", feed.clock.running, false);
             }},
            {name: "force quit asks", run: function () { win.button("scope:steam", "backgroundForce").click(); },
             until: function () { return win.row("scope:steam").view.phase === "asking"; },
             verify: function () {
                 win.check("the question is in the row", win.row("scope:steam").view.subtitle, "Force quit Steam? Anything unsaved is lost.");
                 win.check("nothing more is sent yet", win.sent.length, 2);
             }},
            {name: "force quit", run: function () { win.button("scope:steam", "backgroundAccept").click(); },
             until: function () { return win.row("scope:steam").view.phase === "forcing"; },
             verify: function () {
                 win.check("the helper kills it", win.sent[2], {op: "force", key: "scope:steam"});
                 win.check("a new request is timed again", feed.clock.running, true);
             }},
            {name: "the helper refuses", run: function () {
                 feed.receive('{"type":"result","op":"force","key":"scope:steam","ok":false,"error":"It\'s part of the desktop","code":"protected"}');
             },
             until: function () { return win.row("scope:steam").view.error !== ""; },
             verify: function () {
                 const r = win.row("scope:steam");
                 win.check("the row shows why and can try again", [r.view.error, r.view.phase, win.button(r.key, "backgroundQuit").visible],
                           ["Couldn't force quit Steam. It's part of the desktop.", "idle", true]);
                 win.check("the notice is on screen", win.find(r, "backgroundError").visible, true);
             }},
            {name: "quit again", run: function () { win.button("scope:steam", "backgroundQuit").click(); },
             until: function () { return win.row("scope:steam").view.phase === "quitting"; },
             verify: function () { win.check("a new request clears the old refusal", [win.row("scope:steam").view.error, win.sent.length], ["", 4]); }},
            {name: "it had already closed", run: function () {
                 feed.receive('{"type":"result","op":"quit","key":"scope:steam","ok":false,"error":"It already closed","code":"gone"}');
             },
             until: function () { return win.row("scope:steam").view.phase === "idle"; },
             verify: function () { win.check("no excuse is made for an app that left", [win.row("scope:steam").view.error, feed.errors], ["", {}]); }},
            {name: "steam leaves", run: function () { snapshot([]); },
             until: function () { return panel.listView.count === 0; },
             verify: function () {
                 win.check("the empty state shows", win.find(panel, "backgroundEmpty").visible, true);
                 win.check("nothing asked the popover to close yet", win.closes.length, 0);
             }},
            {name: "the popover closes after a moment", run: function () {},
             until: function () { return win.closes.length > 0; },
             verify: function () { win.check("it fades out", win.closes[0], true); }},
            {name: "an app comes back", run: function () { snapshot([win.steam]); },
             until: function () { return panel.listView.count === 1 && win.row("scope:steam") !== null; },
             verify: function () { win.check("its row is there again, quiet", [win.row("scope:steam").view.phase, win.row("scope:steam").view.error], ["idle", ""]); }},
            {name: "open without a tray item", run: function () { win.button("scope:steam", "backgroundOpen").click(); },
             until: function () { return win.launched.length > 0; },
             verify: function () {
                 win.check("it starts the desktop entry as the launcher does", win.launched[0],
                           ["/home/xhr1s/.local/bin/desktop-commands", "--notify-errors", "open-app", "steam.desktop"]);
                 win.check("and the popover closes at once", win.closes[win.closes.length - 1], false);
             }},
            {name: "a tray item arrives", run: function () {
                 win.closes = [];
                 feed.testTray = [{id: "steam", title: "Steam", icon: "image://icon/steam_tray_mono", onlyMenu: false,
                                   activate: function () { win.activated++; }}];
                 feed.testMenus = {"scope:steam": [win.entry("Store"), win.entry("Library"), win.entry("", {isSeparator: true}),
                                                   win.entry("Friends", {hasChildren: true}), win.entry("Exit Steam")]};
             },
             until: function () { return feed.hasTray("scope:steam"); },
             verify: function () { win.check("the item belongs to Steam", [feed.quitEntry("scope:steam").text, Object.keys(feed.trayByKey)], ["Exit Steam", ["scope:steam"]]); }},
            {name: "open with a tray item", run: function () { win.button("scope:steam", "backgroundOpen").click(); },
             until: function () { return win.launched.length > 1; },
             verify: function () {
                 // Steam's real item is an Ayatana AppIndicator: it has no Activate, so the desktop entry goes first.
                 win.check("it still starts the desktop entry, not the tray item", [win.launched.length, win.activated], [2, 0]);
                 win.check("the launcher's command", win.launched[1],
                           ["/home/xhr1s/.local/bin/desktop-commands", "--notify-errors", "open-app", "steam.desktop"]);
                 win.check("and the popover closes", win.closes[0], false);
             }},
            {name: "an app without a desktop entry", run: function () { snapshot([Object.assign({}, win.steam, {desktop: "", open: null})]); },
             until: function () { return win.row("scope:steam") !== null && win.row("scope:steam").app.desktop === ""; },
             verify: function () { win.check("its tray item can still open it", win.button("scope:steam", "backgroundOpen").visible, true); }},
            {name: "open through the tray", run: function () { win.button("scope:steam", "backgroundOpen").click(); },
             until: function () { return win.activated > 0; },
             verify: function () {
                 win.check("it activates the tray item", [win.activated, win.launched.length], [1, 2]);
                 win.check("and the popover closes", win.closes[1], false);
             }},
            {name: "the desktop entry is back", run: function () { snapshot([win.steam]); },
             until: function () { return win.row("scope:steam") !== null && win.row("scope:steam").app.desktop === "steam.desktop"; }},
            {name: "quit through the tray", run: function () { win.button("scope:steam", "backgroundQuit").click(); },
             until: function () { return win.row("scope:steam").view.phase === "quitting"; },
             verify: function () {
                 win.check("the app's own Exit entry is triggered", win.triggered, ["Exit Steam"]);
                 win.check("the helper is not asked", win.sent.length, 4);
                 win.check("it waits like any quit", feed.requests["scope:steam"].via, "tray");
             }},
            {name: "the more menu", run: function () { win.row("scope:steam").runMenu(); },
             until: function () { return win.find(win.row("scope:steam"), "backgroundMenu") && win.find(win.row("scope:steam"), "backgroundMenu").visible; },
             verify: function () {
                 const menu = win.find(win.row("scope:steam"), "backgroundMenu");
                 const texts = [];
                 for (let i = 0; i < menu.count; ++i) {
                     const item = menu.itemAt(i);
                     texts.push(item && item.text !== undefined ? item.text : "-");
                 }
                 win.check("it lists the tray's entries, not Exit, then ours", texts, ["Store", "Library", "-", "Show in Task Manager"]);
                 win.check("an open menu lets input through the whole window", panel.menuOpen, true);
                 menu.itemAt(0).triggered();
             }},
            {name: "a tray entry", run: function () {},
             until: function () { return win.triggered.length > 1; },
             verify: function () {
                 win.check("it triggers the app's entry", win.triggered[1], "Store");
                 win.check("and closes the popover", win.closes[win.closes.length - 1], false);
             }},
            {name: "show in the task manager", run: function () {
                 const menu = win.find(win.row("scope:steam"), "backgroundMenu");
                 menu.itemAt(menu.count - 1).triggered();
             },
             until: function () { return win.launched.length > 2; },
             verify: function () { win.check("it runs desktop-taskmanager on the Apps page", win.launched[2], ["/home/xhr1s/.local/bin/desktop-taskmanager", "--page", "apps"]); }},
            {name: "the footer link", run: function () { win.find(panel, "backgroundTaskManager").click(); },
             until: function () { return win.launched.length > 3; },
             verify: function () { win.check("it runs the window as it is", win.launched[3], ["/home/xhr1s/.local/bin/desktop-taskmanager"]); }},
            {name: "steam runs a game", run: function () {
                 feed.requests = {};
                 feed.testTray = [];
                 feed.testMenus = {};
                 win.closes = [];
                 win.sentBefore = win.sent.length;
                 snapshot([Object.assign({}, win.steam, {games: ["Warframe"], subtitle: "Running Warframe · 1.0 GB"})]);
             },
             until: function () { return win.row("scope:steam") !== null && win.row("scope:steam").view.subtitle === "Running Warframe · 1.0 GB"; },
             verify: function () { win.check("the row names the game", [win.row("scope:steam").view.phase, win.row("scope:steam").app.games], ["idle", ["Warframe"]]); }},
            {name: "quitting it asks first", run: function () { win.button("scope:steam", "backgroundQuit").click(); },
             until: function () { return win.row("scope:steam").view.phase === "asking"; },
             verify: function () {
                 win.check("the question names the game", win.row("scope:steam").view.subtitle, "Quit Steam? Warframe is running and may close.");
                 win.check("nothing is sent before the answer", win.sent.length, win.sentBefore);
                 win.check("Cancel and Quit are offered", [win.button("scope:steam", "backgroundCancel").text, win.button("scope:steam", "backgroundAccept").text], ["Cancel", "Quit"]);
             }},
            {name: "escape takes it back and the row keeps the focus", run: function () {
                 win.button("scope:steam", "backgroundCancel").forceActiveFocus();
                 panel.dismiss();
             },
             until: function () { return win.row("scope:steam").view.phase === "idle" && win.button("scope:steam", "backgroundQuit").activeFocus; },
             verify: function () { win.check("nothing is sent and the popover stays", [win.sent.length, win.closes.length], [win.sentBefore, 0]); }},
            {name: "ask again and quit", run: function () { win.button("scope:steam", "backgroundQuit").click(); },
             until: function () { return win.row("scope:steam").view.phase === "asking"; },
             verify: function () { win.button("scope:steam", "backgroundAccept").click(); }},
            {name: "the helper is asked", run: function () {},
             until: function () { return win.row("scope:steam").view.phase === "quitting"; },
             verify: function () { win.check("it quits Steam, games and all", win.sent[win.sentBefore], {op: "quit", key: "scope:steam"}); }}
        ];
        next();
    }
    Timer { interval: 80000; running: true; onTriggered: { console.log("FAIL the scenario did not finish"); Qt.exit(2); } }
}
