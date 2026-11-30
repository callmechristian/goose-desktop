"""GoOSe Notes' agent API (home/.local/lib/goose-notes/agent_api.py): `trash` moves a note to the desktop's
recoverable Trash through Store.trash. It is an exact, journalled request that refuses pending, unsaved, edited
and changed notes, never unlinks, and closes the note's window with the app's own forget_trashed (compiled from
app.py, which shares it with the GUI confirmation). find, read, append and set_tasks keep working.

Everything runs on temporary notes and state folders with a stand-in for the running app: no window opens and
nothing reaches the running Notes app. In this process Gio is replaced by a stand-in that writes Gio's Trash
layout into a folder of the test's own, where the store's Trash lookup (store.user_dirs) also points; one check
runs the real Gio move and lookup in a child process whose HOME, XDG_DATA_HOME and XDG_RUNTIME_DIR are
temporary, so the user's Trash is never touched or read.

    python3 -m unittest discover -s tests          # from the repo root
"""
import ast
import fcntl
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock
from urllib.parse import quote, unquote

NOTES = Path(__file__).resolve().parents[1] / 'home/.local/lib/goose-notes'
TASK = re.compile(r'^([ \t>]*(?:(?:[-+*]|\d+[.)])[ \t]+)\[)([ xX])(\])(?=[ \t\r\n]|$)', re.M)


def task_entries(text):
    """render.task_entries for plain one-line list tasks: render.py loads GTK and markdown-it when it loads."""
    return [{'line': text.count('\n', 0, match.start()) + 1, 'text': text[match.end():].split('\n', 1)[0].strip(),
             'checked': match[2] in 'xX', 'offset': match.start(2)} for match in TASK.finditer(text)]


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


def load_notes():
    """store.py, and agent_api.py importing it (and a render with only task_entries) as the app does."""
    store = load('goose_notes_store_under_test', NOTES / 'store.py')
    render = types.ModuleType('render')
    render.task_entries = task_entries
    saved = {key: sys.modules.get(key) for key in ('store', 'render')}
    sys.modules.update(store=store, render=render)
    try:
        return store, load('goose_notes_agent_api_under_test', NOTES / 'agent_api.py')
    finally:
        for key, module in saved.items():
            if module is None:
                sys.modules.pop(key, None)
            else:
                sys.modules[key] = module


store, agent_api = load_notes()


class GLibError(RuntimeError):
    """GLib.Error, as the GUI delete path catches it."""


def notes_methods(*names, **namespace):
    """Methods of app.py's Notes application, compiled from its own source with only the names they use: app.py
    itself starts GTK when it loads."""
    tree = ast.parse((NOTES / 'app.py').read_text(encoding='utf-8'))
    notes = next(node for node in tree.body if isinstance(node, ast.ClassDef) and node.name == 'Notes')
    methods = [node for node in notes.body if isinstance(node, ast.FunctionDef) and node.name in names]
    exec(compile(ast.Module(body=methods, type_ignores=[]), str(NOTES / 'app.py'), 'exec'), namespace)
    return {name: namespace[name] for name in names}


ACCEPT, CANCEL = 'accept', 'cancel'
APP = notes_methods('forget_trashed', 'delete_response', 'refresh_failed_delete', 'trash_if_empty', 'sweep_empty',
                    atomic=store.atomic, json=json,
                    Gtk=types.SimpleNamespace(ResponseType=types.SimpleNamespace(ACCEPT=ACCEPT, CANCEL=CANCEL)),
                    GLib=types.SimpleNamespace(Error=GLibError))
GIO_TRASH, GLIB_USER_DIRS = store.system_trash, store.user_dirs


def no_gio(path):
    raise AssertionError('Gio is never reached in this process; a test replaces store.system_trash')


def no_user_dirs():
    raise AssertionError("The user's own Trash is never looked at in this process; a test replaces store.user_dirs")


store.system_trash, store.user_dirs = no_gio, no_user_dirs


class Mode:
    """A note's Edit/Save toggle."""
    def __init__(self, active):
        self.active = active

    def get_active(self):
        return self.active


class FakeNote:
    """An open note window, as the API and the delete path use it. It has no save(), present() or show(): a call to
    one fails the test."""
    def __init__(self, app, name, dirty=False, editing=False):
        self.name = name
        self.source, self.hash = app.store.read(name)
        if dirty:
            self.source += 'An unsaved line\n'
        self.dirty, self.mode = dirty, Mode(editing or dirty)
        self.edit_serial, self.delete_pending, self.deleted = 0, False, False
        self.events = []
        app.notes[name] = self

    def apply_agent_text(self, text, hash, record_history=True, edits=None):
        if self.dirty:
            raise ValueError('Refusing to replace a dirty live draft')
        if text != self.source:
            self.edit_serial += 1
            self.events.append('refreshed')
        self.source, self.hash = text, hash

    def keep_external_conflict(self):
        self.events.append('conflict kept')

    def dispose_after_delete(self):
        self.deleted, self.delete_pending = True, False
        self.events.append('disposed')


class FakeApp:
    """The running Notes app as the API and the delete path see it: a real Store on temporary folders, the open
    note windows, pending confirmations and the library. It has no open(), library() or present()."""
    forget_trashed = APP['forget_trashed']
    delete_response = APP['delete_response']
    refresh_failed_delete = APP['refresh_failed_delete']
    trash_if_empty = APP['trash_if_empty']
    sweep_empty = APP['sweep_empty']

    def __init__(self, root, state):
        self.store = store.Store(root, state)
        self.notes, self.delete_dialogs, self.delete_dialog = {}, {}, None
        self.library_window, self.refreshed, self.errors = None, 0, []

    def refresh_library(self):
        self.refreshed += 1

    def delete_error(self, text, parent=None, note=None, title='Could not move note to Trash'):
        self.errors.append((title, text))


class FakeTrash:
    """Gio's move to Trash in this process, or Gio's failure. Into a Trash folder of the test's own it writes what
    Gio writes: info/<name>.trashinfo whose Path= is the file's absolute path, then the file renamed to
    files/<name>, where a name already taken becomes a.2.md, a.3.md, ... as with Gio. A file manager moving a note
    to Trash outside Notes is the same call."""
    def __init__(self, folder):
        self.folder, self.moved, self.failure = Path(folder), [], None

    def __call__(self, path):
        if self.failure:
            raise self.failure
        path = Path(path)
        for place in ('info', 'files'):
            (self.folder / place).mkdir(parents=True, exist_ok=True)
        head, dot, rest = path.name.partition('.')
        name, number = path.name, 1
        while (self.folder / 'info' / (name + '.trashinfo')).exists():
            number += 1
            name = '%s.%d%s%s' % (head, number, dot, rest)
        (self.folder / 'info' / (name + '.trashinfo')).write_text(
            '[Trash Info]\nPath=%s\nDeletionDate=2026-10-04T21:00:00\n' % quote(os.path.abspath(path)))
        self.moved.append(path)
        os.rename(path, self.folder / 'files' / name)

    def restore(self, name, to):
        """The user restores a note from the Trash, as a file manager does."""
        (self.folder / 'info' / (name + '.trashinfo')).unlink()
        os.rename(self.folder / 'files' / name, to)


class FakeDialog:
    """A Move to Trash confirmation, as request_delete leaves it open."""
    def __init__(self, app, name, note):
        self.note_name, self.delete_note, self.destroyed = name, note, False
        self.delete_snapshot = app.store.api_snapshot(name)
        self.delete_serial = note.edit_serial if note else None

    def get_transient_for(self):
        return None

    def destroy(self):
        self.destroyed = True


GIO_FAILURE = 'g-io-error-quark: Unable to create trash directory /home/user/.local/share/Trash: No space left (12)'


class NotesCase(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.tmp = Path(folder.name)
        self.root, self.state = self.tmp / 'notes', self.tmp / 'state/windows.json'
        # The user's Trash of this test: <tmp>/data/Trash, as Gio finds it for a home of <tmp>/home.
        (self.tmp / 'home').mkdir()
        self.trash_dir = self.tmp / 'data/Trash'
        self.gio = FakeTrash(self.trash_dir)
        for name, value in (('system_trash', self.gio), ('user_dirs', lambda: (str(self.tmp / 'home'), str(self.tmp / 'data')))):
            patch = mock.patch.object(store, name, value)
            patch.start()
            self.addCleanup(patch.stop)
        self.app = FakeApp(self.root, self.state)
        self.api = agent_api.NotesApi(self.app)

    def write(self, name, text):
        (self.root / name).write_text(text, encoding='utf-8')
        return name

    def call(self, **request):
        return self.api.handle(request)

    def revision(self, name):
        result = self.call(action='read', note_id=name)
        self.assertTrue(result['ok'], result)
        return result['revision']

    def request(self, name, request_id, revision=None):
        return {'action': 'trash', 'note_id': name, 'expected_revision': revision or self.revision(name),
                'request_id': request_id}

    def trash(self, name, request_id, revision=None):
        return self.api.handle(self.request(name, request_id, revision))

    def code(self, result):
        self.assertFalse(result['ok'], result)
        return result['error']['code']

    def moved(self, name, request_id, **extra):
        return {'ok': True, 'action': 'trash', 'note_id': name, 'request_id': request_id, 'trashed': True,
                'replayed': False, **extra}

    def assert_kept(self, name, text):
        self.assertEqual((self.root / name).read_text(encoding='utf-8'), text)
        self.assertEqual(self.gio.moved, [])


class TrashTest(NotesCase):
    def test_moves_the_note_to_trash_and_forgets_its_window_and_window_state(self):
        name = self.write('2026-10-04-groceries.md', '# Groceries\n\n- [ ] milk\n')
        self.write('2026-10-03-keep.md', '# Keep\n')
        self.app.store.update(name, open=True, theme='ember')
        self.app.store.update('2026-10-03-keep.md', open=False, theme='moss')
        note = FakeNote(self.app, name)
        self.app.library_window = object()
        revision = self.revision(name)
        with mock.patch('os.unlink', wraps=os.unlink) as unlink, mock.patch('os.remove', wraps=os.remove) as remove:
            result = self.trash(name, 'trash-groceries-0001', revision)
        self.assertEqual(result, self.moved(name, 'trash-groceries-0001'))
        self.assertEqual(self.gio.moved, [self.root / name])
        self.assertFalse((self.root / name).exists())
        self.assertEqual((self.trash_dir / 'files' / name).read_text(encoding='utf-8'), '# Groceries\n\n- [ ] milk\n')
        removed = [Path(call.args[0]).name for call in unlink.call_args_list + remove.call_args_list]
        self.assertNotIn(name, removed)
        # Closed as after the GUI delete: the window goes with its saved state; the library refreshes.
        self.assertNotIn(name, self.app.notes)
        self.assertEqual(note.events, ['disposed'])
        self.assertEqual(json.loads(self.state.read_text()), {'2026-10-03-keep.md': {'open': False, 'theme': 'moss'}})
        self.assertNotIn(name, self.app.store.meta)
        self.assertEqual(self.app.refreshed, 1)
        self.assertEqual(self.app.errors, [])
        self.assertEqual([n['note_id'] for n in self.call(action='find')['notes']], ['2026-10-03-keep.md'])
        self.assertEqual(self.code(self.call(action='read', note_id=name)), 'not_found')
        self.assertEqual(self.api.journal.get('trash-groceries-0001')['status'], 'committed')

    def test_a_note_without_a_window_moves_too(self):
        name = self.write('a.md', 'Plain text\n')
        self.assertEqual(self.trash(name, 'trash-a-0001'), self.moved(name, 'trash-a-0001'))
        self.assertEqual(self.gio.moved, [self.root / name])
        self.assertEqual(self.app.refreshed, 0)

    def test_a_stale_revision_moves_nothing(self):
        name = self.write('a.md', '# Plan\n')
        stale = self.revision(name)
        self.write(name, '# Plan\n\nChanged in another editor\n')
        result = self.trash(name, 'trash-a-0001', stale)
        self.assertEqual(self.code(result), 'revision_conflict')
        self.assertEqual(result['error']['current_revision'], self.revision(name))
        self.assert_kept(name, '# Plan\n\nChanged in another editor\n')
        self.assertIsNone(self.api.journal.get('trash-a-0001'))

    def test_unsaved_edits_are_refused_and_never_saved(self):
        name = self.write('a.md', '# Draft\n')
        before = self.revision(name)
        note = FakeNote(self.app, name, dirty=True)
        for request_id, revision in (('trash-a-0001', before), ('trash-a-0002', None)):
            with self.subTest(read='before the edit' if revision else 'during the edit'):
                result = self.trash(name, request_id, revision)
                self.assertEqual(self.code(result), 'dirty_buffer')
                self.assertIn('current_revision', result['error'])
        self.assertIs(self.app.notes[name], note)
        self.assertEqual(note.events, [])
        self.assertEqual(note.source, '# Draft\nAn unsaved line\n')
        self.assert_kept(name, '# Draft\n')

    def test_a_note_open_for_editing_is_refused(self):
        name = self.write('a.md', '# Editing\n')
        note = FakeNote(self.app, name, editing=True)
        self.assertEqual(self.code(self.trash(name, 'trash-a-0001')), 'editing')
        self.assertIs(self.app.notes[name], note)
        self.assertEqual(note.events, [])
        self.assert_kept(name, '# Editing\n')

    def test_a_pending_gui_confirmation_is_refused(self):
        shown = self.write('shown.md', '# In a window\n')
        note = FakeNote(self.app, shown)
        revision = self.revision(shown)
        note.delete_pending = True
        self.assertEqual(self.code(self.trash(shown, 'trash-shown-0001', revision)), 'delete_pending')
        listed = self.write('listed.md', '# From the library\n')
        revision = self.revision(listed)
        self.app.delete_dialogs[listed] = object()
        self.assertEqual(self.code(self.trash(listed, 'trash-listed-0001', revision)), 'delete_pending')
        self.assertEqual(note.events, [])
        self.assert_kept(shown, '# In a window\n')
        self.assert_kept(listed, '# From the library\n')

    def test_unknown_invalid_and_outside_note_ids_move_nothing(self):
        outside = self.tmp / 'outside.md'
        outside.write_text('# Outside the notes folder\n')
        (self.root / 'link.md').symlink_to(outside)
        self.write('hard.md', '# Two names\n')
        os.link(self.root / 'hard.md', self.tmp / 'hard-elsewhere.md')
        (self.root / 'folder.md').mkdir()
        self.write('plain.txt', 'Not Markdown\n')
        codes = {'missing.md': 'not_found', '': 'invalid_request', 'n' * 253 + '.md': 'invalid_request',
                 7: 'invalid_request', None: 'invalid_request', '../outside.md': 'invalid_note',
                 'notes/../../outside.md': 'invalid_note', str(outside): 'invalid_note', '..': 'invalid_note',
                 'plain.txt': 'invalid_note', 'link.md': 'invalid_note', 'hard.md': 'invalid_note',
                 'folder.md': 'invalid_note', 'a.md\x00': 'invalid_note', 'a\x00.md': 'invalid_note'}
        for note_id, code in codes.items():
            with self.subTest(note_id=note_id):
                result = self.call(action='trash', note_id=note_id, expected_revision='rev_0', request_id='trash-x-0001')
                self.assertEqual(self.code(result), code)
        self.assertEqual(self.gio.moved, [])
        self.assertIsNone(self.api.journal.get('trash-x-0001'))
        self.assertEqual(outside.read_text(), '# Outside the notes folder\n')
        self.assertTrue((self.root / 'link.md').is_symlink())
        self.assertEqual((self.root / 'hard.md').stat().st_nlink, 2)
        self.assertTrue((self.root / 'folder.md').is_dir())

    def test_request_fields_are_checked_before_anything_moves(self):
        name = self.write('a.md', '# A\n')
        valid = self.request(name, 'trash-a-0001')

        def without(key):
            return {k: v for k, v in valid.items() if k != key}

        for request in (without('request_id'), dict(valid, request_id=''), dict(valid, request_id='-leading'),
                        dict(valid, request_id='has space'), dict(valid, request_id='a/b'),
                        dict(valid, request_id='x' * 129), dict(valid, request_id=12345678),
                        without('expected_revision'), dict(valid, expected_revision=''),
                        dict(valid, expected_revision='r' * 129), dict(valid, expected_revision=None),
                        without('note_id'), dict(valid, path=str(self.root / name)), dict(valid, text='more'),
                        dict(valid, tasks=[]), dict(valid, permanent=True)):
            with self.subTest(request=request):
                self.assertEqual(self.code(self.api.handle(request)), 'invalid_request')
        self.assert_kept(name, '# A\n')
        unknown = self.call(action='delete', note_id=name)
        self.assertEqual(unknown['error'], {'code': 'invalid_request',
                                            'message': 'Supported actions: find, read, append, replace, create, set_tasks, trash'})
        self.assertEqual(self.api.handle(valid), self.moved(name, 'trash-a-0001'))

    def test_an_exact_retry_replays_without_the_note(self):
        name = self.write('a.md', '# A\n')
        request = self.request(name, 'trash-a-0001')
        first = self.api.handle(dict(request))
        self.assertEqual(first, self.moved(name, 'trash-a-0001'))
        replay = dict(first, replayed=True)
        self.assertEqual(self.api.handle(dict(reversed(list(request.items())))), replay)
        # The user restores the note from Trash: the same request still replays and moves nothing.
        self.gio.restore(name, self.root / name)
        self.assertEqual(self.api.handle(dict(request)), replay)
        self.assertEqual(self.gio.moved, [self.root / name])
        self.assertTrue((self.root / name).exists())

    def test_a_request_id_belongs_to_one_request(self):
        first, second = self.write('a.md', '# A\n'), self.write('b.md', '# B\n')
        self.assertTrue(self.trash(first, 'shared-0001')['ok'])
        revision = self.revision(second)
        self.assertEqual(self.code(self.trash(second, 'shared-0001', revision)), 'request_id_conflict')
        self.assertEqual(self.code(self.call(action='append', note_id=second, expected_revision=revision,
                                             request_id='shared-0001', text='More')), 'request_id_conflict')
        appended = self.call(action='append', note_id=second, expected_revision=revision, request_id='append-b-0001',
                             text='More')
        self.assertTrue(appended['ok'], appended)
        self.assertEqual(self.code(self.trash(second, 'append-b-0001', appended['revision'])), 'request_id_conflict')
        self.assertEqual(self.gio.moved, [self.root / first])
        self.assertEqual((self.root / second).read_text(), '# B\n\nMore\n')


class InterruptedTrashTest(NotesCase):
    UNCERTAIN = {'code': 'request_uncertain', 'note_id': 'a.md',
                 'message': 'The note left the notes folder, but no matching copy is in the Trash; nothing was changed. '
                            'Tell the user instead of retrying'}

    def fail_once(self, request):
        """The request's first attempt: Gio fails, its journal entry stays prepared and nothing moves."""
        self.gio.failure = OSError(GIO_FAILURE)
        self.assertEqual(self.code(self.api.handle(dict(request))), 'io_error')
        self.gio.failure = None
        self.assertEqual(self.api.journal.get(request['request_id'])['status'], 'prepared')

    def test_a_request_cut_off_after_the_move_is_recovered_by_its_retry(self):
        # An older note of the same name is already in the Trash, so Gio files this one as a.2.md.
        self.gio(self.root / self.write('a.md', '# An older A\n'))
        name = self.write('a.md', '# A\n')
        request = self.request(name, 'trash-a-0001')
        with mock.patch.object(self.api.journal, 'finish', side_effect=sqlite3.OperationalError('disk I/O error')):
            self.assertEqual(self.code(self.api.handle(dict(request))), 'io_error')
        self.assertEqual(self.api.journal.get('trash-a-0001')['status'], 'prepared')
        self.assertFalse((self.root / name).exists())
        self.assertEqual((self.trash_dir / 'files/a.2.md').read_text(), '# A\n')
        recovered = self.api.handle(dict(request))
        self.assertEqual(recovered, self.moved(name, 'trash-a-0001', replayed=True, recovered=True))
        self.assertEqual(self.api.journal.get('trash-a-0001')['status'], 'committed')
        self.assertEqual(self.api.handle(dict(request)), recovered)
        self.assertEqual(self.gio.moved, [self.root / name] * 2)

    def test_a_note_that_left_the_folder_but_never_reached_the_trash_is_uncertain(self):
        self.app.library_window = object()
        for how, remove in (('moved-elsewhere', lambda path: os.rename(path, self.tmp / 'elsewhere.md')),
                            ('deleted-permanently', os.unlink)):
            with self.subTest(how):
                name = self.write('a.md', '# A\n')
                self.app.store.update(name, open=False, theme='moss')
                request = self.request(name, 'trash-a-' + how)
                self.fail_once(request)
                remove(self.root / name)
                self.assertEqual(self.api.handle(dict(request))['error'], self.UNCERTAIN)
                # Nothing is forgotten: the journal entry, the window state and the library stay as they were.
                self.assertEqual(self.api.journal.get(request['request_id'])['status'], 'prepared')
                self.assertEqual(json.loads(self.state.read_text())[name], {'open': False, 'theme': 'moss'})
        self.assertEqual((self.gio.moved, self.app.refreshed), ([], 0))
        self.assertFalse(self.trash_dir.exists())

    def test_look_alikes_in_the_trash_are_no_evidence(self):
        name = self.write('a.md', '# A\n')
        request = self.request(name, 'trash-a-0001')
        self.fail_once(request)
        os.rename(self.root / name, self.tmp / 'kept-elsewhere.md')
        (self.trash_dir / 'info').mkdir(parents=True)
        (self.trash_dir / 'files').mkdir()
        here, there = quote(str(self.root / name)), quote(str(self.tmp / 'other/a.md'))
        same = self.tmp / 'same.md'
        same.write_text('# A\n')
        (self.tmp / 'linked.trashinfo').write_text('[Trash Info]\nPath=%s\n' % here)
        look_alikes = {'a.md': (here, '# A\n\nChanged before it went to Trash\n'),   # this note, other content
                       'a.2.md': (there, '# A\n'),                                     # the same text from elsewhere
                       'a.3.md': (here, same),                                         # files/ copy is a symbolic link
                       'a.4.md': (None, '# A\n'),                                      # a .trashinfo without Path=
                       'a.5.md': (self.tmp / 'linked.trashinfo', '# A\n')}             # .trashinfo is a symbolic link
        for trashed, (original, content) in look_alikes.items():
            info = self.trash_dir / 'info' / (trashed + '.trashinfo')
            if isinstance(original, Path):
                info.symlink_to(original)
            else:
                info.write_text('[Trash Info]\n' + ('Path=%s\n' % original if original else '') + 'DeletionDate=2026-10-04T21:00:00\n')
            if isinstance(content, Path):
                (self.trash_dir / 'files' / trashed).symlink_to(content)
            else:
                (self.trash_dir / 'files' / trashed).write_text(content)
        self.assertEqual(self.api.handle(dict(request))['error'], self.UNCERTAIN)
        self.assertEqual(self.api.journal.get('trash-a-0001')['status'], 'prepared')
        # The note itself, moved to Trash outside Notes (a.6.md), is found past all of them.
        os.rename(self.tmp / 'kept-elsewhere.md', self.root / name)
        self.gio(self.root / name)
        self.assertTrue((self.trash_dir / 'files/a.6.md').exists())
        self.assertEqual(self.api.handle(dict(request)), self.moved(name, 'trash-a-0001', replayed=True, recovered=True))

    def test_notes_restarted_after_the_move_finishes_the_cleanup_on_retry(self):
        name = self.write('a.md', '# A\n')
        self.app.store.update(name, open=True)
        FakeNote(self.app, name)
        request = self.request(name, 'trash-a-0001')
        # Notes stops right after Gio moved the file: before its window, window state or journal were updated.
        with mock.patch.object(self.app, 'forget_trashed', side_effect=SystemExit('stopped')):
            self.assertRaises(SystemExit, self.api.handle, dict(request))
        self.assertIn(name, json.loads(self.state.read_text()))
        app = FakeApp(self.root, self.state)
        app.library_window = object()
        recovered = agent_api.NotesApi(app).handle(dict(request))
        self.assertEqual(recovered, self.moved(name, 'trash-a-0001', replayed=True, recovered=True))
        self.assertEqual(json.loads(self.state.read_text()), {})
        self.assertEqual(app.refreshed, 1)
        self.assertEqual(self.gio.moved, [self.root / name])

    def test_a_note_gone_from_disk_but_still_open_is_uncertain(self):
        name = self.write('a.md', '# A\n')
        note = FakeNote(self.app, name)
        request = self.request(name, 'trash-a-0001')
        self.fail_once(request)
        self.gio(self.root / name)          # moved to Trash outside Notes, by a file manager
        result = self.api.handle(dict(request))
        self.assertEqual(self.code(result), 'request_uncertain')
        self.assertIn('still open in a Notes window', result['error']['message'])
        self.assertIs(self.app.notes[name], note)
        self.assertEqual(note.events, [])
        self.assertEqual(self.api.journal.get('trash-a-0001')['status'], 'prepared')
        del self.app.notes[name]
        self.assertEqual(self.api.handle(dict(request)),
                         self.moved(name, 'trash-a-0001', replayed=True, recovered=True))

    def test_an_interrupted_request_whose_note_changed_is_uncertain(self):
        name = self.write('a.md', '# A\n')
        request = self.request(name, 'trash-a-0001')
        self.fail_once(request)
        self.write(name, '# A\n\nWritten after the failed move\n')
        self.assertEqual(self.code(self.api.handle(dict(request))), 'request_uncertain')
        self.assert_kept(name, '# A\n\nWritten after the failed move\n')
        self.assertEqual(self.trash(name, 'trash-a-0002'), self.moved(name, 'trash-a-0002'))


class FailedTrashTest(NotesCase):
    def setUp(self):
        super().setUp()
        self.name = self.write('a.md', '# Keep me\n')
        self.app.store.update(self.name, open=True, theme='moss')
        self.note = FakeNote(self.app, self.name)
        self.app.library_window = object()

    def assert_nothing_removed(self):
        self.assert_kept(self.name, '# Keep me\n')
        self.assertIs(self.app.notes[self.name], self.note)
        self.assertEqual(self.note.events, [])
        self.assertEqual(json.loads(self.state.read_text()), {self.name: {'open': True, 'theme': 'moss'}})
        self.assertEqual(self.app.store.meta, {self.name: {'open': True, 'theme': 'moss'}})
        self.assertEqual(self.app.refreshed, 0)
        self.assertEqual(self.app.errors, [])

    def test_a_gio_failure_removes_nothing_and_the_same_request_retries(self):
        request = self.request(self.name, 'trash-a-0001')
        self.gio.failure = OSError(GIO_FAILURE)
        result = self.api.handle(dict(request))
        self.assertEqual(self.code(result), 'io_error')
        self.assertNotIn('/home/user', result['error']['message'])
        self.assert_nothing_removed()
        self.gio.failure = None
        self.assertEqual(self.api.handle(dict(request)), self.moved(self.name, 'trash-a-0001'))
        self.assertEqual(self.note.events, ['disposed'])

    def test_a_move_gio_did_not_make_removes_nothing(self):
        with mock.patch.object(self.app.store, 'trash', return_value={'name': self.name, 'trashed': False}):
            self.assertEqual(self.code(self.trash(self.name, 'trash-a-0001')), 'io_error')
        self.assert_nothing_removed()

    def test_a_busy_note_removes_nothing(self):
        with open(self.root / self.name) as other_writer:
            fcntl.flock(other_writer, fcntl.LOCK_EX)
            self.assertEqual(self.code(self.trash(self.name, 'trash-a-0001')), 'io_error')
        self.assert_nothing_removed()

    def test_a_change_during_the_move_is_a_revision_conflict(self):
        revision = self.revision(self.name)
        real = self.app.store.trash

        def changed_first(name, snapshot):
            self.write(name, '# Changed while moving\n')
            return real(name, snapshot)

        with mock.patch.object(self.app.store, 'trash', changed_first):
            result = self.trash(self.name, 'trash-a-0001', revision)
        self.assertEqual(self.code(result), 'revision_conflict')
        self.assertEqual(result['error']['current_revision'], self.revision(self.name))
        self.assert_kept(self.name, '# Changed while moving\n')
        self.assertIs(self.app.notes[self.name], self.note)

    def test_a_change_while_reading_is_a_revision_conflict_with_the_current_revision(self):
        revision, real, calls = self.revision(self.name), self.app.store.api_snapshot, []
        message = 'The note changed while it was being read; nothing was moved. Read it again before deciding'

        def changing_once(name):
            calls.append(name)
            if len(calls) == 1:
                raise store.RevisionConflict('The note changed while it was being read; read it again')
            return real(name)

        with mock.patch.object(self.app.store, 'api_snapshot', changing_once):
            result = self.trash(self.name, 'trash-a-0001', revision)
        self.assertEqual(result['error'], {'code': 'revision_conflict', 'message': message, 'note_id': self.name,
                                           'current_revision': revision})
        # Still changing when read again: the conflict comes without a revision rather than with a wrong one.
        with mock.patch.object(self.app.store, 'api_snapshot', side_effect=store.RevisionConflict('Still changing')):
            result = self.trash(self.name, 'trash-a-0001', revision)
        self.assertEqual(result['error'], {'code': 'revision_conflict', 'message': message, 'note_id': self.name})
        self.assertIsNone(self.api.journal.get('trash-a-0001'))
        self.assert_nothing_removed()

    def test_a_window_state_failure_still_reports_the_move_and_shows_nothing(self):
        blocked = self.tmp / 'blocked'
        blocked.write_text('a file where the state folder should be')
        self.app.store.state = blocked / 'windows.json'
        self.assertEqual(self.trash(self.name, 'trash-a-0001'), self.moved(self.name, 'trash-a-0001'))
        self.assertEqual(self.note.events, ['disposed'])
        self.assertNotIn(self.name, self.app.store.meta)
        self.assertEqual(self.app.errors, [])
        self.assertEqual(self.app.refreshed, 1)


class GuiDeleteTest(NotesCase):
    """The confirmation dialog's path (Notes.delete_response) after forget_trashed was taken out of it."""
    def confirm(self, name, note, response=ACCEPT):
        dialog = FakeDialog(self.app, name, note)
        self.app.delete_dialogs[name] = self.app.delete_dialog = dialog
        if note:
            note.delete_pending = True
        self.app.delete_response(dialog, response)
        self.assertTrue(dialog.destroyed)
        self.assertEqual(self.app.delete_dialogs, {})
        return dialog

    def setUp(self):
        super().setUp()
        self.name = self.write('a.md', '# Confirmed\n')
        self.app.store.update(self.name, open=True)
        self.note = FakeNote(self.app, self.name)
        self.app.library_window = object()

    def test_confirming_moves_the_note_and_forgets_it_like_the_api(self):
        self.confirm(self.name, self.note)
        self.assertEqual(self.gio.moved, [self.root / self.name])
        self.assertNotIn(self.name, self.app.notes)
        self.assertEqual(self.note.events, ['disposed'])
        self.assertEqual(json.loads(self.state.read_text()), {})
        self.assertEqual((self.app.refreshed, self.app.errors), (1, []))

    def test_cancel_moves_nothing(self):
        self.confirm(self.name, self.note, CANCEL)
        self.assert_kept(self.name, '# Confirmed\n')
        self.assertFalse(self.note.delete_pending)
        self.assertEqual((self.note.events, self.app.refreshed), ([], 0))

    def test_a_window_state_failure_is_reported_after_the_move(self):
        blocked = self.tmp / 'blocked'
        blocked.write_text('a file where the state folder should be')
        self.app.store.state = blocked / 'windows.json'
        self.confirm(self.name, self.note)
        self.assertEqual(self.note.events, ['disposed'])
        self.assertEqual(self.app.errors, [('Note moved to Trash',
                                            'The note is in Trash, but its saved window state could not be updated.')])
        self.assertEqual(self.app.refreshed, 1)

    def test_a_gio_failure_is_reported_and_nothing_moves(self):
        self.gio.failure = OSError(GIO_FAILURE)
        self.confirm(self.name, self.note)
        self.assertEqual(self.app.errors, [('Could not move note to Trash', 'Nothing was moved. ' + GIO_FAILURE)])
        self.assert_kept(self.name, '# Confirmed\n')
        self.assertIs(self.app.notes[self.name], self.note)
        self.assertFalse(self.note.delete_pending)


class EmptyNotesTest(NotesCase):
    """An empty note (nothing but blank space) is not kept: closing its window moves it to Trash
    (Notes.trash_if_empty, from Note.hide_note), and the app's sweep (Notes.sweep_empty, at start and when the
    library opens) moves the empty notes that have no window. Notes with any text are never touched."""
    def setUp(self):
        super().setUp()
        self.app.library_window = object()

    def assert_trashed(self, *names):
        self.assertEqual(self.gio.moved, [self.root / name for name in names])
        for name in names:
            self.assertFalse((self.root / name).exists())
            self.assertNotIn(name, self.app.store.meta)

    def test_closing_an_empty_note_moves_it_to_trash_and_forgets_its_window(self):
        name = self.write('a.md', '')
        self.app.store.update(name, open=True, theme='moss')
        note = FakeNote(self.app, name)
        self.assertTrue(self.app.trash_if_empty(note))
        self.assert_trashed(name)
        self.assertNotIn(name, self.app.notes)
        self.assertEqual(note.events, ['disposed'])
        self.assertEqual(json.loads(self.state.read_text()), {})
        self.assertEqual((self.app.refreshed, self.app.errors), (1, []))

    def test_blank_space_is_empty(self):
        name = self.write('a.md', '  \n\n\t\n')
        self.assertTrue(self.app.trash_if_empty(FakeNote(self.app, name)))
        self.assert_trashed(name)

    def test_a_note_with_any_text_is_kept(self):
        for text in ('# Todo Gaggle', 'x', '- [ ] \n'):
            with self.subTest(text=text):
                name = self.write('a.md', text)
                note = FakeNote(self.app, name)
                self.assertFalse(self.app.trash_if_empty(note))
                self.assert_kept(name, text)
                self.assertEqual(note.events, [])

    def test_unsaved_or_pending_notes_are_kept(self):
        name = self.write('a.md', '')
        note = FakeNote(self.app, name)
        for attribute in ('dirty', 'delete_pending', 'deleted'):
            with self.subTest(attribute=attribute):
                setattr(note, attribute, True)
                self.assertFalse(self.app.trash_if_empty(note))
                setattr(note, attribute, False)
        self.assert_kept(name, '')

    def test_text_written_on_disk_after_the_window_read_it_is_kept(self):
        name = self.write('a.md', '')
        note = FakeNote(self.app, name)
        self.write(name, 'Written by another program\n')
        self.assertFalse(self.app.trash_if_empty(note))
        self.assert_kept(name, 'Written by another program\n')

    def test_a_failed_move_keeps_the_note_and_its_window(self):
        name = self.write('a.md', '')
        self.app.store.update(name, open=True)
        note = FakeNote(self.app, name)
        self.gio.failure = OSError(GIO_FAILURE)
        self.assertFalse(self.app.trash_if_empty(note))
        self.assertTrue((self.root / name).exists())
        self.assertIn(name, self.app.notes)
        self.assertEqual(note.events, [])
        self.assertTrue(self.app.store.meta[name]['open'])

    def test_the_sweep_moves_empty_notes_without_a_window_only(self):
        for name, text in (('1.md', ''), ('2.md', ' \n'), ('3.md', '# Kept\n'), ('4.md', ''), ('5.md', ''), ('6.md', 'x')):
            self.write(name, text)
            self.app.store.update(name, open=True)
        FakeNote(self.app, '4.md')
        self.app.delete_dialogs['5.md'] = object()
        (self.root / '7.md').write_bytes(b'\xff\xfe not UTF-8')
        self.assertEqual(sorted(self.app.sweep_empty()), ['1.md', '2.md'])
        self.assertEqual(sorted(self.gio.moved), [self.root / '1.md', self.root / '2.md'])
        self.assertEqual(sorted(self.app.store.meta), ['3.md', '4.md', '5.md', '6.md'])
        self.assertEqual(sorted(json.loads(self.state.read_text())), ['3.md', '4.md', '5.md', '6.md'])
        self.assertEqual(sorted(p.name for p in self.root.glob('*.md')), ['3.md', '4.md', '5.md', '6.md', '7.md'])

    def test_a_sweep_with_nothing_to_move_writes_nothing(self):
        self.write('a.md', '# Kept\n')
        self.assertEqual(self.app.sweep_empty(), [])
        self.assertFalse(self.state.exists())
        self.assertEqual(self.gio.moved, [])

    def test_a_failed_move_in_the_sweep_keeps_the_note(self):
        self.write('a.md', '')
        self.gio.failure = OSError(GIO_FAILURE)
        self.assertEqual(self.app.sweep_empty(), [])
        self.assertTrue((self.root / 'a.md').exists())

    def test_closing_a_window_and_the_start_of_the_app_use_them(self):
        source = (NOTES / 'app.py').read_text(encoding='utf-8')
        hide = source[source.index('    def hide_note('):source.index('    def cancel_timers(')]
        self.assertLess(hide.index('if self.dirty:return True'), hide.index('self.app.trash_if_empty(self)'))
        self.assertLess(hide.index('self.app.trash_if_empty(self)'), hide.index('self.app.checkpoint()'))
        startup = source[source.index('    def do_startup('):source.index('    def do_command_line(')]
        self.assertIn('self.sweep_empty()', startup)
        library = source[source.index('    def library(self):'):source.index('    def refresh_library(')]
        self.assertEqual(library.count('self.sweep_empty()'), 2)


class TrashLookupTest(NotesCase):
    """Where a retry looks for its note: the Trash folders Gio uses for the notes folder (store.trash_folders)."""
    def test_notes_on_the_home_filesystem_go_to_the_users_own_trash(self):
        self.assertEqual(store.trash_folders(str(self.root / 'a.md')), [(str(self.trash_dir), str(self.tmp / 'data'))])

    def test_notes_on_another_filesystem_go_to_the_trash_at_its_top(self):
        # A home on another filesystem (/proc) stands in for notes kept on a second drive. Paths only: nothing is read.
        with mock.patch.object(store, 'user_dirs', return_value=('/proc', str(self.tmp / 'data'))):
            folders = store.trash_folders(str(self.root / 'a.md'))
        top, uid = self.root, str(os.geteuid())
        while not os.path.ismount(top):
            top = top.parent
        self.assertEqual(folders[-1], (str(top / ('.Trash-' + uid)), str(top)))
        self.assertIn(folders[:-1], ([], [(str(top / '.Trash' / uid), str(top))]))

    def test_a_path_relative_to_the_top_of_that_filesystem_is_evidence(self):
        name = self.write('a.md', '# A\n')
        request = self.request(name, 'trash-a-0001')
        folder = self.tmp / ('.Trash-%d' % os.geteuid())

        def gio_on_that_filesystem(path):
            for place in ('info', 'files'):
                (folder / place).mkdir(parents=True, exist_ok=True)
            (folder / 'info/a.md.trashinfo').write_text('[Trash Info]\nPath=notes/a.md\nDeletionDate=2026-10-04T21:00:00\n')
            os.rename(path, folder / 'files/a.md')

        with mock.patch.object(store, 'trash_folders', return_value=[(str(folder), str(self.tmp))]):
            with mock.patch.object(store, 'system_trash', gio_on_that_filesystem), \
                    mock.patch.object(self.api.journal, 'finish', side_effect=sqlite3.OperationalError('disk I/O error')):
                self.assertEqual(self.code(self.api.handle(dict(request))), 'io_error')
            self.assertEqual(self.api.handle(dict(request)),
                             self.moved(name, 'trash-a-0001', replayed=True, recovered=True))


class ReplaceTest(NotesCase):
    def replace(self, name, request_id, text, revision=None):
        return self.call(action='replace', note_id=name, expected_revision=revision or self.revision(name),
                         request_id=request_id, text=text)

    def test_replaces_the_whole_note_and_refreshes_the_open_window(self):
        name = self.write('a.md', '# Old\n\n- [ ] milk\n')
        note = FakeNote(self.app, name)
        result = self.replace(name, 'replace-a-0001', '# New\n\nBody')
        self.assertTrue(result['ok'] and result['changed'] and not result['replayed'], result)
        self.assertEqual(((self.root / name).read_text(), note.source), ('# New\n\nBody\n', '# New\n\nBody\n'))
        self.assertEqual(note.events, ['refreshed'])
        self.assertEqual(result['revision'], self.revision(name))
        self.assertEqual(self.api.journal.get('replace-a-0001')['status'], 'committed')

    def test_stale_revision_and_dirty_buffer_change_nothing(self):
        name = self.write('a.md', '# A\n')
        stale = self.revision(name)
        self.write(name, '# A\n\nOutside\n')
        result = self.replace(name, 'replace-a-0001', 'X', stale)
        self.assertEqual(self.code(result), 'revision_conflict')
        self.assertEqual(result['error']['current_revision'], self.revision(name))
        self.assertIsNone(self.api.journal.get('replace-a-0001'))
        note = FakeNote(self.app, name, dirty=True)
        self.assertEqual(self.code(self.replace(name, 'replace-a-0002', 'X', 'rev_whatever')), 'dirty_buffer')
        self.assertEqual((self.root / name).read_text(), '# A\n\nOutside\n')
        self.assertTrue(note.dirty and 'An unsaved line' in note.source)

    def test_bad_text_is_refused(self):
        name = self.write('a.md', '# A\n')
        for text in (None, 5, '', '  \n', 'x' * 65537):
            self.assertEqual(self.code(self.replace(name, 'replace-a-0001', text)), 'invalid_request')
        self.assertEqual(self.code(self.call(action='replace', note_id=name, request_id='replace-a-0001', text='x')), 'invalid_request')

    def test_retry_replays_and_request_id_belongs_to_one_request(self):
        name = self.write('a.md', '# A\n')
        revision = self.revision(name)
        first = self.replace(name, 'replace-a-0001', 'B', revision)
        again = self.replace(name, 'replace-a-0001', 'B', revision)
        self.assertEqual(again, dict(first, replayed=True, current_revision=first['revision'], state_changed=False, dirty=False))
        self.assertEqual(self.code(self.replace(name, 'replace-a-0001', 'C', revision)), 'request_id_conflict')
        self.assertEqual(self.code(self.call(action='append', note_id=name, expected_revision=revision,
                                             request_id='replace-a-0001', text='B')), 'request_id_conflict')
        self.assertEqual((self.root / name).read_text(), 'B\n')

    def test_interrupted_replace_is_recovered_by_its_retry(self):
        name = self.write('a.md', '# A\n')
        revision = self.revision(name)
        with mock.patch.object(self.api.journal, 'finish', side_effect=sqlite3.OperationalError('cut off')):
            self.assertEqual(self.code(self.replace(name, 'replace-a-0001', 'B', revision)), 'io_error')
        result = self.replace(name, 'replace-a-0001', 'B', revision)
        self.assertTrue(result['ok'] and result['replayed'] and result['recovered'], result)
        self.assertEqual((self.root / name).read_text(), 'B\n')


class CreateTest(NotesCase):
    def create(self, request_id, text='# Fresh\n\nBody\n'):
        return self.call(action='create', request_id=request_id, text=text)

    def test_creates_a_note_without_opening_a_window_or_window_state(self):
        result = self.create('create-0001', '# Fresh\n\nBody')
        self.assertTrue(result['ok'] and result['created'] and not result['replayed'], result)
        name = result['note_id']
        self.assertRegex(name, r'^\d{4}-\d\d-\d\d-\d{6}-[0-9a-f]{6}\.md$')
        self.assertEqual((self.root / name).read_text(), '# Fresh\n\nBody\n')
        self.assertEqual(self.app.notes, {})
        self.assertNotIn(name, self.app.store.meta)
        self.assertFalse(self.state.exists())
        read = self.call(action='read', note_id=name)
        self.assertEqual((read['revision'], read['title']), (result['revision'], 'Fresh'))
        self.assertEqual([f.name for f in self.root.iterdir()], [name])

    def test_retry_returns_the_same_note_and_never_a_duplicate(self):
        first = self.create('create-0001')
        again = self.create('create-0001')
        self.assertEqual((again['note_id'], again['replayed']), (first['note_id'], True))
        self.assertEqual(len(list(self.root.glob('*.md'))), 1)
        # Even after the user moved it away the retry replays and creates nothing.
        (self.root / first['note_id']).unlink()
        gone = self.create('create-0001')
        self.assertTrue(gone['replayed'] and gone['state_changed'], gone)
        self.assertEqual(list(self.root.glob('*.md')), [])

    def test_request_id_belongs_to_one_request(self):
        self.assertTrue(self.create('create-0001')['ok'])
        self.assertEqual(self.code(self.create('create-0001', 'different')), 'request_id_conflict')
        self.assertEqual(len(list(self.root.glob('*.md'))), 1)

    def test_bad_requests_are_refused(self):
        for request in ({'text': 'x'}, {'request_id': 'bad id!', 'text': 'x'}, {'request_id': 'a1', 'text': 5},
                        {'request_id': 'a1'}, {'request_id': 'a1', 'text': 'x' * 65537},
                        {'request_id': 'a1', 'text': 'x', 'note_id': 'a.md'}):
            self.assertEqual(self.code(self.call(action='create', **request)), 'invalid_request')
        self.assertEqual(list(self.root.glob('*.md')), [])

    def test_interrupted_create_is_recovered_without_a_second_note(self):
        with mock.patch.object(self.api.journal, 'finish', side_effect=sqlite3.OperationalError('cut off')):
            self.assertEqual(self.code(self.create('create-0001')), 'io_error')
        (name,) = [f.name for f in self.root.glob('*.md')]
        result = self.create('create-0001')
        self.assertTrue(result['ok'] and result['replayed'] and result['recovered'], result)
        self.assertEqual((result['note_id'], len(list(self.root.glob('*.md')))), (name, 1))

    def test_prepared_request_before_the_file_was_written_creates_it_once(self):
        with mock.patch.object(self.app.store, 'create_checked', side_effect=OSError('cut off')):
            self.assertEqual(self.code(self.create('create-0001')), 'io_error')
        self.assertEqual(list(self.root.glob('*.md')), [])
        result = self.create('create-0001')
        self.assertTrue(result['ok'], result)
        self.assertEqual([f.name for f in self.root.glob('*.md')], [result['note_id']])


class OtherActionsTest(NotesCase):
    def test_find_read_append_and_set_tasks_still_work(self):
        name = self.write('2026-10-04-list.md', '# Shopping\n\n- [ ] milk\n- [x] eggs\n')
        self.write('2026-10-01-other.md', '# Other\n')
        note = FakeNote(self.app, name)
        found = self.call(action='find', query='SHOP')
        self.assertEqual((found['total'], found['notes'][0]['note_id'], found['notes'][0]['title']), (1, name, 'Shopping'))
        self.assertTrue(found['notes'][0]['open'])
        read = self.call(action='read', note_id=name)
        self.assertEqual([(t['text'], t['checked']) for t in read['tasks']], [('milk', False), ('eggs', True)])
        appended = self.call(action='append', note_id=name, expected_revision=read['revision'],
                             request_id='append-list-0001', text='- [ ] bread')
        self.assertTrue(appended['ok'] and appended['changed'], appended)
        text = '# Shopping\n\n- [ ] milk\n- [x] eggs\n\n- [ ] bread\n'
        self.assertEqual(((self.root / name).read_text(), note.source), (text, text))
        read = self.call(action='read', note_id=name)
        milk = read['tasks'][0]['task_id']
        checked = self.call(action='set_tasks', note_id=name, expected_revision=read['revision'],
                            request_id='tasks-list-0001', tasks=[{'task_id': milk, 'checked': True}])
        self.assertEqual(checked['changed_task_ids'], [milk])
        self.assertEqual((self.root / name).read_text(), text.replace('- [ ] milk', '- [x] milk'))
        self.assertEqual(self.gio.moved, [])


@unittest.skipUnless(importlib.util.find_spec('gi'), 'PyGObject is not installed')
class RealGioTrashTest(unittest.TestCase):
    NAME = '2026-10-04-gio.md'
    TEXT = '# Moved by Gio\n\n- [ ] restore me from Trash\n'
    CUT = 'cut ä%.md'          # Gio percent-encodes its Path= and numbers it 'cut ä%.2.md' beside an older copy

    def test_gio_moves_the_note_into_the_trash_of_a_temporary_home(self):
        with tempfile.TemporaryDirectory() as folder:
            tmp = Path(folder).resolve()
            for place in ('home', 'data', 'run', 'notes'):
                (tmp / place).mkdir(mode=0o700)
            if (tmp / 'home').stat().st_dev != (tmp / 'notes').stat().st_dev:
                self.skipTest('the temporary home and notes folder are on different filesystems')
            env = {'PATH': os.environ.get('PATH', '/usr/bin:/bin'), 'LANG': 'C.UTF-8', 'HOME': str(tmp / 'home'),
                   'XDG_DATA_HOME': str(tmp / 'data'), 'XDG_RUNTIME_DIR': str(tmp / 'run'), 'GIO_USE_VFS': 'local'}
            child = subprocess.run(
                [sys.executable, '-B', '-c', 'import sys; sys.path.insert(0, sys.argv[1]); import test_notes_api; '
                 'test_notes_api.gio_child(sys.argv[2])', str(Path(__file__).resolve().parent), str(tmp)],
                env=env, capture_output=True, text=True, timeout=60)
            self.assertEqual(child.returncode, 0, child.stderr)
            report = json.loads(child.stdout)
            self.assertEqual(report['failed']['error']['code'], 'io_error')
            self.assertTrue(report['kept_after_failure'])
            self.assertEqual(report['moved'], {'ok': True, 'action': 'trash', 'note_id': self.NAME,
                                               'request_id': 'gio-trash-0001', 'trashed': True, 'replayed': False})
            self.assertEqual((report['events'], report['open'], report['meta']), (['disposed'], False, False))
            self.assertFalse((tmp / 'notes' / self.NAME).exists())
            self.assertEqual((tmp / 'data/Trash/files' / self.NAME).read_text(encoding='utf-8'), self.TEXT)
            info = (tmp / 'data/Trash/info' / (self.NAME + '.trashinfo')).read_text().splitlines()
            self.assertEqual(info[0], '[Trash Info]')
            self.assertIn('Path=' + str(tmp / 'notes' / self.NAME), [unquote(line) for line in info])
            # A retry recovers only from a copy in that Trash: one Gio numbered and encoded is found, a note that
            # left the folder without Gio is uncertain.
            self.assertEqual(report['elsewhere']['error']['code'], 'request_uncertain')
            self.assertEqual(report['cut_off']['error']['code'], 'io_error')
            self.assertEqual(report['recovered'], {'ok': True, 'action': 'trash', 'note_id': self.CUT, 'request_id':
                                                   'gio-trash-0003', 'trashed': True, 'replayed': True, 'recovered': True})
            self.assertEqual(sorted(path.name for path in (tmp / 'data/Trash/files').iterdir()),
                             sorted([self.NAME, 'cut ä%.2.md', self.CUT]))
            self.assertEqual((tmp / 'data/Trash/files/cut ä%.2.md').read_text(), 'Cut off after the move\n')
            self.assertIn('Path=' + quote(str(tmp / 'notes' / self.CUT)),
                          (tmp / 'data/Trash/info/cut ä%.2.md.trashinfo').read_text().splitlines())
            self.assertTrue((tmp / 'elsewhere.md').exists())


def gio_child(folder):
    """RealGioTrashTest's child process, whose HOME, XDG_DATA_HOME and XDG_RUNTIME_DIR are inside folder. Two moves
    fail (the Trash folder is a file); then the identical request moves the note with Gio, while the other note,
    taken out of the notes folder without Gio, is uncertain on retry. Last, a request cut off after Gio moved its
    note (filed as 'cut ä%.2.md' beside an older copy) is recovered from the Trash. Prints a JSON report."""
    from gi.repository import GLib
    tmp = Path(folder).resolve()
    for place in (GLib.get_home_dir(), GLib.get_user_data_dir(), GLib.get_user_runtime_dir()):
        if not Path(place).resolve().is_relative_to(tmp):
            raise SystemExit('refusing to use a Trash outside the test folder: ' + place)
    store.system_trash, store.user_dirs = GIO_TRASH, GLIB_USER_DIRS
    app = FakeApp(tmp / 'notes', tmp / 'state/windows.json')
    api = agent_api.NotesApi(app)

    def request(name, request_id, text):
        (tmp / 'notes' / name).write_text(text, encoding='utf-8')
        return {'action': 'trash', 'note_id': name, 'request_id': request_id,
                'expected_revision': api.handle({'action': 'read', 'note_id': name})['revision']}

    name = RealGioTrashTest.NAME
    first = request(name, 'gio-trash-0001', RealGioTrashTest.TEXT)
    app.store.update(name, open=True)
    note = FakeNote(app, name)
    other = request('elsewhere.md', 'gio-trash-0002', 'Taken out of the notes folder\n')
    blocker = tmp / 'data/Trash'
    blocker.write_text('Gio cannot make its Trash folder here')
    failed, _ = api.handle(dict(first)), api.handle(dict(other))
    kept = (tmp / 'notes' / name).exists() and app.notes.get(name) is note and not note.events
    blocker.unlink()
    moved = api.handle(dict(first))
    os.rename(tmp / 'notes/elsewhere.md', tmp / 'elsewhere.md')
    elsewhere = api.handle(dict(other))
    (tmp / 'notes' / RealGioTrashTest.CUT).write_text('An older note of this name\n', encoding='utf-8')
    GIO_TRASH(tmp / 'notes' / RealGioTrashTest.CUT)
    cut = request(RealGioTrashTest.CUT, 'gio-trash-0003', 'Cut off after the move\n')
    with mock.patch.object(api.journal, 'finish', side_effect=sqlite3.OperationalError('disk I/O error')):
        cut_off = api.handle(dict(cut))
    recovered = api.handle(dict(cut))
    print(json.dumps({'failed': failed, 'kept_after_failure': kept, 'moved': moved, 'events': note.events,
                      'open': name in app.notes, 'meta': name in json.loads((tmp / 'state/windows.json').read_text()),
                      'elsewhere': elsewhere, 'cut_off': cut_off, 'recovered': recovered}))


def app_functions(*names, **namespace):
    """Top-level functions of notes_core.py (the GTK-free helpers app.py shares), compiled with only the names they use."""
    tree = ast.parse((NOTES / 'notes_core.py').read_text(encoding='utf-8'))
    body = [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in names]
    exec(compile(ast.Module(body=body, type_ignores=[]), str(NOTES / 'notes_core.py'), 'exec'), namespace)
    return namespace


class WindowTitleTest(unittest.TestCase):
    """Note windows are named by the note's own title plus a unique suffix, and found by that suffix."""
    ns = app_functions('name_suffix', 'window_title', 'title_key',
                       note_title=lambda lines: lines[0].lstrip('# ').strip() if lines else 'Empty note')

    def test_title_and_unique_suffix(self):
        wt = self.ns['window_title']
        self.assertEqual(wt('2026-10-16-123456-574233.md', '# OS Bugs\nbody'), 'OS Bugs \u00b7 574233')
        self.assertEqual(wt('2026-10-16-123456-aaaaaa.md', '# OS Bugs'), 'OS Bugs \u00b7 aaaaaa')

    def test_empty_note(self):
        wt = self.ns['window_title']
        self.assertEqual(wt('2026-10-16-123456-574233.md', ''), 'Empty note \u00b7 574233')
        self.assertEqual(wt('2026-10-16-123456-574233.md', '  \n '), 'Empty note \u00b7 574233')

    def test_long_title_is_cut(self):
        title = self.ns['window_title']('x-abc123.md', 'W' * 200)
        self.assertTrue(title.endswith(' \u00b7 abc123'))
        self.assertLess(len(title), 60)

    def test_key_survives_title_change(self):
        key, wt = self.ns['title_key'], self.ns['window_title']
        name = '2026-10-16-123456-574233.md'
        self.assertEqual(key(wt(name, 'Old first line')), key(wt(name, 'New first line')))
        self.assertEqual(key(wt(name, 'A \u00b7 B')), '574233')

    def test_other_windows_have_no_key(self):
        key = self.ns['title_key']
        self.assertIsNone(key('GoOSe Notes'))
        self.assertIsNone(key(None))
        self.assertNotEqual(key(self.ns['window_title']('a-111111.md', 'x')), key(self.ns['window_title']('a-222222.md', 'x')))


if __name__ == '__main__':
    unittest.main()
