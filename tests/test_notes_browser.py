"""GoOSe Notes for the dock's Notes browser (home/.local/lib/goose-notes/notes_core.py and app.py):

  browse   `desktop-notes browse` prints one JSON document of every note (file name, window-title key, title, preview, edited,
           and what the window state file remembers), the most recently edited first. It reads files only: no GTK, no
           window, nothing created, and it works with the app not running (a fake `gi` that fails on import proves it).
  open     `desktop-notes open NAME` takes the plain file name of an existing note (never a path, "..", a symbolic link or
           a missing file: those exit non-zero and open nothing); a note whose window is open is brought forward, any other
           opens where the focus is (not at the place it was last saved) and takes the focus. The decision logic runs
           on the app's own methods, compiled from app.py with only the names they use; one scenario runs a PRIVATE app
           instance (its own application id, notes folder and state file, a private session bus, and a private Xvfb
           display of :200 or up, with a stand-in hyprctl), so no window ever maps on a real screen.
  shared   the text helpers moved out of app.py (preview, edited, title, window title and key) behave as they did.

Everything runs on temporary folders. Nothing reaches the running Notes app or the user's notes.

    python3 -m unittest tests.test_notes_browser -v
"""
import ast
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import types
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
NOTES = ROOT / 'home/.local/lib/goose-notes'
VENV_PYTHON = Path.home() / '.local/share/goose-notes/venv/bin/python'


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


def load_core():
    """store.py, and notes_core.py importing it as the app does."""
    store = load('goose_notes_browser_store', NOTES / 'store.py')
    saved = sys.modules.get('store')
    sys.modules['store'] = store
    try:
        return store, load('goose_notes_browser_core', NOTES / 'notes_core.py')
    finally:
        if saved is None:
            sys.modules.pop('store', None)
        else:
            sys.modules['store'] = saved


store, core = load_core()


def class_methods(cls, *names, **namespace):
    """Methods of one of app.py's classes, compiled from its own source with only the names they use: app.py itself
    starts GTK when it loads."""
    tree = ast.parse((NOTES / 'app.py').read_text(encoding='utf-8'))
    node = next(n for n in tree.body if isinstance(n, ast.ClassDef) and n.name == cls)
    methods = [n for n in node.body if isinstance(n, ast.FunctionDef) and n.name in names]
    assert len(methods) == len(names), 'missing: %s' % (set(names) - {m.name for m in methods})
    exec(compile(ast.Module(body=methods, type_ignores=[]), str(NOTES / 'app.py'), 'exec'), namespace)
    return {name: namespace[name] for name in names}


class Folders:
    """A notes folder and a window state file in a temporary directory."""
    def __init__(self, test):
        self.tmp = Path(tempfile.mkdtemp(prefix='notes-browse-'))
        test.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.notes = self.tmp / 'notes'
        self.state = self.tmp / 'state/windows.json'
        self.notes.mkdir()

    def write(self, name, text, age=0):
        path = self.notes / name
        path.write_text(text, encoding='utf-8')
        when = time.time() - age
        os.utime(path, (when, when))
        return path

    def remember(self, value):
        self.state.parent.mkdir(parents=True, exist_ok=True)
        self.state.write_text(value if isinstance(value, str) else json.dumps(value))

    def store(self):
        return store.Store(self.notes, self.state)


class BrowseTest(unittest.TestCase):
    def setUp(self):
        self.f = Folders(self)

    def listing(self):
        return core.browse(self.f.notes, self.f.state)

    def test_every_note_with_its_fields_the_most_recently_edited_first(self):
        self.f.write('2026-10-20-100000-aaaaaa.md', '# Shopping list\n- [ ] milk\n- eggs\n', age=7200)
        self.f.write('2026-10-21-100000-bbbbbb.md', 'Plan for Monday\n\ncall the shop\n', age=60)
        self.f.write('2026-10-19-100000-cccccc.md', '', age=90000)
        now = time.time()
        document = self.listing()
        self.assertEqual(document['version'], 1)
        notes = document['notes']
        self.assertEqual([n['name'] for n in notes], ['2026-10-21-100000-bbbbbb.md', '2026-10-20-100000-aaaaaa.md', '2026-10-19-100000-cccccc.md'])
        first, second, third = notes
        self.assertEqual((first['key'], first['title'], first['preview']), ('bbbbbb', 'Plan for Monday', 'call the shop'))
        self.assertEqual((second['key'], second['title'], second['preview']), ('aaaaaa', 'Shopping list', '\u2610 milk \u2022 eggs'))
        self.assertEqual((third['title'], third['preview']), ('Empty note', ''))
        self.assertAlmostEqual(first['edited'], now - 60, delta=3)
        self.assertTrue(all(isinstance(n['edited'], int) for n in notes))
        self.assertEqual(set(first), {'name', 'key', 'title', 'preview', 'readable', 'edited', 'open', 'workspace'})
        self.assertTrue(all(n['readable'] is True for n in notes))

    def test_the_window_state_file_gives_open_and_workspace(self):
        self.f.write('a-111111.md', 'One\n', age=30)
        self.f.write('b-222222.md', 'Two\n', age=20)
        self.f.write('c-333333.md', 'Three\n', age=10)
        self.f.remember({'a-111111.md': {'open': True, 'workspace': 4, 'x': 1}, 'b-222222.md': {'open': False, 'workspace': -3},
                         'c-333333.md': {'open': 'yes', 'workspace': 'two'}, 'gone.md': {'open': True}})
        notes = {n['name']: n for n in self.listing()['notes']}
        self.assertEqual((notes['a-111111.md']['open'], notes['a-111111.md']['workspace']), (True, 4))
        self.assertEqual((notes['b-222222.md']['open'], notes['b-222222.md']['workspace']), (False, 0), 'a workspace is positive')
        self.assertEqual((notes['c-333333.md']['open'], notes['c-333333.md']['workspace']), (False, 0), 'only true is open')
        self.assertNotIn('gone.md', notes)

    def test_a_state_file_that_is_not_what_the_app_writes_is_no_state(self):
        self.f.write('a-111111.md', 'One\n')
        for text in ('[]', '"text"', '3', 'null', '{"a-111111.md": 7}', '{"a-111111.md": null}', 'not json', ''):
            with self.subTest(text=text):
                self.f.remember(text)
                notes = self.listing()['notes']
                self.assertEqual([(n['name'], n['open'], n['workspace']) for n in notes], [('a-111111.md', False, 0)])

    def test_only_ordinary_markdown_notes_are_listed(self):
        self.f.write('real-111111.md', 'Real\n')
        self.f.write('other.txt', 'Not Markdown\n')
        self.f.write('.hidden-444444.md.swp', 'swap\n')
        (self.f.notes / 'folder.md').mkdir()
        (self.f.tmp / 'outside.md').write_text('Outside the folder\n')
        os.symlink(self.f.tmp / 'outside.md', self.f.notes / 'link-222222.md')
        self.assertEqual([n['name'] for n in self.listing()['notes']], ['real-111111.md'])

    def test_a_note_the_app_cannot_read_is_still_listed_as_unreadable(self):
        self.f.write('real-111111.md', 'Real\n', age=100)
        binary = self.f.notes / 'binary-333333.md'
        binary.write_bytes(b'\xff\xfe not utf-8 \xc3')
        big = self.f.write('big-555555.md', 'x' * (store.MAX_BYTES + 1), age=50)
        os.utime(binary, (time.time() - 10, time.time() - 10))
        notes = {n['name']: n for n in self.listing()['notes']}
        self.assertEqual(sorted(notes), ['big-555555.md', 'binary-333333.md', 'real-111111.md'])
        for name, key in (('binary-333333.md', '333333'), ('big-555555.md', '555555')):
            note = notes[name]
            self.assertEqual((note['key'], note['title'], note['preview'], note['readable']), (key, 'Unreadable note', '', False))
            self.assertAlmostEqual(note['edited'], int(Path(self.f.notes / name).stat().st_mtime), delta=1)
        self.assertEqual((notes['real-111111.md']['title'], notes['real-111111.md']['readable']), ('Real', True))
        self.assertEqual([n['name'] for n in self.listing()['notes']],
                         ['binary-333333.md', 'big-555555.md', 'real-111111.md'], 'in the order of when they were edited')
        self.assertTrue(big.exists() and binary.exists(), 'listing touches nothing')

    def test_the_title_and_the_preview_read_as_text_like_the_library(self):
        self.f.write('a-111111.md', '## **Big** plan\n> quoted\n- [x] done\n* star [link](http://x.y) `code`\n\nlast\n')
        note = self.listing()['notes'][0]
        self.assertEqual(note['title'], 'Big plan')
        self.assertEqual(note['preview'], 'quoted \u2611 done \u2022 star link code \u00b7 last')

    def test_a_long_note_has_a_preview_that_is_cut(self):
        self.f.write('a-111111.md', 'Title\n' + ('word ' * 200) + '\n')
        self.assertLessEqual(len(self.listing()['notes'][0]['preview']), core.PREVIEW_LIMIT + 1)
        self.assertTrue(self.listing()['notes'][0]['preview'].endswith('\u2026'))

    def test_notes_with_the_same_time_are_in_a_fixed_order(self):
        for name in ('a-111111.md', 'c-333333.md', 'b-222222.md'):
            self.f.write(name, 'Same\n', age=100)
            os.utime(self.f.notes / name, (1760000000, 1760000000))
        self.assertEqual([n['name'] for n in self.listing()['notes']], ['c-333333.md', 'b-222222.md', 'a-111111.md'])

    def test_a_missing_folder_is_an_empty_list_and_nothing_is_created(self):
        missing = self.f.tmp / 'nowhere/notes'
        self.assertEqual(core.browse(missing, self.f.state), {'version': 1, 'notes': []})
        self.assertFalse((self.f.tmp / 'nowhere').exists())
        self.assertFalse(self.f.state.exists())

    def test_it_reads_and_writes_nothing(self):
        self.f.write('a-111111.md', 'One\n')
        before = sorted((str(p.relative_to(self.f.tmp)), p.stat().st_mtime_ns) for p in self.f.tmp.rglob('*'))
        self.listing()
        after = sorted((str(p.relative_to(self.f.tmp)), p.stat().st_mtime_ns) for p in self.f.tmp.rglob('*'))
        self.assertEqual(before, after)

    def test_the_key_is_the_suffix_the_window_title_ends_with(self):
        for name, source in (('2026-10-16-123456-574233.md', '# OS Bugs\nbody'), ('plain.md', 'Plain'), ('x-.md', 'Odd')):
            with self.subTest(name=name):
                self.f.write(name, source)
        notes = {n['name']: n for n in self.listing()['notes']}
        for name, source in (('2026-10-16-123456-574233.md', '# OS Bugs\nbody'), ('plain.md', 'Plain'), ('x-.md', 'Odd')):
            self.assertEqual(core.title_key(core.window_title(name, source)), notes[name]['key'], name)


class BrowseCommandTest(unittest.TestCase):
    """`desktop-notes browse` as a program: python app.py browse, with no GTK at all."""
    def setUp(self):
        self.f = Folders(self)
        self.f.write('2026-10-20-100000-aaaaaa.md', '# One\nbody\n', age=60)
        self.f.write('2026-10-21-100000-bbbbbb.md', '# Two\n', age=30)
        # A gi that fails on import: anything that tries to load GTK fails the run.
        self.fake = self.f.tmp / 'fake'
        (self.fake / 'gi').mkdir(parents=True)
        (self.fake / 'gi/__init__.py').write_text('raise ImportError("GTK must not load for browse")\n')

    def run_app(self, *args, env=None):
        base = {'PATH': '/usr/bin:/bin', 'HOME': str(self.f.tmp / 'home'), 'LANG': 'C.UTF-8',
                'GOOSE_NOTES_DIR': str(self.f.notes), 'GOOSE_NOTES_STATE': str(self.f.state),
                'PYTHONPATH': str(self.fake), 'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/nonexistent'}
        base.update(env or {})
        return subprocess.run([sys.executable, str(NOTES / 'app.py'), *args], capture_output=True, text=True, timeout=60,
                              env=base, stdin=subprocess.DEVNULL)

    def test_it_prints_one_json_line_without_loading_gtk_or_needing_a_display_or_the_app(self):
        result = self.run_app('browse')
        self.assertEqual((result.returncode, result.stderr), (0, ''))
        self.assertEqual(result.stdout.count('\n'), 1)
        document = json.loads(result.stdout)
        self.assertEqual([n['name'] for n in document['notes']], ['2026-10-21-100000-bbbbbb.md', '2026-10-20-100000-aaaaaa.md'])
        self.assertEqual(document, core.browse(self.f.notes, self.f.state))

    def test_it_says_where_it_looks_through_the_environment_like_the_app(self):
        other = Folders(self)
        other.write('only-999999.md', 'Only\n')
        result = self.run_app('browse', env={'GOOSE_NOTES_DIR': str(other.notes), 'GOOSE_NOTES_STATE': str(other.state)})
        self.assertEqual([n['name'] for n in json.loads(result.stdout)['notes']], ['only-999999.md'])

    def test_an_argument_is_a_usage_error(self):
        result = self.run_app('browse', 'extra')
        self.assertEqual((result.returncode, result.stdout), (2, ''))
        self.assertIn('usage: desktop-notes browse', result.stderr)

    def test_a_read_that_fails_exits_non_zero_with_a_message_and_prints_no_document(self):
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(core, 'browse', side_effect=OSError('disk on fire')), \
                mock.patch.object(core.sys, 'stdout', out), mock.patch.object(core.sys, 'stderr', err):
            self.assertEqual(core.browse_main([]), 1)
        self.assertEqual(out.getvalue(), '')
        self.assertIn('Could not list notes: disk on fire', err.getvalue())

    def test_the_other_actions_still_need_gtk(self):
        # `browse` is answered before GTK loads; every other action loads it first (and here that fails on the fake gi).
        result = self.run_app('list')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('GTK must not load for browse', result.stderr)


class ExistingNoteTest(unittest.TestCase):
    def setUp(self):
        self.f = Folders(self)
        self.f.write('2026-10-20-100000-aaaaaa.md', 'One\n')
        self.store = self.f.store()

    def test_a_plain_name_of_an_existing_note_is_its_path(self):
        self.assertEqual(core.existing_note(self.store, '2026-10-20-100000-aaaaaa.md'), self.f.notes / '2026-10-20-100000-aaaaaa.md')

    def test_a_path_a_parent_a_non_note_or_a_link_is_a_value_error(self):
        os.symlink(self.f.tmp / 'target.md', self.f.notes / 'link.md')
        (self.f.tmp / 'target.md').write_text('Elsewhere\n')
        for name in ('../notes/2026-10-20-100000-aaaaaa.md', str(self.f.notes / '2026-10-20-100000-aaaaaa.md'), 'sub/a.md', '..', '.',
                     '', 'a.txt', 'a.MD', 'link.md', '/etc/passwd', 'a/../2026-10-20-100000-aaaaaa.md'):
            with self.subTest(name=name), self.assertRaises(ValueError):
                core.existing_note(self.store, name)

    def test_a_missing_note_or_a_folder_is_a_file_not_found_error(self):
        (self.f.notes / 'dir.md').mkdir()
        for name in ('missing.md', 'dir.md'):
            with self.subTest(name=name), self.assertRaises(FileNotFoundError):
                core.existing_note(self.store, name)


class PlacementTest(unittest.TestCase):
    """Where a note window goes: its saved place, or with `here` the workspace and monitor it appeared on."""
    ADDR = '0x55aa00001000'
    MONITORS = [{'id': 0, 'name': 'HDMI-A-1', 'x': 0, 'y': 0, 'width': 2560, 'height': 1440, 'scale': 1.0, 'transform': 0, 'focused': False},
                {'id': 1, 'name': 'eDP-1', 'x': 2560, 'y': 360, 'width': 1920, 'height': 1080, 'scale': 1.0, 'transform': 0, 'focused': True}]

    def commands(self, meta, client_monitor=1, **kw):
        return core.place_commands(self.ADDR, {'monitor': client_monitor}, self.MONITORS, meta, kw.pop('count', 1), **kw)

    def test_a_note_reopened_goes_back_to_its_workspace_monitor_size_and_position(self):
        meta = {'monitor': 'HDMI-A-1', 'workspace': 3, 'x': 100, 'y': 120, 'width': 400, 'height': 350}
        commands = self.commands(meta)
        self.assertEqual(commands, [
            'hl.dispatch(hl.dsp.window.move({window="address:%s",workspace=3,follow=false}))' % self.ADDR,
            'hl.dispatch(hl.dsp.window.resize({window="address:%s",x=400,y=350,relative=false}))' % self.ADDR,
            'hl.dispatch(hl.dsp.window.move({window="address:%s",x=100,y=120,relative=false}))' % self.ADDR])

    def test_a_new_note_stays_where_it_appeared_on_its_monitors_cascade(self):
        commands = self.commands({}, new=True, count=3)
        self.assertEqual(len(commands), 2)
        self.assertIn('x=%d,y=%d' % (2560 + 64 + 68, 360 + 80 + 68), commands[1])

    def test_here_ignores_the_saved_workspace_and_monitor_and_takes_the_focus(self):
        meta = {'monitor': 'HDMI-A-1', 'workspace': 3, 'x': 100, 'y': 120, 'width': 400, 'height': 350}
        commands = self.commands(meta, here=True)
        self.assertFalse([c for c in commands if 'workspace=' in c], 'no move to the stale workspace')
        self.assertEqual(commands[-1], 'hl.dispatch(hl.dsp.focus({window="address:%s"}))' % self.ADDR)
        # Placed on the monitor it appeared on (eDP-1, at x 2560), at its saved offset clamped to that monitor.
        self.assertIn('x=%d,y=%d' % (2560 + 100, 360 + 120), commands[1])
        self.assertIn('x=400,y=350', commands[0])

    def test_here_without_a_saved_place_still_lands_somewhere_and_takes_the_focus(self):
        commands = self.commands({}, here=True)
        self.assertEqual(len(commands), 3)
        self.assertTrue(commands[-1].startswith('hl.dispatch(hl.dsp.focus('))

    def test_here_uses_the_focused_monitor_when_the_window_is_on_none(self):
        commands = self.commands({'x': 50, 'y': 60}, client_monitor=99, here=True)
        self.assertIn('x=%d,y=%d' % (2560 + 50, 360 + 60), commands[1])

    def test_size_and_position_are_clamped_to_the_monitor(self):
        commands = self.commands({'x': 99999, 'y': 99999, 'width': 99999, 'height': 99999}, here=True)
        self.assertIn('x=1880,y=950', commands[0])      # the monitor's width and height less the margins
        self.assertIn('x=%d,y=%d' % (2560 + 1920 - 1880 - 16, 360 + 1080 - 950 - 100), commands[1])
        small = self.commands({'width': 10, 'height': 10}, here=True)
        self.assertIn('x=260,y=190', small[0])

    def test_a_rotated_monitor_swaps_its_width_and_height(self):
        rotated = [dict(self.MONITORS[1], transform=1, focused=True)]
        commands = core.place_commands(self.ADDR, {'monitor': 1}, rotated, {'width': 5000, 'height': 5000}, 1, here=True)
        self.assertIn('x=1040,y=1790', commands[0])


class AppMethodsTest(unittest.TestCase):
    """app.py's own methods for `open NAME`, `place` and `bring_forward`, compiled with only the names they use."""
    def setUp(self):
        self.f = Folders(self)
        self.f.write('2026-10-20-100000-aaaaaa.md', '# One\n')
        self.f.write('2026-10-21-100000-bbbbbb.md', '# Two\n')

    def app(self):
        """A Notes application stand-in: a real Store, the open windows and a recorder of the windows it creates."""
        made = []

        class FakeNote:
            def __init__(self, app, name, new=False, here=False):
                self.app, self.name, self.new, self.here, self.forward = app, name, new, here, 0
                app.windows.append(self)    # a GtkApplicationWindow registers with the app as it is built
                made.append(self)

            def bring_forward(self):
                self.forward += 1

        methods = class_methods('Notes', 'open_here', 'do_command_line', 'refuse',
                                Note=FakeNote, existing_note=core.existing_note, OSError=OSError, ValueError=ValueError,
                                UnicodeError=UnicodeError)
        app = types.SimpleNamespace(store=self.f.store(), notes={}, made=made, quits=0, windows=[])
        app.quit = lambda: setattr(app, 'quits', app.quits + 1)
        for name, method in methods.items():
            setattr(app, name, types.MethodType(method, app))
        return app

    def test_a_closed_note_opens_here_and_a_second_request_only_brings_it_forward(self):
        app = self.app()
        app.open_here('2026-10-20-100000-aaaaaa.md')
        self.assertEqual([(n.name, n.new, n.here) for n in app.made], [('2026-10-20-100000-aaaaaa.md', False, True)])
        self.assertIs(app.notes['2026-10-20-100000-aaaaaa.md'], app.made[0])
        app.open_here('2026-10-20-100000-aaaaaa.md')
        self.assertEqual(len(app.made), 1, 'no second window')
        self.assertEqual(app.made[0].forward, 1)

    def test_a_note_open_somewhere_else_is_brought_forward_not_moved(self):
        app = self.app()
        window = types.SimpleNamespace(forward=0, bring_forward=lambda: setattr(window, 'forward', window.forward + 1))
        app.notes['2026-10-21-100000-bbbbbb.md'] = window
        app.open_here('2026-10-21-100000-bbbbbb.md')
        self.assertEqual((window.forward, len(app.made)), (1, 0))

    def test_a_bad_name_opens_nothing_and_raises(self):
        app = self.app()
        os.symlink(self.f.tmp / 'x.md', self.f.notes / 'link.md')
        (self.f.tmp / 'x.md').write_text('x')
        for name, error in (('../x.md', ValueError), ('/etc/passwd', ValueError), ('..', ValueError), ('a.txt', ValueError),
                            ('link.md', ValueError), ('missing.md', FileNotFoundError), ('', ValueError)):
            with self.subTest(name=name), self.assertRaises(error):
                app.open_here(name)
        self.assertEqual((app.made, app.notes), ([], {}))

    def unreadable(self):
        """Notes the browser lists as 'Unreadable note': over the size limit, not UTF-8, not readable by this user."""
        self.f.write('big-555555.md', 'x' * (store.MAX_BYTES + 1))
        (self.f.notes / 'binary-333333.md').write_bytes(b'\xff\xfe not utf-8 \xc3')
        names = ['big-555555.md', 'binary-333333.md']
        if os.geteuid() != 0:
            denied = self.f.write('denied-777777.md', 'secret\n')
            denied.chmod(0)
            self.addCleanup(denied.chmod, 0o600)
            names.append('denied-777777.md')
        return names

    def test_an_unreadable_note_is_refused_before_any_window_exists(self):
        app = self.app()
        for name in self.unreadable():
            with self.subTest(name=name), self.assertRaises((OSError, ValueError)):
                app.open_here(name)
        self.assertEqual((app.made, app.notes, app.windows), ([], {}, []), 'no half-built window attached to the app')

    def test_the_open_action_refuses_an_unreadable_note_with_a_reason_and_leaves_the_windows_alone(self):
        app = self.app()
        app.open_here('2026-10-20-100000-aaaaaa.md')
        before = list(app.windows)
        for name, reason in zip(self.unreadable(), ('1 MiB', 'UTF-8', 'Permission denied')):
            with self.subTest(name=name):
                command, errors, _ = self.command('open', name)
                self.assertEqual(app.do_command_line(command), 1)
                self.assertTrue(errors and errors[0].startswith('Could not open notes: '), errors)
                self.assertIn(reason, errors[0])
                self.assertEqual(app.windows, before)
        self.assertEqual(len(app.made), 1)
        # An app started by the refused request has no window to wait for and ends.
        fresh = self.app()
        command, errors, _ = self.command('open', 'big-555555.md', remote=False)
        self.assertEqual((fresh.do_command_line(command), fresh.quits, fresh.windows), (1, 1, []))

    def command(self, *args, remote=True):
        errors, out = [], []
        command = types.SimpleNamespace(get_arguments=lambda: ['desktop-notes', *args], get_is_remote=lambda: remote,
                                        printerr_literal=errors.append, print_literal=out.append)
        return command, errors, out

    def test_the_open_action_exits_zero_for_a_note_and_non_zero_with_a_message_otherwise(self):
        app = self.app()
        command, errors, _ = self.command('open', '2026-10-20-100000-aaaaaa.md')
        self.assertEqual((app.do_command_line(command), errors), (0, []))
        self.assertEqual(len(app.made), 1)
        for name in ('../x.md', 'missing.md', '/tmp', 'link.md', 'a.txt'):
            with self.subTest(name=name):
                command, errors, _ = self.command('open', name)
                self.assertEqual(app.do_command_line(command), 1)
                self.assertTrue(errors and errors[0].startswith('Could not open notes: '), errors)
        self.assertEqual(len(app.made), 1, 'nothing else was opened')

    def test_an_app_started_by_a_refused_open_has_nothing_to_wait_for_and_quits(self):
        # The first instance has no window: left running it would hold the command line open and never exit.
        for args, code in ((('open', '../x.md'), 1), (('open', 'missing.md'), 1), (('open',), 2)):
            with self.subTest(args=args):
                app = self.app()
                command, errors, _ = self.command(*args, remote=False)
                self.assertEqual(app.do_command_line(command), code)
                self.assertTrue(errors)
                self.assertEqual(app.quits, 1)
        # A running app goes on, and so does one with a note open.
        app = self.app()
        command, _, _ = self.command('open', '../x.md', remote=True)
        self.assertEqual(app.do_command_line(command), 1)
        self.assertEqual(app.quits, 0)
        app.notes['2026-10-20-100000-aaaaaa.md'] = object()
        command, _, _ = self.command('open', 'missing.md', remote=False)
        self.assertEqual(app.do_command_line(command), 1)
        self.assertEqual(app.quits, 0)
        # Other actions are unchanged: a failing `list` does not end the app.
        app = self.app()
        app.library = lambda: (_ for _ in ()).throw(OSError('boom'))
        command, errors, _ = self.command('list', remote=False)
        self.assertEqual((app.do_command_line(command), app.quits, errors), (1, 0, ['Could not open notes: boom\n']))

    def test_the_open_action_without_a_name_or_with_two_is_a_usage_error(self):
        app = self.app()
        for args in (('open',), ('open', 'a.md', 'b.md')):
            with self.subTest(args=args):
                command, errors, _ = self.command(*args)
                self.assertEqual(app.do_command_line(command), 2)
                self.assertEqual(errors, ['usage: desktop-notes open NAME\n'])
        self.assertEqual(app.made, [])

    def window(self, **over):
        """A Note stand-in with the attributes place() and bring_forward() read."""
        meta = {'monitor': 'HDMI-A-1', 'workspace': 3, 'x': 100, 'y': 120, 'width': 400, 'height': 350}
        note = types.SimpleNamespace(
            name='2026-10-20-100000-aaaaaa.md', here=False, deleted=False, placing=True, place_timer=1, presented=0,
            app=types.SimpleNamespace(store=types.SimpleNamespace(meta={'2026-10-20-100000-aaaaaa.md': meta}), notes={}),
            window_key=lambda: 'aaaaaa', place=lambda *args: None, present=lambda: setattr(note, 'presented', note.presented + 1))
        note.app.notes[note.name] = note
        for key, value in over.items():
            setattr(note, key, value)
        return note

    def ran(self, note, method, clients, monitors, *args):
        """Run a compiled Note method against stand-in Hyprland answers; the commands handed to hyprctl."""
        calls = []

        def ipc_json(what):
            return {'clients': clients, 'monitors': monitors}[what]

        timeouts = []
        glib = types.SimpleNamespace(timeout_add=lambda ms, fn, *a: timeouts.append((ms, a)) or 7)
        sub = types.SimpleNamespace(run=lambda command, **kw: calls.append(command), SubprocessError=subprocess.SubprocessError,
                                    DEVNULL=subprocess.DEVNULL)
        names = class_methods('Note', method, ipc_json=ipc_json, GLib=glib, subprocess=sub, re=__import__('re'),
                              title_key=core.title_key, place_commands=core.place_commands, OSError=OSError)
        types.MethodType(names[method], note)(*args)
        return calls, timeouts

    CLIENT = {'address': '0x55aa00001000', 'title': 'One \u00b7 aaaaaa', 'monitor': 1, 'workspace': {'id': 2, 'name': '2'}}

    def test_a_note_opened_here_is_placed_on_the_focused_workspace_and_focused(self):
        note = self.window(here=True)
        calls, _ = self.ran(note, 'place', [self.CLIENT], PlacementTest.MONITORS, 0, False)
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][:2], ['hyprctl', 'repl'])
        lua = calls[0][2]
        self.assertNotIn('workspace=', lua, 'not the workspace it was saved on')
        self.assertTrue(lua.endswith('hl.dispatch(hl.dsp.focus({window="address:0x55aa00001000"}))'))
        self.assertFalse(note.placing)

    def test_a_note_restored_as_before_goes_back_to_its_saved_workspace_and_is_not_focused(self):
        note = self.window()
        calls, _ = self.ran(note, 'place', [self.CLIENT], PlacementTest.MONITORS, 0, False)
        lua = calls[0][2]
        self.assertIn('workspace=3,follow=false', lua)
        self.assertNotIn('dsp.focus', lua)

    def test_a_window_the_compositor_does_not_list_yet_is_looked_for_again(self):
        note = self.window(here=True)
        calls, timeouts = self.ran(note, 'place', [], PlacementTest.MONITORS, 0, False)
        self.assertEqual((calls, timeouts), ([], [(150, (1, False))]))

    def test_bringing_a_note_forward_presents_it_and_focuses_its_window(self):
        note = self.window()
        calls, _ = self.ran(note, 'bring_forward', [self.CLIENT], PlacementTest.MONITORS)
        self.assertEqual(note.presented, 1)
        self.assertEqual(calls, [['hyprctl', 'repl', 'hl.dispatch(hl.dsp.focus({window="address:0x55aa00001000"}))']])

    def test_a_minimized_note_is_presented_but_never_focused_that_would_show_the_hidden_workspace(self):
        note = self.window()
        client = dict(self.CLIENT, workspace={'id': -98, 'name': 'special:goose-minimized'})
        calls, _ = self.ran(note, 'bring_forward', [client], PlacementTest.MONITORS)
        self.assertEqual((note.presented, calls), (1, []))

    def test_a_note_with_no_client_or_a_bad_address_is_only_presented(self):
        for clients in ([], [dict(self.CLIENT, address='not-an-address')], [dict(self.CLIENT, title='Other \u00b7 zzzzzz')]):
            with self.subTest(clients=clients):
                note = self.window()
                calls, _ = self.ran(note, 'bring_forward', clients, PlacementTest.MONITORS)
                self.assertEqual((note.presented, calls), (1, []))


class SharedHelpersTest(unittest.TestCase):
    """The text helpers moved out of app.py read as they did."""
    def test_edited_wording(self):
        now = 1760000000
        for seconds, text in ((0, 'Edited just now'), (59, 'Edited just now'), (60, 'Edited 1 min ago'), (3599, 'Edited 59 min ago'),
                              (3600, 'Edited 1 h ago'), (86399, 'Edited 23 h ago'), (86400, 'Edited 1 d ago'), (6 * 86400, 'Edited 6 d ago'),
                              (-30, 'Edited just now')):
            with self.subTest(seconds=seconds):
                self.assertEqual(core.edited_text(now - seconds, now), text)
        old = core.edited_text(now - 30 * 86400, now)
        self.assertTrue(old.startswith('Edited ') and 'ago' not in old, old)

    def test_title_and_window_title(self):
        self.assertEqual(core.note_title([]), 'Empty note')
        self.assertEqual(core.note_title(['## Plan **A**', 'x']), 'Plan A')
        self.assertEqual(core.window_title('2026-10-16-123456-574233.md', '# OS Bugs\nbody'), 'OS Bugs \u00b7 574233')
        self.assertEqual(core.name_suffix('plain.md'), 'plain')
        self.assertEqual(core.title_key('A \u00b7 B \u00b7 574233'), '574233')
        self.assertIsNone(core.title_key('GoOSe Notes'))

    def test_the_app_uses_them_and_no_longer_defines_them(self):
        tree = ast.parse((NOTES / 'app.py').read_text(encoding='utf-8'))
        defined = {n.name for n in tree.body if isinstance(n, ast.FunctionDef)}
        for name in ('preview_text', 'edited_text', 'note_title', 'name_suffix', 'window_title', 'title_key', 'note_preview'):
            self.assertNotIn(name, defined, name)
            self.assertTrue(hasattr(core, name), name)
        source = (NOTES / 'app.py').read_text(encoding='utf-8')
        self.assertIn('from notes_core import', source)
        self.assertLess(source.index("sys.argv[1:2]==['browse']"), source.index('import gi'), 'browse is answered before GTK loads')


def free_display():
    """A display number of :200 or up that nothing uses (never a low one: an Xvfb exiting on :0 deletes the desktop's socket)."""
    start = 200 + os.getpid() % 300
    for n in list(range(start, 520)) + list(range(200, start)):
        if not Path('/tmp/.X%d-lock' % n).exists() and not Path('/tmp/.X11-unix/X%d' % n).exists():
            return n
    return None


def gtk_ready():
    if not VENV_PYTHON.exists() or not shutil.which('Xvfb') or not shutil.which('dbus-daemon'):
        return False
    probe = subprocess.run([str(VENV_PYTHON), '-c', "import gi; gi.require_version('Gtk','3.0'); from gi.repository import Gtk; import markdown_it"],
                           capture_output=True, timeout=60)
    return probe.returncode == 0


@unittest.skipUnless(gtk_ready(), "needs the Notes venv's GTK, Xvfb and dbus-daemon")
class PrivateAppTest(unittest.TestCase):
    """The real app, private: its own application id, notes folder and state file, a private session bus, an Xvfb of :200 or up
    for its windows and a hyprctl that fails (so no compositor of the user's is ever asked). `open NAME` through a real
    GApplication remote call."""
    def setUp(self):
        self.f = Folders(self)
        self.f.write('2026-10-20-100000-aaaaaa.md', '# One\nbody\n')
        self.f.write('2026-10-21-100000-bbbbbb.md', '# Two\n')
        self.runtime = Path(tempfile.mkdtemp(prefix='goose-notes-rt-', dir='/tmp'))
        os.chmod(self.runtime, 0o700)
        self.addCleanup(shutil.rmtree, self.runtime, ignore_errors=True)
        (self.f.tmp / 'bin').mkdir()
        (self.f.tmp / 'bin/hyprctl').write_text('#!/bin/sh\nexit 1\n')
        os.chmod(self.f.tmp / 'bin/hyprctl', 0o755)
        (self.f.tmp / 'home').mkdir()
        self.display = self.start_xvfb()
        (self.f.tmp / 'bus.conf').write_text(
            '<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" '
            '"http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd"><busconfig><type>session</type>'
            '<listen>unix:tmpdir=%s</listen><auth>EXTERNAL</auth><policy context="default"><allow send_destination="*" eavesdrop="true"/>'
            '<allow eavesdrop="true"/><allow own="*"/></policy></busconfig>' % self.runtime)
        address, pid = subprocess.check_output(['dbus-daemon', '--config-file=' + str(self.f.tmp / 'bus.conf'), '--fork',
                                                '--print-address=1', '--print-pid=1'], text=True,
                                               env={'PATH': '/usr/bin:/bin', 'XDG_RUNTIME_DIR': str(self.runtime)}).splitlines()
        self.bus_pid = int(pid)
        self.addCleanup(os.kill, self.bus_pid, signal.SIGTERM)
        self.env = {'PATH': '%s:/usr/bin:/bin' % (self.f.tmp / 'bin'), 'HOME': str(self.f.tmp / 'home'), 'LANG': 'C.UTF-8',
                    'XDG_RUNTIME_DIR': str(self.runtime), 'XDG_CONFIG_HOME': str(self.f.tmp / 'home/config'),
                    'XDG_DATA_HOME': str(self.f.tmp / 'home/data'), 'XDG_CACHE_HOME': str(self.f.tmp / 'home/cache'),
                    'DBUS_SESSION_BUS_ADDRESS': address, 'DISPLAY': ':%d' % self.display, 'GDK_BACKEND': 'x11', 'WAYLAND_DISPLAY': 'offscreen-none',
                    'NO_AT_BRIDGE': '1', 'GSETTINGS_BACKEND': 'memory', 'GOOSE_NOTES_APP_ID': 'io.goose.NotesTest%d' % os.getpid(),
                    'GOOSE_NOTES_DIR': str(self.f.notes), 'GOOSE_NOTES_STATE': str(self.f.state)}
        self.primary = None
        self.addCleanup(self.stop_primary)

    def start_xvfb(self):
        for _ in range(20):
            n = free_display()
            if n is None:
                self.skipTest('no free display in :200-:519')
            lock, sock = Path('/tmp/.X%d-lock' % n), Path('/tmp/.X11-unix/X%d' % n)
            proc = subprocess.Popen(['Xvfb', ':%d' % n, '-screen', '0', '1600x1000x24', '-nolisten', 'tcp'],
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            for _ in range(200):
                if proc.poll() is not None or sock.exists():
                    break
                time.sleep(0.025)
            try:
                ours = proc.poll() is None and sock.exists() and int(lock.read_text().strip()) == proc.pid
            except (OSError, ValueError):
                ours = False
            if ours:
                self.addCleanup(self.stop_xvfb, proc)
                return n
            if proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=5)
        self.skipTest('no Xvfb of our own')

    @staticmethod
    def stop_xvfb(proc):
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()

    def stop_primary(self):
        if self.primary is not None and self.primary.poll() is None:
            self.primary.send_signal(signal.SIGTERM)
            try:
                self.primary.wait(timeout=15)
            except subprocess.TimeoutExpired:
                self.primary.kill()
        if self.primary is not None:
            for pipe in (self.primary.stdout, self.primary.stderr):
                if pipe is not None:
                    pipe.close()

    def app(self, *args, timeout=60):
        return subprocess.run([str(VENV_PYTHON), str(NOTES / 'app.py'), *args], capture_output=True, text=True, timeout=timeout,
                              env=self.env, stdin=subprocess.DEVNULL)

    def wait_for_the_app(self):
        """Until the private app owns its application id on the private bus. (A `status` before that would start a second
        app, which never exits.)"""
        deadline = time.time() + 40
        while time.time() < deadline:
            if self.primary.poll() is not None:
                self.fail('the private app ended: %s' % self.primary.stderr.read())
            owned = subprocess.run(['gdbus', 'call', '--session', '--dest', 'org.freedesktop.DBus', '--object-path', '/org/freedesktop/DBus',
                                    '--method', 'org.freedesktop.DBus.NameHasOwner', self.env['GOOSE_NOTES_APP_ID']],
                                   capture_output=True, text=True, timeout=20, env=self.env)
            if '(true,)' in owned.stdout:
                return
            time.sleep(0.2)
        self.fail('the private app never took its name')

    def status(self):
        result = self.app('status')
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_a_refused_open_that_starts_the_app_exits_with_the_status_and_leaves_nothing_running(self):
        for args, code in ((('open', '../outside.md'), 1), (('open', 'missing.md'), 1), (('open',), 2)):
            with self.subTest(args=args):
                result = self.app(*args, timeout=40)
                self.assertEqual(result.returncode, code, (result.stdout, result.stderr))
                self.assertTrue(result.stderr.strip(), 'it says why')
        self.assertEqual(sorted(p.name for p in self.f.notes.iterdir()), ['2026-10-20-100000-aaaaaa.md', '2026-10-21-100000-bbbbbb.md'])

    def test_open_name_on_a_private_instance(self):
        # The first request starts the app (it becomes the primary instance) and opens the note, here.
        self.primary = subprocess.Popen([str(VENV_PYTHON), str(NOTES / 'app.py'), 'open', '2026-10-20-100000-aaaaaa.md'], env=self.env,
                                        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, stdin=subprocess.DEVNULL)
        self.wait_for_the_app()
        self.assertEqual([n['name'] for n in self.status()['notes']], ['2026-10-20-100000-aaaaaa.md'])
        # The same note again brings the window forward: no second window.
        again = self.app('open', '2026-10-20-100000-aaaaaa.md')
        self.assertEqual((again.returncode, again.stderr), (0, ''))
        self.assertEqual([n['name'] for n in self.status()['notes']], ['2026-10-20-100000-aaaaaa.md'])
        # Another note opens beside it.
        other = self.app('open', '2026-10-21-100000-bbbbbb.md')
        self.assertEqual((other.returncode, other.stderr), (0, ''))
        self.assertEqual(sorted(n['name'] for n in self.status()['notes']), ['2026-10-20-100000-aaaaaa.md', '2026-10-21-100000-bbbbbb.md'])
        # What is not a plain existing note file name exits non-zero, says why and opens nothing.
        os.symlink(self.f.tmp / 'outside.md', self.f.notes / 'link-777777.md')
        (self.f.tmp / 'outside.md').write_text('Outside\n')
        before = sorted(n['name'] for n in self.status()['notes'])
        for name in ('../outside.md', str(self.f.tmp / 'outside.md'), '..', 'missing.md', 'link-777777.md', 'notes.txt'):
            with self.subTest(name=name):
                result = self.app('open', name)
                self.assertEqual(result.returncode, 1, (name, result.stdout, result.stderr))
                self.assertIn('Could not open notes: ', result.stderr)
        self.assertEqual(sorted(n['name'] for n in self.status()['notes']), before)
        usage = self.app('open')
        self.assertEqual(usage.returncode, 2)
        # `browse` through the same program works beside the running app and starts nothing.
        listing = self.app('browse')
        self.assertEqual(listing.returncode, 0, listing.stderr)
        names = [n['name'] for n in json.loads(listing.stdout)['notes']]
        self.assertEqual(sorted(names), ['2026-10-20-100000-aaaaaa.md', '2026-10-21-100000-bbbbbb.md'], 'the symbolic link is no note')
        self.assertEqual(len(self.status()['notes']), 2)


if __name__ == '__main__':
    unittest.main()
