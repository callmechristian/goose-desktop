pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import "Notes.js" as Notes

// The notes behind the dock's Notes button and its browser. Exactly one shared instance under ShellRoot,
// which gives it the shell's windows (shell.qml: Hyprland.toplevels.values); every monitor's dock reads it.
//
// The listing comes from `desktop-notes browse`: one process, one JSON document, read straight from the notes
// folder, so it works with the Notes app not running. It runs when a browser opens (openView) and, while one
// is open, again when the notes folder changes (a note made, saved, renamed or trashed, by the Notes app, its
// agent API or anything else: the folder is watched, not polled) or the note windows change (one opens, closes
// or is renamed). Nothing polls and nothing runs or is watched while no browser is open. Which note has which
// window is not in the listing: the browser matches the windows to the notes itself (Notes.entries), by the
// suffix of the window's title.
//
// The button's marks need only the windows: `counts` is how many note windows are open and minimized. `noteList`
// is the note windows, picked out of the shell's windows only when one of them opens, closes, moves or is renamed
// (windowKey), so the browser, which lists them, is not rebuilt by a title that changes in any other window.
QtObject {
    id: model
    property bool testMode: false           // no process: a fixture feeds receive() and counts `runs`
    property var command: Notes.browseCommand()
    property var windows: []                // the shell's windows, every kind (note windows are picked out of them)
    // Where the notes are: the Notes app's folder (it and `desktop-notes browse` read GOOSE_NOTES_DIR too).
    property string folder: Quickshell.env("GOOSE_NOTES_DIR") || (Quickshell.env("HOME") || "/home/xhr1s") + "/Notes/GoOSe"

    property var noteList: []               // the note windows among `windows`, as of the last change of windowKey
    readonly property var counts: Notes.counts(noteList)
    property var notes: []                  // the latest listing, most recently edited first
    property bool loaded: false             // a listing has arrived at least once
    property string error: ""               // why the last run gave no listing; "" when it did
    property int viewers: 0                 // browsers open now (one per monitor at most)
    property int runs: 0                    // listings asked for since the start
    // A run is out: asked for, and its listing (or its failure) not in yet. Set at once, where the process's
    // own `running` only changes once it has started.
    property bool busy: false
    readonly property bool loading: busy
    property bool again: false              // a run was asked for while one was out
    property string seen: ""                // what the run out now printed
    property bool exited: false
    property bool streamed: false
    property int exitCode: 0

    readonly property string windowKey: Notes.windowKey(windows)

    function openView(): void {
        viewers++;
        refresh();
    }
    function closeView(): void {
        viewers = Math.max(0, viewers - 1);
        if (viewers === 0)
            settle.stop();
    }
    // Reads the notes again; a request made while a run is out starts one more when it ends.
    function refresh(): void {
        if (loading) {
            again = true;
            return;
        }
        runs++;
        busy = true;
        lost.stop();
        seen = "";
        exited = false;
        streamed = false;
        if (!testMode)
            process.running = true;
    }
    // A run is over: the one asked for while it was out starts now.
    function ended(): void {
        busy = false;
        if (again) {
            again = false;
            Qt.callLater(refresh);
        }
    }
    // A run that gave no listing: it says why and the notes already read stay.
    function fail(text): void {
        error = text;
        ended();
    }
    // A run's whole output.
    function receive(text): void {
        const list = Notes.parse(text);
        if (list === null) {
            fail("The list of notes was not readable.");
            return;
        }
        notes = list;
        loaded = true;
        error = "";
        ended();
    }
    // Both the output and the exit are in, in whichever order they came.
    function finish(): void {
        if (!streamed || !exited)
            return;
        if (exitCode !== 0 && seen.trim() === "")
            fail("The notes folder could not be read.");
        else
            receive(seen);
    }

    onWindowKeyChanged: {
        noteList = Notes.noteWindows(windows);
        if (viewers > 0)
            settle.restart();
    }
    Component.onCompleted: noteList = Notes.noteWindows(windows)
    // The notes folder, watched while a browser is open. The Notes app saves through a rename, so a save is an
    // event of the folder; the file is never read (a folder cannot be), the event is all that is wanted.
    property FileView watch: FileView {
        path: model.viewers > 0 && !model.testMode ? model.folder : ""
        watchChanges: path !== ""
        printErrors: false
        onFileChanged: model.settle.restart()
    }
    // A burst of events (a note opening maps, renames, moves; an autosave) is one read.
    property Timer settle: Timer {
        interval: 150
        onTriggered: model.refresh()
    }

    property Process process: Process {
        command: model.command
        stdout: StdioCollector {
            onStreamFinished: {
                model.seen = text;
                model.streamed = true;
                model.finish();
            }
        }
        stderr: StdioCollector {}
        onExited: (code, status) => {
            model.exitCode = code;
            model.exited = true;
            model.finish();
        }
        // A program that cannot start (it is not there) stops without an exit or any output.
        onRunningChanged: if (!running) lost.restart()
    }
    property Timer lost: Timer {
        interval: 200
        onTriggered: if (!model.process.running && !(model.streamed && model.exited)) model.fail("The notes helper could not be started.")
    }
    // A listing that never ends is not waited for.
    property Timer guard: Timer {
        interval: 10000
        running: model.process.running
        onTriggered: model.process.running = false
    }
}
