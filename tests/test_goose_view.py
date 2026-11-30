"""goose-view: the command line of the image viewer. The helper subcommands run against images made
with Pillow in a temp dir, a fake HOME for the Trash, and wl-copy / gio stubs that record what they were
given. The open path runs against a fake resident (running, not running, never answering).

    python3 -m unittest tests.test_goose_view
"""
import configparser
import contextlib
import errno
import http.server
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import stat
import tempfile
import threading
import types
import unittest
from unittest import mock
from urllib.parse import quote

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'home/.local/bin/goose-view'
DESKTOP = ROOT / 'home/.local/share/applications/goose-viewer.desktop'


def load():
    loader = importlib.machinery.SourceFileLoader('goose_view_under_test', str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


gv = load()

STUB_HEADER = '#!/usr/bin/python3\nimport json, os, sys\n'
WL_COPY_STUB = STUB_HEADER + '''
with open(os.environ['STUB_LOG'], 'a') as log:
    log.write(json.dumps({'tool': 'wl-copy', 'argv': sys.argv[1:], 'stdin': sys.stdin.buffer.read().hex()}) + '\\n')
'''
# gio trash -- PATH: move the file into the fake Trash and write its .trashinfo, like the real one.
GIO_STUB = STUB_HEADER + '''
import shutil, time
from urllib.parse import quote
assert sys.argv[1:3] == ['trash', '--'], sys.argv
path = sys.argv[3]
base = os.environ.get('XDG_DATA_HOME') or os.path.expanduser('~/.local/share')
trash = os.path.join(base, 'Trash')
os.makedirs(trash + '/files', exist_ok=True)
os.makedirs(trash + '/info', exist_ok=True)
name = os.path.basename(path)
stem, ext = os.path.splitext(name)
n = 1
while os.path.lexists(trash + '/files/' + name):
    n += 1
    name = '%s.%d%s' % (stem, n, ext)
shutil.move(path, trash + '/files/' + name)
with open(trash + '/info/' + name + '.trashinfo', 'w') as info:
    info.write('[Trash Info]\\nPath=%s\\nDeletionDate=2026-11-12T10:00:00\\n' % quote(path, safe='/'))
with open(os.environ['STUB_LOG'], 'a') as log:
    log.write(json.dumps({'tool': 'gio', 'argv': sys.argv[1:]}) + '\\n')
'''
RECORD_STUB = STUB_HEADER + '''
with open(os.environ['STUB_LOG'], 'a') as log:
    log.write(json.dumps({'tool': os.path.basename(sys.argv[0]), 'argv': sys.argv[1:]}) + '\\n')
'''


class Base(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.home = self.tmp / 'home'
        self.home.mkdir()
        self.pics = self.home / 'Pictures'
        self.pics.mkdir()
        self.log = self.tmp / 'log.jsonl'
        self.log.touch()
        bin_dir = self.tmp / 'bin'
        bin_dir.mkdir()
        self.stub('wl-copy', WL_COPY_STUB)
        self.stub('gio', GIO_STUB)
        self.stub('swayimg', RECORD_STUB)
        self.stub('uwsm', RECORD_STUB)
        env = mock.patch.dict(os.environ, {'HOME': str(self.home), 'STUB_LOG': str(self.log)})
        env.start()
        self.addCleanup(env.stop)
        os.environ.pop('XDG_DATA_HOME', None)
        patches = mock.patch.multiple(gv, WL_COPY=str(self.tmp / 'bin/wl-copy'), GIO=str(self.tmp / 'bin/gio'),
                                      SWAYIMG=str(self.tmp / 'bin/swayimg'), UWSM=str(self.tmp / 'bin/uwsm'))
        patches.start()
        self.addCleanup(patches.stop)

    def stub(self, name, body):
        path = self.tmp / 'bin' / name
        path.write_text(body)
        path.chmod(path.stat().st_mode | stat.S_IXUSR)

    def calls(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()]

    def run_helper(self, *args):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = gv.main(['helper', *map(str, args)])
        return code, (json.loads(out.getvalue()) if out.getvalue() else None), err.getvalue().strip()

    def png(self, name='a.png', size=(8, 6)):
        path = self.pics / name
        Image.new('RGB', size, (200, 30, 30)).save(path)
        return path

    def jpeg_with_exif(self, name='photo.jpg'):
        path = self.pics / name
        exif = Image.Exif()
        exif[0x010F] = 'Canon'
        exif[0x0110] = 'Canon EOS R6'
        exif[0x0132] = '2025:06:01 09:15:30'
        sub = {0x9003: '2025:06:01 09:15:30', 0xA434: 'RF 24-70mm F2.8', 0x829D: 2.8, 0x829A: 0.004,
               0x8827: 400, 0x920A: 35.0}
        exif[0x8769] = sub
        exif[0x8825] = {1: 'N', 2: (48.0, 51.0, 30.0), 3: 'W', 4: (2.0, 21.0, 7.2)}
        Image.new('RGB', (40, 30), (10, 120, 200)).save(path, exif=exif)
        return path


class InfoTests(Base):
    def test_exif_and_gps(self):
        code, info, _ = self.run_helper('info', self.jpeg_with_exif())
        self.assertEqual(code, 0)
        self.assertEqual((info['width'], info['height'], info['mime']), (40, 30, 'image/jpeg'))
        self.assertEqual(info['taken'], '2025-06-01T09:15:30')
        self.assertEqual(info['camera'], 'Canon EOS R6')
        self.assertEqual(info['lens'], 'RF 24-70mm F2.8')
        self.assertEqual((info['fnumber'], info['exposure'], info['iso'], info['focal']), (2.8, '1/250', 400, 35.0))
        self.assertAlmostEqual(info['lat'], 48.858333, places=5)
        self.assertAlmostEqual(info['lon'], -2.352, places=4)
        self.assertGreater(info['bytes'], 0)

    def test_only_present_fields(self):
        code, info, _ = self.run_helper('info', self.png())
        self.assertEqual(code, 0)
        self.assertEqual(set(info), {'width', 'height', 'bytes', 'mime'})
        self.assertEqual(info['mime'], 'image/png')

    def test_gif_and_svg(self):
        gif = self.pics / 'g.gif'
        Image.new('P', (5, 7)).save(gif)
        self.assertEqual(self.run_helper('info', gif)[1]['mime'], 'image/gif')
        svg = self.pics / 's.svg'
        svg.write_text('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 80"></svg>')
        info = self.run_helper('info', svg)[1]
        self.assertEqual((info['width'], info['height'], info['mime']), (120, 80, 'image/svg+xml'))

    def test_not_an_image_or_not_there_is_refused(self):
        text = self.pics / 'x.png'
        text.write_text('not a png')
        code, _, err = self.run_helper('info', text)
        self.assertEqual(code, 2)
        self.assertTrue(err)
        self.assertEqual(self.run_helper('info', self.pics / 'missing.png')[0], 2)
        self.assertEqual(self.run_helper('info', self.pics)[0], 2)


class ListTests(Base):
    def test_natural_name_order_skips_hidden_and_other_files(self):
        for name in ('img10.png', 'img2.png', 'Img1.png', '.hidden.png'):
            self.png(name)
        (self.pics / 'notes.txt').write_text('x')
        (self.pics / 'fake.png').write_text('not an image')
        code, out, _ = self.run_helper('list', self.pics / 'img2.png')
        self.assertEqual(code, 0)
        self.assertEqual([os.path.basename(p) for p in out['paths']], ['Img1.png', 'img2.png', 'img10.png'])
        self.assertEqual(out['index'], 1)

    def test_date_uses_exif_then_mtime_and_mtime_uses_mtime(self):
        early = self.jpeg_with_exif('z-early.jpg')       # taken 2025-06-01
        plain = self.png('a-plain.png')
        os.utime(plain, (2_000_000_000, 2_000_000_000))  # 2033: after the EXIF date
        os.utime(early, (2_100_000_000, 2_100_000_000))  # modified last
        names = lambda sort: [os.path.basename(p) for p in self.run_helper('list', plain, '--sort', sort)[1]['paths']]
        self.assertEqual(names('date'), ['z-early.jpg', 'a-plain.png'])
        self.assertEqual(names('mtime'), ['a-plain.png', 'z-early.jpg'])
        self.assertEqual(names('name'), ['a-plain.png', 'z-early.jpg'])

    def test_a_folder_path_lists_it(self):
        self.png('one.png')
        out = self.run_helper('list', self.pics)[1]
        self.assertEqual(out['index'], 0)
        self.assertEqual(len(out['paths']), 1)


class ClipboardTests(Base):
    def test_png_goes_as_png_and_jpeg_as_jpeg(self):
        png = self.png()
        jpeg = self.jpeg_with_exif()
        self.assertEqual(self.run_helper('copy-image', png)[0], 0)
        self.assertEqual(self.run_helper('copy-image', jpeg)[0], 0)
        first, second = self.calls()
        self.assertEqual(first['argv'], ['--type', 'image/png'])
        self.assertEqual(bytes.fromhex(first['stdin']), png.read_bytes())
        self.assertEqual(second['argv'], ['--type', 'image/jpeg'])
        self.assertEqual(bytes.fromhex(second['stdin']), jpeg.read_bytes())

    def test_other_formats_are_converted_to_png(self):
        gif = self.pics / 'g.gif'
        Image.new('P', (5, 7)).save(gif)
        self.assertEqual(self.run_helper('copy-image', gif)[1]['type'], 'image/png')
        call = self.calls()[0]
        self.assertEqual(call['argv'], ['--type', 'image/png'])
        self.assertTrue(bytes.fromhex(call['stdin']).startswith(b'\x89PNG'))

    def test_copy_path_is_plain_text(self):
        png = self.png('with space.png')
        self.run_helper('copy-path', png)
        call = self.calls()[0]
        self.assertEqual(call['argv'], ['--type', 'text/plain;charset=utf-8'])
        self.assertEqual(bytes.fromhex(call['stdin']).decode(), str(png))

    def test_copy_file_is_a_uri_list(self):
        png = self.png('with space.png')
        self.run_helper('copy-file', png)
        call = self.calls()[0]
        self.assertEqual(call['argv'], ['--type', 'text/uri-list'])
        self.assertEqual(bytes.fromhex(call['stdin']).decode(), 'file://' + quote(str(png), safe='/') + '\r\n')
        self.assertIn('%20', bytes.fromhex(call['stdin']).decode())

    def test_copy_file_takes_several_paths_one_uri_per_line(self):
        first, second = self.png('one one.png'), self.png('two.png')
        self.assertEqual(self.run_helper('copy-file', first, second)[0], 0)
        calls = self.calls()
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0]['argv'], ['--type', 'text/uri-list'])
        self.assertEqual(bytes.fromhex(calls[0]['stdin']).decode(),
                         'file://' + quote(str(first), safe='/') + '\r\n' + 'file://' + quote(str(second), safe='/') + '\r\n')

    def test_copy_for_files_is_what_thunar_pastes(self):
        first, second = self.png('one one.png'), self.png('two.png')
        self.assertEqual(self.run_helper('copy-for-files', first, second)[0], 0)
        calls = self.calls()
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0]['argv'], ['--type', 'x-special/gnome-copied-files'])
        self.assertEqual(bytes.fromhex(calls[0]['stdin']),
                         ('copy\nfile://' + quote(str(first), safe='/') + '\nfile://' + quote(str(second), safe='/')).encode())

    def test_copy_for_files_refuses_when_any_path_is_not_an_image(self):
        good, bad = self.png(), self.pics / 'note.txt'
        bad.write_text('hello')
        self.assertEqual(self.run_helper('copy-for-files', good, bad)[0], 2)
        self.assertEqual(self.calls(), [])

    def test_copy_file_refuses_when_any_path_is_not_an_image(self):
        good, bad = self.png(), self.pics / 'note.txt'
        bad.write_text('hello')
        self.assertEqual(self.run_helper('copy-file', good, bad)[0], 2)
        self.assertEqual(self.calls(), [])

    def test_a_failing_wl_copy_is_an_error(self):
        self.stub('wl-copy', STUB_HEADER + 'sys.exit(3)\n')
        self.assertEqual(self.run_helper('copy-path', self.png())[0], 1)


class TrashTests(Base):
    def trash_info(self, token):
        return self.home / '.local/share/Trash/info' / (token + '.trashinfo')

    def test_trash_then_untrash_restores_the_same_file(self):
        png = self.png()
        data = png.read_bytes()
        code, out, _ = self.run_helper('trash', png)
        self.assertEqual(code, 0)
        self.assertEqual(out, {'token': 'a.png'})
        self.assertFalse(png.exists())
        self.assertEqual(self.calls()[0]['argv'], ['trash', '--', str(png)])
        code, out, _ = self.run_helper('untrash', out['token'])
        self.assertEqual((code, out), (0, {'path': str(png)}))
        self.assertEqual(png.read_bytes(), data)
        self.assertFalse(self.trash_info('a.png').exists())

    def test_the_token_names_exactly_that_item(self):
        first = self.png()
        self.run_helper('trash', first)
        second = self.png()                       # same name again
        out = self.run_helper('trash', second)[1]
        self.assertEqual(out['token'], 'a.2.png')
        self.assertEqual(self.trash_info('a.png').exists(), True)
        self.assertEqual(self.run_helper('untrash', 'a.png')[0], 0)   # the first one, not the newest
        self.assertTrue(first.exists())
        self.assertTrue(self.trash_info('a.2.png').exists())

    def test_untrash_refuses_when_the_old_path_is_taken(self):
        png = self.png()
        token = self.run_helper('trash', png)[1]['token']
        taken = self.png()
        taken_data = taken.read_bytes()
        code, _, err = self.run_helper('untrash', token)
        self.assertEqual(code, 2)
        self.assertIn('already', err)
        self.assertEqual(taken.read_bytes(), taken_data)
        self.assertTrue(self.trash_info(token).exists())

    def test_untrash_refuses_odd_tokens_and_unknown_ones(self):
        for token in ('../x', 'a/b', '.hidden', '', 'nope.png'):
            with self.subTest(token=token):
                self.assertEqual(self.run_helper('untrash', token)[0], 2)

    def test_untrash_puts_back_into_a_folder_that_is_gone(self):
        sub = self.pics / 'sub'
        sub.mkdir()
        path = sub / 'deep.png'
        Image.new('RGB', (2, 2)).save(path)
        token = self.run_helper('trash', path)[1]['token']
        sub.rmdir()
        self.assertEqual(self.run_helper('untrash', token)[0], 0)
        self.assertTrue(path.exists())


class RenameTests(Base):
    def test_rename_keeps_the_extension_when_none_is_given(self):
        png = self.png()
        code, out, _ = self.run_helper('rename', png, 'holiday')
        self.assertEqual((code, out), (0, {'path': str(self.pics / 'holiday.png')}))
        self.assertTrue((self.pics / 'holiday.png').exists())
        self.assertFalse(png.exists())

    def test_rename_with_an_extension_uses_it(self):
        out = self.run_helper('rename', self.png(), 'x.PNG')[1]
        self.assertEqual(out['path'], str(self.pics / 'x.PNG'))

    def test_refusals(self):
        png = self.png()
        self.png('taken.png')
        for name in ('', '   ', '.', '..', 'a/b', '../x', '/etc/passwd', 'taken', 'taken.png', 'a\nb', 'x' * 300):
            with self.subTest(name=name):
                code, _, err = self.run_helper('rename', png, name)
                self.assertEqual(code, 2)
                self.assertTrue(err)
                self.assertTrue(png.exists())

    def test_a_case_only_change_is_allowed_and_the_same_name_is_a_no_op(self):
        png = self.png('abc.png')
        self.assertEqual(self.run_helper('rename', png, 'abc.png')[0], 0)
        self.assertTrue(png.exists())


class SaveEditTests(Base):
    """save-edit runs the real vips on tiny pictures; gio is the stub that moves files into the fake Trash."""

    def setUp(self):
        super().setUp()
        self.run_dir = self.tmp / 'run'
        (self.run_dir / 'goose-viewer').mkdir(parents=True)
        env = mock.patch.dict(os.environ, {'XDG_RUNTIME_DIR': str(self.run_dir), 'XDG_CACHE_HOME': str(self.tmp / 'cache')})
        env.start()
        self.addCleanup(env.stop)

    def checker(self, name='c.png', size=(200, 100), marked=True, mode='RGB'):
        """A 2px black/white checkerboard; a red 2x2 block at the top-left when marked."""
        image = Image.new('RGB', size)
        for x in range(size[0]):
            for y in range(size[1]):
                image.putpixel((x, y), (255, 255, 255) if (x // 2 + y // 2) % 2 else (0, 0, 0))
        if marked:
            for x in (0, 1):
                for y in (0, 1):
                    image.putpixel((x, y), (255, 0, 0))
        path = self.pics / name
        image.convert(mode).save(path)
        return path

    def overlay(self, name='edit-1-1.png', size=(100, 50)):
        image = Image.new('RGBA', size, (0, 0, 0, 0))
        for x in range(size[0] * 3 // 10, size[0] * 6 // 10):
            for y in range(size[1] // 5, size[1] * 3 // 5):
                image.putpixel((x, y), (0, 255, 0, 255))
        path = self.run_dir / 'goose-viewer' / name
        image.save(path)
        return path

    def spec(self, source, **fields):
        spec = {'source': str(source), 'quarter': 0, 'flip': False, 'crop': None, 'blurs': [], 'overlay': None,
                'mode': 'copy'}
        spec.update(fields)
        return json.dumps(spec)

    def edit(self, source, **fields):
        return self.run_helper('save-edit', self.spec(source, **fields))

    def test_a_quarter_turn_is_clockwise(self):
        code, out, _ = self.edit(self.checker(), quarter=1)
        self.assertEqual(code, 0)
        with Image.open(out['path']) as image:
            self.assertEqual((image.size, (out['width'], out['height'])), ((100, 200), (100, 200)))
            self.assertEqual(image.convert('RGB').getpixel((99, 0)), (255, 0, 0))     # top-left went top-right

    def test_the_mirror_comes_after_the_turn(self):
        code, out, _ = self.edit(self.checker(), quarter=1, flip=True)
        self.assertEqual(code, 0)
        with Image.open(out['path']) as image:
            self.assertEqual(image.convert('RGB').getpixel((0, 0)), (255, 0, 0))      # turned to top-right, mirrored back
        code, out, _ = self.edit(self.checker(), flip=True)
        with Image.open(out['path']) as image:
            self.assertEqual(image.convert('RGB').getpixel((199, 0)), (255, 0, 0))

    def test_half_turn(self):
        code, out, _ = self.edit(self.checker(), quarter=2)
        with Image.open(out['path']) as image:
            self.assertEqual(image.convert('RGB').getpixel((199, 99)), (255, 0, 0))

    def test_crop_is_in_the_oriented_pictures_pixels(self):
        source = self.checker()
        code, out, _ = self.edit(source, crop={'x': 10, 'y': 20, 'w': 60, 'h': 30})
        self.assertEqual((code, out['width'], out['height']), (0, 60, 30))
        with Image.open(source) as whole, Image.open(out['path']) as cut:
            self.assertEqual(list(cut.convert('RGB').getdata()), list(whole.crop((10, 20, 70, 50)).getdata()))

    def test_crop_after_a_turn_uses_the_turned_picture(self):
        code, out, _ = self.edit(self.checker(), quarter=1, crop={'x': 50, 'y': 0, 'w': 50, 'h': 10})
        self.assertEqual((code, out['width'], out['height']), (0, 50, 10))
        with Image.open(out['path']) as image:
            self.assertEqual(image.convert('RGB').getpixel((49, 0)), (255, 0, 0))

    def test_a_crop_outside_the_picture_is_refused_not_clamped(self):
        source = self.checker()
        for crop in ({'x': 150, 'y': 0, 'w': 100, 'h': 50}, {'x': -1, 'y': 0, 'w': 10, 'h': 10},
                     {'x': 0, 'y': 0, 'w': 10, 'h': 101}):
            code, out, err = self.edit(source, crop=crop)
            self.assertEqual((code, err), (2, 'The crop is outside the picture.'))
        self.assertEqual(sorted(p.name for p in self.pics.iterdir()), ['c.png'])

    def test_blur_changes_pixels_only_inside_the_rects_and_hides_the_pattern(self):
        source = self.checker()
        code, out, _ = self.edit(source, crop={'x': 10, 'y': 10, 'w': 100, 'h': 50},
                                 blurs=[{'x': 20, 'y': 10, 'w': 40, 'h': 20}])
        self.assertEqual(code, 0)
        with Image.open(source) as whole, Image.open(out['path']) as cut:
            before, after = whole.crop((10, 10, 110, 60)).convert('RGB'), cut.convert('RGB')
            inside = [after.getpixel((x, y))[0] for x in range(20, 60) for y in range(10, 30)]
            self.assertLess(max(inside) - min(inside), 30)           # the 0/255 checkerboard is gone
            for x in range(100):
                for y in range(50):
                    if not (20 <= x < 60 and 10 <= y < 30):
                        self.assertEqual(after.getpixel((x, y)), before.getpixel((x, y)), (x, y))

    def test_blur_rects_are_clipped_to_the_crop_and_empty_ones_dropped(self):
        source = self.checker()
        code, out, _ = self.edit(source, crop={'x': 0, 'y': 0, 'w': 50, 'h': 50},
                                 blurs=[{'x': 40, 'y': 40, 'w': 500, 'h': 500}, {'x': 60, 'y': 0, 'w': 10, 'h': 10}])
        self.assertEqual((code, out['width'], out['height']), (0, 50, 50))
        with Image.open(source) as whole, Image.open(out['path']) as cut:
            before = whole.crop((0, 0, 50, 50)).convert('RGB')
            self.assertEqual(cut.convert('RGB').getpixel((5, 5)), before.getpixel((5, 5)))
            self.assertNotEqual(list(cut.convert('RGB').crop((40, 40, 50, 50)).getdata()),
                                list(before.crop((40, 40, 50, 50)).getdata()))

    def test_overlay_is_scaled_to_the_crop_composited_and_deleted(self):
        source = self.checker(marked=False)
        overlay = self.overlay()
        code, out, _ = self.edit(source, overlay=str(overlay))       # 100x50 over the 200x100 picture
        self.assertEqual(code, 0)
        self.assertFalse(overlay.exists())
        with Image.open(out['path']) as image:
            self.assertEqual(image.size, (200, 100))
            self.assertNotIn('A', image.mode)                        # the source had no alpha
            self.assertEqual(image.convert('RGB').getpixel((90, 40)), (0, 255, 0))      # 45,20 scaled by 2
            self.assertEqual(image.convert('RGB').getpixel((5, 5)), (0, 0, 0))

    def test_overlay_on_a_picture_with_alpha_keeps_the_alpha(self):
        source = self.checker('a.png', mode='RGBA')
        overlay = self.overlay()
        code, out, _ = self.edit(source, overlay=str(overlay))
        self.assertEqual(code, 0)
        with Image.open(out['path']) as image:
            self.assertEqual(image.mode, 'RGBA')

    def test_overlay_must_match_the_crops_shape(self):
        overlay = self.overlay()
        code, out, err = self.edit(self.checker(), crop={'x': 0, 'y': 0, 'w': 100, 'h': 100}, overlay=str(overlay))
        self.assertEqual(code, 2)
        self.assertIn('does not fit', err)
        self.assertFalse(overlay.exists())

    def test_overlay_is_deleted_when_the_save_fails_too(self):
        overlay = self.overlay()
        code, out, err = self.edit(self.pics / 'missing.png', overlay=str(overlay))
        self.assertEqual(code, 2)
        self.assertFalse(overlay.exists())

    def test_an_overlay_outside_the_runtime_dir_is_refused_and_left_alone(self):
        source = self.checker()
        for place in (self.pics / 'edit-1-1.png', self.run_dir / 'edit-1-1.png', self.run_dir / 'goose-viewer' / 'other.png'):
            Image.new('RGBA', (100, 50)).save(place)
            code, out, err = self.edit(source, overlay=str(place))
            self.assertEqual((code, err), (2, 'That drawing is not allowed.'))
            self.assertTrue(place.exists(), place)
        link = self.run_dir / 'goose-viewer' / 'edit-9-9.png'
        link.symlink_to(self.pics / 'edit-1-1.png')
        code, out, err = self.edit(source, overlay=str(link))
        self.assertEqual(code, 2)
        self.assertTrue((self.pics / 'edit-1-1.png').exists())

    def test_an_overlay_that_is_not_a_png_is_refused_and_deleted(self):
        bad = self.run_dir / 'goose-viewer' / 'edit-2-2.png'
        bad.write_bytes(b'not a png at all')
        code, out, err = self.edit(self.checker(), overlay=str(bad))
        self.assertEqual((code, err), (2, 'That drawing is not allowed.'))
        self.assertFalse(bad.exists())

    def test_copy_names_never_clobber(self):
        source = self.checker()
        first = self.edit(source)[1]['path']
        second = self.edit(source)[1]['path']
        third = self.edit(source)[1]['path']
        self.assertEqual([Path(p).name for p in (first, second, third)], ['c-edited.png', 'c-edited-2.png', 'c-edited-3.png'])
        self.assertEqual(sorted(p.name for p in self.pics.iterdir()),
                         ['c-edited-2.png', 'c-edited-3.png', 'c-edited.png', 'c.png'])      # no temp files left
        self.assertEqual(os.listdir(self.tmp / 'cache/goose-viewer'), [])

    def test_a_copy_of_a_read_only_folder_goes_to_pictures(self):
        folder = self.tmp / 'ro'
        folder.mkdir()
        source = folder / 'r.png'
        Image.new('RGB', (20, 10), (1, 2, 3)).save(source)
        folder.chmod(0o500)
        self.addCleanup(folder.chmod, 0o700)
        if os.access(folder, os.W_OK):
            self.skipTest('the folder is writable anyway (running as root)')
        fake_home = self.tmp / 'home2'
        with mock.patch.dict(os.environ, {'HOME': str(fake_home)}):
            code, out, _ = self.edit(source)
            self.assertEqual(code, 0)
            self.assertEqual(out['path'], str(fake_home / 'Pictures/r-edited.png'))
            code, out, err = self.edit(source, mode='overwrite')
            self.assertEqual(code, 2)
            self.assertIn('Save a copy instead', err)

    def test_jpeg_keeps_its_spelling_and_exif_orientation_is_honoured(self):
        path = self.pics / 'Photo.JPEG'
        exif = Image.Exif()
        exif[0x0112] = 6                                            # displayed turned clockwise
        Image.new('RGB', (40, 20), (200, 30, 30)).save(path, exif=exif.tobytes())
        code, out, _ = self.edit(path)
        self.assertEqual(code, 0)
        self.assertEqual(Path(out['path']).name, 'Photo-edited.JPEG')
        with Image.open(out['path']) as image:
            self.assertEqual(image.format, 'JPEG')
            self.assertEqual(image.size, (20, 40))
            self.assertIn(dict(image.getexif()).get(0x0112, 1), (1, None))   # orientation reset

    def test_other_formats_become_a_png_copy_and_cannot_be_overwritten(self):
        path = self.pics / 'g.bmp'
        Image.new('RGB', (20, 10), (9, 9, 9)).save(path)
        code, out, _ = self.edit(path)
        self.assertEqual((code, Path(out['path']).name), (0, 'g-edited.png'))
        code, out, err = self.edit(path, mode='overwrite')
        self.assertEqual((code, err), (2, 'Only a copy can be saved for .bmp pictures.'))
        self.assertTrue(path.exists())

    def test_overwrite_a_gif_is_refused(self):
        path = self.pics / 'g.gif'
        Image.new('RGB', (20, 10), (9, 9, 9)).save(path)
        code, out, err = self.edit(path, mode='overwrite')
        self.assertEqual((code, err), (2, 'Only a copy can be saved for .gif pictures.'))

    def test_an_animated_gif_is_refused(self):
        path = self.pics / 'anim.gif'
        frames = [Image.new('RGB', (20, 10), (i * 80, 0, 0)) for i in range(3)]
        frames[0].save(path, save_all=True, append_images=frames[1:], duration=50, loop=0)
        code, out, err = self.edit(path)
        self.assertEqual((code, err), (2, "Animated pictures can't be edited here."))

    def test_svg_is_refused(self):
        path = self.pics / 's.svg'
        path.write_text('<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"></svg>')
        code, out, err = self.edit(path)
        self.assertEqual((code, err), (2, "SVG pictures can't be edited here."))

    def test_overwrite_trashes_the_original_and_the_token_brings_it_back(self):
        source = self.checker('o.png')
        original = source.read_bytes()
        code, out, _ = self.edit(source, mode='overwrite', quarter=1)
        self.assertEqual((code, out['path'], out['mode']), (0, str(source), 'overwrite'))
        self.assertTrue(out['token'])
        with Image.open(source) as image:
            self.assertEqual(image.size, (100, 200))
        self.assertEqual(sorted(p.name for p in self.pics.iterdir()), ['o.png'])
        # the viewer's Undo: trash the edited file, then untrash the original's token
        self.assertEqual(self.run_helper('trash', source)[0], 0)
        code, back, _ = self.run_helper('untrash', out['token'])
        self.assertEqual((code, back), (0, {'path': str(source)}))
        self.assertEqual(source.read_bytes(), original)

    def test_overwrite_keeps_the_permission_bits(self):
        source = self.checker('m.png')
        source.chmod(0o640)
        code, out, _ = self.edit(source, mode='overwrite')
        self.assertEqual((code, stat.S_IMODE(source.stat().st_mode)), (0, 0o640))

    def test_overwrite_with_a_failing_trash_changes_nothing(self):
        source = self.checker('k.png')
        original = source.read_bytes()
        self.stub('gio', '#!/usr/bin/python3\nimport sys\nsys.exit(1)\n')
        code, out, err = self.edit(source, mode='overwrite')
        self.assertEqual(code, 2)
        self.assertIn("Couldn't keep the original in the trash", err)
        self.assertEqual(source.read_bytes(), original)
        self.assertEqual(sorted(p.name for p in self.pics.iterdir()), ['k.png'])

    def test_the_answer_says_what_was_written(self):
        code, out, _ = self.edit(self.checker('w.png'))
        info = Path(out['path']).stat()
        self.assertEqual((code, out['stamp']), (0, '{},{}'.format(info.st_size, info.st_mtime_ns)))
        source = self.checker('w2.png')
        code, out, _ = self.edit(source, mode='overwrite')
        info = source.stat()
        self.assertEqual((code, out['stamp']), (0, '{},{}'.format(info.st_size, info.st_mtime_ns)))

    def test_a_folder_with_brackets_is_no_obstacle(self):
        folder = self.pics / '[2024] Trip'
        folder.mkdir()
        for name, quarter in (('a.png', 1), ('b.jpg', 0), ('c[1].png', 0), ('d.webp', 0), ('e.tif', 0)):
            path = folder / name
            Image.new('RGB', (40, 20), (200, 30, 30)).save(path)
            code, out, err = self.edit(path, quarter=quarter)
            self.assertEqual((code, err), (0, ''), name)
            self.assertEqual(Path(out['path']).parent, folder)
            with Image.open(out['path']) as image:
                self.assertEqual(image.size, (20, 40) if quarter else (40, 20), name)
            code, out, err = self.edit(path, mode='overwrite', crop={'x': 0, 'y': 0, 'w': 10, 'h': 10})
            self.assertEqual((code, err), (0, ''), name)
            with Image.open(path) as image:
                self.assertEqual(image.size, (10, 10), name)
        self.assertEqual(sorted(p.name for p in folder.iterdir() if p.name.startswith('.')), [], 'no stray temp files')

    def exif_jpeg(self, name='thumb.jpg', size=(200, 100)):
        """A JPEG whose EXIF carries a JPEG preview picture (IFD1), like most camera files do."""
        import struct
        thumb = io.BytesIO()
        Image.new('RGB', (16, 12), (250, 0, 0)).save(thumb, 'JPEG')
        thumb = thumb.getvalue()
        first = 8 + 2 + 12 + 4
        pictures = first + 2 + 3 * 12 + 4
        tiff = b'II*\x00' + struct.pack('<I', 8)
        tiff += struct.pack('<H', 1) + struct.pack('<HHIHH', 0x0112, 3, 1, 1, 0) + struct.pack('<I', first)
        tiff += struct.pack('<H', 3) + struct.pack('<HHIHH', 0x0103, 3, 1, 6, 0)
        tiff += struct.pack('<HHII', 0x0201, 4, 1, pictures) + struct.pack('<HHII', 0x0202, 4, 1, len(thumb))
        tiff += struct.pack('<I', 0) + thumb
        path = self.pics / name
        Image.new('RGB', size, (0, 0, 255)).save(path, exif=b'Exif\x00\x00' + tiff, quality=90)
        self.assertIn(thumb, path.read_bytes(), 'the fixture carries its preview')
        return path, thumb

    def test_a_blur_or_a_crop_does_not_leave_the_original_preview_in_the_file(self):
        for name, fields in (('blur', {'blurs': [{'x': 10, 'y': 10, 'w': 30, 'h': 30}]}),
                             ('crop', {'crop': {'x': 50, 'y': 20, 'w': 100, 'h': 50}})):
            for mode in ('copy', 'overwrite'):
                source, thumb = self.exif_jpeg(name + mode + '.jpg')
                code, out, err = self.edit(source, mode=mode, **fields)
                self.assertEqual((code, err), (0, ''), name)
                data = Path(out['path']).read_bytes()
                self.assertNotIn(thumb, data, name + ' ' + mode)
                self.assertNotIn(b'Exif', data, name + ' ' + mode)
                with Image.open(out['path']) as image:
                    self.assertEqual(image.format, 'JPEG')

    def test_a_save_that_hides_nothing_keeps_the_metadata(self):
        source, thumb = self.exif_jpeg('keep.jpg')
        code, out, _ = self.edit(source, overlay=str(self.overlay()))
        self.assertEqual(code, 0)
        self.assertIn(b'Exif', Path(out['path']).read_bytes())
        source, thumb = self.exif_jpeg('keep2.jpg')
        code, out, _ = self.edit(source, flip=True)
        self.assertEqual(code, 0)
        self.assertIn(b'Exif', Path(out['path']).read_bytes())

    def test_the_editors_size_must_match_the_oriented_size(self):
        source = self.checker('z.png')
        code, out, err = self.edit(source, size={'w': 200, 'h': 100})
        self.assertEqual((code, err), (0, ''))
        code, out, err = self.edit(source, size={'w': 100, 'h': 200})
        self.assertEqual((code, err), (2, "This picture's orientation couldn't be matched, so it wasn't saved."))
        code, out, err = self.edit(source, quarter=1, size={'w': 100, 'h': 200})
        self.assertEqual((code, err), (0, ''))
        code, out, err = self.edit(source, quarter=1, size={'w': 200, 'h': 100})
        self.assertEqual(code, 2)
        code, out, err = self.edit(source, size={'w': 'a', 'h': 100})
        self.assertEqual((code, err), (2, 'That size was not understood.'))
        # an EXIF orientation that vips applies: the oriented size is the turned one
        path = self.pics / 'turned.jpg'
        exif = Image.Exif()
        exif[0x0112] = 6
        Image.new('RGB', (40, 20), (200, 30, 30)).save(path, exif=exif.tobytes())
        self.assertEqual(self.edit(path, size={'w': 20, 'h': 40})[0], 0)
        self.assertEqual(self.edit(path, size={'w': 40, 'h': 20})[0], 2)
        self.assertEqual(sorted(p.name for p in self.pics.iterdir() if '-edited' in p.name),
                         ['turned-edited.jpg', 'z-edited-2.png', 'z-edited.png'])

    def test_overwrite_is_refused_on_a_drive_whose_trash_is_not_the_home_trash(self):
        source = self.checker('usb.png')
        original = source.read_bytes()
        with mock.patch.object(gv, 'trash_device', return_value=os.stat(source).st_dev + 1):
            code, out, err = self.edit(source, mode='overwrite')
        self.assertEqual(code, 2)
        self.assertIn("Can't keep the original in the Trash on this drive", err)
        self.assertEqual(source.read_bytes(), original)
        self.assertEqual(self.calls(), [], 'nothing was trashed')
        self.assertEqual(sorted(p.name for p in self.pics.iterdir()), ['usb.png'])
        # a copy is fine anywhere
        with mock.patch.object(gv, 'trash_device', return_value=os.stat(source).st_dev + 1):
            self.assertEqual(self.edit(source)[0], 0)

    def test_an_overwrite_whose_original_gets_no_token_changes_nothing(self):
        """gio trashed it somewhere the home Trash does not list: no token, so the original is put back."""
        source = self.checker('away.png')
        original = source.read_bytes()
        self.stub('gio', '#!/usr/bin/python3\nimport os, sys\nos.unlink(sys.argv[-1])\n')
        code, out, err = self.edit(source, mode='overwrite')
        self.assertEqual(code, 2)
        self.assertIn("Couldn't keep the original where Undo can find it", err)
        self.assertEqual(source.read_bytes(), original)
        self.assertEqual(sorted(p.name for p in self.pics.iterdir()), ['away.png'])

    def test_an_overwrite_that_cannot_replace_puts_the_original_back(self):
        source = self.checker('stuck.png')
        original = source.read_bytes()
        real = os.replace

        def failing(src, dst, *a, **k):
            if os.path.basename(src).startswith('.goose-edit-'):
                raise OSError(errno.EIO, 'Input/output error')
            return real(src, dst, *a, **k)
        with mock.patch.object(gv.os, 'replace', failing):
            code, out, err = self.edit(source, mode='overwrite')
        self.assertEqual(code, 1)
        self.assertEqual(source.read_bytes(), original)
        self.assertEqual(sorted(p.name for p in self.pics.iterdir()), ['stuck.png'])

    def test_trash_with_expect_only_takes_the_file_that_was_written(self):
        source = self.checker('mine.png')
        code, out, _ = self.edit(source, mode='overwrite')
        expect = out['stamp']
        code, same, _ = self.run_helper('trash', source, '--expect', expect)
        self.assertEqual(code, 0)
        self.assertTrue(same['token'])
        other = self.checker('other.png')
        code, out, err = self.run_helper('trash', other, '--expect', expect)
        self.assertEqual((code, err), (2, 'That file was changed after it was saved, so it was left alone.'))
        self.assertTrue(other.exists())
        code, out, err = self.run_helper('trash', other, '--expect', 'nonsense')
        self.assertEqual(code, 2)
        self.assertTrue(other.exists())

    def test_untrash_check_says_whether_it_could_without_moving_anything(self):
        source = self.checker('chk.png')
        code, out, _ = self.edit(source, mode='overwrite')
        code, back, _ = self.run_helper('untrash', out['token'], '--check')
        self.assertEqual((code, back['path']), (0, str(source)), 'fine although the edited file sits at the old place')
        self.assertTrue(source.exists())
        self.assertEqual(self.run_helper('untrash', out['token'])[0], 2, 'the real thing still refuses to clobber')
        code, _, err = self.run_helper('untrash', 'no-such-token', '--check')
        self.assertEqual((code, err), (2, 'That file is no longer in the trash.'))

    def test_bad_specs(self):
        source = self.checker()
        good = json.loads(self.spec(source))
        cases = ['not json', '[]', '{}', json.dumps(dict(good, quarter=4)), json.dumps(dict(good, quarter=True)),
                 json.dumps(dict(good, flip='yes')), json.dumps(dict(good, mode='both')),
                 json.dumps(dict(good, crop={'x': 0, 'y': 0, 'w': 0, 'h': 5})),
                 json.dumps(dict(good, crop={'x': '0', 'y': 0, 'w': 5, 'h': 5})),
                 json.dumps(dict(good, blurs=[{'x': 0, 'y': 0, 'w': 5, 'h': 5}] * 201)),
                 json.dumps(dict(good, blurs=[{'x': 0, 'y': 0, 'w': -5, 'h': 5}])),
                 json.dumps(dict(good, source='relative.png')), json.dumps(dict(good, source=None)),
                 json.dumps(dict(good, source=str(self.pics))), ' ' * (1 << 20) + '{}']
        for text in cases:
            code, out, err = self.run_helper('save-edit', text)
            self.assertEqual(code, 2, text[:80])
            self.assertTrue(err, text[:80])
        self.assertEqual(sorted(p.name for p in self.pics.iterdir()), ['c.png'])

    def test_unknown_keys_are_ignored(self):
        code, out, _ = self.run_helper('save-edit', self.spec(self.checker(), extra={'a': 1}, other=3))
        self.assertEqual(code, 0)

    def test_a_missing_source_is_refused(self):
        code, out, err = self.edit(self.pics / 'nope.png')
        self.assertEqual((code, err), (2, 'That file is not there.'))


class AppsTests(Base):
    def app(self, ident, name, icon='x'):
        names = types.SimpleNamespace(get_names=lambda: [icon] if icon else [])
        return types.SimpleNamespace(get_id=lambda: ident, get_display_name=lambda: name,
                                     get_icon=lambda: names if icon else None, should_show=lambda: True)

    def test_apps_exclude_the_viewer_and_keep_swayimg(self):
        fake = [self.app('goose-viewer.desktop', 'Viewer'), self.app('gimp.desktop', 'GIMP', 'gimp'),
                self.app('swayimg.desktop', 'swayimg', 'swayimg'), self.app('gimp.desktop', 'GIMP again')]
        with mock.patch.object(gv, 'apps_for_mime', return_value=fake) as asked:
            code, out, _ = self.run_helper('apps', self.png())
        self.assertEqual(code, 0)
        asked.assert_called_once_with('image/png')
        self.assertEqual(out, {'apps': [{'id': 'gimp.desktop', 'name': 'GIMP', 'icon': 'gimp'},
                                        {'id': 'swayimg.desktop', 'name': 'swayimg', 'icon': 'swayimg'}]})

    def test_open_with_launches_through_uwsm_app(self):
        png = self.png()
        fake = [self.app('gimp.desktop', 'GIMP')]
        with mock.patch.object(gv, 'apps_for_mime', return_value=fake):
            code, _, _ = self.run_helper('open-with', 'gimp.desktop', png)
        self.assertEqual(code, 0)
        self.wait_for_calls(1)
        self.assertEqual(self.calls()[0]['argv'], ['app', '--', 'gimp.desktop', str(png)])

    def test_open_with_refuses_apps_that_are_not_listed_or_odd_ids(self):
        png = self.png()
        with mock.patch.object(gv, 'apps_for_mime', return_value=[self.app('gimp.desktop', 'GIMP')]):
            self.assertEqual(self.run_helper('open-with', 'evil.desktop', png)[0], 2)
            self.assertEqual(self.run_helper('open-with', '-x.desktop', png)[0], 2)
            self.assertEqual(self.run_helper('open-with', 'a b.desktop', png)[0], 2)
        self.assertEqual(self.calls(), [])

    def test_real_gio_lists_apps_for_png(self):
        try:
            gv.gio_modules()
        except Exception:
            self.skipTest('no Gio bindings')
        rows = gv.app_rows(str(self.png()))
        self.assertTrue(all(set(row) == {'id', 'name', 'icon'} for row in rows))
        self.assertNotIn('goose-viewer.desktop', [row['id'] for row in rows])
        if os.path.exists('/usr/bin/swayimg'):
            self.assertIn('swayimg.desktop', [row['id'] for row in rows])

    def wait_for_calls(self, count):
        import time
        for _ in range(100):
            if len(self.calls()) >= count:
                return
            time.sleep(0.05)


class GaggleCore:
    """A tiny Gaggle core on a loopback port: the token is checked, every call is recorded, and it answers the calls
    docs/contract.md section 4 lists (status, inbox, media, send, messages). Sends answer `pending` first and give their
    verdict on the next poll, as the real core does."""

    def __init__(self, token='tok-1f3a9c-secret'):
        self.token = token
        self.requests = []          # (method, path with its query)
        self.auth = []              # the Authorization header of every request
        self.items = {'people': [], 'groups': [], 'channels': []}
        self.uploads = []           # {filename, mime, body}
        self.sends = []             # the JSON of each /v1/send
        self.refused = {}           # index of a send -> the network's error
        self.pending = set()        # indexes of sends the network never answers (they stay `pending`)
        self.hang = 0               # the next n /v1/send calls are taken, then not answered (until stop())
        self.posts = []             # the request_id of every POST /v1/send, repeats included
        self.by_request = {}        # request_id -> message id: a repeat is answered with the first message, as the core does
        self.upload_error = None
        self.release = threading.Event()
        core = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = 'HTTP/1.0'

            def log_message(self, *args):
                pass

            def reply(self, status, payload):
                body = json.dumps(payload).encode()
                self.send_response(status)
                self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def body(self):
                return self.rfile.read(int(self.headers.get('Content-Length') or 0))

            def route(self, method):
                core.requests.append((method, self.path))
                core.auth.append(self.headers.get('Authorization'))
                if self.headers.get('Authorization') != 'Bearer ' + core.token:
                    return self.reply(401, {'error': {'code': 'unauthorized', 'message': 'unauthorized'}})
                path, _, query = self.path.partition('?')
                if method == 'GET' and path == '/v1/status':
                    return self.reply(200, {'accounts': []})
                if method == 'GET' and path == '/v1/inbox':
                    tab = dict(part.split('=') for part in query.split('&')).get('tab')
                    return self.reply(200, {'tab': tab, 'items': core.items.get(tab, []), 'snoozed': 0})
                if method == 'POST' and path == '/v1/media':
                    if core.upload_error:
                        self.body()
                        return self.reply(400, {'error': {'code': 'bad_request', 'message': core.upload_error}})
                    data = self.body()
                    boundary = self.headers['Content-Type'].split('boundary=')[1].encode()
                    part = [p for p in data.split(b'--' + boundary) if b'name="file"' in p][0]
                    head, _, content = part.partition(b'\r\n\r\n')
                    core.uploads.append({'filename': re.search(rb'filename="([^"]*)"', head).group(1).decode(),
                                         'mime': re.search(rb'Content-Type: ([^\r\n]*)', head).group(1).decode(),
                                         'body': content[:-2]})
                    return self.reply(201, {'id': 40 + len(core.uploads), 'kind': 'image', 'download_state': 'done'})
                if method == 'POST' and path == '/v1/send':
                    request = json.loads(self.body())
                    core.posts.append(request['request_id'])
                    known = core.by_request.get(request['request_id'])
                    if known is None:
                        core.sends.append(request)
                        known = core.by_request[request['request_id']] = 100 + len(core.sends)
                    if core.hang > 0:
                        core.hang -= 1
                        core.release.wait(10)
                        return
                    return self.reply(200 if known else 201, {'id': known, 'status': 'pending', 'error': ''})
                if method == 'GET' and path.startswith('/v1/messages/'):
                    number = int(path.rsplit('/', 1)[1]) - 100
                    error = core.refused.get(number - 1)
                    status = 'failed' if error else 'pending' if number - 1 in core.pending else 'sent'
                    return self.reply(200, {'id': 100 + number, 'status': status, 'error': error or ''})
                return self.reply(404, {'error': {'code': 'not_found', 'message': 'no such call'}})

            def do_GET(self):
                self.route('GET')

            def do_POST(self):
                self.route('POST')

        self.server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        self.port = self.server.server_address[1]
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def stop(self):
        self.release.set()
        self.server.shutdown()
        self.server.server_close()

    def person(self, number, name, when, networks=('whatsapp',)):
        return {'type': 'person', 'person': {'id': number, 'display_name': name}, 'networks': list(networks),
                'last_message_at': when, 'unread': 0, 'last_message': {'text': 'hi', 'kind': 'text', 'from_me': False}}

    def group(self, number, title, when, network='whatsapp'):
        return {'type': 'group', 'chat': {'id': number, 'network': network, 'title': title, 'kind': 'group'},
                'networks': [network], 'last_message_at': when, 'unread': 3}


PHONE_STUB = STUB_HEADER + '''
with open(os.environ['STUB_LOG'], 'a') as log:
    log.write(json.dumps({'tool': 'desktop-phone', 'argv': sys.argv[1:]}) + '\\n')
if sys.argv[1:2] == ['status']:
    print(os.environ.get('PHONE_STATUS', 'null'))
elif sys.argv[1:2] == ['send']:
    sys.exit(int(os.environ.get('PHONE_EXIT', '0')))
'''
PHONE_OK = json.dumps({'version': 1, 'device': {'paired': True, 'reachable': True, 'name': 'Galaxy S22'}})


class SendBase(Base):
    """A Gaggle core on loopback with api.json where the helper looks, a private runtime and cache, and stubs for the
    phone and Mailgoose that only record what they were given. The real ones are never reached."""

    def setUp(self):
        super().setUp()
        self.core = GaggleCore()
        self.addCleanup(self.core.stop)
        self.gaggle = self.tmp / 'gaggle'
        self.gaggle.mkdir()
        self.runtime = self.tmp / 'run'
        self.runtime.mkdir()
        self.cache = self.tmp / 'cache'
        env = mock.patch.dict(os.environ, {'GAGGLE_HOME': str(self.gaggle), 'XDG_RUNTIME_DIR': str(self.runtime),
                                           'XDG_CACHE_HOME': str(self.cache)})
        env.start()
        self.addCleanup(env.stop)
        self.write_api()
        (self.home / '.local/bin').mkdir(parents=True)

    def write_api(self, addr=None, token=None):
        path = self.gaggle / 'api.json'
        path.write_text(json.dumps({'addr': addr or '127.0.0.1:%d' % self.core.port, 'token': token or self.core.token}))
        path.chmod(0o600)

    def home_stub(self, name, body):
        path = self.home / '.local/bin' / name
        path.write_text(body)
        path.chmod(0o755)

    def run_text(self, *args):
        """(code, out, err, everything printed as one string)."""
        code, out, err = self.run_helper(*args)
        return code, out, err, json.dumps(out) + err

    def tool_calls(self, tool):
        return [call['argv'] for call in self.calls() if call['tool'] == tool]

    def wait_for_tool(self, tool, count=1):
        import time
        for _ in range(100):
            if len(self.tool_calls(tool)) >= count:
                return
            time.sleep(0.05)

    def uploads_dir_is_clean(self):
        folder = self.cache / 'goose-viewer'
        return not folder.exists() or os.listdir(folder) == []


class GaggleChatsTests(SendBase):
    def test_people_and_groups_are_merged_newest_first_and_channels_are_left_out(self):
        core = self.core
        core.items['people'] = [core.person(3, 'Ana María', '2026-11-20T09:14:05.123456789Z', ('telegram', 'whatsapp')),
                                core.person(9, 'José', '2026-11-01T08:00:00Z', ('telegram',))]
        core.items['groups'] = [core.group(7, 'Book club', '2026-11-19T20:01:00+00:00'), core.group(2, 'Old group', '2026-10-01T00:00:00Z')]
        core.items['channels'] = [{'type': 'channel', 'chat': {'id': 5, 'network': 'telegram', 'title': 'News', 'kind': 'channel'},
                                   'networks': ['telegram'], 'last_message_at': '2026-11-20T10:00:00Z', 'unread': 0}]
        code, out, err, printed = self.run_text('gaggle-chats')
        self.assertEqual((code, err), (0, ''))
        self.assertEqual([(c['id'], c['name'], c['kind']) for c in out['chats']],
                         [('p3', 'Ana María', 'person'), ('c7', 'Book club', 'group'), ('p9', 'José', 'person'), ('c2', 'Old group', 'group')])
        self.assertEqual(out['chats'][0]['networks'], ['whatsapp', 'telegram'], 'WhatsApp first')
        self.assertEqual(out['chats'][1]['networks'], ['whatsapp'])
        self.assertEqual(set(out['chats'][0]), {'id', 'name', 'kind', 'networks', 'last_at', 'unread'})
        self.assertEqual(out['chats'][1]['unread'], 3)
        asked = [path for method, path in core.requests if path.startswith('/v1/inbox')]
        self.assertEqual(sorted(path.split('tab=')[1].split('&')[0] for path in asked), ['groups', 'people'], 'the channels tab is never asked for')

    def test_the_token_is_sent_as_a_bearer_and_never_printed(self):
        self.core.items['people'] = [self.core.person(3, 'Ana', '2026-11-20T09:14:05Z')]
        code, out, err, printed = self.run_text('gaggle-chats')
        self.assertEqual(code, 0)
        self.assertEqual(set(self.core.auth), {'Bearer ' + self.core.token})
        self.assertNotIn(self.core.token, printed)

    def test_at_most_sixty_come_back_newest_first(self):
        self.core.items['people'] = [self.core.person(n, 'Person %d' % n, '2026-11-%02dT10:00:00Z' % (1 + n % 28)) for n in range(1, 71)]
        code, out, _, _ = self.run_text('gaggle-chats')
        self.assertEqual(code, 0)
        self.assertEqual(len(out['chats']), 60)
        times = [c['last_at'] for c in out['chats']]
        self.assertEqual(times, sorted(times, reverse=True))

    def test_junk_in_the_answer_is_skipped_not_trusted(self):
        self.core.items['people'] = [self.core.person(3, 'Ana\x07\n', '2026-11-20T09:14:05Z'), {'type': 'person'}, 'x',
                                     {'type': 'person', 'person': {'id': 'p4', 'display_name': 'Bad id'}},
                                     {'type': 'person', 'person': {'id': 8, 'display_name': ''}, 'networks': ['What sApp', 5]}]
        code, out, _, _ = self.run_text('gaggle-chats')
        self.assertEqual(code, 0)
        self.assertEqual([(c['id'], c['name'], c['networks']) for c in out['chats']], [('p3', 'Ana', ['whatsapp']), ('p8', 'Unnamed', [])])

    def test_a_core_that_is_not_running_is_refused_with_words(self):
        (self.gaggle / 'api.json').unlink()
        code, out, err, _ = self.run_text('gaggle-chats')
        self.assertEqual((code, out, err), (2, None, "Gaggle isn't running."))

    def test_an_address_nobody_listens_on_is_not_running_either(self):
        self.write_api(addr='127.0.0.1:1')
        code, _, err, printed = self.run_text('gaggle-chats')
        self.assertEqual((code, err), (2, "Gaggle isn't running."))
        self.assertNotIn(self.core.token, printed)

    def test_an_address_that_is_not_on_this_computer_is_refused_and_nothing_is_sent_to_it(self):
        for addr in ('192.168.1.5:47317', '0.0.0.0:47317', 'example.com:80', '10.0.0.2:1', '127.0.0.1', '[2001:db8::1]:80', 'localhost.evil.test:80',
                     'localhost:47317', 'LOCALHOST:47317'):
            self.write_api(addr=addr)
            code, out, err, printed = self.run_text('gaggle-chats')
            self.assertEqual(code, 2, addr)
            self.assertIn('not on this computer', err, addr)
            self.assertNotIn(self.core.token, printed)
        self.assertEqual(self.core.requests, [], 'no request ever left for a non-loopback address')

    def test_a_malformed_api_file_is_not_running(self):
        for text in ('', 'nope', '[]', '{"addr": "127.0.0.1:1"}', '{"token": "x"}'):
            (self.gaggle / 'api.json').write_text(text)
            self.assertEqual(self.run_helper('gaggle-chats')[0], 2, text)

    def test_the_cores_own_refusal_is_shown_without_the_token(self):
        self.write_api(token='wrong-token-value')
        code, _, err, printed = self.run_text('gaggle-chats')
        self.assertEqual((code, err), (2, 'unauthorized'))
        self.assertNotIn('wrong-token-value', printed)
        self.assertNotIn(self.core.token, printed)


class GaggleSendTests(SendBase):
    def test_a_photo_is_uploaded_then_sent_to_a_person_and_the_verdict_awaited(self):
        photo = self.png('a.png')
        code, out, err, printed = self.run_text('gaggle-send', 'p3', photo)
        self.assertEqual((code, err, out), (0, '', {'sent': 1, 'total': 1}))
        self.assertEqual([(u['filename'], u['mime'], u['body']) for u in self.core.uploads], [('a.png', 'image/png', photo.read_bytes())])
        (request,) = self.core.sends
        self.assertEqual(set(request), {'request_id', 'person_id', 'media_id'})
        self.assertEqual((request['person_id'], request['media_id']), (3, 41))
        self.assertRegex(request['request_id'], r'^[0-9a-f]{32}$')
        self.assertIn(('GET', '/v1/messages/101'), self.core.requests, 'it waited for the network')
        self.assertNotIn(self.core.token, printed)

    def test_a_chat_is_addressed_by_chat_id_and_the_text_goes_with_the_photo(self):
        code, out, _, _ = self.run_text('gaggle-send', 'c7', '--text', 'Look at this', self.png('a.png'))
        self.assertEqual(code, 0)
        (request,) = self.core.sends
        self.assertEqual((request['chat_id'], request['text'], 'person_id' in request), (7, 'Look at this', False))

    def test_a_caption_that_starts_with_a_dash_is_a_caption(self):
        for caption in ('-3 degrees', '--text', '-x', '--', '-'):
            self.core.sends.clear()
            code, out, err, _ = self.run_text('gaggle-send', 'p3', '--text', caption, self.png('a.png'))
            self.assertEqual((code, err), (0, ''), caption)
            self.assertEqual(self.core.sends[0]['text'], caption)

    def test_several_photos_go_one_by_one_and_the_text_only_with_the_first(self):
        photos = [self.png('a.png'), self.png('b.png'), self.png('c.png')]
        code, out, _, _ = self.run_text('gaggle-send', 'p3', '--text', 'Holiday', *photos)
        self.assertEqual((code, out), (0, {'sent': 3, 'total': 3}))
        self.assertEqual([s.get('text') for s in self.core.sends], ['Holiday', None, None])
        self.assertEqual([u['filename'] for u in self.core.uploads], ['a.png', 'b.png', 'c.png'])
        self.assertEqual([s['media_id'] for s in self.core.sends], [41, 42, 43])

    def test_a_failure_after_some_were_sent_says_how_many_and_why(self):
        self.core.refused = {1: 'WhatsApp is not connected'}
        photos = [self.png('a.png'), self.png('b.png'), self.png('c.png')]
        code, out, err, _ = self.run_text('gaggle-send', 'p3', *photos)
        self.assertEqual((code, out, err), (2, None, 'Sent 1 of 3. WhatsApp is not connected'))
        self.assertEqual(len(self.core.sends), 2, 'it stopped at the failure')

    def test_a_failure_of_the_only_photo_is_just_the_reason(self):
        self.core.refused = {0: 'The chat is blocked'}
        code, _, err, _ = self.run_text('gaggle-send', 'p3', self.png('a.png'))
        self.assertEqual((code, err), (2, 'The chat is blocked'))

    def test_a_refused_upload_is_the_cores_message(self):
        self.core.upload_error = 'That kind of file is not allowed'
        code, _, err, _ = self.run_text('gaggle-send', 'p3', self.png('a.png'))
        self.assertEqual((code, err), (2, 'That kind of file is not allowed'))
        self.assertEqual(self.core.sends, [])

    def test_a_core_that_is_not_running_sends_nothing_and_says_so(self):
        (self.gaggle / 'api.json').unlink()
        code, _, err, _ = self.run_text('gaggle-send', 'p3', self.png('a.png'))
        self.assertEqual((code, err), (2, "Gaggle isn't running."))

    def test_the_target_must_be_a_person_or_chat_id(self):
        photo = self.png('a.png')
        for target in ('x3', 'p', 'c', 'p-1', 'p1234567890123', 'p3;ls', 'P3', '3', '../p3', 'p3 ', ' p3', 'p٣'):
            code, out, err, _ = self.run_text('gaggle-send', target, photo)
            self.assertEqual((code, err), (2, 'That conversation is not known.'), repr(target))
        self.assertEqual(self.core.requests, [])
        self.assertEqual(self.run_helper('gaggle-send', 'p123456789012', photo)[0], 0, 'twelve digits are fine')

    def test_every_path_must_be_an_image_before_anything_is_sent(self):
        text = self.pics / 'note.txt'
        text.write_text('hello')
        code, _, err, _ = self.run_text('gaggle-send', 'p3', self.png('a.png'), text)
        self.assertEqual((code, err), (2, 'That is not an image.'))
        self.assertEqual(self.core.requests, [])
        self.assertEqual(self.run_helper('gaggle-send', 'p3', self.pics / 'gone.png')[0], 2)

    def test_jpeg_png_and_webp_go_as_they_are(self):
        jpeg, png = self.pics / 'p.jpg', self.png('q.png')
        Image.new('RGB', (30, 20), (10, 120, 200)).save(jpeg)
        webp = self.pics / 'w.webp'
        Image.new('RGB', (30, 20), (10, 120, 200)).save(webp)
        code, out, _, _ = self.run_text('gaggle-send', 'p3', jpeg, png, webp)
        self.assertEqual((code, out), (0, {'sent': 3, 'total': 3}))
        self.assertEqual([(u['filename'], u['mime'], u['body']) for u in self.core.uploads],
                         [('p.jpg', 'image/jpeg', jpeg.read_bytes()), ('q.png', 'image/png', png.read_bytes()),
                          ('w.webp', 'image/webp', webp.read_bytes())])

    def test_other_formats_are_converted_to_a_jpeg_in_a_private_folder_that_is_removed(self):
        tif = self.pics / 'scan.tif'
        Image.new('RGB', (20, 10), (200, 30, 30)).save(tif)
        bmp = self.pics / 'old.bmp'
        Image.new('RGB', (12, 8), (30, 200, 30)).save(bmp)
        code, out, err, _ = self.run_text('gaggle-send', 'p3', tif, bmp)
        self.assertEqual((code, err, out), (0, '', {'sent': 2, 'total': 2}))
        self.assertEqual([(u['filename'], u['mime']) for u in self.core.uploads], [('scan.jpg', 'image/jpeg'), ('old.jpg', 'image/jpeg')])
        for upload, size in zip(self.core.uploads, ((20, 10), (12, 8))):
            self.assertTrue(upload['body'].startswith(b'\xff\xd8\xff'))
            with Image.open(io.BytesIO(upload['body'])) as sent:
                self.assertEqual((sent.format, sent.size), ('JPEG', size))
        self.assertTrue(self.uploads_dir_is_clean(), 'the temporary JPEGs are gone')
        self.assertTrue(tif.exists() and bmp.exists(), 'the originals are untouched')

    def test_a_picture_with_transparency_is_flattened_onto_white_when_converted(self):
        tif = self.pics / 'clear.tif'
        Image.new('RGBA', (16, 16), (0, 0, 0, 0)).save(tif)
        code, _, _, _ = self.run_text('gaggle-send', 'p3', tif)
        self.assertEqual(code, 0)
        with Image.open(io.BytesIO(self.core.uploads[0]['body'])) as sent:
            self.assertGreater(min(sent.convert('RGB').getpixel((8, 8))), 240)

    def test_the_converted_folder_is_removed_when_the_send_fails_too(self):
        self.core.upload_error = 'No'
        tif = self.pics / 'scan.tif'
        Image.new('RGB', (20, 10)).save(tif)
        self.assertEqual(self.run_helper('gaggle-send', 'p3', tif)[0], 2)
        self.assertTrue(self.uploads_dir_is_clean())

    def test_an_animated_picture_is_refused_up_front_and_nothing_is_sent(self):
        gif = self.pics / 'moving.gif'
        frames = [Image.new('RGB', (8, 8), (40 * n, 0, 0)) for n in range(3)]
        frames[0].save(gif, save_all=True, append_images=frames[1:], duration=40, loop=0)
        code, _, err, _ = self.run_text('gaggle-send', 'p3', self.png('a.png'), gif)
        self.assertEqual((code, err), (2, "Animated pictures can't be sent to Gaggle yet."))
        self.assertEqual(self.core.requests, [], 'not even the still one before it went out')
        still = self.pics / 'still.gif'
        Image.new('RGB', (8, 8), (9, 9, 9)).save(still)
        self.assertEqual(self.run_helper('gaggle-send', 'p3', still)[0], 0, 'a one-frame GIF is a picture')
        self.assertEqual(self.core.uploads[0]['mime'], 'image/jpeg')

    def test_a_caption_that_is_too_long_or_too_many_photos_are_refused_first(self):
        photo = self.png('a.png')
        self.assertEqual(self.run_helper('gaggle-send', 'p3', '--text', 'x' * 4001, photo)[0], 2)
        self.assertEqual(self.run_helper('gaggle-send', 'p3', *([photo] * 31))[0], 2)
        self.assertEqual(self.core.requests, [])

    def test_a_name_with_brackets_or_quotes_is_uploaded_as_it_is(self):
        name = '[2024] "Trip".png'
        photo = self.png(name)
        self.assertEqual(self.run_helper('gaggle-send', 'p3', photo)[0], 0)
        self.assertEqual(self.core.uploads[0]['filename'], '[2024] Trip.png')

    # ---- a message the core still holds, a send that is not answered, the time limit

    def test_a_message_still_pending_at_the_end_of_the_wait_is_queued_not_failed(self):
        """The core keeps a pending message and sends it when the network answers, once (by request_id): reporting it as
        failed would make the person send it twice."""
        self.core.pending = {0}
        with mock.patch.object(gv, 'GAGGLE_WAIT', 0.5):
            code, out, err, _ = self.run_text('gaggle-send', 'p3', self.png('a.png'))
        self.assertEqual((code, err, out), (0, '', {'sent': 0, 'queued': 1, 'total': 1}))

    def test_some_sent_and_some_queued_are_counted_apart(self):
        self.core.pending = {1}
        with mock.patch.object(gv, 'GAGGLE_WAIT', 0.5):
            code, out, err, _ = self.run_text('gaggle-send', 'p3', *[self.png(n) for n in ('a.png', 'b.png', 'c.png')])
        self.assertEqual((code, err, out), (0, '', {'sent': 2, 'queued': 1, 'total': 3}))
        self.assertEqual(len(self.core.sends), 3, 'a queued message does not stop the next one')

    def test_a_failure_after_a_queued_message_says_it_is_still_on_its_way(self):
        self.core.pending = {0}
        self.core.refused = {1: 'WhatsApp is not connected'}
        with mock.patch.object(gv, 'GAGGLE_WAIT', 0.5):
            code, out, err, _ = self.run_text('gaggle-send', 'p3', self.png('a.png'), self.png('b.png'))
        self.assertEqual((code, out, err), (2, None, 'Sent 0 of 2. WhatsApp is not connected 1 is still on its way.'))

    def test_a_send_the_core_does_not_answer_is_asked_again_with_the_same_request_id(self):
        self.core.hang = 1
        with mock.patch.object(gv, 'GAGGLE_SEND_CALL', 0.4):
            code, out, err, _ = self.run_text('gaggle-send', 'p3', self.png('a.png'))
        self.assertEqual((code, err, out), (0, '', {'sent': 1, 'total': 1}))
        self.assertEqual(len(self.core.posts), 2)
        self.assertEqual(len(set(self.core.posts)), 1, 'the second ask is the same request')
        self.assertEqual(len(self.core.sends), 1, 'the core made one message')

    def test_a_send_never_answered_twice_may_or_may_not_have_gone_and_says_so(self):
        self.core.hang = 2
        with mock.patch.object(gv, 'GAGGLE_SEND_CALL', 0.4), mock.patch.object(gv, 'GAGGLE_RETRY_CALL', 0.4):
            code, out, err, _ = self.run_text('gaggle-send', 'p3', self.png('a.png'))
        self.assertEqual((code, out, err), (2, None, "Gaggle didn't confirm the send. Check the chat before sending again."))
        self.assertEqual(len(self.core.posts), 2, 'asked once more, not again')

    def test_after_some_went_an_unconfirmed_send_says_how_many(self):
        self.core.hang = 0
        photos = [self.png('a.png'), self.png('b.png')]
        original = gv.Gaggle.send
        calls = []

        def second_never_answers(api, request, deadline):
            calls.append(request['media_id'])
            if len(calls) == 2:
                raise gv.Refused(gv.UNCONFIRMED)
            return original(api, request, deadline)
        with mock.patch.object(gv.Gaggle, 'send', second_never_answers):
            code, _, err, _ = self.run_text('gaggle-send', 'p3', *photos)
        self.assertEqual((code, err), (2, "Sent 1 of 2. Gaggle didn't confirm the send. Check the chat before sending again."))

    def test_the_deadline_starts_before_converting_and_the_copies_are_removed(self):
        """A converter that hangs gets only the time left; then the send stops without sending, and cleans up."""
        import time
        tif = self.pics / 'scan.tif'
        Image.new('RGB', (20, 10)).save(tif)
        slow = self.tmp / 'slow-vips'
        slow.write_text('#!/bin/sh\nsleep 30\n')
        slow.chmod(0o755)
        started = time.monotonic()
        with mock.patch.object(gv, 'GAGGLE_SEND_LIMIT', 1.0), mock.patch.object(gv, 'VIPS', str(slow)):
            code, out, err, _ = self.run_text('gaggle-send', 'p3', tif)
        self.assertLess(time.monotonic() - started, 5)
        self.assertEqual((code, out, err), (2, None, 'It took too long, so it was stopped.'))
        self.assertEqual(self.core.requests, [], 'nothing was uploaded or sent')
        self.assertTrue(self.uploads_dir_is_clean())

    def test_the_helper_stops_well_inside_the_viewers_limit(self):
        self.assertLessEqual(gv.GAGGLE_SEND_LIMIT + gv.GAGGLE_RETRY_CALL + 5, 200, "the viewer's limit is 200 s")
        self.assertLess(gv.PHONE_SEND_TIMEOUT, 150, "the viewer's limit for the phone is 150 s")

    def test_sigterm_unwinds_and_removes_the_converted_copies(self):
        """The viewer stops a send that outlives its limit with SIGTERM: the temporary folder must not stay behind."""
        import signal
        import subprocess
        import sys
        import time
        tif = self.pics / 'scan.tif'
        Image.new('RGB', (20, 10)).save(tif)
        self.core.hang = 1                      # the send is taken and never answered: the helper is waiting
        env = dict(os.environ, HOME=str(self.home))
        child = subprocess.Popen([sys.executable, str(SCRIPT), 'helper', 'gaggle-send', 'p3', str(tif)], env=env,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL)
        self.addCleanup(lambda: child.poll() is None and child.kill())
        for _ in range(200):
            if self.core.posts:
                break
            time.sleep(0.05)
        self.assertTrue(self.core.posts, 'the helper never got to the send')
        self.assertFalse(self.uploads_dir_is_clean(), 'the converted copy exists while it waits')
        child.send_signal(signal.SIGTERM)
        child.wait(timeout=10)
        child.stdout.close()
        child.stderr.close()
        self.assertNotEqual(child.returncode, 0)
        self.assertTrue(self.uploads_dir_is_clean(), 'the folder under ~/.cache/goose-viewer was left behind')


class SendTargetsTests(SendBase):
    def test_everything_that_can_be_reached_is_said_so(self):
        self.home_stub('desktop-phone', PHONE_STUB)
        self.home_stub('mailgoose', RECORD_STUB)
        with mock.patch.dict(os.environ, {'PHONE_STATUS': PHONE_OK}):
            code, out, err = self.run_helper('send-targets')
        self.assertEqual((code, err), (0, ''))
        self.assertEqual(out, {'phone': {'name': 'Galaxy S22'}, 'gaggle': True, 'email': True})
        self.assertIn(['status', '--json'], self.tool_calls('desktop-phone'))
        self.assertIn(('GET', '/v1/status'), self.core.requests)

    def test_a_phone_must_be_paired_and_reachable_and_version_1(self):
        self.home_stub('desktop-phone', PHONE_STUB)
        for status in ({'version': 1, 'device': {'paired': True, 'reachable': False, 'name': 'S22'}},
                       {'version': 1, 'device': {'paired': False, 'reachable': True, 'name': 'S22'}},
                       {'version': 2, 'device': {'paired': True, 'reachable': True, 'name': 'S22'}},
                       {'version': 1, 'device': {'paired': 'yes', 'reachable': True}}, {'version': 1}, [], None):
            with mock.patch.dict(os.environ, {'PHONE_STATUS': json.dumps(status)}):
                self.assertIsNone(self.run_helper('send-targets')[1]['phone'], status)

    def test_a_phone_without_a_name_is_still_a_phone(self):
        self.home_stub('desktop-phone', PHONE_STUB)
        with mock.patch.dict(os.environ, {'PHONE_STATUS': json.dumps({'version': 1, 'device': {'paired': True, 'reachable': True}})}):
            self.assertEqual(self.run_helper('send-targets')[1]['phone'], {'name': ''})

    def test_nothing_installed_and_no_core_is_all_false(self):
        (self.gaggle / 'api.json').unlink()
        code, out, _ = self.run_helper('send-targets')
        self.assertEqual((code, out), (0, {'phone': None, 'gaggle': False, 'email': False}))

    def test_a_core_that_does_not_answer_is_not_running(self):
        self.write_api(addr='127.0.0.1:1')
        self.assertFalse(self.run_helper('send-targets')[1]['gaggle'])
        self.write_api(addr='192.168.1.5:47317')
        self.assertFalse(self.run_helper('send-targets')[1]['gaggle'])
        self.assertEqual(self.core.requests, [])

    def test_a_mailgoose_that_cannot_run_is_not_installed(self):
        self.home_stub('mailgoose', RECORD_STUB)
        (self.home / '.local/bin/mailgoose').chmod(0o644)
        self.assertFalse(self.run_helper('send-targets')[1]['email'])

    def test_the_answer_is_quick_whatever_is_slow(self):
        import time
        self.home_stub('desktop-phone', STUB_HEADER + 'import time\ntime.sleep(30)\n')
        started = time.monotonic()
        code, out, _ = self.run_helper('send-targets')
        self.assertEqual(code, 0)
        self.assertLess(time.monotonic() - started, 3.5)
        self.assertIsNone(out['phone'])


class PhoneSendTests(SendBase):
    def test_the_files_go_to_desktop_phone_send_in_one_call(self):
        self.home_stub('desktop-phone', PHONE_STUB)
        a, b = self.png('a.png'), self.png('b.png')
        code, out, err = self.run_helper('phone-send', a, b)
        self.assertEqual((code, err, out), (0, '', {'sent': 2}))
        self.assertEqual(self.tool_calls('desktop-phone'), [['send', str(a), str(b)]])

    def test_a_phone_that_is_not_connected_is_goose_shares_sentence(self):
        self.home_stub('desktop-phone', PHONE_STUB)
        with mock.patch.dict(os.environ, {'PHONE_EXIT': '3'}):
            code, out, err = self.run_helper('phone-send', self.png('a.png'))
        self.assertEqual((code, out, err), (2, None, "Your phone isn't connected. Open KDE Connect on the phone, then try again."))

    def test_any_other_failure_is_an_error(self):
        self.home_stub('desktop-phone', PHONE_STUB)
        with mock.patch.dict(os.environ, {'PHONE_EXIT': '1'}):
            code, _, err = self.run_helper('phone-send', self.png('a.png'))
        self.assertEqual((code, err), (1, 'KDE Connect did not take the files.'))

    def test_without_desktop_phone_it_says_sharing_is_not_set_up(self):
        code, _, err = self.run_helper('phone-send', self.png('a.png'))
        self.assertEqual((code, err), (2, 'Phone sharing is not set up on this computer.'))

    def test_a_path_that_is_not_an_image_is_refused_before_the_phone_is_asked(self):
        self.home_stub('desktop-phone', PHONE_STUB)
        text = self.pics / 'note.txt'
        text.write_text('x')
        self.assertEqual(self.run_helper('phone-send', self.png('a.png'), text)[0], 2)
        self.assertEqual(self.tool_calls('desktop-phone'), [])

    def test_a_phone_that_hangs_is_given_up_on(self):
        self.home_stub('desktop-phone', STUB_HEADER + 'import time\ntime.sleep(30)\n')
        with mock.patch.object(gv, 'PHONE_SEND_TIMEOUT', 0.5):
            code, _, err = self.run_helper('phone-send', self.png('a.png'))
        self.assertEqual((code, err), (1, "Your phone didn't confirm in time. The files may still arrive."))
        self.assertNotIn("Couldn't", err)


class EmailTests(SendBase):
    def test_mailgoose_is_started_detached_with_every_file_attached(self):
        self.home_stub('mailgoose', RECORD_STUB)
        a, b = self.png('a.png'), self.png('b.png')
        code, out, err = self.run_helper('email', a, b)
        self.assertEqual((code, err, out), (0, '', {'started': True}))
        self.wait_for_tool('uwsm')
        self.assertEqual(self.tool_calls('uwsm'), [['app', '--', str(self.home / '.local/bin/mailgoose'), 'gui', '--compose',
                                                    '--attach', str(a), '--attach', str(b)]])

    def test_without_mailgoose_it_says_so_and_starts_nothing(self):
        code, out, err = self.run_helper('email', self.png('a.png'))
        self.assertEqual((code, out, err), (2, None, "Mailgoose isn't installed."))
        self.assertEqual(self.tool_calls('uwsm'), [])

    def test_more_than_fifty_files_are_refused_and_nothing_is_started(self):
        """Mailgoose's MAX_ATTACHMENTS is 50: it would refuse after "Opening a new email" had been said."""
        self.home_stub('mailgoose', RECORD_STUB)
        photo = self.png('a.png')
        code, out, err = self.run_helper('email', *([photo] * 51))
        self.assertEqual((code, out, err), (2, None, 'A new email can take at most 50 files.'))
        import time
        time.sleep(0.3)
        self.assertEqual(self.tool_calls('uwsm'), [])
        self.assertEqual(self.run_helper('email', *([photo] * 50))[0], 0, 'fifty are fine')
        self.wait_for_tool('uwsm')
        self.assertEqual(len(self.tool_calls('uwsm')[0]), 5 + 2 * 50)

    def test_a_path_that_is_not_an_image_starts_nothing(self):
        self.home_stub('mailgoose', RECORD_STUB)
        self.assertEqual(self.run_helper('email', self.pics / 'gone.png')[0], 2)
        import time
        time.sleep(0.3)
        self.assertEqual(self.tool_calls('uwsm'), [])

    def test_a_file_named_like_an_option_is_passed_as_an_attachment_argument(self):
        self.home_stub('mailgoose', RECORD_STUB)
        odd = self.png('--help.png')
        self.assertEqual(self.run_helper('email', odd)[0], 0)
        self.wait_for_tool('uwsm')
        self.assertEqual(self.tool_calls('uwsm')[0][-2:], ['--attach', str(odd)])


class SendFilesTests(unittest.TestCase):
    def test_the_commands_are_known_helper_commands(self):
        for command in ('send-targets', 'gaggle-chats', 'gaggle-send', 'phone-send', 'email'):
            self.assertIn(command, gv.HELPER_COMMANDS)

    def test_the_send_code_starts_nothing_through_a_shell_and_prints_nothing(self):
        source = SCRIPT.read_text()
        section = source[source.index('send to (Messenger, the phone, an email)'):source.index('# ---------------------------------------------------------------- the resident')]
        self.assertNotIn('shell=True', section)
        self.assertNotIn('print(', section, 'the token is never printed or logged')


class OpenTests(Base):
    """goose-view FILE...: the resident running, not running, and never answering."""

    def setUp(self):
        super().setUp()
        self.ipc_calls = []
        self.started = []
        self.raised = []
        self.alive = False
        # The viewer is switched off in the product (VIEWER_ENABLED False) while the 2026-11-12 loop is unconfirmed on a
        # real screen; these tests are about the path that runs when it is on.
        patches = [mock.patch.object(gv, 'VIEWER_ENABLED', True),
                   mock.patch.object(gv, 'STARTUP_WAIT', 0.4),
                   mock.patch.object(gv, 'find_resident', lambda: 4242 if self.alive else None),
                   mock.patch.object(gv, 'ipc', self.fake_ipc),
                   mock.patch.object(gv, 'start_resident', self.fake_start),
                   mock.patch.object(gv, 'raise_window', lambda pid: self.raised.append(pid) or True)]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)
        self.listening = True

    def fake_ipc(self, pid, *args):
        self.ipc_calls.append((pid, args))
        if not self.listening:
            return None
        return 'target viewer\n  function open(json: string): void\n' if args == ('show',) else ''

    def fake_start(self):
        self.started.append(True)
        self.alive = True

    def swayimg_calls(self):
        import time
        time.sleep(0.3)
        return [c for c in self.calls() if c['tool'] == 'swayimg']

    def test_a_running_resident_gets_the_open_call(self):
        self.alive = True
        png = self.png()
        self.assertEqual(gv.main([str(png)]), 0)
        self.assertEqual(self.started, [])
        pid, args = self.ipc_calls[-1]
        self.assertEqual((pid, args[:3]), (4242, ('call', 'viewer', 'open')))
        self.assertEqual(json.loads(args[3]), {'paths': [str(png)], 'index': 0})
        self.assertEqual(self.raised, [4242])
        self.assertEqual(self.swayimg_calls(), [])

    def test_paths_are_made_absolute(self):
        self.alive = True
        png = self.png()
        previous = os.getcwd()
        os.chdir(self.pics)
        try:
            gv.main([png.name])
        finally:
            os.chdir(previous)
        self.assertEqual(json.loads(self.ipc_calls[-1][1][3])['paths'], [str(png)])

    def test_a_missing_resident_is_started_then_called(self):
        png = self.png()
        self.assertEqual(gv.main([str(png)]), 0)
        self.assertEqual(self.started, [True])
        self.assertEqual(self.ipc_calls[-1][1][:3], ('call', 'viewer', 'open'))
        self.assertEqual(self.swayimg_calls(), [])

    def test_a_resident_that_never_answers_falls_back_to_swayimg(self):
        self.listening = False
        a, b = self.png('a.png'), self.png('b.png')
        self.assertEqual(gv.main([str(a), str(b)]), 0)
        self.assertEqual(self.started, [True])
        self.assertEqual([c['argv'] for c in self.swayimg_calls()], [['--', str(a), str(b)]])
        self.assertEqual(self.raised, [])

    def test_a_viewer_start_that_fails_still_opens_swayimg(self):
        png = self.png()
        with mock.patch.object(gv, 'start_resident', side_effect=gv.Failed('no uwsm')):
            self.assertEqual(gv.main([str(png)]), 0)
        self.assertEqual(len(self.swayimg_calls()), 1)

    def test_a_resident_that_answered_never_gets_a_swayimg_beside_it(self):
        # The open call times out: the resident may have shown the window, so a second viewer would be a second window.
        self.alive = True
        png = self.png()
        real = self.fake_ipc

        def timing_out(pid, *args):
            if args[:3] == ('call', 'viewer', 'open'):
                self.ipc_calls.append((pid, args))
                raise gv.IpcTimeout()
            return real(pid, *args)
        err = io.StringIO()
        with mock.patch.object(gv, 'ipc', timing_out), contextlib.redirect_stderr(err):
            self.assertEqual(gv.main([str(png)]), 1)
        self.assertEqual(self.swayimg_calls(), [])
        self.assertEqual(self.raised, [])
        self.assertIn('not opening a second window', err.getvalue())

    def test_a_resident_that_accepted_is_never_followed_by_swayimg(self):
        self.alive = True
        png = self.png()
        self.assertEqual(gv.main([str(png)]), 0)
        self.assertEqual(self.swayimg_calls(), [])
        self.assertEqual(self.raised, [4242], 'raised once')

    def test_a_resident_that_refuses_the_request_falls_back_to_swayimg(self):
        self.alive = True
        png = self.png()
        real = self.fake_ipc
        with mock.patch.object(gv, 'ipc', lambda pid, *a: 'invalid\n' if a[:3] == ('call', 'viewer', 'open') else real(pid, *a)):
            self.assertEqual(gv.main([str(png)]), 0)
        self.assertEqual(len(self.swayimg_calls()), 1)
        self.assertEqual(self.raised, [])

    def test_a_helper_command_is_never_taken_for_a_file_to_open(self):
        # `goose-view list FILE --sort date` (what the viewer once ran, without the word helper) opened FILE, again and again.
        self.alive = True
        png = self.png()
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            for command in ('list', 'info', 'trash', 'rename', 'apps'):
                self.assertEqual(gv.main([command, str(png), '--sort', 'date']), 2, command)
        self.assertEqual(self.ipc_calls, [])
        self.assertEqual(self.swayimg_calls(), [])
        self.assertEqual(self.raised, [])
        self.assertIn('goose-view helper list', err.getvalue())

    def test_a_file_named_like_a_helper_command_still_opens(self):
        self.alive = True
        previous = os.getcwd()
        os.chdir(self.pics)
        try:
            Image.new('RGB', (4, 4)).save('list', format='PNG')
            self.assertEqual(gv.main(['list']), 0)
        finally:
            os.chdir(previous)
        self.assertEqual(json.loads(self.ipc_calls[-1][1][3])['paths'], [str(self.pics / 'list')])

    def test_nothing_to_open_is_an_error(self):
        self.assertEqual(gv.main([str(self.pics / 'missing.png')]), 1)
        self.assertEqual(self.ipc_calls, [])

    def test_no_files_asks_with_the_picker(self):
        self.alive = True
        png = self.png()
        with mock.patch.object(gv, 'choose_images', return_value=[str(png)]) as picker:
            self.assertEqual(gv.main([]), 0)
        picker.assert_called_once()
        self.assertEqual(json.loads(self.ipc_calls[-1][1][3])['paths'], [str(png)])
        with mock.patch.object(gv, 'choose_images', return_value=[]):
            self.assertEqual(gv.main([]), 0)


class ResidentLookupTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = self.tmp.name
        self.runtime = Path(self.home) / 'run'
        (self.runtime / 'goose-viewer').mkdir(parents=True)
        self.rows = {}
        self.owner = os.getuid()
        env = mock.patch.dict(os.environ, {'HOME': self.home, 'XDG_RUNTIME_DIR': str(self.runtime)})
        env.start()
        self.addCleanup(env.stop)
        real_read, real_stat = Path.read_bytes, os.stat

        def read_bytes(path):
            text = str(path)
            if text.startswith('/proc/') and text.endswith('/cmdline'):
                return '\0'.join(self.rows[text.split('/')[2]]).encode() + b'\0'
            return real_read(path)

        def stat(path, *a, **k):
            text = str(path)
            if text.startswith('/proc/'):
                if text.split('/')[2] not in self.rows:
                    raise FileNotFoundError(text)
                return types.SimpleNamespace(st_uid=self.owner)
            return real_stat(path, *a, **k)
        for patch in (mock.patch.object(gv.os, 'listdir', lambda path: list(self.rows)),
                      mock.patch.object(gv.os, 'stat', stat), mock.patch.object(Path, 'read_bytes', read_bytes)):
            patch.start()
            self.addCleanup(patch.stop)
        self.qml = self.home + '/.local/lib/goose-viewer/shell.qml'

    def write_pid(self, text):
        (self.runtime / 'goose-viewer' / 'viewer.pid').write_text(text)

    def test_the_resident_is_started_with_the_shell_file(self):
        calls = []
        with mock.patch.object(gv, 'detach', calls.append):
            gv.start_resident()
        self.assertEqual(calls, [[gv.UWSM, 'app', '--', gv.QUICKSHELL, '--no-duplicate', '--path', self.qml]])

    def test_the_viewer_is_found_by_its_path_not_a_neighbours(self):
        self.rows = {'101': ['quickshell', '--no-duplicate', '--path', self.home + '/.local/lib/goose-launcher/resident.qml'],
                     '102': ['/usr/bin/quickshell', '--no-duplicate', '--path', self.qml],
                     '103': ['python3', '--path', self.qml]}
        self.assertEqual(gv.find_resident(), 102)

    def test_the_older_folder_spellings_are_still_found(self):
        for spelling in (self.home + '/.local/lib/goose-viewer/', self.home + '/.local/lib/goose-viewer'):
            self.rows = {'102': ['/usr/bin/quickshell', '--no-duplicate', '--path', spelling]}
            self.assertEqual(gv.find_resident(), 102)

    def test_the_pid_file_comes_first(self):
        self.rows = {'200': ['/usr/bin/quickshell', '--no-duplicate', '--path', self.qml],
                     '300': ['/usr/bin/quickshell', '--no-duplicate', '--path', self.qml]}
        self.write_pid('300\nviewer\n')
        self.assertEqual(gv.find_resident(), 300)

    def test_a_pid_file_that_is_stale_or_wrong_falls_back_to_the_scan(self):
        self.rows = {'200': ['/usr/bin/quickshell', '--no-duplicate', '--path', self.qml],
                     '300': ['/usr/bin/python3', 'goose-viewer'],
                     '400': ['/usr/bin/quickshell', '--path', '/other/shell.qml']}
        for text in ('999\nviewer\n', '300\nviewer\n', '400\nviewer\n', '200\nnotify\n', '200\n', 'x\nviewer\n', ''):
            self.write_pid(text)
            self.assertEqual(gv.find_resident(), 200, text)

    def test_a_pid_of_another_user_is_not_trusted(self):
        self.rows = {'300': ['/usr/bin/quickshell', '--path', self.qml]}
        self.owner = os.getuid() + 1
        self.write_pid('300\nviewer\n')
        self.assertIsNone(gv.pid_from_file())
        self.assertIsNone(gv.find_resident())


class RaiseTests(unittest.TestCase):
    """goose-view focuses the viewer's own window and nothing else."""

    def hypr(self, clients, log):
        def run(argv, **kwargs):
            log.append(argv)
            if argv[1:3] == ['clients', '-j']:
                return types.SimpleNamespace(returncode=0, stdout=json.dumps(clients), stderr='')
            return types.SimpleNamespace(returncode=0, stdout='ok', stderr='')
        return mock.patch.object(gv.subprocess, 'run', run)

    def test_only_the_viewer_window_is_focused(self):
        log = []
        clients = [{'class': 'firefox', 'mapped': True, 'address': '0xaaa', 'pid': 1},
                   {'class': 'goose-viewer', 'mapped': False, 'address': '0xbbb', 'pid': 7},
                   {'class': 'goose-viewer', 'initialClass': 'goose-viewer', 'mapped': True, 'address': '0xccc', 'pid': 7}]
        with self.hypr(clients, log):
            self.assertTrue(gv.raise_window(7))
        dispatches = [c for c in log if c[1] == 'dispatch']
        self.assertEqual(dispatches, [[gv.HYPRCTL, 'dispatch', 'hl.dsp.focus({window="address:0xccc"})']])

    def test_a_window_that_has_the_focus_is_not_focused_again(self):
        # Every focus dispatch makes Hyprland warp the pointer to the window's centre.
        log = []
        clients = [{'class': 'goose-viewer', 'mapped': True, 'address': '0xccc', 'pid': 7, 'focusHistoryID': 0}]
        with self.hypr(clients, log):
            self.assertTrue(gv.raise_window(7))
        self.assertEqual([c for c in log if c[1] == 'dispatch'], [])

    def test_a_window_without_the_focus_is_focused_once(self):
        log = []
        clients = [{'class': 'goose-viewer', 'mapped': True, 'address': '0xccc', 'pid': 7, 'focusHistoryID': 2}]
        with self.hypr(clients, log):
            self.assertTrue(gv.raise_window(7))
        self.assertEqual(len([c for c in log if c[1] == 'dispatch']), 1)

    def test_a_window_that_never_maps_is_not_waited_for_forever(self):
        log = []
        with self.hypr([{'class': 'firefox', 'mapped': True, 'address': '0xaaa'}], log), \
                mock.patch.object(gv, 'RAISE_WAIT', 0.3):
            self.assertFalse(gv.raise_window(7))
        self.assertEqual([c for c in log if c[1] == 'dispatch'], [])

    def test_a_bad_address_is_never_dispatched(self):
        log = []
        with self.hypr([{'class': 'goose-viewer', 'mapped': True, 'address': '0x1"}); evil()'}], log), \
                mock.patch.object(gv, 'RAISE_WAIT', 0.2):
            self.assertFalse(gv.raise_window(7))
        self.assertEqual([c for c in log if c[1] == 'dispatch'], [])


class FileTests(unittest.TestCase):
    def test_the_desktop_file_has_keywords_and_is_not_the_default(self):
        parser = configparser.RawConfigParser(strict=False, interpolation=None)
        parser.optionxform = str
        parser.read_string(DESKTOP.read_text())
        entry = parser['Desktop Entry']
        self.assertTrue([w for w in entry['Keywords'].split(';') if w.strip()])
        self.assertEqual(entry['Name'], 'Viewer')
        self.assertEqual(entry['StartupWMClass'], 'goose-viewer')
        self.assertIn('%F', entry['Exec'])
        for mime in ('image/png', 'image/jpeg', 'image/gif', 'image/webp', 'image/svg+xml', 'image/avif', 'image/jxl'):
            self.assertIn(mime, entry['MimeType'].split(';'))
        # The owner made the viewer the default image app on 2026-11-12; every type it is the default for must be
        # one its entry declares, and the formats it does not read stay with swayimg.
        defaults = (ROOT / 'home/.config/mimeapps.list').read_text()
        declared = set(entry['MimeType'].split(';'))
        mine = [line.split('=', 1)[0] for line in defaults.splitlines() if line.endswith('=goose-viewer.desktop')]
        self.assertIn('image/png', mine)
        self.assertTrue(set(mine) <= declared, set(mine) - declared)
        self.assertIn('image/x-exr=swayimg.desktop', defaults)

    def test_the_overlay_and_the_catalogue_know_the_viewer(self):
        overlay = json.loads((ROOT / 'home/.local/share/xhr1s-desktop/app-keywords.json').read_text())
        self.assertIn('photos', overlay['apps']['goose-viewer.desktop'])
        catalogue = json.loads((ROOT / 'home/.local/share/xhr1s-desktop/commands.json').read_text())
        entry = next(item for item in catalogue['commands'] if item['id'] == 'images.open')
        self.assertEqual(entry['argv'], ['/home/xhr1s/.local/bin/goose-view'])
        self.assertTrue(entry['keywords'])

    def test_the_launcher_may_run_it(self):
        loader = importlib.machinery.SourceFileLoader('dc_for_goose_view', str(ROOT / 'home/.local/bin/desktop-commands'))
        spec = importlib.util.spec_from_loader(loader.name, loader)
        module = importlib.util.module_from_spec(spec)
        loader.exec_module(module)
        self.assertIn('/home/xhr1s/.local/bin/goose-view', module.ALLOWED_EXECUTABLES)

    def test_the_session_starts_the_resident(self):
        lua = (ROOT / 'home/.config/hypr/hyprland.lua').read_text()
        self.assertIn('uwsm app -- /usr/bin/quickshell --no-duplicate --path /home/xhr1s/.local/lib/goose-viewer/shell.qml"', lua)

    def test_no_shell_anywhere(self):
        source = SCRIPT.read_text()
        self.assertNotIn('shell=True', source)
        self.assertNotIn('os.system', source)


if __name__ == '__main__':
    unittest.main()
