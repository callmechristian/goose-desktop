"""The resident launcher end to end, as the desktop runs it: the repo's goose-pick and
desktop-commands against the repo's resident palette, on a private offscreen Quickshell (the
scratch copy of tests/qml/check_resident.py: Launcher.qml's PanelWindow swapped for a
FloatingWindow, its own runtime, config and cache folders, no display, Wayland, Hyprland or
session bus).

- The palette lists every mode through tests/dry-desktop-commands: the repo's desktop-commands on a
  temporary home folder, which records what it would start instead of starting it.
- goose-pick runs as a menu runs it, against the palette's socket (the chosen row or its index,
  typed text, a text prompt, cancel, a newer menu, SIGTERM) and, without the palette, becomes a
  fake fuzzel.
- desktop-commands menu|apps|actions|keys open the palette through the socket (the compositor is
  a stand-in that only takes the palette's window), and a chosen row runs desktop-commands by its
  identity (C6), which accepts it: the app is installed, the action is in the catalogue, the file
  (asked of the palette by a one-time token: its path never shows in a command line) passes
  open-file's checks (a file replaced since it was listed, or one never listed, does not).
- The resident's own scenarios (tests/qml/check_resident.py) run as well.
Skipped without Quickshell.

    python3 -m unittest discover -s tests          # from the repo root
"""
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
QUICKSHELL = '/usr/bin/quickshell'
GOOSE_PICK = ROOT / 'home/.local/bin/goose-pick'
DRY = ROOT / 'tests/dry-desktop-commands'
SESSION = ('WAYLAND_DISPLAY', 'DISPLAY', 'HYPRLAND_INSTANCE_SIGNATURE', 'DBUS_SESSION_BUS_ADDRESS')


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(name, loader)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module                  # dataclasses resolve their module while loading
    loader.exec_module(module)
    return module


cr = load('check_resident_under_test', ROOT / 'tests/qml/check_resident.py')
dc = load('desktop_commands_integration', ROOT / 'home/.local/bin/desktop-commands')
dc.CATALOGUE = ROOT / 'home/.local/share/xhr1s-desktop/commands.json'
dc.FILE_SEARCH = ROOT / 'home/.local/bin/desktop-file-search'
dc.LUCIDE_FILE = ROOT / 'home/.local/lib/goose-style/lucide.py'
dc.GOOSE_PICK = GOOSE_PICK

# Stands in for /usr/bin/fuzzel: records its argv, pid and stdin, then answers as told.
FAKE_FUZZEL = '''#!/usr/bin/python3 -I
import json, os, sys
data = sys.stdin.buffer.read()
with open(os.environ['FAKE_FUZZEL_RECORD'], 'w') as record:
    json.dump({'argv': sys.argv[1:], 'pid': os.getpid(), 'stdin': data.decode('utf-8', 'surrogateescape')}, record)
sys.stdout.write(os.environ.get('FAKE_FUZZEL_OUT', ''))
'''
POWER = b''.join(b'%s\0icon\x1f%s\n' % row for row in (
    (b'Lock screen', b'system-lock-screen'), (b'Sleep', b'system-suspend'), (b'Hibernate', b'system-suspend-hibernate'),
    (b'Restart', b'system-reboot'), (b'Shut down', b'system-shutdown')))
POWER_ARGV = ['--dmenu', '--only-match', '--log-level=none', '--log-no-syslog', '--layer=overlay', '--width=70',
              '--prompt=Power: ', '--mesg=AC · 100% · full', '--goose-icon=power']
WORKSPACES = b''.join(b'%d\0icon\x1flayers\n' % number for number in range(1, 11))


@unittest.skipUnless(os.access(QUICKSHELL, os.X_OK), 'needs Quickshell')
class LauncherIntegrationTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix='launcher-integration-')
        folder = Path(cls.tmp.name)
        cls.home = folder / 'home'
        for path in ('Documents/report.pdf', 'Documents/run.sh', 'Documents/draft.txt', '.ssh/id',
                     'Projects/app/node_modules/x.js'):
            (cls.home / path).parent.mkdir(parents=True, exist_ok=True)
            (cls.home / path).write_text('x')
        (cls.home / 'Documents/run.sh').chmod(0o755)
        (cls.home / 'Music').mkdir()
        cls.fuzzel = folder / 'fuzzel'
        cls.fuzzel.write_text(FAKE_FUZZEL)
        cls.fuzzel.chmod(0o755)
        cls.fuzzel_record = folder / 'fuzzel.json'
        cls.log = folder / 'dry.log'
        cls.log.write_text('')
        # The resident's runtime folder (its socket) under /tmp, whatever TMPDIR is: 108 bytes at most.
        with mock.patch.dict(os.environ, {'GOOSE_CHECK_TMP': '/tmp'}):
            cls.resident = cr.Resident(folder / 'resident', {})
        cls.resident.env.update(GOOSE_LAUNCHER_COMMANDS=str(DRY), DRY_LOG=str(cls.log), DRY_HOME=str(cls.home))
        try:
            cls.resident.start()
        except BaseException:
            cls.resident.stop()
            cls.tmp.cleanup()
            raise
        cls.payloads = {mode: cls.payload(mode) for mode in ('menu', 'apps', 'actions', 'keys')}

    @classmethod
    def tearDownClass(cls):
        cls.resident.stop()
        cls.tmp.cleanup()

    @classmethod
    def payload(cls, mode):
        """What `entries <mode>` lists, as the resident fetched it."""
        env = {key: value for key, value in cls.resident.env.items() if key != 'DRY_LOG'}
        result = subprocess.run([str(DRY), 'entries', mode], env=env, capture_output=True, text=True, timeout=60)
        if result.returncode:
            raise AssertionError(f'entries {mode}: {result.stderr}')
        return json.loads(result.stdout)

    def tearDown(self):
        if self.status()['ready']:
            self.resident.ipc('dismiss')
        self.closed()
        if self.fuzzel_record.exists():
            self.fuzzel_record.unlink()

    # ---- the palette
    def status(self):
        state = self.resident.status()
        self.assertIsNotNone(state, 'the resident answers its IPC')
        return state

    def closed(self):
        cr.wait(lambda: not self.status()['ready'], 5, 'the palette to close')

    def shown(self, process=None):
        """The pick on the palette, its entrance done (goose-pick still waiting for an answer)."""
        def up():
            if process is not None and process.poll() is not None:
                raise AssertionError(f'goose-pick exited with {process.returncode}')
            state = self.resident.status()
            return state and state['ready'] and state['pick'] and state['unfold'] >= 1
        cr.wait(up, 10, 'the pick to show')
        return self.status()

    def query(self, text):
        self.resident.ipc('query', text)
        cr.wait(lambda: self.status()['queryLength'] == len(text), 5, 'the query')

    # ---- goose-pick, as a menu runs it
    def goose_pick(self, argv, rows=b'', **extra):
        env = {'PATH': '/usr/bin:/bin', 'LANG': 'C.UTF-8', 'XDG_RUNTIME_DIR': str(self.resident.runtime),
               'GOOSE_PICK_SOCKET': str(self.resident.socket), 'GOOSE_PICK_FUZZEL': str(self.fuzzel),
               'FAKE_FUZZEL_RECORD': str(self.fuzzel_record), **extra}
        process = subprocess.Popen([str(GOOSE_PICK), *argv], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.DEVNULL, env=env)
        process.stdin.write(rows)
        process.stdin.close()
        self.addCleanup(lambda: process.poll() is None and process.kill())
        return process

    @staticmethod
    def answer(process):
        out = process.stdout.read()
        status = process.wait(10)
        process.stdout.close()
        return status, out

    # ---- desktop-commands in this process, as the dock or a catalogue entry runs it
    def commands(self):
        """desktop-commands with this resident's socket and a stand-in compositor that only takes
        the palette's window (C2); the one-shot launcher and launching are refused."""
        environment = mock.patch.dict(os.environ, {
            'XDG_RUNTIME_DIR': str(self.resident.runtime), 'GOOSE_PICK_SOCKET': str(self.resident.socket),
            'GOOSE_PICK_FUZZEL': str(self.fuzzel), 'FAKE_FUZZEL_RECORD': str(self.fuzzel_record),
            'HYPRLAND_INSTANCE_SIGNATURE': 'not-a-session'})
        environment.start()
        self.addCleanup(environment.stop)
        for name in SESSION[:2]:
            os.environ.pop(name, None)
        self.compositor, self.launched = [], []

        def ipc(expression):
            self.compositor.append(expression)
            if expression != dc.PALETTE_TARGET:
                raise AssertionError('only the palette window may reach the compositor')
            return 'SET'

        for name, effect in (('ipc', ipc), ('show', AssertionError('the one-shot launcher opened')),
                             ('unfolding_pick', AssertionError('the one-shot launcher opened')),
                             ('launch', lambda argv, managed=True: self.launched.append(argv))):
            patcher = mock.patch.object(dc, name, side_effect=effect)
            patcher.start()
            self.addCleanup(patcher.stop)

    def calls(self):
        return [json.loads(line) for line in self.log.read_text().splitlines() if line.strip()]

    def runs(self):
        """What the palette ran: desktop-commands' calls other than its lists."""
        return [call for call in self.calls() if call['argv'][:1] != ['entries']]

    def run_row(self, mode, query):
        """Choose the first row the query ranks in that mode: the call it made (once the palette
        has faded, so it is closed by then, unless the call opened it again)."""
        before = len(self.runs())
        self.resident.ipc('openMode', mode)
        self.query(query)
        self.assertGreater(self.status()['count'], 0, query)
        self.resident.ipc('accept')
        cr.wait(lambda: len(self.runs()) > before, 10, f'{query!r} to run')
        return self.runs()[before]

    def test_desktop_commands_opens_each_mode_on_the_palette(self):
        self.commands()
        ran = len(self.runs())
        for mode in ('menu', 'apps', 'actions', 'keys'):
            with self.subTest(mode=mode):
                del self.compositor[:]
                self.assertEqual(dc.main([mode]), 0)
                self.assertEqual(self.compositor, [dc.PALETTE_TARGET] if mode in ('menu', 'actions') else [])
                state = self.status()
                self.assertTrue(state['ready'] and state['mode'] == mode and not state['pick'], state)
                self.assertEqual(state['rows'], len(self.payloads[mode]['entries']))
                self.resident.ipc('dismiss')
                self.closed()
        kinds = {row['kind'] for row in self.payloads['menu']['entries']}
        self.assertEqual(kinds, {'action', 'app', 'file', 'folder'} if self.payloads['apps']['entries']
                         else {'action', 'file', 'folder'})
        self.assertEqual(self.runs()[ran:], [], 'opening a mode runs nothing')

    def test_a_changed_or_never_listed_file_is_refused(self):
        """open-file takes only a file the palette listed, unchanged since: a row whose file was
        replaced meanwhile is refused (the user hears why), and so is a request for a file the
        palette never lists (a hidden one), whatever identity it brings."""
        fetched = len([call for call in self.calls() if call['argv'][:2] == ['entries', 'menu']])
        self.resident.ipc('openMode', 'menu')
        cr.wait(lambda: len([call for call in self.calls() if call['argv'][:2] == ['entries', 'menu']]) > fetched, 10,
                "the open's background refresh")
        time.sleep(0.5)                 # it reached the palette, which lists the file as it was
        draft = self.home / 'Documents/draft.txt'
        (self.home / 'Documents/draft.new').write_text('another file')     # both at once: a new inode
        os.replace(self.home / 'Documents/draft.new', draft)
        before = len(self.runs())
        self.query('Documents/draft.txt')
        self.resident.ipc('accept')
        cr.wait(lambda: len(self.runs()) > before, 10, 'the row to run')
        call = self.runs()[before]
        self.assertEqual((call['argv'][1], call['status'], len(call['ran'])), ('open-file', 1, 1))
        self.assertEqual(call['ran'][0][:4], ['/usr/bin/notify-send', '--app-name=Desktop commands', '--',
                                              'Desktop commands'])
        self.assertIn('changed', call['ran'][0][-1])

        hidden = os.lstat(self.home / '.ssh/id')
        result = subprocess.run([str(DRY), '--notify-errors', 'open-file', '--root', '%d:%d' % tuple(self.payloads['menu']['root']),
                                 '--entry', f'{hidden.st_dev}:{hidden.st_ino}', '--kind', 'file', '--', '.ssh', 'id'],
                                env=self.resident.env, capture_output=True, text=True, timeout=60)
        self.assertEqual(result.returncode, 1)
        call = self.calls()[-1]
        self.assertEqual(call['argv'][-2:], ['.ssh', 'id'])
        self.assertEqual(call['ran'], [['/usr/bin/notify-send', '--app-name=Desktop commands', '--', 'Desktop commands',
                                        'That file or folder is not one the launcher lists.']])

    def test_chosen_rows_run_by_their_identity(self):
        for query, opened in (('Documents/report.pdf', 'Documents/report.pdf'), ('Documents/run.sh', 'Documents'),
                              ('Music/', 'Music')):
            with self.subTest(query=query):
                call = self.run_row('menu', query)
                # Only a token travels; open-file gets the file (path, identity) from the palette.
                self.assertEqual(call['argv'][:3], ['--notify-errors', 'open-file', '--token'])
                self.assertRegex(call['argv'][3], '^[0-9a-f]{32}$')
                self.assertEqual(len(call['argv']), 4)
                # open-file's checks passed: gio would open it (a script only shows its folder).
                self.assertEqual((call['status'], call['ran']), (0, [['/usr/bin/gio', 'open', str(self.home / opened)]]))
        call = self.run_row('menu', 'Close focused window')
        self.assertEqual((call['argv'], call['status']), (['--notify-errors', 'run-action', 'window.close'], 0))
        lua = call['ran'][0][2]
        self.assertIn('rawget(_G,"desktop_palette_target")', lua)       # the window the palette opened over
        self.assertIn('hl.dsp.window.close({window=w})', lua)
        apps = self.payloads['apps']['entries']
        if apps:
            call = self.run_row('apps', apps[0]['title'])
            self.assertEqual(call['argv'], ['--notify-errors', 'open-app', apps[0]['id']])
            self.assertEqual((call['status'], call['ran']), (0, [['gio-launch', apps[0]['id']]]))
        # The shortcuts guide, chosen in the actions list, opens on the palette through its socket.
        call = self.run_row('actions', 'Show keyboard shortcuts')
        self.assertEqual((call['argv'], call['status'], call['ran']),
                         (['--notify-errors', 'run-action', 'help.hotkeys'], 0, []))
        cr.wait(lambda: (lambda state: state['ready'] and state['mode'] == 'keys')(self.status()), 5, 'the guide')

    def test_minimize_rows_reach_the_module_only_if_hyprland_has_it(self):
        """Minimize acts on the window the palette opened over, restoring the last minimized window on
        none. Both find window-minimize.lua through rawget: desktop-commands is live once deployed, the
        module only once Hyprland reloads its config."""
        call = self.run_row('menu', 'Minimize window')
        self.assertEqual((call['argv'], call['status']), (['--notify-errors', 'run-action', 'window.minimize'], 0))
        lua = call['ran'][0][2]
        self.assertEqual(call['ran'], [['/usr/bin/hyprctl', 'repl', lua]])
        self.assertIn('rawget(_G,"desktop_palette_target")', lua)       # the window the palette opened over
        self.assertIn('rawget(_G,"desktop_minimize")', lua)
        self.assertIn('m.minimize(w)', lua)
        call = self.run_row('menu', 'Restore last minimized window')
        self.assertEqual((call['argv'], call['status']), (['--notify-errors', 'run-action', 'window.restore-last'], 0))
        lua = call['ran'][0][2]
        self.assertEqual(call['ran'], [['/usr/bin/hyprctl', 'repl', lua]])
        self.assertIn('rawget(_G,"desktop_minimize")', lua)
        self.assertIn('m.restore_last()', lua)
        self.assertNotIn('desktop_palette_target', lua)

    def test_goose_pick_answers_with_the_row_its_index_or_typed_text(self):
        process = self.goose_pick(POWER_ARGV, POWER)
        state = self.shown(process)
        self.assertEqual((state['rows'], state['text'], state['verb']), (5, 'none', 'Choose'))
        self.assertTrue(state['tiles'] and state['heading'] and state['focus'], state)
        self.query('sle')
        self.resident.ipc('accept')
        self.assertEqual(self.answer(process), (0, b'Sleep\n'))
        self.closed()

        process = self.goose_pick(['--index', *POWER_ARGV], POWER)
        self.shown(process)
        self.resident.ipc('move', '3')
        self.resident.ipc('accept')
        self.assertEqual(self.answer(process), (0, b'3\n'))
        self.closed()

        workspace = ['--dmenu', '--prompt', 'Workspace: ', '--goose-icon=layers']
        process = self.goose_pick(workspace, WORKSPACES)
        self.assertEqual(self.shown(process)['text'], 'allow')
        self.query('12')
        self.assertTrue(self.status()['currentTyped'])
        self.resident.ipc('accept')
        self.assertEqual(self.answer(process), (0, b'12\n'))
        self.closed()

        process = self.goose_pick(workspace, WORKSPACES)
        self.shown(process)
        self.query('1')
        self.resident.ipc('acceptTyped')                # Shift+Enter: the typed text, not the row "1"
        self.assertEqual(self.answer(process), (0, b'1\n'))
        self.closed()

        # A rename prompt: no rows, the old name typed and selected, Enter is done.
        process = self.goose_pick(['--dmenu', '--prompt', 'Name workspace 3: ', '--search', 'Main'])
        state = self.shown(process)
        self.assertEqual((state['text'], state['rows'], state['verb'], state['selectedLength']), ('only', 0, 'Done', 4))
        self.resident.ipc('accept')
        self.assertEqual(self.answer(process), (0, b'Main\n'))
        self.closed()

        # --only-match with nothing to list: an empty menu on the palette, never fuzzel.
        process = self.goose_pick(['--dmenu', '--index', '--only-match', '--prompt=Voice: '])
        state = self.shown(process)
        self.assertEqual((state['rows'], state['text'], state['heading']), (0, 'none', True))
        self.resident.ipc('accept')
        self.assertTrue(self.status()['ready'])
        self.resident.ipc('dismiss')
        self.assertEqual(self.answer(process), (2, b''))
        self.assertFalse(self.fuzzel_record.exists())

    def test_goose_pick_cancelled_superseded_or_killed(self):
        process = self.goose_pick(POWER_ARGV, POWER)
        self.shown(process)
        self.resident.ipc('dismiss')
        self.assertEqual(self.answer(process), (2, b''))
        self.closed()

        older = self.goose_pick(POWER_ARGV, POWER)
        self.shown(older)
        newer = self.goose_pick(['--dmenu', '--index', '--only-match', '--prompt=Close the session? '],
                                b'Cancel\nLog out now\n')
        self.assertEqual(self.answer(older), (2, b''))
        self.assertEqual(self.shown(newer)['rows'], 2)
        self.resident.ipc('accept')
        self.assertEqual(self.answer(newer), (0, b'0\n'))
        self.closed()

        # SIGTERM (desktop-clipboard hides its menu when screen sharing starts): the palette
        # closes at once, without the fade, and keeps none of the rows.
        process = self.goose_pick(['--dmenu', '--index', '--only-match', '--prompt=Clipboard: '], b'secret\nother\n')
        self.shown(process)
        process.terminate()
        self.assertEqual(self.answer(process), (-signal.SIGTERM, b''))
        state = self.status()
        deadline = time.monotonic() + 5
        while state['ready'] and not state['closing'] and time.monotonic() < deadline:
            state = self.status()
        self.assertFalse(state['ready'] or state['closing'], state)
        self.assertEqual((state['rows'], state['count'], state['queryLength']), (0, 0, 0))

    def test_goose_pick_without_the_palette_is_fuzzel(self):
        process = self.goose_pick(['--index', *POWER_ARGV], POWER, FAKE_FUZZEL_OUT='4\n',
                                  GOOSE_PICK_SOCKET=str(self.resident.runtime / 'no-palette.sock'))
        self.assertEqual(self.answer(process), (0, b'4\n'))
        record = json.loads(self.fuzzel_record.read_text())
        self.assertEqual(record['argv'], ['--index', *POWER_ARGV[:-1]])         # without --goose-icon
        self.assertEqual((record['stdin'].encode(), record['pid']), (POWER, process.pid))
        self.assertFalse(self.status()['ready'])

    def test_the_logout_confirmation_on_the_palette(self):
        self.commands()
        answers = []
        worker = threading.Thread(target=lambda: answers.append(dc.main(['run-action', 'session.logout'])),
                                  daemon=True)
        worker.start()
        try:
            state = self.shown()
            self.assertEqual((state['rows'], state['verb']), (2, 'Choose'))
            # A short confirmation asks its question in the field.
            self.assertTrue(state['tiles'] and state['question'] and not state['heading'], state)
        finally:
            self.resident.ipc('accept')                 # Cancel, the first row
            worker.join(10)
        self.assertEqual((answers, self.launched), ([0], []))


@unittest.skipUnless(os.access(QUICKSHELL, os.X_OK), 'needs Quickshell')
class ResidentScenariosTest(unittest.TestCase):
    def test_the_resident_checks_pass(self):
        """tests/qml/check_resident.py: the palette's own scenarios against a fake desktop-commands."""
        env = {key: value for key, value in os.environ.items() if key not in SESSION}
        env['GOOSE_CHECK_TMP'] = '/tmp'
        result = subprocess.run([sys.executable, '-B', str(ROOT / 'tests/qml/check_resident.py')], env=env,
                                capture_output=True, text=True, timeout=240, stdin=subprocess.DEVNULL)
        self.assertEqual(result.returncode, 0, (result.stdout + result.stderr)[-3000:])


if __name__ == '__main__':
    unittest.main()
