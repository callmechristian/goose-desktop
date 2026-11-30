"""goose-extract (home/.local/bin/goose-extract), behind Thunar's "Extract Here into a Folder": the folder it picks,
what it hands file-roller, and the tidying afterwards. A fake file-roller unpacks with shutil, so no window opens, and
notifications are caught, so none is sent. Everything happens in a temporary folder.

    python3 -m unittest tests.test_goose_extract -v
"""
import importlib.machinery
import importlib.util
import os
from pathlib import Path
import shutil
import sys
import tarfile
import tempfile
import unittest
from unittest import mock
import zipfile

ROOT = Path(__file__).resolve().parents[1]
HELPER = ROOT / 'home/.local/bin/goose-extract'


def load():
    keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True
    try:
        loader = importlib.machinery.SourceFileLoader('goose_extract_test', str(HELPER))
        spec = importlib.util.spec_from_loader(loader.name, loader)
        module = importlib.util.module_from_spec(spec)
        loader.exec_module(module)
        return module
    finally:
        sys.dont_write_bytecode = keep


ge = load()


class FakeFileRoller:
    """Stands in for `file-roller --extract-to=DIR --force ARCHIVE`: unpacks with shutil, or does nothing for a
    broken archive (the real one shows its error dialog and leaves the folder empty)."""

    def __init__(self):
        self.calls = []

    def __call__(self, argv, check=False):
        self.calls.append(argv)
        program, to, force, archive = argv
        assert to.startswith('--extract-to=') and force == '--force', argv
        folder = Path(to[len('--extract-to='):])
        assert folder.is_dir() and not any(folder.iterdir()), 'a new, empty folder'
        try:
            shutil.unpack_archive(archive, folder)
        except (shutil.ReadError, tarfile.TarError, zipfile.BadZipFile):
            pass


def tree(folder):
    return sorted(str(p.relative_to(folder)) + ('/' if p.is_dir() else '') for p in Path(folder).rglob('*'))


class FolderNameTest(unittest.TestCase):
    def test_names(self):
        for archive, name in (('photos.zip', 'photos'), ('pkg-1.0.tar.gz', 'pkg-1.0'), ('a.b.c.tar.zst', 'a.b.c'),
                              ('Backup 2026.ZIP', 'Backup 2026'), ('src.TAR.XZ', 'src'), ('x.tgz', 'x'),
                              ('notes.7z', 'notes'), ('old.tar', 'old'), ('my.rar', 'my'), ('.zip', 'archive'),
                              ('/some/where/game.tar.lz4', 'game'), ('weird.cab', 'weird')):
            with self.subTest(archive=archive):
                self.assertEqual(ge.folder_name(archive), name)

    def test_suffixes_longest_first(self):
        for i, suffix in enumerate(ge.SUFFIXES):
            for later in ge.SUFFIXES[i + 1:]:
                self.assertFalse(later.endswith(suffix), f'{later} after {suffix} would never match')


class ExtractTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=os.environ.get('GOOSE_CHECK_TMP'))
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.run_ = FakeFileRoller()
        patcher = mock.patch.object(ge, 'notify')
        self.notify = patcher.start()
        self.addCleanup(patcher.stop)

    def zip(self, name, members):
        path = self.dir / name
        with zipfile.ZipFile(path, 'w') as archive:
            for member, text in members.items():
                archive.writestr(member, text)
        return path

    def tarball(self, name, members):
        src = Path(tempfile.mkdtemp(dir=self.dir, prefix='.src-'))
        for member, text in members.items():
            (src / member).parent.mkdir(parents=True, exist_ok=True)
            (src / member).write_text(text)
        path = self.dir / name
        with tarfile.open(path, 'w:gz') as archive:
            for top in sorted(os.listdir(src)):
                archive.add(src / top, arcname=top)
        shutil.rmtree(src)
        return path

    def main(self, *paths):
        return ge.main([str(p) for p in paths], run=self.run_)

    def test_loose_files_go_into_a_folder_named_after_the_archive(self):
        archive = self.zip('Holiday photos.zip', {'a.jpg': 'a', 'b/c.jpg': 'c'})
        self.assertEqual(self.main(archive), 0)
        self.assertEqual(tree(self.dir / 'Holiday photos'), ['a.jpg', 'b/', 'b/c.jpg'])
        self.assertEqual(self.run_.calls, [[ge.file_roller(), f'--extract-to={self.dir}/Holiday photos', '--force',
                                            str(archive)]])
        self.notify.assert_not_called()

    def test_a_lone_same_named_top_folder_is_not_nested_twice(self):
        archive = self.tarball('pkg-1.0.tar.gz', {'pkg-1.0/README': 'r', 'pkg-1.0/src/main.c': 'm'})
        self.assertEqual(self.main(archive), 0)
        self.assertEqual(tree(self.dir / 'pkg-1.0'), ['README', 'src/', 'src/main.c'])

    def test_lifting_survives_a_child_with_the_same_name(self):
        archive = self.zip('pkg.zip', {'pkg/pkg/x': 'x', 'pkg/y': 'y'})
        self.assertEqual(self.main(archive), 0)
        self.assertEqual(tree(self.dir / 'pkg'), ['pkg/', 'pkg/x', 'y'])

    def test_other_shapes_are_kept_as_they_are(self):
        self.main(self.zip('one.zip', {'other/x': 'x'}), self.zip('data.zip', {'data': 'a file, not a folder'}),
                  self.zip('two.zip', {'two/x': 'x', 'extra': 'e'}))
        self.assertEqual(tree(self.dir / 'one'), ['other/', 'other/x'])
        self.assertEqual(tree(self.dir / 'data'), ['data'])
        self.assertEqual(tree(self.dir / 'two'), ['extra', 'two/', 'two/x'])

    def test_a_taken_name_gets_a_number_and_nothing_there_is_touched(self):
        archive = self.zip('photos.zip', {'new.jpg': 'n'})
        (self.dir / 'photos').mkdir()
        (self.dir / 'photos/old.jpg').write_text('old')
        (self.dir / 'photos (2)').write_text('a file in the way')
        self.assertEqual(self.main(archive), 0)
        self.assertEqual(tree(self.dir / 'photos'), ['old.jpg'])
        self.assertEqual((self.dir / 'photos (2)').read_text(), 'a file in the way')
        self.assertEqual(tree(self.dir / 'photos (3)'), ['new.jpg'])

    def test_lifting_into_a_numbered_folder(self):
        archive = self.tarball('pkg-2.tar.gz', {'pkg-2/a': 'a'})
        (self.dir / 'pkg-2').mkdir()
        self.main(archive)
        self.assertEqual(tree(self.dir / 'pkg-2 (2)'), ['a'])

    def test_several_archives_each_get_their_own_folder(self):
        first, second = self.zip('a.zip', {'x': '1'}), self.zip('b.zip', {'x': '2'})
        self.assertEqual(self.main(first, second), 0)
        self.assertEqual(((self.dir / 'a/x').read_text(), (self.dir / 'b/x').read_text()), ('1', '2'))

    def test_a_broken_archive_leaves_no_empty_folder(self):
        broken = self.dir / 'broken.zip'
        broken.write_text('not a zip')
        self.assertEqual(self.main(broken, self.zip('fine.zip', {'x': 'x'})), 1)
        self.assertFalse((self.dir / 'broken').exists())
        self.assertTrue((self.dir / 'fine/x').is_file())
        self.notify.assert_not_called()  # file-roller showed its own error

    def test_file_roller_missing_is_told_and_cleaned_up(self):
        archive = self.zip('a.zip', {'x': 'x'})

        def missing(argv, check=False):
            raise FileNotFoundError(2, 'No such file or directory')

        self.assertEqual(ge.main([str(archive)], run=missing), 1)
        self.assertFalse((self.dir / 'a').exists())
        self.assertIn('file-roller', self.notify.call_args.args[0])

    def test_a_folder_or_a_missing_path_is_skipped(self):
        (self.dir / 'folder.zip').mkdir()
        self.assertEqual(self.main(self.dir / 'folder.zip', self.dir / 'gone.zip'), 1)
        self.assertEqual(self.run_.calls, [])
        self.assertEqual(self.notify.call_count, 2)

    def test_an_unwritable_folder_is_told(self):
        archive = self.zip('a.zip', {'x': 'x'})
        with mock.patch.object(Path, 'mkdir', side_effect=PermissionError(13, 'Permission denied')):
            self.assertEqual(self.main(archive), 1)
        self.assertEqual(self.run_.calls, [])
        self.assertIn('Permission denied', self.notify.call_args.args[0])

    def test_no_arguments(self):
        with mock.patch('sys.stdout'):
            self.assertEqual(ge.main([]), 2)
            self.assertEqual(ge.main(['--help']), 0)


if __name__ == '__main__':
    unittest.main()
