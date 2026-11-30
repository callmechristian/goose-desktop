"""Everything in the Super menus is found by generic words, not only by its name ("whiteboard" and
"draw" find Rnote). The rule these checks keep: every repo-owned desktop file has Keywords=, every
action in commands.json has a "keywords" list (empty only when its title needs no synonyms), the
overlay (app-keywords.json) is well formed and gives Rnote its words, and desktop-commands sends
an app's GenericName, Keywords, Comment and overlay words as the row's "keywords". How the
launcher ranks them is checked in tests/qml/tst_launcher_keywords.qml.

    python3 -m unittest tests.test_launcher_keywords
"""
import configparser
import importlib.machinery
import importlib.util
import json
from pathlib import Path
import tempfile
import types
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'home/.local/bin/desktop-commands'
CATALOGUE = ROOT / 'home/.local/share/xhr1s-desktop/commands.json'
OVERLAY = ROOT / 'home/.local/share/xhr1s-desktop/app-keywords.json'
APPLICATIONS = ROOT / 'home/.local/share/applications'


def load():
    loader = importlib.machinery.SourceFileLoader('desktop_commands_keywords_under_test', str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


dc = load()
dc.LUCIDE_FILE = ROOT / 'home/.local/lib/goose-style/lucide.py'


class RuleTests(unittest.TestCase):
    def test_every_repo_desktop_file_has_keywords(self):
        files = sorted(APPLICATIONS.glob('*.desktop'))
        self.assertTrue(files)
        for path in files:
            with self.subTest(path.name):
                parser = configparser.RawConfigParser(strict=False, interpolation=None)
                parser.optionxform = str
                parser.read_string(path.read_text())
                words = [word for word in parser['Desktop Entry'].get('Keywords', '').split(';') if word.strip()]
                self.assertTrue(words, path.name + ' needs Keywords= (generic words, see docs/launcher-keywords.md)')

    def test_every_action_says_its_keywords(self):
        data = json.loads(CATALOGUE.read_text())
        dc.validate_catalogue(data)
        for item in data['commands']:
            with self.subTest(item['id']):
                self.assertIsInstance(item.get('keywords'), list,
                                      item['id'] + ' needs "keywords" (an empty list when its title needs no synonyms)')

    def test_the_overlay_is_well_formed(self):
        data = json.loads(OVERLAY.read_text())
        self.assertEqual(data['version'], 1)
        for ident, words in data['apps'].items():
            with self.subTest(ident):
                self.assertTrue(ident.endswith('.desktop'))
                self.assertTrue(words, 'an overlay entry without words is no entry')
                self.assertTrue(all(isinstance(word, str) and word == word.strip().lower() and 0 < len(word) <= 40
                                    for word in words), words)
                self.assertEqual(len(words), len(set(words)))
        self.assertEqual(dc.load_app_keywords(OVERLAY).keys(), data['apps'].keys())

    def test_rnote_is_found_by_what_it_is_for(self):
        words = set(json.loads(OVERLAY.read_text())['apps']['com.github.flxzt.rnote.desktop'])
        self.assertLessEqual({'whiteboard', 'draw', 'drawing', 'sketch', 'canvas', 'brainstorm',
                              'handwriting', 'pen'}, words)

    def test_a_missing_or_damaged_overlay_adds_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            bad = Path(tmp, 'bad.json')
            bad.write_text('{not json')
            self.assertEqual(dc.load_app_keywords(bad), {})
            self.assertEqual(dc.load_app_keywords(Path(tmp, 'absent.json')), {})
            bad.write_text(json.dumps({'version': 2, 'apps': {'a.desktop': ['x']}}))
            self.assertEqual(dc.load_app_keywords(bad), {})


class DesktopApp:
    """A desktop-file app as Gio hands it out (a fixture, never the installed apps)."""
    def __init__(self, ident, name, generic=None, keywords=(), comment=None):
        self.ident, self.name, self.generic, self.keywords, self.comment = ident, name, generic, keywords, comment

    def get_id(self):
        return self.ident

    def get_display_name(self):
        return self.name

    def get_generic_name(self):
        return self.generic

    def get_keywords(self):
        return list(self.keywords)

    def get_description(self):
        return self.comment

    def get_icon(self):
        return None

    def get_categories(self):
        return ''

    def should_show(self):
        return True


class AppRowTests(unittest.TestCase):
    def rows(self, apps, overlay):
        gio = types.SimpleNamespace(AppInfo=types.SimpleNamespace(get_all=lambda: list(apps)))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp, 'app-keywords.json')
            path.write_text(json.dumps({'version': 1, 'apps': overlay}))
            with mock.patch.object(dc, 'load_gio', return_value=(gio, DesktopApp)), \
                    mock.patch.object(dc, 'APP_KEYWORDS', path):
                entries, message = dc.app_entries()
        self.assertEqual(message, '')
        return {entry['id']: dc.payload_entry(entry) for entry in entries}

    def test_an_app_row_carries_overlay_keywords_generic_name_keywords_and_comment(self):
        rnote = DesktopApp('com.github.flxzt.rnote.desktop', 'Rnote', keywords=['Gnome', 'Notes'],
                           comment='Sketch and take handwritten notes')
        rows = self.rows([rnote, DesktopApp('foot.desktop', 'Foot', generic='Terminal')],
                         {'com.github.flxzt.rnote.desktop': ['whiteboard', 'draw']})
        row = rows['com.github.flxzt.rnote.desktop']
        self.assertEqual(row['keywords'][:2], ['whiteboard', 'draw'], 'GoOSe words first, so they are the ones shown')
        self.assertIn('notes', row['keywords'])
        self.assertIn('sketch and take handwritten notes', row['keywords'])
        self.assertEqual(row['label'], 'Rnote  ·  App')
        self.assertEqual(rows['foot.desktop']['keywords'], ['terminal'])

    def test_an_app_without_words_sends_none(self):
        rows = self.rows([DesktopApp('plain.desktop', 'Plain')], {})
        self.assertNotIn('keywords', rows['plain.desktop'])

    def test_an_action_row_carries_its_catalogue_keywords(self):
        item = {'id': 'x.y', 'category': 'Windows', 'title': 'Close focused window', 'keys': [],
                'keywords': ['quit', 'kill'], 'action': 'window.close'}
        self.assertEqual(dc.payload_entry(dc.action_entry(item))['keywords'], ['quit', 'kill'])

    def test_the_catalogue_accepts_keywords_and_refuses_odd_ones(self):
        item = {'id': 'x.y', 'category': 'Windows', 'title': 'Close', 'keys': ['Super+Q'], 'keywords': ['quit']}
        self.assertEqual(dc.validate_catalogue({'version': 1, 'commands': [item]}), [item])
        for bad in ('quit', [1], ['a' * 41], ['x'] * 41):
            with self.subTest(bad=bad), self.assertRaises(dc.CommandError):
                dc.validate_catalogue({'version': 1, 'commands': [dict(item, keywords=bad)]})


if __name__ == '__main__':
    unittest.main()
