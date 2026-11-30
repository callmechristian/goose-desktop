import QtQuick
import Quickshell
import "."

ShellRoot {
    id: root
    FloatingWindow {
        implicitWidth: 640
        implicitHeight: 360
        AsciiScene {
            id: scene
            anchors.fill: parent
            animation: ({kind: "ascii-file", path: "/home/xhr1s/archive/desktop-staging-2026-09/backgrounds/qml/validation/ascii-loop.json"})
            grade: ({shadow: "#000000", midtone: "#808080", highlight: "#FFFFFF",
                     exposure: 0, contrast: 1, saturation: 1, temperature: 0, glow: 0})
            interaction: ({level: "off"})
            canvasWidth: 640
            canvasHeight: 360
            timeMs: 180
        }
    }
    Timer {
        interval: 600
        running: true
        onTriggered: scene.grabToImage(function(result) {
            console.log("FILE_GRID", JSON.stringify(scene.gridStatus));
            if (!result.saveToFile("/tmp/goose-ascii-file.png"))
                console.error("FILE_CAPTURE_FAILED");
            Qt.quit();
        })
    }
}
