"""The dock's background apps slot, front to back: the real model and popover card in a real Quickshell (offscreen), in front of
the real helper (home/.local/lib/goose-taskmanager/background.py) on the sampler tests' fake machine.

The two lanes have their own tests (tests/test_background_apps.py for the helper, tests/test_background_apps_ui.py and
tests/qml/tst_background_apps.qml for the model and the card), each against a stand-in for the other. This is the one place
where the protocol is not a stand-in: the snapshots, results and errors the model parses are what the helper prints, and
the commands the helper obeys are what the model writes.

  everything  the model starts the helper as it starts desktop-background-apps (a wrapper script around
              tests/fixtures/background_apps_real_helper.py, which is background.py with its effects faked). It lists Bitwarden, Steam,
              Docker Engine and Ollama; a refresh counts Docker's containers afresh; Quit, the question Docker asks, the question
              Steam asks while it runs a game, Steam's recipe, a refusal from the system, a request that is not met (Still running,
              Force quit), and a quit for an app that closed first all run through the popover's buttons. The helper records each signal, `systemctl`, program start and
              steering command it was asked for; this test compares that record with what a person's clicks should have caused.
  shell dies  Quickshell is killed with SIGKILL, as a deploy kills the shell: its helper must be gone within two seconds.

Nothing real is signalled, stopped or started: the helper's effects are fakes, no Hyprland, systemd or Docker is asked, and the
session bus is a private one.

    python3 -m unittest tests.test_background_apps_integration -v
Skipped without Quickshell and dbus-daemon.
"""
import importlib.util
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

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / 'tests/fixtures'
STEAM = 'scope:app-Hyprland-desktop\\x2dcommands-13863e01.scope'  # the key of Steam's scope: a literal backslash


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


ui = load('background_apps_ui_scenarios', ROOT / 'tests/test_background_apps_ui.py')  # the way to run a fixture offscreen

# A Quickshell that only starts the model: its helper runs, and nothing else happens until the test ends it.
IDLE = '''
import QtQuick
import QtQuick.Controls
ApplicationWindow {
    visible: true
    width: 100
    height: 100
    BackgroundAppsModel {
        id: feed
        helper: "FAKE_HELPER"
        onConnectedChanged: if (connected) console.log("CONNECTED")
    }
    Timer { interval: 60000; running: true; onTriggered: Qt.exit(1) }
}
'''


def running(pid):
    try:
        return Path('/proc/%d/stat' % pid).read_text().rsplit(')', 1)[1].split()[0] != 'Z'
    except OSError:
        return False


def wait_for(condition, seconds):
    """Seconds until `condition()` held, or None if it still did not after `seconds`."""
    started = time.monotonic()
    while time.monotonic() - started < seconds:
        if condition():
            return time.monotonic() - started
        time.sleep(0.01)
    return None


@unittest.skipUnless(ui.QUICKSHELL and ui.DBUS_DAEMON, 'needs quickshell and dbus-daemon')
class BackgroundAppsFrontToBack(unittest.TestCase):
    def setUp(self):
        self.folder = Path(tempfile.mkdtemp(prefix='bgapps-'))
        self.addCleanup(shutil.rmtree, self.folder, True)
        self.runtime = Path(tempfile.mkdtemp(prefix='goose-qs-rt-', dir='/tmp'))
        self.addCleanup(shutil.rmtree, self.runtime, True)
        os.chmod(self.runtime, 0o700)
        address, bus = ui.start_private_bus(self.folder, self.runtime)
        self.addCleanup(os.kill, bus, signal.SIGTERM)
        ui.surface(self.folder / 'surface')
        # What the model starts: the real helper's code, on the fake machine, under a name of its own.
        self.helper = self.folder / 'desktop-background-apps'
        self.helper.write_text('#!/bin/sh\nexec %s -I %s\n' % (sys.executable, FIXTURES / 'background_apps_real_helper.py'))
        self.helper.chmod(0o755)
        self.log = self.folder / 'helper.log'
        self.env = ui.quickshell_environment(self.runtime, self.folder / 'home', address)
        self.env['BACKGROUND_HOST_LOG'] = str(self.log)

    def calls(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def test_the_popover_and_the_helper_agree_from_the_click_to_the_closed_popover(self):
        main = (FIXTURES / 'background_apps_integration.qml').read_text().replace('FAKE_HELPER', str(self.helper))
        code, logs = ui.run_quickshell(self.folder, main, self.env)
        stderr = Path(str(self.log) + '.stderr')
        extra = '\nthe helper said: ' + stderr.read_text() if stderr.exists() else ''
        failed = [line for line in logs.splitlines() if 'FAIL' in line]
        bad = [line.strip() for line in logs.splitlines() if any(word in line for word in ui.BAD_OUTPUT)
               and 'PASS' not in line and 'FAIL' not in line]
        self.assertEqual((code, failed, bad), (0, [], []), logs[-4000:] + extra)
        self.assertIn('ALL PASSED', logs)

        # What the helper answered each request with, as it logged it (one line per action): the model drops an error with its
        # app, so the last one, a quit for an app that had closed, is told apart from a refusal here.
        said = stderr.read_text().splitlines() if stderr.exists() else []
        answers = [match.groups() for match in map(re.compile(r'^sampler: (quit|force) (\S+) -> (\S+)$').match, said) if match]
        bitwarden, ollama = 'scope:app-Hyprland-bitwarden-1111.scope', 'svc:ollama.service'
        self.assertEqual(answers, [('quit', 'svc:docker.service', 'ok'), ('quit', STEAM, 'ok'), ('quit', ollama, 'failed'),
                                   ('quit', bitwarden, 'ok'), ('force', bitwarden, 'ok'), ('quit', ollama, 'gone')], extra)

        calls = [call for call in self.calls() if call['call'] not in ('start', 'exit')]
        steam = '/usr/bin/steam'
        self.assertEqual(calls, [
            {'call': 'sim', 'cmd': {'op': 'sim', 'do': 'containers', 'n': 3}},
            {'call': 'systemctl', 'args': ['--user', 'stop', '--no-block', 'docker.service']},   # Stop, after the question
            {'call': 'sim', 'cmd': {'op': 'sim', 'do': 'game', 'name': 'Warframe'}},
            {'call': 'spawn', 'argv': [steam, '-shutdown']},                                       # Steam's own way out, once it was asked
            {'call': 'systemctl', 'args': ['--user', 'stop', '--no-block', 'ollama.service']},     # refused
            {'call': 'sim', 'cmd': {'op': 'sim', 'do': 'stubborn', 'app': 'bitwarden'}},
            {'call': 'kill', 'app': 'bitwarden', 'pid': 710, 'sig': 'SIGTERM'},                   # the root only
            {'call': 'kill', 'app': 'bitwarden', 'pid': 710, 'sig': 'SIGKILL'},                   # Force quit: every member
            {'call': 'kill', 'app': 'bitwarden', 'pid': 711, 'sig': 'SIGKILL'},
            {'call': 'sim', 'cmd': {'op': 'sim', 'do': 'vanish', 'app': 'ollama'}},               # and no systemctl for it: it had left
        ], 'what the helper was asked to do' + extra)

    def test_a_shell_that_is_killed_takes_its_helper_with_it(self):
        main = IDLE.replace('FAKE_HELPER', str(self.helper))
        (self.folder / 'surface/main.qml').write_text(main)
        shell = subprocess.Popen([ui.QUICKSHELL, '-p', str(self.folder / 'surface/main.qml'), '--no-color'], env=self.env,
                                 stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)

        def end_session():
            try:
                os.killpg(shell.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            shell.wait()
            shell.stdout.close()

        self.addCleanup(end_session)
        self.assertIsNotNone(wait_for(lambda: any(call['call'] == 'start' for call in self.calls()), 30),
                             'the helper never started (it is started by the model)')
        start = [call for call in self.calls() if call['call'] == 'start'][0]
        helper = start['pid']
        self.assertEqual(start['parent'], shell.pid, 'the helper is a direct child of the shell: what its parent-death signal follows')
        self.assertTrue(running(helper))
        time.sleep(0.5)                             # it is in its loop, not just starting
        self.assertTrue(running(helper), 'the helper ended on its own')
        shell.kill()
        shell.wait()
        gone = wait_for(lambda: not running(helper), 2)
        self.assertIsNotNone(gone, 'the helper outlived the shell that was killed')


if __name__ == '__main__':
    unittest.main()
