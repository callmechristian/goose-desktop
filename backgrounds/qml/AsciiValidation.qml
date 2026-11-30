import QtQuick
import Quickshell
import "."

ShellRoot {
    id: root
    FloatingWindow {
        id: testWindow
        implicitWidth: 640
        implicitHeight: 360
        color: "black"
        AsciiScene {
            id: scene
            anchors.fill: parent
            animation: ({kind: "ascii-3d", model: {kind: "builtin", id: "goose"},
                         options: {font_px: 14, spin_deg_s: 25}})
            grade: ({shadows: "#18412f", midtones: "#3bb58a", highlights: "#f2ffe2", glow: 0.1})
            interaction: ({level: "playful", radius: 95, strength: 1})
            canvasWidth: 640
            canvasHeight: 360
            cursorX: 320
            cursorY: 180
            impulses: [{x: 220, y: 180, timeMs: 0, kind: "click"}]
        }
    }

    Timer {
        interval: 100
        running: true
        repeat: true
        onTriggered: scene.timeMs += 100
    }

    Timer {
        interval: 900
        running: true
        repeat: false
        onTriggered: scene.grabToImage(function(result) {
            console.log("ASCII_CHECK", "frameLength", scene.frameData.frame.length,
                        "palette", scene.frameData.palette.length,
                        "nativeBuilt", scene.nativeBuiltFrames,
                        "nativeDrawn", scene.nativeDrawnCells,
                        "nativeLastBuildMs", scene.nativeLastBuildMs,
                        "meshLoaded", scene.meshLoaded, "meshError", scene.meshError);
            if (!result.saveToFile("/tmp/goose-ascii-check.png"))
                console.error("ASCII_CHECK_SAVE_FAILED");
            Qt.quit();
        })
    }
}
