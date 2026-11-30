import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import "."

// Isolated compositor benchmark: two passive background-layer surfaces. This
// fixture never accepts pointer or keyboard input and exits after 12 seconds.
ShellRoot {
    id: root
    property real clockMs: 0
    readonly property bool preset: Quickshell.env("GOOSE_ASCII_BENCH_PRESET") === "1"
    readonly property var animation: preset
        ? ({kind: "ascii-preset", id: "flow-field",
            options: {palette: "cyan", speed: 1, density: 0.25, font_px: 20, seed: 42}})
        : ({kind: "ascii-3d", model: {kind: "builtin", id: "torus"},
            options: {palette: "cyan", font_px: 20, spin_deg_s: 18, zoom: 1,
                      ramp: " .:-=+*#%@"}})
    readonly property var grade: ({shadow: "#000000", midtone: "#808080",
        highlight: "#FFFFFF", exposure: 0, contrast: 1, saturation: 1,
        temperature: 0, glow: 0})
    readonly property var interaction: ({level: "off", input_mode: "passive",
        cursor: "none", click: "none", drag: "none", radius: 180,
        strength: 0.5, decay_ms: 800})

    function report(scene, label) {
        const samples = scene.frameWorkSamples.slice().sort((a, b) => a - b);
        const p95 = samples.length ? samples[Math.min(samples.length - 1,
            Math.ceil(samples.length * 0.95) - 1)] : 0;
        const span = Math.max(1, scene.latestRenderWall - scene.firstRenderWall);
        console.log("ASCII_LIVE_PERF", label, "frames", scene.renderedFrames,
            "fps", Math.round((scene.renderedFrames - 1) * 1000 / span * 10) / 10,
            "p95_work_ms", p95, "max_work_ms", samples.length ? samples[samples.length - 1] : 0,
            "native_built", scene.nativeBuiltFrames, "last_native_ms", scene.nativeLastBuildMs,
            "grid", JSON.stringify(scene.gridStatus));
    }

    Variants {
        id: surfaces
        model: Quickshell.screens
        PanelWindow {
            id: background
            required property var modelData
            // Current host geometry. The benchmark intentionally fixes the
            // Flow union so both outputs render the same global lattice.
            readonly property real outputX: modelData.name === "HDMI-A-1" ? -2566 : -6
            readonly property real outputY: modelData.name === "HDMI-A-1" ? 0 : 360
            screen: modelData
            anchors { top: true; bottom: true; left: true; right: true }
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Background
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            WlrLayershell.namespace: "xhr1s-ascii-benchmark"
            mask: Region { width: 0; height: 0 }
            color: "#10151f"

            AsciiScene {
                id: scene
                anchors.fill: parent
                animation: root.animation
                grade: root.grade
                interaction: root.interaction
                timeMs: root.clockMs
                outputX: background.outputX
                outputY: background.outputY
                canvasX: -2566
                canvasY: 0
                canvasWidth: 4480
                canvasHeight: 1440
            }
            function printReport() { root.report(scene, modelData.name); }
        }
    }

    Timer {
        interval: 84
        repeat: true
        running: true
        onTriggered: root.clockMs += 84
    }
    Timer {
        interval: 12000
        repeat: false
        running: true
        onTriggered: {
            surfaces.instances.forEach(function(surface) { surface.printReport(); });
            Qt.quit();
        }
    }
}
