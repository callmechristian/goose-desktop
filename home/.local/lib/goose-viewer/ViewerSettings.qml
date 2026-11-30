import QtQuick
import Quickshell
import Quickshell.Io
import "Logic.js" as Logic

// What the viewer remembers between runs, in $XDG_STATE_HOME/goose-viewer/settings.json (default
// ~/.local/state/goose-viewer): the window size, the background, the grid's sort and tile size, whether the controls are shown. Read
// once at start; a write waits for a pause in the changes and goes through a temporary file, so a
// crash never leaves half a file. The folder and the file are private (700 and 600).
Scope {
    id: store

    readonly property string stateHome: Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")
    readonly property string folder: stateHome + "/goose-viewer"
    readonly property string file: folder + "/settings.json"

    // The values in force (Logic.cleanSettings' shape); width and height 0 mean "not chosen yet".
    property int width: 0
    property int height: 0
    property string background: "dark"
    property string sort: "date"
    property int tile: 160
    property bool controls: true    // the controls are shown (false: hidden by the owner)
    property bool loaded: false
    property int writes: 0      // files written (status, for checks)

    signal restored()

    function apply(raw) {
        const clean = Logic.cleanSettings(raw);
        width = clean.width;
        height = clean.height;
        background = clean.background;
        sort = clean.sort;
        tile = clean.tile;
        controls = clean.controls;
    }
    function snapshot() {
        return Logic.cleanSettings({width: width, height: height, background: background, sort: sort, tile: tile, controls: controls});
    }
    // Remember these values (any of the six); the file is written shortly after the last call.
    function remember(values) {
        const clean = Logic.cleanSettings(Object.assign(snapshot(), values));
        width = clean.width;
        height = clean.height;
        background = clean.background;
        sort = clean.sort;
        tile = clean.tile;
        controls = clean.controls;
        saveLater.restart();
    }

    FileView {
        id: reader
        path: store.file
        printErrors: false      // no file yet is the normal first run
        onLoaded: {
            let raw = null;
            try {
                raw = JSON.parse(text());
            } catch (error) {
                raw = null;
            }
            store.apply(raw);
            store.loaded = true;
            store.restored();
        }
        onLoadFailed: {
            store.apply(null);
            store.loaded = true;
            store.restored();
        }
    }
    Timer {
        id: saveLater
        interval: 600
        onTriggered: writer.write()
    }
    Process {
        id: writer
        function write() {
            if (running) {
                saveLater.restart();
                return;
            }
            command = ["/bin/sh", "-c", "umask 077 && mkdir -p -m 700 \"$1\" && printf '%s\\n' \"$2\" > \"$1/settings.json.$$\" "
                       + "&& mv -f \"$1/settings.json.$$\" \"$1/settings.json\"", "sh", store.folder, JSON.stringify(store.snapshot())];
            running = true;
        }
        onExited: code => {
            if (code === 0)
                ++store.writes;
        }
    }
}
