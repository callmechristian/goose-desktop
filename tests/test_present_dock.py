"""The dock's presenting pill and Present tile, under a real Quickshell, offscreen (tests/fixtures/present_dock.qml).

The fixture runs on a private Quickshell with a private runtime directory, a scratch HOME, no display, no Wayland or
Hyprland and no session or system bus: the real DesktopUtilities and DesktopUtilitiesModel, with the statuses fed by
hand and every launch recorded instead of run. Nothing reaches the desktop. The pure logic has its own checks
(tests/qml/tst_present.qml).

    python3 -m unittest tests.test_present_dock -v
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
# The offscreen platform cannot cut an input mask into the popover's window.
ALLOWED = ('does not support setting window masks',)


def surface(target: Path):
    """The shell's QML in `target`: its files copied, its directories linked, and the design system taken from this
    repo's copy instead of the live one."""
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


class PresentDock(unittest.TestCase):
    @unittest.skipUnless(QUICKSHELL, 'needs quickshell')
    def test_the_pill_and_the_tile_follow_the_presentation(self):
        with tempfile.TemporaryDirectory(prefix='present-dock-') as folder:
            folder = Path(folder)
            runtime = Path(tempfile.mkdtemp(prefix='goose-qs-rt-', dir='/tmp'))
            try:
                os.chmod(runtime, 0o700)
                surface(folder / 'surface')
                (folder / 'surface/main.qml').write_text((FIXTURES / 'present_dock.qml').read_text())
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
