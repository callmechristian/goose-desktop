import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import "Logic.js" as Logic
import "EditLogic.js" as Edit
import "style"

// The GoOSe image viewer, host-agnostic: shell.qml puts it in a FloatingWindow (and tests could put
// it in any window). One list of photos (the folder of the file it was opened on, or the paths it
// was handed), one photo shown, and everything done to it:
//   - the picture (ImageStage: fit, zoom at the pointer, pan, rotate/flip of the view, animation),
//   - the controls the owner shows or hides with a click, t or a button (TopBar, Toolbar, Strip, the edge buttons, the "3 / 48" pill),
//   - the info panel, the folder grid, the right-click menu, the key guide, toasts with Undo,
//   - the file work, all through the helper (goose-view): copy, trash, rename, open with, send to (Messenger, the phone, an email),
//   - the Edit screen (Editor.qml: crop and mark up) in `edit` mode, and the saving of what it made.
// What decides things is in Logic.js (zoom math, navigation, key map, wording); this file wires it.
// Every key and button ends in act(name), which IPC (`viewer act`) and the tests use too.
FocusScope {
    id: viewer

    // ---- Host
    required property var helper           // Helper.qml
    required property var settings         // ViewerSettings.qml
    property bool shown: false              // the window is on screen (the host sets it)
    property bool fullscreen: false         // the window is full screen (the host sets it)
    signal showRequested()
    signal hideRequested()
    signal fullscreenRequested(bool on)

    // ---- The photos
    property var paths: []
    property int index: 0
    property bool explicit: false           // opened with several paths: they are the list, no folder scan
    readonly property string currentPath: paths.length > 0 ? paths[Logic.clampIndex(index, paths.length)] : ""
    readonly property string fileName: Logic.baseName(currentPath)
    readonly property string title: currentPath.length > 0 ? fileName + " — Viewer" : "Viewer"
    property string mode: "view"            // view | grid | edit
    property int viewId: 0                  // bumped when another photo comes on
    property int listSeq: 0
    property string listingKey: ""          // the folder + sort whose `list` is in flight ("" when none)
    // Counters for status (checks): a runaway shows here first.
    property int opens: 0                   // opens acted on
    property int openRepeats: 0             // identical opens swallowed (see openFromIpc)
    property int shows: 0                   // times the window was asked to show
    property int listCalls: 0               // `list` runs asked of the helper
    property string lastOpenJson: ""
    property double lastOpenAt: 0

    // ---- What is known about the current photo (the helper's `info`)
    property var info: null                 // null until answered, {} when it failed
    property var infoCache: ({})
    property bool infoOpen: false
    property string renameError: ""
    property var apps: []
    property bool appsKnown: false

    // ---- Send to: what the helper says can be reached, and the Messenger sheet's conversations
    property var sendTargets: null          // {phone: {name} | null, gaggle, email} from `helper send-targets`, null until known
    property double sendTargetsAt: 0
    property bool sendTargetsBusy: false
    property var gaggleChats: []            // from `helper gaggle-chats`, newest first
    property bool gaggleLoaded: false
    property string gaggleError: ""
    property int gaggleSeq: 0               // an answer that comes after the sheet closed is dropped
    property int sending: 0                 // sends in flight (a send to a chat can take a minute or more)

    // ---- Trash and undo
    // Batches, newest last: a Trash batch is {entries: [{token, path, index}], text}; a saved edit is
    // {kind: "saveCopy", original, copy, expect, text} or {kind: "overwrite", path, token, expect, text}; `expect` is
    // the helper's "stamp" ("SIZE,MTIME_NS") of the file the save wrote, so Undo only trashes that file. Undo (the key and the
    // toast's button) undoes the newest, whichever it is.
    property var trashStack: []
    property bool trashing: false
    // Qt's pixmap cache keys on the URL, so a file rewritten under its own path (an Overwrite and its undo, a new copy
    // under a name used before) is shown again under a new `?r=N`: path -> revision, read where file URLs are made.
    property var revisions: ({})

    // ---- Controls
    property bool slow: false               // a photo is taking long to decode: show a spinner
    property string lastToast: ""
    property string lastToastTone: ""

    readonly property bool animated: Logic.isAnimatedKind(currentPath)
    readonly property bool editing: topBar.renaming || toolbar.editing
    // Why this picture can't be edited, "" when it can: Crop and Mark up say it in their tooltips and act refuses with it.
    readonly property string editReason: Edit.unavailableReason({
        path: currentPath, failed: stage.failed, decoded: stage.decoded && stage.ready, frames: stage.frames,
        capped: stage.loadCap > 0 || (!!info && info.width * info.height > Edit.MAX_PIXELS),
        width: stage.natW, height: stage.natH})
    readonly property bool menuOpen: menu.visible || appsMenu.visible || sendMenu.visible || gaggleSheet.visible
    // Shown as the owner left it (settings.controls), except while a field is being edited and in the grid.
    readonly property bool controlsOn: Logic.controlsShown(settings.controls, editing || mode === "grid")
    readonly property int count: paths.length

    onEditingChanged: if (!editing) viewer.forceActiveFocus()

    // One click on the picture: toggle the controls, unless it landed on one of them, the info panel or a menu.
    function overControls(x, y) {
        const parts = [topBar, toolbar, strip, prevButton, nextButton, infoPanel];
        for (let i = 0; i < parts.length; ++i) {
            const part = parts[i];
            if (!part.visible)
                continue;
            const point = stage.mapToItem(part, x, y);
            if (part.contains(point))
                return true;
        }
        return false;
    }
    function tapStage(x, y) {
        if (mode !== "view" || menuOpen || guide.visible || overControls(x, y))
            return;
        toggleControls();
    }
    function toggleControls() {
        settings.remember({controls: !settings.controls});
    }

    // ---- Opening and listing

    // The IPC `open`: {"paths": [...], "index": 0}. "ok" or "invalid". The one and only place the window is
    // shown (never a binding, a timer or a helper's answer). The same request again within 1.5 s while the
    // window is up is swallowed (answered "ok", nothing done): a double click, or a loop somewhere else,
    // must not re-list, re-show or re-focus (2026-11-12: an open that re-opened itself held the pointer).
    function openFromIpc(json) {
        const request = Logic.parseOpen(json);
        if (!request)
            return "invalid";
        const now = Date.now();
        if (shown && json === lastOpenJson && now - lastOpenAt < 1500) {
            ++openRepeats;
            return "ok";
        }
        lastOpenJson = json;
        lastOpenAt = now;
        ++opens;
        openPaths(request.paths, request.index);
        ++shows;
        showRequested();
        return "ok";
    }
    function openPaths(list, at) {
        explicit = list.length > 1;
        trashStack = [];
        trashing = false;
        editor.end();
        mode = "view";
        paths = list.slice();
        showAt(at);
        if (!explicit)
            listFolder(list[at]);
    }
    // The photo list of `path`'s folder in the chosen order, keeping `path` on screen. Asked once per open and
    // once per sort change, only from those two; a second ask for the same folder and sort while the first is
    // in flight is dropped. The answer sets the list and the place; it never asks again.
    function listFolder(path) {
        const key = path + "\n" + settings.sort;
        if (listingKey === key)
            return;
        listingKey = key;
        ++listCalls;
        const seq = ++listSeq;
        helper.run(["list", path, "--sort", settings.sort], reply => {
            if (seq !== listSeq)
                return;
            listingKey = "";
            if (explicit)
                return;
            const data = reply.data;
            if (reply.code !== 0 || !data || !Array.isArray(data.paths) || data.paths.length === 0)
                return;
            // The photo on screen stays on screen; only its place in the list changes.
            const keep = currentPath;
            paths = data.paths;
            let at = data.paths.indexOf(keep);
            if (at < 0 && keep === path)
                at = typeof data.index === "number" ? data.index : 0;
            index = Logic.clampIndex(at, paths.length);
        });
    }
    function showAt(at) {
        index = Logic.clampIndex(at, paths.length);
        ++viewId;
        loadInfoSoon();
    }
    function go(at) {
        const next = Logic.clampIndex(at, paths.length);
        if (next === index)
            return;
        showAt(next);
    }

    // ---- Info

    function loadInfoSoon() {
        const path = currentPath;
        if (path.length === 0) {
            info = null;
            return;
        }
        if (infoCache[path] !== undefined) {
            info = infoCache[path];
            return;
        }
        info = null;
        infoTimer.restart();
    }
    function loadInfo() {
        const path = currentPath;
        if (path.length === 0)
            return;
        helper.run(["info", path], reply => {
            const data = reply.code === 0 && reply.data && typeof reply.data === "object" ? reply.data : {};
            const cache = Object.assign({}, infoCache);
            const keys = Object.keys(cache);
            if (keys.length > 200)
                delete cache[keys[0]];
            cache[path] = data;
            infoCache = cache;
            if (currentPath === path)
                info = data;
        });
    }
    function loadApps() {
        const path = currentPath;
        if (path.length === 0)
            return;
        helper.run(["apps", path], reply => {
            if (currentPath !== path)
                return;
            apps = reply.code === 0 && reply.data && Array.isArray(reply.data.apps) ? reply.data.apps : [];
            appsKnown = true;
        });
    }

    // ---- Words for the user

    // `long`: stays longer (a reason the person has to read).
    function notify(text, tone, long) {
        undoToast.hide();
        toast.duration = long ? 6000 : 3000;
        toast.show(text, tone || "neutral");
        lastToast = text;
        lastToastTone = tone || "neutral";
    }
    // A message that stays until the next one: "Sending to Ana..." (a send can take a minute).
    function notifyBusy(text) {
        undoToast.hide();
        toast.duration = 0;
        toast.show(text, "neutral");
        lastToast = text;
        lastToastTone = "neutral";
    }
    function failure(what, reply, long) {
        const detail = reply && reply.error ? reply.error : "";
        notify(detail.length > 0 ? what + ": " + detail : what, "danger", long);
    }

    // ---- File work

    function copyWith(command, label, path) {
        if (!path)
            return;
        helper.run([command, path], reply => {
            if (reply.code === 0)
                notify(label, "success");
            else
                failure("Couldn't copy", reply);
        });
    }
    function copyFiles(indices, forFiles) {
        const list = indices.map(i => paths[i]).filter(p => !!p);
        if (list.length === 0)
            return;
        // copy-file: text/uri-list (chats, browsers); copy-for-files: what a file manager's Paste takes.
        helper.run([forFiles ? "copy-for-files" : "copy-file"].concat(list), reply => {
            if (reply.code === 0)
                notify(forFiles ? (list.length === 1 ? "Copied for Files" : list.length + " files copied for Files")
                                : (list.length === 1 ? "Copied file" : "Copied " + list.length + " files"), "success");
            else
                failure("Couldn't copy", reply);
        });
    }
    function showInFolder() {
        if (currentPath.length === 0)
            return;
        helper.run(["show-in-folder", currentPath], reply => {
            if (reply.code !== 0)
                failure("Couldn't open the folder", reply);
        });
    }
    function openWith(desktopId) {
        if (currentPath.length === 0 || desktopId.length === 0)
            return;
        helper.run(["open-with", desktopId, currentPath], reply => {
            if (reply.code !== 0)
                failure("Couldn't open it", reply);
        });
    }
    // ---- Send to (Messenger, your phone, a new email)

    // The helper's send-targets answer, asked again (at most every few seconds) when a Send menu opens: what can be reached
    // now. null until it has answered; then nothing is blocked and the helper says why if a send can't work.
    function refreshSendTargets(force) {
        const now = Date.now();
        if (sendTargetsBusy || (!force && sendTargets !== null && now - sendTargetsAt < 4000))
            return;
        sendTargetsBusy = true;
        helper.run(["send-targets"], reply => {
            sendTargetsBusy = false;
            const data = reply.code === 0 && reply.data && typeof reply.data === "object" ? reply.data : null;
            if (!data)
                return;
            sendTargets = {phone: data.phone && typeof data.phone === "object" ? {name: String(data.phone.name || "")} : null,
                           gaggle: data.gaggle === true, email: data.email === true};
            sendTargetsAt = Date.now();
        });
    }
    function phoneName() {
        return sendTargets && sendTargets.phone && sendTargets.phone.name ? sendTargets.phone.name : "your phone";
    }
    // The photo(s) a Send to acts on: the one on screen, or the grid's selection.
    function sendSources(fromGrid) {
        if (fromGrid)
            return grid.targets().map(i => paths[i]).filter(p => typeof p === "string" && p.length > 0);
        return currentPath.length > 0 ? [currentPath] : [];
    }
    // One door for the three rows. A row the targets say can't work answers with its reason instead.
    function sendVia(kind, list) {
        if (list.length === 0)
            return;
        const reason = Logic.sendReason(kind, sendTargets);
        if (reason.length > 0) {
            notify(reason, "neutral");
            return;
        }
        if (kind === "gaggle")
            openGaggleSheet(list);
        else if (kind === "phone")
            sendToPhone(list);
        else if (kind === "email")
            sendByEmail(list);
    }
    function openSendMenu() {
        refreshSendTargets();
        menu.close();
        appsMenu.close();
        if (mode === "grid")
            sendMenu.popup(grid.sendAnchor, grid.sendAnchor.width - sendMenu.implicitWidth, grid.sendAnchor.height + Theme.s1);
        else if (controlsOn && toolbar.visible)
            sendMenu.popup(toolbar.sendAnchor, 0, -sendMenu.implicitHeight - Theme.s2);
        else
            sendMenu.popup(stage, (stage.width - sendMenu.implicitWidth) / 2, (stage.height - sendMenu.implicitHeight) / 2);
    }
    // The time limits of the long helper calls (ms). The helper's own deadlines are well inside them (goose-view: 170 s for
    // Messenger, 120 s for the phone). GOOSE_VIEWER_LIMIT_SCALE (0..1) shrinks them, for checks.
    readonly property real limitScale: {
        const scale = Number(Quickshell.env("GOOSE_VIEWER_LIMIT_SCALE"));
        return scale > 0 && scale <= 1 ? scale : 1;
    }
    function sendToPhone(list) {
        const name = phoneName();
        notifyBusy("Sending to " + name + "\u2026");
        ++sending;
        helper.run(["phone-send"].concat(list), reply => {
            sending = Math.max(0, sending - 1);
            const outcome = Logic.phoneOutcome(reply, list.length, name);
            notify(outcome.text, outcome.tone, outcome.tone !== "success");
        }, 150000 * limitScale);
    }
    function sendByEmail(list) {
        const tooMany = Logic.emailTooMany(list.length);
        if (tooMany.length > 0) {
            notify(tooMany, "neutral", true);
            return;
        }
        helper.run(["email"].concat(list), reply => {
            if (reply.code === 0)
                notify("Opening a new email", "neutral");
            else
                failure("Couldn't start an email", reply, true);
        }, 15000);
    }

    // The Messenger sheet: the conversations are loaded when it opens (`helper gaggle-chats`), the send is one `helper
    // gaggle-send` (the text goes with the first photo). It closes at once on Send; the toasts say how it went. No Undo:
    // a message can't be taken back from here.
    function openGaggleSheet(list) {
        menu.close();
        appsMenu.close();
        sendMenu.close();
        gaggleChats = [];
        gaggleLoaded = false;
        gaggleError = "";
        gaggleSheet.begin(list);
        gaggleSheet.open();
        const seq = ++gaggleSeq;
        helper.run(["gaggle-chats"], reply => {
            if (seq !== gaggleSeq)
                return;
            if (reply.code === 0 && reply.data && Array.isArray(reply.data.chats)) {
                gaggleChats = reply.data.chats;
                gaggleError = "";
            } else {
                gaggleChats = [];
                gaggleError = reply.error.length > 0 ? reply.error : "Gaggle isn't running.";
            }
            gaggleLoaded = true;
        });
    }
    function sendToGaggle(id, name, text, list) {
        gaggleSheet.close();
        notifyBusy("Sending to " + name + "\u2026");
        ++sending;
        const args = ["gaggle-send", id].concat(text.length > 0 ? ["--text", text] : []).concat(list);
        helper.run(args, reply => {
            sending = Math.max(0, sending - 1);
            const outcome = Logic.gaggleOutcome(reply, name);
            notify(outcome.text, outcome.tone, outcome.tone !== "success");
        }, 200000 * limitScale);
    }
    // The sheet's acts (for checks): query, select, text, move, send, cancel. "invalid" while the sheet is not open.
    function gaggleAct(name, arg) {
        if (!gaggleSheet.opened)            // not while it fades in or out: a send then would outlive Cancel
            return "invalid";
        switch (name) {
        case "gaggleQuery": gaggleSheet.setQuery(String(arg || "")); return "ok";
        case "gaggleText": gaggleSheet.setMessage(String(arg || "")); return "ok";
        case "gaggleSelect": return gaggleSheet.select(String(arg || "")) ? "ok" : "invalid";
        case "gaggleMove":
            if (arg !== "up" && arg !== "down")
                return "invalid";
            gaggleSheet.move(arg === "up" ? -1 : 1);
            return "ok";
        case "gaggleSend": return gaggleSheet.submit() ? "ok" : "invalid";
        case "gaggleCancel": gaggleSheet.close(); return "ok";
        default: return "unknown";
        }
    }

    function placeLink() {
        if (info && Logic.have(info.lat) && Logic.have(info.lon))
            Quickshell.execDetached(["xdg-open", Logic.placeUrl(info.lat, info.lon)]);
    }

    // Moves the photos at `indices` to the Trash (one helper call each), then lands on the next one.
    function trashAt(indices) {
        const wanted = indices.filter(i => i >= 0 && i < paths.length);
        if (wanted.length === 0 || trashing)
            return;
        trashing = true;
        const done = [];
        const failed = [];
        let waiting = wanted.length;
        wanted.forEach(i => {
            const path = paths[i];
            helper.run(["trash", path], reply => {
                if (reply.code === 0 && reply.data && typeof reply.data.token === "string")
                    done.push({token: reply.data.token, path: path, index: i});
                else
                    failed.push({path: path, reply: reply});
                if (--waiting === 0)
                    trashed(done, failed, wanted.length);
            });
        });
    }
    function trashed(done, failed, total) {
        trashing = false;
        if (done.length === 0) {
            failure("Couldn't move " + (total === 1 ? Logic.baseName(failed[0].path) : total + " photos") + " to Trash", failed[0].reply);
            return;
        }
        done.sort((a, b) => a.index - b.index);
        const removed = done.map(e => e.index);
        const next = Logic.indexAfterRemoval(index, paths.length, removed);
        const wasShown = removed.indexOf(index) >= 0;
        paths = Logic.without(paths, removed);
        index = Logic.clampIndex(next, paths.length);
        if (wasShown || mode === "grid") {
            ++viewId;
            loadInfoSoon();
        }
        grid.clearSelection();
        grid.cursor = Logic.clampIndex(grid.cursor, paths.length);
        const text = done.length === 1 ? "Moved " + Logic.baseName(done[0].path) + " to Trash" : "Moved " + done.length + " photos to Trash";
        trashStack = trashStack.concat([{entries: done, text: text}]);
        toast.hide();
        undoToast.iconName = "trash";
        undoToast.show(failed.length > 0 ? text + " (" + failed.length + " failed)" : text);
        lastToast = text;
        lastToastTone = "neutral";
    }
    // Undo: the last batch comes back from the Trash into its places, and the viewer returns to it.
    function undoTrash() {
        if (trashStack.length === 0 || trashing)
            return;
        const batch = trashStack[trashStack.length - 1];
        trashStack = trashStack.slice(0, trashStack.length - 1);
        if (batch.kind === "saveCopy") {
            undoSavedCopy(batch);
            return;
        }
        if (batch.kind === "overwrite") {
            undoOverwrite(batch);
            return;
        }
        trashing = true;
        const back = [];
        let waiting = batch.entries.length;
        batch.entries.forEach(entry => {
            helper.run(["untrash", entry.token], reply => {
                if (reply.code === 0 && reply.data && typeof reply.data.path === "string")
                    back.push({path: reply.data.path, index: entry.index});
                if (--waiting === 0)
                    restored(back, batch);
            });
        });
    }
    function restored(back, batch) {
        trashing = false;
        if (back.length === 0) {
            failure("Couldn't restore from the Trash", null);
            return;
        }
        paths = Logic.restoreInto(paths, back);
        const first = Math.min.apply(null, back.map(e => e.index));
        mode = "view";
        showAt(first);
        const text = back.length === 1 ? "Restored " + Logic.baseName(back[0].path) : "Restored " + back.length + " photos";
        notify(text, "success");
    }

    function renameTo(name) {
        const current = fileName;
        const problem = Logic.nameProblem(name, current);
        if (problem === "same") {
            renameError = "";
            topBar.endRename();
            return;
        }
        if (problem.length > 0) {
            renameError = problem;
            return;
        }
        const path = currentPath;
        helper.run(["rename", path, name], reply => {
            if (reply.code === 0 && reply.data && typeof reply.data.path === "string") {
                if (currentPath !== path && paths.indexOf(path) < 0)
                    return;
                const at = paths.indexOf(path);
                const list = paths.slice();
                list[at] = reply.data.path;
                const cache = Object.assign({}, infoCache);
                if (cache[path] !== undefined) {
                    cache[reply.data.path] = cache[path];
                    delete cache[path];
                    infoCache = cache;
                }
                paths = list;
                renamedInStack(path, reply.data.path);
                if (editor.active && editor.path === path)
                    editor.path = reply.data.path;
                renameError = "";
                topBar.endRename();
                viewer.forceActiveFocus();
            } else {
                renameError = reply.error.length > 0 ? reply.error : "Couldn't rename";
            }
        });
    }

    // A renamed file keeps its Undo: the entries that name the old path (a copy that was saved, an overwritten file)
    // follow it, or Undo would look for, and trash, whatever is at the old name now.
    function renamedInStack(from, to) {
        trashStack = trashStack.map(batch => {
            if (batch.kind === "saveCopy")
                return Object.assign({}, batch, {copy: batch.copy === from ? to : batch.copy,
                                                 original: batch.original === from ? to : batch.original});
            if (batch.kind === "overwrite" && batch.path === from)
                return Object.assign({}, batch, {path: to});
            return batch;
        });
    }

    // ---- Edit (crop and mark up; the screen itself is Editor.qml)

    function bumpRevision(path) {
        const next = Object.assign({}, revisions);
        next[path] = (next[path] || 0) + 1;
        revisions = next;
    }
    function forgetInfo(path) {
        const cache = Object.assign({}, infoCache);
        delete cache[path];
        infoCache = cache;
    }
    // Crop (c) and Mark up (e): into the Edit screen with that tool, or the reason it can't be. Already editing, it
    // only picks the tool.
    function enterEdit(tool) {
        if (mode === "edit") {
            editor.setTool(tool);
            return;
        }
        if (mode !== "view")
            return;
        if (editReason.length > 0) {
            notify(editReason, "neutral");
            return;
        }
        menu.close();
        appsMenu.close();
        guide.close();
        topBar.endRename();
        toolbar.endEdit();
        toast.hide();
        undoToast.hide();
        editor.begin({path: currentPath, natW: stage.natW, natH: stage.natH, quarter: stage.quarter,
                      flipped: stage.flipped, tool: tool});
        mode = "edit";
        viewer.forceActiveFocus();
    }
    function leaveEdit() {
        editor.end();
        mode = "view";
        viewer.forceActiveFocus();
    }
    // Cancel: back at once with nothing to lose, else ask first.
    function cancelEdit() {
        editor.commitText();
        if (editor.dirty)
            editor.confirm = true;
        else
            leaveEdit();
    }
    // Every Edit act. Outside edit mode they are "invalid". While a save runs, or the discard question is up, only
    // the answer counts.
    function editAct(name, arg) {
        const names = ["editTool", "editInk", "editRatio", "editTurnRatio", "editUndo", "editRedo", "editSave", "editOverwrite",
                       "editCancel", "editEscape", "editDiscard", "editKeep", "editSetCrop", "editAddOp"];
        if (names.indexOf(name) < 0)
            return "unknown";
        if (mode !== "edit")
            return "invalid";
        if (editor.saving !== "")
            return "ok";
        if (editor.confirm) {
            if (name === "editKeep" || name === "editEscape")
                editor.confirm = false;
            else if (name === "editDiscard")
                leaveEdit();
            return "ok";
        }
        if (name === "editEscape" && editor.typing) {
            editor.cancelText();
            return "ok";
        }
        if (name !== "editInk")
            editor.commitText();
        switch (name) {
        case "editTool": return editor.setTool(String(arg || "")) ? "ok" : "invalid";
        case "editInk": return editor.setInk(String(arg || "")) ? "ok" : "invalid";
        case "editRatio": return editor.setRatio(String(arg || "")) ? "ok" : "invalid";
        case "editTurnRatio":
            if (editor.turnReason.length > 0)
                notify(editor.turnReason, "neutral");
            else
                editor.turnRatio();
            break;
        case "editUndo": editor.undo(); break;
        case "editRedo": editor.redo(); break;
        case "editSave": saveEdit("copy"); break;
        case "editOverwrite": saveEdit("overwrite"); break;
        case "editCancel": case "editEscape": cancelEdit(); break;
        case "editSetCrop": return editor.setCropText(String(arg || "")) ? "ok" : "invalid";
        case "editAddOp": return editor.addOpJson(String(arg || "")) ? "ok" : "invalid";
        default: break;       // editDiscard and editKeep with nothing asked
        }
        return "ok";
    }

    // Save copy / Overwrite: the marks become a PNG (when there are any besides blurs), then the helper's save-edit
    // writes the picture; see goose-view helper save-edit. Failing stays in the editor with the helper's message.
    function saveEdit(saveMode) {
        if (mode !== "edit" || editor.saving !== "")
            return;
        if (saveMode === "overwrite" && !editor.canOverwrite) {
            notify(editor.overwriteReason, "neutral");
            return;
        }
        const session = editor.session;
        const path = editor.path;           // the file the editor was opened on, whatever the list does meanwhile
        editor.saving = saveMode;
        editor.exportOverlay(overlay => {
            if (editor.session !== session || !editor.active) {
                if (overlay)
                    Quickshell.execDetached(["rm", "-f", overlay]);
                return;
            }
            if (overlay === null) {
                editor.saving = "";
                notify("Couldn't prepare your marks", "danger");
                return;
            }
            const spec = Edit.saveSpec({source: path, quarter: editor.quarter, flip: editor.flipped, crop: editor.crop,
                                        width: editor.picW, height: editor.picH, ops: editor.ops, overlay: overlay, mode: saveMode});
            helper.run(["save-edit", JSON.stringify(spec)], reply => editSaved(session, path, saveMode, overlay, reply));
        });
    }
    function editSaved(session, original, saveMode, overlay, reply) {
        const data = reply.data;
        const ok = reply.code === 0 && !!data && typeof data.path === "string" && data.path.length > 0;
        const here = editor.session === session && mode === "edit";
        if (!ok) {
            if (overlay.length > 0)
                Quickshell.execDetached(["rm", "-f", overlay]);
            if (here)
                editor.saving = "";
            if (reply.code === 2 && reply.error.length > 0)
                notify(reply.error, "danger");
            else
                failure("Couldn't save", reply);
            return;
        }
        if (here)
            leaveEdit();
        const expect = typeof data.stamp === "string" ? data.stamp : "";
        if (saveMode === "overwrite")
            savedOver(data.path, data.token, expect);
        else
            savedCopy(original, data.path, expect);
    }
    function showUndo(text) {
        toast.hide();
        undoToast.iconName = "save";
        undoToast.show(text);
        lastToast = text;
        lastToastTone = "success";
    }
    // The copy joins the list right after the original and is shown; in a folder listing the folder is listed again
    // (the copy keeps its place on screen).
    function savedCopy(original, copy, expect) {
        const text = Edit.savedText("copy", Logic.baseName(copy));
        bumpRevision(copy);
        const at = paths.indexOf(original);
        if (at < 0) {
            notify(text, "success");
            return;
        }
        if (paths.indexOf(copy) < 0) {
            const list = paths.slice();
            list.splice(at + 1, 0, copy);
            paths = list;
        }
        index = Logic.clampIndex(paths.indexOf(copy), paths.length);
        ++viewId;
        loadInfoSoon();
        if (!explicit && Logic.dirPath(copy) === Logic.dirPath(original))
            listFolder(copy);
        trashStack = trashStack.concat([{kind: "saveCopy", original: original, copy: copy, expect: expect, text: text}]);
        showUndo(text);
    }
    function savedOver(path, token, expect) {
        const text = Edit.savedText("overwrite", Logic.baseName(path));
        bumpRevision(path);
        forgetInfo(path);
        if (currentPath === path) {
            ++viewId;
            loadInfoSoon();
        }
        if (typeof token !== "string" || token.length === 0) {
            notify(text, "success");
            return;
        }
        trashStack = trashStack.concat([{kind: "overwrite", path: path, token: token, expect: expect, text: text}]);
        showUndo(text);
    }
    // An Undo step the helper refused (exit 2: the file is gone, was changed, can't be restored) is not tried again,
    // it is dropped with the reason; any other failure leaves it on the stack.
    function undoFailed(batch, what, reply) {
        if (reply.code !== 2)
            trashStack = trashStack.concat([batch]);
        failure(what, reply);
    }
    // Undo of Save copy: the copy goes to the Trash (only if it is still the file that was saved), the list drops it
    // and the original is shown.
    function undoSavedCopy(batch) {
        trashing = true;
        helper.run(trashArgs(batch.copy, batch.expect), reply => {
            trashing = false;
            if (reply.code !== 0) {
                undoFailed(batch, "Couldn't remove " + Logic.baseName(batch.copy), reply);
                return;
            }
            const at = paths.indexOf(batch.copy);
            if (at >= 0) {
                const shown = currentPath;
                paths = Logic.without(paths, [at]);
                const target = shown === batch.copy ? batch.original : shown;
                const place = paths.indexOf(target);
                index = Logic.clampIndex(place >= 0 ? place : at, paths.length);
                if (shown === batch.copy) {
                    ++viewId;
                    loadInfoSoon();
                }
                grid.clearSelection();
                grid.cursor = Logic.clampIndex(grid.cursor, paths.length);
            }
            notify("Removed " + Logic.baseName(batch.copy), "success");
        });
    }
    function trashArgs(path, expect) {
        return expect && expect.length > 0 ? ["trash", path, "--expect", expect] : ["trash", path];
    }
    // Undo of Overwrite, in an order that can't end with nothing at the path: the original must be restorable
    // (--check), then the edited file (still the one that was saved) goes to the Trash, then the original comes
    // back; if that fails, the edited file is put back.
    function undoOverwrite(batch) {
        trashing = true;
        helper.run(["untrash", batch.token, "--check"], checked => {
            if (checked.code !== 0) {
                trashing = false;
                undoFailed(batch, "Couldn't bring back the original", checked);
                return;
            }
            helper.run(trashArgs(batch.path, batch.expect), first => {
                if (first.code !== 0) {
                    trashing = false;
                    undoFailed(batch, "Couldn't undo the edit", first);
                    return;
                }
                const editedToken = first.data && typeof first.data.token === "string" ? first.data.token : "";
                helper.run(["untrash", batch.token], second => {
                    if (second.code === 0) {
                        trashing = false;
                        bumpRevision(batch.path);
                        forgetInfo(batch.path);
                        if (currentPath === batch.path) {
                            ++viewId;
                            loadInfoSoon();
                        }
                        notify("Restored " + Logic.baseName(batch.path), "success");
                        return;
                    }
                    if (editedToken.length === 0) {
                        trashing = false;
                        failure("Couldn't bring back the original", second);
                        return;
                    }
                    helper.run(["untrash", editedToken], third => {
                        trashing = false;
                        bumpRevision(batch.path);
                        forgetInfo(batch.path);
                        if (currentPath === batch.path) {
                            ++viewId;
                            loadInfoSoon();
                        }
                        if (third.code === 0)
                            failure("Couldn't bring back the original, your edit stays", second);
                        else
                            failure("Couldn't bring back the original, and your edit is in the Trash", second);
                    });
                });
            });
        });
    }

    // ---- Grid

    function folderTitle() {
        if (paths.length === 0)
            return "";
        const dir = Logic.dirPath(paths[0]);
        return paths.every(p => Logic.dirPath(p) === dir) ? Logic.folderName(paths[0]) : "Photos";
    }
    function openGrid() {
        if (paths.length === 0)
            return;
        mode = "grid";
        grid.current = index;
        grid.begin();
    }
    function closeGrid(at) {
        if (at !== undefined && at >= 0)
            showAt(at);
        mode = "view";
        viewer.forceActiveFocus();
    }
    function pickSort(id) {
        settings.remember({sort: id});
        trashStack = [];
        if (!explicit && currentPath.length > 0)
            listFolder(currentPath);
    }

    // ---- Leaving

    // Esc closes the topmost thing: the grid, the info panel, full screen, and last the window.
    function dismissTop() {
        if (gaggleSheet.visible) {
            gaggleSheet.close();
        } else if (guide.visible) {
            guide.close();
        } else if (mode === "grid") {
            closeGrid();
        } else if (infoOpen) {
            infoOpen = false;
        } else if (fullscreen) {
            fullscreenRequested(false);
        } else {
            hide();
        }
    }
    function hide() {
        menu.close();
        appsMenu.close();
        sendMenu.close();
        gaggleSheet.close();
        guide.close();
        topBar.endRename();
        toolbar.endEdit();
        toast.hide();
        undoToast.hide();
        editor.end();
        mode = "view";
        hideRequested();
    }

    // ---- One door for every key, button and test

    function act(name, arg) {
        // "editTool:arrow" is "editTool" with the argument "arrow" (what a key or a button raises).
        if (!arg && name.indexOf(":") > 0) {
            arg = name.slice(name.indexOf(":") + 1);
            name = name.slice(0, name.indexOf(":"));
        }
        if (name.indexOf("gaggle") === 0)
            return gaggleAct(name, arg);
        if (name.indexOf("edit") === 0)
            return editAct(name, arg);
        // Editing: the Edit screen's keys and buttons only; nothing navigates, trashes or renames.
        if (mode === "edit") {
            switch (name) {
            case "crop": enterEdit("crop"); break;
            case "markup": enterEdit("arrow"); break;
            case "escape": return editAct("editEscape", "");
            case "fullscreen": fullscreenRequested(!fullscreen); break;
            default: break;
            }
            return "ok";
        }
        switch (name) {
        case "crop": enterEdit("crop"); break;
        case "markup": enterEdit("arrow"); break;
        case "prev": go(index - 1); break;
        case "next": go(index + 1); break;
        case "first": go(0); break;
        case "last": go(paths.length - 1); break;
        case "fit": stage.fit(); break;
        case "actual": stage.setActual(); break;
        case "toggleFit": stage.toggleFit(); break;
        case "zoomIn": stage.zoomStep(1); break;
        case "zoomOut": stage.zoomStep(-1); break;
        case "setPercent": stage.setPercent(Number(arg) / 100); break;
        case "fullscreen": fullscreenRequested(!fullscreen); break;
        case "background": settings.remember({background: Logic.nextBackground(settings.background)}); break;
        case "rotateRight": stage.rotate(1); break;
        case "rotateLeft": stage.rotate(-1); break;
        case "flip": stage.flip(); break;
        case "pause": stage.paused = !stage.paused; break;
        case "info": infoOpen = !infoOpen; break;
        case "toggleControls": toggleControls(); break;
        // Test doors: what the stage's click handlers call, at the picture's centre or over a named control.
        case "stageTap": {
            const over = {topBar: topBar, toolbar: toolbar, strip: strip}[String(arg)];
            const point = over ? over.mapToItem(stage, over.width / 2, over.height / 2) : Qt.point(stage.width / 2, stage.height / 2);
            tapStage(point.x, point.y);
            break;
        }
        case "stageDoubleTap": stage.doubleTap(stage.width / 2, stage.height / 2); break;
        case "grid": if (mode === "grid") closeGrid(); else openGrid(); break;
        case "rename":
            if (mode === "view" && currentPath.length > 0) {
                renameError = "";
                topBar.beginRename();
            }
            break;
        case "renameTo": renameTo(String(arg || "")); break;
        case "trash": if (mode === "view") trashAt([index]); break;
        case "undo": undoTrash(); break;
        case "copyImage": copyWith("copy-image", "Copied image", currentPath); break;
        case "copyPath": copyWith("copy-path", "Copied path", currentPath); break;
        case "copyFile": copyFiles([index]); break;
        case "copyForFiles": copyFiles([index], true); break;
        case "showInFolder": showInFolder(); break;
        case "openWith": openWith(String(arg || "")); break;
        // Send to. The doors: the toolbar's button (sendMenu), the right-click menu's submenu and the rows sendGaggle,
        // sendPhone, sendEmail act on the photo on screen; the grid's Send selected button (gridSendMenu) and
        // gridSendGaggle, gridSendPhone, gridSendEmail on its selection (the cursor's tile when nothing is selected).
        case "contextMenu":     // the right-click menu, at the picture's centre (for checks)
            if (mode === "view") {
                loadApps();
                refreshSendTargets();
                menu.popup(stage, stage.width / 2, stage.height / 2);
            }
            break;
        case "sendMenu": if (mode === "view") openSendMenu(); break;
        case "gridSendMenu": if (mode === "grid") openSendMenu(); break;
        case "sendGaggle": case "sendPhone": case "sendEmail":
            if (mode === "view")
                sendVia(name.slice(4).toLowerCase(), sendSources(false));
            break;
        case "gridSendGaggle": case "gridSendPhone": case "gridSendEmail":
            if (mode === "grid")
                sendVia(name.slice(8).toLowerCase(), sendSources(true));
            break;
        case "help": guide.open(); break;
        case "escape": dismissTop(); break;
        case "hide": hide(); break;
        case "gridLeft": grid.move("left", false); break;
        case "gridRight": grid.move("right", false); break;
        case "gridUp": grid.move("up", false); break;
        case "gridDown": grid.move("down", false); break;
        case "gridExtendLeft": grid.move("left", true); break;
        case "gridExtendRight": grid.move("right", true); break;
        case "gridExtendUp": grid.move("up", true); break;
        case "gridExtendDown": grid.move("down", true); break;
        case "gridFirst": grid.setCursor(0, false); break;
        case "gridLast": grid.setCursor(paths.length - 1, false); break;
        case "gridOpen": closeGrid(grid.cursor); break;
        case "gridToggle": grid.toggleCursor(); break;
        case "gridSelectAll": grid.selectAll(); break;
        case "gridCopy": case "copySelection": copyFiles(grid.targets()); break;
        case "gridCopyForFiles": case "copySelectionForFiles": copyFiles(grid.targets(), true); break;
        case "gridTrash": case "trashSelection": trashAt(grid.targets()); break;
        case "sort": pickSort(String(arg || "")); break;
        case "tileBigger": settings.remember({tile: Logic.stepTile(settings.tile, 1)}); break;
        case "tileSmaller": settings.remember({tile: Logic.stepTile(settings.tile, -1)}); break;
        default: return "unknown";
        }
        return "ok";
    }

    function sendStatus() {
        const rows = list => list.map(row => ({kind: row.kind, text: row.text, reason: row.reason, note: row.note}));
        return {targets: sendTargets, menuOpen: sendMenu.visible, menuRows: rows(sendMenu.rows),
                contextMenuOpen: menu.visible, contextMenuRows: rows(menu.sendMenu.rows),
                sheetOpen: gaggleSheet.opened, query: gaggleSheet.query,
                chats: gaggleSheet.shown.map(chat => ({id: chat.id, name: chat.name, networks: Logic.networksLabel(chat.networks)})),
                total: gaggleChats.length, loaded: gaggleLoaded, error: gaggleError, selected: gaggleSheet.selected,
                text: gaggleSheet.message, sources: gaggleSheet.sources, sending: sending};
    }
    function statusJson() {
        return JSON.stringify({
            visible: shown, path: currentPath, index: index, count: paths.length, mode: mode,
            explicit: explicit, sort: settings.sort, background: settings.background,
            zoom: Math.round(stage.viewScale * 100), view: stage.mode, quarter: stage.quarter, flipped: stage.flipped,
            loaded: stage.ready, failed: stage.failed, controls: controlsOn, controlsWanted: settings.controls, info: infoOpen,
            infoLoaded: info !== null, renaming: topBar.renaming, renameError: renameError,
            toast: lastToast, toastTone: lastToastTone, undo: trashStack.length, undoShown: undoToast.shown,
            fullscreen: fullscreen, selected: grid.selected.length, tile: settings.tile, helperRunning: helper.running,
            helperServed: helper.served, apps: apps.length, send: sendStatus(), opens: opens, openRepeats: openRepeats, shows: shows,
            listCalls: listCalls, helperTripped: helper.tripped,
            edit: mode === "edit" ? editor.statusObject() : null, editReason: editReason,
            revision: revisions[currentPath] || 0, source: String(stage.active.source)
        });
    }

    // ---- Keys
    Keys.onPressed: event => {
        const name = Logic.route({key: event.key,
                                  ctrl: !!(event.modifiers & Qt.ControlModifier),
                                  shift: !!(event.modifiers & Qt.ShiftModifier),
                                  alt: !!(event.modifiers & Qt.AltModifier)},
                                 {mode: viewer.mode, editing: viewer.editing || editor.typing, animated: viewer.animated});
        if (name.length > 0 && viewer.act(name) === "ok")
            event.accepted = true;
    }

    focus: true
    Accessible.role: Accessible.Pane
    Accessible.name: title

    Timer {
        id: infoTimer
        interval: 120
        onTriggered: viewer.loadInfo()
    }
    // A photo that takes more than a quarter of a second to decode gets a spinner.
    Timer {
        id: slowTimer
        interval: 250
        running: stage.loading && viewer.shown
        onTriggered: viewer.slow = true
    }
    onShownChanged: if (shown) {
        forceActiveFocus();
    }
    // ---- The view
    Item {
        id: content
        anchors.fill: parent
        visible: viewer.mode !== "edit"
        anchors.rightMargin: viewer.infoOpen && viewer.mode === "view" ? infoPanel.width : 0

        ImageStage {
            id: stage
            anchors.fill: parent
            path: viewer.shown ? viewer.currentPath : ""
            viewId: viewer.viewId
            background: viewer.settings.background
            revisions: viewer.revisions
            thumbSource: viewer.currentPath.length > 0 ? Logic.fileUrl(viewer.currentPath, viewer.revisions[viewer.currentPath]) : ""
            neighbours: viewer.shown ? Logic.preloadIndices(viewer.index, viewer.paths.length).map(i => viewer.paths[i]).filter(p => typeof p === "string") : []
            loadCap: viewer.info && viewer.info.width * viewer.info.height > 120000000 ? 8192 : 0
            onTapped: (x, y) => viewer.tapStage(x, y)
            onLoadingChanged: if (!loading) viewer.slow = false
            onContextRequested: (x, y) => {
                viewer.loadApps();
                viewer.refreshSendTargets();
                menu.popup(stage, x, y);
            }
        }

        GooseSpinner {
            anchors.centerIn: parent
            size: Theme.iconXl
            running: viewer.slow && stage.loading
            visible: running
        }
        GooseEmptyState {
            anchors.centerIn: parent
            visible: stage.failed && viewer.mode === "view"
            iconName: "image"
            title: "This format can't be shown here"
            body: viewer.fileName
            actionText: "Open in Swayimg"
            actionIconName: "external-link"
            onActionTriggered: viewer.openWith("swayimg.desktop")
        }
        GooseEmptyState {
            anchors.centerIn: parent
            visible: viewer.paths.length === 0 && viewer.shown
            iconName: "image"
            title: "No photos left"
            body: "Undo brings the last ones back."
            actionText: "Close"
            onActionTriggered: viewer.hide()
        }

        // Edge buttons
        ViewerButton {
            id: prevButton
            anchors.left: parent.left
            anchors.leftMargin: Theme.s4
            anchors.verticalCenter: parent.verticalCenter
            visible: opacity > 0
            opacity: viewer.controlsOn && viewer.count > 1 ? 1 : 0
            Behavior on opacity {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
            iconName: "chevron-left"
            variant: "secondary"
            round: true
            implicitWidth: Theme.s10 + Theme.s2
            implicitHeight: Theme.s10 + Theme.s2
            iconSize: Theme.iconXl
            enabled: viewer.index > 0
            label: "Previous photo"
            keys: Logic.KEYS.prev
            onClicked: viewer.act("prev")
        }
        ViewerButton {
            id: nextButton
            anchors.right: parent.right
            anchors.rightMargin: Theme.s4
            anchors.verticalCenter: parent.verticalCenter
            visible: opacity > 0
            opacity: viewer.controlsOn && viewer.count > 1 ? 1 : 0
            Behavior on opacity {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
            iconName: "chevron-right"
            variant: "secondary"
            round: true
            implicitWidth: Theme.s10 + Theme.s2
            implicitHeight: Theme.s10 + Theme.s2
            iconSize: Theme.iconXl
            enabled: viewer.index < viewer.count - 1
            label: "Next photo"
            keys: Logic.KEYS.next
            onClicked: viewer.act("next")
        }

        TopBar {
            id: topBar
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            visible: opacity > 0 || renaming
            opacity: viewer.controlsOn ? 1 : 0
            Behavior on opacity {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
            fileName: viewer.fileName
            meta: Logic.metaLine(viewer.index, viewer.count, viewer.info, stage.natW, stage.natH, new Date())
            infoOpen: viewer.infoOpen
            renameError: viewer.renameError
            onAction: name => viewer.act(name)
            onMoreRequested: anchor => {
                viewer.loadApps();
                viewer.refreshSendTargets();
                menu.popup(anchor, anchor.width - menu.implicitWidth, anchor.height + Theme.s1);
            }
            onRenameSubmitted: name => viewer.renameTo(name)
            onRenameCancelled: {
                viewer.renameError = "";
                viewer.forceActiveFocus();
            }
        }

        Strip {
            id: strip
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: Theme.s3
            width: implicitWidth
            maxWidth: Math.max(Theme.s10, content.width - 2 * Theme.s8)
            visible: opacity > 0
            opacity: viewer.controlsOn && viewer.count > 1 ? 1 : 0
            Behavior on opacity {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
            paths: viewer.paths
            revisions: viewer.revisions
            current: viewer.index
            onPicked: index => viewer.go(index)
        }

        Toolbar {
            id: toolbar
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: viewer.count > 1 ? strip.top : parent.bottom
            anchors.bottomMargin: Theme.s2
            width: implicitWidth
            height: implicitHeight
            visible: opacity > 0
            opacity: viewer.controlsOn ? 1 : 0
            Behavior on opacity {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
            zoomText: stage.zoomText
            fitActive: stage.mode === "fit"
            actualActive: Math.abs(stage.viewScale - 1) < 0.005 && stage.mode !== "fit"
            fullscreen: viewer.fullscreen
            background: viewer.settings.background
            editReason: viewer.editReason
            onAction: name => viewer.act(name)
            onOpenInRequested: anchor => {
                viewer.loadApps();
                appsMenu.popup(anchor, 0, -appsMenu.implicitHeight - Theme.s2);
            }
            onSendRequested: viewer.act("sendMenu")
            onPercentTyped: text => {
                const value = Logic.parsePercent(text);
                if (!isNaN(value))
                    stage.zoomTo(value, stage.width / 2, stage.height / 2);
            }
        }

        // What stays on screen while the controls are away.
        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: Theme.s4
            visible: opacity > 0 && viewer.count > 1
            opacity: !viewer.controlsOn && viewer.mode === "view" ? 1 : 0
            Behavior on opacity {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
            width: pillText.implicitWidth + Theme.s5
            height: pillText.implicitHeight + Theme.s2
            radius: Theme.radiusPill
            color: Theme.alpha(Theme.overlay, 0.7)
            Text {
                id: pillText
                anchors.centerIn: parent
                text: Logic.counter(viewer.index, viewer.count)
                textFormat: Text.PlainText
                color: Theme.textMuted
                font.family: Theme.font
                font.pixelSize: Theme.fontCaption
                font.features: { "tnum": 1 }
            }
        }
    }

    InfoPanel {
        id: infoPanel
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        visible: viewer.infoOpen && viewer.mode === "view"
        fileName: viewer.fileName
        rows: Logic.infoRows(viewer.info, viewer.currentPath)
        loading: viewer.info === null
        onRenameRequested: viewer.act("rename")
        onCopyRequested: (value, label) => {
            Quickshell.clipboardText = value;
            viewer.notify("Copied " + label.toLowerCase(), "success");
        }
        onLinkActivated: kind => {
            if (kind === "folder")
                viewer.showInFolder();
            else if (kind === "place")
                viewer.placeLink();
        }
    }

    FolderGrid {
        id: grid
        anchors.fill: parent
        visible: viewer.mode === "grid"
        paths: viewer.paths
        revisions: viewer.revisions
        folderTitle: viewer.folderTitle()
        sortId: viewer.settings.sort
        sortable: !viewer.explicit
        tile: viewer.settings.tile
        onOpenIndex: index => viewer.closeGrid(index)
        onSortPicked: id => viewer.pickSort(id)
        onSendRequested: viewer.act("gridSendMenu")
        onAction: name => {
            if (name === "back")
                viewer.closeGrid();
            else if (name === "close")
                viewer.hide();
            else
                viewer.act(name);
        }
    }

    Editor {
        id: editor
        anchors.fill: parent
        fileName: Logic.baseName(editor.path)
        source: Logic.fileUrl(editor.path, viewer.revisions[editor.path])
        onAction: name => viewer.act(name)
        onRefocus: viewer.forceActiveFocus()
    }

    // ---- Overlays
    ActionsMenu {
        id: menu
        editable: viewer.editReason.length === 0
        sendTargets: viewer.sendTargets
        apps: viewer.apps
        appsKnown: viewer.appsKnown
        controlsShown: viewer.settings.controls
        onAction: name => viewer.act(name)
        onOpenWith: desktopId => viewer.openWith(desktopId)
    }
    AppsMenu {
        id: appsMenu
        apps: viewer.apps
        appsKnown: viewer.appsKnown
        onOpenWith: desktopId => viewer.openWith(desktopId)
    }
    // The toolbar's Send to and the grid's Send selected (the right-click menu has its own, inside ActionsMenu).
    SendMenu {
        id: sendMenu
        targets: viewer.sendTargets
        onChoose: kind => viewer.act(Logic.sendAct(kind, viewer.mode === "grid"))
    }
    GaggleSheet {
        id: gaggleSheet
        chats: viewer.gaggleChats
        loaded: viewer.gaggleLoaded
        error: viewer.gaggleError
        revisions: viewer.revisions
        onSendTo: (id, name, text) => viewer.sendToGaggle(id, name, text, sources)
        onClosed: {
            ++viewer.gaggleSeq;
            viewer.forceActiveFocus();
        }
    }
    KeyGuide {
        id: guide
    }
    GooseToast {
        id: toast
        anchors.bottomMargin: viewer.mode === "edit" ? editor.barsHeight : Theme.s5
    }
    UndoToast {
        id: undoToast
        onActionTriggered: viewer.undoTrash()
    }
}
