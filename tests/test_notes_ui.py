"""The dock's Notes button and browser, under a real Quickshell, offscreen: the button, its popover and the model.

tests/fixtures/notes_browser.qml runs on its own private Quickshell with a private runtime directory, a scratch HOME,
no display, no Wayland or Hyprland and no session or system bus. Nothing reaches the desktop: the notes model runs
in test mode (the fixture hands it what `desktop-notes browse` prints) and the windows are fake objects. It drives the
button and its real PopupWindow the way a person would: the marks under the icon, the tooltip, the read when the popover
opens and again when a note window changes, every note with the state of its window (on screen, on another workspace,
minimized, closed), the search (title and preview, accents and case folded), the cursor on Up and Down, Enter on a note
with a window and on a closed one, Esc clearing the search and then closing, New note and All notes, the legend, the empty
states and the notice when the notes cannot be read.

  process  The real model with a stand-in `desktop-notes` that prints a listing: the read starts when the popover opens,
           a listing that fails shows the notice, Try again reads again, and a note made in a (private) notes folder is
           one more read while a browser is open and nothing at all while none is (the folder is watched, not polled).
  dock     DesktopDock.qml and shell.qml: where the button sits, that an open popover keeps the island up, and that note
           windows are left out of the dock's apps.

The renders (tests/fixtures/notes_render_*.qml: the button's looks, and the card with notes on screen, elsewhere, minimized and
closed, with a search typed, empty and failed) go through uishot (~/goose-agent/validation/uishot.py, or $UISHOT) with
--strict, and no WARN line may appear. NOTES_RENDERS=DIR keeps the PNGs there.

The pure logic has its own checks (tests/qml/tst_notes.qml).

    python3 -m unittest tests.test_notes_ui -v
Skipped without Quickshell (the renders also without uishot).
"""
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SHELL = ROOT / 'home/.config/quickshell'
FIXTURES = ROOT / 'tests/fixtures'
UISHOT = next((path for path in (Path(os.environ['UISHOT']) if os.environ.get('UISHOT') else None,
                                 Path.home() / 'goose-agent/validation/uishot.py',
                                 Path.home() / 'goose-agent-rebuild/validation/uishot.py') if path and path.exists()), Path('/nonexistent'))
RENDERS = {'notes-button.png': 'notes_render_button.qml', 'notes-browser.png': 'notes_render_browser.qml',
           'notes-browser-search.png': 'notes_render_browser.qml', 'notes-browser-125.png': 'notes_render_browser.qml',
           'notes-browser-empty.png': 'notes_render_browser.qml', 'notes-browser-error.png': 'notes_render_browser.qml',
           'notes-browser-loading.png': 'notes_render_browser.qml'}
# A render made from another one's fixture: the texts to change in it.
VARIANTS = {'notes-browser-search.png': [('readonly property string typed: ""', 'readonly property string typed: "eggs"')],
            'notes-browser-125.png': [('readonly property real interfaceScale: 1.0', 'readonly property real interfaceScale: 1.25')],
            'notes-browser-empty.png': [('readonly property string scene: "notes"', 'readonly property string scene: "empty"')],
            'notes-browser-error.png': [('readonly property string scene: "notes"', 'readonly property string scene: "error"')],
            'notes-browser-loading.png': [('readonly property string scene: "notes"', 'readonly property string scene: "loading"')]}


def _harness():
    """The background apps UI test's helpers: the shell's files with the repo's kit, a bare environment."""
    loader = importlib.machinery.SourceFileLoader('notes_ui_harness', str(ROOT / 'tests/test_background_apps_ui.py'))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True
    try:
        loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = keep
    return module


harness = _harness()


class NotesUi(unittest.TestCase):
    def run_fixture(self, text, helpers=None, allowed=()):
        """The fixture `text` on a private Quickshell; `helpers` maps a placeholder in it to the text of a script that stands
        in for desktop-notes (written to the sandbox, never anything of the user's). NOTES_FOLDER in it is an empty private
        folder, the notes folder of the fixture."""
        with tempfile.TemporaryDirectory(prefix='notes-ui-') as folder:
            folder = Path(folder)
            (folder / 'notes').mkdir()
            text = text.replace('NOTES_FOLDER', str(folder / 'notes'))
            runtime = Path(tempfile.mkdtemp(prefix='goose-qs-rt-', dir='/tmp'))
            try:
                os.chmod(runtime, 0o700)
                harness.surface(folder / 'surface')
                env = harness.quickshell_environment(runtime, folder / 'home', 'unix:path=%s/no-session-bus' % runtime)
                for name, script in (helpers or {}).items():
                    path = folder / name.lower()
                    path.write_text(script)
                    os.chmod(path, 0o755)
                    text = text.replace(name, str(path))
                code, logs = harness.run_quickshell(folder, text, env)
            finally:
                shutil.rmtree(runtime, ignore_errors=True)
        failed = [line for line in logs.splitlines() if 'FAIL' in line]
        allowed = ('does not support setting window masks',) + tuple(allowed)    # the offscreen platform cannot cut an input mask
        bad = [line.strip() for line in logs.splitlines() if any(word in line for word in harness.BAD_OUTPUT)
               and 'PASS' not in line and 'FAIL' not in line and not any(word in line for word in allowed)]
        self.assertEqual((code, failed, bad), (0, [], []), logs[-4000:])
        self.assertIn('ALL PASSED', logs)
        return logs

    @unittest.skipUnless(harness.QUICKSHELL, 'needs quickshell')
    def test_the_button_and_the_browser_follow_the_notes_and_their_windows(self):
        self.run_fixture((FIXTURES / 'notes_browser.qml').read_text())

    @unittest.skipUnless(harness.QUICKSHELL, 'needs quickshell')
    def test_the_model_reads_the_notes_with_the_helper_only_while_a_browser_is_open(self):
        listing = json.dumps({'version': 1, 'notes': [
            {'name': '2026-10-22-100000-aaaaaa.md', 'key': 'aaaaaa', 'title': 'Shopping list', 'preview': 'milk \u00b7 eggs',
             'edited': 1760000000, 'open': True, 'workspace': 3},
            {'name': 'plain.md', 'key': 'plain', 'title': 'Plain', 'preview': '', 'edited': 1750000000, 'open': False,
             'workspace': 0}]})
        self.run_fixture((FIXTURES / 'notes_process.qml').read_text(), helpers={
            'FAKE_GOOD': '#!/bin/sh\n[ "$1" = browse ] || exit 3\ncat <<\'END\'\n%s\nEND\n' % listing,
            'FAKE_FAIL': '#!/bin/sh\necho "boom" >&2\nexit 1\n',
            'FAKE_JUNK': '#!/bin/sh\necho "not json"\n'}, allowed=('Process failed to start',))

    def test_the_dock_has_the_button_after_the_tools_and_leaves_note_windows_out_of_its_apps(self):
        dock = (SHELL / 'DesktopDock.qml').read_text()
        shell = (SHELL / 'shell.qml').read_text()
        self.assertRegex(dock, r'(?s)DesktopUtilities \{.*?\n            \}\n(?:\s*//.*\n)+\s*NotesSlot \{\s*id: notesControls',
                         'the button comes right after the desktop tools')
        status = re.search(r'readonly property bool statusPopupOpen: (.*?)\n\n', dock, re.S).group(1)
        self.assertIn('notesControls.popupVisible', status, 'an open Notes popover keeps the island up')
        # Any layer that unmaps takes the keyboard (and so the popover) away: the edge cue stays while the dock is up.
        hints = re.search(r'id: proximityHints\n(.*?)\n                PanelHint \{', shell, re.S).group(1)
        self.assertIn('visible: leftReveal.overlay && (screenScope.proximitySegment !== "" || panel.visible)', hints,
                      'the edge cue never unmaps under an open popover')
        self.assertRegex(dock, r'onWindowRequested: window => dock\.activateWindow\(window, ""\)', 'a note is shown, never minimized')
        self.assertRegex(shell, r'windows: Notes\.withoutNotes\(Minimized\.dockWindows\(Hyprland\.toplevels\.values, panel\.workspace\)\)')
        self.assertIn('NotesModel { id: notesModel; windows: Hyprland.toplevels.values }', shell)
        self.assertRegex(shell, r'notes: notesModel')
        # The panel's visibility keeps to appsOn(): a note window counts there as it always did.
        self.assertEqual(re.findall(r'root\.appsOn\([^)]*\)', shell), ['root.appsOn(workspace)', 'root.appsOn(panel.workspace)', 'root.appsOn(workspace)'])
        self.assertEqual([line for line in shell.splitlines() if ('PanelVisibility' in line or 'appsOn' in line) and 'Notes.' in line], [])

    @unittest.skipUnless(harness.QUICKSHELL and UISHOT.exists(), 'needs quickshell and uishot')
    def test_the_renders(self):
        with tempfile.TemporaryDirectory(prefix='notes-renders-') as folder:
            out = Path(os.environ.get('NOTES_RENDERS') or folder)
            out.mkdir(parents=True, exist_ok=True)
            for name, fixture in RENDERS.items():
                with self.subTest(render=name):
                    text = (FIXTURES / fixture).read_text()
                    for old, new in VARIANTS.get(name, []):
                        self.assertEqual(text.count(old), 1, name + ': ' + old)
                        text = text.replace(old, new)
                    qml = Path(folder) / ('fixture-' + name + '.qml')
                    qml.write_text(text)
                    env = {key: value for key, value in os.environ.items()
                           if key not in ('DISPLAY', 'WAYLAND_DISPLAY', 'QT_QPA_PLATFORMTHEME', 'DBUS_SESSION_BUS_ADDRESS')}
                    result = subprocess.run([sys.executable, str(UISHOT), 'fixture', '--surface', str(SHELL),
                                             '--style', str(ROOT / 'home/.local/lib/goose-style'),
                                             '--motion', str(ROOT / 'home/.local/lib/goose-motion'),
                                             '--qml', str(qml), '--out', str(out / name), '--strict', '--verbose'],
                                            capture_output=True, text=True, timeout=180, env=env)
                    logs = result.stdout + result.stderr
                    warnings = [line for line in logs.splitlines() if ' WARN' in line]
                    self.assertEqual((result.returncode, warnings), (0, []), logs[-3000:])
                    self.assertTrue((out / name).stat().st_size > 1000)


if __name__ == '__main__':
    unittest.main()
