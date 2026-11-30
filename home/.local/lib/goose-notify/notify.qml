pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Services.Notifications
import "History.js" as History
import "Focus.js" as Focus

// goose-notify: the resident that owns org.freedesktop.Notifications. It draws every app's
// notifications as cards (NotificationCards.qml), keeps the session's history in memory (100 at
// most), applies the modes (Do not disturb, game, presentation) and hosts quick reply
// (QuickReply.qml, another file; a Messenger message for the conversation an open quick reply has
// focused gets no card). Its own process, so a dock restart never drops the name.
//
// - $XDG_RUNTIME_DIR/goose-notify/notify.pid: line 1 the pid, line 2 what it serves ("notifications",
//   plus "quick-reply" when QuickReply.qml loaded). Written before the server exists, so a
//   NameOwnerChanged always finds a pid file that names the new instance.
// - $XDG_RUNTIME_DIR/goose-notify/changed: {"seq","pid","modes","unseen","owner","gameBanners"}, rewritten
//   atomically on every history, mode or setting change. No text. The dock watches it.
// - $XDG_RUNTIME_DIR/goose-notify/modes.json: the active modes (names only), so a restart keeps them.
// - $XDG_STATE_HOME/goose-notify/settings.json: {"gameBanners"} ("Show banners while gaming"), so a
//   restart AND a reboot keep it (the runtime folder is gone after a reboot).
// - IPC target `notify`, reached by pid (desktop-notifications is the only caller): snapshot, modes,
//   mode, gameBanners, setGameBanners, dismiss, dismissAll, invoke, open, restore, seen, quickReply.
// - A "default" action, from a click on a card's body, a middle click or the bridge, also brings the
//   app's window forward (bringForward below): the click happened on this shell's surface, so the app's
//   own set_focus has no activation token behind it and Hyprland ignores it.
// - Notification text never leaves memory: no log line, no file, no D-Bus signal carries it.
ShellRoot {
    id: root
    settings.watchFiles: false

    readonly property string runtime: Quickshell.env("XDG_RUNTIME_DIR") || ""
    readonly property string folder: runtime.length > 0 ? runtime + "/goose-notify" : ""
    // Tests point this at a stand-in; live it is mako's binary, the only owner we ever stop.
    readonly property string makoExe: Quickshell.env("GOOSE_NOTIFY_TAKEOVER_EXE") || "/usr/bin/mako"
    // How often a process that is not us holding the name is looked at again (checks make it short).
    readonly property int recheckMs: parseInt(Quickshell.env("GOOSE_NOTIFY_RECHECK_MS") || "10000", 10) || 10000
    // The settings file's folder (XDG_STATE_HOME, else ~/.local/state; checks point XDG_STATE_HOME at their scratch home).
    readonly property string stateRoot: Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") ? Quickshell.env("HOME") + "/.local/state" : "")
    readonly property string stateFolder: stateRoot.length > 0 ? stateRoot + "/goose-notify" : ""
    readonly property bool shooting: Quickshell.env("GOOSE_UISHOT") === "1"
    // How long a click waits for its app's window to appear (Focus.WATCH_MS; checks make it short).
    readonly property int focusWatchMs: parseInt(Quickshell.env("GOOSE_NOTIFY_FOCUS_WATCH_MS") || String(Focus.WATCH_MS), 10) || Focus.WATCH_MS

    property bool folderReady: false
    property bool owner: false
    property var modes: []              // active mode names (History.MODES)
    property bool gameBanners: false    // setting: routine banners still show while goose-game is on
    property int unseen: 0              // arrived hidden since the center was last opened
    property int seq: 0                 // the `changed` counter
    property var rows: []               // the history, newest first
    property var live: ({})             // id -> Notification, while the app can still be answered
    property var queue: []              // ids waiting for a place beyond three cards
    property var replacePending: ({})
    property int localId: 0             // the shell's own notices count down from -1
    // ---- Focus on click. Tests inject a hook (called as hook(window, "focus" | "restore") instead of
    // moving the focus) and a list of stand-in windows (instead of Hyprland's toplevels).
    property var focusHook: null
    property var focusWindows: null
    property var pendingFocus: null     // {wanted, until}: a click waiting for its app's window to appear
    property int refreshCount: 0        // checks only: how often the window details were fetched again
    property var focusCalls: []         // checks only: what the recording hook was called with
    property var launchables: null      // checks only: desktop entry ids that "exist" (null: the real DesktopEntries)
    property var launchCalls: []        // checks only: desktop entries openSender asked to launch (instead of launching)
    readonly property bool quickReplyReady: quickReply.status === Loader.Ready && quickReply.item !== null
    // The Reply overlay for an app's own notification (NotificationReply.qml), and what it holds back meanwhile.
    readonly property bool replyReady: replyOverlay.status === Loader.Ready && replyOverlay.item !== null
    property var heldEnd: ({})          // id -> "expire" | "dismiss": ended by the card while the overlay was open on it

    // ---- Rows
    function rowOf(id) {
        for (let i = 0; i < rows.length; ++i)
            if (rows[i].id === id) return rows[i];
        return null;
    }
    function snapshotOf(n) {
        const actions = [];
        for (let i = 0; i < n.actions.length; ++i)
            actions.push({identifier: n.actions[i].identifier, text: n.actions[i].text});
        return {id: n.id, appName: n.appName, appIcon: n.appIcon, desktopEntry: n.desktopEntry, summary: n.summary,
                body: n.body, urgency: n.urgency, expireTimeout: n.expireTimeout, image: n.image, hints: n.hints,
                hasInlineReply: n.hasInlineReply, inlineReplyPlaceholder: n.inlineReplyPlaceholder, actions: actions};
    }

    // ---- A notification arrives
    function arrive(n) {
        // Kept for the session, suppressed ones too: an untracked notification would be closed at once.
        n.tracked = true;
        const id = n.id;
        live[id] = n;
        watch(n);
        const row = History.describe(snapshotOf(n), Date.now());
        row.suppressed = History.suppressedBy(modes, row, gameBanners);
        rows.unshift(row);
        trim();
        // In front of the person already (the open quick reply has its conversation): no card, and seen
        // even when a mode would have hidden it.
        if (!inFocusedQuickReply(row)) {
            if (row.suppressed) unseen += 1;
            else show(row, true);
        }
        hint(row);
        touch();
    }
    function watch(n) {
        const id = n.id;
        const bump = () => { replacePending[id] = true; replaceTimer.restart(); };
        ["summary", "body", "hints", "actions", "image", "appIcon", "urgency", "expireTimeout", "hasInlineReply", "inlineReplyPlaceholder"].forEach(k => n[k + "Changed"].connect(bump));
        n.closed.connect(() => root.closedByApp(id));
    }
    // A replace changes properties of the same notification (an identical one changes nothing).
    function replaceAll() {
        const ids = Object.keys(replacePending);
        replacePending = {};
        ids.forEach(key => replaced(parseInt(key, 10)));
        touch();
    }
    function replaced(id) {
        const n = live[id];
        const old = rowOf(id);
        if (!n || !old) return;
        const row = History.describe(snapshotOf(n), Date.now());
        row.gen = old.gen + 1;
        row.suppressed = History.suppressedBy(modes, row, gameBanners);
        rows = [row].concat(rows.filter(r => r.id !== id));
        // A replace starts the card's life over: an expiry held back for an open Reply is no longer due. The open
        // Reply follows the new lines, or says the app stopped taking a reply.
        delete heldEnd[id];
        if (replyOpenOn(id)) {
            if (row.inlineReply) replyOverlay.item.update(History.replyData(row));
            else replyOverlay.item.lose(id, "This notification can't take a reply any more.");
        }
        // A quiet replace (suppress-sound: the same message with more to read) updates what is there:
        // the card on screen, or only the row. It never brings a card back and is no new arrival.
        if (inFocusedQuickReply(row)) {
            closeCard(id);
        } else if (row.suppressed) {
            closeCard(id);
            if (!row.quiet) unseen += 1;
        } else if (cards.has(id)) {
            cards.refresh(History.cardData(row, History.timeoutMs(row)));
        } else if (!row.quiet && queue.indexOf(id) < 0) {
            show(row, true);
        }
        hint(row);
    }
    // The row is a Messenger message for the conversation an open quick reply has focused: the person is
    // looking at it there, so it gets no card (it is in the history, and counts as seen, not unseen).
    function inFocusedQuickReply(row) {
        if (!root.quickReplyReady || row.replyKey.length === 0) return false;
        const focused = quickReply.item.focusedConversation;
        return typeof focused === "string" && focused.length > 0 && focused === row.replyKey;
    }
    // Tells quick reply a Messenger conversation moved (its data is refetched, never pushed).
    function hint(row) {
        if (row.conversation.indexOf("gaggle:") === 0 && root.quickReplyReady
                && typeof quickReply.item.notificationArrived === "function")
            quickReply.item.notificationArrived(row.conversation.slice(7));
    }
    function trim() {
        while (rows.length > History.MAX_HISTORY) {
            const old = rows.pop();
            const n = live[old.id];
            if (n) {
                delete live[old.id];
                replyLost(old.id);
                closeCard(old.id);
                n.expire();
            }
            else closeCard(old.id);
        }
    }

    // ---- Cards: three at a time, the rest wait
    function focusScreen() {
        const name = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : "";
        return Quickshell.screens.find(s => s.name === name) ?? Quickshell.screens[0] ?? null;
    }
    function show(row, atTop) {
        if (cards.ids().length >= History.MAX_CARDS || queue.length > 0) {
            queue.push(row.id);
            cards.more = queue.length;
            return;
        }
        if (cards.count === 0) cards.screen = focusScreen();
        cards.present(History.cardData(row, History.timeoutMs(row)), atTop, true);
    }
    function fill() {
        while (queue.length > 0 && cards.ids().length < History.MAX_CARDS) {
            const row = rowOf(queue.shift());
            // A card that waited while quick reply came to its conversation is not shown any more.
            if (row && row.active && !inFocusedQuickReply(row)) cards.present(History.cardData(row, History.timeoutMs(row)), false, true);
        }
        cards.more = queue.length;
    }
    function closeCard(id) {
        const queued = queue.indexOf(id);
        if (queued >= 0) queue.splice(queued, 1);
        cards.leave(id);
        fill();
    }
    // Mark a row answered-for: the app can no longer be reached through it.
    function markClosed(id) {
        delete live[id];
        delete heldEnd[id];
        const row = rowOf(id);
        if (row) {
            row.active = false;
            row.closedAt = Date.now();
        }
        replyLost(id);
    }
    // The notification is gone for good. An open Reply on it keeps the words and says why they cannot go; a draft
    // left from an earlier opening has nothing to come back to and is dropped.
    function replyLost(id) {
        if (!replyReady) return;
        if (replyOpenOn(id)) replyOverlay.item.lose(id, "This notification is gone, so nothing can be sent.");
        else replyOverlay.item.forget(id);
    }
    // The app (or the server) closed it: CloseNotification, an action that closes, a replace of
    // another id never arrives here.
    function closedByApp(id) {
        if (!live[id]) return;
        markClosed(id);
        closeCard(id);
        touch();
    }

    // ---- What a card or the center does
    function dismiss(id) {
        const n = live[id];
        // The Reply overlay is open on it: the card leaves, the notification stays alive until the overlay is done.
        if (n && replyOpenOn(id)) { heldEnd[id] = "dismiss"; closeCard(id); touch(); return; }
        // A card with no notification behind it (a restored one, the "starting" notice) only leaves.
        if (n) markClosed(id);
        closeCard(id);
        if (n) n.dismiss();
        touch();
    }
    function expire(id) {
        const n = live[id];
        // (as in dismiss: a card timing out must not take the notification from under a reply being typed)
        if (n && replyOpenOn(id)) { if (heldEnd[id] === undefined) heldEnd[id] = "expire"; closeCard(id); touch(); return; }
        if (n) markClosed(id);
        closeCard(id);
        if (n) n.expire();
        touch();
    }
    function dismissAll() {
        queue = [];
        Object.keys(live).forEach(key => dismiss(parseInt(key, 10)));
        cards.ids().forEach(id => cards.leave(id));
        cards.more = 0;
        touch();
    }
    // "ok", or "expired" when the notification is gone (or never offered that action).
    function invoke(id, name) {
        const n = live[id];
        const row = rowOf(id);
        if (!n || !row || !row.active || !History.hasAction(row, name)) return "expired";
        let action = null;
        for (let i = 0; i < n.actions.length; ++i)
            if (n.actions[i].identifier === name) action = n.actions[i];
        if (!action) return "expired";
        // Read before the action: the server may close the notification (and drop its fields) when it is invoked.
        const entry = n.desktopEntry;
        const app = n.appName;
        const conversation = row.conversation;
        // A resident notification stays after its action; any other is closed by the server.
        if (!n.resident) markClosed(id);
        closeCard(id);
        action.invoke();
        // Only the notification's own click moves the focus; its other buttons (Reply, Mark read) never do.
        if (name === "default") bringForward(entry, app, conversation);
        touch();
        return "ok";
    }

    // A click on a notification-center row (any row, expired or not): the sender's window comes forward.
    // "ok" (an active notification with a default action got it, as a card's click does; or the window was
    // found), "launched" (no window yet: the app's desktop entry was started, and the click watches for its
    // window), "unresolved" (no window and nothing to launch), "expired" (the row left the history).
    function openSender(id) {
        const row = rowOf(id);
        if (!row) return "expired";
        if (row.active && History.hasAction(row, "default") && live[id]) return invoke(id, "default");
        // Unlike a card click, opening the app from the center never closes the notification: a resident one
        // (a player's, a call's) has to stay.
        if (!row.opens) return "unresolved";
        const wanted = Focus.target(row.entry, row.app);
        const key = Focus.conversationKey(row.conversation || "");
        pendingFocus = null;
        focusWatch.stop();
        refreshWindows();
        if (focusApp(wanted, key)) return "ok";
        const desktopId = resolveDesktopEntry(wanted);
        if (desktopId === "") return "unresolved";
        launchDesktopEntry(desktopId);
        pendingFocus = {wanted: wanted, key: key, until: Date.now() + focusWatchMs};
        focusWatch.interval = Focus.REFRESH_MS;
        focusWatch.start();
        return "launched";
    }
    // The installed desktop entry id for the notification's app, "" when none.
    function resolveDesktopEntry(wanted) {
        const names = [wanted.entry, wanted.name].filter(name => name !== "");
        for (let i = 0; i < names.length; ++i) {
            if (launchables !== null) {
                if (launchables.indexOf(names[i]) >= 0) return names[i];
                continue;
            }
            const entry = DesktopEntries.heuristicLookup(names[i]);
            if (entry && entry.id) return entry.id;
        }
        return "";
    }
    // Through uwsm-app, like every launch the dock makes (shell.qml launch): same scope and slice.
    function launchDesktopEntry(desktopId) {
        if (launchables !== null) { launchCalls = launchCalls.concat([desktopId]); return; }
        const file = desktopId.slice(-8) === ".desktop" ? desktopId : desktopId + ".desktop";
        Quickshell.execDetached(["/usr/bin/uwsm-app", "--", file]);
    }

    // ---- Bringing the app's window forward, the way the dock does (shell.qml focusWindow)
    function toplevels() {
        if (focusWindows !== null) return focusWindows;
        return Hyprland.toplevels ? Hyprland.toplevels.values : [];
    }
    // Focus the app's window, or restore it when window-minimize.lua put it away. Without a window yet
    // (the app sits in the tray or is starting) the click keeps watching for one for a few seconds; a
    // newer click replaces the watch.
    // `conversation` is the notification's x-goose-conversation: a Messenger card for a popped-out chat brings that pop-out forward.
    function bringForward(desktopEntry, appName, conversation) {
        const wanted = Focus.target(desktopEntry, appName);
        const key = Focus.conversationKey(conversation || "");
        pendingFocus = null;
        focusWatch.stop();
        if (wanted.entry === "" && wanted.name === "") return;
        // goose-notify never hears Hyprland's events, so a window's details (class, hidden, mapped) are
        // empty or as old as the start until they are fetched again: ask, and try the app id at once.
        refreshWindows();
        if (focusApp(wanted, key)) return;
        pendingFocus = {wanted: wanted, key: key, until: Date.now() + focusWatchMs};
        focusWatch.interval = Focus.REFRESH_MS;
        focusWatch.start();
    }
    function focusApp(wanted, key) {
        const window = Focus.pick(toplevels(), wanted, key || "");
        if (!window) return false;
        focusWindow(window);
        return true;
    }
    function refreshWindows() {
        if (focusWindows !== null) { refreshCount++; return; }   // stand-ins: only counted
        if ((Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE") || "") !== "") Hyprland.refreshToplevels();   // (not offscreen: no socket)
    }
    function watchFocus() {
        const pending = pendingFocus;
        if (!pending) { focusWatch.stop(); return; }
        focusWatch.interval = Focus.WATCH_STEP_MS;
        if (focusApp(pending.wanted, pending.key) || Date.now() >= pending.until) {
            pendingFocus = null;
            focusWatch.stop();
        } else {
            refreshWindows();
        }
    }
    function focusWindow(window) {
        const kind = Focus.action(window);
        if (focusHook) {
            focusHook(window, kind);
        } else if (kind === "restore") {
            // Focusing a minimized window would show the hidden special workspace it is on.
            const call = Focus.restoreCall(window.address);
            if (Hyprland.usingLua && call !== "") Hyprland.dispatch(call);
        } else if (window.wayland) {
            window.wayland.activate();
        } else {
            const call = Focus.focusCall(window.address, Hyprland.usingLua);
            if (call !== "") Hyprland.dispatch(call);
        }
    }
    Timer {
        id: focusWatch
        interval: Focus.WATCH_STEP_MS
        repeat: true
        onTriggered: root.watchFocus()
    }
    function activate(id) {
        const row = rowOf(id);
        if (row && row.active && History.hasAction(row, "default")) invoke(id, "default");
        else dismiss(id);
    }
    function middle(id) {
        const row = rowOf(id);
        if (row && row.active && History.hasAction(row, "default")) invoke(id, "default");
    }
    // The last one dismissed or expired comes back as a card (not actionable: the app was told).
    function restore() {
        let best = null;
        rows.forEach(row => { if (!row.active && row.closedAt && (!best || row.closedAt > best.closedAt)) best = row; });
        if (!best) return "none";
        best.closedAt = 0;
        const data = History.cardData(best, History.DEFAULT_MS);
        if (cards.count === 0) cards.screen = focusScreen();
        cards.present(data, true, true);
        return "ok";
    }
    // The shell's own notice (quick reply is starting): a card with no notification behind it.
    function notice(summary) {
        const id = --localId;
        const row = History.describe({id: id, appName: "Notifications", summary: summary, body: "", urgency: 1,
                                      expireTimeout: 3000, image: "", hints: {}, actions: []}, Date.now());
        row.active = false;
        if (cards.count === 0) cards.screen = focusScreen();
        cards.present(History.cardData(row, 3000), true, true);
    }
    function openQuickReply(key) {
        if (!quickReplyReady) return "unavailable";
        quickReply.item.open(key);
        return "ok";
    }

    // ---- Reply to an app's own notification (inline reply): the overlay in NotificationReply.qml. The card's
    // Reply sends "n:<id>"; Messenger's keeps its own ("person:12") and Super+. stays Messenger's.
    function reply(key) {
        const id = History.inlineId(key);
        return id > 0 ? openReply(id) : openQuickReply(key);
    }
    function replyOpenOn(id) {
        return replyReady && replyOverlay.item.openId === id;
    }
    // "ok", "expired" (gone, or it takes no reply) or "unavailable" (the overlay did not load).
    function openReply(id) {
        if (!replyReady) return "unavailable";
        const n = live[id];
        const row = rowOf(id);
        if (!n || !row || !row.active || !row.inlineReply || !n.hasInlineReply) return "expired";
        // Two overlays never hold the keyboard: Messenger's closes (its draft stays in memory), as the other way round.
        if (quickReplyReady && quickReply.item.shown) quickReply.item.close();
        replyOverlay.item.open(History.replyData(row));
        return "ok";
    }
    // Enter in the overlay. The words go to the app through the one Notification object, which this file keeps
    // alive while the overlay is open on it; nothing about them is logged or stored.
    function sendReply(id, text) {
        const n = live[id];
        const row = rowOf(id);
        if (!n || !row || !row.active || !row.inlineReply || !n.hasInlineReply) {
            replyOverlay.item.lose(id, "This notification can't take a reply any more.");
            return;
        }
        // (sent() first: Quickshell closes the notification as it sends, and that must not read as "gone")
        replyOverlay.item.sent(id);
        n.sendInlineReply(text);
        touch();
    }
    // The overlay is gone. When its card timed out or was dismissed meanwhile and no reply was sent, that end now
    // happens; after a reply the app is expected to replace or close the notification itself.
    function replyFinished(id, sent) {
        const end = heldEnd[id];
        delete heldEnd[id];
        if (sent || end === undefined || !live[id]) return;
        if (end === "dismiss") dismiss(id);
        else expire(id);
    }

    // ---- Modes
    // A card on screen (or waiting) that the modes and the setting now keep off leaves; it stays in the history.
    function hideWhatIsNowSuppressed() {
        rows.forEach(row => {
            if (live[row.id] && !row.suppressed && History.suppressedBy(modes, row, gameBanners) && (cards.has(row.id) || queue.indexOf(row.id) >= 0)) {
                row.suppressed = true;
                closeCard(row.id);
            }
        });
    }
    function setMode(name, on) {
        if (!History.validMode(name)) return false;
        const next = modes.filter(m => m !== name);
        if (on) next.push(name);
        modes = History.cleanModes(next);
        modesFile.save();
        if (on) hideWhatIsNowSuppressed();
        touch();
        return true;
    }
    // "Show banners while gaming". Turning it off while gaming takes the routine cards off the screen, as a
    // mode turning on does; turning it on never brings a hidden one back, as a mode turning off does not.
    function setGameBanners(on) {
        gameBanners = on === true;
        settingsFile.save();
        if (!gameBanners) hideWhatIsNowSuppressed();
        touch();
    }
    function seen() {
        unseen = 0;
        touch();
    }

    // ---- The change counter the dock watches
    property bool writing: false
    property bool dirty: false
    function touch() { changeTimer.restart(); }
    function writeChanged() {
        if (folder.length === 0 || !folderReady) return;
        if (writing) { dirty = true; return; }
        writing = true;
        seq += 1;
        changedFile.setText(History.changedText(seq, Quickshell.processId, modes, unseen, owner, gameBanners));
    }
    Timer { id: changeTimer; interval: 25; onTriggered: root.writeChanged() }
    Timer { id: replaceTimer; interval: 0; onTriggered: root.replaceAll() }
    FileView {
        id: changedFile
        path: root.folder.length > 0 ? root.folder + "/changed" : ""
        atomicWrites: true
        printErrors: false
        onSaved: { root.writing = false; if (root.dirty) { root.dirty = false; root.writeChanged(); } }
        onSaveFailed: { root.writing = false; root.dirty = false; }
    }
    FileView {
        id: modesFile
        path: root.folder.length > 0 ? root.folder + "/modes.json" : ""
        atomicWrites: true
        blockLoading: true
        printErrors: false
        function save() {
            if (root.folderReady) setText(JSON.stringify(root.modes));
        }
        function restoreModes() {
            try {
                const value = JSON.parse(text());
                root.modes = History.cleanModes(value);
            } catch (error) {
                root.modes = [];
            }
        }
    }
    // The settings: kept under XDG_STATE_HOME (a reboot clears the runtime folder, not this one). Only this
    // process writes it, so nothing watches it (and the folder is made by the start-up command first, for
    // the same reason modes.json's is: a watched file in a missing folder is never seen, Quickshell 0.3.2).
    // A missing, unreadable or garbage file is the defaults.
    FileView {
        id: settingsFile
        path: root.stateFolder.length > 0 ? root.stateFolder + "/settings.json" : ""
        atomicWrites: true
        blockLoading: true
        printErrors: false
        function save() {
            if (root.folderReady) setText(History.settingsText({gameBanners: root.gameBanners}));
        }
        function restoreSettings() {
            try {
                root.gameBanners = History.cleanSettings(JSON.parse(text())).gameBanners;
            } catch (error) {
                root.gameBanners = false;
            }
        }
    }
    // A quick reply the key bind asked for while this instance was not running.
    FileView {
        id: requestFile
        path: root.folder.length > 0 ? root.folder + "/quick-reply.request" : ""
        blockLoading: true
        printErrors: false
    }

    // ---- Startup: the pid file first, then the server
    readonly property var pidCommand: ["/bin/sh", "-c", "d=\"${XDG_RUNTIME_DIR:?}/goose-notify\" && mkdir -p -m 700 \"$d\" && chmod 700 \"$d\" "
                  + "&& umask 077 && : >> \"$d/modes.json\" && : >> \"$d/changed\" && chmod 600 \"$d/modes.json\" \"$d/changed\" "
                  + "&& { [ -z \"$2\" ] || { mkdir -p -m 700 \"$2\" && chmod 700 \"$2\" && : >> \"$2/settings.json\" && chmod 600 \"$2/settings.json\"; } 2>/dev/null; :; } "
                  + "&& printf '%s\\n%s\\n' \"$PPID\" \"$1\" > \"$d/notify.pid.$$\" && mv -f \"$d/notify.pid.$$\" \"$d/notify.pid\"",
                  "sh", "notifications" + (root.quickReplyReady ? " quick-reply" : ""), root.stateFolder]
    Process {
        id: pidWriter
        command: root.pidCommand
        onExited: code => {
            root.folderReady = code === 0;
            if (root.folderReady) {
                modesFile.save();
                settingsFile.save();
                root.touch();
                ownerCheck.kill = true;
                ownerCheck.running = true;
                requestStart.start();
            }
        }
    }
    // The same file again, once this instance is the one that owns the name: two starts at the same
    // moment (--no-duplicate is not atomic) both write it, and the last writer wins, which may be the
    // one that does not own the name. The callers of the pid file must find the owner.
    Process {
        id: pidRewrite
        command: root.pidCommand
    }
    function ownerBecame(mine) {
        if (mine === root.owner) return;
        root.owner = mine;
        if (mine && folderReady) pidRewrite.running = true;
        root.touch();
    }
    Component.onCompleted: {
        if (folder.length === 0) return;
        modesFile.restoreModes();
        settingsFile.restoreSettings();
        try {
            const at = parseInt(requestFile.text().trim(), 10);
            if (isFinite(at) && Date.now() - at >= 0 && Date.now() - at < 5000) startRequested = true;
        } catch (error) {
            // no request
        }
        pidWriter.running = true;
    }
    property bool startRequested: false
    Timer {
        id: requestStart
        interval: 400
        onTriggered: {
            if (!root.startRequested) return;
            root.startRequested = false;
            removeRequest.running = true;
            root.notice("Quick reply is starting");
            root.openQuickReply("");
        }
    }
    Process {
        id: removeRequest
        command: ["/bin/rm", "-f", root.folder + "/quick-reply.request"]
    }

    // ---- Owning the name. Quickshell registers it by itself, and takes it over from an owner that
    // leaves. The only thing done here is to stop a D-Bus-activated mako: the owner of the name is
    // asked (gdbus on the session bus), and only a process whose exe is exactly mako's gets SIGTERM.
    // (Exactly: a mako that was upgraded while it ran reads back "<exe> (deleted)", and is still mako.)
    // The answer also says whether the owner is another goose-notify (its command line names
    // notify.qml): then this instance is the second of two that started together, and leaves.
    Process {
        id: ownerCheck
        property bool kill: false
        command: ["/bin/sh", "-c",
                  "d=org.freedesktop.DBus; o=/org/freedesktop/DBus; "
                  + "a=$(gdbus call --session --dest $d --object-path $o --method $d.GetNameOwner org.freedesktop.Notifications 2>/dev/null) || { echo none; exit 0; }; "
                  + "n=$(printf %s \"$a\" | sed -n \"s/^('\\\\(.*\\\\)',)\\$/\\\\1/p\"); [ -n \"$n\" ] || { echo none; exit 0; }; "
                  + "p=$(gdbus call --session --dest $d --object-path $o --method $d.GetConnectionUnixProcessID \"$n\" 2>/dev/null "
                  + "| sed -n 's/.*uint32 \\([0-9][0-9]*\\).*/\\1/p'); [ -n \"$p\" ] || { echo none; exit 0; }; "
                  + "exe=$(readlink \"/proc/$p/exe\" 2>/dev/null); exe=${exe% (deleted)}; act=kept; peer=; "
                  + "if [ \"$3\" = 1 ] && [ \"$p\" != \"$1\" ] && [ \"$exe\" = \"$2\" ]; then kill -TERM \"$p\" 2>/dev/null && act=killed; fi; "
                  + "if [ \"$p\" != \"$1\" ] && grep -qa 'notify[.]qml' \"/proc/$p/cmdline\" 2>/dev/null; then peer=' peer'; fi; "
                  + "echo \"owner $p ${exe:-?} $act$peer\"",
                  "sh", String(Quickshell.processId), root.makoExe, kill ? "1" : "0"]
        stdout: StdioCollector {
            onStreamFinished: {
                const answer = History.parseOwner(text);
                const first = ownerCheck.kill;
                ownerCheck.kill = false;
                const mine = answer.pid === Quickshell.processId;
                root.ownerBecame(mine);
                // The same other goose-notify holding the name twice in a row: leave it to it.
                if (!mine && answer.peer && answer.pid === root.peerPid) {
                    root.leave(answer.pid);
                    return;
                }
                root.peerPid = !mine && answer.peer ? answer.pid : 0;
                // Two seconds in, every start-up write of a twin that began a moment later is done:
                // the owner writes the pid file and the change file once more, so they name it.
                if (!first && mine && !root.settled) {
                    root.settled = true;
                    pidRewrite.running = true;
                    root.touch();
                }
                if (first) {
                    recheck.interval = 2000;
                    recheck.start();
                } else if (!mine) {
                    recheck.interval = answer.peer ? 2000 : root.recheckMs;
                    recheck.start();
                }
            }
        }
    }
    property int peerPid: 0
    property bool settled: false
    // This instance is the second of two. If the pid file names it (it wrote last), the file is
    // pointed at the owner first, so nobody is sent to an instance that is about to be gone.
    function leave(ownerPid) {
        console.log("goose-notify: another instance owns the name; leaving");
        leaveFix.command = ["/bin/sh", "-c",
                            "d=\"${XDG_RUNTIME_DIR:?}/goose-notify\"; f=\"$d/notify.pid\"; "
                            + "[ \"$(sed -n 1p \"$f\" 2>/dev/null)\" = \"$1\" ] || exit 0; "
                            + "umask 077; printf '%s\\n%s\\n' \"$2\" \"$(sed -n 2p \"$f\")\" > \"$f.$$\" && mv -f \"$f.$$\" \"$f\"",
                            "sh", String(Quickshell.processId), String(ownerPid)];
        leaveTimer.start();
        leaveFix.running = true;
    }
    Process {
        id: leaveFix
        onExited: Qt.quit()
    }
    Timer {
        id: leaveTimer
        interval: 3000
        onTriggered: Qt.quit()
    }
    // Two seconds after the start (a stopped mako needs a moment to leave), then every 10 s while
    // another process still holds the name.
    Timer {
        id: recheck
        interval: 2000
        onTriggered: ownerCheck.running = true
    }

    // ---- The server: one per process, here only (it holds the name for the process's life)
    Loader {
        active: root.folderReady
        sourceComponent: NotificationServer {
            keepOnReload: true
            persistenceSupported: true
            bodySupported: true
            bodyMarkupSupported: true
            bodyHyperlinksSupported: true
            bodyImagesSupported: false
            actionsSupported: true
            actionIconsSupported: false
            imageSupported: true
            inlineReplySupported: true
            onNotification: n => root.arrive(n)
        }
    }

    NotificationCards {
        id: cards
        overlay: History.cardsLayer(root.modes) === "overlay"
        onActivated: id => root.activate(id)
        onMiddleActivated: id => root.middle(id)
        onDismissed: id => root.dismiss(id)
        onExpired: id => root.expire(id)
        onActionRequested: (id, action) => root.invoke(id, action)
        onReplyRequested: key => root.reply(key)
        onRemoved: root.fill()
    }

    // Quick reply lives in QuickReply.qml (its own lane): it opens on the Super+. shortcut it
    // registers itself, and on open() from a card's Reply or the IPC below.
    Loader {
        id: quickReply
        source: "QuickReply.qml"
    }
    Binding {
        target: quickReply.item
        property: "modes"
        value: root.modes
        when: quickReply.item !== null
    }
    // Reply to an app's own notification: its own file, so quick reply stays Messenger's alone.
    Loader {
        id: replyOverlay
        source: "NotificationReply.qml"
    }
    Binding {
        target: replyOverlay.item
        property: "modes"
        value: root.modes
        when: replyOverlay.item !== null
    }
    Connections {
        target: replyOverlay.item
        ignoreUnknownSignals: true
        function onSendRequested(id, text) { root.sendReply(id, text); }
        function onFinished(id, sent) { root.replyFinished(id, sent); }
    }
    // Super+. is Messenger's: it takes the keyboard from an open Reply (its words stay as a draft), and a click on
    // another monitor (QuickReply owns that shortcut) closes whichever overlay is up.
    Connections {
        target: quickReply.item
        ignoreUnknownSignals: true
        function onShownChanged() { if (quickReply.item.shown && root.replyReady) replyOverlay.item.close(); }
        function onDismissShortcut() { if (root.replyReady) replyOverlay.item.clickedAway(); }
    }

    IpcHandler {
        target: "notify"
        function snapshot(): string { return JSON.stringify(root.rows.slice(0, History.MAX_HISTORY).map(History.snapshotRow)); }
        function modes(): string { return JSON.stringify(root.modes); }
        function mode(name: string, on: bool): string { return root.setMode(name, on) ? "ok" : "invalid"; }
        function gameBanners(): string { return root.gameBanners ? "true" : "false"; }
        function setGameBanners(on: bool): string { root.setGameBanners(on); return "ok"; }
        function dismiss(id: int): string { root.dismiss(id); return "ok"; }
        function dismissAll(): string { root.dismissAll(); return "ok"; }
        function invoke(id: int, action: string): string { return root.invoke(id, action); }
        // A click on a notification-center row: ok, launched, unresolved or expired.
        function open(id: int): string { return root.openSender(id); }
        function restore(): string { return root.restore(); }
        function seen(): string { root.seen(); return "ok"; }
        // The Reply overlay on an app's own notification (what its card's Reply opens): ok, expired or unavailable.
        function reply(id: int): string { return root.openReply(id); }
        function quickReply(key: string): string { return root.openQuickReply(key.indexOf("gaggle:") === 0 ? key.slice(7) : key); }
        // Counts and ids only, never text: for checks and for the Task Manager.
        function status(): string {
            return JSON.stringify({cards: cards.ids(), queued: root.queue, rows: root.rows.length,
                                   alive: Object.keys(root.live).length, modes: root.modes, gameBanners: root.gameBanners,
                                   layer: cards.layerName, unseen: root.unseen,
                                   seq: root.seq, owner: root.owner, folderReady: root.folderReady,
                                   quickReply: root.quickReplyReady, reply: root.replyReady,
                                   replyOpen: root.replyReady ? replyOverlay.item.openId : 0, hovered: cards.hovered, more: cards.more,
                                   focusPending: root.pendingFocus !== null});
        }
        // Checks only (GOOSE_UISHOT=1): hold the card timers, send a card's own signals (what its pointer, its X,
        // its buttons and its countdown do), and draw the cards to a file.
        function hold(on: bool): string { if (!root.shooting) return "refused"; cards.paused = on; return "ok"; }
        function card(id: int, event: string): string {
            if (!root.shooting) return "refused";
            if (event === "activate") cards.activated(id);
            else if (event === "middle") cards.middleActivated(id);
            else if (event === "dismiss") cards.dismissed(id);
            else if (event === "expire") cards.expired(id);
            else if (event.indexOf("action:") === 0) cards.actionRequested(id, event.slice(7));
            else if (event.indexOf("reply:") === 0) cards.replyRequested(event.slice(6));
            else return "unknown";
            return "ok";
        }
        function capture(path: string): string { if (!root.shooting) return "refused"; cards.capture(path); return "ok"; }
        // Checks only: stand-in windows (a JSON object {list: [{address, appId, class, initialClass, workspace, activated,
        // focusHistoryID, initialTitle, mapped, hidden}]}; null puts Hyprland's own back) and a hook that records the windows it is
        // asked to focus or restore instead of moving the focus.
        function windows(json: string): string {
            if (!root.shooting) return "refused";
            root.focusCalls = [];
            if (json === "null") { root.focusWindows = null; root.focusHook = null; return "ok"; }
            // (An object, not a bare list: the IPC command line drops an argument that starts with "[".)
            let list = null;
            try { list = JSON.parse(json).list; } catch (error) { list = null; }
            if (!Array.isArray(list)) return "invalid";
            // (activate() is the foreign-toplevel call the real path makes when the hook is off: realFocus.)
            const note = w => { root.focusCalls = root.focusCalls.concat([{address: w.address, kind: "activate"}]); };
            root.focusWindows = list.map(w => ({address: w.address, wayland: w.appId ? {appId: w.appId, activate: () => note(w)} : null,
                                                workspace: {name: w.workspace || "1"}, activated: w.activated === true,
                                                lastIpcObject: {class: w.class || "", initialClass: w.initialClass || "", initialTitle: w.initialTitle || "",
                                                                focusHistoryID: w.focusHistoryID, mapped: w.mapped, hidden: w.hidden}}));
            root.focusHook = (window, kind) => { root.focusCalls = root.focusCalls.concat([{address: window.address, kind: kind}]); };
            return "ok";
        }
        // Checks only: with the hook off, focusing goes the real way, to the stand-in window's activate().
        function realFocus(on: bool): string {
            if (!root.shooting || root.focusWindows === null) return "refused";
            root.focusHook = on ? null : ((window, kind) => { root.focusCalls = root.focusCalls.concat([{address: window.address, kind: kind}]); });
            return "ok";
        }
        // Checks only: the desktop entry ids that exist (a JSON object {list: ["gaggle"]}); null puts the real ones back.
        // Launching then only records the id (launchLog).
        function launchables(json: string): string {
            if (!root.shooting) return "refused";
            root.launchCalls = [];
            if (json === "null") { root.launchables = null; return "ok"; }
            let list = null;
            try { list = JSON.parse(json).list; } catch (error) { list = null; }
            if (!Array.isArray(list)) return "invalid";
            root.launchables = list.map(name => String(name).toLowerCase());
            return "ok";
        }
        function launchLog(): string { return JSON.stringify(root.launchCalls); }
        function refreshes(): string { return String(root.refreshCount); }
        function focusLog(): string { return JSON.stringify(root.focusCalls); }
    }
}
