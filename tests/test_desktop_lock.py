"""desktop-lock: the lock launcher and the lock-state contract (a held flock on $XDG_RUNTIME_DIR/goose-lock/lock).

Nothing reaches the desktop. quickshell is a stand-in that act out a script ("ok", "crash", "segv",
"hold" until told to go), the runtime folder is temporary, and the helper runs as a copy of itself with
those stand-ins and no pauses in place of /usr/bin/quickshell and the real backoff.

    python3 -m unittest tests.test_desktop_lock          # from the repo root
"""
import importlib.machinery
import json
import importlib.util
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time
import types
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'home/.local/bin/desktop-lock'

# A stand-in locker. Each run takes the first word of its plan (a file beside it) and acts it out:
# ok: exit 0 (the user unlocked); crash: exit 1; segv: killed by SIGSEGV; hold: run until a `release` file
# appears (then exit 0). It records what it was started with. An empty plan is ok.
FAKE = '''#!/usr/bin/python3 -I
import json, os, signal, sys, time
from pathlib import Path
here = Path(__file__).resolve().parent
state = here / (Path(__file__).name + '.d')
plan = state / 'plan'
words = plan.read_text().split() if plan.exists() else []
step = words[0] if words else 'ok'
plan.write_text(' '.join(words[1:]))
with open(state / 'calls', 'a') as calls:
    calls.write('%s|%s|%s\\n' % (os.environ.get('QS_DISABLE_CRASH_HANDLER', ''), step, ' '.join(sys.argv[1:])))
with open(state / 'env', 'a') as envs:
    envs.write(json.dumps({key: os.environ.get(key) for key in ('QS_DISABLE_CRASH_HANDLER', 'QS_DISABLE_FILE_WATCHER')}) + '\\n')
if step == 'crash':
    sys.exit(1)
if step == 'segv':
    os.kill(os.getpid(), signal.SIGSEGV)
if step == 'hold':
    while state.exists() and not (state / 'release').exists():
        time.sleep(0.02)
'''


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


class Case(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.runtime = self.root / 'run'
        self.runtime.mkdir(mode=0o700)
        self.qml = self.root / 'lock.qml'
        self.qml.write_text('// the lock screen\n')
        self.quickshell = self.stand_in('quickshell')
        # The helper as it runs, with the stand-ins, no pauses and no journal.
        text = SOURCE.read_text()
        for name, value in (('QUICKSHELL', repr(str(self.quickshell))), ('LOCK_QML', f'Path({str(self.qml)!r})'),
                            ('UWSM_APP', repr(str(self.root / 'uwsm-app'))), ('BACKOFF', '(0, 0, 0, 0, 0)'),
                            ('BACKGROUND_CONFIRM', '0.6'), ('JOURNAL', 'False')):
            text, count = re.subn(rf'(?m)^{name} = .*$', f'{name} = {value}', text)
            self.assertEqual(count, 1, name)
        self.script = self.root / 'desktop-lock'
        self.script.write_text(text)
        self.script.chmod(0o755)
        self.source = text
        self.env = dict(os.environ, XDG_RUNTIME_DIR=str(self.runtime))
        self.procs = []
        self.outputs = 0
        self.addCleanup(self.reap)

    def stand_in(self, name):
        path = self.root / name
        path.write_text(FAKE)
        path.chmod(0o755)
        (self.root / (name + '.d')).mkdir()
        return path

    def plan(self, program, *steps):
        (self.root / (program + '.d/plan')).write_text(' '.join(steps))

    def calls(self, program):
        try:
            return (self.root / (program + '.d/calls')).read_text().splitlines()
        except FileNotFoundError:
            return []

    def environments(self, program):
        try:
            return [json.loads(line) for line in (self.root / (program + '.d/env')).read_text().splitlines()]
        except FileNotFoundError:
            return []

    def release(self, program='quickshell'):
        (self.root / (program + '.d/release')).write_text('')

    def start(self, *args):
        # Output goes to files, never pipes: a locker that outlives its caller must not hold a pipe open.
        self.outputs += 1
        out, err = self.root / f'out{self.outputs}', self.root / f'err{self.outputs}'
        with open(out, 'w') as stdout, open(err, 'w') as stderr:
            process = subprocess.Popen([sys.executable, '-I', str(self.script), *args], env=self.env,
                                       stdin=subprocess.DEVNULL, stdout=stdout, stderr=stderr)
        process.out, process.err = out, err
        self.procs.append(process)
        return process

    def run_helper(self, *args, timeout=15):
        process = self.start(*args)
        process.wait(timeout=timeout)
        return process.returncode, process.out.read_text(), process.err.read_text()

    def wait_for(self, check, what, seconds=10):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if check():
                return
            time.sleep(0.02)
        self.fail('timed out waiting for ' + what)

    def reap(self):
        # Stand-ins that wait for a release go first; then the helpers.
        self.release('quickshell')
        for process in self.procs:
            if process.poll() is None:
                process.kill()
            process.wait()


class LockTest(Case):
    def test_a_clean_exit_is_the_user_unlocking(self):
        self.plan('quickshell', 'ok')
        code, _, _ = self.run_helper()
        self.assertEqual(code, 0)
        # Started once, with the crash handler off and the lock screen as its config.
        self.assertEqual(self.calls('quickshell'), [f'1|ok|--path {self.qml}'])
        code, out, _ = self.run_helper('--status')
        self.assertEqual((code, out.strip()), (1, 'unlocked'))

    def test_the_lock_screen_runs_without_hot_reload_or_crash_handler(self):
        # A deploy of lock.qml while the screen is locked must not reload the lock screen under the user's
        # hands (QS_DISABLE_FILE_WATCHER), and a crash must end the process (QS_DISABLE_CRASH_HANDLER).
        for name in ('QS_DISABLE_CRASH_HANDLER', 'QS_DISABLE_FILE_WATCHER'):
            self.env.pop(name, None)
        self.plan('quickshell', 'crash', 'ok')
        code, _, _ = self.run_helper()
        self.assertEqual(code, 0)
        self.assertEqual(self.environments('quickshell'),
                         [{'QS_DISABLE_CRASH_HANDLER': '1', 'QS_DISABLE_FILE_WATCHER': '1'}] * 2,
                         'every start, restarts too')

    def test_the_lock_file_is_held_for_the_whole_lock_and_a_second_call_does_nothing(self):
        self.plan('quickshell', 'hold')
        first = self.start()
        self.wait_for(lambda: self.calls('quickshell'), 'the locker to start')
        code, out, _ = self.run_helper('--status')
        self.assertEqual((code, out.strip()), (0, 'locked'))
        lock_dir = self.runtime / 'goose-lock'
        self.assertEqual((lock_dir.stat().st_mode & 0o777, (lock_dir / 'lock').stat().st_mode & 0o777), (0o700, 0o600))
        started = time.monotonic()
        code, _, err = self.run_helper()
        self.assertEqual(code, 0)
        self.assertLess(time.monotonic() - started, 3)
        self.assertIn('already locked', err)
        self.assertEqual(len(self.calls('quickshell')), 1, 'no second locker')
        self.assertIsNone(first.poll())
        self.release()
        self.assertEqual(first.wait(timeout=10), 0)
        code, out, _ = self.run_helper('--status')
        self.assertEqual((code, out.strip()), (1, 'unlocked'))

    def test_a_crashed_locker_is_started_again_until_the_user_unlocks(self):
        self.plan('quickshell', 'crash', 'segv', 'ok')
        code, _, err = self.run_helper()
        self.assertEqual(code, 0)
        self.assertEqual([call.split('|')[1] for call in self.calls('quickshell')], ['crash', 'segv', 'ok'])
        self.assertIn('signal 11', err)

    def test_the_lock_stays_held_between_a_crash_and_its_relaunch(self):
        # The pause is the real one here: the lock file must not open up in between.
        text = self.script.read_text().replace('BACKOFF = (0, 0, 0, 0, 0)', 'BACKOFF = (1.5, 1.5, 1.5, 1.5, 1.5)')
        self.script.write_text(text)
        self.plan('quickshell', 'crash', 'hold')
        first = self.start()
        self.wait_for(lambda: self.calls('quickshell'), 'the first locker')
        self.assertEqual(self.run_helper('--status')[0], 0)
        self.wait_for(lambda: len(self.calls('quickshell')) == 2, 'the relaunch')
        self.assertEqual(self.run_helper('--status')[0], 0)
        self.release()
        self.assertEqual(first.wait(timeout=10), 0)

    def test_after_five_restarts_in_a_minute_it_gives_up(self):
        self.plan('quickshell', *['crash'] * 8)
        code, _, err = self.run_helper()
        self.assertEqual(code, 1)
        self.assertEqual(len(self.calls('quickshell')), 6, 'the first start and five restarts')
        self.assertIn('the session could not be locked', err)
        self.assertEqual(self.run_helper('--status')[0], 1, 'a failed lock does not leave the lock held')

    def test_a_missing_lock_screen_fails(self):
        self.qml.unlink()
        code, _, err = self.run_helper()
        self.assertEqual((code, self.calls('quickshell')), (1, []))
        self.assertIn('could not be locked', err)

    def test_with_no_locker_at_all_it_fails(self):
        self.quickshell.unlink()
        code, _, err = self.run_helper()
        self.assertEqual(code, 1)
        self.assertIn('could not be locked', err)
        self.assertFalse(self.run_helper('--status')[0] == 0, 'a failed lock does not leave the lock held')

    def test_background_returns_at_once_and_the_lock_runs_on(self):
        self.plan('quickshell', 'hold')
        started = time.monotonic()
        code, out, _ = self.run_helper('--background')
        self.assertEqual(code, 0)
        self.assertLess(time.monotonic() - started, 3)
        self.wait_for(lambda: self.run_helper('--status')[0] == 0, 'the lock to be held')
        # Called again (the lid closes while it is locked): still one locker.
        self.assertEqual(self.run_helper('--no-wait')[0], 0)
        self.assertEqual(len(self.calls('quickshell')), 1)
        self.release()
        self.wait_for(lambda: self.run_helper('--status')[0] == 1, 'the lock to end')

    def uwsm_app(self, body):
        path = self.root / 'uwsm-app'
        path.write_text('#!/bin/sh\necho "$@" >> ' + str(self.root / 'uwsm-app.log') + '\n' + body + '\n')
        path.chmod(0o755)

    def test_background_starts_the_lock_in_an_app_scope_when_uwsm_can(self):
        self.uwsm_app('shift\nexec "$@"')            # uwsm-app -- COMMAND: runs COMMAND
        self.plan('quickshell', 'hold')
        self.assertEqual(self.run_helper('--background')[0], 0)
        self.wait_for(lambda: self.run_helper('--status')[0] == 0, 'the lock to be held')
        self.assertEqual((self.root / 'uwsm-app.log').read_text(), f'-- {self.script}\n')
        self.release()
        self.wait_for(lambda: self.run_helper('--status')[0] == 1, 'the lock to end')

    def test_background_locks_anyway_when_uwsm_cannot_start_it(self):
        self.uwsm_app('exit 1')
        self.plan('quickshell', 'hold')
        self.assertEqual(self.run_helper('--background')[0], 0)
        self.wait_for(lambda: self.run_helper('--status')[0] == 0, 'the lock to be held')
        self.assertEqual(len(self.calls('quickshell')), 1)
        self.release()
        self.wait_for(lambda: self.run_helper('--status')[0] == 1, 'the lock to end')

    def test_background_locks_directly_when_uwsm_fails_late(self):
        # uwsm-app times out or gives up well after the first moments: nothing is locked until the direct start.
        self.uwsm_app('sleep 0.3\nexit 141')
        self.plan('quickshell', 'hold')
        self.assertEqual(self.run_helper('--background')[0], 0)
        self.wait_for(lambda: self.run_helper('--status')[0] == 0, 'the lock to be held')
        self.assertEqual(len(self.calls('quickshell')), 1)
        self.release()
        self.wait_for(lambda: self.run_helper('--status')[0] == 1, 'the lock to end')

    def test_background_locks_directly_when_uwsm_stalls(self):
        self.uwsm_app('sleep 2')
        self.plan('quickshell', 'hold')
        started = time.monotonic()
        self.assertEqual(self.run_helper('--background')[0], 0)
        self.assertLess(time.monotonic() - started, 5)
        self.wait_for(lambda: self.run_helper('--status')[0] == 0, 'the lock to be held')
        self.release()
        self.wait_for(lambda: self.run_helper('--status')[0] == 1, 'the lock to end')

    def test_background_never_holds_a_callers_pipe_open(self):
        # A caller that captures the output (subprocess.run, a shell substitution) must see it end at once.
        self.plan('quickshell', 'hold')
        caller = subprocess.run([sys.executable, '-I', str(self.script), '--background'], env=self.env,
                                capture_output=True, timeout=10)
        self.assertEqual(caller.returncode, 0)
        self.wait_for(lambda: self.run_helper('--status')[0] == 0, 'the lock to be held')
        self.release()
        self.wait_for(lambda: self.run_helper('--status')[0] == 1, 'the lock to end')

    def test_background_reports_a_lock_that_cannot_start(self):
        self.quickshell.unlink()
        self.assertEqual(self.run_helper('--background')[0], 1)

    def test_the_screen_locks_even_when_the_lock_state_is_unavailable(self):
        (self.runtime / 'goose-lock').write_text('in the way')
        self.plan('quickshell', 'ok')
        code, _, err = self.run_helper()
        self.assertEqual(code, 0)
        self.assertEqual(len(self.calls('quickshell')), 1)
        self.assertIn('locking without it', err)

    def test_a_pid_that_cannot_be_written_does_not_lose_the_lock(self):
        lock = load('desktop_lock_under_test', self.script)
        with mock.patch.dict(os.environ, {'XDG_RUNTIME_DIR': str(self.runtime)}), \
                mock.patch.object(lock.os, 'write', side_effect=OSError(28, 'No space left on device')):
            fd = lock.acquire()
            try:
                self.assertIsNotNone(fd)
                self.assertTrue(lock.lock_held())
            finally:
                os.close(fd)

    def test_log_lines_reach_the_journal_unless_stderr_is_the_journal(self):
        lock = load('desktop_lock_under_test', self.script)
        lock.JOURNAL = True
        syslog = mock.Mock()
        with mock.patch.object(lock, 'syslog', syslog):
            with mock.patch.object(lock.stat, 'S_ISSOCK', return_value=False):
                lock.log('the lock screen ended with code 1')
            syslog.syslog.assert_called_once_with(syslog.LOG_NOTICE, 'the lock screen ended with code 1')
            syslog.reset_mock()
            with mock.patch.object(lock.stat, 'S_ISSOCK', return_value=True):
                lock.log('already on the journal')
            syslog.syslog.assert_not_called()

    def test_terminating_the_helper_ends_the_locker_and_frees_the_lock(self):
        self.plan('quickshell', 'hold')
        process = self.start()
        self.wait_for(lambda: self.calls('quickshell'), 'the locker')
        process.send_signal(signal.SIGTERM)
        self.assertEqual(process.wait(timeout=10), 128 + signal.SIGTERM)
        self.assertEqual(self.run_helper('--status')[0], 1)

    def test_lock_held_is_a_probe_that_never_takes_or_creates_the_lock(self):
        lock = load('desktop_lock_under_test', self.script)
        with mock.patch.dict(os.environ, {'XDG_RUNTIME_DIR': str(self.runtime)}):
            self.assertFalse(lock.lock_held())
            self.assertFalse((self.runtime / 'goose-lock').exists(), 'a probe creates nothing')
            fd = lock.acquire()
            try:
                self.assertTrue(lock.lock_held())
                self.assertIsNone(lock.acquire(), 'the lock is single-instance')
            finally:
                os.close(fd)
            self.assertFalse(lock.lock_held())
            self.assertIsNotNone(lock.acquire())

    def test_supervise_pauses_between_restarts_and_forgets_old_failures(self):
        lock = load('desktop_lock_under_test', self.script)
        lock.BACKOFF = (0.2, 0.5, 1.0, 1.0, 1.0)
        pauses = []
        clock = iter(range(0, 100000, 100))      # every look at the clock is 100 s later: failures never pile up
        fake_time = types.SimpleNamespace(monotonic=lambda: next(clock), sleep=pauses.append)
        self.plan('quickshell', *['crash'] * 9, 'ok')
        with mock.patch.object(lock, 'time', fake_time):
            self.assertEqual(lock.supervise(), 0)
        self.assertEqual(len(self.calls('quickshell')), 10)
        self.assertEqual(pauses, [0.2] * 9, 'a failure a minute apart is the first one again')

    def test_supervise_backs_off_within_a_minute(self):
        lock = load('desktop_lock_under_test', self.script)
        lock.BACKOFF = (0.2, 0.5, 1.0, 1.0, 1.0)
        pauses = []
        clock = iter(range(0, 100000))
        fake_time = types.SimpleNamespace(monotonic=lambda: next(clock), sleep=pauses.append)
        self.plan('quickshell', *['crash'] * 9)
        with mock.patch.object(lock, 'time', fake_time):
            self.assertEqual(lock.supervise(), 1)
        self.assertEqual(pauses, [0.2, 0.5, 1.0, 1.0, 1.0])
        self.assertEqual(len(self.calls('quickshell')), 6)


class LaunchPointTest(unittest.TestCase):
    """Every launch point starts desktop-lock, and the catalogue allows it."""
    HOME = Path('/home/xhr1s')
    LOCK = '/home/xhr1s/.local/bin/desktop-lock'

    def commands(self):
        data = json.loads((ROOT / 'home/.local/share/xhr1s-desktop/commands.json').read_text())
        return {entry['id']: entry for entry in data['commands']}

    def test_the_catalogue_entry_runs_desktop_lock_and_the_executable_is_allowed(self):
        commands = load('desktop_commands_under_test', ROOT / 'home/.local/bin/desktop-commands')
        self.assertEqual(self.commands()['session.lock']['argv'], [self.LOCK])
        self.assertEqual(self.commands()['session.lock']['keys'], ['Super+L'])
        self.assertIn(self.LOCK, commands.ALLOWED_EXECUTABLES)
        self.assertTrue((ROOT / 'home/.local/bin/desktop-lock').stat().st_mode & 0o111)

    def test_hypridle_locks_through_desktop_lock_without_waiting_for_it(self):
        text = (ROOT / 'home/.config/hypr/hypridle.conf').read_text()
        settings = dict(line.split('=', 1) for line in text.splitlines()
                        if '=' in line and not line.lstrip().startswith('#'))
        settings = {key.strip(): value.strip() for key, value in settings.items()}
        for key in ('lock_cmd', 'before_sleep_cmd'):
            self.assertEqual(settings[key], self.LOCK + ' --background', key)
        self.assertEqual(settings['inhibit_sleep'], '3')

    def test_the_dock_button_runs_desktop_lock(self):
        text = (ROOT / 'home/.config/quickshell/DesktopDock.qml').read_text()
        self.assertIn(f'hint: "Lock screen · Super+L"\n                onClicked: dock.launch(["{self.LOCK}"])', text)
        self.assertNotIn('hyprlock', text)

    def test_no_launch_point_mentions_hyprlock(self):
        # hyprlock is gone; nothing may start it.
        for name in ('home/.config/hypr/hyprland.lua', 'home/.config/hypr/hypridle.conf',
                     'home/.local/share/xhr1s-desktop/commands.json', 'home/.local/lib/goose-settings/legacy-menu.py'):
            code = [line for line in (ROOT / name).read_text().splitlines() if not line.lstrip().startswith(('--', '#'))]
            self.assertEqual([line for line in code if 'hyprlock' in line], [], name)

    def test_the_settings_session_page_locks(self):
        legacy = load('legacy_menu_under_test', ROOT / 'home/.local/lib/goose-settings/legacy-menu.py')
        self.assertEqual(legacy.COMMANDS['Lock screen'], ['uwsm', 'app', '--', self.LOCK])
        session = next(group for group in legacy.GROUPS if group[0] == 'Session')
        self.assertEqual(session[3], ['Lock screen', 'Log out'])


if __name__ == '__main__':
    unittest.main()
