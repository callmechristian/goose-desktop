pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.SystemTray
import "BackgroundApps.js" as Apps

// The apps that keep running without a window (Steam after its last window closed, Docker's
// engine), as the dock's slot and its popover show them. Exactly one shared instance under
// ShellRoot. The apps come from desktop-background-apps, one long-running helper that reads JSON
// command lines on stdin and prints one when the list changes (hello, apps, result); closing its
// stdin ends it, so it dies with the shell. It restarts after a crash with a growing wait.
//
// This process is also the session's tray host: the first use of SystemTray makes it the
// StatusNotifierWatcher, so Steam, Discord and the rest have somewhere to put their icon. A tray
// item only enriches an app the helper listed (BackgroundApps.js matches them by id, title and
// icon name against the app's `tray_hint`); an unmatched item is never shown. A matched item gives
// the app the "..." menu (its own menu entries), the neatest Quit (its own "Quit" or "Exit" entry)
// and, for an app without a desktop entry, Open (activate).
//
// Quitting, in order: the app's own tray entry, then the helper (an app's recipe, `systemctl
// --user stop` for a service, SIGTERM to the group's roots), after the question the row asks when
// that would end something (a Docker's containers, the games a Steam runs). A request that is out
// shows "Quitting..." ("Stopping..." for a service); after STUCK_MS the row offers Force quit, which
// only the helper can do.
// Nothing here polls: the helper pushes, and one 1 s timer runs only while a request is within its first STUCK_MS.
QtObject {
    id: bg
    property bool testMode: false           // no helper and no tray: a fixture feeds receive(), testTray and testMenus
    property string helper: "/home/xhr1s/.local/bin/desktop-background-apps"

    // The apps, in the order they first showed (see BackgroundApps.js).
    property var apps: []
    readonly property int count: apps.length
    property bool connected: false          // the helper of this run has said something
    property int failures: 0                // restarts in a row, reset by a run that lasted stableMs
    property double startedAt: 0
    readonly property int stableMs: 30000
    readonly property int staleMs: 30000    // how long a list outlives a helper that is gone
    readonly property var backoff: [1000, 3000, 10000, 30000]

    // key -> {op: "quit" | "force", via: "tray" | "helper", at}: a quit that was sent. A request
    // ends when its app leaves the snapshot or is refused.
    property var requests: ({})
    // key -> the sentence a refused request left, until the next request on that app (or until
    // the popover closes).
    property var errors: ({})
    property double now: Date.now()
    readonly property var stuck: Apps.stuckKeys(requests, now)

    // Tray items by app key. testTray stands in for SystemTray.items in a fixture: each item is
    // {id, title, icon, onlyMenu, activate()}, and testMenus {key: [entries]} stands in for their menus.
    property var testTray: []
    property var testMenus: ({})
    readonly property var trayItems: testMode ? testTray : SystemTray.items.values
    readonly property var trayByKey: {
        const items = trayItems;
        const assigned = Apps.assignTray(apps, items.map(item => ({id: item.id, title: item.title, icon: item.icon})));
        const out = {};
        for (const key of Object.keys(assigned))
            out[key] = items[assigned[key]];
        return out;
    }
    // The pairs {key, item} that have a tray menu to load; it changes only when a pair does,
    // never because a snapshot only changed a figure.
    property var matched: []
    onTrayByKeyChanged: {
        const next = Object.keys(trayByKey).map(key => ({key: key, item: trayByKey[key]}));
        if (next.length !== matched.length || next.some((pair, i) => pair.key !== matched[i].key || pair.item !== matched[i].item))
            matched = next;
    }
    // key -> the entries of the matched item's menu, as they load (QsMenuOpener asks the app).
    property var loadedMenus: ({})
    readonly property var menus: testMode ? testMenus : loadedMenus

    signal launch(list<string> command)
    signal commandSent(var command)         // a command went to the helper (a fixture records them)

    property IpcHandler inspection: IpcHandler {
        target: "desktopBackgroundApps"
        enabled: !bg.testMode
        function status(): string {
            return JSON.stringify({connected: bg.connected, failures: bg.failures,
                apps: bg.apps.map(app => ({key: app.key, name: app.name, tray: bg.trayByKey[app.key] !== undefined})),
                requests: bg.requests, errors: bg.errors, trayItems: bg.trayItems.map(item => item.id)});
        }
    }

    // ---- The helper

    function receive(line): void {
        let value;
        try { value = JSON.parse(line); } catch (_) { return; }
        if (!value || typeof value !== "object")
            return;
        connected = true;
        if (value.type === "apps")
            receiveApps(Apps.sanitizeSnapshot(value));
        else if (value.type === "result")
            receiveResult(Apps.sanitizeResult(value));
    }
    function receiveApps(snapshot): void {
        if (!snapshot)
            return;
        const ordered = Apps.orderApps(apps.map(app => app.key), snapshot.apps);
        if (!Apps.sameApps(ordered, apps))
            apps = ordered;
        // A request ends when its app is gone.
        requests = Apps.keep(requests, ordered);
        errors = Apps.keep(errors, ordered);
    }
    // A refused request ends its wait and says why; one that went through waits for the app to go.
    // An app that had already closed needs no excuse: its row goes with the next snapshot.
    function receiveResult(result): void {
        const app = result ? find(result.key) : null;
        if (!app || result.ok)
            return;
        requests = Apps.without(requests, app.key);
        if (result.code !== "gone")
            fail(app, Apps.failure(result, app));
    }
    function send(command): bool {
        if (!bg.testMode) {
            if (!bg.process.running || !bg.process.stdinEnabled)
                return false;
            try { bg.process.write(JSON.stringify(command) + "\n"); } catch (_) { return false; }
        }
        commandSent(command);
        return true;
    }
    // The list stays fresh by itself; the memory figures move on a refresh, which the popover asks for as it opens.
    function refresh(): void { send({op: "refresh"}); }

    property Process process: Process {
        command: [bg.helper]
        stdinEnabled: true
        stdout: SplitParser { onRead: data => bg.receive(data) }
        // Diagnostics only; never shown raw.
        stderr: SplitParser { onRead: data => {} }
        onStarted: bg.startedAt = Date.now()
    }
    // (A Connections, so qmllint needs no type for exited's status.)
    property Connections exits: Connections {
        target: bg.process
        function onExited() {
            bg.connected = false;
            if (bg.startedAt > 0 && Date.now() - bg.startedAt >= bg.stableMs)
                bg.failures = 0;
        }
    }
    Component.onCompleted: if (!testMode) bg.process.running = true
    // Quick retries after a crash, then a long wait while the helper keeps failing.
    property Timer reconnect: Timer {
        interval: bg.backoff[Math.min(bg.failures, bg.backoff.length - 1)]
        repeat: true
        running: !bg.testMode && !bg.process.running
        onTriggered: {
            bg.failures = Math.min(bg.failures + 1, 100);
            bg.process.running = true;
        }
    }
    // A list from a helper that never came back is not to be trusted: the slot goes.
    property Timer stale: Timer {
        interval: bg.staleMs
        running: !bg.testMode && !bg.connected && bg.apps.length > 0
        onTriggered: {
            bg.apps = [];
            bg.requests = {};
            bg.errors = {};
        }
    }
    // The clock the stuck test reads; it ticks only while a request still has time to run out (once every
    // request that is out is stuck, `now` can't change what is shown).
    property Timer clock: Timer {
        interval: 1000
        repeat: true
        running: Object.keys(bg.requests).some(key => bg.stuck[key] !== true)
        onTriggered: bg.now = Date.now()
    }

    // ---- Tray menus: one QsMenuOpener per matched item loads its entries.

    property Instantiator openers: Instantiator {
        model: bg.testMode ? [] : bg.matched
        delegate: QtObject {
            id: loader
            required property var modelData
            property QsMenuOpener opener: QsMenuOpener {
                menu: loader.modelData.item.hasMenu ? loader.modelData.item.menu : null
            }
            readonly property var entries: opener.children ? opener.children.values : []
            onEntriesChanged: bg.setMenu(loader.modelData.key, entries)
            Component.onCompleted: bg.setMenu(loader.modelData.key, entries)
            Component.onDestruction: bg.setMenu(loader.modelData.key, null)
        }
    }
    function setMenu(key, entries): void {
        const next = Object.assign({}, loadedMenus);
        if (entries === null)
            delete next[key];
        else
            next[key] = entries;
        loadedMenus = next;
    }

    // ---- What a row asks

    function find(key): var {
        return apps.find(app => app.key === key) || null;
    }
    function trayFor(key): var {
        return trayByKey[key] || null;
    }
    // Open can bring the app back through its tray item, unless that item only offers a menu.
    function hasTray(key): bool {
        const item = trayFor(key);
        return item !== null && item.onlyMenu !== true;
    }
    function menuEntries(key): var {
        return menus[key] || [];
    }
    function quitEntry(key): var {
        return Apps.quitEntry(menuEntries(key));
    }
    // A request is out and has not yet waited too long.
    function waiting(key): bool {
        return requests[key] !== undefined && stuck[key] !== true;
    }

    function fail(app, text): void {
        const next = Object.assign({}, errors);
        next[app.key] = text;
        errors = next;
    }
    function clearErrors(): void {
        if (Object.keys(errors).length > 0)
            errors = {};
    }
    function begin(key, op, via): void {
        now = Date.now();
        requests = Apps.begin(requests, key, op, via, now);
        errors = Apps.without(errors, key);
    }

    // Quit. Returns "ask" when the app wants a question answered first (the row asks it, then
    // calls this again with `asked`); otherwise the way it went: "tray" or "helper"; "" when
    // nothing was sent (the app left, a request is still out, or the helper is not there).
    function quit(key, asked): string {
        const app = find(key);
        if (!app || waiting(key))
            return "";
        const entry = quitEntry(key);
        const route = Apps.quitRoute(app, entry !== null, asked === true);
        if (route === "ask")
            return "ask";
        if (route === "tray") {
            begin(key, "quit", "tray");
            entry.triggered();
            return "tray";
        }
        if (!send({op: "quit", key: key})) {
            fail(app, Apps.NOT_RUNNING);
            return "";
        }
        begin(key, "quit", "helper");
        return "helper";
    }
    // Force quit, always through the helper (it kills every member, or the unit).
    function force(key): void {
        const app = find(key);
        if (!app || waiting(key))
            return;
        if (!send({op: "force", key: key})) {
            fail(app, Apps.NOT_RUNNING);
            return;
        }
        begin(key, "force", "helper");
    }
    // Open: the desktop entry, started the way the launcher starts an app; a running app answers it
    // with its window (Steam, Electron apps). The tray item's activate is only for an app without
    // one: an item can lack Activate and not say so. Steam's is an Ayatana AppIndicator, which has
    // no Activate method and no ItemIsMenu, so activating it did nothing.
    function open(key): string {
        const app = find(key);
        if (!app)
            return "";
        const command = Apps.openCommand(app);
        if (command !== null) {
            launch(command);
            return "desktop";
        }
        if (hasTray(key)) {
            trayFor(key).activate();
            return "tray";
        }
        return "";
    }
    // The Task Manager, on the page where `app` is (or just its window with no app).
    function showTaskManager(app): void {
        launch(Apps.taskManagerCommand(app || null));
    }
}
