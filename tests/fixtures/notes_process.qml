import QtQuick
import Quickshell
import Quickshell.Io
import "Notes.js" as Notes

// For tests/test_notes_ui.py (the shell's own files are copied beside it): the real NotesModel running its helper,
// which here is a stand-in script that prints a listing (GOOD), fails (FAIL) or prints something that is not one (JUNK),
// on a private Quickshell (offscreen, no bus). The read starts when a browser opens and gives the notes; a read that
// fails or prints junk says so and keeps the notes it had; a helper that is not there says so; a read asked for while
// one is out follows it; the notes folder (a private one: NOTES_FOLDER) is watched only while a browser is open, and a note
// made in it then is one more read. Logs PASS and FAIL lines, then ALL PASSED or FAILED n.
Scope {
    id: top
    property int failures: 0
    readonly property var good: ["FAKE_GOOD", "browse"]
    readonly property var fail: ["FAKE_FAIL", "browse"]
    readonly property var junk: ["FAKE_JUNK", "browse"]

    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }

    NotesModel {
        id: feed
        command: top.good
        folder: "NOTES_FOLDER"
        windows: []
    }
    // Makes a note file in the folder, the way the Notes app does: written whole under another name, then renamed into place.
    Process {
        id: maker
        command: ["sh", "-c", "echo x > NOTES_FOLDER/.tmp-$$ && mv NOTES_FOLDER/.tmp-$$ NOTES_FOLDER/made-$$.md"]
    }

    property double since: 0                // a step that waits for nothing to happen waits from here
    function quiet() { return Date.now() - since > 500; }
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
        poll.left = 6000;
        poll.start();
    }
    Timer {
        id: poll
        interval: 25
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
                if (!ok) { top.failures++; console.log("FAIL " + name + ": timed out waiting"); }
                else if (verify) {
                    try { verify(); } catch (e) { top.failures++; console.log("FAIL " + name + ": " + e); }
                }
                top.next();
            }
        }
    }

    Component.onCompleted: {
        steps = [
            {name: "nothing runs before a browser opens", run: function () {},
             verify: function () { check("no read", [feed.runs, feed.loading, feed.loaded, feed.notes.length], [0, false, false, 0]); }},
            {name: "a browser opens: one read gives the notes", run: function () { feed.openView(); },
             until: function () { return feed.loaded; },
             verify: function () {
                 check("the notes", feed.notes.map(note => note.name), ["2026-10-22-100000-aaaaaa.md", "plain.md"]);
                 check("their fields", [feed.notes[0].key, feed.notes[0].title, feed.notes[0].preview, feed.notes[0].edited, feed.notes[0].open, feed.notes[0].workspace],
                       ["aaaaaa", "Shopping list", "milk · eggs", 1760000000, true, 3]);
                 check("one read, done, no error", [feed.runs, feed.loading, feed.error, feed.viewers], [1, false, "", 1]);
             }},
            {name: "a read that fails says so and keeps what it had", run: function () { feed.command = top.fail; feed.refresh(); },
             until: function () { return feed.error !== ""; },
             verify: function () {
                 check("the notice", feed.error, "The notes folder could not be read.");
                 check("the notes stay", [feed.notes.length, feed.loaded, feed.loading], [2, true, false]);
             }},
            {name: "a read that prints junk says so too", run: function () { feed.command = top.junk; feed.refresh(); },
             until: function () { return feed.error === "The list of notes was not readable."; },
             verify: function () { check("the notes stay", feed.notes.length, 2); }},
            {name: "a good read clears the notice", run: function () { feed.command = top.good; feed.refresh(); },
             until: function () { return feed.error === "" && feed.runs === 4; },
             verify: function () { check("back to normal", [feed.notes.length, feed.loading], [2, false]); }},
            {name: "a helper that is not there", run: function () { feed.command = ["/nonexistent/desktop-notes", "browse"]; feed.refresh(); },
             until: function () { return feed.error !== ""; },
             verify: function () { check("it says so, and stops waiting", [feed.error, feed.loading], ["The notes helper could not be started.", false]); }},
            {name: "a request during a read follows it", run: function () {
                 feed.command = top.good;
                 feed.refresh();
                 feed.refresh();
                 feed.refresh();
             },
             until: function () { return feed.runs === 7 && !feed.loading; },
             verify: function () { check("one read out and one after it, not three", [feed.runs, feed.error, feed.again], [7, "", false]); }},
            {name: "a note window changing while a browser is open reads again", run: function () {
                 feed.windows = [{address: "a1", title: "Shopping list · aaaaaa", workspace: {id: 2, name: "2"},
                                  lastIpcObject: {class: "goose-notes", initialClass: "goose-notes", tags: [], workspace: {id: 2, name: "2"}}}];
             },
             until: function () { return feed.runs === 8 && !feed.loading; },
             verify: function () { check("a read", [feed.runs, feed.counts.open], [8, 1]); }},
            {name: "another window changing reads nothing", run: function () {
                 top.since = Date.now();
                 feed.windows = feed.windows.concat([{address: "z9", title: "Terminal", workspace: {id: 2, name: "2"},
                                                      lastIpcObject: {class: "foot", initialClass: "foot", tags: [], workspace: {id: 2, name: "2"}}}]);
             },
             until: function () { return top.quiet(); },
             verify: function () { check("no read", feed.runs, 8); }},
            {name: "a note made in the folder while a browser is open reads again", run: function () { maker.running = true; },
             until: function () { return feed.runs === 9 && !feed.loading; },
             verify: function () { check("a read", [feed.runs, feed.error], [9, ""]); }},
            {name: "the last browser closes: nothing more is read, and the folder is not watched", run: function () {
                 top.since = Date.now();
                 feed.closeView();
                 feed.windows = [];
             },
             until: function () { return top.quiet(); },
             verify: function () { check("no viewers, still nine reads", [feed.viewers, feed.runs, feed.loading, feed.watch.watchChanges], [0, 9, false, false]); }},
            {name: "a note made in the folder with no browser open reads nothing", run: function () {
                 top.since = Date.now();
                 maker.running = true;
             },
             until: function () { return top.quiet(); },
             verify: function () { check("no read", [feed.runs, feed.loading], [9, false]); }}
        ];
        next();
    }
    Timer { interval: 60000; running: true; onTriggered: { console.log("FAIL the scenario did not finish"); Qt.exit(2); } }
}
