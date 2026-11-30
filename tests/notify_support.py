"""A private, offscreen goose-notify for the checks (test_notify.py and the screenshot script).

Everything here is private: a dbus-daemon of its own (no service directories, so nothing is
activated), a short 0700 runtime folder, a scratch HOME, no display, no Wayland, no Hyprland, no
system bus and a stripped environment. The instance is a scratch copy of goose-notify whose
PanelWindow is swapped for a FloatingWindow (offscreen Quickshell has no layer shell), the kit linked
from this repo (never the deployed one) and QuickReply.qml replaced by a stand-in that records what
it was asked. It is driven with `quickshell ipc --pid <its own pid>` and notified over the private
bus. Nothing of the live session is reachable: no session bus, no live Hyprland, no mako, no real
screen.
"""
import contextlib
import json
import os
import struct
import warnings
import zlib
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
NOTIFY = ROOT / 'home/.local/lib/goose-notify'
KIT = ROOT / 'home/.local/lib/goose-style'
MOTION = ROOT / 'home/.local/lib/goose-motion'
QUICKSHELL = shutil.which('quickshell')
DBUS_DAEMON = shutil.which('dbus-daemon')

# Quickshell 0.3.2 warns twice when another process owns the name at start; the check allows them.
OWNED_WARNINGS = ('Could not register notification server at org.freedesktop.Notifications',
                  'Registration will be attempted again if the active service is unregistered')
BAD_OUTPUT = ('TypeError', 'ReferenceError', 'SyntaxError', 'is not a type', 'is not installed', 'Cannot assign',
              'Unable to assign', 'inding loop', 'ERROR', 'WARN', 'Cannot read property', 'Cannot call method')

# NotificationCards.qml, offscreen: the layer-shell window becomes a plain FloatingWindow. Every
# chunk must match once, so a reshaped file fails loudly here instead of silently testing nothing.
WINDOW_PATCH = [
    ('    PanelWindow {\n        id: window\n        screen: cards.screen\n', '    FloatingWindow {\n        id: window\n'),
    ('        anchors { top: true; right: true }\n        margins { top: 0; right: 0 }\n', ''),
    ('        exclusionMode: ExclusionMode.Ignore\n', ''),
    ('        WlrLayershell.namespace: "goose-notifications"\n', ''),
    ('        WlrLayershell.layer: cards.overlay ? WlrLayer.Overlay : WlrLayer.Top\n', ''),
    ('        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None\n', ''),
    ('        mask: Region { item: stack }\n', ''),
]

# Stands in for QuickReply.qml (another lane's file): records open() and notificationArrived().
QUICK_REPLY_STUB = '''import QtQuick
import Quickshell
import Quickshell.Io

Scope {
    id: stub
    property var modes: []
    readonly property bool shown: false
    property var opened: []
    property var arrivals: []
    property string focusedConversation: ""
    function open(key) { opened = opened.concat([key]); }
    function close() {}
    function notificationArrived(conversation) { arrivals = arrivals.concat([conversation]); }
    IpcHandler {
        target: "stub"
        function state(): string { return JSON.stringify({opened: stub.opened, arrivals: stub.arrivals, modes: stub.modes}); }
        function focus(key: string): string { stub.focusedConversation = key; return "ok"; }
    }
}
'''


def write_png(path, size, draw):
    """A small RGBA PNG made by `draw(x, y) -> (r, g, b, a)`: a stand-in avatar or photo."""
    rows = b''.join(b'\x00' + b''.join(bytes(draw(x, y)) for x in range(size)) for y in range(size))

    def chunk(kind, data):
        body = kind + data
        return struct.pack('>I', len(data)) + body + struct.pack('>I', zlib.crc32(body))
    path.write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', size, size, 8, 6, 0, 0, 0))
                     + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b''))


# The real QuickReply.qml inside goose-notify (quick_reply='real'): checks reach it through this extra IPC
# target, appended to the scratch copy only (the deployed file has no such hook). It never returns a name,
# a message or a draft: status() is QuickReply's own counts-and-keys summary, view() the thread's ids, statuses
# and flags.
QUICK_REPLY_CHECKS = '''
    IpcHandler {
        target: "qrcheck"
        function status(): string { return root.status(); }
        function type(text: string): string { card.setText(text); root.edited(text); return "ok"; }
        function send(): string { root.send(); return "ok"; }
        function close(): string { root.close(); return "ok"; }
        function capture(path: string): string { root.capture(path, null); return "ok"; }
        function captureToast(path: string): string { root.captureToast(path, null); return "ok"; }
        // A real key into the reply field (the thread's own keys): PageUp, PageDown, Ctrl+End, Ctrl+R.
        function key(name: string): string {
            const spec = {pageup: [Qt.Key_PageUp, Qt.NoModifier], pagedown: [Qt.Key_PageDown, Qt.NoModifier],
                          "ctrl+end": [Qt.Key_End, Qt.ControlModifier], "ctrl+r": [Qt.Key_R, Qt.ControlModifier]}[name];
            if (!spec) return "unknown";
            events.keyClick(spec[0], spec[1], -1);
            return "ok";
        }
        // What the thread shows, newest first, read from its real delegates: counts, ids, statuses and flags only
        // (the message ids are the core's numbers; never a word, a name or a draft).
        function view(): string {
            const thread = card.thread;
            let list = null;
            for (let i = 0; i < thread.children.length; ++i)
                if (typeof thread.children[i].itemAtIndex === "function") list = thread.children[i];
            const rows = [];
            for (let i = 0; list && i < thread.shadow.length; ++i) {
                const row = thread.shadow[i];
                const line = list.itemAtIndex(i);
                rows.push({id: row.lineId, mine: row.fromMe, kind: row.kind, status: row.status, day: row.dayStart,
                           pill: !!line && line.dayHeight > 0, built: !!line, word: line ? line.view.word : "",
                           mark: line ? line.view.text : "", retry: line ? line.view.retry : false,
                           glyph: line ? line.view.glyph : "", timed: row.atMs > 0, y: line ? Math.round(line.y) : -1});
            }
            const first = list ? list.itemAtIndex(0) : null;
            return JSON.stringify({rows: rows, newestShown: !!first && first.y + first.height > list.contentY && first.y < list.contentY + list.height,
                                   footer: list && list.footerItem ? list.footerItem.mode : ""});
        }
    }
    TestEvent { id: events }
}
'''


def real_quick_reply(dest: Path, size=(1920, 1080)):
    """The real QuickReply.qml in `dest` (already copied), its layer-shell windows swapped for plain windows the
    way quick reply's own harness does, plus the qrcheck IPC target."""
    sys.path.insert(0, str(ROOT / 'tests'))
    import quick_reply_harness as qh
    text = (dest / 'QuickReply.qml').read_text()
    if text.count('import Quickshell.Io\n') != 1:
        raise SystemExit('notify_support: QuickReply.qml no longer imports Quickshell.Io once')
    text = text.replace('import Quickshell.Io\n', 'import QtTest\nimport Quickshell.Io\n', 1)
    for old, new in qh.WINDOW_PATCH:
        new = new.replace('@WIDTH@', str(size[0])).replace('@HEIGHT@', str(size[1]))
        if text.count(old) != 1:
            raise SystemExit('notify_support: QuickReply.qml no longer has %r; update quick_reply_harness.WINDOW_PATCH' % old.strip()[:80])
        text = text.replace(old, new)
    end = text.rstrip().rfind('}')
    (dest / 'QuickReply.qml').write_text(text[:end] + QUICK_REPLY_CHECKS)


# The real NotificationReply.qml inside goose-notify, always (the Reply overlay for an app's own notification): its
# layer-shell window made plain the way quick reply's is, plus an `rcheck` IPC target in the scratch copy only.
# status() is the overlay's own counts-and-flags summary (never a name, a line or a draft); key() sends a real key
# event to the overlay (the field has the focus), type() puts words in the field as typing does.
REPLY_CHECKS = '''
    IpcHandler {
        target: "rcheck"
        function status(): string { return root.status(); }
        function type(text: string): string { card.setText(text); root.edited(text); return "ok"; }
        function key(name: string): string {
            const code = {enter: Qt.Key_Return, escape: Qt.Key_Escape}[name];
            if (code === undefined) return "unknown";
            events.keyClick(code, Qt.NoModifier, -1);
            return "ok";
        }
        function press(name: string): string {
            const code = {escape: Qt.Key_Escape}[name];
            if (code === undefined) return "unknown";
            events.keyPress(code, Qt.NoModifier, -1);
            return "ok";
        }
        function release(name: string): string {
            const code = {escape: Qt.Key_Escape}[name];
            if (code === undefined) return "unknown";
            events.keyRelease(code, Qt.NoModifier, -1);
            return "ok";
        }
        function field(): string { return card.text; }
        function clipboard(): string { return Quickshell.clipboardText; }
        // What the overlay shows (checks only: the production status() never holds text).
        function view(): string {
            return JSON.stringify({name: root.item ? root.item.name : "", where: card.whereText, placeholder: card.placeholderText,
                                   lines: root.item ? root.item.recent.map(line => line.text) : [], error: card.errorText});
        }
        function capture(path: string): string { root.capture(path, null); return "ok"; }
    }
    TestEvent { id: events }
}
'''


def real_notification_reply(dest: Path, size=(1920, 1080)):
    sys.path.insert(0, str(ROOT / 'tests'))
    import quick_reply_harness as qh
    qh.patch_window(dest / 'NotificationReply.qml', qh.REPLY_WINDOW_PATCH, size, 'NotificationReply.qml')
    text = (dest / 'NotificationReply.qml').read_text()
    text = text.replace('import "style"\n', 'import QtTest\nimport Quickshell.Io\nimport "style"\n', 1)
    end = text.rstrip().rfind('}')
    (dest / 'NotificationReply.qml').write_text(text[:end] + REPLY_CHECKS)


def scratch_copy(dest: Path, quick_reply=True, layer_shell=False):
    """goose-notify in `dest`: patched, the kit linked from the repo, and quick reply as asked: True the stand-in,
    False none at all (the Loader finds no file), 'real' the real QuickReply.qml made offscreen-safe. `layer_shell`
    leaves NotificationCards.qml as it is (its PanelWindow talks layer shell: for tests/fake_layer_shell.py)."""
    dest.mkdir(parents=True)
    for path in NOTIFY.iterdir():
        if path.is_file() and path.suffix in ('.qml', '.js'):
            if path.name.startswith('QuickReply') and quick_reply is not True and quick_reply != 'real':
                continue
            shutil.copy(path, dest / path.name)
    text = (dest / 'NotificationCards.qml').read_text()
    for old, new in [] if layer_shell else WINDOW_PATCH:
        if text.count(old) != 1:
            raise SystemExit(f'notify_support: NotificationCards.qml no longer has {old.strip()!r}; update WINDOW_PATCH')
        text = text.replace(old, new)
    (dest / 'NotificationCards.qml').write_text(text)
    real_notification_reply(dest)
    if quick_reply == 'real':
        real_quick_reply(dest)
    elif quick_reply:
        (dest / 'QuickReply.qml').write_text(QUICK_REPLY_STUB)
    (dest / 'style').symlink_to(KIT)
    (dest / 'motion').symlink_to(MOTION)
    return dest / 'notify.qml'


def start_private_bus(folder: Path, runtime: Path, services: Path = None):
    """A session bus of its own: a dbus-daemon with no service directories (so it activates nothing), or with
    only `services` (a folder of the test's own activation files). Returns (address, pid)."""
    (folder / 'bus.conf').write_text(
        '<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" '
        '"http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">'
        '<busconfig><type>session</type><listen>unix:tmpdir=' + str(runtime) + '</listen><auth>EXTERNAL</auth>'
        + (f'<servicedir>{services}</servicedir>' if services else '') +
        '<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/>'
        '<allow own="*"/></policy></busconfig>')
    bare = {'PATH': '/usr/bin:/bin', 'XDG_RUNTIME_DIR': str(runtime)}
    address, pid = subprocess.check_output([DBUS_DAEMON, '--config-file=' + str(folder / 'bus.conf'), '--fork',
                                            '--print-address=1', '--print-pid=1'], text=True, env=bare).splitlines()
    return address, int(pid)


def environment(runtime: Path, home: Path, bus: str, **extra):
    """The stripped environment of every Qt process here."""
    env = {'PATH': '/usr/bin:/bin', 'HOME': str(home), 'LANG': 'C.UTF-8', 'XDG_RUNTIME_DIR': str(runtime),
           'XDG_CONFIG_HOME': str(home / 'config'), 'XDG_CACHE_HOME': str(home / 'cache'),
           'XDG_DATA_HOME': str(home / 'data'), 'XDG_STATE_HOME': str(home / 'state'),
           'DBUS_SESSION_BUS_ADDRESS': bus, 'DBUS_SYSTEM_BUS_ADDRESS': 'unix:path=%s/no-system-bus' % runtime,
           'QT_QPA_PLATFORM': 'offscreen', 'QT_QUICK_BACKEND': 'software', 'GOOSE_UISHOT': '1',
           'QS_DISABLE_CRASH_HANDLER': '1', 'NO_AT_BRIDGE': '1'}
    env.update(extra)
    return env


def wait_for(check, seconds=8.0, step=0.05):
    end = time.time() + seconds
    while time.time() < end:
        value = check()
        if value:
            return value
        time.sleep(step)
    return check()


class Rig:
    """The private world: a bus, a runtime folder, a scratch home. `with Rig() as rig`."""

    def __init__(self, services=False):
        self.work = Path(tempfile.mkdtemp(prefix='notify-', dir='/tmp'))
        # Quickshell's socket path is limited to 108 bytes: a short runtime folder, mode 0700.
        self.runtime = Path(tempfile.mkdtemp(prefix='gn-rt-', dir='/tmp'))
        os.chmod(self.runtime, 0o700)
        self.home = self.work / 'home'
        self.home.mkdir()
        self.services = None
        if services:
            self.services = self.work / 'services'
            self.services.mkdir()
        self.bus, self.bus_pid = start_private_bus(self.work, self.runtime, self.services)
        self.children = []

    def env(self, **extra):
        return environment(self.runtime, self.home, self.bus, **extra)

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    def close(self):
        for child in reversed(self.children):
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()
            if child.stdout:
                child.stdout.close()
        self.children = []
        for log in getattr(self, 'logs', []):
            log.close()
        try:
            os.kill(self.bus_pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        shutil.rmtree(self.runtime, ignore_errors=True)
        shutil.rmtree(self.work, ignore_errors=True)

    def open_log(self, name):
        """A log file in the work folder, closed with the rig."""
        self.logs = getattr(self, 'logs', [])
        self.logs.append(open(self.work / name, 'w'))
        return self.logs[-1]

    def spawn(self, argv, **kw):
        child = subprocess.Popen(argv, stdin=subprocess.DEVNULL, **kw)
        self.children.append(child)
        return child

    def start_layer_shell(self):
        """tests/fake_layer_shell.py on a private socket in the runtime folder; returns (the log of its layer-shell
        requests, the environment a Qt client needs to use it)."""
        log = self.work / 'layer-shell.log'
        self.spawn([sys.executable, '-I', str(ROOT / 'tests/fake_layer_shell.py'), str(log)],
                   env={'PATH': '/usr/bin:/bin', 'XDG_RUNTIME_DIR': str(self.runtime)}, stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL)
        if not wait_for(lambda: log.exists() and 'ready' in log.read_text(), 5):
            raise SystemExit('notify_support: the fake layer shell did not start')
        return log, {'QT_QPA_PLATFORM': 'wayland', 'WAYLAND_DISPLAY': 'wayland-fake'}

    def start_notify(self, quick_reply=True, layer_shell=False, **extra):
        """A goose-notify under this rig's scratch HOME, at ~/.local/lib/goose-notify/notify.qml (where the
        bridge looks for it); the log of each start is kept (quickshell.log, then quickshell.log.2...)."""
        folder = self.home / '.local/lib/goose-notify'
        if folder.exists():
            shutil.rmtree(folder)
        config = scratch_copy(folder, quick_reply, layer_shell)
        self.starts = getattr(self, 'starts', 0) + 1
        log = self.open_log('quickshell.log' if self.starts == 1 else f'quickshell.log.{self.starts}')
        child = self.spawn([QUICKSHELL, '--no-color', '-p', str(config)], env=self.env(**extra), stdout=log,
                           stderr=subprocess.STDOUT)
        return Instance(self, child, folder, log.name)


class Instance:
    """One running goose-notify, addressed by pid."""

    def __init__(self, rig, child, folder, log):
        self.rig, self.child, self.folder, self.log_path = rig, child, folder, log
        self.pid = child.pid
        self.state_dir = rig.runtime / 'goose-notify'

    @classmethod
    def attach(cls, rig, pid, folder, log):
        """An instance somebody else started (D-Bus activation): addressed by pid; stop() kills that pid."""
        self = cls.__new__(cls)
        self.rig, self.child, self.folder, self.log_path, self.pid = rig, None, folder, log, pid
        self.state_dir = rig.runtime / 'goose-notify'
        return self

    def ipc(self, function, *args, target='notify', timeout=10):
        result = subprocess.run([QUICKSHELL, 'ipc', '--pid', str(self.pid), 'call', target, function, *map(str, args)],
                                env=self.rig.env(), capture_output=True, text=True, timeout=timeout,
                                stdin=subprocess.DEVNULL)
        return (result.stdout + result.stderr).strip()

    def json(self, function, *args, target='notify'):
        return json.loads(self.ipc(function, *args, target=target))

    def status(self):
        return self.json('status')

    def ready(self, seconds=15):
        """Waits until it answers IPC and the server was created (the pid file is written)."""
        def answered():
            try:
                return self.status()['folderReady']
            except (ValueError, KeyError, subprocess.SubprocessError):
                return False
        return bool(wait_for(answered, seconds, 0.2))

    def log(self):
        return Path(self.log_path).read_text(errors='replace')

    def changed(self):
        try:
            return json.loads((self.state_dir / 'changed').read_text())
        except (OSError, ValueError):
            return {}

    def stop(self):
        if self.child is None:
            with contextlib.suppress(ProcessLookupError):
                os.kill(self.pid, signal.SIGKILL)
        elif self.child.poll() is None:
            self.child.kill()
            self.child.wait()

    def alive(self):
        if self.child is None:
            return os.path.exists(f'/proc/{self.pid}')
        return self.child.poll() is None


class Client:
    """An app on the private bus: sends notifications and records the server's signals."""

    def __init__(self, address):
        # (unittest resets the warning filters when it starts a run, so this goes here, not at import.)
        warnings.filterwarnings('ignore', category=DeprecationWarning)
        warnings.filterwarnings('ignore', module=r'gi(\.|$)')
        import dbus
        from dbus.mainloop.glib import DBusGMainLoop
        from gi.repository import GLib
        self.dbus = dbus
        DBusGMainLoop(set_as_default=True)
        self.bus = dbus.bus.BusConnection(address)
        self.context = GLib.MainContext.default()
        self.signals = []
        self.bus.add_signal_receiver(self.heard, dbus_interface='org.freedesktop.Notifications', member_keyword='member')
        self.server = None

    def heard(self, *args, member=None):
        self.signals.append((str(member),) + tuple(int(a) if isinstance(a, (self.dbus.UInt32, self.dbus.Int32)) else str(a)
                                                   for a in args))

    def pump(self, seconds=0.3):
        end = time.time() + seconds
        while time.time() < end:
            while self.context.iteration(False):
                pass
            time.sleep(0.02)

    def interface(self):
        if self.server is None:
            self.server = self.dbus.Interface(self.bus.get_object('org.freedesktop.Notifications', '/org/freedesktop/Notifications'),
                                              'org.freedesktop.Notifications')
        return self.server

    def notify(self, summary='Hello', body='', app='App', replaces=0, icon='', actions=(), hints=None, timeout=-1):
        hints = {k: v for k, v in (hints or {}).items()}
        self.pump(0.05)
        return int(self.interface().Notify(app, replaces, icon, summary, body, list(actions), hints, timeout))

    def hint_strings(self, *values):
        return self.dbus.Array(list(values), signature='s')

    def closed(self, ident):
        """The reason of the NotificationClosed signal for `ident` (D-Bus: 1 expired, 2 dismissed, 3 closed by a call, 2
        again after an action), or None."""
        for signal in self.signals:
            if signal[0] == 'NotificationClosed' and signal[1] == ident:
                return signal[2]
        return None

    def wait_closed(self, ident, seconds=4.0):
        end = time.time() + seconds
        while time.time() < end:
            self.pump(0.1)
            reason = self.closed(ident)
            if reason is not None:
                return reason
        return None

    def invoked(self, ident):
        return [s[2] for s in self.signals if s[0] == 'ActionInvoked' and s[1] == ident]

    def owner_pid(self):
        """The pid of whoever owns org.freedesktop.Notifications on this bus, or None."""
        try:
            owner = self.bus.get_name_owner('org.freedesktop.Notifications')
            return int(self.bus.call_blocking('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus',
                                              'GetConnectionUnixProcessID', 's', (str(owner),)))
        except self.dbus.DBusException:
            return None
