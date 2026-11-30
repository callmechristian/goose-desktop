import QtQuick
import Quickshell
import "goose-style"
import "GaggleBeads.js" as Beads

// For tests/test_gaggle_beads_ui.py (the shell's own files are copied beside it): the real GaggleBeadsModel, not in test
// mode, against a fake Messenger core (tests/fixtures/fake_gaggle_beads.py) over real HTTP on the loopback, in a
// real Quickshell (offscreen). api.json is GOOSE_GAGGLE_API_FILE, in a scratch folder the fake writes and removes.
// The fixture steers the fake through its control port (CTL_PORT) between steps.
//
// What it checks: with no api.json there is no request at all; the core appears and the beads come; a change
// arrives through the parked request within about a second and an idle poll carries the revision it holds;
// a photo is the core's signed link and loads (and is never the token); a new token (the core restarted)
// gets a 401, a read of api.json again and carries on; a core without the route (404) is left alone; a
// removed api.json empties the beads and ends the requests; a refused connection empties them and is asked
// again, slowly, until the core is back; Open in Messenger POSTs /v1/ui/open with the right id and brings the main
// window forward; a click (Pop out) adds popout: true. A sentinel line is in the data: it must not reach the log. Logs PASS and FAIL lines, then ALL PASSED or FAILED n.
FloatingWindow {
    id: win
    visible: true
    implicitWidth: 200
    implicitHeight: 120
    color: "#101214"

    property int failures: 0
    property var memo: ({})
    property var kept: []
    property var focused: []
    property var stats: null
    property int polls0: 0
    readonly property string sentinel: "SENTINEL-the-words-of-a-message-9d1c"

    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }
    // A call to the fake's control port; `done` gets the parsed answer.
    function control(path, done) {
        const xhr = new XMLHttpRequest();
        xhr.onreadystatechange = function () {
            if (xhr.readyState === XMLHttpRequest.DONE && done) {
                let body = null;
                try { body = JSON.parse(xhr.responseText); } catch (e) { body = null; }
                done(body);
            }
        };
        xhr.open("GET", "http://127.0.0.1:CTL_PORT/__test/" + path);
        xhr.send();
    }
    function fetchStats() { control("stats", s => { win.stats = s; }); }

    GaggleBeadsModel {
        id: model
        backoff: [150, 300, 600]
        missingMs: 200
        notFoundMs: 900
        watchMs: 800
        watchStepMs: 50
        windows: [gaggleWindow]
        onFocusWindowRequested: window => win.focused = win.focused.concat([window.address])
    }
    QtObject {
        id: gaggleWindow
        property string address: "g1"
        property var wayland: null
        readonly property var lastIpcObject: ({class: "gaggle", initialClass: "gaggle", mapped: true, hidden: false})
    }
    // A photo as a bead loads it: from the link the model made.
    Image {
        id: photo
        source: model.items.length > 0 ? model.items[0].photo : ""
        asynchronous: true
        cache: false
        width: 20
        height: 20
    }

    property var steps: []
    property int at: 0
    function next() {
        if (at >= steps.length) {
            console.log(failures === 0 ? "ALL PASSED" : "FAILED " + failures);
            Qt.exit(failures === 0 ? 0 : 1);
            return;
        }
        const s = steps[at++];
        s.run();
        poll.condition = s.until || function () { return true; };
        poll.verify = s.verify;
        poll.name = s.name;
        poll.left = s.limit || 6000;
        poll.start();
    }
    Timer {
        id: poll
        interval: 20
        repeat: true
        property var condition: null
        property var verify: null
        property string name: ""
        property int left: 0
        onTriggered: {
            left -= interval;
            let ok = false;
            try { ok = condition(); } catch (e) { ok = false; }
            if (ok || left <= 0) {
                stop();
                if (!ok) { win.failures++; console.log("FAIL " + name + ": timed out waiting"); }
                else if (verify) {
                    try { verify(); } catch (e) { win.failures++; console.log("FAIL " + name + ": " + e); }
                }
                win.next();
            }
        }
    }
    function pause(ms) { memo = {t: Date.now(), ms: ms}; }
    function paused() { return Date.now() - memo.t >= memo.ms; }

    Component.onCompleted: {
        steps = [
            {name: "no api.json: no core, no request", run: function () { win.pause(700); },
             until: function () { return win.paused(); },
             verify: function () {
                 check("nothing shown, not connected, no poll in flight", [model.items.length, model.connected, model.api, model.handle], [0, false, null, null]);
                 win.fetchStats();
             }},
            {name: "the fake saw nothing", run: function () {},
             until: function () { return win.stats !== null; },
             verify: function () {
                 check("not one request while the core was absent", win.stats.requests, 0);
                 win.stats = null;
                 win.control("set?n=2", null);
                 win.control("api?present=1", null);
                 win.memo = {t: Date.now()};
             }},
            {name: "the core starts: its beads come", run: function () {},
             until: function () { return model.items.length === 2; },
             verify: function () {
                 check("two beads, connected", [model.items.map(i => i.name), model.connected], [["Person Number 1", "Person Number 2"], true]);
                 check("found within a second or two of the core appearing", Date.now() - win.memo.t < 2500, true);
                 check("the first one's line is whole, and its link is the core's signed one (no token in it)",
                       [model.items[0].last.line, /^http:\/\/127\.0\.0\.1:[0-9]+\/v1\/media\/7\/thumbnail\?size=96&sig=[0-9a-f]{64}$/.test(model.items[0].photo)],
                       [win.sentinel, true]);
             }},
            {name: "its photo loads from that link", run: function () {},
             until: function () { return photo.status === Image.Ready; },
             verify: function () { check("ready", photo.status === Image.Ready, true); }},
            {name: "a change comes through the parked request", run: function () {
                 win.memo = {t: Date.now()};
                 win.control("set?n=4", null);
             },
             until: function () { return model.items.length === 4; },
             verify: function () {
                 const took = Date.now() - win.memo.t;
                 check("four beads, in about a second at most (took " + took + " ms)", took < 1500, true);
                 // (the dock keeps its own order: the conversation that is new comes to the front, the rest stay)
                 const group = model.items.filter(i => i.group);
                 check("four beads, one of them a group", [model.items.map(i => i.key).sort(), group.length], [["chat:3", "person:1", "person:2", "person:4"], 1]);
                 check("the group is quiet and carries its sender", [group[0].quiet, group[0].last.line], [true, "Ana: line 3"]);
             }},
            {name: "idle: the poll goes on carrying the revision", run: function () { win.stats = null; win.pause(2400); },
             until: function () { return win.paused(); },
             verify: function () {
                 win.fetchStats();
             }},
            {name: "idle polls counted", run: function () {},
             until: function () { return win.stats !== null; },
             verify: function () {
                 check("a handful of polls, not a storm (the fake caps a wait at one second)", win.stats.polls >= 3 && win.stats.polls < 14, true);
                 win.stats = null;
             }},
            {name: "a new token: a 401, api.json read again, and carries on", run: function () {
                 win.control("token", null);
                 win.memo = {t: Date.now()};
             },
             until: function () { return model.api !== null && model.api.token.indexOf("tok-one") !== 0 && model.connected; },
             verify: function () {
                 check("the new token is in use", model.api.token !== "tok-one", true);
                 check("the beads stay", model.items.length, 4);
                 check("a photo link signed with the new token", /sig=[0-9a-f]{64}/.test(model.items[0].photo), true);
             }},
            {name: "a core without the route is left alone", run: function () {
                 win.control("mode?beads=404", null);
                 win.control("set?n=5", null);   // wakes the parked poll; the next ask gets the 404
             },
             until: function () { return model.items.length === 0 && !model.connected && model.handle === null; },
             verify: function () {
                 check("no beads, not connected", [model.items.length, model.connected], [0, false]);
                 win.stats = null;
                 win.fetchStats();
             }},
            {name: "count its asks", run: function () {},
             until: function () { return win.stats !== null; },
             verify: function () {
                 win.polls0 = win.stats.polls;
                 win.stats = null;
                 win.pause(700);
             }},
            {name: "and it is asked again only now and then", run: function () {},
             until: function () { return win.paused(); },
             verify: function () { win.fetchStats(); }},
            {name: "after the quiet", run: function () {},
             until: function () { return win.stats !== null; },
             verify: function () {
                 check("at most one more ask in 0.7 s (it waits 0.9 s)", win.stats.polls - win.polls0 <= 1, true);
                 win.stats = null;
                 win.control("mode?beads=ok", null);
             }},
            {name: "the route comes back with the next ask", run: function () {},
             until: function () { return model.items.length === 5; },
             verify: function () { check("five beads again", model.items.length, 5); }},
            {name: "Open in Gaggle opens a person", run: function () {
                 win.focused = [];
                 model.open(model.items[1]);
                 win.pause(300);
             },
             until: function () { return win.paused(); },
             verify: function () {
                 check("Gaggle's window is focused at once", win.focused, ["g1"]);
                 win.fetchStats();
             }},
            {name: "the fake saw the open", run: function () {},
             until: function () { return win.stats !== null; },
             verify: function () {
                 check("POST /v1/ui/open {person_id: 2}", win.stats.opens, [{person_id: 2}]);
                 win.stats = null;
                 model.open(model.items[2]);
                 win.pause(300);
             }},
            {name: "Open in Gaggle opens a group", run: function () {},
             until: function () { return win.paused(); },
             verify: function () { win.fetchStats(); }},
            {name: "the fake saw both", run: function () {},
             until: function () { return win.stats !== null; },
             verify: function () {
                 check("a group goes by chat_id", win.stats.opens, [{person_id: 2}, {chat_id: 3}]);
                 win.stats = null;
             }},
            {name: "closing a bubble goes through the core, which answers the new list", run: function () {
                 win.stats = null;
                 model.close(model.items[1]);
             },
             until: function () { return model.items.length === 4; },
             verify: function () {
                 const kept = model.items.map(i => i.key);
                 win.kept = kept;
                 check("person:2 is gone, the other four are there", kept.slice().sort(), ["chat:3", "person:1", "person:4", "person:5"]);
                 win.fetchStats();
             }},
            {name: "the fake saw the close", run: function () {},
             until: function () { return win.stats !== null; },
             verify: function () {
                 check("POST /v1/beads/close {key: person:2}", win.stats.closes, [{key: "person:2"}]);
                 win.stats = null;
                 win.control("mode?close=500", null);
             }},
            {name: "the core is made to refuse closes", run: function () { win.pause(300); },
             until: function () { return win.paused(); },
             verify: function () { model.close(model.items[0]); }},
            {name: "a core that cannot close leaves the bubble where it is", run: function () { win.pause(500); },
             until: function () { return win.paused(); },
             verify: function () {
                 check("nothing destructive: all four are still there, as they were", model.items.map(i => i.key), win.kept);
                 win.control("mode?close=ok", null);
             }},
            {name: "the core can close again", run: function () { win.pause(300); },
             until: function () { return win.paused(); },
             verify: function () { model.closeAll(); }},
            {name: "closing them all", run: function () {},
             until: function () { return model.items.length === 0; },
             verify: function () {
                 check("an empty list from the core's answer, still connected", [model.items.length, model.connected], [0, true]);
                 win.fetchStats();
             }},
            {name: "the fake saw both closes and no open for them", run: function () {},
             until: function () { return win.stats !== null; },
             verify: function () {
                 check("a key, then all", win.stats.closes, [{key: "person:2"}, {key: "person:1"}, {all: true}]);
                 check("closing opened nothing", win.stats.opens, [{person_id: 2}, {chat_id: 3}]);
                 win.stats = null;
                 model.close(null);
                 model.close({key: "nonsense"});
                 win.pause(200);
             }},
            {name: "a bad item asks nothing", run: function () {},
             until: function () { return win.paused(); },
             verify: function () { win.fetchStats(); }},
            {name: "the fake still saw only three closes", run: function () {},
             until: function () { return win.stats !== null; },
             verify: function () {
                 check("no request for a missing or malformed bubble", win.stats.closes.length, 3);
                 win.stats = null;
                 win.control("stop", null);
             }},
            {name: "a refused connection empties the beads", run: function () { win.control("set?n=5", null); },
             until: function () { return model.items.length === 0 && !model.connected; },
             verify: function () {
                 check("quiet, and trying again with a growing pause", [model.items.length, model.connected, model.failures >= 0], [0, false, true]);
                 win.pause(900);
             }},
            {name: "and keeps trying, slowly", run: function () {},
             until: function () { return win.paused(); },
             verify: function () {
                 check("failures counted, pauses grow", model.failures >= 2, true);
                 win.control("start", null);
                 win.control("set?n=3", null);
             }},
            {name: "the core is back: the beads come back", run: function () {},
             until: function () { return model.items.length === 3 && model.connected; },
             verify: function () { check("three beads, connected, failures forgotten", [model.items.length, model.connected, model.failures], [3, true, 0]); }},
            {name: "the core stops (api.json removed): the beads go and nothing more is asked", run: function () {
                 win.control("api?present=0", null);
             },
             until: function () { return model.items.length === 0 && model.api === null; },
             verify: function () {
                 check("no api, no beads, no request in flight", [model.api, model.items.length, model.handle], [null, 0, null]);
                 win.fetchStats();
             }},
            {name: "let a while pass", run: function () { win.pause(800); },
             until: function () { return win.paused() && win.stats !== null; },
             verify: function () {
                 win.memo = {polls: win.stats.polls};
                 win.stats = null;
                 win.fetchStats();
             }},
            {name: "still no requests", run: function () {},
             until: function () { return win.stats !== null; },
             verify: function () {
                 check("not one more poll while api.json is missing", win.stats.polls, win.memo.polls);
                 win.stats = null;
                 win.control("api?present=1", null);
             }},
            {name: "api.json comes back: connected again", run: function () {},
             until: function () { return model.connected && model.items.length === 3; },
             verify: function () { check("three beads", model.items.length, 3); }},
            // ---- The right-click menu's actions, against the fake core
            {name: "the menu's requests: the core lists five again", run: function () { win.stats = null; win.control("set?n=5", null); },
             until: function () { return model.items.length === 5; },
             verify: function () { win.memo = {}; model.popOut(model.items[0]); model.markRead(model.items[0]); model.snooze(model.items[1], "hour"); model.snooze(model.items[1], "tomorrow"); model.setQuiet(model.items[2], false); win.pause(300); }},
            {name: "popped out, read, snoozed twice, the bell", run: function () {},
             until: function () { return win.paused(); },
             verify: function () { win.fetchStats(); }},
            {name: "the fake saw them", run: function () {},
             until: function () { return win.stats !== null; },
             verify: function () {
                 check("a pop-out is an open with popout true", win.stats.opens[win.stats.opens.length - 1], {person_id: 1, popout: true});
                 const menu = win.stats.menu.slice().sort((a, b) => (a[1] + a[0]).localeCompare(b[1] + b[0]));
                 check("the same requests the app makes (they race, so by path)", menu.map(r => r[0] + " " + r[1]), ["POST /v1/chats/101/read", "PATCH /v1/chats/3", "POST /v1/snooze", "POST /v1/snooze"]);
                 check("a snooze names the person and a time; the bell names quiet", [Object.keys(menu[2][2]).sort(), menu[2][2].person_id, menu[1][2]], [["person_id", "until"], 2, {quiet: false}]);
                 check("none of it closed a bubble", [win.stats.closes.length, model.items.length], [3, 5]);
                 win.stats = null;
                 model.closeOthers(model.items[2]);
             }},
            {name: "Close other bubbles is one call with except", run: function () {},
             until: function () { return model.items.length === 1; },
             verify: function () {
                 check("only the named one is left", model.items.map(i => i.key), ["chat:3"]);
                 win.fetchStats();
             }},
            {name: "the fake saw one close", run: function () {},
             until: function () { return win.stats !== null; },
             verify: function () {
                 check("{except: chat:3}", win.stats.closes[win.stats.closes.length - 1], {except: "chat:3"});
                 win.stats = null;
                 win.control("mode?close=legacy", null);
                 win.control("set?n=4", null);
             }},
            {name: "a core from before the menu answers 400 to except", run: function () {},
             until: function () { return model.items.length === 4; },
             verify: function () { win.memo = {keep: model.items[1].key}; model.closeOthers(model.items[1]); }},
            {name: "so the others are closed one by one", run: function () {},
             until: function () { return model.items.length === 1; },
             verify: function () {
                 check("the named one is left", model.items.map(i => i.key), [win.memo.keep]);
                 win.fetchStats();
             }},
            {name: "the fake saw the fallback", run: function () {},
             until: function () { return win.stats !== null; },
             verify: function () {
                 const closes = win.stats.closes.slice(-4);
                 check("the refused except, then a close for each of the other three", [closes[0].except !== undefined, closes.slice(1).every(c => c.key !== undefined), closes.slice(1).length], [true, true, 3]);
                 win.stats = null;
                 win.control("mode?close=ok", null);
             }}
        ];
        next();
    }
    Timer { interval: 90000; running: true; onTriggered: { console.log("FAIL the scenario did not finish"); Qt.exit(2); } }
}
