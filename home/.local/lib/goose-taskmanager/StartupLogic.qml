pragma ComponentBehavior: Bound
import QtQuick
import "StartupModel.js" as SM

// The requests of the Startup or Services page, with no look of its own (StartupFlow is this plus the
// menu, the question and the log; the kit is not needed here, so qmltestrunner runs this as it is): the
// switch, Start / Stop / Restart, Repair, the journal's request, the question before something risky
// (confirmRequested), and the words afterwards. The pages own the rows and the cursor; this owns the
// requests in flight.
//
// A command leaves through `sender` (TaskManager.request: it adds the request's id, sends the command
// to the sampler and returns the id, or "" when the sampler is not there); the sampler's answer comes
// back through handleResult(msg) (a `result`) and handleJournal(msg) (a `journal`), each returning
// whether it was ours. A toggle is shown at once (`optimistic`: key -> bool, which the page puts over the
// sampler's state, and `pending`: key -> true, which dims the switch) and the next message confirms it
// (reconcile) or, when the result says no, the row goes back and a toast says why. A request that is
// not answered in 45 s (above the sampler's own 40 s systemctl timeout) says "Still working on ..." and
// keeps waiting, so a slow Stop or Restart still reports its real result; one nobody answers in 3 min is
// dropped the same way: the activity helper may be gone. A row with a request out takes no second one.
//
// Nothing here decides what is allowed: the sampler locks, confirms and refuses (a row's can_toggle,
// needs_confirm, lock_reason), and this only words it. A row that needs a confirm asks before turning
// off, stopping or restarting; the sampler's confirm_text is the consequence, StartupModel.confirmCopy
// words the question for the action.
Item {
    id: flow

    property bool testMode: false
    property bool services: false           // the Services page: its switch is the unit's enable and disable
    property bool systemScope: false         // Services > System: read-only, nothing to change
    property var shownAt: ({})               // key -> when a toggle was shown
    property var optimistic: ({})            // key -> bool: a toggle in flight shows the new state
    property var pending: ({})               // key -> true while a request on it is out
    property var requests: ({})              // id -> {kind, key, name, on, action, at, takes}
    property string journalId: ""
    property string journalTitle: ""
    property string journalUnit: ""
    property string journalBody: ""
    property bool journalLoading: false
    property var menuRow: null
    property var asked: null                 // the question on screen: {kind, row, on, action}
    readonly property int answerMs: 45000    // "Still working on ...": above the sampler's 40 s timeout
    readonly property int giveUpMs: 180000   // no answer at all: the helper is gone
    readonly property int holdMs: 12000      // how long a shown toggle waits for the sampler to agree

    property var sender: null                // function(command) -> request id, "" when it could not be sent
    signal toast(string text, string tone)
    signal copyRequested(string text, string what)
    signal changed()                         // optimistic or pending changed: the page rebuilds its rows
    signal confirmRequested(var words)       // StartupModel.confirmCopy's {title, text, acceptText, tone, iconName}
    signal journalRequested()                // the journal was asked for: show the sheet

    function str(value) {
        return typeof value === "string" ? value : "";
    }

    function copy(map) {
        const out = {};
        for (const k in map)
            out[k] = map[k];
        return out;
    }

    function remember(id, request) {
        const next = copy(flow.requests);
        request.at = Date.now();
        next[id] = request;
        flow.requests = next;
        const busy = copy(flow.pending);
        busy[request.key] = true;
        flow.pending = busy;
        flow.changed();
    }

    function forget(id) {
        const request = flow.requests[id];
        if (!request)
            return null;
        const next = copy(flow.requests);
        delete next[id];
        flow.requests = next;
        const busy = copy(flow.pending);
        let still = false;
        for (const other in next)
            if (next[other].key === request.key)
                still = true;
        if (!still)
            delete busy[request.key];
        flow.pending = busy;
        return request;
    }

    function revert(key) {
        if (flow.optimistic[key] === undefined)
            return;
        const next = copy(flow.optimistic);
        delete next[key];
        flow.optimistic = next;
        const times = copy(flow.shownAt);
        delete times[key];
        flow.shownAt = times;
    }

    function showToggle(key, on) {
        const next = copy(flow.optimistic);
        next[key] = on;
        flow.optimistic = next;
        const times = copy(flow.shownAt);
        times[key] = Date.now();
        flow.shownAt = times;
    }

    // ---- Switch

    // A request on this row is out: a second one would race it (Space auto-repeat sends the opposite toggle).
    function busy(row) {
        return !!(row && flow.pending[row.key]);
    }

    function toggle(row, on) {
        if (!row || row.kind === "header" || busy(row))
            return;
        const req = SM.toggleRequest(row, on, "", flow.services);
        if (req.command === null && !req.ask) {
            if (req.reason !== "")
                flow.toast(row.title + ": " + req.reason, "neutral");
            return;
        }
        if (req.ask) {
            flow.ask({kind: "toggle", row: row, on: on, action: on ? "enable" : "disable"});
            return;
        }
        sendToggle(row, on);
    }

    // Sends a command through the host: its request id, or "" (and a toast) when the sampler is not there.
    function dispatch(command, name) {
        const id = flow.sender ? String(flow.sender(command) || "") : "";
        if (id === "")
            flow.toast("Couldn't change " + name + ": the activity helper isn't answering", "danger");
        return id;
    }

    function sendToggle(row, on) {
        const req = SM.toggleRequest(row, on, "", flow.services);
        if (req.command === null)
            return;
        const id = dispatch(req.command, row.title);
        if (id === "")
            return;
        remember(id, {kind: "toggle", key: row.key, name: row.title, on: on, row: row, action: on ? "enable" : "disable"});
        showToggle(row.key, on);
        flow.changed();
    }

    // ---- Start, stop, restart, repair

    function unitAction(row, action) {
        if (!row || row.kind === "header" || busy(row))
            return;
        if (row.needsConfirm && (action === "stop" || action === "restart")) {
            flow.ask({kind: "action", row: row, on: false, action: action});
            return;
        }
        sendAction(row, action);
    }

    function sendAction(row, action) {
        let command;
        if (row.source === "hyprland" && action === "stop")
            command = {op: "stop_scope", key: row.key};
        else if (row.unit !== "")
            command = {op: "unit_action", unit: row.unit, action: action, now: true};
        else
            return;
        const id = dispatch(command, row.title);
        if (id !== "")
            remember(id, {kind: "action", key: row.key, name: row.title, action: action, row: row});
    }

    function repair(row) {
        if (!row || !row.canRepair || busy(row))
            return;
        const id = dispatch({op: "autostart_repair", key: row.key}, row.title);
        if (id !== "")
            remember(id, {kind: "repair", key: row.key, name: row.title, action: "repair", row: row});
    }

    // ---- Journal

    function showJournal(row) {
        if (!row || !row.hasJournal)
            return;
        const id = dispatch({op: "journal", unit: row.unit}, row.title + "'s log");
        if (id === "")
            return;
        flow.journalId = id;
        flow.journalTitle = row.title;
        flow.journalBody = "";
        flow.journalLoading = true;
        flow.journalUnit = row.unit;
        flow.journalRequested();
    }

    function handleJournal(msg) {
        if (!msg || msg.id !== flow.journalId || flow.journalId === "")
            return false;
        flow.journalLoading = false;
        if (msg.ok === false)
            flow.journalBody = "Couldn't read the log: " + SM.errorReason(msg.error);
        else {
            const text = SM.journalText(msg.lines);
            flow.journalBody = text !== "" ? text : "Nothing has been logged for this service yet.";
        }
        return true;
    }

    // ---- Answers

    function handleResult(msg) {
        if (!msg || !msg.id)
            return false;
        // A journal request answered with a result is a refusal (not a user unit, say).
        if (msg.id === flow.journalId && msg.ok === false) {
            flow.journalLoading = false;
            flow.journalBody = "Couldn't read the log: " + SM.errorReason(msg.error);
            return true;
        }
        const request = forget(msg.id);
        if (!request)
            return false;
        if (msg.ok === false) {
            revert(request.key);
            flow.toast(SM.actionFailed(request.action, request.name, msg.error, msg.detail), "danger");
            flow.changed();
            return true;
        }
        if (request.kind === "toggle")
            flow.toast(SM.toggledText(request.row, request.on), "success");
        else if (request.kind === "repair")
            flow.toast("Fixed " + request.name + ". It will start at next login.", "success");
        else
            flow.toast(SM.actionDone(request.action, request.name), "success");
        flow.changed();
        return true;
    }

    // A new message from the sampler: a toggle it now agrees with stops being "shown", and one it still
    // doesn't agree with after holdMs goes back (the change did not take).
    function reconcile(list) {
        const live = {};
        for (let i = 0; i < list.length; ++i)
            if (list[i] && typeof list[i].key === "string")
                live[list[i].key] = list[i];
        const now = Date.now();
        let altered = false;
        for (const key in flow.optimistic) {
            const item = live[key];
            const at = flow.shownAt[key] || 0;
            const inFlight = !!flow.pending[key];
            if (item && item.enabled === flow.optimistic[key] && !inFlight) {
                revert(key);
                altered = true;
            } else if (!inFlight && now - at > flow.holdMs) {
                // The change did not take (a unit turned on for every user can't be turned off here):
                // say so, never snap back in silence.
                revert(key);
                altered = true;
                flow.toast((item && str(item.name) !== "" ? str(item.name) : key) + " didn't change", "danger");
            }
        }
        if (altered)
            flow.changed();
    }

    // ---- Questions

    function ask(choice) {
        flow.asked = choice;
        flow.confirmRequested(SM.confirmCopy(choice.row, choice.action));
    }

    // The question was answered: Yes sends what was asked, No forgets it.
    function confirmAccepted() {
        const choice = flow.asked;
        flow.asked = null;
        if (!choice)
            return;
        if (choice.kind === "toggle")
            flow.sendToggle(choice.row, choice.on);
        else
            flow.sendAction(choice.row, choice.action);
    }

    function confirmRejected() {
        flow.asked = null;
    }

    // ---- Expiry: a slow answer is worked on; no answer at all means the helper is gone.
    Timer {
        interval: 1000
        repeat: true
        running: Object.keys(flow.requests).length > 0 && !flow.testMode
        onTriggered: flow.expire(Date.now())
    }

    function expire(now) {
        let altered = false;
        for (const id in flow.requests) {
            const request = flow.requests[id];
            if (now - request.at > flow.giveUpMs) {
                flow.forget(id);
                flow.revert(request.key);
                flow.toast("Couldn't " + (request.kind === "toggle" ? (request.on ? "turn on " : "turn off ") : "change ")
                           + request.name + ": no answer from the activity helper", "danger");
                altered = true;
            } else if (now - request.at > flow.answerMs && !request.warned) {
                // Kept: a late result still toasts normally, and the row stays busy meanwhile.
                request.warned = true;
                flow.toast("Still working on " + request.name, "neutral");
            }
        }
        if (altered)
            flow.changed();
    }
}
