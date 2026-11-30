import QtQuick
import QtTest
import "../../home/.local/lib/goose-camera-bubble/Bubble.js" as Bubble

// The camera bubble's logic (goose-camera-bubble/Bubble.js): the request desktop-webcam sends (what is
// kept, what is refused), where the circle sits (a screen corner clear of the dock and the recording
// badge, or a recorded region's corner), the layer window around it (anchors, margins, size, the
// circle's and the pill's places, the shadow's room), the camera and format it opens, and the words
// of its pill. The QML around it (the window, the camera) needs Quickshell and QtMultimedia, so
// everything it decides lives in the .js file.
TestCase {
    name: "CameraBubble"

    // Sample clearances (the bubble passes the dock's and the badge's at the interface size).
    readonly property var clear: ({side: 24, top: 70, bottom: 78, inner: 16})
    // GooseShadow level 2's reach at 100%.
    readonly property var room: ({side: 20, top: 14, bottom: 26})

    function request(over) {
        return JSON.stringify(Object.assign({version: 1, kind: "laptop", device: "/dev/video0",
                                             label: "USB2.0 HD UVC WebCam: USB2.0 HD", mirror: true,
                                             monitor: "HDMI-A-1", corner: "br", size: "m", area: null,
                                             token: "0123456789abcdef0123456789abcdef"}, over || {}));
    }

    // ---- The request

    function test_a_request_is_read_and_kept_plain() {
        compare(Bubble.parseRequest(request()), {kind: "laptop", device: "/dev/video0", label: "USB2.0 HD UVC WebCam: USB2.0 HD",
                                                 mirror: true, monitor: "HDMI-A-1", corner: "br", size: "m", area: null,
                                                 token: "0123456789abcdef0123456789abcdef"});
        const phone = Bubble.parseRequest(request({kind: "phone", device: "/dev/video10", label: "Phone camera", mirror: false,
                                                   corner: "tl", size: "l", area: [10, 20.4, 800, 600]}));
        compare([phone.kind, phone.device, phone.label, phone.mirror, phone.corner, phone.size], ["phone", "/dev/video10", "Phone camera", false, "tl", "l"]);
        compare(phone.area, [10, 20, 800, 600]);
    }
    function test_what_a_request_cannot_be() {
        const bad = ["", "nonsense", "[]", "null", "42", request({version: 2}), request({kind: "tablet"}),
                     request({device: "/dev/sda"}), request({device: "/dev/video0/../sda"}), request({device: 7}),
                     request({monitor: ""}), request({monitor: "HDMI A 1"}), request({monitor: "x".repeat(65)})];
        for (const text of bad)
            compare(Bubble.parseRequest(text), null, text.slice(0, 60));
    }
    function test_missing_or_odd_details_fall_back() {
        const r = Bubble.parseRequest(request({corner: "middle", size: "xl", mirror: "yes", token: "short", area: [1, 2, 3]}));
        compare([r.corner, r.size, r.mirror, r.token, r.area], ["bl", "m", true, "", null]);
        for (const area of [[0, 0, 0, 10], [0, 0, 10, -1], [0, 0, "10", 10], [0, 0, Infinity, 10], [0, 0, 1e9, 10], "0,0,10,10"])
            compare(Bubble.parseRequest(request({area: area})).area, null, JSON.stringify(area));
        compare(Bubble.parseRequest(request({mirror: false})).mirror, false);
    }
    function test_the_card_name_is_plain_bounded_text() {
        const r = Bubble.parseRequest(request({label: "Cam\u0007era\u202e name" + "x".repeat(300)}));
        compare(r.label.indexOf("\u0007"), -1);
        compare(r.label.indexOf("\u202e"), -1);
        compare(r.label.slice(0, 11), "Camera name");
        compare(r.label.length, 120);
        compare(Bubble.parseRequest(request({label: 5})).label, "");
    }
    function test_same_camera_ignores_the_place() {
        const a = Bubble.parseRequest(request());
        verify(Bubble.sameCamera(a, Bubble.parseRequest(request({corner: "tl", size: "s", monitor: "eDP-1", area: [0, 0, 500, 500]}))));
        verify(!Bubble.sameCamera(a, Bubble.parseRequest(request({device: "/dev/video2"}))));
        verify(!Bubble.sameCamera(a, Bubble.parseRequest(request({mirror: false}))));
        verify(!Bubble.sameCamera(a, Bubble.parseRequest(request({kind: "phone"}))));
        verify(!Bubble.sameCamera(null, a));
    }

    // ---- Sizes and places

    function test_sizes() {
        compare([Bubble.diameterBase("s"), Bubble.diameterBase("m"), Bubble.diameterBase("l"), Bubble.diameterBase("xl")],
                [160, 220, 300, 220]);
    }
    function test_anchors_per_corner() {
        compare(Bubble.anchorsFor("br"), {top: false, bottom: true, left: false, right: true});
        compare(Bubble.anchorsFor("bl"), {top: false, bottom: true, left: true, right: false});
        compare(Bubble.anchorsFor("tr"), {top: true, bottom: false, left: false, right: true});
        compare(Bubble.anchorsFor("tl"), {top: true, bottom: false, left: true, right: false});
        compare(Bubble.anchorsFor("??"), Bubble.anchorsFor("bl"), "unknown: bottom left, the default");
    }
    function test_screen_corners_keep_clear_of_the_dock_and_the_badge() {
        for (const corner of ["br", "bl"])
            compare(Bubble.placement(2560, 1440, null, corner, 220, clear), {h: 24, v: 78, inArea: false});
        for (const corner of ["tr", "tl"])
            compare(Bubble.placement(2560, 1440, null, corner, 220, clear), {h: 24, v: 70, inArea: false});
    }
    function test_a_recorded_region_gets_the_bubble_in_its_corner() {
        // A region in the middle of a 2560x1440 screen: one step in from each of its edges.
        const area = [600, 300, 1200, 800];
        compare(Bubble.placement(2560, 1440, area, "br", 220, clear), {h: 2560 - 1800 + 16, v: 1440 - 1100 + 16, inArea: true});
        compare(Bubble.placement(2560, 1440, area, "tl", 220, clear), {h: 616, v: 316, inArea: true});
        // A region against the screen's bottom right corner keeps the screen's clearances.
        compare(Bubble.placement(2560, 1440, [1000, 600, 1560, 840], "br", 220, clear), {h: 24, v: 78, inArea: true});
        // Against the top left: the badge's clearance at the top, one step in at the side.
        compare(Bubble.placement(2560, 1440, [0, 0, 900, 900], "tl", 220, clear), {h: 24, v: 70, inArea: true});
    }
    function test_a_region_too_small_leaves_the_bubble_in_the_screen_corner() {
        compare(Bubble.placement(2560, 1440, [600, 300, 240, 240], "br", 220, clear), {h: 24, v: 78, inArea: false});
        // Tall enough, but the dock clearance pushes the circle out of a region that ends low on the screen.
        compare(Bubble.placement(1920, 1080, [0, 900, 1920, 180], "bl", 160, clear), {h: 24, v: 78, inArea: false});
        // No screen size yet: the corner.
        compare(Bubble.placement(0, 0, [0, 0, 500, 500], "br", 220, clear), {h: 24, v: 78, inArea: false});
    }
    function test_the_layer_window_around_the_circle() {
        // Bottom right, margins larger than the shadow's room: the window sits that much closer to the edges.
        let f = Bubble.frame("br", {h: 24, v: 78}, 220, 180, 200, 40, room);
        compare([f.right, f.bottom, f.left, f.top], [true, true, false, false]);
        compare([f.marginRight, f.marginBottom, f.marginLeft, f.marginTop], [4, 52, 0, 0]);
        compare([f.width, f.height], [20 + 220 + 20, 14 + 220 + 26]);
        compare([f.circleX, f.circleY], [20, 14]);
        // The pill takes the circle's outer corner: its right edge and its bottom.
        compare([f.pillX, f.pillY], [20 + 220 - 180, 14 + 220 - 40]);
        // Top left with a pill (or its longest message) wider than the circle: the window keeps room for it.
        f = Bubble.frame("tl", {h: 24, v: 70}, 160, 190, 230, 40, room);
        compare([f.marginLeft, f.marginTop, f.marginRight, f.marginBottom], [4, 56, 0, 0]);
        compare([f.width, f.height], [20 + 230 + 20, 14 + 160 + 26]);
        compare([f.circleX, f.circleY, f.pillX, f.pillY], [20, 14, 20, 14]);
        // The same window whatever the pill says.
        compare(Bubble.frame("tl", {h: 24, v: 70}, 160, 120, 230, 40, room).width, f.width);
        // Bottom right with room for a long message: the circle and the pill stay on the right edge.
        f = Bubble.frame("br", {h: 24, v: 78}, 160, 190, 230, 40, room);
        compare([f.width, f.circleX, f.pillX], [270, 270 - 20 - 160, 270 - 20 - 190]);
        // Bottom left: the circle on the left, the extra width on the right.
        f = Bubble.frame("bl", {h: 24, v: 78}, 160, 230, 230, 40, room);
        compare([f.circleX, f.pillX, f.width], [20, 20, 270]);
        // Closer to an edge than the shadow reaches: the window touches the edge, the circle keeps its place.
        f = Bubble.frame("tr", {h: 8, v: 6}, 220, 100, 100, 40, room);
        compare([f.marginRight, f.marginTop], [0, 0]);
        compare([f.width - f.circleX - 220, f.circleY], [8, 6]);
    }

    // ---- The camera

    function test_device_ids_as_text() {
        compare(Bubble.deviceId("/dev/video0"), "/dev/video0");
        compare(Bubble.deviceId({toString: () => "/dev/video2"}), "/dev/video2");
        compare(Bubble.deviceId(null), "");
        compare(Bubble.deviceId(undefined), "");
    }
    function test_the_camera_by_path_then_by_card_name() {
        const inputs = [{id: "/dev/video0", description: "USB2.0 HD UVC WebCam: USB2.0 HD"},
                        {id: "/dev/video10", description: "Phone camera"}];
        compare(Bubble.findDevice(inputs, "/dev/video10", "Phone camera"), 1);
        compare(Bubble.findDevice(inputs, "/dev/video0", "Phone camera"), 0, "the path wins");
        compare(Bubble.findDevice(inputs, "/dev/video4", "Phone camera"), 1, "renumbered: the card name finds it");
        compare(Bubble.findDevice(inputs, "/dev/video4", ""), -1);
        compare(Bubble.findDevice([], "/dev/video0", "x"), -1);
    }
    function test_the_format_it_opens() {
        // The laptop's Sonix UVC camera as Qt lists it (MJPEG = 29, YUYV = 17).
        const sonix = [[1280, 720, 30, 29], [800, 600, 30, 29], [640, 480, 30, 29], [352, 288, 30, 29], [320, 240, 30, 29],
                       [176, 144, 30, 29], [160, 120, 30, 29], [640, 480, 30, 17], [1280, 720, 10, 17], [800, 600, 20, 17],
                       [352, 288, 30, 17], [320, 240, 30, 17], [176, 144, 30, 17], [160, 120, 30, 17]]
            .map(f => ({width: f[0], height: f[1], maxFps: f[2], pixelFormat: f[3]}));
        compare(Bubble.chooseFormat(sonix, 220), 7, "640x480 YUYV at 30 fps");
        compare(Bubble.chooseFormat(sonix, 480), 7, "still enough for the largest bubble at 160%");
        compare(Bubble.chooseFormat(sonix, 600), 1, "a HiDPI bubble needs more: 800x600 MJPEG, the smallest at 30 fps");
        compare(Bubble.chooseFormat(sonix, 4000), 0, "nothing is big enough: the largest smooth one");
        // The phone's loopback offers what scrcpy sends.
        compare(Bubble.chooseFormat([{width: 1280, height: 720, maxFps: 30, pixelFormat: 13}], 220), 0);
        // Slow cameras: the fastest.
        compare(Bubble.chooseFormat([{width: 640, height: 480, maxFps: 5, pixelFormat: 17},
                                     {width: 1280, height: 720, maxFps: 10, pixelFormat: 17}], 220), 1);
        compare(Bubble.chooseFormat([], 220), -1);
        compare(Bubble.chooseFormat([{width: 0, height: 0, maxFps: 30}, {width: NaN, height: 5, maxFps: 30}], 220), -1);
    }

    // ---- Words and signals

    function test_camera_errors_as_codes_and_words() {
        compare(Bubble.errorCode("Failed to open the camera: Device or resource busy"), "busy");
        compare(Bubble.errorCode("The camera is in use"), "busy");
        compare(Bubble.errorCode("Unsupported format"), "failed");
        compare(Bubble.errorCode(undefined), "failed");
        compare(Bubble.errorDetail("missing", "laptop"), "No camera found");
        compare(Bubble.errorDetail("missing", "phone"), "Phone camera is off");
        compare(Bubble.errorDetail("busy", "laptop"), "In use by another app");
        compare(Bubble.errorDetail("failed", "laptop"), "It didn't start");
        compare(Bubble.errorDetail("stalled", "phone"), "No picture");
        compare(Bubble.errorDetail("lost", "phone"), "The picture stopped");
        compare(Bubble.errorDetail("", "laptop"), "");
        for (const code of Bubble.ERROR_CODES)
            verify(["missing", "busy", "failed", "stalled", "lost", "screen"].indexOf(code) >= 0);
    }
    function test_how_long_a_quiet_camera_may_be() {
        // Counted in the stall timer's ticks: 8 s without a first frame, 6 s without the next.
        compare(Bubble.stallCode("starting", 7000, 8000, 6000), "");
        compare(Bubble.stallCode("starting", 8000, 8000, 6000), "stalled");
        compare(Bubble.stallCode("active", 5000, 8000, 6000), "");
        compare(Bubble.stallCode("active", 6000, 8000, 6000), "lost");
        for (const phase of ["waiting", "error", "leaving", "hidden"])
            compare(Bubble.stallCode(phase, 1e9, 8000, 6000), "", phase);
    }
    function test_the_lock_probe_and_the_recording_it_follows() {
        verify(Bubble.lockedFromExit(1));
        verify(!Bubble.lockedFromExit(0));
        verify(!Bubble.lockedFromExit(66));
        const run = "a".repeat(32);
        compare(Bubble.recordingRun(JSON.stringify({recording: true, phase: "recording", run_id: run})), run);
        compare(Bubble.recordingRun(JSON.stringify({recording: true, phase: "starting", run_id: run})), run);
        compare(Bubble.recordingRun(JSON.stringify({recording: true, run_id: run})), run, "an older status without a phase");
        compare(Bubble.recordingRun(JSON.stringify({recording: false, phase: "finished", run_id: run})), "");
        compare(Bubble.recordingRun(JSON.stringify({recording: true, phase: "stopping", run_id: run})), "");
        compare(Bubble.recordingRun(JSON.stringify({recording: true, phase: "recording", run_id: "x"})), "");
        compare(Bubble.recordingRun("{"), "");
        compare(Bubble.recordingRun(""), "");
    }
}
