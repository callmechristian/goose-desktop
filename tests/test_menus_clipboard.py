"""The clipboard history menu on the resident palette (goose-pick): what it shows, what each answer
does, and that the privacy handling still reaches the process it started (hide() and the presentation
check end it by pid and start time; the palette closes when that process does).

Nothing reaches the desktop or the user's history: the clipboard module's folders are temporary, the
history is synthetic, the picker is a scripted stand-in (or the real goose-pick talking to a socket in a
temporary folder), and every effect (copying, saving the clipboard, the compositor) is replaced.

    python3 -m unittest discover -s tests          # from the repo root
"""
import importlib.util
import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import threading
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'home/.local/lib/xhr1s-desktop/clipboard.py'
GOOSE_PICK = ROOT / 'home/.local/bin/goose-pick'
KIT = ROOT / 'home/.local/lib/goose-style'

spec = importlib.util.spec_from_file_location('clipboard_menus_under_test', SOURCE)
clipboard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(clipboard)

# A picker that records what it was started with, then behaves as `behaviour.json` (next to it) says:
# prints `out` and exits `status`, or waits for a signal (a SIGTERM ends it, as it ends goose-pick).
FAKE_PICKER = '''#!/usr/bin/python3 -I
import json, os, sys, time
here = os.path.dirname(os.path.abspath(__file__))
behaviour = json.load(open(os.path.join(here, 'behaviour.json')))
data = b'' if '--prompt-only' in ' '.join(sys.argv) else sys.stdin.buffer.read()
with open(os.path.join(here, 'record.json.tmp'), 'w') as out:
    json.dump({'argv': sys.argv[1:], 'stdin': data.decode('utf-8'), 'pid': os.getpid(), 'env': dict(os.environ)}, out)
os.replace(os.path.join(here, 'record.json.tmp'), os.path.join(here, 'record.json'))
if behaviour.get('wait'):
    time.sleep(30)
sys.stdout.write(behaviour.get('out', ''))
sys.exit(behaviour.get('status', 0))
'''


class TrackedPopen(subprocess.Popen):
    """Popen that remembers its instances, so a test can close the pipes of a menu that ended in an
    error (the picker's process is gone; the pipes are left to the garbage collector in production)."""
    instances = []

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        TrackedPopen.instances.append(self)

    @classmethod
    def close_all(cls):
        for process in cls.instances:
            for pipe in (process.stdin, process.stdout, process.stderr):
                try:
                    if pipe:
                        pipe.close()
                except OSError:             # a flush into a pipe nobody reads
                    pass
        cls.instances.clear()


def png(width, height):
    return b'\x89PNG\r\n\x1a\n' + struct.pack('>I', 13) + b'IHDR' + struct.pack('>II', width, height) + b'\x08\x02\0\0\0'


class Case(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.folder = Path(self.temporary.name)
        runtime = self.folder / 'runtime'
        presentation = self.folder / 'presentation/status.json'
        presentation.parent.mkdir(parents=True, mode=0o700)
        presentation.write_text('{"active": false}\n')
        presentation.chmod(0o600)
        for name, value in (('RUNTIME', runtime), ('DATA_DIR', self.folder / 'data'), ('PRESENTATION', presentation)):
            patcher = mock.patch.object(clipboard, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.picker = self.folder / 'bin/fake-picker'
        self.picker.parent.mkdir(mode=0o700)
        self.picker.write_text(FAKE_PICKER)
        self.picker.chmod(0o700)
        patcher = mock.patch.object(clipboard, 'PICKER', self.picker)
        patcher.start()
        self.addCleanup(patcher.stop)
        patcher = mock.patch.object(clipboard.subprocess, 'Popen', TrackedPopen)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.addCleanup(TrackedPopen.close_all)
        self.behave(out='')
        # A session that is not there: nothing may reach it.
        environment = mock.patch.dict(os.environ, {'XDG_RUNTIME_DIR': str(self.folder / 'xdg')})
        environment.start()
        self.addCleanup(environment.stop)
        for name in ('WAYLAND_DISPLAY', 'DISPLAY', 'HYPRLAND_INSTANCE_SIGNATURE', 'DBUS_SESSION_BUS_ADDRESS'):
            os.environ.pop(name, None)

    def behave(self, **behaviour):
        (self.picker.parent / 'behaviour.json').write_text(json.dumps(behaviour))

    def record(self, timeout=5):
        path = self.picker.parent / 'record.json'
        deadline = time.monotonic() + timeout
        while not path.exists():
            if time.monotonic() > deadline:
                raise AssertionError('the picker never started')
            time.sleep(0.01)
        return json.loads(path.read_text())

    def forget(self):
        (self.picker.parent / 'record.json').unlink(missing_ok=True)

    def history(self, *items):
        """A synthetic history: texts, or (text, pinned), or a PNG's (width, height)."""
        history = clipboard.History()
        try:
            for item in items:
                if isinstance(item, tuple) and isinstance(item[0], int):
                    history.add(png(*item), 'image/png')
                else:
                    text, pinned = item if isinstance(item, tuple) else (item, False)
                    history.add(text.encode(), 'text/plain')
                    if pinned:
                        history.pin(history.db.execute('SELECT MAX(id) FROM entries').fetchone()[0])
        finally:
            history.close()


class ChooseTests(Case):
    def test_an_index_menu_runs_on_goose_pick_with_fuzzels_flags(self):
        self.behave(out='1\n')
        self.assertEqual(clipboard.choose(['One', 'Two'], 'Pick: '), 1)
        record = self.record()
        self.assertEqual(record['argv'], ['--dmenu', '--log-level=none', '--log-no-syslog', '--width=70', '--lines=14',
                                          '--goose-icon=clipboard', '--index', '--only-match', '--prompt=Pick: ', '--no-icons'])
        self.assertEqual(record['stdin'], 'One\nTwo\n')

    def test_icons_and_a_note_reach_the_palette(self):
        self.behave(out='0\n')
        clipboard.choose(['One', 'Two'], 'Pick? ', glyph='trash', icons=['x', 'trash'], message='A note.')
        record = self.record()
        self.assertEqual(record['argv'][5:], ['--goose-icon=trash', '--index', '--only-match', '--prompt=Pick? ', '--mesg=A note.'])
        self.assertEqual(record['stdin'], 'One\0icon\x1fx\nTwo\0icon\x1ftrash\n')

    def test_the_search_prompt_is_text_entry_with_its_own_verb(self):
        self.behave(out='  some words  \n')
        self.assertEqual(clipboard.choose([], 'Search history: ', query=True, glyph='search', verb='Search',
                                          placeholder='Search copied text…'), 'some words')
        record = self.record()
        self.assertEqual(record['argv'], ['--dmenu', '--log-level=none', '--log-no-syslog', '--width=70', '--lines=14',
                                          '--goose-icon=search', '--prompt-only=Search history: ', '--no-icons',
                                          '--goose-verb=Search', '--placeholder=Search copied text…'])
        self.assertEqual(record['stdin'], '')

    def test_typed_text_is_cut_to_256_characters(self):
        self.behave(out='x' * 300 + '\n')
        self.assertEqual(clipboard.choose([], 'Search history: ', query=True), 'x' * 256)

    def test_what_the_menu_answers(self):
        cases = {'the first row': ('0\n', 0, 0), 'another': ('1\n', 0, 1), 'Esc (goose-pick exits 2)': ('', 2, None),
                 'an error': ('', 1, None), 'a row that is not there': ('2\n', 0, None), 'text': ('Two\n', 0, None),
                 'a negative number': ('-1\n', 0, None), 'nothing': ('', 0, None)}
        for name, (out, status, expected) in cases.items():
            with self.subTest(name):
                self.behave(out=out, status=status)
                self.forget()
                self.assertEqual(clipboard.choose(['One', 'Two'], 'Pick: '), expected)
        self.behave(out='Esc\n', status=2)
        self.assertEqual(clipboard.choose([], 'Search history: ', query=True), None)

    def test_the_picker_is_started_with_the_sanitised_environment(self):
        # XDG_RUNTIME_DIR is how goose-pick finds the resident's socket; nothing else leaks in.
        with mock.patch.dict(os.environ, {'GOOSE_PICK_SOCKET': '/elsewhere', 'SECRET': 'x', 'LANG': 'C.UTF-8'}):
            self.behave(out='0\n')
            clipboard.choose(['One'], 'Pick: ')
        environment = self.record()['env']
        self.assertEqual(environment['XDG_RUNTIME_DIR'], str(self.folder / 'xdg'))
        self.assertEqual((environment['PATH'], environment['LANG']), ('/usr/bin', 'C.UTF-8'))
        self.assertFalse({'GOOSE_PICK_SOCKET', 'SECRET'} & set(environment))

    def test_what_was_copied_travels_on_the_pickers_stdin_only(self):
        # A command line is visible to every process of this user (and its arguments are logged by
        # some launchers); the history's text must never be one.
        self.history('ZEBRA-7f3c note about the invoice', ('PINNED-7f3c reminder', True))
        self.behave(out='', status=2)
        clipboard.menu()
        record = self.record()
        self.assertIn('ZEBRA-7f3c', record['stdin'])
        self.assertIn('PINNED-7f3c', record['stdin'])
        self.assertEqual([arg for arg in record['argv'] if '7f3c' in arg], [])

    def test_icons_that_do_not_match_the_rows_are_refused(self):
        with self.assertRaises(clipboard.ClipboardError):
            clipboard.choose(['One', 'Two'], 'Pick: ', icons=['x'])
        self.assertFalse((self.picker.parent / 'record.json').exists())

    def test_a_menu_opens_only_while_not_presenting(self):
        (self.folder / 'presentation/status.json').write_text('{"active": true}\n')
        with self.assertRaises(clipboard.ClipboardError):
            clipboard.choose(['One'], 'Pick: ')
        self.assertFalse((self.picker.parent / 'record.json').exists())


class PrivacyTests(Case):
    """The picker is recorded by pid and start time, and ended by hide() or the presentation check."""

    def run_choose(self, *args, **kwargs):
        outcome = {}

        def work():
            try:
                outcome['value'] = clipboard.choose(*args, **kwargs)
            except Exception as error:      # the test asserts on it
                outcome['error'] = error

        thread = threading.Thread(target=work)
        thread.start()
        self.addCleanup(thread.join, 10)
        return thread, outcome

    def test_the_recorded_identity_is_the_picker_and_goes_when_it_does(self):
        self.behave(wait=True)
        thread, outcome = self.run_choose(['One'], 'Pick: ')
        pid = self.record()['pid']
        marker = clipboard.RUNTIME / 'menu.json'
        deadline = time.monotonic() + 5
        while not marker.exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertEqual(json.loads(marker.read_text()), {'pid': pid, 'start_time': clipboard.process_start(pid)})
        clipboard.hide()
        thread.join(10)
        self.assertEqual(outcome, {'value': None})
        self.assertFalse(marker.exists())
        with self.assertRaises(ProcessLookupError):
            os.kill(pid, 0)

    def test_hide_ends_a_search_prompt_too(self):
        self.behave(wait=True)
        thread, outcome = self.run_choose([], 'Search history: ', query=True)
        self.record()
        clipboard.hide()
        thread.join(10)
        self.assertEqual(outcome, {'value': None})

    def test_hide_without_a_menu_does_nothing(self):
        clipboard.hide()
        marker = clipboard.RUNTIME / 'menu.json'
        clipboard.write_json(marker, {'pid': 2 ** 22 + 5, 'start_time': '1'})     # a process that is not there
        clipboard.hide()

    def test_hide_leaves_a_process_that_only_has_the_same_pid(self):
        self.behave(wait=True)
        thread, outcome = self.run_choose(['One'], 'Pick: ')
        pid = self.record()['pid']
        marker = clipboard.RUNTIME / 'menu.json'
        deadline = time.monotonic() + 5
        while not marker.exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        clipboard.write_json(marker, {'pid': pid, 'start_time': 'another process'})
        clipboard.hide()
        time.sleep(0.2)
        os.kill(pid, 0)                     # still there: the start time did not match
        clipboard.write_json(marker, {'pid': pid, 'start_time': clipboard.process_start(pid)})
        clipboard.hide()
        thread.join(10)
        self.assertEqual(outcome, {'value': None})

    def test_presentation_closes_the_menu_it_started(self):
        self.behave(wait=True)
        thread, outcome = self.run_choose(['One'], 'Pick: ')
        pid = self.record()['pid']
        (self.folder / 'presentation/status.json').write_text('{"active": true}\n')
        thread.join(10)
        self.assertIsInstance(outcome.get('error'), clipboard.ClipboardError)
        self.assertFalse((clipboard.RUNTIME / 'menu.json').exists())
        with self.assertRaises(ProcessLookupError):
            os.kill(pid, 0)


class Resident:
    """A stand-in for the resident launcher's socket: acknowledges a pick, answers it as told (or
    never) and reports when the connection ends."""

    def __init__(self, folder, answer=None):
        self.path = Path(folder) / 'goose-launcher/launcher.sock'
        self.path.parent.mkdir(mode=0o700, parents=True)
        self.answer = answer
        self.requests, self.ended = [], threading.Event()
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(str(self.path))
        self.server.listen(4)
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()

    def serve(self):
        while True:
            try:
                connection, _ = self.server.accept()
            except OSError:
                return
            with connection, connection.makefile('rb') as lines:
                try:
                    self.requests.append(json.loads(lines.readline()))
                    connection.sendall(b'{"ack":true}\n')
                    if self.answer is not None:
                        connection.sendall(json.dumps(self.answer).encode() + b'\n')
                    else:
                        lines.readline()        # until the client goes away (a reset is the same)
                except OSError:
                    pass
                self.ended.set()

    def close(self):
        self.server.close()


class PaletteTests(Case):
    """The real goose-pick, started the way the menu starts it, against a socket standing in for the
    resident: the request it sends, the answers it takes, and the palette's end when it is ended."""

    def setUp(self):
        super().setUp()
        patcher = mock.patch.object(clipboard, 'PICKER', GOOSE_PICK)
        patcher.start()
        self.addCleanup(patcher.stop)
        # goose-pick becomes fuzzel when no resident answers: here it could only become this, never
        # the real one (the menu's sanitised environment would not carry GOOSE_PICK_FUZZEL).
        nofuzzel = self.folder / 'bin/no-fuzzel'
        nofuzzel.write_text('#!/bin/sh\nexit 1\n')
        nofuzzel.chmod(0o700)
        real_env = clipboard.env
        patcher = mock.patch.object(clipboard, 'env', lambda: dict(real_env(), GOOSE_PICK_FUZZEL=str(nofuzzel)))
        patcher.start()
        self.addCleanup(patcher.stop)
        self.xdg = self.folder / 'xdg'
        self.xdg.mkdir(mode=0o700)

    def resident(self, answer=None):
        resident = Resident(self.xdg, answer)
        self.addCleanup(resident.close)
        return resident

    def test_the_request_names_the_menu(self):
        resident = self.resident({'index': 1})
        self.assertEqual(clipboard.choose(['One', 'Two'], 'Clipboard: ', icons=['pause', 'save'], message='A note.'), 1)
        request = resident.requests[0]
        self.assertEqual((request['op'], request['title'], request['icon'], request['text'], request['verb'], request['message']),
                         ('pick', 'Clipboard', 'clipboard', 'none', '', 'A note.'))
        self.assertEqual(request['rows'], [{'title': 'One', 'icon': 'pause'}, {'title': 'Two', 'icon': 'save'}])

    def test_the_search_prompt_asks_for_text(self):
        resident = self.resident({'text': 'invoice'})
        self.assertEqual(clipboard.choose([], 'Search history: ', query=True, glyph='search', verb='Search',
                                          placeholder='Search copied text…'), 'invoice')
        request = resident.requests[0]
        self.assertEqual((request['title'], request['icon'], request['text'], request['verb'], request['rows']),
                         ('Search history', 'search', 'only', 'Search', []))
        self.assertEqual(request['placeholder'], 'Search copied text…')

    def test_cancelling_is_none(self):
        self.resident({'cancel': True})
        self.assertIsNone(clipboard.choose(['One'], 'Pick: '))

    def test_hide_closes_the_palette_at_once(self):
        resident = self.resident()
        outcome = {}
        thread = threading.Thread(target=lambda: outcome.update(value=clipboard.choose(['One'], 'Pick: ')))
        thread.start()
        self.addCleanup(thread.join, 10)
        deadline = time.monotonic() + 5
        while not (clipboard.RUNTIME / 'menu.json').exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        while not resident.requests and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertTrue(resident.requests, 'the palette got the menu')
        started = time.monotonic()
        clipboard.hide()
        self.assertTrue(resident.ended.wait(2), 'the palette sees the connection end')
        # SIGTERM ends goose-pick at once; only a process that ignored it would wait for the SIGKILL, 0.5 s on.
        self.assertLess(time.monotonic() - started, 0.35)
        thread.join(10)
        self.assertEqual(outcome, {'value': None})
        self.assertFalse((clipboard.RUNTIME / 'menu.json').exists())

    def test_presentation_closes_the_palette_at_once(self):
        resident = self.resident()
        outcome = {}

        def work():
            try:
                clipboard.choose(['One'], 'Pick: ')
            except clipboard.ClipboardError as error:
                outcome['error'] = error

        thread = threading.Thread(target=work)
        thread.start()
        self.addCleanup(thread.join, 10)
        deadline = time.monotonic() + 5
        while not resident.requests and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertTrue(resident.requests)
        (self.folder / 'presentation/status.json').write_text('{"active": true}\n')
        self.assertTrue(resident.ended.wait(2))
        thread.join(10)
        self.assertIn('error', outcome)


class MenuTests(Case):
    """menu(): the rows, their glyphs and what each answer does, with `choose` scripted."""

    def setUp(self):
        super().setUp()
        self.shown, self.copied = [], []
        self.answers = []
        for name, value in (('status', lambda *args, **kwargs: {}), ('active_class', lambda: None)):
            patcher = mock.patch.object(clipboard, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        patcher = mock.patch.object(clipboard, 'copy_item', lambda history, identifier: self.copied.append(identifier))
        patcher.start()
        self.addCleanup(patcher.stop)

    def run_menu(self, *answers, manage=False):
        """clipboard.menu() with these answers in turn (an index, text for a search, or None)."""
        answers = list(answers)

        def choose(labels, prompt='Clipboard: ', query=False, **options):
            self.shown.append((labels, prompt, query, options))
            return answers.pop(0)

        with mock.patch.object(clipboard, 'choose', side_effect=choose):
            clipboard.menu(manage)
        self.assertEqual(answers, [], 'the menu asked for exactly the answers given')

    def test_the_history_menu(self):
        self.history('Meeting moved to Thursday 14:00', ('Invoice 2025-17 for the studio', True), (1920, 1080))
        self.run_menu(None)
        labels, prompt, query, options = self.shown[0]
        self.assertEqual(prompt, 'Clipboard: ')
        # The history first (what the menu opens for: the cursor starts on it), pinned items first, with
        # their star (a text marker works wherever the menu shows); then the controls.
        self.assertEqual(labels[:3], ['★ Invoice 2025-17 for the studio', 'PNG image · 1920 × 1080', 'Meeting moved to Thursday 14:00'])
        self.assertEqual(labels[3:], ['Pause collection', 'Save current clipboard', 'Search full text…',
                                      'Manage pins and remove items', 'Clear all history, including pins…'])
        self.assertEqual(options['icons'], ['file-text', 'image', 'file-text', 'pause', 'save', 'search', 'pin', 'trash'])
        # What the old prompt said after the dot, now the note under the rows (never a row's own text).
        self.assertEqual((options['message'], query), ('Browser copies are skipped automatically', False))
        self.assertEqual(len(options['icons']), len(labels))        # on every row

    def test_a_paused_collection_and_the_manage_mode_change_their_rows(self):
        clipboard.write_json(clipboard.DATA_DIR / 'preferences.json', {'paused': True})
        self.history('one')
        self.run_menu(None, manage=True)
        labels, _, _, options = self.shown[0]
        self.assertEqual((labels[1], labels[4]), ('Resume collection', 'Copy from history'))
        self.assertEqual((options['icons'][1], options['icons'][4]), ('play', 'copy'))

    def test_an_empty_history_still_has_its_controls(self):
        self.run_menu(None)
        labels, _, _, options = self.shown[0]
        self.assertEqual((len(labels), len(options['icons'])), (5, 5))

    def test_picking_an_item_copies_it(self):
        self.history('first', 'second')
        self.run_menu(0)                    # the first row: the newest item
        self.assertEqual(len(self.copied), 1)
        history = clipboard.History()
        try:
            self.assertEqual(history.body(self.copied[0])['body'], b'second')
        finally:
            history.close()

    def test_search_filters_the_rows_and_a_cancelled_search_ends_the_menu(self):
        self.history('apple pie', 'banana bread', 'apple juice')
        self.run_menu(3 + 2, 'apple', None)                 # Search full text…, after the 3 items
        self.assertEqual(self.shown[1][1:3], ('Search history: ', True))
        self.assertEqual(self.shown[1][3], {'glyph': 'search', 'verb': 'Search', 'placeholder': 'Search copied text…'})
        self.assertEqual(self.shown[2][0][:3], ['apple juice', 'apple pie', 'Pause collection'])
        self.shown.clear()
        self.run_menu(3 + 2, None)          # Esc in the prompt: nothing else is asked

    def test_clearing_asks_first_with_cancel_first(self):
        self.history('keep me', ('pinned too', True))
        self.run_menu(2 + 4, 0, None)       # Clear all history…, after the 2 items
        labels, prompt, _, options = self.shown[1]
        self.assertEqual((labels, prompt, options), (['Cancel', 'Clear all saved clipboard history'], 'Clear history? ',
                                                     {'glyph': 'trash', 'icons': ['x', 'trash']}))
        self.assertEqual(self.count(), 2)
        self.run_menu(2 + 4, None, None)    # Esc in the confirmation clears nothing
        self.assertEqual(self.count(), 2)
        self.run_menu(2 + 4, 1, None)
        self.assertEqual(self.count(), 0)

    def test_managing_an_item(self):
        self.history('one', ('two', True))
        # Manage (after the 2 items), then row 0, the pinned item: its menu, then back to the list (Cancel).
        self.run_menu(2 + 3, 0, 3, None)
        labels, prompt, _, options = self.shown[2]
        self.assertEqual((labels, prompt, options['icons']), (['Copy item', 'Unpin item', 'Remove item', 'Cancel'],
                                                              'Manage item: ', ['copy', 'pin', 'trash', 'x']))
        self.assertEqual(self.count(), 2)
        self.run_menu(2 + 3, 1, 1, None)    # pin the unpinned one
        history = clipboard.History()
        try:
            self.assertEqual([row['pinned'] for row in history.rows()], [1, 1])
        finally:
            history.close()
        self.run_menu(2 + 3, 0, 2, None)    # remove the first
        self.assertEqual(self.count(), 1)
        self.run_menu(1 + 3, 0, 0)          # copy it
        self.assertEqual(len(self.copied), 1)

    def count(self):
        history = clipboard.History()
        try:
            return history.counts()[0]
        finally:
            history.close()

    def test_every_glyph_is_in_the_icon_set(self):
        spec = importlib.util.spec_from_file_location('lucide', KIT / 'lucide.py')
        lucide = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(lucide)
        self.history('text', ('pinned', True), (10, 10))
        glyphs = set()
        for answers in ([None], [3 + 2, None], [3 + 4, None, None], [3 + 3, 0, None, None]):
            self.shown.clear()
            self.run_menu(*answers)
            for _, _, _, options in self.shown:
                glyphs |= {options.get('glyph', 'clipboard'), *options.get('icons', [])}
        self.run_menu(None, manage=True)
        glyphs |= set(self.shown[-1][3]['icons'])
        clipboard.write_json(clipboard.DATA_DIR / 'preferences.json', {'paused': True})
        self.run_menu(None)
        glyphs |= set(self.shown[-1][3]['icons'])
        self.assertEqual({glyph for glyph in glyphs if lucide.resolve(glyph) != glyph}, set())


if __name__ == '__main__':
    unittest.main()
