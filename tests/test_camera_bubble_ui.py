"""The camera bubble under a real Quickshell: its picture component, and the whole instance driven by desktop-webcam.

  component  CameraBubble.qml in a plain window, offscreen with the software renderer, in test mode (a drawn sample
             frame): its sizes and window geometry, a recorded region's corner, the phases (starting, active, the error
             pill and its report, hide), the stall count (timer ticks), and one bubble that asks for a camera that does
             not exist (/dev/video99: the devices are listed, none is opened). tests/fixtures/webcam/bubble_flow.qml
             logs PASS and FAIL lines.
  instance   The real shell.qml as its own Quickshell instance on a private Xvfb (from :200, never -displayfd) with a
             private runtime directory and no session bus, in test mode (no camera is opened), its PanelWindow block
             swapped for a plain Item (X11 has no layer shell, and a PanelWindow there keeps Quickshell from ever
             registering the IPC handler; everything else is the shipped file), started and steered by the real
             desktop-webcam module
             (its paths patched to temporary ones; uwsm-app, hyprctl and notify-send are stand-ins): the launch, the
             lookup by exact config path in `quickshell list`, IPC status/configure/hide by pid, SIGKILL; the lock probe
             (a held goose-lock/lock pauses it); a recording that starts (the bubble asks desktop-webcam to follow it);
             an error pill that reports back; a screen that does not exist (it reports `screen`); the watcher it asks
             for with its own pid, which reports a crash; and a config that fails to load (it didn't start).
  compile    shell.qml and CameraBubble.qml compile against this repo's kit (goose-deploy's preflight).

Nothing reaches the desktop. Skipped without Quickshell; the instance check also needs Xvfb.

    PYTHONDONTWRITEBYTECODE=1 python3 -m unittest tests.test_camera_bubble_ui -v
"""
import contextlib
import fcntl
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
BUBBLE = ROOT / 'home/.local/lib/goose-camera-bubble'
STYLE = ROOT / 'home/.local/lib/goose-style'
FIXTURES = ROOT / 'tests/fixtures/webcam'
QUICKSHELL = shutil.which('quickshell')
XVFB = shutil.which('Xvfb')
BAD_OUTPUT = ('TypeError', 'ReferenceError', 'SyntaxError', 'is not a type', 'is not installed', 'Cannot assign',
              'Unable to assign', 'inding loop', 'ERROR', 'WARN', 'Cannot read property', 'Cannot call method')


def load(name, path):
    keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True
    try:
        loader = importlib.machinery.SourceFileLoader(name, str(path))
        spec = importlib.util.spec_from_loader(loader.name, loader)
        module = importlib.util.module_from_spec(spec)
        loader.exec_module(module)
        return module
    finally:
        sys.dont_write_bytecode = keep


deploy = load('goose_deploy_for_bubble', ROOT / 'deploy.py')


# The shell.qml lines that make the bubble a layer-shell window, and what a plain Item needs instead. If that block
# changes, this swap fails loudly and needs the same edit.
LAYER_SHELL = '''    PanelWindow {
        id: window
        screen: root.targetScreen
        visible: root.kitReady && root.targetScreen !== null && bubble.presented
        anchors {
            top: bubble.frame.top
            bottom: bubble.frame.bottom
            left: bubble.frame.left
            right: bubble.frame.right
        }
        margins {
            top: bubble.frame.marginTop
            bottom: bubble.frame.marginBottom
            left: bubble.frame.marginLeft
            right: bubble.frame.marginRight
        }
        implicitWidth: bubble.frame.width
        implicitHeight: bubble.frame.height
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        exclusiveZone: 0
        WlrLayershell.namespace: "goose-camera-bubble"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        // Never in the way: every click goes to the window under it.
        mask: Region {}
'''
ITEM_WINDOW = '''    Item {
        id: window
        visible: false
        width: bubble.frame.width
        height: bubble.frame.height
'''


def surface(target: Path, window=True):
    """The bubble's files in `target` (a folder named goose-camera-bubble, as desktop-webcam recognises its instance
    by), with this repo's kit as its `style`; window=False swaps shell.qml's layer window for a plain Item."""
    target.mkdir(parents=True)
    for item in BUBBLE.iterdir():
        if item.suffix in ('.qml', '.js'):
            shutil.copy2(item, target / item.name)
    (target / 'style').symlink_to(STYLE, target_is_directory=True)
    if not window:
        text = (target / 'shell.qml').read_text()
        if LAYER_SHELL not in text:
            raise AssertionError("shell.qml's PanelWindow block changed: update LAYER_SHELL in this harness")
        (target / 'shell.qml').write_text(text.replace(LAYER_SHELL, ITEM_WINDOW))


def private_runtime():
    path = Path(tempfile.mkdtemp(prefix='goose-qs-rt-', dir='/tmp'))   # short: Quickshell's socket paths
    os.chmod(path, 0o700)
    return path


class Component(unittest.TestCase):
    @unittest.skipUnless(QUICKSHELL, 'needs quickshell')
    def test_the_bubble_component(self):
        with tempfile.TemporaryDirectory(prefix='bubble-') as folder:
            folder = Path(folder)
            surface(folder / 'goose-camera-bubble')
            shutil.copy2(FIXTURES / 'bubble_flow.qml', folder / 'goose-camera-bubble/main.qml')
            runtime = private_runtime()
            try:
                env = {'PATH': '/usr/bin:/bin', 'HOME': str(folder), 'LANG': 'C.UTF-8', 'XDG_RUNTIME_DIR': str(runtime),
                       'XDG_CACHE_HOME': str(folder / 'cache'), 'QT_QPA_PLATFORM': 'offscreen', 'QT_QUICK_BACKEND': 'software',
                       'QS_DISABLE_CRASH_HANDLER': '1', 'NO_AT_BRIDGE': '1',
                       'DBUS_SESSION_BUS_ADDRESS': 'unix:path=%s/no-session-bus' % runtime,
                       'DBUS_SYSTEM_BUS_ADDRESS': 'unix:path=%s/no-system-bus' % runtime}
                result = subprocess.run([QUICKSHELL, '-p', str(folder / 'goose-camera-bubble/main.qml'), '--no-color'],
                                        env=env, capture_output=True, text=True, timeout=120, stdin=subprocess.DEVNULL)
            finally:
                shutil.rmtree(runtime, ignore_errors=True)
        logs = result.stdout + result.stderr
        failed = [line for line in logs.splitlines() if 'FAIL' in line]
        bad = [line.strip() for line in logs.splitlines() if any(word in line for word in BAD_OUTPUT)
               and 'PASS' not in line and 'FAIL' not in line]
        self.assertEqual((result.returncode, failed, bad), (0, [], []), logs[-4000:])
        self.assertIn('ALL PASSED', logs)


class Compile(unittest.TestCase):
    @unittest.skipUnless(QUICKSHELL, 'needs quickshell')
    def test_the_files_compile_against_the_repo_kit(self):
        verdict, problems = deploy.preflight([BUBBLE / 'shell.qml', BUBBLE / 'CameraBubble.qml'])
        self.assertEqual((verdict, problems), (True, []))


FAKE_UWSM = '''#!/bin/sh
printf '%s\\n' "$*" >> "$FAKE_UWSM_LOG"
[ "$1" = "--" ] && shift
# What the session would not give it: test mode, the stand-in helper, the X11 test server.
export GOOSE_CAMERA_BUBBLE_TEST="$FAKE_BUBBLE_TEST" GOOSE_CAMERA_BUBBLE_HELPER="$FAKE_BUBBLE_HELPER" QT_QPA_PLATFORM=xcb
exec "$@"
'''
FAKE_HYPRCTL = '''#!/bin/sh
cat "$FAKE_MONITORS"
'''
FAKE_NOTIFY = '''#!/bin/sh
printf '%s\\n' "$*" >> "$FAKE_NOTIFY_LOG"
'''
FAKE_HELPER = '''#!/bin/sh
printf '%s\\n' "$*" >> "$FAKE_HELPER_LOG"
'''


@unittest.skipUnless(QUICKSHELL and XVFB, 'needs quickshell and Xvfb')
class Instance(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix='bubble-'))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.runtime = private_runtime()
        self.addCleanup(shutil.rmtree, self.runtime, True)
        display = contextlib.ExitStack()
        self.addCleanup(display.close)
        self.display = display.enter_context(deploy.private_x())
        if not self.display:
            self.skipTest('no private X display')
        self.webcam = load('desktop_webcam_for_instance', ROOT / 'home/.local/bin/desktop-webcam')
        self.config = self.tmp / 'lib/goose-camera-bubble/shell.qml'
        surface(self.config.parent, window=False)
        bin_dir = self.tmp / 'bin'
        bin_dir.mkdir()
        for name, text in (('uwsm-app', FAKE_UWSM), ('hyprctl', FAKE_HYPRCTL), ('notify-send', FAKE_NOTIFY),
                           ('helper', FAKE_HELPER)):
            (bin_dir / name).write_text(text)
            (bin_dir / name).chmod(0o755)
        sysfs = self.tmp / 'sys/video0'
        (sysfs / 'device').mkdir(parents=True)
        (sysfs / 'name').write_text('USB2.0 HD UVC WebCam: USB2.0 HD\n')
        (sysfs / 'index').write_text('0\n')
        (self.tmp / 'drivers/uvcvideo').mkdir(parents=True)
        (sysfs / 'device/driver').symlink_to(self.tmp / 'drivers/uvcvideo')
        self.screens('screen')
        for folder in ('desktop-capture', 'desktop-phone', 'goose-lock'):
            (self.runtime / folder).mkdir(mode=0o700)
        webcam_runtime = self.runtime / 'desktop-webcam'
        self.patches = {}
        for name, value in (('RUNTIME_ROOT', self.runtime), ('RUNTIME', webcam_runtime),
                            ('STATUS', webcam_runtime / 'status.json'), ('INSTANCE', webcam_runtime / 'instance.json'),
                            ('LOCK', webcam_runtime / 'lock'), ('SETTINGS', self.tmp / 'config/webcam.json'),
                            ('CONFIG', self.config), ('PHONE_STATUS', self.runtime / 'desktop-phone/status.json'),
                            ('CAPTURE', self.runtime / 'desktop-capture'), ('UWSM_APP', str(bin_dir / 'uwsm-app')),
                            ('HYPRCTL', str(bin_dir / 'hyprctl')), ('NOTIFY_SEND', str(bin_dir / 'notify-send')),
                            ('DESKTOP_PHONE', self.tmp / 'no-desktop-phone'), ('SYSFS_VIDEO', self.tmp / 'sys'),
                            ('REGISTER_SECONDS', 20), ('CAMERA_SECONDS', 8)):
            setattr(self.webcam, name, value)
            self.patches[name] = ['path', str(value)] if isinstance(value, Path) else ['value', value]
        (self.tmp / 'config').mkdir()
        self.logs = {name: self.tmp / (name + '.log') for name in ('uwsm', 'notify', 'helper')}
        environment = mock.patch.dict(os.environ, {
            'XDG_RUNTIME_DIR': str(self.runtime), 'DISPLAY': self.display, 'HOME': str(self.tmp),
            'XDG_CACHE_HOME': str(self.tmp / 'cache'), 'QS_DISABLE_CRASH_HANDLER': '1', 'NO_AT_BRIDGE': '1',
            'DBUS_SESSION_BUS_ADDRESS': 'unix:path=%s/no-session-bus' % self.runtime,
            'DBUS_SYSTEM_BUS_ADDRESS': 'unix:path=%s/no-system-bus' % self.runtime,
            'FAKE_UWSM_LOG': str(self.logs['uwsm']), 'FAKE_NOTIFY_LOG': str(self.logs['notify']),
            'FAKE_HELPER_LOG': str(self.logs['helper']), 'FAKE_BUBBLE_HELPER': str(bin_dir / 'helper'),
            'FAKE_BUBBLE_TEST': 'sample', 'FAKE_MONITORS': str(self.tmp / 'monitors.json')})
        environment.start()
        self.addCleanup(environment.stop)
        for name in ('WAYLAND_DISPLAY', 'HYPRLAND_INSTANCE_SIGNATURE', 'QT_QPA_PLATFORMTHEME', 'QT_QUICK_BACKEND'):
            os.environ.pop(name, None)
        self.addCleanup(self.end_instances)

    def screens(self, name):
        (self.tmp / 'monitors.json').write_text(json.dumps([
            {'id': 0, 'name': name, 'description': 'Xvfb', 'x': 0, 'y': 0, 'width': 640, 'height': 480, 'scale': 1.0,
             'transform': 0, 'focused': True, 'disabled': False}]))

    def end_instances(self):
        for pid in self.webcam.instances() or []:
            with contextlib.suppress(ProcessLookupError):
                os.kill(pid, signal.SIGKILL)
        for child in self.webcam.CHILDREN.values():
            if child.poll() is None:
                child.kill()
            with contextlib.suppress(subprocess.TimeoutExpired):
                child.wait(timeout=5)

    def main(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                code = self.webcam.main(list(argv))
            except SystemExit as exit:
                code = exit.code
        return code, out.getvalue(), err.getvalue()

    def state(self):
        pids = self.webcam.instances()
        self.assertEqual(len(pids), 1, 'one instance')
        return pids[0], self.webcam.bubble_state(pids[0])

    def until(self, condition, seconds=8):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            value = condition()
            if value:
                return value
            time.sleep(0.1)
        return condition()

    def lines(self, name):
        return self.logs[name].read_text().splitlines() if self.logs[name].exists() else []

    def test_desktop_webcam_drives_the_real_instance(self):
        self.assertEqual(self.main('on'), (0, '', ''))
        self.assertEqual(self.lines('uwsm'), ['-- %s --no-duplicate --path %s' % (self.webcam.QUICKSHELL, self.config)])
        pid, state = self.state()
        token = json.loads(self.webcam.INSTANCE.read_text())['token']
        self.assertEqual({key: state[key] for key in ('phase', 'error', 'token', 'kind', 'device', 'monitor', 'screen',
                                                      'corner', 'size', 'mirror', 'test')},
                         {'phase': 'active', 'error': '', 'token': token, 'kind': 'laptop', 'device': '/dev/video0',
                          'monitor': 'screen', 'screen': 'screen', 'corner': 'bl', 'size': 'm', 'mirror': True, 'test': True})
        self.assertTrue(json.loads(self.webcam.STATUS.read_text())['visible'])
        # As it started, it asked for its watcher, with its own pid (the one Quickshell lists).
        self.assertIn('_watch %d %s' % (pid, token), self.lines('helper'))

        # Moved in place over IPC: the same process.
        self.assertEqual(self.main('on', '--corner', 'tl', '--size', 's'), (0, '', ''))
        moved_pid, state = self.state()
        self.assertEqual((moved_pid, state['corner'], state['size'], state['phase']), (pid, 'tl', 's', 'active'))
        self.assertEqual(self.webcam.ipc(pid, 'configure', 'not json'), 'invalid')

        # Locked by GoOSe (desktop-lock holds goose-lock/lock): the camera rests, and opens again after.
        lock = os.open(self.runtime / 'goose-lock/lock', os.O_CREAT | os.O_RDWR, 0o600)
        try:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertTrue(self.until(lambda: self.state()[1]['locked']), 'the lock probe saw the lock')
        finally:
            os.close(lock)
        self.assertTrue(self.until(lambda: not self.state()[1]['locked']), 'and saw it go')

        # A recording starts: the bubble asks desktop-webcam to follow it, which moves it into the region.
        run_id = 'c' * 32
        for name, value in (('status.json', {'recording': True, 'phase': 'recording', 'run_id': run_id, 'worker_pid': None,
                                             'started_at': time.time(), 'audio': 'none', 'error': None}),
                            (run_id + '.json', {'run_id': run_id, 'geometry': '100,100 400x300'})):
            fd = os.open(self.runtime / 'desktop-capture' / name, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
            with os.fdopen(fd, 'w') as out:
                json.dump(value, out)
        self.assertTrue(self.until(lambda: '_follow ' + token in self.lines('helper')), self.lines('helper'))
        self.assertEqual(self.main('_follow', token), (0, '', ''))
        _, state = self.state()
        self.assertEqual((state['monitor'], state['area']), ('screen', [100, 100, 400, 300]))

        # Off: faded, then ended by pid.
        self.assertEqual(self.main('off'), (0, '', ''))
        self.assertEqual(self.webcam.instances(), [])
        self.assertFalse(json.loads(self.webcam.STATUS.read_text())['visible'])
        self.assertEqual(self.lines('notify'), [])

    def test_an_error_pill_reports_back_and_a_missing_screen_too(self):
        os.environ['FAKE_BUBBLE_TEST'] = 'busy'
        code, _, err = self.main('on')
        self.assertEqual(code, 1)
        self.assertIn('The camera is in use by another app.', err)
        self.assertEqual(self.lines('notify'), [], 'the pill says it')
        token = json.loads(self.webcam.INSTANCE.read_text())['token']
        self.assertTrue(self.until(lambda: '_report busy ' + token in self.lines('helper'), 10), self.lines('helper'))
        self.assertEqual(self.main('_report', 'busy', token), (0, '', ''))
        self.assertEqual(self.webcam.instances(), [])
        status = json.loads(self.webcam.STATUS.read_text())
        self.assertEqual((status['visible'], status['error']), (False, 'The camera is in use by another app.'))

        # A screen the instance does not have: it waits a moment for it, then reports.
        os.environ['FAKE_BUBBLE_TEST'] = 'sample'
        self.screens('DP-9')
        self.assertEqual(self.main('on')[0], 0)
        token = json.loads(self.webcam.INSTANCE.read_text())['token']
        _, state = self.state()
        self.assertEqual((state['monitor'], state['screen']), ('DP-9', ''))
        self.assertTrue(self.until(lambda: '_report screen ' + token in self.lines('helper'), 10), self.lines('helper'))
        # It reports as it starts to fade out.
        self.assertTrue(self.until(lambda: self.state()[1]['phase'] == 'hidden', 5), self.state()[1]['phase'])
        self.assertEqual(self.main('_report', 'screen', token), (0, '', ''))
        self.assertEqual(json.loads(self.webcam.STATUS.read_text())['error'], 'The screen with the camera bubble was disconnected.')
        self.assertEqual(self.webcam.instances(), [])

    def test_an_instance_that_dies_is_reported_by_its_watcher(self):
        self.assertEqual(self.main('on'), (0, '', ''))
        pid, _ = self.state()
        token = json.loads(self.webcam.INSTANCE.read_text())['token']
        watch = self.until(lambda: next((line.split() for line in self.lines('helper') if line.startswith('_watch ')), None))
        self.assertEqual(watch, ['_watch', str(pid), token])
        # The real watcher with what the bubble passed (a process of its own, with this test's paths), then a crash.
        watcher = subprocess.Popen([sys.executable, '-I', '-B', str(FIXTURES / 'run_patched.py'),
                                    str(ROOT / 'home/.local/bin/desktop-webcam'), json.dumps(self.patches), *watch],
                                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        try:
            time.sleep(0.5)
            self.assertIsNone(watcher.poll(), 'it waits while the bubble runs')
            os.kill(pid, signal.SIGKILL)
            _, err = watcher.communicate(timeout=10)
            self.assertEqual((watcher.returncode, err), (0, ''))
        finally:
            if watcher.poll() is None:
                watcher.kill()
            watcher.communicate()
        status = json.loads(self.webcam.STATUS.read_text())
        self.assertEqual((status['visible'], status['error']), (False, 'The camera bubble stopped unexpectedly.'))
        self.assertEqual(self.lines('notify')[-1].split(' -- ', 1)[1], 'Camera bubble The camera bubble stopped unexpectedly.')

    def test_an_instance_whose_config_does_not_load_did_not_start(self):
        # As after a deploy without the kit type it needs: Quickshell registers, then gives up.
        bubble = self.config.parent / 'CameraBubble.qml'
        bubble.write_text(bubble.read_text().replace('GooseSpinner {', 'GooseSpinnerThatIsNotThere {', 1))
        code, _, err = self.main('on')
        self.assertEqual(code, 1)
        self.assertIn("The camera bubble didn't start.", err)
        self.assertEqual(self.lines('notify')[-1].split(' -- ', 1)[1], "Camera bubble The camera bubble didn't start.")
        status = json.loads(self.webcam.STATUS.read_text())
        self.assertEqual((status['visible'], status['error']), (False, "The camera bubble didn't start."))
        self.assertEqual(self.webcam.instances(), [])


if __name__ == '__main__':
    unittest.main()
