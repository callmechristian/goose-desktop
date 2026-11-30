"""The GTK 3 stylesheets goose-ui-apply renders (menus, tooltips, Thunar, dialogs, application windows) and the files around them: that each
template renders at every UI scale, that the repo's rendered copies are what the templates produce, that the dialog sheet
is loaded straight from ~/.config/gtk-3.0/gtk.css and stays scoped to dialogs (title bars and popovers included), that it
uses only the kit's colours, that the user theme shim turns GTK's fallback into dark Adwaita, that the sheet gives the
same result on either base, that it leaves GoOSe Notes' own dialogs and Thunar's main window as they are, how the
application-window sheet (gtk3-windows.css: colours for any GTK 3 main window, one import line to turn on) stays out of Thunar,
GoOSe Notes, dialogs, popup windows and tooltips, and leaves the Qt palette alone, and how goose-deploy and build.sh treat the new files.

The tests that need real GTK widgets start a Broadway display of their own (broadwayd in a throwaway runtime directory on
a free port; no WAYLAND_DISPLAY or DISPLAY, a throwaway HOME, no session bus) and stop it by PID; they are skipped when
PyGObject or broadwayd is missing. Nothing is ever shown on a real display.

    python3 -m unittest tests.test_gtk_styles -v
"""
import contextlib
import hashlib
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
GOOSE = ROOT / 'home/.config/goose'
TEMPLATES = GOOSE / 'templates'
APPLY = ROOT / 'home/.local/bin/goose-ui-apply'
DEPLOY = ROOT / 'deploy.py'
CONFIG = ROOT / 'home/.config'
SHIM = ROOT / 'home/.local/share/themes/Adwaita-dark/gtk-3.0'
NOTES = ROOT / 'home/.local/lib/goose-notes'
PROBE = Path(__file__).resolve().parent / 'gtk_style_probe.py'
BUILD = ROOT / 'system/thunar-custom-folder/build.sh'
DIALOGS = GOOSE / 'gtk3-dialogs.css'
WINDOWS = GOOSE / 'gtk3-windows.css'
THUNAR_CSS = GOOSE / 'thunar.css'
MENUS = GOOSE / 'gtk3-menus.css'
TOOLTIPS = GOOSE / 'gtk-tooltips.css'
THEME = ROOT / 'home/.local/lib/goose-style/Theme.qml'
GTK_SHEETS = ('gtk3-menus.css', 'gtk4-menus.css', 'gtk-tooltips.css', 'thunar.css', 'gtk3-dialogs.css', 'gtk3-windows.css')
# Alphas the kit defines or applies as states: hover 5, press 9, line 7.5, edges 13/20, lineControl 38 and
# its hover 55, selected fills 14 and 12 (the current place), selection 30, accentLine 50, disabled 40, the
# scrollbar thumb 50/75, and the black of a slider thumb's rim (lineInverse 35).
ALPHAS = {'0.05', '0.075', '0.09', '0.12', '0.13', '0.14', '0.20', '0.30', '0.35', '0.38', '0.4', '0.40',
          '0.5', '0.50', '0.55', '0.75'}


def load_apply():
    keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True
    try:
        loader = importlib.machinery.SourceFileLoader('goose_ui_apply_under_test', str(APPLY))
        spec = importlib.util.spec_from_loader(loader.name, loader)
        module = importlib.util.module_from_spec(spec)
        loader.exec_module(module)
        return module
    finally:
        sys.dont_write_bytecode = keep


def render(module, name, scale=1.0):
    return module.render((TEMPLATES / name).read_text(), module.tokens(scale, 14, 1), scale, name)


def strip_comments(css):
    return re.sub(r'/\*.*?\*/', '', css, flags=re.S)


def rules(css):
    """(selector list, body) for each rule of a sheet with its comments and @import lines removed."""
    css = re.sub(r'@import[^;]*;', '', strip_comments(css))
    return [(m.group(1).strip(), m.group(2)) for m in re.finditer(r'([^{}]+)\{([^{}]*)\}', css)]


class RenderedSheets(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.apply = load_apply()

    def test_every_sheet_renders_at_every_scale(self):
        for name in GTK_SHEETS:
            for scale in (0.8, 1.0, 1.6):
                with self.subTest(sheet=name, scale=scale):
                    text = render(self.apply, name, scale)
                    self.assertNotIn('{{', text)
                    self.assertNotIn('}}', text)

    def test_repo_copies_are_the_rendered_templates(self):
        for name in GTK_SHEETS:
            with self.subTest(sheet=name):
                self.assertEqual((GOOSE / name).read_text(), render(self.apply, name),
                                 f'{name}: run goose-ui-apply (or re-render the template) and commit the copy')

    def test_dialog_sheet_is_a_deploy_target(self):
        target = self.apply.TARGETS['gtk3-dialogs.css']
        self.assertEqual(target, self.apply.HOME / '.config/goose/gtk3-dialogs.css')
        self.assertTrue((GOOSE / 'gtk3-dialogs.css').is_file())
        self.assertTrue((TEMPLATES / 'gtk3-dialogs.css').is_file())

    def test_templates_have_the_generated_header(self):
        for name in GTK_SHEETS:
            with self.subTest(sheet=name):
                self.assertTrue((TEMPLATES / name).read_text().startswith('/* Generated by goose-ui-apply from '))


def luminance(hex_color):
    channels = [int(hex_color[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    lin = [c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4 for c in channels]
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]


def contrast(a, b):
    hi, lo = sorted((luminance(a), luminance(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)


def hex_rgb(value):
    return [int(value[i:i + 2], 16) for i in (1, 3, 5)]


def probe_available():
    try:
        import gi  # noqa: F401
    except ImportError:
        return False
    return shutil.which('broadwayd') is not None


@contextlib.contextmanager
def broadway(shim=False, stack=False):
    """A private Broadway display for one probe: broadwayd in a throwaway runtime directory (its socket is named after that
    path, so it cannot meet another display) on a free local port, and the environment a GTK 3 child needs to use it and
    nothing else. With stack=True the repo's own ~/.config/gtk-3.0/gtk.css and ~/.config/goose sheets are installed in its throwaway
    config directory, as deploy writes them. Yields that environment; stops broadwayd by PID and removes everything on exit."""
    tmp = Path(tempfile.mkdtemp(prefix='gtkt-', dir='/tmp'))
    proc = None
    try:
        (tmp / 'run').mkdir(mode=0o700)
        for sub in ('cfg/gtk-3.0', 'data', 'cache', 'home'):
            (tmp / sub).mkdir(parents=True)
        # The user's own settings: Adwaita-dark by name, dark preferred (no such theme is installed, which is the point).
        (tmp / 'cfg/gtk-3.0/settings.ini').write_text(
            '[Settings]\ngtk-application-prefer-dark-theme=true\ngtk-theme-name=Adwaita-dark\n')
        if shim:
            shutil.copytree(ROOT / 'home/.local/share/themes', tmp / 'data/themes')
        if stack:
            shutil.copytree(GOOSE, tmp / 'cfg/goose', ignore=shutil.ignore_patterns('templates'))
            shutil.copy(CONFIG / 'gtk-3.0/gtk.css', tmp / 'cfg/gtk-3.0/gtk.css')
        sock = socket.socket()
        sock.bind(('127.0.0.1', 0))
        port = sock.getsockname()[1]
        sock.close()
        base = {'PATH': '/usr/bin:/bin', 'HOME': str(tmp / 'home'), 'XDG_RUNTIME_DIR': str(tmp / 'run'),
                'XDG_CONFIG_HOME': str(tmp / 'cfg'), 'XDG_DATA_HOME': str(tmp / 'data'), 'XDG_CACHE_HOME': str(tmp / 'cache'),
                'XDG_DATA_DIRS': '/usr/share', 'XDG_CONFIG_DIRS': '/etc/xdg', 'LANG': 'C.UTF-8', 'GSETTINGS_BACKEND': 'memory',
                'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/nonexistent', 'NO_AT_BRIDGE': '1', 'GTK_A11Y': 'none'}
        display = os.environ.get('GTK_STYLES_BROADWAY_DISPLAY', ':97')
        proc = subprocess.Popen(['broadwayd', display, '-p', str(port), '-a', '127.0.0.1'], env=base,
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(60):
            try:
                socket.create_connection(('127.0.0.1', port), 0.2).close()
                break
            except OSError:
                time.sleep(0.1)
        yield dict(base, GDK_BACKEND='broadway', BROADWAY_DISPLAY=display)
    finally:
        if proc is not None:
            proc.terminate()
            try:
                proc.wait(5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        shutil.rmtree(tmp, ignore_errors=True)


def run_probe(spec, shim=False, stack=False):
    with broadway(shim, stack) as env:
        result = subprocess.run([sys.executable, '-I', str(PROBE), json.dumps(spec)], env=env, capture_output=True,
                                text=True, timeout=120)
    if result.returncode:
        raise RuntimeError(result.stderr[-3000:])
    return json.loads(result.stdout.strip().splitlines()[-1])


def style_differences(a, b, skip=()):
    """What differs between two probe results of the same widgets: (node, state, property, a, b) tuples."""
    found = []
    for node, states in a.items():
        if node not in b:
            found.append((node, '-', 'missing', None, None))
            continue
        for state, props in states.items():
            for prop, value in props.items():
                if (node, prop) in skip:
                    continue
                if value != b[node][state][prop]:
                    found.append((node, state, prop, value, b[node][state][prop]))
    return found


class EntryFiles(unittest.TestCase):
    def test_gtk3_entry_loads_every_sheet_and_the_dialogs_directly(self):
        text = (CONFIG / 'gtk-3.0/gtk.css').read_text()
        imports = re.findall(r'(?m)^@import url\("([^"]+)"\);', text)
        self.assertEqual(imports, ['../goose/gtk3-windows.css', '../goose/gtk-tooltips.css', '../goose/thunar.css',
                                   '../goose/gtk3-dialogs.css', '../goose/gtk3-menus.css'])
        for name in imports:
            self.assertTrue((CONFIG / 'gtk-3.0' / name).resolve().is_file(), name)

    def test_the_dialogs_do_not_depend_on_the_thunar_sheet(self):
        for path in (GOOSE / 'thunar.css', TEMPLATES / 'thunar.css'):
            self.assertNotIn('@import', strip_comments(path.read_text()), path.name)

    def test_gtk4_entry_is_the_live_file_plus_the_colours_import(self):
        # Everything before the GTK 4 colours block is the file the user had, so the live copy
        # still counts as the original (pending) and not as drift.
        deploy = load_deploy()
        text = (CONFIG / 'gtk-4.0/gtk.css').read_text()
        head = text[:text.index('\n/* GoOSe colours for GTK 4')]
        digest = hashlib.sha256(head.encode()).hexdigest()
        self.assertIn(digest, deploy.ORIGINALS[Path('.config/gtk-4.0/gtk.css')])
        self.assertEqual(strip_comments(text[len(head):]).split(), ['@import', 'url("../goose/gtk4-colours.css");'])

    def test_the_gtk3_entry_was_the_live_file_plus_the_one_import(self):
        deploy = load_deploy()
        self.assertEqual(hashlib.sha256(original_gtk3_entry().encode()).hexdigest(),
                         next(iter(deploy.ORIGINALS[Path('.config/gtk-3.0/gtk.css')])))


def original_gtk3_entry():
    """~/.config/gtk-3.0/gtk.css as the user had it: the repo copy without the dialogs and the application-window imports."""
    text = (CONFIG / 'gtk-3.0/gtk.css').read_text()
    block = '\n/* Every GTK 3 dialog: Thunar\'s own, the portal file chooser, message boxes. */\n@import url("../goose/gtk3-dialogs.css");\n'
    windows = '\n/* GTK 3 application windows in the kit\'s colours. Optional: delete this one line to turn it off. */\n@import url("../goose/gtk3-windows.css");\n'
    assert block in text and windows in text
    return text.replace(block, '').replace(windows, '')


def load_deploy():
    spec = importlib.util.spec_from_file_location('goose_deploy_for_gtk_styles', DEPLOY)
    module = importlib.util.module_from_spec(spec)
    keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True
    try:
        spec.loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = keep
    return module


class DialogSheet(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.apply = load_apply()
        cls.css = DIALOGS.read_text()

    def test_every_rule_starts_at_a_dialog(self):
        parsed = rules(self.css)
        self.assertGreater(len(parsed), 100)
        scope = (r'^(dialog|messagedialog)( > (box|popover\.background|headerbar)\b|\.csd decoration$|\.solid-csd decoration$|$)')
        for selectors, _ in parsed:
            for selector in (s.strip() for s in selectors.split(',')):
                with self.subTest(selector=selector):
                    self.assertRegex(selector, scope)

    def test_nothing_reaches_the_thunar_main_window(self):
        # Thunar's main window is window.thunar: only thunar.css styles it. No selector here names it, a window or a class
        # a main window carries, and the tests below prove it with real widgets.
        for selectors, _ in rules(self.css):
            for selector in (s.strip() for s in selectors.split(',')):
                self.assertNotIn('thunar', selector)
                self.assertNotRegex(selector, r'^window|(^|\s)window[.\s:>]')

    def test_the_dialog_root_sets_only_its_fill(self):
        roots = [(s, b) for s, b in rules(self.css) if re.fullmatch(r'dialog,\s*messagedialog', s)]
        self.assertEqual(len(roots), 1)
        props = [p.split(':')[0].strip() for p in roots[0][1].split(';') if p.strip()]
        self.assertEqual(props, ['background-color', 'background-image'])
        self.assertIn('#1A1E21', roots[0][1])

    def test_title_bar_rules_are_on_dialog_nodes_only(self):
        found = False
        for selectors, _ in rules(self.css):
            for selector in (s.strip() for s in selectors.split(',')):
                if re.search(r'headerbar|titlebar|decoration', selector):
                    found = True
                    self.assertRegex(selector, r'^(dialog|messagedialog)( > headerbar\b|\.csd decoration$|\.solid-csd decoration$)')
        self.assertTrue(found, 'dialog title bars are styled on purpose')

    def test_the_popover_selectors_are_the_node_gtk_creates(self):
        # A popover is a child of the toplevel in GTK 3, so `dialog > box popover` never matches one.
        for selectors, _ in rules(self.css):
            for selector in (s.strip() for s in selectors.split(',')):
                if 'popover' in selector:
                    self.assertRegex(selector, r'^(dialog|messagedialog) > popover\.background\b')
                self.assertNotRegex(selector, r'box [^,]*popover')

    def test_only_kit_colours(self):
        theme = THEME.read_text()
        tokens = {h.upper() for h in re.findall(r'"(#[0-9A-Fa-f]{6})"', theme)}
        text = strip_comments(self.css)
        declarations = '\n'.join(body for _, body in rules(text))   # selectors may hold ids such as #add-color-button
        for literal in set(re.findall(r'#[0-9A-Fa-f]{3,8}\b', declarations)):
            self.assertIn(literal.upper(), tokens, f'{literal} is not a Theme.qml token')
        for base, alpha in re.findall(r'alpha\(\s*([#\w]+)\s*,\s*([0-9.]+)\s*\)', text):
            self.assertTrue(base == 'black' or base.upper() in tokens, base)
            self.assertIn(alpha, ALPHAS, f'alpha({base}, {alpha}) is not a kit state')
        # dangerPressed is mix(danger, bg, 0.16); no other colour function is a token.
        mixes = re.findall(r'\bmix\(\s*(#[0-9A-Fa-f]{6})\s*,\s*(#[0-9A-Fa-f]{6})\s*,\s*([0-9.]+)\s*\)', text)
        self.assertEqual(mixes and {(a.upper(), b.upper(), f) for a, b, f in mixes}, {('#F2889B', '#0B0C0D', '0.16')})
        self.assertIn('dangerPressed: mix(danger, bg, 0.16)', theme)
        self.assertNotRegex(text, r'\b(rgb|rgba|hsl|hsla|shade|lighter|darker)\s*\(')
        self.assertEqual(len(re.findall(r'\bmix\(', text)), len(mixes))

    def test_the_kit_fills_and_buttons(self):
        css = strip_comments(self.css)

        def body(selector):
            for selectors, block in rules(css):
                if selector in [s.strip() for s in selectors.split(',')]:
                    return block
            self.fail('no rule for ' + selector)
        self.assertIn('#1A1E21', body('dialog'))                                  # overlay: the modal level
        self.assertIn('#0B0C0D', body('dialog > box .view'))                      # wells: the canvas
        self.assertIn('#0E1012', body('dialog > box entry'))                      # fields: sunken
        self.assertIn('#1F2326', body('dialog > box button'))                     # secondary: control
        self.assertIn('#262A2E', body('dialog > box button:hover'))
        self.assertIn('#2C3135', body('dialog > box button:active'))
        self.assertIn('#D98B5F', body('dialog > box button.suggested-action'))    # primary: accent
        self.assertIn('#1A0F08', body('dialog > box button.suggested-action'))
        self.assertIn('border: none', body('dialog > box button'))                # no border
        self.assertIn('alpha(#F2889B, 0.14)', body('dialog > box button.destructive-action'))
        self.assertIn('background-color: #F2889B', body('dialog > box button.destructive-action:hover'))
        self.assertIn('mix(#F2889B, #0B0C0D, 0.16)', body('dialog > box button.destructive-action:active'))
        self.assertIn('alpha(#EEEAE4, 0.38)', body('dialog > box check'))   # lineControl
        self.assertIn('outline: 2px solid #E8A477', body('dialog > box button:focus'))
        self.assertIn('background-color: #1A1E21', body('dialog > headerbar'))     # a title bar matches the body

    def test_default_and_destructive_buttons_keep_contrast(self):
        for fill in ('#D98B5F', '#E49B70', '#C57A50'):
            self.assertGreaterEqual(contrast(fill, '#1A0F08'), 4.5, fill)
        self.assertGreaterEqual(contrast('#EEEAE4', '#1A1E21'), 4.5)
        self.assertGreaterEqual(contrast('#A6ACA9', '#1A1E21'), 4.5)
        self.assertGreaterEqual(contrast('#A6ACA9', '#0B0C0D'), 4.5)
        self.assertGreaterEqual(contrast('#E8A477', '#1A1E21'), 4.5)
        self.assertGreaterEqual(contrast('#EEEAE4', '#1F2326'), 4.5)             # label on a secondary button
        self.assertGreaterEqual(contrast('#F2889B', '#1A1E21'), 4.5)             # danger text on the dialog
        self.assertGreaterEqual(contrast('#1A0F08', '#F2889B'), 4.5)             # label on a hovered destructive button

    def test_parses_in_gtk_without_errors(self):
        try:
            import gi
            gi.require_version('Gtk', '3.0')
            from gi.repository import Gtk
        except (ImportError, ValueError):
            self.skipTest('PyGObject with GTK 3 is not installed')
        errors = []
        paths = [GOOSE / n for n in GTK_SHEETS if n != 'gtk4-menus.css'] + [CONFIG / 'gtk-3.0/gtk.css'] + [SHIM / 'gtk.css', SHIM / 'gtk-dark.css']
        for path in paths:
            provider = Gtk.CssProvider()
            provider.connect('parsing-error', lambda _p, section, error, n=path.name: errors.append(
                f'{n}:{section.get_start_line() + 1}: {error.message}'))
            try:
                provider.load_from_path(str(path))
            except Exception as error:  # GLib.Error carries the same message as the signal
                errors.append(f'{path.name}: {error}')
        self.assertEqual(errors, [])

    def test_every_scale_parses_in_gtk(self):
        try:
            import gi
            gi.require_version('Gtk', '3.0')
            from gi.repository import Gtk
        except (ImportError, ValueError):
            self.skipTest('PyGObject with GTK 3 is not installed')
        for scale in (0.8, 1.6):
            provider = Gtk.CssProvider()
            errors = []
            provider.connect('parsing-error', lambda _p, section, error: errors.append(error.message))
            provider.load_from_data(render(self.apply, 'gtk3-dialogs.css', scale).encode())
            self.assertEqual(errors, [], scale)


@unittest.skipUnless(probe_available(), 'PyGObject and broadwayd are needed')
class ThemeShim(unittest.TestCase):
    def test_shim_files_say_why_and_import_only_gtks_dark_sheet(self):
        for name in ('gtk.css', 'gtk-dark.css'):
            text = (SHIM / name).read_text()
            comments = re.findall(r'/\*(.*?)\*/', text, flags=re.S)
            self.assertEqual(len(comments), 1, name)
            self.assertIn('Adwaita-dark', comments[0])
            self.assertEqual(re.findall(r'@import[^;]*;', strip_comments(text)),
                             ['@import url("resource:///org/gtk/libgtk/theme/Adwaita/gtk-contained-dark.css");'])
            self.assertEqual(strip_comments(text).strip(), '@import url("resource:///org/gtk/libgtk/theme/Adwaita/gtk-contained-dark.css");')

    def test_the_resource_the_shim_imports_exists_in_gtk(self):
        code = ('import gi; gi.require_version("Gtk", "3.0"); from gi.repository import Gtk, Gio; '
                'Gio.resources_lookup_data("/org/gtk/libgtk/theme/Adwaita/gtk-contained-dark.css", 0); print("ok")')
        out = subprocess.run([sys.executable, '-I', '-c', code], capture_output=True, text=True, env={'PATH': '/usr/bin:/bin'})
        self.assertIn('ok', out.stdout, out.stderr[-500:])

    def test_without_the_shim_gtk_falls_back_to_light_adwaita(self):
        base = run_probe({'mode': 'base'})
        self.assertEqual(base['background'][:3], [246, 245, 244])
        self.assertEqual(base['color'][:3], [46, 52, 54])

    def test_with_the_shim_dialogs_get_dark_adwaita(self):
        base = run_probe({'mode': 'base'}, shim=True)
        self.assertEqual(base['background'][:3], [53, 53, 53])
        self.assertEqual(base['color'][:3], [238, 238, 236])

    def test_deploy_installs_the_shim_as_new_files(self):
        deploy = load_deploy()
        shim = [p for p in deploy.tracked() if p.parts[:3] == ('.local', 'share', 'themes')]
        self.assertEqual(sorted(str(p) for p in shim), ['.local/share/themes/Adwaita-dark/gtk-3.0/gtk-dark.css',
                                                        '.local/share/themes/Adwaita-dark/gtk-3.0/gtk.css'])
        with tempfile.TemporaryDirectory() as home:
            with mock.patch.object(deploy, 'HOME', Path(home)), mock.patch.object(deploy, 'load_held', return_value={}):
                states = deploy.classify({})
            for rel in shim:
                self.assertEqual(states[rel], 'pending', rel)
                deploy.copy_entry(deploy.TREE / rel, Path(home) / rel)   # what `deploy --apply` does for a pending path
                self.assertEqual((Path(home) / rel).read_bytes(), (deploy.TREE / rel).read_bytes())


@unittest.skipUnless(probe_available(), 'PyGObject and broadwayd are needed')
class SheetOnBothBases(unittest.TestCase):
    """The same GoOSe result on light Adwaita (the base GTK falls back to today) and on dark Adwaita (the base once the
    shim is installed), judged on the computed style of every widget of dialogs holding one of everything."""

    @classmethod
    def setUpClass(cls):
        sheet = str(DIALOGS)
        cls.light = run_probe({'mode': 'dialog', 'sheets': [sheet]})
        cls.dark = run_probe({'mode': 'dialog', 'sheets': [sheet]}, shim=True)
        cls.bare = run_probe({'mode': 'dialog', 'sheets': []})

    def test_dialogs_are_identical_on_light_and_dark_adwaita(self):
        for kind in ('plain', 'headerbar'):
            # The dialog window's own colour and edge colour are not drawn with (the box and the title bar set theirs).
            found = style_differences(self.light[kind]['nodes'], self.dark[kind]['nodes'],
                                      skip={(n, p) for n in self.light[kind]['nodes'] if ' Dialog ' in n or n.endswith(' Dialog')
                                            for p in ('color', 'border-color')})
            with self.subTest(kind=kind):
                self.assertEqual(found, [])

    def test_the_sheet_makes_the_light_base_dark(self):
        # Without the sheet the same dialog is light; with it the body, the fields and the buttons are the kit's.
        for kind in ('plain', 'headerbar'):
            bare, sheet = self.bare[kind]['nodes'], self.light[kind]['nodes']
            box = next(k for k in sheet if ' Box ' in k and 'dialog-vbox' in k)
            self.assertEqual(sheet[box]['normal']['background-color'][:3], hex_rgb('#1A1E21'))
            self.assertNotEqual(bare[box]['normal']['background-color'][:3], hex_rgb('#1A1E21'))
            entry = next(k for k in sheet if ' Entry ' in k)
            self.assertEqual(sheet[entry]['normal']['background-color'][:3], hex_rgb('#0E1012'))
            button = next(k for k in sheet if ' Button ' in k and 'suggested-action' in k)
            self.assertEqual(sheet[button]['normal']['background-color'][:3], hex_rgb('#D98B5F'))
            tree = next(k for k in sheet if ' TreeView ' in k)
            self.assertEqual(sheet[tree]['normal']['background-color'][:3], hex_rgb('#0B0C0D'))

    def test_header_bar_dialogs_match_their_body(self):
        nodes = self.light['headerbar']['nodes']
        bar = next(k for k in nodes if ' HeaderBar ' in k)
        self.assertEqual(nodes[bar]['normal']['background-color'][:3], hex_rgb('#1A1E21'))
        self.assertEqual(nodes[bar]['normal']['color'][:3], hex_rgb('#EEEAE4'))
        self.assertEqual(nodes[bar]['normal']['font'][0], 'Adwaita Sans')
        # the header bar's own buttons are the kit's secondary and primary buttons
        cancel = next(k for k in nodes if ' Button ' in k and 'text-button' in k and 'suggested-action' not in k and k > bar and 'close' not in k)
        self.assertEqual(nodes[cancel]['normal']['background-color'][:3], hex_rgb('#1F2326'))
        ok = next(k for k in nodes if ' Button ' in k and 'suggested-action' in k)
        self.assertEqual(nodes[ok]['normal']['background-color'][:3], hex_rgb('#D98B5F'))

    def test_an_application_window_with_a_header_bar_is_not_touched(self):
        self.assertEqual(style_differences(self.bare['app window']['nodes'], self.light['app window']['nodes']), [])


@unittest.skipUnless(probe_available(), 'PyGObject and broadwayd are needed')
class Popovers(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.with_sheet = run_probe({'mode': 'popover', 'sheets': [str(DIALOGS)]})
        cls.without = run_probe({'mode': 'popover', 'sheets': []})

    def test_the_popover_is_a_child_of_the_dialog_node(self):
        lines = self.with_sheet['nodes'].splitlines()
        self.assertTrue(lines[0].startswith('dialog'), lines[0])
        self.assertTrue(any(re.match(r'^  popover\.background\b', line) for line in lines), 'popover.background under dialog')
        self.assertFalse(any(re.match(r'^\s{3,}popover\b', line) for line in lines), 'not under the content box')

    def test_the_popover_selectors_really_match(self):
        sheet, bare = self.with_sheet, self.without
        self.assertEqual(sheet['popover'][:3], hex_rgb('#1A1E21'))
        self.assertNotEqual(bare['popover'][:3], hex_rgb('#1A1E21'))
        self.assertEqual(sheet['popover_color'][:3], hex_rgb('#EEEAE4'))
        self.assertEqual(sheet['entry'][:3], hex_rgb('#0E1012'))
        self.assertEqual(sheet['button'][:3], hex_rgb('#1F2326'))
        self.assertEqual(sheet['model'], 32)                                  # a menu row is the kit's 32px


@unittest.skipUnless(probe_available(), 'PyGObject and broadwayd are needed')
class NotesDialogs(unittest.TestCase):
    """GoOSe Notes styles its own message dialogs at application priority; this sheet loads at user priority and wins
    wherever both set a property, so the sheet's messagedialog values are Notes' own."""

    @classmethod
    def setUpClass(cls):
        spec = {'mode': 'notes', 'notes_dir': str(NOTES)}
        cls.without = run_probe(dict(spec, sheets=[]))
        cls.with_sheet = run_probe(dict(spec, sheets=[str(DIALOGS)]))

    def test_the_move_to_trash_and_error_dialogs_look_exactly_as_without_the_sheet(self):
        for key in ('delete', 'error'):
            with self.subTest(dialog=key):
                self.assertEqual(style_differences(self.without[key], self.with_sheet[key]), [])

    def test_the_frame_shadow_is_notes(self):
        notes = re.search(r'messagedialog decoration \{[^}]*box-shadow: ([^;]*);', (NOTES / 'app.py').read_text()).group(1)
        sheet = next(b for s, b in rules(DIALOGS.read_text())
                     if 'messagedialog.csd decoration' in [x.strip() for x in s.split(',')])
        sheet = re.search(r'box-shadow: ([^;]*);', sheet).group(1)
        lengths = lambda text: re.findall(r'(?<![\w.])\d+px', text)
        self.assertEqual(lengths(sheet), lengths(notes))        # 0 8px 24px, 0 0 0 1px
        self.assertIn('alpha(black, 0.5)', sheet)
        self.assertIn('@goose_shadow', notes)                    # alpha(black, 0.50)

    def test_the_comparison_sees_notes_own_values(self):
        nodes = self.with_sheet['delete']
        confirm = next(k for k in nodes if 'destructive-action' in k)
        self.assertEqual(nodes[confirm]['normal']['background-color'], [242, 136, 155, 0.14])   # dangerSoft
        self.assertEqual(nodes[confirm]['hover']['background-color'][:3], hex_rgb('#F2889B'))   # danger
        self.assertEqual(nodes[confirm]['normal']['min-height'], 34)
        self.assertEqual(nodes[confirm]['active']['background-color'][:3], [205, 116, 132])   # dangerPressed
        self.assertEqual(nodes[confirm]['normal']['margin'], [0, 0, 0, 8])
        self.assertEqual(nodes['decoration']['normal']['border-radius'], 12)


@unittest.skipUnless(probe_available(), 'PyGObject and broadwayd are needed')
class MainWindowsAreNotDialogs(unittest.TestCase):
    def test_window_thunar_and_a_plain_window_are_not_reached(self):
        spec = {'mode': 'thunar'}
        without = run_probe(dict(spec, sheets=[]))
        with_sheet = run_probe(dict(spec, sheets=[str(DIALOGS)]))
        for name in without:
            with self.subTest(window=name):
                self.assertEqual(without[name], with_sheet[name])


class ThunarSheet(unittest.TestCase):
    def test_menubar_open_item_has_no_blue_underline_and_takes_the_pressed_tint(self):
        css = strip_comments((GOOSE / 'thunar.css').read_text())
        found = [(s, b) for s, b in rules(css) if '.thunar menubar > menuitem:hover' in s]
        self.assertEqual(len(found), 1)
        self.assertIn('box-shadow: none', found[0][1])
        self.assertIn('alpha(#EEEAE4, 0.09)', found[0][1])

    def test_the_status_bar_holder_takes_the_surface_colour(self):
        css = strip_comments((GOOSE / 'thunar.css').read_text())
        found = [b for s, b in rules(css) if s.strip() == '.thunar grid > widget']
        self.assertEqual(len(found), 1)
        self.assertIn('background-color: #121517', found[0])


class DeployWiring(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.deploy = load_deploy()

    def classify(self, live, manifest=None):
        rel = Path('.config/gtk-3.0/gtk.css')
        with tempfile.TemporaryDirectory() as home:
            if live is not None:
                (Path(home) / rel).parent.mkdir(parents=True)
                (Path(home) / rel).write_bytes(live)
            with mock.patch.object(self.deploy, 'HOME', Path(home)), mock.patch.object(self.deploy, 'load_held', return_value={}):
                return self.deploy.classify(manifest or {})[rel]

    def test_the_hand_written_gtk_files_are_in_the_deploy_tree(self):
        tracked = {str(p) for p in self.deploy.tracked()}
        self.assertIn('.config/gtk-3.0/gtk.css', tracked)
        self.assertIn('.config/gtk-4.0/gtk.css', tracked)

    def test_the_live_original_not_in_the_manifest_is_replaced_not_skipped_as_drift(self):
        self.assertEqual(self.classify(original_gtk3_entry().encode()), 'pending')

    def test_an_edited_live_file_is_still_drift(self):
        self.assertEqual(self.classify(b'/* the user edited this */\n'), 'drift')

    def test_a_missing_live_file_is_pending(self):
        self.assertEqual(self.classify(None), 'pending')

    def test_a_recorded_then_edited_file_is_drift(self):
        rel = '.config/gtk-3.0/gtk.css'
        self.assertEqual(self.classify(b'edited', {rel: 'sha-of-something-else'}), 'drift')

    def test_the_restart_reminder_names_the_portal_and_thunar(self):
        note = self.deploy.GTK_RESTART_NOTE
        self.assertIn('xdg-desktop-portal-gtk', note)
        self.assertIn('thunar.service', note)
        self.assertTrue(self.deploy.gtk_style_changed([Path('.config/goose/gtk3-dialogs.css')]))
        self.assertTrue(self.deploy.gtk_style_changed([Path('.config/gtk-3.0/gtk.css')]))
        self.assertTrue(self.deploy.gtk_style_changed([Path('.local/share/themes/Adwaita-dark/gtk-3.0/gtk.css')]))
        self.assertFalse(self.deploy.gtk_style_changed([Path('.config/goose/ui.json'), Path('.config/fuzzel/fuzzel.ini')]))

    def test_super_e_launches_the_wrapper_not_the_session_path_thunar(self):
        # The session PATH has no ~/.local/bin, so a bare "thunar" runs /usr/bin/thunar and never the
        # wrapper that starts the patched build (the GoOSe-styled copy progress window).
        lua = (ROOT / 'home/.config/hypr/hyprland.lua').read_text()
        self.assertIn('hl.bind("SUPER + E", app("/home/xhr1s/.local/bin/thunar"))', lua)
        self.assertNotRegex(lua, r'app\("thunar[^"]*"\)')

    def test_dock_and_palette_launch_the_wrapper_too(self):
        # Thunar is single-instance, so whichever launcher opens the first window decides whether the
        # session gets the patched build; the dock tile and the palette entry must use the wrapper as well.
        dock = (ROOT / 'home/.config/quickshell/DesktopDock.qml').read_text()
        self.assertIn('command: ["/home/xhr1s/.local/bin/thunar"]', dock)
        self.assertNotIn('command: ["thunar"]', dock)
        commands = json.loads((ROOT / 'home/.local/share/xhr1s-desktop/commands.json').read_text())['commands']
        files = next(item for item in commands if item['id'] == 'apps.files')
        self.assertEqual(files['argv'], ['/home/xhr1s/.local/bin/thunar'])
        self.assertIn("'thunar'", (ROOT / 'home/.local/bin/desktop-commands').read_text())

    def test_goose_ui_apply_prints_the_same_reminder(self):
        text = APPLY.read_text()
        self.assertIn('xdg-desktop-portal-gtk', text)
        self.assertIn('thunar.service', text)


class BuildScript(unittest.TestCase):
    def test_overrides_are_documented_and_default_to_the_live_path(self):
        text = BUILD.read_text()
        self.assertIn('target=${THUNAR_TARGET:-/home/xhr1s/.local/opt/thunar-custom-icon/4.20.10/thunar}', text)
        self.assertIn('tarball=${THUNAR_TARBALL:-}', text)
        readme = (BUILD.parent / 'README.md').read_text()
        self.assertIn('THUNAR_TARGET', readme)
        self.assertIn('THUNAR_TARBALL', readme)

    def test_a_local_tarball_skips_the_download_and_keeps_the_checksum(self):
        text = BUILD.read_text()
        self.assertRegex(text, r'if \[\[ -n \$tarball \]\]; then\n.*\n.*cp -- "\$tarball"[^\n]*\nelse\n\s+curl ')
        self.assertLess(text.index('cp -- "$tarball"'), text.index('sha256sum --check'))
        self.assertIn('source_sha256=a5a32b51028dc821155e44cdec025fe70398bae193c619ae6ba8b1babf6f49f1', text)

    def test_four_patches_apply_in_order(self):
        text = BUILD.read_text()
        names = ['custom-icon-read', 'extension-accent', 'progress-dialog-css-name', 'destructive-confirm']
        found = re.findall(r'-p1 < "\$script_dir/thunar-4\.20\.10-([a-z-]+)\.patch"', text)
        self.assertEqual(found, names)
        for name in names:
            self.assertTrue((BUILD.parent / f'thunar-4.20.10-{name}.patch').is_file())
        patch = (BUILD.parent / 'thunar-4.20.10-destructive-confirm.patch').read_text()
        self.assertEqual(patch.count('GTK_STYLE_CLASS_DESTRUCTIVE_ACTION'), 2)
        self.assertNotIn('gtk_dialog_set_default_response', ''.join(l for l in patch.splitlines() if l.startswith(('+', '-'))))

    def test_it_parses(self):
        self.assertEqual(subprocess.run(['bash', '-n', str(BUILD)], capture_output=True).returncode, 0)

    def test_the_overrides_do_not_bypass_the_version_check(self):
        # A dry run: pacman is replaced by a stub that reports another version, so the script stops before any download,
        # build or install, whatever the overrides say.
        with tempfile.TemporaryDirectory() as tmp:
            stub = Path(tmp) / 'pacman'
            stub.write_text('#!/bin/sh\necho "thunar 4.21.0-1"\n')
            stub.chmod(0o755)
            env = {'PATH': f'{tmp}:/usr/bin:/bin', 'THUNAR_TARGET': str(Path(tmp) / 'out/thunar'),
                   'THUNAR_TARBALL': str(Path(tmp) / 'missing.tar.bz2')}
            result = subprocess.run(['bash', str(BUILD)], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn('refusing to build', result.stderr)
            self.assertFalse((Path(tmp) / 'out').exists())


# ---------------------------------------------------------------------------------------------------------------------------
# gtk3-windows.css: application windows
# ---------------------------------------------------------------------------------------------------------------------------
SCOPE = 'window.background:not(.thunar):not(.goose-note):not(.goose-library):not(.note-pill):not(.popup)'
# Colour-only: the sheet may set these properties and no other (no size, padding, margin, font, radius or border width).
WINDOW_PROPERTIES = {'background-color', 'background-image', 'color', 'border-color', 'box-shadow', 'text-shadow', 'caret-color',
                     'outline-color', 'opacity', '-gtk-icon-shadow'}


def alpha_over(top, alpha, under):
    """Alpha-composite one hex colour over another: the opaque colour the eye sees."""
    return '#' + ''.join('%02X' % round(a * alpha + b * (1 - alpha)) for a, b in zip(hex_rgb(top), hex_rgb(under)))


class WindowSheet(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.apply = load_apply()
        cls.css = WINDOWS.read_text()
        cls.rules = rules(cls.css)

    def selectors(self):
        for selectors, body in self.rules:
            for selector in (s.strip() for s in selectors.split(',')):
                yield selector, body

    def test_every_selector_starts_at_the_scope(self):
        self.assertGreater(len(self.rules), 100)
        for selector, _ in self.selectors():
            with self.subTest(selector=selector):
                self.assertTrue(selector == SCOPE or selector.startswith(SCOPE + ' '), selector)

    def test_the_scope_leaves_out_thunar_notes_pill_and_popup_windows(self):
        for name in ('thunar', 'goose-note', 'goose-library', 'note-pill', 'popup'):
            self.assertIn(f':not(.{name})', SCOPE)
        # Not one selector names them anywhere else, so no rule can be written for them by accident.
        for selector, _ in self.selectors():
            rest = selector[len(SCOPE):]
            for word in ('thunar', 'goose', 'popup', 'dialog', 'messagedialog', 'tooltip', 'decoration', 'csd'):
                self.assertNotRegex(rest, rf'(^|[\s.>:]){word}\b', f'{word} in {selector}')
            self.assertNotRegex(rest, r'(^|[\s>])(menu|window)\b', selector)   # menubar and menuitem are fine; a menu and a window are not
            self.assertIsNone(re.match(r'^\s*>\s*(?!\s|popover\.background)', rest), selector)   # the only child combinator at the top is the popover

    def test_only_kit_colours(self):
        theme = THEME.read_text()
        tokens = {h.upper() for h in re.findall(r'"(#[0-9A-Fa-f]{6})"', theme)}
        text = strip_comments(self.css)
        declarations = '\n'.join(body for _, body in self.rules)
        for literal in set(re.findall(r'#[0-9A-Fa-f]{3,8}\b', declarations)):
            self.assertIn(literal.upper(), tokens, f'{literal} is not a Theme.qml token')
        for base, alpha in re.findall(r'alpha\(\s*([#\w]+)\s*,\s*([0-9.]+)\s*\)', text):
            self.assertTrue(base == 'black' or base.upper() in tokens, base)
            self.assertIn(alpha, ALPHAS, f'alpha({base}, {alpha}) is not a kit state')
        mixes = {(a.upper(), b.upper(), f) for a, b, f in re.findall(
            r'\bmix\(\s*(#[0-9A-Fa-f]{6})\s*,\s*(#[0-9A-Fa-f]{6})\s*,\s*([0-9.]+)\s*\)', text)}
        # dangerPressed (danger mixed 16% toward bg) and the line over the canvas as one opaque colour (the text colour at 7.5%)
        self.assertEqual(mixes, {('#F2889B', '#0B0C0D', '0.16'), ('#0B0C0D', '#EEEAE4', '0.075')})
        self.assertEqual(len(re.findall(r'\bmix\(', text)), len(re.findall(r'\bmix\(\s*#', text)))
        self.assertEqual(re.findall(r'\b(?:rgb|rgba|hsl|hsla|shade|lighter|darker)\s*\(', text), [])

    def test_colours_only_no_sizes(self):
        used = set()
        for selector, body in self.selectors():
            for decl in (d for d in body.split(';') if d.strip()):
                used.add(decl.split(':')[0].strip())
        self.assertLessEqual(used, WINDOW_PROPERTIES)
        # border-color, never the border shorthand, keeps every border's width; box-shadow only ever repaints Adwaita's own
        for selector, body in self.selectors():
            for value in re.findall(r'box-shadow:\s*([^;]+);', body):
                self.assertRegex(value.strip(), r'^(none|inset 0 -?2px #D98B5F|inset -?2px 0 #D98B5F|inset 0 2px #D98B5F|0 0 0 2px #E8A477)$')
        without_shadows = re.sub(r'box-shadow:[^;]*;', '', strip_comments(self.css))
        self.assertEqual(re.findall(r'-?\b\d+(?:\.\d+)?(?:px|pt|em|rem)\b', without_shadows), [], 'a length outside a shadow')

    def test_it_defines_no_named_colour_and_imports_nothing(self):
        # Qt (QT_QPA_PLATFORMTHEME=gtk3) builds its palette from the theme's named colours; this sheet defines none.
        text = strip_comments(self.css)
        self.assertNotIn('@define-color', text)
        self.assertNotIn('@import', text)
        self.assertNotIn('@', text)

    def test_text_keeps_contrast_on_every_fill(self):
        text, muted, accent_text = '#EEEAE4', '#A6ACA9', '#E8A477'
        fills = {'window and bars (surface)': '#121517', 'views (bg)': '#0B0C0D', 'fields (sunken)': '#0E1012',
                 'secondary button': '#1F2326', 'secondary hover': '#262A2E', 'secondary pressed': '#2C3135', 'popover (overlay)': '#1A1E21'}
        for name, fill in fills.items():
            self.assertGreaterEqual(contrast(text, fill), 4.5, name)
        for fill in ('#121517', '#0B0C0D', '#1A1E21'):
            self.assertGreaterEqual(contrast(muted, fill), 4.5, fill)
            self.assertGreaterEqual(contrast(accent_text, fill), 4.5, fill)
        # a selected row is accentSoft (14% Ember): the text colour is kept and stays readable on the blend, over the canvas and the surface
        for under in ('#0B0C0D', '#121517', '#1A1E21'):
            blend = alpha_over('#D98B5F', 0.14, under)
            self.assertGreaterEqual(contrast(text, blend), 7, f'selected row over {under}')
            self.assertGreaterEqual(contrast(text, alpha_over('#D98B5F', 0.30, under)), 4.5, f'selected text over {under}')
        # textOnAccent on the primary button in every state, and on a destructive button's solid hover and pressed fills
        for fill in ('#D98B5F', '#E49B70', '#C57A50', '#F2889B', '#CD7484'):
            self.assertGreaterEqual(contrast('#1A0F08', fill), 4.5, fill)
        self.assertGreaterEqual(contrast('#F2889B', alpha_over('#F2889B', 0.14, '#121517')), 4.5)   # danger text on dangerSoft

    def test_the_selection_is_the_kits_and_never_adwaitas_blue(self):
        css = strip_comments(self.css)
        self.assertEqual(re.findall(r'(?i)#(?:15539e|3584e4|1b6acb)', css), [])
        selected = [b for s, b in self.rules if f'{SCOPE} .view:selected' in [x.strip() for x in s.split(',')]]
        self.assertEqual(len(selected), 1)
        for body in selected:
            self.assertIn('alpha(#D98B5F, 0.14)', body)
            self.assertIn('color: #EEEAE4', body)

    def test_the_popover_and_column_line_rules_exist(self):
        css = strip_comments(self.css)
        self.assertIn(f'{SCOPE} > popover.background', css)
        # FSearch draws column lines from the view's colour with the alpha dropped: opaque, and not the text colour
        found = [b for s, b in self.rules if f'{SCOPE} treeview.view.separator' in s]
        self.assertEqual(len(found), 1)
        self.assertIn('mix(#0B0C0D, #EEEAE4, 0.075)', found[0])

    def test_it_is_a_deploy_target_and_the_first_import(self):
        self.assertEqual(self.apply.TARGETS['gtk3-windows.css'], self.apply.HOME / '.config/goose/gtk3-windows.css')
        self.assertTrue((TEMPLATES / 'gtk3-windows.css').is_file())
        text = (CONFIG / 'gtk-3.0/gtk.css').read_text()
        imports = re.findall(r'(?m)^@import url\("([^"]+)"\);', text)
        self.assertEqual(imports[0], '../goose/gtk3-windows.css')
        # before thunar.css, the dialogs and the menus, so their rules (all at the same priority) are read after it
        order = [imports.index(f'../goose/{n}.css') for n in ('gtk3-windows', 'thunar', 'gtk3-dialogs', 'gtk3-menus')]
        self.assertEqual(order, sorted(order))
        # one line turns it on: that line and its comment are all that mention the sheet
        self.assertEqual(text.count('gtk3-windows'), 1)
        self.assertNotIn('@import', strip_comments(THUNAR_CSS.read_text()))

    def test_deploy_carries_the_new_sheet(self):
        deploy = load_deploy()
        self.assertIn('.config/goose/gtk3-windows.css', {str(p) for p in deploy.tracked()})
        self.assertTrue(deploy.gtk_style_changed([Path('.config/goose/gtk3-windows.css')]))

    def test_every_scale_parses_in_gtk(self):
        try:
            import gi
            gi.require_version('Gtk', '3.0')
            from gi.repository import Gtk
        except (ImportError, ValueError):
            self.skipTest('PyGObject with GTK 3 is not installed')
        for scale in (0.8, 1.0, 1.6):
            provider = Gtk.CssProvider()
            errors = []
            provider.connect('parsing-error', lambda _p, section, error: errors.append(
                f'{section.get_start_line() + 1}: {error.message}'))
            provider.load_from_data(render(self.apply, 'gtk3-windows.css', scale).encode())
            self.assertEqual(errors, [], scale)

    def test_the_rendered_sheet_does_not_depend_on_the_ui_scale(self):
        # colours only: the template holds no {{ }} token, so every scale renders the same bytes
        self.assertNotIn('{{', (TEMPLATES / 'gtk3-windows.css').read_text())
        self.assertEqual(render(self.apply, 'gtk3-windows.css', 0.8), render(self.apply, 'gtk3-windows.css', 1.6))


def _differences(without, with_sheet, skip=(), ignore=()):
    """Every (widget, state, property) whose computed value differs between two window_report results (a window or a nodes tree)."""
    found = []
    for name, states in without.items():
        if name in ignore:
            continue
        if name not in with_sheet:
            found.append((name, 'missing'))
            continue
        if name in ('internal nodes', 'menu popup'):
            found += [(name + ' ' + n, *d) for n, v in states.items() for d in _differences({n: v}, {n: with_sheet[name][n]})]
            continue
        for state, props in states.items():
            for prop, value in props.items():
                if prop not in skip and value != with_sheet[name][state][prop]:
                    found.append((name, state, prop, value, with_sheet[name][state][prop]))
    return found


@unittest.skipUnless(probe_available(), 'PyGObject and broadwayd are needed')
class WindowSheetStyles(unittest.TestCase):
    """The sheet on real widgets: the kit's colours on an application window, the same on light and dark Adwaita."""

    @classmethod
    def setUpClass(cls):
        spec = {'mode': 'window', 'kind': 'app', 'sheets': [str(WINDOWS)]}
        cls.light = run_probe(spec)
        cls.dark = run_probe(spec, shim=True)
        cls.bare = run_probe(dict(spec, sheets=[]), shim=True)

    def colour(self, report, name, prop='background-color', state=None):
        states = report[name]
        return states[state or ('normal' if 'normal' in states else 'own')][prop][:3]

    def test_the_window_chrome_views_and_fields_are_the_kits(self):
        for report in (self.light, self.dark):
            for name, token in (('window', '#121517'), ('headerbar', '#121517'), ('menubar', '#121517'), ('toolbar', '#121517'),
                                ('status bar', '#121517'), ('action bar', '#121517'), ('sidebar', '#121517'), ('entry', '#0E1012'),
                                ('search entry', '#0E1012'), ('spin button', '#0E1012'), ('tree view widget', '#0B0C0D'),
                                ('text view', '#0B0C0D'), ('list box', '#0B0C0D'), ('button', '#1F2326'), ('headerbar button', '#1F2326'),
                                ('switch', '#1F2326'), ('notebook header', '#121517')):
                with self.subTest(widget=name):
                    self.assertEqual(self.colour(report, name), hex_rgb(token))

    def test_buttons_in_every_state(self):
        for report in (self.light, self.dark):
            self.assertEqual(self.colour(report, 'button', state='hover'), hex_rgb('#262A2E'))
            self.assertEqual(self.colour(report, 'button', state='active'), hex_rgb('#2C3135'))
            self.assertEqual(self.colour(report, 'button suggested-action'), hex_rgb('#D98B5F'))
            self.assertEqual(self.colour(report, 'button suggested-action', state='hover'), hex_rgb('#E49B70'))
            self.assertEqual(self.colour(report, 'button suggested-action', state='active'), hex_rgb('#C57A50'))
            self.assertEqual(self.colour(report, 'button suggested-action', 'color'), hex_rgb('#1A0F08'))
            self.assertEqual(report['button destructive-action']['normal']['background-color'], [242, 136, 155, 0.14])
            self.assertEqual(self.colour(report, 'button destructive-action', state='hover'), hex_rgb('#F2889B'))
            self.assertEqual(self.colour(report, 'button destructive-action', state='active'), [205, 116, 132])
            self.assertEqual(report['button flat']['hover']['background-color'], [238, 234, 228, 0.05])
            self.assertEqual(self.colour(report, 'link button', 'color'), hex_rgb('#E8A477'))

    def test_the_selection_is_accentSoft_with_readable_text(self):
        for report in (self.light, self.dark):
            row = report['tree view widget']['selected']
            self.assertEqual(row['background-color'], [217, 139, 95, 0.14])
            self.assertEqual(row['color'][:3], hex_rgb('#EEEAE4'))
            self.assertEqual(report['list row selected']['own']['background-color'], [217, 139, 95, 0.14])
            self.assertEqual(report['sidebar row selected']['own']['background-color'], [238, 234, 228, 0.12])

    def test_fields_edges_and_focus(self):
        for report in (self.light, self.dark):
            self.assertEqual(report['entry']['normal']['border-color'], [238, 234, 228, 0.13])
            self.assertEqual(report['entry']['hover']['border-color'], [238, 234, 228, 0.2])
            self.assertEqual(report['entry']['focus']['border-color'], [217, 139, 95, 0.5])
            self.assertEqual(report['entry error']['normal']['border-color'], [242, 136, 155, 0.5])
            self.assertEqual(self.colour(report, 'button', 'outline-color', 'focus'), hex_rgb('#E8A477'))

    def test_check_radio_switch_scale_and_progress(self):
        for report in (self.light, self.dark):
            for name in ('check indicator', 'radio indicator'):
                self.assertEqual(report[name]['normal']['border-color'], [238, 234, 228, 0.38])        # lineControl
                self.assertEqual(report[name]['hover']['border-color'], [238, 234, 228, 0.55])
                self.assertEqual(report[name]['checked']['background-color'][:3], hex_rgb('#D98B5F'))
                self.assertEqual(report[name]['checked+hover']['background-color'][:3], hex_rgb('#E49B70'))
                self.assertEqual(report[name]['checked']['color'][:3], hex_rgb('#1A0F08'))
            self.assertEqual(self.colour(report, 'switch checked', 'background-color', 'own'), hex_rgb('#D98B5F'))
            nodes = report['internal nodes']
            self.assertEqual(nodes['scale highlight']['normal']['background-color'][:3], hex_rgb('#D98B5F'))
            self.assertEqual(nodes['progress fill']['normal']['background-color'][:3], hex_rgb('#D98B5F'))
            self.assertEqual(nodes['scale trough']['normal']['background-color'], [238, 234, 228, 0.13])
            self.assertEqual(nodes['scale slider']['normal']['background-color'][:3], hex_rgb('#EEEAE4'))
            self.assertEqual(nodes['switch slider']['normal']['background-color'][:3], hex_rgb('#EEEAE4'))

    def test_notebook_tabs_and_banners(self):
        for report in (self.light, self.dark):
            self.assertEqual(report['notebook tab']['checked']['color'][:3], hex_rgb('#EEEAE4'))
            self.assertEqual(report['notebook tab']['normal']['color'][:3], hex_rgb('#A6ACA9'))
            self.assertEqual(report['notebook tab']['hover']['background-color'], [238, 234, 228, 0.05])
            self.assertEqual(report['infobar']['own']['background-color'], [154, 173, 184, 0.14])
            self.assertEqual(report['infobar warning']['own']['background-color'], [233, 199, 95, 0.14])
            self.assertEqual(report['infobar error']['own']['background-color'], [242, 136, 155, 0.14])

    def test_an_application_window_is_identical_on_light_and_dark_adwaita(self):
        # The window's own widgets set every property the base would supply; the Gtk.ApplicationWindow itself and the leaf
        # nodes GTK paints with the base's own metrics are compared on colour only.
        # (the menu bar's popped-up menu is the menu sheet's, which this file does not load)
        self.assertEqual(_differences(self.light, self.dark, ignore=('menu popup',)), [])

    def test_the_sheet_changes_the_dark_base(self):
        self.assertNotEqual(self.colour(self.bare, 'window'), hex_rgb('#121517'))
        self.assertNotEqual(self.bare['tree view widget']['selected']['background-color'], self.dark['tree view widget']['selected']['background-color'])
        self.assertEqual(self.colour(self.bare, 'tree view widget', 'background-color', 'selected'), [21, 83, 158])   # Adwaita's blue

    def test_only_colours_change_never_a_size(self):
        geometry = ('padding', 'margin', 'border-width', 'min-width', 'min-height', 'border-radius', 'font')
        for name, states in self.dark.items():
            if name in ('internal nodes', 'menu popup'):
                continue
            for state, props in states.items():
                for prop in geometry:
                    self.assertEqual(props[prop], self.bare[name][state][prop], f'{name} {state} {prop}')


@unittest.skipUnless(probe_available(), 'PyGObject and broadwayd are needed')
class WindowSheetStaysOut(unittest.TestCase):
    """What the sheet must never reach: Thunar's main window, GoOSe Notes' windows, dialogs, popup windows and tooltips. Each is
    built with and without the sheet (and in the real stack of sheets) and every computed value is compared."""

    def pair(self, spec, shim=True, extra=()):
        sheets = [str(p) for p in extra]
        without = run_probe(dict(spec, sheets=sheets), shim=shim)
        with_sheet = run_probe(dict(spec, sheets=[str(WINDOWS)] + sheets), shim=shim)
        return without, with_sheet

    def assertUntouched(self, spec, extra=(), shim=True):
        without, with_sheet = self.pair(spec, shim, extra)
        self.assertEqual(_differences(without, with_sheet), [])
        return without, with_sheet

    def test_window_thunar_and_everything_in_it(self):
        for shim in (True, False):
            self.assertUntouched({'mode': 'window', 'kind': 'app', 'window_classes': ['thunar']}, shim=shim)
            self.assertUntouched({'mode': 'window', 'kind': 'app', 'window_classes': ['thunar']}, extra=[THUNAR_CSS], shim=shim)

    def test_the_thunar_sheet_still_wins_inside_the_application_window_scope(self):
        # with thunar.css the Thunar window is the kit's; the window sheet adds nothing to it
        without, with_sheet = self.assertUntouched({'mode': 'window', 'kind': 'app', 'window_classes': ['thunar']}, extra=[THUNAR_CSS])
        self.assertEqual(with_sheet['entry']['normal']['background-color'][:3], hex_rgb('#0E1012'))
        self.assertEqual(with_sheet['entry']['normal']['border-color'], [238, 234, 228, 0.13])

    def test_goose_notes_windows_even_with_notes_own_css(self):
        for cls in ('goose-note', 'goose-library'):
            for shim in (True, False):
                with self.subTest(window=cls, shim=shim):
                    self.assertUntouched({'mode': 'window', 'kind': 'app', 'window_classes': [cls], 'notes_dir': str(NOTES)}, shim=shim)

    def test_goose_notes_floating_tool_pill_even_with_notes_own_css(self):
        # The pill is a POPUP-type toplevel with class note-pill and no .popup class; Notes makes it transparent and styles its
        # buttons at application priority, which a user-priority sheet would beat. Built both as the real popup window and as
        # an application window carrying the class.
        for kind in ('popup', 'app'):
            for shim in (True, False):
                with self.subTest(kind=kind, shim=shim):
                    without, with_sheet = self.assertUntouched(
                        {'mode': 'window', 'kind': kind, 'window_classes': ['note-pill'], 'notes_dir': str(NOTES)}, shim=shim)
                    self.assertEqual(with_sheet['window']['own']['background-color'][3], 0)   # Notes' transparent pill

    def test_a_plain_window_is_reached_to_prove_the_comparison_sees_something(self):
        without, with_sheet = self.pair({'mode': 'window', 'kind': 'app', 'window_classes': []})
        self.assertNotEqual(_differences(without, with_sheet), [])

    def test_dialogs_are_the_dialog_sheets(self):
        for kind in ('dialog', 'messagedialog'):
            for shim in (True, False):
                with self.subTest(kind=kind, shim=shim):
                    self.assertUntouched({'mode': 'window', 'kind': kind}, shim=shim)
                    self.assertUntouched({'mode': 'window', 'kind': kind}, extra=[DIALOGS], shim=shim)

    def test_menus_popup_windows_and_their_items(self):
        # The probe pops the menu bar's menu up (disabled, separator, check and radio items): its window, items and every internal
        # node are compared, with the menu sheet loaded and not, on both bases.
        for shim in (True, False):
            for extra in ([], [MENUS]):
                with self.subTest(shim=shim, menus=bool(extra)):
                    without, with_sheet = self.assertUntouched({'mode': 'window', 'kind': 'app', 'window_classes': ['popup']}, extra=extra, shim=shim)
                    self.assertIn('menu popup', with_sheet)

    def test_the_menu_popup_is_measured_below_a_plain_application_window_too(self):
        # In a plain application window the menu is a descendant of the window in the CSS tree; none of its nodes may change.
        for extra in ([], [MENUS]):
            without, with_sheet = self.pair({'mode': 'window', 'kind': 'app'}, extra=extra)
            self.assertEqual(_differences({'menu popup': without['menu popup']}, {'menu popup': with_sheet['menu popup']}), [])
            self.assertEqual(with_sheet['menu popup']['menu popup window']['normal']['background-color'],
                             without['menu popup']['menu popup window']['normal']['background-color'])

    def test_tooltips(self):
        without, with_sheet = self.pair({'mode': 'window', 'kind': 'app'}, extra=[TOOLTIPS])
        self.assertEqual(without['tooltip'], with_sheet['tooltip'])
        self.assertEqual(with_sheet['tooltip']['normal']['background-color'][:3], hex_rgb('#1A1E21'))

    def test_the_whole_stack_with_and_without_the_window_sheet_differs_only_in_application_windows(self):
        stack = [TOOLTIPS, THUNAR_CSS, DIALOGS, MENUS]
        for spec in ({'kind': 'dialog'}, {'kind': 'messagedialog'}, {'kind': 'app', 'window_classes': ['thunar']}):
            with self.subTest(spec=spec):
                self.assertUntouched(dict(spec, mode='window'), extra=stack)


@unittest.skipUnless(probe_available() and shutil.which('qml6'), 'PyGObject, broadwayd and qml6 are needed')
class QtPaletteIsUntouched(unittest.TestCase):
    """Qt programs and the GoOSe shell read their palette from GTK 3 (QT_QPA_PLATFORMTHEME=gtk3). The palette comes from the
    theme's named colours, so a window sheet that defines none must leave every role as the base theme has it."""

    QML = """import QtQuick
import QtQuick.Controls
ApplicationWindow {
    id: win; visible: true; width: 100; height: 60
    Control { id: ctl }
    SystemPalette { id: sp; colorGroup: SystemPalette.Active }
    SystemPalette { id: spi; colorGroup: SystemPalette.Inactive }
    SystemPalette { id: spd; colorGroup: SystemPalette.Disabled }
    Timer { interval: 400; running: true; onTriggered: {
        const p = ctl.palette
        const o = { Window: p.window, WindowText: p.windowText, Base: p.base, AlternateBase: p.alternateBase, Text: p.text,
            Button: p.button, ButtonText: p.buttonText, Highlight: p.highlight, HighlightedText: p.highlightedText,
            ToolTipBase: p.toolTipBase, Link: p.link, InactiveHighlight: spi.highlight, DisabledText: spd.text }
        const out = {}
        for (const k in o) out[k] = String(o[k])
        console.log("PALETTE " + JSON.stringify(out))
        Qt.quit() } }
}
"""

    def palette(self, shim, stack):
        with broadway(shim, stack) as env, tempfile.TemporaryDirectory() as tmp:
            qml = Path(tmp) / 'palette.qml'
            qml.write_text(self.QML)
            env = dict(env, QT_QPA_PLATFORMTHEME='gtk3', QT_QPA_PLATFORM='offscreen', QT_QUICK_BACKEND='software',
                       QT_FORCE_STDERR_LOGGING='1', QML_DISABLE_DISK_CACHE='1')
            env.pop('WAYLAND_DISPLAY', None)
            result = subprocess.run(['qml6', str(qml)], env=env, capture_output=True, text=True, timeout=60)
        line = next((l for l in result.stderr.splitlines() + result.stdout.splitlines() if 'PALETTE ' in l), None)
        self.assertIsNotNone(line, result.stderr[-1500:])
        return json.loads(line.split('PALETTE ', 1)[1])

    def test_every_role_is_the_same_with_and_without_the_sheets_on_either_base(self):
        for shim in (True, False):
            with self.subTest(base='dark' if shim else 'light'):
                self.assertEqual(self.palette(shim, stack=False), self.palette(shim, stack=True))

    def test_the_dark_base_palette_is_adwaitas_and_the_highlight_stays_opaque_and_readable(self):
        palette = self.palette(True, stack=True)
        self.assertRegex(palette['Highlight'], r'^#[0-9a-f]{6}$')      # no alpha channel reaches Qt
        self.assertEqual(palette['Highlight'], '#15539e')
        self.assertGreaterEqual(contrast(palette['HighlightedText'], palette['Highlight']), 4.5)
        self.assertGreaterEqual(contrast(palette['Text'], palette['Base']), 4.5)


if __name__ == '__main__':
    unittest.main()
