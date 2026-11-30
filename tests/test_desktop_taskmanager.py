"""desktop-taskmanager --page: the launcher that focuses the one Task Manager window or starts it, now
on a named page (the palette's "Startup apps" and "Services" entries).

Nothing reaches the desktop: `hyprctl` and `quickshell` are stand-in scripts in a temporary folder that
only write their arguments to a log, and the home folder is temporary.

    python3 -m unittest discover -s tests          # from the repo root
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'home/.local/bin/desktop-taskmanager'

HYPRCTL = """#!/bin/sh
echo "hyprctl $*" >> "$LOG"
case "$1" in
  clients) cat "$CLIENTS" ;;
  dispatch) exit "${DISPATCH_RC:-0}" ;;
esac
"""
QUICKSHELL = """#!/bin/sh
echo "quickshell $* [page=${GOOSE_TASKMANAGER_PAGE-unset}]" >> "$LOG"
case "$1" in ipc) exit "${IPC_RC:-0}" ;; esac
exit 0
"""

WINDOW = [{'class': 'goose-taskmanager', 'initialClass': 'goose-taskmanager', 'mapped': True, 'address': '0xabc123',
           'pid': 4242}]


class DesktopTaskmanager(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='tm-launch-')
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        (root / 'bin').mkdir()
        (root / 'home').mkdir()
        for name, text in (('hyprctl', HYPRCTL), ('quickshell', QUICKSHELL)):
            path = root / 'bin' / name
            path.write_text(text)
            path.chmod(0o755)
        self.log = root / 'log'
        self.log.write_text('')
        self.clients = root / 'clients.json'
        self.set_clients([])

    def set_clients(self, clients):
        self.clients.write_text(json.dumps(clients))

    def run_script(self, *args, extra_env=None):
        env = {'PATH': str(Path(self.tmp.name) / 'bin') + ':/usr/bin:/bin', 'HOME': str(Path(self.tmp.name) / 'home'),
               'LOG': str(self.log), 'CLIENTS': str(self.clients)}
        env.update(extra_env or {})
        result = subprocess.run([sys.executable, '-I', str(SCRIPT), *args], capture_output=True, text=True,
                                env=env, timeout=20)
        return result, [line for line in self.log.read_text().splitlines()]

    def starts(self, lines):
        return [line for line in lines if line.startswith('quickshell --no-duplicate')]

    def ipc(self, lines):
        return [line for line in lines if line.startswith('quickshell ipc')]

    def test_without_a_window_it_starts_one_on_the_default_page(self):
        result, lines = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.starts(lines)), 1)
        self.assertIn('--daemonize', self.starts(lines)[0])
        self.assertIn('--path', self.starts(lines)[0])
        self.assertTrue(self.starts(lines)[0].endswith('[page=unset]'), lines)

    def test_a_page_in_the_environment_is_not_inherited_without_the_option(self):
        result, lines = self.run_script(extra_env={'GOOSE_TASKMANAGER_PAGE': 'gpu'})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.starts(lines)[0].endswith('[page=unset]'), lines)

    def test_without_a_window_the_page_goes_to_the_new_one(self):
        for page in ('startup', 'services', 'processes', 'cpu', 'network'):
            self.log.write_text('')
            result, lines = self.run_script('--page', page)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(len(self.starts(lines)), 1)
            self.assertTrue(self.starts(lines)[0].endswith('[page=%s]' % page), lines)
            self.assertEqual(self.ipc(lines), [])

    def test_the_equals_form_works(self):
        result, lines = self.run_script('--page=services')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.starts(lines)[0].endswith('[page=services]'), lines)

    def test_an_open_window_is_sent_to_the_page_then_focused(self):
        self.set_clients(WINDOW)
        result, lines = self.run_script('--page', 'startup')
        self.assertEqual(result.returncode, 0, result.stderr)
        ipc = self.ipc(lines)
        self.assertEqual(len(ipc), 1)
        # By the window's pid (never --path), and `--` so Quickshell's own `ipc show` doesn't swallow it.
        self.assertIn('ipc --pid 4242 call taskmanager -- show startup', ipc[0])
        self.assertNotIn('--path', ipc[0])
        self.assertEqual(self.starts(lines), [])
        focus = [i for i, line in enumerate(lines) if line.startswith('hyprctl dispatch')]
        self.assertEqual(len(focus), 1)
        self.assertIn('address:0xabc123', lines[focus[0]])
        # The page first, so the window already shows it when it comes forward.
        self.assertLess(lines.index(ipc[0]), focus[0])

    def test_an_open_window_without_a_page_is_only_focused(self):
        self.set_clients(WINDOW)
        result, lines = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.ipc(lines), [])
        self.assertEqual(self.starts(lines), [])
        self.assertEqual(len([line for line in lines if line.startswith('hyprctl dispatch')]), 1)

    def test_an_old_window_without_the_show_handler_is_still_focused(self):
        self.set_clients(WINDOW)
        result, lines = self.run_script('--page', 'services', extra_env={'IPC_RC': '1'})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.starts(lines), [])
        self.assertEqual(len([line for line in lines if line.startswith('hyprctl dispatch')]), 1)

    def test_a_window_that_cannot_be_focused_falls_back_to_starting(self):
        self.set_clients(WINDOW)
        result, lines = self.run_script('--page', 'startup', extra_env={'DISPATCH_RC': '1'})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.starts(lines)), 1)
        self.assertTrue(self.starts(lines)[0].endswith('[page=startup]'), lines)

    def test_another_windows_class_is_not_ours(self):
        self.set_clients([{'class': 'foot', 'initialClass': 'foot', 'mapped': True, 'address': '0x1'}])
        result, lines = self.run_script('--page', 'startup')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.ipc(lines), [])
        self.assertEqual(len(self.starts(lines)), 1)

    def test_an_unmapped_or_oddly_addressed_window_is_not_used(self):
        for client in ({'mapped': False, 'address': '0xabc'}, {'mapped': True, 'address': '0xabc"; evil'}):
            self.log.write_text('')
            self.set_clients([dict(WINDOW[0], **client)])
            result, lines = self.run_script('--page', 'startup')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(self.ipc(lines), [], client)
            self.assertEqual([line for line in lines if line.startswith('hyprctl dispatch')], [], client)

    def test_hyprland_not_answering_still_starts_it(self):
        (Path(self.tmp.name) / 'bin/hyprctl').unlink()
        result, lines = self.run_script('--page', 'startup')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.starts(lines)), 1)

    def test_an_unknown_page_is_refused_before_anything_runs(self):
        for bad in ('bogus', '', 'perf:cpu', '../x', 'startup;rm', 'APPS'):
            self.log.write_text('')
            result, lines = self.run_script('--page', bad)
            self.assertNotEqual(result.returncode, 0, bad)
            self.assertEqual(lines, [], bad)
            self.assertIn('unknown page', result.stderr)

    def test_stray_or_repeated_arguments_are_refused(self):
        for args in (('--page',), ('startup',), ('--page', 'startup', '--page', 'apps'), ('--page', 'cpu', '--x'),
                     ('--page=cpu', '--page=gpu')):
            self.log.write_text('')
            result, lines = self.run_script(*args)
            self.assertNotEqual(result.returncode, 0, args)
            self.assertEqual(lines, [], args)
            self.assertIn('usage', result.stderr)

    def test_every_page_the_palette_uses_is_accepted(self):
        catalogue = json.loads((ROOT / 'home/.local/share/xhr1s-desktop/commands.json').read_text())
        used = []
        for entry in catalogue['commands']:
            argv = entry.get('argv') or []
            if argv and argv[0].endswith('desktop-taskmanager') and len(argv) > 1:
                self.assertEqual(argv[1], '--page', entry['id'])
                used.append(argv[2])
        self.assertEqual(sorted(used), ['services', 'startup'])
        for page in used:
            self.log.write_text('')
            result, _ = self.run_script('--page', page)
            self.assertEqual(result.returncode, 0, result.stderr)


class PaletteGlyphs(unittest.TestCase):
    """Each Task Manager entry has its own glyph, and none repeats another entry's (TM-42)."""

    def glyphs(self):
        import ast
        tree = ast.parse((ROOT / 'home/.local/bin/desktop-commands').read_text())
        for node in tree.body:
            if isinstance(node, ast.Assign) and getattr(node.targets[0], 'id', '') == 'ACTION_GLYPHS':
                return ast.literal_eval(node.value)
        self.fail('ACTION_GLYPHS not found')

    def test_startup_and_services_have_their_own_glyphs(self):
        glyphs = self.glyphs()
        self.assertEqual(glyphs['system.startup'], 'power')
        self.assertEqual(glyphs['system.services'], 'wrench')
        self.assertEqual(glyphs['system.taskmanager'], 'activity')

    def test_the_glyphs_exist_in_the_icon_set(self):
        data = (ROOT / 'home/.local/lib/goose-style/GooseIconData.js').read_text()
        for name in ('power', 'wrench', 'circle-check', 'activity'):
            self.assertIn('"%s"' % name, data, name)


if __name__ == '__main__':
    unittest.main()
