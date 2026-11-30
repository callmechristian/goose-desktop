"""desktop-power watch ends with the shell that started it.

A shell that dies hard (a crash, SIGKILL, a deploy's restart) cannot stop its children, so the user manager
adopted the `desktop-power watch` of every shell that had, and it ran on for good. watch now asks Linux for a
SIGTERM when its parent dies (PR_SET_PDEATHSIG), and does not start waiting for a parent that is already gone.
(The dock's notification model used to start a `gdbus monitor` beside it, behind `setpriv --pdeathsig TERM`; it
now reads goose-notify's change file instead and starts no long-lived process.)

The real script runs under a throwaway parent that is killed on purpose. Its D-Bus layer (dbus, gi) is
a stand-in ahead of the real modules, and the session is scrubbed from its environment: no bus is
reached, not the session bus, not the notification service, not systemd. Only the processes a test starts
(one private session each) are ever signalled.

    python3 -m unittest tests.test_desktop_power_watch -v
"""
import contextlib
import ctypes
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'home/.local/bin/desktop-power'
PR_SET_PDEATHSIG, PR_GET_PDEATHSIG = 1, 2
SESSION = ('WAYLAND_DISPLAY', 'DISPLAY', 'HYPRLAND_INSTANCE_SIGNATURE', 'DBUS_SESSION_BUS_ADDRESS')


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True
    try:
        loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = keep
    return module


power = load('desktop_power_watch_under_test', SCRIPT)

# What watch uses of dbus-python and PyGObject, answering for a loaded, inactive keep-awake unit. The dbus
# stand-in also checks, as watch imports it, that watch has asked Linux for its SIGTERM by then.
FAKE_DBUS = '''
import ctypes
armed = ctypes.c_int(-1)
ctypes.CDLL(None).prctl(2, ctypes.byref(armed), 0, 0, 0)        # PR_GET_PDEATHSIG
if armed.value != 15:
    raise AssertionError('watch reached dbus with PR_SET_PDEATHSIG %d, not SIGTERM' % armed.value)


class DBusException(Exception):
    pass


class Anything:
    """The bus, its objects and their interfaces in one: every call watch makes is answered here."""
    def __init__(self, *_args):
        pass

    def get_object(self, *_args):
        return self

    def LoadUnit(self, _name):
        return '/org/freedesktop/systemd1/unit/xhr1s_2dkeep_2dawake_2eservice'

    def GetAll(self, _interface):
        return {'ActiveState': 'inactive', 'LoadState': 'loaded'}

    def Subscribe(self):
        pass

    def add_signal_receiver(self, *_args, **_kwargs):
        pass

    def call_on_disconnection(self, _callback):
        pass


Interface = Anything


def SessionBus():
    return Anything()
'''
FAKE_DBUS_GLIB = '''
def DBusGMainLoop(**_kwargs):
    pass
'''
# The main loop sleeps until a signal ends it, as the real one does.
FAKE_GI_REPOSITORY = '''
import signal


class GLib:
    class MainLoop:
        def run(self):
            while True:
                signal.pause()
'''
FAKES = {'dbus/__init__.py': FAKE_DBUS, 'dbus/mainloop/__init__.py': '', 'dbus/mainloop/glib.py': FAKE_DBUS_GLIB,
         'gi/__init__.py': '', 'gi/repository.py': FAKE_GI_REPOSITORY}

# The watch: the real script run as `desktop-power watch`, the stand-in modules first on its path.
WATCH = '''
import runpy, sys
sys.path.insert(0, sys.argv[1])
sys.argv = [sys.argv[2], 'watch']
runpy.run_path(sys.argv[0], run_name='__main__')
'''
# The panel: starts the watch as the shell does (its stdout a pipe to the panel), reads the watch's
# first frame (it is subscribed and about to wait), tells the test and then just sits there.
PANEL = '''
import json, os, subprocess, sys, time
child = subprocess.Popen(sys.argv[2:], stdout=subprocess.PIPE)
frame = child.stdout.readline().decode()
with open(sys.argv[1] + '.tmp', 'w') as handshake:
    json.dump({'pid': child.pid, 'frame': frame}, handshake)
os.replace(sys.argv[1] + '.tmp', sys.argv[1])
time.sleep(60)
'''

def set_pdeathsig(sig):
    ctypes.CDLL(None, use_errno=True).prctl(PR_SET_PDEATHSIG, int(sig), 0, 0, 0)


def get_pdeathsig():
    value = ctypes.c_int(-1)
    ctypes.CDLL(None, use_errno=True).prctl(PR_GET_PDEATHSIG, ctypes.byref(value), 0, 0, 0)
    return value.value


def stat_fields(pid):
    """(state, parent pid) of `pid` from /proc, or None once it has gone."""
    try:
        state, parent = Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()[:2]
    except (OSError, IndexError, ValueError):
        return None
    return state, int(parent)


def running(pid):
    """Is `pid` a live (not zombie) process?"""
    fields = stat_fields(pid)
    return fields is not None and fields[0] != 'Z'


def wait_for(condition, timeout):
    """Seconds until `condition()` held, or None if it still did not after `timeout` seconds."""
    started = time.monotonic()
    while time.monotonic() - started < timeout:
        if condition():
            return time.monotonic() - started
        time.sleep(0.02)
    return None


class ExitWithParentTest(unittest.TestCase):
    def test_asks_linux_to_signal_when_the_parent_dies(self):
        self.addCleanup(set_pdeathsig, 0)
        set_pdeathsig(0)
        self.assertEqual(get_pdeathsig(), 0)
        power.exit_with_parent(signal.SIGCONT)      # SIGCONT: harmless to this runner if its own parent dies now
        self.assertEqual(get_pdeathsig(), signal.SIGCONT)

    def test_the_check_turns_false_once_the_parent_has_gone(self):
        self.addCleanup(set_pdeathsig, 0)
        with mock.patch.object(power.os, 'getppid', side_effect=[4242, 4242, 1]):
            alive = power.exit_with_parent(signal.SIGCONT)
            self.assertTrue(alive())
            self.assertFalse(alive())               # reparented: to init or to the user manager


class WatchGuardTest(unittest.TestCase):
    """watch() on mocks for dbus-python and PyGObject, with the panel there or already gone."""

    def run_watch(self, alive):
        """(the main loop's run mock, what watch printed)"""
        dbus, repository = mock.MagicMock(), mock.MagicMock()
        dbus.Interface.return_value.GetAll.return_value = {'ActiveState': 'active', 'LoadState': 'loaded'}
        modules = {'dbus': dbus, 'dbus.mainloop': dbus.mainloop, 'dbus.mainloop.glib': dbus.mainloop.glib,
                   'gi': mock.MagicMock(), 'gi.repository': repository}
        out = io.StringIO()
        with mock.patch.dict(sys.modules, modules), contextlib.redirect_stdout(out), \
                mock.patch.object(power, 'exit_with_parent', return_value=lambda: alive):
            power.watch()
        return repository.GLib.MainLoop.return_value.run, out.getvalue()

    def test_with_the_panel_there_it_reports_and_waits(self):
        run, printed = self.run_watch(alive=True)
        self.assertEqual(json.loads(printed), {'available': True, 'keep_awake': True, 'state': 'active'})
        run.assert_called_once_with()

    def test_with_the_panel_already_gone_it_does_not_wait_for_it(self):
        run, printed = self.run_watch(alive=False)
        self.assertEqual(printed, '')
        run.assert_not_called()


class WatchEndsWithItsPanelTest(unittest.TestCase):
    def setUp(self):
        self.folder = Path(tempfile.mkdtemp(prefix='power-watch-'))
        self.addCleanup(shutil.rmtree, self.folder, True)
        self.fakes = self.folder / 'fakes'
        for name, source in FAKES.items():
            (self.fakes / name).parent.mkdir(parents=True, exist_ok=True)
            (self.fakes / name).write_text(source)
        self.log = self.folder / 'watch.log'

    def start_panel(self):
        """Start the throwaway panel and the watch under it; return the panel and what it saw of the
        watch: its pid and first frame."""
        handshake = self.folder / 'handshake.json'
        # Nothing of the desktop session to find: the stand-ins are all the watch can reach, and if the
        # real dbus were ever imported it would find no bus.
        env = {key: value for key, value in os.environ.items() if key not in SESSION}
        env.update(HOME=str(self.folder), XDG_RUNTIME_DIR=str(self.folder))
        with self.log.open('wb') as log:
            panel = subprocess.Popen([sys.executable, '-I', '-c', PANEL, str(handshake), sys.executable, '-I', '-c',
                                      WATCH, str(self.fakes), str(SCRIPT)],
                                     stdout=subprocess.DEVNULL, stderr=log, env=env, start_new_session=True)
        self.addCleanup(self.end_session, panel)
        self.assertIsNotNone(wait_for(handshake.exists, 10), 'no first frame from the watch:\n' + self.log.read_text())
        seen = json.loads(handshake.read_text())
        self.assertTrue(seen['frame'], 'the watch ended before its first frame:\n' + self.log.read_text())
        return panel, seen

    @staticmethod
    def end_session(panel):
        """Whatever the test left running (the panel, a watch that outlived it) goes with its session."""
        try:
            os.killpg(panel.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        panel.wait()

    def test_watch_exits_when_its_panel_is_killed(self):
        panel, watch = self.start_panel()
        self.assertEqual(json.loads(watch['frame']), {'available': True, 'keep_awake': False, 'state': 'inactive'})
        time.sleep(0.3)                             # a watch that was going to end on its own would have
        self.assertTrue(running(watch['pid']), 'the watch ended on its own:\n' + self.log.read_text())
        self.assertEqual(stat_fields(watch['pid'])[1], panel.pid)
        panel.kill()
        panel.wait()
        self.assertIsNotNone(wait_for(lambda: not running(watch['pid']), 3), 'the watch outlived its panel')


if __name__ == '__main__':
    unittest.main()
