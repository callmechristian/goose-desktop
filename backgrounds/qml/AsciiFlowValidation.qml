import QtQuick
import Quickshell
import "."

ShellRoot {
    id: root
    property var sceneDescriptor: ({kind: "ascii-preset", id: "flow-field", options: {font_px: 18}})
    property var sceneGrade: ({shadow: "#102838", midtone: "#4a9db7", highlight: "#e1fdff",
                               exposure: 0.1, contrast: 1.1, saturation: 1.1, temperature: -0.1, glow: 0.2})
    property var sceneInteraction: ({level: "playful", cursor: "repel", click: "ripple",
                                     drag: "trail", radius: 180, strength: 0.7, decay_ms: 900})
    property var events: [{x: 314, y: 160, timeMs: 0, kind: "click"}]

    FloatingWindow {
        implicitWidth: 1280
        implicitHeight: 360
        Item {
            id: capture
            anchors.fill: parent
            AsciiScene {
                id: whole
                x: 0; y: 0; width: 640; height: 360
                animation: root.sceneDescriptor
                grade: root.sceneGrade
                interaction: root.sceneInteraction
                timeMs: 420
                outputX: 0; outputY: 0
                canvasX: 0; canvasY: 0; canvasWidth: 640; canvasHeight: 360
                cursorX: 320; cursorY: 160
                impulses: root.events
            }
            AsciiScene {
                x: 640; y: 0; width: 320; height: 360
                animation: root.sceneDescriptor
                grade: root.sceneGrade
                interaction: root.sceneInteraction
                timeMs: 420
                outputX: 0; outputY: 0
                canvasX: 0; canvasY: 0; canvasWidth: 640; canvasHeight: 360
                cursorX: 320; cursorY: 160
                impulses: root.events
            }
            AsciiScene {
                x: 960; y: 0; width: 320; height: 360
                animation: root.sceneDescriptor
                grade: root.sceneGrade
                interaction: root.sceneInteraction
                timeMs: 420
                outputX: 320; outputY: 0
                canvasX: 0; canvasY: 0; canvasWidth: 640; canvasHeight: 360
                cursorX: 320; cursorY: 160
                impulses: root.events
            }
        }
    }

    Timer {
        interval: 500
        running: true
        onTriggered: capture.grabToImage(function(result) {
            if (!result.saveToFile("/tmp/goose-ascii-flow.png"))
                console.error("FLOW_CAPTURE_FAILED");
            console.log("FLOW_GRID", JSON.stringify(whole.gridStatus));
            Qt.quit();
        })
    }
}
