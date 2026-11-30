#!/usr/bin/python3
"""The resident launcher end to end, offscreen and private: a scratch copy of goose-launcher
(Launcher.qml's PanelWindow swapped for a FloatingWindow, which needs no layer shell) runs in a
throwaway Quickshell with its own runtime, config and cache folders, no display, no Wayland, no
Hyprland and no session bus, and GOOSE_LAUNCHER_COMMANDS pointing at fake-desktop-commands
(canned lists; it records what would run). A small client speaks the socket protocol as
goose-pick does; `quickshell ipc --pid` drives the palette (only this private instance).

    python3 tests/qml/check_resident.py [--keep]

Exit status 0 when every scenario passes. GOOSE_CHECK_TMP picks the folder for the private
runtime directory (default /tmp; socket paths must stay under 108 bytes)."""
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
LAUNCHER = ROOT / 'home/.local/lib/goose-launcher'
KIT = ROOT / 'home/.local/lib/goose-style'
MOTION = ROOT / 'home/.local/lib/goose-motion'
FAKE = Path(__file__).resolve().parent / 'fake-desktop-commands'
QUICKSHELL = '/usr/bin/quickshell'
# Rows and texts a log must never show (picks are private).
SECRET = 'Zebra-7f3c'

# Launcher.qml, offscreen: the layer-shell window becomes a plain FloatingWindow the size of the
# laptop panel. Every line here must match once, so a reshaped Launcher.qml fails loudly.
WINDOW_PATCH = [
    ('    PanelWindow {\n        id: window\n',
     '    FloatingWindow {\n        id: window\n        implicitWidth: 1920\n        implicitHeight: 1080\n'),
    ('        screen: Quickshell.screens.find(s => s.name === Hyprland.focusedMonitor?.name) ?? Quickshell.screens[0]\n', ''),
    ('        anchors { top:true; bottom:true; left:true; right:true }\n', ''),
    ('        exclusionMode: ExclusionMode.Ignore\n', ''),
    ('        WlrLayershell.namespace: "goose-command-menu"\n', ''),
    ('        WlrLayershell.layer: WlrLayer.Overlay\n', ''),
    ('        WlrLayershell.keyboardFocus: root.closing ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive\n', ''),
]


def offscreen_copy(dest):
    """goose-launcher's files in `dest`, Launcher.qml patched, the kit and motion linked from the
    repo (never the deployed ones)."""
    dest.mkdir(parents=True, exist_ok=True)
    for path in LAUNCHER.iterdir():
        if path.is_file() and path.suffix in ('.qml', '.js'):
            shutil.copy(path, dest / path.name)
    text = (dest / 'Launcher.qml').read_text()
    for old, new in WINDOW_PATCH:
        if text.count(old) != 1:
            raise SystemExit(f'check_resident: Launcher.qml no longer has {old.strip()!r}; update WINDOW_PATCH')
        text = text.replace(old, new)
    (dest / 'Launcher.qml').write_text(text)
    (dest / 'style').symlink_to(KIT)
    (dest / 'motion').symlink_to(MOTION)
    return dest / 'resident.qml'


def sample_lists():
    """C6 payloads per mode: apps by desktop id, actions by catalogue id, home files by path and
    inode (the root identity once per list), shortcuts only listed."""
    apps = [{'label': name + '  ·  App', 'icon': icon, 'kind': 'app', 'title': name, 'id': ident}
            for name, icon, ident in (('Firefox', 'globe', 'firefox.desktop'), ('Files', 'folder', 'thunar.desktop'),
                                      ('Foot', 'terminal', 'foot.desktop'))]
    actions = [{'label': 'Close window  ·  Windows  [Super+Q]', 'icon': 'x', 'kind': 'action', 'title': 'Close window',
                'subtitle': 'Windows', 'category': 'Windows', 'keys': ['Super+Q'], 'id': 'window.close'},
               {'label': 'Keyboard shortcuts  ·  Help  [Super+/]', 'icon': 'keyboard', 'kind': 'action',
                'title': 'Keyboard shortcuts', 'subtitle': 'Help', 'category': 'Help', 'keys': ['Super+/'], 'id': 'help.hotkeys'}]
    files = [{'label': 'Documents/Taxes/2025.pdf  ·  File', 'icon': 'file', 'kind': 'file', 'title': '2025.pdf',
              'subtitle': '~/Documents/Taxes', 'path': ['Documents', 'Taxes', '2025.pdf'], 'dev': 64769, 'ino': 1234567},
             {'label': 'Documents/Taxes/  ·  Folder', 'icon': 'folder', 'kind': 'folder', 'title': 'Taxes',
              'subtitle': '~/Documents', 'path': ['Documents', 'Taxes'], 'dev': 64769, 'ino': 1234500}]
    keys = [{'label': 'Open app launcher  ·  Launch  [Super+D / Super+R]', 'icon': 'goose', 'kind': 'shortcut',
             'title': 'Open app launcher', 'subtitle': 'Launch', 'category': 'Applications', 'keys': ['Super+D', 'Super+R']},
            {'label': 'Close window  ·  Windows  [Super+Q]', 'icon': 'x', 'kind': 'shortcut', 'title': 'Close window',
             'subtitle': 'Windows', 'category': 'Windows', 'keys': ['Super+Q']}]
    return {
        'apps': {'mode': 'apps', 'placeholder': 'Find an app…', 'message': '', 'entries': apps},
        'actions': {'mode': 'actions', 'placeholder': 'Find an action…', 'message': '', 'entries': actions},
        'menu': {'mode': 'menu', 'placeholder': 'Find an app, file or action…', 'message': '',
                 'root': [64769, 2], 'entries': actions + apps + files},
        'keys': {'mode': 'keys', 'placeholder': 'Find a shortcut…', 'message': '', 'entries': keys},
    }


class Resident:
    """A private, offscreen resident launcher; stopped by pid."""

    def __init__(self, work, lists, stale_socket=False, window=None):
        self.work = Path(work)
        tmp = os.environ.get('GOOSE_CHECK_TMP', '/tmp')
        self.runtime = Path(tempfile.mkdtemp(prefix='goose-rt-', dir=tmp))
        os.chmod(self.runtime, 0o700)
        self.home = self.work / 'home'
        self.lists = self.work / 'lists'
        self.lists.mkdir(parents=True, exist_ok=True)
        self.write_lists(lists)
        self.calls = self.work / 'calls.log'
        self.calls.write_text('')
        self.config = offscreen_copy(self.work / 'launcher')
        self.socket = self.runtime / 'goose-launcher/launcher.sock'
        if stale_socket:
            # What a killed instance leaves behind: a socket file nobody listens on.
            self.socket.parent.mkdir(mode=0o700)
            stale = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            stale.bind(str(self.socket))
            stale.close()
        self.env = {
            'PATH': '/usr/bin:/bin', 'HOME': str(self.home), 'LANG': 'C.UTF-8',
            'XDG_RUNTIME_DIR': str(self.runtime), 'XDG_CONFIG_HOME': str(self.home / 'config'),
            'XDG_CACHE_HOME': str(self.home / 'cache'), 'XDG_DATA_HOME': str(self.home / 'data'),
            'XDG_STATE_HOME': str(self.home / 'state'),
            'DBUS_SESSION_BUS_ADDRESS': f'unix:path={self.runtime}/no-bus', 'NO_AT_BRIDGE': '1',
            'QT_QPA_PLATFORM': 'offscreen', 'QT_QUICK_BACKEND': 'software', 'QS_DISABLE_CRASH_HANDLER': '1',
            'GOOSE_LAUNCHER_COMMANDS': str(FAKE), 'FAKE_LAUNCHER_LISTS': str(self.lists),
            'FAKE_LAUNCHER_LOG': str(self.calls),
        }
        self.log = self.work / 'quickshell.log'
        self.proc = None

    def write_lists(self, lists):
        for mode, payload in lists.items():
            (self.lists / f'{mode}.json').write_text(json.dumps(payload, ensure_ascii=False))

    def start(self, lists=4):
        out = open(self.log, 'w')
        self.proc = subprocess.Popen([QUICKSHELL, '--path', str(self.config)], env=self.env, stdout=out,
                                     stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, start_new_session=True)
        out.close()
        wait(lambda: self.status() and len(self.status().get('lists', [])) == lists and self.status().get('listening'),
             20, f'the resident listing {lists} lists and listening')
        return self

    def stop(self):
        if self.proc and self.proc.poll() is None:
            os.kill(self.proc.pid, signal.SIGKILL)
            self.proc.wait(timeout=10)
        shutil.rmtree(self.runtime, ignore_errors=True)

    def ipc(self, *args):
        result = subprocess.run([QUICKSHELL, 'ipc', '--pid', str(self.proc.pid), 'call', 'launcher', *args],
                                env=self.env, capture_output=True, text=True, timeout=10)
        return result.stdout.strip()

    def status(self):
        try:
            return json.loads(self.ipc('status'))
        except ValueError:
            return None

    def calls_made(self):
        return [json.loads(line) for line in self.calls.read_text().splitlines() if line.strip()]

    def runs(self):
        return [argv for argv in self.calls_made() if argv[:1] != ['entries']]


class Client:
    """One connection, as goose-pick makes it: a request line, then answer lines."""

    def __init__(self, path, request):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(5)
        self.sock.connect(str(path))
        self.buffer = b''
        line = request if isinstance(request, (bytes, str)) else json.dumps(request)
        self.sock.sendall((line.encode() if isinstance(line, str) else line) + b'\n')

    def read(self, timeout=5):
        """The next answer, or None at the end of the connection."""
        self.sock.settimeout(timeout)
        while b'\n' not in self.buffer:
            chunk = self.sock.recv(65536)
            if not chunk:
                return None
            self.buffer += chunk
        line, _, self.buffer = self.buffer.partition(b'\n')
        return json.loads(line)

    def ended(self, timeout=3):
        return self.read(timeout) is None

    def close(self):
        self.sock.close()


def wait(predicate, timeout, what):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            if predicate():
                return
        except (OSError, ValueError, KeyError, TypeError):
            pass
        time.sleep(0.05)
    raise AssertionError('timed out waiting for ' + what)


def check(condition, what):
    if not condition:
        raise AssertionError(what)


def pick(resident, rows=None, **fields):
    request = {'v': 1, 'op': 'pick', **fields}
    if rows is not None:
        request['rows'] = [row if isinstance(row, dict) else {'title': row} for row in rows]
    client = Client(resident.socket, request)
    started = time.monotonic()
    ack = client.read()
    check(ack == {'ack': True}, f'pick acknowledged, got {ack}')
    client.ack_ms = (time.monotonic() - started) * 1000
    return client


POWER = ['Lock screen', 'Keep awake until logout', 'Sleep', 'Hibernate', 'Restart', 'Shut down']
WORKSPACES = [str(n) for n in range(1, 11)]


def closed_and_cleared(resident):
    wait(lambda: not resident.status()['ready'], 5, 'the palette to close')
    state = resident.status()
    check(state['rows'] == 0 and state['count'] == 0 and state['queryLength'] == 0 and not state['waiting'],
          f'a closed pick keeps nothing: {state}')


def scenario_start(resident):
    state = resident.status()
    check(state['lists'] == ['menu', 'apps', 'actions', 'keys'], f'every list fetched at start-up: {state}')
    fetched = sorted(argv[1] for argv in resident.calls_made() if argv[:1] == ['entries'])
    check(fetched == ['actions', 'apps', 'keys', 'menu'], f'one fetch per mode at start-up: {fetched}')
    check(not state['ready'], 'nothing shows at start-up')
    lines = (resident.runtime / 'goose-launcher/resident.pid').read_text().splitlines()
    check(lines == [str(resident.proc.pid), 'menu apps actions keys'],
          f'the pid file names this instance, then the modes its shortcuts serve: {lines}')


def scenario_stale_socket(resident):
    client = Client(resident.socket, {'v': 1, 'op': 'dismiss'})
    check(client.read() == {'ack': True} and client.ended(), 'the socket left by a killed instance was replaced')


def scenario_pick_index(resident):
    client = pick(resident, [{'title': title, 'icon': 'power'} for title in POWER], title='AC · 100% · full',
                  text='none', icon='power')
    state = resident.status()
    check(state['ready'] and state['mode'] == 'pick' and state['pick'] and state['rows'] == 6, f'the pick shows: {state}')
    check(state['heading'] and state['tiles'] and state['verb'] == 'Choose' and state['focus'], f'pick look: {state}')
    check(client.ack_ms < 1000, f'ack in {client.ack_ms:.0f} ms')
    resident.ipc('query', 'sle')
    wait(lambda: resident.status()['first'] == 2, 3, 'the query to rank Sleep first')
    resident.ipc('accept')
    check(client.read() == {'index': 2}, 'Enter answers the row index')
    check(client.ended(), 'the answer ends the connection')
    closed_and_cleared(resident)


def scenario_pick_move(resident):
    client = pick(resident, POWER, title='Power', text='none')
    check(not resident.status()['tiles'], 'rows without icons have no tiles')
    resident.ipc('move', '3')
    resident.ipc('accept')
    check(client.read() == {'index': 3}, 'the arrows pick another row')
    closed_and_cleared(resident)


def scenario_pick_click_away(resident):
    client = pick(resident, POWER, title='Power', text='none')
    resident.ipc('dismiss')
    check(client.read() == {'cancel': True}, 'Esc or a click away answers cancel')
    closed_and_cleared(resident)


def scenario_free_text_allow(resident):
    client = pick(resident, WORKSPACES, title='Workspace', text='allow')
    resident.ipc('query', '12')
    wait(lambda: resident.status()['currentTyped'], 3, 'the typed-text row')
    state = resident.status()
    check(state['count'] == 1, f'nothing matches 12: the typed row only ({state})')
    resident.ipc('accept')
    check(client.read() == {'text': '12'}, 'the typed row answers the text')
    closed_and_cleared(resident)

    client = pick(resident, WORKSPACES, title='Workspace', text='allow')
    resident.ipc('query', '1')
    wait(lambda: resident.status()['count'] == 2, 3, 'the query 1 to match two rows (1 and 10), no typed row')
    resident.ipc('acceptTyped')
    check(client.read() == {'text': '1'}, 'Shift+Enter answers the typed text itself')
    closed_and_cleared(resident)

    client = pick(resident, WORKSPACES, title='Workspace', text='none')
    resident.ipc('query', '12')
    wait(lambda: resident.status()['count'] == 0, 3, 'no rows: typed text is not allowed')
    resident.ipc('accept')
    resident.ipc('acceptTyped')
    check(resident.status()['ready'], 'nothing to choose: Enter and Shift+Enter do nothing')
    resident.ipc('query', '3')
    resident.ipc('acceptTyped')
    check(client.read() == {'index': 2}, 'without typed text Shift+Enter chooses the row')
    closed_and_cleared(resident)


def scenario_empty_pick(resident):
    """A rows-only menu with no rows (fuzzel --only-match, empty stdin) still shows here; it can
    only be cancelled."""
    client = pick(resident, [], title='Voice', text='none')
    state = resident.status()
    check(state['ready'] and state['rows'] == 0 and state['count'] == 0 and state['heading'], f'the empty menu: {state}')
    resident.ipc('query', 'x')
    resident.ipc('accept')
    resident.ipc('acceptTyped')
    check(resident.status()['ready'], 'nothing to choose: Enter and Shift+Enter do nothing')
    resident.ipc('dismiss')
    check(client.read() == {'cancel': True}, 'Esc answers cancel')
    closed_and_cleared(resident)


def scenario_text_only(resident):
    client = pick(resident, title='Name workspace 3', query='Main', text='only', verb='Rename')
    wait(lambda: resident.status()['unfold'] >= 1, 5, 'the entrance')
    state = resident.status()
    check(state['text'] == 'only' and state['rows'] == 0 and state['verb'] == 'Rename' and state['queryLength'] == 4,
          f'a text prompt with its prefill: {state}')
    check(state['selectedLength'] == 4 and state['focus'], f'the prefill is selected, so typing replaces it: {state}')
    resident.ipc('accept')
    check(client.read() == {'text': 'Main'}, 'Enter answers the prefilled text')
    closed_and_cleared(resident)

    client = pick(resident, title='Save layout as', text='only')
    check(resident.status()['verb'] == 'Done', 'a text prompt is done by default')
    resident.ipc('query', SECRET + ' layout')
    resident.ipc('accept')
    check(client.read() == {'text': SECRET + ' layout'}, 'Enter answers the typed text')
    closed_and_cleared(resident)


def scenario_supersede(resident):
    first = pick(resident, POWER, title='Power', text='none')
    second = pick(resident, ['Cancel', 'Log out now'], title='Close the session?', text='none')
    check(first.read() == {'cancel': True} and first.ended(), 'a newer pick cancels the open one')
    check(resident.status()['rows'] == 2, 'the newer pick shows')
    resident.ipc('move', '1')
    resident.ipc('accept')
    check(second.read() == {'index': 1}, 'the newer pick answers')
    closed_and_cleared(resident)

    client = pick(resident, POWER, title='Power', text='none')
    resident.ipc('openMode', 'menu')
    check(client.read() == {'cancel': True}, 'a mode key cancels the open pick')
    state = resident.status()
    check(state['ready'] and state['mode'] == 'menu' and not state['pick'] and state['rows'] == 7, f'the menu shows: {state}')
    resident.ipc('dismiss')
    wait(lambda: not resident.status()['ready'], 5, 'the menu to close')


def scenario_chained(resident):
    """A menu whose answer opens the next one (the power menu, then its confirm): the first
    answers at Enter, and the second takes the palette over while it fades, looking as it does
    on its own: as tall as its two rows (no room kept for the longer menu's empty state) and
    with room for its whole note (not the width of the shorter note before it)."""
    rows = [{'title': 'Cancel', 'icon': 'x'}, {'title': 'Restart now', 'icon': 'refresh-cw'}]
    confirm = {'title': 'Restart this computer?', 'message': 'Save your work before continuing.', 'text': 'none'}
    alone = pick(resident, rows, **confirm)
    wait(lambda: resident.status()['unfold'] >= 1, 5, 'the entrance')
    expected = resident.status()
    resident.ipc('dismiss')
    check(alone.read() == {'cancel': True}, 'dismissed')
    closed_and_cleared(resident)

    first = pick(resident, [{'title': title, 'icon': 'power'} for title in POWER], title='Power',
                 message='AC · 100% · full', text='none')
    wait(lambda: resident.status()['unfold'] >= 1, 5, 'the entrance')
    resident.ipc('move', '4')
    resident.ipc('accept')
    check(first.read() == {'index': 4} and first.ended(), 'the first menu answers at once')
    second = pick(resident, rows, **confirm)
    state = resident.status()
    check(state['ready'] and not state['closing'] and state['rows'] == 2, f'the confirm took the palette over: {state}')
    wait(lambda: resident.status()['veil'] == 1, 3, 'the palette back at full opacity')
    state = resident.status()
    check((state['height'], state['note']) == (expected['height'], expected['note']) and state['fits'],
          f'the confirm as it looks on its own ({expected["height"]} px, a note {expected["note"]} px wide): {state}')
    resident.ipc('accept')
    check(second.read() == {'index': 0}, 'the confirm answers')
    closed_and_cleared(resident)


def scenario_ten_rows(resident):
    """A pick shows up to ten rows, as fuzzel did: a fixed menu of nine (Super+Z) fits whole under
    its title, and a long list (the clipboard's) is as tall as ten rows and scrolls."""
    heights = {}
    for count in (9, 10, 40):
        client = pick(resident, [{'title': f'Row {n}', 'icon': 'columns-2'} for n in range(count)],
                      title='Window layout', text='none')
        wait(lambda: resident.status()['unfold'] >= 1, 5, 'the entrance')
        state = resident.status()
        check(state['fits'] == (count <= 10), f'{count} rows {"all" if count <= 10 else "not all"} in view: {state}')
        heights[count] = state['height']
        resident.ipc('dismiss')
        check(client.read() == {'cancel': True}, 'dismissed')
        closed_and_cleared(resident)
    check(heights[9] < heights[10] == heights[40], f'ten rows at most: {heights}')


def scenario_disconnect(resident):
    client = pick(resident, [SECRET + ' clipboard row'] * 3, title='Clipboard', text='none')
    client.close()
    wait(lambda: not resident.status()['ready'], 1, 'the pick to close when its caller goes away')
    state = resident.status()
    check(not state['closing'] and state['rows'] == 0 and state['count'] == 0, f'closed at once, nothing kept: {state}')


def scenario_socket_ops(resident):
    client = Client(resident.socket, {'v': 1, 'op': 'open', 'mode': 'keys'})
    check(client.read() == {'ack': True} and client.ended(), 'open: an ack, then the end')
    state = resident.status()
    check(state['ready'] and state['mode'] == 'keys', f'the guide shows: {state}')
    waiting = pick(resident, POWER, title='Power', text='none')
    client = Client(resident.socket, {'v': 1, 'op': 'dismiss'})
    check(waiting.read() == {'cancel': True}, 'dismiss cancels the open pick')
    check(client.read() == {'ack': True} and client.ended(), 'dismiss: an ack, then the end')
    check(not resident.status()['ready'], 'dismiss closes the palette')

    for line in (b'not json', b'{"v":1,"op":"launch"}', b'{"v":1,"op":"pick","rows":{},"text":"none"}'):
        client = Client(resident.socket, line)
        answer = client.read()
        check(set(answer) == {'error'} and client.ended(), f'refused {line!r}: {answer}')
    many = [{'title': 'row'}] * 20001
    client = Client(resident.socket, {'v': 1, 'op': 'pick', 'rows': many})
    check('error' in client.read(), 'more than 20000 rows are refused')
    client = Client(resident.socket, {'v': 1, 'op': 'pick', 'rows': [{'title': 'x'}], 'title': 'x' * 4097})
    check('error' in client.read(), 'a title over 4096 characters is refused')
    check(not resident.status()['ready'], 'refused requests show nothing')


def scenario_modes(resident):
    ran = len(resident.runs())
    resident.ipc('openMode', 'actions')
    check(resident.status()['mode'] == 'actions', 'openMode opens a mode')
    resident.ipc('query', 'close')
    resident.ipc('openMode', 'actions')
    state = resident.status()
    check(state['ready'] and not state['closing'] and state['queryLength'] == 5, f'the same key refocuses: {state}')
    resident.ipc('openMode', 'apps')
    state = resident.status()
    check(state['mode'] == 'apps' and state['queryLength'] == 0 and state['rows'] == 3, f'another key switches: {state}')
    resident.ipc('open')
    check(resident.status()['mode'] == 'apps', 'open() is the apps launcher')
    resident.ipc('dismiss')
    wait(lambda: not resident.status()['ready'], 5, 'the palette to close')
    check(resident.runs()[ran:] == [], 'switching modes runs nothing')


def run_row(resident, mode, query, expected=None):
    """Choose the first row the query ranks: the argv it ran (checked against `expected`)."""
    before = len(resident.runs())
    resident.ipc('openMode', mode)
    resident.ipc('query', query)
    resident.ipc('accept')
    wait(lambda: len(resident.runs()) > before, 5, f'{mode} {query!r} to run')
    ran = resident.runs()[before:]
    check(len(ran) == 1 and (expected is None or ran == [expected]), f'{mode} {query!r} ran {ran}, expected {expected}')
    wait(lambda: not resident.status()['ready'], 5, 'the palette to close')
    return ran[0]


def take_file(resident, token):
    client = Client(resident.socket, {'v': 1, 'op': 'file', 'token': token})
    answer = client.read()
    check(client.ended(), 'file: one answer, then the end')
    return answer


def scenario_execution(resident):
    run_row(resident, 'apps', 'fire', ['--notify-errors', 'open-app', 'firefox.desktop'])
    run_row(resident, 'menu', 'close window', ['--notify-errors', 'run-action', 'window.close'])
    run_row(resident, 'actions', 'keyboard', ['--notify-errors', 'run-action', 'help.hotkeys'])
    # A home file runs by a one-time token: its path never shows in the command line (uwsm-app's
    # daemon logs every one), and open-file gets it from the palette, once.
    for query, held in (('2025.pdf', {'root': '64769:2', 'entry': '64769:1234567', 'kind': 'file',
                                      'path': ['Documents', 'Taxes', '2025.pdf']}),
                        ('taxes folder', {'root': '64769:2', 'entry': '64769:1234500', 'kind': 'folder',
                                          'path': ['Documents', 'Taxes']})):
        argv = run_row(resident, 'menu', query)
        check(argv[:3] == ['--notify-errors', 'open-file', '--token'] and len(argv) == 4
              and re.fullmatch('[0-9a-f]{32}', argv[3]), f'{query}: {argv}')
        check(resident.status()['heldFiles'] >= 1, 'the file waits for open-file')
        check(take_file(resident, argv[3]) == {'file': held}, f'{query}: the file open-file gets')
        check(set(take_file(resident, argv[3])) == {'error'}, 'a token opens its file once')
    check(set(take_file(resident, '0' * 32)) == {'error'}, 'a token never handed out opens nothing')
    before = len(resident.runs())
    resident.ipc('openMode', 'keys')
    resident.ipc('query', 'close')
    resident.ipc('accept')
    check(resident.status()['ready'], 'Enter does nothing in the shortcuts guide')
    resident.ipc('dismiss')
    wait(lambda: not resident.status()['ready'], 5, 'the guide to close')
    time.sleep(0.3)
    check(len(resident.runs()) == before, 'a shortcut runs nothing')


def scenario_race(resident):
    """Enter, then the same key again within the fade: the chosen app still starts."""
    before = len(resident.runs())
    resident.ipc('openMode', 'apps')
    resident.ipc('query', 'foot')
    resident.ipc('accept')
    check(resident.status()['closing'], 'the second press comes during the fade')
    resident.ipc('openMode', 'apps')
    wait(lambda: len(resident.runs()) > before, 5, 'the app chosen before the second press to start')
    check(resident.runs()[before:] == [['--notify-errors', 'open-app', 'foot.desktop']], 'it ran once')
    state = resident.status()
    check(state['ready'] and not state['closing'] and state['mode'] == 'apps' and state['queryLength'] == 0,
          f'the palette opened afresh: {state}')
    resident.ipc('dismiss')
    wait(lambda: not resident.status()['ready'], 5, 'the palette to close')


def scenario_actions_at_once(resident):
    """An action runs as it is chosen (it opens no window to wait for: a window action finds its
    window still focused); an app opens once the palette has faded."""
    before = len(resident.runs())
    resident.ipc('openMode', 'actions')
    resident.ipc('query', 'close window')
    resident.ipc('accept')
    state = resident.status()
    check(state['closing'] and state['answered'], f'the action was answered at Enter: {state}')
    wait(lambda: not resident.status()['ready'], 5, 'the palette to close')
    resident.ipc('openMode', 'apps')
    resident.ipc('query', 'foot')
    resident.ipc('accept')
    state = resident.status()
    check(state['closing'] and not state['answered'], f'the app waits for the fade: {state}')
    wait(lambda: not resident.status()['ready'] and len(resident.runs()) >= before + 2, 5, 'the palette to close')
    check(resident.runs()[before:] == [['--notify-errors', 'run-action', 'window.close'],
                                       ['--notify-errors', 'open-app', 'foot.desktop']], f'both ran: {resident.runs()[before:]}')


def scenario_late(resident):
    """A request the palette reads after its caller stopped waiting (`until`) is refused and shows
    nothing: the caller (desktop-commands, goose-pick) shows the menu itself by then."""
    past = int(time.time() * 1000) - 10
    for request in ({'v': 1, 'op': 'open', 'mode': 'menu', 'until': past},
                    {'v': 1, 'op': 'pick', 'rows': [{'title': SECRET}], 'text': 'none', 'until': past}):
        client = Client(resident.socket, request)
        answer = client.read()
        check(set(answer) == {'error'} and client.ended(), f'a late {request["op"]} is refused: {answer}')
    check(not resident.status()['ready'], 'nothing showed')
    # The real case: this instance stalls past the caller's patience, then catches up.
    os.kill(resident.proc.pid, signal.SIGSTOP)
    try:
        client = Client(resident.socket, {'v': 1, 'op': 'open', 'mode': 'menu', 'until': int(time.time() * 1000) + 300})
        time.sleep(0.6)
    finally:
        os.kill(resident.proc.pid, signal.SIGCONT)
    answer = client.read()
    check(set(answer) == {'error'}, f'the request read too late is refused: {answer}')
    check(not resident.status()['ready'], 'and the palette never opened over the fallback')
    client = Client(resident.socket, {'v': 1, 'op': 'open', 'mode': 'apps', 'until': int(time.time() * 1000) + 5000})
    check(client.read() == {'ack': True} and resident.status()['ready'], 'an open in time shows')
    resident.ipc('dismiss')
    wait(lambda: not resident.status()['ready'], 5, 'the palette to close')


def scenario_keyboard(resident):
    """Closing gives the keyboard back at once; the window fades (and a pick lingers) unseen."""
    client = pick(resident, POWER, title='Power', text='none')
    check(resident.status()['keyboard'], 'an open palette holds the keyboard')
    resident.ipc('accept')
    check(client.read() == {'index': 0}, 'the pick answers')
    state = resident.status()
    check(state['closing'] and not state['keyboard'], f'closing gives the keyboard back: {state}')
    closed_and_cleared(resident)


def scenario_click_away(resident):
    """A click on another screen (popup-dismiss.lua's dismiss shortcut) closes the palette as Esc
    does; a row chosen just before it still runs."""
    client = pick(resident, POWER, title='Power', text='none')
    resident.ipc('clickAway')
    check(client.read() == {'cancel': True}, 'the pick hears cancel')
    closed_and_cleared(resident)
    resident.ipc('openMode', 'apps')
    resident.ipc('clickAway')
    wait(lambda: not resident.status()['ready'], 5, 'the palette to close')
    before = len(resident.runs())
    resident.ipc('openMode', 'apps')
    resident.ipc('query', 'fire')
    resident.ipc('accept')
    resident.ipc('clickAway')
    wait(lambda: len(resident.runs()) > before, 5, 'the app chosen before the click to start')
    check(resident.runs()[before:] == [['--notify-errors', 'open-app', 'firefox.desktop']], 'it ran once')
    check(not resident.status()['ready'], 'closed at once')
    resident.ipc('clickAway')
    check(not resident.status()['ready'], 'nothing open: nothing happens')


def scenario_selected(resident):
    """A chooser's current value is checked, and the cursor starts there until a query ranks."""
    client = pick(resident, ['Amy', 'Brian', 'Claire', 'Dar'], title='Voice', text='none', selected=2)
    state = resident.status()
    check(state['currentSource'] == 2 and state['currentSelected'], f'the cursor starts on the current value: {state}')
    resident.ipc('query', 'a')
    wait(lambda: resident.status()['queryLength'] == 1, 3, 'the query')
    state = resident.status()
    check(state['current'] == 0 and state['currentSource'] == 0 and not state['currentSelected'], f'a query ranks: {state}')
    resident.ipc('query', '')
    wait(lambda: resident.status()['currentSource'] == 2, 3, 'the cursor back on the current value')
    resident.ipc('accept')
    check(client.read() == {'index': 2}, 'Enter keeps the current value')
    closed_and_cleared(resident)


def scenario_exact_first(resident):
    """The row the query names comes first: "1" among "10" and "1" is Enter's."""
    client = pick(resident, ['10', '1'], title='Workspace', text='allow')
    resident.ipc('query', '1')
    wait(lambda: resident.status()['queryLength'] == 1, 3, 'the query')
    state = resident.status()
    check(state['first'] == 1 and state['count'] == 2 and not state['currentTyped'], f'"1" first, no typed row: {state}')
    resident.ipc('accept')
    check(client.read() == {'index': 1}, 'Enter takes the row named "1"')
    closed_and_cleared(resident)


def scenario_line_breaks(resident):
    """Pasted line breaks become spaces: the answer stays one line."""
    client = pick(resident, title='Name workspace 3', text='only')
    resident.ipc('query', 'Mail\nand more\r\nnotes')
    wait(lambda: resident.status()['queryLength'] == len('Mail and more notes'), 3, 'the pasted text, one line')
    resident.ipc('accept')
    check(client.read() == {'text': 'Mail and more notes'}, 'the answer is one line')
    closed_and_cleared(resident)


def scenario_question(resident):
    """A short confirmation asks its question in the field; a long one, a longer menu, a chooser's
    title (no question), a text that may be typed, or a placeholder of its own keep the heading."""
    looks = (({'title': 'Close the session?'}, ['Cancel', 'Log out now'], True),
             ({'title': 'Keep-awake will be turned off. Save your work before continuing: open documents, '
                        'unsent messages and running downloads will be closed.'}, ['Cancel', 'Restart now'], False),
             ({'title': 'Power'}, POWER, False),
             ({'title': 'Speech language'}, ['Automatic', 'English', 'Spanish'], False),
             ({'title': 'Close the session?', 'placeholder': 'Find…'}, ['Cancel', 'Log out now'], False),
             ({'title': 'Workspace', 'text': 'allow'}, ['1', '2'], False))
    for fields, rows, asked in looks:
        client = pick(resident, rows, **{'text': 'none', **fields})
        state = resident.status()
        check(state['question'] == asked and state['heading'] == (not asked), f'{fields}: {state}')
        if asked:
            check(state['placeholder'] == len(fields['title']), f'the question is the field\'s text: {state}')
        resident.ipc('dismiss')
        check(client.read() == {'cancel': True}, 'dismissed')
        closed_and_cleared(resident)


def scenario_keys(resident):
    """fuzzel's keys (Search.keyAction) move, wrap, choose and close."""
    client = pick(resident, POWER, title='Power', text='none')
    for action, current in (('last', 5), ('acceptOrNext', 0), ('previousWrap', 5), ('first', 0), ('next', 1),
                            ('previous', 0), ('pageDown', 5), ('pageUp', 0)):
        resident.ipc('keyAction', action)
        check(resident.status()['current'] == current, f'{action}: {resident.status()["current"]} != {current}')
    resident.ipc('query', 'hib')
    wait(lambda: resident.status()['count'] == 1, 3, 'one match')
    resident.ipc('keyAction', 'acceptOrNext')
    check(client.read() == {'index': 3}, 'Tab chooses the only match')
    closed_and_cleared(resident)
    client = pick(resident, POWER, title='Power', text='none')
    resident.ipc('keyAction', 'cancel')
    check(client.read() == {'cancel': True}, 'Ctrl+G closes')
    closed_and_cleared(resident)


def scenario_refresh(resident, lists):
    resident.ipc('openMode', 'apps')
    resident.ipc('query', 'f')
    resident.ipc('move', '2')
    check(resident.status()['currentSource'] == 2, 'Foot is the current row')
    applied = resident.status()['applied']
    fetches = len(resident.calls_made())
    changed = json.loads(json.dumps(lists['apps']))
    changed['entries'].insert(0, {'label': 'Fractal  ·  App', 'icon': 'message-square', 'kind': 'app',
                                  'title': 'Fractal', 'id': 'org.gnome.Fractal.desktop'})
    resident.write_lists({'apps': changed})
    resident.ipc('openMode', 'apps')
    wait(lambda: resident.status()['applied'] == applied + 1, 5, 'the changed list to reach the open palette')
    state = resident.status()
    check(state['rows'] == 4 and state['queryLength'] == 1 and state['currentSource'] == 3,
          f'the query and the current row (Foot, now 3) stay: {state}')
    resident.ipc('openMode', 'apps')
    wait(lambda: len(resident.calls_made()) >= fetches + 2, 5, 'a second background fetch')
    time.sleep(0.5)
    check(resident.status()['applied'] == applied + 1, 'an unchanged list is not applied again')
    resident.ipc('dismiss')
    wait(lambda: not resident.status()['ready'], 5, 'the palette to close')


def scenario_refresh_drops_current(resident, lists):
    """A refresh that drops the current row leaves no row current: Enter runs nothing the user did
    not choose."""
    applied = resident.status()['applied']
    resident.write_lists({'apps': lists['apps']})
    resident.ipc('openMode', 'apps')
    wait(lambda: resident.status()['applied'] > applied and resident.status()['rows'] == 3, 5, 'the three apps again')
    resident.ipc('query', 'f')
    resident.ipc('move', '2')
    check(resident.status()['currentSource'] == 2, 'Foot is the current row')
    applied = resident.status()['applied']
    without = json.loads(json.dumps(lists['apps']))
    without['entries'] = [row for row in without['entries'] if row['id'] != 'foot.desktop']
    resident.write_lists({'apps': without})
    resident.ipc('openMode', 'apps')
    wait(lambda: resident.status()['applied'] == applied + 1, 5, 'the list without Foot')
    state = resident.status()
    check(state['rows'] == 2 and state['queryLength'] == 1 and state['current'] == -1, f'no row current: {state}')
    before = len(resident.runs())
    resident.ipc('accept')
    time.sleep(0.3)
    check(len(resident.runs()) == before and resident.status()['ready'], 'Enter runs nothing')
    applied = resident.status()['applied']
    resident.write_lists({'apps': dict(without, message='Apps changed again.')})
    resident.ipc('openMode', 'apps')
    wait(lambda: resident.status()['applied'] == applied + 1, 5, 'another fresh list')
    check(resident.status()['current'] == -1, 'a later refresh does not put the cursor back on a row either')
    resident.ipc('move', '1')
    check(resident.status()['current'] == 0, 'the arrows take up from the top')
    resident.ipc('dismiss')
    wait(lambda: not resident.status()['ready'], 5, 'the palette to close')
    resident.write_lists({'apps': lists['apps']})


def scenario_typing_defers_refresh(resident, lists):
    """A changed list waits while the user types (taking in the menu's stalls the keys) and lands
    in the first pause."""
    changed = json.loads(json.dumps(lists['apps']))
    changed['entries'].insert(0, {'label': 'Fractal  ·  App', 'icon': 'message-square', 'kind': 'app',
                                  'title': 'Fractal', 'id': 'org.gnome.Fractal.desktop'})
    resident.ipc('openMode', 'apps')
    wait(lambda: resident.status()['rows'] == 3 and resident.status()['pending'] == [], 5, 'the three apps')
    time.sleep(0.6)                                 # this open's own fetch has come and gone
    applied = resident.status()['applied']
    resident.write_lists({'apps': changed})
    resident.ipc('openMode', 'apps')                # refocus, and a background fetch
    typing_until = time.monotonic() + 1.2
    gaps, last, step = [], time.monotonic(), 0
    while time.monotonic() < typing_until:
        step += 1
        resident.ipc('query', 'fo'[:1 + step % 2])  # returns once the palette has the keys
        gaps.append(time.monotonic() - last)
        last = time.monotonic()
    state = resident.status()
    # Only a machine too busy to type without a pause makes this inconclusive.
    if max(gaps) < 0.25:
        check(state['applied'] == applied and state['pending'] == ['apps'], f'the list waits while typing: {state}')
    wait(lambda: resident.status()['applied'] == applied + 1, 3, 'the list to land in the pause')
    check(resident.status()['rows'] == 4, 'the new list')
    resident.ipc('dismiss')
    wait(lambda: not resident.status()['ready'], 5, 'the palette to close')
    resident.write_lists({'apps': lists['apps']})


def scenario_digest(resident, lists):
    """With the digest of the list it has, the palette asks for an "unchanged" instead of the
    whole list again (the menu's is 2 MB)."""
    digest = 'ab' * 20
    resident.write_lists({'keys': dict(lists['keys'], digest=digest)})
    applied = resident.status()['applied']
    resident.ipc('openMode', 'keys')
    wait(lambda: 'keys' in resident.status()['digests'], 5, 'the list with its digest')
    check(resident.status()['applied'] == applied + 1, 'that list was new')
    before = len(resident.calls_made())
    resident.ipc('openMode', 'keys')
    wait(lambda: ['entries', 'keys', '--unless', digest] in resident.calls_made()[before:], 5, 'a fetch by digest')
    time.sleep(0.5)
    check(resident.status()['applied'] == applied + 1 and resident.status()['rows'] == 2, 'unchanged: nothing applied')
    resident.ipc('dismiss')
    wait(lambda: not resident.status()['ready'], 5, 'the palette to close')
    resident.write_lists({'keys': lists['keys']})


def scenario_recycle(resident):
    """The server restarts (it keeps every finished connection's handler) only once nothing has
    connected for a while: back-to-back requests past the 256th all reach the palette."""
    for number in range(300):
        client = Client(resident.socket, {'v': 1, 'op': 'dismiss'})
        check(client.read() == {'ack': True} and client.ended(), f'connection {number} answered')
        client.close()
    check(resident.status()['served'] >= 256, 'no restart while busy')
    wait(lambda: resident.status()['served'] < 256, 10, 'the restart once idle')
    client = Client(resident.socket, {'v': 1, 'op': 'dismiss'})
    check(client.read() == {'ack': True}, 'the restarted server answers')


def scenario_no_contents_logged(resident):
    check(SECRET not in resident.log.read_text(), 'pick contents never reach the log')


def scenario_hot_reload(resident):
    """Quickshell reloads the resident when its file changes: the socket must still answer. (Last:
    offscreen, Quickshell's reload popup has no window backend, and IPC then stays "Not ready to
    accept queries yet.", so this checks through the socket alone.)"""
    resident.config.write_text(resident.config.read_text() + '\n// reloaded\n')
    wait(lambda: 'Reloading configuration' in resident.log.read_text(), 10, 'the reload')
    time.sleep(1)
    client = pick(resident, POWER, title='Power', text='none')
    dismiss = Client(resident.socket, {'v': 1, 'op': 'dismiss'})
    check(client.read() == {'cancel': True}, 'a pick after the reload is shown and cancelled')
    check(dismiss.read() == {'ack': True} and dismiss.ended(), 'dismiss after the reload')


def motion_off(work):
    """With motion off the fade takes no time, yet a pick's window stays mapped a moment after its
    answer (keyboard given back): the power menu's confirm, which follows about 50 ms later, takes
    the palette over instead of mapping a new one. Its own instance (GOOSE_REDUCE_MOTION)."""
    resident = Resident(work, sample_lists())
    resident.env['GOOSE_REDUCE_MOTION'] = '1'
    try:
        resident.start()
        first = pick(resident, POWER, title='Power', text='none')
        resident.ipc('move', '4')
        resident.ipc('accept')
        check(first.read() == {'index': 4} and first.ended(), 'the first menu answers at once')
        time.sleep(0.04)
        state = resident.status()
        check(state['ready'] and state['closing'] and not state['keyboard'], f'lingering, keyboard given back: {state}')
        second = pick(resident, ['Cancel', 'Restart now'], title='Save your work before continuing', text='none')
        state = resident.status()
        check(state['ready'] and not state['closing'] and state['keyboard'] and state['rows'] == 2,
              f'the confirm took the palette over: {state}')
        resident.ipc('accept')
        answered = time.monotonic()
        check(second.read() == {'index': 0}, 'the confirm answers')
        wait(lambda: not resident.status()['ready'], 3, 'the palette to close')
        check(time.monotonic() - answered >= 0.12, 'it stayed mapped for the linger')
    finally:
        resident.stop()


def missing_list(work):
    """A list that doesn't arrive (desktop-commands fails): the palette still opens, says so, and
    Try again (Enter) fetches it again. Its own instance, started without the menu list."""
    lists = sample_lists()
    menu = lists.pop('menu')
    resident = Resident(work, lists)
    try:
        resident.start(lists=3)
        resident.ipc('openMode', 'menu')
        wait(lambda: resident.status()['failed'], 5, 'the error state')
        state = resident.status()
        check(state['ready'] and state['verb'] == 'Try again' and not state['loading'], f'Try again offered: {state}')
        resident.write_lists({'menu': menu})
        resident.ipc('accept')
        wait(lambda: resident.status()['rows'] == 7, 5, 'the list after Try again')
        check(not resident.status()['failed'], 'the error state is gone')
    finally:
        resident.stop()


def one_shot(work):
    """The fallback one-shot launcher (main.qml, the same Launcher): it reads GOOSE_PICKER_DATA,
    and prints the chosen entry's index (-1 when dismissed), then quits."""
    resident = Resident(work, {})
    data = work / 'entries.json'
    data.write_text(json.dumps(sample_lists()['apps']))
    resident.env['GOOSE_PICKER_DATA'] = str(data)
    try:
        for action, expected in ((('query', 'foot'), 'GOOSE_PICK:2'), (('dismiss',), 'GOOSE_PICK:-1')):
            with open(resident.log, 'w') as out:
                resident.proc = subprocess.Popen([QUICKSHELL, '--path', str(resident.config.parent / 'main.qml')],
                                                 env=resident.env, stdout=out, stderr=subprocess.STDOUT,
                                                 stdin=subprocess.DEVNULL, start_new_session=True)
            wait(lambda: (resident.status() or {}).get('ready') and resident.status()['unfold'] >= 1, 20,
                 'the one-shot launcher')
            resident.ipc(*action)
            if action[0] == 'query':
                resident.ipc('accept')
            resident.proc.wait(timeout=10)
            check(expected in resident.log.read_text(), f'the one-shot answered {expected}')
    finally:
        resident.stop()


SCENARIOS = [scenario_start, scenario_stale_socket, scenario_pick_index, scenario_pick_move, scenario_pick_click_away,
             scenario_free_text_allow, scenario_empty_pick, scenario_text_only, scenario_supersede, scenario_chained,
             scenario_ten_rows,
             scenario_disconnect, scenario_socket_ops, scenario_late, scenario_keyboard, scenario_click_away,
             scenario_selected, scenario_exact_first, scenario_line_breaks, scenario_question, scenario_keys,
             scenario_modes, scenario_execution, scenario_actions_at_once, scenario_race, scenario_refresh,
             scenario_refresh_drops_current, scenario_typing_defers_refresh, scenario_digest, scenario_recycle,
             scenario_no_contents_logged, scenario_hot_reload]
# The scenarios that change the lists, and restore them.
WITH_LISTS = {scenario_refresh, scenario_refresh_drops_current, scenario_typing_defers_refresh, scenario_digest}


def main(argv):
    keep = '--keep' in argv
    work = Path(tempfile.mkdtemp(prefix='goose-resident-check-', dir=os.environ.get('GOOSE_CHECK_TMP')))
    lists = sample_lists()
    resident = Resident(work, lists, stale_socket=True)
    failures = 0
    try:
        resident.start()
        for scenario in SCENARIOS:
            name = scenario.__name__.removeprefix('scenario_')
            try:
                scenario(resident, lists) if scenario in WITH_LISTS else scenario(resident)
                print(f'ok    {name}')
            except AssertionError as error:
                failures += 1
                print(f'FAIL  {name}: {error}')
                resident.ipc('dismiss')
                time.sleep(0.5)
    finally:
        resident.stop()
    for name, run in (('motion_off', motion_off), ('missing_list', missing_list), ('one_shot', one_shot)):
        try:
            run(work / name)
            print(f'ok    {name}')
        except (AssertionError, subprocess.TimeoutExpired) as error:
            failures += 1
            print(f'FAIL  {name}: {error}')
    if keep:
        print('kept', work)
    else:
        shutil.rmtree(work, ignore_errors=True)
    print('all scenarios passed' if not failures else f'{failures} scenario(s) failed')
    return 1 if failures else 0


if __name__ == '__main__':
    raise SystemExit(main(sys.argv[1:]))
