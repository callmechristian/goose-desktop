"""The presenting overlay's look, offscreen: every state of tests/fixtures/present_overlay.qml rendered by uishot
(software, --strict, no WARN line), with the fixture's own checks passing, and then read back:
- a highlighter that crosses itself blends once (the crossing has the colour of a single pass);
- the spotlight leaves the slide bright in its circle and dims the rest, with the toolbar on top, undimmed;
- the laser's dot is at the pointer in the chosen ink, its trail runs into it and fades out towards its tail, and
  over the toolbar the dot is drawn on top (it is the pointer there);
- the pen, the arrow and the rectangle are drawn where the fixture put them, in their inks;
- the toolbar's keys stand clear of the glyphs and the ink dots, at 100% and 125%;
- the shortcut chips sit at the bottom centre; the toolbar renders at 125%.
Nothing reaches the desktop: each Quickshell runs offscreen in a private runtime folder. PRESENT_OVERLAY_RENDERS=DIR
keeps the pictures.

    python3 -m unittest tests.test_present_overlay_ui -v
Skipped without Quickshell, uishot (~/goose-agent/validation/uishot.py, or UISHOT=...), numpy or Pillow.
"""
import importlib.util
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
UISHOT = Path(os.environ.get('UISHOT', Path.home() / 'goose-agent/validation/uishot.py'))
QUICKSHELL = shutil.which('quickshell')
OVERLAY = ROOT / 'home/.local/lib/goose-present-overlay'
KIT = ROOT / 'home/.local/lib/goose-style'

try:
    import numpy as np
    from PIL import Image
except ImportError:  # pragma: no cover
    np = Image = None


def hex_rgb(name):
    """A colour token's value from the kit's Theme.qml."""
    text = (KIT / 'Theme.qml').read_text()
    match = re.search(r'readonly property color ' + name + r': "#([0-9A-Fa-f]{6})"', text)
    value = match.group(1)
    return np.array([int(value[i:i + 2], 16) for i in (0, 2, 4)])


def components(mask):
    """The 8-connected components of a boolean picture: labels (0 is none)."""
    labels = np.zeros(mask.shape, int)
    count = 0
    height, width = mask.shape
    for start in zip(*np.nonzero(mask)):
        if labels[start]:
            continue
        count += 1
        labels[start] = count
        stack = [start]
        while stack:
            y, x = stack.pop()
            for ny in (y - 1, y, y + 1):
                for nx in (x - 1, x, x + 1):
                    if 0 <= ny < height and 0 <= nx < width and mask[ny, nx] and not labels[ny, nx]:
                        labels[ny, nx] = count
                        stack.append((ny, nx))
    return labels


class Static(unittest.TestCase):
    """What ties the overlay's pieces together, read from the files."""

    def text(self, name):
        return (OVERLAY / name).read_text()

    def test_every_glyph_is_a_kit_glyph(self):
        sys.path.insert(0, str(KIT))
        try:
            import lucide
        finally:
            sys.path.pop(0)
        glyphs = set(re.findall(r'glyph: "([a-z0-9-]+)"', self.text('Ink.js')))
        glyphs |= set(re.findall(r'(?:iconName|name): "([a-z0-9-]+)"', self.text('InkToolbar.qml')))
        self.assertGreaterEqual(len(glyphs), 10)
        self.assertEqual(sorted(glyphs - set(lucide.CANONICAL)), [])

    def test_no_colour_literals(self):
        for path in OVERLAY.iterdir():
            if path.suffix in ('.qml', '.js'):
                with self.subTest(path=path.name):
                    self.assertIsNone(re.search(r'#[0-9A-Fa-f]{3,8}\b', path.read_text()))

    def test_the_helper_calls_what_the_overlay_offers(self):
        helper = (ROOT / 'home/.local/bin/desktop-present-overlay').read_text()
        shell = self.text('shell.qml')
        offered = set(re.findall(r'function (\w+)\([^)]*\): string \{ return overlay', shell))
        offered |= {'status'}
        called = set(re.findall(r"call\(pid, '(\w+)'", helper)) | {'ink', 'keys', 'spotlight', 'tool', 'color', 'undo', 'clear'}
        self.assertEqual(sorted(called - offered), [])
        self.assertIn('target: "presentOverlay"', shell)
        self.assertIn("TARGET = 'presentOverlay'", helper)

    def test_the_drawing_keys_and_the_overlays_shortcuts_agree(self):
        lua = (ROOT / 'home/.config/hypr/presenter-ink.lua').read_text()
        keys = set(re.findall(r'\{"[^"]+", "(\w+)", "', lua))
        shortcuts = set(re.findall(r'"(\w+)"', re.search(r'var SHORTCUTS = \[([^\]]+)\]', self.text('Ink.js')).group(1)))
        self.assertEqual(sorted(shortcuts), sorted(keys | {'off'}), 'every key has its shortcut, and the reverse')
        self.assertIn('goose-ink:off', lua)

    def test_what_comes_before_hyprland_is_known_is_said_again(self):
        # Quickshell learns whether Hyprland runs a Lua config, and which monitor has focus, from its first replies;
        # dispatches before the first are dropped (call()), so the overlay says it all again then.
        controller = self.text('OverlayController.qml')
        self.assertRegex(controller, r'function onUsingLuaChanged\(\) \{\s*if \(Hyprland\.usingLua\)\s*ctl\.resync\(\);')
        self.assertRegex(controller, r'function onFocusedMonitorChanged\(\) \{\s*ctl\.focusKnown\(\);')
        self.assertIn('if (!testMode && Hyprland.usingLua)', controller)

    def test_layer_surfaces_live_in_their_own_file(self):
        self.assertNotIn('PanelWindow', re.sub(r'//.*', '', self.text('shell.qml')))
        panels = self.text('OverlayPanels.qml')
        self.assertEqual(panels.count('PanelWindow {'), 2)
        for namespace in ('goose-present-ink', 'goose-present-keys'):
            self.assertIn('WlrLayershell.namespace: "%s"' % namespace, panels)
        self.assertEqual(panels.count('WlrLayershell.keyboardFocus: WlrKeyboardFocus.None'), 2, 'never the keyboard')
        self.assertNotIn('no_screen_share', (ROOT / 'home/.config/hypr/presenter-ink.lua').read_text().replace(
            'Never no_screen_share', ''))


@unittest.skipUnless(QUICKSHELL and shutil.which('Xvfb'), 'needs quickshell and Xvfb')
class Compile(unittest.TestCase):
    """Every QML file of the overlay compiles, the layer surfaces (OverlayPanels.qml) included: goose-deploy's own
    preflight, which builds components (never objects) in a throwaway Quickshell on a private Xvfb (:200 and up,
    its lock checked), where a PanelWindow has a backend, with a private runtime folder and no session bus."""

    def test_every_file_compiles(self):
        spec = importlib.util.spec_from_file_location('goose_deploy_for_overlay', ROOT / 'deploy.py')
        deploy = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(deploy)
        files = deploy.qml_files(OVERLAY)
        self.assertIn(OVERLAY / 'OverlayPanels.qml', files)
        verdict, problems = deploy.preflight(files)
        self.assertEqual((verdict, problems), (True, []))


BAD_OUTPUT = ('TypeError', 'ReferenceError', 'SyntaxError', 'is not a type', 'is not installed', 'Cannot assign',
              'Unable to assign', 'inding loop', 'ERROR', 'WARN', 'Cannot read property', 'Cannot call method')


@unittest.skipUnless(QUICKSHELL, 'needs quickshell')
class Flow(unittest.TestCase):
    """tests/fixtures/present_overlay_flow.qml on a private Quickshell: offscreen, a private runtime folder, a scratch
    HOME, no session or system bus, no Wayland or Hyprland."""

    def test_commands_drawing_the_pointer_feed_and_keys(self):
        with tempfile.TemporaryDirectory(prefix='present-overlay-flow-') as folder:
            folder = Path(folder)
            runtime = Path(tempfile.mkdtemp(prefix='po-flow-', dir='/tmp'))
            try:
                os.chmod(runtime, 0o700)
                (runtime / 'desktop-present-overlay').mkdir(mode=0o700)
                surface = folder / 'surface'
                surface.mkdir()
                for item in OVERLAY.iterdir():
                    if item.is_file():
                        shutil.copy2(item, surface / item.name)
                (surface / 'style').symlink_to(KIT, target_is_directory=True)
                (surface / 'main.qml').write_text((ROOT / 'tests/fixtures/present_overlay_flow.qml').read_text())
                # Two offscreen screens (named as the laptop's, nothing real), so the screen the overlay picks can move.
                screens = folder / 'screens.json'
                screens.write_text(json.dumps({'screens': [
                    {'name': 'eDP-1', 'x': 0, 'y': 0, 'width': 1280, 'height': 800, 'logicalDpi': 96, 'logicalBaseDpi': 96, 'dpr': 1},
                    {'name': 'HDMI-A-1', 'x': 1280, 'y': 0, 'width': 1920, 'height': 1080, 'logicalDpi': 96,
                     'logicalBaseDpi': 96, 'dpr': 1}]}))
                home = folder / 'home'
                env = {'PATH': '/usr/bin:/bin', 'HOME': str(home), 'LANG': 'C.UTF-8', 'XDG_RUNTIME_DIR': str(runtime),
                       'XDG_CONFIG_HOME': str(home / 'config'), 'XDG_CACHE_HOME': str(home / 'cache'),
                       'XDG_DATA_HOME': str(home / 'data'), 'XDG_STATE_HOME': str(home / 'state'),
                       'DBUS_SESSION_BUS_ADDRESS': 'unix:path=%s/no-session-bus' % runtime,
                       'DBUS_SYSTEM_BUS_ADDRESS': 'unix:path=%s/no-system-bus' % runtime,
                       'QT_QPA_PLATFORM': 'offscreen:configfile=%s' % screens, 'QT_QUICK_BACKEND': 'software',
                       'QS_DISABLE_CRASH_HANDLER': '1', 'NO_AT_BRIDGE': '1'}
                result = subprocess.run([QUICKSHELL, '-p', str(surface / 'main.qml'), '--no-color'], env=env,
                                        capture_output=True, text=True, timeout=120, stdin=subprocess.DEVNULL)
                logs = result.stdout + result.stderr
                status = json.loads((runtime / 'desktop-present-overlay/status.json').read_text())
            finally:
                shutil.rmtree(runtime, ignore_errors=True)
        failed = [line for line in logs.splitlines() if 'FAIL' in line]
        # (the offscreen platform cannot cut an input mask into a window)
        bad = [line.strip() for line in logs.splitlines() if any(word in line for word in BAD_OUTPUT)
               and 'PASS' not in line and 'FAIL' not in line and 'does not support setting window masks' not in line]
        self.assertEqual((result.returncode, failed, bad), (0, [], []), logs[-4000:])
        self.assertIn('ALL PASSED', logs)
        # What the overlay last wrote: running, its pid, nothing on, the last tool and colour.
        self.assertEqual((status['version'], status['running'], type(status['pid'])), (1, True, int))
        self.assertEqual(status['ink'], {'active': False, 'tool': 'highlighter', 'color': 'yellow'})
        self.assertEqual((status['keys'], status['spotlight']), ({'active': False}, {'active': False}))


@unittest.skipUnless(QUICKSHELL and UISHOT.exists() and np is not None, 'needs quickshell, uishot, numpy and Pillow')
class Renders(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        keep = os.environ.get('PRESENT_OVERLAY_RENDERS')
        cls.tmp = None if keep else tempfile.TemporaryDirectory(prefix='present-overlay-ui-')
        cls.out = Path(keep) if keep else Path(cls.tmp.name)
        cls.out.mkdir(parents=True, exist_ok=True)
        cls.result = subprocess.run([sys.executable, str(ROOT / 'tests/present_overlay_render.py'), str(cls.out)],
                                    capture_output=True, text=True, timeout=900, env=dict(os.environ, UISHOT=str(UISHOT)))

    @classmethod
    def tearDownClass(cls):
        if cls.tmp:
            cls.tmp.cleanup()

    def image(self, name):
        return np.asarray(Image.open(self.out / (name + '.png')).convert('RGB')).astype(int)

    def geometry(self, label):
        """Where the fixture says the toolbar's buttons and keys are (its GEOM line for `label`)."""
        for line in self.result.stdout.splitlines():
            match = re.search(r'GEOM (\{.*\})', line)
            if match and json.loads(match.group(1))['label'] == label:
                return json.loads(match.group(1))
        self.fail('no GEOM line for ' + label)

    def assert_keys_stand_clear(self, name, margin):
        """Each tool's and ink's key is ink of its own: what reaches its box (its cap height above the baseline,
        anti-aliasing a pixel beyond) stays there, and nothing else, the glyph or the dot, comes within `margin`
        pixels of it."""
        img = self.image(name)
        buttons = self.geometry(name)['buttons']
        self.assertEqual(len(buttons), 11)
        for button in buttons:
            with self.subTest(picture=name, button=button['name']):
                x, y, w, h = (int(round(v)) for v in button['rect'])
                crop = img[y:y + h, x:x + w]
                ink = np.abs(crop - crop[2, w // 2]).max(axis=2) > 40      # against the button's own fill
                labels = components(ink)
                left, top, right, bottom = (button['key'][0] - x, button['key'][1] - y, button['key'][2] - x,
                                            button['key'][3] - y)
                ys, xs = np.nonzero(ink)
                cx, cy = xs + 0.5, ys + 0.5
                distance = np.hypot(np.maximum(np.maximum(left - cx, cx - right), 0),
                                    np.maximum(np.maximum(top - cy, cy - bottom), 0))
                own = set(labels[ys[distance <= 1], xs[distance <= 1]].tolist())
                self.assertTrue(own, 'the key shows')
                mine = np.isin(labels[ys, xs], list(own))
                self.assertLessEqual(distance[mine].max(), 1.5, 'the key runs into the glyph')
                self.assertGreaterEqual(distance[~mine].min(initial=99), margin,
                                        'the glyph comes within %d px of the key' % margin)

    def test_every_state_renders_strictly_and_passes_its_checks(self):
        self.assertEqual(self.result.returncode, 0, self.result.stdout[-4000:] + self.result.stderr[-2000:])
        self.assertNotIn('FAIL', self.result.stdout)
        for mode in ('draw', 'dark', 'laser', 'laserbar', 'spotlight', 'eraser', 'blend', 'keys'):
            with Image.open(self.out / (mode + '.png')) as picture:
                self.assertEqual(picture.size, (1280, 720), mode)

    def test_the_toolbar_keys_stand_clear_of_the_glyphs(self):
        self.assert_keys_stand_clear('draw', 2)          # 100%, on a slide
        self.assert_keys_stand_clear('toolbar', 2)       # 125%

    def test_a_highlighter_crossing_itself_blends_once(self):
        img = self.image('blend')
        crossing, single, other = img[520, 300], img[520, 200], img[600, 300]
        slide = img[700, 700]
        self.assertGreater(np.abs(single - slide).max(), 25, 'the highlighter shows')
        self.assertLessEqual(np.abs(crossing - single).max(), 3, 'one pass over another looks like one pass')
        self.assertLessEqual(np.abs(other - single).max(), 3)
        # Yellow at 35% over the light slide: blue drops, red and green stay high.
        self.assertGreater(single[0], 200); self.assertGreater(single[1], 190); self.assertLess(single[2], slide[2] - 40)

    def test_the_spotlight_dims_all_but_its_circle_and_the_toolbar(self):
        img = self.image('spotlight')
        lit, dim = img[230, 1000], img[650, 80]
        self.assertGreater(lit.mean(), 225, 'the slide is bright in the circle')
        self.assertLess(dim.mean(), 110, 'and dimmed elsewhere')
        # The toolbar's own fill, on top of the dim: most of a row through it is the overlay token itself.
        band = img[45, 400:880]
        undimmed = (np.abs(band - hex_rgb('overlay')).max(axis=1) <= 3).sum()
        self.assertGreater(undimmed, 150, 'the toolbar is not dimmed')

    def test_the_laser_dot_and_its_fading_trail(self):
        img = self.image('laser')
        red = hex_rgb('inkRed')
        dot = img[200, 990 - 4]                 # beside the dot's hot core
        self.assertLessEqual(np.abs(dot - red).max(), 30, 'the dot in red ink')
        head = img[230, 967]                    # the trail near the dot
        tail = img[379, 766]                    # its oldest segment: nearly gone
        slide = img[650, 640]
        self.assertGreater(np.abs(head - slide).max(), np.abs(tail - slide).max() + 20, 'the trail fades to its tail')

    def test_the_laser_trail_runs_into_its_dot(self):
        # The fixture's trail: x = 760 + 230 f, y = 380 - 180 f + 40 sin(pi f), its newest point (f = 1) the dot.
        img = self.image('laser')
        slide = img[650, 640]
        for step in range(80, 101):
            f = step / 100
            x, y = 760 + 230 * f, 380 - 180 * f + 40 * math.sin(math.pi * f)
            self.assertGreater(np.abs(img[round(y), round(x)] - slide).max(), 25, 'a gap before the dot at f=%.2f' % f)

    def test_the_laser_dot_is_the_pointer_over_the_toolbar(self):
        # The compositor hides the arrow on the laser's screen, so over the toolbar the dot must show on top.
        img = self.image('laserbar')
        self.assertLessEqual(np.abs(img[360, 636] - hex_rgb('inkRed')).max(), 30, 'the dot over the pen button')
        self.assertLessEqual(np.abs(img[341, 640] - hex_rgb('overlay')).max(), 6, 'which is on the toolbar')

    def test_strokes_are_drawn_where_they_were_drawn(self):
        img = self.image('draw')
        ember, red = hex_rgb('accent'), hex_rgb('inkRed')
        # The rectangle's left edge (ember), the arrow's shaft (red), the dot a click left (ember).
        self.assertLessEqual(np.abs(img[100, 86] - ember).max(), 30)
        self.assertLessEqual(np.abs(img[324, 820] - red).max(), 30)
        self.assertLessEqual(np.abs(img[620, 1180] - ember).max(), 30)
        # Ember and red get no dark halo: just outside the line is the slide.
        self.assertGreater(img[100, 82].mean(), 225)

    def test_light_ink_keeps_a_halo(self):
        img = self.image('dark')
        # White ink loop on the dark slide; the line itself is the warm white token.
        white = hex_rgb('text')
        column = img[100:260, 1006]
        self.assertTrue((np.abs(column - white).max(axis=1) <= 30).any(), 'the white loop is drawn')

    def test_the_chips_sit_at_the_bottom_centre(self):
        img = self.image('keys')
        overlay = hex_rgb('overlay')
        row = img[596, 380:900]
        dark = (np.abs(row - overlay).max(axis=1) <= 12).sum()
        self.assertGreater(dark, 100, 'chip pills along the bottom centre')
        self.assertGreater(img[300, 640].mean(), 225, 'and nothing above them')

    def test_the_toolbar_at_125_percent(self):
        img = self.image('toolbar')
        h, w, _ = img.shape
        overlay = hex_rgb('overlay')
        row = img[h // 2]
        cols = np.nonzero(np.abs(row - overlay).max(axis=1) <= 10)[0]
        self.assertGreater(cols.max() - cols.min(), 700, 'about 1.25 times its 100% width')
        self.assertGreater(cols.min(), 0, 'the whole toolbar fits')
        self.assertLess(cols.max(), w - 1)


if __name__ == '__main__':
    unittest.main()
