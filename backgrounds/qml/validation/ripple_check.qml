import QtQuick
import Quickshell

ShellRoot {
    id: root
    property int step: 0
    property int passed: 0
    property int failed: 0
    property real clock: 0
    property var events: []
    property bool allowed: true
    property var interaction: ({level: "subtle", input_mode: "desktop", cursor: "none",
        click: "ripple", drag: "none", radius: 180, strength: 0.8, decay_ms: 800})
    function check(value, name) {
        if (value) { passed++; console.log("PASS", name); }
        else { failed++; console.error("FAIL", name); }
    }
    FloatingWindow {
        visible: true
        implicitWidth: 480
        implicitHeight: 270
        WallpaperView {
            id: left
            width: 240
            height: 270
            posterPath: Qt.resolvedUrl("poster.svg").toString().replace(/^file:\/\//, "")
            motionAllowed: root.allowed
            interaction: root.interaction
            sceneTimeMs: root.clock
            impulses: root.events
            outputRect: ({x: -480, y: 0, width: 240, height: 270})
            canvasRect: ({x: -480, y: 0, width: 480, height: 270})
        }
        WallpaperView {
            id: right
            x: 240
            width: 240
            height: 270
            posterPath: left.posterPath
            motionAllowed: root.allowed
            interaction: root.interaction
            sceneTimeMs: root.clock
            impulses: root.events
            outputRect: ({x: -240, y: 0, width: 240, height: 270})
            canvasRect: left.canvasRect
        }
        WallpaperView {
            id: gif
            x: 500
            y: 0
            width: 240
            height: 270
            posterPath: left.posterPath
            animationPath: Qt.resolvedUrl("motion.gif").toString().replace(/^file:\/\//, "")
            motionAllowed: root.allowed
            interaction: root.interaction
            sceneTimeMs: root.clock
            impulses: root.events
            outputRect: left.outputRect
            canvasRect: left.canvasRect
        }
    }
    Timer {
        interval: 160
        repeat: true
        running: true
        onTriggered: {
            if (root.step === 0) {
                root.check(left.posterStatus === Image.Ready && right.posterStatus === Image.Ready,
                    "static source is ready");
                root.events = [{kind: "click", x: -240, y: 135, timeMs: 0},
                    {kind: "right-click", x: -240, y: 135, timeMs: 0},
                    {kind: "middle-click", x: -240, y: 135, timeMs: 0}];
                root.clock = 400;
            } else if (root.step === 1) {
                root.check(left.rasterRippleGlyphCount > 0 && right.rasterRippleGlyphCount > 0,
                    "one global ripple crosses the Flow seam");
                root.check(gif.rasterRippleGlyphCount > 0,
                    "GIF source uses the same glyph ripple overlay");
                root.check(left.rasterRippleGlyphCount <= 40 && right.rasterRippleGlyphCount <= 40,
                    "non-left impulse kinds create no extra glyphs");
                root.interaction = Object.assign({}, root.interaction, {click: "burst"});
                root.clock = 100;
            } else if (root.step === 2) {
                root.check(left.rasterRippleGlyphCount > 0 && right.rasterRippleGlyphCount > 0,
                    "burst has a distinct spoke effect on both crops");
                root.clock = 700;
            } else if (root.step === 3) {
                root.check(left.rasterRippleGlyphCount === 0 && right.rasterRippleGlyphCount === 0,
                    "burst expires by its bounded lifetime");
                root.interaction = Object.assign({}, root.interaction, {click: "ripple"});
                root.allowed = false;
                root.clock = 100;
            } else {
                root.check(left.rasterRippleGlyphCount === 0 && right.rasterRippleGlyphCount === 0,
                    "paused motion removes transient raster effects");
                console.log("RIPPLE RESULT", root.passed, "passed", root.failed, "failed");
                Qt.quit();
            }
            root.step++;
        }
    }
}
