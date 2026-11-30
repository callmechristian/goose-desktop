import QtQuick
import QtQuick.Controls
import Quickshell
import "style"

// The camera bubble's picture (CameraBubble.qml) under a real Quickshell, offscreen, in test mode (a drawn sample
// frame, never a camera) except one check that asks for a camera that does not exist (/dev/video99: the devices are
// listed, none is opened). Checks log PASS or FAIL lines; the run ends with ALL PASSED or FAILED n.
ApplicationWindow {
    id: window
    visible: true
    width: 1280
    height: 720
    color: Theme.bg

    property int failures: 0
    property int failedSignals: 0
    property string failedCode: ""
    property string missingReported: ""
    property real brokenWidthBefore: 0

    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }
    function done() {
        console.log(failures === 0 ? "ALL PASSED" : "FAILED " + failures);
        Qt.exit(failures === 0 ? 0 : 1);
    }
    function wait(condition, ms, then) {
        const started = Date.now();
        const timer = Qt.createQmlObject('import QtQuick; Timer { interval: 20; repeat: true }', window);
        timer.triggered.connect(() => {
            if (condition() || Date.now() - started > ms) {
                timer.stop();
                timer.destroy();
                then();
            }
        });
        timer.start();
    }

    CameraBubble {
        id: bubble
        testMode: true
        testStartMs: 50
        corner: "br"
        screenWidth: window.width
        screenHeight: window.height
        width: frame.width
        height: frame.height
        onFailed: code => { window.failedSignals++; window.failedCode = code; }
    }
    CameraBubble {
        id: starting
        testMode: true
        testPhase: "starting"
        testStartMs: 50
        size: "s"
        corner: "tl"
        screenWidth: window.width
        screenHeight: window.height
    }
    CameraBubble {
        id: broken
        testMode: true
        testPhase: "busy"
        testStartMs: 50
        errorHoldMs: 1500
        size: "s"
        corner: "bl"
        screenWidth: window.width
        screenHeight: window.height
        onFailed: code => { window.failedSignals++; window.failedCode = code; }
    }
    // For the stall checks: one that never gets a frame, one that got one.
    CameraBubble {
        id: quietStart
        testMode: true
        testPhase: "starting"
        testStartMs: 50
        errorHoldMs: 100000
        size: "s"
        corner: "tr"
        screenWidth: window.width
        screenHeight: window.height
    }
    CameraBubble {
        id: quietActive
        testMode: true
        testStartMs: 50
        errorHoldMs: 100000
        size: "s"
        corner: "tl"
        screenWidth: window.width
        screenHeight: window.height
    }
    CameraBubble {
        id: missing
        testMode: false
        devicePath: "/dev/video99"
        kind: "laptop"
        errorHoldMs: 100000
        corner: "tr"
        screenWidth: window.width
        screenHeight: window.height
        onFailed: code => window.missingReported = code
    }

    function geometry() {
        const sizes = {};
        for (const size of ["s", "m", "l"]) {
            bubble.size = size;
            sizes[size] = [bubble.diameter, bubble.frame.width, bubble.frame.height, bubble.frame.circleX, bubble.frame.circleY];
        }
        bubble.size = "m";
        // GooseShadow level 2's reach (20, 14, 26) around the circle; the pill (wider than a small circle) sets the width.
        // The window is as wide as the circle or the widest pill (its longest message), whichever is wider. The circle
        // sits one gap (14) from the screen's edge, closer than its shadow reaches (20), so the window touches the edge.
        const wide = d => 20 + Math.max(d, bubble.pillRoom) + 14;
        check("the three sizes and their windows", sizes,
              {s: [160, wide(160), 14 + 160 + 26, wide(160) - 14 - 160, 14],
               m: [220, wide(220), 14 + 220 + 26, wide(220) - 14 - 220, 14],
               l: [300, wide(300), 14 + 300 + 26, wide(300) - 14 - 300, 14]});
        check("the room is the shadow's reach", bubble.room, {side: 20, top: 14, bottom: 26});
        check("the pill is measured while hidden", bubble.pillWidth > 150 && bubble.pillWidth < 260, true);
        check("and its longest message is room the window keeps", bubble.pillRoom > bubble.pillWidth + 80, true);
        window.brokenWidthBefore = broken.frame.width;
        check("bottom right: one gap from the edge and above the dock (76), less the shadow's room",
              [bubble.frame.bottom, bubble.frame.right, bubble.frame.marginBottom, bubble.frame.marginRight], [true, true, 50, 0]);
        bubble.corner = "tl";
        check("top left: one gap below the recording badge's row (68)",
              [bubble.frame.top, bubble.frame.left, bubble.frame.marginTop, bubble.frame.marginLeft], [true, true, 54, 0]);
        bubble.corner = "br";
        bubble.area = [100, 100, 800, 500];
        check("a recorded region gets the circle in its corner", [bubble.place.inArea, bubble.place.h, bubble.place.v],
              [true, 1280 - 900 + 16, 720 - 600 + 16]);
        bubble.area = [100, 100, 200, 200];
        check("a region too small for it: the screen corner", [bubble.place.inArea, bubble.place.h, bubble.place.v], [false, 14, 76]);
        bubble.area = null;
    }

    function flow() {
        check("nothing shows before it is asked", [bubble.phase, bubble.presented], ["waiting", false]);
        bubble.start();
        starting.start();
        broken.start();
        missing.start();
        quietStart.start();
        quietActive.start();
        check("starting", [bubble.phase, bubble.presented, bubble.liveWanted], ["starting", true, false]);
        wait(() => bubble.phase === "active", 3000, () => {
            check("a frame makes it active", [bubble.phase, bubble.frames], ["active", 1]);
            wait(() => false, 400, afterEntrance);
        });
    }
    function childNamed(item, name) {
        for (let i = 0; i < item.children.length; ++i) {
            if (item.children[i].objectName === name)
                return item.children[i];
        }
        return null;
    }
    function disc(item) { return childNamed(item, "cameraBubbleDisc"); }
    function pill(item) { return childNamed(item, "cameraBubblePill"); }

    function afterEntrance() {
        check("the circle shows, the pill does not", [disc(bubble).opacity, disc(bubble).scale, pill(bubble).visible], [1, 1, false]);
        check("a held start keeps its spinner", [starting.phase, disc(starting).visible], ["starting", true]);
        check("a camera that is not there fails as missing", [missing.phase, missing.errorCode, missing.errorDetail],
              ["error", "missing", "No camera found"]);
        check("the broken one shows its pill", [broken.phase, broken.errorCode, pill(broken).opacity, disc(broken).visible],
              ["error", "busy", 1, false]);
        check("its words", pill(broken).Accessible.name, "Camera unavailable: In use by another app");
        check("the pill never resizes the window", [broken.frame.width, broken.pillWidth > 300], [window.brokenWidthBefore, true]);
        wait(() => broken.phase === "hidden", 3000, () => {
            check("after the pill it hides and reports once", [broken.phase, window.failedSignals, window.failedCode], ["hidden", 1, "busy"]);
            bubble.restartCamera();
            check("another camera in place: starting again", bubble.phase, "starting");
            wait(() => bubble.phase === "active", 3000, () => {
                bubble.hide();
                check("hide releases the camera at once and fades", [bubble.phase, bubble.liveWanted, bubble.presented], ["leaving", false, true]);
                wait(() => bubble.phase === "hidden", 3000, () => {
                    check("hidden, and no report for a hide", [bubble.phase, bubble.presented, window.failedSignals], ["hidden", false, 1]);
                    bubble.fail("busy");
                    check("a hidden bubble does not fail", bubble.phase, "hidden");
                    starting.hide();
                    check("a start that never showed a frame hides too", starting.phase, "leaving");
                    missing.hide();
                    wait(() => missing.phase === "hidden", 3000, () => {
                        check("a hidden error reports its code", [missing.phase, window.missingReported, window.failedSignals],
                              ["hidden", "missing", 1]);
                        stalls();
                        done();
                    });
                });
            });
        });
    }

    // The stall timer's ticks, driven here (a running camera's timer ticks once a second; test mode has none): the
    // count is ticks, never wall-clock time, so a resume from sleep is no stall.
    function stalls() {
        check("the quiet pair is ready", [quietStart.phase, quietActive.phase], ["starting", "active"]);
        for (let i = 0; i < 7; ++i)
            quietStart.stallTick(1000);
        check("seven seconds without a first frame: still starting", quietStart.phase, "starting");
        quietStart.stallTick(1000);
        check("the eighth: no picture", [quietStart.phase, quietStart.errorCode], ["error", "stalled"]);
        for (let i = 0; i < 5; ++i)
            quietActive.stallTick(1000);
        quietActive.frameArrived();
        for (let i = 0; i < 5; ++i)
            quietActive.stallTick(1000);
        check("a frame starts the count again", quietActive.phase, "active");
        quietActive.stallTick(1000);
        check("six seconds without a frame: the picture stopped", [quietActive.phase, quietActive.errorCode], ["error", "lost"]);
    }

    Timer {
        interval: 300
        running: true
        onTriggered: {
            GooseMetrics.scale = 1;     // the kit reads the interface size after start-up
            geometry();
            flow();
        }
    }
    Timer { interval: 20000; running: true; onTriggered: { console.log("FAIL the run did not finish"); Qt.exit(2); } }
}
