"""The dock's Gaggle beads, under a real Quickshell, offscreen: the layout on the real dock and the model against a fake core.

Two scenarios, each on its own private Quickshell with a private runtime directory, a scratch HOME, no display, no Wayland or
Hyprland and no session or system bus. Nothing reaches the desktop; no real Gaggle home is read (api.json is a scratch file).

  dock   tests/fixtures/gaggle_beads_dock.qml: the real DesktopDock with the beads slot and the six input regions, the model in
         test mode: no conversation is no size and no input; centred between the left and the center island, never touching
         one (a sweep over widths, workspaces and counts); five beads, "+N" and the room giving up beads; ring and mark, and
         no fading; the x inside each bead's input circle; closing (the core's answer removes a bubble, nothing else does) and
         that it never opens the chat; the right-click menu (rows by kind of bubble, each row's request); the stable order (a cleared ring moves nothing, news moves up, a hold while the pointer
         is on the strip); the "+N" list (rows, each x, Close all, a click on a row, a game, nothing hidden); the hover card
         (empty input mask, no grab); a click and the window it brings forward; the game, fullscreen and released-mouse modes
         through the PanelReveal shell.qml binds.
  model  tests/fixtures/gaggle_beads_model.qml: the real model over real HTTP against tests/fixtures/fake_gaggle_beads.py: no
         request without a core, a change within a second through the parked request, signed photos, a new token, a core
         without the route, a removed api.json, a refused connection, Open in Gaggle, which POSTs /v1/ui/open (a click adds popout: true), a close that POSTs
         /v1/beads/close and takes the core's answer, a core that refuses to close (the bubble stays), and the menu's requests
         (pop out, read, snooze, the bell, close others, with its fallback on a core that answers 400 to {except}).
  pointer tests/gaggle_beads_pointer.py: a REAL pointer (XTest on a private Xvfb): hover (nothing changes), a plain click, a right click
         (the menu opens), Close bubble, an outside click, a middle click, "+N" and the list's rows, their x and a click on a row.

The pure logic has its own checks (tests/qml/tst_gaggle_beads.qml). Static checks hold the wiring in shell.qml and the files'
privacy (nothing logs). The renders (the 1920 and 2560 wide screenshots) are in tests/gaggle_beads_shots.py.

    python3 -m unittest tests.test_gaggle_beads_ui -v
Skipped without Quickshell.
"""
import ctypes.util
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SHELL = ROOT / 'home/.config/quickshell'
FIXTURES = ROOT / 'tests/fixtures'


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


harness = load('gaggle_beads_ui_harness', ROOT / 'tests/test_background_apps_ui.py')   # the way to run a fixture offscreen
fake = load('fake_gaggle_beads', FIXTURES / 'fake_gaggle_beads.py')
SENTINEL = fake.SENTINEL


def run(fixture_text, extra_env=None):
    with tempfile.TemporaryDirectory(prefix='beads-') as folder:
        folder = Path(folder)
        runtime = Path(tempfile.mkdtemp(prefix='goose-qs-rt-', dir='/tmp'))
        try:
            os.chmod(runtime, 0o700)
            harness.surface(folder / 'surface')
            env = harness.quickshell_environment(runtime, folder / 'home', 'unix:path=%s/no-session-bus' % runtime)
            env.update(extra_env or {})
            return harness.run_quickshell(folder, fixture_text, env)
        finally:
            shutil.rmtree(runtime, ignore_errors=True)


class GaggleBeadsUi(unittest.TestCase):
    def assert_passes(self, code, logs, allowed=()):
        # (the offscreen platform cannot cut an input mask into a popup's window; the dock's status island starts its system
        # services, which say so without a session)
        allowed = ('does not support setting window masks', 'quickshell.service.upower', 'quickshell.service.pipewire',
                   'quickshell.network') + allowed
        failed = [line for line in logs.splitlines() if 'FAIL' in line]
        bad = [line.strip() for line in logs.splitlines() if any(word in line for word in harness.BAD_OUTPUT)
               and 'PASS' not in line and 'FAIL' not in line and not any(text in line for text in allowed)]
        self.assertEqual((code, failed, bad), (0, [], []), logs[-5000:])
        self.assertIn('ALL PASSED', logs)

    @unittest.skipUnless(harness.QUICKSHELL, 'needs quickshell')
    def test_the_beads_on_the_real_dock(self):
        code, logs = run((FIXTURES / 'gaggle_beads_dock.qml').read_text())
        self.assert_passes(code, logs)
        self.assertNotIn(SENTINEL, logs, 'a message line reached the log')

    @unittest.skipUnless(harness.QUICKSHELL, 'needs quickshell')
    def test_the_model_against_a_fake_core(self):
        with tempfile.TemporaryDirectory(prefix='beads-core-') as folder:
            core = fake.Core(Path(folder) / 'gaggle', wait_cap=1.0)
            core.start()
            try:
                text = (FIXTURES / 'gaggle_beads_model.qml').read_text().replace('CTL_PORT', str(core.control_port))
                code, logs = run(text, {'GOOSE_GAGGLE_API_FILE': str(core.api_file)})
                requests = list(core.requests)
            finally:
                core.close()
        self.assert_passes(code, logs)
        self.assertNotIn(SENTINEL, logs, 'a message line reached the log')
        # Everything the model sent: loopback, the token only in a header, never the event stream, nothing it should not.
        paths = {re.sub(r'/[0-9]+', '/N', re.sub(r'\?.*', '', request['path'])) for request in requests}
        self.assertEqual(paths, {'/v1/beads', '/v1/ui/open', '/v1/beads/close', '/v1/media/N/thumbnail', '/v1/chats/N/read', '/v1/chats/N',
                                 '/v1/snooze'})
        self.assertFalse([r for r in requests if '/v1/events' in r['path']], 'the event stream is never opened (it counts as the app being in use)')
        for request in requests:
            self.assertRegex(request['host'], r'^127\.0\.0\.1:[0-9]+$')
            self.assertNotIn('token=', request['path'], 'the token is never in a URL')
            if request['path'].startswith('/v1/media/'):
                self.assertEqual(request['bearer'], '', 'a photo goes by its signature, with no token')
                self.assertIn('sig=', request['path'])
            else:
                self.assertRegex(request['bearer'], r'^Bearer tok-')
        polls = [r for r in requests if re.sub(r'\?.*', '', r['path']) == '/v1/beads']
        self.assertTrue(all(re.search(r'wait=25', r['path']) for r in polls), 'always a long poll')
        self.assertTrue([r for r in polls if 'etag=' in r['path']], 'and it carries the revision it holds')
        closes = [r for r in requests if r['path'] == '/v1/beads/close']
        self.assertTrue(closes and all(r['method'] == 'POST' for r in closes), 'a close is a POST and has no query')

    def test_the_wiring_in_shell_qml_and_the_dock(self):
        shell = (SHELL / 'shell.qml').read_text()
        dock = (SHELL / 'DesktopDock.qml').read_text()
        # One model for every screen's dock, windows from Hyprland, the click's focus the way the Notes button does it.
        self.assertEqual(shell.count('GaggleBeadsModel {'), 1)
        self.assertIn('onFocusWindowRequested: window => root.focusWindow(window, "")', shell)
        self.assertIn('beads: gaggleBeads', shell)
        # A reveal of its own, in the panel's visibility, with an edge segment, a bridge and a cue like the islands.
        self.assertRegex(shell, r'id: beadsReveal\n\s+mode: panel\.displayMode')
        self.assertIn('|| (beadsReveal.panelVisible && dock.beadsPlaces > 0)', shell)
        self.assertIn('beadsVisible: beadsReveal.panelVisible', shell)
        # The "+N" list grabs like an island's popover, so the reveal in a fullscreen app holds while it is open.
        self.assertRegex(shell, r'id: beadsReveal\n(?:.*\n){1,6}?\s+popupOpen: dock\.beadsPopupOpen')
        self.assertIn('readonly property bool beadsPopupOpen: beadsSlot.popupVisible', dock)
        self.assertEqual(len(re.findall(r'GaggleBeadRegion \{ place: [0-5]; strip: dock\.beadsSurface; active: beadsReveal\.panelVisible \}', shell)), 6,
                         'an input region for each place, five beads and +N')
        self.assertIn('id: beadsEdgeHover', shell)
        self.assertIn('id: beadsBridgeHover', shell)
        self.assertIn('id: beadsHint', shell)
        self.assertIn('[leftHint, centerHint, rightHint, beadsHint]', shell)
        self.assertIn('revealRegions[3]', shell)
        # The wallpaper between the beads is the desktop's: no catch-all region over the strip outside the edge reveal.
        regions = re.search(r'GaggleBeadRegion \{ place: 5.*?\n\s+Region \{(.*?)\n\s+\}\n', shell, re.S).group(1)
        self.assertIn('beadsReveal.overlay && beadsReveal.panelVisible', regions, 'the bridge exists only behind the edge reveal')
        # The dock: the beads are no island and sit between the left and the center one.
        self.assertIn('Beads.centre(dock.beadsFrom, dock.beadsFrom + dock.beadsRoom, width)', dock)
        self.assertIn('workspaceIsland.x + workspaceIsland.width + edgeClearance', dock)
        self.assertIn('mainIsland.x - edgeClearance', dock)
        # The note windows regression test in test_notes_ui counts appsOn() in shell.qml: the beads add none.
        self.assertEqual(re.findall(r'root\.appsOn\([^)]*\)', shell), ['root.appsOn(workspace)', 'root.appsOn(panel.workspace)', 'root.appsOn(workspace)'])

    def test_nothing_in_the_beads_logs_or_leaks_a_token(self):
        for name in ('GaggleBeads.js', 'GaggleBeadsModel.qml', 'GaggleBeads.qml', 'GaggleBead.qml', 'GaggleBeadPreview.qml', 'GaggleBeadRegion.qml',
                     'GaggleBeadsOverflow.qml', 'GaggleBeadMenu.qml', 'GaggleBeadMenuRows.qml'):
            text = (SHELL / name).read_text()
            code = '\n'.join(re.sub(r'//.*$', '', line) for line in text.splitlines())
            self.assertNotRegex(code, r'console\.|print\(|\.log\(', name + ' logs')
            self.assertNotRegex(code, r'[?&]token=', name + ' puts a token in a URL')
        js = (SHELL / 'GaggleBeads.js').read_text()
        self.assertEqual(js.count('setRequestHeader("Authorization"'), 1, 'the token goes in one place, a header')
        self.assertNotIn('/v1/events', re.sub(r'//.*$', '', js, flags=re.M), 'the event stream counts as the app being in use')
        model = (SHELL / 'GaggleBeadsModel.qml').read_text()
        self.assertNotIn('/v1/events', re.sub(r'//.*$', '', model, flags=re.M))
        preview = (SHELL / 'GaggleBeadPreview.qml').read_text()
        self.assertIn('mask: Region {}', preview, 'the card takes no input')
        self.assertIn('grabFocus: false', preview, 'and no grab')
        # The "+N" list is the one beads popup that takes input: it grabs (a click outside dismisses it), with input only where the
        # card rests, and it is a PopupWindow of the dock, so no layer unmaps under it (the panel and its hints stay mapped).
        strip = (SHELL / 'GaggleBeads.qml').read_text()
        popup = re.search(r'PopupWindow \{\n\s+id: overflow\b(.*?)\n    \}\n\}', strip, re.S).group(1)
        self.assertIn('grabFocus: true', popup)
        self.assertIn('mask: Region { item: overflowFrame.restItem }', popup)
        self.assertIn('closeList(false)', re.search(r'onPanelVisibleChanged:.*', strip).group(0), 'the dock going away (a game) closes it at once')
        # The right-click menu is a popup of its own, like the list: it grabs (a click outside dismisses it), has input only where the card
        # rests, is anchored on the strip's row (a bubble removed under an open popup would move its anchor and leave the window stuck
        # open), goes with the dock at once, and never touches the dock's input region.
        menu = re.search(r'PopupWindow \{\n\s+id: menuPopup\b(.*?)\n    \}\n\}', strip, re.S).group(1)
        self.assertIn('grabFocus: true', menu)
        self.assertIn('mask: Region { item: menuFrame.restItem }', menu)
        self.assertIn('anchor.item: row', menu)
        self.assertRegex(re.search(r'onPanelVisibleChanged:.*', strip).group(0), r'closeMenu\(false\)')
        self.assertRegex(re.search(r'onShownChanged:.*', strip).group(0), r'closeMenu\(false\)')
        # No x, no badge giving way, and a static region: the bubble's file holds no hover-dependent target, the region file no child.
        bead = (SHELL / 'GaggleBead.qml').read_text()
        for gone in ('closeShown', 'badgeShown', 'closeHover', 'closeCentre'):
            self.assertNotIn(gone, bead, 'the hover x is gone')
        self.assertIn('Qt.RightButton', bead)
        self.assertNotRegex(re.sub(r'//.*$', '', (SHELL / 'GaggleBeadRegion.qml').read_text(), flags=re.M), r'Region \{[^}]*Region \{',
                            'the input region is the plain circle, with no child')
        # Nothing fades any more: no opacity from age, no "fading" anywhere in the strip's files.
        for name in ('GaggleBeads.js', 'GaggleBead.qml', 'GaggleBeads.qml', 'GaggleBeadsModel.qml'):
            self.assertNotRegex((SHELL / name).read_text().replace('no fading', '').replace('never fade', ''), r'(?i)fading|fadedOpacity', name)

    @unittest.skipUnless(harness.QUICKSHELL and shutil.which('Xvfb') and shutil.which('import') and ctypes.util.find_library('Xtst'),
                         'needs quickshell, Xvfb, ImageMagick and libXtst')
    def test_a_real_pointer_on_the_beads(self):
        try:
            import PIL  # noqa: F401
        except ImportError:
            self.skipTest('needs PIL')
        pointer = load('gaggle_beads_pointer', ROOT / 'tests/gaggle_beads_pointer.py')
        with tempfile.TemporaryDirectory(prefix='beads-pointer-out-') as folder:
            out = Path(os.environ.get('BEADS_RENDERS') or folder)
            out.mkdir(parents=True, exist_ok=True)
            results = pointer.scenario(out)
        self.assertGreaterEqual(len(results), 12)
        self.assertEqual([(name, detail) for name, ok, detail in results if not ok], [])

    @unittest.skipUnless(harness.QUICKSHELL and shutil.which('Xvfb') and shutil.which('import'), 'needs quickshell, Xvfb and ImageMagick')
    def test_the_renders(self):
        try:
            import PIL  # noqa: F401
        except ImportError:
            self.skipTest('needs PIL')
        shots = load('gaggle_beads_shots', ROOT / 'tests/gaggle_beads_shots.py')
        with tempfile.TemporaryDirectory(prefix='beads-renders-') as folder:
            out = Path(os.environ.get('BEADS_RENDERS') or folder)
            for width in (1920, 2560):
                with self.subTest(width=width):
                    from PIL import Image
                    with Image.open(shots.shoot(out, width)) as shot:
                        png = shot.convert('RGB')
                    self.assertEqual(png.size, (width, 360))
                    # Ember (the rings and the marks) is drawn between the left island and the middle of the screen, where
                    # the center island starts; the Ember of the active workspace and of the running app is elsewhere.
                    between = [(x, y) for y in range(250, 360) for x in range(235, int(width * 0.45))
                               if png.getpixel((x, y)) == (217, 139, 95)]
                    self.assertGreater(len(between), 100, 'no Ember ring or mark drawn between the islands')


if __name__ == '__main__':
    unittest.main()
