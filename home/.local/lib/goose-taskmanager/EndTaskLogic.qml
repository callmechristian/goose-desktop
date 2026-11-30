pragma ComponentBehavior: Bound
import QtQuick
import "Model.js" as Model

// Ending, force quitting, pausing and restarting: what a row asks for, the dialog it needs, the
// request to the sampler, and the feedback (the dimmed "Ending" row, the toast, the "didn't close"
// notice). It holds no rows; TaskManager passes it the flat row object (Model.blankRow fields)
// and tells it about every tick.
//
// It imports no kit file (the kit pulls in Quickshell, which qmltestrunner cannot load), so
// tests/qml/tst_taskmanager_endtask.qml runs it as it is. The dialog is the host's: EndTaskFlow
// opens a GooseDialog on confirmRequested and answers with accept() or reject(); every request that
// leaves for the sampler is also announced by commandSent.
//
//   End task      ordinary: no dialog, TERM. Asks first for an agent, for a task that hosts agents
//                 (a terminal, or its shell, running Claude Code), for a part of the GoOSe agent and for
//                 every Background group. TERM goes to the group's roots.
//   Force quit    always asks; KILL goes to every member.
//   Pause/Resume  STOP / CONT, no dialog.
//   Restart       goose-agent.service asks; other services restart at once.
//
// A row that was sent TERM is "Ending" (dimmed, a spinner) until a tick shows it gone ("Ended X"
// toast) or graceMs pass with it still alive (then a notice offers Force quit). A request that
// the sampler answers with "gone", or with nothing alive, ends it too, but the row stays "Ending"
// until a tick drops it, so a repeated Delete cannot end whatever the cursor moves to. While a row
// is Ending it takes no second request. The sampler enforces what is allowed (own processes only,
// never protected ones); the same rules disable the same items in the UI, and a key on a row that
// cannot be ended says why in a toast.
Item {
    id: flow

    property var bridge: null               // SamplerBridge: send(object)
    property bool testMode: false
    readonly property int graceMs: 5000
    readonly property int recentMs: 10000   // how long an ended row is remembered (for the cursor)

    // pendingKey -> {name, row, target, started, stuck, forced, done}
    property var pending: ({})
    // The Ending marks Model.flatten* take: {pendingKey: true}, without the ones that gave up.
    property var endingKeys: ({})
    // The "didn't close" notice: {key, name, row} or null.
    property var notice: null
    // pendingKey -> {at: when it was seen gone, roots: the group's roots then}, for recentMs.
    property var recentlyEnded: ({})
    // When the last tick arrived (the clock of checkTick), whether or not the lists were frozen.
    property double lastTickAt: 0
    property bool dialogOpen: false         // the host's dialog is showing (EndTaskFlow binds it)

    property int sent: 0                    // requests sent, for ids and for tests

    signal toast(string text, string tone)  // tone: neutral | success | danger
    signal endingChanged()                  // the Ending marks or the notice changed: rebuild the rows
    signal commandSent(var command)         // a request left for the sampler (tests record it)
    signal confirmRequested(var request)    // a dialog is needed: {kind, row, plan}; the host answers with accept()/reject()

    // The request waiting for the dialog's answer.
    property var asked: null                // {kind: "end" | "force" | "restart", row, sig}
    property var requests: ({})             // id -> {kind, name, key}

    // ---- Public actions (a row object as TaskManager keeps it)

    // True when the row is being ended and has not given up (a stuck row may be asked again).
    function inFlight(row) {
        const entry = row ? flow.pending[Model.pendingKey(row)] : null;
        return !!entry && !entry.stuck;
    }

    // Was this row ended (seen gone) in the last recentMs? A group that came back under the same
    // key (an app relaunched, a service restarted) has new roots, so it counts as a new row.
    // Age is read on the clock checkTick keeps (lastTickAt, the arrival time of the last tick, which
    // tests set), or the given `at`; Date.now() only before any tick has arrived.
    function endedRecently(key, roots, at) {
        const seen = flow.recentlyEnded[key];
        const now = at !== undefined ? at : flow.lastTickAt > 0 ? flow.lastTickAt : Date.now();
        if (seen === undefined || now - seen.at > flow.recentMs)
            return false;
        return !seen.roots || !roots || seen.roots === roots;
    }

    // Being ended (and not given up), or already seen gone: a held row (frozen list, Ctrl down) must
    // not be asked twice, whichever path asks.
    function settled(row) {
        return inFlight(row) || endedRecently(Model.pendingKey(row), row ? row.roots || "" : "");
    }

    // A key on a row that cannot be ended: say why, rather than nothing. A placeholder (the row
    // closed while the list was held) says nothing: it is already closed.
    function blocked(row, verb) {
        if (row && row.gone)
            return;
        flow.toast(Model.blockedText(row, verb), "neutral");
    }

    function endTask(row) {
        if (!row)
            return;
        if (!row.canEnd) {
            if (row.reason)
                blocked(row, "end");
            return;
        }
        if (settled(row))
            return;
        const plan = Model.endPlan(row, false);
        if (plan.dialog)
            ask("end", row, plan);
        else
            sendEnd(row, plan.sig, false);
    }

    function forceQuit(row) {
        if (!row)
            return;
        if (!row.canEnd) {
            if (row.reason)
                blocked(row, "end");
            return;
        }
        if (settled(row))
            return;
        ask("force", row, Model.endPlan(row, true));
    }

    function togglePause(row) {
        if (!row)
            return;
        const paused = row.kind === "group" ? row.statusKind === "paused" : row.pstate === "T";
        if (!row.canEnd) {
            if (row.reason)
                blocked(row, paused ? "resume" : "pause");
            return;
        }
        if (settled(row))
            return;
        const id = nextId();
        if (!post(Model.signalCommand(row, paused ? "CONT" : "STOP", id))) {
            helperDown(Model.displayName(row), paused ? "resume" : "pause");
            return;
        }
        remember(id, paused ? "resume" : "pause", row);
    }

    function restartService(row) {
        if (!row || !row.canRestart)
            return;
        const plan = Model.restartPlan(row);
        if (plan.dialog) {
            ask("restart", row, plan);
        } else {
            sendRestart(row);
        }
    }

    // The notice's Force quit: the same dialog as the menu's.
    function forceQuitNoticed() {
        if (flow.notice && flow.notice.row)
            forceQuit(flow.notice.row);
    }

    // Dismissing the notice gives up on that row: it is no longer waited for.
    function dismissNotice() {
        if (!flow.notice)
            return;
        const key = flow.notice.key;
        flow.notice = null;
        if (flow.pending[key])
            drop(key);
        else
            flow.endingChanged();
    }

    // A row looks like it is being ended without a request (fixtures, screenshots).
    function markEnding(row, stuck) {
        if (!row)
            return;
        const key = Model.pendingKey(row);
        const next = copy(flow.pending);
        next[key] = {name: Model.displayName(row), row: row, target: Model.targetOf(row),
                     started: Date.now(), stuck: !!stuck, forced: false, done: false};
        flow.pending = next;
        if (stuck)
            flow.notice = {key: key, name: Model.displayName(row), row: row};
        publish();
    }

    function clear() {
        flow.pending = ({});
        flow.notice = null;
        publish();
    }

    // ---- What the sampler tells us

    // {t: "result", id, ok, error, alive: [pid]}
    function handleResult(msg) {
        const request = flow.requests[msg.id];
        if (!request)
            return;
        const next = copy(flow.requests);
        delete next[msg.id];
        flow.requests = next;
        const name = request.name;
        const ends = request.kind === "end" || request.kind === "force";
        // "gone" on an end is what we wanted: it is already closed.
        if (msg.ok === false && !(ends && msg.error === "gone")) {
            if (ends)
                drop(request.key);
            const verb = request.kind === "pause" ? "pause" : request.kind === "resume" ? "resume"
                       : request.kind === "restart" ? "restart" : "end";
            flow.toast("Couldn't " + verb + " " + name + ": " + Model.errorReason(msg.error, request.kind), "danger");
            return;
        }
        if (request.kind === "restart") {
            flow.toast("Restarted " + name, "success");
        } else if (ends && (msg.ok === false || (Array.isArray(msg.alive) && msg.alive.length === 0))) {
            // Gone. The entry stays (and the row keeps saying "Ending") until a tick drops the row.
            const entry = flow.pending[request.key];
            if (entry && !entry.done) {
                const kept = copy(flow.pending);
                kept[request.key] = {name: entry.name, row: entry.row, target: entry.target, started: entry.started,
                                     stuck: false, forced: entry.forced, done: true};
                flow.pending = kept;
                if (flow.notice && flow.notice.key === request.key)
                    flow.notice = null;
                publish();
                flow.toast("Ended " + name, "success");
            }
        }
    }

    // Every tick, as the sampler sent it (frozen or not): is anything pending gone, or stuck?
    // `at` is the arrival time (tests pass their own clock).
    function checkTick(tick, at) {
        const now = at !== undefined ? at : Date.now();
        flow.lastTickAt = now;
        const keys = Object.keys(flow.pending);
        if (keys.length === 0)
            return;
        let changed = false;
        const next = copy(flow.pending);
        for (let i = 0; i < keys.length; ++i) {
            const entry = next[keys[i]];
            const alive = Model.aliveIn(tick, entry.target);
            if (alive === false) {
                delete next[keys[i]];
                changed = true;
                markEnded(keys[i], now, entry.row ? entry.row.roots : "");
                if (!entry.done)
                    flow.toast("Ended " + entry.name, "success");
                if (flow.notice && flow.notice.key === keys[i])
                    flow.notice = null;
            } else if (alive === true && entry.done && now - entry.started >= flow.graceMs) {
                // It was answered gone, yet something with that name lives (a new instance): stop waiting.
                delete next[keys[i]];
                changed = true;
            } else if (alive === true && !entry.stuck && !entry.done && now - entry.started >= flow.graceMs) {
                next[keys[i]] = {name: entry.name, row: entry.row, target: entry.target, started: entry.started,
                                 stuck: true, forced: entry.forced, done: false};
                flow.notice = {key: keys[i], name: entry.name, row: entry.row};
                changed = true;
            }
        }
        if (changed) {
            flow.pending = next;
            publish();
        }
    }

    // When ticks stop coming (the sampler paused or died) nothing can say whether a row is gone:
    // waits that ran out of time end. A wait that was answered "gone" is dropped quietly; the
    // others become the "didn't close" notice. While ticks arrive, checkTick decides.
    function expire(at) {
        const now = at !== undefined ? at : Date.now();
        if (now - flow.lastTickAt < flow.graceMs)
            return;
        const keys = Object.keys(flow.pending);
        let changed = false;
        const next = copy(flow.pending);
        for (let i = 0; i < keys.length; ++i) {
            const entry = next[keys[i]];
            if (entry.stuck || now - entry.started < flow.graceMs)
                continue;
            changed = true;
            if (entry.done) {
                delete next[keys[i]];
                markEnded(keys[i], now, entry.row ? entry.row.roots : "");
            } else {
                next[keys[i]] = {name: entry.name, row: entry.row, target: entry.target, started: entry.started,
                                 stuck: true, forced: entry.forced, done: false};
                flow.notice = {key: keys[i], name: entry.name, row: entry.row};
            }
        }
        if (changed) {
            flow.pending = next;
            publish();
        }
    }

    // ---- Internals

    function copy(object) {
        const out = {};
        for (const key in object)
            out[key] = object[key];
        return out;
    }

    function nextId() {
        flow.sent += 1;
        return "r" + flow.sent;
    }

    function remember(id, kind, row) {
        const next = copy(flow.requests);
        next[id] = {kind: kind, name: Model.displayName(row), key: Model.pendingKey(row)};
        flow.requests = next;
    }

    // Did the request reach the sampler? (A fixture or a test has no sampler: it is taken as sent.)
    function post(command) {
        const sent = flow.bridge ? flow.bridge.send(command) : false;
        const ok = flow.testMode ? true : sent;
        if (ok)
            flow.commandSent(command);
        return ok;
    }

    function helperDown(name, verb) {
        flow.toast("Couldn't " + verb + " " + name + ": the activity helper isn't running", "danger");
    }

    // Seen gone: remembered for recentMs, so the cursor does not move to the row that took its place.
    function markEnded(key, now, roots) {
        const next = {};
        for (const k in flow.recentlyEnded)
            if (now - flow.recentlyEnded[k].at <= flow.recentMs)
                next[k] = flow.recentlyEnded[k];
        next[key] = {at: now, roots: roots || ""};
        flow.recentlyEnded = next;
    }

    function publish() {
        const set = {};
        for (const key in flow.pending)
            if (!flow.pending[key].stuck)
                set[key] = true;
        flow.endingKeys = set;
        flow.endingChanged();
    }

    function drop(key) {
        if (!flow.pending[key])
            return;
        const next = copy(flow.pending);
        delete next[key];
        flow.pending = next;
        if (flow.notice && flow.notice.key === key)
            flow.notice = null;
        publish();
    }

    function sendEnd(row, sig, forced) {
        const id = nextId();
        const key = Model.pendingKey(row);
        if (!post(Model.signalCommand(row, sig, id))) {
            helperDown(Model.displayName(row), "end");
            return;
        }
        remember(id, forced ? "force" : "end", row);
        const next = copy(flow.pending);
        next[key] = {name: Model.displayName(row), row: row, target: Model.targetOf(row),
                     started: Date.now(), stuck: false, forced: forced, done: false};
        flow.pending = next;
        if (flow.notice && flow.notice.key === key)
            flow.notice = null;
        publish();
    }

    function sendRestart(row) {
        const id = nextId();
        if (!post(Model.restartCommand(row, id))) {
            helperDown(Model.displayName(row), "restart");
            return;
        }
        remember(id, "restart", row);
    }

    function ask(kind, row, plan) {
        flow.asked = {kind: kind, row: row, sig: plan.sig || ""};
        flow.confirmRequested({kind: kind, row: row, plan: plan});
    }

    // The host's answer to confirmRequested.
    function accept() {
        const choice = flow.asked;
        flow.asked = null;
        if (!choice)
            return;
        if (choice.kind === "restart")
            flow.sendRestart(choice.row);
        else
            flow.sendEnd(choice.row, choice.sig, choice.kind === "force");
    }
    function reject() { flow.asked = null; }

    // Expire waits when ticks stop coming.
    Timer {
        interval: 1000
        repeat: true
        running: Object.keys(flow.pending).length > 0 && !flow.testMode
        onTriggered: flow.expire()
    }

    // The sampler went away: nothing it was asked will be answered.
    Connections {
        target: flow.bridge
        ignoreUnknownSignals: true
        function onLost() { flow.requests = ({}); }
    }

}
