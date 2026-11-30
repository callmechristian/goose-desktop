import QtQuick
import QtTest
import "../../home/.config/quickshell/Capture.js" as Capture

// The dock's capture logic beyond the recording (Capture.js): what desktop-capture's instant replay state becomes,
// the replay pill and tile in each state, desktop-webcam's state for the recording pill's camera segment, and the
// on-screen indicator's replay kinds. The QML around it (the model, DesktopUtilities, SystemFeedback) needs
// Quickshell, which qmltestrunner cannot load, so what they decide lives in the .js file.
TestCase {
    name: "Capture"

    // GooseStyle.duration's wording for the lengths the replay offers.
    function duration(seconds) {
        return seconds < 60 ? seconds + " s" : Math.floor(seconds / 60) + " min" + (seconds % 60 ? " " + seconds % 60 + " s" : "");
    }
    function state(over) {
        return JSON.stringify(Object.assign({version: 1, active: true, phase: "buffering", seconds: 30, target: "HDMI-A-1",
                                             audio: "desktop", run_id: "a".repeat(32), started_at: 1760000000,
                                             buffer_since: 1760000002, paused_reason: null, saving: false, error: null,
                                             reason: null, worker_pid: 4242, updated_at: 1760000003,
                                             last_saved: "/home/xhr1s/Videos/Replays/replay-x.mp4", saved_at: 1760000010,
                                             saved_seconds: 30}, over || {}));
    }

    function test_a_running_buffer_is_read_and_nothing_private_is_kept() {
        var replay = Capture.parseReplay(state());
        compare(replay, {available: true, active: true, phase: "buffering", seconds: 30, target: "HDMI-A-1", saving: false,
                         pausedReason: "", error: "", bufferSince: 1760000002, microphone: false});
        verify(JSON.stringify(replay).indexOf("Videos") < 0, "the saved file's path is not kept");
    }

    function test_states_after_it_stopped_need_no_screen() {
        var replay = Capture.parseReplay(JSON.stringify({version: 1, active: false, phase: "stopped"}));
        compare([replay.active, replay.seconds, replay.target], [false, 30, ""]);
        replay = Capture.parseReplay(state({active: false, phase: "failed", error: "The screen to record isn't connected.\n"}));
        compare(replay.error, "The screen to record isn't connected. ");
    }

    function test_what_is_not_desktop_capture_s_is_refused() {
        var bad = ["", "garbage", "[]", "null", JSON.stringify({version: 2, active: true, phase: "buffering"}),
                   state({active: "yes"}), state({phase: "recording"}), state({seconds: 1}), state({seconds: 30.5}),
                   state({seconds: "30"}), state({target: "HDMI A 1"}), state({target: ""}), state({saving: 1}),
                   state({buffer_since: "now"}), state({paused_reason: "nap"}), "x".repeat(20000)];
        for (var i = 0; i < bad.length; ++i) {
            var refused = false;
            try { Capture.parseReplay(bad[i]); } catch (error) { refused = true; }
            verify(refused, "refused: " + bad[i].slice(0, 60));
        }
    }

    function test_an_unreadable_state_keeps_a_running_buffer_as_a_reminder() {
        var running = Capture.parseReplay(state());
        var kept = Capture.unavailableReplay(running);
        compare([kept.available, kept.active, kept.target, kept.seconds], [false, true, "HDMI-A-1", 30]);
        compare(Capture.unavailableReplay(Capture.idleReplay()), Capture.idleReplay());
        compare(Capture.unavailableReplay(null).active, false);
    }

    function test_the_pill_is_danger_and_says_how_to_save() {
        var chip = Capture.replayChip(Capture.parseReplay(state()), duration);
        compare(chip, {label: "Replay", tone: "danger", icon: "rotate-ccw-clock",
                       hint: "Instant replay on · Last 30 s of HDMI-A-1 · Click or Alt+F10 to save · Right-click for options"});
        chip = Capture.replayChip(Capture.parseReplay(state({saving: true, seconds: 120})), duration);
        compare([chip.label, chip.hint], ["Saving", "Saving the replay · Last 2 min of HDMI-A-1"]);
        chip = Capture.replayChip(Capture.parseReplay(state({phase: "paused", paused_reason: "lock"})), duration);
        compare(chip.hint, "Instant replay paused while the screen is locked · Right-click for options");
        chip = Capture.replayChip(Capture.parseReplay(state({phase: "paused", paused_reason: "sleep"})), duration);
        compare(chip.hint, "Instant replay paused for sleep · Right-click for options");
        chip = Capture.replayChip(Capture.parseReplay(state({phase: "starting"})), duration);
        compare(chip.hint, "Instant replay starting · Last 30 s of HDMI-A-1");
        chip = Capture.replayChip(Capture.unavailableReplay(Capture.parseReplay(state())), duration);
        compare([chip.tone, chip.hint], ["warning", "Instant replay, status unavailable · Click to save · Right-click for options"]);
    }

    function test_the_microphone_is_said_on_the_chip_the_tile_and_the_indicator() {
        var replay = Capture.parseReplay(state({audio: "desktop_microphone"}));
        compare(replay.microphone, true);
        var chip = Capture.replayChip(replay, duration);
        compare([chip.icon, chip.tone], ["mic", "danger"]);
        verify(chip.hint.indexOf("Microphone included") > 0, chip.hint);
        verify(Capture.replayTile(replay, duration, false, false).hint.indexOf("Microphone included") > 0);
        chip = Capture.replayChip(Capture.unavailableReplay(replay), duration);
        compare([chip.icon, chip.tone], ["mic", "warning"]);
        compare(Capture.parseReplay(state({audio: "none"})).microphone, false);
        compare(Capture.parseReplay(state({audio: "desktop"})).microphone, false);
        var refused = false;
        try { Capture.parseReplay(state({audio: "everything"})); } catch (error) { refused = true; }
        verify(refused, "an unknown audio source is refused");
        compare(Capture.feedback("replay-on-mic", 120, duration),
                {label: "Instant replay on, microphone included", value: "Last 2 min", icon: "mic", tone: "danger"});
        verify(Capture.isFeedbackKind("replay-on-mic"));
    }

    function test_the_tile_in_each_state() {
        compare(Capture.replayTile(Capture.idleReplay(), duration, false, false),
                {status: "Off", tone: "", hint: "Keep the last 30 s of the screen in memory, ready to save · Super+Alt+R"});
        compare(Capture.replayTile(Capture.parseReplay(state({seconds: 60})), duration, false, false),
                {status: "On · 1 min", tone: "danger", hint: "Turn instant replay off · Super+Alt+R · Last 1 min of HDMI-A-1 in memory"});
        compare(Capture.replayTile(Capture.parseReplay(state({phase: "paused", paused_reason: "lock"})), duration, false, false).status,
                "Paused");
        compare(Capture.replayTile(Capture.parseReplay(state({phase: "starting"})), duration, false, false).status, "Starting");
        compare(Capture.replayTile(Capture.parseReplay(state({saving: true})), duration, false, false).status, "Saving");
        var failed = Capture.replayTile(Capture.parseReplay(state({active: false, phase: "failed", error: "Capturing the screen failed."})),
                                        duration, false, false);
        compare(failed, {status: "Failed, retry", tone: "",
                         hint: "Instant replay stopped: Capturing the screen failed. · Turn it on again · Super+Alt+R"});
        // One word, as the other tiles say it (a longer status is cut off in a tile); the hint says why.
        compare(Capture.replayTile(Capture.unavailableReplay(Capture.parseReplay(state())), duration, false, false),
                {status: "Unavailable", tone: "warning",
                 hint: "Instant replay status unavailable · Turn it off · Super+Alt+R"});
    }

    function test_the_tile_answers_a_click_at_once() {
        compare(Capture.replayTile(Capture.idleReplay(), duration, true, true),
                {status: "Starting", tone: "danger", hint: "Turning instant replay on"});
        compare(Capture.replayTile(Capture.parseReplay(state()), duration, true, false),
                {status: "Turning off", tone: "", hint: "Turning instant replay off"});
    }

    function test_the_camera_bubble_state() {
        compare(Capture.parseWebcam(JSON.stringify({version: 1, visible: true, device: "laptop", path: "/dev/video0",
                                                    monitor: "HDMI-A-1", corner: "br", size: "m", error: null})), true);
        compare(Capture.parseWebcam(JSON.stringify({version: 1, visible: false})), false);
        var bad = ["", "{}", "[]", JSON.stringify({version: 2, visible: true}), JSON.stringify({version: 1, visible: "yes"})];
        for (var i = 0; i < bad.length; ++i) {
            var refused = false;
            try { Capture.parseWebcam(bad[i]); } catch (error) { refused = true; }
            verify(refused, "refused: " + bad[i]);
        }
        compare([Capture.webcamHint(true), Capture.webcamHint(false)], ["Camera bubble on · Hide it", "Show the camera bubble"]);
    }

    function test_the_indicator_s_replay_kinds() {
        compare(Capture.feedback("replay", 30, duration), {label: "Replay saved", value: "30 s", icon: "rotate-ccw-clock", tone: ""});
        compare(Capture.feedback("replay", 300, duration).value, "5 min");
        compare(Capture.feedback("replay-on", 120, duration),
                {label: "Instant replay on", value: "Last 2 min", icon: "rotate-ccw-clock", tone: ""});
        compare(Capture.feedback("replay-on", 0, duration).value, "");
        compare(Capture.feedback("replay-off", 0, duration),
                {label: "Instant replay is off", value: "Super+Alt+R", icon: "rotate-ccw-clock", tone: "muted"});
        compare(Capture.feedback("replay-failed", 0, duration),
                {label: "Couldn't save the replay", value: "", icon: "circle-alert", tone: "danger"});
        compare(Capture.feedback("replay-start-failed", 0, duration),
                {label: "Couldn't start instant replay", value: "", icon: "circle-alert", tone: "danger"});
        compare(Capture.feedback("volume", 40, duration), null);
        compare([Capture.isFeedbackKind("replay"), Capture.isFeedbackKind("replay-off"), Capture.isFeedbackKind("volume")],
                [true, true, false]);
    }

    // Over a fullscreen game the recording keys answer here too: banners and the dock's pill are hidden there.
    function test_the_indicator_s_recording_kinds() {
        compare(Capture.feedback("recording", 0, duration), {label: "Recording", value: "", icon: "video", tone: "danger"});
        compare(Capture.feedback("recording-saved", 0, duration), {label: "Recording saved", value: "", icon: "video", tone: ""});
        compare(Capture.feedback("recording-failed", 0, duration),
                {label: "Couldn't start recording", value: "", icon: "circle-alert", tone: "danger"});
        var kinds = ["replay", "replay-on", "replay-off", "replay-failed", "replay-start-failed", "recording",
                     "recording-saved", "recording-failed"];
        for (var i = 0; i < kinds.length; ++i) {
            verify(Capture.isFeedbackKind(kinds[i]), kinds[i]);
            verify(Capture.feedback(kinds[i], 30, duration) !== null, kinds[i] + " has words");
        }
        verify(!Capture.isFeedbackKind("recording-"), "only whole kinds");
    }
}
