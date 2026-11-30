"""Thunar's custom actions (home/.config/Thunar/uca.xml) and that goose-deploy keeps them private. Nothing runs
Thunar, and the deploy check writes only into temporary folders.

    python3 -m unittest tests.test_thunar_actions -v
"""
import contextlib
import importlib.machinery
import importlib.util
import io
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import xml.etree.ElementTree as ElementTree

ROOT = Path(__file__).resolve().parents[1]
UCA = ROOT / 'home/.config/Thunar/uca.xml'
LUCIDE = ROOT / 'home/.local/lib/goose-style/lucide.py'
HOME = '/home/xhr1s'
FILE_TYPES = {'audio-files', 'image-files', 'other-files', 'text-files', 'video-files'}
# What thunar-uca reads (plugins/thunar-uca/thunar-uca-model.c); anything else is a typo Thunar ignores.
ELEMENTS = {'icon', 'name', 'submenu', 'unique-id', 'command', 'description', 'range', 'patterns', 'startup-notify',
            'directories'} | FILE_TYPES


def load(name, path):
    keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True
    try:
        loader = importlib.machinery.SourceFileLoader(name, str(path))
        spec = importlib.util.spec_from_loader(loader.name, loader)
        module = importlib.util.module_from_spec(spec)
        loader.exec_module(module)
        return module
    finally:
        sys.dont_write_bytecode = keep


def actions():
    root = ElementTree.parse(UCA).getroot()
    assert root.tag == 'actions'
    out = []
    for action in root.findall('action'):
        out.append({'fields': {child.tag: (child.text or '') for child in action},
                    'tags': [child.tag for child in action]})
    return out


class ThunarActionsTest(unittest.TestCase):
    def by_id(self):
        return {action['fields']['unique-id']: action for action in actions()}

    def test_well_formed_with_unique_ids_and_known_elements(self):
        found = actions()
        ids = [action['fields'].get('unique-id') for action in found]
        self.assertEqual(len(ids), len(set(ids)), 'unique ids')
        self.assertTrue(all(ids))
        for action in found:
            self.assertLessEqual(set(action['tags']), ELEMENTS, action['fields'].get('name'))
            self.assertEqual(len(action['tags']), len(set(action['tags'])), 'no element twice')

    def test_the_terminal_action_is_kept_as_it_was(self):
        terminal = self.by_id()['1790317110539976-1']
        self.assertEqual(terminal['fields'], {
            'icon': 'utilities-terminal', 'name': 'Open Terminal Here', 'submenu': '', 'unique-id': '1790317110539976-1',
            'command': 'exo-open --working-directory %f --launch TerminalEmulator', 'description': 'Example for a custom action',
            'range': '', 'patterns': '*', 'startup-notify': '', 'directories': ''})


class ArchiveActionsTest(unittest.TestCase):
    """The archive entries are custom actions in one run: the archive plugin's three (file-roller, as its
    file-roller.tap ran them) and GoOSe's Extract Here into a Folder. The plugin adds its entries as one block, so
    nothing could sit among them, and Arch's libthunarx ignores THUNARX_DIRS; the thunar-archive-plugin package was
    removed (2026-11-12), or every archive would show the plugin's three entries a second time."""
    ORDER = ['goose-extract-here', 'goose-extract-to', 'goose-extract-to-folder', 'goose-create-archive']

    def setUp(self):
        self.found = {action['fields']['unique-id']: action for action in actions()}
        self.helper = ROOT / 'home/.local/bin/goose-extract'
        self.extract = load('goose_extract_for_thunar_test', self.helper)

    @staticmethod
    def patterns(suffixes):
        return {'*' + s for s in suffixes} | {'*' + s.upper() for s in suffixes}

    def test_first_and_in_this_order(self):
        # Thunar lists custom actions in file order, after the other extensions' entries.
        self.assertEqual([action['fields']['unique-id'] for action in actions()[:4]], self.ORDER)
        self.assertEqual([self.found[ident]['fields']['name'] for ident in self.ORDER],
                         ['Extract Here', 'Extract To...', 'Extract Here into a Folder', 'Create Archive...'])

    def test_commands(self):
        commands = {ident: self.found[ident]['fields']['command'] for ident in self.ORDER}
        self.assertEqual(commands, {
            'goose-extract-here': '/usr/bin/file-roller --extract-to=%d --extract-here --force %F',
            'goose-extract-to': '/usr/bin/file-roller --default-dir=%d --extract %F',
            'goose-extract-to-folder': HOME + '/.local/bin/goose-extract %F',
            'goose-create-archive': '/usr/bin/file-roller --default-dir=%d --add %F'})
        self.assertTrue(self.helper.is_file() and os.access(self.helper, os.X_OK), self.helper)
        tap = Path('/usr/lib/xfce4/thunar-archive-plugin/org.gnome.FileRoller.tap')
        if tap.is_file():  # the same file-roller calls the plugin made, $pwd being the folder (%d)
            text = tap.read_text()
            for words in ('"--extract-to=$pwd" --extract-here --force', '"--default-dir=$pwd" --extract "$@"',
                          '"--default-dir=$pwd" --add "$@"'):
                self.assertIn(words, text)

    def test_what_each_is_offered_for(self):
        kit = load('lucide_for_archive_test', LUCIDE).CANONICAL
        extract = self.patterns(self.extract.CONTAINERS + self.extract.COMPRESSED)
        wanted = {'goose-extract-here': extract, 'goose-extract-to': extract,
                  'goose-extract-to-folder': self.patterns(self.extract.CONTAINERS), 'goose-create-archive': {'*'}}
        for ident in self.ORDER:
            action, fields = self.found[ident], self.found[ident]['fields']
            with self.subTest(action=ident):
                self.assertEqual(set(fields['patterns'].split(';')), wanted[ident])
                self.assertEqual((fields['range'], fields['submenu']), ('', ''))
                self.assertIn(fields['icon'], kit)
                self.assertTrue(fields['description'] and fields['description'][0].isupper())
                self.assertNotIn('startup-notify', action['tags'], 'file-roller opens its own windows')
                types = set(action['tags']) & (FILE_TYPES | {'directories'})
                # Archives are "other" files to Thunar; anything at all, folders too, can go into a new archive.
                self.assertEqual(types, FILE_TYPES | {'directories'} if ident == 'goose-create-archive' else {'other-files'})
        self.assertEqual(self.extract.SUFFIXES, tuple(sorted(self.extract.CONTAINERS, key=len, reverse=True)))
        self.assertFalse(set(self.extract.CONTAINERS) & set(self.extract.COMPRESSED))
        self.assertIn('.zip', self.extract.CONTAINERS)
        self.assertIn('.tar.gz', self.extract.CONTAINERS)
        self.assertIn('.gz', self.extract.COMPRESSED)



class PrivateFileTest(unittest.TestCase):
    """uca.xml stays 0600 live. Git keeps no permissions beyond the executable bit, so a fresh checkout (a clean
    worktree to deploy from) has it 0644, and goose-deploy keeps a file's mode: deploy.py writes the files in
    PRIVATE_FILES 0600 whatever the checkout says. Runs the real `deploy --apply` on temporary folders."""

    def setUp(self):
        self.deploy = load('goose_deploy_for_thunar_test', ROOT / 'deploy.py')
        self.tmp = tempfile.TemporaryDirectory(dir=os.environ.get('GOOSE_CHECK_TMP'))
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.home, self.tree = root / 'home', root / 'repo/home'
        for name, value in (('HOME', self.home), ('TREE', self.tree), ('MANIFEST', root / 'state/manifest.json')):
            patcher = mock.patch.object(self.deploy, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def put(self, rel, text, mode):
        path = self.tree / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        path.chmod(mode)

    def deployed_mode(self, rel):
        return stat.S_IMODE((self.home / rel).stat().st_mode)

    def run_deploy(self):
        out = io.StringIO()
        with mock.patch.object(self.deploy, 'refresh', lambda steps, no_restart=False, force=False: True), \
                mock.patch.object(sys, 'argv', ['goose-deploy', 'deploy', '--apply', '--no-restart']), \
                contextlib.redirect_stdout(out):
            code = self.deploy.main()
        return code, out.getvalue()

    def test_deploy_writes_it_private(self):
        uca = UCA.relative_to(ROOT / 'home')
        self.assertIn(uca, self.deploy.PRIVATE_FILES)
        for rel in self.deploy.PRIVATE_FILES:
            self.assertTrue((ROOT / 'home' / rel).is_file(), f'{rel} is a file the repo tracks')
        other, script = Path('.config/Thunar/accels.scm'), Path('.local/bin/goose-extract')
        self.put(uca, UCA.read_text(), 0o644)
        self.put(other, '; keys\n', 0o644)
        self.put(script, '#!/bin/sh\n', 0o755)
        code, out = self.run_deploy()
        self.assertEqual(code, 0, out)
        self.assertEqual([self.deployed_mode(rel) for rel in (uca, other, script)], [0o600, 0o644, 0o755],
                         'the private file 0600, every other file as the checkout has it')
        # A later change to it reaches the live copy, which stays private.
        self.put(uca, UCA.read_text().replace('Extract Here', 'Extract here'), 0o644)
        code, out = self.run_deploy()
        self.assertIn('write  .config/Thunar/uca.xml', out)
        self.assertEqual(((self.home / uca).read_text(), self.deployed_mode(uca)), ((self.tree / uca).read_text(), 0o600))


if __name__ == '__main__':
    unittest.main()
