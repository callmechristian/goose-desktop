"""desktop-webcam, the camera bubble's command line: what it starts and how (uwsm-app with the request in the
environment, never in argv), how it finds and ends its instance (exact config path, IPC by pid, SIGKILL), the
screen and place it picks (the recording's screen and region, else the focused screen), the phone camera it turns
on and off again, the settings it remembers, the status file the dock reads, the reports the bubble sends back and
its menu on the palette.

Nothing reaches the desktop: Quickshell, uwsm-app, hyprctl, notify-send and desktop-phone are stand-ins in a
temporary folder (tests/fixtures/webcam), every runtime, settings and sysfs path is a temporary one, the palette is a
socket served by this process, and the bubble "instances" are stand-in processes that this test ends by pid.

    PYTHONDONTWRITEBYTECODE=1 python3 -m unittest tests.test_desktop_webcam
"""
import contextlib
import fcntl
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'home/.local/bin/desktop-webcam'
FIXTURES = ROOT / 'tests/fixtures/webcam'
GOOSE_PICK = ROOT / 'home/.local/bin/goose-pick'
LUCIDE = ROOT / 'home/.local/lib/goose-style/lucide.py'


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


webcam = load('desktop_webcam_under_test', SCRIPT)
keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True
try:
    KIT = load('lucide_for_webcam', LUCIDE).CANONICAL
finally:
    sys.dont_write_bytecode = keep

FAKE_UWSM = '''#!/bin/sh
printf '%s\\n' "$*" >> "$FAKE_UWSM_LOG"
[ "$1" = "--" ] && shift
exec "$@"
'''
FAKE_HYPRCTL = '''#!/bin/sh
printf '%s\\n' "$*" >> "$FAKE_HYPRCTL_LOG"
[ -n "$FAKE_HYPRCTL_FAIL" ] && exit 1
cat "$FAKE_MONITORS"
'''
FAKE_NOTIFY = '''#!/bin/sh
printf '%s\\n' "$*" >> "$FAKE_NOTIFY_LOG"
'''
FAKE_FUZZEL = '''#!/bin/sh
echo "fuzzel was started" >> "$FAKE_NOTIFY_LOG"
exit 2
'''
MONITORS = [
    {'id': 0, 'name': 'eDP-1', 'description': 'BOE 0x0BCA', 'x': -6, 'y': 360, 'width': 1920, 'height': 1080,
     'scale': 1.0, 'transform': 0, 'focused': False, 'disabled': False},
    {'id': 1, 'name': 'HDMI-A-1', 'description': 'Dell Inc. DELL S2817Q', 'x': -2566, 'y': 0, 'width': 2560,
     'height': 1440, 'scale': 1.0, 'transform': 0, 'focused': True, 'disabled': False},
]
LAPTOP_CARD = 'USB2.0 HD UVC WebCam: USB2.0 HD'
STATUS_KEYS = {'version', 'visible', 'device', 'path', 'monitor', 'corner', 'size', 'error'}


class Palette:
    """The resident palette's socket: records each pick request and answers with the next scripted answer (a row
    index, or 'cancel'); a cancel once the script has run out."""

    def __init__(self, path, answers):
        self.path, self.answers, self.requests = path, list(answers), []
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(str(path))
        self.server.listen(8)
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()

    def serve(self):
        while True:
            try:
                connection, _ = self.server.accept()
            except OSError:
                return
            with connection, connection.makefile('rb') as stream:
                line = stream.readline()
                if not line:
                    continue
                self.requests.append(json.loads(line))
                answer = self.answers.pop(0) if self.answers else 'cancel'
                reply = {'cancel': True} if answer == 'cancel' else {'index': answer}
                connection.sendall(b'{"ack":true}\n' + json.dumps(reply).encode() + b'\n')

    def close(self):
        if self.server.fileno() < 0:
            return
        self.server.shutdown(socket.SHUT_RDWR)
        self.server.close()
        self.thread.join(5)
        os.unlink(self.path)


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix='webcam-'))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.bin = self.tmp / 'bin'
        self.bin.mkdir()
        for name, text in (('uwsm-app', FAKE_UWSM), ('hyprctl', FAKE_HYPRCTL), ('notify-send', FAKE_NOTIFY),
                           ('fuzzel', FAKE_FUZZEL)):
            (self.bin / name).write_text(text)
        shutil.copy(FIXTURES / 'fake_quickshell.py', self.bin / 'quickshell')
        shutil.copy(FIXTURES / 'fake_desktop_phone.py', self.bin / 'desktop-phone')
        for item in self.bin.iterdir():
            item.chmod(0o755)
        self.qs_state = self.tmp / 'qs'
        self.qs_state.mkdir()
        # The runtime folder, as /run/user/<uid> is: the phone's and the recorder's folders are theirs.
        self.run_root = self.tmp / 'run'
        for folder in (self.run_root, self.run_root / 'desktop-phone', self.run_root / 'desktop-capture'):
            folder.mkdir(mode=0o700)
        self.home = self.tmp / 'home'
        (self.home / '.config').mkdir(parents=True)
        self.config = self.tmp / 'lib/goose-camera-bubble/shell.qml'
        self.config.parent.mkdir(parents=True)
        self.config.write_text('// the bubble\n')
        self.sysfs = self.tmp / 'sys'
        self.sysfs.mkdir()
        self.drivers = self.tmp / 'drivers'
        (self.drivers / 'uvcvideo').mkdir(parents=True)
        self.video('video0', LAPTOP_CARD, 0, 'uvcvideo')
        self.video('video1', LAPTOP_CARD, 1, 'uvcvideo')
        self.video('video10', 'Phone camera', 0, None)
        self.monitors(MONITORS)
        runtime = self.run_root / 'desktop-webcam'
        self.patches = {}
        for name, value in (('RUNTIME_ROOT', self.run_root), ('RUNTIME', runtime), ('STATUS', runtime / 'status.json'),
                            ('INSTANCE', runtime / 'instance.json'), ('LOCK', runtime / 'lock'),
                            ('SETTINGS', self.home / '.config/xhr1s-desktop/webcam.json'), ('CONFIG', self.config),
                            ('GOOSE_PICK', GOOSE_PICK), ('DESKTOP_PHONE', self.bin / 'desktop-phone'),
                            ('PHONE_STATUS', self.run_root / 'desktop-phone/status.json'),
                            ('CAPTURE', self.run_root / 'desktop-capture'), ('QUICKSHELL', str(self.bin / 'quickshell')),
                            ('UWSM_APP', str(self.bin / 'uwsm-app')), ('HYPRCTL', str(self.bin / 'hyprctl')),
                            ('NOTIFY_SEND', str(self.bin / 'notify-send')), ('SYSFS_VIDEO', self.sysfs),
                            ('PHONE_NODE', str(self.tmp / 'no-such-node')), ('CAMERA_SECONDS', 1.0),
                            ('HIDE_FADE', 0), ('POLL', 0.05), ('LOCK_SECONDS', 2)):
            patcher = mock.patch.object(webcam, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
            self.patches[name] = ['path', str(value)] if isinstance(value, Path) else ['value', value]
        # The palette's socket in a short folder of its own: AF_UNIX paths stop at 108 bytes, whatever TMPDIR says.
        sockets = Path(tempfile.mkdtemp(prefix='wc-pal-', dir='/tmp'))
        self.addCleanup(shutil.rmtree, sockets, True)
        self.socket = sockets / 'pal.sock'
        self.palette = None
        self.addCleanup(lambda: self.palette and self.palette.close())
        environment = mock.patch.dict(os.environ, {
            'XDG_RUNTIME_DIR': str(self.run_root), 'HOME': str(self.home), 'FAKE_QS_STATE': str(self.qs_state),
            'FAKE_UWSM_LOG': str(self.tmp / 'uwsm.log'), 'FAKE_HYPRCTL_LOG': str(self.tmp / 'hyprctl.log'),
            'FAKE_MONITORS': str(self.tmp / 'monitors.json'), 'FAKE_NOTIFY_LOG': str(self.tmp / 'notify.log'),
            'FAKE_PHONE_LOG': str(self.tmp / 'phone.log'), 'FAKE_PHONE_STATUS': str(self.run_root / 'desktop-phone/status.json'),
            'GOOSE_PICK_SOCKET': str(self.socket), 'GOOSE_PICK_FUZZEL': str(self.bin / 'fuzzel')})
        environment.start()
        self.addCleanup(environment.stop)
        for name in ('WAYLAND_DISPLAY', 'DISPLAY', 'HYPRLAND_INSTANCE_SIGNATURE', 'DBUS_SESSION_BUS_ADDRESS',
                     'FAKE_QS_BEHAVIOUR', 'FAKE_QS_LATE', 'FAKE_PHONE_BEHAVIOUR', 'FAKE_PHONE_FACING', 'FAKE_HYPRCTL_FAIL'):
            os.environ.pop(name, None)
        webcam.CHILDREN.clear()
        webcam.locked.depth = 0
        self.addCleanup(self.end_instances)

    # ---- the stand-ins

    def video(self, node, card, index, driver):
        folder = self.sysfs / node
        folder.mkdir()
        (folder / 'name').write_text(card + '\n')
        (folder / 'index').write_text('%d\n' % index)
        if driver:
            (folder / 'device').mkdir()
            (folder / 'device/driver').symlink_to(self.drivers / driver)

    def monitors(self, value):
        (self.tmp / 'monitors.json').write_text(json.dumps(value))

    def registry(self):
        path = self.qs_state / 'instances.json'
        return json.loads(path.read_text()) if path.exists() else {}

    def live(self):
        """The stand-in instances that still run, by pid."""
        return {int(pid): item for pid, item in self.registry().items() if webcam.alive(int(pid))}

    def end_instances(self):
        # Only the stand-in instances this test started (a check lists the runner's own pid on purpose).
        for child in webcam.CHILDREN.values():
            if child.poll() is None:
                child.kill()
            with contextlib.suppress(subprocess.TimeoutExpired):
                child.wait(timeout=5)

    def calls(self, function=None):
        path = self.qs_state / 'calls.jsonl'
        entries = [json.loads(line)['argv'] for line in path.read_text().splitlines()] if path.exists() else []
        ipc = [argv[argv.index('--') + 1:] for argv in entries if argv[:1] == ['ipc']]
        return [call for call in ipc if function is None or call[0] == function]

    def lines(self, name):
        path = self.tmp / name
        return path.read_text().splitlines() if path.exists() else []

    def status(self):
        return json.loads(webcam.STATUS.read_text())

    def main(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                code = webcam.main(list(argv))
            except SystemExit as exit:
                code = exit.code
        return code, out.getvalue(), err.getvalue()

    def ok(self, *argv):
        code, out, err = self.main(*argv)
        self.assertEqual((code, err), (0, ''), out)
        return out

    def capture(self, geometry=None, monitor=None, phase='recording', worker=None, run_id='a' * 32, mode=None):
        """desktop-capture's status and journal: the base's shape, or with `mode` the GPU Screen Recorder one, whose
        status and journal both name the screen (`monitor`) that holds the recording, a region's too."""
        status = {'recording': phase in ('starting', 'recording'), 'started_at': time.time(), 'audio': 'none',
                  'phase': phase, 'run_id': run_id, 'output': '/home/xhr1s/Videos/Recordings/recording-x.mp4',
                  'worker_pid': worker if worker is not None else os.getpid(), 'updated_at': time.time(), 'error': None}
        journal = {'run_id': run_id, 'config': {'version': 1, 'audio': 'none', 'system_source': 'default',
                                                 'microphone_source': 'default'},
                   'geometry': geometry, 'output': status['output'], 'started_at': status['started_at']}
        if mode:
            target = monitor if mode == 'screen' else 'region'
            status.update(engine='gsr', mode=mode, monitor=monitor, fallback=None)
            journal.update(engine='gsr', mode=mode, target=target, monitor=monitor, modules=[], intents=[], phase='queued')
        elif monitor:
            journal['monitor'] = monitor
        if geometry is None:
            journal.pop('geometry')
        for name, value in (('status.json', status), (run_id + '.json', journal)):
            path = self.run_root / 'desktop-capture' / name
            fd = os.open(path, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
            with os.fdopen(fd, 'w') as out:
                json.dump(value, out)


class ShowAndHideTest(Case):
    def test_on_starts_the_bubble_through_uwsm_app_with_its_request_in_the_environment(self):
        self.ok('on')
        # The launch's argv is fixed: nothing it shows goes through uwsm's logged argv.
        self.assertEqual(self.lines('uwsm.log'), ['-- %s --no-duplicate --path %s' % (webcam.QUICKSHELL, self.config)])
        (pid, item), = self.live().items()
        request = json.loads(item['env_request'])
        self.assertRegex(request.pop('token'), r'^[0-9a-f]{32}$')
        self.assertEqual(request, {'version': 1, 'kind': 'laptop', 'device': '/dev/video0', 'label': LAPTOP_CARD,
                                   'mirror': True, 'monitor': 'HDMI-A-1', 'corner': 'bl', 'size': 'm', 'area': None})
        self.assertEqual(item['test_env'], {}, 'no test switch reaches a bubble the CLI starts')
        self.assertEqual(self.status(), {'version': 1, 'visible': True, 'device': 'laptop', 'path': '/dev/video0',
                                         'monitor': 'HDMI-A-1', 'corner': 'bl', 'size': 'm', 'error': None})
        self.assertEqual(stat.S_IMODE(webcam.STATUS.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(webcam.RUNTIME.stat().st_mode), 0o700)
        self.assertEqual(self.lines('notify.log'), [])
        self.assertEqual(json.loads(webcam.INSTANCE.read_text())['token'], json.loads(item['env_request'])['token'])
        self.assertFalse(webcam.SETTINGS.exists(), 'showing with the defaults writes no settings')

    def test_on_while_it_shows_moves_it_without_a_restart(self):
        self.ok('on')
        (pid, _), = self.live().items()
        self.ok('on', '--corner', 'tl', '--size', 'l')
        self.assertEqual(list(self.live()), [pid], 'the same instance: the camera never blinks')
        moved = json.loads(self.calls('configure')[-1][1])
        self.assertEqual((moved['corner'], moved['size'], moved['monitor']), ('tl', 'l', 'HDMI-A-1'))
        self.assertEqual(len(self.lines('uwsm.log')), 1)
        self.assertEqual((self.status()['corner'], self.status()['size']), ('tl', 'l'))
        self.assertEqual(json.loads(webcam.SETTINGS.read_text()), {'version': 1, 'device': 'laptop', 'corner': 'tl', 'size': 'l'})
        self.assertEqual(stat.S_IMODE(webcam.SETTINGS.stat().st_mode), 0o600)

    def test_off_fades_it_then_ends_the_instance_by_pid(self):
        self.ok('on')
        (pid, _), = self.live().items()
        self.ok('off')
        self.assertEqual(self.calls('hide'), [['hide']], 'asked to fade out first')
        self.assertFalse(webcam.alive(pid))
        self.assertEqual(self.status(), {'version': 1, 'visible': False, 'device': 'laptop', 'path': '/dev/video0',
                                         'monitor': 'HDMI-A-1', 'corner': 'bl', 'size': 'm', 'error': None})
        self.assertFalse(webcam.INSTANCE.exists())
        self.ok('off')                       # nothing shows: still fine
        self.assertFalse(self.status()['visible'])

    def test_toggle_shows_then_hides(self):
        self.ok('toggle')
        self.assertTrue(self.status()['visible'])
        self.assertEqual(len(self.live()), 1)
        self.ok('toggle')
        self.assertFalse(self.status()['visible'])
        self.assertEqual(self.live(), {})

    def test_a_bubble_that_shows_its_error_pill_is_shown_again_by_toggle(self):
        os.environ['FAKE_QS_BEHAVIOUR'] = 'error:busy'
        code, _, err = self.main('on')
        self.assertEqual(code, 1)
        os.environ['FAKE_QS_BEHAVIOUR'] = 'active'
        old = list(self.live())
        self.ok('toggle')
        self.assertTrue(self.status()['visible'])
        self.assertTrue(all(not webcam.alive(pid) for pid in old), 'the instance with the pill was replaced')

    def test_another_camera_restarts_the_bubble(self):
        self.ok('on')
        (old, _), = self.live().items()
        self.ok('on', '--device', 'phone')
        self.assertFalse(webcam.alive(old))
        (pid, item), = self.live().items()
        request = json.loads(item['env_request'])
        self.assertEqual((request['kind'], request['device'], request['label'], request['mirror']),
                         ('phone', '/dev/video10', 'Phone camera', True))
        self.assertEqual([json.loads(line) for line in self.lines('phone.log')], [['camera', 'on', '--wait', '15']])
        self.assertEqual((self.status()['device'], self.status()['path']), ('phone', '/dev/video10'))
        self.assertEqual(json.loads(webcam.SETTINGS.read_text())['device'], 'phone')

    def test_a_back_camera_is_not_mirrored(self):
        os.environ['FAKE_PHONE_FACING'] = 'back'
        self.ok('on', '--device', 'phone')
        (_, item), = self.live().items()
        self.assertIs(json.loads(item['env_request'])['mirror'], False)

    def test_the_bubble_gets_its_request_over_ipc_when_the_environment_did_not_reach_it(self):
        os.environ['FAKE_QS_BEHAVIOUR'] = 'noenv'      # it ignores GOOSE_CAMERA_BUBBLE, as a service-type launch would lose it
        self.ok('on')
        (_, item), = self.live().items()
        self.assertEqual(item['state']['token'], json.loads(item['env_request'])['token'], 'configured over IPC')
        sent = json.loads(self.calls('configure')[0][1])
        self.assertEqual((sent['kind'], sent['device'], sent['monitor']), ('laptop', '/dev/video0', 'HDMI-A-1'))
        self.assertTrue(self.status()['visible'])

    def test_a_bubble_still_loading_its_config_is_asked_again(self):
        os.environ.update(FAKE_QS_BEHAVIOUR='noenv', FAKE_QS_LATE='3')
        self.ok('on')
        (_, item), = self.live().items()
        self.assertEqual(item['state']['phase'], 'active')
        self.assertEqual(len(self.calls('configure')), 1, 'configured once, after it answered')
        self.assertTrue(self.status()['visible'])

    def test_a_camera_still_opening_counts_as_shown(self):
        os.environ['FAKE_QS_BEHAVIOUR'] = 'starting'
        started = time.monotonic()
        self.ok('on')
        self.assertTrue(self.status()['visible'])
        # CAMERA_SECONDS (patched to 1 s here) is the time it waits for the camera, not a value bound at import.
        self.assertLess(time.monotonic() - started, webcam.CAMERA_SECONDS + 2.5)

    def test_a_bubble_that_does_not_start(self):
        os.environ['FAKE_QS_BEHAVIOUR'] = 'exit'
        code, _, err = self.main('on')
        self.assertEqual(code, 1)
        self.assertIn("The camera bubble didn't start.", err)
        self.assertEqual(self.lines('notify.log')[-1].split(' -- ')[-1], "Camera bubble The camera bubble didn't start.")
        self.assertEqual((self.status()['visible'], self.status()['error']), (False, "The camera bubble didn't start."))
        self.assertFalse(webcam.INSTANCE.exists())

    def test_a_bubble_that_ends_before_its_camera_runs_did_not_start(self):
        # It registered and answered, then died: a crash in the camera or GPU stack, or a config that didn't load.
        os.environ['FAKE_QS_BEHAVIOUR'] = 'crash'
        code, _, err = self.main('on', '--device', 'phone')
        self.assertEqual(code, 1)
        self.assertIn(webcam.NOT_STARTED, err)
        self.assertEqual(self.lines('notify.log')[-1].split(' -- ')[-1], 'Camera bubble ' + webcam.NOT_STARTED)
        self.assertEqual((self.status()['visible'], self.status()['error']), (False, webcam.NOT_STARTED))
        self.assertFalse(webcam.INSTANCE.exists())
        self.assertEqual(self.live(), {})
        self.assertEqual([json.loads(line) for line in self.lines('phone.log')],
                         [['camera', 'on', '--wait', '15'], ['camera', 'off']], 'the phone camera it turned on is off again')
        self.assertFalse(webcam.SETTINGS.exists(), 'a camera that never showed is not remembered')

    def test_a_launch_that_outlasts_the_registration_time_is_ended(self):
        # uwsm-app can wait on its daemon for 15 s: a bubble turning up after the error would show with nothing
        # answering for it. (REGISTER_SECONDS, patched, is the time it gets.)
        (self.bin / 'uwsm-app').write_text(FAKE_UWSM.replace('[ "$1" = "--" ] && shift', '[ "$1" = "--" ] && shift\nsleep 1.5'))
        with mock.patch.object(webcam, 'REGISTER_SECONDS', 0.4):
            code, _, err = self.main('on')
        self.assertEqual(code, 1)
        self.assertIn(webcam.NOT_STARTED, err)
        (child,) = webcam.CHILDREN.values()
        self.assertIsNotNone(child.poll(), 'the launch was ended (its whole group) and reaped')
        time.sleep(1.6)
        self.assertEqual(self.registry(), {}, 'no bubble turned up later')
        self.assertFalse(webcam.INSTANCE.exists())
        self.assertEqual((self.status()['visible'], self.status()['error']), (False, webcam.NOT_STARTED))

    def test_a_listing_that_fails_is_never_taken_for_no_bubble(self):
        self.assertEqual(webcam.instances(), [], 'Quickshell\'s "No running instances." is none')
        self.ok('on', '--device', 'phone')
        (pid, item), = self.live().items()
        token = json.loads(item['env_request'])['token']
        (self.qs_state / 'list-fails').write_text('')
        self.assertIsNone(webcam.instances())
        for argv in (('off',), ('toggle',), ('on', '--corner', 'tr'), ('_follow', token)):
            with self.subTest(argv=argv):
                code, _, err = self.main(*argv)
                self.assertEqual(code, 1)
                self.assertIn("Couldn't check the camera bubble. Try again.", err)
        state = json.loads(self.ok('status', '--json'))
        self.assertEqual((state['visible'], state['device'], state['error']), (True, 'phone', None), 'status leaves it be')
        self.assertTrue(webcam.alive(pid), 'the bubble (and its camera) still runs')
        self.assertEqual(json.loads(webcam.INSTANCE.read_text())['token'], token)
        self.assertNotIn(['camera', 'off'], [json.loads(line) for line in self.lines('phone.log')])
        self.assertEqual(webcam.load_settings()['corner'], 'bl', 'a change that failed is not remembered')
        (self.qs_state / 'list-fails').unlink()
        self.ok('off')
        self.assertFalse(webcam.alive(pid))
        self.assertEqual([json.loads(line) for line in self.lines('phone.log')][-1], ['camera', 'off'])

    def test_failure_notices_show_while_presenting(self):
        folder = self.run_root / 'desktop-presentation'
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        status = folder / 'status.json'
        webcam.notify('Plain.')
        self.assertEqual(self.lines('notify.log')[-1], '--app-name=Camera bubble --hint=string:x-canonical-private-synchronous:desktop-webcam --expire-time=6000 -- Camera bubble Plain.')
        for text in ('{"active": false}', 'not json'):
            status.write_text(text)
            status.chmod(0o600)
            webcam.notify('Idle.')
            self.assertIn('--app-name=Camera bubble', self.lines('notify.log')[-1])
        status.write_text('{"active": true}')
        status.chmod(0o600)
        webcam.notify('Fixed words.')
        line = self.lines('notify.log')[-1]
        self.assertTrue(line.startswith('--app-name=Presenting --category=goose.presenting '), line)
        self.assertTrue(line.endswith('-- Camera bubble Fixed words.'), line)

    def test_a_camera_that_cannot_start_leaves_the_bubble_that_shows(self):
        self.ok('on')
        (pid, _), = self.live().items()
        before = self.status()
        os.environ['FAKE_PHONE_BEHAVIOUR'] = 'unreachable'
        code, _, err = self.main('on', '--device', 'phone')
        self.assertEqual(code, 1)
        message = "Your phone isn't connected, so its camera can't start."
        self.assertIn(message, err)
        self.assertEqual(self.lines('notify.log')[-1].split(' -- ', 1)[1], 'Camera bubble ' + message)
        self.assertEqual(list(self.live()), [pid], 'the laptop bubble still shows')
        self.assertEqual(self.status(), before)
        self.assertFalse(webcam.SETTINGS.exists(), 'the laptop camera stays the one Super+Alt+W shows')
        self.ok('off')

    def test_a_showing_that_fails_remembers_nothing(self):
        os.environ['FAKE_PHONE_BEHAVIOUR'] = 'unreachable'
        self.assertEqual(self.main('on', '--device', 'phone', '--corner', 'tr')[0], 1)
        self.assertEqual((self.status()['visible'], self.status()['device']), (False, 'phone'), 'the status tells what failed')
        self.assertFalse(webcam.SETTINGS.exists())
        del os.environ['FAKE_PHONE_BEHAVIOUR']
        os.environ['FAKE_QS_BEHAVIOUR'] = 'error:busy'           # the camera fails: its pill
        self.assertEqual(self.main('on', '--size', 'l')[0], 1)
        self.assertFalse(webcam.SETTINGS.exists())
        os.environ['FAKE_QS_BEHAVIOUR'] = 'active'
        self.ok('on', '--size', 'l')
        self.assertEqual(json.loads(webcam.SETTINGS.read_text()), {'version': 1, 'device': 'laptop', 'corner': 'bl', 'size': 'l'})

    def test_a_camera_error_the_bubble_shows_is_not_notified_again(self):
        os.environ['FAKE_QS_BEHAVIOUR'] = 'error:busy'
        code, _, err = self.main('on')
        self.assertEqual(code, 1)
        self.assertIn('The camera is in use by another app.', err)
        self.assertEqual(self.lines('notify.log'), [], 'its pill already says so')
        self.assertEqual((self.status()['visible'], self.status()['error']), (False, 'The camera is in use by another app.'))
        self.assertEqual(len(self.live()), 1, 'the pill stays until the bubble reports')

    def test_no_laptop_camera(self):
        for node in ('video0', 'video1'):
            shutil.rmtree(self.sysfs / node)
        code, _, err = self.main('on')
        self.assertEqual(code, 1)
        self.assertIn('No camera was found.', err)
        self.assertEqual(len(self.lines('notify.log')), 1)
        self.assertEqual(self.status()['error'], 'No camera was found.')
        self.assertEqual(self.lines('uwsm.log'), [])

    def test_a_listed_process_that_is_not_the_bubble_is_never_killed(self):
        # A stale registration whose pid is now another program (this test runner).
        (self.qs_state / 'instances.json').write_text(json.dumps({str(os.getpid()): {
            'config_path': str(self.config), 'behaviour': 'active', 'state': {'phase': 'active', 'token': ''}}}))
        self.assertEqual(webcam.instances(), [])
        webcam.end(os.getpid())          # refuses: still here to tell
        self.ok('off')

    def test_one_change_at_a_time(self):
        webcam.runtime()
        fd = os.open(webcam.LOCK, os.O_CREAT | os.O_RDWR, 0o600)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            with mock.patch.object(webcam, 'LOCK_SECONDS', 0.2):
                code, _, err = self.main('on')
        finally:
            os.close(fd)
        self.assertEqual(code, 1)
        self.assertIn('busy with another change', err)
        self.assertEqual(self.live(), {})


class PhoneCameraTest(Case):
    def test_the_phone_camera_goes_off_with_the_bubble_that_turned_it_on(self):
        self.ok('on', '--device', 'phone')
        self.ok('off')
        self.assertEqual([json.loads(line) for line in self.lines('phone.log')],
                         [['camera', 'on', '--wait', '15'], ['camera', 'off']])

    def test_a_phone_camera_that_was_on_already_stays_on(self):
        subprocess.run([str(self.bin / 'desktop-phone'), 'camera', 'on', '--wait', '15'], check=True)
        self.ok('on', '--device', 'phone')
        self.ok('off')
        self.assertNotIn(['camera', 'off'], [json.loads(line) for line in self.lines('phone.log')])

    def test_a_phone_camera_another_app_reads_stays_on(self):
        self.ok('on', '--device', 'phone')
        with mock.patch.object(webcam, 'readers', return_value=[4242]):
            self.ok('off')
        self.assertNotIn(['camera', 'off'], [json.loads(line) for line in self.lines('phone.log')])

    def test_switching_back_to_the_laptop_camera_turns_the_phone_camera_off(self):
        self.ok('on', '--device', 'phone')
        self.ok('on', '--device', 'laptop')
        self.assertEqual([json.loads(line) for line in self.lines('phone.log')][-1], ['camera', 'off'])
        (_, item), = self.live().items()
        self.assertEqual(json.loads(item['env_request'])['kind'], 'laptop')

    def test_a_restarted_phone_bubble_keeps_its_claim(self):
        self.ok('on', '--device', 'phone')
        for pid in list(self.live()):
            os.kill(pid, signal.SIGKILL)         # the instance died (a crash)
        self.ok('on', '--device', 'phone')
        self.ok('off')
        self.assertEqual([json.loads(line) for line in self.lines('phone.log')][-1], ['camera', 'off'])

    def test_why_the_phone_camera_cannot_start(self):
        cases = [
            ('fail', "Your phone camera didn't start."),
            ('unreachable', "Your phone isn't connected, so its camera can't start."),
        ]
        for behaviour, message in cases:
            with self.subTest(behaviour=behaviour):
                os.environ['FAKE_PHONE_BEHAVIOUR'] = behaviour
                code, _, err = self.main('on', '--device', 'phone')
                self.assertEqual(code, 1)
                self.assertIn(message, err)
                self.assertEqual(self.lines('notify.log')[-1].split(' -- ', 1)[1], 'Camera bubble ' + message)
                self.assertEqual((self.status()['visible'], self.status()['error'], self.status()['device']),
                                 (False, message, 'phone'))
                self.assertEqual(self.live(), {})
        os.environ.pop('FAKE_PHONE_BEHAVIOUR')
        shutil.rmtree(self.sysfs / 'video10')
        code, _, err = self.main('on', '--device', 'phone')
        self.assertIn('The phone camera device is missing.', err)
        (self.bin / 'desktop-phone').unlink()
        code, _, err = self.main('on', '--device', 'phone')
        self.assertEqual(code, 1)
        self.assertIn("The phone tools aren't installed", err)

    def test_readers_are_the_apps_that_have_the_device_open_except_its_producer(self):
        device = self.tmp / 'video10'
        device.write_text('')
        holders = []
        for name in ('reader', 'scrcpy'):
            program = self.bin / name
            program.write_text('#!/usr/bin/python3 -I\nimport sys, time\nf = open(sys.argv[1])\nprint("ready", flush=True)\ntime.sleep(60)\n')
            program.chmod(0o755)
            holder = subprocess.Popen([str(program), str(device)], stdout=subprocess.PIPE, text=True)
            self.addCleanup(holder.stdout.close)
            self.addCleanup(holder.wait)
            self.addCleanup(holder.kill)
            self.assertEqual(holder.stdout.readline().strip(), 'ready')
            holders.append(holder)
        self.assertEqual(webcam.readers(str(device)), [holders[0].pid], 'the producer (scrcpy) is not a reader')
        holders[0].kill()
        holders[0].wait()
        self.assertEqual(webcam.readers(str(device)), [])


class PlaceTest(Case):
    def placed(self, *argv):
        self.ok('on', *argv)
        (_, item), = self.live().items()
        request = json.loads(item['env_request'])
        return request['monitor'], request['area']

    def test_the_focused_screen_without_a_recording(self):
        self.assertEqual(self.placed(), ('HDMI-A-1', None))

    def test_the_recorded_region_on_its_screen(self):
        self.capture('-6,400 1200x700')
        self.assertEqual(self.placed(), ('eDP-1', [0, 40, 1200, 700]))

    def test_a_region_over_two_screens_goes_to_the_larger_part(self):
        self.capture('-1000,500 1300x400')     # 994 px on HDMI-A-1 (x < -6), 306 px on eDP-1
        self.assertEqual(webcam.recording_target(webcam.monitors()), ('HDMI-A-1', [1566, 500, 994, 400]))

    def test_a_whole_screen_recording_has_no_region(self):
        self.capture('-2566,0 2560x1440')
        self.assertEqual(webcam.recording_target(webcam.monitors()), ('HDMI-A-1', None))
        self.capture(monitor='eDP-1')
        self.assertEqual(webcam.recording_target(webcam.monitors()), ('eDP-1', None))

    def test_the_gpu_recorder_names_a_region_s_screen_and_the_region_still_counts(self):
        # desktop-capture with GPU Screen Recorder writes mode and monitor: a region's screen as well.
        screens = webcam.monitors()
        self.capture('-2000,300 1200x700', mode='region', monitor='HDMI-A-1')
        self.assertEqual(webcam.recording_target(screens), ('HDMI-A-1', [566, 300, 1200, 700]))
        self.assertEqual(self.placed(), ('HDMI-A-1', [566, 300, 1200, 700]))

    def test_the_gpu_recorder_s_screen_recordings_are_the_whole_screen(self):
        screens = webcam.monitors()
        self.capture('-2566,0 2560x1440', mode='screen', monitor='HDMI-A-1')
        self.assertEqual(webcam.recording_target(screens), ('HDMI-A-1', None))
        # Its rectangle may round below the screen's (odd sizes at a fractional scale): still all of it.
        self.capture('-6,360 1918x1080', mode='screen', monitor='eDP-1')
        self.assertEqual(webcam.recording_target(screens), ('eDP-1', None))
        # A named screen and no rectangle to go by: that screen.
        self.capture(None, mode='region', monitor='eDP-1')
        self.assertEqual(webcam.recording_target(screens), ('eDP-1', None))
        # A region over two screens has no screen of its own: the larger part, as before.
        self.capture('-1000,500 1300x400', mode='region', monitor=None)
        self.assertEqual(webcam.recording_target(screens), ('HDMI-A-1', [1566, 500, 994, 400]))

    def test_a_region_recording_that_starts_later_takes_the_bubble_into_its_region(self):
        self.ok('on')
        (pid, item), = self.live().items()
        token = json.loads(item['env_request'])['token']
        self.capture('-2000,300 1200x700', mode='region', monitor='HDMI-A-1')
        self.assertEqual(self.main('_follow', token), (0, '', ''))
        moved = json.loads(self.calls('configure')[-1][1])
        self.assertEqual((moved['monitor'], moved['area']), ('HDMI-A-1', [566, 300, 1200, 700]))
        self.assertEqual(json.loads(webcam.INSTANCE.read_text())['area'], [566, 300, 1200, 700])
        self.assertEqual(list(self.live()), [pid])

    def test_no_recording_to_follow(self):
        screens = webcam.monitors()
        for kwargs in ({'geometry': '-6,400 1200x700', 'phase': 'finished'},
                       {'geometry': '-6,400 1200x700', 'worker': 999999999},
                       {'geometry': '-6,400 1200x700', 'run_id': 'not-a-run'},
                       {'geometry': 'junk'},
                       {'geometry': '9000,9000 10x10'}):
            with self.subTest(**kwargs):
                self.capture(**kwargs)
                self.assertIsNone(webcam.recording_target(screens))
        # A status another user (or a link) could have planted is not read.
        os.chmod(self.run_root / 'desktop-capture/status.json', 0o644)
        self.capture('-6,400 1200x700')
        os.chmod(self.run_root / 'desktop-capture/status.json', 0o644)
        self.assertIsNone(webcam.recording_target(screens))

    def test_a_screen_asked_for_wins_for_this_showing_only(self):
        self.capture('-6,400 1200x700')
        self.assertEqual(self.placed('--monitor', 'HDMI-A-1'), ('HDMI-A-1', None))
        self.assertFalse(webcam.SETTINGS.exists())
        code, _, err = self.main('on', '--monitor', 'DP-9')
        self.assertEqual(code, 1)
        self.assertIn('There is no screen called DP-9.', err)

    def test_screens_in_logical_pixels(self):
        self.monitors([dict(MONITORS[1], scale=2.0, transform=1),
                       dict(MONITORS[0], name='DP-2', disabled=True),
                       {'name': 'junk'}, 'junk', dict(MONITORS[0], description='Panel\x07 name')])
        self.assertEqual(webcam.monitors(), [
            {'name': 'HDMI-A-1', 'x': -2566, 'y': 0, 'w': 720, 'h': 1280, 'focused': True, 'description': 'Dell Inc. DELL S2817Q'},
            {'name': 'eDP-1', 'x': -6, 'y': 360, 'w': 1920, 'h': 1080, 'focused': False, 'description': 'Panel  name'}])
        self.monitors([dict(MONITORS[0], focused=False)])
        self.assertEqual(webcam.target(webcam.monitors()), ('eDP-1', None), 'no focused screen: the first')
        os.environ['FAKE_HYPRCTL_FAIL'] = '1'
        code, _, err = self.main('on')
        self.assertIn("Couldn't read the screens.", err)

    def test_a_recording_that_starts_later_moves_the_bubble_there(self):
        self.ok('on')
        (pid, item), = self.live().items()
        token = json.loads(item['env_request'])['token']
        self.capture('-6,400 1200x700')
        self.assertEqual(self.main('_follow', token), (0, '', ''))
        moved = json.loads(self.calls('configure')[-1][1])
        self.assertEqual((moved['monitor'], moved['area'], moved['token']), ('eDP-1', [0, 40, 1200, 700], token))
        self.assertEqual(list(self.live()), [pid])
        self.assertEqual(self.status()['monitor'], 'eDP-1')
        self.assertEqual(json.loads(webcam.INSTANCE.read_text())['area'], [0, 40, 1200, 700])
        # Another bubble's token (one that was replaced) moves nothing.
        before = len(self.calls('configure'))
        self.assertEqual(self.main('_follow', 'b' * 32)[0], 0)
        self.assertEqual(len(self.calls('configure')), before)
        self.assertEqual(self.main('_follow', 'junk')[0], 2)


class ReportTest(Case):
    def token(self):
        (_, item), = self.live().items()
        return json.loads(item['env_request'])['token']

    def test_a_report_ends_the_bubble_and_says_why(self):
        self.ok('on', '--device', 'phone')
        token = self.token()
        self.assertEqual(self.main('_report', 'missing', token), (0, '', ''))
        self.assertEqual(self.live(), {})
        self.assertEqual((self.status()['visible'], self.status()['error']), (False, "Your phone camera isn't on."))
        self.assertEqual([json.loads(line) for line in self.lines('phone.log')][-1], ['camera', 'off'])
        self.assertEqual(self.lines('notify.log'), [], 'the pill said it')

    def test_each_code_in_words(self):
        for code, message in (('busy', 'The camera is in use by another app.'), ('failed', "The camera didn't start."),
                              ('stalled', "The camera isn't sending a picture."),
                              ('lost', 'The camera stopped sending a picture.'),
                              ('screen', 'The screen with the camera bubble was disconnected.'),
                              ('missing', 'No camera was found.')):
            with self.subTest(code=code):
                self.ok('on')
                self.assertEqual(self.main('_report', code, self.token())[0], 0)
                self.assertEqual(self.status()['error'], message)

    def test_a_late_report_from_a_replaced_bubble_changes_nothing(self):
        self.ok('on')
        old = self.token()
        self.ok('on', '--device', 'phone')
        self.assertEqual(self.main('_report', 'busy', old)[0], 0)
        self.assertEqual(len(self.live()), 1)
        self.assertEqual((self.status()['visible'], self.status()['error']), (True, None))

    def test_bad_reports(self):
        self.ok('on')
        for argv in (('_report', 'bogus', self.token()), ('_report', 'busy', 'nope'), ('_report', 'busy'), ('_follow',)):
            with self.subTest(argv=argv):
                self.assertEqual(self.main(*argv)[0], 2)
        self.assertTrue(self.status()['visible'])


class WatchTest(Case):
    """`_watch PID TOKEN`, which the bubble starts as it starts: an end nobody asked for turns the camera bubble off.
    Each watcher runs as a process of its own with this test's paths (tests/fixtures/webcam/run_patched.py), as it
    does in the session: the camera bubble's lock is per process."""

    def watcher(self, pid, token):
        process = subprocess.Popen([sys.executable, '-I', '-B', str(FIXTURES / 'run_patched.py'), str(SCRIPT),
                                    json.dumps(self.patches), '_watch', str(pid), token],
                                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        self.addCleanup(self.stop, process)
        return process

    def stop(self, process):
        if process.poll() is None:
            process.kill()
        process.communicate()

    def finished(self, process, seconds=10):
        try:
            _, err = process.communicate(timeout=seconds)
        except subprocess.TimeoutExpired:
            self.fail('the watcher is still waiting')
        self.assertEqual(err, '')
        return process.returncode

    def waiting(self, process):
        time.sleep(0.5)
        return process.poll() is None

    def showing_bubble(self, *argv):
        self.ok('on', *argv)
        (pid, item), = self.live().items()
        return pid, json.loads(item['env_request'])['token']

    def test_a_bubble_that_ends_by_itself_turns_the_camera_bubble_off(self):
        pid, token = self.showing_bubble('--device', 'phone')
        watcher = self.watcher(pid, token)
        self.assertTrue(self.waiting(watcher), 'it waits while the bubble runs')
        os.kill(pid, signal.SIGKILL)                       # a crash, or the Task Manager
        webcam.CHILDREN[pid].wait()
        self.assertEqual(self.finished(watcher), 0)
        self.assertEqual((self.status()['visible'], self.status()['error']), (False, webcam.UNEXPECTED))
        self.assertFalse(webcam.INSTANCE.exists())
        self.assertEqual(self.lines('notify.log')[-1].split(' -- ', 1)[1], 'Camera bubble ' + webcam.UNEXPECTED)
        self.assertEqual([json.loads(line) for line in self.lines('phone.log')][-1], ['camera', 'off'])
        self.ok('toggle')                                  # Super+Alt+W shows it again
        self.assertTrue(self.status()['visible'])

    def test_a_bubble_ended_on_purpose_is_not_reported(self):
        pid, token = self.showing_bubble()
        watcher = self.watcher(pid, token)
        self.assertTrue(self.waiting(watcher))
        self.ok('off')
        self.assertEqual(self.finished(watcher), 0)
        self.assertEqual((self.status()['visible'], self.status()['error']), (False, None))
        self.assertEqual(self.lines('notify.log'), [])

    def test_the_watcher_of_a_replaced_bubble_changes_nothing(self):
        pid, token = self.showing_bubble()
        watcher = self.watcher(pid, token)
        self.assertTrue(self.waiting(watcher))
        self.ok('on', '--device', 'phone')                 # another camera: a new instance
        self.assertEqual(self.finished(watcher), 0)
        self.assertEqual((self.status()['visible'], self.status()['device'], self.status()['error']), (True, 'phone', None))
        self.assertEqual(len(self.live()), 1)
        self.assertEqual(self.lines('notify.log'), [])

    def test_a_watcher_given_another_process_leaves_the_bubble_alone(self):
        pid, token = self.showing_bubble()
        other = subprocess.Popen(['/usr/bin/sleep', '30'])
        self.addCleanup(other.wait)
        self.addCleanup(other.kill)
        self.assertEqual(self.finished(self.watcher(other.pid, token)), 0)
        self.assertEqual((self.status()['visible'], self.status()['error']), (True, None))
        self.assertEqual(list(self.live()), [pid])
        self.assertEqual(self.lines('notify.log'), [])

    def test_bad_watch_requests(self):
        pid, token = self.showing_bubble()
        for argv in (('_watch', 'x', token), ('_watch', '0', token), ('_watch', str(pid), 'nope'), ('_watch', str(pid))):
            with self.subTest(argv=argv):
                self.assertEqual(self.main(*argv)[0], 2)
        self.assertTrue(self.status()['visible'])


class StateTest(Case):
    def test_status_without_a_file_is_the_settings_hidden(self):
        state = json.loads(self.ok('status', '--json'))
        self.assertEqual(state, {'version': 1, 'visible': False, 'device': 'laptop', 'path': '/dev/video0', 'monitor': '',
                                 'corner': 'bl', 'size': 'm', 'error': None})
        self.assertEqual(self.ok('status'), 'Camera bubble off\n')

    def test_status_after_on_and_a_bubble_that_died(self):
        self.ok('on')
        self.assertEqual(set(json.loads(self.ok('status', '--json'))), STATUS_KEYS)
        self.assertEqual(self.ok('status'), 'Camera bubble on · Laptop camera · HDMI-A-1 · Bottom left · Medium\n')
        for pid in list(self.live()):
            os.kill(pid, signal.SIGKILL)
            webcam.CHILDREN[pid].wait()
        state = json.loads(self.ok('status', '--json'))
        self.assertEqual((state['visible'], state['error']), (False, 'The camera bubble stopped unexpectedly.'))
        self.assertEqual(self.ok('status'), 'Camera bubble off · The camera bubble stopped unexpectedly.\n')
        self.assertEqual(self.lines('notify.log'), [], 'status never notifies')

    def test_settings_are_checked_and_bad_ones_read_as_the_defaults(self):
        path = webcam.SETTINGS
        path.parent.mkdir(parents=True)
        good = {'version': 1, 'device': 'phone', 'corner': 'tl', 'size': 's'}
        path.write_text(json.dumps(good))
        self.assertEqual(webcam.load_settings(), good)
        for bad in ({**good, 'extra': 1}, {**good, 'device': 'tablet'}, {**good, 'corner': 'middle'}, {**good, 'size': 'xl'},
                    {**good, 'version': 2}, {**good, 'version': True}, [], 'x'):
            with self.subTest(bad=bad):
                path.write_text(json.dumps(bad))
                self.assertEqual(webcam.load_settings(), webcam.DEFAULT_SETTINGS)
        path.write_text('{not json')
        self.assertEqual(webcam.load_settings(), webcam.DEFAULT_SETTINGS)
        path.write_text(json.dumps(good))
        path.chmod(0o666)
        self.assertEqual(webcam.load_settings(), webcam.DEFAULT_SETTINGS, 'a file others may write is not read')
        path.unlink()
        path.symlink_to(self.tmp / 'elsewhere.json')
        (self.tmp / 'elsewhere.json').write_text(json.dumps(good))
        self.assertEqual(webcam.load_settings(), webcam.DEFAULT_SETTINGS, 'a link is not followed')
        webcam.save_settings(good)
        self.assertFalse(path.is_symlink(), 'saving replaces the link with a file')
        self.assertEqual(json.loads((self.tmp / 'elsewhere.json').read_text()), good)
        with self.assertRaises(webcam.WebcamError):
            webcam.save_settings({**good, 'size': 'huge'})

    def test_the_command_line_takes_only_what_fits(self):
        for argv in (('on', '--json'), ('off', '--corner', 'tl'), ('status', '--device', 'phone'), ('menu', '--size', 's'),
                     ('on', '--monitor', 'HDMI A 1'), ('on', '--corner', 'middle'), ('dance',), ()):
            with self.subTest(argv=argv):
                self.assertEqual(self.main(*argv)[0], 2)
        self.assertEqual(self.live(), {})

    def test_children_get_no_quickshell_selection_preload_or_test_switch(self):
        with mock.patch.dict(os.environ, {'QS_CONFIG_PATH': '/x', 'QS_CONFIG_NAME': 'y', 'QML_IMPORT_PATH': '/z',
                                          'LD_PRELOAD': '/evil.so', 'GOOSE_CAMERA_BUBBLE_TEST': 'headless',
                                          'GOOSE_CAMERA_BUBBLE_HELPER': '/x', 'KEEP_ME': '1'}):
            env = webcam.child_env({'GOOSE_CAMERA_BUBBLE': '{}'})
        for name in ('QS_CONFIG_PATH', 'QS_CONFIG_NAME', 'QML_IMPORT_PATH', 'LD_PRELOAD', 'GOOSE_CAMERA_BUBBLE_TEST',
                     'GOOSE_CAMERA_BUBBLE_HELPER'):
            self.assertNotIn(name, env)
        self.assertEqual((env['KEEP_ME'], env['GOOSE_CAMERA_BUBBLE']), ('1', '{}'))

    def test_the_runtime_folder_must_be_private(self):
        webcam.RUNTIME.mkdir(mode=0o755)
        os.chmod(webcam.RUNTIME, 0o755)
        code, _, err = self.main('on')
        self.assertEqual(code, 1)
        self.assertIn('must be your own and not shared', err)
        self.assertEqual(self.live(), {})

    def test_cameras_found_in_sysfs(self):
        self.assertEqual(webcam.laptop_camera(), ('/dev/video0', LAPTOP_CARD))
        self.assertEqual(webcam.phone_node(), '/dev/video10')
        shutil.rmtree(self.sysfs / 'video0')
        self.assertEqual(webcam.laptop_camera(), (None, ''), 'the metadata node (index 1) is no camera')
        shutil.rmtree(self.sysfs / 'video10')
        self.assertIsNone(webcam.phone_node())
        self.video('video2', 'Phone camera', 0, None)
        self.assertEqual(webcam.phone_node(), '/dev/video2', 'found by its card name, wherever it is')


class MenuTest(Case):
    def menu(self, answers):
        self.palette = Palette(self.socket, answers)
        code, out, err = self.main('menu')
        self.assertEqual((code, err), (0, ''))
        return self.palette.requests

    def rows(self, request):
        return [(row['title'], row.get('subtitle', ''), row.get('icon', '')) for row in request['rows']]

    def assert_kit_glyphs(self, requests):
        for request in requests:
            self.assertIn(request['icon'], KIT)
            for row in request['rows']:
                if 'icon' in row:
                    self.assertIn(row['icon'], KIT)

    def test_the_menu_while_hidden_and_show(self):
        requests = self.menu([0])
        first = requests[0]
        self.assertEqual((first['title'], first['icon'], first['message'], first['text']),
                         ('Camera bubble', 'webcam', 'Camera bubble off', 'none'))
        self.assertEqual(self.rows(first), [('Show the camera bubble', '', 'eye'), ('Camera', 'Laptop camera', 'webcam'),
                                            ('Position', 'Bottom left', 'move'), ('Size', 'Medium', 'maximize-2')])
        self.assertTrue(self.status()['visible'])
        self.assertEqual(len(self.live()), 1)
        self.assert_kit_glyphs(requests)

    def test_choosers_remember_settings_while_hidden(self):
        requests = self.menu([2, 2, 3, 2, 1, 1])
        position, size, camera = requests[1], requests[3], requests[5]
        self.assertEqual((position['title'], position['selected']), ('Position', 0))
        self.assertEqual([row['title'] for row in position['rows']], ['Bottom left', 'Bottom right', 'Top left', 'Top right'])
        self.assertTrue(all('icon' not in row for row in position['rows']), 'a chooser has the check, not tiles')
        self.assertEqual(self.rows(requests[2])[2], ('Position', 'Top left', 'move'), 'the menu comes back with the change')
        self.assertEqual(([row['title'] for row in size['rows']], size['selected']), (['Small', 'Medium', 'Large'], 1))
        self.assertEqual([(row['title'], row.get('subtitle')) for row in camera['rows']],
                         [('Laptop camera', 'Used by one app at a time'), ('Phone camera', None)])
        self.assertEqual(json.loads(webcam.SETTINGS.read_text()), {'version': 1, 'device': 'phone', 'corner': 'tl', 'size': 'l'})
        self.assertEqual(self.rows(requests[6])[1], ('Camera', 'Phone camera', 'smartphone'))
        self.assertEqual(self.live(), {}, 'nothing was shown')
        self.assertEqual(self.lines('phone.log'), [])
        self.assert_kit_glyphs(requests)

    def test_the_menu_while_shown_moves_the_bubble_and_hides_it(self):
        subprocess.run([str(self.bin / 'desktop-phone'), 'camera', 'off'], check=True)   # a phone with a name
        self.ok('on')
        (pid, _), = self.live().items()
        requests = self.menu([3, 2, 4, 0, 0])
        first = requests[0]
        self.assertEqual(first['message'], 'Camera bubble on · Laptop camera · HDMI-A-1 · Bottom left · Medium')
        self.assertEqual(self.rows(first)[0], ('Hide the camera bubble', '', 'eye-off'))
        self.assertEqual(self.rows(first)[4], ('Screen', 'HDMI-A-1', 'monitor'))
        # Size: Large, applied in place.
        moved = json.loads(self.calls('configure')[0][1])
        self.assertEqual((moved['size'], moved['monitor']), ('l', 'HDMI-A-1'))
        # Screen: eDP-1 ("eDP-1 · BOE 0x0BCA"), then hide.
        screen = requests[3]
        self.assertEqual([(row['title'], row['subtitle']) for row in screen['rows']],
                         [('eDP-1', 'BOE 0x0BCA'), ('HDMI-A-1', 'Dell Inc. DELL S2817Q')])
        self.assertEqual(screen['selected'], 1)
        self.assertEqual(json.loads(self.calls('configure')[-1][1])['monitor'], 'eDP-1')
        self.assertEqual(self.live(), {})
        self.assertFalse(webcam.alive(pid))
        self.assertEqual((self.status()['visible'], self.status()['monitor'], self.status()['size']), (False, 'eDP-1', 'l'))
        self.assert_kit_glyphs(requests)

    def test_the_phone_name_in_the_camera_chooser(self):
        subprocess.run([str(self.bin / 'desktop-phone'), 'camera', 'off'], check=True)
        requests = self.menu([1])
        self.assertEqual([(row['title'], row.get('subtitle')) for row in requests[1]['rows']],
                         [('Laptop camera', 'Used by one app at a time'), ('Phone camera', 'Galaxy S22')])

    def test_a_camera_switch_that_fails_keeps_the_bubble_that_shows(self):
        self.ok('on')
        (pid, _), = self.live().items()
        os.environ['FAKE_PHONE_BEHAVIOUR'] = 'unreachable'
        self.palette = Palette(self.socket, [1, 1])        # Camera, then Phone camera
        code, _, err = self.main('menu')
        self.assertEqual(code, 1)
        self.assertIn("Your phone isn't connected, so its camera can't start.", err)
        self.assertEqual(list(self.live()), [pid])
        self.assertEqual((self.status()['visible'], self.status()['device']), (True, 'laptop'))
        self.assertEqual(webcam.load_settings()['device'], 'laptop')

    def test_switching_the_camera_while_shown_restarts_it_in_place(self):
        self.ok('on', '--monitor', 'eDP-1')
        (old, _), = self.live().items()
        self.menu([1, 1])
        (pid, item), = self.live().items()
        self.assertNotEqual(pid, old)
        request = json.loads(item['env_request'])
        self.assertEqual((request['kind'], request['monitor']), ('phone', 'eDP-1'), 'it stays on its screen')


class WiringTest(unittest.TestCase):
    """How the desktop reaches desktop-webcam: the palette entries (with the entity glyph), the executable the palette
    may run, the key, and the runtime folder made at login."""
    HELPER = '/home/xhr1s/.local/bin/desktop-webcam'

    def test_the_palette_entries_and_the_key(self):
        commands = load('desktop_commands_for_webcam', ROOT / 'home/.local/bin/desktop-commands')
        commands.LUCIDE_FILE = LUCIDE
        catalogue = {entry['id']: entry for entry in commands.load_catalogue(ROOT / 'home/.local/share/xhr1s-desktop/commands.json')}
        self.assertEqual(catalogue['webcam.toggle'], {'id': 'webcam.toggle', 'category': 'Capture',
                                                      'title': 'Show or hide the camera bubble', 'keys': ['Super+Alt+W'],
                                                      'argv': [self.HELPER, 'toggle']})
        self.assertEqual(catalogue['webcam.menu']['argv'], [self.HELPER, 'menu'])
        self.assertIn(self.HELPER, commands.ALLOWED_EXECUTABLES)
        keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True
        try:
            self.assertEqual([commands.action_icon(catalogue[ident]) for ident in ('webcam.toggle', 'webcam.menu')],
                             ['webcam', 'webcam'])
        finally:
            sys.dont_write_bytecode = keep
        for entry in ('webcam.toggle', 'webcam.menu'):
            # The CLI takes what the palette runs (parsed only, nothing runs).
            self.assertEqual(webcam.arguments().parse_args(catalogue[entry]['argv'][1:]).action, catalogue[entry]['argv'][1])
        controls = (ROOT / 'home/.config/hypr/desktop-controls.lua').read_text()
        self.assertIn('hl.bind("SUPER + ALT + W", app("%s toggle")' % self.HELPER, controls)
        self.assertTrue((ROOT / 'home/.local/bin/desktop-webcam').stat().st_mode & 0o111)

    def test_the_runtime_folder_is_made_at_login(self):
        lines = (ROOT / 'home/.config/user-tmpfiles.d/xhr1s-desktop-utilities.conf').read_text().splitlines()
        self.assertIn('d %t/desktop-webcam 0700 - - -', lines)


if __name__ == '__main__':
    unittest.main()
