"""Isolated checks for direct agent dictation; no microphone or GoOSe calls."""

import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import types
import unittest
from unittest.mock import Mock, patch
import wave


BASE = Path(__file__).resolve().parent
sys.path.insert(0, str(BASE))
import delivery

spec = importlib.util.spec_from_file_location('dictation_controller_under_test', BASE/'controller.py')
controller = importlib.util.module_from_spec(spec)
spec.loader.exec_module(controller)
TOKEN = 'a' * 32
CONVERSATION = 'b' * 32
RECENT = 'e' * 32


def quickshell(state, instances=None):
    """A fake subprocess.run for Quickshell: `list --all --json` lists `instances` (the agent UI
    as pid 41 and the wallpaper as pid 7 by default), and `ipc --pid 41 ... agent state` answers
    `state`; anything else fails."""
    if instances is None:
        instances = [{'pid': 7, 'config_path': '/home/x/.config/xhr1s-backgrounds/qml/shell.qml'},
                     {'pid': 41, 'config_path': str(delivery.AGENT_UI)}]
    def run(argv, **kwargs):
        if argv[1:] == ['list', '--all', '--json']:
            return Mock(returncode=0, stdout=json.dumps(instances), stderr='')
        if argv[1:4] == ['ipc', '--pid', '41'] and argv[-2:] == ['agent', 'state']:
            return Mock(returncode=0, stdout=state, stderr='')
        return Mock(returncode=1, stdout='', stderr='')
    return run


class DeliveryTests(unittest.TestCase):
    def test_selected_conversation_is_read_without_opening_workspace(self):
        state = json.dumps({'selected': CONVERSATION, 'popout': False, 'restoringSelection': False})
        with patch.object(delivery.subprocess, 'run', side_effect=quickshell(state)) as run:
            self.assertEqual(delivery.selected_agent_conversation(), CONVERSATION)
        self.assertEqual(run.call_args.args[0], ['/usr/bin/quickshell', 'ipc', '--pid', '41', 'call', 'agent', 'state'])
        self.assertEqual(run.call_args.kwargs['stdin'], subprocess.DEVNULL)
        for call in run.call_args_list:
            self.assertNotIn('--path', call.args[0], "Quickshell's path index can name another instance")

    def test_no_agent_ui_starts_a_new_conversation_without_asking(self):
        for listing in ([{'pid': 7, 'config_path': '/home/x/.config/quickshell/shell.qml'}], []):
            with self.subTest(listing=listing), \
                    patch.object(delivery.subprocess, 'run', side_effect=quickshell('{}', listing)) as run:
                self.assertIsNone(delivery.selected_agent_conversation())
                self.assertEqual(run.call_count, 1)
        with patch.object(delivery.subprocess, 'run', return_value=Mock(returncode=0, stdout='No running instances.', stderr='')):
            self.assertIsNone(delivery.selected_agent_conversation())
        with patch.object(delivery.subprocess, 'run', return_value=Mock(returncode=0, stdout='', stderr='No running instances.\n')):
            self.assertIsNone(delivery.selected_agent_conversation())
        # Without Quickshell there is no agent UI either.
        with patch.object(delivery.subprocess, 'run', side_effect=FileNotFoundError):
            self.assertIsNone(delivery.selected_agent_conversation())

    def test_a_window_that_exited_after_the_listing_is_no_window(self):
        def run(argv, **kwargs):
            if argv[1:] == ['list', '--all', '--json']:
                return Mock(returncode=0, stdout=json.dumps([{'pid': 41, 'config_path': str(delivery.AGENT_UI)}]), stderr='')
            return Mock(returncode=1, stdout='No instance found for pid 41\n', stderr='')
        with patch.object(delivery.subprocess, 'run', side_effect=run):
            self.assertIsNone(delivery.selected_agent_conversation())

    def test_a_listing_that_cannot_be_read_is_not_taken_for_no_window(self):
        """"Nothing runs" starts a new conversation, so a listing that failed must not read as that."""
        failures = [subprocess.TimeoutExpired('quickshell', 3), OSError('cannot run'),
                    Mock(returncode=1, stdout='', stderr='boom'),
                    Mock(returncode=0, stdout='not json', stderr=''),
                    Mock(returncode=0, stdout='{"pid": 41}', stderr='')]
        for failure in failures:
            with self.subTest(failure=failure), patch.object(
                    delivery.subprocess, 'run',
                    **({'side_effect': failure} if isinstance(failure, Exception) else {'return_value': failure})):
                with self.assertRaisesRegex(delivery.DeliveryError, "didn't report which conversation"):
                    delivery.selected_agent_conversation()

    def test_a_window_that_runs_but_cannot_be_asked_never_starts_a_new_conversation(self):
        """The failure that split voice questions from the conversation on screen was a lookup that failed
        quietly. A window that is there but does not answer asks for another try."""
        for label, state in (('target not found', 'Target not found.\n'), ('function not found', 'Function not found.\n'),
                             ('not json', 'garbage'), ('not an object', '[]'), ('too long', json.dumps({'x': 'y' * 5000})),
                             ('empty', '')):
            with self.subTest(reply=label), patch.object(delivery.subprocess, 'run', side_effect=quickshell(state)):
                with self.assertRaisesRegex(delivery.DeliveryError, "didn't report which conversation"):
                    delivery.selected_agent_conversation()

        def failing(argv, **kwargs):
            if argv[1:] == ['list', '--all', '--json']:
                return Mock(returncode=0, stdout=json.dumps([{'pid': 41, 'config_path': str(delivery.AGENT_UI)}]), stderr='')
            raise error
        for error in (subprocess.TimeoutExpired('quickshell', 3), OSError('cannot run')):
            with self.subTest(error=type(error).__name__), patch.object(delivery.subprocess, 'run', side_effect=failing):
                with self.assertRaisesRegex(delivery.DeliveryError, "didn't report which conversation"):
                    delivery.selected_agent_conversation()

    def test_the_popout_conversation_wins_over_the_sidebars(self):
        other = 'c' * 32
        state = json.dumps({'selected': CONVERSATION, 'popout': True, 'popoutConversation': other, 'restoringSelection': False})
        with patch.object(delivery.subprocess, 'run', side_effect=quickshell(state)):
            self.assertEqual(delivery.selected_agent_conversation(), other)
        state = json.dumps({'selected': CONVERSATION, 'popout': False, 'popoutConversation': other})
        with patch.object(delivery.subprocess, 'run', side_effect=quickshell(state)):
            self.assertEqual(delivery.selected_agent_conversation(), CONVERSATION)
        state = json.dumps({'selected': CONVERSATION, 'popout': True, 'popoutConversation': ''})
        with patch.object(delivery.subprocess, 'run', side_effect=quickshell(state)):
            self.assertEqual(delivery.selected_agent_conversation(), CONVERSATION)

    def test_missing_selection_starts_a_new_conversation(self):
        with patch.object(delivery.subprocess, 'run', side_effect=quickshell('{"selected":""}')):
            self.assertIsNone(delivery.selected_agent_conversation())

    def test_changing_selection_is_not_routed_elsewhere(self):
        with patch.object(delivery.subprocess, 'run', side_effect=quickshell('{"selected":"", "restoringSelection":true}')):
            with self.assertRaisesRegex(delivery.DeliveryError, 'changing conversations'):
                delivery.selected_agent_conversation()

    def test_the_recent_voice_conversation_is_asked_of_the_service_in_a_short_call(self):
        asked = time.time() - 60
        with patch.object(delivery.subprocess, 'run',
                          return_value=Mock(returncode=0, stdout=json.dumps({'conversation_id': RECENT, 'asked_at': asked}))) as run:
            self.assertEqual(delivery.recent_voice_conversation(), RECENT)
        request = json.loads(run.call_args.kwargs['input'])
        self.assertEqual(request, {'method': 'voice_recent', 'params': {}})
        self.assertEqual(run.call_args.kwargs['timeout'], delivery.RECENT_VOICE_TIMEOUT)   # the microphone waits for it
        self.assertLessEqual(delivery.RECENT_VOICE_TIMEOUT, 2)
        self.assertEqual(delivery._goose_request.__defaults__, (120,))   # every other request keeps its long timeout

    def test_a_recent_voice_conversation_the_service_cannot_vouch_for_is_none(self):
        now = time.time()
        answers = {
            'none': {'conversation_id': None, 'asked_at': None},
            'ten minutes ago': {'conversation_id': RECENT, 'asked_at': now - delivery.RECENT_VOICE_SECONDS - 1},
            'in the future': {'conversation_id': RECENT, 'asked_at': now + 120},
            'no time': {'conversation_id': RECENT},
            'a bad time': {'conversation_id': RECENT, 'asked_at': 'now'},
            'a bad id': {'conversation_id': 'not-an-id', 'asked_at': now},
            'a number': {'conversation_id': 7, 'asked_at': now},
            'not an object': [RECENT],
        }
        for name, answer in answers.items():
            with self.subTest(name), patch.object(delivery.subprocess, 'run',
                                                  return_value=Mock(returncode=0, stdout=json.dumps(answer))):
                self.assertIsNone(delivery.recent_voice_conversation())
        failures = {
            'the service says no': Mock(returncode=1, stdout=json.dumps({'error': 'Unknown session operation.'})),
            'not json': Mock(returncode=0, stdout='garbage'),
            'timed out': subprocess.TimeoutExpired('goose-agentctl', 3),
            'cannot run': OSError('no such file'),
        }
        for name, failure in failures.items():
            with self.subTest(name), patch.object(
                    delivery.subprocess, 'run',
                    **({'side_effect': failure} if isinstance(failure, Exception) else {'return_value': failure})):
                self.assertIsNone(delivery.recent_voice_conversation())

    def test_direct_send_preserves_request_id_and_never_opens_workspace(self):
        requests = []
        def ask(method, params):
            requests.append((method, params))
            return {'known': True} if method == 'has' else {'conversation_id': CONVERSATION}
        with patch.object(delivery, '_goose_request', side_effect=ask), \
                patch.object(delivery.subprocess, 'run') as run:
            result = delivery.send_agent('Synthetic question', cloud_confirmed=True,
                conversation_id=CONVERSATION, request_id=TOKEN, open_workspace=False)
        self.assertFalse(result['viewer_opened'])
        self.assertEqual(requests[-1], ('voice_send', {'conversation_id': CONVERSATION,
            'text': 'Synthetic question', 'request_id': TOKEN}))
        run.assert_not_called()

    def test_direct_send_without_selection_starts_new_thread(self):
        with patch.object(delivery, '_goose_request', return_value={'conversation_id': CONVERSATION}) as request, \
                patch.object(delivery.subprocess, 'run') as open_workspace:
            delivery.send_agent('First voice question', cloud_confirmed=True,
                conversation_id=None, request_id=TOKEN, open_workspace=False)
        request.assert_called_once_with('voice_send', {'conversation_id': None,
            'text': 'First voice question', 'request_id': TOKEN})
        open_workspace.assert_not_called()


class ControllerTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.fake_delivery = types.ModuleType('delivery')
        self.fake_delivery.DeliveryError = type('DeliveryError', (Exception,), {})
        self.fake_delivery.selected_agent_conversation = Mock(return_value=CONVERSATION)
        self.fake_delivery.recent_voice_conversation = Mock(return_value=None)
        self.fake_delivery.send_agent = Mock(return_value={'viewer_opened': False})
        self.fake_delivery.capture_target = Mock(return_value={})
        self.fake_input_rules = types.ModuleType('input_rules')
        self.fake_input_rules.correct = Mock(side_effect=lambda text, _language: text)
        patches = [patch.object(controller, 'ROOT', self.root/'runtime'),
                   patch.object(controller, 'PRESENTATION', self.root/'presentation.json'),
                   patch.dict(sys.modules, {'delivery': self.fake_delivery, 'input_rules': self.fake_input_rules})]
        for item in patches:
            item.start()
            self.addCleanup(item.stop)
        controller.initialize()
        controller.write_json(controller.PRESENTATION, {'active': False})

    def prepare_worker(self):
        folder = controller.token_path(TOKEN)
        controller.write_json(folder/'request.json', {'request_id': TOKEN, 'mode': 'agent',
            'direct_send': True, 'conversation_id': CONVERSATION, 'config': dict(controller.DEFAULT), 'target': {}})
        controller.write_json(controller.ROOT/'status.json',
            {'request_id': TOKEN, 'phase': 'recording', 'mode': 'agent', 'started_at': 1})
        return folder

    def run_worker(self, folder, *, fail=False, token=TOKEN):
        def spawn(command, **_kwargs):
            if command[0] == '/usr/bin/pw-record':
                with wave.open(str(command[-1]), 'wb') as wav:
                    wav.setnchannels(1)
                    wav.setsampwidth(2)
                    wav.setframerate(16000)
                    wav.writeframes(b'\0\0' * 16000)
            else:
                controller.write_json(folder/'transcript.json',
                    {'text': 'Synthetic question', 'language': 'en'})
            child = Mock()
            child.poll.return_value = 0
            child.returncode = 0
            return child
        if fail:
            self.fake_delivery.send_agent.side_effect = self.fake_delivery.DeliveryError('Receipt unconfirmed.')
        with patch.dict(os.environ, {'INVOCATION_ID': 'c' * 32}), \
                patch.object(controller, 'microphone', return_value='synthetic-mic'), \
                patch.object(controller.subprocess, 'Popen', side_effect=spawn), \
                patch.object(controller, 'preview') as preview, \
                patch.object(controller, 'notify_error') as notify, \
                patch.object(controller.time, 'monotonic', side_effect=[0, 0, 0, 100000]):
            self.assertEqual(controller.worker(token), 0)
        preview.assert_not_called()
        return notify

    def test_start_captures_selected_conversation_and_second_press_stops(self):
        with patch.object(controller, 'microphone', return_value='synthetic-mic'), \
                patch.object(controller, 'unit_state', return_value=False), \
                patch.object(controller, 'run', return_value=subprocess.CompletedProcess([], 0, b'')):
            controller.start('agent', direct_agent=True)
        request_id = controller.state()['request_id']
        request = controller.read_json(controller.token_path(request_id)/'request.json')
        self.assertEqual(request['conversation_id'], CONVERSATION)
        self.assertTrue(request['direct_send'])
        self.fake_delivery.selected_agent_conversation.side_effect = self.fake_delivery.DeliveryError('UI closed')
        controller.start('agent', direct_agent=True)
        self.assertTrue((controller.token_path(request_id)/'stop.json').exists())
        self.fake_delivery.selected_agent_conversation.assert_called_once()

    def test_start_records_nothing_when_the_open_conversation_cannot_be_read(self):
        self.fake_delivery.selected_agent_conversation.side_effect = self.fake_delivery.DeliveryError('GoOSe is slow')
        with patch.object(controller, 'microphone', return_value='synthetic-mic'), \
                patch.object(controller, 'unit_state', return_value=False), \
                patch.object(controller, 'run') as run, \
                self.assertRaises(self.fake_delivery.DeliveryError):
            controller.start('agent', direct_agent=True)
        run.assert_not_called()                                   # no worker was started
        self.assertEqual(controller.state()['phase'], 'idle')     # and nothing says it is recording

    def start_recording(self, **options):
        with patch.object(controller, 'microphone', return_value='synthetic-mic'), \
                patch.object(controller, 'unit_state', return_value=False), \
                patch.object(controller, 'run', return_value=subprocess.CompletedProcess([], 0, b'')):
            controller.start('agent', direct_agent=True, **options)
        request_id = controller.state()['request_id']
        return request_id, controller.read_json(controller.token_path(request_id)/'request.json')

    def test_start_without_selected_conversation_keeps_new_thread_route(self):
        self.fake_delivery.selected_agent_conversation.return_value = None
        request_id, saved = self.start_recording()
        self.assertIsNone(saved['conversation_id'])
        self.assertTrue(saved['direct_send'])
        self.fake_delivery.recent_voice_conversation.assert_called_once_with()    # and nothing recent: a new one

    def test_with_nothing_selected_a_recent_voice_conversation_is_continued(self):
        self.fake_delivery.selected_agent_conversation.return_value = None
        self.fake_delivery.recent_voice_conversation.return_value = RECENT
        request_id, saved = self.start_recording()
        self.assertEqual((saved['conversation_id'], saved['direct_send']), (RECENT, True))

    def test_a_selected_conversation_wins_over_the_recent_one(self):
        self.fake_delivery.recent_voice_conversation.return_value = RECENT
        request_id, saved = self.start_recording()
        self.assertEqual(saved['conversation_id'], CONVERSATION)
        self.fake_delivery.recent_voice_conversation.assert_not_called()

    def test_a_window_that_cannot_say_what_it_shows_is_not_answered_by_the_recent_conversation(self):
        self.fake_delivery.selected_agent_conversation.side_effect = self.fake_delivery.DeliveryError('GoOSe is slow')
        self.fake_delivery.recent_voice_conversation.return_value = RECENT
        with self.assertRaises(self.fake_delivery.DeliveryError):
            self.start_recording()
        self.fake_delivery.recent_voice_conversation.assert_not_called()
        self.assertEqual(controller.state()['phase'], 'idle')

    def test_an_explicit_conversation_asks_neither_the_window_nor_the_service(self):
        self.fake_delivery.recent_voice_conversation.return_value = RECENT
        request_id, saved = self.start_recording(conversation_id=CONVERSATION)
        self.assertEqual(saved['conversation_id'], CONVERSATION)
        self.fake_delivery.selected_agent_conversation.assert_not_called()
        self.fake_delivery.recent_voice_conversation.assert_not_called()

    def test_the_second_press_stops_a_recording_without_a_conversation_and_asks_no_one(self):
        """The recording began with nothing selected and nothing recent, so its request has no conversation: the stop
        press must not look again (the window may be starting, or slow), and must not fail with it."""
        self.fake_delivery.selected_agent_conversation.return_value = None
        request_id, saved = self.start_recording()
        self.assertIsNone(saved['conversation_id'])
        self.fake_delivery.selected_agent_conversation.reset_mock()
        self.fake_delivery.recent_voice_conversation.reset_mock()
        self.fake_delivery.selected_agent_conversation.side_effect = self.fake_delivery.DeliveryError('GoOSe is slow')
        self.fake_delivery.recent_voice_conversation.return_value = RECENT
        controller.start('agent', direct_agent=True)
        self.assertTrue((controller.token_path(request_id)/'stop.json').exists())
        self.fake_delivery.selected_agent_conversation.assert_not_called()
        self.fake_delivery.recent_voice_conversation.assert_not_called()
        # The same when the launcher is long gone and only the worker's unit tells that it records.
        (controller.token_path(request_id)/'stop.json').unlink()
        status = controller.state()
        status.update(launcher_pid=None, launcher_start=None)
        controller.write_json(controller.ROOT/'status.json', status)
        with patch.object(controller, 'unit_state', return_value=True):
            controller.start('agent', direct_agent=True)
        self.assertTrue((controller.token_path(request_id)/'stop.json').exists())
        self.fake_delivery.selected_agent_conversation.assert_not_called()

    def test_a_recording_that_is_not_running_is_not_stopped_by_a_stale_status(self):
        """A 'recording' status left by a worker that is gone starts a new recording, which asks as usual."""
        self.fake_delivery.selected_agent_conversation.return_value = None
        request_id, saved = self.start_recording()
        status = controller.state()
        status.update(launcher_pid=None, launcher_start=None)
        controller.write_json(controller.ROOT/'status.json', status)
        self.fake_delivery.recent_voice_conversation.reset_mock()
        self.fake_delivery.recent_voice_conversation.return_value = RECENT
        with patch.object(controller, 'unit_state', return_value=False), \
                patch.object(controller, 'microphone', return_value='synthetic-mic'), \
                patch.object(controller, 'run', return_value=subprocess.CompletedProcess([], 0, b'')):
            controller.start('agent', direct_agent=True)
        fresh = controller.state()['request_id']
        self.assertNotEqual(fresh, request_id)
        self.assertEqual(controller.read_json(controller.token_path(fresh)/'request.json')['conversation_id'], RECENT)

    def test_a_retry_of_the_same_recording_goes_to_the_same_conversation(self):
        """The conversation is decided when recording starts and kept with the recording's identity: the sending
        and a retry from Dictation controls use it, whatever has become recent since."""
        self.fake_delivery.selected_agent_conversation.return_value = None
        self.fake_delivery.recent_voice_conversation.return_value = RECENT
        request_id, saved = self.start_recording()
        self.assertEqual(saved['conversation_id'], RECENT)
        folder = controller.token_path(request_id)
        self.fake_delivery.selected_agent_conversation.return_value = CONVERSATION
        self.fake_delivery.recent_voice_conversation.return_value = 'f' * 32
        notify = self.run_worker(folder, fail=True, token=request_id)
        self.assertEqual(self.fake_delivery.send_agent.call_args.kwargs['conversation_id'], RECENT)
        self.assertEqual(controller.state()['phase'], 'ready')
        notify.assert_called_once()
        self.fake_delivery.send_agent.side_effect = None
        self.fake_delivery.send_agent.return_value = {'viewer_opened': False}
        with patch.object(controller, 'notify_error'):
            controller.deliver('agent', {'request_id': request_id, 'text': 'Synthetic question'})
        self.assertEqual(self.fake_delivery.send_agent.call_args.kwargs['conversation_id'], RECENT)
        self.assertEqual(self.fake_delivery.send_agent.call_args.kwargs['request_id'], request_id)
        self.assertEqual(self.fake_delivery.send_agent.call_count, 2)

    def test_success_sends_once_and_clears_private_draft(self):
        folder = self.prepare_worker()
        def confirmed(*_args, **_kwargs):
            self.assertEqual(controller.state()['phase'], 'sending')
            self.assertTrue((controller.ROOT/'preview.json').exists())
            return {'viewer_opened': False}
        self.fake_delivery.send_agent.side_effect = confirmed
        notify = self.run_worker(folder)
        self.fake_delivery.send_agent.assert_called_once_with('Synthetic question',
            cloud_confirmed=True, conversation_id=CONVERSATION, request_id=TOKEN, open_workspace=False)
        self.assertEqual(controller.state()['phase'], 'idle')
        self.assertFalse((controller.ROOT/'preview.json').exists())
        notify.assert_not_called()

    def test_uncertain_send_keeps_draft_and_never_retries(self):
        folder = self.prepare_worker()
        notify = self.run_worker(folder, fail=True)
        self.assertEqual(controller.state()['phase'], 'ready')
        self.assertIn('Receipt unconfirmed', controller.state()['error'])
        self.assertEqual(controller.read_json(controller.ROOT/'preview.json')['text'], 'Synthetic question')
        self.fake_delivery.send_agent.assert_called_once()
        notify.assert_called_once()
        with patch.object(controller, 'unit_state', return_value=True), \
                self.assertRaises(controller.DictationError):
            controller.start('agent', conversation_id=CONVERSATION, direct_agent=True)
        self.fake_delivery.send_agent.assert_called_once()

    def test_presentation_mode_keeps_draft_without_sending(self):
        folder = self.prepare_worker()
        controller.write_json(controller.PRESENTATION, {'active': True})
        notify = self.run_worker(folder)
        self.assertEqual(controller.state()['phase'], 'ready')
        self.assertEqual(controller.read_json(controller.ROOT/'preview.json')['text'], 'Synthetic question')
        self.fake_delivery.send_agent.assert_not_called()
        notify.assert_called_once()

    def test_cancel_cannot_discard_draft_while_send_is_pending(self):
        folder = self.prepare_worker()
        status = controller.state()
        status['phase'] = 'sending'
        controller.write_json(controller.ROOT/'status.json', status)
        with self.assertRaises(controller.DictationError):
            controller.stop(cancel=True)
        self.assertFalse((folder/'cancel.json').exists())

    def test_shortcut_sends_directly_but_ui_microphone_keeps_review(self):
        with patch.object(controller, 'start') as start, \
                patch.object(sys, 'argv', ['desktop-dictation', 'agent-toggle']):
            self.assertEqual(controller.main(), 0)
            start.assert_called_once_with('agent', conversation_id=None, direct_agent=True)
        with patch.object(controller, 'start') as start, \
                patch.object(sys, 'argv', ['desktop-dictation', 'agent-review-toggle']):
            self.assertEqual(controller.main(), 0)
            start.assert_called_once_with('agent', conversation_id=None)


class LevelTests(unittest.TestCase):
    """The orb's microphone level while recording: the newest 40 ms, on whole samples."""
    def level_of(self, data):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)/'recording.wav'
            path.write_bytes(data)
            return controller.recording_level(path)

    def test_reads_only_the_newest_40_ms(self):
        quiet = (100).to_bytes(2, 'little', signed=True) * 1600
        loud = (4000).to_bytes(2, 'little', signed=True) * 640
        self.assertEqual(controller.LEVEL_BYTES, 1280)
        self.assertAlmostEqual(self.level_of(bytes(4096) + quiet + loud), round(4000/32768/.16, 3), places=3)

    def test_half_written_sample_keeps_samples_aligned(self):
        loud = (4000).to_bytes(2, 'little', signed=True) * 1600
        self.assertAlmostEqual(self.level_of(bytes(4096) + loud + b'\x01'), round(4000/32768/.16, 3), places=3)

    def test_header_only_is_silent(self):
        self.assertEqual(self.level_of(bytes(4000)), 0.0)


if __name__ == '__main__':
    unittest.main()
