"""Ember Calendar's own checks (home/.local/share/ember-calendar/tests), run from this tree.

Ember keeps its checks next to the app. Each script makes a private D-Bus session and temporary XDG directories,
so nothing here touches the live calendar, its settings or the desktop. The bottom-bar check also copies the dock
from ~/.config/quickshell (read only) into its scratch directory.

    python3 -m unittest tests.test_ember_calendar -v
Skipped without Quickshell, dbus-run-session or node (and the EDS bindings for the Python checks).
"""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import unittest

APP = Path(__file__).resolve().parents[1] / 'home/.local/share/ember-calendar'

# (script, interpreter, required tools, summary line the run must print)
CHECKS = {
    'integration': ('tests/integration.py', sys.executable, (), r'^OK$'),
    'geometry': ('tests/calendar_geometry.js', 'node', (), r'^\d+ passed, 0 failed$'),
    'dates': ('tests/bar-calendar/dates.js', 'node', (), r'^Calendar date/agenda checks: (\d+)/\1 passed$'),
    'editor': ('tests/ui.py', sys.executable, ('quickshell', 'dbus-run-session'),
               r'^Editor checks: (\d+)/\1 passed$'),
    'app': ('tests/ui.py --app', sys.executable, ('quickshell', 'dbus-run-session'),
            r'^Application checks: (\d+)/\1 passed$'),
    'lifecycle': ('tests/lifecycle.py', sys.executable, ('quickshell', 'dbus-run-session'),
                  r'^Application lifecycle checks: (\d+)/\1 passed$'),
    'bar': ('tests/bar-calendar/run.py', sys.executable, ('quickshell', 'dbus-run-session'),
            r'^Bottom-bar calendar checks: (\d+)/\1 passed$'),
}


class EmberCalendarTests(unittest.TestCase):
    def run_check(self, name):
        script, interpreter, tools, summary = CHECKS[name]
        for tool in (interpreter,) + tools:
            if not shutil.which(tool):
                self.skipTest(f'{tool} is not installed')
        if script.endswith('.py') or ' ' in script:
            try:
                import gi
                gi.require_version('EDataServer', '1.2')
            except (ImportError, ValueError):
                if name in ('integration', 'bar'):
                    self.skipTest('the EDS Python bindings are not installed')
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE='1', QT_QPA_PLATFORM='offscreen')
        result = subprocess.run([interpreter, *script.split()], cwd=APP, env=env,
                                capture_output=True, text=True, timeout=300)
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output[-4000:])
        self.assertTrue(re.search(summary, output, re.M), f'no summary line {summary!r}:\n{output[-2000:]}')

    def test_integration(self): self.run_check('integration')
    def test_geometry(self): self.run_check('geometry')
    def test_dates(self): self.run_check('dates')
    def test_editor(self): self.run_check('editor')
    def test_app(self): self.run_check('app')
    def test_lifecycle(self): self.run_check('lifecycle')
    def test_bottom_bar(self): self.run_check('bar')


if __name__ == '__main__':
    unittest.main()
