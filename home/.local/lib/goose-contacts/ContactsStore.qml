pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import "Tier.js" as Tier
import "MergeLogic.js" as MergeLogic
import "GaggleLink.js" as GaggleLink

// Bridge to backend.py --serve: newline-delimited JSON over stdin/stdout,
// one request in flight, Ember CalendarStore pattern.
QtObject {
    id: store
    property string pythonPath: Quickshell.env("GOOSE_CONTACTS_PYTHON")
        || "/home/xhr1s/.local/share/goose-contacts/venv/bin/python"
    property string backendPath: Quickshell.env("GOOSE_CONTACTS_BACKEND")
        || "/home/xhr1s/.local/lib/goose-contacts/backend.py"
    property var contacts: []
    property int skippedUnparsable: 0
    property var contact: null
    property bool online: false
    property bool ready: false
    property bool loading: false
    property bool saving: false
    property string error: ""
    property string mutationError: ""
    property string mutationErrorCode: ""
    property string conflictFile: ""
    property string lastStderr: ""
    property string viewMode: "list"
    // The saved UI state (backend ui.json): viewMode and the list's kind, sort and filters. set-ui-state replaces the whole
    // object, so every write sends all of it.
    property var uiState: ({})
    signal listUiLoaded(var list)
    property string message: ""
    property bool messageFailed: false
    // Clean up (merge engine): review groups, the last apply result, session-local skips.
    property var reviewGroups: []
    property var reviewCounts: ({})
    property bool reviewLoaded: false
    property bool reviewLoading: false
    property bool applying: false
    property string reviewError: ""
    property string resultLine: ""
    property var resultIssues: []
    property var skipped: ({})
    property var applyNames: ({})
    // Facts people shared in conversations (backend op facts), grouped by contact.
    property var factGroups: []
    property int factCount: 0
    property int factsUnattached: 0
    // The profile field registry (backend op profile-schema, from profile_schema.json): sections, fields (type, label,
    // storage, known flag...), vocabularies and the pickers' reference data (countries, languages, title suggestions).
    // The views generate their sections, rows and editor blocks from it.
    property var profileSchema: ({sections: [], fields: [], vocab: {}, reference: {countries: [], languages: [], title_suggestions: [], suffix_suggestions: []}, known_total: 0})
    readonly property bool profileSchemaLoaded: profileSchema.fields.length > 0
    // Profile details waiting in Clean up (op profile-suggestions): {uid, name, items} per contact, and the counts.
    property var profileGroups: []
    property int profileCount: 0
    property int profileConfident: 0
    signal profileApplied(string line)
    // Channel activity of the open contact (backend op activity).
    property var contactActivity: []
    property var contactMonthly: []
    property string activityUid: ""
    // The open contact's life timeline and relationship graph (backend ops timeline, graph) and the offline world map
    // (op world-map, read once): the profile's three visual panels.
    property var contactTimeline: null
    property var contactGraph: null
    property var worldMap: null
    function refreshPersonViews(uid): void {
        if (!uid) return;
        enqueue("timeline", {uid: uid});
        enqueue("graph", {uid: uid});
    }
    // Tiers, closest first (backend op tiers); the defaults until it answers.
    property var tiers: Tier.DEFAULT_TIERS
    property int unsavedWindowDays: 3
    // Sweep: the days of contact that make an unmarked person an acquaintance (config sweep_recent_days, op tiers).
    property int sweepRecentDays: 365
    // "ever" (default): unmarked people with any recorded interaction become acquaintances; "days": only within sweepRecentDays.
    property string sweepDefaultRule: "ever"
    property bool sweepBusy: false
    property string sweepLine: ""
    property bool sweepLineFailed: false
    // What takes the last sweep back in one bulk-apply call: {items, restore}, or null.
    property var sweepUndo: null
    // Triage (op triage): the pending suggestions, clearest first. The queue the view works through is a
    // copy taken when it opens; decisions are staged here and written in small batches.
    property var triageItems: []
    property bool triageLoaded: false
    property bool triageLoading: false
    property int triageUnclassified: 0
    property var triageBuffer: []
    property int triageInFlight: 0
    property var triageFailures: []
    readonly property bool triageBusy: triageBuffer.length > 0 || triageInFlight > 0
    readonly property int triageBatch: 8
    // Names (op names): proposals that fix names breaking "Given Family", most confident first. Decisions are staged
    // here (the row disappears at once) and written in small batches, like triage; each written batch can be taken back.
    property var namesItems: []
    property bool namesLoaded: false
    property bool namesLoading: false
    property var namesBuffer: []
    property var namesHidden: ({})
    property int namesInFlight: 0
    property string namesLine: ""
    property bool namesLineFailed: false
    // One entry per written batch of accepted names: {items: [{uid, restore}], count}. Undo pops the newest.
    property var namesUndoStack: []
    readonly property bool namesBusy: namesBuffer.length > 0 || namesInFlight > 0
    readonly property int namesBatch: 8
    readonly property int namesCount: namesItems.filter(entry => !namesHidden[entry.uid]).length
    // The archive (op archive-list), newest first.
    property var archived: []
    property bool archivedLoaded: false
    // Manual merge (CONTACTS-HUB.md 9.9): the open contact's journal entries (op merge-journal) and the last merge's
    // id, which the "Undo" next to the result line takes back (op merge-undo).
    property var contactMerges: []
    property string undoMergeId: ""
    property bool mergeBusy: false
    property string mergeError: ""
    property var callbacks: ({})
    readonly property int reviewTotal: reviewGroups.length + factCount + profileCount
    readonly property int reviewPending: reviewGroups.filter(group => !skipped[group.id]).length + factCount + profileCount
    property int nextId: 1
    property var queue: []
    property var current: null
    signal contactOpened()
    signal contactSaved()
    signal contactDeleted()
    signal listRefreshed()
    signal reviewRefreshed()
    signal triageRefreshed()
    signal archivedRefreshed()
    signal triageSettled()
    signal namesRefreshed()
    signal sweepApplied()
    signal mergeDone(string survivor)
    signal mergeUndone()

    Component.onCompleted: transport.running = true

    function enqueue(op, params): int {
        const request = Object.assign({id: nextId++, op: op}, params || {});
        queue = queue.concat([request]);
        sendNext();
        return request.id;
    }
    // A request with its own answer handler: cb(reply) gets the whole reply, ok or not, and the
    // generic handling below never sees it.
    function ask(op, params, cb): void {
        const request = Object.assign({id: nextId++, op: op}, params || {});
        const table = Object.assign({}, callbacks);
        table[request.id] = cb;
        callbacks = table;
        queue = queue.concat([request]);
        sendNext();
    }
    function sendNext(): void {
        if (!online || current || !queue.length) return;
        current = queue[0];
        queue = queue.slice(1);
        transport.write(JSON.stringify(current) + "\n");
        requestTimeout.restart();
    }
    function receive(line): void {
        let reply;
        try { reply = JSON.parse(line); } catch (_) {
            error = "The contacts service returned an unreadable response.";
            return;
        }
        if (!current || String(reply.id) !== String(current.id)) return;
        requestTimeout.stop();
        const request = current;
        current = null;
        const handler = callbacks[request.id];
        if (handler) {
            const rest = Object.assign({}, callbacks);
            delete rest[request.id];
            callbacks = rest;
            handler(reply);
            sendNext();
            return;
        }
        if (!reply.ok) {
            const failure = reply.error || {};
            const message = failure.message || "The contacts operation failed.";
            if (request.op === "create" || request.op === "update" || request.op === "delete" || request.op === "photo-add" || request.op === "photo-remove") {
                mutationError = message;
                mutationErrorCode = failure.code || "";
                conflictFile = failure.conflict_file || "";
                saving = false;
            } else if (request.op === "review") {
                reviewLoading = false;
                reviewError = message;
            } else if (request.op === "apply" || request.op === "facts-apply") {
                applying = false;
                resultLine = "Nothing was changed";
                resultIssues = [{name: "Clean up", text: message, failed: true}];
                refreshReview();
            } else if (request.op === "facts") {
                factGroups = [];
                factCount = 0;
                factsUnattached = 0;
            } else if (request.op === "activity") {
                if (request.uid === activityUid) { contactActivity = []; contactMonthly = []; }
            } else if (request.op === "tiers" || request.op === "profile-schema") {
                // keep the defaults
            } else if (request.op === "timeline" || request.op === "graph" || request.op === "world-map") {
                // the panel shows its empty state
            } else if (request.op === "profile-suggestions") {
                profileGroups = [];
                profileCount = 0;
                profileConfident = 0
            } else if (request.op === "triage") {
                triageLoading = false;
            } else if (request.op === "names") {
                namesLoading = false;
            } else if (request.op === "archive-list") {
                archived = [];
            } else if (request.op === "import-vcf" || request.op === "export-vcf") {
                store.message = message;
                store.messageFailed = true;
            } else {
                error = message;
                loading = false;
            }
            sendNext();
            return;
        }
        if (request.op === "list") {
            contacts = reply.contacts || [];
            skippedUnparsable = reply.skipped_unparsable || 0;
            loading = false;
            error = "";
            listRefreshed();
        } else if (request.op === "get") {
            contact = reply.contact || null;
            error = "";
            contactActivity = [];
            contactMonthly = [];
            activityUid = contact ? contact.uid : "";
            contactMerges = [];
            contactTimeline = null;
            contactGraph = null;
            if (contact) { enqueue("activity", {uid: contact.uid}); refreshMerges(contact.uid); refreshPersonViews(contact.uid); }
            contactOpened();
        } else if (request.op === "create" || request.op === "update" || request.op === "photo-add" || request.op === "photo-remove") {
            saving = false;
            mutationError = "";
            mutationErrorCode = "";
            conflictFile = "";
            contact = reply.contact || null;
            if (contact) refreshPersonViews(contact.uid);
            contactSaved();
            refresh();
        } else if (request.op === "delete") {
            saving = false;
            mutationError = "";
            contact = null;
            contactDeleted();
            refresh();
        } else if (request.op === "review") {
            reviewGroups = reply.groups || [];
            reviewCounts = reply.counts || {};
            reviewLoaded = true;
            reviewLoading = false;
            reviewError = "";
            reviewRefreshed();
        } else if (request.op === "facts") {
            factGroups = reply.groups || [];
            factCount = reply.count || 0;
            factsUnattached = reply.unattached_count || 0;
        } else if (request.op === "activity") {
            if (request.uid === activityUid) { contactActivity = reply.activity || []; contactMonthly = reply.monthly || []; }
        } else if (request.op === "profile-schema") {
            profileSchema = reply;
        } else if (request.op === "timeline") {
            if (contact && request.uid === contact.uid) contactTimeline = reply.timeline || null;
        } else if (request.op === "graph") {
            if (contact && request.uid === contact.uid) contactGraph = reply.graph || null;
        } else if (request.op === "world-map") {
            worldMap = reply.map ? {map: reply.map, europe: reply.europe} : null;
        } else if (request.op === "profile-suggestions") {
            profileGroups = reply.groups || [];
            profileCount = reply.count || 0;
            profileConfident = reply.confident || 0;
        } else if (request.op === "tiers") {
            if ((reply.tiers || []).length) tiers = reply.tiers;
            unsavedWindowDays = reply.unsaved_window_days || 3;
            sweepRecentDays = reply.sweep_recent_days || 365;
            sweepDefaultRule = reply.sweep_default_rule === "days" ? "days" : "ever";
        } else if (request.op === "triage") {
            triageItems = reply.items || [];
            triageUnclassified = reply.unclassified || 0;
            triageLoaded = true;
            triageLoading = false;
            triageRefreshed();
        } else if (request.op === "names") {
            namesItems = reply.items || [];
            namesHidden = ({});
            namesLoaded = true;
            namesLoading = false;
            namesRefreshed();
        } else if (request.op === "archive-list") {
            archived = reply.contacts || [];
            archivedLoaded = true;
            archivedRefreshed();
        } else if (request.op === "apply") {
            applying = false;
            summarizeApply(reply);
            refresh();
            refreshReview();
        } else if (request.op === "facts-apply") {
            applying = false;
            summarizeFacts(reply);
            refresh();
            refreshReview();
        } else if (request.op === "get-ui-state") {
            const state = reply.state || {};
            uiState = state;
            if (state.viewMode === "list" || state.viewMode === "grid") viewMode = state.viewMode;
            if (state.list && typeof state.list === "object") listUiLoaded(state.list);
        } else if (request.op === "import-vcf") {
            message = "Imported " + (reply.imported || 0) + " contact" + (reply.imported === 1 ? "." : "s.");
            messageFailed = false;
            refresh();
            refreshReview();
        } else if (request.op === "export-vcf") {
            message = "Exported " + (reply.count || 0) + " contacts to " + (reply.path || "");
            messageFailed = false;
        }
        sendNext();
    }
    function refresh(): void {
        if (!ready || !online) return;
        loading = true;
        enqueue("list", {});
    }
    function open(uid): void { enqueue("get", {uid: uid}); }
    // CONTACTS-HUB.md 13.1: open a profile by an id another app holds. A merged-away id leads to the contact that absorbed it
    // (the card op resolves it); an unknown one shows a short "not found" line and changes nothing else.
    function openFollowing(uid): void {
        ask("card", {uid: String(uid)}, reply => {
            if (reply.ok && reply.card) { open(reply.card.id); return; }
            message = "Contact not found";
            messageFailed = true;
            notFoundTimer.restart();
        });
    }
    // A link on a profile opens in the user's browser ONLY from a click on it; the app never opens
    // one by itself. GOOSE_CONTACTS_NO_OPEN=1 (the test harness) records the address instead of opening anything.
    property bool linksMocked: Quickshell.env("GOOSE_CONTACTS_NO_OPEN") === "1"
    property var openedLinks: []
    function openLink(url): void {
        const text = String(url || "");
        if (!/^https?:\/\//i.test(text)) return;
        if (linksMocked) { openedLinks = openedLinks.concat([text]); return; }
        Qt.openUrlExternally(text);
    }
    // The Message button (phase 11): open the contact's conversation in Messenger through the gaggle:// handler, then bring Messenger's
    // window forward (GaggleFocuser). Only the address GaggleLink builds from the contact's uid and gaggle:<digits> origins is
    // ever opened; with nothing to build, nothing happens. GOOSE_CONTACTS_NO_OPEN=1 records it in openedLinks, like openLink.
    // uid: the contact's id; personIds: the ids GaggleLink.personIds read from the card's origins.
    function openGaggle(uid, personIds): void {
        const address = GaggleLink.url(String(uid || ""), personIds || []);
        if (address === "") return;
        if (linksMocked) openedLinks = openedLinks.concat([address]);
        else Qt.openUrlExternally(address);
        gaggleFocuser.bringForward();
    }
    property GaggleFocuser gaggleFocuser: GaggleFocuser { allowLive: !store.linksMocked }
    function refreshTriage(): void {
        if (!ready || !online || triageBusy) return;
        triageLoading = true;
        enqueue("triage", {});
    }
    function refreshNames(): void {
        if (!ready || !online || namesBusy) return;
        namesLoading = true;
        enqueue("names", {});
    }
    // item: {uid, given, middle?, family, note_add?} or {uid, skip: true}. The row is hidden now; the write comes later.
    function stageNames(item): void {
        const hidden = Object.assign({}, namesHidden);
        hidden[item.uid] = true;
        namesHidden = hidden;
        const rest = namesBuffer.filter(entry => entry.uid !== item.uid);
        namesBuffer = rest.concat([item]);
        if (namesBuffer.length >= namesBatch) flushNames();
        else namesFlushTimer.restart();
    }
    // Many at once ("Accept all confident"): hidden now, one names-apply call, one snapshot.
    function stageNamesMany(items): void {
        const hidden = Object.assign({}, namesHidden);
        for (const item of items) hidden[item.uid] = true;
        namesHidden = hidden;
        const uids = {};
        for (const item of items) uids[item.uid] = true;
        namesBuffer = namesBuffer.filter(entry => !uids[entry.uid]).concat(items);
        flushNames();
    }
    function flushNames(): void {
        namesFlushTimer.stop();
        if (!namesBuffer.length || !online || !ready) return;
        const items = namesBuffer;
        namesBuffer = [];
        namesInFlight++;
        ask("names-apply", {items: items}, reply => {
            namesInFlight--;
            if (!reply.ok) {
                namesLine = (reply.error && reply.error.message) || "The names were not saved";
                namesLineFailed = true;
            } else {
                const back = (reply.previous || []).map(before => ({uid: before.uid,
                    restore: {fn: before.fn, given: before.given, middle: before.middle || "", family: before.family,
                              prefix: before.prefix || "", suffix: before.suffix || "",
                              note: before.note, nicknames: before.nicknames || []}}));
                const failed = (reply.failed || []).length;
                const written = (reply.written || []).length;
                if (back.length) namesUndoStack = namesUndoStack.concat([{items: back, count: back.length}]);
                if (written || failed) {
                    namesLine = (written ? (written === 1 ? "Fixed 1 name" : "Fixed " + written + " names") : "Nothing was changed")
                        + (failed ? " · " + failed + " failed" : "");
                    namesLineFailed = failed > 0 && written === 0;
                }
            }
            if (!namesBusy) { refresh(); refreshNames(); }
        });
    }
    // Takes the newest written batch back (names-apply restore items put the old names and notes back).
    function undoNames(): void {
        if (!namesUndoStack.length || !online || !ready) return;
        if (namesBuffer.length) flushNames();
        const last = namesUndoStack[namesUndoStack.length - 1];
        namesUndoStack = namesUndoStack.slice(0, -1);
        namesInFlight++;
        ask("names-apply", {items: last.items}, reply => {
            namesInFlight--;
            if (!reply.ok) {
                namesLine = (reply.error && reply.error.message) || "The names were not put back";
                namesLineFailed = true;
            } else {
                const back = (reply.written || []).length;
                namesLine = "Put back " + back + (back === 1 ? " name" : " names");
                namesLineFailed = (reply.failed || []).length > 0 && back === 0;
            }
            if (!namesBusy) { refresh(); refreshNames(); }
        });
    }
    function refreshMerges(uid): void {
        ask("merge-journal", {uid: uid}, reply => {
            if (contact && contact.uid === uid) contactMerges = reply.ok ? (reply.entries || []) : [];
        });
    }
    // request: {uids, name: {given, middle, family, fn}, tier: slug|null, kind}. One snapshot and a journal entry
    // in the backend; the result line offers Undo until the next thing happens.
    function mergeManual(request): void {
        if (mergeBusy || !online || !ready) return;
        mergeBusy = true;
        mergeError = "";
        ask("merge-manual", request, reply => {
            mergeBusy = false;
            if (!reply.ok) {
                mergeError = (reply.error && reply.error.message) || "The contacts were not merged";
                return;
            }
            const name = reply.contact ? reply.contact.fn : "";
            undoMergeId = reply.merge_id;
            message = MergeLogic.mergedLine(request.uids.length, name);
            messageFailed = (reply.kept || []).length > 0;
            if (messageFailed) message += " " + reply.kept.length + " could not be removed and was kept.";
            toastTimer.restart();
            contact = null;
            mergeDone(reply.survivor);
            refresh();
            refreshReview();
        });
    }
    function undoMerge(id): void {
        if (mergeBusy || !online || !ready || !id) return;
        mergeBusy = true;
        ask("merge-undo", {id: id}, reply => {
            mergeBusy = false;
            undoMergeId = "";
            toastTimer.stop();
            if (!reply.ok) {
                const failure = reply.error || {};
                message = failure.code === "uid_exists" ? "A merged contact exists again, so the merge was not undone."
                        : (failure.message || "The merge was not undone");
                messageFailed = true;
            } else {
                const restored = (reply.restored || []).length;
                message = reply.survivor_restored
                    ? "Merge undone: " + restored + (restored === 1 ? " contact" : " contacts") + " put back."
                    : "Merge undone. The merged contact changed since, so its old version was saved as " + reply.conflict_file + ".";
                messageFailed = !reply.survivor_restored;
            }
            if (contact) contactMerges = [];
            mergeUndone();
            refresh();
            refreshReview();
        });
    }
    function refreshArchive(): void {
        if (!ready || !online) return;
        enqueue("archive-list", {});
    }
    // Decisions of the triage view wait here and go to the backend (one snapshot per batch) when
    // triageBatch of them are in, after a few quiet seconds, when the view closes and when the window does.
    function stageTriage(item): void {
        const rest = triageBuffer.filter(entry => entry.uid !== item.uid);
        triageBuffer = rest.concat([item]);
        if (triageBuffer.length >= triageBatch) flushTriage();
        else flushTimer.restart();
    }
    // Takes a decision back out of the buffer; false when it was already sent.
    function unstageTriage(uid): bool {
        const rest = triageBuffer.filter(entry => entry.uid !== uid);
        const found = rest.length !== triageBuffer.length;
        triageBuffer = rest;
        return found;
    }
    function flushTriage(): void {
        flushTimer.stop();
        if (!triageBuffer.length) { if (!triageInFlight) triageSettled(); return; }
        if (!online || !ready) return;
        const items = triageBuffer;
        triageBuffer = [];
        triageInFlight++;
        ask("triage-apply", {items: items}, reply => {
            triageInFlight--;
            if (!reply.ok) {
                triageFailures = triageFailures.concat([{text: (reply.error && reply.error.message) || "The decisions were not saved", items: items}]);
            } else {
                for (const failure of reply.failed || [])
                    triageFailures = triageFailures.concat([{text: failure.message || failure.code || "A decision was not saved", items: []}]);
            }
            if (!triageBusy) { refresh(); refreshArchive(); triageSettled(); }
        });
    }
    // One-off changes: set-tier, set-kind, archive, restore and plain updates, each with the reply handler.
    function setTier(uid, slug): void {
        ask("set-tier", {uid: uid, tier: slug || null}, reply => {
            if (reply.ok && contact && contact.uid === uid) { contact = reply.contact; }
            if (!reply.ok) { message = (reply.error && reply.error.message) || "The tier was not saved"; messageFailed = true; }
            refresh();
        });
    }
    function archiveContact(uid, reason): void {
        ask("archive", {uid: uid, reason: reason}, reply => {
            if (reply.ok) { contact = null; contactDeleted(); message = ""; messageFailed = false; }
            else { message = (reply.error && reply.error.message) || "The contact was not archived"; messageFailed = true; }
            refresh();
            refreshArchive();
            refreshTriage();
        });
    }
    // Forget: deletes the card and stores one-way fingerprints so the person is never suggested again (op forget).
    function forgetContact(uid): void {
        ask("forget", {uids: [uid]}, reply => {
            if (reply.ok) { contact = null; contactDeleted(); message = "Forgotten"; messageFailed = false; }
            else { message = (reply.error && reply.error.message) || "The contact was not forgotten"; messageFailed = true; }
            refresh();
            refreshArchive();
            refreshTriage();
        });
    }
    function restoreContact(uid): void {
        ask("restore", {uid: uid}, reply => {
            if (!reply.ok) { message = (reply.error && reply.error.message) || "The contact was not restored"; messageFailed = true; }
            else { message = ""; messageFailed = false; }
            refresh();
            refreshArchive();
            refreshTriage();
        });
    }
    // Sweep: plan is {items: [{uid, tier?, kind?, archive?}]}. One bulk-apply call, one snapshot; its reply says what
    // each card had before, which is all the one-call undo needs (restore the archived, put tier and kind back).
    function sweepApply(plan, summary): void {
        if (sweepBusy || !online || !ready) return;
        sweepBusy = true;
        sweepLine = "";
        sweepLineFailed = false;
        const planned = {};
        for (const item of plan.items) planned[item.uid] = item;
        ask("bulk-apply", plan, reply => {
            sweepBusy = false;
            if (!reply.ok) {
                sweepLine = (reply.error && reply.error.message) || "The sweep was not applied";
                sweepLineFailed = true;
                return;
            }
            const items = [];
            for (const before of reply.previous || []) {
                const item = planned[before.uid];
                if (!item || (item.tier === undefined && item.kind === undefined)) continue;
                const back = {uid: before.uid};
                if (item.tier !== undefined || item.kind !== undefined) back.tier = before.tier || null;
                if (item.kind !== undefined) back.kind = before.kind;
                items.push(back);
            }
            const done = (reply.written || []).length + (reply.archived || []).length;
            sweepUndo = done > 0 ? {items: items, restore: reply.archived || []} : null;
            const failed = (reply.failed || []).length;
            sweepLine = (done > 0 ? "Sweep applied: " + summary : "Nothing was changed")
                + (failed ? " · " + failed + " failed" : "");
            sweepLineFailed = failed > 0 && done === 0;
            sweepApplied();
            refresh();
            refreshArchive();
            refreshTriage();
        });
    }
    function sweepUndoLast(): void {
        if (sweepBusy || !sweepUndo || !online || !ready) return;
        const undo = sweepUndo;
        sweepBusy = true;
        ask("bulk-apply", undo, reply => {
            sweepBusy = false;
            if (!reply.ok) {
                sweepLine = (reply.error && reply.error.message) || "The sweep was not undone";
                sweepLineFailed = true;
                return;
            }
            const failed = (reply.failed || []).length;
            sweepUndo = null;
            const touched = {};
            for (const uid of (reply.written || []).concat(reply.restored || [])) touched[uid] = true;
            const count = Object.keys(touched).length;
            sweepLine = "Sweep undone: " + count + (count === 1 ? " contact" : " contacts") + " put back"
                + (failed ? " · " + failed + " failed" : "");
            sweepLineFailed = failed > 0;
            refresh();
            refreshArchive();
            refreshTriage();
        });
    }
    function refreshReview(): void {
        if (!ready || !online) return;
        reviewLoading = true;
        enqueue("review", {});
        enqueue("facts", {});
        enqueue("profile-suggestions", {});
    }
    // items: [{id: "p12" | "f3", accept: true} | {id, dismiss: true}] (ids from profile-suggestions). Used by the profile view's
    // chips (uid = the open contact, reopened afterwards) and by Clean up's Profile details (uid empty, review refreshed).
    function applyProfile(items, uid): void {
        if (applying || !online || !ready || !items.length) return;
        applying = true;
        resultLine = "";
        resultIssues = [];
        ask("profile-apply", {items: items}, reply => {
            applying = false;
            if (!reply.ok) {
                resultLine = "Nothing was changed";
                resultIssues = [{name: "Profile details", text: (reply.error && reply.error.message) || "Failed", failed: true}];
            } else {
                const accepted = (reply.accepted || []).length;
                const dismissed = (reply.dismissed || []).length;
                const parts = [];
                if (accepted) parts.push("added " + accepted + (accepted === 1 ? " detail" : " details") + " to profiles");
                if (dismissed) parts.push("dismissed " + dismissed);
                const line = parts.join(" · ") || "Nothing changed";
                resultLine = line.charAt(0).toUpperCase() + line.slice(1);
                const issues = [];
                for (const item of reply.failed || []) issues.push({name: "A detail", text: item.message || item.code || "Failed", failed: true});
                for (const item of reply.skipped || []) issues.push({name: "A detail", text: "Not applied (" + String(item.reason).replace(/_/g, " ") + ")", failed: false});
                resultIssues = issues;
                profileApplied(resultLine);
            }
            if (uid) open(uid);
            refresh();
            refreshReview();
        });
    }
    // plan: {merge, reject, import, update, enrich, archive, unsaved}. The first six are lists of group ids; an enrich entry
    // may be {id, names: false} to leave the suggested name out; unsaved is [{id, fn}]. archive archives "Probably unwanted" cards.
    function applyFacts(plan): void {
        if (applying || !online || !ready) return;
        applying = true;
        resultLine = "";
        resultIssues = [];
        reviewError = "";
        enqueue("facts-apply", plan);
    }
    // plan: {merge, reject, import, update}, each a list of group ids.
    function applyCleanup(plan): void {
        if (applying || !online || !ready) return;
        applying = true;
        resultLine = "";
        resultIssues = [];
        reviewError = "";
        const names = {};
        for (const group of reviewGroups) {
            names[group.id] = {name: group.merged ? group.merged.fn : "", kind: group.kind};
        }
        applyNames = names;
        enqueue("apply", plan);
    }
    function summarizeApply(reply): void {
        const applied = reply.applied || {};
        const names = applyNames;
        const rejected = reply.rejected || [];
        const kindOf = id => (names[id] && names[id].kind) || "";
        const dropped = rejected.filter(id => kindOf(id) === "new" || kindOf(id) === "unsaved").length;
        const turnedDown = rejected.filter(id => kindOf(id) === "enrich").length;
        const kept = rejected.filter(id => kindOf(id) === "unwanted").length;
        const parts = [];
        if (applied.merge) parts.push("merged " + applied.merge);
        if (applied.update) parts.push("updated " + applied.update);
        if (applied.import) parts.push("added " + applied.import);
        if (applied.enrich) parts.push("added details to " + applied.enrich + (applied.enrich === 1 ? " contact" : " contacts"));
        if (applied.archive) parts.push("archived " + applied.archive);
        if (kept) parts.push("kept " + kept);
        if (applied.unsaved) parts.push("named " + applied.unsaved + (applied.unsaved === 1 ? " number" : " numbers"));
        if (dropped) parts.push("left out " + dropped);
        if (turnedDown) parts.push("turned down " + turnedDown);
        if (rejected.length - dropped - turnedDown - kept) parts.push("kept apart " + (rejected.length - dropped - turnedDown - kept));
        let line = parts.join(" · ");
        if (!line.length) line = "Nothing changed";
        resultLine = line.charAt(0).toUpperCase() + line.slice(1);
        const label = id => (names[id] && names[id].name) || "A contact";
        const issues = [];
        for (const item of reply.failed || []) issues.push({name: label(item.id), text: item.message || item.code || "Failed", failed: true});
        for (const item of reply.skipped || []) issues.push({name: label(item.id), text: "Not applied (" + String(item.reason).replace(/_/g, " ") + ")", failed: false});
        resultIssues = issues;
    }
    function summarizeFacts(reply): void {
        const accepted = (reply.accepted || []).length;
        const rejected = (reply.rejected || []).length;
        const parts = [];
        if (accepted) parts.push("added " + accepted + (accepted === 1 ? " fact" : " facts") + " to contacts");
        if (rejected) parts.push("rejected " + rejected + (rejected === 1 ? " fact" : " facts"));
        let line = parts.join(" · ");
        if (!line.length) line = "Nothing changed";
        resultLine = line.charAt(0).toUpperCase() + line.slice(1);
        const issues = [];
        for (const item of reply.failed || []) issues.push({name: "A fact", text: item.message || item.code || "Failed", failed: true});
        for (const item of reply.skipped || []) issues.push({name: "A fact", text: "Not applied (" + String(item.reason).replace(/_/g, " ") + ")", failed: false});
        resultIssues = issues;
    }
    function skipGroup(id): void {
        const next = Object.assign({}, skipped);
        next[id] = true;
        skipped = next;
    }
    function unskipAll(): void { skipped = ({}); }
    function clearMutation(): void {
        mutationError = "";
        mutationErrorCode = "";
        conflictFile = "";
    }
    function create(fields): void {
        if (saving) return;
        if (!online || !ready) { mutationError = "The contacts service is unavailable. Your draft is kept here."; return; }
        saving = true;
        clearMutation();
        enqueue("create", {fields: fields});
    }
    function update(uid, fields, expected): void {
        if (saving) return;
        if (!online || !ready) { mutationError = "The contacts service is unavailable. Your draft is kept here."; return; }
        saving = true;
        clearMutation();
        enqueue("update", {uid: uid, fields: fields, expected: expected});
    }
    // The pictures of a person (op photo-add / photo-remove): the same conflict-aware write as an update.
    function addPhoto(uid, path, expected): void {
        if (saving) return;
        if (!online || !ready) { mutationError = "The contacts service is unavailable."; return; }
        saving = true;
        clearMutation();
        enqueue("photo-add", {uid: uid, path: path, expected: expected});
    }
    function removePhoto(uid, index, expected): void {
        if (saving) return;
        if (!online || !ready) { mutationError = "The contacts service is unavailable."; return; }
        saving = true;
        clearMutation();
        enqueue("photo-remove", {uid: uid, index: index, expected: expected});
    }
    // Custom field templates (config.json custom_field_templates): saved or deleted, then the registry is read again so every
    // editor and the profile view offer the change.
    function saveTemplate(template): void {
        ask("custom-template-save", {template: template}, reply => {
            if (!reply.ok) { message = (reply.error && reply.error.message) || "The template was not saved"; messageFailed = true; }
            else enqueue("profile-schema", {});
        });
    }
    function deleteTemplate(name): void {
        ask("custom-template-delete", {name: name}, reply => {
            if (!reply.ok) { message = (reply.error && reply.error.message) || "The template was not deleted"; messageFailed = true; }
            else enqueue("profile-schema", {});
        });
    }
    function remove(uid): void {
        if (saving) return;
        if (!online || !ready) { mutationError = "The contacts service is unavailable. Nothing was deleted."; return; }
        saving = true;
        clearMutation();
        enqueue("delete", {uid: uid});
    }
    function setViewMode(mode): void {
        if (mode !== "list" && mode !== "grid") return;
        if (viewMode === mode) return;
        viewMode = mode;
        uiState = Object.assign({}, uiState, {viewMode: mode});
        if (online) enqueue("set-ui-state", {state: uiState});
    }
    // The main list's kind, sort and filters (ContactListPane.uiSnapshot).
    function saveListUi(list): void {
        uiState = Object.assign({}, uiState, {list: list});
        if (online) enqueue("set-ui-state", {state: uiState});
    }
    function importVcf(path): void {
        if (!online || !ready) { message = "The contacts service is unavailable."; messageFailed = true; return; }
        message = "";
        messageFailed = false;
        enqueue("import-vcf", {path: path});
    }
    function exportAll(): void {
        if (!online || !ready) { message = "The contacts service is unavailable."; messageFailed = true; return; }
        message = "";
        messageFailed = false;
        enqueue("export-vcf", {});
    }
    function retry(): void {
        if (online) { refresh(); return; }
        error = "";
        lastStderr = "";
        transport.running = true;
    }

    property Process transport: Process {
        command: [store.pythonPath, store.backendPath, "--serve"]
        stdinEnabled: true
        stdout: SplitParser { onRead: line => store.receive(line) }
        stderr: SplitParser { onRead: line => { store.lastStderr = line.slice(0, 600); } }
        onStarted: {
            store.online = true;
            store.ready = true;
            store.current = null;
            store.queue = [];
            store.enqueue("get-ui-state", {});
            store.enqueue("tiers", {});
            store.enqueue("profile-schema", {});
            store.enqueue("world-map", {});
            store.refresh();
            store.refreshReview();
            store.refreshArchive();
            store.refreshTriage();
            store.refreshNames();
        }
        onExited: (code, status) => {
            store.online = false;
            store.ready = false;
            store.loading = false;
            store.reviewLoading = false;
            store.applying = false;
            store.triageInFlight = 0;
            store.triageLoading = false;
            store.namesInFlight = 0;
            store.namesLoading = false;
            store.callbacks = ({});
            store.current = null;
            store.queue = [];
            requestTimeout.stop();
            if (store.saving) {
                store.mutationError = "The contacts service stopped. Check the contact before retrying; your draft is kept here.";
                store.saving = false;
            }
            store.error = store.lastStderr || "The contacts service stopped. Retry to reconnect.";
        }
    }
    property Timer requestTimeout: Timer {
        interval: 30000
        onTriggered: {
            store.error = "The contacts service is taking too long. Retry to reconnect.";
            store.transport.running = false;
        }
    }
    property Timer flushTimer: Timer {
        interval: 6000
        onTriggered: store.flushTriage()
    }
    property Timer toastTimer: Timer {
        interval: 45000
        onTriggered: { store.undoMergeId = ""; if (store.message.indexOf("Merged ") === 0) store.message = ""; }
    }
    property Timer notFoundTimer: Timer {
        interval: 5000
        onTriggered: { if (store.message === "Contact not found") { store.message = ""; store.messageFailed = false; } }
    }
    property Timer namesFlushTimer: Timer {
        interval: 5000
        onTriggered: store.flushNames()
    }
    property Timer refreshTimer: Timer {
        interval: 60000
        running: store.ready && store.online
        repeat: true
        onTriggered: store.refresh()
    }
}
