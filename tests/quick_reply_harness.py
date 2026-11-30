"""The harness behind quick reply's offscreen tests: a scratch copy of goose-notify's quick reply
files (the layer-shell windows swapped for plain windows, which need no compositor), a fake Gaggle
API (tests/fixtures/fake_gaggle_api.py) and a throwaway Quickshell that hosts QuickReply.qml under
a fixture ShellRoot (tests/fixtures/quick_reply_flow.qml).

Nothing reaches the desktop: the Quickshell gets a stripped environment (no display, no Wayland,
no Hyprland, an address for a session bus that does not exist), a private 0700 runtime directory
under /tmp, a scratch HOME, and the offscreen platform with the software renderer. The only
network is 127.0.0.1 and the fake API on a port it picked itself (never the real core's 47317).
The API file is the fake's own, named by GOOSE_GAGGLE_API_FILE; the user's Gaggle home is not read.
"""
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
NOTIFY = ROOT / 'home/.local/lib/goose-notify'
KIT = ROOT / 'home/.local/lib/goose-style'
FIXTURES = ROOT / 'tests/fixtures'
QUICKSHELL = shutil.which('quickshell')

BAD_OUTPUT = ('TypeError', 'ReferenceError', 'SyntaxError', 'is not a type', 'is not installed', 'Cannot assign',
              'Unable to assign', 'inding loop', 'ERROR', 'WARN', 'Cannot read property', 'Cannot call method',
              'is not defined', 'Cannot anchor')

# What an offscreen Quickshell always says about the compositor it does not have (and a mask its
# platform cannot cut): the only warnings a clean run may contain.
EXPECTED_WARNINGS = ('Failed to create wl_display', 'does not support hyprland_global_shortcuts_v1',
                     'GlobalShortcut will not work', 'HYPRLAND_INSTANCE_SIGNATURE is unset',
                     'does not support setting window masks')


def unexpected(logs: str):
    """The lines of a run's log that show a problem: an error, a warning that is not an offscreen one,
    a failed check. PASS lines are never a problem, whatever words they hold."""
    return [line.strip() for line in logs.splitlines()
            if (any(word in line for word in BAD_OUTPUT) or 'FAIL' in line) and 'PASS' not in line
            and not any(text in line for text in EXPECTED_WARNINGS)]


# The fake desktop behind the overlay (a few windows on the canvas), so a screenshot shows what the
# scrim dims. Tokens only.
BACKDROP = '''        Rectangle { anchors.fill: parent; z: -3; color: Theme.bg }
        Rectangle { x: 90; y: 70; width: 900; height: 640; z: -2; radius: Theme.radiusLg; color: Theme.surface
                    border.width: Theme.hairline; border.color: Theme.line }
        Rectangle { x: 700; y: 330; width: 1000; height: 640; z: -2; radius: Theme.radiusLg; color: Theme.raised
                    border.width: Theme.hairline; border.color: Theme.line }
        Rectangle { x: 90; y: 70; width: 900; height: 36; z: -1; radius: Theme.radiusLg; color: Theme.overlay }
'''

# QuickReply.qml, offscreen: each layer-shell window becomes a plain window. Every line here must
# match exactly once, so a reshaped QuickReply.qml fails loudly instead of testing something else.
WINDOW_PATCH = [
    ('    PanelWindow {\n        id: window\n',
     '    FloatingWindow {\n        id: window\n        implicitWidth: @WIDTH@\n        implicitHeight: @HEIGHT@\n'),
    ('        screen: root.targetScreen\n        anchors { top: true; bottom: true; left: true; right: true }\n', ''),
    ('            // The screen dims behind the cards.\n', BACKDROP + '            // The screen dims behind the cards.\n'),
    ('        exclusionMode: ExclusionMode.Ignore\n        WlrLayershell.namespace: "goose-quick-reply"\n', ''),
    ('        WlrLayershell.layer: WlrLayer.Overlay\n        // Closing gives', '        // Closing gives'),
    ('        WlrLayershell.keyboardFocus: root.closing ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive\n', ''),
    ('    PanelWindow {\n        id: sentWindow\n', '    FloatingWindow {\n        id: sentWindow\n'),
    ('        screen: root.targetScreen\n        anchors { top: true }\n', ''),
    ('        exclusionMode: ExclusionMode.Ignore\n        WlrLayershell.namespace: "goose-quick-reply-sent"\n'
     '        WlrLayershell.layer: WlrLayer.Overlay\n        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None\n',
     ''),
    ('            GooseToast {\n                id: sentToast\n', '            Rectangle { anchors.fill: parent; color: Theme.bg }\n            GooseToast {\n                id: sentToast\n'),
]


# NotificationReply.qml (the overlay for an app's own notification) has the same overlay window, written with the
# same lines, and no toast: the first six patches are the overlay's.
REPLY_WINDOW_PATCH = WINDOW_PATCH[:6]


def patch_window(path: Path, patches, size, what: str):
    """`path` rewritten with each patch applied exactly once (a reshaped file fails loudly)."""
    text = path.read_text()
    for old, new in patches:
        new = new.replace('@WIDTH@', str(size[0])).replace('@HEIGHT@', str(size[1]))
        if text.count(old) != 1:
            raise SystemExit('quick reply tests: %s no longer has %r; update the window patch' % (what, old.strip()[:80]))
        text = text.replace(old, new)
    path.write_text(text)


def offscreen_copy(dest: Path, size=(1920, 1080)) -> Path:
    """quick reply's files (and NotificationReply.qml, the card's other host) in `dest`, their layer-shell windows made
    plain, the kit linked from this repo (never the deployed one)."""
    dest.mkdir(parents=True, exist_ok=True)
    for path in sorted(NOTIFY.iterdir()):
        if path.is_file() and (path.name.startswith('QuickReply') or path.name in ('GaggleClient.js', 'NotificationReply.qml')):
            shutil.copy(path, dest / path.name)
    patch_window(dest / 'QuickReply.qml', WINDOW_PATCH, size, 'QuickReply.qml')
    patch_window(dest / 'NotificationReply.qml', REPLY_WINDOW_PATCH, size, 'NotificationReply.qml')
    (dest / 'style').symlink_to(KIT)
    return dest


def environment(runtime: Path, home: Path, **extra) -> dict:
    """A bare environment: a short private runtime directory (Quickshell's socket path is limited to 108
    bytes), a scratch HOME, a session bus address that nothing listens on, no system bus, offscreen."""
    env = {'PATH': '/usr/bin:/bin', 'HOME': str(home), 'LANG': 'C.UTF-8', 'XDG_RUNTIME_DIR': str(runtime),
           'XDG_CONFIG_HOME': str(home / 'config'), 'XDG_CACHE_HOME': str(home / 'cache'),
           'XDG_DATA_HOME': str(home / 'data'), 'XDG_STATE_HOME': str(home / 'state'),
           'DBUS_SESSION_BUS_ADDRESS': 'unix:path=%s/no-bus' % runtime,
           'DBUS_SYSTEM_BUS_ADDRESS': 'unix:path=%s/no-system-bus' % runtime,
           'QT_QPA_PLATFORM': 'offscreen', 'QT_QUICK_BACKEND': 'software', 'GOOSE_UISHOT': '1',
           'QS_DISABLE_CRASH_HANDLER': '1', 'NO_AT_BRIDGE': '1', 'GOOSE_REDUCE_MOTION': '1'}
    env.update({key: str(value) for key, value in extra.items()})
    return env


def load_fake():
    spec = importlib.util.spec_from_file_location('fake_gaggle_api', FIXTURES / 'fake_gaggle_api.py')
    module = importlib.util.module_from_spec(spec)
    sys.modules['fake_gaggle_api'] = module
    spec.loader.exec_module(module)
    return module


class Run:
    """One Quickshell under test: `Run.go(fixture, shots=None)` returns (exit code, log, fake)."""

    def __init__(self, fixture: str, shots: Path = None, timeout=240, size=(1920, 1080), motion=False):
        self.fixture = fixture
        self.shots = shots
        self.timeout = timeout
        self.size = size
        self.motion = motion            # True: the entrance and exit animations run (the flow runs without)
        self.log_files = ''             # after go(): what Quickshell wrote to its log files in the runtime folder
        self.token = ''                 # after go(): the fake core's token at the end

    def go(self):
        fake_module = load_fake()
        with tempfile.TemporaryDirectory(prefix='qr-test-') as folder:
            folder = Path(folder)
            runtime = Path(tempfile.mkdtemp(prefix='goose-qr-rt-', dir='/tmp'))
            fake = fake_module.FakeGaggle(folder)
            try:
                os.chmod(runtime, 0o700)
                port = fake.start()
                surface = offscreen_copy(folder / 'surface', self.size)
                shutil.copy(FIXTURES / 'FlowRunner.qml', surface / 'FlowRunner.qml')
                (surface / 'main.qml').write_text((FIXTURES / self.fixture).read_text())
                shots = self.shots or (folder / 'shots')
                shots.mkdir(parents=True, exist_ok=True)
                env = environment(runtime, folder / 'home', GOOSE_GAGGLE_API_FILE=fake.api_file,
                                  QR_TEST_ADDR='127.0.0.1:%d' % port, QR_SHOTS=shots)
                if self.motion:
                    del env['GOOSE_REDUCE_MOTION']
                result = subprocess.run([QUICKSHELL, '-p', str(surface / 'main.qml'), '--no-color'], env=env,
                                        capture_output=True, text=True, timeout=self.timeout, stdin=subprocess.DEVNULL)
                self.token = fake.state.token
                self.log_files = ''.join(path.read_text(errors='replace') for path in runtime.glob('quickshell/**/*.log'))
                return result.returncode, result.stdout + result.stderr, fake
            finally:
                fake.stop()
                shutil.rmtree(runtime, ignore_errors=True)
