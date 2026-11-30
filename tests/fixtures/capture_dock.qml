import QtQuick
import QtQuick.Layouts
import Quickshell
import "goose-style"

// For tests/test_capture_ui.py (the shell's own files are copied beside it): the dock's capture parts on the real
// DesktopUtilitiesModel and DesktopUtilities, in a FloatingWindow of a real Quickshell (offscreen): the instant
// replay pill, the recording pill's camera segment, and the Desktop tools' Instant replay tile in its real
// PopupWindow. RUNTIME is a private folder, WEBCAM the desktop-webcam stand-in's path and SCENARIO "dock" (the
// stand-in exists, a running replay was written before the shell started) or "bare" (neither). Logs PASS and FAIL
// lines, then ALL PASSED or FAILED n.
FloatingWindow {
    id: win
    visible: true
    implicitWidth: 900
    implicitHeight: 700
    color: "#101214"

    readonly property string scenario: "SCENARIO"
    readonly property string capture: "/home/xhr1s/.local/bin/desktop-capture"
    property int failures: 0
    property var launched: []

    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }
    function find(item, name) {
        if (!item) return null;
        if (item.objectName === name) return item;
        const kids = item.data || item.children || [];
        for (let i = 0; i < kids.length; ++i) {
            const hit = find(kids[i], name);
            if (hit) return hit;
        }
        return null;
    }
    function part(name) { return find(controls, name); }
    // The Text under `item` that shows `text`, or null.
    function textOf(item, text) {
        if (!item) return null;
        if (item instanceof Text && item.text === text) return item;
        const kids = item.children || [];
        for (let i = 0; i < kids.length; ++i) {
            const hit = textOf(kids[i], text);
            if (hit) return hit;
        }
        return null;
    }
    // The tools grid keeps its pairs whatever tiles other parts of the desktop add: every row of its visible
    // cells is either one cell spanning it or two cells side by side (by geometry: Layout's attached
    // properties say what was asked, not what was laid out).
    function rowsArePairs(grid) {
        const rows = {};
        for (let i = 0; i < grid.visibleChildren.length; ++i) {
            const cell = grid.visibleChildren[i];
            const key = Math.round(cell.y);
            (rows[key] = rows[key] || []).push(cell);
        }
        const bad = [];
        for (const key in rows) {
            const cells = rows[key].sort((a, b) => a.x - b.x);
            const right = cells[cells.length - 1].x + cells[cells.length - 1].width;
            if (cells.length > 2 || Math.abs(cells[0].x) > 1 || Math.abs(right - grid.width) > 1)
                bad.push("row at " + key + ": " + cells.map(cell => cell.objectName || "cell").join(", "));
        }
        return bad;
    }
    function last() { return launched.length ? launched[launched.length - 1] : []; }
    function now() { return Date.now() / 1000; }
    function replay(over) {
        utilities.receiveReplay(JSON.stringify(Object.assign({version: 1, active: true, phase: "buffering", seconds: 30,
            target: "HDMI-A-1", saving: false, buffer_since: now() - 10, paused_reason: null, error: null}, over || {})));
    }

    DesktopUtilitiesModel {
        id: utilities
        runtimeRoot: "RUNTIME"
        webcamHelper: "WEBCAM"
        onLaunch: command => win.launched = win.launched.concat([command])
    }
    Item {
        anchors.fill: parent
        Row {
            x: 40
            y: 600
            DesktopUtilities {
                id: controls
                utilities: utilities
                wallpaperConfigPath: ""
            }
        }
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
        try { s.run(); } catch (e) { failures++; console.log("FAIL " + s.name + ": " + e); }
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
                if (!ok) { win.failures++; console.log("FAIL " + name + ": timed out waiting"); }
                else if (verify) {
                    try { verify(); } catch (e) { win.failures++; console.log("FAIL " + name + ": " + e); }
                }
                win.next();
            }
        }
    }

    readonly property var dockSteps: [
        {name: "the buffer that ran before the shell started shows", run: function () {},
         until: function () { return utilities.replayActive; },
         verify: function () {
             const chip = part("replayButton");
             check("the split pill shows", [chip.visible && chip.parent.visible, part("replayStopButton").visible], [true, true]);
             check("a danger chip with its glyph", [chip.label, chip.tone, chip.iconName, chip.segment],
                   ["Replay", "danger", "rotate-ccw-clock", "start"]);
             check("its hint says how to save", chip.hint,
                   "Instant replay on · Last 30 s of HDMI-A-1 · Click or Alt+F10 to save · Right-click for options");
             check("the stop matches it", [part("replayStopButton").tone, part("replayStopButton").stopMark], ["danger", true]);
         }},
        {name: "the chip saves", run: function () { part("replayButton").clicked(); },
         verify: function () { check("save is launched", last(), [capture, "replay", "save"]); }},
        {name: "a right click opens its menu", run: function () {},
         verify: function () {
             const chip = part("replayButton");
             let handler = null;
             for (let i = 0; i < chip.data.length; ++i)
                 if (chip.data[i] instanceof TapHandler) handler = chip.data[i];
             // (what its tap does is checked in the source: a tap needs a real pointer event)
             check("a right-button tap handler", handler !== null && handler.acceptedButtons === Qt.RightButton, true);
         }},
        {name: "the square turns it off", run: function () { part("replayStopButton").clicked(); },
         verify: function () { check("off is launched", last(), [capture, "replay", "off"]); }},
        {name: "saving", run: function () { replay({saving: true}); },
         verify: function () { check("the chip says so", part("replayButton").label, "Saving"); }},
        {name: "an unreadable state keeps it, in the warning tone", run: function () { utilities.receiveReplay("garbage"); },
         verify: function () {
             check("still there", part("replayButton").parent.visible, true);
             check("warning", [part("replayButton").tone, part("replayStopButton").tone], ["warning", "warning"]);
         }},
        {name: "a stopped buffer goes", run: function () { utilities.receiveReplay(JSON.stringify({version: 1, active: false, phase: "stopped"})); },
         verify: function () { check("gone", part("replayButton").parent.visible, false); }},
        {name: "a recording has the camera segment", run: function () {
             utilities.receiveCapture(JSON.stringify({recording: true, started_at: now() - 5, audio: "none"}));
         },
         until: function () { return utilities.webcamAvailable && part("captureButton").visible; },
         verify: function () {
             const camera = part("captureWebcamButton");
             check("between the chip and the stop", [camera.visible, camera.segment, camera.iconName, camera.tone],
                   [true, "middle", "webcam", "danger"]);
             check("no mark while the bubble is hidden", [camera.liveDot, part("captureWebcamMark").visible, camera.selected,
                                                           camera.hint],
                   [false, false, false, "Show the camera bubble"]);
         }},
        {name: "the bubble shows", run: function () { utilities.receiveWebcam(JSON.stringify({version: 1, visible: true})); },
         verify: function () {
             const camera = part("captureWebcamButton");
             const mark = part("captureWebcamMark");
             check("a mark and the hide hint", [mark.visible, camera.selected, camera.hint], [true, true, "Camera bubble on · Hide it"]);
             // The icon stays centred (no leading dot); the mark sits on its top-right corner, in the pill's ink.
             check("no leading dot: the chip's stays the only one", [camera.liveDot, part("captureButton").liveDot], [false, true]);
             check("the mark on the camera's corner", [mark.x + mark.width / 2, mark.y + mark.height / 2],
                   [(camera.width + camera.iconSize) / 2, (camera.height - camera.iconSize) / 2]);
             check("inside the segment", mark.x + mark.width <= camera.width && mark.y >= 0, true);
             check("in the pill's ink", String(mark.color), String(camera.foreground));
             camera.clicked();
             check("it toggles the bubble", last(), ["WEBCAM", "toggle"]);
         }},
        {name: "the tools popover opens", run: function () { controls.openPopover(); },
         until: function () { return controls.popupVisible && part("replayTile") !== null; },
         verify: function () {
             const tile = part("replayTile");
             check("the tile, off", [tile.text, tile.iconName, tile.status, tile.tone, tile.on], ["Instant replay", "rotate-ccw-clock", "Off", "", false]);
             check("its hint", tile.hintText, "Keep the last 30 s of the screen in memory, ready to save · Super+Alt+R");
             check("the grid keeps its pairs, the Task manager taking the free half or the whole last row",
                   rowsArePairs(part("taskManagerTile").parent), []);
         }},
        {name: "a click turns it on at once", run: function () { part("replayTile").clicked(); },
         verify: function () {
             check("toggle is launched", last(), [capture, "replay", "toggle"]);
             check("it says so before the state does", [part("replayTile").status, part("replayTile").tone], ["Starting", "danger"]);
         }},
        {name: "the state confirms it", run: function () { replay({seconds: 60}); },
         verify: function () {
             const tile = part("replayTile");
             check("on, in the danger tone", [tile.status, tile.tone, tile.on], ["On · 1 min", "danger", true]);
             check("the chevron matches", [part("replayMenuButton").tone, part("replayMenuButton").on], ["danger", true]);
         }},
        {name: "an unreadable state while it is on", run: function () { utilities.receiveReplay("garbage"); },
         verify: function () {
             const tile = part("replayTile");
             check("one word, in the warning tone", [tile.status, tile.tone, part("replayMenuButton").tone],
                   ["Unavailable", "warning", "warning"]);
             const status = textOf(tile, "Unavailable");
             check("it fits", status !== null && !status.truncated, true);
             check("the hint says why", tile.hintText, "Instant replay status unavailable · Turn it off · Super+Alt+R");
         }},
        {name: "the chevron opens the menu and closes the popover", run: function () { part("replayMenuButton").clicked(); },
         until: function () { return !controls.popupVisible; },
         verify: function () { check("menu is launched", last(), [capture, "replay", "menu"]); }}
    ]
    readonly property var bareSteps: [
        {name: "no state file is off, not unavailable", run: function () {},
         verify: function () {
             check("off", [utilities.replay.available, utilities.replayActive, part("replayButton").parent.visible], [true, false, false]);
         }},
        {name: "without desktop-webcam a recording has no camera segment", run: function () {
             utilities.receiveCapture(JSON.stringify({recording: true, started_at: now() - 5, audio: "none"}));
         },
         until: function () { return part("captureButton").visible; },
         verify: function () {
             check("no segment", [utilities.webcamAvailable, part("captureWebcamButton").visible], [false, false]);
             part("captureStopButton").clicked();
             check("stop still stops", last(), [capture, "record-stop"]);
         }},
        {name: "the chip saves nothing while the buffer is off", run: function () { utilities.saveReplay(); utilities.stopReplay(); },
         verify: function () { check("nothing launched", launched.length, 1); }}
    ]

    Component.onCompleted: {
        steps = scenario === "dock" ? dockSteps : bareSteps;
        next();
    }
    Timer { interval: 60000; running: true; onTriggered: { console.log("FAIL the scenario did not finish"); Qt.exit(2); } }
}
