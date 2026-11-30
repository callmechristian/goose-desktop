"""The desktop talk indicator follows a voice question from the key press to the end of its spoken reply.

Runs the shell's real DesktopUtilitiesModel.qml and VoiceIndicator.qml under Quickshell, offscreen with
the software renderer, a private runtime directory and no session bus, display or compositor: nothing
reaches the desktop. Quickshell has no layer-shell backend offscreen, so the indicator's window block
(its PanelWindow and layer-shell lines) is swapped for a plain Item; every binding, phase and style
component stays the shipped one. If that block changes, the swap says so and this harness needs the same edit.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
SHELL = ROOT / 'home/.config/quickshell'
LIB = ROOT / 'home/.local/lib'
LIVE_LIB = Path.home() / '.local/lib'
QUICKSHELL = shutil.which('quickshell')

# The VoiceIndicator.qml lines that make it a layer-shell window, and what an Item needs instead.
LAYER_SHELL = '''    anchors { bottom: true; right: true }
    margins { bottom: indicator.bottomMargin; right: 0 }
    implicitWidth: styleLoader.item ? Math.ceil(styleLoader.item.implicitWidth) : 1
    implicitHeight: styleLoader.item ? Math.ceil(styleLoader.item.implicitHeight) : 1
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    exclusiveZone: 0
    WlrLayershell.namespace: "xhr1s-voice-indicator"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    mask: Region {} // Pure status display; pointer input passes to the application.
    visible: presented
'''
ITEM_WINDOW = '''    implicitWidth: styleLoader.item ? Math.ceil(styleLoader.item.implicitWidth) : 1
    implicitHeight: styleLoader.item ? Math.ceil(styleLoader.item.implicitHeight) : 1
    width: implicitWidth
    height: implicitHeight
    visible: presented
'''

# Each scenario is a main.qml. `check` logs PASS or FAIL lines; a scenario ends with ALL PASSED or FAILED n.
PRELUDE = r'''
import QtQuick
import QtQuick.Controls
import Quickshell
ApplicationWindow {
    id: window; visible: true; width: 500; height: 220; color: "#0b0c0d"
    DesktopUtilitiesModel { id: utilities; runtimeRoot: "RUNTIME" }
    VoiceIndicatorItem { id: indicator; utilities: utilities; profilePath: ""; x: window.width - width; y: window.height - height }
    property int failures: 0
    function now() { return Date.now() / 1000 }
    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected)) console.log("PASS " + name)
        else { failures++; console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected)) }
    }
    function done() { console.log(failures === 0 ? "ALL PASSED" : "FAILED " + failures); Qt.exit(failures === 0 ? 0 : 1) }
    function dictation(phase) { utilities.receiveDictation(JSON.stringify({phase: phase, mode: "agent", started_at: phase === "recording" ? now() : 0, level: 0.3})) }
    function speech(phase) { utilities.receiveSpeech(JSON.stringify({phase: phase, source: "preview", muted: false, voice_replies: false, agent_replies: false, queue_count: 0, level: 0.4})) }
    function reply(phase, ageUpdated, ageSince) {
        const t = now()
        utilities.receiveVoiceReply(JSON.stringify({version: 1, phase: phase, conversation: "a".repeat(32), since: t - (ageSince || 0), updated: t - (ageUpdated || 0)}))
    }
    function shown() { return [indicator.phase, indicator.orbPhase, indicator.statusText, indicator.detailText, indicator.shortText] }
    Timer { id: hang; interval: 15000; running: true; onTriggered: { console.log("FAIL the scenario did not finish"); Qt.exit(2) } }
'''

PHASES = PRELUDE + r'''
    function steps() {
        check("idle at rest", shown(), ["idle", "idle", "", "", ""])
        // A voice question, key press to the end of its spoken reply: no gap in between.
        dictation("recording")
        check("listening", [indicator.phase, indicator.statusText], ["listening", "Listening"])
        dictation("transcribing")
        check("transcribing", shown().slice(0, 4), ["transcribing", "transcribing", "Transcribing", "For GoOSe"])
        reply("thinking")                       // the agent accepts the question while it is being sent
        dictation("sending")
        check("sending", shown().slice(0, 4), ["sending", "sending", "Sending", "To GoOSe"])
        dictation("idle")
        check("thinking follows sending at once", shown(), ["thinking", "thinking", "Thinking", "GoOSe is working on it", "Thinking"])
        reply("preparing")
        check("preparing the answer is still thinking", [indicator.phase, indicator.statusText], ["thinking", "Thinking"])
        speech("synthesizing")
        check("speech preparing takes over", shown().slice(0, 3), ["speaking", "preparing", "Preparing speech"])
        reply("idle")
        check("the question ending its wait changes nothing while speech prepares", [indicator.phase, indicator.orbPhase], ["speaking", "preparing"])
        speech("speaking")
        check("speaking", shown().slice(0, 3), ["speaking", "speaking", "Speaking"])
        speech("idle")
        check("idle once the reply ends", shown(), ["idle", "idle", "", "", ""])

        // A question with no spoken reply (muted, a failed turn): it ends when the agent says so.
        reply("thinking")
        check("pending", [utilities.voiceReplyPending, indicator.phase], [true, "thinking"])
        reply("idle")
        check("answered without a voice", [utilities.voiceReplyPending, indicator.phase], [false, "idle"])

        // What does not show.
        reply("thinking", 10)
        check("a status nothing has rewritten for 10 s is left behind", [utilities.voiceReplyPending, indicator.phase], [false, "idle"])
        reply("thinking", 0, 301)
        check("a question unanswered for over 5 minutes no longer shows", [utilities.voiceReplyPending, indicator.phase], [false, "idle"])
        reply("thinking", -3)
        check("a status from the future counts no longer than a fresh one", [utilities.voiceReplyPending, indicator.phase], [true, "thinking"])
        reply("thinking", -30)
        check("but not for long", [utilities.voiceReplyPending], [false])
        reply("thinking")
        utilities.receiveLiveTalk(JSON.stringify({active: true, phase: "listening", waiting_for: "", session_id: "s", caption: "", reply: ""}))
        check("live talk has the corner", [indicator.phase], ["idle"])
        utilities.receiveLiveTalk("")
        check("and gives it back", [indicator.phase], ["thinking"])
        utilities.receivePresentation(JSON.stringify({active: true, mode: "on", reason: "", sharing_count: 0}))
        check("presentation mode keeps it quiet", [indicator.phase], ["idle"])
        utilities.receivePresentation(JSON.stringify({active: false, mode: "auto", reason: "", sharing_count: 0}))
        check("and it returns", [indicator.phase], ["thinking"])
        dictation("recording")
        check("a new question's microphone wins", [indicator.phase], ["listening"])
        dictation("idle")
        reply("idle")
        for (const bad of ["", "garbage", "[]", "{}", '{"version":2,"phase":"thinking","since":1,"updated":1}',
                           JSON.stringify({version: 1, phase: "singing", since: now(), updated: now()}),
                           JSON.stringify({version: 1, phase: "thinking", updated: now()}),
                           JSON.stringify({version: 1, phase: "thinking", since: now(), updated: "now"})]) {
            utilities.receiveVoiceReply(bad)
            check("an invalid status is no question: " + bad.slice(0, 24), [utilities.voiceReplyPending, indicator.phase], [false, "idle"])
        }
        // A writer that stops leaves no file event behind: the status expires by itself.
        reply("thinking", 4.5)
        check("fresh for a moment", [utilities.voiceReplyPending], [true])
    }
    Timer { interval: 700; running: true; onTriggered: { steps(); expiry.start() } }
    Timer {
        id: expiry; interval: 900
        onTriggered: {
            check("a status that stops being rewritten expires by itself", [utilities.voiceReplyPending, indicator.phase], [false, "idle"])
            done()
        }
    }
}
'''

# The status file the agent wrote before the shell started is read, and a changed one is followed.
FILES = PRELUDE + r'''
    Timer { interval: 1500; running: true; onTriggered: {
        check("the status the agent left is read at start", [utilities.voiceReplyPending, indicator.phase, indicator.detailText],
              [true, "thinking", "GoOSe is working on it"])
        done()
    } }
}
'''

MISSING = PRELUDE + r'''
    Timer { interval: 1500; running: true; onTriggered: {
        check("no status file, no question", [utilities.voiceReplyPending, utilities.voiceReply.available, indicator.phase], [false, false, "idle"])
        done()
    } }
}
'''

BAD_OUTPUT = ('TypeError', 'ReferenceError', 'SyntaxError', 'is not a type', 'is not installed', 'Cannot assign',
              'Unable to assign', 'inding loop', 'ERROR', 'WARN', 'Cannot read property', 'Cannot call method')


def surface(target: Path):
    """The shell's QML in `target`: its files copied, its directories linked, and everything the live
    design system would supply taken from this repo's copy instead."""
    def remap(path: Path) -> Path:
        real = Path(os.path.realpath(path))
        for live, repo in ((LIVE_LIB / 'goose-style', LIB / 'goose-style'), (LIVE_LIB / 'goose-motion', LIB / 'goose-motion')):
            if real == live or live in real.parents:
                return repo / real.relative_to(live)
        return real

    target.mkdir()
    for item in SHELL.iterdir():
        if item.is_dir():
            (target / item.name).symlink_to(remap(item), target_is_directory=True)
        elif item.suffix in ('.qml', '.js', '.svg', '.json') or item.name == 'qmldir':
            shutil.copy2(remap(item), target / item.name)
    text = (SHELL / 'VoiceIndicator.qml').read_text()
    if text.count('PanelWindow {') != 1 or text.count(LAYER_SHELL) != 1:
        raise AssertionError("VoiceIndicator.qml's window block changed: update LAYER_SHELL in this harness")
    (target / 'VoiceIndicatorItem.qml').write_text(text.replace('PanelWindow {', 'Item {', 1).replace(LAYER_SHELL, ITEM_WINDOW, 1))


def run_scenario(scenario: str, runtime_files=None, timeout=60):
    with tempfile.TemporaryDirectory(prefix='indicator-') as folder:
        folder = Path(folder)
        runtime = folder / 'run'
        runtime.mkdir(mode=0o700)
        for name, value in (runtime_files or {}).items():
            (runtime / name).parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            (runtime / name).write_text(json.dumps(value))
        surface(folder / 'surface')
        (folder / 'surface/main.qml').write_text(scenario.replace('RUNTIME', str(runtime)))
        env = {key: value for key, value in os.environ.items()
               if key not in ('DISPLAY', 'WAYLAND_DISPLAY', 'HYPRLAND_INSTANCE_SIGNATURE', 'DBUS_SESSION_BUS_ADDRESS',
                              'QT_QPA_PLATFORMTHEME')}
        # Quickshell registers each instance under its runtime directory: a short private one keeps this
        # one out of the session's, away from `qs ipc`, and inside the 108-byte socket path limit.
        private = tempfile.mkdtemp(prefix='goose-qs-rt-', dir='/tmp')
        try:
            os.chmod(private, 0o700)
            env.update(XDG_RUNTIME_DIR=private, QT_QPA_PLATFORM='offscreen', QT_QUICK_BACKEND='software',
                       GOOSE_UISHOT='1', QS_DISABLE_CRASH_HANDLER='1', NO_AT_BRIDGE='1')
            result = subprocess.run([QUICKSHELL, '-p', str(folder / 'surface/main.qml'), '--no-color'], env=env,
                                    capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
        finally:
            shutil.rmtree(private, ignore_errors=True)
        return result.returncode, result.stdout + result.stderr


@unittest.skipUnless(QUICKSHELL, 'needs quickshell')
class VoiceIndicatorTests(unittest.TestCase):
    def assert_passes(self, scenario, runtime_files=None):
        code, logs = run_scenario(scenario, runtime_files)
        failed = [line for line in logs.splitlines() if 'FAIL' in line]
        bad = [line.strip() for line in logs.splitlines() if any(word in line for word in BAD_OUTPUT)
               and 'PASS' not in line and 'FAIL' not in line]
        self.assertEqual((code, failed, bad), (0, [], []), logs[-4000:])
        self.assertIn('ALL PASSED', logs)

    def test_phases_follow_a_voice_question_from_the_key_press_to_the_end_of_its_reply(self):
        self.assert_passes(PHASES, {'desktop-dictation/status.json': {'phase': 'idle', 'mode': 'agent'}})

    def test_the_status_the_agent_left_is_read_at_start(self):
        now = time.time()
        self.assert_passes(FILES, {
            'goose-voice-reply/status.json': {'version': 1, 'phase': 'thinking', 'conversation': 'a' * 32,
                                              'since': now, 'updated': now},
            'desktop-dictation/status.json': {'phase': 'idle', 'mode': 'agent'}})

    def test_no_status_file_means_no_question(self):
        self.assert_passes(MISSING, {'desktop-dictation/status.json': {'phase': 'idle', 'mode': 'agent'}})


if __name__ == '__main__':
    unittest.main()
