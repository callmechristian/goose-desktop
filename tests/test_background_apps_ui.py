"""The dock's background apps slot, under a real Quickshell, offscreen: the popover's rows and the model behind them.

Three scenarios (tests/fixtures/background_apps_*.qml), each run on its own private Quickshell with a private runtime
directory, a scratch HOME, no display, no Wayland or Hyprland and no system bus. Nothing reaches the desktop.

  flow  The popover's card and the model in test mode, driven the way a person would: Quit, the question Docker asks
        first, Cancel and Stop, "Quitting...", Still running and Force quit, a refusal, a row that fades out, the empty
        state and its close, Open (the desktop entry and the tray item), the "..." menu and the Task Manager link.
        No session bus at all.
  slot  The dock's slot with its real PopupWindow (in a FloatingWindow), on the model in test mode: it shows and hides with the
        apps, its icons press in, a click opens and closes the card, and it stays under its own open card, with the icons it
        had, while the last app quits (the island must not shrink under the card), then goes. No session bus at all.
  tray  The real model on a PRIVATE session bus (a dbus-daemon with no service directories) with a stand-in helper and a
        mock StatusNotifierItem and dbusmenu: SystemTray makes the shell the watcher, the item matches Steam, its menu
        loads, Quit clicks its own "Exit Steam" entry, Open starts Steam's desktop entry and leaves the item alone (Steam's
        real item, an Ayatana AppIndicator, has no Activate), the helper that died starts again. The test
        then reads what the mock and the helper were asked.

Each scenario logs PASS and FAIL lines and ends with ALL PASSED or FAILED n. The pure logic has its own checks
(tests/qml/tst_background_apps.qml).

    python3 -m unittest tests.test_background_apps_ui -v
Skipped without Quickshell; the tray scenario also needs dbus-daemon and python's dbus and gi.
"""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SHELL = ROOT / 'home/.config/quickshell'
LIB = ROOT / 'home/.local/lib'
LIVE_LIB = Path.home() / '.local/lib'
FIXTURES = ROOT / 'tests/fixtures'
QUICKSHELL = shutil.which('quickshell')
DBUS_DAEMON = shutil.which('dbus-daemon')
DBUS_PYTHON = importlib.util.find_spec('dbus') is not None and importlib.util.find_spec('gi') is not None

BAD_OUTPUT = ('TypeError', 'ReferenceError', 'SyntaxError', 'is not a type', 'is not installed', 'Cannot assign',
              'Unable to assign', 'inding loop', 'ERROR', 'WARN', 'Cannot read property', 'Cannot call method')


def surface(target: Path):
    """The shell's QML in `target`: its files copied, its directories linked, and everything the live design
    system would supply taken from this repo's copy instead."""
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


def quickshell_environment(runtime: Path, home: Path, bus: str):
    """A bare environment: a short private runtime directory (Quickshell's socket path is limited to 108 bytes),
    a scratch HOME, the session bus `bus` (a private one, or one that does not exist) and no system bus."""
    return {'PATH': '/usr/bin:/bin', 'HOME': str(home), 'LANG': 'C.UTF-8', 'XDG_RUNTIME_DIR': str(runtime),
            'XDG_CONFIG_HOME': str(home / 'config'), 'XDG_CACHE_HOME': str(home / 'cache'),
            'XDG_DATA_HOME': str(home / 'data'), 'XDG_STATE_HOME': str(home / 'state'),
            'DBUS_SESSION_BUS_ADDRESS': bus, 'DBUS_SYSTEM_BUS_ADDRESS': 'unix:path=%s/no-system-bus' % runtime,
            'QT_QPA_PLATFORM': 'offscreen', 'QT_QUICK_BACKEND': 'software', 'GOOSE_UISHOT': '1',
            'QS_DISABLE_CRASH_HANDLER': '1', 'NO_AT_BRIDGE': '1'}


def start_private_bus(folder: Path, runtime: Path):
    """A session bus of its own for a Quickshell under test: a dbus-daemon with no service directories, so it activates
    nothing (no portals, no accessibility launcher). Returns (its address, its pid); the caller ends it."""
    (folder / 'bus.conf').write_text(
        '<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" '
        '"http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">'
        '<busconfig><type>session</type><listen>unix:tmpdir=' + str(runtime) + '</listen><auth>EXTERNAL</auth>'
        '<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/>'
        '<allow own="*"/></policy></busconfig>')
    bare = {'PATH': '/usr/bin:/bin', 'XDG_RUNTIME_DIR': str(runtime)}
    address, pid = subprocess.check_output([DBUS_DAEMON, '--config-file=' + str(folder / 'bus.conf'), '--fork',
                                            '--print-address=1', '--print-pid=1'], text=True, env=bare).splitlines()
    return address, int(pid)


def run_quickshell(folder: Path, main: str, env: dict, timeout=120):
    (folder / 'surface/main.qml').write_text(main)
    result = subprocess.run([QUICKSHELL, '-p', str(folder / 'surface/main.qml'), '--no-color'], env=env,
                            capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
    return result.returncode, result.stdout + result.stderr


class BackgroundAppsUi(unittest.TestCase):
    def assert_passes(self, code, logs, allowed=()):
        failed = [line for line in logs.splitlines() if 'FAIL' in line]
        bad = [line.strip() for line in logs.splitlines() if any(word in line for word in BAD_OUTPUT)
               and 'PASS' not in line and 'FAIL' not in line and not any(text in line for text in allowed)]
        self.assertEqual((code, failed, bad), (0, [], []), logs[-4000:])
        self.assertIn('ALL PASSED', logs)

    @unittest.skipUnless(QUICKSHELL, 'needs quickshell')
    def test_the_popover_follows_a_quit_from_the_click_to_the_closed_popover(self):
        with tempfile.TemporaryDirectory(prefix='bgapps-') as folder:
            folder = Path(folder)
            runtime = Path(tempfile.mkdtemp(prefix='goose-qs-rt-', dir='/tmp'))
            try:
                os.chmod(runtime, 0o700)
                surface(folder / 'surface')
                env = quickshell_environment(runtime, folder / 'home', 'unix:path=%s/no-session-bus' % runtime)
                code, logs = run_quickshell(folder, (FIXTURES / 'background_apps_flow.qml').read_text(), env)
            finally:
                shutil.rmtree(runtime, ignore_errors=True)
        self.assert_passes(code, logs)

    @unittest.skipUnless(QUICKSHELL, 'needs quickshell')
    def test_the_slot_stays_under_its_open_card_while_the_last_app_quits(self):
        with tempfile.TemporaryDirectory(prefix='bgapps-') as folder:
            folder = Path(folder)
            runtime = Path(tempfile.mkdtemp(prefix='goose-qs-rt-', dir='/tmp'))
            try:
                os.chmod(runtime, 0o700)
                surface(folder / 'surface')
                env = quickshell_environment(runtime, folder / 'home', 'unix:path=%s/no-session-bus' % runtime)
                code, logs = run_quickshell(folder, (FIXTURES / 'background_apps_slot.qml').read_text(), env)
            finally:
                shutil.rmtree(runtime, ignore_errors=True)
        # (the offscreen platform cannot cut an input mask into the popup's window)
        self.assert_passes(code, logs, allowed=('does not support setting window masks',))

    @unittest.skipUnless(QUICKSHELL and DBUS_DAEMON and DBUS_PYTHON, 'needs quickshell, dbus-daemon and python dbus and gi')
    def test_a_tray_item_gives_open_quit_and_a_menu_and_a_helper_that_died_starts_again(self):
        with tempfile.TemporaryDirectory(prefix='bgapps-') as folder:
            folder = Path(folder)
            runtime = Path(tempfile.mkdtemp(prefix='goose-qs-rt-', dir='/tmp'))
            bus_pid = None
            mock = None
            try:
                os.chmod(runtime, 0o700)
                address, bus_pid = start_private_bus(folder, runtime)
                bare = {'PATH': '/usr/bin:/bin', 'XDG_RUNTIME_DIR': str(runtime)}
                self.assertIn(str(runtime), address)
                helper = folder / 'helper.py'
                shutil.copy2(FIXTURES / 'background_apps_helper.py', helper)
                os.chmod(helper, 0o755)
                mock_log, helper_log = folder / 'tray-item.log', folder / 'helper.log'
                with (folder / 'tray-item.out').open('w') as mock_out:
                    mock = subprocess.Popen([sys.executable, str(FIXTURES / 'background_apps_tray_item.py')],
                                            env=dict(bare, DBUS_SESSION_BUS_ADDRESS=address, MOCK_TRAY_BUS=address, MOCK_TRAY_LOG=str(mock_log)),
                                            stdout=mock_out, stderr=subprocess.STDOUT, text=True, stdin=subprocess.DEVNULL)
                surface(folder / 'surface')
                env = quickshell_environment(runtime, folder / 'home', address)
                env['BACKGROUND_HELPER_LOG'] = str(helper_log)
                main = (FIXTURES / 'background_apps_tray.qml').read_text().replace('FAKE_HELPER', str(helper))
                code, logs = run_quickshell(folder, main, env)
                self.assert_passes(code, logs)
                asked = mock_log.read_text().splitlines()
                self.assertEqual((folder / 'tray-item.out').read_text(), '', 'the mock item said nothing')
                self.assertIn('registered', asked, 'the mock item registered with the watcher the shell owns')
                self.assertIn('Event 0 opened', asked, 'its menu was opened when the shell loaded it')
                self.assertNotIn('Activate 0 0', asked, 'Open started the desktop entry instead of activating the item')
                self.assertIn('LAUNCH ' + json.dumps(['/home/xhr1s/.local/bin/desktop-commands', '--notify-errors', 'open-app', 'steam.desktop'], separators=(',', ':')), logs)
                self.assertIn('Event 9 clicked', asked, "Quit clicked the app's own Exit entry")
                sent = helper_log.read_text().splitlines()
                self.assertEqual(sent.count('start'), 2, 'the helper that died was started again')
                self.assertEqual([line for line in sent if line.startswith('{')],
                                 ['{"op":"quit","key":"unit:docker.service"}', '{"op":"die"}'],
                                 'Steam went through its tray, so the helper was asked about Docker only')
            finally:
                if mock is not None and mock.poll() is None:
                    mock.terminate()
                    try:
                        mock.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        mock.kill()
                if bus_pid:
                    os.kill(bus_pid, signal.SIGTERM)
                shutil.rmtree(runtime, ignore_errors=True)


if __name__ == '__main__':
    unittest.main()
