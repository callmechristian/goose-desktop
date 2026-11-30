pragma ComponentBehavior: Bound
import QtQuick
import QtMultimedia
import Quickshell.Widgets
import "style"
import "Bubble.js" as Bubble

// The camera bubble's picture: a round camera view with a thin Ember ring (the camera is live), a
// level-2 shadow so it reads over any window, and the "Camera unavailable" pill that takes its place
// when the camera fails. shell.qml puts it in a click-through layer window and binds that window's
// anchors, margins and size to `frame`; fixtures host it in any window.
//
// Phases: waiting (nothing asked for yet), starting (the camera opens: a spinner on the well),
// active (frames arrive), error (the pill shows for errorHoldMs, then the bubble hides and `failed`
// fires), leaving (after hide(): the camera is released at once and the circle fades out), hidden.
// The camera is QtMultimedia's (the FFmpeg backend reads V4L2 directly): the device whose id is
// devicePath (or whose card name is deviceLabel), 640x480 at 30 fps when it offers that, mirrored for
// the laptop camera and a phone's front camera. While `paused` (the session is locked) the camera
// rests; it opens again when the pause ends. testMode shows a still sample frame instead, for
// renders and checks: sampleSource, else a drawn stand-in; testPhase "starting" holds the spinner,
// an error code fails with it, anything else becomes active after testStartMs.
Item {
    id: bubble

    property bool testMode: false
    property url sampleSource: ""
    property string testPhase: ""
    property int testStartMs: 300

    property string kind: "laptop"
    property string devicePath: ""
    property string deviceLabel: ""
    property bool mirror: true
    property string corner: "bl"
    property string size: "m"
    property var area: null
    property real screenWidth: 0
    property real screenHeight: 0
    property bool paused: false
    property bool onScreen: true

    property int errorHoldMs: 3000
    property int stallStartMs: 8000
    property int stallActiveMs: 6000

    property string phase: "waiting"
    property string errorCode: ""
    property int frames: 0
    // On screen: the circle or the pill, and while either fades out ("leaving" after hide()).
    readonly property bool presented: phase === "starting" || phase === "active" || phase === "error" || phase === "leaving"
    readonly property bool liveWanted: !testMode && devicePath !== "" && (phase === "starting" || phase === "active")
    readonly property bool cameraRunning: liveWanted && !paused && onScreen
    readonly property string errorDetail: Bubble.errorDetail(errorCode, kind)

    readonly property int diameter: GooseMetrics.px(Bubble.diameterBase(size))
    readonly property int ringWidth: Math.max(1, GooseMetrics.px(2))
    // Screen corners: one window gap from the edges, as the dock's islands and the recording badge
    // sit, and one gap clear of them: above the dock's 48 px islands, below the badge's 40 px pill.
    // Inside a recorded region, one step in from its edges.
    readonly property var clearance: ({
        side: GooseMetrics.gap,
        top: 2 * GooseMetrics.gap + Theme.controlLg,
        bottom: 2 * GooseMetrics.gap + Theme.controlLg + 2 * Theme.s1,
        inner: Theme.s4
    })
    readonly property var room: ({side: Math.ceil(shadow.reachSide), top: Math.ceil(shadow.reachTop),
                                  bottom: Math.ceil(shadow.reachBottom)})
    readonly property var place: Bubble.placement(screenWidth, screenHeight, area, corner, diameter, clearance)
    // The pill measured by intent (its texts measure while hidden); the window keeps room for its
    // longest message, so it never resizes when one shows.
    readonly property int pillWidth: Math.ceil(2 * Theme.s4 + Theme.iconSm + Theme.s2 + pillTitle.implicitWidth
                                               + (errorDetail !== "" ? Theme.s2 + pillDetail.implicitWidth : 0))
    readonly property int pillRoom: {
        let longest = 0;
        for (const code of Bubble.ERROR_CODES)
            longest = Math.max(longest, detailMetrics.advanceWidth(Bubble.errorDetail(code, kind)));
        return Math.ceil(2 * Theme.s4 + Theme.iconSm + Theme.s2 + pillTitle.implicitWidth + Theme.s2 + longest);
    }
    readonly property var frame: Bubble.frame(corner, place, diameter, pillWidth, pillRoom, Theme.controlLg, room)

    // Plain fields, so a frame (30 a second) notifies nothing: the time without a frame since the
    // last one (or since the camera opened), in the stall timer's ticks.
    readonly property var clock: ({quietMs: 0})

    signal failed(string code)

    implicitWidth: frame.width
    implicitHeight: frame.height

    function start() {
        exit.stop();
        pillTimer.stop();
        errorCode = "";
        frames = 0;
        clock.quietMs = 0;
        pill.opacity = 0;
        disc.opacity = 0;
        disc.scale = 0.92;
        phase = "starting";
        enter.restart();
        if (testMode)
            testTimer.restart();
    }

    // The camera opens again (another device asked for in place): the spinner until a frame arrives.
    function restartCamera() {
        if (phase !== "starting" && phase !== "active")
            return;
        live.active = false;
        frames = 0;
        clock.quietMs = 0;
        phase = "starting";
        live.active = Qt.binding(() => bubble.liveWanted);
    }

    function frameArrived() {
        frames += 1;
        clock.quietMs = 0;
        if (phase === "starting")
            phase = "active";
    }

    // One tick of the stall timer (ms since the last): no frame at all, or frames that stopped,
    // fail the bubble rather than leave a frozen or empty circle.
    function stallTick(ms) {
        clock.quietMs += ms;
        const code = Bubble.stallCode(phase, clock.quietMs, stallStartMs, stallActiveMs);
        if (code !== "")
            fail(code);
    }

    function fail(code) {
        if (phase !== "starting" && phase !== "active")
            return;
        errorCode = Bubble.ERROR_CODES.indexOf(code) >= 0 ? code : "failed";
        phase = "error";                    // the camera is released here (liveWanted)
        enter.stop();
        failIn.restart();
        pillTimer.interval = Math.max(0, errorHoldMs);
        pillTimer.restart();
    }

    function hide() {
        pillTimer.stop();
        testTimer.stop();
        if (phase === "waiting" || phase === "hidden") {
            phase = "hidden";
            return;
        }
        if (phase !== "error")
            phase = "leaving";              // releases the camera now; the circle fades out
        enter.stop();
        failIn.stop();
        exit.restart();
    }

    function finishHide() {
        const code = phase === "error" ? errorCode : "";
        phase = "hidden";
        if (code !== "")
            bubble.failed(code);
    }

    ParallelAnimation {
        id: enter
        NumberAnimation { target: disc; property: "opacity"; to: 1; duration: Theme.durBase; easing.type: Theme.easeStandard }
        NumberAnimation {
            target: disc; property: "scale"; to: 1; duration: Theme.durSlow
            easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.easeEmphasized
        }
    }
    ParallelAnimation {
        id: failIn
        NumberAnimation { target: disc; property: "opacity"; to: 0; duration: Theme.durFast; easing.type: Theme.easeStandard }
        NumberAnimation { target: pill; property: "opacity"; to: 1; duration: Theme.durBase; easing.type: Theme.easeStandard }
    }
    ParallelAnimation {
        id: exit
        NumberAnimation { target: disc; property: "opacity"; to: 0; duration: Theme.durFast; easing.type: Theme.easeStandard }
        NumberAnimation { target: pill; property: "opacity"; to: 0; duration: Theme.durFast; easing.type: Theme.easeStandard }
        onFinished: bubble.finishHide()
    }
    Timer {
        id: pillTimer
        onTriggered: bubble.hide()
    }
    Timer {
        id: testTimer
        interval: Math.max(1, bubble.testStartMs)
        onTriggered: {
            if (bubble.testPhase === "starting")
                return;
            if (Bubble.ERROR_CODES.indexOf(bubble.testPhase) >= 0)
                bubble.fail(bubble.testPhase);
            else
                bubble.frameArrived();
        }
    }
    // The stall timer, while the camera runs (a pause, such as a locked session, starts the count
    // again). Its ticks are the clock: they stand still while the laptop sleeps, so a resume is
    // never a stall.
    Timer {
        id: stallTimer
        interval: 1000
        repeat: true
        running: bubble.cameraRunning
        onRunningChanged: bubble.clock.quietMs = 0
        onTriggered: bubble.stallTick(stallTimer.interval)
    }

    Item {
        id: disc
        objectName: "cameraBubbleDisc"
        x: bubble.frame.circleX
        y: bubble.frame.circleY
        width: bubble.diameter
        height: bubble.diameter
        opacity: 0
        visible: opacity > 0
        transformOrigin: bubble.frame.bottom ? (bubble.frame.right ? Item.BottomRight : Item.BottomLeft)
                                             : (bubble.frame.right ? Item.TopRight : Item.TopLeft)
        Accessible.role: Accessible.Graphic
        Accessible.name: bubble.phase === "starting" ? "Camera bubble, starting" : "Camera bubble"

        GooseShadow {
            id: shadow
            anchors.fill: parent
            radius: width / 2
            level: 2
        }
        ClippingRectangle {
            id: well
            anchors.fill: parent
            radius: width / 2
            color: Theme.sunken
            border.width: bubble.ringWidth
            border.color: Theme.accent

            Loader {
                id: live
                anchors.fill: parent
                active: bubble.liveWanted
                sourceComponent: liveComponent
            }
            Loader {
                anchors.fill: parent
                active: bubble.testMode
                sourceComponent: sampleComponent
            }
        }
        GooseSpinner {
            anchors.centerIn: parent
            size: Theme.iconLg
            color: Theme.textMuted
            visible: bubble.phase === "starting"
            running: visible
        }
    }

    Item {
        id: pill
        objectName: "cameraBubblePill"
        x: bubble.frame.pillX
        y: bubble.frame.pillY
        width: bubble.pillWidth
        height: Theme.controlLg
        opacity: 0
        visible: opacity > 0
        Accessible.role: Accessible.AlertMessage
        Accessible.name: "Camera unavailable" + (bubble.errorDetail !== "" ? ": " + bubble.errorDetail : "")

        GooseShadow {
            anchors.fill: parent
            radius: height / 2
            level: 2
        }
        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: Theme.overlay
            // The hairline over the opaque fill, as kit panels draw it.
            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                color: "transparent"
                border.width: Theme.hairline
                border.color: Theme.line
            }
        }
        GooseIcon {
            id: pillIcon
            x: Theme.s4
            anchors.verticalCenter: parent.verticalCenter
            name: "circle-alert"
            color: Theme.danger
            size: Theme.iconSm
            stroke: Theme.iconStroke
        }
        Text {
            id: pillTitle
            anchors.left: pillIcon.right
            anchors.leftMargin: Theme.s2
            anchors.verticalCenter: parent.verticalCenter
            text: "Camera unavailable"
            textFormat: Text.PlainText
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: Theme.fontSmall
            font.weight: Theme.weightMedium
        }
        FontMetrics {
            id: detailMetrics
            font: pillDetail.font
        }
        Text {
            id: pillDetail
            anchors.left: pillTitle.right
            anchors.leftMargin: Theme.s2
            anchors.verticalCenter: parent.verticalCenter
            visible: text !== ""
            text: bubble.errorDetail
            textFormat: Text.PlainText
            color: Theme.textMuted
            font.family: Theme.font
            font.pixelSize: Theme.fontSmall
        }
    }

    Component {
        id: liveComponent
        Item {
            id: liveRoot
            MediaDevices { id: devices }
            VideoOutput {
                id: video
                anchors.fill: parent
                fillMode: VideoOutput.PreserveAspectCrop
                mirrored: bubble.mirror
                // The well and its spinner until the first frame, then the picture fades in.
                opacity: bubble.phase === "active" ? 1 : 0
                Behavior on opacity {
                    enabled: Theme.motion
                    NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
                }
            }
            CaptureSession {
                camera: Camera {
                    id: camera
                    active: false
                    onErrorOccurred: (error, message) => bubble.fail(Bubble.errorCode(message))
                }
                videoOutput: video
            }
            Connections {
                target: video.videoSink
                function onVideoFrameChanged() { bubble.frameArrived(); }
            }
            Component.onCompleted: {
                const inputs = devices.videoInputs;
                const listed = [];
                for (let i = 0; i < inputs.length; ++i)
                    listed.push({id: Bubble.deviceId(inputs[i].id), description: inputs[i].description});
                const index = Bubble.findDevice(listed, bubble.devicePath, bubble.deviceLabel);
                if (index < 0) {
                    // Deferred: the Loader is still completing this item.
                    Qt.callLater(() => bubble.fail("missing"));
                    return;
                }
                const device = inputs[index];
                camera.cameraDevice = device;
                const formats = device.videoFormats;
                const offered = [];
                for (let j = 0; j < formats.length; ++j)
                    offered.push({width: formats[j].resolution.width, height: formats[j].resolution.height,
                                  maxFps: formats[j].maxFrameRate, pixelFormat: formats[j].pixelFormat});
                const chosen = Bubble.chooseFormat(offered, bubble.diameter * Screen.devicePixelRatio);
                if (chosen >= 0)
                    camera.cameraFormat = formats[chosen];
                camera.active = Qt.binding(() => bubble.cameraRunning);
            }
        }
    }

    Component {
        id: sampleComponent
        Item {
            // As the camera's picture: the well and its spinner until the "first frame".
            opacity: bubble.phase === "active" ? 1 : 0
            Behavior on opacity {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
            Image {
                anchors.fill: parent
                visible: bubble.sampleSource.toString() !== ""
                source: bubble.sampleSource
                fillMode: Image.PreserveAspectCrop
                mirror: bubble.mirror
                smooth: true
                asynchronous: false
            }
            // A drawn stand-in for a camera frame: a lit wall, a head and shoulders.
            Item {
                anchors.fill: parent
                visible: bubble.sampleSource.toString() === ""
                Rectangle {
                    anchors.fill: parent
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: Theme.mix(Theme.raised, Theme.textMuted, 0.32) }
                        GradientStop { position: 1.0; color: Theme.mix(Theme.surface, Theme.textMuted, 0.10) }
                    }
                }
                Rectangle {
                    width: parent.width
                    height: width
                    radius: width / 2
                    x: -width * 0.38
                    y: -height * 0.42
                    color: Theme.alpha(Theme.accentText, 0.12)
                }
                Rectangle {
                    width: parent.width * 0.92
                    height: parent.height * 0.56
                    radius: width / 2
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: parent.height * 0.70
                    color: Theme.control
                }
                Rectangle {
                    width: parent.width * 0.33
                    height: width * 1.16
                    radius: width / 2
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: parent.height * 0.25
                    color: Theme.controlPressed
                }
            }
        }
    }
}
