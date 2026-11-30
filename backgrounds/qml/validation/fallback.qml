import QtQuick
import Quickshell

ShellRoot {
    id: root
    property int step: 0
    property int passed: 0
    property int failed: 0
    function check(value, label) {
        if (value) { passed++; console.log("PASS", label); }
        else { failed++; console.error("FAIL", label); }
    }
    FloatingWindow {
        visible: true
        implicitWidth: 480
        implicitHeight: 270
        WallpaperView {
            id: view
            anchors.fill: parent
            posterPath: Qt.resolvedUrl("poster.svg").toString().replace(/^file:\/\//, "")
            motionAllowed: true
        }
    }
    Timer {
        interval: 180
        running: true
        repeat: true
        onTriggered: {
            if (root.step === 0) {
                root.check(view.posterStatus === Image.Ready && view.animationStatus === Image.Null,
                    "static poster survives absent native modules");
                view.animation = {kind: "gif", path: Qt.resolvedUrl("motion.gif").toString().replace(/^file:\/\//, "")};
            } else if (root.step === 1) {
                root.check(view.posterStatus === Image.Ready && view.animationStatus === Image.Error,
                    "missing GIF module keeps poster and reports error");
                view.animation = {kind: "ascii-preset", id: "starfield", options: {}};
            } else {
                root.check(view.posterStatus === Image.Ready && view.animationStatus === Image.Error,
                    "missing ASCII module keeps poster and reports error");
                console.log("FALLBACK RESULT", root.passed, "passed", root.failed, "failed");
                Qt.quit();
            }
            root.step++;
        }
    }
}
