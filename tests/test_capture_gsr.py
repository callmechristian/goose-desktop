"""GPU Screen Recorder for desktop-capture (home/.local/lib/goose-capture/gsr.py): whether it may capture here,
the screen a selection lies on, its command lines and its control socket.

No recorder runs: the control socket is a fake gsr (tests/fixtures/fake_gsr.py) or a socket served by the test,
capabilities are crafted xattr bytes, monitors are Hyprland's JSON as text.

    PYTHONDONTWRITEBYTECODE=1 python3 -m unittest tests.test_capture_gsr -v
"""
import importlib.util
import json
import os
from pathlib import Path
import signal
import socket
import struct
import subprocess
import tempfile
import threading
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
FAKE_GSR = ROOT / 'tests/fixtures/fake_gsr.py'


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


gsr = load('capture_gsr_under_test', ROOT / 'home/.local/lib/goose-capture/gsr.py')

# Hyprland's `monitors -j` on this laptop (abridged): the external screen left of the panel, both at scale 1.
MONITORS = json.dumps([
    {'id': 0, 'name': 'eDP-1', 'description': 'BOE NE156FHM-NX6', 'x': -6, 'y': 360, 'width': 1920, 'height': 1080,
     'scale': 1, 'transform': 0, 'focused': False, 'disabled': False},
    {'id': 1, 'name': 'HDMI-A-1', 'description': 'Dell Inc. DELL S2817Q', 'x': -2566, 'y': 0, 'width': 2560,
     'height': 1440, 'scale': 1, 'transform': 0, 'focused': True, 'disabled': False}])


def capability(permitted, magic=0x02000001):
    return struct.pack('<IIIII', magic, permitted, 0, 0, 0)


class Capability(unittest.TestCase):
    def test_cap_sys_admin_in_the_permitted_set_is_what_counts(self):
        cases = [(capability(1 << 21), True),                        # what Arch's setcap cap_sys_admin=ep leaves
                 (capability(1 << 21, magic=0x02000000), True),       # permitted without effective: gsr checks permitted
                 (capability(1 << 21, magic=0x03000001) + b'\0\0\0\0', True),   # revision 3 (namespaced root id)
                 (capability(1 << 12), False),                        # another capability
                 (capability(0), False),
                 (capability(1 << 21, magic=0x07000001), False),      # an unknown revision
                 (b'\x01', False)]
        for raw, expected in cases:
            with self.subTest(raw=raw.hex()), mock.patch.object(gsr.os, 'getxattr', return_value=raw):
                self.assertIs(gsr.kms_capable('/usr/bin/gsr-kms-server'), expected)

    def test_no_attribute_is_no_capability(self):
        with mock.patch.object(gsr.os, 'getxattr', side_effect=OSError(61, 'No data available')):
            self.assertFalse(gsr.kms_capable('/usr/bin/gsr-kms-server'))

    def test_available_needs_both_programs_and_the_capability(self):
        with tempfile.TemporaryDirectory() as folder:
            recorder, helper = Path(folder) / 'gpu-screen-recorder', Path(folder) / 'gsr-kms-server'
            self.assertEqual(gsr.available(recorder, helper), (False, 'GPU Screen Recorder is not installed.'))
            for path in (recorder, helper):
                path.write_text('#!/bin/sh\n')
                path.chmod(0o755)
            with mock.patch.object(gsr, 'kms_capable', return_value=False):
                usable, why = gsr.available(recorder, helper)
                self.assertFalse(usable)
                self.assertIn('capture permission', why)
            with mock.patch.object(gsr, 'kms_capable', return_value=True):
                self.assertEqual(gsr.available(recorder, helper), (True, ''))


class Screens(unittest.TestCase):
    def setUp(self):
        self.monitors = gsr.parse_monitors(MONITORS)

    def test_monitors_read_from_hyprland(self):
        self.assertEqual([monitor['name'] for monitor in self.monitors], ['eDP-1', 'HDMI-A-1'])
        hdmi = gsr.find_monitor(self.monitors, 'HDMI-A-1')
        self.assertEqual((hdmi['x'], hdmi['y'], hdmi['width'], hdmi['height'], hdmi['pixels']), (-2566, 0, 2560, 1440, (2560, 1440)))
        self.assertEqual(gsr.focused_monitor(self.monitors)['name'], 'HDMI-A-1')
        self.assertIsNone(gsr.find_monitor(self.monitors, 'DP-3'))

    def test_scale_and_rotation_give_the_logical_size(self):
        monitors = gsr.parse_monitors(json.dumps([
            {'name': 'eDP-1', 'x': 0, 'y': 0, 'width': 2880, 'height': 1800, 'scale': 1.5, 'transform': 0},
            {'name': 'DP-1', 'x': 1920, 'y': 0, 'width': 2560, 'height': 1440, 'scale': 1, 'transform': 1}]))
        self.assertEqual((monitors[0]['width'], monitors[0]['height']), (1920, 1200))
        self.assertEqual((monitors[1]['width'], monitors[1]['height']), (1440, 2560))

    def test_disabled_and_malformed_monitors_are_left_out(self):
        monitors = gsr.parse_monitors(json.dumps([
            {'name': 'eDP-1', 'x': 0, 'y': 0, 'width': 1920, 'height': 1080, 'disabled': True},
            {'name': 'bad name', 'x': 0, 'y': 0, 'width': 1920, 'height': 1080},
            {'name': 'DP-1', 'x': '0', 'y': 0, 'width': 1920, 'height': 1080},
            {'name': 'DP-2', 'x': 0, 'y': 0, 'width': 0, 'height': 1080},
            {'name': 'DP-3', 'x': 0, 'y': 0, 'width': 1920, 'height': 1080, 'scale': 0},
            'junk', {'name': 'DP-4', 'x': 0, 'y': 0, 'width': 640, 'height': 480}]))
        self.assertEqual([monitor['name'] for monitor in monitors], ['DP-4'])
        self.assertEqual(gsr.parse_monitors('not json'), [])
        self.assertEqual(gsr.parse_monitors('{}'), [])

    def test_a_region_on_one_screen_and_one_on_two(self):
        on_hdmi = gsr.monitor_for_region(self.monitors, -2400, 100, 990, 662)
        self.assertEqual(on_hdmi['name'], 'HDMI-A-1')
        self.assertEqual(gsr.monitor_for_region(self.monitors, 100, 400, 800, 600)['name'], 'eDP-1')
        # The whole external screen, exactly.
        self.assertEqual(gsr.monitor_for_region(self.monitors, -2566, 0, 2560, 1440)['name'], 'HDMI-A-1')
        # Across the seam between them, and outside every screen.
        self.assertIsNone(gsr.monitor_for_region(self.monitors, -500, 500, 1000, 300))
        self.assertIsNone(gsr.monitor_for_region(self.monitors, -2566, 1300, 400, 300))
        self.assertIsNone(gsr.monitor_for_region([], 0, 0, 10, 10))

    def test_region_targets_take_negative_positions_as_gsr_parses_them(self):
        self.assertEqual(gsr.region_target(-2400, 100, 990, 662), '990x662+-2400+100')
        self.assertEqual(gsr.region_target(10, -5, 2, 2), '2x2+10+-5')

    def test_a_monitor_as_desktop_capture_records_its_geometry(self):
        self.assertEqual(gsr.monitor_geometry(gsr.find_monitor(self.monitors, 'HDMI-A-1')), '-2566,0 2560x1440')
        odd = gsr.parse_monitors(json.dumps([{'name': 'X', 'x': 0, 'y': 0, 'width': 1366, 'height': 769}]))[0]
        self.assertEqual(gsr.monitor_geometry(odd), '0,0 1366x768')

    def test_replay_bitrate_up_to_1080p_and_above(self):
        self.assertEqual(gsr.replay_kbps(gsr.find_monitor(self.monitors, 'eDP-1')), 15000)
        self.assertEqual(gsr.replay_kbps(gsr.find_monitor(self.monitors, 'HDMI-A-1')), 20000)


class Commands(unittest.TestCase):
    def test_audio_modes_become_one_track(self):
        self.assertEqual(gsr.audio_arguments('none'), [])
        self.assertEqual(gsr.audio_arguments('system'), ['-a', 'default_output'])
        self.assertEqual(gsr.audio_arguments('microphone'), ['-a', 'default_input'])
        self.assertEqual(gsr.audio_arguments('both'), ['-a', 'default_output|default_input'])
        self.assertEqual(gsr.audio_arguments('both', 'alsa_output.usb.monitor', 'alsa_input.usb'),
                         ['-a', 'device:alsa_output.usb.monitor|device:alsa_input.usb'])

    def test_a_recording(self):
        self.assertEqual(gsr.record_command('990x662+-2400+100', '/videos/recording.mp4', '/run/rec.sock',
                                            ['-a', 'default_output']),
                         ['/usr/bin/gpu-screen-recorder', '-w', '990x662+-2400+100', '-c', 'mp4', '-k', 'h264',
                          '-ac', 'aac', '-f', '60', '-q', 'very_high', '-cursor', 'yes', '-v', 'no',
                          '-ipc', '/run/rec.sock', '-a', 'default_output', '-o', '/videos/recording.mp4'])

    def test_a_replay_buffer(self):
        self.assertEqual(gsr.replay_command('eDP-1', '/videos/Replays', '/run/replay.sock', 30, 15000, []),
                         ['/usr/bin/gpu-screen-recorder', '-w', 'eDP-1', '-c', 'mp4', '-k', 'h264', '-ac', 'aac',
                          '-f', '60', '-bm', 'cbr', '-q', '15000', '-r', '30', '-replay-storage', 'ram',
                          '-cursor', 'yes', '-v', 'no', '-ipc', '/run/replay.sock', '-o', '/videos/Replays'])

    def test_exit_codes_in_words(self):
        self.assertEqual(gsr.exit_message(51), "The screen to record isn't connected.")
        self.assertEqual(gsr.exit_message(22), "The graphics driver couldn't be loaded for recording.")
        self.assertEqual(gsr.exit_message(7), 'GPU Screen Recorder stopped with an error.')
        self.assertEqual(gsr.exit_message(-9), 'GPU Screen Recorder was stopped by a signal.')
        self.assertEqual(gsr.exit_message(None), 'GPU Screen Recorder stopped unexpectedly.')

    def test_exit_2_with_sound_may_be_the_sound_device(self):
        # 6.1.3 exits 2 (unsupported) for a screen it can't record, and also when `-a default_output` or
        # `default_input` finds no default device in the sound server: with sound, the words name both.
        self.assertEqual(gsr.exit_message(2), "GPU Screen Recorder can't record this screen.")
        self.assertEqual(gsr.exit_message(2, sound=True),
                         "GPU Screen Recorder couldn't find the sound device to record, or can't record this screen.")
        self.assertEqual(gsr.exit_message(51, sound=True), "The screen to record isn't connected.")


class Server:
    """A control socket served by the test: answers each request with `answer(request)` after `delay` seconds
    (None: never; 'close': hangs up)."""

    def __init__(self, path, answer, delay=0.0):
        self.path, self.answer, self.delay, self.requests = path, answer, delay, []
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.bind(str(path))
        self.sock.listen(4)
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()

    def serve(self):
        while True:
            try:
                connection, _ = self.sock.accept()
            except OSError:
                return
            with connection:
                data = b''
                while b'\n' not in data:
                    chunk = connection.recv(4096)
                    if not chunk:
                        break
                    data += chunk
                if not data:
                    continue
                request = json.loads(data.split(b'\n')[0])
                self.requests.append(request)
                time.sleep(self.delay)
                reply = self.answer(request)
                if reply == 'close':
                    continue
                if reply is None:
                    time.sleep(5)
                    continue
                try:
                    connection.sendall(reply if isinstance(reply, bytes) else (json.dumps(reply) + '\n').encode())
                except OSError:
                    pass                        # the client gave up first

    def close(self):
        self.sock.shutdown(socket.SHUT_RDWR)
        self.sock.close()


class Socket(unittest.TestCase):
    def setUp(self):
        self.folder = Path(tempfile.mkdtemp(prefix='gsr-', dir=os.environ.get('TMPDIR', '/tmp')))
        self.addCleanup(lambda: subprocess.run(['rm', '-rf', str(self.folder)]))
        self.path = self.folder / 'gsr.sock'

    def serve(self, answer, delay=0.0):
        server = Server(self.path, answer, delay)
        self.addCleanup(server.close)
        return server

    def test_a_request_and_its_answer(self):
        server = self.serve(lambda request: {'id': request['id'], 'result': 'ok', 'data': '/videos/a.mp4'})
        self.assertEqual(gsr.request(self.path, 'save-replay', {'seconds': 30}), (True, '/videos/a.mp4'))
        self.assertEqual(server.requests, [{'id': 1, 'name': 'save-replay', 'data': {'seconds': 30}}])

    def test_no_data_leaves_the_field_out(self):
        server = self.serve(lambda request: {'id': request['id'], 'result': 'ok'})
        self.assertEqual(gsr.request(self.path, 'stop'), (True, None))
        self.assertEqual(server.requests, [{'id': 1, 'name': 'stop'}])
        gsr.request(self.path, 'set-paused', False)
        self.assertEqual(server.requests[1], {'id': 1, 'name': 'set-paused', 'data': False})

    def test_an_error_answer_is_an_answer(self):
        self.serve(lambda request: {'id': request['id'], 'result': 'error', 'data': 'pausing is not supported'})
        self.assertEqual(gsr.request(self.path, 'set-paused', False), (False, 'pausing is not supported'))

    def test_without_a_listener_it_waits_only_as_long_as_it_was_told(self):
        begun = time.monotonic()
        with self.assertRaises(gsr.IpcError):
            gsr.request(self.path, 'stop', timeout=5)
        self.assertLess(time.monotonic() - begun, 1)
        threading.Timer(0.3, lambda: self.serve(lambda request: {'id': 1, 'result': 'ok'})).start()
        self.assertEqual(gsr.request(self.path, 'stop', timeout=5, connect_patience=3), (True, None))

    def test_an_answer_that_comes_late_and_one_that_never_comes(self):
        self.serve(lambda request: {'id': 1, 'result': 'ok'}, delay=0.4)
        self.assertEqual(gsr.request(self.path, 'stop', timeout=3), (True, None))
        with self.assertRaises(gsr.IpcError):
            gsr.request(self.path, 'stop', timeout=0.2)

    def test_hanging_up_and_nonsense_are_no_answer(self):
        answers = iter(['close', b'not json\n', b'{"id": 2, "result": "ok"}\n', b'{"id": 1, "result": "maybe"}\n',
                        b'[1]\n'])
        self.serve(lambda request: next(answers))
        for _ in range(5):
            with self.assertRaises(gsr.IpcError):
                gsr.request(self.path, 'stop', timeout=2)

    def test_abort_gives_up_while_waiting(self):
        self.serve(lambda request: None)
        stop = threading.Event()
        threading.Timer(0.3, stop.set).start()
        begun = time.monotonic()
        with self.assertRaises(gsr.IpcError):
            gsr.request(self.path, 'stop', timeout=10, abort=stop.is_set)
        self.assertLess(time.monotonic() - begun, 2)


class Stopping(unittest.TestCase):
    """stop_recording against the fake recorder: the socket's stop first, signals to gsr's pid after."""

    def setUp(self):
        self.folder = Path(tempfile.mkdtemp(prefix='gsr-', dir=os.environ.get('TMPDIR', '/tmp')))
        self.addCleanup(lambda: subprocess.run(['rm', '-rf', str(self.folder)]))
        self.record = self.folder / 'gsr.jsonl'

    def start(self, plan):
        env = dict(os.environ, FAKE_GSR_RECORD=str(self.record), FAKE_GSR_PLAN=json.dumps([plan]),
                   FAKE_GSR_STARTUP='0.1')
        output = self.folder / 'out.mp4'
        process = subprocess.Popen([str(FAKE_GSR), '-w', 'HDMI-A-1', '-ipc', str(self.folder / 'rec.sock'), '-o', str(output)],
                                   env=env, start_new_session=True)
        self.addCleanup(lambda: process.poll() is None and process.kill())
        self.assertEqual(gsr.request(self.folder / 'rec.sock', 'set-paused', False, timeout=10, connect_patience=10),
                         (True, None))
        return process, output

    def events(self):
        return [json.loads(line) for line in self.record.read_text().splitlines()]

    def test_the_socket_stops_it_and_the_file_is_written(self):
        process, output = self.start('ok')
        self.assertEqual(gsr.stop_recording(process, self.folder / 'rec.sock'), (0, 'ipc'))
        self.assertTrue(output.stat().st_size > 0)
        self.assertNotIn('signal', [event['event'] for event in self.events()])

    def test_a_recorder_that_ignores_both_is_killed_by_its_pid(self):
        process, _ = self.start('stubborn')
        code, how = gsr.stop_recording(process, self.folder / 'rec.sock', ipc_timeout=0.5, grace=0.5)
        self.assertEqual((code, how), (-signal.SIGKILL, 'killed'))
        self.assertEqual([event['signal'] for event in self.events() if event['event'] == 'signal'], [signal.SIGINT])

    def test_signals_go_to_the_pid_never_the_group(self):
        process = mock.Mock(pid=4242)
        with mock.patch.object(gsr.os, 'kill') as kill, mock.patch.object(gsr.os, 'killpg') as killpg:
            gsr.signal_pid(process, signal.SIGINT)
        kill.assert_called_once_with(4242, signal.SIGINT)
        killpg.assert_not_called()


if __name__ == '__main__':
    unittest.main()
