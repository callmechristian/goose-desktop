"""install.py: what it installs, where, and that it never rewrites a file in place."""
import importlib.util
import io
import mmap
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent


def load():
    spec = importlib.util.spec_from_file_location('background_install', HERE / 'install.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def write(path, text='', mode=0o644):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(text if isinstance(text, bytes) else text.encode())
    path.chmod(mode)


class InstallTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.repo = self.root / 'repo'
        source = self.repo / 'backgrounds'
        self.kit = self.root / 'kit'
        write(self.kit / 'GooseStyle.js', '.pragma library\n')
        write(source / 'qml/shell.qml', 'import QtQuick\nimport "Policy.js" as Policy\n'
              'Item {\n WallpaperView { }\n Loader { source: Qt.resolvedUrl("GifScene.qml") }\n'
              ' property var path: "/home/someone/config.json"\n}\n')
        write(source / 'qml/Policy.js', '.pragma library\n.import "Helpers.js" as Helpers\n')
        write(source / 'qml/Helpers.js', '.pragma library\n')
        write(source / 'qml/WallpaperView.qml', 'import QtQuick\nimport "GooseStyle.js" as Goose\n'
              'Item { GradeEffect { } }\n')
        write(source / 'qml/GradeEffect.qml', 'import QtQuick\nShaderEffect { fragmentShader: "shaders/grade.frag.qsb" }\n')
        write(source / 'qml/GifScene.qml', 'import QtQuick\nItem { }\n')
        write(source / 'qml/DevOnly.qml', 'import QtQuick\nItem { }\n')
        write(source / 'qml/shaders/grade.frag.qsb', b'QSB\0')
        write(source / 'qml/shaders/grade.frag', 'void main() {}\n')
        (source / 'qml/GooseStyle.js').symlink_to('../picker/GooseStyle.js')
        write(source / 'picker/shell.qml', 'import QtQuick\nimport "style"\nimport "GooseStyle.js" as Goose\n'
              'Item { PickerGrade { } }\n')
        write(source / 'picker/PickerGrade.qml', 'import QtQuick\nShaderEffect { fragmentShader: "shaders/grade.frag.qsb" }\n')
        write(source / 'picker/GooseStyle.js', '// dev copy\n')
        (source / 'picker/style').symlink_to(self.kit)
        (source / 'picker/shaders').symlink_to('../qml/shaders')
        write(source / 'native/Goose/Ascii/qmldir', 'module Goose.Ascii\nplugin gooseasciiplugin\n')
        write(source / 'native/Goose/Ascii/libgooseasciiplugin.so', b'\x7fELF ascii v1', 0o755)
        write(source / 'gif_native/Goose/Gif/qmldir', 'module Goose.Gif\nplugin goosegifplugin\n')
        write(source / 'gif_native/Goose/Gif/libgoosegifplugin.so', b'\x7fELF gif v1', 0o755)
        for name in ('backgroundctl.py', 'cursor_runtime.py'):
            write(source / name, '# ' + name + '\n')
        write(source / 'background_runtime.py', '#!/usr/bin/python3\n', 0o755)
        for name in ('dark-aurora.svg', 'goose-ember.svg'):
            write(source / 'assets' / name, '<svg/>\n')
        write(self.repo / 'deploy.py', '# goose-deploy\n')
        write(self.repo / 'home/.config/xhr1s-backgrounds/config.json', '{"version": 3}\n', 0o600)
        self.install = load()
        self.patch = mock.patch.multiple(self.install, SOURCE=source, REPO=self.repo, MIRROR=self.repo / 'home',
                                         LIVE_HOME=self.root / 'live',
                                         LINKED={'GooseStyle.js': self.kit / 'GooseStyle.js'})
        self.patch.start()
        self.mirror = self.repo / 'home'

    def tearDown(self):
        self.patch.stop()
        self.tmp.cleanup()

    def run_install(self, *args):
        out = io.StringIO()
        with mock.patch('sys.stdout', out):
            code = self.install.main(list(args))
        return code, out.getvalue()

    def git(self, *args):
        subprocess.run(['git', '-C', str(self.repo), '-c', 'user.name=t', '-c', 'user.email=t@example.invalid',
                        *args], check=True, capture_output=True)

    def test_reachable_follows_imports_types_and_file_names_only(self):
        found = self.install.reachable(self.install.SOURCE / 'qml')
        self.assertEqual(sorted(found), ['GifScene.qml', 'GooseStyle.js', 'GradeEffect.qml', 'Helpers.js',
                                         'Policy.js', 'WallpaperView.qml', 'shaders/grade.frag.qsb', 'shell.qml'])
        self.assertEqual(found['GooseStyle.js'], ('link', str(self.kit / 'GooseStyle.js')))
        picker = self.install.reachable(self.install.SOURCE / 'picker')
        self.assertEqual(picker['style'], ('link', str(self.kit)))
        self.assertEqual(picker['shaders'], ('link', '../qml/shaders'))
        self.assertEqual(picker['GooseStyle.js'], ('link', str(self.kit / 'GooseStyle.js')))
        self.assertNotIn('shaders/grade.frag.qsb', picker)

    def test_a_linked_qml_file_brings_what_it_imports_beside_the_link(self):
        source = self.install.SOURCE
        write(source / 'qml/Scene.qml', 'import QtQuick\nimport "Engine.js" as Engine\nItem { }\n')
        write(source / 'qml/Engine.js', '.pragma library\n.import "GooseStyle.js" as Goose\n')
        (source / 'picker/Scene.qml').symlink_to('../qml/Scene.qml')
        (source / 'picker/Engine.js').symlink_to('../qml/Engine.js')
        write(source / 'picker/shell.qml', 'import QtQuick\nimport "style"\nItem { Scene { } }\n')
        picker = self.install.reachable(source / 'picker')
        self.assertEqual(picker['Scene.qml'], ('link', '../qml/Scene.qml'))
        self.assertEqual(picker['Engine.js'], ('link', '../qml/Engine.js'))
        self.assertEqual(picker['GooseStyle.js'], ('link', str(self.kit / 'GooseStyle.js')))

    def test_default_target_is_the_repo_mirror_and_config_is_never_written(self):
        code, out = self.run_install()
        self.assertEqual(code, 0, out)
        qml = self.mirror / '.config/xhr1s-backgrounds/qml'
        self.assertEqual((qml / 'shell.qml').read_text()[:14], 'import QtQuick')
        self.assertFalse((qml / 'DevOnly.qml').exists())
        self.assertEqual(os.readlink(qml / 'GooseStyle.js'), str(self.kit / 'GooseStyle.js'))
        self.assertEqual(os.readlink(self.mirror / '.config/xhr1s-backgrounds/picker/style'), str(self.kit))
        plugin = self.mirror / '.config/xhr1s-backgrounds/native/Goose/Ascii/libgooseasciiplugin.so'
        self.assertEqual(plugin.stat().st_mode & 0o777, 0o755)
        share = self.mirror / '.local/share/xhr1s-backgrounds'
        self.assertEqual((share / 'background_runtime.py').stat().st_mode & 0o777, 0o755)
        self.assertEqual((share / 'backgroundctl.py').stat().st_mode & 0o777, 0o644)
        self.assertEqual((self.mirror / '.config/xhr1s-backgrounds/config.json').read_text(), '{"version": 3}\n')
        self.assertFalse((self.root / 'live').exists(), 'the default install must not touch $HOME')
        code, out = self.run_install()
        self.assertIn('0 written', out)

    def test_a_mapped_plugin_is_replaced_by_rename_never_rewritten(self):
        target = self.root / 'target'
        self.assertEqual(self.run_install('--target', str(target), '--only', 'native')[0], 0)
        plugin = target / '.config/xhr1s-backgrounds/native/Goose/Ascii/libgooseasciiplugin.so'
        before = plugin.stat().st_ino
        with open(plugin, 'rb') as stream, mmap.mmap(stream.fileno(), 0, prot=mmap.PROT_READ) as mapped:
            write(self.install.SOURCE / 'native/Goose/Ascii/libgooseasciiplugin.so', b'\x7fELF ascii v2', 0o755)
            self.assertEqual(self.run_install('--target', str(target), '--only', 'native')[0], 0)
            self.assertEqual(mapped[:], b'\x7fELF ascii v1', 'the mapped old file must stay intact')
        self.assertNotEqual(plugin.stat().st_ino, before)
        self.assertEqual(plugin.read_bytes(), b'\x7fELF ascii v2')
        self.assertEqual(sorted(p.name for p in plugin.parent.iterdir()), ['libgooseasciiplugin.so', 'qmldir'])

    def test_an_edit_made_in_the_mirror_is_kept_unless_forced(self):
        self.git('init', '-q')
        self.assertEqual(self.run_install()[0], 0)
        self.git('add', '-A')
        self.git('commit', '-q', '-m', 'baseline')
        shell = self.mirror / '.config/xhr1s-backgrounds/qml/shell.qml'
        shell.write_text('// edited in home/\n')
        write(self.install.SOURCE / 'qml/shell.qml', 'import QtQuick\nItem { }\n')
        code, out = self.run_install('--only', 'qml')
        self.assertEqual(code, 1)
        self.assertIn('keep   .config/xhr1s-backgrounds/qml/shell.qml', out)
        self.assertEqual(shell.read_text(), '// edited in home/\n')
        code, out = self.run_install('--only', 'qml', '--force')
        self.assertEqual(code, 0, out)
        self.assertEqual(shell.read_text(), 'import QtQuick\nItem { }\n')
        # What install.py itself wrote (uncommitted) is replaced without --force.
        write(self.install.SOURCE / 'qml/shell.qml', 'import QtQuick\nItem { id: again }\n')
        code, out = self.run_install('--only', 'qml')
        self.assertEqual(code, 0, out)
        self.assertIn('again', shell.read_text())

    def test_stale_files_are_listed_and_pruned_only_on_request(self):
        self.assertEqual(self.run_install()[0], 0)
        old = self.mirror / '.config/xhr1s-backgrounds/qml/Removed.qml'
        write(old, 'import QtQuick\nItem { }\n')
        code, out = self.run_install()
        self.assertIn('stale  .config/xhr1s-backgrounds/qml/Removed.qml', out)
        self.assertTrue(old.exists())
        code, out = self.run_install('--prune')
        self.assertFalse(old.exists())
        self.assertTrue((self.mirror / '.config/xhr1s-backgrounds/config.json').exists())

    def test_live_writes_home_and_creates_a_first_selection_only_when_missing(self):
        code, out = self.run_install('--live', '--only', 'native')
        self.assertEqual(code, 0, out)
        live = self.root / 'live'
        self.assertTrue((live / '.config/xhr1s-backgrounds/native/Goose/Gif/libgoosegifplugin.so').exists())
        config = live / '.config/xhr1s-backgrounds/config.json'
        self.assertEqual(config.stat().st_mode & 0o777, 0o600)
        config.write_text('{"mine": true}\n')
        self.run_install('--live', '--only', 'native')
        self.assertEqual(config.read_text(), '{"mine": true}\n')
        self.assertFalse((self.mirror / '.config/xhr1s-backgrounds/native').exists())

    def test_dry_run_writes_nothing(self):
        code, out = self.run_install('--dry-run')
        self.assertIn('would write  .config/xhr1s-backgrounds/qml/shell.qml', out)
        self.assertFalse((self.mirror / '.config/xhr1s-backgrounds/qml').exists())

    def test_a_dry_run_never_builds(self):
        real_run = subprocess.run

        def run(command, *args, **kwargs):
            if any(str(part).endswith('build.sh') for part in command):
                raise AssertionError('ran a build')
            return real_run(command, *args, **kwargs)
        with mock.patch.object(self.install, 'build_plugins', side_effect=AssertionError('built')), \
                mock.patch.object(self.install.subprocess, 'run', run):
            code, out = self.run_install('--build', '--dry-run', '--only', 'native')
        self.assertEqual(code, 0, out)
        self.assertIn('would build', out)
        self.assertFalse((self.mirror / '.config/xhr1s-backgrounds/native').exists())

    def test_nothing_is_written_through_a_linked_directory_even_with_force(self):
        self.assertEqual(self.run_install('--only', 'picker')[0], 0)
        style = self.install.SOURCE / 'picker/style'
        style.unlink()                                             # the kit link became a real directory
        write(style / 'Card.qml', 'import QtQuick\nItem { }\n')
        before = sorted(p.name for p in self.kit.iterdir())
        for args in (('--only', 'picker'), ('--only', 'picker', '--force')):
            code, out = self.run_install(*args)
            self.assertEqual(code, 1, out)
            self.assertIn('refuse .config/xhr1s-backgrounds/picker/style/Card.qml  '
                          '(.config/xhr1s-backgrounds/picker/style is a link', out)
        self.assertEqual(sorted(p.name for p in self.kit.iterdir()), before, 'wrote into the live kit')

    def test_a_directory_where_a_link_belongs_is_refused_cleanly(self):
        picker = self.mirror / '.config/xhr1s-backgrounds/picker'
        write(picker / 'style/Stray.qml', 'import QtQuick\nItem { }\n')
        code, out = self.run_install('--only', 'picker', '--force')
        self.assertEqual(code, 1, out)
        self.assertIn('refuse .config/xhr1s-backgrounds/picker/style  (a directory is in the way)', out)
        self.assertTrue((picker / 'style').is_dir() and not (picker / 'style').is_symlink())
        self.assertEqual([p.name for p in picker.iterdir() if p.name.startswith('.')], [], 'temporary left behind')


if __name__ == '__main__':
    unittest.main()
