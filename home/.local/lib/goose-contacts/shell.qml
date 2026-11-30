//@ pragma AppId goose-contacts
pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import "GooseStyle.js" as Style

ShellRoot {
    id: app
    property alias mainWindow: window
    property string view: "list"
    property string archiveReturn: "list"
    property string mergeReturn: "list"
    property bool closePending: false
    property bool reloadIntoEditor: false
    readonly property bool dialogOpen: deleteDialog.visible || forgetDialog.visible || mergePicker.visible
    readonly property bool writing: store.saving || store.triageBusy || store.namesBusy
    readonly property int narrowWidth: GooseMetrics.px(400)
    readonly property int wideWidth: GooseMetrics.px(980)
    readonly property int windowHeight: GooseMetrics.px(840)
    // The Clean up tool, Sweep and Merge are wide, and so are the profile and its editor (the person database lays out in
    // panels, CONTACTS-HUB.md 11.2; a narrower window shows them as one-line rows); the list and the rest are the phone-sized column.
    readonly property bool wide: view === "cleanup" || view === "sweep" || view === "merge" || view === "detail" || view === "edit"
    readonly property var viewTitles: ({list: "Contacts", triage: "Triage", archive: "Archive", cleanup: "Clean up", sweep: "Sweep", names: "Fix names", merge: "Merge contacts", edit: "", detail: ""})
    Component.onCompleted: {
        Qt.application.name = "goose-contacts";
        Qt.application.displayName = "GoOSe Contacts";
        window.width = app.narrowWidth;
        window.height = app.windowHeight;
        window.minimumSize = Qt.size(GooseMetrics.px(320), GooseMetrics.px(480));
        if (Quickshell.env("GOOSE_CONTACTS_NEW") === "1") app.newContact();
        // desktop-contacts open / new-ui start the app with what to show; it happens once the backend is up.
        pendingOpen = Quickshell.env("GOOSE_CONTACTS_OPEN") || "";
        pendingPrefill = Quickshell.env("GOOSE_CONTACTS_PREFILL") || "";
        runPending();
    }
    onViewChanged: {
        resizeTimer.restart();
        if (view !== "triage") store.flushTriage();
        if (view !== "names") store.flushNames();
        if (view === "archive") store.refreshArchive();
        if (view === "cleanup") {
            store.refreshReview();
            Qt.callLater(() => cleanup.focusList());
        }
        if (view === "sweep") Qt.callLater(() => sweep.focusGrid());
    }
    // Programmatic width changes are ignored once the window is shown here;
    // the compositor only honors size clamps, so force the target through
    // minimum/maximum size, then release the maximum again. Hyprland
    // animates the resize per goose-motion.
    Timer {
        id: resizeTimer
        interval: 50
        onTriggered: {
            const w = app.wide ? app.wideWidth : app.narrowWidth;
            window.minimumSize = Qt.size(w, app.windowHeight);
            window.maximumSize = Qt.size(w, app.windowHeight);
            releaseTimer.restart();
        }
    }
    Timer {
        id: releaseTimer
        interval: 150
        onTriggered: {
            window.maximumSize = Qt.size(16777215, 16777215);
            window.minimumSize = app.wide
                ? Qt.size(GooseMetrics.px(720), GooseMetrics.px(480))
                : Qt.size(GooseMetrics.px(320), GooseMetrics.px(480));
        }
    }
    function raiseWindow(): void {
        window.visible = true;
        window.minimized = false;
        const nativeWindow = window.contentItem.Window.window;
        if (nativeWindow) { nativeWindow.raise(); nativeWindow.requestActivate(); }
    }
    function openSettingsMenu(): void {
        settingsMenu.popup(settingsButton,
            settingsButton.width - settingsMenu.implicitWidth,
            settingsButton.height + GooseMetrics.itemGap);
    }
    function openCleanup(): void {
        store.clearMutation();
        view = "cleanup";
    }
    function openTriage(): void {
        store.clearMutation();
        triage.open();
        view = "triage";
    }
    function openSweep(): void {
        store.clearMutation();
        view = "sweep";
    }
    function openNames(): void {
        store.clearMutation();
        namesPane.open();
        view = "names";
    }
    // Manual merge (CONTACTS-HUB.md 9.9): the sheet is a wide view; cancelling returns to where it was opened.
    function openMerge(uids): void {
        if (!store.ready || !uids || uids.length < 2) return;
        mergeReturn = view === "detail" ? "detail" : "list";
        store.clearMutation();
        mergeSheet.open(uids);
        view = "merge";
    }
    function openMergePicker(): void {
        if (!store.ready || !store.contact || view !== "detail") return;
        mergePicker.open(store.contact.uid, store.contact.fn);
    }
    function undoLastMerge(): void {
        if (store.contactMerges.length > 0) store.undoMerge(store.contactMerges[0].id);
    }
    function openArchive(): void {
        archiveReturn = view === "triage" ? "triage" : "list";
        archivePane.reset();
        view = "archive";
    }
    function goBack(): void {
        if (view === "edit") cancelEdit();
        else if (view === "archive") view = archiveReturn;
        else if (view === "merge") view = mergeReturn;
        else view = "list";
    }
    // Duplicates and imports waiting for a decision, in words, for the banner.
    function reviewSummary(toSort): string {
        const kinds = {duplicate: 0, update: 0, fresh: 0, enrich: 0, unsaved: 0};
        for (const group of store.reviewGroups) {
            if (store.skipped[group.id]) continue;
            if (group.kind === "new") kinds.fresh++;
            else if (group.kind === "update") kinds.update++;
            else if (group.kind === "enrich") kinds.enrich++;
            else if (group.kind === "unsaved") kinds.unsaved++;
            else kinds.duplicate++;
        }
        const parts = [];
        if (toSort > 0) parts.push(toSort + " to sort");
        if (kinds.duplicate) parts.push(kinds.duplicate + (kinds.duplicate === 1 ? " duplicate" : " duplicates"));
        if (kinds.update) parts.push(kinds.update + (kinds.update === 1 ? " update" : " updates"));
        if (kinds.fresh) parts.push(kinds.fresh + " new");
        if (kinds.enrich) parts.push(kinds.enrich + " new details");
        if (kinds.unsaved) parts.push(kinds.unsaved + " unsaved");
        if (store.profileCount) parts.push(store.profileCount + (store.profileCount === 1 ? " profile detail" : " profile details"));
        if (store.factCount) parts.push(store.factCount + (store.factCount === 1 ? " fact" : " facts"));
        return parts.join(" · ");
    }
    // CONTACTS-HUB.md 13.1: an open or a prefilled new contact asked for before the backend is up waits here.
    property string pendingOpen: ""
    property string pendingPrefill: ""
    function runPending(): void {
        if (!store.ready) return;
        if (pendingOpen.length) { const uid = pendingOpen; pendingOpen = ""; reloadIntoEditor = false; store.openFollowing(uid); }
        if (pendingPrefill.length) { const text = pendingPrefill; pendingPrefill = ""; newContactPrefilled(text); }
    }
    function newContactPrefilled(json): void {
        let prefill = {};
        try { const parsed = JSON.parse(json); if (parsed && typeof parsed === "object") prefill = parsed; } catch (_) { prefill = {}; }
        store.clearMutation();
        editor.loadPrefilled(prefill);
        view = "edit";
    }
    function newContact(): void {
        store.clearMutation();
        editor.loadNew();
        view = "edit";
    }
    function openContact(uid): void {
        reloadIntoEditor = false;
        store.open(uid);
    }
    function editCurrent(): void {
        if (!store.contact) return;
        store.clearMutation();
        editor.load(store.contact);
        view = "edit";
    }
    // An Unknown row's Add in the profile view: the editor, at that field.
    function addDetail(key): void {
        if (!store.contact) return;
        editCurrent();
        Qt.callLater(() => Qt.callLater(() => editor.focusField(key)));
    }
    function cancelEdit(): void {
        store.clearMutation();
        view = store.contact && editor.draft && editor.draft.uid ? "detail" : "list";
    }
    function saveDraft(fields, uid, expected): void {
        if (uid.length) store.update(uid, fields, expected);
        else store.create(fields);
    }
    function reloadDraft(): void {
        if (!editor.draft || !editor.draft.uid) return;
        reloadIntoEditor = true;
        store.clearMutation();
        store.open(editor.draft.uid);
    }
    function finishPendingClose(): void {
        if (!closePending || app.writing) return;
        Qt.callLater(() => {
            if (app.writing) return;
            if (store.mutationError.length) { app.closePending = false; window.visible = true; }
            else Qt.quit();
        });
    }

    ContactsStore {
        id: store
        onContactOpened: {
            if (app.reloadIntoEditor) { app.reloadIntoEditor = false; editor.load(store.contact); app.view = "edit"; }
            else app.view = "detail";
        }
        onContactSaved: app.view = "detail"
        onReadyChanged: Qt.callLater(app.runPending)   // after the transport finished resetting its queue
        onContactDeleted: app.view = "list"
        onSavingChanged: app.finishPendingClose()
        onTriageBusyChanged: app.finishPendingClose()
        onNamesBusyChanged: app.finishPendingClose()
        onSweepApplied: sweep.clearMarks()
        onMergeDone: survivor => {
            listPane.clearSelection();
            if (app.mergeReturn === "detail") store.open(survivor);
            else app.view = "list";
        }
        onMergeUndone: {
            if (app.view === "detail" && store.contact) store.open(store.contact.uid);
        }
    }
    IpcHandler {
        id: ipc
        target: "contacts"
        function show(): void { app.raiseWindow(); }
        function newContact(): void { app.newContact(); app.raiseWindow(); }
        function openContact(uid: string): bool {
            if (store.ready) { app.reloadIntoEditor = false; store.openFollowing(uid); }
            else app.pendingOpen = uid;
            app.raiseWindow();
            return true;
        }
        function newContactPrefilled(json: string): bool {
            if (store.ready) app.newContactPrefilled(json);
            else app.pendingPrefill = json;
            app.raiseWindow();
            return true;
        }
        function editContact(uid: string): bool {
            if (!store.ready) return false;
            app.reloadIntoEditor = true;
            store.open(uid);
            app.raiseWindow();
            return true;
        }
        function saveDraft(): bool {
            if (app.view !== "edit" || !editor.valid) return false;
            editor.save();
            return true;
        }
        function openCleanup(): bool {
            if (!store.ready) return false;
            app.openCleanup();
            app.raiseWindow();
            return true;
        }
        function openTriage(): bool {
            if (!store.ready) return false;
            app.openTriage();
            app.raiseWindow();
            return true;
        }
        function openSweep(): bool {
            if (!store.ready) return false;
            app.openSweep();
            app.raiseWindow();
            return true;
        }
        function openNames(): bool {
            if (!store.ready) return false;
            app.openNames();
            app.raiseWindow();
            return true;
        }
        // action: accept, skip, edit, cancel, confident, undo, next, previous
        function namesKey(action: string): bool {
            return app.view === "names" && namesPane.perform(action);
        }
        // Test hooks for the Sweep view: the revise toggle and the window rectangle "x,y,w,h" of a cell.
        function sweepInclude(on: bool): bool {
            sweep.includeTiered = on;
            return true;
        }
        function sweepSort(mode: string): bool {
            if (mode !== "name" && mode !== "recent") return false;
            sweep.sortMode = mode;
            return true;
        }
        function sweepCell(index: int): string {
            if (app.view !== "sweep") return "";
            const item = sweep.cellItem(index);
            if (!item) return "";
            const at = item.mapToItem(canvas, 0, 0);
            return Math.round(at.x) + "," + Math.round(at.y) + "," + Math.round(item.width) + "," + Math.round(item.height);
        }
        function sweepButton(name: string): string {
            if (app.view !== "sweep") return "";
            const item = sweep.buttonItem(name);
            if (!item) return "";
            const at = item.mapToItem(canvas, 0, 0);
            return Math.round(at.x) + "," + Math.round(at.y) + "," + Math.round(item.width) + "," + Math.round(item.height);
        }
        function openArchive(): bool {
            if (!store.ready) return false;
            app.openArchive();
            app.raiseWindow();
            return true;
        }
        // action: accept, skip, dontknow, undo, business, person, edit, tier1..tier7
        function triageKey(action: string): bool {
            return app.view === "triage" && triage.perform(action);
        }
        function archiveSearch(text: string): bool {
            archivePane.filter = text;
            return true;
        }
        function filterTier(bucket: string): bool {
            listPane.setBucket(bucket);
            return true;
        }
        // Test hooks for the main list: its state as JSON, the window rectangle "x,y,w,h" of a named part, and the controls.
        function listDump(): string { return listPane.dump(); }
        function openedLinks(): string { return JSON.stringify(store.openedLinks); }
        // Message-in-Messenger test hooks (phase 11): the button's state as JSON, a click on it, stand-in windows for the focuser (a JSON
        // object {list: [{address, appId, class, workspace, mapped, hidden}]}; "null" puts Hyprland back; refused unless links are mocked,
        // GOOSE_CONTACTS_NO_OPEN=1) and gaggleReset clears the record and the watch, and gaggleFocus reports what the focuser did: {requests, refreshes, calls, watching, live}.
        function messageButton(): string { return detailPane.messageState(); }
        function messageClick(): bool { return detailPane.messageClick(); }
        function gaggleWindows(json: string): string {
            if (!store.linksMocked) return "refused";
            const focuser = store.gaggleFocuser;
            if (json === "null") { focuser.windows = null; focuser.hook = null; return "ok"; }
            let list = null;
            try { list = JSON.parse(json).list; } catch (error) { list = null; }
            if (!Array.isArray(list)) return "invalid";
            focuser.windows = list.map(w => ({address: w.address, wayland: w.appId ? {appId: w.appId, activate: () => {}} : null,
                                              workspace: {name: w.workspace || "1"}, activated: false,
                                              lastIpcObject: {class: w.class || "", initialClass: w.initialClass || "", mapped: w.mapped, hidden: w.hidden}}));
            focuser.hook = () => {};
            return "ok";
        }
        // The store's openGaggle itself with a uid and the person ids as a JSON object {list: [...]} (refused unless links are mocked): for uids no card has.
        function gaggleOpen(uid: string, ids: string): string {
            if (!store.linksMocked) return "refused";
            let list = null;
            try { list = JSON.parse(ids).list; } catch (error) { list = null; }   // (an object: the IPC command line drops an argument that starts with "[")
            if (!Array.isArray(list)) return "invalid";
            store.openGaggle(uid, list);
            return "ok";
        }
        function gaggleReset(): string {
            if (!store.linksMocked) return "refused";
            store.gaggleFocuser.cancel();
            store.gaggleFocuser.calls = [];
            store.gaggleFocuser.requests = 0;
            store.gaggleFocuser.refreshCount = 0;
            return "ok";
        }
        function gaggleFocus(): string {
            const focuser = store.gaggleFocuser;
            return JSON.stringify({requests: focuser.requests, refreshes: focuser.refreshCount, calls: focuser.calls, watching: focuser.isWatching(), live: focuser.live});
        }
        function listPart(name: string): string { return listPane.partRect(name); }
        function listKind(kind: string): bool { listPane.setKind(kind); return true; }
        function listSort(key: string): bool { listPane.setSort(key); return true; }
        function listFocus(): bool { listPane.focusList(); return true; }
        function listScroll(y: int): bool { listPane.scrollTo(y); return true; }
        // Profile view and editor test hooks. profileRect: the window rectangle "x,y,w,h" of a part of the profile view:
        // add_<key>, row_<key>, section_<id>, meter, accept_<id>, dismiss_<id>, relation_<kind>, name, avatar. profileDump: the view as
        // JSON (sections, rows with their state, Known line, suggestions). editorRect: a part of the editor (givenField,
        // titleField, suffixField, field_<key>, addCountry, addLanguage, addRelation, addSocial, picker, pickerSearch, pickerRow<N>).
        function profileRect(name: string): string { return detailPane.partRect(name); }
        function profileDump(): string { return detailPane.dump(); }
        function profileScroll(y: int): bool { detailPane.scrollTo(y); return true; }
        function addDetail(key: string): bool {
            if (app.view !== "detail" || !store.contact) return false;
            app.addDetail(key);
            return true;
        }
        // The person database's sheets and previews: profileSheet opens the picker of a field (as a profile "+ Add" does),
        // sheetDump/sheetRect read it, sheetSave/sheetClose finish it, profileHover shows a sunburst slice's label, profileResize sets the
        // window width (400 for the narrow layout), profilePanel opens or closes a panel in the narrow layout.
        function profileSheet(key: string, hint: string): bool { return app.view === "detail" && detailPane.openSheet(key, hint === "-" ? "" : hint); }
        function sheetDump(): string { return detailPane.sheetDump(); }
        function sheetRect(name: string): string { return detailPane.sheetPart(name); }
        function sheetClose(): bool { detailPane.closeSheet(); return true; }
        function profileHover(key: string): bool { return detailPane.hoverSlice(key); }
        function profileJump(panel: string): bool { detailPane.jumpTo(panel); return true; }
        function profileResize(width: int, height: int): bool {
            const tall = height > 0 ? height : app.windowHeight;
            window.minimumSize = Qt.size(width, tall);
            window.maximumSize = Qt.size(width, tall);
            window.width = width;
            window.height = tall;
            return true;
        }
        function editorRect(name: string): string { return editor.partRect(name); }
        function editorDump(): string { return editor.dump(); }
        function editorScroll(y: int): bool { editor.scrollTo(y); return true; }
        function editorFocusField(key: string): bool { return app.view === "edit" && editor.focusField(key); }
        function editorPick(index: int): bool { return editor.pickRow(index); }
        function editorPickClose(): bool { return editor.closePicker(); }
        function cleanupDump(): string { return cleanup.dump(); }
        function cleanupGoTo(kind: string): bool {
            return app.view === "cleanup" && cleanup.goToSection(kind);
        }
        function cleanupKey(action: string): bool {
            if (app.view !== "cleanup") return false;
            if (action === "names") cleanup.runToggleNames();
            else if (action === "primary") cleanup.runPrimary();
            else if (action === "reject") cleanup.runReject();
            else if (action === "skip") cleanup.runSkip();
            else if (action === "next") cleanup.move(1);
            else if (action === "previous") cleanup.move(-1);
            else return false;
            return true;
        }
        function search(text: string): bool {
            listPane.filter = text;
            return true;
        }
        function refresh(): bool {
            store.refresh();
            return true;
        }
        function listRow(uid: string): string { return listPane.rowRect(uid); }
        function selectionBar(): string { return listPane.barRect(); }
        function select(uid: string): bool { listPane.toggleMark(uid); return true; }
        function mergeOpen(uids: string): bool {
            app.openMerge(uids.split(","));
            return true;
        }
        function mergePickerOpen(): bool {
            app.openMergePicker();
            return mergePicker.visible;
        }
        function mergeRect(name: string): string {
            if (name.indexOf("member") === 0) return mergeSheet.memberRect(parseInt(name.slice(6)));
            return mergeSheet.buttonRect(name);
        }
        function undoRect(): string {
            if (!toastUndo.visible) return "";
            const spot = toastUndo.mapToItem(null, 0, 0);
            return Math.round(spot.x) + "," + Math.round(spot.y) + "," + Math.round(toastUndo.width) + "," + Math.round(toastUndo.height);
        }
        function undoMerge(): bool {
            if (!store.undoMergeId.length) return false;
            store.undoMerge(store.undoMergeId);
            return true;
        }
        function setDraftField(key: string, value: string): bool {
            if (app.view !== "edit" || !editor.draft) return false;
            if (["fn", "given", "middle", "family", "prefix", "suffix", "nickname", "birthday", "org", "title", "url", "note", "tier", "kind"].indexOf(key) < 0) return false;
            editor.setValue(key, value);
            return true;
        }
        function addDraftRow(kind: string, value: string, type: string): bool {
            if (app.view !== "edit") return false;
            return editor.addTypedRow(kind, value, type);
        }
        function reloadDraft(): bool {
            if (app.view !== "edit") return false;
            app.reloadDraft();
            return true;
        }
        function cancelEdit(): bool {
            if (app.view !== "edit") return false;
            app.cancelEdit();
            return true;
        }
        function setViewMode(mode: string): bool {
            if (mode !== "list" && mode !== "grid") return false;
            store.setViewMode(mode);
            return true;
        }
        function openMenu(): bool {
            app.openSettingsMenu();
            return true;
        }
        function closeMenu(): bool {
            settingsMenu.close();
            return true;
        }
        function exportAll(): bool {
            if (!store.ready || store.contacts.length === 0) return false;
            store.exportAll();
            return true;
        }
        function importVcf(path: string): bool {
            if (!path.length) return false;
            store.importVcf(path);
            return true;
        }
        function back(): bool {
            if (app.view === "list") return false;
            app.goBack();
            return true;
        }
        function deleteCurrent(): bool {
            if (!store.contact) return false;
            deleteDialog.open();
            return true;
        }
        function confirmDelete(): bool {
            if (!deleteDialog.visible || !store.contact) return false;
            deleteDialog.close();
            store.remove(store.contact.uid);
            return true;
        }
        function forgetCurrent(): bool {
            if (!store.contact) return false;
            forgetDialog.open();
            return true;
        }
        function confirmForget(): bool {
            if (!forgetDialog.visible || !store.contact) return false;
            forgetDialog.close();
            store.forgetContact(store.contact.uid);
            return true;
        }
        function archiveCurrent(): bool {
            if (app.view !== "detail" || !store.contact) return false;
            store.archiveContact(store.contact.uid, "other");
            return true;
        }
        // Closes the window like its close button: decisions still waiting in the triage buffer are written first.
        function closeWindow(): bool {
            window.visible = false;
            return true;
        }
        function capture(path: string): bool {
            if (!path.length) return false;
            canvas.grabToImage(result => result.saveToFile(path));
            return true;
        }
        function state(): string {
            return JSON.stringify({ready: store.ready, online: store.online, loading: store.loading,
                saving: store.saving, error: store.error, contacts: store.contacts.length,
                view: app.view, viewMode: store.viewMode, uid: store.contact ? store.contact.uid : "",
                width: window.width, height: window.height,
                message: store.message, messageFailed: store.messageFailed,
                mutationError: store.mutationError, mutationErrorCode: store.mutationErrorCode,
                conflictFile: store.conflictFile, deleteDialog: deleteDialog.visible, forgetDialog: forgetDialog.visible,
                schema: store.profileSchemaLoaded, menu: settingsMenu.visible, bucket: listPane.bucketFilter, shown: listPane.contacts.length,
                selection: {count: listPane.selectionCount, uids: listPane.selectedUids()},
                merge: Object.assign({undoId: store.undoMergeId, journal: store.contactMerges.length, picker: mergePicker.visible,
                                      added: mergePicker.added}, mergeSheet.snapshot()),
                triage: {loaded: store.triageLoaded, pending: store.triageItems.length, busy: store.triageBusy,
                         buffered: store.triageBuffer.length, failures: store.triageFailures.length,
                         pos: triage.pos, total: triage.queue.length, finished: triage.finished,
                         editing: triage.editing, tier: triage.effectiveTier, kind: triage.effectiveKind,
                         archiveMode: triage.archiveMode, undo: triage.stack.length},
                archive: {count: store.archived.length, shown: archivePane.shown.length},
                names: {loaded: store.namesLoaded, count: store.namesCount, shown: namesPane.rows.length, index: namesPane.currentIndex,
                        uid: namesPane.currentEntry() ? namesPane.currentEntry().uid : "", editing: namesPane.editing, listFocused: namesPane.listFocused,
                        confident: namesPane.confidentCount, busy: store.namesBusy, buffered: store.namesBuffer.length,
                        undo: store.namesUndoStack.length, line: store.namesLine, lineFailed: store.namesLineFailed},
                sweep: {shown: sweep.shown.length, universe: sweep.universe.length, marked: sweep.markedCount, unmarked: sweep.unmarkedCount,
                        index: sweep.currentIndex, uid: sweep.currentEntry() ? sweep.currentEntry().uid : "", columns: sweep.columns,
                        gridFocused: sweep.gridFocused, typing: sweep.typing, picker: sweep.pickerOpen, sheet: sweep.sheetOpen,
                        busy: store.sweepBusy, undo: store.sweepUndo !== null, line: store.sweepLine, lineFailed: store.sweepLineFailed,
                        include: sweep.includeTiered, sort: sweep.sortMode, recentDays: store.sweepRecentDays, marks: sweep.marks, rule: store.sweepDefaultRule},
                review: {index: cleanup.currentIndex, focused: cleanup.listFocused, typing: cleanup.typing, total: store.reviewTotal, pending: store.reviewPending, counts: store.reviewCounts,
                         facts: store.factCount, unattachedFacts: store.factsUnattached, profiles: store.profileCount, profilesConfident: store.profileConfident,
                         loaded: store.reviewLoaded, applying: store.applying, result: store.resultLine,
                         issues: store.resultIssues.length, error: store.reviewError}});
        }
    }
    FloatingWindow {
        id: window
        objectName: "contactsWindow"
        title: "GoOSe Contacts"
        color: Style.background
        implicitWidth: app.narrowWidth
        implicitHeight: app.windowHeight
        visible: true
        onVisibleChanged: if (!visible) {
            if (app.writing) { app.closePending = true; store.flushTriage(); store.flushNames(); }
            else Qt.quit();
        }
        Item {
            id: canvas
            anchors.fill: parent
            Rectangle { anchors.fill: parent; color: Style.background }
            ColumnLayout {
                anchors.fill: parent
                spacing: 0
                RowLayout {
                    id: headerRow
                    Layout.fillWidth: true
                    Layout.preferredHeight: GooseMetrics.px(58)
                    Layout.leftMargin: GooseMetrics.px(16)
                    Layout.rightMargin: GooseMetrics.px(12)
                    spacing: GooseMetrics.px(10)
                    ContactButton {
                        objectName: "backButton"
                        visible: app.view !== "list"
                        iconName: "arrow-left"
                        implicitWidth: GooseMetrics.px(34)
                        Layout.leftMargin: -GooseMetrics.px(4)
                        Accessible.name: "Back"
                        onClicked: app.goBack()
                    }
                    Image {
                        visible: app.view === "list"
                        source: "goose-mark.svg"
                        Layout.preferredWidth: GooseMetrics.px(30)
                        Layout.preferredHeight: GooseMetrics.px(30)
                        sourceSize.width: GooseMetrics.px(30)
                        sourceSize.height: GooseMetrics.px(30)
                    }
                    Text {
                        Layout.fillWidth: true
                        text: app.view === "edit" ? (editor.draft && editor.draft.uid ? "Edit contact" : "New contact") : (app.viewTitles[app.view] || "")
                        color: Style.text
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(22)
                        font.weight: Font.Bold
                        font.letterSpacing: -0.4
                        elide: Text.ElideRight
                    }
                    ContactButton {
                        objectName: "sweepButton"
                        visible: app.view === "triage"
                        text: "Sweep"
                        iconName: "list-checks"
                        enabled: store.ready
                        Accessible.name: "Sweep many people at once"
                        onClicked: app.openSweep()
                    }
                    ContactButton {
                        objectName: "archiveButton"
                        visible: app.view === "triage"
                        text: "Archive"
                        iconName: "archive"
                        Accessible.name: "Open the archive"
                        onClicked: app.openArchive()
                    }
                    ContactButton {
                        id: detailMenuButton
                        objectName: "detailMenu"
                        visible: app.view === "detail"
                        iconName: "sliders-horizontal"
                        implicitWidth: GooseMetrics.px(34)
                        enabled: store.contact !== null && !store.saving
                        Accessible.name: "Contact actions"
                        onClicked: detailMenu.popup(detailMenuButton, detailMenuButton.width - detailMenu.implicitWidth, detailMenuButton.height + GooseMetrics.itemGap)
                        GooseMenu {
                            id: detailMenu
                            GooseMenuItem {
                                objectName: "archiveMenuItem"
                                text: "Archive"
                                iconName: "archive"
                                onTriggered: if (store.contact) store.archiveContact(store.contact.uid, "other")
                            }
                            GooseMenuItem {
                                text: "Edit"
                                iconName: "pencil"
                                onTriggered: app.editCurrent()
                            }
                            GooseMenuItem {
                                objectName: "mergeMenuItem"
                                text: "Merge with…"
                                iconName: "users"
                                shortcutText: "M"
                                enabled: store.ready
                                onTriggered: app.openMergePicker()
                            }
                            GooseMenuItem {
                                objectName: "undoMergeMenuItem"
                                text: "Undo last merge"
                                iconName: "undo-2"
                                visible: store.contactMerges.length > 0
                                enabled: store.ready && !store.mergeBusy
                                onTriggered: app.undoLastMerge()
                            }
                            GooseMenuSeparator {}
                            GooseMenuItem {
                                text: "Delete…"
                                iconName: "trash"
                                onTriggered: deleteDialog.open()
                            }
                            GooseMenuItem {
                                objectName: "forgetMenuItem"
                                text: "Forget…"
                                iconName: "eraser"
                                onTriggered: forgetDialog.open()
                            }
                        }
                    }
                    ContactButton {
                        id: settingsButton
                        objectName: "settingsMenu"
                        visible: app.view === "list"
                        iconName: "sliders-horizontal"
                        implicitWidth: GooseMetrics.px(34)
                        Accessible.name: "Contacts settings"
                        onClicked: app.openSettingsMenu()
                        GooseMenu {
                            id: settingsMenu
                            GooseMenuItem {
                                objectName: "triageMenuItem"
                                text: "Triage…"
                                iconName: "wand-sparkles"
                                enabled: store.ready
                                onTriggered: app.openTriage()
                            }
                            GooseMenuItem {
                                objectName: "sweepMenuItem"
                                text: "Sweep…"
                                iconName: "list-checks"
                                enabled: store.ready
                                onTriggered: app.openSweep()
                            }
                            GooseMenuItem {
                                objectName: "namesMenuItem"
                                text: store.namesCount > 0 ? "Names… (" + store.namesCount + ")" : "Names…"
                                iconName: "spell-check"
                                enabled: store.ready
                                onTriggered: app.openNames()
                            }
                            GooseMenuItem {
                                objectName: "cleanupMenuItem"
                                text: "Clean up…"
                                iconName: "sparkles"
                                enabled: store.ready
                                onTriggered: app.openCleanup()
                            }
                            GooseMenuItem {
                                objectName: "archiveMenuEntry"
                                text: "Archive"
                                iconName: "archive"
                                enabled: store.ready
                                onTriggered: app.openArchive()
                            }
                            GooseMenuSeparator {}
                            GooseMenuItem {
                                text: store.viewMode === "grid" ? "Show as list" : "Show as grid"
                                iconName: store.viewMode === "grid" ? "list" : "grid-2x2"
                                enabled: store.ready
                                onTriggered: store.setViewMode(store.viewMode === "grid" ? "list" : "grid")
                            }
                            GooseMenuItem {
                                text: "Import contacts…"
                                iconName: "download"
                                onTriggered: importDialog.open()
                            }
                            GooseMenuItem {
                                text: "Export all (.vcf)"
                                iconName: "upload"
                                enabled: store.ready && store.contacts.length > 0
                                onTriggered: store.exportAll()
                            }
                            GooseMenuItem {
                                text: "Open data folder"
                                iconName: "folder-open"
                                onTriggered: openFolder.running = true
                            }
                            GooseMenuSeparator {}
                            GooseMenuItem {
                                text: "Refresh"
                                iconName: "refresh-cw"
                                enabled: store.online && !store.loading
                                onTriggered: store.refresh()
                            }
                        }
                    }
                    ContactButton {
                        objectName: "newContact"
                        visible: app.view === "list"
                        text: "New"
                        iconName: "plus"
                        primary: true
                        enabled: store.ready
                        Accessible.name: "New contact"
                        onClicked: app.newContact()
                    }
                }
                Rectangle {
                    visible: store.error.length > 0
                    Layout.fillWidth: true
                    implicitHeight: errorRow.implicitHeight + 2 * GooseMetrics.controlPadding
                    color: "#231A17"
                    RowLayout {
                        id: errorRow
                        anchors { fill: parent; leftMargin: GooseMetrics.windowPadding; rightMargin: GooseMetrics.windowPadding }
                        spacing: GooseMetrics.sectionGap
                        Text {
                            Layout.fillWidth: true
                            text: store.error
                            color: Style.red
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontSmall
                            wrapMode: Text.WordWrap
                        }
                        ContactButton { text: "Retry"; onClicked: store.retry() }
                    }
                }
                StackLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    currentIndex: app.view === "list" ? 0 : app.view === "detail" ? 1 : app.view === "edit" ? 2
                                : app.view === "cleanup" ? 3 : app.view === "triage" ? 4 : app.view === "archive" ? 5 : app.view === "sweep" ? 6
                                : app.view === "merge" ? 8 : 7
                    ContactListPane {
                        id: listPane
                        allContacts: store.contacts
                        tiers: store.tiers
                        currentUid: store.contact ? store.contact.uid : ""
                        storeReady: store.ready
                        store: store
                        viewMode: store.viewMode
                        reviewCount: store.reviewPending
                        triageCount: store.triageItems.length
                        namesCount: store.namesCount
                        reviewText: app.reviewSummary(store.triageItems.length)
                        onActivated: uid => app.openContact(uid)
                        onTriageRequested: app.openTriage()
                        onSweepRequested: app.openSweep()
                        onNamesRequested: app.openNames()
                        onCleanupRequested: app.openCleanup()
                        onMergeRequested: uids => app.openMerge(uids)
                        onUiEdited: store.saveListUi(listPane.uiSnapshot())
                    }
                    Connections {
                        target: store
                        function onListUiLoaded(list) { listPane.applyUi(list); }
                    }
                    ContactDetailPane {
                        id: detailPane
                        contact: app.view === "detail" ? store.contact : null
                        activity: store.contact && store.activityUid === store.contact.uid ? store.contactActivity : []
                        monthly: store.contact && store.activityUid === store.contact.uid ? store.contactMonthly : []
                        summary: {
                            if (!store.contact) return null;
                            for (const entry of store.contacts) if (entry.uid === store.contact.uid) return entry;
                            return null;
                        }
                        tiers: store.tiers
                        contacts: store.contacts
                        store: store
                        schema: store.profileSchema
                        timeline: store.contactTimeline
                        graph: store.contactGraph
                        worldMap: store.worldMap
                        busy: store.saving
                        mutationError: store.mutationError
                        onFieldSaveRequested: fields => { if (store.contact) store.update(store.contact.uid, fields, store.contact.expected); }
                        onPhotoAddRequested: photoDialog.open()
                        onPhotoRemoveRequested: index => { if (store.contact) store.removePhoto(store.contact.uid, index, store.contact.expected); }
                        onTemplateSaveRequested: template => store.saveTemplate(template)
                        onTemplateDeleteRequested: name => store.deleteTemplate(name)
                        onAddRequested: key => app.addDetail(key)
                        onContactRequested: uid => app.openContact(uid)
                        onProfileDecided: items => store.applyProfile(items, store.contact ? store.contact.uid : "")
                        onEditRequested: app.editCurrent()
                        onDeleteRequested: deleteDialog.open()
                        onMessageRequested: personIds => { if (store.contact) store.openGaggle(store.contact.uid, personIds); }
                        onTierRequested: slug => store.setTier(store.contact.uid, slug)
                    }
                    ContactEditorPane {
                        id: editor
                        tiers: store.tiers
                        schema: store.profileSchema
                        contacts: store.contacts
                        saving: store.saving
                        mutationError: store.mutationError
                        mutationErrorCode: store.mutationErrorCode
                        conflictFile: store.conflictFile
                        onTemplateSaveRequested: template => store.saveTemplate(template)
                        onTemplateDeleteRequested: name => store.deleteTemplate(name)
                        onSaveRequested: (fields, uid, expected) => app.saveDraft(fields, uid, expected)
                        onCancelRequested: app.cancelEdit()
                        onReloadRequested: app.reloadDraft()
                    }
                    CleanupPane {
                        id: cleanup
                        groups: store.reviewGroups
                        tiers: store.tiers
                        factGroups: store.factGroups
                        factsUnattached: store.factsUnattached
                        profileGroups: store.profileGroups
                        skipped: store.skipped
                        loaded: store.reviewLoaded
                        loading: store.reviewLoading
                        busy: store.applying
                        error: store.reviewError
                        resultLine: store.resultLine
                        issues: store.resultIssues
                        onApplyRequested: plan => store.applyCleanup(plan)
                        onFactsRequested: plan => store.applyFacts(plan)
                        onProfilesRequested: plan => store.applyProfile(plan.items, "")
                        onSkipRequested: id => store.skipGroup(id)
                        onUnskipRequested: store.unskipAll()
                        onRefreshRequested: store.refreshReview()
                        onDismissRequested: { store.resultLine = ""; store.resultIssues = []; }
                    }
                    TriagePane {
                        id: triage
                        store: store
                        active: app.view === "triage"
                        onCloseRequested: app.view = "list"
                        onArchiveRequested: app.openArchive()
                    }
                    ArchivePane {
                        id: archivePane
                        archived: store.archived
                        loaded: store.archivedLoaded
                        tiers: store.tiers
                        onRestoreRequested: uid => store.restoreContact(uid)
                    }
                    SweepPane {
                        id: sweep
                        contacts: store.contacts
                        tiers: store.tiers
                        recentDays: store.sweepRecentDays
                        defaultRule: store.sweepDefaultRule
                        namesCount: store.namesCount
                        busy: store.sweepBusy
                        resultLine: store.sweepLine
                        resultFailed: store.sweepLineFailed
                        canUndo: store.sweepUndo !== null
                        onApplyRequested: (plan, summary) => store.sweepApply(plan, summary)
                        onUndoRequested: store.sweepUndoLast()
                        onNamesRequested: app.openNames()
                    }
                    NamesPane {
                        id: namesPane
                        store: store
                        tiers: store.tiers
                        active: app.view === "names"
                    }
                    MergeSheet {
                        id: mergeSheet
                        store: store
                        tiers: store.tiers
                        onCancelRequested: app.goBack()
                    }
                }
                Rectangle {
                    visible: (app.view === "list" || app.view === "archive" || store.message.length > 0) && app.view !== "cleanup" && app.view !== "sweep"
                    Layout.fillWidth: true
                    Layout.preferredHeight: GooseMetrics.px(40)
                    color: "transparent"
                    Rectangle { width: parent.width; height: GooseMetrics.border; color: Qt.rgba(0.933, 0.918, 0.894, 0.075) }
                    RowLayout {
                        anchors { fill: parent; leftMargin: GooseMetrics.px(14); rightMargin: GooseMetrics.px(14) }
                        spacing: GooseMetrics.sectionGap
                        Text {
                            Layout.fillWidth: true
                            elide: store.undoMergeId.length ? Text.ElideRight : Text.ElideMiddle
                            text: store.message.length ? store.message
                                : app.view === "archive" ? store.archived.length + " archived"
                                : store.ready
                                ? listPane.footerText
                                  + (store.skippedUnparsable > 0 ? " · " + store.skippedUnparsable + " unreadable" : "")
                                : store.online ? "Opening your contacts…" : "Connecting…"
                            color: store.messageFailed ? Style.red : Style.subtle
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontCaption
                        }
                        AbstractButton {
                            id: toastUndo
                            objectName: "mergeUndo"
                            visible: store.undoMergeId.length > 0
                            hoverEnabled: true
                            implicitHeight: GooseMetrics.px(28)
                            implicitWidth: toastUndoRow.implicitWidth + 2 * GooseMetrics.px(10)
                            enabled: !store.mergeBusy
                            Accessible.name: "Undo the merge"
                            onClicked: store.undoMerge(store.undoMergeId)
                            background: Rectangle {
                                radius: GooseMetrics.px(6)
                                color: toastUndo.hovered ? Qt.rgba(0.851, 0.545, 0.373, 0.26) : Qt.rgba(0.851, 0.545, 0.373, 0.14)
                                border.width: GooseMetrics.border
                                border.color: toastUndo.visualFocus ? Style.text : Qt.rgba(0.851, 0.545, 0.373, 0.5)
                            }
                            contentItem: Row {
                                id: toastUndoRow
                                spacing: GooseMetrics.px(5)
                                GooseIcon { anchors.verticalCenter: parent.verticalCenter; name: "undo-2"; size: GooseMetrics.px(14); stroke: 2; color: Style.focus }
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "Undo"
                                    color: Style.focus
                                    font.family: Style.font
                                    font.pixelSize: GooseMetrics.fontCaption
                                    font.weight: Font.Bold
                                }
                            }
                        }
                        Text { visible: store.saving; text: "Saving…"; color: Style.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.fontCaption }
                        Text { visible: store.loading && !store.saving; text: "Refreshing…"; color: Style.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.fontCaption }
                        AbstractButton {
                            id: archiveLink
                            objectName: "archiveLink"
                            visible: app.view === "list" && store.undoMergeId.length === 0
                            hoverEnabled: true
                            implicitHeight: GooseMetrics.px(28)
                            implicitWidth: archiveLinkRow.implicitWidth + 2 * GooseMetrics.px(8)
                            Accessible.name: "Archive, " + store.archived.length
                            onClicked: app.openArchive()
                            background: Rectangle {
                                radius: GooseMetrics.px(6)
                                color: archiveLink.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.05) : "transparent"
                                border.width: archiveLink.visualFocus ? GooseMetrics.border : 0
                                border.color: Style.text
                            }
                            contentItem: Row {
                                id: archiveLinkRow
                                spacing: GooseMetrics.px(5)
                                GooseIcon { anchors.verticalCenter: parent.verticalCenter; name: "archive"; size: GooseMetrics.px(14); stroke: 1.75; color: Style.muted }
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "Archive · " + store.archived.length
                                    color: Style.muted
                                    font.family: Style.font
                                    font.pixelSize: GooseMetrics.fontCaption
                                    font.weight: Font.DemiBold
                                }
                            }
                        }
                    }
                }
            }
            MergePicker {
                id: mergePicker
                anchors.fill: parent
                contacts: store.contacts
                tiers: store.tiers
                onChosen: uids => app.openMerge(uids)
                Keys.onEscapePressed: mergePicker.cancel()
            }
        }
        FileDialog {
            id: photoDialog
            title: "Add a photo"
            nameFilters: ["Images (*.jpg *.jpeg *.png *.gif *.webp *.bmp)"]
            onAccepted: {
                const url = String(photoDialog.selectedFile);
                if (store.contact) store.addPhoto(store.contact.uid, decodeURIComponent(url.replace(/^file:\/\//, "")), store.contact.expected);
            }
        }
        FileDialog {
            id: importDialog
            title: "Import contacts"
            nameFilters: ["vCard files (*.vcf)", "All files (*)"]
            onAccepted: {
                const url = String(importDialog.selectedFile);
                store.importVcf(decodeURIComponent(url.replace(/^file:\/\//, "")));
            }
        }
        Process {
            id: openFolder
            command: ["xdg-open", "/home/xhr1s/.local/share/goose-contacts/contacts"]
        }
        Dialog {
            id: deleteDialog
            title: "Delete this contact?"
            modal: true
            anchors.centerIn: parent
            width: GooseMetrics.px(360)
            padding: GooseMetrics.windowPadding
            background: Rectangle { color: Style.surface; radius: GooseMetrics.radius; border.color: Style.border; border.width: GooseMetrics.border }
            header: Text {
                text: deleteDialog.title
                color: Style.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontTitle
                padding: GooseMetrics.windowPadding
            }
            contentItem: ColumnLayout {
                spacing: GooseMetrics.sectionGap
                Text {
                    Layout.fillWidth: true
                    text: store.contact ? store.contact.fn + " will be removed from this computer." : ""
                    color: Style.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontBody
                    wrapMode: Text.WordWrap
                }
                RowLayout {
                    Layout.alignment: Qt.AlignRight
                    spacing: GooseMetrics.px(10)
                    ContactButton { text: "Cancel"; onClicked: deleteDialog.close() }
                    ContactButton {
                        objectName: "confirmDelete"
                        text: "Delete"
                        danger: true
                        enabled: !store.saving
                        onClicked: {
                            deleteDialog.close();
                            if (store.contact) store.remove(store.contact.uid);
                        }
                    }
                }
            }
        }
        Dialog {
            id: forgetDialog
            objectName: "forgetDialog"
            title: "Forget this contact?"
            modal: true
            anchors.centerIn: parent
            width: GooseMetrics.px(360)
            padding: GooseMetrics.windowPadding
            background: Rectangle { color: Style.surface; radius: GooseMetrics.radius; border.color: Style.border; border.width: GooseMetrics.border }
            header: Text {
                text: forgetDialog.title
                color: Style.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontTitle
                padding: GooseMetrics.windowPadding
            }
            contentItem: ColumnLayout {
                spacing: GooseMetrics.sectionGap
                Text {
                    Layout.fillWidth: true
                    text: store.contact ? "Delete " + store.contact.fn + " and never suggest them again? Your backups and the server's history still hold old copies." : ""
                    color: Style.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontBody
                    wrapMode: Text.WordWrap
                }
                RowLayout {
                    Layout.alignment: Qt.AlignRight
                    spacing: GooseMetrics.px(10)
                    ContactButton { text: "Cancel"; onClicked: forgetDialog.close() }
                    ContactButton {
                        objectName: "confirmForget"
                        text: "Forget"
                        danger: true
                        enabled: !store.saving
                        onClicked: {
                            forgetDialog.close();
                            if (store.contact) store.forgetContact(store.contact.uid);
                        }
                    }
                }
            }
        }
        // Space marks the current row for a merge. A Shortcut, because this window never hands Space to the list's own key handlers.
        Shortcut { sequence: "Space"; enabled: !app.dialogOpen && app.view === "list" && listPane.listFocused; onActivated: listPane.toggleCurrent() }
        // N and G type a letter filter while the list has the keyboard (Ctrl+N creates a contact there too).
        Shortcut { sequence: "N"; enabled: !app.dialogOpen && (app.view === "list" || app.view === "detail") && store.ready && !(app.view === "list" && listPane.listFocused); onActivated: app.newContact() }
        Shortcut { sequence: "Ctrl+N"; enabled: !app.dialogOpen && store.ready; onActivated: app.newContact() }
        Shortcut {
            sequence: "Ctrl+F"
            enabled: !app.dialogOpen && app.view !== "archive" && !(app.view === "sweep" && sweep.overlayOpen)
            onActivated: {
                if (app.view === "sweep") { sweep.focusSearch(); return; }
                if (app.view !== "list") app.view = "list";
                listPane.focusSearch();
            }
        }
        Shortcut { sequence: "Ctrl+S"; enabled: !app.dialogOpen && app.view === "edit"; onActivated: editor.save() }
        Shortcut { sequence: "G"; enabled: !app.dialogOpen && app.view === "list" && store.ready && !listPane.listFocused; onActivated: store.setViewMode(store.viewMode === "grid" ? "list" : "grid") }
        Shortcut {
            sequence: "M"
            enabled: !app.dialogOpen && store.ready && !listPane.searching
                && ((app.view === "list" && listPane.selectionCount >= 2) || (app.view === "detail" && store.contact !== null))
            onActivated: {
                if (app.view === "list") listPane.requestMerge();
                else app.openMergePicker();
            }
        }
        Shortcut { sequence: "E"; enabled: !app.dialogOpen && app.view === "detail" && store.contact !== null; onActivated: app.editCurrent() }
        Shortcut { sequence: "Delete"; enabled: !app.dialogOpen && app.view === "detail" && store.contact !== null; onActivated: deleteDialog.open() }
        Shortcut {
            sequence: "Escape"
            enabled: !app.dialogOpen && !(app.view === "cleanup" && cleanup.typing) && !(app.view === "triage" && triage.editing)
                && !(app.view === "edit" && editor.overlayOpen)
                && !(app.view === "names" && namesPane.editing)
                && !(app.view === "sweep" && (sweep.typing || sweep.overlayOpen))
                && !(app.view === "merge" && mergeSheet.busy)
            onActivated: {
                if (app.view === "merge") app.goBack();
                else if (app.view === "list" && listPane.selectionCount > 0) listPane.clearSelection();
                else if (app.view === "list" && listPane.letter.length > 0) listPane.letter = "";
                else if (app.view === "edit") app.cancelEdit();
                else if (app.view === "detail") { app.view = "list"; listPane.focusSearch(); }
                else if (app.view === "archive") app.view = app.archiveReturn;
                else if (app.view === "cleanup" || app.view === "triage" || app.view === "sweep" || app.view === "names") app.view = "list";
                else window.close();
            }
        }
    }
}
