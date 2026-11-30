#!/usr/bin/env python3
"""desktop-background-picker with a fake `quickshell` and a fake `hyprctl` on PATH: it starts the
picker on a target, or asks the one already open (found by its exact config file) to open that
target and focuses its window; bad targets are refused. A scratch HOME and runtime directory; no
real Quickshell or Hyprland is reached (the fake hyprctl answers, and without a Hyprland
session the launcher never calls it).

    python3 -m unittest test_launcher
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
LAUNCHER = HERE.parent.parent.parent / 'home/.local/bin/desktop-background-picker'
FAKE = r'''#!/usr/bin/python3
import json, os, sys
record = os.environ["FAKE_RECORD"]
if sys.argv[1:4] == ["list", "--all", "--json"]:
    print(os.environ.get("FAKE_INSTANCES", "[]"))
    sys.exit(0)
with open(record, "a") as stream:
    stream.write(json.dumps({"argv": sys.argv[1:], "target": os.environ.get("GOOSE_BACKGROUND_TARGET"),
                             "imports": os.environ.get("QML_IMPORT_PATH", "")}) + "\n")
sys.exit(int(os.environ.get("FAKE_IPC_CODE", "0")) if sys.argv[1:2] == ["ipc"] else 0)
'''
FAKE_HYPRCTL = r'''#!/usr/bin/python3
import json, os, sys
if sys.argv[1:3] == ["clients", "-j"]:
    print(os.environ.get("FAKE_CLIENTS", "[]"))
    sys.exit(0)
with open(os.environ["FAKE_RECORD"], "a") as stream:
    stream.write(json.dumps({"hyprctl": sys.argv[1:]}) + "\n")
'''


class Launcher(unittest.TestCase):
    def setUp(self):
        self.temp = Path(tempfile.mkdtemp(prefix='picker-launcher-'))
        self.home = self.temp / 'home'
        self.config = self.home / '.config/xhr1s-backgrounds/picker/shell.qml'
        self.config.parent.mkdir(parents=True)
        self.config.write_text('// picker\n')
        bin_dir = self.temp / 'bin'
        bin_dir.mkdir()
        (bin_dir / 'quickshell').write_text(FAKE)
        (bin_dir / 'quickshell').chmod(0o755)
        (bin_dir / 'hyprctl').write_text(FAKE_HYPRCTL)
        (bin_dir / 'hyprctl').chmod(0o755)
        (self.temp / 'run').mkdir(mode=0o700)
        self.record = self.temp / 'record.jsonl'
        self.env = {'HOME': str(self.home), 'PATH': f'{bin_dir}:/usr/bin:/bin', 'XDG_RUNTIME_DIR': str(self.temp / 'run'),
                    'FAKE_RECORD': str(self.record)}

    def tearDown(self):
        shutil.rmtree(self.temp)

    def run_launcher(self, *args, **extra):
        return subprocess.run([sys.executable, str(LAUNCHER), *args], env=dict(self.env, **extra),
                              capture_output=True, text=True, timeout=30)

    def calls(self):
        return [json.loads(line) for line in self.record.read_text().splitlines()] if self.record.exists() else []

    def test_starts_the_picker_on_a_target(self):
        for args, target in (([], ''), (['--workspace', '1'], 'workspace:1'), (['--default'], 'default'),
                             (['--flow', 'orbit'], 'flow:orbit'), (['--motion'], 'motion')):
            self.record.unlink(missing_ok=True)
            result = self.run_launcher(*args)
            self.assertEqual(result.returncode, 0, result.stderr)
            [call] = self.calls()
            self.assertEqual(call['argv'], ['-p', str(self.config)], 'never --no-duplicate or a --path lookup')
            self.assertEqual(call['target'], target)
            self.assertTrue(call['imports'].startswith(str(self.home / '.config/xhr1s-backgrounds/native')))

    def test_an_open_picker_opens_the_target_instead(self):
        instances = json.dumps([{'config_path': str(self.config), 'pid': 4242},
                                {'config_path': str(self.home / 'other/shell.qml'), 'pid': 4343}])
        result = self.run_launcher('--workspace', '2', FAKE_INSTANCES=instances)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([call['argv'] for call in self.calls()],
                         [['ipc', '--pid', '4242', 'call', 'background-picker', 'open', 'workspace:2']],
                         'outside a Hyprland session nothing else runs')
        self.record.unlink()
        self.run_launcher(FAKE_INSTANCES=instances)
        self.assertEqual(self.calls()[0]['argv'][-1], 'current', 'no target only raises it')

    def test_an_open_picker_comes_forward(self):
        # Hyprland ignores the window's own activation request: the launcher focuses it by pid.
        instances = json.dumps([{'config_path': str(self.config), 'pid': 4242}])
        clients = json.dumps([
            {'pid': 999, 'mapped': True, 'title': 'Backgrounds', 'address': '0xdead'},       # another app
            {'pid': 4242, 'mapped': True, 'title': 'Choose an image', 'address': '0xbbbb'},  # its file chooser
            {'pid': 4242, 'mapped': True, 'title': 'Backgrounds', 'address': '0x5a5a'},
        ])
        for args in (('--workspace', '1'), ()):
            self.record.unlink(missing_ok=True)
            result = self.run_launcher(*args, FAKE_INSTANCES=instances, FAKE_CLIENTS=clients,
                                       HYPRLAND_INSTANCE_SIGNATURE='fake')
            self.assertEqual(result.returncode, 0, result.stderr)
            calls = self.calls()
            self.assertEqual(calls[0]['argv'][:4], ['ipc', '--pid', '4242', 'call'], args)
            self.assertEqual(calls[1:], [{'hyprctl': ['dispatch', 'hl.dsp.focus({window="address:0x5a5a"})']}], args)
        # A picker without a mapped window yet (still starting): nothing to focus, no dispatch.
        self.record.unlink()
        result = self.run_launcher('--workspace', '1', FAKE_INSTANCES=instances, HYPRLAND_INSTANCE_SIGNATURE='fake',
                                   FAKE_CLIENTS=json.dumps([{'pid': 4242, 'mapped': False, 'address': '0x1'}]))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.calls()), 1, 'only the IPC call')

    def test_a_new_picker_needs_no_focus(self):
        result = self.run_launcher('--workspace', '1', HYPRLAND_INSTANCE_SIGNATURE='fake',
                                   FAKE_CLIENTS=json.dumps([{'pid': 1, 'mapped': True, 'address': '0x1'}]))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([call.get('argv') for call in self.calls()], [['-p', str(self.config)]])

    def test_bad_targets_are_refused(self):
        for args in (['--workspace', '0'], ['--workspace', '1000'], ['--workspace', 'x'], ['--flow', 'a/b'],
                     ['--default', '--motion'], ['extra']):
            result = self.run_launcher(*args)
            self.assertEqual(result.returncode, 2, args)
            self.assertEqual(self.calls(), [], args)


class ProcessLookup(unittest.TestCase):
    """quickshell_process() against a scratch /proc."""
    def setUp(self):
        from importlib.machinery import SourceFileLoader
        import importlib.util
        loader = SourceFileLoader('picker_launcher', str(LAUNCHER))
        spec = importlib.util.spec_from_loader('picker_launcher', loader)
        self.launcher = importlib.util.module_from_spec(spec)
        loader.exec_module(self.launcher)
        self.proc = Path(tempfile.mkdtemp(prefix='picker-proc-'))

    def tearDown(self):
        shutil.rmtree(self.proc)

    def entry(self, pid, exe):
        base = self.proc / str(pid)
        base.mkdir()
        (base / 'exe').symlink_to(exe)
        (base / 'cmdline').write_bytes(b'/usr/bin/quickshell\0-p\0/x/shell.qml\0')
        (base / 'environ').write_bytes(b'HOME=/x\0')
        (base / 'cwd').symlink_to('/')

    def test_a_picker_whose_binary_an_upgrade_replaced_still_counts(self):
        self.entry(41, '/usr/bin/quickshell (deleted)')
        self.entry(42, '/usr/bin/python3')
        found = self.launcher.quickshell_process(41, proc=str(self.proc))
        self.assertEqual(found[0], ['/usr/bin/quickshell', '-p', '/x/shell.qml'])
        self.assertIsNone(self.launcher.quickshell_process(42, proc=str(self.proc)))


if __name__ == '__main__':
    unittest.main()
