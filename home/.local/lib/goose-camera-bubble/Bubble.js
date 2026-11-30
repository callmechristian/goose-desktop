.pragma library

// The camera bubble's decisions, kept out of the QML so tests/qml/tst_camera_bubble.qml can check
// them without a camera, a compositor or Quickshell: what desktop-webcam asked for (the request),
// where the circle sits on its screen, how big its layer window is, which camera and format it
// opens, and the words its "Camera unavailable" pill uses.

var KINDS = ["laptop", "phone"];
var CORNERS = ["bl", "br", "tl", "tr"];
// Diameters at 100% interface size; the bubble scales them with GooseMetrics.px.
var SIZES = {s: 160, m: 220, l: 300};
// What the bubble reports to desktop-webcam when it gives up (desktop-webcam _report CODE).
var ERROR_CODES = ["missing", "busy", "failed", "stalled", "lost", "screen"];
// A frame at least this tall is sharp in the largest bubble (300 px at 160% is 480).
var MIN_SHORT_SIDE = 480;
// QVideoFrameFormat pixel formats, the ones a UVC camera offers: YUYV needs no decoding, MJPEG does.
var FORMAT_YUYV = 17;
var FORMAT_JPEG = 29;

function diameterBase(size) {
    return SIZES.hasOwnProperty(size) ? SIZES[size] : SIZES.m;
}

function plainText(value, limit) {
    if (typeof value !== "string")
        return "";
    // Control, bidi and separator characters out; one line, bounded.
    var out = value.replace(/[\u0000-\u001f\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069\u2028\u2029]/g, "");
    return out.length > limit ? out.slice(0, limit) : out;
}

// [x, y, width, height] in the screen's own logical pixels, or null.
function parseArea(value) {
    if (!Array.isArray(value) || value.length !== 4)
        return null;
    for (var i = 0; i < 4; ++i) {
        if (typeof value[i] !== "number" || !isFinite(value[i]) || Math.abs(value[i]) > 100000)
            return null;
    }
    if (value[2] < 1 || value[3] < 1)
        return null;
    return [Math.round(value[0]), Math.round(value[1]), Math.round(value[2]), Math.round(value[3])];
}

// The request desktop-webcam passes (GOOSE_CAMERA_BUBBLE, or the configure IPC call) as a plain,
// checked object, or null when it is not one: then the bubble shows nothing.
function parseRequest(text) {
    var data;
    try {
        data = JSON.parse(text);
    } catch (error) {
        return null;
    }
    if (!data || typeof data !== "object" || Array.isArray(data) || data.version !== 1)
        return null;
    if (KINDS.indexOf(data.kind) < 0)
        return null;
    if (typeof data.device !== "string" || !/^\/dev\/video[0-9]{1,3}$/.test(data.device))
        return null;
    if (typeof data.monitor !== "string" || !/^[A-Za-z0-9._-]{1,64}$/.test(data.monitor))
        return null;
    return {
        kind: data.kind,
        device: data.device,
        label: plainText(data.label, 120),
        mirror: data.mirror !== false,
        monitor: data.monitor,
        corner: CORNERS.indexOf(data.corner) >= 0 ? data.corner : "bl",
        size: SIZES.hasOwnProperty(data.size) ? data.size : "m",
        area: parseArea(data.area),
        token: typeof data.token === "string" && /^[0-9a-f]{16,64}$/.test(data.token) ? data.token : ""
    };
}

// Whether two requests open the same camera the same way (only the placement differs).
function sameCamera(a, b) {
    return !!a && !!b && a.kind === b.kind && a.device === b.device && a.label === b.label && a.mirror === b.mirror;
}

function anchorsFor(corner) {
    var c = CORNERS.indexOf(corner) >= 0 ? corner : "bl";
    return {top: c[0] === "t", bottom: c[0] === "b", left: c[1] === "l", right: c[1] === "r"};
}

// Where the circle sits: its distance from the screen edges of its corner, {h, v, inArea}.
// clear = {side, top, bottom, inner}: the screen-corner margins (bottom keeps it above the dock, top
// below the recording badge) and the inset inside a recorded region. With an area (the region a
// recording captures, in the screen's coordinates) the circle goes into that region's corner, so it
// is in the video; when it doesn't fit there, it stays in the screen's corner.
function placement(screenWidth, screenHeight, area, corner, diameter, clear) {
    var a = anchorsFor(corner);
    var screenMargin = {h: clear.side, v: a.bottom ? clear.bottom : clear.top, inArea: false};
    if (!area || !(screenWidth > 0) || !(screenHeight > 0))
        return screenMargin;
    var x = area[0], y = area[1], w = area[2], h = area[3];
    var fromRight = screenWidth - (x + w);
    var fromBottom = screenHeight - (y + h);
    var mh = Math.max(clear.side, (a.right ? fromRight : x) + clear.inner);
    var mv = Math.max(a.bottom ? clear.bottom : clear.top, (a.bottom ? fromBottom : y) + clear.inner);
    var left = a.right ? screenWidth - mh - diameter : mh;
    var top = a.bottom ? screenHeight - mv - diameter : mv;
    // It fits when the circle keeps a step from every edge of the region (and stays on the screen).
    var inside = left >= x + clear.inner && left + diameter <= x + w - clear.inner
        && top >= y + clear.inner && top + diameter <= y + h - clear.inner
        && left >= 0 && top >= 0 && left + diameter <= screenWidth && top + diameter <= screenHeight;
    return inside ? {h: mh, v: mv, inArea: true} : screenMargin;
}

// The layer window around the circle: its anchors, its margins from the screen edges, its size
// and where the circle and the error pill sit in it. room = {side, top, bottom} is the space the
// circle's shadow paints outside it; where the circle sits closer to a screen edge than its shadow
// reaches, the window touches that edge and the shadow is cut there. The window is as wide as the
// circle or the widest pill (pillRoom: with its longest message), so a pill never resizes it.
function frame(corner, place, diameter, pillWidth, pillRoom, pillHeight, room) {
    var a = anchorsFor(corner);
    var content = Math.max(diameter, pillWidth, pillRoom);
    var marginH = Math.max(0, place.h - room.side);
    var near = place.h - marginH;                     // the room on the anchored side
    var padLeft = a.right ? room.side : near;
    var padRight = a.right ? near : room.side;
    var width = padLeft + content + padRight;
    var vRoom = a.bottom ? room.bottom : room.top;
    var marginV = Math.max(0, place.v - vRoom);
    var nearV = place.v - marginV;
    var padTop = a.bottom ? room.top : nearV;
    var padBottom = a.bottom ? nearV : room.bottom;
    var height = padTop + diameter + padBottom;
    var circleX = a.right ? width - padRight - diameter : padLeft;
    var pillX = a.right ? width - padRight - pillWidth : padLeft;
    // The pill takes the circle's place: on its outer edge, the one nearest the screen's.
    var pillY = a.bottom ? padTop + diameter - pillHeight : padTop;
    return {
        top: a.top, bottom: a.bottom, left: a.left, right: a.right,
        marginTop: a.top ? marginV : 0, marginBottom: a.bottom ? marginV : 0,
        marginLeft: a.left ? marginH : 0, marginRight: a.right ? marginH : 0,
        width: width, height: height,
        circleX: circleX, circleY: padTop,
        pillX: pillX, pillY: pillY
    };
}

// The id Qt gives a camera device (a byte array: QML shows it as an ArrayBuffer whose String() is the
// path, "/dev/video0") as text.
function deviceId(id) {
    if (typeof id === "string")
        return id;
    if (id === null || id === undefined)
        return "";
    try {
        return String(id);
    } catch (error) {
        return "";
    }
}

// inputs: [{id, description}] (MediaDevices.videoInputs as text). The camera at `path`, else the
// one named `label` (the V4L2 card name, such as "Phone camera"); -1 when there is none.
function findDevice(inputs, path, label) {
    var i;
    for (i = 0; i < inputs.length; ++i) {
        if (deviceId(inputs[i].id) === path)
            return i;
    }
    if (label) {
        for (i = 0; i < inputs.length; ++i) {
            if (inputs[i].description === label)
                return i;
        }
    }
    return -1;
}

function lessKey(a, b) {
    for (var i = 0; i < a.length; ++i) {
        if (a[i] !== b[i])
            return a[i] < b[i];
    }
    return false;
}

// formats: [{width, height, maxFps, pixelFormat}]. The format to open, as an index (-1: leave the
// camera's own default). A smooth rate first (24 fps and up; among slower ones the fastest), then a
// frame whose short side is at least minShort (never less than 480: the largest bubble at 160%):
// 640x480 when that is enough (a laptop UVC camera has it at 30 fps), else the smallest that is;
// when none is, the largest. Between equal sizes YUYV wins (nothing to decode), then MJPEG, then
// the faster rate.
function chooseFormat(formats, minShort) {
    var best = -1, bestKey = null;
    var need = Math.max(MIN_SHORT_SIDE, Math.ceil(minShort || 0));
    for (var i = 0; i < formats.length; ++i) {
        var f = formats[i];
        var w = Number(f.width), h = Number(f.height), fps = Number(f.maxFps);
        if (!(w > 0 && h > 0 && isFinite(w) && isFinite(h)))
            continue;
        if (!isFinite(fps) || fps < 0)
            fps = 0;
        var smooth = fps >= 24;
        var big = Math.min(w, h) >= need;
        var key = [smooth ? 0 : 1,
                   smooth ? 0 : -fps,
                   big ? 0 : 1,
                   big && w === 640 && h === 480 ? 0 : 1,
                   big ? w * h : -(w * h),
                   f.pixelFormat === FORMAT_YUYV ? 0 : f.pixelFormat === FORMAT_JPEG ? 1 : 2,
                   -fps];
        if (bestKey === null || lessKey(key, bestKey)) {
            best = i;
            bestKey = key;
        }
    }
    return best;
}

// The stall timer's verdict after quietMs without a frame: "stalled" when a camera that is starting
// has sent none for startMs, "lost" when a running one has stopped for activeMs, else "". quietMs is
// counted in the timer's own ticks, never from wall-clock times: Qt's timers stand still while the
// laptop sleeps, where a wall clock jumps by the whole sleep (and a clock change moves it too).
function stallCode(phase, quietMs, startMs, activeMs) {
    if (phase === "starting" && quietMs >= startMs)
        return "stalled";
    if (phase === "active" && quietMs >= activeMs)
        return "lost";
    return "";
}

// Qt's camera error text, as one of the codes desktop-webcam words for people.
function errorCode(message) {
    return /busy|in use|resource/i.test(String(message || "")) ? "busy" : "failed";
}

// The pill's second line, after "Camera unavailable".
function errorDetail(code, kind) {
    switch (code) {
    case "missing":
        return kind === "phone" ? "Phone camera is off" : "No camera found";
    case "busy":
        return "In use by another app";
    case "failed":
        return "It didn't start";
    case "stalled":
        return "No picture";
    case "lost":
        return "The picture stopped";
    default:
        return "";
    }
}

// What the session's lock probe means: flock(1) answers 1 while desktop-lock holds the lock file.
function lockedFromExit(code) {
    return code === 1;
}

// desktop-capture's status.json: the run id of a recording that is starting or running, else "".
function recordingRun(text) {
    var data;
    try {
        data = JSON.parse(text);
    } catch (error) {
        return "";
    }
    if (!data || typeof data !== "object" || data.recording !== true)
        return "";
    if (data.phase !== undefined && data.phase !== "starting" && data.phase !== "recording")
        return "";
    return typeof data.run_id === "string" && /^[0-9a-f]{32}$/.test(data.run_id) ? data.run_id : "";
}
