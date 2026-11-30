pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import "Search.js" as Search
import "Protocol.js" as Protocol

// The resident command palette: loaded once at login, it opens in the frame of the key press (a
// Hyprland global shortcut, no process to start), so typing straight away lands in its search
// field instead of the window behind it. It serves Super+R and Super+D (apps), Super+Space (the
// menu: apps, home files and actions), the actions list and Super+/ (keyboard shortcuts), and every
// other desktop menu through its socket (goose-pick: a pick).
// - desktop-commands lists each mode's rows (`entries <mode>`), all of them fetched at start-up.
//   The last list shows at once and a fresh one is fetched in the background on every open (only
//   a short "unchanged" when its digest is the same); a changed one replaces an open list, keeping
//   the query and the current row, once the user pauses (parsing the menu's 2 MB would stall the
//   keys they type).
// - A chosen row runs by its identity: an app or a home file opens (open-app, open-file) through
//   uwsm-app, a scope of its own, never as a child of this process, once the palette has faded;
//   an action (run-action) runs at once, as it is chosen. A file's path never shows in a command
//   line (uwsm-app's daemon logs every one): open-file asks this socket for it by a one-time token.
// - $XDG_RUNTIME_DIR/goose-launcher/launcher.sock takes one JSON request per connection: a pick
//   (shown at once, answered with the chosen row's index, the typed text or a cancel), open (a
//   mode), dismiss, or file (a chosen file's details, for its token). A newer request supersedes
//   an open pick (its caller hears cancel), a pick whose caller goes away closes at once, and a
//   request that comes after its caller stopped waiting (`until`) is refused, since the caller
//   then shows the menu itself. Nothing of a pick is kept or logged.
// - Hyprland's binds use it only while $XDG_RUNTIME_DIR/goose-launcher/resident.pid names a
//   live instance of this file and lists the mode; otherwise they run the one-shot launcher
//   (main.qml).
Scope {
    id: resident
    // Checks point GOOSE_LAUNCHER_COMMANDS at a fake desktop-commands, which then runs directly
    // (no uwsm scope in the user's session).
    readonly property string testCommands: Quickshell.env("GOOSE_LAUNCHER_COMMANDS") || ""
    readonly property string commands: testCommands || "/home/xhr1s/.local/bin/desktop-commands"
    readonly property var launchPrefix: testCommands ? [] : ["/usr/bin/uwsm-app", "--"]
    readonly property string runtime: Quickshell.env("XDG_RUNTIME_DIR") || ""
    readonly property string socketPath: runtime.length ? runtime + "/goose-launcher/launcher.sock" : ""
    // Per mode, the last `entries <mode>` answer: {text, data, details, blank, digest}, the parsed
    // list with its display parts and its rows for an empty query ready, so an open only shows
    // them, and desktop-commands' digest of it.
    property var lists: ({})
    // Per mode, a fetched list not taken in yet: it waits while the user types (typingPause).
    property var heldLists: ({})
    readonly property int typingPause: 300
    // Chosen home files waiting for open-file, by token: {file, until} (a minute at most).
    property var heldFiles: ({})
    property Socket pickClient: null    // the goose-pick waiting for the open pick's answer
    property bool folderReady: false    // the runtime folder exists: the socket can listen
    property int clients: 0             // connections open now
    property int served: 0              // connections finished since the server last started
    property int applied: 0             // fresh lists an open palette took (status, for checks)

    // A mode's key: the palette in that mode, refocused when it is already up; another mode or a
    // pick switches to it (the pick's caller hears cancel).
    function openMode(mode) {
        if (Protocol.MODES.indexOf(mode) < 0) return;
        refreshSoon(mode);
        if (launcher.ready && !launcher.closing && !launcher.pickMode && launcher.mode === mode) {
            launcher.refocus();
            return;
        }
        cancelPick();
        const list = lists[mode];
        // Before its first list (just after login) the palette still opens, so the keys typed
        // meanwhile reach its field; the rows follow.
        launcher.show(list ? list.data : {mode: mode, entries: [], loading: true}, list || null);
    }
    function refresh(mode) {
        for (let i = 0; i < fetches.instances.length; ++i)
            if (fetches.instances[i].modelData === mode)
                fetch(fetches.instances[i]);
    }
    function fetch(process) {
        if (process.running) return;
        // With the digest of the list it has, desktop-commands answers a short "unchanged".
        const known = lists[process.modelData];
        process.command = [commands, "entries", process.modelData].concat(
            known && known.digest ? ["--unless", known.digest] : []);
        process.launched = false;
        process.running = true;
    }
    // After the palette's first frames: starting a process costs the open nothing then.
    function refreshSoon(mode) {
        refreshLater.modes[mode] = true;
        refreshLater.restart();
    }
    function received(mode, text) {
        const known = lists[mode];
        if (known && (known.text === text || unchanged(text, known.digest))) return;
        // Taking a list in blocks this thread (the menu's: 50-130 ms), so it waits for a pause in
        // the user's typing or for the palette to close; the newest one fetched wins.
        if (typing()) {
            heldLists[mode] = text;
            takeLater.restart();
            return;
        }
        take(mode, text);
    }
    // desktop-commands' answer to `--unless <digest>` when the list is still the same.
    function unchanged(text, digest) {
        if (!digest || text.length > 512) return false;
        try {
            const data = JSON.parse(text);
            return data.unchanged === true && data.digest === digest;
        } catch (error) {
            return false;
        }
    }
    function typing() {
        return launcher.ready && Date.now() - launcher.inputAt < typingPause;
    }
    function take(mode, text) {
        delete heldLists[mode];
        let data = null;
        try {
            data = JSON.parse(text);
        } catch (error) {
            data = null;
        }
        if (!data || typeof data !== "object" || !Array.isArray(data.entries)) {
            failed(mode);
            return;
        }
        data.mode = mode;
        const details = Search.describeAll(data.entries);
        const list = {text: text, data: data, details: details,
                      digest: typeof data.digest === "string" && /^[0-9a-f]{40}$/.test(data.digest) ? data.digest : "",
                      blank: Search.present(Search.filter(data.entries, "", details), details, "", mode)};
        lists[mode] = list;
        if (launcher.ready && !launcher.closing && !launcher.pickMode && launcher.mode === mode) {
            launcher.refresh(data, list);
            ++applied;
        }
    }
    // A fetch that brought no list: the last one stays; a palette still waiting for its first
    // says so (and offers Try again).
    function failed(mode) {
        console.warn("Launcher: the " + mode + " list could not load");
        if (launcher.ready && !launcher.pickMode && launcher.mode === mode)
            launcher.loadFailed();
    }

    // The palette's answer. A pick's goes to its goose-pick; a mode palette's row runs once the
    // palette has faded (an action as it is chosen: answersAtOnce).
    function picked(index) {
        if (launcher.pickMode) {
            const client = pickClient;
            pickClient = null;
            reply(client, index >= 0 ? {index: index} : {cancel: true}, true);
            return;
        }
        const entry = index >= 0 ? launcher.entries[index] : null;
        const file = Protocol.fileRequest(entry, launcher.source);
        const argv = entry ? Protocol.command(entry, launcher.source, commands, launchPrefix, file ? holdFile(file) : "") : null;
        if (argv)
            Quickshell.execDetached(argv);
    }
    // A chosen home file, kept for open-file under a one-time token (its path stays out of every
    // command line); unclaimed, it goes after a minute.
    function holdFile(file) {
        const now = Date.now();
        const kept = {};
        for (const token in heldFiles)
            if (heldFiles[token].until > now) kept[token] = heldFiles[token];
        let token = "";
        for (let i = 0; i < 4; ++i)
            token += Math.floor(Math.random() * 0x100000000).toString(16).padStart(8, "0");
        kept[token] = {file: file, until: now + 60000};
        heldFiles = kept;
        return token;
    }
    function takeFile(token) {
        const held = heldFiles[token];
        if (!held) return null;
        delete heldFiles[token];
        return held.until > Date.now() ? held.file : null;
    }
    function typed(text) {
        if (!launcher.pickMode) return;
        const client = pickClient;
        pickClient = null;
        reply(client, {text: text}, true);
    }
    function cancelPick() {
        const client = pickClient;
        pickClient = null;
        reply(client, {cancel: true}, true);
    }
    function reply(client, answer, last) {
        if (!client || !client.connected) return;
        client.write(JSON.stringify(answer) + "\n");
        client.flush();
        if (last)
            client.connected = false;
    }
    function request(client, line) {
        const req = Protocol.parseRequest(line);
        if (req.error) {
            reply(client, {error: req.error}, true);
            return;
        }
        if (req.op === "file") {
            const file = takeFile(req.token);
            reply(client, file ? {file: file} : {error: "That file is no longer waiting to open."}, true);
            return;
        }
        // Its caller stopped waiting (this instance was busy) and shows the menu itself: showing
        // it here as well would put a second palette over it.
        if (Protocol.isLate(req, Date.now())) {
            reply(client, {error: "The request came too late."}, true);
            return;
        }
        if (req.op === "pick") {
            cancelPick();
            pickClient = client;
            launcher.showPick(req);
            reply(client, {ack: true}, false);
            return;
        }
        if (req.op === "open") {
            openMode(req.mode);
        } else {
            cancelPick();
            launcher.hideNow();
        }
        reply(client, {ack: true}, true);
    }
    function connection(client, connected) {
        if (connected) {
            ++clients;
            return;
        }
        clients = Math.max(0, clients - 1);
        ++served;
        // The pick's goose-pick went away (killed: the clipboard menu goes when screen sharing
        // starts): its menu closes at once and keeps nothing.
        if (client === pickClient) {
            pickClient = null;
            launcher.hideNow();
        }
        if (served >= 256)
            recycleLater.restart();
    }
    // A finished connection's handler stays until the server stops (it can't be destroyed from
    // here; about 5 KiB each), so the server starts afresh now and then, once nothing has
    // connected for a while: a connection that came while it restarts would find no socket.
    function recycle() {
        if (served < 256 || clients > 0 || pickClient) return;
        served = 0;
        server.active = false;
        server.active = Qt.binding(() => resident.folderReady && resident.socketPath.length > 0);
    }
    // A click away from the palette that it could not see (on another screen: popup-dismiss.lua
    // sends the dismiss shortcut): closed as Esc closes it.
    function clickedAway() {
        if (!launcher.ready) return;
        if (launcher.closing)
            launcher.hideNow();
        else
            launcher.close(-1);
    }
    function status() {
        const state = JSON.parse(launcher.status());
        state.lists = Protocol.MODES.filter(mode => !!resident.lists[mode]);
        state.digests = Protocol.MODES.filter(mode => !!resident.lists[mode] && !!resident.lists[mode].digest);
        state.pending = Object.keys(heldLists);
        state.listening = server.active;
        state.waiting = !!pickClient;
        state.clients = clients;
        state.served = served;
        state.applied = applied;
        state.heldFiles = Object.keys(heldFiles).length;
        return JSON.stringify(state);
    }

    Launcher {
        id: launcher
        resident: true
        answersAtOnce: index => Protocol.runsAtOnce(launcher.entries[index])
        onPicked: index => resident.picked(index)
        onTyped: text => resident.typed(text)
        onRetry: resident.refresh(launcher.mode)
    }
    // Each mode's `entries <mode>`: fetched at start-up, then again on every open (refresh).
    Variants {
        id: fetches
        model: Protocol.MODES
        Process {
            id: fetch
            required property string modelData
            // A process that never starts (no desktop-commands) brings no list either.
            property bool launched: false
            command: [resident.commands, "entries", modelData]
            onStarted: launched = true
            onRunningChanged: if (!running && !launched) resident.failed(modelData)
            stdout: StdioCollector { onStreamFinished: resident.received(fetch.modelData, text) }
            Component.onCompleted: resident.fetch(fetch)
        }
    }
    Timer {
        id: refreshLater
        property var modes: ({})
        interval: 150
        onTriggered: {
            const due = Object.keys(modes);
            modes = {};
            due.forEach(mode => resident.refresh(mode));
        }
    }
    // Lists held back while the user typed: taken in at the first pause (or once the palette closed).
    Timer {
        id: takeLater
        interval: resident.typingPause
        onTriggered: {
            if (resident.typing()) {
                restart();
                return;
            }
            Object.keys(resident.heldLists).forEach(mode => resident.take(mode, resident.heldLists[mode]));
        }
    }
    Timer {
        id: recycleLater
        interval: 2000
        onTriggered: resident.recycle()
    }
    // Hyprland's binds dispatch hl.dsp.global("goose-launcher:<name>").
    GlobalShortcut {
        appid: "goose-launcher"
        name: "apps"
        description: "Find an app"
        onPressed: resident.openMode("apps")
    }
    GlobalShortcut {
        appid: "goose-launcher"
        name: "menu"
        description: "Search apps, files and actions"
        onPressed: resident.openMode("menu")
    }
    GlobalShortcut {
        appid: "goose-launcher"
        name: "actions"
        description: "Find a desktop action"
        onPressed: resident.openMode("actions")
    }
    GlobalShortcut {
        appid: "goose-launcher"
        name: "keys"
        description: "Keyboard shortcuts"
        onPressed: resident.openMode("keys")
    }
    // Not a mode: popup-dismiss.lua sends it for a click on another screen while the palette is up.
    GlobalShortcut {
        appid: "goose-launcher"
        name: "dismiss"
        description: "Close the command palette"
        onPressed: resident.clickedAway()
    }
    // One request per connection, its first line; the connection then waits for the answer. A
    // socket file left by a killed instance is replaced when the server starts.
    SocketServer {
        id: server
        active: resident.folderReady && resident.socketPath.length > 0
        path: resident.socketPath
        handler: Socket {
            id: client
            property bool heard: false
            onConnectedChanged: {
                if (connected) recycleLater.stop();
                resident.connection(client, connected);
            }
            parser: SplitParser {
                onRead: line => {
                    if (client.heard) return;
                    client.heard = true;
                    resident.request(client, line);
                }
            }
        }
    }
    IpcHandler {
        target: "launcher"
        function open(): void { resident.openMode("apps"); }
        function openMode(mode: string): void { resident.openMode(mode); }
        function dismiss(): void { launcher.dismiss(); }
        function accept(): void { launcher.accept(false); }
        // Shift+Enter: a pick's typed text itself.
        function acceptTyped(): void { launcher.accept(true); }
        function move(delta: int): void { launcher.move(delta); }
        // A key beyond the arrows (Search.keyAction's names: acceptOrNext, cancel, last, ...).
        function keyAction(action: string): void { launcher.keyAction(action); }
        // A click on another screen (popup-dismiss.lua's dismiss shortcut).
        function clickAway(): void { resident.clickedAway(); }
        function query(text: string): void { launcher.query(text); }
        function capture(path: string): void { launcher.capture(path); }
        function status(): string { return resident.status(); }
    }
    // The pid the binds check before they rely on this instance ($PPID is this process) and, on a
    // second line, the modes it registers a shortcut for (Protocol.MODES: "menu apps actions
    // keys"), in the private folder (700) the socket listens in. A bind whose mode is not listed
    // (an instance from before that mode) opens the one-shot launcher instead of a shortcut
    // nobody registered.
    Process {
        running: true
        command: ["/bin/sh", "-c", "d=\"${XDG_RUNTIME_DIR:?}/goose-launcher\" && mkdir -p -m 700 \"$d\" "
                  + "&& printf '%s\\n%s\\n' \"$PPID\" \"$1\" > \"$d/resident.pid.$$\" && mv -f \"$d/resident.pid.$$\" \"$d/resident.pid\"",
                  "sh", Protocol.MODES.join(" ")]
        onExited: code => resident.folderReady = code === 0
    }
}
