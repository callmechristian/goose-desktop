import QtQuick
import QtQuick.Window
import "Goose/Ascii" as Native

// Two-output renderer stress test. All cells are populated, so this is denser
// than the sparse 3D presets. Run with benchmark.sh; results are drawn into a
// screenshot because the qmlscene runner suppresses console output here.
Window {
    id: root
    width: 2560
    height: 1440
    visible: true
    color: "#10151f"
    property bool alternate: false
    property var largeSamples: []
    property var smallSamples: []
    property string report: "Benchmark running"
    property var ink: {
        let result = [];
        for (let i = 0; i < 32; ++i)
            result.push(Qt.rgba(0.2 + i / 40, 0.3 + i / 50, 0.4 + i / 60, 1));
        return result;
    }
    function makeFrame(columns, rows, shift) {
        const ramp = ".:-=+*#%@";
        let result = new Array(columns * rows);
        for (let row = 0; row < rows; ++row)
            for (let col = 0; col < columns; ++col) {
                const tone = (row * 7 + col * 3 + shift) % 32;
                result[row * columns + col] = ramp[(row + col + shift) % ramp.length]
                        + String.fromCharCode(0xe000 + tone);
            }
        return result.join("");
    }
    function p95(samples) {
        if (!samples.length) return 0;
        const copy = samples.slice().sort((a, b) => a - b);
        return copy[Math.min(copy.length - 1, Math.ceil(copy.length * 0.95) - 1)];
    }
    property string largeA: makeFrame(170, 55, 0)
    property string largeB: makeFrame(170, 55, 3)
    property string smallA: makeFrame(130, 42, 0)
    property string smallB: makeFrame(130, 42, 3)

    Native.AsciiNativeGrid {
        id: large
        anchors.fill: parent
        columns: 170
        rows: 55
        fontPx: 20
        colors: root.ink
        frame: root.alternate ? root.largeB : root.largeA
        onStatsChanged: root.largeSamples.push(lastBuildMs)
    }
    Text {
        z: 1
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.margins: 24
        color: "white"
        font.pixelSize: 24
        text: root.report
    }

    Window {
        id: secondary
        width: 1920
        height: 1080
        visible: true
        color: "#10151f"
        Native.AsciiNativeGrid {
            id: small
            anchors.fill: parent
            columns: 130
            rows: 42
            fontPx: 20
            colors: root.ink
            frame: root.alternate ? root.smallB : root.smallA
            onStatsChanged: root.smallSamples.push(lastBuildMs)
        }
    }
    Timer {
        interval: 84
        running: true
        repeat: true
        onTriggered: root.alternate = !root.alternate
    }
    Timer {
        interval: 11000
        running: true
        repeat: false
        onTriggered: {
            root.report = "large frames " + large.builtFrames + " p95 "
                    + root.p95(root.largeSamples).toFixed(2) + " ms; small frames "
                    + small.builtFrames + " p95 " + root.p95(root.smallSamples).toFixed(2) + " ms";
            console.log("BENCHMARK " + root.report);
            Qt.quit();
        }
    }
}
