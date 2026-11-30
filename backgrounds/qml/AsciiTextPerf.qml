import QtQuick
import Quickshell
import "."

ShellRoot {
    id: root
    property real clockMs: 0
    property var sceneDescriptor: ({kind: "ascii-3d", model: {kind: "builtin", id: "torus"},
                                    options: {font_px: 20, spin_deg_s: 18, zoom: 1}})
    property var sceneGrade: ({shadow: "#102838", midtone: "#4a9db7", highlight: "#e1fdff",
                               exposure: 0, contrast: 1, saturation: 1, temperature: 0, glow: 0.1})
    property var sceneInteraction: ({level: "off", cursor: "none", click: "none", drag: "none"})

    function report(scene, label) {
        const samples = scene.frameWorkSamples.slice().sort((a,b) => a-b);
        const p95 = samples.length ? samples[Math.min(samples.length-1, Math.ceil(samples.length*0.95)-1)] : 0;
        const span = Math.max(1, scene.latestRenderWall-scene.firstRenderWall);
        console.log("PERF", label, "frames", scene.renderedFrames,
                    "fps", Math.round((scene.renderedFrames-1)*1000/span*10)/10,
                    "p95_work_ms", p95, "max_work_ms", samples.length ? samples[samples.length-1] : 0,
                    "grid", JSON.stringify(scene.gridStatus));
    }

    FloatingWindow {
        implicitWidth: 2560
        implicitHeight: 1440
        AsciiTextScene {
            id: large
            anchors.fill: parent
            animation: root.sceneDescriptor
            grade: root.sceneGrade
            interaction: root.sceneInteraction
            timeMs: root.clockMs
            outputX: -2560; outputY: 0
            canvasX: -2560; canvasY: 0; canvasWidth: 4480; canvasHeight: 1440
        }
    }

    FloatingWindow {
        implicitWidth: 1920
        implicitHeight: 1080
        AsciiTextScene {
            id: laptop
            anchors.fill: parent
            animation: root.sceneDescriptor
            grade: root.sceneGrade
            interaction: root.sceneInteraction
            timeMs: root.clockMs
            outputX: 0; outputY: 360
            canvasX: -2560; canvasY: 0; canvasWidth: 4480; canvasHeight: 1440
        }
    }

    Timer {
        interval: 84
        repeat: true
        running: true
        onTriggered: root.clockMs += 84
    }
    Timer {
        interval: 10000
        repeat: false
        running: true
        onTriggered: {
            root.report(large, "2560x1440");
            root.report(laptop, "1920x1080");
            Qt.quit();
        }
    }
}
