import QtQuick
import "MonumentLayout.js" as L

// The wrong-password shake: one integer offset per 20 ms frame, from MonumentLayout.js (50 Hz
// frames). Bind an item's x shift to `offset`
// and call start(); mode "reduced" plays half the amplitude, "off" nothing. Plain QtQuick.
QtObject {
    id: shake

    property string mode: "subtle"              // Theme.motionMode, or "off" when motion is off
    property real scale: 1                      // GooseMetrics.scale
    property int frameMs: L.motion.frameMs
    readonly property var frames: L.shakeFrames(mode)
    property int frame: -1                      // the frame on screen, -1 at rest
    readonly property bool running: frame >= 0
    readonly property int offset: frame >= 0 && frame < frames.length ? Math.round(frames[frame] * scale) : 0

    function start() {
        if (frames.length === 0) {
            stop()
            return
        }
        frame = 0
        ticker.restart()
    }

    function stop() {
        ticker.stop()
        frame = -1
    }

    property Timer ticker: Timer {
        interval: shake.frameMs
        repeat: true
        onTriggered: {
            if (shake.frame + 1 >= shake.frames.length)
                shake.stop()
            else
                shake.frame = shake.frame + 1
        }
    }
}
