"""The Alt+Tab picker's mouse, under a real Quickshell, offscreen (tests/fixtures/window_switcher_mouse.qml).

WindowSwitcher.qml is copied with its layer-shell window swapped for a FloatingWindow (the offscreen platform has
no layer shell); everything else is the shell's own file. The fixture drives it with pointer events and records
the commands it would give `hyprctl eval` instead of running them: a click on a tile asks for a committed select,
real pointer movement over another tile asks for a hover, a pointer that does not move asks for nothing, the card
reports its place, one command runs at a time (the newest hover waits, a click clears the wait), and an address
that is not one is never sent. A private Quickshell, runtime directory and scratch HOME; no display, Wayland or
Hyprland, no session bus. Nothing reaches the desktop. The compositor's side is in tests/test-desktop-switcher.lua.

    python3 -m unittest tests.test_window_switcher_ui -v
Skipped without Quickshell.
"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SHELL = ROOT / 'home/.config/quickshell'
LIB = ROOT / 'home/.local/lib'
LIVE_LIB = Path.home() / '.local/lib'
FIXTURES = ROOT / 'tests/fixtures'
QUICKSHELL = shutil.which('quickshell')
BAD_OUTPUT = ('TypeError', 'ReferenceError', 'SyntaxError', 'is not a type', 'is not installed', 'Cannot assign',
              'Unable to assign', 'inding loop', 'ERROR', 'WARN', 'Cannot read property', 'Cannot call method')
# What an offscreen run says about the session it lacks (no Hyprland to ask for toplevels).
ALLOWED = ('HYPRLAND_INSTANCE_SIGNATURE', 'does not support setting window masks')
# WindowSwitcher.qml in a FloatingWindow. Every line must match once, so a reshaped file fails loudly here
# instead of testing something else.
WINDOW_PATCH = [
    ('PanelWindow {\n    id: switcher\n', 'FloatingWindow {\n    id: switcher\n'),
    ('    exclusionMode: ExclusionMode.Ignore\n', ''),
    ('    exclusiveZone: 0\n', ''),
    ('    mask: Region { item: card.panelItem }\n', ''),
    ('    WlrLayershell.namespace: "goose-window-switcher"\n', ''),
    ('    WlrLayershell.layer: WlrLayer.Overlay\n', ''),
    ('    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None\n', ''),
]


def surface(target: Path):
    """The shell's QML in `target`: files copied, directories linked, the design system taken from this repo's
    copy; WindowSwitcher.qml patched into UnderTest.qml."""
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
    text = (SHELL / 'WindowSwitcher.qml').read_text()
    for old, new in WINDOW_PATCH:
        if text.count(old) != 1:
            raise AssertionError(f'WindowSwitcher.qml no longer has {old.strip()!r}; update the test\'s edits')
        text = text.replace(old, new)
    (target / 'UnderTest.qml').write_text(text)
    (target / 'main.qml').write_text((FIXTURES / 'window_switcher_mouse.qml').read_text())


class WindowSwitcherMouse(unittest.TestCase):
    @unittest.skipUnless(QUICKSHELL, 'needs quickshell')
    def test_the_pointer_picks_windows(self):
        with tempfile.TemporaryDirectory(prefix='window-switcher-') as folder:
            folder = Path(folder)
            runtime = Path(tempfile.mkdtemp(prefix='goose-qs-rt-', dir='/tmp'))
            try:
                os.chmod(runtime, 0o700)
                surface(folder / 'surface')
                home = folder / 'home'
                env = {'PATH': '/usr/bin:/bin', 'HOME': str(home), 'LANG': 'C.UTF-8', 'XDG_RUNTIME_DIR': str(runtime),
                       'XDG_CONFIG_HOME': str(home / 'config'), 'XDG_CACHE_HOME': str(home / 'cache'),
                       'XDG_DATA_HOME': str(home / 'data'), 'XDG_STATE_HOME': str(home / 'state'),
                       'DBUS_SESSION_BUS_ADDRESS': 'unix:path=%s/no-session-bus' % runtime,
                       'DBUS_SYSTEM_BUS_ADDRESS': 'unix:path=%s/no-system-bus' % runtime,
                       'QT_QPA_PLATFORM': 'offscreen', 'QT_QUICK_BACKEND': 'software', 'GOOSE_UISHOT': '1',
                       'QS_DISABLE_CRASH_HANDLER': '1', 'NO_AT_BRIDGE': '1'}
                result = subprocess.run([QUICKSHELL, '-p', str(folder / 'surface/main.qml'), '--no-color'], env=env,
                                        capture_output=True, text=True, timeout=120, stdin=subprocess.DEVNULL)
                logs = result.stdout + result.stderr
            finally:
                shutil.rmtree(runtime, ignore_errors=True)
        failed = [line for line in logs.splitlines() if 'FAIL' in line]
        bad = [line.strip() for line in logs.splitlines() if any(word in line for word in BAD_OUTPUT)
               and 'PASS' not in line and 'FAIL' not in line and not any(text in line for text in ALLOWED)]
        self.assertEqual((result.returncode, failed, bad), (0, [], []), logs[-4000:])
        self.assertIn('ALL PASSED', logs)


if __name__ == '__main__':
    unittest.main()
