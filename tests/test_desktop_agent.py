"""desktop-agent. stop-speech --all is what the dock's Stop, Super+Ctrl+Esc, the speech menu's
Stop and the launcher run. It stops GoOSe's own voice through the agent UI, found by its exact
config file in `quickshell list --all --json` and asked by pid; then, while the voice's status
still shows a busy job, through the agent service with that job's id; and it notifies only when the
voice is still busy after both. Before that, while the agent service's voice-reply status shows GoOSe
working on a question asked by voice, it cancels the spoken answer, so nothing is spoken after the Stop;
with nothing pending it asks the service nothing. One stop-speech at a time does that (a lock file);
with --all, desktop speech is stopped at the same time, always. The sidebar actions (toggle, show, hide,
conversation, character) reach the agent UI the same way, by pid, with a fresh listing on each
retry while it starts; a toggle or show that has to start the agent UI opens it on the conversation the
last voice question went to, when that was under ten minutes ago. No program is run: the module's
subprocess.run and Popen are replaced, and the agent's config file, the statuses and the lock are
temporary files.

    python3 -m unittest discover -s tests          # from the repo root
"""
import contextlib
import fcntl
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import time
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / 'home/.local/bin/desktop-agent'


def load():
    loader = importlib.machinery.SourceFileLoader('desktop_agent_under_test', str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


da = load()
QS = da.QUICKSHELL
LIST = [QS, 'list', '--all', '--json']
JOB = 'e' * 32
SERVICE = ['/usr/bin/python3', str(da.GOOSE_CLIENT), 'voice_profile_stop', json.dumps({'job_id': JOB})]
NOTIFY = ['/usr/bin/notify-send', '--app-name=GoOSe', '--icon=goose-agent',
          "Couldn't stop GoOSe's voice", 'Open GoOSe and stop it there, or wait for it to finish.']
DESKTOP_STOP = [str(da.DESKTOP_SPEECH), 'stop']
CANCEL = ['/usr/bin/python3', str(da.GOOSE_CLIENT), 'voice_reply_cancel']
RECENT = ['/usr/bin/python3', str(da.GOOSE_CLIENT), 'voice_recent']


def instance(config_path, pid):
    return {'config_path': config_path, 'id': 'i%d' % pid, 'launch_time': '2026-10-02T20:46:21',
            'pid': pid, 'shell_id': 'f' * 32}


class FakeProcess:
    """`desktop-speech stop` as Popen starts it: it answers `answer` (status, stdout), or never
    answers in time ('timeout')."""

    def __init__(self, answer):
        self.answer = answer
        self.returncode = None
        self.killed = False
        self.waits = []

    def communicate(self, timeout=None):
        self.waits.append(timeout)
        if self.answer == 'timeout' and not self.killed:
            raise subprocess.TimeoutExpired(DESKTOP_STOP, timeout)
        self.returncode, stdout = (-9, '') if self.answer == 'timeout' else self.answer
        return stdout, None

    def kill(self):
        self.killed = True


class FakeDesktop:
    """Answers `quickshell list --all --json` with `listing` (a list, or raw text), each
    `quickshell ipc --pid PID call agent stopSpeech` from `answers` (pid -> (status, stdout), or an
    exception to raise), the agent service's voice_profile_stop with `service` (likewise, after
    running `then`), notify-send, and Popen of `desktop-speech stop` with `desktop` (an answer for
    FakeProcess, or an exception). Records every call with its keyword arguments."""

    def __init__(self, listing, answers=None, list_status=0, list_error=None, service=None, then=None,
                 desktop=(0, '{"ok": true, "message": "Speech stopped; queue cleared."}'), cancel=None,
                 cancel_then=None):
        self.listing = listing
        self.answers = answers or {}
        self.list_status = list_status
        self.list_error = list_error
        self.service = service
        self.then = then
        self.desktop = desktop
        self.cancel = cancel                # the service's voice_reply_cancel: (status, stdout) or an exception
        self.cancel_then = cancel_then
        self.process = None
        self.calls = []

    def run(self, argv, **kwargs):
        argv = list(argv)
        self.calls.append((argv, kwargs))
        if argv == LIST:
            if self.list_error:
                raise self.list_error
            text = self.listing if isinstance(self.listing, str) else json.dumps(self.listing, indent=4)
            return subprocess.CompletedProcess(argv, self.list_status, text + '\n', '')
        if argv[:3] == [QS, 'ipc', '--pid'] and argv[4:] == ['call', 'agent', 'stopSpeech']:
            return self.answer(argv, self.answers.get(int(argv[3]), (255, 'No instance found for pid %s' % argv[3])))
        if argv == CANCEL:
            if self.cancel is None:
                raise AssertionError('asked the agent service to cancel a pending answer: nothing was pending')
            if self.cancel_then:
                self.cancel_then()
            return self.answer(argv, self.cancel)
        if argv[:3] == SERVICE[:3]:
            if self.service is None:
                raise AssertionError('asked the agent service: %r' % (argv,))
            if self.then:
                self.then()
            return self.answer(argv, self.service)
        if argv == NOTIFY:
            return subprocess.CompletedProcess(argv, 0, None, None)
        raise AssertionError('unexpected command: %r' % (argv,))

    @staticmethod
    def answer(argv, answer):
        if isinstance(answer, BaseException):
            raise answer
        status, stdout = answer
        return subprocess.CompletedProcess(argv, status, stdout + '\n', '')

    def popen(self, argv, **kwargs):
        self.calls.append((list(argv), kwargs))
        if list(argv) != DESKTOP_STOP:
            raise AssertionError('unexpected program: %r' % (argv,))
        if isinstance(self.desktop, BaseException):
            raise self.desktop
        self.process = FakeProcess(self.desktop)
        return self.process

    @property
    def argvs(self):
        return [argv for argv, _ in self.calls]


class StopSpeechTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name)
        self.agent = root / 'goose-agent/ui/main.qml'
        self.agent.parent.mkdir(parents=True)
        self.agent.write_text('// agent UI\n')
        self.shell = str(root / '.config/quickshell/shell.qml')
        self.wallpaper = str(root / '.config/xhr1s-backgrounds/qml/shell.qml')
        self.settings = str(root / '.local/lib/goose-settings/main.qml')
        runtime = root / 'run'
        (runtime / 'goose-rvc').mkdir(parents=True, mode=0o700)
        (runtime / 'goose-voice-reply').mkdir(mode=0o700)
        self.status = runtime / 'goose-rvc/status.json'
        self.reply = runtime / 'goose-voice-reply/status.json'
        self.lock = runtime / 'desktop-agent-stop-speech.lock'
        for name, value in (('CHAT_CONFIG', self.agent), ('GOOSE_SPEECH_STATUS', self.status),
                            ('VOICE_REPLY_STATUS', self.reply), ('STOP_LOCK', self.lock)):
            patcher = mock.patch.object(da, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def voice(self, phase, age=0.0, **changes):
        """Writes GoOSe's voice status as the agent does (rvc_playback: a private file renamed
        into place; it reports "converting" as synthesizing, but a status naming it counts the
        same), `age` seconds old."""
        busy = phase in {'queued', 'synthesizing', 'converting', 'speaking'}
        value = {'version': 1, 'route': 'goose_rvc', 'source': 'agent', 'phase': phase, 'stage': phase,
                 'level': .4 if phase == 'speaking' else 0.0, 'job_id': JOB if busy else None,
                 'last_job_id': None, 'last_job_outcome': None, 'error': None,
                 'updated': round(time.time() - age, 3)}
        value.update(changes)
        temporary = self.status.with_name('.status-test')
        temporary.write_text(json.dumps(value))
        temporary.chmod(0o600)
        os.replace(temporary, self.status)

    def pending(self, phase='thinking', age=0.0, asked=30.0, **changes):
        """The agent service's voice-reply status as it writes it (voice_reply.py: a private file renamed into
        place), written `age` seconds ago for a question asked `asked` seconds ago."""
        now = time.time()
        value = {'version': 1, 'phase': phase, 'conversation': 'a' * 32 if phase != 'idle' else '',
                 'since': round(now - asked, 3) if phase != 'idle' else 0, 'updated': round(now - age, 3)}
        value.update(changes)
        temporary = self.reply.with_name('.status-test')
        temporary.write_text(json.dumps(value))
        temporary.chmod(0o600)
        os.replace(temporary, self.reply)

    def stop(self, fake, argv=('stop-speech',)):
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(da.subprocess, 'run', side_effect=fake.run), \
                mock.patch.object(da.subprocess, 'Popen', side_effect=fake.popen), \
                mock.patch.object(da.time, 'sleep') as sleep, \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            status = da.main(list(argv))
        sleep.assert_not_called()
        for command in fake.argvs:
            self.assertNotIn('--path', command, 'never `quickshell ipc --path`: it can name another instance')
            self.assertNotIn('--daemonize', command)
            self.assertNotIn('/usr/bin/systemctl', command)
        if '--all' not in argv:
            self.assertNotIn(DESKTOP_STOP, fake.argvs)
        return status, out.getvalue(), err.getvalue()

    def assert_notified(self, fake, notified):
        self.assertEqual(fake.argvs.count(NOTIFY), 1 if notified else 0)
        self.assertFalse([argv for argv in fake.argvs if argv[0] == '/usr/bin/notify-send' and argv != NOTIFY])

    # ---- The agent UI, found by its exact config file and asked by pid.

    def test_default_paths(self):
        module = load()
        self.assertEqual(module.CHAT_CONFIG, Path.home() / 'goose-agent/ui/main.qml')
        self.assertEqual(module.GOOSE_CLIENT, Path.home() / 'goose-agent/client.py')
        self.assertEqual(module.DESKTOP_SPEECH, Path.home() / '.local/bin/desktop-speech')
        with mock.patch.dict(os.environ, {'XDG_RUNTIME_DIR': '/run/user/4242'}):
            module = load()
            self.assertEqual(module.GOOSE_SPEECH_STATUS, Path('/run/user/4242/goose-rvc/status.json'))
            self.assertEqual(module.STOP_LOCK, Path('/run/user/4242/desktop-agent-stop-speech.lock'))

    def test_asks_the_agent_ui_found_by_exact_config_path_by_pid(self):
        # As live: the wallpaper, the desktop shell, the agent UI and Settings all run.
        self.voice('speaking')
        fake = FakeDesktop([instance(self.wallpaper, 2687652), instance(self.shell, 2688518),
                            instance(str(self.agent), 2682232), instance(self.settings, 2683424)],
                           {2682232: (0, 'stopping')})
        self.assertEqual(self.stop(fake), (0, 'stopping\n', ''))
        self.assertEqual(fake.argvs, [LIST, [QS, 'ipc', '--pid', '2682232', 'call', 'agent', 'stopSpeech']])

    def test_idle_when_nothing_of_goose_plays(self):
        # Whatever the agent UI said, or with none running, a status that shows no busy job ends it.
        cases = {
            'no instance': (FakeDesktop('No running instances.'), [LIST]),
            'no quickshell': (FakeDesktop([], list_error=FileNotFoundError(2, 'No such file', QS)), [LIST]),
            'agent UI idle': (FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'idle')}), None),
            'agent UI disconnected': (FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'unavailable')}), None),
            'agent UI gone': (FakeDesktop([instance(str(self.agent), 77)], {77: (255, 'No instance found for pid 77')}), None),
            'agent UI too slow': (FakeDesktop([instance(str(self.agent), 42)], {42: subprocess.TimeoutExpired([QS], 3)}), None),
            'older agent UI': (FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'Function not found.')}), None),
        }
        for status in ('missing', 'idle'):
            if status == 'idle':
                self.voice('idle', last_job_id=JOB, last_job_outcome='completed')
            for name, (fake, argvs) in cases.items():
                with self.subTest(status=status, case=name):
                    fake.calls.clear()
                    self.assertEqual(self.stop(fake), (0, 'idle\n', ''))
                    if argvs is not None:
                        self.assertEqual(fake.argvs, argvs)
                    self.assert_notified(fake, False)

    def test_only_the_exact_agent_config_counts(self):
        # Look-alikes of the agent's path never count: only its exact file does.
        lookalikes = [instance(self.shell, 11), instance(self.wallpaper, 12),
                      instance(str(self.agent) + '.bak', 13), instance(str(self.agent.parent), 14),
                      instance('goose-agent/ui/main.qml', 15), instance(str(self.agent.parent / 'Main.qml'), 16)]
        fake = FakeDesktop(lookalikes, {pid: (0, 'stopping') for pid in range(11, 17)})
        self.assertEqual(self.stop(fake), (0, 'idle\n', ''))
        self.assertEqual(fake.argvs, [LIST])

    def test_symlinked_config_path_is_the_same_file(self):
        link = Path(self.temp.name) / 'link.qml'
        link.symlink_to(self.agent)
        fake = FakeDesktop([instance(str(link), 31)], {31: (0, 'stopping')})
        self.assertEqual(self.stop(fake), (0, 'stopping\n', ''))

    def test_invalid_pids_are_never_asked(self):
        entries = []
        for pid in (0, -1, True, '42', 4.2, None):
            entry = instance(str(self.agent), 1)
            entry['pid'] = pid
            entries.append(entry)
        entries.append({'config_path': str(self.agent)})
        entries.append('not an instance')
        fake = FakeDesktop(entries)
        self.assertEqual(self.stop(fake), (0, 'idle\n', ''))
        self.assertEqual(fake.argvs, [LIST])

    def test_every_agent_instance_is_asked_and_stopping_wins(self):
        # Two instances of the agent UI (a restart in progress): both are asked.
        self.voice('speaking')
        fake = FakeDesktop([instance(str(self.agent), 51), instance(str(self.agent), 52)],
                           {51: (0, 'idle'), 52: (0, 'stopping')})
        self.assertEqual(self.stop(fake), (0, 'stopping\n', ''))
        self.assertEqual([argv[3] for argv in fake.argvs[1:]], ['51', '52'])

    def test_stopping_wins_over_an_instance_that_failed(self):
        self.voice('speaking')
        fake = FakeDesktop([instance(str(self.agent), 51), instance(str(self.agent), 52)],
                           {51: subprocess.TimeoutExpired([QS, 'ipc'], 3), 52: (0, 'stopping')})
        self.assertEqual(self.stop(fake), (0, 'stopping\n', ''))

    # ---- Then the agent service, while the status still shows a busy job.

    def test_the_service_stops_what_the_agent_ui_could_not(self):
        # Not running (mid-restart), freshly reloaded without the job yet ("idle"), disconnected
        # ("unavailable"), too slow, from before stopSpeech, or not listable: the service is asked
        # with the job in the status.
        answer = (0, json.dumps({'ok': True, 'stopped': True, 'job_id': JOB}))
        cases = {
            'no agent UI': FakeDesktop('No running instances.', service=answer),
            'agent UI idle': FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'idle')}, service=answer),
            'agent UI disconnected': FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'unavailable')}, service=answer),
            'agent UI too slow': FakeDesktop([instance(str(self.agent), 42)], {42: subprocess.TimeoutExpired([QS], 3)}, service=answer),
            'older agent UI': FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'Function not found.')}, service=answer),
            'listing failed': FakeDesktop('Segfault', list_status=139, service=answer),
        }
        for phase in ('queued', 'synthesizing', 'converting', 'speaking'):
            self.voice(phase)
            for name, fake in cases.items():
                with self.subTest(phase=phase, case=name):
                    fake.calls.clear()
                    self.assertEqual(self.stop(fake), (0, 'stopping\n', ''))
                    service = [(argv, kwargs) for argv, kwargs in fake.calls if argv[:3] == SERVICE[:3]]
                    self.assertEqual([argv for argv, _ in service], [SERVICE])
                    self.assertIs(service[0][1].get('stdin'), subprocess.DEVNULL)
                    self.assertEqual(service[0][1].get('timeout'), 3)
                    self.assert_notified(fake, False)

    def test_notifies_only_when_the_voice_is_still_busy_after_both(self):
        self.voice('speaking')
        fake = FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'idle')},
                           service=(1, json.dumps({'error': 'Agent disconnected.'})))
        status, out, err = self.stop(fake)
        self.assertEqual((status, out), (1, 'unavailable\n'))
        self.assertEqual(err, "GoOSe's voice didn't stop (the agent service answered: Agent disconnected.).\n")
        self.assertEqual(fake.argvs[-1], NOTIFY)
        self.assert_notified(fake, True)
        notify = fake.calls[-1][1]
        self.assertIs(notify.get('stdin'), subprocess.DEVNULL)
        self.assertLessEqual(notify.get('timeout'), 3)

    def test_failures_are_named_when_the_voice_goes_on(self):
        self.voice('synthesizing', stage='converting')
        fake = FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'Function not found.')},
                           service=subprocess.TimeoutExpired(SERVICE, 3))
        status, out, err = self.stop(fake)
        self.assertEqual((status, out), (1, 'unavailable\n'))
        self.assertEqual(err, "GoOSe's voice didn't stop (the agent UI answered: Function not found; "
                              "the agent service didn't answer in 3 s).\n")
        self.assert_notified(fake, True)

    def test_no_notification_when_the_voice_ended_meanwhile(self):
        # The service couldn't stop the job because it had just finished: nothing goes on.
        self.voice('speaking')
        fake = FakeDesktop('No running instances.',
                           service=(1, json.dumps({'error': 'Choose an accepted GoOSe speech job to stop.'})),
                           then=lambda: self.voice('idle', last_job_id=JOB, last_job_outcome='completed'))
        self.assertEqual(self.stop(fake), (0, 'idle\n', ''))
        self.assert_notified(fake, False)

    def test_a_busy_status_without_a_job_cannot_be_stopped_by_the_service(self):
        for job in (None, 'E' * 32, 'e' * 31, 42):
            with self.subTest(job=job):
                self.voice('speaking', job_id=job)
                fake = FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'idle')})
                status, out, err = self.stop(fake)
                self.assertEqual((status, out), (1, 'unavailable\n'))
                self.assertIn('its status names no job to stop', err)
                self.assertNotIn(SERVICE[:3], [argv[:3] for argv in fake.argvs])
                self.assert_notified(fake, True)

    def test_service_answers_that_are_not_a_confirmation(self):
        for answer in ((0, 'not json'), (0, json.dumps({'ok': False})), (0, json.dumps(['ok'])),
                       (2, json.dumps({'ok': True})), FileNotFoundError(2, 'No such file', '/usr/bin/python3')):
            with self.subTest(answer=answer):
                self.voice('speaking')
                fake = FakeDesktop('No running instances.', service=answer)
                status, out, err = self.stop(fake)
                self.assertEqual((status, out), (1, 'unavailable\n'))
                self.assert_notified(fake, True)

    # ---- The status file, read as the shell and live talk read it.

    def test_status_freshness_and_safety(self):
        now = 1_800_000_000.0
        def busy(phase='speaking', age=0.0, **changes):
            self.voice(phase, **changes)
            value = json.loads(self.status.read_text())
            value['updated'] = now - age if 'updated' not in changes else changes['updated']
            self.status.write_text(json.dumps(value))
            return da.goose_voice_job(now)[0]
        self.assertTrue(busy(age=2.4))
        self.assertFalse(busy(age=2.6))            # a speaking status left behind by a stopped writer
        self.assertTrue(busy(age=-2))              # from the future, but no further than a fresh one
        self.assertFalse(busy(age=-60))
        for phase in ('queued', 'synthesizing', 'converting'):
            self.assertTrue(busy(phase, age=299))  # written once a stage
            self.assertFalse(busy(phase, age=301))
        self.assertFalse(busy('idle'))
        self.assertFalse(busy('error'))
        self.assertFalse(busy('paused'))
        self.assertFalse(busy(route='desktop'))
        for updated in ('now', True, None, float('nan')):
            self.assertFalse(busy(updated=updated))
        self.assertEqual(da.goose_voice_job(time.time()), (False, ''))   # still the nan one
        self.voice('speaking')
        self.assertEqual(da.goose_voice_job(), (True, JOB))
        self.status.write_text('{"route": "goose_rvc", "phase": "speak')
        self.assertEqual(da.goose_voice_job(), (False, ''))
        self.voice('speaking')
        self.status.chmod(0o644)
        self.assertEqual(da.goose_voice_job(), (False, ''))
        self.voice('speaking')
        target = self.status.with_name('elsewhere.json')
        self.status.rename(target)
        self.status.symlink_to(target)
        self.assertEqual(da.goose_voice_job(), (False, ''))
        self.status.unlink()
        self.assertEqual(da.goose_voice_job(), (False, ''))

    # ---- --all: desktop speech too, at the same time; what Super+Ctrl+Esc and the launcher run.

    def test_all_also_stops_desktop_speech_at_the_same_time(self):
        self.voice('speaking')
        fake = FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'stopping')})
        self.assertEqual(self.stop(fake, ('stop-speech', '--all')), (0, 'stopping\n', ''))
        # Started first, waited for last.
        self.assertEqual(fake.argvs[0], DESKTOP_STOP)
        self.assertIs(fake.calls[0][1].get('stdin'), subprocess.DEVNULL)
        self.assertEqual(fake.process.waits, [5])
        self.assert_notified(fake, False)

    def test_all_with_nothing_of_goose_playing(self):
        fake = FakeDesktop('No running instances.')
        self.assertEqual(self.stop(fake, ('stop-speech', '--all')), (0, 'idle\n', ''))
        self.assertEqual(fake.argvs, [DESKTOP_STOP, LIST])

    def test_all_reports_when_desktop_speech_did_not_stop(self):
        cases = {
            'failed': ((1, json.dumps({'ok': False, 'message': 'Speech service is unavailable.'})),
                       "Desktop speech didn't stop (Speech service is unavailable.).\n"),
            'no message': ((1, ''), "Desktop speech didn't stop (status 1).\n"),
            'too slow': ('timeout', "Desktop speech didn't stop (no answer in 5 s).\n"),
            'missing': (FileNotFoundError(2, 'No such file or directory', str(da.DESKTOP_SPEECH)),
                        "Desktop speech didn't stop (No such file or directory).\n"),
        }
        for name, (desktop, message) in cases.items():
            with self.subTest(name):
                # GoOSe's voice is still stopped either way.
                self.voice('speaking')
                fake = FakeDesktop('No running instances.', desktop=desktop,
                                   service=(0, json.dumps({'ok': True, 'stopped': True})))
                self.assertEqual(self.stop(fake, ('stop-speech', '--all')), (1, 'stopping\n', message))
                if name == 'too slow':
                    self.assertTrue(fake.process.killed)

    def test_all_reports_both_when_neither_stopped(self):
        self.voice('speaking')
        fake = FakeDesktop('No running instances.', desktop=(1, ''),
                           service=(1, json.dumps({'error': 'Agent disconnected.'})))
        status, out, err = self.stop(fake, ('stop-speech', '--all'))
        self.assertEqual((status, out), (1, 'unavailable\n'))
        self.assertEqual(err.splitlines(), ["GoOSe's voice didn't stop (the agent service answered: Agent disconnected.).",
                                            "Desktop speech didn't stop (status 1)."])

    def test_every_call_has_a_bounded_timeout(self):
        self.voice('speaking')
        fake = FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'idle')},
                           service=(1, json.dumps({'error': 'Agent disconnected.'})))
        self.stop(fake, ('stop-speech', '--all'))
        self.assertEqual([argv[0] for argv in fake.argvs],
                         [str(da.DESKTOP_SPEECH), QS, QS, '/usr/bin/python3', '/usr/bin/notify-send'])
        for argv, kwargs in fake.calls:
            self.assertIs(kwargs.get('stdin'), subprocess.DEVNULL, argv)
            if argv != DESKTOP_STOP:
                self.assertIn('timeout', kwargs, argv)
                self.assertLessEqual(kwargs['timeout'], 5, argv)
        self.assertEqual(fake.process.waits, [5])

    # ---- A Stop while GoOSe is still working on a question asked by voice: nothing is spoken after it.

    CANCELLED = (0, json.dumps({'ok': True, 'cancelled': 1}))

    def test_a_stop_while_a_voice_question_thinks_cancels_its_answer(self):
        for phase in ('thinking', 'preparing'):
            with self.subTest(phase):
                self.pending(phase)
                fake = FakeDesktop('No running instances.', cancel=self.CANCELLED)
                self.assertEqual(self.stop(fake), (0, 'stopping\n', ''))
                self.assertEqual(fake.argvs, [CANCEL, LIST])
                (argv, kwargs), = [call for call in fake.calls if call[0] == CANCEL]
                self.assertIs(kwargs['stdin'], subprocess.DEVNULL)
                self.assertLessEqual(kwargs['timeout'], 5)

    def test_a_stop_with_nothing_pending_asks_the_service_nothing(self):
        """Missing, idle, left behind, too old or unsafe: the same Stop as before, and no call."""
        cases = {
            'no status': lambda: None,
            'idle': lambda: self.pending('idle'),
            'not rewritten for 6 s': lambda: self.pending(age=6),
            'asked over 5 minutes ago': lambda: self.pending(asked=301),
            'from the future': lambda: self.pending(age=-30),
            'an unknown phase': lambda: self.pending('singing'),
            'another version': lambda: self.pending(version=2),
            'a time that is not a number': lambda: self.pending(updated='now'),
            'a boolean time': lambda: self.pending(since=True),
            'no time': lambda: self.reply.write_text(json.dumps({'version': 1, 'phase': 'thinking'})),
            'not json': lambda: self.reply.write_text('{"phase": "think'),
            'not an object': lambda: self.reply.write_text('["thinking"]'),
        }
        for name, make in cases.items():
            with self.subTest(name):
                self.reply.unlink(missing_ok=True)
                make()
                if self.reply.exists():
                    self.reply.chmod(0o600)
                fake = FakeDesktop('No running instances.')          # asking the service to cancel would raise
                self.assertEqual(self.stop(fake), (0, 'idle\n', ''))
                self.assertEqual(fake.argvs, [LIST])
        # A status that is there but cannot be trusted is no more than none: a link, shared, too big.
        for name, unsafe in {'a link': 'link', 'shared': 'shared', 'too big': 'big'}.items():
            with self.subTest(name):
                self.reply.unlink(missing_ok=True)
                self.pending()
                if unsafe == 'link':
                    elsewhere = Path(self.temp.name) / 'elsewhere.json'
                    elsewhere.write_text(self.reply.read_text())
                    elsewhere.chmod(0o600)
                    self.reply.unlink()
                    self.reply.symlink_to(elsewhere)
                elif unsafe == 'shared':
                    self.reply.chmod(0o644)
                else:
                    self.pending(conversation='x' * 20000)
                fake = FakeDesktop('No running instances.')
                self.assertEqual(self.stop(fake), (0, 'idle\n', ''))
                self.assertEqual(fake.argvs, [LIST])

    def test_a_pending_answer_is_cancelled_before_the_voice_is_stopped(self):
        self.pending()
        self.voice('speaking')
        fake = FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'stopping')}, cancel=self.CANCELLED)
        self.assertEqual(self.stop(fake, ('stop-speech', '--all')), (0, 'stopping\n', ''))
        self.assertEqual(fake.argvs[:3], [DESKTOP_STOP, CANCEL, LIST])
        self.assertEqual(fake.argvs[3], [QS, 'ipc', '--pid', '42', 'call', 'agent', 'stopSpeech'])

    def test_what_the_service_says_of_the_cancel(self):
        self.pending()
        cases = {
            'nothing was left to cancel': ((0, json.dumps({'ok': True, 'cancelled': 0})), (0, 'idle\n', '')),
            'one question': ((0, json.dumps({'ok': True, 'cancelled': 2})), (0, 'stopping\n', '')),
            'a count that is not a number': ((0, json.dumps({'ok': True, 'cancelled': '2'})), (0, 'idle\n', '')),
            'a refusal': ((1, json.dumps({'error': 'Unknown session operation.'})),
                          (1, 'idle\n', "GoOSe's pending answer wasn't cancelled (the agent service answered: Unknown session operation.).\n")),
            'a service that is down': ((1, json.dumps({'error': '[Errno 2] No such file or directory'})),
                                       (1, 'idle\n', "GoOSe's pending answer wasn't cancelled (the agent service answered: [Errno 2] No such file or directory).\n")),
            'not json': ((0, 'garbage'), (1, 'idle\n', "GoOSe's pending answer wasn't cancelled (the agent service answered: status 0).\n")),
            'ok is not true': ((0, json.dumps({'ok': False})), (1, 'idle\n', "GoOSe's pending answer wasn't cancelled (the agent service answered: status 0).\n")),
            'a timeout': (subprocess.TimeoutExpired(CANCEL, 3), (1, 'idle\n', "GoOSe's pending answer wasn't cancelled (the agent service didn't answer in 3 s).\n")),
            'no python': (OSError('no such file'), (1, 'idle\n', "GoOSe's pending answer wasn't cancelled (no such file).\n")),
        }
        for name, (answer, expected) in cases.items():
            with self.subTest(name):
                fake = FakeDesktop('No running instances.', cancel=answer)
                self.assertEqual(self.stop(fake), expected)
                self.assertEqual(fake.argvs, [CANCEL, LIST])           # the voice is stopped all the same
                self.assert_notified(fake, False)                       # and nothing is announced for it

    def test_a_failed_cancel_does_not_hold_back_the_rest_of_the_stop(self):
        self.pending()
        self.voice('speaking')
        fake = FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'stopping')},
                           cancel=(1, json.dumps({'error': 'Agent disconnected.'})), desktop=(1, ''))
        status, out, err = self.stop(fake, ('stop-speech', '--all'))
        self.assertEqual((status, out), (1, 'stopping\n'))
        self.assertEqual(err.splitlines(), ["GoOSe's pending answer wasn't cancelled (the agent service answered: Agent disconnected.).",
                                            "Desktop speech didn't stop (status 1)."])
        self.assertIn([QS, 'ipc', '--pid', '42', 'call', 'agent', 'stopSpeech'], fake.argvs)

    def test_the_voice_that_cannot_be_stopped_is_still_reported_beside_a_cancelled_answer(self):
        self.pending()
        self.voice('speaking')
        fake = FakeDesktop('No running instances.', cancel=self.CANCELLED, service=(1, json.dumps({'error': 'Agent disconnected.'})))
        status, out, err = self.stop(fake)
        self.assertEqual((status, out), (1, 'unavailable\n'))
        self.assertEqual(err.splitlines(), ["GoOSe's voice didn't stop (the agent service answered: Agent disconnected.)."])
        self.assert_notified(fake, True)

    def test_a_stop_without_all_cancels_the_pending_answer_too(self):
        self.pending()
        fake = FakeDesktop('No running instances.', cancel=self.CANCELLED)
        self.assertEqual(self.stop(fake, ('stop-speech',)), (0, 'stopping\n', ''))
        self.assertIn(CANCEL, fake.argvs)

    def test_only_the_stop_that_holds_the_lock_cancels(self):
        self.pending()
        self.hold()
        fake = FakeDesktop('No running instances.')                  # asking to cancel would raise
        self.assertEqual(self.stop(fake), (0, 'stopping\n', ''))
        self.assertEqual(fake.argvs, [])
        seen = []
        fake = FakeDesktop('No running instances.', cancel=self.CANCELLED, cancel_then=lambda: seen.append(self.lock_is_free()))
        self.lock.unlink()
        self.assertEqual(self.stop(fake), (0, 'stopping\n', ''))
        self.assertEqual(seen, [False])                               # held while the service was asked
        self.assertTrue(self.lock_is_free())

    def test_a_cancel_never_starts_anything(self):
        self.pending()
        fake = FakeDesktop('No running instances.', cancel=self.CANCELLED)
        self.stop(fake, ('stop-speech', '--all'))
        for argv in fake.argvs:
            self.assertNotIn('--daemonize', argv)
            self.assertNotIn('/usr/bin/systemctl', argv)

    # ---- One stop of GoOSe's voice at a time: a Stop pressed again while one is on its way.

    def hold(self, path=None, mode=0o600):
        """Holds the stop lock (or `path`) as a running stop-speech does, until the test ends."""
        fd = os.open(path or self.lock, os.O_CREAT | os.O_RDWR, mode)
        self.addCleanup(os.close, fd)
        os.fchmod(fd, mode)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def lock_is_free(self):
        fd = os.open(self.lock, os.O_RDWR)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return True
        except BlockingIOError:
            return False
        finally:
            os.close(fd)

    def test_a_stop_while_another_stops_goose_voice_leaves_it_to_that_one(self):
        # GoOSe's voice can't be stopped, and a stop-speech is already on it: pressing again asks
        # neither the agent UI nor the service and sends no second notification, but desktop
        # speech still stops.
        self.voice('speaking')
        self.hold()
        failing = {'service': (1, json.dumps({'error': 'Agent disconnected.'}))}
        fake = FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'idle')}, **failing)
        self.assertEqual(self.stop(fake, ('stop-speech', '--all')), (0, 'stopping\n', ''))
        self.assertEqual(fake.argvs, [DESKTOP_STOP])
        self.assertEqual(fake.process.waits, [5])
        alone = FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'idle')}, **failing)
        self.assertEqual(self.stop(alone), (0, 'stopping\n', ''))
        self.assertEqual(alone.argvs, [])
        # Desktop speech's own failure is still reported.
        broken = FakeDesktop([instance(str(self.agent), 42)], desktop=(1, ''), **failing)
        self.assertEqual(self.stop(broken, ('stop-speech', '--all')),
                         (1, 'stopping\n', "Desktop speech didn't stop (status 1).\n"))

    def test_the_lock_is_held_while_goose_voice_stops_and_released_after(self):
        self.voice('speaking')
        seen = []
        fake = FakeDesktop('No running instances.', service=(1, json.dumps({'error': 'Agent disconnected.'})),
                           then=lambda: seen.append(self.lock_is_free()))
        status, out, _ = self.stop(fake, ('stop-speech', '--all'))
        self.assertEqual((status, out), (1, 'unavailable\n'))
        self.assertEqual(seen, [False])            # held while the service was asked
        self.assertTrue(self.lock_is_free())       # released once it ended (and on any exit)
        info = self.lock.lstat()
        self.assertTrue(stat.S_ISREG(info.st_mode))
        self.assertEqual(stat.S_IMODE(info.st_mode), 0o600)
        # The next press stops GoOSe's voice itself again (and notifies again: it was asked again).
        again = FakeDesktop('No running instances.', service=(1, json.dumps({'error': 'Agent disconnected.'})))
        self.assertEqual(self.stop(again)[:2], (1, 'unavailable\n'))
        self.assert_notified(again, True)

    def test_a_lock_that_cannot_be_used_never_holds_a_stop_back(self):
        elsewhere = Path(self.temp.name) / 'elsewhere.lock'

        def link_to_a_held_lock():
            self.hold(elsewhere)
            self.lock.symlink_to(elsewhere)

        def held_but_not_private():
            self.hold(mode=0o644)

        def a_folder():
            self.lock.mkdir()

        def no_runtime_folder():
            patcher = mock.patch.object(da, 'STOP_LOCK', Path(self.temp.name) / 'gone/desktop-agent-stop-speech.lock')
            patcher.start()
            self.addCleanup(patcher.stop)

        for case in (link_to_a_held_lock, held_but_not_private, a_folder, no_runtime_folder):
            with self.subTest(case.__name__):
                for path in (self.lock, elsewhere):
                    if path.is_symlink() or path.is_file():
                        path.unlink()
                    elif path.is_dir():
                        path.rmdir()
                case()
                self.voice('speaking')
                fake = FakeDesktop([instance(str(self.agent), 42)], {42: (0, 'stopping')})
                self.assertEqual(self.stop(fake, ('stop-speech', '--all')), (0, 'stopping\n', ''))
                self.assertIn([QS, 'ipc', '--pid', '42', 'call', 'agent', 'stopSpeech'], fake.argvs)
                if case is link_to_a_held_lock:
                    self.assertTrue(self.lock.is_symlink())     # never followed, never replaced

    def test_arguments(self):
        fake = FakeDesktop([])
        for argv in (('stop-speech', 'a' * 32), ('toggle', '--all'), ('--all',), ('show', '--all')):
            with self.subTest(argv=argv):
                with self.assertRaises(SystemExit) as raised, contextlib.redirect_stderr(io.StringIO()):
                    self.stop(fake, argv)
                self.assertEqual(raised.exception.code, 2)
                self.assertEqual(fake.calls, [])


SYSTEMCTL = ['/usr/bin/systemctl', '--user', 'start', 'goose-agent.service']
CAPTURE = ['/usr/bin/python3', str(da.GOOSE_CLIENT), '_request']
ACTIVE_WINDOW = {'type': 'active_window', 'app': 'foot', 'title': 'notes.md'}
UNAVAILABLE = 'The GoOSe sidebar is unavailable. Check goose-agent.service.'


class FakeAgent:
    """The programs the sidebar actions run, each call recorded with its keyword arguments:
    systemctl and the agent UI's launch (accepted); `quickshell list --all --json` answered from
    `listings` in turn (the last one repeats; a list, or raw text); `quickshell ipc --pid PID call
    agent FUNCTION ARGS...` from `answers`, (pid, function) -> (status, stdout), an exception to
    raise, or a list of those used in turn (the last one repeats), and "No instance found for
    pid PID" for any other pid; the context capture's request with `capture`; the agent service's
    voice_recent with `recent` ((status, stdout), or an exception to raise; no recent voice question by
    default); notify-send."""

    def __init__(self, listings, answers=None, capture=(0, json.dumps(ACTIVE_WINDOW)),
                 recent=(0, json.dumps({'conversation_id': None, 'asked_at': None}))):
        self.listings = listings
        self.answers = {key: list(value) if isinstance(value, list) else [value]
                        for key, value in (answers or {}).items()}
        self.capture = capture
        self.recent = recent
        self.listed = 0
        self.calls = []

    def run(self, argv, **kwargs):
        argv = list(argv)
        self.calls.append((argv, kwargs))
        if argv == SYSTEMCTL or argv == [QS, '--no-duplicate', '--daemonize', '--path', str(da.CHAT_CONFIG)]:
            return subprocess.CompletedProcess(argv, 0, None, None)
        if argv == LIST:
            listing = self.listings[min(self.listed, len(self.listings) - 1)]
            self.listed += 1
            text = listing if isinstance(listing, str) else json.dumps(listing, indent=4)
            return subprocess.CompletedProcess(argv, 0, text + '\n', '')
        if argv[:3] == [QS, 'ipc', '--pid'] and argv[4:6] == ['call', 'agent']:
            queue = self.answers.get((int(argv[3]), argv[6]))
            answer = (queue.pop(0) if len(queue) > 1 else queue[0]) if queue else (255, 'No instance found for pid ' + argv[3])
            if isinstance(answer, BaseException):
                raise answer
            return subprocess.CompletedProcess(argv, answer[0], answer[1] + '\n', '')
        if argv == CAPTURE:
            return subprocess.CompletedProcess(argv, self.capture[0], self.capture[1], '')
        if argv == RECENT:
            if isinstance(self.recent, BaseException):
                raise self.recent
            return subprocess.CompletedProcess(argv, self.recent[0], self.recent[1] + '\n', '')
        if argv[:2] == ['/usr/bin/notify-send', 'GoOSe'] and len(argv) == 3:
            return subprocess.CompletedProcess(argv, 0, None, None)
        raise AssertionError('unexpected command: %r' % (argv,))

    @property
    def argvs(self):
        return [argv for argv, _ in self.calls]

    def ipc(self, function=None):
        """The `ipc --pid` calls, as (pid, function, args...), of `function` or all of them."""
        return [(int(argv[3]), *argv[6:]) for argv in self.argvs
                if argv[:3] == [QS, 'ipc', '--pid'] and (function is None or argv[6] == function)]


class AgentActionTests(unittest.TestCase):
    """The sidebar actions (toggle, show, hide, conversation, character) reach the agent UI the
    way stop-speech does: by its exact config file in `quickshell list --all --json`, by pid, never
    `ipc --path`, which can name another config's instance (the wallpaper answered for the shell).
    While a fresh instance starts, each retry looks at a fresh listing."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name)
        self.agent = root / 'goose-agent/ui/main.qml'
        self.agent.parent.mkdir(parents=True)
        self.agent.write_text('// agent UI\n')
        self.others = [instance(str(root / '.config/xhr1s-backgrounds/qml/shell.qml'), 2687652),
                       instance(str(root / '.config/quickshell/shell.qml'), 2688518),
                       instance(str(root / '.local/lib/goose-settings/main.qml'), 2683424)]
        patcher = mock.patch.object(da, 'CHAT_CONFIG', self.agent)
        patcher.start()
        self.addCleanup(patcher.stop)

    def running(self, pid=4242):
        return self.others + [instance(str(self.agent), pid)]

    def act(self, fake, *argv, known=True):
        err = io.StringIO()
        with mock.patch.object(da.subprocess, 'run', side_effect=fake.run), \
                mock.patch.object(da.subprocess, 'Popen', side_effect=AssertionError('Popen')), \
                mock.patch.object(da, 'conversation_known', return_value=known), \
                mock.patch.object(da.time, 'sleep') as sleep, \
                contextlib.redirect_stderr(err):
            status = da.main(list(argv))
        self.sleeps = [call.args[0] for call in sleep.call_args_list]
        launch = [QS, '--no-duplicate', '--daemonize', '--path', str(self.agent)]
        for argv_, kwargs in fake.calls:
            if argv_[:2] == [QS, 'ipc']:
                self.assertEqual(argv_[2], '--pid', 'every call goes by pid: %r' % (argv_,))
            self.assertTrue('--path' not in argv_ or argv_ == launch, 'only the launch names the config: %r' % (argv_,))
            if 'input' not in kwargs:
                self.assertIs(kwargs.get('stdin'), subprocess.DEVNULL, argv_)
            self.assertLessEqual(kwargs.get('timeout', 99), 8, argv_)
        return status, err.getvalue()

    def assert_fresh_listing_before_each_try(self, fake, function):
        """Every try of `function` after the first follows a listing of its own."""
        tries = [index for index, argv in enumerate(fake.argvs) if argv[:3] == [QS, 'ipc', '--pid'] and argv[6] == function]
        for before, after in zip(tries, tries[1:]):
            self.assertIn(LIST, fake.argvs[before + 1:after])

    def test_toggle_captures_context_and_toggles_the_agent_ui_by_pid(self):
        fake = FakeAgent([self.running()], {(4242, 'state'): (0, json.dumps({'visible': False, 'selected': 'f' * 32})),
                                            (4242, 'context'): (0, 'attached'), (4242, 'toggle'): (0, '')})
        self.assertEqual(self.act(fake, 'toggle'), (0, ''))
        context = json.dumps({'packet': ACTIVE_WINDOW, 'conversation': 'f' * 32})
        # The listing before the launch tells whether this opening starts the agent UI (it did not: it runs).
        self.assertEqual(fake.argvs, [SYSTEMCTL, LIST, [QS, '--no-duplicate', '--daemonize', '--path', str(self.agent)],
                                      LIST, [QS, 'ipc', '--pid', '4242', 'call', 'agent', 'state'], CAPTURE,
                                      [QS, 'ipc', '--pid', '4242', 'call', 'agent', 'context', context],
                                      [QS, 'ipc', '--pid', '4242', 'call', 'agent', 'toggle']])
        self.assertEqual(self.sleeps, [])

    def test_show_opens_the_workspace_with_context(self):
        fake = FakeAgent([self.running()], {(4242, 'state'): (0, json.dumps({'visible': False, 'selected': ''})),
                                            (4242, 'context'): (0, 'attached'), (4242, 'openWorkspace'): (0, '')})
        self.assertEqual(self.act(fake, 'show'), (0, ''))
        self.assertEqual([call[:2] for call in fake.ipc()], [(4242, 'state'), (4242, 'context'), (4242, 'openWorkspace')])
        self.assertEqual(fake.argvs.count(LIST), 2)      # before the launch, and the state call's

    def test_a_shown_sidebar_gets_no_context_and_the_same_instance_toggles(self):
        fake = FakeAgent([self.running()], {(4242, 'state'): (0, json.dumps({'visible': True})), (4242, 'toggle'): (0, '')})
        self.assertEqual(self.act(fake, 'toggle'), (0, ''))
        self.assertEqual(fake.ipc(), [(4242, 'state'), (4242, 'toggle')])
        self.assertNotIn(CAPTURE, fake.argvs)
        self.assertEqual(fake.argvs.count(LIST), 2)

    def test_no_context_without_a_usable_state_or_capture(self):
        cases = {
            'state not json': ((0, 'Target'), None),
            'state not an object': ((0, '[1]'), None),
            'state too slow': (subprocess.TimeoutExpired([QS], 2), None),
            'older agent UI': ((0, 'Function not found.'), None),
            'capture failed': ((0, json.dumps({'visible': False})), (1, '')),
            'capture not a window': ((0, json.dumps({'visible': False})), (0, json.dumps({'type': 'none'}))),
            'capture not an object': ((0, json.dumps({'visible': False})), (0, '["active_window"]')),
        }
        for name, (state, capture) in cases.items():
            with self.subTest(name):
                fake = FakeAgent([self.running()], {(4242, 'state'): state, (4242, 'toggle'): (0, '')},
                                 **({'capture': capture} if capture else {}))
                self.assertEqual(self.act(fake, 'toggle'), (0, ''))
                self.assertEqual([call for call in fake.ipc() if call[1] != 'state'], [(4242, 'toggle')])

    def test_a_starting_agent_ui_is_looked_for_in_a_fresh_listing_on_each_retry(self):
        # Not running before the launch and not listed yet for the state call, then listed without the agent
        # UI, then listed before its IPC target is up, then ready.
        fake = FakeAgent(['No running instances.', 'No running instances.', self.others, self.running(77)],
                         {(77, 'toggle'): [(0, 'Target not found.'), (0, '')]})
        self.assertEqual(self.act(fake, 'toggle'), (0, ''))
        self.assertEqual(fake.ipc('toggle'), [(77, 'toggle'), (77, 'toggle')])
        self.assert_fresh_listing_before_each_try(fake, 'toggle')
        self.assertEqual(fake.argvs.count(LIST), 5)      # before the launch, the state call's, then one per try
        self.assertEqual(self.sleeps, [.1, .1])
        self.assertEqual(fake.argvs.count(RECENT), 1)    # it started the agent UI: where did the last voice question go?

    def test_an_instance_that_exited_after_the_listing_is_looked_up_again(self):
        fake = FakeAgent([self.running(51), self.running(52)], {(52, 'hide'): (0, '')})
        self.assertEqual(self.act(fake, 'hide'), (0, ''))
        self.assertEqual(fake.ipc(), [(51, 'hide'), (52, 'hide')])
        self.assert_fresh_listing_before_each_try(fake, 'hide')

    def test_a_listing_that_fails_is_tried_again(self):
        fake = FakeAgent(['Segfault', self.running()], {(4242, 'hide'): (0, '')})
        self.assertEqual(self.act(fake, 'hide'), (0, ''))
        self.assertEqual(fake.ipc(), [(4242, 'hide')])

    def test_only_the_exact_agent_config_is_called(self):
        lookalikes = self.others + [instance(str(self.agent) + '.bak', 13), instance(str(self.agent.parent), 14),
                                    instance('goose-agent/ui/main.qml', 15)]
        fake = FakeAgent([lookalikes], {(pid, 'toggle'): (0, '') for pid in (13, 14, 15, 2687652, 2688518, 2683424)})
        self.assertEqual(self.act(fake, 'toggle'), (1, UNAVAILABLE + '\n'))
        self.assertEqual(fake.ipc(), [])
        self.assertEqual(fake.argvs.count(LIST), 12)     # before the launch, the state call's, then ten tries
        self.assertEqual(self.sleeps, [.1] * 9)
        self.assertEqual(fake.argvs[-1], ['/usr/bin/notify-send', 'GoOSe', UNAVAILABLE])

    # ---- A toggle or show that has to start the agent UI opens it where the last voice question went.

    VOICE = 'c' * 32

    def recent(self, conversation=None, asked=30.0):
        """The agent service's voice_recent answer: the conversation the last voice question went to, `asked` seconds ago."""
        return (0, json.dumps({'conversation_id': conversation or self.VOICE, 'asked_at': time.time() - asked}))

    def fresh(self, state_after=None, recent=None, extra=None):
        """A FakeAgent for an agent UI that does not run before the launch and is listed (as 77) once it
        starts: its state is blank for the context capture, then `state_after` (in turn; the last repeats)."""
        blank = (0, json.dumps({'visible': False, 'selected': ''}))
        shown = (0, json.dumps({'visible': True, 'selected': self.VOICE}))
        answers = {(77, 'state'): [blank] + (state_after or [shown]), (77, 'context'): (0, 'attached'),
                   (77, 'conversation'): (0, ''), (77, 'toggle'): (0, ''), (77, 'openWorkspace'): (0, '')}
        answers.update(extra or {})
        return FakeAgent(['No running instances.', self.running(77)], answers, recent=recent or self.recent())

    def test_a_fresh_agent_ui_opens_on_the_last_voice_conversation(self):
        for action in ('toggle', 'show'):
            with self.subTest(action):
                fake = self.fresh()
                self.assertEqual(self.act(fake, action), (0, ''))
                # The context captured before GoOSe took focus goes to that conversation once the UI has it: sent
                # before, a fresh UI could attach it to the latest conversation it opens first.
                context = json.dumps({'packet': ACTIVE_WINDOW, 'conversation': self.VOICE})
                self.assertEqual(fake.argvs, [SYSTEMCTL, LIST, [QS, '--no-duplicate', '--daemonize', '--path', str(self.agent)],
                                              LIST, [QS, 'ipc', '--pid', '77', 'call', 'agent', 'state'], CAPTURE, RECENT,
                                              [QS, 'ipc', '--pid', '77', 'call', 'agent', 'conversation', self.VOICE],
                                              [QS, 'ipc', '--pid', '77', 'call', 'agent', 'state'],
                                              [QS, 'ipc', '--pid', '77', 'call', 'agent', 'context', context]])
                self.assertNotIn('toggle', [call[1] for call in fake.ipc()])
                self.assertNotIn('openWorkspace', [call[1] for call in fake.ipc()])
                self.assertEqual(self.sleeps, [.1])      # the answer takes a moment to come back
                (argv, kwargs), = [call for call in fake.calls if call[0] == RECENT]
                self.assertIs(kwargs['stdin'], subprocess.DEVNULL)
                self.assertLessEqual(kwargs['timeout'], 5)

    def test_a_running_agent_ui_is_not_asked_where_the_last_voice_question_went(self):
        # It runs (or a listing that fails cannot say it does not): toggled as before, the service not asked.
        for name, listings in {'running': [self.running()], 'listing fails': ['Segfault', self.running()]}.items():
            with self.subTest(name):
                fake = FakeAgent(listings, {(4242, 'state'): (0, json.dumps({'visible': False, 'selected': 'f' * 32})),
                                            (4242, 'context'): (0, 'attached'), (4242, 'toggle'): (0, '')},
                                 recent=self.recent())
                self.assertEqual(self.act(fake, 'toggle'), (0, ''))
                self.assertNotIn(RECENT, fake.argvs)
                self.assertEqual(fake.ipc('toggle'), [(4242, 'toggle')])
                self.assertEqual(fake.ipc('conversation'), [])

    def test_a_fresh_agent_ui_with_no_recent_voice_question_opens_as_before(self):
        for name, recent in {
            'none': (0, json.dumps({'conversation_id': None, 'asked_at': None})),
            'ten minutes ago': self.recent(asked=601),
            'from the future': self.recent(asked=-120),
            'no time': (0, json.dumps({'conversation_id': self.VOICE})),
            'a time that is not a number': (0, json.dumps({'conversation_id': self.VOICE, 'asked_at': 'now'})),
            'a boolean time': (0, json.dumps({'conversation_id': self.VOICE, 'asked_at': True})),
            'an id that is not one': self.recent(conversation='not-a-conversation'),
            'an id that is a number': (0, json.dumps({'conversation_id': 7, 'asked_at': time.time()})),
            'not an object': (0, json.dumps([self.VOICE])),
            'the service refuses': (1, json.dumps({'error': 'Unknown session operation.'})),
            'the service refuses with a good answer': (1, self.recent()[1]),
            'not json': (0, 'garbage'),
            'a service that hangs': subprocess.TimeoutExpired(RECENT, 2),
            'no python': OSError('no such file'),
        }.items():
            with self.subTest(name):
                fake = self.fresh(recent=recent)
                self.assertEqual(self.act(fake, 'toggle'), (0, ''))
                self.assertEqual(fake.argvs.count(RECENT), 1)
                self.assertEqual(fake.ipc('conversation'), [])
                self.assertEqual(fake.ipc('toggle'), [(77, 'toggle')])
                # The context for the conversation its state named goes before the toggle shows GoOSe.
                self.assertEqual([call[1] for call in fake.ipc()], ['state', 'context', 'toggle'])
                self.assertEqual(fake.ipc('context'), [(77, 'context', json.dumps({'packet': ACTIVE_WINDOW, 'conversation': ''}))])

    def test_a_select_the_fresh_agent_ui_dropped_is_made_again_until_it_shows_the_conversation(self):
        # The UI drops a select until it has connected to the agent: its state still shows no conversation.
        blank = (0, json.dumps({'visible': True, 'selected': ''}))
        shown = (0, json.dumps({'visible': True, 'selected': self.VOICE}))
        fake = self.fresh(state_after=[blank] * 4 + [shown])
        self.assertEqual(self.act(fake, 'toggle'), (0, ''))
        self.assertEqual(len(fake.ipc('conversation')), 2)
        self.assertEqual(fake.ipc('toggle'), [])
        self.assertEqual(self.sleeps, [.1] * 4 + [.1] + [.1])     # four looks, the pause, one look
        self.assertEqual(fake.argvs[-2], [QS, 'ipc', '--pid', '77', 'call', 'agent', 'state'])
        self.assertEqual(fake.ipc('context'), [(77, 'context', json.dumps({'packet': ACTIVE_WINDOW, 'conversation': self.VOICE}))])

    def test_a_select_that_never_takes_leaves_the_agent_ui_open(self):
        blank = (0, json.dumps({'visible': True, 'selected': ''}))
        fake = self.fresh(state_after=[blank])
        self.assertEqual(self.act(fake, 'toggle'), (0, ''))       # on screen, as it always was, and no complaint
        self.assertEqual(len(fake.ipc('conversation')), da.OPEN_TRIES)
        self.assertEqual(fake.ipc('toggle'), [])
        self.assertEqual(self.sleeps, [.1] * (da.OPEN_TRIES * da.OPEN_SETTLE + da.OPEN_TRIES - 1))

    def test_restoring_the_conversation_counts_as_showing_it(self):
        restoring = (0, json.dumps({'visible': True, 'selected': '', 'restoringSelection': self.VOICE}))
        fake = self.fresh(state_after=[restoring])
        self.assertEqual(self.act(fake, 'toggle'), (0, ''))
        self.assertEqual(len(fake.ipc('conversation')), 1)

    def test_a_select_kept_until_the_agent_ui_connects_counts_as_showing_it(self):
        # The UI keeps a select asked for before it has connected and reports it as requestedSelection: not asked again.
        requested = (0, json.dumps({'visible': True, 'selected': '', 'restoringSelection': '',
                                    'requestedSelection': self.VOICE}))
        fake = self.fresh(state_after=[requested])
        self.assertEqual(self.act(fake, 'toggle'), (0, ''))
        self.assertEqual(len(fake.ipc('conversation')), 1)
        self.assertEqual(self.sleeps, [.1])
        # Another conversation on its way is not this one: asked again.
        other = (0, json.dumps({'visible': True, 'selected': '', 'restoringSelection': '', 'requestedSelection': 'e' * 32}))
        shown = (0, json.dumps({'visible': True, 'selected': self.VOICE, 'restoringSelection': '', 'requestedSelection': ''}))
        fake = self.fresh(state_after=[other] * 4 + [shown])
        self.assertEqual(self.act(fake, 'toggle'), (0, ''))
        self.assertEqual(len(fake.ipc('conversation')), 2)

    def test_a_context_the_agent_ui_cannot_take_never_keeps_goose_from_opening(self):
        # Best effort: a context call that hangs or fails still lets the toggle (or the conversation) show GoOSe.
        for name, answer in {'hangs': subprocess.TimeoutExpired([QS], 3), 'fails': OSError('no quickshell')}.items():
            with self.subTest(name):
                fake = FakeAgent([self.running()], {(4242, 'state'): (0, json.dumps({'visible': False, 'selected': ''})),
                                                    (4242, 'context'): answer, (4242, 'toggle'): (0, '')})
                self.assertEqual(self.act(fake, 'toggle'), (0, ''))
                self.assertEqual([call[1] for call in fake.ipc()], ['state', 'context', 'toggle'])
                fake = self.fresh(extra={(77, 'context'): answer})
                self.assertEqual(self.act(fake, 'toggle'), (0, ''))
                self.assertEqual(fake.ipc('conversation'), [(77, 'conversation', self.VOICE)])
                self.assertEqual(fake.ipc('toggle'), [])

    def test_an_agent_ui_that_cannot_select_is_toggled_as_before(self):
        fake = self.fresh(extra={(77, 'conversation'): (0, 'Function not found.')})
        self.assertEqual(self.act(fake, 'toggle'), (0, ''))
        self.assertEqual(fake.ipc('conversation'), [(77, 'conversation', self.VOICE)])
        self.assertEqual(fake.ipc('toggle'), [(77, 'toggle')])
        # And when that fails too, the usual notice.
        both = self.fresh(extra={(77, 'conversation'): (0, 'Function not found.'), (77, 'toggle'): (0, 'Function not found.')})
        self.assertEqual(self.act(both, 'toggle'), (1, UNAVAILABLE + '\n'))

    def test_hangs_while_opening_on_the_conversation(self):
        # The first call hangs: the agent UI could not be asked, as for every other action.
        fake = self.fresh(extra={(77, 'conversation'): subprocess.TimeoutExpired([QS], 5)})
        self.assertEqual(self.act(fake, 'toggle'), (1, UNAVAILABLE + '\n'))
        # A look at the state that hangs after it opened: it is on screen, and stays so.
        slow = self.fresh(state_after=[subprocess.TimeoutExpired([QS], 2)])
        self.assertEqual(self.act(slow, 'toggle'), (0, ''))
        self.assertEqual(len(slow.ipc('conversation')), 1)

    def test_the_other_actions_neither_look_for_the_last_voice_question_nor_list_before_the_launch(self):
        for argv in (('hide',), ('character',), ('conversation', 'd' * 32)):
            with self.subTest(argv):
                fake = FakeAgent(['No running instances.', self.running()], {(4242, 'hide'): (0, ''),
                                 (4242, 'openCharacter'): (0, ''), (4242, 'conversation'): (0, '')}, recent=self.recent())
                self.act(fake, *argv)
                self.assertNotIn(RECENT, fake.argvs)
                self.assertEqual(fake.argvs[:2], [SYSTEMCTL, [QS, '--no-duplicate', '--daemonize', '--path', str(self.agent)]])

    def test_conversation_opens_by_pid_with_its_id(self):
        conversation = 'd' * 32
        fake = FakeAgent([self.running()], {(4242, 'conversation'): (0, '')})
        self.assertEqual(self.act(fake, 'conversation', conversation), (0, ''))
        self.assertEqual(fake.ipc(), [(4242, 'conversation', conversation)])
        unknown = FakeAgent([self.running()])
        self.assertEqual(self.act(unknown, 'conversation', conversation, known=False),
                         (1, 'That conversation is not saved in GoOSe.\n'))
        self.assertEqual(unknown.ipc(), [])

    def test_character_by_pid_and_its_fallback_on_an_older_agent_ui(self):
        fake = FakeAgent([self.running()], {(4242, 'openCharacter'): (0, '')})
        self.assertEqual(self.act(fake, 'character'), (0, ''))
        self.assertEqual(fake.ipc(), [(4242, 'openCharacter')])
        older = FakeAgent([self.running()], {(4242, 'openCharacter'): (0, 'Function not found.'),
                                             (4242, 'openWorkspace'): (0, '')})
        self.assertEqual(self.act(older, 'character'),
                         (0, 'To change the character, open Voice & Personality in GoOSe.\n'))
        # The workspace opens on the instance that answered, without another listing.
        self.assertEqual(older.ipc(), [(4242, 'openCharacter'), (4242, 'openWorkspace')])
        self.assertEqual(older.argvs.count(LIST), 1)
        gone = FakeAgent(['No running instances.'])
        self.assertEqual(self.act(gone, 'character'), (1, UNAVAILABLE + '\n'))

    def test_failures_end_with_the_unavailable_notice(self):
        cases = {
            'a call that hangs': (subprocess.TimeoutExpired([QS], 5), 1),
            'no such function': ((0, 'Function not found.'), 1),
        }
        for name, (answer, tries) in cases.items():
            with self.subTest(name):
                fake = FakeAgent([self.running()], {(4242, 'state'): (0, json.dumps({'visible': True})),
                                                    (4242, 'toggle'): answer})
                self.assertEqual(self.act(fake, 'toggle'), (1, UNAVAILABLE + '\n'))
                self.assertEqual(len(fake.ipc('toggle')), tries)


if __name__ == '__main__':
    unittest.main()
