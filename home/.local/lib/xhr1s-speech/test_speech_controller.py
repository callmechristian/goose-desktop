"""Playback admission tests using isolated metadata and mocked synthesis."""

import contextlib
import fcntl
import io
import json
import os
import subprocess
import tempfile
from pathlib import Path
import wave
import unittest
from unittest.mock import patch

import speech_controller as speech


class ReplayTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name) / 'runtime'
        root_patch = patch.object(speech, 'ROOT', self.root)
        root_patch.start()
        self.addCleanup(root_patch.stop)
        speech.initialize()
        self.settings = dict(speech.DEFAULT, muted=False, voice_replies=True, agent_replies=True)
        for name, value in (('effective_config', (self.settings, [])),
                            ('blocked_reason', None)):
            mock = patch.object(speech, name, return_value=value)
            mock.start()
            self.addCleanup(mock.stop)
        available = patch.object(speech.VOICE_CATALOG, 'available', return_value=True)
        available.start()
        self.addCleanup(available.stop)
        self.daemon = speech.SpeechDaemon()

    def submit(self, text, source='agent'):
        return self.daemon.submit({'text': text, 'source': source})

    def test_pending_duplicate_is_skipped_and_new_reply_replaces_stale_queue(self):
        self.assertTrue(self.submit('First reply.')['accepted'])
        self.assertTrue(self.submit('First reply.', 'codex')['skipped'])
        self.assertEqual(len(self.daemon.queue), 1)
        self.assertTrue(self.submit('Second reply.')['accepted'])
        self.assertEqual([job['text'] for job in self.daemon.queue], ['Second reply.'])

    def test_active_duplicate_is_skipped(self):
        self.submit('Active reply.')
        self.daemon.current = self.daemon.queue.popleft()
        self.assertTrue(self.submit('Active reply.')['skipped'])
        self.assertFalse(self.daemon.queue)

    def test_manual_repeat_is_allowed_and_survives_automatic_replacement(self):
        self.assertTrue(self.submit('Read this.', 'manual')['accepted'])
        self.assertTrue(self.submit('Read this.', 'manual')['accepted'])
        self.submit('Old reply.')
        self.submit('New reply.')
        self.assertEqual([job['text'] for job in self.daemon.queue],
                         ['Read this.', 'Read this.', 'New reply.'])

    def test_live_talk_repeated_short_replies_are_played_each_turn(self):
        first = self.submit('Yes.', 'talk')
        second = self.submit('Yes.', 'talk')
        self.assertTrue(first['accepted'])
        self.assertTrue(second['accepted'])
        self.assertNotEqual(first['job_id'], second['job_id'])
        self.assertEqual(len(self.daemon.queue), 2)

    def test_live_talk_uses_global_mute_but_not_chat_read_aloud_setting(self):
        settings = dict(self.settings, voice_replies=False, agent_replies=False)
        self.assertIsNone(speech.gated(settings, 'talk'))
        self.assertIn('off', speech.gated(settings, 'voice'))
        settings['muted'] = True
        self.assertIn('muted', speech.gated(settings, 'talk'))

    def test_job_stop_preserves_unrelated_playback_and_queue(self):
        first = self.submit('Live reply.', 'talk')['job_id']
        other = self.submit('Read this.', 'manual')['job_id']
        self.assertTrue(self.daemon.cancel_job(first)['stopped'])
        self.assertEqual([job['id'] for job in self.daemon.queue], [other])
        self.assertEqual(self.daemon.last_job_outcome, 'cancelled')
        self.assertFalse(self.daemon.cancel_job(first)['stopped'])

    def test_active_job_stop_rebases_other_jobs(self):
        first = self.submit('Live reply.', 'talk')['job_id']
        other = self.submit('Read this.', 'manual')['job_id']
        self.daemon.current = self.daemon.queue.popleft()
        with patch.object(speech, 'stop_process'):
            self.assertTrue(self.daemon.cancel_job(first)['stopped'])
        self.assertIsNone(self.daemon.current)
        self.assertEqual(self.daemon.queue[0]['id'], other)
        self.assertEqual(self.daemon.queue[0]['generation'], self.daemon.generation)

    def test_completed_reply_is_skipped_until_window_expires_or_stop(self):
        self.submit('Completed reply.')

        def fake_process(arguments, job, input_data=None, timeout=180, levels=None):
            if '--output' in arguments:
                with wave.open(str(Path(arguments[arguments.index('--output') + 1])), 'wb') as output:
                    output.setnchannels(1)
                    output.setsampwidth(2)
                    output.setframerate(16000)
                    output.writeframes((b'\x00\x20') * 1600)
            else:
                self.assertGreater(levels[0], 0)
                self.daemon.closing = True

        with patch.object(self.daemon, 'run_process', side_effect=fake_process):
            self.daemon.worker()
        self.daemon.closing = False
        self.assertTrue(self.submit('Completed reply.')['skipped'])
        with patch.object(speech.time, 'monotonic', return_value=self.daemon.recent_replies[0][0]
                          + speech.REPLAY_WINDOW + 1):
            self.assertTrue(self.submit('Completed reply.')['accepted'])
        self.daemon.cancel()
        self.assertTrue(self.submit('Completed reply.')['accepted'])

    def test_playback_envelope_has_level_rate_windows(self):
        # 25 levels a second (40 ms windows), so the orbs follow syllables, not a 10 Hz step.
        path = self.root / 'envelope.wav'
        with wave.open(str(path), 'wb') as output:
            output.setnchannels(1)
            output.setsampwidth(2)
            output.setframerate(22050)
            output.writeframes((b'\x00\x10') * 22050)
        levels = speech.playback_levels(path)
        self.assertEqual(speech.LEVEL_RATE, 25)
        self.assertEqual(len(levels), 25)
        self.assertTrue(all(level > 0 for level in levels))

    def test_preferences_only_reads_metadata(self):
        with patch.object(speech, 'config', return_value=self.settings), \
             patch.object(speech, 'status', return_value={'phase': 'idle'}), \
             patch.object(speech.VOICE_CATALOG, 'catalog', return_value=[]), \
             patch.object(speech, 'speak') as speak, \
             patch.object(speech, 'start_service') as start_service:
            self.assertEqual(speech.preferences()['status']['phase'], 'idle')
            speak.assert_not_called()
            start_service.assert_not_called()


class MenuStopTests(unittest.TestCase):
    """The menu's "Stop speech and clear its queue" runs what the dock's Stop, Super+Ctrl+Esc and
    the launcher run: desktop-agent stop-speech --all, which also stops GoOSe's own voice. No
    program runs: subprocess.run, the menu picker, the daemon and notify-send are replaced."""

    LABEL = 'Stop speech and clear its queue'      # the launcher's and Super+Ctrl+Esc's name too
    # desktop-agent's diagnostic lines (stderr), never shown as they are.
    DESKTOP_FAILED = "Desktop speech didn't stop (Speech service is unavailable.)."
    DESKTOP_SLOW = "Desktop speech didn't stop (no answer in 5 s)."
    GOOSE_FAILED = "GoOSe's voice didn't stop (the agent service answered: Agent disconnected.)."

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.labels = []

        def choose(labels, prompt, **options):
            self.labels.append(labels)
            return labels.index(self.LABEL)

        patches = {'ROOT': patch.object(speech, 'ROOT', Path(self.temporary.name) / 'runtime'),
                   'config': patch.object(speech, 'config', return_value=dict(speech.DEFAULT)),
                   'choose': patch.object(speech, 'choose', side_effect=choose),
                   'control': patch.object(speech, 'control', return_value=dict(ok=True, message='Speech is idle.')),
                   'notify': patch.object(speech, 'notify')}
        self.mocks = {}
        for name, patcher in patches.items():
            self.mocks[name] = patcher.start()
            self.addCleanup(patcher.stop)

    def menu(self, answer):
        """`desktop-speech menu` with desktop-agent answering `answer`, (status, stderr) or an
        exception: (exit status, the printed result, desktop-agent's calls)."""
        calls = []

        def run(argv, **kwargs):
            calls.append((list(argv), kwargs))
            if isinstance(answer, BaseException):
                raise answer
            return subprocess.CompletedProcess(argv, answer[0], 'stopping\n', answer[1])

        out = io.StringIO()
        with patch.object(speech.subprocess, 'run', side_effect=run), \
                patch.object(speech.sys, 'argv', ['desktop-speech', 'menu']), \
                contextlib.redirect_stdout(out):
            status = speech.main()
        return status, json.loads(out.getvalue()), calls

    def reset(self):
        for name in ('control', 'notify'):
            self.mocks[name].reset_mock()

    def test_stop_runs_what_the_other_stops_run(self):
        status, result, calls = self.menu((0, ''))
        self.assertEqual((status, result), (0, dict(ok=True, message='Speech stopped; queue cleared.')))
        self.assertEqual([argv for argv, _ in calls], [['/home/xhr1s/.local/bin/desktop-agent', 'stop-speech', '--all']])
        self.assertIs(calls[0][1].get('stdin'), subprocess.DEVNULL)
        self.assertLessEqual(calls[0][1].get('timeout'), 20)
        self.assertEqual(self.labels[0][2], self.LABEL)
        self.mocks['control'].assert_not_called()
        self.mocks['notify'].assert_not_called()

    def test_desktop_speech_that_did_not_stop_is_stopped_here_and_its_failure_notified_plainly(self):
        # desktop-agent's line names the failure for logs; the menu stops desktop speech itself
        # and, when that fails too, says so in the daemon's own words, as it did before.
        self.mocks['control'].side_effect = speech.SpeechError('Speech service is unavailable.')
        for stderr in (self.DESKTOP_FAILED + '\n', self.GOOSE_FAILED + '\n' + self.DESKTOP_FAILED + '\n'):
            with self.subTest(stderr=stderr):
                self.reset()
                status, result, _ = self.menu((1, stderr))
                self.assertEqual((status, result), (1, dict(ok=False, message='Speech service is unavailable.')))
                self.mocks['control'].assert_called_once_with('stop')
                self.mocks['notify'].assert_called_once_with('Speech service is unavailable.')

    def test_desktop_speech_that_stops_here_is_no_failure(self):
        # desktop-speech stop was too slow for desktop-agent, but stops now: nothing to notify.
        cases = {self.DESKTOP_SLOW + '\n': (0, dict(ok=True, message='Speech is idle.')),
                 # GoOSe's voice went on as well: desktop-agent has notified that one.
                 self.GOOSE_FAILED + '\n' + self.DESKTOP_SLOW + '\n': (1, dict(ok=False, message="Couldn't stop GoOSe's voice."))}
        for stderr, expected in cases.items():
            with self.subTest(stderr=stderr):
                self.reset()
                status, result, _ = self.menu((1, stderr))
                self.assertEqual((status, result), expected)
                self.mocks['control'].assert_called_once_with('stop')
                self.mocks['notify'].assert_not_called()

    def test_a_goose_voice_failure_is_left_to_desktop_agent(self):
        # Desktop speech stopped, and desktop-agent has sent "Couldn't stop GoOSe's voice"
        # already: no second notification, and no diagnostic line as the result.
        status, result, _ = self.menu((1, self.GOOSE_FAILED + '\n'))
        self.assertEqual((status, result), (1, dict(ok=False, message="Couldn't stop GoOSe's voice.")))
        self.mocks['notify'].assert_not_called()
        self.mocks['control'].assert_not_called()

    def test_desktop_speech_still_stops_when_desktop_agent_cannot(self):
        cases = {
            'missing': FileNotFoundError(2, 'No such file or directory'),
            'too slow': subprocess.TimeoutExpired(['desktop-agent'], 20),
            'too old for stop-speech': (2, "usage: desktop-agent\ndesktop-agent: error: argument action: invalid choice: 'stop-speech'\n"),
            'failed without naming it': (1, 'Traceback (most recent call last):\n'),
            # Killed after its GoOSe line, before it could say whether desktop speech stopped.
            'killed while it reported': (-9, self.GOOSE_FAILED + '\n'),
        }
        for name, answer in cases.items():
            with self.subTest(name):
                self.reset()
                status, result, _ = self.menu(answer)
                self.assertEqual((status, result), (0, dict(ok=True, message='Speech is idle.')))
                self.mocks['control'].assert_called_once_with('stop')
                self.mocks['notify'].assert_not_called()


class ChooserTests(unittest.TestCase):
    """The menus' picker is goose-pick (the resident palette; fuzzel only as its fallback): the same
    flags as before, the answer an index. No program runs: subprocess.run is replaced."""

    def choose(self, *args, answer=('1\n', 0), **options):
        calls = []

        def run(argv, **kwargs):
            calls.append((list(argv), kwargs))
            return subprocess.CompletedProcess(argv, answer[1], answer[0], '')

        with patch.object(speech.subprocess, 'run', side_effect=run):
            return speech.choose(*args, **options), calls[0]

    def test_the_menu_runs_on_goose_pick_with_fuzzels_flags(self):
        picked, (argv, kwargs) = self.choose(['One', 'Two'], 'Pick: ')
        self.assertEqual(picked, 1)
        self.assertEqual(argv[0], '/home/xhr1s/.local/bin/goose-pick')
        self.assertEqual(argv[1:], ['--dmenu', '--index', '--only-match', '--log-level=none', '--log-no-syslog',
                                    '--width=66', '--lines=10', '--prompt=Pick: ', '--goose-icon=speech',
                                    '--no-icons'])
        self.assertEqual(kwargs['input'], 'One\nTwo\n')
        self.assertTrue(kwargs['text'] and kwargs['capture_output'])

    def test_icons_are_row_metadata_and_stay_on(self):
        _, (argv, kwargs) = self.choose(['One', 'Two'], 'Pick: ', glyph='globe', icons=['check', 'play'])
        self.assertNotIn('--no-icons', argv)
        self.assertIn('--goose-icon=globe', argv)
        self.assertEqual(kwargs['input'], 'One\0icon\x1fcheck\nTwo\0icon\x1fplay\n')

    def test_icons_that_do_not_match_the_rows_are_refused(self):
        with patch.object(speech.subprocess, 'run') as run, self.assertRaises(speech.SpeechError):
            speech.choose(['One', 'Two'], 'Pick: ', icons=['check'])
        run.assert_not_called()

    def test_meta_and_the_current_value(self):
        _, (argv, _) = self.choose(['A: 1', 'B'], 'Pick: ', meta=': ', current=1)
        self.assertIn('--goose-meta=: ', argv)
        self.assertIn('--goose-selected=1', argv)
        _, (argv, _) = self.choose(['A: 1', 'B'], 'Pick: ', current=0)
        self.assertIn('--goose-selected=0', argv)
        _, (argv, _) = self.choose(['A: 1', 'B'], 'Pick: ')
        self.assertFalse([arg for arg in argv if arg.startswith(('--goose-meta', '--goose-selected'))])

    def test_what_the_menu_answers(self):
        answers = {'the first row': (('0\n', 0), 0), 'another': (('1\n', 0), 1),
                   'Esc (goose-pick exits 2)': (('', 2), None), 'an error': (('', 1), None),
                   'a SIGTERM': (('', -15), None), 'a row that is not there': (('2\n', 0), None),
                   'text': (('Two\n', 0), None), 'nothing': (('', 0), None),
                   'a status that cancels with output': (('1\n', 2), None)}
        for name, (answer, expected) in answers.items():
            with self.subTest(name):
                self.assertEqual(self.choose(['One', 'Two'], 'Pick: ', answer=answer)[0], expected)


class MenuChoiceTests(unittest.TestCase):
    """What each menu shows: icons on every row or none, a muted note after "Name: ", the chooser's
    current value checked (no more " · selected" in a row) and the answer an index into the same
    rows. The picker is replaced by one that answers from a script and records what it was shown."""

    VOICES = [dict(id='en_US-glados-medium', language='en', label='GLaDOS · English (US)', available=True),
              dict(id='en_US-kristin-medium', language='en', label='Kristin · English (US)', available=True),
              dict(id='es_ES-davefx-medium', language='es', label='Davefx · Spanish (Spain)', available=True)]

    def menu(self, answers, **settings):
        """speech.menu() with these settings, the picker answering `answers` in turn: (result, the
        chooser calls as (labels, prompt, options), setting changes, samples)."""
        shown, changes, samples = [], [], []
        answers = list(answers)

        def choose(labels, prompt, **options):
            shown.append((labels, prompt, options))
            return answers.pop(0)

        voice_settings = dict(speech.DEFAULT, voice_en='en_US-kristin-medium', voice_es='es_ES-davefx-medium', **settings)
        with patch.object(speech, 'config', return_value=voice_settings), patch.object(speech, 'choose', side_effect=choose), \
                patch.object(speech, 'change_setting', side_effect=lambda *change: changes.append(change) or dict(ok=True)), \
                patch.object(speech, 'sample', side_effect=lambda voice: samples.append(voice) or dict(ok=True)), \
                patch.object(speech.VOICE_CATALOG, 'catalog', return_value=self.VOICES):
            result = speech.menu()
        return result, shown, changes, samples

    def test_the_speech_menu(self):
        _, shown, _, _ = self.menu([None])
        labels, prompt, options = shown[0]
        self.assertEqual(prompt, 'Local speech: ')
        self.assertEqual(labels[4:8], ['Spoken voice replies: on', 'Speak GoOSe replies: off', 'Language: auto', 'Speed: 1.0×'])
        self.assertEqual(options['meta'], ': ')
        self.assertEqual(options['glyph'], 'speech')
        self.assertEqual(len(options['icons']), len(labels))       # on every row
        self.assertEqual(options['icons'][3], 'volume-x')          # Mute speech
        self.assertNotIn('current', options)

    def test_a_muted_speech_menu_says_so_with_its_glyph(self):
        _, shown, _, _ = self.menu([None], muted=True)
        labels, _, options = shown[0]
        self.assertEqual((labels[3], options['glyph'], options['icons'][3]), ('Unmute speech', 'volume-x', 'volume-2'))

    def test_every_glyph_is_in_the_icon_set(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location('lucide', Path(__file__).resolve().parents[1] / 'goose-style/lucide.py')
        lucide = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(lucide)
        glyphs = set()
        for answers in ([None], [None], [6, None], [7, None], [8, 1, None]):
            for muted in (False, True):
                _, shown, _, _ = self.menu(answers, muted=muted)
                for _, _, options in shown:
                    glyphs |= {options.get('glyph', 'speech'), *options.get('icons', [])}
        self.assertEqual({glyph for glyph in glyphs if lucide.resolve(glyph) != glyph}, set())

    def test_the_language_chooser_checks_the_current_language(self):
        for language, index in (('auto', 0), ('en', 1), ('es', 2)):
            with self.subTest(language):
                result, shown, changes, _ = self.menu([6, 2], language=language)
                labels, prompt, options = shown[1]
                self.assertEqual((labels, prompt, options['current'], options['glyph']),
                                 (['Automatic (English / Spanish)', 'English', 'Spanish'], 'Speech language: ', index, 'globe'))
                self.assertEqual(changes, [('language', 'es')])

    def test_the_speed_chooser_checks_the_current_speed_when_it_is_one_of_them(self):
        for rate, index in ((0.8, 0), (1.0, 1), (1.2, 2), (1.6, 4), (1.1, None), (1, 1)):
            with self.subTest(rate):
                _, shown, changes, _ = self.menu([7, 3], rate=rate)
                labels, prompt, options = shown[1]
                self.assertEqual((labels, prompt, options.get('current')), (['0.8×', '1.0×', '1.2×', '1.4×', '1.6×'], 'Speech speed: ', index))
                self.assertEqual(changes, [('rate', '1.4')])

    def test_the_voice_chooser_checks_the_voice_in_use(self):
        _, shown, _, _ = self.menu([8, None])
        labels, prompt, options = shown[1]
        # The check is on the voice for the language speech is set to; the other language's voice in use
        # says so in its note (the old menu marked both with " · selected").
        self.assertEqual(labels, ['GLaDOS · English (US)', 'Kristin · English (US)', 'Davefx · Spanish (Spain) · in use'])
        self.assertEqual((prompt, options['meta'], options['current']), ('Voice: ', ' · ', 1))
        _, shown, _, _ = self.menu([8, None], language='es')
        self.assertEqual(shown[1][0], ['GLaDOS · English (US)', 'Kristin · English (US) · in use', 'Davefx · Spanish (Spain)'])
        self.assertNotIn('icons', options)
        # With Spanish chosen, its voice is the one in use that shows.
        _, shown, _, _ = self.menu([8, None], language='es')
        self.assertEqual(shown[1][2]['current'], 2)
        # A voice that is in use but no longer installed leaves the other language's.
        with patch.object(self, 'VOICES', self.VOICES[:2]):
            _, shown, _, _ = self.menu([8, None], language='es')
        self.assertEqual(shown[1][2]['current'], 1)
        with patch.object(self, 'VOICES', [self.VOICES[0]]):
            _, shown, _, _ = self.menu([8, None])
        self.assertIsNone(shown[1][2].get('current'))

    def test_a_voice_is_used_silently_or_heard(self):
        result, shown, changes, samples = self.menu([8, 2, 0])
        labels, prompt, options = shown[2]
        # The voice's own label titles its menu, never the " · in use" note of the chooser's row.
        self.assertEqual((labels, prompt, options['icons']), (['Use this voice (silent)', 'Listen to a short sample'],
                                                              'Davefx · Spanish (Spain): ', ['check', 'play']))
        self.assertEqual((changes, samples), ([('voice', 'es_ES-davefx-medium')], []))
        _, _, changes, samples = self.menu([8, 0, 1])
        self.assertEqual((changes, samples), ([], ['en_US-glados-medium']))

    def test_cancelling_any_menu_changes_nothing(self):
        for answers in ([None], [6, None], [7, None], [8, None], [8, 1, None]):
            with self.subTest(answers):
                result, _, changes, samples = self.menu(answers)
                self.assertEqual((result, changes, samples), (dict(ok=True), [], []))


class SessionLockTests(unittest.TestCase):
    """session_locked: GoOSe's lock file is held (desktop-lock)."""
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.runtime = Path(self.temporary.name)
        (self.runtime / 'goose-lock').mkdir()
        self.lock_file = self.runtime / 'goose-lock/lock'
        for patcher in (patch.dict(os.environ, {'XDG_RUNTIME_DIR': str(self.runtime)}),
                        patch.object(speech, '_lock_cache', (0, False))):
            patcher.start()
            self.addCleanup(patcher.stop)

    def hold(self):
        fd = os.open(self.lock_file, os.O_CREAT | os.O_RDWR, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return fd

    def locked(self):
        speech._lock_cache = (0, False)           # a fresh answer, not the half-second cache
        return speech.session_locked()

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
        self.assertTrue(speech.session_locked())


if __name__ == '__main__':
    unittest.main()
