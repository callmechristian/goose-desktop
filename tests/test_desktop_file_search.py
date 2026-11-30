"""desktop-file-search: the home folder's own folders are walked first, so the launcher's limited
scan lists the user's files before project trees; and the checks the launcher's open-file reuses
(listed, selection). Everything runs on a temporary home folder; no window opens.

    python3 -m unittest discover -s tests          # from the repo root
"""
import importlib.machinery
import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'home/.local/bin/desktop-file-search'


def load():
    loader = importlib.machinery.SourceFileLoader('desktop_file_search_under_test', str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    sys.modules[loader.name] = module           # dataclasses resolve their module while loading
    loader.exec_module(module)
    return module


fs = load()


def tree(root, paths):
    """Files (and folders, ending in "/") under root."""
    for path in paths:
        target = Path(root, path)
        if path.endswith('/'):
            target.mkdir(parents=True, exist_ok=True)
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text('x')


class WalkOrderTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        tree(self.tmp.name, ['Projects/app/main.py', 'Projects/app/README.md', 'zeta/z.txt', 'Alpha/a.txt',
                             'Downloads/invoice.pdf', 'Desktop/todo.txt', 'Music/song.ogg', 'notes.txt',
                             'Templates/', 'beta/'])
        self.policy = fs.load_policy(home=self.tmp.name)

    def walked(self):
        """The entries in the order the scan reaches them: a scan limited to n results holds the
        first n it reached."""
        order, before = [], set()
        for limit in range(1, 100):
            labels = {entry.label for entry in fs.scan(self.policy, max_results=limit).entries}
            if labels == before:
                return order
            order.extend(sorted(labels - before))
            before = labels
        self.fail('the scan did not end')

    def test_personal_folders_first_then_the_rest_by_name(self):
        tops = []
        for label in self.walked():
            top = label.split('/')[0]
            if top not in tops:
                tops.append(top)
        self.assertEqual(tops, ['Desktop', 'Downloads', 'Music', 'Templates', 'Alpha', 'beta', 'notes.txt',
                                'Projects', 'zeta'])

    def test_a_full_scan_still_lists_everything_sorted(self):
        result = fs.scan(self.policy)
        labels = [entry.label for entry in result.entries]
        self.assertEqual(labels, sorted(labels, key=lambda label: (label.casefold(), label)))
        self.assertIn('Projects/app/main.py', labels)
        self.assertFalse(result.incomplete_reasons)

    def test_the_users_files_fit_in_a_launcher_sized_scan(self):
        labels = {entry.label for entry in fs.scan(self.policy, max_results=8).entries}
        self.assertIn('Downloads/invoice.pdf', labels)
        self.assertIn('Desktop/todo.txt', labels)
        self.assertNotIn('Projects/', labels)


class ListedTest(unittest.TestCase):
    def setUp(self):
        self.policy = fs.Policy(Path('/home/someone'), fs.BASE_EXCLUSIONS | {'secrets'},
                                fs.BASE_EXCLUDED_PATHS + (('Private', 'taxes'),))

    def test_what_the_scan_lists(self):
        self.assertTrue(fs.listed(self.policy, ('Documents', 'report.pdf'), False))
        self.assertTrue(fs.listed(self.policy, ('Documents',), True))
        self.assertTrue(fs.listed(self.policy, ('proj', 'build'), False))     # a file may be called build
        self.assertTrue(fs.listed(self.policy, tuple('d' * 1 for _ in range(fs.MAX_DEPTH)), False))

    def test_what_the_scan_never_lists(self):
        for parts, directory in ((('.ssh', 'id_ed25519'), False), (('Documents', '.env'), False),
                                 (('archive', 'old.txt'), False),
                                 (('Private', 'taxes', '2025.pdf'), False), (('proj', 'node_modules', 'a.js'), False),
                                 (('proj', 'build'), True), (('a', 'secrets', 'key'), False), (('..', 'etc'), False),
                                 (('/etc/passwd',), False), (('a/../../etc',), False), (('',), False),
                                 (('bad\nname',), False), ((), False), ((None,), False),
                                 (tuple('d' for _ in range(fs.MAX_DEPTH + 1)), False)):
            with self.subTest(parts=parts):
                self.assertFalse(fs.listed(self.policy, parts, directory))

    def test_selection(self):
        result, entry = fs.selection(self.policy, (5, 2), ['Documents', 'report.pdf'], 5, 77, False)
        self.assertEqual((result.policy, result.root_identity), (self.policy, (5, 2)))
        self.assertEqual(entry, fs.Entry(('Documents', 'report.pdf'), 5, 77, False))
        with self.assertRaises(fs.SearchError):
            fs.selection(self.policy, (5, 2), ['Documents', 'report.pdf'], 6, 77, False)  # another device
        with self.assertRaises(fs.SearchError):
            fs.selection(self.policy, (5, 2), ['.ssh', 'id_ed25519'], 5, 77, False)


if __name__ == '__main__':
    unittest.main()
