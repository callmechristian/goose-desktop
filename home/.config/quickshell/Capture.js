.pragma library

// What the dock decides about capture beyond the recording itself, with no Quickshell and no kit in it, so
// tests/qml/tst_capture.qml runs it as it is. DesktopUtilitiesModel keeps the state, DesktopUtilities and
// SystemFeedback draw it.
//
//   replay    desktop-capture's instant replay state ($XDG_RUNTIME_DIR/desktop-capture/replay.json), read
//             strictly: what the dock needs, nothing else (never the saved file's path)
//   chip      the dock's split pill while the buffer runs: danger, as every capture of the screen is
//             (warning while its state can't be read); the chip saves, its stop turns it off
//   tile      the Desktop tools' Instant replay tile: its status line, tone and hint
//   webcam    desktop-webcam's state ($XDG_RUNTIME_DIR/desktop-webcam/status.json): whether the bubble shows
//   feedback  the on-screen indicator's capture kinds: what instant replay and the recording keys did, said
//             where a fullscreen game hides banners and the dock
//
// Lengths are worded by the caller's `duration` (GooseStyle.duration), so they read as everywhere else.

var PHASES = ["starting", "buffering", "paused", "stopping", "stopped", "failed"];
var AUDIO = ["desktop", "desktop_microphone", "none"];
var MONITOR = /^[A-Za-z0-9_.:-]{1,64}$/;
var FEEDBACK_KINDS = ["replay", "replay-on", "replay-on-mic", "replay-off", "replay-failed", "replay-start-failed",
                      "recording", "recording-saved", "recording-failed"];

function plain(value, limit) {
    return typeof value === "string" ? value.replace(/[\u0000-\u001f\u007f\u2028\u2029]/g, " ").slice(0, limit) : "";
}

function idleReplay() {
    return {available: true, active: false, phase: "stopped", seconds: 30, target: "", saving: false,
            pausedReason: "", error: "", bufferSince: 0, microphone: false};
}

// The state as read; throws on anything that is not desktop-capture's.
function parseReplay(line) {
    if (typeof line !== "string" || line.length > 16384)
        throw new Error("Invalid replay state size");
    var value = JSON.parse(line);
    if (!value || typeof value !== "object" || Array.isArray(value) || value.version !== 1)
        throw new Error("Invalid replay state");
    if (typeof value.active !== "boolean" || PHASES.indexOf(value.phase) < 0)
        throw new Error("Invalid replay phase");
    var seconds = value.seconds === undefined && !value.active ? 30 : value.seconds;
    if (typeof seconds !== "number" || !Number.isInteger(seconds) || seconds < 2 || seconds > 86400)
        throw new Error("Invalid replay length");
    var target = value.target === undefined && !value.active ? "" : value.target;
    if (typeof target !== "string" || (value.active && !MONITOR.test(target)) || target.length > 64)
        throw new Error("Invalid replay screen");
    if (value.saving !== undefined && typeof value.saving !== "boolean")
        throw new Error("Invalid replay saving flag");
    var since = value.buffer_since;
    if (since !== undefined && since !== null && (typeof since !== "number" || !Number.isFinite(since)))
        throw new Error("Invalid replay buffer start");
    var reason = value.paused_reason;
    if (reason !== undefined && reason !== null && reason !== "lock" && reason !== "sleep")
        throw new Error("Invalid replay pause");
    if (value.audio !== undefined && AUDIO.indexOf(value.audio) < 0)
        throw new Error("Invalid replay audio");
    return {available: true, active: value.active, phase: value.phase, seconds: seconds, target: target,
            saving: value.saving === true, pausedReason: reason || "", error: plain(value.error, 180),
            bufferSince: typeof since === "number" ? since : 0, microphone: value.audio === "desktop_microphone"};
}

// An unreadable state: a buffer that was running stays shown (a reminder, in the warning tone) until a state
// says it stopped; one that was off stays off (a missing file is the usual state before the first use).
function unavailableReplay(previous) {
    if (!previous || previous.active !== true)
        return idleReplay();
    return {available: false, active: true, phase: previous.phase, seconds: previous.seconds, target: previous.target,
            saving: false, pausedReason: previous.pausedReason, error: "", bufferSince: previous.bufferSince,
            microphone: previous.microphone === true};
}

function replayTone(replay) {
    return replay.available ? "danger" : "warning";
}

// What it keeps, in words: "Last 30 s of HDMI-A-1".
function keeps(replay, duration) {
    return "Last " + duration(replay.seconds) + (replay.target ? " of " + replay.target : "");
}

function replayChip(replay, duration) {
    var tone = replayTone(replay);
    var label = replay.saving ? "Saving" : "Replay";
    var hint;
    if (!replay.available)
        hint = "Instant replay, status unavailable · Click to save · Right-click for options";
    else if (replay.phase === "paused")
        hint = "Instant replay paused " + (replay.pausedReason === "sleep" ? "for sleep" : "while the screen is locked")
            + " · Right-click for options";
    else if (replay.phase === "starting" || replay.phase === "stopping")
        hint = "Instant replay " + (replay.phase === "starting" ? "starting" : "turning off") + " · " + keeps(replay, duration);
    else if (replay.saving)
        hint = "Saving the replay · " + keeps(replay, duration);
    else
        hint = "Instant replay on · " + keeps(replay, duration) + " · Click or Alt+F10 to save · Right-click for options";
    // The microphone is part of the buffer when the replay was started with it: said on the chip too.
    if (replay.microphone)
        hint += " · Microphone included";
    return {label: label, tone: tone, hint: hint, icon: replay.microphone ? "mic" : "rotate-ccw-clock"};
}

// The tile while its switch waits for the state (pending, toward pendingOn), else what the state says.
function replayTile(replay, duration, pending, pendingOn) {
    if (pending)
        return {status: pendingOn ? "Starting" : "Turning off", tone: pendingOn ? "danger" : "",
                hint: pendingOn ? "Turning instant replay on" : "Turning instant replay off"};
    if (replay.active) {
        // (one word when its state can't be read, as the other tiles say it; the hint says why)
        if (!replay.available)
            return {status: "Unavailable", tone: replayTone(replay),
                    hint: "Instant replay status unavailable · Turn it off · Super+Alt+R"};
        var status = replay.phase === "paused" ? "Paused"
            : replay.phase === "starting" ? "Starting"
            : replay.saving ? "Saving"
            : "On · " + duration(replay.seconds);
        return {status: status, tone: replayTone(replay),
                hint: "Turn instant replay off · Super+Alt+R · " + keeps(replay, duration) + " in memory"
                    + (replay.microphone ? " · Microphone included" : "")};
    }
    if (replay.phase === "failed" && replay.error.length > 0)
        return {status: "Failed, retry", tone: "",
                hint: "Instant replay stopped: " + replay.error + " · Turn it on again · Super+Alt+R"};
    return {status: "Off", tone: "",
            hint: "Keep the last " + duration(replay.seconds) + " of the screen in memory, ready to save · Super+Alt+R"};
}

// desktop-webcam's state: whether the camera bubble shows. Throws on anything else.
function parseWebcam(line) {
    if (typeof line !== "string" || line.length > 8192)
        throw new Error("Invalid camera state size");
    var value = JSON.parse(line);
    if (!value || typeof value !== "object" || Array.isArray(value) || value.version !== 1 || typeof value.visible !== "boolean")
        throw new Error("Invalid camera state");
    return value.visible;
}

function webcamHint(visible) {
    return visible ? "Camera bubble on · Hide it" : "Show the camera bubble";
}

// The on-screen indicator's capture kinds: {label, value text, icon, tone}; null for the level kinds. `value` is
// a length in seconds for "replay" (what was saved) and "replay-on" / "replay-on-mic" (what it keeps).
function feedback(kind, value, duration) {
    if (kind === "replay")
        return {label: "Replay saved", value: duration(value), icon: "rotate-ccw-clock", tone: ""};
    if (kind === "replay-on")
        return {label: "Instant replay on", value: value > 0 ? "Last " + duration(value) : "", icon: "rotate-ccw-clock",
                tone: ""};
    // With the microphone in the buffer: privacy-live like a recording, so the mic glyph and the danger tone.
    if (kind === "replay-on-mic")
        return {label: "Instant replay on, microphone included", value: value > 0 ? "Last " + duration(value) : "",
                icon: "mic", tone: "danger"};
    if (kind === "replay-off")
        return {label: "Instant replay is off", value: "Super+Alt+R", icon: "rotate-ccw-clock", tone: "muted"};
    if (kind === "replay-failed")
        return {label: "Couldn't save the replay", value: "", icon: "circle-alert", tone: "danger"};
    if (kind === "replay-start-failed")
        return {label: "Couldn't start instant replay", value: "", icon: "circle-alert", tone: "danger"};
    // A recording is privacy-live: its start is in the danger tone, as the dock's recording pill is.
    if (kind === "recording")
        return {label: "Recording", value: "", icon: "video", tone: "danger"};
    if (kind === "recording-saved")
        return {label: "Recording saved", value: "", icon: "video", tone: ""};
    if (kind === "recording-failed")
        return {label: "Couldn't start recording", value: "", icon: "circle-alert", tone: "danger"};
    return null;
}

function isFeedbackKind(kind) {
    return FEEDBACK_KINDS.indexOf(kind) >= 0;
}
