"""Settings > Desktop > Backgrounds: backend.py opens the picker on one target, and nothing else."""
import importlib.util
from pathlib import Path
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location('settings_backend', Path(__file__).with_name('backend.py'))
backend = importlib.util.module_from_spec(spec)
spec.loader.exec_module(backend)
PICKER = backend.COMMANDS['Backgrounds']


class BackgroundsEntryTests(unittest.TestCase):
    def launch(self, args):
        with patch.object(backend.shutil, 'which', return_value='/usr/bin/true'), \
             patch.object(backend.subprocess, 'Popen') as popen:
            popen.return_value.wait.side_effect = backend.subprocess.TimeoutExpired('picker', 0.15)
            result = backend.execute(args)
        return result, popen.call_args.args[0]

    def test_rows_open_the_picker_on_their_target(self):
        for args, extra in ((['backgrounds'], []),
                            (['backgrounds', 'workspace', '1'], ['--workspace', '1']),
                            (['backgrounds', 'workspace', '999'], ['--workspace', '999']),
                            (['backgrounds', 'default'], ['--default']),
                            (['backgrounds', 'motion'], ['--motion']),
                            (['backgrounds', 'flow', 'current-flow'], ['--flow', 'current-flow'])):
            result, argv = self.launch(args)
            self.assertEqual(argv, PICKER + extra, args)
            self.assertEqual(result, {'ok': True, 'message': 'Opening Backgrounds'})
        self.assertEqual(PICKER[:3], ['uwsm', 'app', '--'])
        self.assertTrue(PICKER[3].endswith('/.local/bin/desktop-background-picker'))

    def test_the_old_open_action_still_opens_it(self):
        result, argv = self.launch(['open', 'Backgrounds'])
        self.assertEqual(argv, PICKER)
        self.assertEqual(result['message'], 'Opening Backgrounds')

    def test_anything_else_is_refused_before_running(self):
        for args in (['backgrounds', 'workspace', '0'], ['backgrounds', 'workspace', '1000'],
                     ['backgrounds', 'workspace', '01'], ['backgrounds', 'workspace', '1;reboot'],
                     ['backgrounds', 'flow', '../x'], ['backgrounds', 'flow', 'a b'], ['backgrounds', 'default', 'x'],
                     ['backgrounds', 'motion', 'off'], ['backgrounds', 'workspace']):
            with patch.object(backend.subprocess, 'Popen') as popen:
                with self.assertRaisesRegex(ValueError, 'Unknown settings action'):
                    backend.execute(args)
                popen.assert_not_called()


if __name__ == '__main__':
    unittest.main()
