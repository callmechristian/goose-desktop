"""The dock's capture parts under a real Quickshell, offscreen: the instant replay pill and tile, the recording pill's
camera segment (tests/fixtures/capture_dock.qml), and the on-screen indicator's capture kinds (SystemFeedback).

Each scenario runs the shell's real QML on its own private Quickshell: a short private runtime directory, a scratch
HOME, no display, no Wayland or Hyprland, no session or system bus. Nothing reaches the desktop. The model reads its
state files from a private folder the test fills; desktop-webcam is a stand-in file. Quickshell has no layer-shell
backend offscreen, so SystemFeedback's window block (its PanelWindow and layer-shell lines) is swapped for a plain
Item; every binding stays the shipped one. If that block changes, the swap says so and this harness needs the same edit.

    TMPDIR=/tmp/claude-1000/t PYTHONDONTWRITEBYTECODE=1 python3 -m unittest tests.test_capture_ui -v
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
FIXTURES = ROOT / 'tests/fixtures'
QUICKSHELL = shutil.which('quickshell')

BAD_OUTPUT = ('TypeError', 'ReferenceError', 'SyntaxError', 'is not a type', 'is not installed', 'Cannot assign',
              'Unable to assign', 'inding loop', 'ERROR', 'WARN', 'Cannot read property', 'Cannot call method')
# (the offscreen platform cannot cut an input mask into the popup's window)
ALLOWED = ('does not support setting window masks',)

WINDOW = '''PanelWindow {
    id: feedback
    property string kind: "volume"
    property int value: 0
    property bool muted: false
    readonly property bool shown: expiry.running
    visible: shown || osd.opacity > 0
    anchors { bottom: true }
    // The pill sits 140px above the screen edge; the window adds room for its shadow.
    margins.bottom: Math.max(0, GooseMetrics.px(140) - osd.bottomRoom)
    implicitWidth: osd.implicitWidth
    implicitHeight: osd.implicitHeight
    exclusionMode: ExclusionMode.Ignore
    color: "transparent"
    WlrLayershell.namespace: "goose-system-feedback"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    mask: Region {}
'''
ITEM = '''Item {
    id: feedback
    property string kind: "volume"
    property int value: 0
    property bool muted: false
    readonly property bool shown: expiry.running
    visible: shown || osd.opacity > 0
    implicitWidth: osd.implicitWidth
    implicitHeight: osd.implicitHeight
    width: implicitWidth
    height: implicitHeight
'''

FEEDBACK = r'''
import QtQuick
import QtQuick.Controls
import Quickshell
ApplicationWindow {
    id: window; visible: true; width: 500; height: 220; color: "#0b0c0d"
    SystemFeedbackItem { id: feedback }
    property int failures: 0
    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected)) console.log("PASS " + name)
        else { failures++; console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected)) }
    }
    function pill() {
        for (let i = 0; i < feedback.children.length; ++i)
            if (feedback.children[i].objectName === "feedbackPill") return feedback.children[i];
        return null;
    }
    function textOf(item, text) {
        if (!item) return null;
        if (item instanceof Text && item.text === text && item.visible) return item;
        for (let i = 0; i < item.children.length; ++i) {
            const hit = textOf(item.children[i], text);
            if (hit) return hit;
        }
        return null;
    }
    function fits(text) {
        const shown = textOf(pill(), text);
        return shown !== null && !shown.truncated;
    }
    Timer {
        interval: 400; running: true
        onTriggered: {
            feedback.indicate("replay", 30, false);
            check("a save shows", [feedback.kind, feedback.value, feedback.muted, feedback.shown], ["replay", 30, false, true]);
            check("in words", [pill().label, pill().message.value, pill().iconName], ["Replay saved", "30 s", "rotate-ccw-clock"]);
            check("as a sentence for screen readers", [pill().Accessible.role === Accessible.StaticText, pill().Accessible.description],
                  [true, "30 s"]);
            feedback.indicate("replay", 300, true);
            check("long saves and no mute", [pill().message.value, feedback.muted], ["5 min", false]);
            feedback.indicate("replay-off", 0, false);
            check("off says how to turn it on", [pill().label, pill().message.value], ["Instant replay is off", "Super+Alt+R"]);
            feedback.indicate("replay-failed", 0, false);
            check("a failed save", [pill().label, pill().iconName, pill().message.tone], ["Couldn't save the replay", "circle-alert", "danger"]);
            feedback.indicate("replay-on", 120, false);
            check("on says what it keeps", [pill().label, pill().message.value, fits("Instant replay on"), fits("Last 2 min")],
                  ["Instant replay on", "Last 2 min", true, true]);
            feedback.indicate("replay-on-mic", 120, false);
            check("on with the microphone says so, in the mic glyph and danger tone",
                  [pill().label, pill().iconName, pill().message.tone, fits("Instant replay on, microphone included")],
                  ["Instant replay on, microphone included", "mic", "danger", true]);
            feedback.indicate("replay-start-failed", 0, false);
            check("a start that failed", [pill().label, pill().iconName, fits("Couldn't start instant replay")],
                  ["Couldn't start instant replay", "circle-alert", true]);
            feedback.indicate("recording", 0, false);
            check("a recording started over a game", [pill().label, pill().iconName, pill().message.tone, fits("Recording")],
                  ["Recording", "video", "danger", true]);
            feedback.indicate("recording-saved", 0, false);
            check("and saved", [pill().label, pill().message.value, fits("Recording saved")], ["Recording saved", "", true]);
            feedback.indicate("recording-failed", 0, false);
            check("or not started", [pill().label, fits("Couldn't start recording")], ["Couldn't start recording", true]);
            feedback.indicate("bogus", 3, false);
            check("an unknown kind is ignored", feedback.kind, "recording-failed");
            feedback.indicate("volume", 120, false);
            check("levels are as they were", [pill().label, pill().message, pill().amplified, feedback.value], ["Volume", null, true, 120]);
            feedback.indicate("volume", 400, true);
            check("levels stay clamped", [feedback.value, feedback.muted], [150, true]);
            console.log(failures === 0 ? "ALL PASSED" : "FAILED " + failures);
            Qt.exit(failures === 0 ? 0 : 1);
        }
    }
    Timer { interval: 15000; running: true; onTriggered: { console.log("FAIL the scenario did not finish"); Qt.exit(2) } }
}
'''


def surface(target: Path):
    """The shell's QML in `target`: its files copied, its directories linked, and everything the live design system
    would supply taken from this repo's copy instead; SystemFeedback also as an Item."""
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
    text = (SHELL / 'SystemFeedback.qml').read_text()
    if text.count('PanelWindow {') != 1 or text.count(WINDOW) != 1:
        raise AssertionError("SystemFeedback.qml's window block changed: update WINDOW in this harness")
    (target / 'SystemFeedbackItem.qml').write_text(text.replace(WINDOW, ITEM, 1))


def run(main: str, files=None, webcam=False, timeout=90):
    with tempfile.TemporaryDirectory(prefix='capui-', dir=os.environ.get('TMPDIR', '/tmp')) as folder:
        folder = Path(folder)
        state = folder / 'state'
        state.mkdir(mode=0o700)
        for name, value in (files or {}).items():
            (state / name).parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            (state / name).write_text(json.dumps(value))
            (state / name).chmod(0o600)
        helper = folder / 'desktop-webcam'
        if webcam:
            helper.write_text('#!/bin/sh\n')
            helper.chmod(0o755)
        surface(folder / 'surface')
        (folder / 'surface/main.qml').write_text(main.replace('RUNTIME', str(state)).replace('WEBCAM', str(helper)))
        home = folder / 'home'
        home.mkdir()
        private = Path(tempfile.mkdtemp(prefix='qs-', dir='/tmp'))     # a short path: sockets are limited to 108 bytes
        try:
            private.chmod(0o700)
            env = {'PATH': '/usr/bin:/bin', 'HOME': str(home), 'LANG': 'C.UTF-8', 'XDG_RUNTIME_DIR': str(private),
                   'XDG_CONFIG_HOME': str(home / 'config'), 'XDG_CACHE_HOME': str(home / 'cache'),
                   'XDG_DATA_HOME': str(home / 'data'), 'XDG_STATE_HOME': str(home / 'state'),
                   'DBUS_SESSION_BUS_ADDRESS': 'unix:path=%s/no-session-bus' % private,
                   'DBUS_SYSTEM_BUS_ADDRESS': 'unix:path=%s/no-system-bus' % private,
                   'QT_QPA_PLATFORM': 'offscreen', 'QT_QUICK_BACKEND': 'software', 'GOOSE_UISHOT': '1',
                   'QS_DISABLE_CRASH_HANDLER': '1', 'NO_AT_BRIDGE': '1'}
            result = subprocess.run([QUICKSHELL, '-p', str(folder / 'surface/main.qml'), '--no-color'], env=env,
                                    capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
        finally:
            shutil.rmtree(private, ignore_errors=True)
        return result.returncode, result.stdout + result.stderr


@unittest.skipUnless(QUICKSHELL, 'needs quickshell')
class CaptureUi(unittest.TestCase):
    def assert_passes(self, code, logs):
        failed = [line for line in logs.splitlines() if 'FAIL' in line]
        bad = [line.strip() for line in logs.splitlines() if any(word in line for word in BAD_OUTPUT)
               and 'PASS' not in line and 'FAIL' not in line and not any(text in line for text in ALLOWED)]
        self.assertEqual((code, failed, bad), (0, [], []), logs[-4000:])
        self.assertIn('ALL PASSED', logs)

    def test_the_replay_pill_the_tile_and_the_camera_segment(self):
        now = time.time()
        main = (FIXTURES / 'capture_dock.qml').read_text().replace('SCENARIO', 'dock')
        self.assert_passes(*run(main, {'desktop-capture/replay.json': {
            'version': 1, 'active': True, 'phase': 'buffering', 'seconds': 30, 'target': 'HDMI-A-1', 'saving': False,
            'buffer_since': now - 5, 'paused_reason': None, 'error': None, 'updated_at': now,
            'last_saved': '/home/xhr1s/Videos/Replays/replay-x.mp4'}}, webcam=True))

    def test_without_a_state_or_desktop_webcam(self):
        main = (FIXTURES / 'capture_dock.qml').read_text().replace('SCENARIO', 'bare')
        self.assert_passes(*run(main))

    def test_the_indicator_says_what_a_save_did(self):
        self.assert_passes(*run(FEEDBACK))


class Wiring(unittest.TestCase):
    def test_a_right_click_on_the_replay_chip_opens_its_menu(self):
        text = (SHELL / 'DesktopUtilities.qml').read_text()
        chip = text[text.index('objectName: "replayButton"'):text.index('objectName: "replayStopButton"')]
        self.assertIn('TapHandler {\n                acceptedButtons: Qt.RightButton\n'
                      '                onTapped: control.utilities.openReplayMenu()\n            }', chip)

    def test_the_shell_routes_the_indicator_through_its_ipc_target(self):
        # desktop-capture calls `feedback indicate replay N false`: the target passes any kind on to SystemFeedback.
        text = (SHELL / 'shell.qml').read_text()
        self.assertIn('function indicate(kind: string, value: int, muted: bool): void {', text)
        self.assertIn('feedback.indicate(kind, value, muted);', text)


if __name__ == '__main__':
    unittest.main()
