import QtQuick
import QtQuick.Window
import Goose.Gif 1.0 as Gif

Window {
    id: root
    width: 480
    height: 270
    visible: true
    property int failed: 0
    Gif.SharedGifFrame {
        id: first
        // smoke.gif beside this file: two 1x1 frames, 100 ms each.
        source: decodeURIComponent(Qt.resolvedUrl("smoke.gif").toString().replace(/^file:\/\//, ""))
        sceneKey: "flow:test"
        width: 240
        height: 270
    }
    Gif.SharedGifFrame {
        id: second
        source: first.source
        sceneKey: first.sceneKey
        sceneTimeMs: first.sceneTimeMs
        motionAllowed: first.motionAllowed
        x: 240
        width: 240
        height: 270
    }
    Timer {
        interval: 150
        running: true
        repeat: false
        onTriggered: {
            if (!first.ready || !second.ready || first.sharedViewers !== 2
                    || second.sharedViewers !== 2 || first.decodedFrames !== 1
                    || second.decodedFrames !== 1 || first.decoderActive || second.decoderActive) {
                console.error("FAIL paused shared decoder", first.error, first.sharedViewers,
                              second.sharedViewers, first.decodedFrames, second.decodedFrames,
                              first.decoderActive, second.decoderActive);
                root.failed++;
            }
            first.motionAllowed = true;
            first.sceneTimeMs = 100;
            Qt.callLater(function() {
                if (first.currentFrame !== 1 || second.currentFrame !== 1
                        || first.decodedFrames !== 2 || second.decodedFrames !== 2
                        || !first.decoderActive || !second.decoderActive) {
                    console.error("FAIL shared frame", first.currentFrame, second.currentFrame,
                                  first.decodedFrames, second.decodedFrames,
                                  first.decoderActive, second.decoderActive);
                    root.failed++;
                }
                first.motionAllowed = false;
                Qt.callLater(function() {
                    if (first.currentFrame !== 1 || second.currentFrame !== 1
                            || first.decoderActive || second.decoderActive) {
                        console.error("FAIL held frame and decoder release", first.currentFrame,
                                      second.currentFrame, first.decoderActive, second.decoderActive);
                        root.failed++;
                    }
                    console.log("GIF SMOKE", root.failed ? "FAIL" : "PASS", "decoded", first.decodedFrames,
                                "retained", first.retainedBytes, "bytes");
                    Qt.quit();
                });
            });
        }
    }
}
