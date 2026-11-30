"""Desktop instances are addressed by pid, found by exact config_path, never by `quickshell ipc --path`.
A fake quickshell on PATH lists another instance (the wallpaper) filed under the same path first.

    python3 -m unittest tests.test_instance_addressing
"""
import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / 'home/.local/bin'

FAKE = r'''#!/usr/bin/python3
import json, os, sys
a = sys.argv[1:]
with open(os.environ['FAKE_LOG'], 'a') as f: f.write(json.dumps(a) + '\n')
if a[:1] == ['list']:
    print(json.dumps(json.loads(os.environ['FAKE_LIST'])))
elif a[:1] == ['ipc']:
    if '--path' in a: sys.exit(7)
    sys.exit(0 if a[a.index('--pid') + 1] == os.environ['FAKE_OK_PID'] else 9)
else:
    sys.exit(0)
'''


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)
        fake = self.dir / 'quickshell'
        fake.write_text(FAKE)
        fake.chmod(fake.stat().st_mode | stat.S_IXUSR)
        self.log = self.dir / 'log'
        self.app = self.dir / 'ember-calendar'
        self.app.mkdir()
        self.config = self.app / 'shell.qml'
        self.config.write_text('')

    def env(self, listed, ok_pid):
        return dict(os.environ, PATH='%s:%s' % (self.dir, os.environ['PATH']), FAKE_LOG=str(self.log),
                    FAKE_LIST=json.dumps(listed), FAKE_OK_PID=str(ok_pid), XDG_DATA_HOME=str(self.dir),
                    GOOSE_QUICKSHELL=str(self.dir / 'quickshell'))

    def calls(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def crowded(self):
        # The wallpaper (pid 111) is filed under the calendar's path; the calendar itself is pid 222.
        return [{'pid': 111, 'config_path': '/elsewhere/wallpaper.qml', 'path': str(self.config)},
                {'pid': 222, 'config_path': str(self.config)}]


class InstanceIpcTests(Case):
    def run_ipc(self, listed, ok_pid=222):
        return subprocess.run([str(BIN / 'desktop-instance-ipc'), str(self.config), 'call', 'calendar', 'show'],
                              env=self.env(listed, ok_pid), capture_output=True, text=True)

    def test_addresses_the_pid_with_the_exact_config_path(self):
        result = self.run_ipc(self.crowded())
        self.assertEqual(result.returncode, 0)
        ipc = [c for c in self.calls() if c[0] == 'ipc']
        self.assertEqual(ipc, [['ipc', '--pid', '222', 'call', 'calendar', 'show']])

    def test_no_instance_exits_one_without_calling_ipc(self):
        result = self.run_ipc([{'pid': 111, 'config_path': '/elsewhere/wallpaper.qml'}])
        self.assertEqual(result.returncode, 1)
        self.assertFalse([c for c in self.calls() if c[0] == 'ipc'])


class CalendarTests(Case):
    def calendar(self, *args, listed, ok_pid=222):
        return subprocess.run([str(BIN / 'desktop-calendar'), *args], env=self.env(listed, ok_pid),
                              capture_output=True, text=True)

    def test_show_and_open_day_use_the_right_pid(self):
        (self.dir / 'ember-calendar').mkdir(exist_ok=True)
        self.assertEqual(self.calendar(listed=self.crowded()).returncode, 0)
        self.assertEqual(self.calendar('--date', '2026-10-16', listed=self.crowded()).returncode, 0)
        ipc = [c for c in self.calls() if c[0] == 'ipc']
        self.assertEqual(ipc, [['ipc', '--pid', '222', 'call', 'calendar', 'show'],
                               ['ipc', '--pid', '222', 'call', 'calendar', 'openDay', '2026-10-16']])
        self.assertFalse([c for c in self.calls() if '--path' in c and c[0] == 'ipc'])

    def test_starts_an_instance_when_none_is_running(self):
        self.calendar(listed=[{'pid': 111, 'config_path': '/elsewhere/wallpaper.qml'}])
        calls = self.calls()
        self.assertFalse([c for c in calls if c[0] == 'ipc'])
        self.assertIn(['--no-duplicate', '--daemonize', '--path', str(self.config)], calls)


if __name__ == '__main__':
    unittest.main()
