"""The GoOSe-Lucide removable-media icons and the fill-only symbolic twins.

Eject and the drive and media names used to fall back to app-window and read as a plain square in
Thunar's side pane. GTK 3 also paints every *-symbolic.svg with `fill: <fg> !important`, which
turned the stroke-only Lucide glyphs into blobs and invisible lines; the theme now links every
-symbolic name to an outline built by icons-source/symbolic_outline.py.

Nothing here touches the live theme, a display or a bus. The theme is built into a temporary copy of
the kit, and the GTK 3 lookups run in a subprocess with no display, a throwaway HOME and an
unreachable session bus.

    python3 -m unittest tests.test_goose_icons -v
"""
import base64
import hashlib
import importlib.util
import json
import math
import os
import re
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ElementTree

ROOT = Path(__file__).resolve().parents[1]
KIT = ROOT / 'home/.local/lib/goose-style'
SOURCE = KIT / 'icons-source'
BEFORE = json.loads((ROOT / 'tests/fixtures/removable_media_before.json').read_text())

EJECT = ('media-eject', 'player-eject', 'player_eject', 'nemo-eject', 'udiskie-eject', 'notification-device-eject')
EJECT_UPSTREAM_SHA256 = '7b67923dfde5e397e712a4f567376a0ceaae5332277356b60dbc917d16ea8515'


def _main_map(commit='12f72f3'):
    """lucide-map.json of main before the glyph round, or '' when that commit is not in this checkout."""
    git = shutil.which('git')
    if git is None:
        return ''
    shown = subprocess.run([git, '-C', str(ROOT), 'show', commit + ':home/.local/lib/goose-style/lucide-map.json'],
                           capture_output=True, text=True)
    return shown.stdout if shown.returncode == 0 else ''


BEFORE_MAIN_MAP = _main_map()


# What this change set. Every other identifier keeps its earlier target.
MAPPED = {
    'media-removable': 'usb', 'drive-harddisk-usb': 'hard-drive', 'media-flash': 'hard-drive', 'media-optical': 'disc',
    'drive-removable-media-usb': 'usb', 'drive-removable-media-usb-pendrive': 'usb',
    'drive-removable-media-pendrive': 'usb'}
CHANGED = set(EJECT) | set(MAPPED)
CHANGED |= {name + '-symbolic' for name in CHANGED}
_spec = importlib.util.spec_from_file_location('build_map', SOURCE / 'build_map.py')
build_map = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(build_map)
CHANGED |= set(build_map.ui_pins(set(BEFORE['resolve']) | set(BEFORE['resolve_in_file_manager'])))
# The names GTK 3/4 widgets and libadwaita draw from the theme (spin buttons, selection ticks, the GTK 3
# spinner, password peek, overflow menus, check and radio marks, lock state). Each must show its own glyph.
WIDGET_GLYPHS = {
    'list-remove': 'minus', 'object-select': 'check', 'emblem-ok': 'check', 'process-working': 'loader-circle',
    'view-reveal': 'eye', 'view-conceal': 'eye-off', 'view-more': 'ellipsis-vertical',
    'view-more-horizontal': 'ellipsis', 'checkbox-checked': 'check', 'checkbox-mixed': 'minus',
    'radio-checked': 'circle-dot', 'radio-mixed': 'minus', 'changes-prevent': 'lock-keyhole',
    'value-increase': 'plus', 'value-decrease': 'minus'}
# The 2026-10-17 glyph round: names that showed app-window, archive or a wrong arrow because their Lucide glyph
# was not pinned. Each base name pins itself and its -symbolic, -rtl, -symbolic-rtl and -rtl-symbolic forms, but
# only where the identifier already exists. NEW_GLYPH_RTL lists the bases whose right-to-left forms point the other way.
NEW_GLYPHS = {
    'starred': 'star', 'non-starred': 'star', 'semi-starred': 'star-half',
    'call-start': 'phone', 'call-stop': 'phone-off', 'call-incoming': 'phone-incoming',
    'call-outgoing': 'phone-outgoing', 'call-missed': 'phone-missed',
    'changes-allow': 'lock-open', 'channel-insecure': 'lock-open',
    'bookmark-new': 'bookmark-plus', 'bookmark-new-list': 'bookmark-plus', 'bookmark_add': 'bookmark-plus',
    'bookmarks_list_add': 'bookmark-plus', 'stock_add-bookmark': 'bookmark-plus',
    'bookmarks': 'bookmark', 'bookmark-edit': 'bookmark', 'bookmark-remove': 'bookmark',
    'bookmark-toolbar': 'bookmark', 'bookmarks-bookmarked': 'bookmark', 'bookmarks-organize': 'bookmark',
    'ephy-bookmarks': 'bookmark',
    'face-smile': 'face-slightly-smiling', 'emoji-recent': 'clock', 'emoji-people': 'face-slightly-smiling',
    'emoji-body': 'hand', 'emoji-nature': 'leaf', 'emoji-food': 'apple', 'emoji-travel': 'plane',
    'emoji-activities': 'trophy', 'emoji-objects': 'lightbulb', 'emoji-symbols': 'heart', 'emoji-flags': 'flag',
    'format-text-bold': 'bold', 'format-text-italic': 'italic', 'format-text-underline': 'underline',
    'format-text-strikethrough': 'strikethrough',
    'format-justify-left': 'text-align-start', 'format-justify-center': 'text-align-center',
    'format-justify-right': 'text-align-end', 'format-justify-fill': 'text-align-justify',
    'format-indent-more': 'list-indent-increase', 'format-indent-less': 'list-indent-decrease',
    'media-playlist-shuffle': 'shuffle', 'media-playlist-repeat-song': 'repeat-1',
    'media-seek-forward': 'fast-forward', 'media-seek-backward': 'rewind',
    'media-skip-forward': 'skip-forward', 'media-skip-backward': 'skip-back',
    'go-top': 'arrow-up-to-line', 'go-bottom': 'arrow-down-to-line',
    'go-first': 'arrow-left-to-line', 'go-last': 'arrow-right-to-line',
    'view-sort-ascending': 'arrow-up-narrow-wide', 'view-sort-descending': 'arrow-down-wide-narrow',
    'sidebar-show': 'panel-left',
    'weather-few-clouds': 'cloud-sun', 'weather-overcast': 'cloud', 'weather-showers': 'cloud-rain',
    'weather-showers-scattered': 'cloud-rain', 'weather-snow': 'cloud-snow', 'weather-storm': 'cloud-lightning',
    'weather-fog': 'cloud-fog', 'object-rotate-right': 'rotate-cw',
    'object-flip-horizontal': 'square-split-horizontal', 'object-flip-vertical': 'square-split-vertical',
    'airplane-mode': 'plane', 'tools-check-spelling': 'spell-check', 'input-mouse': 'mouse',
    'input-touchpad': 'touchpad'}
NEW_GLYPH_RTL = {
    'media-seek-forward': 'rewind', 'media-seek-backward': 'fast-forward', 'media-skip-forward': 'skip-back',
    'media-skip-backward': 'skip-forward', 'go-first': 'arrow-right-to-line', 'go-last': 'arrow-left-to-line',
    'sidebar-show': 'panel-right'}
NEW_VARIANTS = ('', '-symbolic', '-rtl', '-symbolic-rtl', '-rtl-symbolic')
RTL_VARIANTS = ('-rtl', '-symbolic-rtl', '-rtl-symbolic')
# Lucide 1.48.0 (commit f53e5bf) has no flip glyph, no align-* / indent-increase (they are text-align-* and
# list-indent-*) and no smile (it is face-slightly-smiling, already pinned). The 51 SVGs added to the kit:
NEW_CANONICAL = (
    'apple', 'arrow-down-to-line', 'arrow-down-wide-narrow', 'arrow-left-to-line', 'arrow-right-to-line',
    'arrow-up-narrow-wide', 'arrow-up-to-line', 'bold', 'bookmark', 'bookmark-plus', 'cloud', 'cloud-fog',
    'cloud-lightning', 'cloud-rain', 'cloud-snow', 'cloud-sun', 'fast-forward', 'flag', 'hand', 'italic', 'leaf',
    'list-indent-decrease', 'list-indent-increase', 'lock-open', 'mouse', 'panel-left', 'phone', 'phone-incoming',
    'phone-missed', 'phone-off', 'phone-outgoing', 'plane', 'repeat-1', 'rewind', 'rotate-cw', 'shuffle',
    'skip-back', 'skip-forward', 'spell-check', 'square-split-horizontal', 'square-split-vertical', 'star',
    'star-half', 'strikethrough', 'text-align-center', 'text-align-end', 'text-align-justify', 'text-align-start',
    'touchpad', 'trophy', 'underline')


def new_glyph_pins(names):
    """{identifier: glyph} for every identifier in `names` that this round pins (written out here, not via build_map)."""
    pinned = {}
    for base, glyph in NEW_GLYPHS.items():
        for suffix in NEW_VARIANTS:
            if base + suffix in names:
                pinned[base + suffix] = glyph
    for base, glyph in NEW_GLYPH_RTL.items():
        for suffix in RTL_VARIANTS:
            if base + suffix in names:
                pinned[base + suffix] = glyph
    return pinned


CHANGED |= set(new_glyph_pins(set(BEFORE['resolve']) | set(BEFORE['resolve_in_file_manager'])))
# A new canonical name resolves to itself, and so does its -symbolic form (phone-symbolic was app-window).
CHANGED |= set(NEW_CANONICAL) | {name + '-symbolic' for name in NEW_CANONICAL}
GTK_NAMES = ('media-eject', 'media-eject-symbolic', 'media-removable', 'media-flash', 'media-optical',
             'drive-harddisk-usb', 'starred-symbolic', 'call-start', 'emoji-nature-symbolic', 'format-text-bold-symbolic',
             'go-first-symbolic-rtl', 'object-flip-vertical-symbolic', 'weather-storm', 'input-touchpad-symbolic')
# The symbolic names Thunar, GTK and the portal ask for; each must survive GTK 3's fill recolouring.
SYMBOLIC_NAMES = (
    'media-eject', 'list-add', 'list-remove', 'window-close', 'pan-down', 'pan-end', 'pan-up', 'object-select',
    'folder', 'folder-open', 'user-home', 'user-trash', 'user-desktop', 'drive-harddisk', 'drive-harddisk-usb',
    'drive-removable-media', 'media-removable', 'media-optical', 'media-flash', 'edit-find', 'edit-clear',
    'go-previous', 'go-next', 'go-up', 'view-list', 'view-grid', 'dialog-information', 'dialog-warning',
    'dialog-error', 'document-open', 'open-menu', 'window-maximize', 'window-minimize', 'view-refresh',
    'emblem-ok', 'process-stop', 'media-playback-pause', 'process-working', 'view-reveal', 'view-conceal',
    'view-more', 'view-more-horizontal', 'checkbox-checked', 'checkbox-mixed', 'radio-checked', 'radio-mixed',
    'changes-prevent', 'value-increase', 'value-decrease', 'avatar-default', 'window-restore', 'view-pin', 'application-exit', 'content-loading',
    'network-wireless-signal-good', 'battery-level-100', 'microphone-sensitivity-muted')
# Every base name of the glyph round that has a -symbolic form joins the GTK 3 load_symbolic proof.
_MAP_ALIASES = json.loads((KIT / 'lucide-map.json').read_text())['aliases']
SYMBOLIC_NAMES += tuple(sorted(base for base in NEW_GLYPHS if base + '-symbolic' in _MAP_ALIASES))
# GTK 3 and 4 paint a file as symbolic when its name ends in one of these; the theme must link all of them to an outline.
SYMBOLIC_SUFFIXES = ('-symbolic', '-symbolic-rtl', '-symbolic-ltr')
FOREGROUNDS = ('#EEEAE4', '#2E3436')
# Mask comparison bounds. Both renders come from librsvg at 96 px (4 px per glyph unit). The measured
# worst IoU over the whole set is about 0.99 (tiny dots, where the two renderers anti-alias differently);
# 0.98 keeps real geometry errors out. Outside a 1 px band around the stroke render's edge nothing may
# differ by more than 0.25 of full alpha, so a hole, blob or shifted line fails even when its area is small.
MASK_PX = 96
MIN_IOU = 0.98
MAX_OUTSIDE_BAND_DIFF = 0.25
# The GTK 3 check renders at 48 px (2 px per glyph unit), where anti-aliasing differences weigh twice as
# much on thin details: the measured worst is 0.979 (goose-folder-desktop). A blob or a vanished line
# scores far below 0.9, so 0.97 still separates them cleanly.
MIN_GTK_IOU = 0.97
OPAQUE_RATIO = (0.9, 1.1)


def load_outliner():
    spec = importlib.util.spec_from_file_location('symbolic_outline', SOURCE / 'symbolic_outline.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def rsvg_alpha(data, px=MASK_PX):
    """The alpha plane of an SVG, rendered square by librsvg at px by px, as rows of floats 0..1."""
    import gi
    gi.require_version('Rsvg', '2.0')
    from gi.repository import Rsvg
    text = re.sub(r'(<svg[^>]*?) width="[^"]*"\s+height="[^"]*"', r'\1 width="%d" height="%d"' % (px, px),
                  data.decode(), count=1)
    pixbuf = Rsvg.Handle.new_from_data(text.encode()).get_pixbuf()
    assert (pixbuf.get_width(), pixbuf.get_height()) == (px, px), 'the render is not %d px' % px
    pixels, stride, channels = pixbuf.get_pixels(), pixbuf.get_rowstride(), pixbuf.get_n_channels()
    return [[pixels[y * stride + x * channels + 3] / 255 for x in range(px)] for y in range(px)]


def compare_masks(reference, candidate):
    """(IoU, largest alpha difference outside a 1 px band around the reference's edges)."""
    size = len(reference)
    inter = union = 0.0
    outside = 0.0
    for y in range(size):
        for x in range(size):
            a, b = reference[y][x], candidate[y][x]
            inter += min(a, b)
            union += max(a, b)
            difference = abs(a - b)
            if difference > outside:
                window = [reference[j][i] for j in range(max(0, y - 1), min(size, y + 2))
                          for i in range(max(0, x - 1), min(size, x + 2))]
                if max(window) - min(window) <= 0.02:
                    outside = difference
    return (inter / union if union else 1.0), outside


def load_resolver(path):
    spec = importlib.util.spec_from_file_location('lucide_' + path.parent.name.replace('.', '_'), path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Outline(unittest.TestCase):
    """symbolic_outline: a stroke with round caps and joins becomes one fill-only path of the same shape."""

    @classmethod
    def setUpClass(cls):
        cls.so = load_outliner()
        try:
            rsvg_alpha(b'<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4" viewBox="0 0 4 4"/>', 4)
            cls.render = True
        except (ImportError, ValueError):
            cls.render = False

    def svg(self, body, attributes='fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"'):
        return ('<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" %s>%s</svg>'
                % (attributes, body)).encode()

    def same_shape(self, body, **kwargs):
        if not self.render:
            self.skipTest('needs the Rsvg typelib')
        source = self.svg(body, **kwargs)
        outline = self.so.outline_svg(source, 'probe')
        iou, outside = compare_masks(rsvg_alpha(source.replace(b'currentColor', b'#EEEAE4')), rsvg_alpha(outline))
        self.assertGreaterEqual(iou, MIN_IOU, body)
        self.assertLessEqual(outside, MAX_OUTSIDE_BAND_DIFF, body)
        return outline.decode()

    def test_the_output_is_one_fill_only_path_with_the_source_viewbox(self):
        text = self.so.outline_svg(self.svg('<path d="M4 4h16v16"/>'), 'probe', 'icons/lucide/probe.svg').decode()
        root = ElementTree.fromstring(text)
        self.assertEqual((root.get('viewBox'), root.get('fill'), root.get('stroke')), ('0 0 24 24', '#EEEAE4', None))
        paths = [node for node in root.iter() if node.tag.endswith('path')]
        self.assertEqual(len(paths), 1)
        self.assertNotIn(' stroke', text.replace('stroke glyph', ''))
        self.assertIn('icons/lucide/probe.svg', text)
        self.assertNotRegex(paths[0].get('d'), r'\d\.\d{4}')  # three decimals at most

    def test_paths_with_every_command_flatten_to_the_stroke_shape(self):
        for body in ('<path d="M4 4h16v16H4z"/>', '<path d="M3 20c4-12 14-12 18 0"/>', '<path d="M3 12c3 0 4-6 8-6s6 6 10 6"/>',
                     '<path d="M3 18q9-14 18 0t-18 0"/>', '<path d="M12 4a8 8 0 1 0 .01 0"/>',
                     '<path d="m4 12 a8 4 30 0 1 16 0 a8 4 30 0 1-16 0z"/>', '<path d="M5 19a7 7 0 0 1 14 0"/>',
                     '<path d="M20 8A8 8 0 018 20"/>', '<path d="M4 12H20M12 4V20l6 -6"/>'):
            with self.subTest(body):
                self.same_shape(body)

    def test_a_zero_length_segment_is_a_dot_and_a_closed_triangle_keeps_its_hole(self):
        outline = self.same_shape('<path d="M12 12h.01"/><path d="M6 6v0"/><path d="M4 18 L12 6 L20 18 Z"/>')
        self.assertIn('A1 1 0 0 0', outline)

    def test_circles_and_rects_are_exact_annuli(self):
        outline = self.same_shape('<circle cx="12" cy="12" r="8"/><rect x="9" y="9" width="6" height="6" rx="1"/>'
                                  '<rect x="2" y="2" width="20" height="20" rx="4" ry="4"/>')
        self.assertIn('A9 9 0 1 0', outline)  # outer circle radius r + w/2
        self.assertIn('A7 7 0 1 1', outline)  # reversed inner contour radius r - w/2
        # A ring thinner than the stroke has no hole and a corner radius max(r - w/2, 0) of 0.
        self.same_shape('<circle cx="12" cy="12" r="0.5"/><rect x="10" y="10" width="2" height="2" rx="0.5"/>')

    def test_lines_polylines_polygons_and_ellipses(self):
        self.same_shape('<line x1="4" y1="4" x2="20" y2="9"/><polyline points="4 20 12 12 20 20"/>'
                        '<polygon points="12 2 15 8 9 8"/><ellipse cx="12" cy="16" rx="8" ry="4"/>')

    def test_transforms_and_groups_scale_the_stroke_width(self):
        self.same_shape('<g transform="translate(2 1)"><path d="M0 0h10" transform="rotate(30 5 0)"/></g>'
                        '<path d="M4 40h40v-40" transform="scale(0.5)" stroke-width="4"/>'
                        '<path d="M2 2l10 10" transform="matrix(0 1 -1 0 24 0)"/>'
                        '<rect x="8" y="8" width="16" height="16" transform="rotate(45 12 12) scale(0.5)" stroke-width="4"/>')

    def test_a_shape_with_a_fill_keeps_it_as_its_own_path(self):
        outline = self.same_shape('<circle cx="12" cy="12" r="5" fill="currentColor"/>')
        self.assertEqual(outline.count('<path'), 2)
        self.same_shape('<path d="M4 4h16v16z" fill="currentColor" stroke-width="0"/>')

    def test_what_cannot_be_outlined_exactly_fails_naming_the_glyph(self):
        round_caps = 'fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"'
        cases = {
            'butt caps': ('<path d="M4 4h16"/>', 'fill="none" stroke="currentColor" stroke-linejoin="round"'),
            'miter joins': ('<path d="M4 4h16v16"/>', 'fill="none" stroke="currentColor" stroke-linecap="round"'),
            'square caps': ('<path d="M4 4h16" stroke-linecap="square"/>', round_caps),
            'dashes': ('<path d="M4 4h16" stroke-dasharray="2 2"/>', round_caps),
            'a marker': ('<path d="M4 4h16" marker-end="url(#m)"/>', round_caps),
            'a mask': ('<path d="M4 4h16" mask="url(#m)"/>', round_caps),
            'a clip path': ('<path d="M4 4h16" clip-path="url(#c)"/>', round_caps),
            'text': ('<text x="2" y="2">a</text>', round_caps),
            'use': ('<use href="#a"/>', round_caps),
            'a style': ('<path d="M4 4h16" style="stroke-width:3"/>', round_caps),
            'a filter': ('<path d="M4 4h16" filter="url(#f)"/>', round_caps),
            'opacity': ('<path d="M4 4h16" opacity=".5"/>', round_caps),
            'a gradient stroke': ('<path d="M4 4h16" stroke="url(#g)"/>', round_caps),
            'a nested svg': ('<svg><path d="M4 4h16"/></svg>', round_caps),
            'a defs block': ('<defs><path id="a" d="M0 0"/></defs>', round_caps),
            'a non-uniform scale': ('<path d="M4 4h16" transform="scale(1 2)"/>', round_caps),
            'a skew': ('<path d="M4 4h16" transform="skewX(20)"/>', round_caps),
            'unequal corner radii': ('<rect x="2" y="2" width="10" height="10" rx="1" ry="3"/>', round_caps),
            'a bad path command': ('<path d="M4 4X16"/>', round_caps),
            'bad arc flags': ('<path d="M4 4a2 2 0 2 1 4 4"/>', round_caps),
            'a unit': ('<circle cx="4px" cy="4" r="2"/>', round_caps),
            'nothing to draw': ('<path d="M4 4"/>', round_caps)}
        for label, (body, attributes) in cases.items():
            with self.subTest(label):
                with self.assertRaisesRegex(self.so.OutlineError, r'^glyph-x: ') as caught:
                    self.so.outline_svg(self.svg(body, attributes), 'glyph-x')
                self.assertIn('glyph-x', str(caught.exception))

    def test_the_flattening_tolerance_is_at_most_a_fiftieth_of_a_unit(self):
        self.assertLessEqual(self.so.TOLERANCE, 0.02)
        # A quarter circle drawn as a cubic with a loose tolerance is visibly coarser than at the default.
        source = self.svg('<path d="M4 12C4 7.6 7.6 4 12 4"/>')
        coarse = self.so.outline_svg(source, 'probe', tolerance=1.5).decode().count('M')
        fine = self.so.outline_svg(source, 'probe').decode().count('M')
        self.assertGreater(fine, coarse)


MAPPED_KEYS = set(MAPPED) | {name + '-symbolic' for name in MAPPED}


class Kit(unittest.TestCase):
    """The committed maps, resolver and the adapted SVG."""

    @classmethod
    def setUpClass(cls):
        cls.lucide = load_resolver(KIT / 'lucide.py')
        cls.mapping = json.loads((KIT / 'lucide-map.json').read_text())
        cls.app_icons = json.loads((SOURCE / 'app-icons.json').read_text())

    def test_the_eject_names_and_their_symbolic_forms_resolve_to_the_arcticons_outline(self):
        for name in EJECT:
            for key in (name, name + '-symbolic'):
                with self.subTest(key):
                    self.assertEqual(self.lucide.resolve(key), 'goose-eject')
        for key in ('media-eject-symbolic',):
            self.assertEqual(self.lucide.resolve(key, 'thunar', ['FileManager']), 'goose-eject')

    def test_eject_is_a_specific_pin_not_a_generic_alias_that_defers_to_context(self):
        generic = set(self.mapping['generic_aliases'])
        for name in EJECT + ('media-eject-symbolic',):
            self.assertNotIn(name, generic)
            for categories in ([], ['FileManager'], ['AudioVideo'], 'Utility;System'):
                self.assertEqual(self.lucide.resolve(name, '', categories), 'goose-eject')
                self.assertEqual(self.lucide.resolve(name, 'thunar', categories), 'goose-eject')

    def test_drives_and_media_use_the_pinned_lucide_glyphs(self):
        canonical = set(self.mapping['canonical'])
        for name, glyph in MAPPED.items():
            self.assertIn(glyph, canonical, 'already pinned: no upstream glyph is added')
            for key in (name, name + '-symbolic'):
                with self.subTest(key):
                    self.assertEqual(self.lucide.resolve(key), glyph)
                    self.assertNotIn(key, self.mapping['generic_aliases'])
        self.assertEqual(self.mapping['contexts']['drive-harddisk-usb'], 'devices')
        self.assertEqual(self.mapping['contexts']['drive-removable-media-pendrive'], 'devices')

    def test_disks_use_hard_drive_sticks_use_usb_and_memory_stick_is_avoided(self):
        # The user suggested Lucide's hard-drive for disks; memory-stick reads as RAM, not a card.
        for name in ('drive-harddisk', 'drive-harddisk-usb', 'drive-harddisk-system', 'drive-harddisk-solidstate-symbolic',
                     'drive-multidisk', 'media-flash'):
            self.assertEqual(self.lucide.resolve(name), 'hard-drive', name)
        for name in ('media-removable', 'drive-removable-media-usb', 'drive-removable-media-usb-pendrive',
                     'drive-removable-media-pendrive-symbolic', 'gnome-dev-removable-usb'):
            self.assertEqual(self.lucide.resolve(name), 'usb', name)
        self.assertEqual(self.lucide.resolve('media-optical'), 'disc')
        self.assertNotIn('memory-stick', set(self.mapping['aliases'].values()))
        for table in (self.mapping['apps'], self.mapping['categories']):
            self.assertNotIn('memory-stick', set(table.values()))

    def test_only_the_intended_map_entries_differ_from_main(self):
        git = shutil.which('git')
        if git is None:
            self.skipTest('needs git')
        shown = subprocess.run([git, '-C', str(ROOT), 'show', 'efe4d25:home/.local/lib/goose-style/lucide-map.json'],
                               capture_output=True, text=True)
        if shown.returncode:
            self.skipTest('main (efe4d25) is not in this checkout')
        before = json.loads(shown.stdout)
        self.assertEqual(sorted(before), sorted(self.mapping))
        for table in ('apps', 'categories', 'category_order', 'app_patterns'):
            self.assertEqual(self.mapping[table], before[table], table)
        self.assertEqual([name for name in self.mapping['canonical'] if name not in NEW_CANONICAL], before['canonical'])
        moved = {key: (before['aliases'].get(key), self.mapping['aliases'].get(key))
                 for key in set(before['aliases']) | set(self.mapping['aliases'])
                 if before['aliases'].get(key) != self.mapping['aliases'].get(key)}
        for key in NEW_CANONICAL:  # a name that became canonical leaves the alias table and resolves to itself
            moved.pop(key, None)
        pinned = build_map.ui_pins(self.mapping['aliases'])
        # Names the GTK pins moved are checked on their own below; the rest is the removable-media set.
        ui_moved = {key: moved.pop(key) for key in list(moved) if key in pinned and key not in MAPPED_KEYS}
        self.assertEqual(moved, {
            'drive-harddisk-usb': (None, 'hard-drive'),
            'drive-removable-media-pendrive': (None, 'usb'),
            'drive-removable-media-pendrive-symbolic': ('hard-drive', 'usb'),
            'drive-removable-media-usb': ('hard-drive', 'usb'),
            'drive-removable-media-usb-symbolic': ('hard-drive', 'usb'),
            'drive-removable-media-usb-pendrive': ('hard-drive', 'usb'),
            'drive-removable-media-usb-pendrive-symbolic': ('hard-drive', 'usb'),
            'media-flash': ('app-window', 'hard-drive'), 'media-flash-symbolic': ('app-window', 'hard-drive'),
            'media-optical': ('app-window', 'disc'), 'media-optical-symbolic': ('app-window', 'disc'),
            'media-removable': ('app-window', 'usb'), 'media-removable-symbolic': ('app-window', 'usb')})
        self.assertEqual({key: value for key, value in self.mapping['contexts'].items() if before['contexts'].get(key) != value},
                         {'drive-harddisk-usb': 'devices', 'drive-removable-media-pendrive': 'devices'})
        self.check_ui_moves(before, ui_moved, pinned)
        removed = set(before['generic_aliases']) - set(self.mapping['generic_aliases']) - set(pinned) - set(NEW_CANONICAL)
        self.assertEqual(removed,
                         {'media-eject', 'media-eject-symbolic', 'media-flash', 'media-flash-symbolic', 'media-optical',
                          'media-optical-symbolic', 'media-removable', 'media-removable-symbolic', 'nemo-eject',
                          'player-eject', 'player_eject'})
        self.assertEqual(set(self.mapping['generic_aliases']) - set(before['generic_aliases']), set())

    def check_ui_moves(self, before, ui_moved, pinned):
        canonical = set(self.mapping['canonical'])
        # Only names that were the placeholder or plainly the wrong glyph move, and only onto glyphs that were
        # already pinned. Names that already showed a right glyph do not move.
        wrong = {'app-window', 'message-circle', 'battery', 'calendar', 'monitor', 'bell', 'mic', 'archive',
                 'bluetooth', 'file', 'battery-low', 'shield-check', 'file-text', 'x', 'circle-alert',
                 'arrow-left', 'arrow-right'}
        for key, (old, new) in ui_moved.items():
            with self.subTest(key):
                self.assertIn(old, wrong)
                self.assertIn(new, canonical)
                self.assertEqual(new, pinned[key])
        # Pins never create a name, and never leave a pinned name deferring to app context.
        self.assertTrue(set(pinned) <= set(before['aliases']))
        self.assertFalse(set(pinned) & set(self.mapping['generic_aliases']))
        for key in set(pinned) - set(ui_moved):
            if key not in MAPPED_KEYS:
                self.assertEqual(before['aliases'][key], pinned[key], key)

    def test_widget_standard_names_show_their_own_glyph(self):
        canonical = set(self.mapping['canonical'])
        for name, glyph in WIDGET_GLYPHS.items():
            self.assertIn(glyph, canonical, 'already pinned: no upstream glyph is added')
            for key in (name, name + '-symbolic'):
                if key in self.mapping['aliases']:
                    with self.subTest(key):
                        self.assertEqual(self.lucide.resolve(key), glyph)
                        self.assertNotIn(key, self.mapping['generic_aliases'])
            self.assertEqual(self.lucide.resolve(name + '-symbolic'), glyph, name)

    def test_pin_families_and_pairs_agree(self):
        for name, glyph in {
                'network-wireless-signal-good': 'wifi', 'network-wireless-secure-signal-none': 'wifi',
                'network-cellular-signal-weak-symbolic': 'signal', 'battery-level-100-symbolic': 'battery-full',
                'battery-level-100-charged-symbolic': 'battery-full', 'battery-level-50-symbolic': 'battery-medium',
                'battery-level-10-symbolic': 'battery-low', 'gtk-go-back-ltr': 'arrow-left',
                'gtk-go-back-rtl': 'arrow-right', 'gtk-ok': 'check', 'gtk-dialog-warning': 'triangle-alert',
                'avatar-default': 'user-round', 'application-exit': 'log-out'}.items():
            with self.subTest(name):
                self.assertEqual(self.lucide.resolve(name), glyph)
        # Used to be archive or app-window; the glyph round pinned their glyphs.
        for name, glyph in {'starred': 'star', 'call-start': 'phone', 'media-playlist-shuffle': 'shuffle',
                            'changes-allow': 'lock-open', 'go-top': 'arrow-up-to-line',
                            'format-text-bold': 'bold'}.items():
            with self.subTest(name):
                self.assertEqual(self.lucide.resolve(name), glyph)

    def test_the_glyph_round_pins_every_listed_name_and_its_variants_to_a_pinned_glyph(self):
        canonical = set(self.mapping['canonical'])
        aliases = self.mapping['aliases']
        expected = new_glyph_pins(set(aliases))
        self.assertGreater(len(expected), 130)
        for base in NEW_GLYPHS:
            self.assertTrue([base + suffix for suffix in NEW_VARIANTS if base + suffix in aliases], base + ' has no identifier')
        for name, glyph in expected.items():
            with self.subTest(name):
                self.assertIn(glyph, canonical)
                self.assertEqual(aliases[name], glyph)
                self.assertEqual(self.lucide.resolve(name), glyph)
                self.assertEqual(self.lucide.resolve(name, 'thunar', ['FileManager']), glyph)
                self.assertNotIn(name, self.mapping['generic_aliases'])
        # build_map.py (what a map refresh runs) agrees with the table written out here.
        self.assertEqual(build_map.ui_pins(set(aliases)) | expected, build_map.ui_pins(set(aliases)))
        self.assertEqual({name: glyph for name, glyph in build_map.ui_pins(set(aliases)).items() if name in expected}, expected)
        # Spot checks of the requested mapping, including the right-to-left twins and what stays alone.
        for name, glyph in {'go-first-symbolic': 'arrow-left-to-line', 'go-first-symbolic-rtl': 'arrow-right-to-line',
                            'media-skip-forward-symbolic-rtl': 'skip-back', 'media-seek-forward-rtl-symbolic': 'rewind',
                            'sidebar-show-symbolic': 'panel-left', 'sidebar-show-rtl-symbolic': 'panel-right',
                            'format-indent-more-symbolic-rtl': 'list-indent-increase',
                            'semi-starred-rtl': 'star-half', 'weather-clear': 'sun', 'weather-clear-night-symbolic': 'moon',
                            'open-menu': 'ellipsis', 'open-menu-symbolic': 'ellipsis',
                            'bookmark-new-symbolic': 'bookmark-plus', 'bookmark-edit': 'bookmark',
                            'emoji-recent-symbolic': 'clock', 'emoji-objects-symbolic': 'lightbulb',
                            'emoji-symbols-symbolic': 'heart', 'emoji-people-symbolic': 'face-slightly-smiling'}.items():
            with self.subTest(name):
                self.assertEqual(self.lucide.resolve(name), glyph)
        for name in ('user-available', 'user-away', 'user-busy', 'user-offline', 'user-available-symbolic',
                     'bookmark-missing', 'folder-bookmark', 'user-bookmarks', 'keditbookmarks'):
            with self.subTest(name):
                self.assertNotIn(name, expected)
                if BEFORE_MAIN_MAP:
                    self.assertEqual(aliases.get(name), json.loads(BEFORE_MAIN_MAP)['aliases'].get(name))

    def test_the_new_glyphs_are_the_pinned_upstream_files_listed_in_the_manifest(self):
        manifest = json.loads((SOURCE / 'manifest.json').read_text())
        self.assertEqual(manifest['commit'], 'f53e5bfff0f909f3f451933538744330650d3ce0')
        self.assertEqual(manifest['icon_count'], len(manifest['names']))
        self.assertEqual(len(NEW_CANONICAL), 51)
        for name in NEW_CANONICAL:
            path = KIT / 'icons/lucide' / (name + '.svg')
            with self.subTest(name):
                self.assertIn(name, manifest['names'])
                self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), manifest['sha256']['icons/lucide/' + name + '.svg'])
                node = ElementTree.fromstring(path.read_bytes())
                self.assertEqual((node.get('stroke'), node.get('stroke-linecap'), node.get('stroke-linejoin'),
                                  node.get('viewBox')), ('currentColor', 'round', 'round', '0 0 24 24'))
        if BEFORE_MAIN_MAP:
            before = json.loads(BEFORE_MAIN_MAP)
            self.assertEqual(sorted(set(manifest['names']) - set(before['canonical'])), sorted(NEW_CANONICAL))
            self.assertEqual(set(before['canonical']) - set(manifest['names']), set())

    def test_only_the_glyph_round_entries_differ_from_main_12f72f3(self):
        if not BEFORE_MAIN_MAP:
            self.skipTest('main (12f72f3) is not in this checkout')
        before = json.loads(BEFORE_MAIN_MAP)
        self.assertEqual(sorted(before), sorted(self.mapping))
        for table in ('apps', 'categories', 'category_order', 'app_patterns', 'contexts', 'commit', 'tag', 'schema_version'):
            self.assertEqual(self.mapping[table], before[table], table)
        expected = new_glyph_pins(set(before['aliases']))
        moved = {key: self.mapping['aliases'].get(key) for key in set(before['aliases']) | set(self.mapping['aliases'])
                 if before['aliases'].get(key) != self.mapping['aliases'].get(key)}
        # A name that became canonical leaves the alias table (build_map.py pops it); it resolves to itself now.
        became_canonical = {key for key in NEW_CANONICAL if key in before['aliases']}
        self.assertEqual(became_canonical, {'bookmark', 'flag', 'hand', 'phone', 'touchpad'})
        self.assertEqual({key for key, value in moved.items() if value is None}, became_canonical)
        for key in became_canonical:
            self.assertEqual(self.lucide.resolve(key), key)
            moved.pop(key)
        # Names that already had the right glyph are in `expected` but did not move (weather-clear and the like).
        self.assertEqual(moved, {key: glyph for key, glyph in expected.items() if before['aliases'][key] != glyph})
        # What they used to be: the placeholder, the Papirus rule that matched "star"/"start" as an archive, or the arrows.
        self.assertEqual({before['aliases'][key] for key in moved}, {'app-window', 'archive', 'arrow-left', 'arrow-right'})
        self.assertEqual(set(self.mapping['generic_aliases']),
                         set(before['generic_aliases']) - set(moved) - became_canonical)

    def test_every_other_identifier_resolves_exactly_as_before(self):
        for name, target in BEFORE['resolve'].items():
            if name in CHANGED:
                continue
            with self.subTest(name):
                self.assertEqual(self.lucide.resolve(name), target)
        for name, target in BEFORE['resolve_in_file_manager'].items():
            if name in CHANGED:
                continue
            with self.subTest(name):
                self.assertEqual(self.lucide.resolve(name, 'thunar', ['FileManager']), target)
        # Neighbours that look related and must not move.
        for name, target in {
                'drive-harddisk': 'hard-drive', 'drive-removable-media': 'hard-drive',
                'drive-removable-media-symbolic': 'hard-drive', 'drive-harddisk-solidstate-symbolic': 'hard-drive',
                'drive-optical': 'hard-drive', 'media-flash-memory-stick': 'app-window',
                'media-optical-dvd': 'app-window', 'media-floppy': 'app-window',
                'gnome-dev-removable-usb': 'usb', 'gnome-dev-harddisk-usb': 'hard-drive', 'udiskie-mount': 'hard-drive',
                'media-playback-start': 'play', 'user-trash': 'trash', 'folder-home': 'goose-folder-home'}.items():
            with self.subTest(name):
                self.assertEqual(self.lucide.resolve(name), target)

    def test_the_javascript_resolver_agrees(self):
        node = shutil.which('node')
        if node is None:
            self.skipTest('needs node')
        script = ("const fs=require('fs'),vm=require('vm');const c={};vm.createContext(c);"
                  "vm.runInContext(fs.readFileSync(process.argv[1],'utf8').replace('.pragma library',''),c);"
                  "const names=JSON.parse(process.argv[2]);"
                  "console.log(JSON.stringify(names.map(n=>c.resolve(n,'',[],'app-window'))));")
        names = sorted(CHANGED | set(new_glyph_pins(set(self.mapping['aliases']))) | {'drive-harddisk', 'drive-removable-media', 'media-flash-memory-stick',
                                  'media-optical-dvd', 'media-playback-start', 'folder-home'})
        out = subprocess.run([node, '-e', script, str(KIT / 'LucideIcons.js'), json.dumps(names)],
                             capture_output=True, text=True, check=True, timeout=60).stdout
        self.assertEqual(json.loads(out), [self.lucide.resolve(name) for name in names])

    def test_the_eject_svg_is_the_pinned_arcticons_outline_adapted_like_the_other_marks(self):
        spec = self.app_icons['icons']['goose-eject']
        svg = KIT / spec['path']
        self.assertEqual(spec['path'], 'icons/arcticons/goose-eject.svg')
        self.assertEqual(spec['license'], 'CC-BY-SA-4.0')
        self.assertEqual(hashlib.sha256(svg.read_bytes()).hexdigest(), spec['sha256'])
        text = svg.read_text()
        node = ElementTree.fromstring(text)
        self.assertEqual((node.get('viewBox'), node.get('fill'), node.get('stroke'), node.get('stroke-width')),
                         ('0 0 24 24', 'none', 'currentColor', '2'))
        self.assertEqual((node.get('stroke-linecap'), node.get('stroke-linejoin')), ('round', 'round'))
        paths = [child for child in node if child.tag.endswith('path')]
        self.assertEqual(len(paths), 2)
        for path in paths:  # 4 units at scale 0.5 display as 2
            self.assertEqual((path.get('transform'), path.get('stroke-width')), ('scale(0.5)', '4'))
        self.assertTrue(paths[0].get('d').startswith('M40.2474,34.8252c'))
        self.assertEqual(paths[1].get('d'), 'M7.5071,42.5h32.9077')
        commit = '8866512cc4edbc2650a6478c6264d88db778fe8d'
        self.assertIn(f'{commit}/icons/black/emoji_eject_symbol.svg', text)
        self.assertIn('CC BY-SA 4.0', text)
        self.assertIn('scaled from 48 to 24 units', text)
        # The notice pins the same source and hash, and its own hash is pinned too.
        notice = (KIT / 'icons/arcticons/NOTICE.md').read_text()
        row = next(line for line in notice.splitlines() if line.startswith('| `goose-eject.svg`'))
        self.assertIn(f'{commit}/icons/black/emoji_eject_symbol.svg', row)
        self.assertIn(EJECT_UPSTREAM_SHA256, row)
        self.assertEqual(hashlib.sha256((KIT / 'icons/arcticons/NOTICE.md').read_bytes()).hexdigest(),
                         self.app_icons['notice']['sha256'])
        self.assertEqual(sorted(name for name, target in self.app_icons['aliases'].items() if target == 'goose-eject'),
                         sorted(EJECT + ('media-eject-symbolic',)))

    def test_the_readme_records_the_glyph_round(self):
        text = (SOURCE / 'README.md').read_text()
        self.assertIn('2026-10-17 glyph round', text)
        for needle in ('f53e5bf', 'text-align-start', 'list-indent-increase', 'square-split-horizontal', 'face-slightly-smiling',
                       'open-menu', 'user-available', 'UI_PINS_RTL', 'every other identifier resolves exactly as before'):
            self.assertIn(needle, text)

    def test_the_readme_records_the_change(self):
        text = (SOURCE / 'README.md').read_text()
        self.assertIn('2026-10-17 removable-media round', text)
        for needle in ('goose-eject', 'media-removable', 'memory-stick', 'every other identifier resolves exactly as before'):
            self.assertIn(needle, text)

    def test_the_gaggle_mark_is_goose_own_art_and_only_its_exact_app_ids_use_it(self):
        spec = self.app_icons['icons']['gaggle']
        self.assertEqual((spec['path'], spec['license']), ('icons/goose/gaggle.svg', 'LicenseRef-GoOSe'))
        self.assertEqual(hashlib.sha256((KIT / spec['path']).read_bytes()).hexdigest(), spec['sha256'])
        self.assertEqual(self.lucide.resolve('gaggle'), 'gaggle')
        self.assertEqual(self.lucide.resolve('', 'gaggle', ['Network', 'InstantMessaging']), 'gaggle')
        # The desktop entry id loses its .desktop suffix, so the Tauri identifier maps through local.gaggle.
        self.assertEqual(self.lucide.resolve('', 'local.gaggle.desktop'), 'gaggle')
        self.assertEqual(self.lucide.resolve('', 'local.gaggle.desktop', ['Network', 'InstantMessaging']), 'gaggle')
        self.assertNotIn('chat', self.app_icons['apps'])
        # Other messaging apps keep their earlier targets.
        self.assertEqual(self.lucide.resolve('whatsapp'), 'whatsapp')
        self.assertEqual(self.lucide.resolve('', 'telegram', ['InstantMessaging']), 'message-circle')
        self.assertEqual(self.lucide.resolve('', 'unmapped-messenger', ['Network', 'InstantMessaging']), 'globe')


class BuiltTheme(unittest.TestCase):
    """Build the theme from a temporary copy of the kit, never into the live theme."""

    @classmethod
    def setUpClass(cls):
        cls.tmp = Path(tempfile.mkdtemp(prefix='goose-icons-test-'))
        cls.addClassCleanup(shutil.rmtree, cls.tmp, True)
        copy = cls.tmp / 'home/.local/lib/goose-style'
        copy.mkdir(parents=True)
        for name in ('icons', 'icons-source'):
            shutil.copytree(KIT / name, copy / name)
        for name in ('lucide-map.json', 'lucide.py', 'LucideIcons.js', 'GooseIconData.js'):
            shutil.copy2(KIT / name, copy / name)
        cls.copy = copy
        cls.search = cls.tmp / 'built'
        cls.theme = cls.search / 'GoOSe-Lucide'
        cls.build = subprocess.run([sys.executable, '-I', str(copy / 'icons-source/rebuild.py'), '--theme', str(cls.theme)],
                                 capture_output=True, text=True, timeout=300)

    def test_the_build_succeeds_and_the_generated_files_are_current(self):
        self.assertEqual(self.build.returncode, 0, self.build.stderr)
        for name in ('lucide.py', 'LucideIcons.js', 'GooseIconData.js'):
            self.assertEqual((self.copy / name).read_bytes(), (KIT / name).read_bytes(),
                             name + ' in the repository is stale: run icons-source/rebuild.py')
        check = subprocess.run([sys.executable, '-I', str(self.copy / 'icons-source/rebuild.py'),
                                '--theme', str(self.theme), '--check'], capture_output=True, text=True, timeout=300)
        self.assertEqual(check.returncode, 0, check.stderr)

    def target(self, context, name):
        path = self.theme / 'scalable' / context / (name + '.svg')
        self.assertTrue(path.is_symlink(), path)
        # Regular names link to the stroke glyph, -symbolic names to the fill-only outline.
        directory = 'symbolic' if name.endswith(SYMBOLIC_SUFFIXES) else 'apps'
        self.assertEqual(Path(os.readlink(path)).parent.name, 'symbolic' if directory == 'symbolic' else
                         ('apps' if context != 'apps' else ''), path)
        self.assertEqual(path.resolve().parent, (self.theme / 'scalable' / directory).resolve())
        return Path(os.readlink(path)).name, path.resolve()

    def test_the_theme_links_point_at_the_new_files(self):
        expected = {
            'actions': {name: 'goose-eject.svg' for name in (
                'media-eject', 'media-eject-symbolic', 'player-eject', 'player_eject', 'nemo-eject', 'udiskie-eject',
                'player-eject-symbolic', 'player_eject-symbolic', 'nemo-eject-symbolic', 'udiskie-eject-symbolic')},
            'status': {'notification-device-eject': 'goose-eject.svg',
                       'notification-device-eject-symbolic': 'goose-eject.svg'},
            'devices': {'media-removable': 'usb.svg', 'media-removable-symbolic': 'usb.svg',
                        'drive-removable-media-usb': 'usb.svg', 'drive-removable-media-usb-symbolic': 'usb.svg',
                        'drive-removable-media-usb-pendrive': 'usb.svg',
                        'drive-removable-media-usb-pendrive-symbolic': 'usb.svg',
                        'drive-removable-media-pendrive': 'usb.svg', 'drive-removable-media-pendrive-symbolic': 'usb.svg',
                        'drive-harddisk-usb': 'hard-drive.svg', 'drive-harddisk-usb-symbolic': 'hard-drive.svg',
                        'media-flash': 'hard-drive.svg', 'media-flash-symbolic': 'hard-drive.svg',
                        'media-optical': 'disc.svg', 'media-optical-symbolic': 'disc.svg'}}
        for context, names in expected.items():
            for name, filename in names.items():
                with self.subTest(name):
                    link, resolved = self.target(context, name)
                    self.assertEqual(link, filename)
                    directory = 'symbolic' if name.endswith(SYMBOLIC_SUFFIXES) else 'apps'
                    self.assertEqual(resolved, (self.theme / 'scalable' / directory / filename).resolve())
        self.assertIn(b'#EEEAE4', (self.theme / 'scalable/apps/goose-eject.svg').read_bytes())
        self.assertNotIn(b'currentColor', (self.theme / 'scalable/apps/goose-eject.svg').read_bytes())
        self.assertIn('emoji_eject_symbol.svg', (self.theme / 'NOTICE-Arcticons.md').read_text())

    def test_the_glyph_round_links_point_at_the_right_files_and_rtl_symbolic_names_at_outlines(self):
        aliases = json.loads((KIT / 'lucide-map.json').read_text())['aliases']
        contexts = json.loads((KIT / 'lucide-map.json').read_text())['contexts']
        canonical = set(json.loads((KIT / 'lucide-map.json').read_text())['canonical'])
        checked = 0
        for name, glyph in new_glyph_pins(set(aliases)).items():
            with self.subTest(name):
                link, resolved = self.target(contexts.get(name, 'apps'), name)
                self.assertEqual(link, glyph + '.svg')
                directory = 'symbolic' if name.endswith(SYMBOLIC_SUFFIXES) else 'apps'
                self.assertEqual(resolved, (self.theme / 'scalable' / directory / (glyph + '.svg')).resolve())
                checked += 1
        self.assertGreater(checked, 130)
        # Nothing ending in -symbolic-rtl or -symbolic-ltr is a stroke link, whatever it was before this round.
        for path in (self.theme / 'scalable').glob('*/*-symbolic-[rl]tl.svg'):
            self.assertEqual(path.resolve().parent.name, 'symbolic', path)
        self.assertFalse(list((self.theme / 'scalable').glob('*/*-symbolic-rtl-symbolic.svg')))
        self.assertIn('arrow-right-to-line', canonical)

    def test_unrelated_links_are_unchanged(self):
        for context, name, filename in (('devices', 'drive-harddisk', 'hard-drive.svg'),
                                        ('devices', 'drive-removable-media', 'hard-drive.svg'),
                                        ('devices', 'media-flash-memory-stick', 'app-window.svg'),
                                        ('devices', 'media-optical-dvd', 'app-window.svg'),
                                        ('actions', 'udiskie-mount', 'hard-drive.svg')):
            with self.subTest(name):
                self.assertEqual(self.target(context, name)[0], filename)

    def test_gtk_resolves_the_names_to_the_new_files(self):
        probe = (
            "import sys\n"
            "import gi\n"
            "gi.require_version('Gtk', '3.0')\n"
            "from gi.repository import Gtk\n"
            "theme = Gtk.IconTheme.new()\n"
            "theme.set_search_path([sys.argv[1]])\n"
            "theme.set_custom_theme('GoOSe-Lucide')\n"
            "for name in sys.argv[2:]:\n"
            "    info = theme.lookup_icon(name, 24, 0)\n"
            "    print(name + '\\t' + (info.get_filename() if info else ''))\n")
        if subprocess.run([sys.executable, '-I', '-c', 'import gi; gi.require_version("Gtk", "3.0")'],
                          capture_output=True).returncode:
            self.skipTest('needs PyGObject with GTK 3')
        home = self.tmp / 'home-gtk'
        home.mkdir()
        # No display variables, no session bus: this can open nothing and talk to nothing.
        env = {'PATH': '/usr/bin:/bin', 'HOME': str(home), 'XDG_RUNTIME_DIR': str(home),
               'DBUS_SESSION_BUS_ADDRESS': 'unix:path=' + str(home / 'no-bus'),
               'GSETTINGS_BACKEND': 'memory', 'NO_AT_BRIDGE': '1'}
        out = subprocess.run([sys.executable, '-I', '-c', probe, str(self.search), *GTK_NAMES],
                             capture_output=True, text=True, env=env, timeout=60)
        self.assertEqual(out.returncode, 0, out.stderr)
        found = dict(line.split('\t') for line in out.stdout.splitlines())
        want = {'media-eject': 'apps/goose-eject.svg', 'media-eject-symbolic': 'symbolic/goose-eject.svg',
                'media-removable': 'apps/usb.svg', 'media-flash': 'apps/hard-drive.svg', 'media-optical': 'apps/disc.svg',
                'drive-harddisk-usb': 'apps/hard-drive.svg', 'starred-symbolic': 'symbolic/star.svg',
                'call-start': 'apps/phone.svg', 'emoji-nature-symbolic': 'symbolic/leaf.svg',
                'format-text-bold-symbolic': 'symbolic/bold.svg', 'go-first-symbolic-rtl': 'symbolic/arrow-right-to-line.svg',
                'object-flip-vertical-symbolic': 'symbolic/square-split-vertical.svg',
                'weather-storm': 'apps/cloud-lightning.svg', 'input-touchpad-symbolic': 'symbolic/touchpad.svg'}
        for name, filename in want.items():
            with self.subTest(name):
                self.assertTrue(found[name].startswith(str(self.theme)), found[name])
                self.assertEqual(Path(found[name]).resolve(), (self.theme / 'scalable' / filename).resolve())

    def test_the_symbolic_directory_is_outside_the_theme_index_and_holds_one_outline_per_glyph(self):
        index = (self.theme / 'index.theme').read_text()
        self.assertNotIn('symbolic', index)
        canonical = sorted(path.stem for path in (self.theme / 'scalable/apps').glob('*.svg') if not path.is_symlink())
        self.assertGreater(len(canonical), 200)
        self.assertEqual(sorted(path.stem for path in (self.theme / 'scalable/symbolic').glob('*.svg')), canonical)
        for name in canonical:
            text = (self.theme / 'scalable/symbolic' / (name + '.svg')).read_text()
            root = ElementTree.fromstring(text)
            with self.subTest(name):
                self.assertEqual((root.get('viewBox'), root.get('fill')), ('0 0 24 24', '#EEEAE4'))
                for node in root.iter():
                    self.assertIn(node.tag.rpartition('}')[2], ('svg', 'path'))
                    self.assertIsNone(node.get('stroke'))
                    self.assertIsNone(node.get('transform'))
                self.assertNotIn('currentColor', text)
        # Every -symbolic link in the tree reaches an outline and no regular link does.
        for link in (self.theme / 'scalable').glob('*/*.svg'):
            if link.parent.name == 'symbolic':
                continue
            self.assertTrue(link.is_symlink() or link.parent.name == 'apps', link)
            resolved = link.resolve()
            self.assertEqual(resolved.parent.name, 'symbolic' if link.stem.endswith(SYMBOLIC_SUFFIXES) else 'apps', link)

    def test_every_outline_matches_its_stroke_source(self):
        try:
            rsvg_alpha(b'<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4" viewBox="0 0 4 4"/>', 4)
        except (ImportError, ValueError):
            self.skipTest('needs the Rsvg typelib')
        results = []
        for outline in sorted((self.theme / 'scalable/symbolic').glob('*.svg')):
            stroke = self.theme / 'scalable/apps' / outline.name
            iou, outside = compare_masks(rsvg_alpha(stroke.read_bytes()), rsvg_alpha(outline.read_bytes()))
            results.append((iou, outside, outline.stem))
        self.assertGreater(len(results), 200)
        worst = sorted(results)[:5]
        sys.stderr.write('\nworst five outlines (IoU, largest difference outside the edge band): '
                         + '; '.join('%s %.4f %.2f' % (name, iou, outside) for iou, outside, name in worst) + '\n')
        for iou, outside, name in results:
            with self.subTest(name):
                self.assertGreaterEqual(iou, MIN_IOU)
                self.assertLessEqual(outside, MAX_OUTSIDE_BAND_DIFF)

    def test_the_mask_bounds_reject_a_filled_blob_and_a_vanished_line(self):
        try:
            rsvg_alpha(b'<svg xmlns="http://www.w3.org/2000/svg" width="4" height="4" viewBox="0 0 4 4"/>', 4)
        except (ImportError, ValueError):
            self.skipTest('needs the Rsvg typelib')
        # What GTK 3 does to the stroke files: fill every closed shape, drop nothing else.
        for name in ('hard-drive', 'goose-eject', 'plus'):
            stroke = (self.theme / 'scalable/apps' / (name + '.svg')).read_bytes()
            outline = rsvg_alpha((self.theme / 'scalable/symbolic' / (name + '.svg')).read_bytes())
            blob = rsvg_alpha(stroke.replace(b'fill="none"', b'fill="#EEEAE4"'))
            reference = rsvg_alpha(stroke)
            with self.subTest(name):
                self.assertGreaterEqual(compare_masks(reference, outline)[0], MIN_IOU)
                if name != 'plus':  # an open shape has nothing to fill
                    iou, outside = compare_masks(reference, blob)
                    self.assertTrue(iou < MIN_IOU or outside > MAX_OUTSIDE_BAND_DIFF, (iou, outside))
        empty = rsvg_alpha(b'<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24"/>')
        self.assertLess(compare_masks(rsvg_alpha((self.theme / 'scalable/apps/plus.svg').read_bytes()), empty)[0], MIN_IOU)

    def gtk_symbolic(self, names, size=48, suffix='-symbolic'):
        """GTK 3 load_symbolic for each -symbolic name and foreground, in a subprocess with nothing to talk to."""
        probe = (
            "import base64, json, sys\n"
            "import gi\n"
            "gi.require_version('Gtk', '3.0')\n"
            "gi.require_version('Gdk', '3.0')\n"
            "from gi.repository import Gdk, Gtk\n"
            "search, size, foregrounds = sys.argv[1], int(sys.argv[2]), json.loads(sys.argv[3])\n"
            "theme = Gtk.IconTheme.new()\n"
            "theme.set_search_path([search])\n"
            "theme.set_custom_theme('GoOSe-Lucide')\n"
            "out = {}\n"
            "for name in sys.argv[5:]:\n"
            "    info = theme.lookup_icon(name + sys.argv[4], size, Gtk.IconLookupFlags.FORCE_SIZE)\n"
            "    if info is None:\n"
            "        out[name] = None\n"
            "        continue\n"
            "    out[name] = info.get_filename()\n"
            "    for fg in foregrounds:\n"
            "        colour = Gdk.RGBA()\n"
            "        colour.parse(fg)\n"
            "        pixbuf, symbolic = info.load_symbolic(colour, None, None, None)\n"
            "        data, stride, channels = pixbuf.get_pixels(), pixbuf.get_rowstride(), pixbuf.get_n_channels()\n"
            "        rows = [bytes(data[y * stride:y * stride + pixbuf.get_width() * channels]) for y in range(pixbuf.get_height())]\n"
            "        out[name + ' ' + fg] = {'file': info.get_filename(), 'width': pixbuf.get_width(), 'height': pixbuf.get_height(),\n"
            "                                'channels': channels, 'symbolic': symbolic,\n"
            "                                'pixels': base64.b64encode(b''.join(rows)).decode()}\n"
            "print(json.dumps(out))\n")
        home = self.tmp / 'home-gtk-symbolic'
        home.mkdir(exist_ok=True)
        env = {'PATH': '/usr/bin:/bin', 'HOME': str(home), 'XDG_RUNTIME_DIR': str(home),
               'DBUS_SESSION_BUS_ADDRESS': 'unix:path=' + str(home / 'no-bus'),
               'GSETTINGS_BACKEND': 'memory', 'NO_AT_BRIDGE': '1'}
        done = subprocess.run([sys.executable, '-I', '-c', probe, str(self.search), str(size), json.dumps(FOREGROUNDS), suffix, *names],
                              capture_output=True, text=True, env=env, timeout=120)
        self.assertEqual(done.returncode, 0, done.stderr)
        return json.loads(done.stdout)

    def test_gtk3_recolours_the_symbolic_rtl_twins_without_turning_them_into_blobs(self):
        if subprocess.run([sys.executable, '-I', '-c', 'import gi; gi.require_version("Gtk", "3.0"); gi.require_version("Rsvg", "2.0")'],
                          capture_output=True).returncode:
            self.skipTest('needs PyGObject with GTK 3 and Rsvg')
        size = 48
        aliases = json.loads((KIT / 'lucide-map.json').read_text())['aliases']
        names = sorted(base for base in NEW_GLYPHS if base + '-symbolic-rtl' in aliases)
        self.assertGreaterEqual(len(names), 8)
        loaded = self.gtk_symbolic(names, size, '-symbolic-rtl')
        for name in names:
            glyph = NEW_GLYPH_RTL.get(name, NEW_GLYPHS[name])
            with self.subTest(name):
                got = loaded[name + ' ' + FOREGROUNDS[0]]
                self.assertTrue(got['symbolic'], 'GTK did not treat it as symbolic')
                self.assertEqual(Path(got['file']).resolve(), (self.theme / 'scalable/symbolic' / (glyph + '.svg')).resolve())
                reference = rsvg_alpha((self.theme / 'scalable/apps' / (glyph + '.svg')).read_bytes(), size)
                pixels = base64.b64decode(got['pixels'])
                alpha = [[pixels[(y * size + x) * 4 + 3] / 255 for x in range(size)] for y in range(size)]
                iou, outside = compare_masks(reference, alpha)
                self.assertGreaterEqual(iou, MIN_GTK_IOU, (iou, outside))
                self.assertLessEqual(outside, MAX_OUTSIDE_BAND_DIFF)
                ratio = sum(map(sum, alpha)) / sum(map(sum, reference))
                self.assertTrue(OPAQUE_RATIO[0] <= ratio <= OPAQUE_RATIO[1], ratio)

    def test_gtk3_recolours_every_common_symbolic_name_without_turning_it_into_a_blob(self):
        if subprocess.run([sys.executable, '-I', '-c', 'import gi; gi.require_version("Gtk", "3.0"); gi.require_version("Rsvg", "2.0")'],
                          capture_output=True).returncode:
            self.skipTest('needs PyGObject with GTK 3 and Rsvg')
        size = 48
        loaded = self.gtk_symbolic(SYMBOLIC_NAMES, size)
        lucide = load_resolver(self.copy / 'lucide.py')
        for name in SYMBOLIC_NAMES:
            with self.subTest(name):
                self.assertIsNotNone(loaded[name], name + '-symbolic is not in the theme')
                glyph = lucide.resolve(name + '-symbolic')
                reference = rsvg_alpha((self.theme / 'scalable/apps' / (glyph + '.svg')).read_bytes(), size)
                reference_ink = sum(map(sum, reference))
                self.assertGreater(reference_ink, 5, glyph + ' has no ink at all')
                for foreground in FOREGROUNDS:
                    got = loaded[name + ' ' + foreground]
                    self.assertTrue(got['symbolic'], 'GTK did not treat it as symbolic')
                    self.assertEqual(Path(got['file']).resolve(), (self.theme / 'scalable/symbolic' / (glyph + '.svg')).resolve())
                    self.assertEqual((got['width'], got['height'], got['channels']), (size, size, 4))
                    pixels = base64.b64decode(got['pixels'])
                    alpha = [[pixels[(y * size + x) * 4 + 3] / 255 for x in range(size)] for y in range(size)]
                    ink = sum(map(sum, alpha))
                    self.assertGreater(ink, 5, 'the recoloured icon is empty')
                    # Recoloured: every pixel that is mostly covered carries the requested foreground.
                    want = tuple(int(foreground[i:i + 2], 16) for i in (1, 3, 5))
                    covered = [(pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2]) for i in range(size * size)
                               if pixels[i * 4 + 3] >= 128]
                    self.assertTrue(covered)
                    for colour in covered:
                        self.assertTrue(all(abs(a - b) <= 3 for a, b in zip(colour, want)), (colour, want))
                    iou, outside = compare_masks(reference, alpha)
                    self.assertGreaterEqual(iou, MIN_GTK_IOU, (iou, outside))
                    self.assertLessEqual(outside, MAX_OUTSIDE_BAND_DIFF)
                    # Not a filled blob: the opaque fraction stays close to the stroke render's.
                    self.assertTrue(OPAQUE_RATIO[0] <= ink / reference_ink <= OPAQUE_RATIO[1], (ink, reference_ink))


    def test_the_gaggle_mark_is_generated_as_app_and_symbolic_icons(self):
        self.assertEqual(self.build.returncode, 0, self.build.stderr)
        apps = self.theme / 'scalable/apps'
        self.assertTrue((apps / 'gaggle.svg').is_file())
        self.assertTrue((self.theme / 'scalable/symbolic/gaggle.svg').is_file())
        self.assertTrue((apps / 'gaggle-symbolic.svg').is_symlink())
        self.assertTrue((apps / 'local.gaggle.svg').is_symlink())


if __name__ == '__main__':
    unittest.main()
