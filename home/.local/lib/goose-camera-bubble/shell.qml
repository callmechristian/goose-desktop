import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import "style"
import "Bubble.js" as Bubble

// The camera bubble (Super+Alt+W, the palette, the recording pill): a round camera view in a screen
// corner, above every window and click-through, so it shows in screen recordings and calls without
// getting in the way. Its own Quickshell instance, which desktop-webcam starts (uwsm-app --
// quickshell --no-duplicate --path <this file>), finds by this exact config path, steers over IPC
// (quickshell ipc --pid PID call cameraBubble ...) and ends with SIGKILL by pid.
// - The request: GOOSE_CAMERA_BUBBLE (JSON from desktop-webcam, nothing private: the camera's device
//   node and card name, the screen's name, a corner, a size, the recorded region) or the configure
//   IPC call with the same JSON.
// - IPC, target cameraBubble: status() (JSON: phase, error, token, the request, locked), configure(
//   request) ("ok" or "invalid": a new place applies at once, another camera opens in place) and
//   hide() (the camera stops at once and the circle fades out; desktop-webcam then ends the instance).
// - It answers desktop-webcam (detached, with the request's token, so a report from an instance that
//   was already replaced changes nothing): `_report CODE TOKEN` once it gave up (after the pill, or
//   when its screen went away) and `_follow TOKEN` when a screen recording starts, so desktop-webcam
//   moves it into the recorded region. As it starts, it runs `_watch PID TOKEN` with its own pid: a
//   watcher in its own scope that waits for this instance to end, so an end nobody asked for (a
//   crash, the Task Manager) still turns the camera bubble off for the dock.
// - While the session is locked (desktop-lock holds goose-lock/lock) the camera rests.
// - A deploy never reloads it (settings.watchFiles: false): a reload would reopen the camera in the
//   middle of a recording. The next show starts with the new files.
// Checks: GOOSE_CAMERA_BUBBLE_TEST (comma-separated words; any value means test mode: a still sample
// frame, never a camera): "starting" holds the spinner, an error code (busy, missing, ...) fails with
// it; GOOSE_CAMERA_BUBBLE_HELPER is the program that gets the reports in test mode (none otherwise);
// GOOSE_CAMERA_BUBBLE_SAMPLE is the frame (a drawn stand-in otherwise). tests/test_camera_bubble_ui.py
// swaps the PanelWindow block below for a plain Item (an X11 test server has no layer shell).
ShellRoot {
    id: root

    settings.watchFiles: false

    readonly property var testWords: (Quickshell.env("GOOSE_CAMERA_BUBBLE_TEST") || "").split(",").filter(word => word !== "")
    readonly property bool testMode: testWords.length > 0
    readonly property string testPhase: testWords.find(word => word === "starting" || Bubble.ERROR_CODES.indexOf(word) >= 0) || ""
    readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || ""
    readonly property string helper: testMode ? (Quickshell.env("GOOSE_CAMERA_BUBBLE_HELPER") || "")
                                              : "/home/xhr1s/.local/bin/desktop-webcam"
    property var request: null
    property bool watched: false
    property bool kitReady: false
    property bool locked: false
    property bool captureSeen: false
    property string followedRun: ""
    readonly property var targetScreen: {
        const wanted = request ? request.monitor : "";
        const screens = Quickshell.screens;
        for (let i = 0; i < screens.length; ++i) {
            if (screens[i].name === wanted)
                return screens[i];
        }
        return null;
    }
    readonly property bool cameraPhase: bubble.phase === "starting" || bubble.phase === "active"

    function configure(text) {
        const next = Bubble.parseRequest(text);
        if (!next)
            return "invalid";
        const previous = request;
        request = next;
        if (!watched && next.token !== "") {
            watched = true;
            tell("_watch", String(Quickshell.processId));
        }
        if (bubble.phase === "waiting")
            bubble.start();
        else if (!Bubble.sameCamera(previous, next))
            bubble.restartCamera();
        return "ok";
    }

    // Tell desktop-webcam (detached: it outlives this instance, which it may end).
    function tell(verb, code) {
        if (helper === "" || !request || request.token === "")
            return;
        Quickshell.execDetached(code !== "" ? [helper, verb, code, request.token] : [helper, verb, request.token]);
    }

    function snapshot() {
        const r = request;
        return {
            version: 1,
            phase: bubble.phase,
            error: bubble.errorCode,
            token: r ? r.token : "",
            kind: r ? r.kind : "",
            device: r ? r.device : "",
            label: r ? r.label : "",
            mirror: r ? r.mirror : false,
            monitor: r ? r.monitor : "",
            corner: r ? r.corner : "",
            size: r ? r.size : "",
            area: r ? r.area : null,
            screen: targetScreen ? targetScreen.name : "",
            in_area: bubble.place.inArea === true,
            locked: locked,
            test: testMode
        };
    }

    function captureChanged(text) {
        const run = Bubble.recordingRun(text);
        if (!captureSeen) {
            // The recording that runs as the bubble starts is the one desktop-webcam placed it for.
            captureSeen = true;
            followedRun = run;
            return;
        }
        if (run === "" || run === followedRun)
            return;
        followedRun = run;
        if (cameraPhase)
            tell("_follow", "");
    }

    // The interface size and motion setting, read before anything shows (the kit reads the same
    // files itself, in the background, which would leave the first frames at the defaults).
    FileView {
        id: uiFile
        path: GooseMetrics.source.path
        blockLoading: true
        printErrors: false
    }
    FileView {
        id: motionFile
        path: Theme.motionPreference.path
        blockLoading: true
        printErrors: false
    }

    Component.onCompleted: {
        GooseMetrics.apply(uiFile.text());
        const mode = motionFile.text().trim();
        Theme.motionMode = ["subtle", "reduced", "off"].indexOf(mode) >= 0 ? mode : "subtle";
        kitReady = true;
        const asked = Quickshell.env("GOOSE_CAMERA_BUBBLE") || "";
        if (asked !== "")
            configure(asked);
    }

    PanelWindow {
        id: window
        screen: root.targetScreen
        visible: root.kitReady && root.targetScreen !== null && bubble.presented
        anchors {
            top: bubble.frame.top
            bottom: bubble.frame.bottom
            left: bubble.frame.left
            right: bubble.frame.right
        }
        margins {
            top: bubble.frame.marginTop
            bottom: bubble.frame.marginBottom
            left: bubble.frame.marginLeft
            right: bubble.frame.marginRight
        }
        implicitWidth: bubble.frame.width
        implicitHeight: bubble.frame.height
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        exclusiveZone: 0
        WlrLayershell.namespace: "goose-camera-bubble"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        // Never in the way: every click goes to the window under it.
        mask: Region {}

        CameraBubble {
            id: bubble
            anchors.fill: parent
            testMode: root.testMode
            testPhase: root.testPhase
            sampleSource: root.testMode && (Quickshell.env("GOOSE_CAMERA_BUBBLE_SAMPLE") || "") !== ""
                          ? "file://" + Quickshell.env("GOOSE_CAMERA_BUBBLE_SAMPLE") : ""
            kind: root.request ? root.request.kind : "laptop"
            devicePath: root.request ? root.request.device : ""
            deviceLabel: root.request ? root.request.label : ""
            mirror: root.request ? root.request.mirror : true
            corner: root.request ? root.request.corner : "bl"
            size: root.request ? root.request.size : "m"
            area: root.request ? root.request.area : null
            screenWidth: root.targetScreen ? root.targetScreen.width : 0
            screenHeight: root.targetScreen ? root.targetScreen.height : 0
            paused: root.locked
            onScreen: root.targetScreen !== null
            onFailed: code => root.tell("_report", code)
        }
    }

    // Its screen went away (unplugged) and did not come back: hide, and let desktop-webcam say so.
    Timer {
        interval: 3000
        running: root.request !== null && root.targetScreen === null && root.cameraPhase
        onTriggered: {
            bubble.hide();
            root.tell("_report", "screen");
        }
    }

    // Locked by GoOSe: desktop-lock holds an exclusive flock on goose-lock/lock for as long as the
    // session is locked. A shared non-blocking probe fails (exit 1) only then; a missing file is
    // never created (the lock screen has not run since login).
    Process {
        id: lockProbe
        command: ["/bin/sh", "-c", "[ ! -e \"$1\" ] || exec /usr/bin/flock -n -s \"$1\" /usr/bin/true",
                  "goose-camera-bubble", root.runtimeDir + "/goose-lock/lock"]
        onExited: (exitCode, exitStatus) => root.locked = Bubble.lockedFromExit(exitCode)
    }
    Timer {
        interval: 2000
        repeat: true
        triggeredOnStart: true
        running: root.runtimeDir !== "" && root.cameraPhase
        onTriggered: if (!lockProbe.running) lockProbe.running = true
    }

    // A screen recording that starts while the bubble shows: desktop-webcam moves it into the region.
    FileView {
        path: root.helper !== "" && root.runtimeDir !== "" ? root.runtimeDir + "/desktop-capture/status.json" : ""
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: root.captureChanged(text())
        onLoadFailed: root.captureChanged("")
    }

    IpcHandler {
        target: "cameraBubble"
        function status(): string { return JSON.stringify(root.snapshot()); }
        function configure(request: string): string { return root.configure(request); }
        function hide(): void { bubble.hide(); }
    }
}
