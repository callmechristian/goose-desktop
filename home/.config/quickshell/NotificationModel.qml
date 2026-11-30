import QtQuick
import Quickshell
import Quickshell.Io

// The dock's view of goose-notify (the resident that owns the notifications). It never talks to
// the service itself: every command goes through desktop-notifications, and what changed comes
// from the small file goose-notify rewrites on every history or mode change,
// $XDG_RUNTIME_DIR/goose-notify/changed: {"seq","pid","modes","unseen","owner","gameBanners"} (no text).
// - modes, the "Show banners while gaming" setting (gameBanners) and the bell's "arrived hidden" mark
//   (unseen) are read straight from it;
// - the history is read (snapshot) only while the center is open, and again when the file changes;
// - a different pid means goose-notify restarted and forgot the game mode, so it is sent again.
QtObject {
    id: model
    property bool enabled: true
    property bool viewing: false
    property bool presentation: false
    property bool gaming: false
    property var entries: []
    property var modes: []
    // "Show banners while gaming": goose-notify's setting, kept there (the model only reads it and asks to flip it).
    property bool gameBanners: false
    // Notifications that arrived hidden (a quiet mode) since the center was last opened: the bell's dot.
    property int unseen: 0
    property int instancePid: 0
    property string error: ""
    property string runtimeRoot: Quickshell.env("XDG_RUNTIME_DIR") || "/run/user/1000"
    // Checks point this at the repo's bridge, which then talks to their private goose-notify.
    property string bridge: Quickshell.env("GOOSE_NOTIFICATIONS_BRIDGE") || "/home/xhr1s/.local/bin/desktop-notifications"
    readonly property bool manualQuiet: modes.indexOf("goose-dnd") !== -1
    // (A fullscreen game with the setting on is not quiet: banners still show. Do not disturb still is.)
    readonly property bool quiet: manualQuiet || presentation || (gaming && !gameBanners)
    readonly property bool arrivedHidden: unseen > 0
    readonly property string reason: presentation ? "Presenting · banners are hidden" : gaming ? (gameBanners && !manualQuiet ? "Gaming · banners still show" : "Gaming · routine banners are quiet") : manualQuiet ? "Do not disturb · critical alerts still show" : "Banners on"
    // Presentation only: the history snapshot is being read.
    readonly property bool loading: historyRead.running
    onViewingChanged: {
        if (viewing && !presentation) {
            refresh();
            markSeen();
        } else {
            entries = [];
        }
    }
    onPresentationChanged: if (presentation) entries = []
    onGamingChanged: if (enabled) gameTimer.restart()
    onInstancePidChanged: if (enabled && instancePid > 0) gameTimer.restart()
    Component.onCompleted: {
        if (!enabled) return;
        makeFolder();
        gameTimer.restart();
    }
    onEnabledChanged: if (enabled) makeFolder()
    // A FileView that watches changes never fires if its folder did not exist when it was pointed
    // at the file (checked on Quickshell 0.3.2: not for the folder or the file appearing later). The
    // dock starts before goose-notify on the first deploy and races it at every login (both start
    // from hyprland.start), and goose-notify makes the folder only when it starts. So the folder is
    // made here first (the same mode goose-notify uses), and the file is watched once it is there.
    property bool folderReady: false
    function makeFolder(): void {
        if (!folderMaker.running) folderMaker.running = true;
    }
    property Process folderMaker: Process {
        command: ["/bin/mkdir", "-p", "-m", "700", model.runtimeRoot + "/goose-notify"]
        onExited: code => {
            if (code === 0) model.folderReady = true;
            else model.folderRetry.restart();
        }
    }
    property Timer folderRetry: Timer {
        interval: 2000
        onTriggered: if (model.enabled && !model.folderReady) model.makeFolder()
    }
    property bool refreshAgain: false
    function refresh(): void {
        if (!enabled || !viewing || presentation) return;
        // A change that arrives while a snapshot is being read is read once more after it.
        if (historyRead.running) refreshAgain = true;
        else historyRead.running = true;
    }
    function toggle(): void { if (enabled) toggleProcess.running = true; }
    // "Show banners while gaming" flipped, through the bridge (goose-notify keeps the setting and tells us back).
    function toggleGameBanners(): void { if (enabled && !gameBannersProcess.running) gameBannersProcess.running = true; }
    // The center was opened: the dot goes (at once here, then in goose-notify's file).
    function markSeen(): void {
        if (!enabled) return;
        unseen = 0;
        seenProcess.running = true;
    }
    function dismiss(id): void {
        if (!enabled || !Number.isInteger(id) || id <= 0) return;
        dismissProcess.command = [model.bridge, "dismiss", String(id)];
        dismissProcess.running = true;
    }
    // Runs one of a notification's actions ("default" for a click on it); false when the request
    // is refused at once. invokeFinished(id, action, result) follows, with result "ok", "expired"
    // (it can no longer act: it expired, was dismissed or doesn't offer that action) or "failed".
    // Requests run one at a time, in order; desktop-notifications validates the id and the action
    // name again.
    signal invokeFinished(int id, string action, string result)
    property var invokeQueue: []
    function invoke(id, action): bool {
        if (!enabled || !Number.isInteger(id) || id <= 0 || typeof action !== "string"
            || !/^[A-Za-z0-9_][A-Za-z0-9_.:@+-]{0,127}$/.test(action)) return false;
        invokeQueue = invokeQueue.concat([{id: id, action: action}]);
        if (!invokeProcess.job) startInvoke();
        return true;
    }
    // A click on a row: goose-notify runs the default action when the notification can still act and
    // brings the sender's window forward (or starts its app) either way. invokeFinished(id, "default",
    // result) follows, with result "ok" (focused, or the app was started), "unresolved" (no window and no
    // app to start), "expired" (the row left the history) or "failed". Same queue as invoke.
    function openSender(id): bool {
        if (!enabled || !Number.isInteger(id) || id <= 0) return false;
        invokeQueue = invokeQueue.concat([{id: id, action: "default", open: true}]);
        if (!invokeProcess.job) startInvoke();
        return true;
    }
    function startInvoke(): void {
        if (invokeProcess.job || invokeQueue.length === 0) return;
        const job = invokeQueue[0];
        invokeQueue = invokeQueue.slice(1);
        invokeProcess.job = job;
        invokeProcess.command = job.open === true ? [model.bridge, "open", String(job.id)]
                                                  : [model.bridge, "invoke", String(job.id), job.action];
        invokeProcess.running = true;
    }
    function finishInvoke(result): void {
        const job = invokeProcess.job;
        invokeProcess.job = null;
        if (job) invokeFinished(job.id, job.action, result);
        // The next one starts once Process has finished with this one.
        Qt.callLater(startInvoke);
        refresh();
    }
    // goose-notify's `changed` file: modes, the dot and the instance's pid, no process per change.
    property int lastSeq: -1
    function receive(raw): void {
        let value = null;
        try { value = JSON.parse(raw); } catch (_) { return; }
        if (!value || typeof value !== "object") return;
        modes = Array.isArray(value.modes) ? value.modes.filter(name => typeof name === "string") : [];
        gameBanners = value.gameBanners === true;
        unseen = Number.isInteger(value.unseen) && value.unseen > 0 && !viewing ? value.unseen : 0;
        instancePid = Number.isInteger(value.pid) && value.pid > 0 ? value.pid : 0;
        const seq = Number.isInteger(value.seq) ? value.seq : -1;
        if (seq !== lastSeq) {
            lastSeq = seq;
            refresh();
        }
    }
    property FileView changedFile: FileView {
        path: model.enabled && model.folderReady ? model.runtimeRoot + "/goose-notify/changed" : ""
        watchChanges: model.enabled
        printErrors: false
        onFileChanged: reload()
        onLoaded: model.receive(text())
    }
    property Process historyRead: Process {
        command: [model.bridge, "snapshot"]
        stdout: StdioCollector {
            onStreamFinished: {
                if (!model.viewing || model.presentation) return;
                try { model.entries = JSON.parse(text); model.error = ""; }
                catch (_) { model.error = "The notification service didn't answer. Try again in a moment."; }
            }
        }
        onExited: {
            if (model.refreshAgain) {
                model.refreshAgain = false;
                Qt.callLater(model.refresh);
            }
        }
    }
    property Process toggleProcess: Process {
        command: [model.bridge, "toggle"]
    }
    property Process gameBannersProcess: Process {
        command: [model.bridge, "game-banners", "toggle"]
    }
    property Process seenProcess: Process {
        command: [model.bridge, "seen"]
    }
    property Process dismissProcess: Process { onExited: model.refresh() }
    property Process invokeProcess: Process {
        property var job: null
        onExited: exitCode => model.finishInvoke(exitCode === 0 ? "ok" : exitCode === 2 ? "expired"
                                                 : exitCode === 3 && job && job.open === true ? "unresolved" : "failed")
        // A command that could not start never exits (exited comes before this on a real exit).
        onRunningChanged: if (!running && job) model.finishInvoke("failed")
    }
    // The game mode follows the fullscreen game: sent shortly after a change and again whenever
    // goose-notify restarts (a deploy kills it, and it starts with the modes it had, not ours).
    property bool gamePending: false
    property Timer gameTimer: Timer {
        interval: 25
        onTriggered: {
            if (gameSync.running) model.gamePending = true;
            else gameSync.running = true;
        }
    }
    property Process gameSync: Process {
        onExited: if (model.gamePending) { model.gamePending = false; gameTimer.restart(); }
        command: [model.bridge, "mode", model.gaming ? "add" : "remove", "goose-game"]
    }
}
