"""Instant replay (home/.local/lib/goose-capture/replay.py): when the buffer runs, what its state file says, and
the worker that keeps it running.

Supervisor: the state machine against a scripted platform (no processes, a fake clock).
Worker: the real loop against tests/fixtures/fake_gsr.py (a recorder that speaks gsr's control socket, records
nothing), a fake Hyprland event socket, GoOSe's lock file held by the test, and for sleep a stand-in logind
(tests/fixtures/fake_logind.py) on a private dbus-daemon with no service directories. Nothing reaches the session:
every path is in a temporary folder, no unit is started, the session and system buses are never used.

    TMPDIR=/tmp/claude-1000/t PYTHONDONTWRITEBYTECODE=1 python3 -m unittest tests.test_capture_replay -v
"""
import fcntl
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / 'tests/fixtures'
FAKE_GSR = FIXTURES / 'fake_gsr.py'
FAKE_LOGIND = FIXTURES / 'fake_logind.py'
DBUS_DAEMON = shutil.which('dbus-daemon')
HAVE_GI = importlib.util.find_spec('gi') is not None


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


replay = load('capture_replay_under_test', ROOT / 'home/.local/lib/goose-capture/replay.py')
gsr = replay.gsr


def scratch(test, prefix):
    """A short private folder (socket paths must stay under 108 bytes)."""
    folder = Path(tempfile.mkdtemp(prefix=prefix, dir=os.environ.get('TMPDIR', '/tmp')))
    test.addCleanup(shutil.rmtree, folder, True)
    folder.chmod(0o700)
    return folder


# ------------------------------------------------------------------------------------------------ the state machine

class FakePlatform:
    def __init__(self, locked=False):
        self.clock = 1000.0
        self.is_locked = locked
        self.log = []
        self.published = []
        self.notes = []
        self.timers = {}
        self.handles = 0
        self.holding = False
        self.code = None
        self.can_spawn = True

    def now(self):
        return self.clock

    def locked(self):
        return self.is_locked

    def publish(self, **changes):
        self.published.append(changes)
        self.log.append(('publish', changes.get('phase', '-')))

    def notify(self, message):
        self.notes.append(message)

    def call_later(self, delay, callback):
        self.handles += 1
        self.timers[self.handles] = (self.clock + delay, callback)
        return self.handles

    def cancel(self, handle):
        self.timers.pop(handle, None)

    def hold_sleep(self):
        if not self.holding:
            self.log.append('hold')
        self.holding = True

    def allow_sleep(self):
        if self.holding:
            self.log.append('allow')
        self.holding = False

    def finish(self, code):
        self.code = code
        self.log.append(('finish', code))

    def spawn(self):
        self.log.append('spawn')
        return self.can_spawn

    def stop_gsr(self, urgent=False):
        self.log.append(('stop', urgent))

    def hurry_stop(self):
        self.log.append('hurry')

    def advance(self, seconds):
        self.clock += seconds
        for handle, (due, callback) in sorted(self.timers.items(), key=lambda item: item[1][0]):
            if due <= self.clock and handle in self.timers:
                del self.timers[handle]
                callback()

    def last(self):
        return self.published[-1]

    def take(self):
        log, self.log = self.log, []
        return log


class SupervisorTest(unittest.TestCase):
    def start(self, locked=False):
        self.p = FakePlatform(locked)
        self.s = replay.Supervisor(self.p, 'HDMI-A-1')
        self.s.begin()
        return self.s

    def buffering(self):
        s = self.start()
        s.ready()
        self.p.take()
        return s

    def test_it_starts_buffers_and_stops(self):
        s = self.start()
        self.assertEqual(self.p.take(), ['hold', ('publish', 'starting'), 'spawn'])
        s.ready()
        self.assertEqual(s.state, 'buffering')
        self.assertEqual(self.p.last(), {'phase': 'buffering', 'buffer_since': 1000.0, 'paused_reason': None})
        s.stop()
        self.assertEqual(self.p.take(), [('publish', 'buffering'), ('publish', 'stopping'), ('stop', False)])
        s.exited(0)
        self.assertEqual(self.p.take(), [('publish', 'stopped'), 'allow', ('finish', 0)])
        self.assertEqual(self.p.last(), {'active': False, 'phase': 'stopped', 'buffer_since': None, 'paused_reason': None,
                                         'worker_pid': None, 'saving': False, 'error': None, 'reason': None})
        self.assertTrue(s.done)
        self.assertEqual(self.p.notes, [])

    def test_a_locked_session_waits_and_unlocking_starts_it(self):
        s = self.start(locked=True)
        self.assertEqual(self.p.take(), ['hold', ('publish', 'paused')])
        self.assertEqual(self.p.last(), {'phase': 'paused', 'paused_reason': 'lock', 'buffer_since': None})
        s.lock_changed(False)
        self.assertEqual(self.p.take(), [('publish', 'starting'), 'spawn'])

    def test_the_lock_screen_stops_the_buffer_and_unlocking_starts_a_new_one(self):
        s = self.buffering()
        s.lock_changed(True)
        self.assertEqual(self.p.take(), [('publish', 'stopping'), ('stop', False)])
        s.exited(0)
        self.assertEqual(self.p.take(), [('publish', 'paused')])
        self.assertEqual(s.state, 'paused')
        s.lock_changed(False)
        self.assertEqual(self.p.take(), [('publish', 'starting'), 'spawn'])
        s.ready()
        self.assertEqual(s.state, 'buffering')
        self.assertEqual(self.p.notes, [])

    def test_sleep_stops_it_first_and_only_then_lets_the_laptop_sleep(self):
        s = self.buffering()
        s.sleep_changed(True)
        self.assertEqual(self.p.take(), [('publish', 'stopping'), ('stop', True)])     # urgent: before sleep
        self.assertTrue(self.p.holding)
        s.exited(0)
        self.assertEqual(self.p.take(), [('publish', 'paused'), 'allow'])
        self.assertEqual(self.p.last()['paused_reason'], 'sleep')
        s.sleep_changed(False)
        self.assertEqual(self.p.take(), ['hold', ('publish', 'starting'), 'spawn'])

    def test_sleep_while_it_stops_for_the_lock_hurries_that_stop(self):
        # The lock screen's stop is in no hurry (it waits for a save); sleep can't wait as long.
        s = self.buffering()
        s.lock_changed(True)
        self.assertEqual(self.p.take(), [('publish', 'stopping'), ('stop', False)])
        s.sleep_changed(True)
        self.assertEqual(self.p.take(), ['hurry'])
        self.assertTrue(self.p.holding, 'the inhibitor stays until the recorder is gone')
        s.exited(0)
        self.assertEqual(self.p.take(), [('publish', 'paused'), 'allow'])
        self.assertEqual(self.p.last()['paused_reason'], 'sleep')

    def test_sleep_while_it_turns_off_hurries_that_stop_too(self):
        s = self.buffering()
        s.stop()
        self.p.take()
        s.sleep_changed(True)
        self.assertEqual(self.p.take(), ['hurry'])
        s.exited(0)
        self.assertTrue(s.done)
        self.assertFalse(self.p.holding)

    def test_sleeping_while_locked_lets_it_sleep_at_once_and_waking_still_waits_for_the_unlock(self):
        s = self.buffering()
        s.lock_changed(True)
        s.exited(0)
        self.p.take()
        s.sleep_changed(True)
        self.assertEqual(self.p.take(), [('publish', 'paused'), 'allow'])
        s.sleep_changed(False)
        self.assertEqual(self.p.take(), ['hold', ('publish', 'paused')])
        self.assertEqual(self.p.last()['paused_reason'], 'lock')
        s.lock_changed(False)
        self.assertEqual(self.p.take(), [('publish', 'starting'), 'spawn'])

    def test_its_screen_leaving_turns_it_off_and_says_so(self):
        s = self.buffering()
        s.monitor_removed('eDP-1')
        self.assertEqual(self.p.take(), [])
        s.monitor_removed('HDMI-A-1')
        self.assertEqual(self.p.take(), [('publish', 'stopping'), ('stop', False)])
        s.exited(0)
        self.assertEqual(self.p.last()['reason'], 'The screen it recorded was disconnected.')
        self.assertEqual((self.p.last()['phase'], self.p.code), ('stopped', 0))
        self.assertEqual(self.p.notes, ['Instant replay turned off: the screen it recorded was disconnected.'])

    def test_the_end_of_the_session_ends_it_quietly(self):
        s = self.buffering()
        s.session_ended()
        s.exited(0)
        self.assertEqual((self.p.last()['phase'], self.p.last()['reason'], self.p.code), ('stopped', 'The desktop session ended.', 0))
        self.assertEqual(self.p.notes, [])

    def test_its_screen_leaving_while_paused_ends_it_at_once(self):
        s = self.start(locked=True)
        s.monitor_removed('HDMI-A-1')
        self.assertTrue(s.done)
        self.assertNotIn('spawn', self.p.take())

    def test_a_crash_starts_it_again_after_a_pause(self):
        s = self.buffering()
        s.exited(3)
        self.assertEqual(self.p.take(), [('publish', 'starting')])
        self.assertEqual(s.state, 'backoff')
        self.p.advance(1.9)
        self.assertEqual(self.p.take(), [])
        self.p.advance(0.2)
        self.assertEqual(self.p.take(), [('publish', 'starting'), 'spawn'])
        self.assertEqual(self.p.notes, [])

    def test_three_failures_within_a_minute_turn_it_off(self):
        s = self.buffering()
        for pause in (2.0, 5.0):
            s.exited(3)
            self.p.advance(pause)
            s.ready()
        s.exited(3)
        self.assertTrue(s.done)
        self.assertEqual((self.p.last()['phase'], self.p.last()['error'], self.p.code),
                         ('failed', 'Capturing the screen failed.', 1))
        self.assertEqual(self.p.notes, ['Instant replay turned off. Capturing the screen failed.'])

    def test_failures_far_apart_are_mended_each_time(self):
        s = self.buffering()
        for _ in range(5):
            s.exited(3)
            self.p.advance(2.0)
            s.ready()
            self.p.advance(61)
        self.assertFalse(s.done)
        self.assertEqual(s.state, 'buffering')

    def test_exit_2_is_tried_again_and_with_sound_names_both_causes(self):
        # gsr 6.1.3 exits 2 for a screen it can't record, and also when the sound server has no default
        # device to record: not final, and the message says both when sound was asked for.
        for sound, message in ((True, gsr.EXIT_SOUND_OR_SCREEN), (False, "GPU Screen Recorder can't record this screen.")):
            with self.subTest(sound=sound):
                self.p = FakePlatform()
                s = replay.Supervisor(self.p, 'HDMI-A-1', sound=sound)
                s.begin()
                s.ready()
                for pause in (2.0, 5.0):
                    s.exited(2)
                    self.assertEqual(s.state, 'backoff')
                    self.p.advance(pause)
                    s.ready()
                s.exited(2)
                self.assertTrue(s.done)
                self.assertEqual((self.p.last()['phase'], self.p.last()['error']), ('failed', message))
                self.assertEqual(self.p.notes, ['Instant replay turned off. ' + message])

    def test_an_exit_no_restart_can_mend_is_final(self):
        for code, message in ((51, "The screen to record isn't connected."),
                              (54, "This screen's graphics card can't encode H.264 video.")):
            with self.subTest(code=code):
                s = self.buffering()
                s.exited(code)
                self.assertTrue(s.done)
                self.assertEqual((self.p.last()['phase'], self.p.last()['error']), ('failed', message))

    def test_a_start_that_never_answers_counts_as_a_failure(self):
        s = self.start()
        self.p.take()
        s.ready_timeout()
        self.assertEqual(self.p.take(), [('publish', 'stopping'), ('stop', False)])
        s.exited(-9)
        self.assertEqual(s.state, 'backoff')
        self.assertEqual(len(s.failures), 1)

    def test_a_late_answer_or_timeout_changes_nothing(self):
        s = self.buffering()
        s.ready_timeout()
        s.ready()
        self.assertEqual((s.state, self.p.take()), ('buffering', []))

    def test_stopping_during_the_pause_after_a_crash_ends_without_a_start(self):
        s = self.buffering()
        s.exited(3)
        s.stop()
        self.assertTrue(s.done)
        self.assertEqual(self.p.timers, {})
        self.assertNotIn('spawn', self.p.take())

    def test_locking_during_the_pause_after_a_crash_waits_for_the_unlock(self):
        s = self.buffering()
        s.exited(3)
        s.lock_changed(True)
        self.assertEqual((s.state, self.p.timers), ('paused', {}))
        s.lock_changed(False)
        self.assertIn('spawn', self.p.take())

    def test_a_stop_while_it_stops_for_the_lock_finishes_once_it_exited(self):
        s = self.buffering()
        s.lock_changed(True)
        s.stop()
        self.assertFalse(s.done)
        s.exited(0)
        self.assertTrue(s.done)
        self.assertEqual(self.p.last()['phase'], 'stopped')

    def test_a_crash_while_locking_is_counted_but_waits_for_the_unlock(self):
        s = self.buffering()
        s.lock_changed(True)
        self.p.take()
        s.exited(3)                 # it was stopping anyway
        self.assertEqual(s.state, 'paused')

    def test_the_platform_s_reason_for_not_starting_is_the_one_told(self):
        self.p = FakePlatform()
        self.p.can_spawn = False
        self.p.spawn_error = 'GPU Screen Recorder is not installed.'
        replay.Supervisor(self.p, 'HDMI-A-1').begin()
        self.assertEqual(self.p.notes, ['Instant replay turned off. GPU Screen Recorder is not installed.'])

    def test_a_recorder_that_cannot_start_at_all_ends_it(self):
        self.p = FakePlatform()
        self.p.can_spawn = False
        s = replay.Supervisor(self.p, 'HDMI-A-1')
        s.begin()
        self.assertTrue(s.done)
        self.assertEqual((self.p.last()['phase'], self.p.code), ('failed', 1))
        self.assertEqual(self.p.notes, ["Instant replay turned off. GPU Screen Recorder couldn't be started."])

    def test_events_after_the_end_change_nothing(self):
        s = self.buffering()
        s.stop()
        s.exited(0)
        self.p.take()
        for event in (lambda: s.lock_changed(True), lambda: s.sleep_changed(True), lambda: s.monitor_removed('HDMI-A-1'),
                      s.stop, lambda: s.exited(3), s.ready):
            event()
        self.assertEqual([entry for entry in self.p.take() if entry != 'hold'], [])
        self.assertTrue(s.done)


# ------------------------------------------------------------------------------------------------ files

class FilesTest(unittest.TestCase):
    def setUp(self):
        self.folder = scratch(self, 'replay-')

    def test_settings_default_and_validate(self):
        path = self.folder / 'replay.json'
        self.assertEqual(replay.load_settings(path), {'version': 1, 'seconds': 30, 'audio': 'desktop', 'monitor': 'focused'})
        replay.save_settings(path, {'version': 1, 'seconds': 120, 'audio': 'none', 'monitor': 'HDMI-A-1'})
        self.assertEqual(oct(path.stat().st_mode & 0o777), '0o600')
        self.assertEqual(replay.load_settings(path)['seconds'], 120)
        for bad in ({'version': 1, 'seconds': 45, 'audio': 'none', 'monitor': 'focused'},
                    {'version': 1, 'seconds': 30, 'audio': 'loud', 'monitor': 'focused'},
                    {'version': 1, 'seconds': 30, 'audio': 'none', 'monitor': 'not a name'},
                    {'version': 2, 'seconds': 30, 'audio': 'none', 'monitor': 'focused'},
                    {'version': 1, 'seconds': 30, 'audio': 'none', 'monitor': 'focused', 'extra': 1}):
            with self.subTest(bad=bad):
                with self.assertRaises(replay.ReplayError):
                    replay.save_settings(path, bad)
        path.write_text('{"version": 1}')
        path.chmod(0o600)
        self.assertEqual(replay.load_settings(path)['seconds'], 30)     # unreadable settings: the defaults

    def test_every_writer_merges_under_the_lock(self):
        replay.update_state(self.folder, {'active': True, 'phase': 'starting', 'last_saved': '/a.mp4'})
        replay.update_state(self.folder, {'phase': 'buffering'})
        state = replay.read_state(self.folder)
        self.assertEqual((state['active'], state['phase'], state['last_saved'], state['version']),
                         (True, 'buffering', '/a.mp4', 1))
        self.assertEqual(oct((self.folder / 'replay.json').stat().st_mode & 0o777), '0o600')
        threads = [threading.Thread(target=replay.update_state, args=(self.folder, {'field%d' % n: n}))
                   for n in range(20)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        state = replay.read_state(self.folder)
        self.assertEqual(sorted(key for key in state if key.startswith('field')), sorted('field%d' % n for n in range(20)))

    def test_a_new_run_keeps_the_last_saved_replay(self):
        job = {'version': 1, 'run_id': 'a' * 32, 'target': 'eDP-1', 'seconds': 60, 'audio': 'desktop', 'kbps': 15000,
               'started_at': 5.0}
        state = replay.starting_state(job, {'last_saved': '/r.mp4', 'saved_at': 4.0, 'saved_seconds': 30, 'error': 'x'})
        self.assertEqual((state['active'], state['phase'], state['target'], state['seconds'], state['error']),
                         (True, 'starting', 'eDP-1', 60, None))
        self.assertEqual((state['last_saved'], state['saved_at'], state['saved_seconds']), ('/r.mp4', 4.0, 30))

    def test_the_run_file_is_checked_against_its_token(self):
        job = {'version': 1, 'run_id': 'b' * 32, 'target': 'eDP-1', 'seconds': 30, 'audio': 'none', 'kbps': 15000,
               'started_at': 1.0}
        replay.write_run(self.folder, job)
        self.assertEqual(replay.read_run(self.folder, 'b' * 32), job)
        for token in ('c' * 32, 'B' * 32, 'b' * 31, '../x'):
            with self.subTest(token=token), self.assertRaises(replay.ReplayError):
                replay.read_run(self.folder, token)
        replay.write_run(self.folder, {**job, 'kbps': 999})
        with self.assertRaises(replay.ReplayError):
            replay.read_run(self.folder, 'b' * 32)

    def test_a_saved_replay_gets_goose_s_name_and_nothing_is_ever_replaced(self):
        saved = self.folder / 'Replay_2026-10-13_11-02-33.mp4'
        saved.write_bytes(b'video')
        saved.chmod(0o644)
        path = replay.adopt_saved(str(saved), self.folder)
        self.assertRegex(path.name, r'^replay-\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}-[a-f0-9]{8}\.mp4$')
        self.assertEqual((path.read_bytes(), saved.exists()), (b'video', False))
        self.assertEqual(oct(path.stat().st_mode & 0o777), '0o600')

    def test_what_the_recorder_reports_is_checked(self):
        elsewhere = scratch(self, 'other-')
        (elsewhere / 'Replay_2026-10-13_11-02-33.mp4').write_bytes(b'v')
        (self.folder / 'Replay_2026-10-13_11-02-34.mp4').write_bytes(b'')
        (self.folder / 'notes.txt').write_bytes(b'v')
        os.symlink(elsewhere / 'Replay_2026-10-13_11-02-33.mp4', self.folder / 'Replay_2026-10-13_11-02-35.mp4')
        for reported in (None, 42, 'relative/Replay_2026-10-13_11-02-33.mp4',
                         str(elsewhere / 'Replay_2026-10-13_11-02-33.mp4'),
                         str(self.folder / 'Replay_2026-10-13_11-02-34.mp4'),            # empty
                         str(self.folder / 'notes.txt'),
                         str(self.folder / 'Replay_2026-10-13_11-02-35.mp4')):           # a link
            with self.subTest(reported=reported), self.assertRaises((replay.ReplayError, OSError)):
                replay.adopt_saved(reported, self.folder)

    def test_the_lock_screen_is_a_held_lock_file(self):
        path = self.folder / 'lock'
        self.assertFalse(replay.lock_held(path))
        self.assertFalse(path.exists(), 'the probe never creates the file')
        fd = os.open(path, os.O_CREAT | os.O_RDWR, 0o600)
        self.addCleanup(os.close, fd)
        self.assertFalse(replay.lock_held(path))
        fcntl.flock(fd, fcntl.LOCK_EX)
        self.assertTrue(replay.lock_held(path))
        fcntl.flock(fd, fcntl.LOCK_UN)
        self.assertFalse(replay.lock_held(path))

    def test_hyprland_s_event_socket_path(self):
        self.assertEqual(replay.socket2_path({'HYPRLAND_INSTANCE_SIGNATURE': 'abc_123', 'XDG_RUNTIME_DIR': '/run/user/1000'}),
                         Path('/run/user/1000/hypr/abc_123/.socket2.sock'))
        self.assertIsNone(replay.socket2_path({'XDG_RUNTIME_DIR': '/run/user/1000'}))
        self.assertIsNone(replay.socket2_path({'HYPRLAND_INSTANCE_SIGNATURE': '../x'}))

    def test_replay_sound(self):
        self.assertEqual(replay.audio_arguments('desktop'), ['-a', 'default_output'])
        self.assertEqual(replay.audio_arguments('desktop_microphone'), ['-a', 'default_output|default_input'])
        self.assertEqual(replay.audio_arguments('none'), [])


# ------------------------------------------------------------------------------------------------ the real loop

class Socket2Server:
    """Hyprland's event socket, as far as the worker reads it."""

    def __init__(self, path):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.bind(str(path))
        self.sock.listen(1)
        self.client = None
        self.ready = threading.Event()
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        try:
            self.client, _ = self.sock.accept()
        except OSError:
            return
        self.ready.set()

    def send(self, line):
        self.ready.wait(5)
        self.client.sendall((line + '\n').encode())

    def close(self):
        for sock in (self.client, self.sock):
            if sock is not None:
                sock.close()


class WorkerTest(unittest.TestCase):
    def setUp(self):
        self.folder = scratch(self, 'rw-')
        self.runtime = self.folder / 'rt'
        self.runtime.mkdir(mode=0o700)
        self.replays = self.folder / 'Replays'
        self.replays.mkdir(mode=0o700)
        self.record = self.folder / 'gsr.jsonl'
        self.lock_path = self.folder / 'lock'
        environment = mock.patch.dict(os.environ, {'FAKE_GSR_RECORD': str(self.record), 'FAKE_GSR_STARTUP': '0.1',
                                                   'FAKE_GSR_PLAN': '["ok"]'})
        environment.start()
        self.addCleanup(environment.stop)
        for name, value in (('READY_SECONDS', 3), ('BACKOFF', (0.3, 0.5)), ('STOP_GRACE', 2), ('SLEEP_GRACE', 1),
                            ('SAVE_WAIT', 3)):
            patcher = mock.patch.object(replay, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.notes = []
        self.job = {'version': 1, 'run_id': 'a' * 32, 'target': 'HDMI-A-1', 'seconds': 30, 'audio': 'desktop',
                    'kbps': 20000, 'started_at': time.time()}
        replay.update_state(self.runtime, replay.starting_state(self.job, {}), replace=True)

    def plan(self, *steps):
        os.environ['FAKE_GSR_PLAN'] = json.dumps(list(steps))

    def worker(self, **options):
        return replay.Worker(self.job, runtime=self.runtime, folder=self.replays, notify=self.notes.append,
                             gsr_binary=str(FAKE_GSR), lock_path=self.lock_path,
                             **{'use_bus': False, 'kms_server': None, **options})

    def run_with(self, worker, driver, timeout=40):
        """Run the worker here while `driver(worker)` acts from a thread; returns its exit code."""
        errors = []
        def drive():
            try:
                driver(worker)
            except BaseException as error:          # report it here, and end the worker
                errors.append(error)
                worker.request_stop()
        thread = threading.Thread(target=drive, daemon=True)
        thread.start()
        guard = threading.Timer(timeout, worker.request_stop)
        guard.start()
        try:
            code = worker.run(install_signals=False)
        finally:
            guard.cancel()
        thread.join(10)
        if errors:
            raise errors[0]
        return code

    def state(self):
        return replay.read_state(self.runtime)

    def wait(self, predicate, what, timeout=10):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if predicate():
                return
            time.sleep(0.03)
        raise AssertionError('timed out waiting for ' + what + '; state ' + json.dumps(self.state()))

    def phase(self, phase, reason=None):
        self.wait(lambda: self.state().get('phase') == phase and (reason is None or self.state().get('paused_reason') == reason),
                  'phase ' + phase)

    def events(self, kind=None):
        if not self.record.exists():
            return []
        events = [json.loads(line) for line in self.record.read_text().splitlines()]
        return [event for event in events if kind is None or event['event'] == kind]

    def test_it_buffers_saves_through_the_socket_and_stops(self):
        saved = []
        def driver(worker):
            self.phase('buffering')
            self.assertEqual(self.state()['worker_pid'], os.getpid())
            ok, data = gsr.request(self.runtime / 'replay.sock', 'save-replay', {'seconds': 30}, timeout=5)
            saved.append(replay.adopt_saved(data, self.replays))
            worker.request_stop()
        self.assertEqual(self.run_with(self.worker(), driver), 0)
        start, = self.events('start')
        self.assertEqual(start['argv'], gsr.replay_command('HDMI-A-1', self.replays, self.runtime / 'replay.sock', 30,
                                                           20000, ['-a', 'default_output'], gsr='')[1:])
        self.assertEqual([event['signal'] for event in self.events('signal')], [signal.SIGINT])
        state = self.state()
        self.assertEqual((state['active'], state['phase'], state['error'], state['reason'], state['worker_pid']),
                         (False, 'stopped', None, None, None))
        self.assertTrue(saved[0].exists())
        self.assertFalse((self.runtime / 'replay.sock').exists())
        self.assertEqual(oct((self.runtime / 'replay.log').stat().st_mode & 0o777), '0o600')
        self.assertEqual(self.notes, [])

    def test_the_lock_screen_pauses_it_and_the_unlock_starts_a_fresh_buffer(self):
        def driver(worker):
            self.phase('buffering')
            fd = os.open(self.lock_path, os.O_CREAT | os.O_RDWR, 0o600)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX)
                self.phase('paused', 'lock')
                self.wait(lambda: len(self.events('exit')) == 1, 'the first recorder to end')
                time.sleep(0.5)
                self.assertEqual(len(self.events('start')), 1, 'nothing starts while locked')
            finally:
                os.close(fd)
            self.phase('buffering')
            worker.request_stop()
        self.assertEqual(self.run_with(self.worker(), driver), 0)
        starts = self.events('start')
        self.assertEqual(len(starts), 2)
        self.assertNotEqual(starts[0]['pid'], starts[1]['pid'])

    def test_its_screen_leaving_turns_it_off(self):
        server = Socket2Server(self.folder / 's2.sock')
        self.addCleanup(server.close)
        worker = self.worker(socket2_path=self.folder / 's2.sock')
        def driver(worker):
            self.phase('buffering')
            server.send('monitorremoved>>eDP-1')
            server.send('workspacev2>>3,3')
            time.sleep(0.5)
            self.assertEqual(self.state()['phase'], 'buffering')
            server.send('monitorremovedv2>>1,HDMI-A-1,Dell Inc. DELL S2817Q')
        self.assertEqual(self.run_with(worker, driver), 0)
        state = self.state()
        self.assertEqual((state['active'], state['phase'], state['reason']),
                         (False, 'stopped', 'The screen it recorded was disconnected.'))
        self.assertEqual(self.notes, ['Instant replay turned off: the screen it recorded was disconnected.'])

    def test_hyprland_going_away_ends_it(self):
        server = Socket2Server(self.folder / 's2.sock')
        self.addCleanup(server.close)
        worker = self.worker(socket2_path=self.folder / 's2.sock')
        def driver(worker):
            self.phase('buffering')
            server.ready.wait(5)
            server.client.close()
        self.assertEqual(self.run_with(worker, driver), 0)
        state = self.state()
        self.assertEqual((state['active'], state['phase'], state['reason']), (False, 'stopped', 'The desktop session ended.'))
        self.assertEqual([event['signal'] for event in self.events('signal')], [signal.SIGINT])

    def test_a_recorder_that_keeps_crashing_turns_it_off_after_three_tries(self):
        self.plan('crash:0.3:3')
        self.assertEqual(self.run_with(self.worker(), lambda worker: None), 1)
        self.assertEqual(len(self.events('start')), 3)
        state = self.state()
        self.assertEqual((state['active'], state['phase'], state['error']), (False, 'failed', 'Capturing the screen failed.'))
        self.assertEqual(self.notes, ['Instant replay turned off. Capturing the screen failed.'])

    def test_a_crash_is_mended(self):
        self.plan('crash:0.3:3', 'ok')
        def driver(worker):
            self.wait(lambda: len(self.events('start')) == 2, 'a second start')
            self.phase('buffering')
            worker.request_stop()
        self.assertEqual(self.run_with(self.worker(), driver), 0)
        self.assertEqual(self.notes, [])

    def test_a_recorder_that_lost_its_capture_permission_is_never_started(self):
        # (it would ask for an administrator password out of nowhere)
        with mock.patch.object(gsr, 'available', return_value=(False, "GPU Screen Recorder's screen capture helper "
                                                                       'lacks its capture permission.')):
            code = self.run_with(self.worker(kms_server='/usr/bin/gsr-kms-server'), lambda worker: None)
        self.assertEqual((code, self.events('start')), (1, []))
        self.assertEqual(self.state()['error'], "GPU Screen Recorder's screen capture helper lacks its capture permission.")
        self.assertEqual(self.notes, ["Instant replay turned off. GPU Screen Recorder's screen capture helper lacks its "
                                      'capture permission.'])

    def test_no_such_screen_is_final(self):
        self.plan('exit:51')
        self.assertEqual(self.run_with(self.worker(), lambda worker: None), 1)
        self.assertEqual(len(self.events('start')), 1)
        self.assertEqual(self.state()['error'], "The screen to record isn't connected.")

    def test_a_start_that_never_answers_is_stopped_and_tried_again(self):
        self.plan('hang', 'ok')
        def driver(worker):
            self.wait(lambda: len(self.events('start')) == 2, 'a second start', timeout=15)
            self.phase('buffering')
            worker.request_stop()
        self.assertEqual(self.run_with(self.worker(), driver), 0)
        first = self.events()[0]['pid']
        self.assertIn(signal.SIGINT, [event['signal'] for event in self.events('signal') if event['pid'] == first])

    def test_a_stop_waits_for_a_save_in_progress(self):
        self.plan('slowsave:1.0')
        results = []
        def save():
            with replay.flocked(self.runtime / replay.SAVE_LOCK, timeout=5):
                results.append(gsr.request(self.runtime / 'replay.sock', 'save-replay', None, timeout=10))
        def driver(worker):
            self.phase('buffering')
            saver = threading.Thread(target=save)
            saver.start()
            self.wait(lambda: self.events('request') and self.events('request')[-1]['name'] == 'save-replay', 'the save')
            worker.request_stop()
            saver.join(10)
        self.assertEqual(self.run_with(self.worker(), driver), 0)
        self.assertTrue(results and results[0][0], results)
        saved, = self.events('saved')
        interrupt, = self.events('signal')
        self.assertLess(saved['t'], interrupt['t'], 'the save finished before the recorder was stopped')

    def test_sleep_during_a_stop_for_the_lock_does_not_wait_for_the_save(self):
        # Super+L while a save runs: the lock's stop waits for the save (SAVE_WAIT). The lid closing then must not:
        # logind waits 5 s for delay inhibitors, so the recorder is signalled within SLEEP_SAVE_WAIT.
        self.plan('slowsave:6')
        marks = {}

        def save():
            with replay.flocked(self.runtime / replay.SAVE_LOCK, timeout=5):
                try:
                    gsr.request(self.runtime / 'replay.sock', 'save-replay', None, timeout=15)
                except gsr.IpcError:
                    pass                            # the recorder was stopped for sleep in the middle of it

        def driver(worker):
            self.phase('buffering')
            threading.Thread(target=save, daemon=True).start()
            self.wait(lambda: self.events('request') and self.events('request')[-1]['name'] == 'save-replay', 'the save')
            fd = os.open(self.lock_path, os.O_CREAT | os.O_RDWR, 0o600)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX)                          # Super+L
                self.phase('stopping')
                time.sleep(0.3)
                marks['sleep'] = time.time()
                worker.sleep_events.append(True)                        # the lid: PrepareForSleep(true)
                self.phase('paused', 'sleep')
                worker.request_stop()
            finally:
                os.close(fd)

        with mock.patch.object(replay, 'SAVE_WAIT', 6):
            self.assertEqual(self.run_with(self.worker(), driver), 0)
        interrupt = self.events('signal')[0]
        self.assertEqual(interrupt['signal'], signal.SIGINT)
        self.assertLess(interrupt['t'] - marks['sleep'], replay.SLEEP_SAVE_WAIT + 0.6,
                        'the recorder was signalled soon after PrepareForSleep, not after the save wait')

    @unittest.skipUnless(DBUS_DAEMON and HAVE_GI, 'needs dbus-daemon and python gi')
    def test_sleep_stops_it_before_the_inhibitor_goes_and_waking_starts_it_again(self):
        bus = self.folder / 'bus'
        bus.mkdir(mode=0o700)
        (bus / 'bus.conf').write_text(
            '<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" '
            '"http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">'
            '<busconfig><type>session</type><listen>unix:tmpdir=' + str(bus) + '</listen><auth>EXTERNAL</auth>'
            '<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/>'
            '<allow own="*"/></policy></busconfig>')
        address, pid = subprocess.check_output([DBUS_DAEMON, '--config-file=' + str(bus / 'bus.conf'), '--fork',
                                                '--print-address=1', '--print-pid=1'], text=True,
                                               env={'PATH': '/usr/bin:/bin', 'XDG_RUNTIME_DIR': str(bus)}).splitlines()
        self.addCleanup(os.kill, int(pid), signal.SIGTERM)
        logind_record = self.folder / 'logind.jsonl'
        logind = subprocess.Popen([sys.executable, '-I', '-B', str(FAKE_LOGIND), address, str(logind_record)],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        def end_logind():
            if logind.poll() is None:
                logind.kill()
                logind.wait(5)
            logind.stdin.close()
            logind.stdout.close()
        self.addCleanup(end_logind)
        self.assertEqual(logind.stdout.readline().strip(), 'ready')

        def logind_events(kind):
            if not logind_record.exists():
                return []
            return [event for event in map(json.loads, logind_record.read_text().splitlines()) if event['event'] == kind]

        def say(line):
            logind.stdin.write(line + '\n')
            logind.stdin.flush()

        def driver(worker):
            self.phase('buffering')
            self.assertEqual(len(logind_events('inhibit')), 1)
            inhibit = logind_events('inhibit')[0]
            self.assertEqual((inhibit['what'], inhibit['mode'], inhibit['who']), ('sleep', 'delay', 'GoOSe'))
            say('sleep true')
            self.phase('paused', 'sleep')
            self.wait(lambda: logind_events('released'), 'the inhibitor to go')
            exited = self.events('exit')[0]['t']
            self.assertLess(exited, logind_events('released')[0]['t'], 'the recorder was gone before sleep was allowed')
            say('sleep false')
            self.phase('buffering')
            self.wait(lambda: len(logind_events('inhibit')) == 2, 'a new inhibitor')
            worker.request_stop()

        worker = self.worker(use_bus=True, bus_address=address)
        self.assertEqual(self.run_with(worker, driver), 0)
        self.assertEqual(len(self.events('start')), 2)
        self.wait(lambda: len(logind_events('released')) == 2, 'the last inhibitor to go at the end')
        say('quit')
        self.assertEqual(logind.wait(5), 0)


if __name__ == '__main__':
    unittest.main()
