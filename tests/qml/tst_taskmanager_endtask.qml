import QtQuick
import QtTest
import "../../home/.local/lib/goose-taskmanager" as TM
import "../../home/.local/lib/goose-taskmanager/Model.js" as Model

// EndTaskLogic: what ending, force quitting, pausing and restarting a row asks for, sends and
// remembers. The logic imports no kit file (the dialog is EndTaskFlow's), so it runs here as it is:
// every request is caught on commandSent, every question on confirmRequested, every message on toast.
// Time is the tests': checkTick takes the arrival time, and endedRecently reads the clock checkTick keeps.
TestCase {
    id: tc
    name: "EndTaskLogic"

    property var sent: []
    property var toasts: []
    property var asks: []
    property var changes: 0
    Component { id: flowComponent; TM.EndTaskLogic { testMode: true } }

    function row(over) {
        var r = Model.blankRow();
        r.rkey = "p:11:1011"; r.kind = "proc"; r.pid = 11; r.startT = 1011; r.title = "Notes"; r.canEnd = true;
        for (var k in (over || {})) r[k] = over[k];
        return r;
    }
    function groupRow(over) {
        return row(Object.assign({rkey: "g:app:foot", kind: "group", gkey: "app:foot", pid: 0, startT: 0, title: "Foot",
                                  roots: "31:1031", count: 1}, over || {}));
    }
    function make() {
        sent = []; toasts = []; asks = []; changes = 0;
        var f = createTemporaryObject(flowComponent, tc);
        f.commandSent.connect(function (c) { tc.sent.push(c); });
        f.toast.connect(function (text, tone) { tc.toasts.push([text, tone]); });
        f.confirmRequested.connect(function (r) { tc.asks.push(r); });
        f.endingChanged.connect(function () { tc.changes++; });
        return f;
    }
    function last(list) { return list[list.length - 1]; }

    function test_an_ordinary_task_ends_without_a_dialog() {
        var f = make(), r = row();
        f.endTask(r);
        compare(asks.length, 0);
        compare(sent.length, 1);
        compare(sent[0].op, "signal");
        compare(sent[0].sig, "TERM");
        compare(sent[0].targets[0].pid, 11);
        verify(f.inFlight(r));
        verify(f.endingKeys["p:11:1011"], "the row is marked Ending");
        verify(changes > 0, "the rows are asked to rebuild");
    }
    function test_a_second_end_on_a_row_being_ended_sends_nothing() {
        var f = make(), r = row();
        f.endTask(r); f.endTask(r); f.forceQuit(r); f.togglePause(r);
        compare(sent.length, 1);
        compare(asks.length, 0);
    }
    function test_an_agent_asks_first_and_ends_only_when_accepted() {
        var f = make(), r = row({agentLabel: "Claude Code"});
        f.endTask(r);
        compare(sent.length, 0);
        compare(asks.length, 1);
        compare(asks[0].kind, "end");
        compare(asks[0].plan.dialog.title, "Stop Claude Code?");
        f.accept();
        compare(sent.length, 1);
        compare(sent[0].sig, "TERM");
        verify(f.inFlight(r));
    }
    function test_declining_sends_nothing() {
        var f = make(), r = row({agentLabel: "Claude Code"});
        f.endTask(r); f.reject();
        compare(sent.length, 0);
        verify(f.asked === null);
        verify(!f.inFlight(r));
        f.accept();
        compare(sent.length, 0, "an answer with nothing asked does nothing");
    }
    function test_force_quit_always_asks_and_sends_kill() {
        var f = make(), r = row();
        f.forceQuit(r);
        compare(sent.length, 0);
        compare(asks[0].kind, "force");
        compare(asks[0].plan.dialog.acceptText, "Force quit");
        f.accept();
        compare(sent[0].sig, "KILL");
    }
    function test_a_protected_row_says_why_and_sends_nothing() {
        var f = make(), r = row({canEnd: false, reason: "Required by your session", title: "Foot"});
        f.endTask(r); f.forceQuit(r); f.togglePause(r);
        compare(sent.length, 0);
        compare(asks.length, 0);
        compare(toasts.length, 3);
        compare(toasts[0][0], "Can't end Foot: required by your session");
        compare(toasts[0][1], "neutral");
    }
    function test_a_closed_placeholder_says_nothing_and_sends_nothing() {
        var f = make(), r = row({canEnd: false, reason: "Closed", gone: true});
        f.endTask(r); f.forceQuit(r); f.togglePause(r);
        compare(sent.length, 0);
        compare(toasts.length, 0, "it is already closed");
    }
    function test_a_tick_without_the_row_ends_the_wait_and_remembers_it() {
        var f = make(), r = row();
        var t0 = 1000000;
        f.endTask(r);
        f.checkTick({procs: [], groups: []}, t0);
        verify(!f.inFlight(r));
        compare(last(toasts)[0], "Ended Notes");
        compare(last(toasts)[1], "success");
        verify(f.settled(r), "recently ended rows take no second request");
        f.endTask(r);
        compare(sent.length, 1, "no second TERM for the row that is held in place");
    }
    function test_endedRecently_reads_the_clock_of_the_ticks() {
        var f = make(), r = row();
        var t0 = 5000;                                  // a clock nowhere near Date.now()
        f.endTask(r);
        f.checkTick({procs: [], groups: []}, t0);
        verify(f.endedRecently("p:11:1011", "", t0 + 1000));
        verify(f.endedRecently("p:11:1011", ""), "by default the clock of the last tick");
        verify(!f.endedRecently("p:11:1011", "", t0 + f.recentMs + 1), "after recentMs it is forgotten");
        f.checkTick({procs: [], groups: []}, t0 + f.recentMs + 1);
        verify(!f.endedRecently("p:11:1011", ""), "a later tick moves the clock on");
        verify(!f.settled(r));
        verify(!f.endedRecently("p:99:1", ""), "never ended");
    }
    function test_a_group_that_came_back_with_new_roots_is_a_new_row() {
        var f = make(), g = groupRow();
        f.endTask(g);
        compare(sent[0].op, "group_signal");
        compare(sent[0].key, "app:foot");
        f.checkTick({groups: [], procs: null}, 2000);
        verify(f.endedRecently("g:app:foot", "31:1031"));
        verify(!f.endedRecently("g:app:foot", "77:1077"), "relaunched: other roots");
    }
    function test_a_row_that_outlives_the_grace_period_becomes_a_notice() {
        var f = make(), r = row();
        f.endTask(r);
        var tick = {procs: [{pid: 11, start: 1011}], groups: []};
        var t0 = Date.now();
        f.checkTick(tick, t0 + 1000);
        verify(f.notice === null);
        f.checkTick(tick, t0 + f.graceMs + 1000);
        verify(f.notice !== null);
        compare(f.notice.name, "Notes");
        verify(!f.inFlight(r), "a stuck row may be asked again");
        f.forceQuitNoticed();
        compare(asks.length, 1, "the notice's Force quit asks the same question");
        compare(asks[0].kind, "force");
        f.dismissNotice();
        verify(f.notice === null);
    }
    function test_a_failed_request_is_reported_and_dropped() {
        var f = make(), r = row();
        f.endTask(r);
        f.handleResult({t: "result", id: "r1", ok: false, error: "denied"});
        verify(!f.inFlight(r));
        compare(last(toasts)[1], "danger");
        compare(last(toasts)[0], "Couldn't end Notes: Another user owns it");
    }
    function test_gone_on_an_end_is_what_was_wanted() {
        var f = make(), r = row();
        f.endTask(r);
        f.handleResult({t: "result", id: "r1", ok: false, error: "gone"});
        compare(last(toasts)[0], "Ended Notes");
        verify(f.endingKeys["p:11:1011"], "the row says Ending until a tick drops it");
    }
    function test_pause_toggles_stop_and_cont() {
        var f = make(), r = row();
        f.togglePause(r);
        compare(sent[0].sig, "STOP");
        f.handleResult({t: "result", id: "r1", ok: true});
        r.pstate = "T";
        f.togglePause(r);
        compare(sent[1].sig, "CONT");
    }
    function test_restarting_the_goose_agent_asks_other_services_do_not() {
        var f = make();
        f.restartService(groupRow({canRestart: true, unit: "goose-agent.service", title: "GoOSe agent"}));
        compare(asks.length, 1);
        compare(asks[0].kind, "restart");
        compare(sent.length, 0);
        f.accept();
        compare(sent[0].op, "restart_unit");
        compare(sent[0].unit, "goose-agent.service");
        f.restartService(groupRow({canRestart: true, unit: "mako.service", title: "Notifications"}));
        compare(sent.length, 2, "sent at once");
        compare(asks.length, 1);
        f.restartService(groupRow({canRestart: false, unit: "x.service"}));
        compare(sent.length, 2, "not a service that can restart");
    }
    function test_a_request_without_a_sampler_says_so() {
        var f = createTemporaryObject(flowComponent, tc, {testMode: false});
        var told = [];
        f.toast.connect(function (text, tone) { told.push(text); });
        f.endTask(row());
        compare(told.length, 1);
        compare(told[0], "Couldn't end Notes: the activity helper isn't running");
        verify(!f.inFlight(row()));
    }
    function test_waits_that_ran_out_of_ticks_become_a_notice() {
        var f = make(), r = row();
        f.endTask(r);
        f.expire(Date.now() + 100);
        verify(f.notice === null, "not yet");
        f.expire(Date.now() + f.graceMs + 2000);
        verify(f.notice !== null);
    }
}
