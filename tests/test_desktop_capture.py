"""desktop-capture's recordings and instant replay: settings versions, which recorder records what, the recording
worker with GPU Screen Recorder (and its fall back to wf-recorder), what the user is told, and the replay commands
(on, off, save, menu, status, cleanup) with their state file.

The repo's desktop-capture is loaded as a module with every path it would touch moved into a temporary folder:
HOME, the runtime folder, its settings. Recorders are stand-ins (tests/fixtures/fake_gsr.py speaks gsr's control
socket; a fake wf-recorder waits for SIGINT); systemd-run, systemctl, hyprctl, quickshell, notify-send and the
presentation lease are stubbed. No unit starts, nothing is recorded, nothing is shown.

    TMPDIR=/tmp/claude-1000/t PYTHONDONTWRITEBYTECODE=1 python3 -m unittest tests.test_desktop_capture -v
"""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import threading
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / 'home/.local/bin'
FAKE_GSR = ROOT / 'tests/fixtures/fake_gsr.py'
HELPER = '/home/xhr1s/.local/bin/desktop-capture'


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


capture = load('desktop_capture_engine_under_test', BIN / 'desktop-capture')
gsr = capture.gsr
replay = capture.replay

MONITORS = json.dumps([
    {'id': 0, 'name': 'eDP-1', 'description': 'BOE NE156FHM-NX6', 'x': -6, 'y': 360, 'width': 1920, 'height': 1080,
     'scale': 1, 'transform': 0, 'focused': False, 'disabled': False},
    {'id': 1, 'name': 'HDMI-A-1', 'description': 'Dell Inc. DELL S2817Q', 'x': -2566, 'y': 0, 'width': 2560,
     'height': 1440, 'scale': 1, 'transform': 0, 'focused': True, 'disabled': False}])

FAKE_WF = '''#!/usr/bin/python3 -I
import json, os, signal, sys, time
with open(os.environ['FAKE_WF_RECORD'], 'a') as out:
    out.write(json.dumps(sys.argv[1:]) + '\\n')
stop = []
signal.signal(signal.SIGINT, lambda *_: stop.append(1))
while not stop:
    time.sleep(0.05)
with open(sys.argv[sys.argv.index('-f') + 1], 'wb') as video:
    video.write(b'wf video')
'''


def completed(code=0, out=''):
    return subprocess.CompletedProcess([], code, out, '')


class Base(unittest.TestCase):
    def setUp(self):
        self.folder = Path(tempfile.mkdtemp(prefix='cap-', dir=os.environ.get('TMPDIR', '/tmp')))
        self.addCleanup(shutil.rmtree, self.folder, True)
        self.home = self.folder / 'home'
        (self.home / '.config').mkdir(mode=0o700, parents=True)
        self.runtime = self.folder / 'rt'
        self.runtime.mkdir(mode=0o700)
        self.gsr_record = self.folder / 'gsr.jsonl'
        self.wf_record = self.folder / 'wf.jsonl'
        wf = self.folder / 'wf-recorder'
        wf.write_text(FAKE_WF)
        wf.chmod(0o755)
        self.patches = {
            'USER_HOME': self.home, 'RUNTIME': self.runtime,
            'CONFIG_PATH': self.home / '.config/xhr1s-desktop/capture.json',
            'REPLAY_SETTINGS': self.home / '.config/xhr1s-desktop/replay.json',
            'SHARE': self.folder / 'desktop-share', 'WEBCAM': self.folder / 'desktop-webcam',
            'WEBCAM_STATUS': self.folder / 'webcam.json', 'LOCK_FILE': self.folder / 'lock',
            'SHELL_CONFIG': self.folder / 'shell.qml', 'GSR': str(FAKE_GSR), 'GSR_KMS': str(FAKE_GSR),
            'WF_RECORDER': str(wf), 'RECORD_READY_SECONDS': 5, 'GSR_STOP_SECONDS': 3, 'GSR_STOP_GRACE': 2}
        for name, value in self.patches.items():
            self.patch(capture, name, value)
        self.notify = self.patch(capture, 'notify')
        self.indicate = self.patch(capture, 'indicate')
        self.game = self.patch(capture, 'game_focused', return_value=False)
        self.presentation = self.patch(capture, 'presentation')
        self.patch(capture, 'read_monitors', side_effect=lambda: gsr.parse_monitors(MONITORS))
        self.available = self.patch(capture.gsr, 'available', return_value=(True, ''))
        environment = mock.patch.dict(os.environ, {'FAKE_GSR_RECORD': str(self.gsr_record), 'FAKE_GSR_PLAN': '["ok"]',
                                                   'FAKE_GSR_STARTUP': '0.1', 'FAKE_WF_RECORD': str(self.wf_record),
                                                   'INVOCATION_ID': 'f' * 32})
        environment.start()
        self.addCleanup(environment.stop)

    def patch(self, module, name, *args, **kwargs):
        patcher = mock.patch.object(module, name, *args, **kwargs)
        value = patcher.start()
        self.addCleanup(patcher.stop)
        return value

    def config(self, **values):
        return capture.validate_config({'version': 2, 'audio': 'none', 'system_source': 'default',
                                        'microphone_source': 'default', 'engine': 'auto', **values})

    def gsr_events(self, kind=None):
        if not self.gsr_record.exists():
            return []
        events = [json.loads(line) for line in self.gsr_record.read_text().splitlines()]
        return [event for event in events if kind is None or event['event'] == kind]


# ------------------------------------------------------------------------------------------------ settings

class Settings(Base):
    def test_version_1_is_the_automatic_recorder(self):
        self.assertEqual(capture.validate_config(dict(capture.DEFAULT_CONFIG)),
                         {'version': 2, 'audio': 'none', 'system_source': 'default', 'microphone_source': 'default',
                          'engine': 'auto'})

    def test_version_2_with_or_without_a_recorder(self):
        base = {'version': 2, 'audio': 'both', 'system_source': 'default', 'microphone_source': 'alsa_input.usb'}
        self.assertEqual(capture.validate_config(base)['engine'], 'auto')
        for engine in capture.ENGINES:
            self.assertEqual(capture.validate_config({**base, 'engine': engine})['engine'], engine)

    def test_what_is_refused(self):
        base = dict(capture.DEFAULT_CONFIG)
        for bad in ({**base, 'engine': 'auto'},                    # version 1 never had a recorder
                    {**base, 'version': 2, 'engine': 'obs'},
                    {**base, 'version': 3},
                    {**base, 'version': True},
                    {**base, 'version': 2, 'extra': 1},
                    {**base, 'audio': 'loud'},
                    {**base, 'system_source': 'a b'},
                    [], None):
            with self.subTest(bad=bad), self.assertRaises(capture.CaptureError):
                capture.validate_config(bad)

    def test_saving_writes_version_2_privately(self):
        capture.save_config({**capture.DEFAULT_CONFIG, 'version': 2, 'engine': 'wf-recorder'})
        path = self.patches['CONFIG_PATH']
        self.assertEqual(json.loads(path.read_text())['engine'], 'wf-recorder')
        self.assertEqual(oct(path.stat().st_mode & 0o777), '0o600')
        self.assertEqual(capture.load_config()['engine'], 'wf-recorder')

    def test_the_tracked_settings_still_read(self):
        tracked = json.loads((ROOT / 'home/.config/xhr1s-desktop/capture.json').read_text())
        self.assertEqual(capture.validate_config(tracked)['engine'], 'auto')

    def test_the_config_command_sets_the_recorder(self):
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(capture.main(['config', '--engine', 'gsr', '--json']), 0)
        self.assertEqual(json.loads(out.getvalue())['engine'], 'gsr')
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(capture.main(['region', '--engine', 'gsr']), 1)
        self.notify.assert_called_once_with('Audio and recorder options belong to the config command.', kind='screenshot')


# ------------------------------------------------------------------------------------------------ which recorder

class Plan(Base):
    def test_a_region_on_one_screen_is_gpu_screen_recorder_s(self):
        plan = capture.plan_recording(self.config(), 'region', '-2400,100 990x662')
        # No `monitor` for a region: a reader of status.json (desktop-webcam) takes one for the whole screen,
        # and finds a region's screen and area from its geometry (gsr finds the screen by itself).
        self.assertEqual(plan, {'engine': 'gsr', 'mode': 'region', 'geometry': '-2400,100 990x662',
                                'target': '990x662+-2400+100', 'monitor': None})

    def test_a_region_on_two_screens_is_wf_recorder_s(self):
        plan = capture.plan_recording(self.config(), 'region', '-500,500 1000x300')
        self.assertEqual((plan['engine'], plan['monitor']), ('wf-recorder', None))

    def test_without_gpu_screen_recorder_or_its_permission_it_is_wf_recorder(self):
        self.available.return_value = (False, 'GPU Screen Recorder is not installed.')
        self.assertEqual(capture.plan_recording(self.config(), 'region', '100,400 800x600')['engine'], 'wf-recorder')

    def test_chosen_wf_recorder_always_records(self):
        self.assertEqual(capture.plan_recording(self.config(engine='wf-recorder'), 'region', '100,400 800x600')['engine'],
                         'wf-recorder')

    def test_chosen_gpu_screen_recorder_says_why_it_cannot(self):
        with self.assertRaisesRegex(capture.CaptureError, 'more than one screen'):
            capture.plan_recording(self.config(engine='gsr'), 'region', '-500,500 1000x300')
        self.available.return_value = (False, 'GPU Screen Recorder is not installed.')
        with self.assertRaisesRegex(capture.CaptureError, '^GPU Screen Recorder is not installed. Choose Automatic'):
            capture.plan_recording(self.config(engine='gsr'), 'region', '100,400 800x600')

    def test_the_screen_is_the_focused_monitor(self):
        plan = capture.plan_recording(self.config(), 'screen')
        self.assertEqual(plan, {'engine': 'gsr', 'mode': 'screen', 'geometry': '-2566,0 2560x1440', 'target': 'HDMI-A-1',
                                'monitor': 'HDMI-A-1'})
        with self.assertRaisesRegex(capture.CaptureError, 'focused screen'):
            capture.plan_recording(self.config(), 'screen', monitors=[])

    def test_unknown_or_rotated_screens_keep_regions_on_wf_recorder(self):
        self.assertEqual(capture.plan_recording(self.config(), 'region', '0,0 10x10', monitors=[])['engine'], 'wf-recorder')
        rotated = gsr.parse_monitors(json.dumps([{'name': 'DP-1', 'x': 0, 'y': 0, 'width': 1080, 'height': 1920,
                                                  'scale': 1, 'transform': 1, 'focused': True}]))
        self.assertEqual(capture.plan_recording(self.config(), 'region', '0,0 100x100', monitors=rotated)['engine'],
                         'wf-recorder')
        self.assertEqual(capture.plan_recording(self.config(), 'screen', monitors=rotated)['engine'], 'gsr')


class StartRecording(Base):
    """start_recording up to the unit: the journal, the unit's command line, the wait and what it says."""

    def fake_unit(self, phase='recording', error=None, engine='gsr'):
        calls = []
        def run(argv, **kwargs):
            calls.append(argv)
            if argv[0] == '/usr/bin/systemd-run':
                token = argv[-1]
                journal = json.loads((self.runtime / (token + '.json')).read_text())
                capture.write_json(self.runtime / 'status.json', {
                    'recording': phase == 'recording', 'run_id': token, 'phase': phase, 'error': error,
                    'engine': engine, 'audio': journal['config']['audio'], 'started_at': 1.0})
                self.token = token
            return completed()
        self.patch(capture, 'run', side_effect=run)
        self.patch(capture, 'recording_state', side_effect=lambda token=None: phase == 'recording')
        return calls

    def test_a_screen_recording(self):
        calls = self.fake_unit()
        with contextlib.redirect_stdout(io.StringIO()) as out:
            capture.start_recording('screen')
        journal = json.loads((self.runtime / (self.token + '.json')).read_text())
        self.assertEqual({key: journal[key] for key in ('engine', 'mode', 'target', 'monitor', 'geometry')},
                         {'engine': 'gsr', 'mode': 'screen', 'target': 'HDMI-A-1', 'monitor': 'HDMI-A-1',
                          'geometry': '-2566,0 2560x1440'})
        self.assertEqual(journal['config']['engine'], 'auto')
        unit = calls[0]
        self.assertEqual(unit, ['/usr/bin/systemd-run', '--user', '--quiet', '--collect', '--service-type=exec',
                                '--unit=xhr1s-screen-recording.service', '--description=Desktop screen recording (xhr1s)',
                                '--property=PartOf=graphical-session.target', '--property=After=graphical-session.target',
                                '--property=KillSignal=SIGINT', '--property=TimeoutStopSec=45s',
                                '--property=KillMode=mixed', '--property=UMask=0077', '--property=StandardInput=null',
                                '--property=Nice=5', '--property=ExecStopPost=' + HELPER + ' _record-cleanup ' + self.token,
                                '--', HELPER, '_record-worker', self.token])
        self.assertNotIn('NoNewPrivileges', ' '.join(unit))        # gsr-kms-server's capability must work
        path = Path(journal['output'])
        self.assertEqual(out.getvalue(), str(path) + '\n')
        self.notify.assert_called_once_with('Recording HDMI-A-1 (60 FPS, no audio). Super+Ctrl+Print or '
                                            'Super+Shift+Print stops it.\n' + str(path), recording=True)
        self.indicate.assert_not_called()       # the dock's recording pill says it: nothing over the recording

    def test_over_a_game_the_start_is_shown_on_screen(self):
        # The recording's lease hides its banner and a game hides the dock: the indicator is all that says it.
        self.fake_unit()
        self.game.return_value = True
        with contextlib.redirect_stdout(io.StringIO()):
            capture.start_recording('screen')
        self.indicate.assert_called_once_with('recording')

    def test_a_region_says_its_keys(self):
        self.fake_unit(engine='wf-recorder')
        self.patch(capture, 'region', return_value='-500,500 1001x301')
        with contextlib.redirect_stdout(io.StringIO()):
            capture.start_recording('region')
        journal = json.loads((self.runtime / (self.token + '.json')).read_text())
        self.assertEqual((journal['geometry'], journal['engine'], journal['monitor']), ('-500,500 1000x300', 'wf-recorder', None))
        self.assertIn('Recording the selected region (30 FPS, no audio). Ctrl+Print or Super+Shift+Print stops it.',
                      self.notify.call_args.args[0])

    def test_a_failure_written_as_the_unit_ends_is_still_the_one_told(self):
        self.fake_unit(phase='starting')
        reads = []
        real_read = capture.read_status
        def read():
            # The worker writes its failure and ends between the loop's read and its look at the unit.
            value = real_read()
            reads.append(value.get('phase'))
            if len(reads) == 1:
                capture.write_json(self.runtime / 'status.json', {**value, 'phase': 'failed', 'recording': False,
                                                                  'error': "The screen to record isn't connected."})
            return value
        self.patch(capture, 'read_status', side_effect=read)
        self.patch(capture, 'recording_state', return_value=False)
        with self.assertRaisesRegex(capture.ReportedError, "The screen to record isn't connected."):
            capture.start_recording('screen')

    def test_a_cleanup_that_fails_does_not_hide_the_failure(self):
        self.fake_unit(phase='failed', error="The screen to record isn't connected.")
        self.patch(capture, 'stop_recording', side_effect=capture.CaptureError('Recording status is invalid.'))
        with self.assertRaisesRegex(capture.ReportedError, "The screen to record isn't connected."):
            capture.start_recording('screen')

    def test_a_failure_the_worker_reports_is_told_once_by_the_worker(self):
        self.fake_unit(phase='failed', error="The screen to record isn't connected.")
        stops = self.patch(capture, 'stop_recording')
        with self.assertRaises(capture.ReportedError):
            capture.start_recording('screen')
        stops.assert_called_once_with(expected_token=self.token, quiet=True)
        with contextlib.redirect_stderr(io.StringIO()):
            self.patch(capture, 'record_lock', contextlib.nullcontext)
            self.patch(capture, 'recording_state', return_value=False)
            self.assertEqual(capture.main(['record-toggle', '--screen']), 1)
        self.notify.assert_not_called()
        # Its key may be pressed over a game, where the worker's banner doesn't show: the indicator says it.
        self.indicate.assert_called_once_with('recording-failed')


# ------------------------------------------------------------------------------------------------ the worker

class Worker(Base):
    """record_worker in this process, against the fake recorders; a thread stops it with SIGINT once it records."""

    def journal(self, engine='gsr', mode='region', config=None, audio='none'):
        path, fd = capture.reserve_file('recording', home=self.home)
        os.close(fd)
        token = 'a' * 32
        plan = (capture.plan_recording(config or self.config(audio=audio), mode, '-2400,100 990x662')
                if mode == 'region' else capture.plan_recording(config or self.config(audio=audio), 'screen'))
        journal = {'run_id': token, 'config': config or self.config(audio=audio), 'geometry': plan['geometry'],
                   'output': str(path), 'started_at': time.time(), 'modules': [], 'intents': [], 'phase': 'queued',
                   'engine': engine, 'mode': mode, 'target': plan['target'], 'monitor': plan['monitor']}
        capture.write_json(self.runtime / (token + '.json'), journal)
        return token, path

    def run_worker(self, token, stop_after_recording=True):
        def stopper():
            for _ in range(200):
                try:
                    status = capture.read_status()
                except capture.CaptureError:
                    status = {}
                if status.get('phase') == 'recording':
                    time.sleep(0.3)
                    os.kill(os.getpid(), signal.SIGINT)
                    return
                if status.get('phase') in ('failed', 'finished'):
                    return
                time.sleep(0.05)
        if stop_after_recording:
            threading.Thread(target=stopper, daemon=True).start()
        previous = signal.signal(signal.SIGINT, lambda *_: None)     # a late SIGINT must not end the test
        try:
            return capture.record_worker(token)
        finally:
            signal.signal(signal.SIGINT, previous)

    def test_gpu_screen_recorder_records_a_region_and_stops_through_its_socket(self):
        token, path = self.journal()
        self.assertEqual(self.run_worker(token), 0)
        start, = self.gsr_events('start')
        self.assertEqual(start['argv'], ['-w', '990x662+-2400+100', '-c', 'mp4', '-k', 'h264', '-ac', 'aac', '-f', '60',
                                         '-q', 'very_high', '-cursor', 'yes', '-v', 'no',
                                         '-ipc', str(self.runtime / ('rec-' + token[:16] + '.sock')), '-o', str(path)])
        self.assertEqual([event['name'] for event in self.gsr_events('request')], ['set-paused', 'stop'])
        self.assertEqual(self.gsr_events('signal'), [], 'stopped through its socket, no signal needed')
        status = capture.read_status()
        self.assertEqual((status['recording'], status['phase'], status['engine'], status['mode'], status['monitor'],
                          status['error']), (False, 'finished', 'gsr', 'region', None, None))
        self.assertGreater(path.stat().st_size, 0)
        self.assertEqual([call.args for call in self.presentation.call_args_list], [('acquire',), ('release',)])
        self.notify.assert_not_called()
        self.assertFalse((self.runtime / ('rec-' + token[:16] + '.sock')).exists())
        self.assertFalse((self.runtime / (token + '.log')).exists(), "a recording that worked leaves no gsr log")
        self.assertIsNone(status['fallback'])

    def test_automatic_falls_back_to_wf_recorder_when_gsr_cannot_start(self):
        os.environ['FAKE_GSR_PLAN'] = '["exit:22"]'
        token, path = self.journal()
        self.assertEqual(self.run_worker(token), 0)
        journal = json.loads((self.runtime / (token + '.json')).read_text())
        self.assertEqual((journal['engine'], journal['fallback'], journal['phase']),
                         ('wf-recorder', "The graphics driver couldn't be loaded for recording.", 'finished'))
        argv, = [json.loads(line) for line in self.wf_record.read_text().splitlines()]
        self.assertEqual(argv[:4], ['-y', '-g', '-2400,100 990x662', '-f'])
        self.assertEqual(path.read_bytes(), b'wf video')
        self.assertEqual((capture.read_status()['engine'], capture.read_status()['fallback']),
                         ('wf-recorder', "The graphics driver couldn't be loaded for recording."))
        self.notify.assert_not_called()

    def test_chosen_gsr_that_cannot_start_fails_and_says_so_after_the_lease(self):
        os.environ['FAKE_GSR_PLAN'] = '["exit:22"]'
        token, _ = self.journal(config=self.config(engine='gsr'))
        order = []
        self.presentation.side_effect = lambda action: order.append(action)
        self.notify.side_effect = lambda message, **kind: order.append(message)
        self.assertEqual(self.run_worker(token, stop_after_recording=False), 1)
        self.assertEqual(order, ['acquire', 'release', "The graphics driver couldn't be loaded for recording."])
        self.assertFalse(self.wf_record.exists())
        status = capture.read_status()
        self.assertEqual((status['phase'], status['error']), ('failed', "The graphics driver couldn't be loaded for recording."))
        # gsr's own log stays for a failed recording: the reason is in it.
        self.assertEqual(oct((self.runtime / (token + '.log')).stat().st_mode & 0o777), '0o600')

    def test_chosen_gsr_with_sound_that_exits_2_names_both_causes(self):
        # gsr 6.1.3 exits 2 also when the sound server has no default device to record.
        os.environ['FAKE_GSR_PLAN'] = '["exit:2"]'
        token, _ = self.journal(config=self.config(engine='gsr', audio='system'))
        self.assertEqual(self.run_worker(token, stop_after_recording=False), 1)
        start, = self.gsr_events('start')
        self.assertEqual(start['argv'][start['argv'].index('-a') + 1], 'default_output')
        self.assertEqual(capture.read_status()['error'], gsr.EXIT_SOUND_OR_SCREEN)

    def test_a_region_never_names_its_screen_in_its_status_or_journal(self):
        # desktop-webcam takes status.json's or the journal's `monitor` for a whole-screen recording (the camera
        # bubble goes in that screen's corner) and finds a region from the journal's geometry (the bubble goes
        # inside it): a region recording must not name its screen.
        real = capture.publish
        seen = []
        def publish(journal, **kwargs):
            real(journal, **kwargs)
            seen.append((kwargs['phase'], capture.read_status().get('monitor')))
        self.patch(capture, 'publish', side_effect=publish)
        for mode, monitor in (('region', None), ('screen', 'HDMI-A-1')):
            with self.subTest(mode=mode):
                seen.clear()
                # (the same job id each time: the last run's finished status must not end the next one's wait)
                (self.runtime / 'status.json').unlink(missing_ok=True)
                token, _ = self.journal(mode=mode)
                self.assertEqual(json.loads((self.runtime / (token + '.json')).read_text())['monitor'], monitor)
                self.assertEqual(self.run_worker(token), 0)
                self.assertIn(('recording', monitor), seen)
                self.assertEqual({value for _, value in seen}, {monitor})

    def test_a_recorder_that_dies_mid_recording_is_no_longer_silent(self):
        os.environ['FAKE_GSR_PLAN'] = '["crash:0.4:3"]'
        token, _ = self.journal()
        self.assertEqual(self.run_worker(token, stop_after_recording=False), 1)
        self.notify.assert_called_once_with('Capturing the screen failed. The partial video was preserved.', recording=True)
        # The second cleanup (the unit's ExecStopPost) says nothing again.
        self.assertEqual(capture.cleanup_recording(token), 1)
        self.assertEqual(self.notify.call_count, 1)

    def test_wf_recorder_records_a_whole_screen_by_its_output(self):
        token, path = self.journal(engine='wf-recorder', mode='screen')
        self.assertEqual(self.run_worker(token), 0)
        argv, = [json.loads(line) for line in self.wf_record.read_text().splitlines()]
        self.assertEqual(argv[:4], ['-y', '-o', 'HDMI-A-1', '-f'])

    def test_a_named_source_that_is_gone_is_an_error_before_anything_starts(self):
        self.patch(capture, 'sources', return_value=[])
        config = self.config(audio='system', system_source='alsa_output.usb.monitor')
        token, _ = self.journal(config=config)
        self.assertEqual(self.run_worker(token, stop_after_recording=False), 1)
        self.assertEqual(self.gsr_events('start'), [])
        self.assertEqual(capture.read_status()['error'], 'The selected system audio source is disconnected or unavailable.')

    def test_a_journal_from_before_the_engine_switch_still_cleans_up(self):
        token = 'b' * 32
        old = {'run_id': token, 'config': dict(capture.DEFAULT_CONFIG), 'geometry': '0,0 10x10',
               'output': str(self.home / 'Videos/Recordings/recording-x.mp4'), 'started_at': 1.0, 'modules': [],
               'intents': [], 'phase': 'recording', 'presentation_requested': True}
        capture.write_json(self.runtime / (token + '.json'), old)
        capture.write_json(self.runtime / 'status.json', {'recording': True, 'run_id': token, 'audio': 'none'})
        self.assertEqual(capture.cleanup_recording(token), 1)
        status = capture.read_status()
        self.assertEqual((status['recording'], status['phase'], status['engine'], status['mode']),
                         (False, 'failed', 'wf-recorder', 'region'))
        self.presentation.assert_called_once_with('release')

    def test_journals_are_checked_before_anything_runs(self):
        token, _ = self.journal()
        journal = json.loads((self.runtime / (token + '.json')).read_text())
        for change in ({'engine': 'obs'}, {'mode': 'window'}, {'target': 'eDP-1; rm -rf ~'}, {'monitor': '../x'},
                       {'mode': 'screen', 'monitor': None}):
            with self.subTest(change=change):
                capture.write_json(self.runtime / (token + '.json'), {**journal, **change})
                with self.assertRaises(capture.CaptureError):
                    capture.record_worker(token)


class Stopping(Base):
    def test_record_toggle_stops_and_opens_the_share_sheet_after_the_lock(self):
        video = self.home / 'Videos/Recordings/recording-x.mp4'
        video.parent.mkdir(parents=True)
        video.write_bytes(b'video')
        share = self.folder / 'desktop-share'
        share.write_text('#!/bin/sh\nflock -n ' + str(self.runtime / 'recording.lock') + ' true && echo "$*" > '
                         + str(self.folder / 'shared') + '\n')
        share.chmod(0o755)
        self.patch(capture, 'recording_state', return_value=True)
        self.patch(capture, 'stop_recording', return_value={'phase': 'finished', 'output': str(video)})
        self.assertEqual(capture.main(['record-toggle']), 0)
        # The sheet ran while the recording lock was free again (flock -n succeeded).
        self.assertEqual((self.folder / 'shared').read_text(), '--kind recording ' + str(video) + '\n')
        self.notify.assert_not_called()

    def test_over_a_game_a_stop_says_so_on_screen_and_opens_no_sheet(self):
        # The sheet would take the game's keyboard (as a replay save never opens it): "Share last capture" later.
        video = self.home / 'Videos/Recordings/recording-x.mp4'
        video.parent.mkdir(parents=True)
        video.write_bytes(b'video')
        share = self.folder / 'desktop-share'
        share.write_text('#!/bin/sh\necho "$*" > ' + str(self.folder / 'shared') + '\n')
        share.chmod(0o755)
        self.game.return_value = True
        self.patch(capture, 'recording_state', return_value=True)
        self.patch(capture, 'stop_recording', return_value={'phase': 'finished', 'output': str(video)})
        self.assertEqual(capture.main(['record-toggle']), 0)
        self.assertFalse((self.folder / 'shared').exists())
        self.indicate.assert_called_once_with('recording-saved')
        self.notify.assert_called_once_with('Recording saved: ' + str(video), recording=True)

    def test_what_a_stop_says_without_a_sheet(self):
        for status, said in (({'phase': 'finished', 'output': '/nowhere.mp4'}, 'Recording stopped. No video was saved.'),
                             ({}, 'Recording stopped. Files are in ~/Videos/Recordings.')):
            with self.subTest(status=status):
                self.notify.reset_mock()
                capture.after_stop(status)
                self.notify.assert_called_once_with(said, recording=True)
        self.notify.reset_mock()
        capture.after_stop({'phase': 'failed', 'error': 'x'})
        capture.after_stop(None)
        self.notify.assert_not_called()


# ------------------------------------------------------------------------------------------------ instant replay

class Replay(Base):
    def setUp(self):
        super().setUp()
        self.unit = False
        self.patch(capture, 'replay_unit_state', side_effect=lambda token=None: self.unit)
        self.calls = []

    def state(self):
        return replay.read_state(self.runtime)

    def settings(self, **values):
        path = self.patches['REPLAY_SETTINGS']
        path.parent.mkdir(parents=True, exist_ok=True)
        replay.save_settings(path, {'version': 1, 'seconds': 30, 'audio': 'desktop', 'monitor': 'focused', **values})

    def set_state(self, **values):
        replay.update_state(self.runtime, {'version': 1, 'active': True, 'phase': 'buffering', 'seconds': 30,
                                           'target': 'HDMI-A-1', 'audio': 'desktop', 'run_id': 'c' * 32,
                                           'buffer_since': time.time() - 40, 'saving': False, **values}, replace=True)

    def fake_systemd(self, phase='buffering', error=None):
        def run(argv, **kwargs):
            self.calls.append(argv)
            if argv[0] == '/usr/bin/systemd-run':
                token = argv[-1]
                replay.update_state(self.runtime, {'phase': phase, 'error': error,
                                                   'active': phase not in ('failed', 'stopped')})
                self.token = token
                self.unit = phase != 'failed'
            elif argv[:3] == ['/usr/bin/systemctl', '--user', 'stop']:
                self.unit = False
            return completed()
        self.patch(capture, 'run', side_effect=run)

    def test_on_with_the_microphone_says_so_on_the_indicator(self):
        self.settings(audio='desktop_microphone')
        self.fake_systemd()
        capture.replay_on()
        self.indicate.assert_called_once_with('replay-on-mic', 30)

    def test_on_starts_the_buffer_for_the_focused_screen(self):
        self.fake_systemd()
        capture.replay_on()
        unit = self.calls[0]
        token = self.token
        self.assertEqual(unit, ['/usr/bin/systemd-run', '--user', '--quiet', '--collect', '--service-type=exec',
                                '--unit=xhr1s-screen-replay.service', '--description=Desktop instant replay (xhr1s)',
                                '--property=PartOf=graphical-session.target', '--property=After=graphical-session.target',
                                '--property=KillSignal=SIGINT', '--property=TimeoutStopSec=30s',
                                '--property=KillMode=mixed', '--property=UMask=0077', '--property=StandardInput=null',
                                '--property=ExecStopPost=' + HELPER + ' _replay-cleanup ' + token,
                                '--', HELPER, '_replay-worker', token])
        # Nothing private in the unit's command line, and no NoNewPrivileges (it would void the capture permission).
        self.assertFalse(any('Videos' in arg or 'HDMI' in arg or 'NoNewPrivileges' in arg for arg in unit))
        job = replay.read_run(self.runtime, token)
        self.assertEqual({key: job[key] for key in ('target', 'seconds', 'audio', 'kbps')},
                         {'target': 'HDMI-A-1', 'seconds': 30, 'audio': 'desktop', 'kbps': 20000})
        self.assertTrue((self.home / 'Videos/Replays').is_dir())
        self.notify.assert_called_once_with('Keeping the last 30 s of HDMI-A-1 in memory. Alt+F10 saves it.',
                                            kind='replay', summary='Instant replay on')
        # Super+Alt+R is pressed over games too, where banners don't show: the indicator answers there.
        self.indicate.assert_called_once_with('replay-on', 30)
        state = self.state()
        self.assertEqual((state['active'], state['target'], state['run_id']), (True, 'HDMI-A-1', token))

    def test_a_chosen_screen_and_one_that_is_gone(self):
        self.fake_systemd()
        self.settings(seconds=120, audio='none', monitor='eDP-1')
        capture.replay_on()
        self.assertEqual(replay.read_run(self.runtime, self.token)['kbps'], 15000)
        self.notify.assert_called_once_with('Keeping the last 2 min of eDP-1 in memory. Alt+F10 saves it.',
                                            kind='replay', summary='Instant replay on')
        self.indicate.reset_mock()
        capture.replay_off(quiet=True)
        self.indicate.assert_not_called()           # a restart with new settings says nothing in between
        self.settings(audio='none', monitor='DP-3')
        self.notify.reset_mock()
        capture.replay_on()
        self.assertEqual(replay.read_run(self.runtime, self.token)['target'], 'HDMI-A-1')
        self.assertIn("DP-3 isn't connected, so it keeps HDMI-A-1 instead.", self.notify.call_args.args[0])

    def test_on_says_why_it_cannot(self):
        self.fake_systemd()
        self.available.return_value = (False, "GPU Screen Recorder's screen capture helper lacks its capture permission.")
        with self.assertRaisesRegex(capture.CaptureError, '^Instant replay needs GPU Screen Recorder. '):
            capture.replay_on()
        self.assertEqual(self.calls, [])
        self.indicate.assert_called_once_with('replay-start-failed')
        self.indicate.reset_mock()
        self.available.return_value = (True, '')
        self.unit = True
        capture.replay_on()
        self.notify.assert_called_once_with('Instant replay is already on.', kind='replay')
        self.assertEqual(self.calls, [])
        self.indicate.assert_not_called()

    def test_a_second_press_while_it_turns_on_shows_nothing_more(self):
        self.fake_systemd()
        with capture.replay_control():
            with self.assertRaisesRegex(capture.ReplayBusy, 'already turning on or off'):
                capture.replay_on()
        self.assertEqual(self.calls, [])
        self.indicate.assert_not_called()           # the first press answers

    def test_a_worker_that_fails_to_start_was_told_by_the_worker(self):
        self.fake_systemd(phase='failed', error="The screen to record isn't connected.")
        with self.assertRaises(capture.ReportedError):
            capture.replay_on()
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(capture.main(['replay', 'on']), 1)
        self.notify.assert_not_called()
        # The worker's banner is hidden over a game: the indicator says it each time.
        self.assertEqual([call.args for call in self.indicate.call_args_list],
                         [('replay-start-failed',), ('replay-start-failed',)])

    def test_off_and_toggle(self):
        self.fake_systemd()
        capture.replay_toggle()
        self.notify.reset_mock()
        capture.replay_toggle()
        self.assertEqual(self.calls[-1], ['/usr/bin/systemctl', '--user', 'stop', 'xhr1s-screen-replay.service'])
        self.notify.assert_called_once_with('Instant replay is off.', kind='replay')
        self.notify.reset_mock()
        self.set_state(active=True)                 # a state left behind by a worker that is gone
        capture.replay_off()
        self.assertEqual((self.state()['active'], self.state()['phase']), (False, 'stopped'))
        self.notify.assert_called_once_with('Instant replay was already off.', kind='replay')
        self.assertEqual([call.args for call in self.indicate.call_args_list],
                         [('replay-on', 30), ('replay-off',), ('replay-off',)])

    def recorder(self, plan='ok'):
        """A fake gsr in replay mode on the runtime's socket, as the worker would run it."""
        folder = self.home / 'Videos/Replays'
        folder.mkdir(parents=True, exist_ok=True)
        environment = dict(os.environ, FAKE_GSR_PLAN=json.dumps([plan]))
        process = subprocess.Popen([str(FAKE_GSR), '-w', 'HDMI-A-1', '-r', '30', '-ipc', str(self.runtime / 'replay.sock'),
                                    '-o', str(folder)], env=environment)
        self.addCleanup(lambda: process.poll() is None and (process.terminate(), process.wait(5)))
        gsr.request(self.runtime / 'replay.sock', 'set-paused', False, timeout=10, connect_patience=10)
        return folder

    def test_save_keeps_the_last_seconds_under_goose_s_name(self):
        folder = self.recorder()
        self.unit = True
        self.set_state(last_saved=None)
        with contextlib.redirect_stdout(io.StringIO()) as out:
            capture.replay_save(30)
        path = Path(out.getvalue().strip())
        self.assertEqual(path.parent, folder)
        self.assertRegex(path.name, r'^replay-\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}-[a-f0-9]{8}\.mp4$')
        self.assertEqual(list(folder.glob('Replay_*')), [])
        state = self.state()
        self.assertEqual((state['last_saved'], state['saved_seconds'], state['saving']), (str(path), 30, False))
        self.indicate.assert_called_once_with('replay', 30)
        self.notify.assert_called_once_with('Saved the last 30 s: ' + str(path), kind='replay', summary='Replay saved')
        save, = [event for event in self.gsr_events('request') if event['name'] == 'save-replay']
        self.assertEqual(save['data'], {'seconds': 30})

    def test_the_whole_buffer_counts_only_what_it_held(self):
        self.recorder()
        self.unit = True
        self.set_state(seconds=60, buffer_since=time.time() - 20)
        with contextlib.redirect_stdout(io.StringIO()):
            capture.replay_save(None)
        self.indicate.assert_called_once_with('replay', 20)
        save, = [event for event in self.gsr_events('request') if event['name'] == 'save-replay']
        self.assertIsNone(save['data'])

    def test_a_save_while_it_is_off_says_so_on_screen(self):
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(capture.main(['replay', 'save']), 1)
        self.indicate.assert_called_once_with('replay-off')
        self.notify.assert_called_once_with('Instant replay is off. Super+Alt+R turns it on.', kind='replay')

    def test_a_save_while_paused_or_starting_or_busy(self):
        self.unit = True
        for phase, said in (('paused', 'Instant replay is paused while the screen is locked.'),
                            ('starting', 'Instant replay is starting. Try again in a moment.'),
                            ('stopping', 'Instant replay is turning off.')):
            with self.subTest(phase=phase):
                self.indicate.reset_mock()
                self.set_state(phase=phase)
                with self.assertRaisesRegex(capture.CaptureError, said):
                    capture.replay_save(30)
                self.indicate.assert_called_once_with('replay-failed')
        self.set_state()
        self.patch(capture, 'REPLAY_SAVE_LOCK_SECONDS', 0.2)
        with replay.flocked(self.runtime / replay.SAVE_LOCK):
            with self.assertRaisesRegex(capture.CaptureError, 'busy'):
                capture.replay_save(30)

    def test_a_save_lock_that_is_not_private_is_a_failed_save_said_on_screen(self):
        self.unit = True
        self.set_state()
        (self.runtime / 'replay-save.lock').symlink_to(self.folder / 'elsewhere')
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(capture.main(['replay', 'save']), 1)
        self.indicate.assert_called_once_with('replay-failed')
        self.notify.assert_called_once_with("The replay couldn't be saved.", kind='replay')

    def test_a_worker_that_failed_as_it_ended_is_reported_once(self):
        calls = []
        def run(argv, **kwargs):
            calls.append(argv)
            if argv[0] == '/usr/bin/systemd-run':
                self.token = argv[-1]
            return completed()
        self.patch(capture, 'run', side_effect=run)
        reads = []
        real_read = capture.read_replay_state
        def read():
            value = real_read()
            reads.append(1)
            if len(reads) == 2:            # (the first read is replay_on's own, for the last saved replay)
                replay.update_state(self.runtime, {'active': False, 'phase': 'failed',
                                                   'error': "The screen to record isn't connected."})
            return value
        self.patch(capture, 'read_replay_state', side_effect=read)
        with self.assertRaisesRegex(capture.ReportedError, "The screen to record isn't connected."):
            capture.replay_on()
        self.assertEqual(self.state()['error'], "The screen to record isn't connected.")

    def test_a_recorder_that_does_not_answer_saves_nothing(self):
        self.unit = True
        self.set_state()
        with self.assertRaisesRegex(capture.CaptureError, "The replay couldn't be saved."):
            capture.replay_save(30)
        self.assertFalse(self.state()['saving'])

    def test_the_menu_while_off(self):
        self.patch(capture, 'choose', return_value=None)
        capture.replay_menu()
        labels = capture.choose.call_args.args[0]
        kwargs = capture.choose.call_args.kwargs
        self.assertEqual(labels, ['Turn on instant replay', 'Length · 30 s', 'Sound · Desktop audio',
                                  'Screen · The focused screen', 'Open the replays folder'])
        self.assertEqual(kwargs['icons'], ['rotate-ccw-clock', 'timer', 'volume-2', 'monitor', 'folder-open'])
        self.assertEqual((kwargs['glyph'], kwargs['meta'], kwargs['message']),
                         ('rotate-ccw-clock', ' · ', 'Off · Super+Alt+R turns it on'))

    def test_the_menu_while_on(self):
        self.unit = True
        self.set_state(seconds=120, last_saved=str(self.home / 'Videos/Replays/replay-x.mp4'))
        (self.home / 'Videos/Replays').mkdir(parents=True)
        (self.home / 'Videos/Replays/replay-x.mp4').write_bytes(b'v')
        share = self.folder / 'desktop-share'
        share.write_text('#!/bin/sh\necho "$*" > ' + str(self.folder / 'shared') + '\n')
        share.chmod(0o755)
        self.patch(capture, 'choose', return_value=None)
        self.settings(seconds=120)
        capture.replay_menu()
        self.assertEqual(capture.choose.call_args.args[0],
                         ['Save the last 30 s', 'Save the last minute', 'Save the whole buffer · 2 min',
                          'Turn off instant replay', 'Length · 2 min', 'Sound · Desktop audio',
                          'Screen · The focused screen', 'Open the replays folder', 'Share the last replay'])
        self.assertEqual(capture.choose.call_args.kwargs['message'], 'On · Last 2 min of HDMI-A-1 · Alt+F10 saves')
        saves = self.patch(capture, 'replay_save')
        for index, seconds in ((0, 30), (1, 60), (2, None)):
            capture.choose.return_value = index
            capture.replay_menu()
            self.assertEqual(saves.call_args.args, (seconds,))
        capture.choose.return_value = 8
        capture.replay_menu()
        self.assertEqual((self.folder / 'shared').read_text(),
                         '--kind replay ' + str(self.home / 'Videos/Replays/replay-x.mp4') + '\n')

    def test_a_new_length_is_saved_and_restarts_a_running_buffer(self):
        self.unit = True
        self.set_state()
        answers = iter([2, 2, None])         # Length (after Save the last 30 s and Turn off), 2 min, then close
        rows = []
        def choose(labels, prompt, **kwargs):
            rows.append((prompt, labels))
            return next(answers)
        self.patch(capture, 'choose', side_effect=choose)
        restarts = []
        self.patch(capture, 'replay_off', side_effect=lambda quiet=False: restarts.append(('off', quiet)))
        self.patch(capture, 'replay_on', side_effect=lambda: restarts.append('on'))
        capture.replay_menu()
        self.assertEqual(rows[1][0], 'Length: ')
        self.assertEqual(rows[1][1][2], '2 min · Up to 300 MB of memory')
        self.assertEqual(replay.load_settings(self.patches['REPLAY_SETTINGS'])['seconds'], 120)
        self.assertEqual(restarts, [('off', True), 'on'])

    def test_the_folder_opens_through_the_file_manager(self):
        self.patch(capture, 'choose', return_value=4)
        runs = self.patch(capture.subprocess, 'run', return_value=completed())
        capture.replay_menu()
        folder = self.home / 'Videos/Replays'
        self.assertEqual(runs.call_args.args[0],
                         ['/usr/bin/gdbus', 'call', '--session', '--dest', 'org.freedesktop.FileManager1',
                          '--object-path', '/org/freedesktop/FileManager1', '--method',
                          'org.freedesktop.FileManager1.ShowFolders', "['file://" + str(folder) + "']", ''])

    def test_status_cleanup_and_the_worker_that_left(self):
        self.set_state(run_id='d' * 32)
        value = capture.replay_status()
        self.assertEqual((value['active'], value['phase']), (False, 'failed'))
        self.assertEqual(capture.replay_cleanup('e' * 32), 0)
        self.notify.assert_not_called()
        self.assertEqual(capture.replay_cleanup('d' * 32), 1)
        self.notify.assert_called_once_with('Instant replay turned off: it stopped unexpectedly.', kind='replay')
        self.assertEqual((self.state()['active'], self.state()['phase']), (False, 'failed'))
        self.notify.reset_mock()
        self.assertEqual(capture.replay_cleanup('d' * 32), 0)      # already over: nothing more to say
        self.notify.assert_not_called()


class Units(Base):
    """Our transient units, as `systemctl --user show` describes them: ours are known by their description and
    their command line, and a unit of the same name that is not ours is never touched."""

    def show(self, active='active', description='Desktop instant replay (xhr1s)', verb='_replay-worker',
             token='a' * 32, transient='yes'):
        start = ('{ path=' + HELPER + ' ; argv[]=' + HELPER + ' ' + verb + ' ' + token + ' ; ignore_errors=no ; '
                 'start_time=[n/a] ; stop_time=[n/a] ; pid=0 ; code=(null) ; status=0/0 }')
        out = '\n'.join(['LoadState=loaded', 'ActiveState=' + active, 'Transient=' + transient,
                         'Description=' + description, 'ExecStart=' + start]) + '\n'
        self.patch(capture, 'run', return_value=completed(0, out))

    def test_the_replay_unit(self):
        self.show()
        self.assertTrue(capture.replay_unit_state())
        self.assertTrue(capture.replay_unit_state('a' * 32))
        self.assertFalse(capture.replay_unit_state('b' * 32))
        self.assertEqual(capture.run.call_args.args[0], ['/usr/bin/systemctl', '--user', 'show', 'xhr1s-screen-replay.service',
                                                        '--property=LoadState,ActiveState,Transient,Description,ExecStart'])
        self.show(active='inactive')
        self.assertFalse(capture.replay_unit_state())

    def test_a_unit_of_that_name_that_is_not_ours(self):
        for change in ({'description': 'Something else'}, {'verb': '_record-worker'}, {'transient': 'no'}):
            with self.subTest(change=change):
                self.show(**change)
                with self.assertRaisesRegex(capture.CaptureError, 'Another service uses the recording name'):
                    capture.replay_unit_state()

    def test_the_recording_unit_is_still_recognised(self):
        self.show(description='Desktop screen recording (xhr1s)', verb='_record-worker')
        self.assertTrue(capture.recording_state('a' * 32))


class GameFocus(unittest.TestCase):
    """Whether a game has the focus, from Hyprland's active window (read only, as the dock's game mode reads it)."""

    def ask(self, result):
        with mock.patch.object(capture, 'run', **({'side_effect': result} if isinstance(result, Exception)
                                                  else {'return_value': result})) as run:
            answer = capture.game_focused()
        return answer, run

    def test_a_steam_game_has_the_focus(self):
        for window, game in (({'class': 'steam_app_1086940', 'initialClass': 'steam_app_1086940', 'fullscreen': 2}, True),
                             ({'class': '', 'initialClass': 'steam_app_570', 'fullscreen': 0}, True),
                             ({'class': 'zen', 'initialClass': 'zen', 'fullscreen': 2}, False),
                             ({'class': 'steam', 'initialClass': 'steam'}, False),
                             ({'class': 'cs2', 'initialClass': 'cs2', 'tags': ['game*']}, True),
                             ({'class': 'cs2', 'tags': ['floating*', 'game']}, True),
                             ({'class': 'cs2', 'tags': []}, False), ({'class': 'cs2'}, False),
                             ({'class': 'zen', 'tags': ['gamer*']}, False), ({'class': 'zen', 'tags': None}, False),
                             ({'class': 'steam_app_x'}, False), ({}, False), ([], False)):
            with self.subTest(window=window):
                answer, run = self.ask(completed(0, json.dumps(window)))
                self.assertIs(answer, game)
        run.assert_called_once_with(['/usr/bin/hyprctl', '-j', 'activewindow'], text=True, timeout=3)

    def test_when_hyprland_cannot_be_asked_it_is_no_game(self):
        for result in (completed(1, ''), completed(0, 'not json'), completed(0, 'x' * (1024 * 1024 + 1)),
                       capture.CaptureError('The capture tool did not respond.')):
            with self.subTest(result=str(result)[:60]):
                self.assertIs(self.ask(result)[0], False)


class Indicator(unittest.TestCase):
    def test_the_shell_is_found_by_its_exact_config_and_asked_by_pid(self):
        with tempfile.TemporaryDirectory() as folder:
            shell = Path(folder) / 'shell.qml'
            shell.write_text('')
            listing = json.dumps([{'pid': 11, 'config_path': folder + '/other/shell.qml'},
                                  {'pid': 22, 'config_path': str(shell)}])
            runs = []
            def run(argv, **kwargs):
                runs.append(argv)
                return completed(0, listing)
            with mock.patch.object(capture, 'SHELL_CONFIG', shell), mock.patch.object(capture.subprocess, 'run', side_effect=run):
                capture.indicate('replay', 30)
        self.assertEqual(runs, [['/usr/bin/quickshell', 'list', '--all', '--json'],
                                ['/usr/bin/quickshell', 'ipc', '--pid', '22', 'call', 'feedback', 'indicate', 'replay',
                                 '30', 'false']])

    def test_no_shell_no_call(self):
        with mock.patch.object(capture.subprocess, 'run', return_value=completed(0, '[]')) as run:
            capture.indicate('replay', 30)
        self.assertEqual(run.call_count, 1)


class CommandLine(Base):
    def test_options_belong_to_their_commands(self):
        for argv, said in ((['replay'], 'Choose what instant replay should do'),
                           (['menu', '--screen'], '--screen and --region belong to record-toggle.'),
                           (['record-stop', '--region'], '--screen and --region belong to record-toggle.'),
                           (['replay', 'save', '--seconds', '0'], '--seconds belongs to replay save'),
                           (['replay', 'on', '--seconds', '5'], '--seconds belongs to replay save')):
            with self.subTest(argv=argv):
                self.notify.reset_mock()
                with contextlib.redirect_stderr(io.StringIO()) as err:
                    self.assertEqual(capture.main(argv), 1)
                self.assertIn(said, err.getvalue())
        with contextlib.redirect_stderr(io.StringIO()) as err:
            self.assertEqual(capture.main(['menu', 'on']), 1)
        self.assertIn('Only replay takes on, off, toggle, save, menu or status.', err.getvalue())
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            capture.main(['replay', 'dance'])

    def test_replay_status_prints_json(self):
        self.patch(capture, 'replay_unit_state', return_value=False)
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(capture.main(['replay', 'status', '--json']), 0)
        self.assertEqual(json.loads(out.getvalue()), {'version': 1, 'active': False, 'phase': 'stopped'})
        with contextlib.redirect_stdout(io.StringIO()) as out:
            capture.main(['replay', 'status'])
        self.assertEqual(out.getvalue(), 'Instant replay off\n')

    def test_share_last_hands_over_to_the_share_sheet(self):
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(capture.main(['share-last']), 1)
        self.notify.assert_called_once_with('Sharing is not installed.', kind='capture')
        share = self.folder / 'desktop-share'
        share.write_text('#!/bin/sh\necho "$*" > ' + str(self.folder / 'shared') + '\n')
        share.chmod(0o755)
        self.assertEqual(capture.main(['share-last']), 0)
        self.assertEqual((self.folder / 'shared').read_text(), 'last\n')

    def test_nothing_goes_through_uwsm(self):
        # Paths reach other tools only as argv of direct children: never uwsm's app daemon, which logs argv.
        for name in ('home/.local/bin/desktop-capture', 'home/.local/lib/goose-capture/replay.py',
                     'home/.local/lib/goose-capture/gsr.py'):
            self.assertNotRegex((ROOT / name).read_text(), r'''['"](/usr/bin/)?uwsm''', name)


if __name__ == '__main__':
    unittest.main()
