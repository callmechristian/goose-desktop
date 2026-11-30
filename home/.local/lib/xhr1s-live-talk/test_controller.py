"""Synthetic live talk tests. They never open a microphone or start services."""

import fcntl
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

import controller as talk


SESSION = 'a' * 32
RUN = 'b' * 32
JOB = 'c' * 32
GOOSE_JOB = 'e' * 32
NEWER_GOOSE_JOB = '9' * 32
GOOSE_PAUSE = "Waiting for GoOSe's voice to finish."
STATUS_PATHS = ('SPEECH_STATUS', 'DICTATION_STATUS', 'PRESENTATION_STATUS', 'GOOSE_SPEECH_STATUS')


def frame(amplitude):
    return struct.pack('<h', amplitude) * talk.FRAME_SAMPLES


def keep_off_devices(test, processes=False):
    """A regression that lets a test turn listen fails at once instead of reaching the real
    microphone (dictation.microphone runs pactl, then capture_utterance runs pw-record) and, with
    `processes`, any program at all (the transcriber, notify-send). The worker turns exceptions
    into a live talk error, so each attempt is also recorded and fails the test at cleanup."""
    reached = []
    test.addCleanup(lambda: test.assertEqual(reached, [], 'a test reached a device or program'))
    def refuse(what):
        def side_effect(*args, **_):
            reached.append('%s: %r' % (what, args[:1]))
            raise AssertionError(what)
        return side_effect
    patches = [patch.object(talk.dictation, 'microphone', side_effect=refuse('opened the microphone'))]
    if processes:
        patches.append(patch.object(talk.subprocess, 'Popen', side_effect=refuse('started a program')))
    for patcher in patches:
        patcher.start()
        test.addCleanup(patcher.stop)


class DetectorTests(unittest.TestCase):
    def test_preroll_and_silence_end_turn(self):
        detector = talk.TurnDetector()
        for _ in range(5):
            self.assertFalse(detector.feed(frame(100)))
        for _ in range(7):
            self.assertFalse(detector.feed(frame(5000)))
        for _ in range(7):
            self.assertFalse(detector.feed(frame(100)))
        self.assertTrue(detector.feed(frame(100)))
        self.assertEqual(len(detector.audio()), 18 * talk.FRAME_BYTES)
        self.assertEqual(detector.audio()[:talk.FRAME_BYTES], frame(100))

    def test_short_burst_is_ignored(self):
        detector = talk.TurnDetector()
        for _ in range(2):
            detector.feed(frame(4000))
        for _ in range(8):
            detector.feed(frame(0))
        self.assertEqual(detector.audio(), b'')

    def test_utterance_capped_at_thirty_seconds(self):
        detector = talk.TurnDetector()
        for index in range(320):
            ended = detector.feed(frame(5000))
            if ended:
                break
        self.assertTrue(ended)
        self.assertLessEqual(len(detector.audio()), 30 * 16000 * 2)
        self.assertGreaterEqual(detector.voiced, 3)

    def test_noise_floor_learns_quiet_input(self):
        detector = talk.TurnDetector()
        for _ in range(30):
            detector.feed(frame(180))
        self.assertFalse(detector.started)
        self.assertGreater(detector.noise, .003)


class MeterTests(unittest.TestCase):
    """The orb's microphone level: about 25 updates a second, peaks kept, whole samples only."""
    @staticmethod
    def samples(amplitude, milliseconds):
        return struct.pack('<h', amplitude) * (16 * milliseconds)

    def test_loudest_window_survives_a_large_block(self):
        # A 40 ms syllable inside a 240 ms read keeps its level (a 100 ms average loses a third).
        audio = self.samples(100, 100) + self.samples(3000, 40) + self.samples(100, 100)
        self.assertGreater(talk.meter_level(audio, len(audio)), .95 * round(3000/32768/.16, 3))

    def test_short_read_uses_what_arrived(self):
        audio = self.samples(4000, 20)
        self.assertAlmostEqual(talk.meter_level(audio, len(audio)), round(4000/32768/.16, 3), places=3)

    def test_tail_is_trimmed_to_whole_samples(self):
        stream = self.samples(4000, 60)
        expected = round(4000/32768/.16, 3)
        # The tail starts in the middle of a sample...
        self.assertAlmostEqual(talk.meter_level(stream[1:], len(stream)), expected, places=3)
        # ...or the recorder has only written half of the newest one.
        partial = stream + b'\x01'
        self.assertAlmostEqual(talk.meter_level(partial[-1281:], len(partial)), expected, places=3)

    def test_silence_and_empty_audio_are_zero(self):
        self.assertEqual(talk.meter_level(b'', 0), 0.0)
        self.assertEqual(talk.meter_level(self.samples(0, 40), 1280), 0.0)


class ProtocolTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name) / 'desktop-live-talk'
        self.patch_root = patch.object(talk, 'ROOT', self.root)
        self.patch_root.start()
        # The desktop's statuses are never read from the live session: these files don't exist.
        for name in STATUS_PATHS:
            patcher = patch.object(talk, name, Path(self.temp.name) / 'absent' / name.lower())
            patcher.start()
            self.addCleanup(patcher.stop)
        keep_off_devices(self)
        talk.initialize()
        talk.write_json(self.root / 'control.json',
                        {'run_id': RUN, 'stop': False, 'speech_job_id': ''})
        value = talk.empty_status()
        value.update(active=True, session_id=SESSION)
        talk.write_json(self.root / 'status.json', value)

    def tearDown(self):
        self.patch_root.stop()
        self.temp.cleanup()

    def test_status_private_and_cleanup_retains_error_session(self):
        talk.publish(RUN, active=False, phase='error',
                     error='GoOSe did not confirm the spoken turn.', caption='Hello')
        talk.cleanup(RUN)
        value = talk.status()
        self.assertEqual(value['session_id'], SESSION)
        self.assertEqual(value['caption'], 'Hello')
        self.assertEqual(value['phase'], 'error')
        self.assertEqual((self.root / 'status.json').stat().st_mode & 0o777, 0o600)
        self.assertFalse((self.root / 'control.json').exists())

    def test_guard_pauses_for_queued_speech_even_before_playback(self):
        def metadata(path, fallback=None, limit=65536):
            if path == talk.PRESENTATION_STATUS:
                return {'active': False}
            if path == talk.DICTATION_STATUS:
                return {'phase': 'idle'}
            if path == talk.SPEECH_STATUS:
                return {'phase': 'idle', 'muted': False, 'queue_count': 1,
                        'job_id': JOB, 'source': 'manual'}
            return fallback
        with patch.object(talk, 'read_json', side_effect=metadata), \
                patch.object(talk, 'session_locked', return_value=False):
            self.assertIn('desktop speech', talk.guard_reason())

    def test_speech_input_reaches_subprocess_stdin(self):
        result = talk.run(['/usr/bin/python3', '-c',
            'import sys; sys.stdout.buffer.write(sys.stdin.buffer.read())'],
            input_data=b'local reply', timeout=2)
        self.assertEqual(result.stdout, b'local reply')

    def test_send_uses_one_idempotent_request(self):
        with patch.object(talk, 'goose_request', return_value={'id': SESSION, 'turn': 'turn-1'}) as request:
            self.assertEqual(talk.send_turn(RUN, SESSION, 'Hello'), 'turn-1')
        request.assert_called_once()
        method, payload = request.call_args.args
        self.assertEqual(method, 'talk_send')
        self.assertEqual(payload['id'], SESSION)
        self.assertEqual(payload['text'], 'Hello')
        self.assertRegex(payload['request_id'], r'^[a-f0-9]{32}$')

    def test_uncertain_send_never_retries(self):
        with patch.object(talk, 'goose_request', side_effect=TimeoutError()) as request:
            with self.assertRaisesRegex(talk.TalkError, 'nothing was retried'):
                talk.send_turn(RUN, SESSION, 'Hello')
        request.assert_called_once()

    def test_reply_is_bound_to_accepted_turn_and_waits_through_lock(self):
        statuses = [
            {'id': SESSION, 'status': 'working', 'active_turn': 'turn-2',
             'last_completed_turn': 'turn-1', 'answer': 'Old answer'},
            {'id': SESSION, 'status': 'ready', 'active_turn': None,
             'last_completed_turn': 'turn-2', 'answer': 'New answer'},
        ]
        with patch.object(talk, 'goose_request', side_effect=statuses) as request, \
                patch.object(talk, 'guard_reason', return_value='Paused while the screen is locked.'), \
                patch.object(talk.time, 'sleep'):
            self.assertEqual(talk.wait_for_reply(RUN, SESSION, 'turn-2'), 'New answer')
        self.assertEqual(request.call_count, 2)

    def test_reply_rejects_delivery_uncertainty(self):
        value = {'id': SESSION, 'status': 'ready', 'delivery_uncertain': True,
                 'last_completed_turn': 'turn-2', 'answer': 'No'}
        with patch.object(talk, 'goose_request', return_value=value):
            with self.assertRaisesRegex(talk.TalkError, 'delivery is uncertain'):
                talk.wait_for_reply(RUN, SESSION, 'turn-2')

    def test_wait_to_play_preserves_answer_while_blocked(self):
        with patch.object(talk, 'guard_reason', side_effect=['Paused during presentation mode.', '']) as guard, \
                patch.object(talk.time, 'sleep'):
            talk.wait_until_speech_allowed(RUN)
        self.assertEqual(guard.call_count, 2)
        self.assertEqual(talk.status()['phase'], 'paused')

    def test_spoken_turn_orders_capture_send_playback(self):
        events = []
        def capture(*_):
            events.append('capture')
            return b'pcm'
        def transcribe(*_):
            events.append('transcribe')
            return 'Hello'
        def send(*_):
            events.append('send')
            return 'turn-1'
        def reply(*_):
            events.append('reply')
            return 'Hello there.'
        def speak(*_, **__):
            events.append('speak')
            return {'accepted': True, 'job_id': JOB}
        def wait(*_):
            events.append('playback_done')
        with patch.object(talk.dictation, 'config', return_value={'language': 'auto'}), \
                patch.object(talk, 'guard_reason', return_value=''), \
                patch.object(talk, 'capture_utterance', side_effect=capture), \
                patch.object(talk, 'transcribe_audio', side_effect=transcribe), \
                patch.object(talk, 'send_turn', side_effect=send), \
                patch.object(talk, 'wait_for_reply', side_effect=reply), \
                patch.object(talk, 'speech_command', side_effect=speak), \
                patch.object(talk, 'wait_for_speech', side_effect=wait), \
                patch.object(talk.time, 'sleep'):
            talk.one_turn(RUN, SESSION)
        self.assertEqual(events, ['capture', 'transcribe', 'send', 'reply', 'speak', 'playback_done'])
        self.assertEqual(talk.control()['speech_job_id'], '')

    def test_privacy_interruption_replays_answer_without_resending_turn(self):
        jobs = iter([JOB, 'd' * 32])
        with patch.object(talk.dictation, 'config', return_value={'language': 'auto'}), \
                patch.object(talk, 'capture_utterance', return_value=b'pcm') as capture, \
                patch.object(talk, 'transcribe_audio', return_value='Hello'), \
                patch.object(talk, 'guard_reason', return_value=''), \
                patch.object(talk, 'send_turn', return_value='turn-1') as send, \
                patch.object(talk, 'wait_for_reply', return_value='Hello there.'), \
                patch.object(talk, 'speech_command', side_effect=lambda *_, **__: {
                    'accepted': True, 'job_id': next(jobs)}) as speak, \
                patch.object(talk, 'wait_for_speech', side_effect=[
                    talk.Paused('Paused while the screen is locked.'), None]), \
                patch.object(talk, 'stop_speech_job') as stop, \
                patch.object(talk.time, 'sleep'):
            talk.one_turn(RUN, SESSION)
        capture.assert_called_once()
        send.assert_called_once()
        self.assertEqual(speak.call_count, 2)
        stop.assert_called_once_with(JOB)
        self.assertEqual(talk.control()['speech_job_id'], '')

    def test_stop_only_cancels_own_speech_job(self):
        with patch.object(talk, 'speech_command', return_value={'ok': True, 'stopped': True}) as command:
            talk.stop_speech_job(JOB)
        command.assert_called_once_with('stop', job_id=JOB)
        with patch.object(talk, 'speech_command') as command:
            talk.stop_speech_job('other')
        command.assert_not_called()

    def test_end_requests_native_talk_turn_interrupt(self):
        with patch.object(talk, 'unit_state', return_value=True), \
                patch.object(talk, 'run', return_value=subprocess.CompletedProcess([], 0, b'{}')) as command:
            talk.stop()
        self.assertTrue(talk.control()['stop'])
        self.assertEqual(command.call_count, 2)
        self.assertIn(b'"talk_stop"', command.call_args.kwargs['input_data'])
        self.assertIn(SESSION.encode(), command.call_args.kwargs['input_data'])


class GooseVoiceTests(unittest.TestCase):
    """GoOSe's own voice (goose-rvc/status.json, the agent's converted speech) holds live talk like
    busy desktop speech. Every status is a real private file in a temporary runtime directory,
    written the way the agent writes it (a 0600 temporary file renamed into place)."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        runtime = Path(self.temp.name) / 'run'
        runtime.mkdir(mode=0o700)
        paths = {'ROOT': runtime / 'desktop-live-talk',
                 'SPEECH_STATUS': runtime / 'desktop-speech/status.json',
                 'DICTATION_STATUS': runtime / 'desktop-dictation/status.json',
                 'PRESENTATION_STATUS': runtime / 'desktop-presentation/status.json',
                 'GOOSE_SPEECH_STATUS': runtime / 'goose-rvc/status.json'}
        for name, path in paths.items():
            patcher = patch.object(talk, name, path)
            patcher.start()
            self.addCleanup(patcher.stop)
            (path if name == 'ROOT' else path.parent).mkdir(mode=0o700, exist_ok=True)
        locked = patch.object(talk, 'session_locked', return_value=False)
        locked.start()
        self.addCleanup(locked.stop)
        keep_off_devices(self, processes=True)
        settings = patch.object(talk.dictation, 'config', return_value={'language': 'auto', 'microphone': 'default'})
        settings.start()
        self.addCleanup(settings.stop)
        talk.initialize()
        talk.write_json(talk.ROOT / 'control.json', {'run_id': RUN, 'stop': False, 'speech_job_id': ''})
        value = talk.empty_status()
        value.update(active=True, session_id=SESSION)
        talk.write_json(talk.ROOT / 'status.json', value)
        talk.write_json(talk.PRESENTATION_STATUS, {'active': False})
        talk.write_json(talk.DICTATION_STATUS, {'phase': 'idle'})
        self.desktop_speech()

    def desktop_speech(self, phase='idle', **changes):
        value = {'phase': phase, 'muted': False, 'queue_count': 0, 'job_id': None, 'source': 'none'}
        value.update(changes)
        talk.write_json(talk.SPEECH_STATUS, value)

    def goose(self, phase, age=0.0, now=None, **changes):
        """Writes GoOSe's status as rvc_playback.RvcPlayback._publish does, `age` seconds old."""
        stage = changes.pop('stage', phase)
        busy = phase in {'queued', 'synthesizing', 'speaking'}
        value = {'version': 1, 'route': 'goose_rvc', 'source': 'agent', 'phase': phase,
                 'stage': stage, 'level': .4 if phase == 'speaking' else 0.0,
                 'job_id': GOOSE_JOB if busy else None, 'last_job_id': None,
                 'last_job_outcome': None, 'error': None,
                 'updated': round((time.time() if now is None else now) - age, 3)}
        value.update(changes)
        talk.write_json(talk.GOOSE_SPEECH_STATUS, value)

    def test_busy_phases_pause_listening(self):
        for phase, stage in (('queued', 'queued'), ('synthesizing', 'synthesizing'),
                             ('synthesizing', 'converting'), ('speaking', 'speaking')):
            with self.subTest(stage=stage):
                self.goose(phase, stage=stage)
                self.assertTrue(talk.goose_speech_busy())
                self.assertEqual(talk.guard_reason(), GOOSE_PAUSE)

    def test_the_stage_steps_aside_for_this_pause(self):
        # LiveTalkPanel keeps its stage aside while live talk is paused for an activity the talk
        # indicator shows in the same corner, by the status's `waiting_for`, never the wording:
        # dictation, desktop speech and GoOSe's own voice. It comes back on "Listening".
        # home/ in the repo, or ~ once deployed: .local/lib/xhr1s-live-talk/<this file>
        here = Path(__file__).resolve()
        panel = here.parents[3] / '.config/quickshell/LiveTalkPanel.qml' if len(here.parents) > 3 else None
        if panel is None or not panel.is_file():
            self.skipTest('LiveTalkPanel.qml is not beside this library')
        text = panel.read_text()
        match = re.search(r'sessionPhase === "paused" && \[([^\]]*)\]\.includes\(waitingFor\)', text)
        self.assertIsNotNone(match, 'LiveTalkPanel.yieldsCorner no longer reads waiting_for')
        self.assertEqual(set(re.findall(r'"([a-z_]+)"', match.group(1))), {'dictation', 'speech', 'goose_voice'})
        self.assertIn('data.waiting_for', text)
        for name in ('yieldsCorner', 'mutedPause'):
            definition = re.search(r'readonly property bool %s:(.+?)\n\n' % name, text, re.S)
            self.assertIsNotNone(definition, name)
            self.assertNotIn('errorMessage', definition.group(1), name + ' reads waiting_for, not the pause wording')
        self.assertEqual(talk.WAITING_FOR[GOOSE_PAUSE], 'goose_voice')
        self.goose('speaking')
        talk.publish_pause(RUN, talk.guard_reason())
        self.assertEqual((talk.status()['phase'], talk.status()['waiting_for']), ('paused', 'goose_voice'))

    def test_listening_resumes_once_it_is_idle(self):
        self.goose('idle', age=5, last_job_id=GOOSE_JOB, last_job_outcome='completed')
        self.assertFalse(talk.goose_speech_busy())
        self.assertEqual(talk.guard_reason(), '')

    def test_a_converting_phase_also_counts(self):
        # The agent reports "converting" as synthesizing (with the stage beside it); a status that
        # names it as its phase is just as busy.
        self.goose('converting', job_id=GOOSE_JOB)
        self.assertTrue(talk.goose_speech_busy())

    def test_speaking_goes_stale_after_two_and_a_half_seconds(self):
        now = 1_800_000_000.0
        self.goose('speaking', age=2.4, now=now)
        self.assertTrue(talk.goose_speech_busy(now))
        self.goose('speaking', age=2.6, now=now)
        self.assertFalse(talk.goose_speech_busy(now))

    def test_preparing_counts_for_its_stage_limit(self):
        # Written once a stage (a conversion can take minutes), as the shell ages it.
        now = 1_800_000_000.0
        for phase, stage in (('queued', 'queued'), ('synthesizing', 'converting')):
            with self.subTest(stage=stage):
                self.goose(phase, stage=stage, age=299, now=now)
                self.assertTrue(talk.goose_speech_busy(now))
                self.goose(phase, stage=stage, age=301, now=now)
                self.assertFalse(talk.goose_speech_busy(now))

    def test_a_status_from_the_future_counts_no_longer_than_a_fresh_one(self):
        now = 1_800_000_000.0
        self.goose('speaking', age=-2, now=now)
        self.assertTrue(talk.goose_speech_busy(now))
        self.goose('speaking', age=-60, now=now)
        self.assertFalse(talk.goose_speech_busy(now))

    def test_microphone_stays_closed_while_the_last_words_drain(self):
        now = 1_800_000_000.0
        for phase, outcome in (('idle', 'completed'), ('idle', 'stopped'), ('error', 'error')):
            with self.subTest(outcome=outcome):
                self.goose(phase, age=.1, now=now, last_job_id=GOOSE_JOB, last_job_outcome=outcome)
                self.assertTrue(talk.goose_speech_busy(now))
                self.goose(phase, age=.4, now=now, last_job_id=GOOSE_JOB, last_job_outcome=outcome)
                self.assertFalse(talk.goose_speech_busy(now))
        # A service that just started (no job yet) holds nothing.
        self.goose('idle', age=.1, now=now)
        self.assertFalse(talk.goose_speech_busy(now))

    def test_missing_unsafe_or_invalid_status_is_no_speech(self):
        status = talk.GOOSE_SPEECH_STATUS
        cases = {
            'route': ('speaking', {'route': 'desktop'}),
            'no route': ('speaking', {'route': None}),
            'updated text': ('speaking', {'updated': 'now'}),
            'updated bool': ('speaking', {'updated': True}),
            'updated nan': ('speaking', {'updated': float('nan')}),
            'updated missing': ('speaking', {'updated': None}),
            'unknown phase': ('paused', {'job_id': GOOSE_JOB}),
        }
        for name, (phase, changes) in cases.items():
            with self.subTest(name):
                self.goose(phase, **changes)
                self.assertFalse(talk.goose_speech_busy())
                self.assertEqual(talk.guard_reason(), '')
        with self.subTest('not json'):
            status.write_text('{"route": "goose_rvc", "phase": "speak')
            status.chmod(0o600)
            self.assertFalse(talk.goose_speech_busy())
            self.assertEqual(talk.guard_reason(), '')
        with self.subTest('readable by others'):
            self.goose('speaking')
            status.chmod(0o644)
            self.assertFalse(talk.goose_speech_busy())
        with self.subTest('symlink'):
            target = status.parent / 'elsewhere.json'
            self.goose('speaking')
            status.rename(target)
            status.symlink_to(target)
            self.assertFalse(talk.goose_speech_busy())
            status.unlink()
            target.unlink()
        with self.subTest('missing'):
            self.assertFalse(status.exists())
            self.assertFalse(talk.goose_speech_busy())
            self.assertEqual(talk.guard_reason(), '')
        with self.subTest('no folder'):
            status.parent.rmdir()
            self.assertFalse(talk.goose_speech_busy())
            self.assertEqual(talk.guard_reason(), '')

    def test_privacy_and_desktop_speech_reasons_come_first(self):
        self.goose('speaking')
        self.desktop_speech('speaking', job_id=JOB, source='manual')
        self.assertEqual(talk.guard_reason(), 'Paused while desktop speech is playing.')
        self.desktop_speech(muted=True)
        self.assertEqual(talk.guard_reason(), 'Paused while desktop speech is muted.')
        self.desktop_speech()
        talk.write_json(talk.PRESENTATION_STATUS, {'active': True})
        self.assertEqual(talk.guard_reason(), 'Paused during presentation mode.')

    def test_the_microphone_never_opens_while_goose_speaks(self):
        self.goose('speaking')
        with patch.object(talk.dictation, 'microphone') as microphone, \
                patch.object(talk.subprocess, 'Popen') as popen:
            with self.assertRaises(talk.Paused) as paused:
                talk.capture_utterance(RUN, {'language': 'auto'})
        self.assertEqual(str(paused.exception), GOOSE_PAUSE)
        microphone.assert_not_called()
        popen.assert_not_called()

    def test_reply_waits_until_goose_has_finished(self):
        # GoOSe speaks for two more checks; then its job ends (and drains) and the reply may play.
        checks = []
        def sleep(_seconds):
            checks.append(talk.status()['phase'])
            if len(checks) == 2:
                self.goose('idle', age=1, last_job_id=GOOSE_JOB, last_job_outcome='completed')
        self.goose('speaking')
        with patch.object(talk.time, 'sleep', side_effect=sleep):
            talk.wait_until_speech_allowed(RUN)
        self.assertEqual(checks, ['paused', 'paused'])
        self.assertEqual(talk.status()['error'], GOOSE_PAUSE)

    def test_turn_after_goose_voice_speaks_only_once_it_is_over(self):
        # The whole turn with the real guard: GoOSe starts speaking while live talk thinks, so the
        # answer waits, then plays once; the user's turn is sent once.
        events = []
        def reply(*_):
            self.goose('speaking')
            return 'Hello there.'
        def sleep(_seconds):
            if talk.status()['phase'] == 'paused' and 'goose done' not in events:
                events.append('goose done')
                self.goose('idle', age=1, last_job_id=GOOSE_JOB, last_job_outcome='completed')
        def speak(*_, **__):
            events.append('speak')
            self.assertFalse(talk.goose_speech_busy())
            return {'accepted': True, 'job_id': JOB}
        with patch.object(talk.dictation, 'config', return_value={'language': 'auto'}), \
                patch.object(talk, 'capture_utterance', return_value=b'pcm'), \
                patch.object(talk, 'transcribe_audio', return_value='Hello'), \
                patch.object(talk, 'send_turn', return_value='turn-1') as send, \
                patch.object(talk, 'wait_for_reply', side_effect=reply), \
                patch.object(talk, 'speech_command', side_effect=speak), \
                patch.object(talk, 'wait_for_speech'), \
                patch.object(talk.time, 'sleep', side_effect=sleep):
            talk.one_turn(RUN, SESSION)
        send.assert_called_once()
        self.assertEqual(events, ['goose done', 'speak'])

    def test_a_reply_stopped_by_hand_ends_quietly_and_is_not_replayed(self):
        # Super+Ctrl+Esc stops desktop speech and GoOSe's voice together, and the reply's job ends
        # "cancelled". That is the user taking the floor: neither a failure nor a hold, so the
        # reply neither raises nor waits for GoOSe (still draining here) to play again.
        self.goose('idle', age=.1, last_job_id=GOOSE_JOB, last_job_outcome='stopped')
        self.assertTrue(talk.goose_speech_busy())
        self.desktop_speech('idle', last_job_id=JOB, last_job_outcome='cancelled')
        self.assertIsNone(talk.wait_for_speech(RUN, JOB))
        # A hold still comes first: mute (or a lock, or presentation mode) cancels the reply too,
        # and it plays again once the hold is over.
        self.desktop_speech('idle', last_job_id=JOB, last_job_outcome='cancelled', muted=True)
        with self.assertRaisesRegex(talk.Paused, 'muted'):
            talk.wait_for_speech(RUN, JOB)
        # Every other ending is still a failure.
        for outcome in ('error', 'expired'):
            with self.subTest(outcome=outcome):
                self.desktop_speech('idle', last_job_id=JOB, last_job_outcome=outcome)
                with self.assertRaisesRegex(talk.TalkError, 'ended before the reply finished'):
                    talk.wait_for_speech(RUN, JOB)
        self.desktop_speech('idle')
        with self.assertRaisesRegex(talk.TalkError, 'did not confirm this reply'):
            talk.wait_for_speech(RUN, JOB)

    def run_worker(self, *, reply, speak, sleep, turns=1):
        """Runs the real worker for `turns` turns with the real guard and status files. Capture,
        transcription, GoOSe's answer and local speech are stand-ins ('Hello' -> `reply`); the
        turn after the last one ends the session from its capture. Returns the published phases
        (a phase republished in a row counts once) and the status the last capture saw."""
        phases, seen = [], []
        real_publish = talk.publish
        def publish(run_id, **changes):
            if 'phase' in changes and phases[-1:] != [changes['phase']]:
                phases.append(changes['phase'])
            return real_publish(run_id, **changes)
        def capture(*_):
            seen.append(talk.status())
            if len(seen) <= turns:
                return b'pcm'
            control = talk.control()
            control['stop'] = True
            talk.write_json(talk.ROOT / 'control.json', control)
            raise talk.Stopped()
        with patch.dict(os.environ, {'INVOCATION_ID': 'f' * 32}), \
                patch.object(talk.signal, 'signal'), \
                patch.object(talk, 'goose_request', return_value={'id': SESSION}), \
                patch.object(talk, 'publish', side_effect=publish), \
                patch.object(talk, 'capture_utterance', side_effect=capture), \
                patch.object(talk, 'transcribe_audio', return_value='Hello'), \
                patch.object(talk, 'send_turn', return_value='turn-1') as send, \
                patch.object(talk, 'wait_for_reply', side_effect=reply), \
                patch.object(talk, 'speech_command', side_effect=speak) as speech, \
                patch.object(talk, 'notify_error') as notify, \
                patch.object(talk.time, 'sleep', side_effect=sleep):
            self.assertEqual(talk.worker(RUN), 0)
        notify.assert_not_called()
        self.assertEqual(send.call_count, turns)
        self.speech_calls = [call.args[0] for call in speech.call_args_list]
        return phases, seen[-1]

    def test_stop_key_during_the_reply_listens_again_without_an_error(self):
        # Super+Ctrl+Esc while live talk's reply plays (with GoOSe's voice, which the agent still
        # lets start then): desktop speech cancels the reply and the agent stops GoOSe's job.
        # No error, no notification, no replay: live talk listens again once GoOSe has drained.
        state = {'pressed': False, 'drained': 0.0}
        def speak(action, **_):
            self.assertEqual(action, 'speak')
            self.desktop_speech('speaking', job_id=JOB, source='talk', level=.5)
            self.goose('speaking')
            return {'accepted': True, 'job_id': JOB}
        def sleep(_seconds):
            if talk.status()['phase'] == 'speaking' and not state['pressed']:
                state['pressed'] = True
                self.desktop_speech('idle', last_job_id=JOB, last_job_outcome='cancelled')
                self.goose('idle', last_job_id=GOOSE_JOB, last_job_outcome='stopped')
            elif state['pressed']:
                state['drained'] += .2
                self.goose('idle', age=state['drained'], last_job_id=GOOSE_JOB, last_job_outcome='stopped')
        phases, last = self.run_worker(reply=lambda *_: 'Hello there.', speak=speak, sleep=sleep)
        self.assertEqual(self.speech_calls, ['speak'])
        self.assertEqual(phases, ['listening', 'transcribing', 'thinking', 'preparing', 'speaking',
                                  'paused', 'listening', 'idle'])
        self.assertEqual((last['phase'], last['error'], last['waiting_for']), ('listening', '', ''))
        self.assertEqual(talk.control()['speech_job_id'], '')

    def test_stopping_goose_while_the_reply_waits_skips_the_reply(self):
        # GoOSe starts speaking while live talk thinks, so the reply waits. The user stops GoOSe's
        # voice (Super+Ctrl+Esc, the dock's Stop or GoOSe's own): Stop means quiet, so the reply
        # isn't spoken the moment GoOSe ends. Its caption stays, and live talk listens again.
        state = {'drained': None}
        def reply(*_):
            self.goose('speaking')
            return 'Hello there.'
        def sleep(_seconds):
            value = talk.status()
            if value['phase'] == 'paused' and state['drained'] is None:
                self.assertEqual((value['error'], value['waiting_for']), (GOOSE_PAUSE, 'goose_voice'))
                state['drained'] = 0.0
                self.goose('idle', last_job_id=GOOSE_JOB, last_job_outcome='stopped')
            elif state['drained'] is not None:
                state['drained'] += .2
                self.goose('idle', age=state['drained'], last_job_id=GOOSE_JOB, last_job_outcome='stopped')
        speak = AssertionError('spoke a reply after GoOSe was stopped')
        phases, last = self.run_worker(reply=reply, speak=speak, sleep=sleep)
        self.assertEqual(phases, ['listening', 'transcribing', 'thinking', 'preparing', 'paused', 'listening', 'idle'])
        self.assertEqual((last['phase'], last['caption'], last['reply'], last['error'], last['waiting_for']),
                         ('listening', 'Hello', 'Hello there.', '', ''))

    def test_a_reply_held_by_goose_plays_unless_goose_was_stopped(self):
        # Only a stop of the GoOSe job that held the reply skips it. A refused or failed job ends
        # "error" and a finished one "completed"; a stopped job that a newer job replaced (GoOSe
        # reads its latest answer) is not the last word either.
        endings = {
            'stopped': ([dict(phase='idle', last_job_outcome='stopped')], False),
            'completed': ([dict(phase='idle', last_job_outcome='completed')], True),
            'error': ([dict(phase='error', last_job_outcome='error')], True),
            'replaced': ([dict(phase='speaking', job_id=NEWER_GOOSE_JOB, last_job_outcome='stopped'),
                          dict(phase='idle', last_job_id=NEWER_GOOSE_JOB, last_job_outcome='completed')], True),
        }
        for name, (steps, speaks) in endings.items():
            with self.subTest(name):
                steps = iter(steps)
                state = {'drained': 0.0, 'ended': None}
                def sleep(_seconds):
                    step = next(steps, None)
                    if step is not None:
                        step = dict(step)
                        phase = step.pop('phase')
                        step.setdefault('last_job_id', GOOSE_JOB)
                        state['ended'] = (phase, step)
                        self.goose(phase, **step)
                    else:
                        state['drained'] += .2
                        phase, step = state['ended']
                        self.goose(phase, age=state['drained'], **step)
                self.goose('speaking')
                with patch.object(talk.time, 'sleep', side_effect=sleep):
                    self.assertIs(talk.wait_until_speech_allowed(RUN), speaks)
                self.assertEqual(talk.status()['waiting_for'], 'goose_voice')
        with self.subTest('a stopped job that never held this reply'):
            # GoOSe's voice was stopped earlier; this reply waits for desktop speech, then plays.
            self.goose('idle', age=30, last_job_id=GOOSE_JOB, last_job_outcome='stopped')
            self.desktop_speech('speaking', job_id=JOB, source='manual')
            with patch.object(talk.time, 'sleep', side_effect=lambda _: self.desktop_speech()):
                self.assertIs(talk.wait_until_speech_allowed(RUN), True)
            self.assertEqual(talk.status()['waiting_for'], 'speech')
            with patch.object(talk.time, 'sleep', side_effect=AssertionError('waited')):
                self.assertIs(talk.wait_until_speech_allowed(RUN), True)

    def test_a_turn_recorded_before_goose_speaks_is_sent_and_answered_after_it(self):
        # The agent lets GoOSe's voice start while live talk transcribes. The microphone closed
        # before GoOSe could make a sound, so the user's words are sent; only the reply waits.
        words = 'Remind me to call the dentist at four.'
        events = []

        class Transcriber:
            """The local transcriber: busy for two checks (GoOSe's job is accepted after the
            first), then it writes its transcript."""
            def __init__(self, argv, **_):
                self.output = Path(argv[argv.index('--output') + 1])
                self.returncode = None
                self.checks = 0

            def poll(self):
                self.checks += 1
                if self.checks > 2 and self.returncode is None:
                    talk.write_json(self.output, {'text': words, 'language': 'en'})
                    self.returncode = 0
                return self.returncode

        def sleep(_seconds):
            phase = talk.status()['phase']
            if phase == 'transcribing' and not events:
                events.append('goose queued')
                self.goose('queued')
            elif phase == 'paused' and 'goose done' not in events:
                events.append('goose done')
                self.goose('idle', age=1, last_job_id=GOOSE_JOB, last_job_outcome='completed')
        def send(_run, _session, text):
            events.append('send: ' + text)
            return 'turn-1'
        def speak(action, **_):
            events.append(action)
            return {'accepted': True, 'job_id': JOB}
        with patch.object(talk.subprocess, 'Popen', side_effect=Transcriber), \
                patch.object(talk.input_rules, 'correct', side_effect=lambda text, _language: text), \
                patch.object(talk, 'capture_utterance', return_value=frame(3000) * 10), \
                patch.object(talk, 'send_turn', side_effect=send), \
                patch.object(talk, 'wait_for_reply', return_value='At four, then.'), \
                patch.object(talk, 'speech_command', side_effect=speak), \
                patch.object(talk, 'wait_for_speech'), \
                patch.object(talk.time, 'sleep', side_effect=sleep):
            talk.one_turn(RUN, SESSION)
        self.assertEqual(events, ['goose queued', 'send: ' + words, 'goose done', 'speak'])
        self.assertEqual(talk.status()['caption'], words)
        self.assertEqual(list((talk.ROOT / 'jobs').iterdir()), [])

    def test_a_hold_that_starts_during_transcription_still_drops_the_turn(self):
        # The privacy and desktop speech reasons keep dropping a turn caught while it transcribes.
        self.desktop_speech('speaking', job_id=JOB, source='manual')
        process = type('Busy', (), {'poll': lambda self: None, 'returncode': None})()
        with patch.object(talk.subprocess, 'Popen', return_value=process), \
                patch.object(talk, 'terminate'):
            with self.assertRaisesRegex(talk.Paused, 'desktop speech is playing'):
                talk.transcribe_audio(RUN, frame(3000) * 10, {'language': 'auto'})

    def test_pauses_say_what_they_wait_for(self):
        # `waiting_for` names each reason as data, so the shell needn't match the wording.
        cases = [
            ('lock', 'Paused while the screen is locked.', None),
            ('presentation', 'Paused during presentation mode.', lambda: talk.write_json(talk.PRESENTATION_STATUS, {'active': True})),
            ('dictation', 'Paused while dictation is in use.', lambda: talk.write_json(talk.DICTATION_STATUS, {'phase': 'recording'})),
            ('mute', 'Paused while desktop speech is muted.', lambda: self.desktop_speech(muted=True)),
            ('speech', 'Paused while desktop speech is playing.', lambda: self.desktop_speech('speaking', job_id=JOB)),
            ('goose_voice', GOOSE_PAUSE, lambda: self.goose('speaking')),
            ('status', 'Presentation status is unavailable.', lambda: talk.PRESENTATION_STATUS.unlink()),
        ]
        for kind, reason, arrange in cases:
            with self.subTest(kind):
                talk.write_json(talk.PRESENTATION_STATUS, {'active': False})
                talk.write_json(talk.DICTATION_STATUS, {'phase': 'idle'})
                self.desktop_speech()
                self.goose('idle')
                if arrange:
                    arrange()
                with patch.object(talk, 'session_locked', return_value=kind == 'lock'):
                    self.assertEqual(talk.guard_reason(), reason)
                talk.publish_pause(RUN, reason)
                value = talk.status()
                self.assertEqual((value['phase'], value['error'], value['waiting_for']), ('paused', reason, kind))
        self.assertEqual(talk.empty_status()['waiting_for'], '')

    def test_start_pauses_without_announcing_listening(self):
        # GoOSe's own voice stops while live talk reads "listening", so a session started while it
        # plays goes from "starting" straight to "paused", which says what it waits for.
        phases, paused = [], []
        real_publish = talk.publish
        def publish(run_id, **changes):
            if 'phase' in changes:
                phases.append(changes['phase'])
            return real_publish(run_id, **changes)
        def sleep(_seconds):
            paused.append(talk.status())
            control = talk.control()
            control['stop'] = True
            talk.write_json(talk.ROOT / 'control.json', control)
        self.goose('speaking')
        with patch.dict(os.environ, {'INVOCATION_ID': 'f' * 32}), \
                patch.object(talk.signal, 'signal'), \
                patch.object(talk, 'goose_request', return_value={'id': SESSION}), \
                patch.object(talk, 'publish', side_effect=publish), \
                patch.object(talk, 'one_turn', side_effect=AssertionError('listened while GoOSe speaks')), \
                patch.object(talk, 'notify_error') as notify, \
                patch.object(talk.time, 'sleep', side_effect=sleep):
            self.assertEqual(talk.worker(RUN), 0)
        self.assertEqual(phases, ['paused', 'idle'])
        self.assertEqual([(value['error'], value['waiting_for']) for value in paused], [(GOOSE_PAUSE, 'goose_voice')])
        self.assertEqual(talk.status()['waiting_for'], '')
        notify.assert_not_called()


class SessionLockTests(unittest.TestCase):
    """session_locked: GoOSe's lock file is held (desktop-lock)."""
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.runtime = Path(self.temporary.name)
        (self.runtime / 'goose-lock').mkdir()
        self.lock_file = self.runtime / 'goose-lock/lock'
        for patcher in (patch.dict(os.environ, {'XDG_RUNTIME_DIR': str(self.runtime)}),
                        patch.object(talk, '_lock_cache', (0, False))):
            patcher.start()
            self.addCleanup(patcher.stop)

    def hold(self):
        fd = os.open(self.lock_file, os.O_CREAT | os.O_RDWR, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return fd

    def locked(self):
        talk._lock_cache = (0, False)           # a fresh answer, not the half-second cache
        return talk.session_locked()

    def test_the_held_lock_file_is_a_locked_session(self):
        self.assertFalse(self.locked())                          # no file at all
        fd = self.hold()
        self.assertTrue(self.locked())
        os.close(fd)
        self.assertFalse(self.locked())                          # the file stays; the lock is gone

    def test_the_answer_is_kept_for_half_a_second(self):
        fd = self.hold()
        self.assertTrue(self.locked())
        os.close(fd)
        self.assertTrue(talk.session_locked())


if __name__ == '__main__':
    unittest.main()
