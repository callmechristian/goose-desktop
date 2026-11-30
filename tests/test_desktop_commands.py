"""desktop-commands as the resident launcher uses it: the rows it lists (entries apps|menu|actions|
keys, with what each row is run by), run-action (a window action applies only while the window the
palette opened over is still focused, checked and dispatched in one compositor call; the grid moves
fall back to the old moves before Hyprland has the grid; minimize and restoring the last minimized
window ask for a reload before Hyprland has window-minimize.lua), open-file (only a home file the
launcher lists, unchanged since), and menu|apps|actions|keys opening the resident palette when it
answers, the one-shot launcher otherwise.

Nothing reaches the desktop: the compositor is a scripted Lua stand-in for `hyprctl repl` (run
under lua5.4 and lua5.5), the resident launcher is a socket in a temporary folder, the home folder
is temporary, and launching, the one-shot launcher and `gio open` are replaced.

    python3 -m unittest discover -s tests          # from the repo root
"""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import threading
import time
import types
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'home/.local/bin/desktop-commands'


def load():
    loader = importlib.machinery.SourceFileLoader('desktop_commands_under_test', str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


dc = load()
# The repo's copies, never the installed ones.
dc.CATALOGUE = ROOT / 'home/.local/share/xhr1s-desktop/commands.json'
dc.FILE_SEARCH = ROOT / 'home/.local/bin/desktop-file-search'
dc.LUCIDE_FILE = ROOT / 'home/.local/lib/goose-style/lucide.py'
dc.GOOSE_PICK = ROOT / 'home/.local/bin/goose-pick'
COMMANDS = dc.load_catalogue()
LUAS = list(dict.fromkeys(os.path.realpath(path) for path in (shutil.which('lua5.4'), shutil.which('lua5.5'),
                                                               shutil.which('lua')) if path))

# Hyprland 0.56.2 as `hyprctl repl` answers desktop-commands: windows with the fields its Lua gives,
# the active one, dispatchers that are recorded instead of applied, and the grid (window-grid.lua)
# and minimize (window-minimize.lua: true, or false and why) when a test installs them. Requests
# are "<length>\n<code>"; answers "<length>\n<value>".
COMPOSITOR = r'''
local calls = {}
local function record(text) calls[#calls + 1] = text end
local function describe(name, spec)
    local keys = {}
    for key, value in pairs(spec) do
        if key ~= "window" then keys[#keys + 1] = key .. "=" .. tostring(value) end
    end
    table.sort(keys)
    if spec.window then keys[#keys + 1] = "window=" .. spec.window.address end
    return name .. " " .. table.concat(keys, ",")
end
local function dispatcher(name)
    return function(spec) return {name = name, spec = spec} end
end
windows = {}
active = nil
dispatch_ok = true
function window(address, fields)
    local w = {address = address, mapped = true, hidden = false, floating = true}
    for key, value in pairs(fields) do w[key] = value end
    windows[address] = w
end
function focus(address) active = address and windows[address] end
function take_calls()
    local text = table.concat(calls, ";")
    calls = {}
    return text
end
function grid(answer)
    desktop_grid = {
        move = function(direction, w) record("grid.move " .. direction .. " " .. w.address) return answer end,
        edge = function(direction, w) record("grid.edge " .. direction .. " " .. w.address) return answer end,
        resize = function(direction, w) record("grid.resize " .. direction .. " " .. w.address) return answer end,
    }
end
function minimizer(answer, reason)
    desktop_minimize = {
        minimize = function(w) record("minimize " .. w.address) return answer, reason end,
        restore_last = function(...)
            assert(select("#", ...) == 0, "restore_last takes no window")
            record("restore_last")
            return answer, reason
        end,
    }
end
function peeker(answer, reason)
    desktop_notes_peek = {
        toggle = function(...)
            assert(select("#", ...) == 0, "toggle takes no window")
            record("peek.toggle")
            return answer, reason
        end,
    }
end
hl = {
    get_active_window = function() return active end,
    dsp = {window = {move = dispatcher("move"), close = dispatcher("close"), float = dispatcher("float"),
                     fullscreen = dispatcher("fullscreen"), resize = dispatcher("resize")}},
    dispatch = function(d) record(describe(d.name, d.spec)) return {ok = dispatch_ok} end,
}
while true do
    local count = io.read("l")
    if not count then break end
    local code = io.read(tonumber(count))
    local chunk, problem = load("return " .. code, "=repl")
    if not chunk then chunk, problem = load(code, "=repl") end
    local text
    if chunk then
        local ok, value = pcall(chunk)
        text = ok and tostring(value) or ("error: " .. tostring(value))
    else
        text = "error: " .. problem
    end
    io.write(#text, "\n", text)
    io.flush()
end
'''


class Compositor:
    """COMPOSITOR in one interpreter, called like desktop-commands' ipc()."""

    def __init__(self, lua, folder):
        script = Path(folder) / 'compositor.lua'
        script.write_text(COMPOSITOR)
        self.process = subprocess.Popen([lua, str(script)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL)

    def __call__(self, code):
        data = code.encode()
        self.process.stdin.write(b'%d\n' % len(data) + data)
        self.process.stdin.flush()
        size = int(self.process.stdout.readline())
        answer = self.process.stdout.read(size).decode().strip()
        if answer.startswith('error:'):
            raise AssertionError(answer)
        return answer

    def close(self):
        self.process.kill()
        self.process.wait()
        self.process.stdin.close()
        self.process.stdout.close()


class Resident:
    """The resident launcher's socket: records each request and answers it with `reply` (None:
    no answer until the client hangs up)."""

    def __init__(self, path, events, reply=b'{"ack":true}\n'):
        self.path, self.events, self.reply, self.requests = path, events, reply, []
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(path)
        self.server.listen(4)
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()

    def serve(self):
        while True:
            try:
                connection, _ = self.server.accept()
            except OSError:
                return
            with connection, connection.makefile('rb') as stream:
                line = stream.readline()
                if not line:
                    continue
                request = json.loads(line)
                self.requests.append(request)
                self.events.append((request['op'] + ' ' + request.get('mode', '')).strip())
                if self.reply is None:
                    while connection.recv(4096):
                        pass
                else:
                    connection.sendall(self.reply)

    def close(self):
        self.server.shutdown(socket.SHUT_RDWR)      # wakes the accept (close alone does not)
        self.server.close()
        self.thread.join(5)
        os.unlink(self.path)


def tree(root, paths):
    for path in paths:
        target = Path(root, path)
        if path.endswith('/'):
            target.mkdir(parents=True, exist_ok=True)
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text('x')


def item(action):
    return next(entry for entry in COMMANDS if entry.get('action') == action)


APPS = [{'kind': 'app', 'value': None, 'label': 'Foot  ·  App', 'icon': 'terminal', 'id': 'foot.desktop',
         'fields': {'kind': 'app', 'title': 'Foot'}}]
# What minimize and restoring the last minimized window say before Hyprland has reloaded the config
# that loads window-minimize.lua (desktop-commands is live as soon as it is deployed).
NOT_LOADED = "^Minimize isn't loaded yet\\. Reload the desktop configuration with Super\\+Shift\\+R\\.$"


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = Path(self.tmp.name)
        # A private runtime folder and socket path, and no display: nothing can reach the session.
        environment = mock.patch.dict(os.environ, {
            'XDG_RUNTIME_DIR': str(self.folder), 'GOOSE_PICK_SOCKET': str(self.folder / 'launcher.sock'),
            'GOOSE_PICK_FUZZEL': str(self.folder / 'no-fuzzel'), 'HYPRLAND_INSTANCE_SIGNATURE': 'test-session'})
        environment.start()
        self.addCleanup(environment.stop)
        for name in ('WAYLAND_DISPLAY', 'DISPLAY'):
            os.environ.pop(name, None)
        self.patch('ipc', side_effect=AssertionError('unexpected compositor call'))
        self.patch('unfolding_pick', side_effect=AssertionError('unexpected one-shot launcher'))
        self.launched = []
        self.patch('launch', side_effect=lambda argv, managed=True: self.launched.append((argv, managed)))
        self.patch('app_entries', return_value=(APPS, ''))

    def patch(self, name, **kwargs):
        patcher = mock.patch.object(dc, name, **kwargs)
        value = patcher.start()
        self.addCleanup(patcher.stop)
        return value

    def main(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            status = dc.main(list(argv))
        return status, out.getvalue(), err.getvalue()

    def home(self, paths):
        """A temporary home folder that file search scans; `gio open` is recorded, not run."""
        home = self.folder / 'home'
        tree(home, paths)
        search = dc.load_file_search()
        policy = search.load_policy
        search.load_policy = lambda: policy(home=home)
        self.opened = []

        def run(argv, **kwargs):
            self.opened.append(argv)
            return subprocess.CompletedProcess(argv, 0)

        search.subprocess = types.SimpleNamespace(run=run, DEVNULL=subprocess.DEVNULL,
                                                  TimeoutExpired=subprocess.TimeoutExpired)
        self.patch('load_file_search', return_value=search)
        return home


class EntriesTest(Case):
    def payload(self, mode):
        status, out, err = self.main('entries', mode)
        self.assertEqual((status, err), (0, ''))
        return json.loads(out)

    def test_apps(self):
        payload = self.payload('apps')
        self.assertEqual((payload['mode'], payload['placeholder'], payload['message']), ('apps', 'Find an app…', ''))
        self.assertEqual(payload['entries'], [{'label': 'Foot  ·  App', 'icon': 'terminal', 'kind': 'app',
                                               'title': 'Foot', 'id': 'foot.desktop'}])
        self.assertNotIn('root', payload)

    def test_menu_rows_carry_what_runs_them(self):
        home = self.home(['Documents/report.pdf', 'Music/'])
        payload = self.payload('menu')
        self.assertEqual((payload['mode'], payload['placeholder']), ('menu', 'Find an app, file or action…'))
        info = os.stat(home)
        self.assertEqual(payload['root'], [info.st_dev, info.st_ino])
        rows = {}
        for row in payload['entries']:
            rows.setdefault(row['kind'], []).append(row)
            for field in ('label', 'icon', 'title'):
                self.assertIsInstance(row[field], str)
        self.assertEqual(set(rows), {'action', 'app', 'file', 'folder'})
        runnable = [entry['id'] for entry in COMMANDS if 'argv' in entry or 'action' in entry]
        self.assertEqual([row['id'] for row in rows['action']], runnable)
        self.assertEqual(rows['app'][0]['id'], 'foot.desktop')
        report = next(row for row in rows['file'] if row['title'] == 'report.pdf')
        info = os.lstat(home / 'Documents/report.pdf')
        self.assertEqual((report['path'], report['dev'], report['ino'], report['subtitle']),
                         (['Documents', 'report.pdf'], info.st_dev, info.st_ino, '~/Documents'))
        music = next(row for row in rows['folder'] if row['title'] == 'Music')
        self.assertEqual((music['path'], music['ino']), (['Music'], os.lstat(home / 'Music').st_ino))
        for row in rows['action'] + rows['app']:
            self.assertFalse({'path', 'dev', 'ino'} & set(row))

    def test_actions(self):
        payload = self.payload('actions')
        self.assertEqual((payload['mode'], payload['placeholder']), ('actions', 'Find an action…'))
        self.assertEqual({row['kind'] for row in payload['entries']}, {'action'})
        ids = [row['id'] for row in payload['entries']]
        self.assertEqual(len(ids), len(set(ids)))
        close = next(row for row in payload['entries'] if row['id'] == 'window.close')
        self.assertEqual((close['title'], close['subtitle']), (item('window.close')['title'], 'Windows'))
        self.assertNotIn('root', payload)

    def test_an_unchanged_list_is_only_said_unchanged(self):
        """With --unless and the list's own digest, only {"unchanged": true}: the resident keeps
        the list it has, and the menu's 2 MB never travel for nothing."""
        payload = self.payload('apps')
        digest = payload['digest']
        self.assertRegex(digest, '^[0-9a-f]{40}$')
        status, out, _ = self.main('entries', 'apps', '--unless', digest)
        self.assertEqual((status, json.loads(out)), (0, {'mode': 'apps', 'digest': digest, 'unchanged': True}))
        for other in ('0' * 40, 'not-a-digest'):
            status, out, _ = self.main('entries', 'apps', '--unless', other)
            self.assertEqual((status, json.loads(out)), (0, payload))
        self.patch('app_entries', return_value=(APPS + [dict(APPS[0], id='zz.desktop', label='Zz  ·  App')], ''))
        self.assertNotEqual(self.payload('apps')['digest'], digest, 'another list, another digest')

    def test_keys_rows_only_list(self):
        payload = self.payload('keys')
        self.assertEqual((payload['mode'], payload['placeholder']), ('keys', 'Find a shortcut…'))
        self.assertEqual({row['kind'] for row in payload['entries']}, {'shortcut'})
        for row in payload['entries']:
            self.assertFalse({'id', 'path', 'dev', 'ino'} & set(row))
            self.assertTrue(row['keys'])

    def test_the_notes_peek_is_found_by_what_it_does(self):
        """Super+Ctrl+N shows every open note and puts them back; the palette finds it by generic words."""
        entry = next(entry for entry in COMMANDS if entry['id'] == 'notes.peek')
        self.assertEqual((entry['category'], entry['keys'], entry['action']), ('Notes', ['Super+Ctrl+N'], 'notes.peek'))
        self.assertTrue({'notes', 'sticky notes', 'show notes', 'all notes', 'peek', 'overview', 'todo', 'board'}
                        <= set(entry['keywords']))
        self.assertIn('notes.peek', dc.ACTIONS)
        self.assertNotIn('notes.peek', dc.WINDOW_ACTIONS)
        row = next(row for row in self.payload('actions')['entries'] if row['id'] == 'notes.peek')
        self.assertEqual((row['title'], row['subtitle'], row['keys']),
                         ('Show all notes / put them back', 'Notes', ['Super+Ctrl+N']))
        self.assertIn('sticky notes', row['keywords'])
        guide = [row['title'] for row in self.payload('keys')['entries']]
        self.assertIn('Show all notes / put them back', guide)

    def test_minimize_and_restore_follow_maximize(self):
        """Super+H and Super+Shift+H, right after Super+M in the catalogue, the palette and the
        shortcuts guide. Only minimize is a window action: restoring targets no window."""
        at = [entry['id'] for entry in COMMANDS].index('window.maximize')
        self.assertEqual(COMMANDS[at + 1:at + 3], [
            {'id': 'window.minimize', 'category': 'Windows', 'title': 'Minimize window', 'keys': ['Super+H'],
             'keywords': ['hide', 'shrink', 'tuck', 'away'], 'action': 'window.minimize'},
            {'id': 'window.restore-last', 'category': 'Windows', 'title': 'Restore last minimized window',
             'keys': ['Super+Shift+H'],
             'keywords': ['unminimize', 'bring', 'back', 'show', 'window'], 'action': 'window.restore-last'}])
        self.assertIn('window.minimize', dc.WINDOW_ACTIONS)
        self.assertNotIn('window.restore-last', dc.WINDOW_ACTIONS)
        # The catalogue and desktop-commands ship together: an action this one lacked would leave
        # every list unable to load.
        self.assertLessEqual({entry['action'] for entry in COMMANDS if 'action' in entry}, dc.ACTIONS)

        rows = self.payload('actions')['entries']
        at = [row['id'] for row in rows].index('window.maximize')
        self.assertEqual([(row['id'], row['title'], row['subtitle'], row['keys'], row['icon'])
                          for row in rows[at + 1:at + 3]],
                         [('window.minimize', 'Minimize window', 'Windows', ['Super+H'], 'minimize-2'),
                          ('window.restore-last', 'Restore last minimized window', 'Windows', ['Super+Shift+H'],
                           'app-window')])
        guide = [row for row in self.payload('keys')['entries'] if row.get('subtitle') == 'Windows']
        at = [row['title'] for row in guide].index('Toggle maximized window')
        self.assertEqual([(row['title'], row['keys'], row['icon']) for row in guide[at + 1:at + 3]],
                         [('Minimize window', ['Super+H'], 'minimize-2'),
                          ('Restore last minimized window', ['Super+Shift+H'], 'app-window')])


@unittest.skipUnless(LUAS, 'needs lua')
class WindowActionTest(Case):
    """run-action's window actions against the scripted compositor."""

    def each(self, check):
        """check(compositor) under every Lua; windows 0xa (focused) and 0xb on workspace 2."""
        for lua in LUAS:
            with self.subTest(lua=lua):
                compositor = Compositor(lua, self.folder)
                self.addCleanup(compositor.close)
                with mock.patch.object(dc, 'ipc', side_effect=compositor):
                    compositor('window("0xa", {stable_id=101, pid=11, workspace={id=2}})')
                    compositor('window("0xb", {stable_id=202, pid=22, workspace={id=2}})')
                    compositor('focus("0xa")')
                    check(compositor)

    def refused(self, ident, message):
        with self.assertRaisesRegex(dc.CommandError, message):
            dc.run_action(ident, COMMANDS)

    def test_the_window_the_palette_opened_over(self):
        def check(compositor):
            dc.target_palette()                 # `desktop-commands menu`, before the palette opens
            self.assertEqual(compositor('desktop_palette_target.id'), '101')
            dc.run_action('window.close', COMMANDS)
            self.assertEqual(compositor('take_calls()'), 'close window=0xa')
            compositor('focus("0xb")')          # focus moved while the palette was open
            self.refused('window.close', 'Focus changed')
            self.assertEqual(compositor('take_calls()'), '')
            compositor('focus("0xa")')
            dc.run_action('window.float', COMMANDS)
            self.assertEqual(compositor('take_calls()'), 'float action=toggle,window=0xa')
        self.each(check)

    def test_pid_and_workspace_must_match_too(self):
        def check(compositor):
            for target in ('{id=101, pid=99, workspace=2}', '{id=101, pid=11, workspace=3}',
                           '{id=999, pid=11, workspace=2}', '{pid=11, workspace=2}'):
                compositor('desktop_palette_target = ' + target)
                self.refused('window.close', 'Focus changed')
            self.assertEqual(compositor('take_calls()'), '')
        self.each(check)

    def test_without_a_target(self):
        def check(compositor):
            self.refused('window.close', 'Focus a window')     # the palette never captured one
            compositor('focus(nil)')
            dc.target_palette()                                 # nothing focused: no target
            self.assertEqual(compositor('tostring(desktop_palette_target)'), 'nil')
            compositor('focus("0xa")')
            self.refused('window.close', 'Focus a window')
            self.assertEqual(compositor('take_calls()'), '')
        self.each(check)

    def test_grid_moves(self):
        def check(compositor):
            dc.target_palette()
            compositor('grid(true)')
            dc.run_action('window.nudge.left', COMMANDS)
            dc.run_action('window.move.up', COMMANDS)
            dc.run_action('window.resize.right', COMMANDS)
            self.assertEqual(compositor('take_calls()'), 'grid.move left 0xa;grid.edge up 0xa;grid.resize right 0xa')
            compositor('grid(false)')                           # at the edge already
            self.refused('window.nudge.left', 'did not move')
            self.refused('window.resize.left', 'not resized')
            compositor('focus("0xb")')
            self.refused('window.nudge.left', 'Focus changed')
            self.assertEqual(compositor('take_calls()'), 'grid.move left 0xa;grid.resize left 0xa')
        self.each(check)

    def test_moves_without_the_grid_are_the_old_ones(self):
        def check(compositor):
            dc.target_palette()
            dc.run_action('window.nudge.left', COMMANDS)
            dc.run_action('window.move.up', COMMANDS)
            dc.run_action('window.resize.down', COMMANDS)
            compositor('windows["0xa"].floating = false')
            dc.run_action('window.nudge.right', COMMANDS)
            self.assertEqual(compositor('take_calls()'), 'move relative=true,x=-40,y=0,window=0xa;'
                                                         'move direction=up,window=0xa;resize relative=true,x=0,y=40,window=0xa;'
                                                         'move direction=right,window=0xa')
        self.each(check)

    def test_a_refused_dispatch(self):
        def check(compositor):
            dc.target_palette()
            compositor('dispatch_ok = false')
            self.refused('window.close', 'not applied')
            self.refused('window.move.up', 'did not move')
        self.each(check)

    def test_the_one_shot_menu_keeps_its_own_capture(self):
        def check(compositor):
            captured = {'session': 'test-session', 'id': 101, 'pid': 11, 'workspace': 2}
            dc.execute(item('window.close'), COMMANDS, captured)
            self.assertEqual(compositor('take_calls()'), 'close window=0xa')
            compositor('focus("0xb")')
            with self.assertRaisesRegex(dc.CommandError, 'Focus changed'):
                dc.execute(item('window.close'), COMMANDS, captured)
            with self.assertRaisesRegex(dc.CommandError, 'Focus a window'):
                dc.execute(item('window.close'), COMMANDS, None)
        self.each(check)

    def test_minimize_takes_the_window_the_palette_opened_over(self):
        def check(compositor):
            dc.target_palette()
            compositor('minimizer(true)')
            dc.run_action('window.minimize', COMMANDS)
            # That very window: the module would take nil for whatever is active by then.
            self.assertEqual(compositor('take_calls()'), 'minimize 0xa')
            compositor('minimizer(false, "grouped")')
            self.refused('window.minimize', "^This window can't be minimized\\.$")
            self.assertEqual(compositor('take_calls()'), 'minimize 0xa')
            compositor('minimizer(true)')
            compositor('focus("0xb")')          # focus moved while the palette was open
            self.refused('window.minimize', 'Focus changed')
            compositor('focus("0xa")')
            compositor('desktop_palette_target = nil')
            self.refused('window.minimize', 'Focus a window')
            self.assertEqual(compositor('take_calls()'), '')
        self.each(check)

    def test_minimize_before_hyprland_has_the_module(self):
        def check(compositor):
            dc.target_palette()
            self.refused('window.minimize', NOT_LOADED)
            compositor('desktop_minimize = {restore_last = function() return true end}')
            self.refused('window.minimize', NOT_LOADED)
            compositor('focus("0xb")')          # the window is checked first
            self.refused('window.minimize', 'Focus changed')
            self.assertEqual(compositor('take_calls()'), '')
        self.each(check)

    def test_minimize_from_the_one_shot_menu(self):
        def check(compositor):
            compositor('minimizer(true)')
            captured = {'session': 'test-session', 'id': 101, 'pid': 11, 'workspace': 2}
            dc.execute(item('window.minimize'), COMMANDS, captured)
            self.assertEqual(compositor('take_calls()'), 'minimize 0xa')
            compositor('focus("0xb")')
            with self.assertRaisesRegex(dc.CommandError, 'Focus changed'):
                dc.execute(item('window.minimize'), COMMANDS, captured)
            self.assertEqual(compositor('take_calls()'), '')
        self.each(check)

    def test_restore_last_targets_no_window(self):
        """Restoring needs no window the menu opened over, or any window focused at all."""
        def check(compositor):
            compositor('minimizer(true)')
            dc.run_action('window.restore-last', COMMANDS)              # the palette captured nothing
            compositor('focus(nil)')
            dc.target_palette()
            dc.run_action('window.restore-last', COMMANDS)
            dc.execute(item('window.restore-last'), COMMANDS, None)     # the one-shot menu, no capture
            self.assertEqual(compositor('take_calls()'), 'restore_last;restore_last;restore_last')
        self.each(check)

    def test_restore_last_with_nothing_to_restore_or_no_module(self):
        def check(compositor):
            self.refused('window.restore-last', NOT_LOADED)
            compositor('desktop_minimize = {minimize = function() return true end}')
            self.refused('window.restore-last', NOT_LOADED)
            compositor('minimizer(false, "none")')
            self.refused('window.restore-last', '^No minimized window to restore\\.$')
            self.assertEqual(compositor('take_calls()'), 'restore_last')
        self.each(check)


    def test_the_notes_peek_targets_no_window(self):
        """Super+Ctrl+N's action toggles the peek, needing no window the menu opened over or any focused at all."""
        def check(compositor):
            compositor('peeker(true)')
            dc.run_action('notes.peek', COMMANDS)                       # the palette captured nothing
            compositor('focus(nil)')
            dc.target_palette()
            dc.run_action('notes.peek', COMMANDS)
            dc.execute(item('notes.peek'), COMMANDS, None)              # the one-shot menu, no capture
            self.assertEqual(compositor('take_calls()'), 'peek.toggle;peek.toggle;peek.toggle')
        self.each(check)

    def test_the_notes_peek_before_hyprland_has_the_module_or_when_it_says_no(self):
        def check(compositor):
            self.refused('notes.peek', "^Notes peek isn't loaded yet\\. Reload the desktop configuration with Super\\+Shift\\+R\\.$")
            compositor('desktop_notes_peek = {restore = function() return true end}')
            self.refused('notes.peek', "^Notes peek isn't loaded yet")
            compositor('peeker(false, "refused")')
            self.refused('notes.peek', '^The notes could not be shown\\.$')
            self.assertEqual(compositor('take_calls()'), 'peek.toggle')
        self.each(check)


class RunActionTest(Case):
    def test_commands_and_unknown_ids(self):
        self.assertEqual(self.main('run-action', 'help.commands')[0], 0)
        self.assertEqual(self.launched, [(['/home/xhr1s/.local/bin/desktop-commands', '--notify-errors', 'menu'],
                                          True)])
        for ident in ('no.such.action', 'window.split'):        # window.split only documents a key
            status, _, err = self.main('run-action', ident)
            self.assertEqual(status, 1)
            self.assertIn('no longer available', err)

    def test_the_shortcuts_guide_opens_on_the_resident(self):
        resident = self.patch('open_resident', return_value=True)
        guide = self.patch('show_keys')
        self.assertEqual(self.main('run-action', 'help.hotkeys')[0], 0)
        resident.assert_called_once_with('keys')
        guide.assert_not_called()
        resident.return_value = False
        self.main('run-action', 'help.hotkeys')
        guide.assert_called_once()

    def test_the_guides_plain_list_only_closes(self):
        """The shortcuts guide's plain list (no QML launcher): its rows only list, so Enter reads Close."""
        asked = []

        def run(argv, **kwargs):
            asked.append(argv)
            return subprocess.CompletedProcess(argv, 0, stdout='3\n')

        self.patch('unfolding_pick', side_effect=dc.LauncherUnavailable('no launcher'))
        with mock.patch.object(dc.subprocess, 'run', run):
            dc.show_keys(COMMANDS)
        self.assertIn('--goose-verb=Close', asked[0])
        self.assertIn('--goose-icon=keyboard', asked[0])
        self.assertEqual(self.launched, [])

    def test_logout_asks_through_goose_pick(self):
        asked = []

        def run(argv, **kwargs):
            asked.append((argv, kwargs['input']))
            return subprocess.CompletedProcess(argv, 0, stdout='1\n')

        with mock.patch.object(dc.subprocess, 'run', run):
            self.assertEqual(self.main('run-action', 'session.logout')[0], 0)
        argv, rows = asked[0]
        self.assertEqual(argv[0], str(dc.GOOSE_PICK))
        self.assertIn('--prompt=Close the session? ', argv)
        self.assertIn('--goose-icon=log-out', argv)
        self.assertNotIn('--no-icons', argv)
        self.assertFalse([arg for arg in argv if arg.startswith('--placeholder')])     # no search to name
        self.assertEqual(rows, 'Cancel\0icon\x1fprocess-stop\nLog out now\0icon\x1fsystem-log-out\n')
        self.assertEqual(self.launched, [(['/usr/bin/uwsm', 'stop'], False)])

    def test_logout_confirmation_on_the_palette(self):
        """The real goose-pick against a resident socket that answers "Log out now", then "Cancel"."""
        events = []
        resident = Resident(os.environ['GOOSE_PICK_SOCKET'], events, reply=b'{"ack":true}\n{"index":1}\n')
        self.addCleanup(resident.close)
        self.assertEqual(self.main('run-action', 'session.logout')[0], 0)
        self.assertEqual(self.launched, [(['/usr/bin/uwsm', 'stop'], False)])
        request = resident.requests[0]
        self.assertEqual((request['op'], request['title'], request['text'], request['icon']),
                         ('pick', 'Close the session?', 'none', 'log-out'))
        self.assertEqual(request['rows'], [{'title': 'Cancel', 'icon': 'process-stop'},
                                           {'title': 'Log out now', 'icon': 'system-log-out'}])
        resident.reply = b'{"ack":true}\n{"index":0}\n'
        self.assertEqual(self.main('run-action', 'session.logout')[0], 0)
        self.assertEqual(len(self.launched), 1)


class FileTokenResident:
    """The resident launcher's socket for open-file --token: hands out `held` for `token`, once."""

    def __init__(self, path, token, held):
        self.path, self.token, self.held, self.requests = path, token, held, []
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(path)
        self.server.listen(4)
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()

    def serve(self):
        while True:
            try:
                connection, _ = self.server.accept()
            except OSError:
                return
            with connection, connection.makefile('rb') as stream:
                request = json.loads(stream.readline())
                self.requests.append(request)
                if request.get('op') == 'file' and request.get('token') == self.token and self.held:
                    answer, self.held = {'file': self.held}, None
                else:
                    answer = {'error': 'That file is no longer waiting to open.'}
                connection.sendall(json.dumps(answer).encode() + b'\n')

    def close(self):
        if self.server.fileno() < 0:
            return                                  # closed already
        self.server.shutdown(socket.SHUT_RDWR)
        self.server.close()
        self.thread.join(5)
        os.unlink(self.path)


class OpenFileTest(Case):
    def setUp(self):
        super().setUp()
        self.root = self.home(['Documents/report.txt', 'Documents/run.sh', 'Documents/tool.py', 'Other/report.txt',
                               'Projects/app/node_modules/pkg/index.js', '.ssh/id', 'archive/old.txt', 'Music/'])
        (self.root / 'Documents/run.sh').chmod(0o755)
        (self.folder / 'outside.txt').write_text('x')
        payload = dc.entries_payload('menu', COMMANDS)
        self.rows = {'/'.join(row['path']): row for row in payload['entries'] if 'path' in row}
        self.identity = payload['root']

    def open_row(self, path):
        """As the resident runs a chosen file row (C6)."""
        row = self.rows[path]
        return self.main('open-file', '--root', '%d:%d' % tuple(self.identity), '--entry',
                         '%d:%d' % (row['dev'], row['ino']), '--kind', row['kind'], '--', *row['path'])

    def open_path(self, parts, kind='file', root=None):
        """A request for a path the launcher never listed, with its true identity."""
        info = os.lstat(self.root.joinpath(*parts))
        return self.main('open-file', '--root', root or '%d:%d' % tuple(self.identity), '--entry',
                         f'{info.st_dev}:{info.st_ino}', '--kind', kind, '--', *parts)

    def test_a_listed_file_or_folder_opens(self):
        self.assertEqual(self.open_row('Documents/report.txt')[0], 0)
        self.assertEqual(self.open_row('Music')[0], 0)
        self.assertEqual(self.opened, [['/usr/bin/gio', 'open', str(self.root / 'Documents/report.txt')],
                                       ['/usr/bin/gio', 'open', str(self.root / 'Music')]])

    def test_executables_and_scripts_only_show_their_folder(self):
        self.assertEqual(self.open_row('Documents/run.sh')[0], 0)
        self.assertEqual(self.open_row('Documents/tool.py')[0], 0)
        self.assertEqual(self.opened, [['/usr/bin/gio', 'open', str(self.root / 'Documents')]] * 2)

    def test_a_replaced_file_is_refused(self):
        # Both files exist at once, so the new one cannot reuse the old inode number.
        (self.root / 'Documents/new.txt').write_text('another file now')
        os.replace(self.root / 'Documents/new.txt', self.root / 'Documents/report.txt')
        status, _, err = self.open_row('Documents/report.txt')
        self.assertEqual(status, 1)
        self.assertIn('changed', err)
        self.assertEqual(self.opened, [])

    def test_symlink_swaps_are_refused(self):
        (self.root / 'Documents').rename(self.root / 'Moved')
        (self.root / 'Documents').symlink_to(self.root / 'Moved')        # the same file, through a link
        self.assertEqual(self.open_row('Documents/report.txt')[0], 1)
        (self.root / 'Documents').unlink()
        (self.root / 'Moved').rename(self.root / 'Documents')
        report = self.root / 'Documents/report.txt'
        report.rename(self.root / 'Documents/kept.txt')
        report.symlink_to(self.root / 'Documents/kept.txt')               # the last name is a link now
        self.assertEqual(self.open_row('Documents/report.txt')[0], 1)
        self.assertEqual(self.opened, [])

    def test_paths_the_launcher_never_lists_are_refused(self):
        for parts in (['.ssh', 'id'], ['archive', 'old.txt'], ['Projects', 'app', 'node_modules', 'pkg', 'index.js'],
                      ['..', 'outside.txt']):
            with self.subTest(parts=parts):
                status, _, err = self.open_path(parts)
                self.assertEqual(status, 1)
                self.assertIn('not one the launcher lists', err)
        self.assertEqual(self.open_path(['Documents', 'report.txt'], kind='folder')[0], 1)
        self.assertEqual(self.main('open-file', '--root', '%d:%d' % tuple(self.identity), '--entry', '1:2',
                                   '--kind', 'file', '--', '/etc/passwd')[0], 1)
        other = os.stat(self.folder)                                   # another folder on the same device
        status, _, err = self.open_path(['Documents', 'report.txt'], root=f'{other.st_dev}:{other.st_ino}')
        self.assertEqual(status, 1)
        self.assertIn('home folder changed', err)
        self.assertEqual(self.open_path(['Documents', 'report.txt'], root='1:x')[0], 1)
        self.assertEqual(self.opened, [])

    def token_resident(self, path, kind='file', root=None, token='0123456789abcdef' * 2):
        row = self.rows[path]
        held = {'root': root or '%d:%d' % tuple(self.identity), 'entry': '%d:%d' % (row['dev'], row['ino']),
                'kind': kind, 'path': row['path']}
        resident = FileTokenResident(os.environ['GOOSE_PICK_SOCKET'], token, held)
        self.addCleanup(resident.close)
        return resident, token

    def test_a_token_opens_the_file_the_palette_holds_once(self):
        """The resident launcher sends only a token (uwsm-app's daemon logs every command line):
        open-file gets the file from the palette, then checks it as a path request is checked."""
        resident, token = self.token_resident('Documents/report.txt')
        self.assertEqual(self.main('open-file', '--token', token)[0], 0)
        self.assertEqual(self.opened, [['/usr/bin/gio', 'open', str(self.root / 'Documents/report.txt')]])
        self.assertEqual(resident.requests, [{'v': 1, 'op': 'file', 'token': token}])
        status, _, err = self.main('open-file', '--token', token)     # used up
        self.assertEqual(status, 1)
        self.assertIn('no longer waiting', err)
        self.assertEqual(len(self.opened), 1)

    def test_a_token_file_gets_the_same_checks(self):
        (self.root / 'Documents/new.txt').write_text('another file now')
        os.replace(self.root / 'Documents/new.txt', self.root / 'Documents/report.txt')
        _, token = self.token_resident('Documents/report.txt')
        status, _, err = self.main('open-file', '--token', token)
        self.assertEqual(status, 1)
        self.assertIn('changed', err)
        self.assertEqual(self.opened, [])

    def test_bad_tokens_and_mixed_forms_are_refused(self):
        resident, token = self.token_resident('Documents/report.txt')
        for argv in (['--token', 'Documents/report.txt'], ['--token', token.upper()], ['--token', ''],
                     ['--token', token, '--root', '1:2'], ['--token', token, '--', 'x'], ['--root', '1:2', '--', 'x']):
            with self.subTest(argv=argv):
                self.assertEqual(self.main('open-file', *argv)[0], 1)
        self.assertEqual(self.opened, [])
        self.assertEqual(len(resident.requests), 0, 'the palette is asked only for a well-formed token')
        resident.close()
        status, _, err = self.main('open-file', '--token', token)       # no palette to ask
        self.assertEqual(status, 1)
        self.assertIn('did not answer', err)

    def test_any_name_after_the_double_dash_is_a_path_part(self):
        seen = self.patch('open_file')
        for parts in (['-rf.txt'], ['dir', '--', 'x'], ['--root']):
            self.main('--notify-errors', 'open-file', '--root', '1:2', '--entry', '3:4', '--kind', 'file', '--', *parts)
            seen.assert_called_with('1:2', '3:4', 'file', parts)


class DryWrapperTest(unittest.TestCase):
    """tests/dry-desktop-commands, which the launcher's checks run as desktop-commands, never reaches
    the session's own palette: with the session's runtime folder and no GOOSE_PICK_SOCKET, its socket
    is one that does not exist. (Checked by loading it, never by connecting.)"""

    def wrapper(self, **env):
        with mock.patch.dict(os.environ, env, clear=False):
            for name in ('GOOSE_PICK_SOCKET', 'XDG_RUNTIME_DIR'):
                if name not in env:
                    os.environ.pop(name, None)
            loader = importlib.machinery.SourceFileLoader('dry_wrapper_under_test', str(ROOT / 'tests/dry-desktop-commands'))
            module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
            loader.exec_module(module)
            return module.dc.resident_socket()

    def test_the_sessions_socket_is_never_used(self):
        session = '/run/user/%d' % os.getuid()
        for env in ({'XDG_RUNTIME_DIR': session}, {'XDG_RUNTIME_DIR': session + '/'}, {}):
            with self.subTest(env=env):
                path = self.wrapper(**env)
                self.assertFalse(path.startswith(session), path)
                self.assertFalse(os.path.exists(path))

    def test_a_private_runtime_or_socket_is_kept(self):
        with tempfile.TemporaryDirectory() as folder:
            self.assertEqual(self.wrapper(XDG_RUNTIME_DIR=folder), os.path.join(folder, 'goose-launcher', 'launcher.sock'))
            self.assertEqual(self.wrapper(XDG_RUNTIME_DIR='/run/user/%d' % os.getuid(), GOOSE_PICK_SOCKET=folder + '/s'),
                             folder + '/s')


class OpenModeTest(Case):
    """menu|apps|actions|keys: the resident palette when it answers, else the one-shot launcher."""

    def setUp(self):
        super().setUp()
        self.events = []
        self.show = self.patch('show', side_effect=lambda mode, commands: self.events.append('one-shot ' + mode))

        def capture(expression):
            self.assertEqual(expression, dc.PALETTE_TARGET)
            self.events.append('capture')
            return 'SET'

        self.ipc = self.patch('ipc', side_effect=capture)

    def resident(self, **kwargs):
        resident = Resident(os.environ['GOOSE_PICK_SOCKET'], self.events, **kwargs)
        self.addCleanup(resident.close)
        return resident

    def test_the_resident_opens_after_the_window_is_captured(self):
        resident = self.resident()
        for mode in ('menu', 'apps', 'actions', 'keys'):
            self.assertEqual(self.main(mode)[0], 0)
        self.assertEqual(self.events, ['capture', 'open menu', 'open apps', 'capture', 'open actions', 'open keys'])
        request = resident.requests[0]
        # until: the palette refuses the request once this caller would have opened the one-shot.
        until = request.pop('until')
        self.assertEqual(request, {'v': 1, 'op': 'open', 'mode': 'menu'})
        self.assertLess(abs(until - (time.time() + dc.RESIDENT_LATE) * 1000), 2000)
        self.assertLess(dc.RESIDENT_LATE, dc.RESIDENT_SECONDS)

    def test_without_a_resident_the_one_shot_launcher_opens(self):
        for mode in ('menu', 'apps', 'actions', 'keys'):
            self.assertEqual(self.main(mode)[0], 0)
        self.assertEqual(self.events, ['one-shot menu', 'one-shot apps', 'one-shot actions', 'one-shot keys'])
        self.assertEqual(self.show.call_args_list[0], mock.call('menu', COMMANDS))

    def test_a_resident_that_refuses(self):
        self.resident(reply=b'{"error":"busy"}\n')
        self.main('keys')
        self.assertEqual(self.events, ['open keys', 'one-shot keys'])

    def test_a_silent_resident(self):
        self.patch('RESIDENT_SECONDS', new=0.2)
        self.resident(reply=None)
        self.main('apps')
        self.assertEqual(self.events, ['open apps', 'one-shot apps'])

    def test_no_capture_means_the_one_shot_launcher(self):
        self.resident()
        self.ipc.side_effect = dc.CommandError('The desktop did not respond.')
        self.main('menu')
        self.assertEqual(self.events, ['one-shot menu'])            # the palette was never asked
        del os.environ['HYPRLAND_INSTANCE_SIGNATURE']
        self.ipc.side_effect = AssertionError('no compositor to ask')
        self.main('actions')
        self.main('apps')                                            # nothing to capture for apps
        self.assertEqual(self.events, ['one-shot menu', 'one-shot actions', 'open apps'])


if __name__ == '__main__':
    unittest.main()
