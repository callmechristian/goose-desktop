"""Settings > Help > Maintenance > Task manager: the row opens the app, with the same wording, glyph and
shortcut as the action palette, and only through the fixed launcher."""
import importlib.util
import json
from pathlib import Path
import re
import unittest
from unittest.mock import patch


HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('settings_backend', HERE / 'backend.py')
backend = importlib.util.module_from_spec(spec)
spec.loader.exec_module(backend)
LOCAL = HERE.parents[1]               # .local (in the repo: home/.local)


def catalogue_entry(ident):
    data = json.loads((LOCAL / 'share/xhr1s-desktop/commands.json').read_text())
    return next(entry for entry in data['commands'] if entry['id'] == ident)


class TaskManagerEntryTests(unittest.TestCase):
    def test_it_is_a_help_action_before_the_upgrade(self):
        help_group = next(group for group in backend.LEGACY['GROUPS'] if group[0] == 'Help')
        actions = help_group[3]
        self.assertIn('Task manager', actions)
        self.assertLess(actions.index('Task manager'), actions.index('System upgrade'))

    def test_it_has_a_description_and_a_launcher(self):
        self.assertIn('Task manager', backend.DESCRIPTIONS)
        self.assertTrue(backend.DESCRIPTIONS['Task manager'].strip())
        argv = backend.COMMANDS['Task manager']
        self.assertEqual(argv[:3], ['uwsm', 'app', '--'])
        self.assertEqual(len(argv), 4)
        self.assertTrue(argv[3].endswith('/.local/bin/desktop-taskmanager'))

    def test_the_launcher_is_the_palettes_and_is_allowed(self):
        palette = catalogue_entry('system.taskmanager')['argv']
        self.assertEqual(palette, [backend.COMMANDS['Task manager'][3]])
        commands = (LOCAL / 'bin/desktop-commands').read_text()
        self.assertIn("'desktop-taskmanager'", commands)
        self.assertTrue((LOCAL / 'bin/desktop-taskmanager').is_file())

    def test_the_row_matches_the_palettes_shortcut_and_glyph(self):
        keys = catalogue_entry('system.taskmanager')['keys']
        qml = (HERE / 'main.qml').read_text()
        line = next(line for line in qml.splitlines() if line.strip().startswith('"Task manager":'))
        self.assertIn('keys: "%s"' % keys[0], line)
        self.assertIn('icon: "activity"', line)
        self.assertIn('section: "Maintenance"', line)
        self.assertRegex(line, r'keywords: "[^"]*\bfrozen\b[^"]*\bkill\b|keywords: "[^"]*\bkill\b[^"]*\bfrozen\b')

    def test_opening_runs_the_launcher_and_nothing_else(self):
        argv = backend.COMMANDS['Task manager']
        with patch.object(backend.shutil, 'which', return_value='/usr/bin/true'), \
             patch.object(backend.subprocess, 'Popen') as popen:
            popen.return_value.wait.side_effect = backend.subprocess.TimeoutExpired('app', 0.15)
            result = backend.execute(['open', 'Task manager'])
        self.assertEqual(popen.call_args.args[0], argv)
        self.assertEqual(result, {'ok': True, 'message': 'Opening Task manager'})

    def test_it_is_an_open_row_not_an_in_place_action(self):
        self.assertNotIn('Task manager', backend.RUN)

    def test_a_missing_launcher_is_refused_before_running(self):
        with patch.object(backend.shutil, 'which', return_value=None), \
             patch.object(backend.subprocess, 'Popen') as popen:
            with self.assertRaisesRegex(ValueError, 'unavailable'):
                backend.execute(['open', 'Task manager'])
            popen.assert_not_called()


if __name__ == '__main__':
    unittest.main()
