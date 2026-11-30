pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import "GaggleBeads.js" as Beads

// Messenger's open conversations for the dock's bubbles: one instance in shell.qml, shared by every
// screen's dock. A bubble stays until the user closes it (close, closeAll). docs/messenger-beads.md has the whole picture.
//
// It asks Messenger's core with one parked request (GET /v1/beads?wait=25&etag=<rev>, a long poll): the core
// answers as soon as the list changes (a message, a read, a reaction, a bead opened or closed) and
// otherwise after 25 s, so an update arrives within a second and an idle shell costs one request every
// 25 s. It never opens /v1/events: an event-stream client counts as the app being in use and would silence
// Messenger's notifications. With no core there is no request at all: api.json (GOOSE_GAGGLE_API_FILE, else
// ~/.local/share/gaggle/api.json) is the core's own sign that it runs; it is removed when the core stops,
// and read again every 20 s while it is missing. A core that refuses (it crashed and left the file) is asked
// again after 2, 5, 15, then 30 s, and its beads are gone meanwhile.
//
// A click on a bubble (or a row of the "+N" list) is Pop out: it asks the core for the conversation in a window of its own (POST
// /v1/ui/open with popout true: the core starts the app when it is closed and holds the request for a tray-hidden one), then brings
// that window forward the way a notification click does: the click happens on the shell's layer surface, so the app has no
// activation token and Hyprland would ignore its own set_focus. The shell waits (up to popoutWatchMs, the app may have to start and
// sync) for the window titled gaggle-popout:<key> and never brings the main window forward in its place. "Open in Messenger" in the
// menu is the plain open (open(): the conversation in the main window), which keeps looking every 250 ms for 5 s while Messenger has no window.
//
// The right-click menu's other actions (phase 20) go the same way, each one request: Mark as read is
// POST /v1/chats/{id}/read for each chat with something unread, the snoozes are POST /v1/snooze, the bell is PATCH /v1/chats/{id}
// {quiet}, and Close other bubbles is POST /v1/beads/close {except: key}. None of them opens the chat but a click (Pop out) and Open in Messenger.
//
// Nothing here logs: the names and the message words are only in `items`.
Item {
    id: model
    // The beads in the order the dock shows (GaggleBeads.reorder), as GaggleBeads.normalizeList makes them; replaced
    // only when the core's list changed.
    property var items: []
    property string rev: ""
    // The core's list in the core's order, and what each bead was when it last moved to the front (reorder).
    property var latest: []
    property var meta: ({})
    // The strips (one for each screen's dock) and the "+N" list hold the order while the pointer is on them: nothing
    // moves under it. holds counts them; the beads that moved up take their places when the last hold goes.
    property int holds: 0
    readonly property bool held: holds > 0
    onHeldChanged: if (!held) model.arrange()
    // The core answered the last request.
    property bool connected: false
    // Tests hand the list in with receive() and nothing is asked or watched.
    property bool testMode: false
    // The menu's actions work: a core answers (a test model says so itself, with `testReachable`).
    property bool testReachable: true
    readonly property bool reachable: testMode ? testReachable : (api !== null && connected)
    readonly property string apiPath: Quickshell.env("GOOSE_GAGGLE_API_FILE")
        || (Quickshell.env("HOME") ? Quickshell.env("HOME") + "/.local/share/gaggle/api.json" : "")
    property var api: null
    // The shell's windows (Hyprland.toplevels.values), for the click's focus.
    property var windows: []
    // The poll's pace, shortened by tests.
    property var backoff: [2000, 5000, 15000, 30000]
    property int missingMs: 20000
    property int notFoundMs: 60000
    property int watchMs: 5000
    property int popoutWatchMs: 15000        // a pop-out of a closed Gaggle waits for the app to start, sync and map the window
    property int watchStepMs: 250

    signal focusWindowRequested(var window)
    signal refreshWindowsRequested()
    // For tests and the doc: what the model asked, without the words in it ("poll", "open", "reload").
    signal asked(string what)

    property var handle: null
    property int failures: 0
    property bool authRetried: false
    property real askedAt: 0
    property var watching: null

    function receive(body): void {
        model.latest = Beads.normalizeList(body, model.api);
        model.rev = body && typeof body.rev === "string" ? body.rev : "";
        model.arrange();
    }
    function arrange(): void {
        const placed = Beads.reorder(model.items.map(item => item.key), model.meta, model.latest, model.held);
        model.meta = placed.meta;
        model.items = placed.items;
    }
    function clear(): void {
        model.latest = [];
        model.meta = ({});
        if (model.items.length > 0)
            model.items = [];
        model.rev = "";
    }

    // ---- The long poll
    function poll(): void {
        if (model.testMode || model.api === null || model.handle !== null)
            return;
        model.askedAt = Date.now();
        model.asked("poll");
        model.handle = Beads.request(model.api, "GET", Beads.pollPath(model.rev), null, model.answered);
        deadman.restart();
    }
    function answered(result): void {
        deadman.stop();
        model.handle = null;
        if (model.api === null)
            return;
        if (result.status === 200 && result.json && Array.isArray(result.json.items)) {
            model.failures = 0;
            model.authRetried = false;
            model.connected = true;
            const rev = typeof result.json.rev === "string" ? result.json.rev : "";
            const unchanged = rev !== "" && rev === model.rev;
            if (!unchanged)
                model.receive(result.json);
            // An answer at once with nothing new is not worth a hot loop.
            retry.interval = unchanged && Date.now() - model.askedAt < 1000 ? 1000 : 0;
            retry.restart();
        } else if (result.status === 401 && !model.authRetried) {
            // The core restarted with a new token: read api.json again, once.
            model.authRetried = true;
            apiFile.reload();
        } else if (result.status === 404) {
            // A core from before the beads: nothing to show, and nothing to ask often.
            model.connected = false;
            model.clear();
            retry.interval = model.notFoundMs;
            retry.restart();
        } else {
            model.connected = false;
            model.clear();
            retry.interval = model.backoff[Math.min(model.failures, model.backoff.length - 1)];
            model.failures++;
            retry.restart();
        }
    }
    function stopPolling(): void {
        retry.stop();
        deadman.stop();
        if (model.handle !== null) {
            const handle = model.handle;
            model.handle = null;
            handle.abort();
        }
    }
    // Starts over on a new connection (the first one, or a core that restarted).
    function reconnect(): void {
        model.stopPolling();
        model.failures = 0;
        model.rev = "";
        retry.interval = 0;
        retry.restart();
    }
    Timer {
        id: retry
        onTriggered: model.poll()
    }
    // QML's XMLHttpRequest has no timeout: a parked request that is not answered in 40 s is dropped and asked again.
    Timer {
        id: deadman
        interval: Beads.DEADMAN_MS
        onTriggered: {
            if (model.handle !== null)
                model.handle.fail();
        }
    }

    // ---- api.json
    FileView {
        id: apiFile
        path: model.testMode ? "" : model.apiPath
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            const next = Beads.parseApi(text());
            const changed = !Beads.sameApi(next, model.api);
            model.api = next;
            if (next === null) {
                model.stopPolling();
                model.connected = false;
                model.clear();
            } else if (changed || model.handle === null) {
                model.reconnect();
            }
        }
        onLoadFailed: {
            model.api = null;
            model.stopPolling();
            model.connected = false;
            model.clear();
        }
    }
    // While there is no api.json (Messenger's core is not running) the file is looked at now and then, and nothing else happens.
    Timer {
        interval: model.missingMs
        repeat: true
        running: !model.testMode && model.api === null && model.apiPath !== ""
        onTriggered: apiFile.reload()
    }
    // Windows come and go, but the model needs them only for a click.
    Component.onDestruction: model.stopPolling()

    // ---- Closing (only the user closes a bubble: a click on its x, a middle click, or "Close all")
    // For tests: the last body asked of the core (a test model asks nobody).
    property var lastClose: null
    function close(item): void {
        const body = Beads.closeBody(item);
        if (body !== null)
            model.sendClose(body);
    }
    function closeAll(): void { model.sendClose(Beads.closeAllBody()); }
    // The bubble goes when the core says so: its answer is the new list, which replaces ours at once. With no core, or an
    // answer that is an error, nothing changes (the bubble stays and the click can be made again); nothing is retried.
    function sendClose(body, failed): void {
        model.lastClose = body;
        model.asked("close");
        if (model.testMode || model.api === null)
            return;
        Beads.request(model.api, "POST", Beads.CLOSE_PATH, body, result => {
            if (result.status === 200 && result.json && Array.isArray(result.json.items))
                model.receive(result.json);
            else if (result.status === 401)
                apiFile.reload();
            else if (failed)
                failed(result.status);
        });
    }
    // "Close other bubbles": one call with {except: key}. A core from before the menu answers 400 to it; then the others are closed one
    // by one (each answer is the new list).
    function closeOthers(item): void {
        const body = Beads.closeOthersBody(item);
        if (body === null)
            return;
        const others = model.items.filter(other => other.key !== item.key);
        model.sendClose(body, status => {
            if (status === 400)
                others.forEach(other => model.close(other));
        });
    }

    // ---- The menu's other actions
    // For tests: every request the menu's actions made, in order, as {method, path, body} (kept only by a test model, which sends nobody).
    property var sent: []
    // Sends one request of the menu. A refusal changes nothing here (the list comes from the core's own answer to the long poll).
    function act(what, method, path, body): void {
        if (model.testMode)
            model.sent = model.sent.concat([{method: method, path: path, body: body}]);
        model.asked(what);
        if (model.testMode || model.api === null)
            return;
        Beads.request(model.api, method, path, body, result => {
            if (result.status === 401)
                apiFile.reload();
        });
    }
    // Pop out (a click on a bubble): the conversation in a window of its own. The shell waits for that window (not for the main one) and brings it forward.
    function popOut(item): void {
        const body = Beads.popoutBody(item);
        if (body === null)
            return;
        model.act("popout", "POST", "/v1/ui/open", body);
        model.bringForward(item.key, true);
    }
    // Mark as read: the chats the bubble covers, as the app reads them (receipts go out as for any read).
    function markRead(item): void {
        Beads.readTargets(item).forEach(id => model.act("read", "POST", Beads.CHAT_PATH + id + "/read", null));
    }
    function snooze(item, kind): void {
        const body = Beads.snoozeBody(item, kind, Date.now());
        if (body !== null)
            model.act("snooze", "POST", Beads.SNOOZE_PATH, body);
    }
    // The bell of a group: notifications on or off.
    function setQuiet(item, quiet): void {
        const chat = Beads.quietChat(item);
        if (chat > 0)
            model.act("quiet", "PATCH", Beads.CHAT_PATH + chat, {quiet: quiet});
    }

    // ---- Open in Messenger (the menu's second row; a click is popOut)
    // Shows the bead's conversation in the main Messenger window and brings it forward.
    function open(item): void {
        const body = Beads.openBody(item);
        if (body === null)
            return;
        model.asked("open");
        if (!model.testMode && model.api !== null)
            Beads.request(model.api, "POST", "/v1/ui/open", body, result => {
                if (result.status === 401)
                    apiFile.reload();
            });
        model.bringForward(item.key);
    }
    function bringForward(key, strict): void {
        model.watching = {until: Date.now() + (strict === true ? model.popoutWatchMs : model.watchMs), key: key || "", strict: strict === true};
        model.refreshWindowsRequested();
        if (model.focusGaggle())
            return;
        watch.interval = model.watchStepMs;
        watch.restart();
    }
    function focusGaggle(): bool {
        const window = Beads.pickWindow(model.windows, model.watching ? model.watching.key : "",
                                        model.watching ? model.watching.strict : false);
        if (window === null)
            return false;
        model.watching = null;
        watch.stop();
        model.focusWindowRequested(window);
        return true;
    }
    Timer {
        id: watch
        repeat: true
        onTriggered: {
            if (model.watching === null || model.focusGaggle() || Date.now() >= model.watching.until) {
                model.watching = null;
                watch.stop();
            }
        }
    }
}
