"""desktop-background-start: one wallpaper, found by its exact config, nothing else touched."""
import importlib.machinery
import importlib.util
import io
import os
from pathlib import Path
import shutil
import signal
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parent.parent / 'home/.local/bin/desktop-background-start'


def load():
    loader = importlib.machinery.SourceFileLoader('desktop_background_start', str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


class FakeProc:
    """A /proc with processes of this user: exe link, cmdline, environ, cwd, stat and fds."""

    def __init__(self, root):
        self.root = Path(root)

    def add(self, pid, argv, exe='/usr/bin/quickshell', environ=None, cwd='/', start='1000', ppid=1, fds=()):
        base = self.root / str(pid)
        base.mkdir(parents=True)
        (base / 'exe').symlink_to(exe)
        (base / 'cmdline').write_bytes(b'\0'.join(a.encode() for a in argv) + b'\0' if argv else b'')
        (base / 'environ').write_bytes(b'\0'.join(f'{k}={v}'.encode() for k, v in (environ or {}).items()) + b'\0')
        (base / 'cwd').symlink_to(cwd)
        fields = ['S', str(ppid)] + ['0'] * 17 + [start] + ['0'] * 10
        name = Path(argv[0]).name if argv else Path(exe).name
        (base / 'stat').write_text(f'{pid} ({name}) ' + ' '.join(fields) + '\n')
        (base / 'fd').mkdir()
        for number, target in enumerate(fds, start=3):
            (base / 'fd' / str(number)).symlink_to(target)
        return pid

    def exit(self, pid):
        shutil.rmtree(self.root / str(pid), ignore_errors=True)


class StartTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.home = root / 'home'
        self.config = self.home / '.config/xhr1s-backgrounds/qml/shell.qml'
        self.config.parent.mkdir(parents=True)
        self.config.write_text('import Quickshell\nShellRoot { }\n')
        native = self.home / '.config/xhr1s-backgrounds/native'
        (native / 'Goose/Ascii').mkdir(parents=True)
        (native / 'Goose/Ascii/qmldir').write_text('module Goose.Ascii\n')
        self.runtime = root / 'run'
        self.runtime.mkdir()
        self.proc = FakeProc(root / 'proc')
        self.start = load()
        environment = {key: value for key, value in os.environ.items() if key != 'HYPRLAND_INSTANCE_SIGNATURE'}
        environment['XDG_RUNTIME_DIR'] = str(self.runtime)
        self.patches = [
            mock.patch.multiple(self.start, CONFIG=self.config, NATIVE=native, GONE_WAIT=0.3, LOCK_WAIT=0.3,
                                HELPER_WAIT=0.2, HANDOFF_WAIT=0.5),
            # Never the real Hyprland: no hand-off unless a test asks for one.
            mock.patch.object(self.start, 'started_by_session', lambda: True),
            mock.patch.dict(os.environ, environment, clear=True),
        ]
        for patch in self.patches:
            patch.start()
        self.wallpaper_dir = str(self.config.parent)
        self.signals = []

    def tearDown(self):
        for patch in reversed(self.patches):
            patch.stop()
        self.tmp.cleanup()

    def found(self, listed=None, record=False):
        return self.start.wallpapers(str(self.proc.root), listed=dict(listed or {}), record=record)

    def fake_kill(self, survivors=()):
        """os.kill on the fake /proc: SIGKILL ends a process, SIGTERM ends one not in `survivors`."""
        def kill(pid, number):
            self.signals.append((pid, number))
            if number == signal.SIGKILL or (number == signal.SIGTERM and pid not in survivors):
                self.proc.exit(pid)
        return kill

    def stop(self, running, survivors=()):
        with mock.patch.object(self.start.os, 'kill', self.fake_kill(survivors)), \
                mock.patch('sys.stderr', io.StringIO()) as err:
            result = self.start.stop(running, str(self.proc.root))
        return result, err.getvalue()

    def test_command_lines_select_configs(self):
        config = os.path.realpath(self.config)
        select = self.start.selected_config
        self.assertEqual(select(['quickshell', '-p', self.wallpaper_dir], {}, '/'), config)
        self.assertEqual(select(['quickshell', '--no-duplicate', '--path', str(self.config)], {}, '/'), config)
        self.assertEqual(select(['qs', f'--path={self.wallpaper_dir}'], {}, '/'), config)
        self.assertEqual(select(['quickshell', '-p' + self.wallpaper_dir], {}, '/'), config)
        self.assertEqual(select(['quickshell', '-p', 'qml'], {}, str(self.config.parent.parent)), config)
        self.assertEqual(select(['quickshell'], {'QS_CONFIG_PATH': self.wallpaper_dir}, '/'), config)
        self.assertIsNone(select(['quickshell', '--no-duplicate'], {}, '/'))           # the desktop shell
        self.assertIsNone(select(['quickshell', '-c', 'qml'], {}, '/'))
        for subcommand in (['kill', '--path', self.wallpaper_dir], ['ipc', '--path', self.wallpaper_dir, 'call', 'x', 'y'],
                           ['list', '-p', self.wallpaper_dir], ['log', '--path', self.wallpaper_dir]):
            self.assertIsNone(select(['quickshell', *subcommand], {}, '/'), subcommand)

    def test_only_the_wallpaper_is_found(self):
        wallpaper = self.proc.add(101, ['quickshell', '--no-duplicate', '--path', self.wallpaper_dir])
        self.proc.add(102, ['/usr/bin/quickshell', '--no-duplicate'])                       # desktop shell
        self.proc.add(103, ['/usr/bin/quickshell', '--daemonize', '--path', '/home/x/goose-agent/ui/main.qml'])
        self.proc.add(104, ['quickshell', 'kill', '--path', self.wallpaper_dir])            # a subcommand
        self.proc.add(105, ['python3', '-p', self.wallpaper_dir], exe='/usr/bin/python3')  # not Quickshell
        self.assertEqual(sorted(self.found()), [wallpaper])

    def test_a_quickshell_replaced_by_an_upgrade_still_counts_and_stops(self):
        wallpaper = self.proc.add(111, ['quickshell', '-p', self.wallpaper_dir], exe='/usr/bin/quickshell (deleted)',
                                  start='1110')
        self.proc.add(112, ['python3', '-p', self.wallpaper_dir], exe='/usr/bin/python3 (deleted)')
        running = self.found()
        self.assertEqual(running, {wallpaper: self.start.Found('1110', '')})
        self.assertEqual(self.stop(running)[0], True)
        self.assertEqual(self.signals, [(wallpaper, signal.SIGSTOP), (wallpaper, signal.SIGKILL)])

    def test_a_listed_wallpaper_counts_even_without_a_path_on_its_command_line(self):
        relaunched = self.proc.add(201, ['quickshell'], start='2000')
        self.assertEqual(self.found(listed={201: 'htbcrkbmt', 999: 'gone'}),
                         {relaunched: self.start.Found('2000', 'htbcrkbmt')})

    def test_replace_stops_a_crash_relaunched_wallpaper_by_its_instance_lock(self):
        lock = f'{self.runtime}/quickshell/by-id/htbcrkbmt/instance.lock'
        relaunched = self.proc.add(211, ['/usr/bin/quickshell'], start='2110',
                                   fds=['/dev/null', lock, f'{self.runtime}/quickshell/by-id/htbcrkbmt/log.qslog'])
        running = self.found(listed={relaunched: 'htbcrkbmt'})
        self.assertEqual(self.stop(running), (True, ''))
        self.assertEqual(self.signals, [(relaunched, signal.SIGSTOP), (relaunched, signal.SIGKILL)])

    def test_a_listed_pid_holding_another_instances_lock_is_never_killed(self):
        other = self.proc.add(221, ['/usr/bin/quickshell'], start='2210',
                              fds=[f'{self.runtime}/quickshell/by-id/someoneelse/instance.lock'])
        started = self.start.time.monotonic()
        result, err = self.stop(self.found(listed={other: 'htbcrkbmt'}))
        self.assertFalse(result)
        self.assertEqual(self.signals, [])
        self.assertIn('pid 221', err)
        self.assertLess(self.start.time.monotonic() - started, 0.25, 'no wait for a pid it will not stop')

    def test_replace_kills_exactly_the_wallpaper_and_never_an_unconfirmed_pid(self):
        wallpaper = self.proc.add(301, ['quickshell', '-p', self.wallpaper_dir], start='3000')
        unconfirmed = self.proc.add(302, ['quickshell', '--no-duplicate'], start='3001')
        running = {wallpaper: self.start.Found('3000', ''), unconfirmed: self.start.Found('3001', 'x1')}
        self.assertFalse(self.stop(running)[0])                       # 302 stays: nothing new is started
        self.assertEqual(self.signals, [(wallpaper, signal.SIGSTOP), (wallpaper, signal.SIGKILL)])

    def test_replace_ends_the_helper_processes_of_the_old_wallpaper_only(self):
        wallpaper = self.proc.add(311, ['quickshell', '-p', self.wallpaper_dir], start='3110')
        runtime = self.proc.add(312, ['python3', 'background_runtime.py'], exe='/usr/bin/python3', ppid=wallpaper,
                                start='3120')
        stubborn = self.proc.add(313, ['python3', 'cursor_runtime.py'], exe='/usr/bin/python3', ppid=wallpaper,
                                 start='3130')
        grandchild = self.proc.add(314, ['hyprctl', '-j', 'clients'], exe='/usr/bin/hyprctl', ppid=stubborn,
                                   start='3140')
        bystander = self.proc.add(315, ['python3', 'other.py'], exe='/usr/bin/python3', ppid=1, start='3150')
        self.assertTrue(self.stop(self.found(), survivors={stubborn})[0])
        self.assertEqual(self.signals[:2], [(wallpaper, signal.SIGSTOP), (wallpaper, signal.SIGKILL)])
        self.assertEqual(sorted(self.signals[2:5]), sorted([(runtime, signal.SIGTERM), (stubborn, signal.SIGTERM),
                                                            (grandchild, signal.SIGTERM)]))
        self.assertEqual(self.signals[5:], [(stubborn, signal.SIGKILL)])   # still running after HELPER_WAIT
        self.assertNotIn(bystander, [pid for pid, _ in self.signals])

    def test_a_helper_pid_taken_by_a_new_process_is_not_signalled(self):
        wallpaper = self.proc.add(321, ['quickshell', '-p', self.wallpaper_dir], start='3210')
        self.proc.add(322, ['python3', 'background_runtime.py'], exe='/usr/bin/python3', ppid=wallpaper, start='3220')
        real = self.start.descendants
        with mock.patch.object(self.start, 'descendants', lambda root, proc: [(pid, '9999') for pid, _ in real(root, proc)]):
            self.assertTrue(self.stop(self.found())[0])
        self.assertEqual(self.signals, [(wallpaper, signal.SIGSTOP), (wallpaper, signal.SIGKILL)])

    def test_replace_tolerates_the_wallpaper_exiting_while_it_waits(self):
        wallpaper = self.proc.add(701, ['quickshell', '-p', self.wallpaper_dir], start='7')
        with mock.patch.object(self.start.os, 'kill', lambda pid, number: self.signals.append((pid, number))):
            reads = []
            real = self.start.read_process

            def read(pid, proc='/proc'):
                reads.append(pid)
                if len(reads) == 3:
                    self.proc.exit(wallpaper)           # gone at the second wait check
                return real(pid, proc)
            with mock.patch.object(self.start, 'read_process', read):
                self.assertTrue(self.start.stop({wallpaper: self.start.Found('7', '')}, str(self.proc.root)))

    def test_a_reused_pid_is_not_killed(self):
        self.proc.add(401, ['quickshell', '-p', self.wallpaper_dir], start='4001')
        self.stop({401: self.start.Found('4000', '')})                  # recorded start time differs
        self.assertEqual(self.signals, [])

    def test_the_process_this_script_started_counts_before_its_command_line_is_readable(self):
        # Between exec releasing the lock and the kernel filling argv, the new Quickshell has an
        # empty command line and is not listed yet; the record in the lock still names it.
        launching = self.proc.add(501, [], start='5010')
        self.assertEqual(self.found(), {})
        self.assertEqual(self.found(record=(501, '5010')), {launching: self.start.Found('5010', '')})
        self.assertEqual(self.found(record=(501, '5009')), {})          # an older process with that pid
        with mock.patch.object(self.start, 'launch_record', lambda: (501, '5010')):
            self.assertTrue(self.stop({launching: self.start.Found('5010', '')})[0])
        self.assertEqual(self.signals, [(launching, signal.SIGSTOP), (launching, signal.SIGKILL)])

    def test_the_launch_record_holds_this_process_and_its_start_time(self):
        descriptor = self.start.lock()
        try:
            os.write(descriptor, b'stale record that is longer than the new one\n')
            self.start.record_launch(descriptor)
        finally:
            os.close(descriptor)
        self.assertEqual(self.start.launch_record(), (os.getpid(), self.start.start_time(os.getpid())))

    def test_running_wallpaper_means_no_second_start(self):
        with mock.patch.object(self.start, 'wallpapers', lambda: {501: self.start.Found('1', '')}), \
                mock.patch.object(self.start.os, 'execve', side_effect=AssertionError('started a duplicate')), \
                mock.patch('sys.stdout', io.StringIO()) as out:
            self.assertEqual(self.start.main([]), 0)
        self.assertIn('already runs (pid 501)', out.getvalue())

    def test_start_execs_quickshell_on_the_exact_config_with_the_plugins_first(self):
        calls = []

        def fake_exec(path, argv, env):
            calls.append((path, argv, env))
            raise SystemExit(0)
        with mock.patch.object(self.start, 'wallpapers', lambda: {}), \
                mock.patch.object(self.start.os, 'execve', fake_exec), \
                mock.patch.dict(os.environ, {'QML_IMPORT_PATH': f'/elsewhere:{self.start.NATIVE}'}), \
                mock.patch('sys.stdout', io.StringIO()) as out:
            with self.assertRaises(SystemExit):
                self.start.main([])
        path, argv, env = calls[0]
        self.assertEqual(argv, [self.start.QUICKSHELL, '-p', str(self.config)])
        self.assertNotIn('--no-duplicate', argv)
        self.assertEqual(env['QML_IMPORT_PATH'], f'{self.start.NATIVE}:/elsewhere')
        self.assertIn(f'started pid {os.getpid()}', out.getvalue())
        self.assertEqual(self.start.launch_record(), (os.getpid(), self.start.start_time(os.getpid())))

    def test_replace_reports_the_old_and_the_new_pid(self):
        with mock.patch.object(self.start, 'wallpapers', lambda: {601: self.start.Found('6', '')}), \
                mock.patch.object(self.start, 'stop', lambda running: True), \
                mock.patch.object(self.start.os, 'execve', side_effect=SystemExit(0)), \
                mock.patch('sys.stdout', io.StringIO()) as out:
            with self.assertRaises(SystemExit):
                self.start.main(['--replace'])
        self.assertIn(f'replaced pid 601 with pid {os.getpid()}', out.getvalue())

    def test_concurrent_starts_take_turns(self):
        first = self.start.lock()
        try:
            with self.assertRaises(SystemExit):
                self.start.lock()
        finally:
            os.close(first)
        os.close(self.start.lock())
        self.assertTrue((self.runtime / 'xhr1s-backgrounds-start.lock').exists())

    def test_status_is_read_only(self):
        with mock.patch.object(self.start, 'wallpapers', lambda: {}), \
                mock.patch.object(self.start.os, 'kill', side_effect=AssertionError('signalled')), \
                mock.patch.object(self.start.subprocess, 'run', side_effect=AssertionError('ran a command')), \
                mock.patch('sys.stdout', io.StringIO()) as out:
            self.assertEqual(self.start.main(['--status']), 1)
        self.assertIn('"pids": []', out.getvalue())

    def test_only_a_session_parent_may_become_the_wallpaper(self):
        session = self.patches[1]
        session.stop()
        try:
            for parent, expected in (('Hyprland', True), ('systemd', True), ('bash', False), ('foot', False),
                                     ('python3', False)):
                with mock.patch.object(self.start, 'program', lambda pid, proc='/proc', name=parent: name), \
                        mock.patch.object(self.start.os, 'getppid', lambda: 4242):
                    self.assertEqual(self.start.started_by_session(), expected, parent)
            with mock.patch.object(self.start.os, 'getppid', lambda: 1):
                self.assertTrue(self.start.started_by_session())
        finally:
            session.start()

    def hand_off(self, args, now):
        """main(args) as if run from a terminal in Hyprland; `now` gives wallpapers() answers."""
        commands = []

        def run(command, **kwargs):
            commands.append(command)
            return mock.Mock(returncode=0, stdout='ok\n', stderr='')
        answers = iter(now)
        with mock.patch.object(self.start, 'started_by_session', lambda: False), \
                mock.patch.dict(os.environ, {'HYPRLAND_INSTANCE_SIGNATURE': 'test'}), \
                mock.patch.object(self.start.shutil, 'which', lambda name: f'/fake/{name}'), \
                mock.patch.object(self.start.subprocess, 'run', run), \
                mock.patch.object(self.start, 'wallpapers', lambda: next(answers)), \
                mock.patch.object(self.start, 'lock', side_effect=AssertionError('started here')), \
                mock.patch.object(self.start.os, 'execve', side_effect=AssertionError('exec here')), \
                mock.patch.object(self.start.os, 'kill', side_effect=AssertionError('signalled')), \
                mock.patch('sys.stdout', io.StringIO()) as out, mock.patch('sys.stderr', io.StringIO()) as err:
            code = self.start.main(args)
        return code, commands, out.getvalue() + err.getvalue()

    def test_from_a_terminal_hyprland_starts_it_in_a_unit_of_its_own(self):
        found = self.start.Found
        code, commands, out = self.hand_off(['--replace'], [{701: found('7', '')}, {701: found('7', '')},
                                                            {}, {702: found('9', '')}])
        self.assertEqual(code, 0, out)
        script = self.start.SCRIPT
        self.assertEqual(commands, [[
            '/fake/hyprctl', 'eval',
            f'local r = hl.dispatch(hl.dsp.exec_cmd("uwsm app -- {script} --here --replace")); '
            'assert(type(r) == "table" and r.ok == true, "Hyprland did not start it")']])
        self.assertIn('replaced pid 701 with pid 702 (through Hyprland)', out)

    def test_from_a_terminal_a_running_wallpaper_is_left_as_it_is(self):
        code, commands, out = self.hand_off([], [{801: self.start.Found('8', '')}])
        self.assertEqual((code, commands), (0, []))
        self.assertIn('already runs (pid 801)', out)

    def test_a_hand_off_that_shows_no_new_wallpaper_fails_with_what_that_start_said(self):
        found = self.start.Found
        log = self.runtime / 'xhr1s-backgrounds-start.log'
        log.write_text('2026-10-03 09:00:00 [1] an older message\n')
        answers = iter([{901: found('9', '')}])

        def wallpapers():
            current = next(answers, None)
            if current is None:      # the start Hyprland ran: refused, as it logs
                with log.open('a') as stream:
                    stream.write('2026-10-03 11:00:00 [77] the old wallpaper did not exit; not starting another\n')
                return {901: found('9', '')}
            return current
        with mock.patch.object(self.start, 'started_by_session', lambda: False), \
                mock.patch.dict(os.environ, {'HYPRLAND_INSTANCE_SIGNATURE': 'test'}), \
                mock.patch.object(self.start.shutil, 'which', lambda name: f'/fake/{name}'), \
                mock.patch.object(self.start.subprocess, 'run',
                                  lambda command, **kwargs: mock.Mock(returncode=0, stdout='ok\n', stderr='')), \
                mock.patch.object(self.start, 'wallpapers', wallpapers), \
                mock.patch('sys.stdout', io.StringIO()), mock.patch('sys.stderr', io.StringIO()) as err:
            self.assertEqual(self.start.main(['--replace']), 1)
        self.assertIn('no new wallpaper', err.getvalue())
        self.assertIn('[77] the old wallpaper did not exit', err.getvalue())
        self.assertNotIn('an older message', err.getvalue())

    def test_messages_are_kept_in_the_runtime_log(self):
        with mock.patch('sys.stdout', io.StringIO()) as out:
            self.start.say('started pid 4242')
        self.assertIn('desktop-background-start: started pid 4242', out.getvalue())
        self.assertRegex((self.runtime / 'xhr1s-backgrounds-start.log').read_text(),
                         r'^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d \[\d+\] started pid 4242\n$')


if __name__ == '__main__':
    unittest.main()
