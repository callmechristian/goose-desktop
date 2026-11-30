import QtQuick
import QtQuick.Controls
import "goose-style"

// For tests/test_background_apps_integration.py (the shell's own files are copied beside it): the real model, with its
// helper process and its tray, and the popover's card, in front of the real desktop-background-apps code (on a fake machine,
// tests/fixtures/background_apps_real_helper.py). Nothing here is a stand-in for the protocol: the snapshots, the results and
// the errors are what background.py prints, and the commands are what the model writes. Buttons are clicked as a person
// would; the fake machine is steered with {"op":"sim"} commands. Logs PASS and FAIL lines, then ALL PASSED or FAILED n.
ApplicationWindow {
    id: win
    visible: true
    width: 520
    height: 520
    color: "#101214"

    property int failures: 0
    property var closes: []
    property var launched: []
    property double since: 0

    readonly property string bitwarden: "scope:app-Hyprland-bitwarden-1111.scope"
    readonly property string steam: "scope:app-Hyprland-desktop\\x2dcommands-13863e01.scope"
    readonly property string docker: "svc:docker.service"
    readonly property string ollama: "svc:ollama.service"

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
    function names() { return feed.apps.map(app => app.name); }
    function has(key) { return feed.apps.some(app => app.key === key); }
    function sim(command) { feed.send(Object.assign({op: "sim"}, command)); }

    BackgroundAppsModel {
        id: feed
        helper: "FAKE_HELPER"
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

    // Steps run one after the other; each waits for its condition (at most 12 s) before the next.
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
        waitFor(s.until || function () { return true; }, 12000, s.name, s.verify);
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
                else if (verify) {
                    try { verify(); } catch (e) { win.failures++; console.log("FAIL " + name + ": " + e); }
                }
                win.next();
            }
        }
    }

    Component.onCompleted: {
        steps = [
            {name: "the helper starts and lists what runs", run: function () {},
             until: function () { return feed.connected && feed.apps.length === 4 && win.row(win.steam) !== null && win.row(win.docker) !== null; },
             verify: function () {
                 check("the model heard the helper, and it has not died", [feed.connected, feed.failures], [true, 0]);
                 check("apps first, then services, each by name", names(), ["Bitwarden", "Steam", "Docker Engine", "Ollama"]);
                 check("their glyphs", feed.apps.map(app => app.icon), ["bitwarden", "steam", "box", "brain"]);
                 check("kind, quit recipe and open", feed.apps.map(app => [app.kind, app.quit, app.open]),
                       [["app", "terminate", "desktop"], ["app", "steam", "desktop"], ["service", "unit", ""], ["service", "unit", ""]]);
                 check("the desktop entries", feed.apps.map(app => app.desktop), ["bitwarden.desktop", "steam.desktop", "", ""]);
                 check("what a tray item may call itself", feed.apps.map(app => app.trayHint),
                       [["bitwarden"], ["steam"], ["docker", "dockerd", "docker engine"], ["ollama"]]);
                 check("the helper's own words under each name", feed.apps.map(app => app.subtitle),
                       ["No window · 7.0 MB", "No window · 14 MB", "2 containers running · 11 MB", "Running · 3.5 MB"]);
                 check("the process counts and the container count", [feed.apps.map(app => app.procs), feed.apps[2].containers, feed.apps[3].containers],
                       [[2, 4, 3, 1], 2, -1]);
                 check("the rows say the same", [win.row(win.steam).view.subtitle, win.row(win.docker).view.subtitle],
                       ["No window · 14 MB", "2 containers running · 11 MB"]);
                 check("an app can be opened, a service cannot", [win.button(win.steam, "backgroundOpen").visible, win.button(win.docker, "backgroundOpen").visible],
                       [true, false]);
                 win.since = Date.now();
             }},
            {name: "it stays quiet", run: function () {},
             until: function () { return Date.now() - win.since > 2500; },
             verify: function () { check("no restart, no change", [feed.failures, feed.apps.length], [0, 4]); }},
            {name: "the popover opens: a refresh counts the containers afresh",
             run: function () { win.sim({do: "containers", n: 3}); feed.refresh(); },
             until: function () { return feed.apps.length === 4 && feed.apps[2].containers === 3; },
             verify: function () {
                 check("Docker's row says 3 now, though the count is only read every 10 s", win.row(win.docker).view.subtitle, "3 containers running · 11 MB");
             }},
            {name: "docker asks first", run: function () { win.button(win.docker, "backgroundQuit").click(); },
             until: function () { return win.row(win.docker).view.phase === "asking"; },
             verify: function () {
                 check("the question has the helper's count", win.row(win.docker).view.subtitle, "Stop Docker Engine? 3 running containers will stop.");
                 win.button(win.docker, "backgroundAccept").click();
             }},
            {name: "stop: the unit goes, and so does its row", run: function () {},
             until: function () { return !win.has(win.docker); },
             verify: function () {
                 check("the others stay", win.names(), ["Bitwarden", "Steam", "Ollama"]);
                 check("the request ended with the app", feed.requests[win.docker], undefined);
                 check("and no error was left", feed.errors, {});
             }},
            {name: "steam starts a game", run: function () { win.sim({do: "game", name: "Warframe"}); feed.refresh(); },
             until: function () { return feed.apps.some(app => app.key === win.steam && app.games.length > 0); },
             verify: function () {
                 const app = feed.apps.find(app => app.key === win.steam);
                 check("the helper names the game", [app.games, app.subtitle], [["Warframe"], "Running Warframe · 14 MB"]);
                 check("the row says so", win.row(win.steam).view.subtitle, "Running Warframe · 14 MB");
             }},
            {name: "quitting steam asks first", run: function () { win.button(win.steam, "backgroundQuit").click(); },
             until: function () { return win.row(win.steam).view.phase === "asking"; },
             verify: function () {
                 check("the question names the game", win.row(win.steam).view.subtitle, "Quit Steam? Warframe is running and may close.");
                 check("nothing was asked of the helper yet", feed.requests[win.steam], undefined);
                 win.button(win.steam, "backgroundCancel").click();
             }},
            {name: "cancelled", run: function () {},
             until: function () { return win.row(win.steam).view.phase === "idle"; },
             verify: function () { check("Steam runs on", [win.has(win.steam), feed.requests[win.steam]], [true, undefined]); }},
            {name: "steam is quit through its recipe", run: function () { win.button(win.steam, "backgroundQuit").click(); },
             until: function () { return win.row(win.steam).view.phase === "asking"; },
             verify: function () { win.button(win.steam, "backgroundAccept").click(); }},
            {name: "steam goes", run: function () {},
             until: function () { return !win.has(win.steam); },
             verify: function () {
                 check("the others stay", win.names(), ["Bitwarden", "Ollama"]);
                 check("its request ended with it", [feed.requests[win.steam], feed.errors[win.steam]], [undefined, undefined]);
             }},
            {name: "the system refuses to stop ollama", run: function () { win.button(win.ollama, "backgroundQuit").click(); },
             until: function () { return feed.errors[win.ollama] !== undefined; },
             verify: function () {
                 check("the sentence the row shows", feed.errors[win.ollama], "Couldn't stop Ollama. The system refused.");
                 check("the request is over and the app is still listed", [feed.requests[win.ollama], win.has(win.ollama)], [undefined, true]);
                 check("the notice is on screen", [win.row(win.ollama).view.phase, win.find(win.row(win.ollama), "backgroundError").visible], ["idle", true]);
             }},
            {name: "bitwarden ignores the request", run: function () {
                 win.sim({do: "stubborn", app: "bitwarden"});
                 win.button(win.bitwarden, "backgroundQuit").click();
             },
             until: function () { return win.row(win.bitwarden).view.phase === "quitting"; },
             verify: function () {
                 check("it says Quitting", win.row(win.bitwarden).view.subtitle, "Quitting…");
                 win.since = Date.now();
             }},
            {name: "it is still there a while later", run: function () {},
             until: function () { return Date.now() - win.since > 1800; },
             verify: function () {
                 check("still listed, still waiting", [win.has(win.bitwarden), feed.requests[win.bitwarden].op], [true, "quit"]);
                 const waited = {};
                 waited[win.bitwarden] = {op: "quit", via: "helper", at: Date.now() - 11000};
                 feed.requests = waited;
                 feed.now = Date.now();
             }},
            {name: "after ten seconds it offers Force quit", run: function () {},
             until: function () { return win.row(win.bitwarden).view.phase === "stuck"; },
             verify: function () {
                 check("it says Still running", win.row(win.bitwarden).view.subtitle, "Still running");
                 win.button(win.bitwarden, "backgroundForce").click();
             }},
            {name: "force quit asks", run: function () {},
             until: function () { return win.row(win.bitwarden).view.phase === "asking"; },
             verify: function () {
                 check("the question", win.row(win.bitwarden).view.subtitle, "Force quit Bitwarden? Anything unsaved is lost.");
                 win.button(win.bitwarden, "backgroundAccept").click();
             }},
            {name: "the helper kills every member", run: function () {},
             until: function () { return !win.has(win.bitwarden); },
             verify: function () { check("only ollama is left", win.names(), ["Ollama"]); }},
            {name: "an app that closed before the click", run: function () {
                 win.sim({do: "vanish", app: "ollama"});
                 feed.quit(win.ollama, false);
             },
             until: function () { return feed.apps.length === 0 && panel.empty; },
             verify: function () {
                 check("no excuse is made for an app that left", [feed.errors, feed.requests], [{}, {}]);
                 check("the card says nothing runs", win.find(panel, "backgroundEmpty").visible, true);
             }},
            {name: "the popover closes after a moment", run: function () {},
             until: function () { return win.closes.length > 0; },
             verify: function () { check("it fades out", win.closes[0], true); check("the helper is the one that started", feed.failures, 0); }}
        ];
        next();
    }
    Timer { interval: 100000; running: true; onTriggered: { console.log("FAIL the scenario did not finish"); Qt.exit(2); } }
}
