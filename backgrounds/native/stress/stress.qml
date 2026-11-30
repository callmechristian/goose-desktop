// Native plugin stress fixture (see run.py). Two windows with two render
// threads drive AsciiNativeGrid, SharedGifFrame and the real WallpaperView
// through rapid scene switches, pause/resume, clock jumps, resizes, property
// garbage, item churn and whole-window destruction. Passing means: no crash,
// no QML warning, a final frame captured and "STRESS PASS" logged.
//
// run.py replaces the @TOKENS@ and writes this file as main.qml next to a copy
// of backgrounds/qml, so WallpaperView and its scenes resolve as in production.
import QtQuick
import Goose.Ascii 1.0 as Native
import Goose.Gif 1.0 as Gif

Window {
    id: main
    visible: true
    width: 960
    height: 600
    color: "#0b0c0d"
    title: "goose-native-stress"

    readonly property int durationMs: @DURATION_MS@
    readonly property string gifA: "@GIF_A@"
    readonly property string gifB: "@GIF_B@"
    readonly property string gifTruncated: "@GIF_TRUNCATED@"
    readonly property string poster: "@POSTER@"
    readonly property var gifSources: [gifA, gifB, gifTruncated, poster, "/nonexistent/animation.gif", ""]
    readonly property var sceneKeys: ["flow:a", "flow:b", "solo"]
    readonly property var scenes: [
        {kind: "ascii-preset", id: "plasma", options: {palette: "goose", motion_rate: 1, density: 0.5, font_px: 20, seed: 42, grid: {mode: "auto"}}},
        {kind: "ascii-preset", id: "ember-drift", options: {palette: "goose", motion_rate: 2, density: 0.8, font_px: 14, seed: 7}},
        {kind: "ascii-preset", id: "flow-field", options: {palette: "goose", density: 0.5, font_px: 28, seed: 3}},
        {kind: "ascii-preset", id: "character-rain", options: {font_px: 9, density: 1}},
        {kind: "ascii-preset", id: "starfield", options: {}},
        {kind: "ascii-3d", model: {kind: "builtin", id: "torus"}, options: {font_px: 16, spin_deg_s: 40}},
        {kind: "gif", path: gifA},
        {kind: "gif", path: gifB},
        {kind: "gif", path: gifTruncated},
        {kind: "gif", path: "/nonexistent/animation.gif"},
        {kind: "none"}
    ]

    // Plain JS state, not a property: drawing a number must not notify bindings.
    readonly property var rng: ({seed: 20261002})
    property real started: 0
    property int ticks: 0
    property int sceneSwitches: 0
    property int windowCycles: 0
    property int itemChurn: 0
    property bool finished: false

    // Shared driver state, read by both windows.
    property var flowScene: scenes[0]
    property string flowKey: "flow:a"
    property real clockMs: 0
    property bool motion: true
    property int viewCount: 2
    property int gridCount: 4
    property int gifCount: 4

    function random() {        // mulberry32: a failure replays with the same seed
        rng.seed = (rng.seed + 0x6D2B79F5) | 0;
        let t = rng.seed;
        t = Math.imul(t ^ (t >>> 15), t | 1);
        t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
        return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    }
    function below(n) { return Math.floor(random() * n); }
    function pick(list) { return list[below(list.length)]; }

    function garbageFrame(cols, rows) {
        // Valid cells mixed with out-of-range glyphs and palette codes; now and
        // then too short for the grid, which must draw nothing, not overrun.
        const cells = Math.max(0, cols * rows - (random() < 0.1 ? below(cols + 1) : 0));
        let text = "";
        for (let i = 0; i < cells; ++i) {
            const glyph = random() < 0.85 ? 33 + below(94) : pick([0, 31, 32, 127, 0x263a, 0xe005]);
            const color = random() < 0.9 ? 0xe000 + below(40) : pick([0, 65, 0xe0ff, 0xf000]);
            text += String.fromCharCode(glyph) + String.fromCharCode(color);
        }
        return text;
    }
    function garbageOffsets(cols, rows) {
        if (random() < 0.4) return "";
        let text = "";
        for (let i = 0; i < cols * rows * 2; ++i)
            text += String.fromCharCode(random() < 0.95 ? 0xe000 + below(256) : below(0xffff));
        return text;
    }
    readonly property var finalPalette: ["#2b2f33", "#c8643c", "#e8a33c", "#eeeae4"]
    function finalFrame(cols, rows) {
        const ramp = "#*+=-:.";
        let text = "";
        for (let row = 0; row < rows; ++row)
            for (let col = 0; col < cols; ++col)
                text += ramp[(col + row) % ramp.length] + String.fromCharCode(0xe000 + 1 + (row + col) % 3);
        return text;
    }
    function garbagePalette() {
        const out = [];
        const count = pick([0, 1, 8, 32, 40, 300]);
        for (let i = 0; i < count; ++i)
            out.push(pick(["#ff8040", "rgb(10, 200, 30)", "rgba(255,255,255,0.5)", "rgb(300,0,0)",
                           "nonsense", "", Qt.rgba(random(), random(), random(), 1), "#123", "transparent"]));
        return out;
    }

    function step() {
        ticks += 1;
        // The shared scene clock mostly advances, sometimes jumps back or far ahead (seeks).
        const roll = random();
        clockMs = roll < 0.8 ? clockMs + 100 : roll < 0.9 ? Math.max(0, clockMs - below(5000)) : clockMs + below(30000);
        if (random() < 0.12) motion = !motion;
        if (random() < 0.10) { flowScene = pick(scenes); sceneSwitches += 1; }
        if (random() < 0.05) flowKey = pick(sceneKeys);
        if (random() < 0.04) { viewCount = below(3); itemChurn += 1; }
        if (random() < 0.06) { gridCount = below(7); itemChurn += 1; }
        if (random() < 0.06) { gifCount = below(7); itemChurn += 1; }
        if (random() < 0.03) {
            main.width = 640 + below(640);
            main.height = 400 + below(400);
        }
        if (random() < 0.02 || (secondWindow === null && random() < 0.08))
            cycleSecondWindow();
    }

    property var secondWindow: null
    function cycleSecondWindow() {
        if (secondWindow) {
            secondWindow.destroy();         // window teardown with live custom nodes
            secondWindow = null;
        } else {
            secondWindow = secondComponent.createObject(main, {x: 40 + below(200), y: 40 + below(200)});
        }
        windowCycles += 1;
    }

    Timer {
        interval: 16
        repeat: true
        running: !main.finished
        onTriggered: {
            if (main.started === 0) main.started = Date.now();
            if (Date.now() - main.started < main.durationMs) {
                main.step();
                return;
            }
            // A fixed final scene, so the captured frame shows every kind:
            // a paused Flow pair, a known grid pattern and GIF viewers that
            // resumed at frame 12 (a seek) and paused there.
            if (main.secondWindow) { main.secondWindow.destroy(); main.secondWindow = null; }
            main.width = 960;           // even: the Flow pair meets on a whole pixel
            main.height = 600;
            main.motion = false;
            main.flowScene = main.scenes[0];
            main.flowKey = "flow:a";
            main.clockMs = 4200;
            main.viewCount = 2;
            main.gridCount = 4;
            main.gifCount = 4;
            main.finished = true;
            settle.start();
        }
    }
    Timer {
        id: settle
        interval: 1500
        onTriggered: {
            console.log("STRESS PASS ticks " + main.ticks + " sceneSwitches " + main.sceneSwitches
                        + " windowCycles " + main.windowCycles + " itemChurn " + main.itemChurn);
            shot.capture();
        }
    }

    // One window's content: a wallpaper pair as a Flow (two crops of one
    // canvas), raw grids and raw GIF viewers. A Component (not an inline
    // component) so its delegates resolve `main`.
    Component {
        id: stageComponent
        Rectangle {
            color: "#0b0c0d"
            // @WALLPAPER-BEGIN@ (run.py --asan drops this block: WallpaperView needs Quickshell)
            Row {
                id: views
                width: parent.width
                height: parent.height * 0.5
                Repeater {
                    model: main.viewCount
                    delegate: WallpaperView {
                        required property int index
                        width: views.width / 2
                        height: views.height
                        posterPath: main.poster
                        animation: main.flowScene
                        motionAllowed: main.motion
                        baseMotionActive: main.motion
                        sceneKey: main.flowKey
                        sceneTimeMs: main.clockMs
                        outputRect: ({x: index * width, y: 0, width: width, height: height})
                        canvasRect: ({x: 0, y: 0, width: views.width, height: height})
                    }
                }
            }
            // @WALLPAPER-END@
            Grid {
                y: parent.height * 0.5
                width: parent.width
                columns: 4
                Repeater {
                    model: main.gridCount
                    delegate: Native.AsciiNativeGrid {
                        id: grid
                        function finalState() {
                            width = 216; height = 96; visible = true;
                            columns = 24; rows = 6; fontPx = 16; glow = 0.5; offsets = "";
                            colors = main.finalPalette;
                            frame = main.finalFrame(24, 6);
                        }
                        Component.onCompleted: {
                            if (main.finished) { finalState(); return; }
                            width = 120 + main.below(120);
                            height = 60 + main.below(80);
                        }
                        Connections {
                            target: main
                            function onFinishedChanged() { if (main.finished) grid.finalState(); }
                        }
                        Timer {
                            interval: 33
                            repeat: true
                            running: !main.finished
                            onTriggered: {
                                const r = main.random();
                                if (r < 0.15) { grid.columns = main.below(80) - 5; grid.rows = main.below(40) - 5; }
                                if (r < 0.05) grid.fontPx = main.pick([0, 7, 8, 9, 14, 20, 33, 96, 500, NaN]);
                                if (r < 0.3) grid.colors = main.garbagePalette();
                                if (r < 0.1) grid.glow = main.pick([-1, 0, 0.5, 1, 7, NaN]);
                                if (r < 0.05) grid.visible = !grid.visible;
                                if (r < 0.05) { grid.width = main.below(300); grid.height = main.below(200); }
                                grid.offsets = main.garbageOffsets(grid.columns, grid.rows);
                                grid.frame = main.garbageFrame(grid.columns, grid.rows);
                            }
                        }
                    }
                }
                Repeater {
                    model: main.gifCount
                    delegate: Gif.SharedGifFrame {
                        id: gif
                        source: main.gifA
                        function finalState() {
                            width = 192; height = 108; source = main.gifA; sceneKey = "final";
                            durationMs = 2400; sceneTimeMs = 1250;
                            motionAllowed = true;     // resume: seek to frame 12 of 24
                            motionAllowed = false;    // and hold it
                        }
                        Component.onCompleted: {
                            if (main.finished) { finalState(); return; }
                            width = 96 + main.below(160);
                            height = 54 + main.below(90);
                            sceneKey = main.pick(main.sceneKeys);
                        }
                        Connections {
                            target: main
                            function onFinishedChanged() { if (main.finished) gif.finalState(); }
                        }
                        Timer {
                            interval: 40
                            repeat: true
                            running: !main.finished
                            onTriggered: {
                                const r = main.random();
                                if (r < 0.08) gif.source = main.pick(main.gifSources);
                                if (r < 0.05) gif.sceneKey = main.pick(main.sceneKeys);
                                if (r < 0.15) gif.motionAllowed = !gif.motionAllowed;
                                if (r < 0.05) gif.durationMs = main.pick([0, -5, 50, 1000, 2400, 99999, NaN]);
                                if (r < 0.04) { gif.width = main.below(300); gif.height = main.below(200); }
                                gif.sceneTimeMs = r < 0.9 ? main.clockMs : main.pick([0, -10, NaN, Infinity, 1e12]);
                            }
                        }
                    }
                }
            }
        }
    }

    Loader { anchors.fill: parent; sourceComponent: stageComponent }

    Component {
        id: secondComponent
        Window {
            visible: true
            width: 640
            height: 360
            color: "#14161a"
            title: "goose-native-stress-2"
            Loader { anchors.fill: parent; sourceComponent: stageComponent }
        }
    }

    ShotHelper { id: shot; target: main.contentItem; dest: DEST; delay: 0 }
}
