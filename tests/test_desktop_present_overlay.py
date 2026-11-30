"""desktop-present-overlay: the helper behind Super+Shift+I and Super+Shift+K, the palette, the present menu and
desktop-presentation's clean-up.

Two halves, neither reaches the desktop:
- With a scripted Quickshell (`quickshell list` and `ipc` answer from a model of the overlay; the launch only records
  its command line): when it starts the overlay and how, what it asks it, the status file (0600 in a 0700 folder,
  the last tool and colour kept, a crashed overlay's file put right), quit by SIGKILL to the right pid only, idle
  quits, errors and notifications.
- With the real Quickshell, offscreen, in a private runtime folder: the overlay in its test mode (plain windows, no
  compositor) started by the helper's own fallback launch, and through a stand-in for uwsm-app that hands its process
  over to the overlay as the real one does, driven through its IPC target, and ended.

    python3 -m unittest tests.test_desktop_present_overlay -v
"""
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
import io
import json
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import tempfile
import time
import unittest
import warnings
from contextlib import redirect_stderr, redirect_stdout
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
HELPER = ROOT / 'home/.local/bin/desktop-present-overlay'
OVERLAY_DIR = ROOT / 'home/.local/lib/goose-present-overlay'
QUICKSHELL = shutil.which('quickshell')
CONFIG = '/home/xhr1s/.local/lib/goose-present-overlay/shell.qml'


def load():
    loader = SourceFileLoader('desktop_present_overlay_under_test', str(HELPER))
    module = module_from_spec(spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


class FakeOverlay:
    """The overlay as its IPC target answers (the rules are Ink.js's, which tst_present_overlay.qml checks)."""
    def __init__(self, pid, tool='pen', color='ember'):
        self.pid = pid
        self.state = {'ink': False, 'tool': tool, 'color': color, 'keys': False}
        self.answering = True

    def status(self, error=None):
        s = self.state
        value = {'version': 1, 'running': True, 'pid': self.pid, 'screen': 'eDP-1',
                 'ink': {'active': s['ink'], 'tool': s['tool'], 'color': s['color']}, 'keys': {'active': s['keys']},
                 'spotlight': {'active': s['ink'] and s['tool'] == 'spotlight'}, 'updated_at': 1760000000}
        if error:
            value['error'] = error
        return value

    def switch(self, current, action):
        return {'on': True, 'off': False, 'toggle': not current}[action]

    def call(self, function, args):
        s = self.state
        if function == 'ink':
            s['ink'] = self.switch(s['ink'], args[0])
        elif function == 'tool':
            if args[0] not in ('pen', 'highlighter', 'arrow', 'rect', 'laser', 'spotlight', 'eraser'):
                return self.status('Unknown tool')
            s['tool'], s['ink'] = args[0], True
        elif function == 'color':
            s['color'] = args[0]
        elif function == 'keys':
            s['keys'] = self.switch(s['keys'], args[0])
        elif function == 'spotlight':
            shown = s['ink'] and s['tool'] == 'spotlight'
            on = self.switch(shown, args[0])
            if on and not shown:
                s['back'] = s['tool'] if s['ink'] else ''
                s['ink'], s['tool'] = True, 'spotlight'
            elif not on and shown:
                # Back to the tool in hand when it came on while drawing; else drawing ends.
                if s.get('back'):
                    s['tool'] = s['back']
                else:
                    s['ink'], s['tool'] = False, 'pen'
        elif function == 'prefs':
            s['tool'], s['color'] = args
        elif function == 'quit':
            s['ink'] = s['keys'] = False
        return self.status()


class FakeChild:
    """The launch's process as Popen gives it: still running (None) or ended with a code."""
    def __init__(self, code=None):
        self.code = code

    def poll(self):
        return self.code


class FakeQuickshell:
    """`quickshell list --all --json` and `quickshell ipc --pid ...`, and the launch, from a model."""
    def __init__(self, test):
        self.test = test
        self.overlays = {}          # pid -> FakeOverlay
        self.others = []            # other instances listed: (pid, config_path)
        self.calls = []             # every argv run
        self.launches = 0
        self.start_on_launch = True
        self.launch_exit = None     # the launch's exit code (None: still running, as when it became the overlay)
        self.warning = ''           # printed ahead of the listing (Quickshell's locale warning)
        self.next_pid = 4242

    def spawn(self, argv):
        """The launch: started, never waited for."""
        self.calls.append(list(argv))
        m = self.test.module
        self.launches += 1
        # Nothing private in the launch: the overlay's own fixed command line.
        self.test.assertEqual(argv, m.launch_command())
        if self.start_on_launch:
            self.overlays[self.next_pid] = FakeOverlay(self.next_pid)
            self.next_pid += 1
        return FakeChild(self.launch_exit)

    def __call__(self, argv, timeout):
        self.calls.append(list(argv))
        m = self.test.module
        out, code = '', 0
        if argv[:4] == [m.QUICKSHELL, 'list', '--all', '--json']:
            listed = [{'config_path': str(m.CONFIG), 'id': 'x%d' % pid, 'pid': pid} for pid in self.overlays]
            listed += [{'config_path': path, 'id': 'o%d' % pid, 'pid': pid} for pid, path in self.others]
            out = self.warning + (json.dumps(listed) if listed else 'No running instances.')
        elif argv[:3] == [m.QUICKSHELL, 'ipc', '--pid']:
            overlay = self.overlays.get(int(argv[3]))
            if overlay is None or not overlay.answering:
                code, out = 1, ''
            elif argv[4] == 'show':
                out = 'target presentOverlay\n  function ink(action: string): string\n'
            else:
                self.test.assertEqual(argv[4:7], ['call', 'presentOverlay', '--'])
                out = json.dumps(overlay.call(argv[7], argv[8:]))
        else:
            raise AssertionError('unexpected command %r' % argv)
        return subprocess.CompletedProcess(argv, code, out, '')

    def ipc(self):
        """The IPC calls made, as [function, args...]."""
        return [argv[7:] for argv in self.calls if len(argv) > 7 and argv[4] == 'call']


class HelperTest(unittest.TestCase):
    def setUp(self):
        self.module = load()
        self.folder = Path(tempfile.mkdtemp(prefix='present-overlay-'))
        self.addCleanup(shutil.rmtree, self.folder, True)
        runtime = self.folder / 'runtime'
        runtime.mkdir(mode=0o700)
        m = self.module
        state = runtime / 'desktop-present-overlay'
        for name, value in {'RUNTIME': runtime, 'STATE': state, 'STATUS': state / 'status.json', 'LOCK': state / 'cli.lock',
                            'START_TIMEOUT': 0.3, 'POLL': 0.001, 'PROC': self.folder / 'proc'}.items():
            patcher = mock.patch.object(m, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.qs = FakeQuickshell(self)
        for name, value in {'run': self.qs, 'spawn': self.qs.spawn, 'notify': mock.MagicMock()}.items():
            patcher = mock.patch.object(m, name, value)
            setattr(self, name, patcher.start())
            self.addCleanup(patcher.stop)
        access = mock.patch.object(m.os, 'access', side_effect=lambda path, mode: path == m.UWSM_APP or os.access(path, mode))
        access.start()
        self.addCleanup(access.stop)
        self.killed = []
        kill = mock.patch.object(m.os, 'kill', side_effect=self.fake_kill)
        kill.start()
        self.addCleanup(kill.stop)

    def fake_kill(self, pid, sig):
        self.assertEqual(sig, signal.SIGKILL)
        self.killed.append(pid)
        self.qs.overlays.pop(pid, None)
        shutil.rmtree(self.folder / 'proc' / str(pid), ignore_errors=True)

    def proc(self, pid, config=CONFIG):
        folder = self.folder / 'proc' / str(pid)
        folder.mkdir(parents=True, exist_ok=True)
        (folder / 'cmdline').write_bytes(b'\0'.join([b'/usr/bin/quickshell', b'--no-duplicate', b'--path',
                                                     config.encode()]) + b'\0')

    def main(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            try:
                code = self.module.main(list(argv))
            except SystemExit as exit:
                code = exit.code
        return code, out.getvalue(), err.getvalue()

    def status_file(self):
        path = self.module.STATUS
        info = path.stat()
        self.assertEqual(stat.S_IMODE(info.st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(path.parent.stat().st_mode), 0o700)
        return json.loads(path.read_text())

    # ---- Starting

    def test_the_launch_is_an_app_scope_with_a_fixed_command_line(self):
        m = self.module
        overlay = ['/usr/bin/env', 'QS_DISABLE_CRASH_HANDLER=1', 'QS_DISABLE_FILE_WATCHER=1', 'QS_NO_RELOAD_POPUP=1',
                   '/usr/bin/quickshell', '--no-duplicate', '--path', CONFIG]
        self.assertEqual(m.launch_command(), ['/usr/bin/uwsm-app', '-a', 'goose-present-overlay', '--'] + overlay)
        self.assertEqual(str(m.CONFIG), CONFIG)
        # Outside a uwsm session: the overlay on its own.
        with mock.patch.object(m.os, 'access', return_value=False):
            self.assertEqual(m.launch_command(), overlay)

    def test_the_launch_is_never_waited_for(self):
        """uwsm-app ends in `exec systemd-run --user --scope ... -- COMMAND`, so its process becomes the overlay:
        the launch is started in a session of its own with no pipes, and the helper only looks for the overlay."""
        m = load()          # its own spawn (setUp scripts this module's)
        with mock.patch.object(m.subprocess, 'Popen') as popen, mock.patch.object(m.subprocess, 'run') as run:
            m.spawn(['/usr/bin/true'])
        run.assert_not_called()
        (argv,), options = popen.call_args
        self.assertEqual(argv, ['/usr/bin/true'])
        self.assertEqual({name: options[name] for name in ('stdin', 'stdout', 'stderr', 'start_new_session')},
                         {'stdin': subprocess.DEVNULL, 'stdout': subprocess.DEVNULL, 'stderr': subprocess.DEVNULL,
                          'start_new_session': True})
        self.assertEqual(options['env']['PATH'], '/usr/bin')
        self.assertNotIn('timeout', options)

    def test_a_launch_that_fails_at_once_is_reported_at_once(self):
        self.qs.start_on_launch = False
        self.qs.launch_exit = 1
        with mock.patch.object(self.module, 'START_TIMEOUT', 30):
            begun = time.monotonic()
            code, _, err = self.main('ink', 'on')
        self.assertEqual(code, 1)
        self.assertIn("Couldn't start. Try again.", err)
        self.assertLess(time.monotonic() - begun, 5, 'no wait for the start timeout')

    def test_a_launch_that_found_an_overlay_already_there(self):
        # --no-duplicate ends the launch with 0 when the overlay is already up; the helper keeps looking.
        self.qs.launch_exit = 0
        code, _, err = self.main('keys', 'on')
        self.assertEqual((code, err), (0, ''))
        self.assertTrue(self.qs.overlays[4242].state['keys'])

    def test_drawing_starts_the_overlay_then_turns_on(self):
        code, out, err = self.main('ink', 'on')
        self.assertEqual((code, err), (0, ''))
        self.assertEqual(self.qs.launches, 1)
        self.assertEqual(self.qs.ipc(), [['ink', 'on']], 'a first start has no remembered tool or colour to send')
        self.assertTrue(self.qs.overlays[4242].state['ink'])
        # The helper made the status file (0600) before the overlay could write it.
        self.assertEqual(self.status_file()['running'], False)

    def test_a_running_overlay_takes_the_command_as_it_is(self):
        self.qs.overlays[7] = FakeOverlay(7)
        for argv, expected in ((('keys', 'toggle'), ['keys', 'toggle']), (('ink', 'toggle'), ['ink', 'toggle']),
                               (('ink', 'tool', 'laser'), ['tool', 'laser']), (('ink', 'color', 'red'), ['color', 'red']),
                               (('ink', 'undo'), ['undo']), (('ink', 'clear'), ['clear']),
                               (('spotlight', 'off'), ['spotlight', 'off'])):
            self.qs.calls = []
            code, _, err = self.main(*argv)
            self.assertEqual((code, err), (0, ''), argv)
            self.assertEqual(self.qs.ipc(), [expected])
        self.assertEqual(self.qs.launches, 0)
        self.assertNotIn('show', [argv[4] for argv in self.qs.calls if argv[1] == 'ipc'], 'no extra round trips')

    def test_turning_off_what_does_not_run_starts_nothing(self):
        for argv in (('ink', 'off'), ('keys', 'off'), ('spotlight', 'off'), ('ink', 'undo'), ('ink', 'clear'), ('quit',)):
            code, _, err = self.main(*argv)
            self.assertEqual((code, err), (0, ''), argv)
        self.assertEqual(self.qs.launches, 0)
        self.assertEqual(self.qs.ipc(), [])

    def test_a_toggle_without_an_overlay_turns_on(self):
        for area, check in (('keys', lambda o: o.state['keys']), ('spotlight', lambda o: o.state['tool'] == 'spotlight')):
            with self.subTest(area=area):
                self.qs.overlays.clear()
                self.qs.calls = []
                code, _, _ = self.main(area, 'toggle')
                self.assertEqual(code, 0)
                self.assertEqual(self.qs.ipc()[-1], [area, 'on'])
                self.assertTrue(check(list(self.qs.overlays.values())[-1]))

    def test_the_last_tool_and_colour_carry_over_to_a_new_overlay(self):
        code, _, _ = self.main('ink', 'color', 'yellow')
        self.assertEqual(code, 0)
        self.assertEqual(self.qs.launches, 0, 'a colour alone starts nothing')
        self.assertEqual(self.status_file()['ink']['color'], 'yellow')
        self.main('ink', 'tool', 'highlighter')
        overlay = self.qs.overlays[4242]
        self.assertEqual(self.qs.ipc(), [['prefs', 'pen', 'yellow'], ['tool', 'highlighter']])
        self.assertEqual((overlay.state['tool'], overlay.state['color']), ('highlighter', 'yellow'))

    def test_only_this_config_counts(self):
        self.qs.others = [(9, '/home/xhr1s/.config/quickshell/shell.qml'), (10, '/tmp/elsewhere/shell.qml')]
        code, _, _ = self.main('keys', 'on')
        self.assertEqual(code, 0)
        self.assertEqual(self.qs.launches, 1)
        pids = [int(argv[3]) for argv in self.qs.calls if argv[1] == 'ipc']
        self.assertTrue(pids and set(pids) == {4242}, 'only the overlay is ever called')
        self.assertTrue(all('--path' not in argv[:3] for argv in self.qs.calls if argv[1] == 'ipc'), 'by pid, never --path')

    def test_an_overlay_that_never_answers_is_an_error_with_a_notification(self):
        self.qs.start_on_launch = False
        code, _, err = self.main('--notify-errors', 'ink', 'on')
        self.assertEqual(code, 1)
        self.assertIn("Couldn't start. Try again.", err)
        self.notify.assert_called_once_with('Drawing on screen', "Couldn't start. Try again.")
        code, _, err = self.main('keys', 'on')
        self.assertEqual(code, 1)
        self.assertEqual(self.notify.call_count, 1, 'no notification without --notify-errors')

    def test_a_refused_command_fails(self):
        self.qs.overlays[7] = FakeOverlay(7)
        with mock.patch.object(self.module, 'TOOLS', self.module.TOOLS + ('brush',)):
            code, _, err = self.main('ink', 'tool', 'brush')
        self.assertEqual(code, 1)
        self.assertIn('Unknown tool', err)

    def test_usage_errors(self):
        for argv in (('ink', 'tool', 'brush'), ('ink', 'color', 'blue'), ('keys', 'maybe'), ('dance',), ()):
            code, _, _ = self.main(*argv)
            self.assertEqual(code, 2, argv)
        self.assertEqual(self.qs.calls, [])

    # ---- Status

    def test_status_reads_the_running_overlay(self):
        self.qs.overlays[7] = FakeOverlay(7)
        self.qs.overlays[7].state.update(ink=True, tool='arrow', color='red', keys=True)
        code, out, _ = self.main('status')
        self.assertEqual((code, out.strip()), (0, 'Drawing with arrows in red · Shortcut keys on'))
        code, out, _ = self.main('status', '--json')
        self.assertEqual(json.loads(out)['ink'], {'active': True, 'tool': 'arrow', 'color': 'red'})
        self.qs.overlays[7].state.update(tool='spotlight', keys=False)
        self.assertEqual(self.main('status')[1].strip(), 'Spotlight on')
        self.qs.overlays[7].state.update(tool='laser')
        self.assertEqual(self.main('status')[1].strip(), 'Laser pointer in red')

    def test_a_stale_status_is_put_right(self):
        m = self.module
        m.private_dir()
        stale = m.blank_status()
        stale.update(running=True, pid=999)
        stale['ink'].update(active=True, tool='rect', color='white')
        m.write_status(stale)
        code, out, _ = self.main('status')
        self.assertEqual((code, out.strip()), (0, 'Off'))
        fixed = self.status_file()
        self.assertEqual((fixed['running'], fixed['pid'], fixed['ink']), (False, None, {'active': False, 'tool': 'rect', 'color': 'white'}))

    def stale(self, **over):
        """The file a crashed overlay leaves: it says it runs, draws with the spotlight and shows keys."""
        m = self.module
        m.private_dir()
        stale = m.blank_status()
        stale.update(running=True, pid=999)
        stale['ink'].update(active=True, tool=over.get('tool', 'highlighter'), color='yellow')
        stale['keys']['active'] = True
        stale['spotlight']['active'] = over.get('tool') == 'spotlight'
        m.write_status(stale)

    def test_any_command_puts_a_crashed_overlays_file_right(self):
        """The present menu reads the file: after a crash it must not keep offering to stop drawing or hide keys."""
        for argv in (('ink', 'off'), ('ink', 'undo'), ('ink', 'clear'), ('keys', 'off'), ('spotlight', 'off'),
                     ('ink', 'color', 'red')):
            with self.subTest(argv=argv):
                self.stale()
                code, _, err = self.main(*argv)
                self.assertEqual((code, err), (0, ''))
                fixed = self.status_file()
                self.assertEqual((fixed['running'], fixed['pid'], fixed['ink']['active'], fixed['keys']['active'],
                                  fixed['spotlight']['active']), (False, None, False, False, False))
                self.assertEqual(fixed['ink']['tool'], 'highlighter', 'the last tool is kept')
        self.assertEqual(self.qs.launches, 0)
        self.assertEqual(self.qs.ipc(), [])

    def test_a_live_overlays_file_is_left_alone(self):
        # `quickshell list` may fail for a moment; a pid that still is the overlay keeps its file.
        self.stale()
        self.proc(999)
        self.qs.calls = []
        with mock.patch.object(self.module, 'running', return_value=None):
            self.assertEqual(self.main('ink', 'off')[0], 0)
        self.assertTrue(self.status_file()['running'])

    def test_a_new_drawing_never_starts_with_the_spotlight_or_the_eraser(self):
        for tool, kept in (('spotlight', 'pen'), ('eraser', 'pen'), ('laser', 'laser'), ('rect', 'rect')):
            with self.subTest(tool=tool):
                self.stale(tool=tool)
                self.main('status')
                self.assertEqual(self.status_file()['ink']['tool'], kept)

    def test_a_listing_after_a_warning(self):
        """With a caller's non-UTF-8 locale Quickshell warns on stdout first (children get C.UTF-8 now, but an
        older Quickshell, or another warning, must not break the helper)."""
        self.qs.warning = ('\x1b[33m  WARN\x1b[0m: Detected locale "C" with character encoding "ANSI_X3.4-1968", '
                           'which is not UTF-8.\nQt depends on a UTF-8 locale, and has switched to "C.UTF-8" instead.\n')
        self.assertEqual(self.module.instances(), [])
        self.assertEqual(self.main('quit'), (0, '', ''))
        self.qs.overlays[7] = FakeOverlay(7)
        self.assertEqual(self.module.instances(), [7])
        for junk in ('{"pid": 7}', '[1, 2', 'null'):
            with mock.patch.object(self.module, 'run', return_value=subprocess.CompletedProcess([], 0, junk, '')):
                self.assertEqual(self.module.instances(), [], junk)

    def test_failures_notify_as_presenting(self):
        # goose-notify shows only app name Presenting with category goose.presenting while presentation mode hides banners.
        argv = self.module.notify_command('Drawing on screen', "Couldn't start. Try again.")
        self.assertEqual(argv[:3], ['/usr/bin/notify-send', '--app-name=Presenting', '--category=goose.presenting'])
        self.assertEqual(argv[-3:], ['--', 'Drawing on screen', "Couldn't start. Try again."])

    def test_junk_status_files_are_ignored(self):
        m = self.module
        m.private_dir()
        for junk in ('{', '[]', json.dumps({'version': 2}), json.dumps(dict(m.blank_status(), ink={'active': 1})),
                     'x' * (m.MAX_STATUS + 10)):
            m.STATUS.write_text(junk)
            self.assertIsNone(m.read_status(), junk[:30])
        m.STATUS.unlink()
        os.symlink(self.folder / 'elsewhere.json', m.STATUS)
        (self.folder / 'elsewhere.json').write_text(json.dumps(m.blank_status()))
        self.assertIsNone(m.read_status(), 'a symlink is never followed')

    # ---- Quit

    def test_quit_switches_everything_off_then_kills_by_pid(self):
        self.qs.overlays[7] = FakeOverlay(7, tool='highlighter', color='red')
        self.qs.overlays[7].state.update(ink=True, keys=True)
        self.proc(7)
        code, _, err = self.main('quit')
        self.assertEqual((code, err), (0, ''))
        self.assertEqual(self.qs.ipc(), [['quit']])
        self.assertEqual(self.killed, [7])
        status = self.status_file()
        self.assertEqual((status['running'], status['pid'], status['ink']['active'], status['keys']['active']),
                         (False, None, False, False))
        self.assertEqual((status['ink']['tool'], status['ink']['color']), ('pen', 'ember'),
                         'the overlay wrote no status here; the blank one is kept')

    def test_quit_never_signals_a_pid_that_is_no_longer_the_overlay(self):
        self.qs.overlays[7] = FakeOverlay(7)
        self.proc(7, config='/usr/bin/firefox')
        self.assertEqual(self.main('quit')[0], 0)
        self.assertEqual(self.killed, [])
        self.assertFalse(self.module.is_overlay(8), 'no such process')

    def test_an_idle_quit_leaves_an_overlay_in_use(self):
        self.qs.overlays[7] = FakeOverlay(7)
        self.qs.overlays[7].state['keys'] = True
        self.proc(7)
        self.assertEqual(self.main('quit', '--if-idle')[0], 0)
        self.assertEqual(self.killed, [])
        self.qs.overlays[7].state['keys'] = False
        self.assertEqual(self.main('quit', '--if-idle')[0], 0)
        self.assertEqual(self.killed, [7])

    def test_children_get_a_bare_environment_with_the_runtime_folder(self):
        m = self.module
        with mock.patch.dict(os.environ, {'PATH': '/opt/evil', 'SECRET_TOKEN': 'x', 'HOME': '/home/u',
                                          'LD_PRELOAD': '/tmp/x.so', 'LC_ALL': 'C', 'LC_CTYPE': 'POSIX'}, clear=True):
            env = m.environment()
        self.assertEqual(env['PATH'], '/usr/bin')
        self.assertEqual(env['XDG_RUNTIME_DIR'], str(m.RUNTIME))
        self.assertEqual(env['LC_ALL'], 'C.UTF-8', "a caller's non-UTF-8 locale never reaches Quickshell")
        self.assertNotIn('LC_CTYPE', env)
        self.assertNotIn('SECRET_TOKEN', env)
        self.assertNotIn('LD_PRELOAD', env)
        self.assertEqual(env['HOME'], '/home/u')

    def test_the_lock_serialises_helpers(self):
        m = self.module
        with m.Locked():
            with mock.patch.object(m, 'START_TIMEOUT', -4.99):
                code, _, err = self.main('keys', 'on')
        self.assertEqual(code, 1)
        self.assertIn('Still busy with the last request. Try again.', err)
        self.assertEqual(stat.S_IMODE(m.LOCK.stat().st_mode), 0o600)


@unittest.skipUnless(QUICKSHELL, 'needs quickshell')
class RealOverlayTest(unittest.TestCase):
    """The helper against the real overlay, offscreen in its test mode, in a private runtime folder."""

    def setUp(self):
        self.module = load()
        # The launch is never waited for (it becomes the overlay), so Popen's reminder that it still runs is expected.
        catcher = warnings.catch_warnings()
        catcher.__enter__()
        self.addCleanup(catcher.__exit__, None, None, None)
        warnings.filterwarnings('ignore', r'subprocess \d+ is still running', ResourceWarning)
        # Short: socket paths are limited to 108 bytes.
        self.runtime = Path(tempfile.mkdtemp(prefix='po-', dir='/tmp'))
        home = Path(tempfile.mkdtemp(prefix='present-overlay-home-'))
        self.addCleanup(shutil.rmtree, self.runtime, True)
        self.addCleanup(shutil.rmtree, home, True)
        os.chmod(self.runtime, 0o700)
        # A copy of the overlay, so its config path is the copy's (the kit through the repo's own).
        surface = home / 'goose-present-overlay'
        surface.mkdir()
        for item in OVERLAY_DIR.iterdir():
            if item.name == 'style':
                (surface / 'style').symlink_to(ROOT / 'home/.local/lib/goose-style', target_is_directory=True)
            elif item.is_file():
                shutil.copy2(item, surface / item.name)
        config = surface / 'shell.qml'
        overlay = ['/usr/bin/env', 'QT_QPA_PLATFORM=offscreen', 'QT_QUICK_BACKEND=software', 'GOOSE_PRESENT_OVERLAY_TEST=1',
                   'QS_DISABLE_CRASH_HANDLER=1', 'QS_DISABLE_FILE_WATCHER=1', 'NO_AT_BRIDGE=1',
                   QUICKSHELL, '--no-duplicate', '--path', str(config)]
        self.state = self.runtime / 'desktop-present-overlay'
        env = {'PATH': '/usr/bin', 'HOME': str(home), 'XDG_RUNTIME_DIR': str(self.runtime),
               'XDG_CACHE_HOME': str(home / 'cache'), 'XDG_STATE_HOME': str(home / 'state'),
               'XDG_DATA_HOME': str(home / 'data'), 'XDG_CONFIG_HOME': str(home / 'config'),
               'DBUS_SESSION_BUS_ADDRESS': 'unix:path=%s/no-bus' % self.runtime, 'LC_ALL': 'C'}
        self.patches = {'RUNTIME': self.runtime, 'STATE': self.state, 'STATUS': self.state / 'status.json',
                        'LOCK': self.state / 'cli.lock', 'CONFIG': config, 'UWSM_APP': str(self.runtime / 'no-uwsm-app'),
                        'OVERLAY': overlay, 'START_TIMEOUT': 30}
        self.env = env

    def tearDown(self):
        with mock.patch.dict(os.environ, self.env, clear=True), mock.patch.multiple(self.module, **self.patches):
            for pid in self.module.instances():
                os.kill(pid, signal.SIGKILL)

    def written(self, check):
        # The overlay writes its file 40 ms after a change.
        for _ in range(100):
            value = json.loads((self.state / 'status.json').read_text())
            if check(value):
                return value
            time.sleep(0.03)
        return value

    def test_the_helper_starts_drives_and_ends_a_real_overlay(self):
        module, state = self.module, self.state
        with mock.patch.dict(os.environ, self.env, clear=True), \
                mock.patch.multiple(module, **self.patches), mock.patch.object(module, 'notify'):
            self.assertEqual(module.main(['ink', 'color', 'red']), 0)
            self.assertEqual(module.main(['ink', 'tool', 'arrow']), 0)
            pids = module.instances()
            self.assertEqual(len(pids), 1)
            pid = pids[0]
            status = self.written(lambda value: value['ink']['active'])
            self.assertEqual(stat.S_IMODE((state / 'status.json').stat().st_mode), 0o600,
                             "the overlay's atomic writes keep the helper's 0600")
            self.assertEqual((status['running'], status['pid']), (True, pid))
            self.assertEqual(status['ink'], {'active': True, 'tool': 'arrow', 'color': 'red'},
                             'the colour chosen before the overlay ran carried over')
            self.assertEqual(module.main(['keys', 'toggle']), 0)
            self.assertEqual(module.main(['spotlight', 'on']), 0)
            answer = module.call(pid, 'status')
            self.assertEqual((answer['keys']['active'], answer['spotlight']['active'], answer['ink']['tool']),
                             (True, True, 'spotlight'))
            self.assertEqual(module.main(['spotlight', 'off']), 0)
            self.assertEqual(module.call(pid, 'status')['ink'], {'active': True, 'tool': 'arrow', 'color': 'red'},
                             'the spotlight turned on while drawing goes back to the arrow')
            self.assertEqual(module.main(['spotlight', 'on']), 0)
            self.assertEqual(module.main(['ink', 'off']), 0)
            self.assertFalse(module.call(pid, 'status')['ink']['active'])
            after = self.written(lambda value: not value['ink']['active'])
            self.assertEqual((after['ink']['active'], after['keys']['active']), (False, True))
            self.assertEqual(module.main(['quit']), 0)
            self.assertEqual(module.instances(), [])
            self.assertFalse(module.is_overlay(pid))
            final = json.loads((state / 'status.json').read_text())
            self.assertEqual((final['running'], final['ink']['tool'], final['ink']['color']), (False, 'arrow', 'red'),
                             'the last drawing tool is remembered, never the spotlight')

    def test_a_launch_through_uwsm_app_returns_once_the_overlay_answers(self):
        """uwsm-app ends in `exec systemd-run --user --scope ... -- COMMAND`, and the scope's command runs in that
        same process: the launch becomes the overlay. The stand-in does the same (exec), so a helper that waited for
        the launch would wait for as long as the overlay runs."""
        standin = self.runtime / 'uwsm-app'
        standin.write_text('#!/bin/sh\n# As the real one: -a NAME -- COMMAND, and the command takes over this process.\n'
                           '[ "$1" = "-a" ] && [ "$2" = "goose-present-overlay" ] && [ "$3" = "--" ] || exit 64\n'
                           'shift 3\nexec "$@"\n')
        standin.chmod(0o755)
        self.patches['UWSM_APP'] = str(standin)
        module = self.module
        with mock.patch.dict(os.environ, self.env, clear=True), \
                mock.patch.multiple(module, **self.patches), mock.patch.object(module, 'notify') as notify:
            begun = time.monotonic()
            self.assertEqual(module.main(['keys', 'on']), 0)
            self.assertLess(time.monotonic() - begun, 10, 'the helper never waits for the launch to end')
            notify.assert_not_called()
            pids = module.instances()
            self.assertEqual(len(pids), 1)
            self.assertTrue(module.call(pids[0], 'status')['keys']['active'])
            self.assertEqual(module.main(['quit']), 0)
            self.assertEqual(module.instances(), [])


if __name__ == '__main__':
    unittest.main()
