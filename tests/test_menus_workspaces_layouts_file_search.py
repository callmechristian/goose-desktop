"""The workspace, saved-layout and file-search menus on the resident palette (goose-pick): what each
menu asks (the arguments and rows goose-pick gets), how the answers are read (a chosen row, typed
text, an index, a cancel, an error), and the same menus through the real goose-pick against a fake
palette socket (the request the palette receives) or a fake fuzzel (no palette running).

Nothing reaches the desktop: every run gets a private runtime folder, no display and no session
bus; goose-pick is a recording stand-in (or the repo's own, talking to a socket in a temporary
folder), fuzzel a recording stand-in, the compositor a fake, and the home folder temporary.

    python3 -m unittest discover -s tests          # from the repo root
"""
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import re
import socket
import sys
import tempfile
import threading
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / 'home/.local/bin'
REAL_PICK = BIN / 'goose-pick'
KIT = ROOT / 'home/.local/lib/goose-style/lucide.py'
SEARCH_JS = ROOT / 'home/.local/lib/goose-launcher/Search.js'
LIVE_PICK = '/home/xhr1s/.local/bin/goose-pick'


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(name, loader)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module              # dataclasses resolve their module while loading
    loader.exec_module(module)
    return module


ws = load('menus_workspaces_under_test', BIN / 'desktop-workspaces')
lay = load('menus_layouts_under_test', BIN / 'desktop-layouts')
fs = load('menus_file_search_under_test', BIN / 'desktop-file-search')
CANONICAL = load('menus_kit_icons_under_test', KIT).CANONICAL

# Stands in for goose-pick: records its arguments and what it read, then answers as told.
FAKE_PICK = '''#!/usr/bin/python3 -I
import json, os, signal, sys
folder = os.environ['FAKE_PICK_DIR']
data = sys.stdin.buffer.read()
with open(os.path.join(folder, 'calls.jsonl'), 'a') as record:
    record.write(json.dumps({'argv': sys.argv[1:], 'stdin': data.decode('utf-8', 'surrogateescape')}) + '\\n')
queue = os.path.join(folder, 'answers.json')
answers = json.load(open(queue)) if os.path.exists(queue) else []
answer = answers.pop(0) if answers else {'status': 2}
json.dump(answers, open(queue, 'w'))
if answer.get('signal'):
    os.kill(os.getpid(), signal.SIGTERM)
sys.stdout.write(answer.get('out', ''))
sys.exit(answer.get('status', 0))
'''
# Stands in for fuzzel when goose-pick finds no palette: the same record, the answer in FAKE_FUZZEL_OUT.
FAKE_FUZZEL = '''#!/usr/bin/python3 -I
import json, os, sys
data = sys.stdin.buffer.read()
with open(os.path.join(os.environ['FAKE_PICK_DIR'], 'fuzzel.json'), 'w') as record:
    json.dump({'argv': sys.argv[1:], 'stdin': data.decode('utf-8', 'surrogateescape')}, record)
sys.stdout.write(os.environ.get('FAKE_FUZZEL_OUT', ''))
sys.exit(int(os.environ.get('FAKE_FUZZEL_STATUS', '0')))
'''


class Palette:
    """The resident palette's socket: each connection reads its request line, then gets the next
    scripted list of replies (the acknowledgement, then the answer) and waits for the client to
    hang up."""

    def __init__(self, path, *connections):
        self.path, self.script, self.requests = path, list(connections), []
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(path)
        self.server.listen(8)
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()

    def serve(self):
        while True:
            try:
                connection, _ = self.server.accept()
            except OSError:
                return
            with connection, connection.makefile('rb') as stream:
                connection.settimeout(10)
                line = stream.readline()
                if not line:
                    continue
                self.requests.append(json.loads(line))
                for message in self.script.pop(0) if self.script else [{'ack': True}, {'cancel': True}]:
                    connection.sendall(json.dumps(message).encode() + b'\n')
                try:
                    while connection.recv(4096):
                        pass
                except OSError:
                    pass

    def close(self):
        self.server.shutdown(socket.SHUT_RDWR)      # wakes the accept (close alone does not)
        self.server.close()
        self.thread.join(5)
        if os.path.exists(self.path):
            os.unlink(self.path)


class PickCase(unittest.TestCase):
    """A private runtime folder and environment for every test, and a recording goose-pick in
    place of the three tools' own, so no test can open a menu on the session's palette."""

    modules = (ws, lay, fs)

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = Path(self.tmp.name)
        self.socket = str(self.folder / 'launcher.sock')
        env = mock.patch.dict(os.environ, {
            'XDG_RUNTIME_DIR': str(self.folder), 'GOOSE_PICK_SOCKET': self.socket,
            'GOOSE_PICK_FUZZEL': str(self.folder / 'no-fuzzel'), 'FAKE_PICK_DIR': str(self.folder)})
        env.start()
        self.addCleanup(env.stop)
        for name in ('WAYLAND_DISPLAY', 'DISPLAY', 'HYPRLAND_INSTANCE_SIGNATURE', 'DBUS_SESSION_BUS_ADDRESS'):
            os.environ.pop(name, None)
        self.fake = self.folder / 'fake-goose-pick'
        self.fake.write_text(FAKE_PICK)
        self.fake.chmod(0o755)
        for module in self.modules:
            patch = mock.patch.object(module, 'GOOSE_PICK', str(self.fake))
            patch.start()
            self.addCleanup(patch.stop)
        self.palette = None
        self.addCleanup(self.close_palette)

    def close_palette(self):
        if self.palette:
            self.palette.close()
            self.palette = None

    def use_real_pick(self, *connections):
        """The repo's goose-pick, against a fake palette (scripted replies per connection)."""
        for module in self.modules:
            patch = mock.patch.object(module, 'GOOSE_PICK', str(REAL_PICK))
            patch.start()
            self.addCleanup(patch.stop)
        self.palette = Palette(self.socket, *connections)
        return self.palette

    def say(self, *items):
        """What the fake goose-pick answers, one item per menu: text (a chosen row, or typed), an
        int (an exit status), "cancel" or "term" (SIGTERM, as a click away does)."""
        queue = []
        for item in items:
            if item == 'cancel':
                queue.append({'status': 2})
            elif item == 'term':
                queue.append({'signal': True})
            elif isinstance(item, int):
                queue.append({'status': item})
            else:
                queue.append({'out': item + '\n'})
        (self.folder / 'answers.json').write_text(json.dumps(queue))

    def calls(self):
        path = self.folder / 'calls.jsonl'
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    @staticmethod
    def rows(call):
        return call['stdin'].split('\n')[:-1] if call['stdin'] else []


def pair(row):
    """A row line with its icon metadata, as a menu sends it."""
    return row[0] + '\0icon\x1f' + row[1]


# ---- desktop-workspaces ---------------------------------------------------------------------------
class FakeIPC:
    def __init__(self):
        self.focused, self.swaps, self.synced = [], [], []
        self.active = 3
        self.live = {1, 3, 42}

    def active_id(self):
        return self.active

    def live_ids(self):
        return set(self.live)

    def focus(self, number):
        self.focused.append(number)

    def sync(self, config):
        self.synced.append(config.read_text())

    def swap(self, first, second, names, config, apply=True):
        self.swaps.append((first, second, apply))
        return ('swapped', None) if apply else ('dry', 'workspace %d: 1 window on HDMI-A-1' % first)


class WorkspaceMenuTest(PickCase):
    def setUp(self):
        super().setUp()
        self.ipc = FakeIPC()
        self.notices = []
        self.manager = ws.WorkspaceManager(self.folder / 'state', self.folder / 'config/names.lua', self.ipc,
                                           notify=self.notices.append)
        self.manager.rename(3, 'Study', offline=True)
        self.numbers = [str(number) for number in (*range(1, 11), 42)]

    def chooser_rows(self):
        return [pair((row if row != '3' else '3 — Study', 'layers')) for row in self.numbers] + [
            pair(('Swap numbers…', 'repeat'))]

    def test_the_chooser_asks_for_a_workspace_by_number_or_name(self):
        self.say('3 — Study')
        self.manager.choose()
        (call,) = self.calls()
        self.assertEqual(call['argv'], ['--dmenu', '--prompt', 'Workspace: ', '--goose-icon=layers',
                                        '--goose-meta= — '])
        self.assertEqual(self.rows(call), self.chooser_rows())
        self.assertEqual(self.ipc.focused, [3])

    def test_a_workspace_is_layers_and_the_swap_row_is_an_action(self):
        self.say('cancel')
        self.manager.choose()
        glyphs = {row.partition('\0icon\x1f')[2] for row in self.rows(self.calls()[0])[:-1]}
        self.assertEqual(glyphs, {'layers'})
        self.assertTrue(self.rows(self.calls()[0])[-1].endswith('\0icon\x1frepeat'))

    def test_typed_numbers_and_names_still_work(self):
        for typed, expected in (('42', 42), ('Study', 3), ('99', 99), ('3 — Study', 3)):
            with self.subTest(typed=typed):
                self.say(typed)
                self.manager.choose()
                self.assertEqual(self.ipc.focused[-1], expected)
        self.say('3; os.execute("false")')
        with self.assertRaises(ws.WorkspaceError):
            self.manager.choose()

    def test_a_cancel_changes_nothing(self):
        for answer in ('cancel', 'term', 1):
            with self.subTest(answer=answer):
                self.say(answer)
                self.assertIsNone(self.manager.choose())
        self.assertEqual((self.ipc.focused, self.ipc.swaps, self.notices), ([], [], []))

    def test_the_swap_row_opens_the_swap_menu(self):
        self.say('Swap numbers…', '7')
        self.manager.choose()
        first, second = self.calls()
        self.assertNotIn('--goose-verb=Swap', first['argv'])        # Enter does not swap on every row here
        self.assertEqual(second['argv'][:4], ['--dmenu', '--prompt', 'Swap workspace 3 with… ', '--goose-icon=repeat'])
        self.assertEqual(self.ipc.swaps[-1][:2], (3, 7))
        self.assertEqual(self.ipc.focused, [])

    def test_the_swap_menu_swaps_on_every_row(self):
        self.say('2')
        message = self.manager.swap_with(None)
        (call,) = self.calls()
        # It leads with the glyph of the row that opens it (the swap's), its rows are workspaces.
        self.assertEqual(call['argv'], ['--dmenu', '--prompt', 'Swap workspace 3 with… ', '--goose-icon=repeat',
                                        '--goose-meta= — ', '--goose-verb=Swap'])
        # Every workspace but the current one (3, and its name); the swap row is the chooser's.
        self.assertEqual(self.rows(call), [pair((row, 'layers')) for row in self.numbers if row != '3'])
        self.assertEqual((self.ipc.swaps[-1][:2], self.notices), ((3, 2), [message]))

    def test_the_swap_menu_refuses_special_workspaces_typed_in(self):
        self.say('special:scratchpad')
        with self.assertRaisesRegex(ws.WorkspaceError, 'Special workspaces'):
            self.manager.swap_with(None)

    def test_rename_asks_for_text_starting_from_the_current_name(self):
        self.say('Library')
        with mock.patch.object(ws, 'IPC', lambda: self.ipc):
            code = ws.main(['--state-dir', str(self.folder / 'state'), '--config-file', str(self.folder / 'config/names.lua'),
                            'rename', '--id', '3'])
        self.assertEqual(code, 0)
        (call,) = self.calls()
        # Renaming's glyph, as Super+Space and Settings show "Rename workspace".
        self.assertEqual(call['argv'], ['--dmenu', '--prompt', 'Name workspace 3: ', '--goose-icon=pencil',
                                        '--search', 'Study', '--placeholder=Workspace name…', '--goose-verb=Rename'])
        self.assertEqual(call['stdin'], '')                          # a text prompt has no rows
        self.assertEqual(self.manager.load(), {3: 'Library'})
        self.assertEqual(len(self.ipc.synced), 1)

    def test_rename_of_an_unnamed_workspace_starts_empty(self):
        self.say('Mail')
        with mock.patch.object(ws, 'IPC', lambda: self.ipc):
            ws.main(['--state-dir', str(self.folder / 'state'), '--config-file', str(self.folder / 'config/names.lua'),
                     'rename', '--id', '4'])
        self.assertEqual(self.calls()[0]['argv'][4:6], ['--search', ''])
        self.assertEqual(self.manager.load(), {3: 'Study', 4: 'Mail'})

    def test_cancelling_the_rename_prompt_leaves_the_names(self):
        for answer in ('cancel', 'term'):
            self.say(answer)
            with mock.patch.object(ws, 'IPC', lambda: self.ipc):
                self.assertEqual(ws.main(['--state-dir', str(self.folder / 'state'), '--config-file',
                                          str(self.folder / 'config/names.lua'), 'rename', '--id', '3']), 0)
        self.assertEqual(self.manager.load(), {3: 'Study'})

    def test_an_empty_answer_is_refused_as_before(self):
        self.say('')
        with mock.patch.object(ws, 'IPC', lambda: self.ipc), mock.patch.object(sys, 'stderr'):
            code = ws.main(['--state-dir', str(self.folder / 'state'), '--config-file', str(self.folder / 'config/names.lua'),
                            'rename', '--id', '3'])
        self.assertEqual(code, 1)
        self.assertEqual(self.manager.load(), {3: 'Study'})

    def test_exit_statuses(self):
        self.say(3)
        with self.assertRaisesRegex(ws.WorkspaceError, 'Cannot open the workspace chooser'):
            self.manager.choose()
        with mock.patch.object(ws, 'GOOSE_PICK', str(self.folder / 'missing')):
            with self.assertRaisesRegex(ws.WorkspaceError, 'goose-pick is not installed'):
                self.manager.choose()

    def test_the_kit_has_the_glyphs(self):
        self.assertLessEqual({ws.WORKSPACE_GLYPH, ws.SWAP_GLYPH}, CANONICAL)

    def test_a_named_workspace_row_splits_at_the_separator(self):
        self.assertIn(f'3{ws.NAME_SEPARATOR}Study', self.manager.entries())

    def test_the_real_goose_pick_shows_the_chooser_on_the_palette(self):
        palette = self.use_real_pick([{'ack': True}, {'index': 2}])
        self.manager.choose()
        (request,) = palette.requests
        self.assertEqual((request['title'], request['text'], request['icon'], request['verb']),
                         ('Workspace', 'allow', 'layers', ''))
        self.assertNotIn('selected', request)
        self.assertEqual(request['rows'][2], {'title': '3', 'subtitle': 'Study', 'icon': 'layers'})
        self.assertEqual(request['rows'][-1], {'title': 'Swap numbers…', 'icon': 'repeat'})
        self.assertEqual(len(request['rows']), 12)
        self.assertEqual(self.ipc.focused, [3])
        self.assertEqual(self.calls(), [])                           # no fuzzel, no stand-in

    def test_a_name_with_the_separator_inside_keeps_its_note_whole(self):
        self.manager.rename(5, 'Plan — Q3', offline=True)
        palette = self.use_real_pick([{'ack': True}, {'index': 4}])
        self.manager.choose()
        (request,) = palette.requests
        self.assertEqual(request['rows'][4], {'title': '5', 'subtitle': 'Plan — Q3', 'icon': 'layers'})
        self.assertEqual(self.ipc.focused, [5])               # the answer is the whole row, not its parts

    def test_the_real_goose_pick_takes_typed_text_from_the_palette(self):
        self.use_real_pick([{'ack': True}, {'text': '42'}], [{'ack': True}, {'text': 'Study'}])
        self.manager.choose()
        self.manager.choose()
        self.assertEqual(self.ipc.focused, [42, 3])

    def test_the_real_goose_pick_renames_from_its_prompt_and_swaps_from_its_menu(self):
        palette = self.use_real_pick([{'ack': True}, {'text': 'Library'}], [{'ack': True}, {'index': 0}])
        with mock.patch.object(ws, 'IPC', lambda: self.ipc):
            ws.main(['--state-dir', str(self.folder / 'state'), '--config-file', str(self.folder / 'config/names.lua'),
                     'rename', '--id', '3'])
        self.manager.swap_with(None)
        rename, swap = palette.requests
        self.assertEqual((swap['title'], swap['verb'], swap['text'], swap['icon']), ('Swap workspace 3 with…', 'Swap', 'allow', 'repeat'))
        self.assertEqual(swap['rows'][0], {'title': '1', 'icon': 'layers'})
        self.assertEqual((rename['title'], rename['verb'], rename['text'], rename['query'], rename['placeholder'], rename['rows']),
                         ('Name workspace 3', 'Rename', 'only', 'Study', 'Workspace name…', []))
        self.assertEqual(self.ipc.swaps[-1][:2], (3, 1))
        self.assertEqual(self.manager.load(), {1: 'Library'})          # the name went with its workspace

    def test_without_the_palette_it_is_fuzzel(self):
        """No resident answers: goose-pick becomes fuzzel, the rows and --prompt as a plain menu had them."""
        fuzzel = self.folder / 'fuzzel'
        fuzzel.write_text(FAKE_FUZZEL)
        fuzzel.chmod(0o755)
        for module in self.modules:
            patch = mock.patch.object(module, 'GOOSE_PICK', str(REAL_PICK))
            patch.start()
            self.addCleanup(patch.stop)
        with mock.patch.dict(os.environ, {'GOOSE_PICK_FUZZEL': str(fuzzel), 'FAKE_FUZZEL_OUT': '3 — Study\n'}):
            self.manager.choose()
        call = json.loads((self.folder / 'fuzzel.json').read_text())
        self.assertEqual(call['argv'], ['--dmenu', '--prompt', 'Workspace: '])      # no --goose-* for fuzzel
        self.assertEqual(call['stdin'].split('\n')[:-1], self.chooser_rows())
        self.assertEqual(self.ipc.focused, [3])


# ---- desktop-layouts ------------------------------------------------------------------------------
class FakeLayouts:
    """What desktop-layouts.menu() asks of Layouts: stored names, no compositor, nothing written."""

    class ipc:
        @staticmethod
        def snapshot():
            return {'session': 'x' * 64, 'workspace': 2}

    def __init__(self, names=('Work', 'Gaming'), matched=3, skipped=1):
        self.names, self.matched, self.skipped = list(names), matched, skipped
        self.done = []

    def list(self):
        return [{'name': name, 'windows': 2} for name in self.names]

    def save(self, name, replace=False, captured=None):
        self.done.append(('save', name, replace))
        return {'name': name, 'saved': 2, 'workspace': 2}

    def preview(self, name, captured=None):
        return {'name': name, 'workspace': 2, 'matched': self.matched, 'windows': [],
                'skipped': [{'class': 'foot', 'slot': 1, 'reason': 'gone'}] * self.skipped}

    def apply(self, name, captured=None):
        self.done.append(('apply', name))
        return {'name': name, 'matched': self.matched, 'restored': self.matched, 'unchanged': 0, 'skipped': self.skipped, 'partial': 0}

    def delete(self, name):
        self.done.append(('delete', name))
        return {'deleted': name}

    def undo(self, captured=None):
        self.done.append(('undo',))
        return {'restored': 1, 'skipped': 0, 'complete': True}


ROOT_ROWS = [('Save layout', 'save'), ('Preview layout', 'eye'), ('Restore layout', 'rotate-ccw-clock'),
             ('Undo last restore', 'undo-2'), ('Delete layout', 'trash')]


class LayoutMenuTest(PickCase):
    def setUp(self):
        super().setUp()
        self.layouts = FakeLayouts()
        self.notices = []
        patch = mock.patch.object(lay, 'notify', lambda message, failure=False: self.notices.append(message))
        patch.start()
        self.addCleanup(patch.stop)

    def run_menu(self, *answers, layouts=None):
        self.say(*answers)
        return lay.menu(layouts or self.layouts)

    def test_the_menu_of_actions_has_each_ones_glyph_and_takes_no_typed_text(self):
        self.run_menu('cancel')
        (call,) = self.calls()
        self.assertEqual(call['argv'], ['--dmenu', '--prompt', 'Saved layouts: ', '--goose-icon=save', '--only-match'])
        self.assertEqual(self.rows(call), [pair(row) for row in ROOT_ROWS])

    def test_saving_asks_for_a_name_as_text(self):
        result = self.run_menu('Save layout', 'Evening')
        first, second = self.calls()
        self.assertEqual(second['argv'], ['--dmenu', '--prompt', 'Save layout: ', '--goose-icon=save',
                                          '--goose-verb=Save', '--placeholder=Layout name…'])
        self.assertEqual(second['stdin'], '')
        self.assertEqual(self.layouts.done, [('save', 'Evening', False)])
        self.assertEqual((result['name'], self.notices), ('Evening', ['Saved Evening: 2 floating windows.']))

    def test_an_empty_or_cancelled_name_saves_nothing(self):
        for answer in ('cancel', '', 'term'):
            self.assertIsNone(self.run_menu('Save layout', answer))
        self.assertEqual(self.layouts.done, [])

    def test_replacing_lists_cancel_first_and_cancel_keeps_the_layout(self):
        self.assertIsNone(self.run_menu('Save layout', 'work', 'Cancel'))
        confirm = self.calls()[2]
        self.assertEqual(confirm['argv'], ['--dmenu', '--prompt', 'Replace this saved layout? ', '--goose-icon=save',
                                           '--only-match'])
        self.assertEqual(self.rows(confirm), [pair(('Cancel', 'x')), pair(('Replace layout', 'save'))])
        self.assertEqual(self.layouts.done, [])

    def test_replacing_is_done_only_when_asked(self):
        self.run_menu('Save layout', 'work', 'Replace layout')
        self.assertEqual(self.layouts.done, [('save', 'work', True)])

    def test_the_destructive_row_is_never_first_nor_the_cursor_row_of_a_confirmation(self):
        self.run_menu('Delete layout', 'Work', 'cancel')
        self.run_menu('Restore layout', 'Work', 'cancel')
        self.run_menu('Save layout', 'Work', 'cancel')
        for call in self.calls():
            if call['argv'][2].endswith('? '):
                self.assertEqual(self.rows(call)[0].partition('\0')[0], 'Cancel', call['argv'][2])

    def test_deleting(self):
        self.assertIsNone(self.run_menu('Delete layout', 'Gaming', 'Cancel'))
        self.assertEqual(self.layouts.done, [])
        first, choice, confirm = self.calls()
        # The title and header glyph name the action, down to its confirmation; the names have no glyph.
        self.assertEqual(choice['argv'], ['--dmenu', '--prompt', 'Delete layout: ', '--goose-icon=trash', '--only-match'])
        self.assertEqual(self.rows(choice), ['Work', 'Gaming'])
        self.assertEqual(confirm['argv'], ['--dmenu', '--prompt', 'Delete this saved layout? ', '--goose-icon=trash',
                                           '--only-match'])
        self.assertEqual(self.rows(confirm), [pair(('Cancel', 'x')), pair(('Delete layout', 'trash'))])
        result = self.run_menu('Delete layout', 'Gaming', 'Delete layout')
        self.assertEqual((self.layouts.done, result), ([('delete', 'Gaming')], {'deleted': 'Gaming'}))

    def test_restoring_says_what_it_will_do(self):
        self.assertIsNone(self.run_menu('Restore layout', 'Work', 'Cancel'))
        self.assertEqual(self.layouts.done, [])
        _, choice, confirm = self.calls()
        self.assertEqual(choice['argv'][2:4], ['Restore layout: ', '--goose-icon=rotate-ccw-clock'])
        self.assertEqual(confirm['argv'], ['--dmenu', '--prompt', 'Restore 3 windows; skip 1? ',
                                           '--goose-icon=rotate-ccw-clock', '--only-match'])
        self.assertEqual(self.rows(confirm), [pair(('Cancel', 'x')), pair(('Restore layout', 'rotate-ccw-clock'))])
        self.run_menu('Restore layout', 'Work', 'Restore layout')
        self.assertEqual(self.layouts.done, [('apply', 'Work')])

    def test_previewing_and_undoing_ask_nothing_more(self):
        result = self.run_menu('Preview layout', 'Work')
        # Enter previews whichever layout it is on: the footer says so.
        self.assertEqual((len(self.calls()), self.calls()[1]['argv']),
                         (2, ['--dmenu', '--prompt', 'Preview layout: ', '--goose-icon=eye', '--goose-verb=Preview', '--only-match']))
        self.assertEqual(result['matched'], 3)
        self.run_menu('Undo last restore')
        self.assertEqual(self.layouts.done, [('undo',)])

    def test_no_verb_on_a_menu_whose_rows_differ(self):
        self.run_menu('Restore layout', 'Work', 'Restore layout')
        self.run_menu('Delete layout', 'Work', 'Delete layout')
        self.run_menu('Save layout', 'work', 'Replace layout')
        for call in self.calls():
            if call['argv'][2] != 'Save layout: ':
                self.assertFalse([arg for arg in call['argv'] if arg.startswith('--goose-verb')], call['argv'])

    def test_a_layout_may_be_named_like_an_action(self):
        # The names have no glyphs, whatever they are called: a layout "Cancel" is a name, not the Cancel row.
        layouts = FakeLayouts(names=('Cancel', 'Delete layout'))
        self.run_menu('Preview layout', 'Cancel', layouts=layouts)
        choice = self.calls()[1]
        self.assertEqual(self.rows(choice), ['Cancel', 'Delete layout'])
        self.assertEqual(self.notices[-1], '3 windows can be matched; 1 will be skipped.')

    def test_an_answer_that_is_not_a_row_means_nothing(self):
        self.assertIsNone(self.run_menu('delete everything'))
        self.assertIsNone(self.run_menu('Delete layout', 'Not a layout'))
        self.assertEqual(self.layouts.done, [])

    def test_a_cancel_anywhere_stops(self):
        for answers in (('cancel',), ('term',), (1,), ('Restore layout', 'cancel'), ('Delete layout', 'Work', 'term')):
            with self.subTest(answers=answers):
                self.assertIsNone(self.run_menu(*answers))
        self.assertEqual(self.layouts.done, [])

    def test_exit_statuses_and_a_missing_goose_pick(self):
        self.say(3)
        with self.assertRaisesRegex(lay.LayoutError, 'could not open'):
            lay.menu(self.layouts)
        with mock.patch.object(lay, 'GOOSE_PICK', str(self.folder / 'missing')):
            with self.assertRaisesRegex(lay.LayoutError, 'menu is unavailable'):
                lay.menu(self.layouts)

    def test_no_saved_layouts_is_said_not_asked(self):
        with self.assertRaisesRegex(lay.LayoutError, 'No saved layouts yet'):
            self.run_menu('Delete layout', layouts=FakeLayouts(names=()))
        self.assertEqual(len(self.calls()), 1)

    def test_the_command_line_menu_runs_the_same_flow(self):
        self.say('Preview layout', 'Work')
        with mock.patch.object(lay, 'Layouts', lambda: self.layouts), mock.patch.object(sys, 'stdout'):
            self.assertEqual(lay.main(['menu']), 0)
        self.assertEqual(len(self.calls()), 2)

    def test_the_kit_has_the_glyphs(self):
        self.assertLessEqual(set(lay.ACTION_GLYPHS.values()) | {lay.LAYOUT_GLYPH}, CANONICAL)
        self.assertEqual([label for label, _ in ROOT_ROWS], list(lay.ACTION_GLYPHS)[:5])

    def test_the_real_goose_pick_asks_the_palette(self):
        palette = self.use_real_pick(
            [{'ack': True}, {'index': 0}],                       # Save layout
            [{'ack': True}, {'text': 'Work'}],                   # the name
            [{'ack': True}, {'index': 1}])                       # Replace layout (second row: Cancel is first)
        result = lay.menu(self.layouts)
        root, name, confirm = palette.requests
        self.assertEqual((root['title'], root['text'], root['icon'], root['verb']), ('Saved layouts', 'none', 'save', ''))
        self.assertEqual(root['rows'], [{'title': label, 'icon': glyph} for label, glyph in ROOT_ROWS])
        self.assertEqual((name['title'], name['text'], name['verb'], name['placeholder'], name['rows']),
                         ('Save layout', 'only', 'Save', 'Layout name…', []))
        # A confirmation: Cancel first, no verb (Enter must not read "Replace" over Cancel), no typed text.
        self.assertEqual((confirm['title'], confirm['text'], confirm['verb']), ('Replace this saved layout?', 'none', ''))
        self.assertEqual(confirm['rows'], [{'title': 'Cancel', 'icon': 'x'}, {'title': 'Replace layout', 'icon': 'save'}])
        self.assertEqual(self.layouts.done, [('save', 'Work', True)])
        self.assertEqual(result['name'], 'Work')

    def test_the_real_goose_pick_first_row_of_a_confirmation_is_the_one_enter_picks_at_once(self):
        # Delete layout, Work, then the confirmation's row 0 (what Enter takes when it opens): Cancel.
        self.use_real_pick([{'ack': True}, {'index': 4}], [{'ack': True}, {'index': 0}], [{'ack': True}, {'index': 0}],
                           [{'ack': True}, {'index': 4}], [{'ack': True}, {'index': 0}], [{'ack': True}, {'index': 1}])
        self.assertIsNone(lay.menu(self.layouts))
        self.assertEqual(self.layouts.done, [])
        self.assertEqual(lay.menu(self.layouts), {'deleted': 'Work'})
        self.assertEqual(self.layouts.done, [('delete', 'Work')])

    def test_the_real_goose_pick_typed_text_is_never_a_choice(self):
        """A menu of rows only (--only-match): a palette answering typed text is a refusal, which
        reads as a cancel here, never as a row."""
        self.use_real_pick([{'ack': True}, {'text': 'Delete layout'}])
        self.assertIsNone(lay.menu(self.layouts))
        self.assertEqual(self.layouts.done, [])


# ---- desktop-file-search --------------------------------------------------------------------------
def tree(root, paths):
    for path in paths:
        target = Path(root, path)
        if path.endswith('/'):
            target.mkdir(parents=True, exist_ok=True)
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text('x')


class FileSearchMenuTest(PickCase):
    def setUp(self):
        super().setUp()
        self.home = self.folder / 'home'
        tree(self.home, ['Documents/Taxes/2025.pdf', 'Documents/Taxes/receipts/', 'Documents/resume.docx',
                         'Pictures/PHOTO.JPG', 'Projects/tools/backup.sh', 'notes.txt', 'music.flac', 'README'])
        (self.home / 'Projects/tools/backup.sh').chmod(0o755)
        self.policy = fs.load_policy(home=self.home)
        self.result = fs.scan(self.policy)
        self.labels = [entry.label for entry in self.result.entries]
        self.opened = []
        patch = mock.patch.object(fs, 'launch_selection', lambda result, entry, *, show_folder=False: self.opened.append(
            (entry.label, show_folder)))
        patch.start()
        self.addCleanup(patch.stop)
        patch = mock.patch.object(fs, 'notify', lambda message: self.opened.append(('notice', message)))
        patch.start()
        self.addCleanup(patch.stop)

    def index(self, label):
        return str(self.labels.index(label))

    def test_a_file_reads_as_its_name_then_its_folder_and_matches_its_path(self):
        Entry = fs.Entry
        for parts, directory, row, glyph in (
                (('Documents', 'Taxes', '2025.pdf'), False, '2025.pdf  ·  ~/Documents/Taxes\tDocuments/Taxes/2025.pdf', 'file-text'),
                (('notes.txt',), False, 'notes.txt  ·  ~\tnotes.txt', 'file-text'),
                (('Documents',), True, 'Documents  ·  ~\tDocuments/', 'goose-folder-documents'),
                (('Documents', 'Taxes'), True, 'Taxes  ·  ~/Documents\tDocuments/Taxes/', 'folder'),
                (('stuff',), True, 'stuff  ·  ~\tstuff/', 'folder'),
                (('Pictures', 'PHOTO.JPG'), False, 'PHOTO.JPG  ·  ~/Pictures\tPictures/PHOTO.JPG', 'file-image'),
                (('a', 'backup.tar.gz'), False, 'backup.tar.gz  ·  ~/a\ta/backup.tar.gz', 'file-archive'),
                (('a', 'Setup.AppImage'), False, 'Setup.AppImage  ·  ~/a\ta/Setup.AppImage', 'file-archive'),
                (('a', 'run.py'), False, 'run.py  ·  ~/a\ta/run.py', 'file-code'),
                (('a', 'song.flac'), False, 'song.flac  ·  ~/a\ta/song.flac', 'music'),
                (('a', 'clip.mkv'), False, 'clip.mkv  ·  ~/a\ta/clip.mkv', 'film'),
                (('a', 'README'), False, 'README  ·  ~/a\ta/README', 'file'),
                (('a', 'archive.unknownext'), False, 'archive.unknownext  ·  ~/a\ta/archive.unknownext', 'file'),
                (('Music', 'x', 'noext.'), False, 'noext.  ·  ~/Music/x\tMusic/x/noext.', 'file')):
            with self.subTest(parts=parts):
                entry = Entry(parts, 1, 2, directory)
                self.assertEqual((fs.file_row(entry), fs.file_glyph(entry)), (row, glyph))

    def test_the_glyphs_are_the_launchers_and_the_kits(self):
        javascript = SEARCH_JS.read_text()
        block = javascript[javascript.index('var fileGlyphs'):javascript.index('var homeFolders')]
        launcher = {extension: glyph for glyph, extensions in re.findall(r'\["([a-z-]+)",\s*"([a-z0-9 ]+)"\]', block)
                    for extension in extensions.split()}
        self.assertTrue(launcher)
        self.assertEqual(fs.FILE_GLYPHS, launcher)
        folders = javascript[javascript.index('var homeFolders'):javascript.index('function fileGlyph')]
        self.assertEqual(fs.HOME_FOLDER_GLYPHS, dict(re.findall(r'(\w+): "(goose-folder-[a-z]+)"', folders)))
        used = set(fs.FILE_GLYPHS.values()) | set(fs.HOME_FOLDER_GLYPHS.values()) | {
            'file', 'folder', 'folder-open', 'external-link', fs.SEARCH_GLYPH}
        self.assertLessEqual(used, CANONICAL)

    def test_the_results_menu(self):
        self.say('cancel')
        fs.menu(self.policy)
        (call,) = self.calls()
        self.assertEqual(call['argv'], ['--dmenu', '--index', '--only-match', '--log-level=none', '--log-no-syslog',
                                        '--prompt=Files> ', '--goose-icon=search', '--goose-meta=  ·  ',
                                        '--with-nth=1', '--match-nth=2', '--placeholder=Find a file or folder…',
                                        '--mesg=Visible home files and folders. Hidden and excluded folders are skipped.'])
        rows = self.rows(call)
        self.assertEqual(len(rows), len(self.result.entries))
        for row, entry in zip(rows, self.result.entries):
            self.assertEqual(row, fs.file_row(entry) + '\0icon\x1f' + fs.file_glyph(entry))
        self.assertEqual(self.opened, [])

    def test_the_answer_is_an_index_into_the_results(self):
        for label, name in (('Documents/Taxes/2025.pdf', '2025.pdf'), ('notes.txt', 'notes.txt'), ('README', 'README'),
                            ('Documents/', 'Documents')):
            for padding in ('', ' '):
                with self.subTest(label=label, padding=padding):
                    self.say(padding + self.index(label) + padding, 'cancel')
                    fs.menu(self.policy)
                    self.assertTrue(self.rows(self.calls()[-1])[0].startswith(('Open  ·  ' + name + '\0',
                                                                             'Open folder  ·  ' + name + '\0')))

    def test_invalid_answers_are_errors(self):
        for answer in ('abc', '-1', '1.5', str(len(self.labels)), '123456789', '٣'):
            with self.subTest(answer=answer):
                self.say(answer)
                with self.assertRaises(fs.SearchError):
                    fs.menu(self.policy)
        self.assertEqual(self.opened, [])

    def test_exit_statuses(self):
        for answer in ('cancel', 'term', 1):
            with self.subTest(answer=answer):
                self.say(answer)
                fs.menu(self.policy)
        self.say(4)
        with self.assertRaisesRegex(fs.SearchError, 'did not finish normally'):
            fs.menu(self.policy)
        with mock.patch.object(fs, 'GOOSE_PICK', str(self.folder / 'missing')):
            with self.assertRaisesRegex(fs.SearchError, 'could not start'):
                fs.menu(self.policy)
        self.assertEqual(self.opened, [])

    def test_a_file_is_opened_or_shown(self):
        self.say(self.index('Documents/Taxes/2025.pdf'), '0')
        fs.menu(self.policy)
        first, action = self.calls()
        self.assertEqual(action['argv'], ['--dmenu', '--index', '--only-match', '--log-level=none', '--log-no-syslog',
                                          '--prompt=File> ', '--goose-icon=file-text', '--goose-meta=  ·  '])
        self.assertEqual(self.rows(action), ['Open  ·  2025.pdf\0icon\x1fexternal-link',
                                             'Show in folder  ·  ~/Documents/Taxes\0icon\x1ffolder'])
        self.assertEqual(self.opened, [('Documents/Taxes/2025.pdf', False)])
        self.say(self.index('Documents/Taxes/2025.pdf'), '1')
        fs.menu(self.policy)
        self.assertEqual(self.opened[-1], ('Documents/Taxes/2025.pdf', True))

    def test_a_folder_is_opened_or_shown(self):
        self.say(self.index('Documents/Taxes/receipts/'), '0')
        fs.menu(self.policy)
        action = self.calls()[1]
        self.assertEqual(action['argv'][-3:], ['--prompt=Folder> ', '--goose-icon=folder', '--goose-meta=  ·  '])
        self.assertEqual(self.rows(action), ['Open folder  ·  receipts\0icon\x1ffolder-open',
                                             'Show in folder  ·  ~/Documents/Taxes\0icon\x1ffolder'])
        self.assertEqual(self.opened, [('Documents/Taxes/receipts/', False)])

    def test_a_home_folder_keeps_its_own_outline_in_the_action_menu(self):
        self.say(self.index('Documents/'), 'cancel')
        fs.menu(self.policy)
        self.assertIn('--goose-icon=goose-folder-documents', self.calls()[1]['argv'])
        self.assertEqual(self.rows(self.calls()[1])[1], 'Show in folder  ·  ~\0icon\x1ffolder')

    def test_a_script_can_only_be_shown(self):
        self.say(self.index('Projects/tools/backup.sh'), '0')
        fs.menu(self.policy)
        action = self.calls()[1]
        self.assertEqual(self.rows(action), ['Show in folder  ·  ~/Projects/tools\0icon\x1ffolder'])
        self.assertEqual(action['argv'][-1], '--mesg=Executable files and scripts are shown in the file manager.')
        self.assertIn('--prompt=File> ', action['argv'])
        self.assertEqual(self.opened, [('Projects/tools/backup.sh', True)])

    def test_cancelling_the_action_menu_opens_nothing(self):
        for answer in ('cancel', 'term'):
            self.say(self.index('notes.txt'), answer)
            fs.menu(self.policy)
        self.assertEqual(self.opened, [])

    def test_partial_results_say_so(self):
        original = fs.scan
        self.say('cancel')
        with mock.patch.object(fs, 'scan', lambda policy: original(policy, max_results=3)):
            fs.menu(self.policy)
        argv = self.calls()[0]['argv']
        self.assertIn('--prompt=Files> ', argv)             # the footer note says it, once
        self.assertIn('--mesg=Partial results: result limit.', argv)

    def test_nothing_to_list_is_said_not_asked(self):
        empty = self.folder / 'empty-home'
        empty.mkdir()
        fs.menu(fs.load_policy(home=empty))
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.opened[0][0], 'notice')

    def test_a_files_name_never_reaches_a_command_line(self):
        """Command lines are visible to every process: names travel on stdin only, even the chosen one."""
        tree(self.home, ['--index', 'Private/diagnosis-Zebra7.pdf'])
        result = fs.scan(self.policy)
        labels = [entry.label for entry in result.entries]
        for name in ('--index', 'Private/diagnosis-Zebra7.pdf'):
            with self.subTest(name=name):
                self.say(str(labels.index(name)), 'cancel')
                fs.menu(self.policy)
                results, action = self.calls()[-2:]
                for call, title in ((results, 'Files> '), (action, 'File> ')):
                    self.assertEqual([arg for arg in call['argv'] if arg.startswith('--prompt')], ['--prompt=' + title])
                    self.assertFalse([arg for arg in call['argv'] if 'Zebra7' in arg or 'Private' in arg])
                self.assertIn(name.rpartition('/')[2], self.rows(action)[0])

    def test_the_command_line_menu(self):
        self.say('cancel')
        with mock.patch.object(fs, 'load_policy', lambda: self.policy):
            self.assertEqual(fs.main(['menu']), 0)
        self.assertEqual(len(self.calls()), 1)

    def test_the_real_goose_pick_shows_name_and_folder_with_a_glyph_each(self):
        index = self.labels.index('Documents/Taxes/2025.pdf')
        palette = self.use_real_pick([{'ack': True}, {'index': index}], [{'ack': True}, {'index': 1}])
        fs.menu(self.policy)
        results, action = palette.requests
        self.assertEqual((results['title'], results['text'], results['icon'], results['verb'], results['placeholder']),
                         ('Files', 'none', 'search', '', 'Find a file or folder…'))
        self.assertEqual(results['message'], 'Visible home files and folders. Hidden and excluded folders are skipped.')
        self.assertEqual(results['rows'][index], {'title': '2025.pdf', 'subtitle': '~/Documents/Taxes', 'icon': 'file-text',
                                                  'search': 'Documents/Taxes/2025.pdf'})
        top = results['rows'][self.labels.index('Documents/')]
        self.assertEqual(top, {'title': 'Documents', 'subtitle': '~', 'icon': 'goose-folder-documents',
                               'search': 'Documents/'})
        self.assertEqual(len(results['rows']), len(self.labels))
        self.assertEqual((action['title'], action['text'], action['icon'], action['verb']), ('File', 'none', 'file-text', ''))
        self.assertEqual(action['rows'], [{'title': 'Open', 'subtitle': '2025.pdf', 'icon': 'external-link'},
                                          {'title': 'Show in folder', 'subtitle': '~/Documents/Taxes', 'icon': 'folder'}])
        self.assertEqual(self.opened, [('Documents/Taxes/2025.pdf', True)])
        self.assertEqual(self.calls(), [])

    def test_the_largest_list_the_scan_gives_still_reaches_the_palette(self):
        count = fs.MAX_RESULTS
        labels = ['file%05d.txt  ·  ~/some/folder/%d' % (number, number % 97) for number in range(count)]
        palette = self.use_real_pick([{'ack': True}, {'index': count - 1}])
        self.assertEqual(fs.choose(labels, 'Files> ', icons=['file-text'] * count, meta=fs.ROW_SEPARATOR), count - 1)
        (request,) = palette.requests
        self.assertEqual(len(request['rows']), count)
        self.assertEqual(request['rows'][-1], {'title': 'file19999.txt', 'subtitle': '~/some/folder/%d' % (19999 % 97),
                                              'icon': 'file-text'})
        self.assertEqual(self.calls(), [])

    def test_without_the_palette_it_is_fuzzel_with_rows_it_can_read(self):
        fuzzel = self.folder / 'fuzzel'
        fuzzel.write_text(FAKE_FUZZEL)
        fuzzel.chmod(0o755)
        for module in self.modules:
            patch = mock.patch.object(module, 'GOOSE_PICK', str(REAL_PICK))
            patch.start()
            self.addCleanup(patch.stop)
        with mock.patch.dict(os.environ, {'GOOSE_PICK_FUZZEL': str(fuzzel), 'FAKE_FUZZEL_OUT': '1\n'}):
            self.assertEqual(fs.choose(['a  ·  ~', 'b  ·  ~'], 'Files> ', 'note', icons=['file', 'folder'],
                                       meta=fs.ROW_SEPARATOR, placeholder='p'), 1)
        call = json.loads((self.folder / 'fuzzel.json').read_text())
        self.assertEqual(call['argv'], ['--dmenu', '--index', '--only-match', '--log-level=none', '--log-no-syslog',
                                        '--prompt=Files> ', '--placeholder=p', '--mesg=note'])
        self.assertEqual(call['stdin'], 'a  ·  ~\0icon\x1ffile\nb  ·  ~\0icon\x1ffolder\n')


class InstalledToolsTest(unittest.TestCase):
    def test_the_menus_open_the_goose_pick_the_repo_installs(self):
        """/home/xhr1s/.local/bin/goose-pick is home/.local/bin/goose-pick of this repo once deployed."""
        for module in (ws, lay, fs):
            self.assertEqual(module.GOOSE_PICK, LIVE_PICK, module.__name__)
        self.assertTrue(os.access(REAL_PICK, os.X_OK))

    def test_the_tools_run_no_other_menu_program(self):
        for name in ('desktop-workspaces', 'desktop-layouts', 'desktop-file-search'):
            self.assertNotRegex((BIN / name).read_text(), r'["\'](/usr/bin/)?fuzzel["\']', name)


if __name__ == '__main__':
    unittest.main()
