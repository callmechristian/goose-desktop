"""The presentation supervisor: `desktop-presentation _present-worker`, run in the transient unit
goose-present.service (systemd-run --user --collect, Type=notify; its ExecStopPost is `_present-cleanup`).

While it runs, a presentation is on. It holds:
  - the 'present' lease in desktop-presentation's state (its own pid), with presentation mode on;
  - a logind inhibitor (idle and the lid switch, block, "GoOSe" / "Presenting");
  - the MPRIS player org.mpris.MediaPlayer2.goose_slides ("GoOSe slides", always Playing, titled "Presenting"),
    so the phone's media buttons (KDE Connect) click the slides: Next and Previous (PlayPause blanks the screen;
    see MPRIS_ACTIONS for why Play and Pause do nothing);
  - the mirror of the laptop's panel to a projector (when one is connected and the setting is on, and again when
    a projector is plugged in later), through the presenter-mirror.lua module in Hyprland;
  - pdfpc, when `desktop-presentation pdf` asked for a PDF (a child of this unit; the path came over the private
    socket, never through an argv that is logged). A presentation that started for its PDF ends with it.
Requests arrive on a private socket (/run/user/<uid>/desktop-presentation/present.sock: only this user, one JSON
line each way). Hyprland's events come from its event socket. Nothing private is logged.

`Session` is the logic and needs neither GLib nor D-Bus (tests drive it with fakes); `serve` connects it to them.
"""
import json
import os
from pathlib import Path
import signal
import socket
import struct
import subprocess
import sys
import time

MPRIS_NAME = 'org.mpris.MediaPlayer2.goose_slides'
MPRIS_PATH = '/org/mpris/MediaPlayer2'
ROOT_INTERFACE = 'org.mpris.MediaPlayer2'
PLAYER_INTERFACE = 'org.mpris.MediaPlayer2.Player'
IDENTITY = 'GoOSe slides'
TRACK = '/org/mpris/MediaPlayer2/goose_slides/presenting'
# The phone's media buttons click the slides: next and previous; PlayPause blanks (or unblanks) the screen. Play,
# Pause and Stop are answered and do nothing: KDE Connect's "Pause media during calls" (on by default) pauses every
# Playing player when the phone rings (Pause, or Stop where CanPause is false) and calls Play when the call ends,
# which would blank the projector, or type "b" into the focused window, twice a call. CanPause is false, so the
# phone's notification offers no pause button that would do nothing; its next and previous buttons stay, and the
# phone blanks with KDE Connect's "Blank screen" run command.
MPRIS_ACTIONS = {'Next': 'next', 'Previous': 'prev', 'PlayPause': 'blank'}
MPRIS_XML = '''<node>
  <interface name="org.mpris.MediaPlayer2">
    <method name="Raise"/>
    <method name="Quit"/>
    <property name="CanQuit" type="b" access="read"/>
    <property name="CanRaise" type="b" access="read"/>
    <property name="HasTrackList" type="b" access="read"/>
    <property name="Identity" type="s" access="read"/>
    <property name="SupportedUriSchemes" type="as" access="read"/>
    <property name="SupportedMimeTypes" type="as" access="read"/>
  </interface>
  <interface name="org.mpris.MediaPlayer2.Player">
    <method name="Next"/>
    <method name="Previous"/>
    <method name="Pause"/>
    <method name="PlayPause"/>
    <method name="Stop"/>
    <method name="Play"/>
    <method name="Seek"><arg direction="in" name="Offset" type="x"/></method>
    <method name="SetPosition"><arg direction="in" name="TrackId" type="o"/><arg direction="in" name="Position" type="x"/></method>
    <method name="OpenUri"><arg direction="in" name="Uri" type="s"/></method>
    <signal name="Seeked"><arg name="Position" type="x"/></signal>
    <property name="PlaybackStatus" type="s" access="read"/>
    <property name="Rate" type="d" access="read"/>
    <property name="Metadata" type="a{sv}" access="read"/>
    <property name="Volume" type="d" access="read"/>
    <property name="Position" type="x" access="read"/>
    <property name="MinimumRate" type="d" access="read"/>
    <property name="MaximumRate" type="d" access="read"/>
    <property name="CanGoNext" type="b" access="read"/>
    <property name="CanGoPrevious" type="b" access="read"/>
    <property name="CanPlay" type="b" access="read"/>
    <property name="CanPause" type="b" access="read"/>
    <property name="CanSeek" type="b" access="read"/>
    <property name="CanControl" type="b" access="read"/>
  </interface>
</node>'''
MIRROR_CLASS = 'at.yrlf.wl_mirror'
HOTPLUG_DELAY = 1.5     # seconds a projector that was just plugged in gets to settle before it is mirrored
VERIFY_DELAY = 6.0      # seconds a mirror gets to open its window
# A presentation started for a PDF that never gets one (the command that asked for it died) ends after this.
PDF_WAIT = 90.0
MAX_REQUEST = 65536
MAX_EVENTS = 1 << 20


def log(message):
    print('Presenting: ' + message, file=sys.stderr, flush=True)


class Session:
    """A presentation's state and decisions. `core` is desktop-presentation itself (its reconcile, settings,
    Hyprland calls and slide clicks); `spawn(argv, env)` starts pdfpc and returns its pid; `kill(pid, sig)`."""

    def __init__(self, core, origin='manual', mirror=None, target=None, clock=time.time, spawn=None, kill=os.kill):
        self.core = core
        self.origin = origin
        self.settings = core.load_settings()
        # Whether this presentation shows the panel on a projector: the setting, or what the command asked.
        self.want_mirror = self.settings['mirror_on_present'] if mirror is None else bool(mirror)
        self.target = target
        self.clock = clock
        self.spawn = spawn
        self.kill = kill
        self.lease = None
        self.published = {'mirror': None, 'mirrored': False, 'frozen': False, 'clicker': False, 'pdf': False}
        self.mirror_window = None
        self.pdf_pid = None
        self.mirror_before_pdf = False
        self.pdf_seen = False
        self.ended = False
        # (seconds, function) the adapter runs later; drained after every call into the session.
        self.timers = []

    # -- the lease ------------------------------------------------------------------------------------------
    def begin(self):
        """Take the 'present' lease (this process) and turn presentation mode on."""
        pid = os.getpid()
        start = self.core.process_start(pid)
        if not start:
            raise self.core.PresentationError('The presentation could not identify its own process.')
        self.lease = {'pid': pid, 'start': start, 'since': int(self.clock())}
        if self.origin == 'pdf':
            self.timers.append((PDF_WAIT, self.pdf_or_end))

        def take(control):
            # The mode the user had goes into the lease: a manual "on" comes back when the presentation ends
            # (anything else returns to automatic, never "off").
            self.lease['mode_before'] = control.get('mode') if control.get('mode') in ('auto', 'on', 'off') else 'auto'
            control['mode'] = 'on'
            extra = control.get('holders') if isinstance(control.get('holders'), dict) else {}
            extra['present'] = dict(self.lease, **self.published)
            control['holders'] = extra
        return self.core.reconcile(take)

    def publish(self, **changes):
        """Write what changed into the lease, which status.json shows (only while the lease is still ours)."""
        self.published.update(changes)
        if self.lease is None:
            return None
        lease = dict(self.lease, **self.published)
        pid = self.lease['pid']

        def update(control):
            extra = control.get('holders')
            if isinstance(extra, dict) and isinstance(extra.get('present'), dict) and extra['present'].get('pid') == pid:
                extra['present'] = lease
        return self.core.reconcile(update)

    def clicker(self, ready):
        if self.published['clicker'] != bool(ready):
            self.publish(clicker=bool(ready))

    def click(self, action):
        """A slide click from the phone's media buttons."""
        try:
            if not self.core.deliver(action):
                log('a click did not reach the slides')
        except self.core.PresentationError as error:
            log(str(error))

    # -- the mirror -----------------------------------------------------------------------------------------
    def mirror_on(self, target=None, quiet=False):
        """Mirror the internal panel to `target` (the --to screen, else the first external one). quiet: a mirror
        this presentation starts by itself, which fails without a word."""
        try:
            if self.pdf_pid is not None:
                raise self.core.PresentationError('pdfpc shows the slides on the projector itself: close the PDF first.')
            source, chosen = self.core.mirror_route(self.core.hypr_json('monitors'), target, preferred=self.target)
            backend = self.core.load_settings()['mirror_backend']
            # The intent goes into the lease first: a worker that dies right after the start still has its
            # mirror closed by the cleanup.
            if not self.published['mirrored']:
                self.publish(mirrored=True)
            answer = self.core.lua_value('goose_mirror.start(%s, %s, %s)' % (
                self.core.lua_string(source), self.core.lua_string(chosen), self.core.lua_string(backend)))
            if answer not in ('STARTED', 'RUNNING'):
                raise self.core.PresentationError(self.core.mirror_problem(answer))
        except self.core.PresentationError as error:
            if quiet:
                log('no mirror: ' + str(error))
                return {'ok': False, 'error': str(error)}
            raise
        self.want_mirror = True
        if answer == 'STARTED':
            self.mirror_window = None
            self.timers.append((VERIFY_DELAY, self.verify_mirror))
        else:
            # A mirror that was open already stays where it is: it is published on its own screen.
            chosen = self.adopt_mirror_window() or chosen
        self.publish(mirror={'from': source, 'to': chosen}, frozen=False)
        return {'ok': True}

    def adopt_mirror_window(self):
        """Take an open mirror window as this presentation's: its address (as Hyprland's events write it: hex,
        no 0x) goes into mirror_window; the name of its screen is returned (None without a window, or when its
        screen can't be told)."""
        try:
            clients = self.core.hypr_json('clients')
        except self.core.PresentationError:
            return None
        for client in clients:
            if isinstance(client, dict) and client.get('class') == MIRROR_CLASS and isinstance(client.get('address'), str):
                address = client['address']
                self.mirror_window = address[2:] if address.startswith('0x') else address
                try:
                    names = {monitor.get('id'): monitor.get('name') for monitor in self.core.hypr_json('monitors')
                             if isinstance(monitor, dict)}
                except self.core.PresentationError:
                    names = {}
                name = names.get(client.get('monitor'))
                return name if self.core.valid_output(name) else None
        return None

    def mirror_off(self, by_user=True):
        if by_user:
            self.want_mirror = False
        self.core.lua_eval(self.core.STOP_MIRROR)
        self.mirror_window = None
        if self.published['mirror'] or self.published['frozen']:
            self.publish(mirror=None, frozen=False)
        return {'ok': True}

    def mirror_freeze(self):
        """Freeze the projector's picture (the screen can change unseen), or let it follow again."""
        if not self.published['mirror']:
            raise self.core.PresentationError('Nothing is mirrored.')
        frozen = not self.published['frozen']
        result = self.core.run([self.core.WL_PRESENT, 'freeze' if frozen else 'unfreeze'], timeout=5)
        if result.returncode:
            raise self.core.PresentationError('The mirror did not take the change.')
        self.publish(frozen=frozen)
        return {'ok': True, 'frozen': frozen}

    def verify_mirror(self):
        """A mirror whose window never opened (wl-mirror failed) is no mirror."""
        if not self.published['mirror'] or self.mirror_window:
            return
        self.adopt_mirror_window()
        if self.mirror_window:
            return
        log('the mirror window did not open')
        self.publish(mirror=None, frozen=False)

    # -- pdfpc ----------------------------------------------------------------------------------------------
    def open_pdf(self, request):
        path = request.get('path')
        if not isinstance(path, str) or not os.path.isabs(path):
            raise self.core.PresentationError('That PDF could not be opened.')
        path = self.core.checked_pdf(path)
        # pdfpc finds its screens by model (desktop-presentation's pdfpc_screens, from `pdfpc -M`) and gives up on a
        # name it can't find; one screen is -S; without either, pdfpc places its windows itself.
        screens = [request.get(key) for key in ('presenter', 'presentation')]
        if all(self.core.valid_model(value) for value in screens) and screens[0] != screens[1]:
            argv = [self.core.PDFPC, '--presenter-screen=' + screens[0], '--presentation-screen=' + screens[1],
                    '--', path]
        elif request.get('single') is True:
            argv = [self.core.PDFPC, '-S', '--', path]
        else:
            argv = [self.core.PDFPC, '--', path]
        # The mirror steps aside first (pdfpc shows the slides on the projector itself) and comes back if pdfpc
        # does not start; a PDF already showing gives way only once the new one runs.
        stepped_aside = self.pdf_pid is None and self.published['mirror'] is not None
        if stepped_aside:
            self.mirror_off(by_user=False)
        try:
            pid = self.spawn(argv, self.core.session_env())
        except OSError:
            if stepped_aside:
                self.mirror_on(quiet=True)
            raise self.core.PresentationError('pdfpc could not start.')
        previous, self.pdf_pid = self.pdf_pid, pid
        if previous is not None:
            try:
                self.kill(previous, signal.SIGTERM)        # its exit no longer counts
            except OSError:
                pass
        if stepped_aside:
            self.mirror_before_pdf = True
        self.pdf_seen = True
        self.publish(pdf=True)
        return {'ok': True}

    def pdf_or_end(self):
        """A presentation started for a PDF that never got one ends (the command that asked for it is gone)."""
        if self.origin == 'pdf' and not self.pdf_seen:
            log('no PDF arrived: the presentation ends')
            self.ended = True

    def child_exited(self, pid, status=None, ran=None):
        """pdfpc ended, with exit `status` after `ran` seconds. True when the presentation ends with it (one started
        for its PDF). A pdfpc that fails as it starts (a PDF poppler can't read, a screen it can't find) is reported:
        at once while the presentation goes on; by the unit's cleanup when it ends with it, because the end of
        presentation mode clears the notifications on screen."""
        if pid != self.pdf_pid:
            return False
        self.pdf_pid = None
        failed = type(status) is int and status > 0 and ran is not None and ran < self.core.PDF_FAILS_WITHIN
        if failed:
            log('pdfpc ended with status %d after %.1f s' % (status, ran))
        if self.origin == 'pdf':
            self.publish(pdf=False, **({'pdf_failed': True} if failed else {}))
            self.ended = True
            return True
        self.publish(pdf=False)
        if failed:
            self.core.notify(self.core.PDF_FAILED)
        if self.mirror_before_pdf and self.want_mirror:
            self.mirror_before_pdf = False
            self.mirror_on(quiet=True)
        return False

    # -- requests and events --------------------------------------------------------------------------------
    def request(self, message):
        """One request from desktop-presentation (the private socket): its answer, {'ok': ...}."""
        try:
            if not isinstance(message, dict):
                raise self.core.PresentationError('Unknown request.')
            op, arg, target = message.get('op'), message.get('arg'), message.get('to')
            if target is not None and not self.core.valid_output(target):
                raise self.core.PresentationError('Unknown screen.')
            if op == 'mirror' and arg == 'on':
                return self.mirror_on(target=target)
            if op == 'mirror' and arg == 'off':
                return self.mirror_off()
            if op == 'mirror' and arg == 'freeze':
                return self.mirror_freeze()
            if op == 'pdf':
                return self.open_pdf(message)
            if op == 'status':
                return {'ok': True, 'present': {key: value for key, value in self.published.items()}}
            raise self.core.PresentationError('Unknown request.')
        except self.core.PresentationError as error:
            return {'ok': False, 'error': str(error)}
        except OSError:
            return {'ok': False, 'error': 'The presentation could not do that.'}

    def event(self, name, data):
        """One line of Hyprland's event socket ("name>>data")."""
        if name == 'openwindow':
            fields = data.split(',', 3)
            if len(fields) >= 3 and fields[2] == MIRROR_CLASS:
                self.mirror_window = fields[0]
        elif name == 'closewindow':
            if self.mirror_window and data.strip() == self.mirror_window:
                self.mirror_window = None
                if self.published['mirror']:
                    self.publish(mirror=None, frozen=False)
        elif name == 'monitorremoved':
            mirror = self.published['mirror']
            if mirror and data.strip() in (mirror['from'], mirror['to']):
                # presenter-mirror.lua closes the window first; this also covers a config without it.
                self.mirror_off(by_user=False)
        elif name == 'monitoraddedv2':
            fields = data.split(',', 2)
            output = fields[1] if len(fields) >= 2 else ''
            if (self.want_mirror and not self.published['mirror'] and self.pdf_pid is None
                    and self.core.valid_output(output) and not self.core.INTERNAL.match(output)):
                self.timers.append((HOTPLUG_DELAY, lambda: self.mirror_on(target=output, quiet=True)))


# ---------------------------------------------------------------------------------------------------------------
# The adapter: GLib's main loop, D-Bus, sockets and the unit's readiness
# ---------------------------------------------------------------------------------------------------------------

def glib_unix():
    """GLibUnix (GLib 2.84+), or GLib's deprecated twins before it."""
    import gi
    try:
        gi.require_version('GLibUnix', '2.0')
        from gi.repository import GLibUnix
        return GLibUnix.fd_add_full, GLibUnix.signal_add
    except (ImportError, ValueError):
        from gi.repository import GLib
        return GLib.unix_fd_add_full, GLib.unix_signal_add


def notify_ready(status='Presenting'):
    """READY=1 to systemd (the unit is Type=notify, so `present on` returns once the presentation runs)."""
    address = os.environ.get('NOTIFY_SOCKET', '')
    if not address:
        return False
    if address.startswith('@'):
        address = '\0' + address[1:]
    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as connection:
        connection.connect(address)
        connection.sendall(b'READY=1\nSTATUS=' + status.encode())
    return True


def take_inhibitor(Gio, GLib):
    """logind's idle and lid-switch inhibitor (block): the fd that holds it, or None."""
    try:
        system = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
        reply, fds = system.call_with_unix_fd_list_sync(
            'org.freedesktop.login1', '/org/freedesktop/login1', 'org.freedesktop.login1.Manager', 'Inhibit',
            GLib.Variant('(ssss)', ('idle:handle-lid-switch', 'GoOSe', 'Presenting', 'block')),
            GLib.VariantType.new('(h)'), Gio.DBusCallFlags.NONE, 5000, None, None)
        index = reply.unpack()[0]
        owned = fds.steal_fds() if fds is not None else []
        for number, fd in enumerate(owned):
            if number != index:
                os.close(fd)
        return owned[index] if 0 <= index < len(owned) else None
    except (GLib.Error, IndexError, TypeError) as error:
        log('the screen may sleep: no inhibitor (%s)' % type(error).__name__)
        return None


def mpris_properties(GLib):
    V = GLib.Variant
    return {
        ROOT_INTERFACE: {
            'CanQuit': V('b', False), 'CanRaise': V('b', False), 'HasTrackList': V('b', False),
            'Identity': V('s', IDENTITY), 'SupportedUriSchemes': V('as', []), 'SupportedMimeTypes': V('as', []),
        },
        PLAYER_INTERFACE: {
            'PlaybackStatus': V('s', 'Playing'), 'Rate': V('d', 1.0),
            'Metadata': V('a{sv}', {'mpris:trackid': V('o', TRACK), 'xesam:title': V('s', 'Presenting')}),
            'Volume': V('d', 1.0), 'Position': V('x', 0), 'MinimumRate': V('d', 1.0), 'MaximumRate': V('d', 1.0),
            # CanPause false: see MPRIS_ACTIONS.
            'CanGoNext': V('b', True), 'CanGoPrevious': V('b', True), 'CanPlay': V('b', True),
            'CanPause': V('b', False), 'CanSeek': V('b', False), 'CanControl': V('b', True),
        },
    }


class Player:
    """"GoOSe slides" on the session bus while the presentation runs."""

    def __init__(self, Gio, GLib, bus, on_click, on_ready):
        self.GLib, self.bus, self.on_click, self.on_ready = GLib, bus, on_click, on_ready
        self.properties = mpris_properties(GLib)
        info = Gio.DBusNodeInfo.new_for_xml(MPRIS_XML)
        self.registrations = [bus.register_object(MPRIS_PATH, interface, self.method_call, self.get_property, None)
                              for interface in info.interfaces]
        self.owner = Gio.bus_own_name_on_connection(bus, MPRIS_NAME, Gio.BusNameOwnerFlags.DO_NOT_QUEUE,
                                                    self.acquired, self.lost)
        self.Gio = Gio

    def acquired(self, *_):
        self.on_ready(True)

    def lost(self, *_):
        self.on_ready(False)

    def method_call(self, connection, sender, path, interface, method, parameters, invocation):
        invocation.return_value(None)
        action = MPRIS_ACTIONS.get(method) if interface == PLAYER_INTERFACE else None
        if action:
            # After the reply: the phone never waits for the slides.
            def click():
                self.on_click(action)
                return False
            self.GLib.idle_add(click)

    def get_property(self, connection, sender, path, interface, name):
        return self.properties.get(interface, {}).get(name)

    def close(self):
        self.Gio.bus_unown_name(self.owner)
        for registration in self.registrations:
            self.bus.unregister_object(registration)


class ControlServer:
    """The private socket desktop-presentation asks: this user only, one JSON line in, one out."""

    def __init__(self, path, handle, fd_add, GLib):
        self.path, self.handle = Path(path), handle
        try:
            info = self.path.lstat()
            if info.st_uid == os.getuid() and not self.path.is_dir():
                self.path.unlink()                  # left by a presentation that did not end cleanly
        except FileNotFoundError:
            pass
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        old = os.umask(0o177)
        try:
            self.server.bind(str(self.path))
        finally:
            os.umask(old)
        os.chmod(self.path, 0o600)
        self.server.listen(4)
        self.server.setblocking(False)
        self.watch = fd_add(GLib.PRIORITY_DEFAULT, self.server.fileno(), GLib.IOCondition.IN, self.accept)

    def accept(self, *_):
        try:
            connection, _ = self.server.accept()
        except (BlockingIOError, InterruptedError):
            return True
        except OSError:
            return False
        with connection:
            try:
                pid, uid, gid = struct.unpack('3i', connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED,
                                                                          struct.calcsize('3i')))
                if uid != os.getuid():
                    return True
                connection.settimeout(3)
                data = b''
                while not data.endswith(b'\n') and len(data) <= MAX_REQUEST:
                    chunk = connection.recv(4096)
                    if not chunk:
                        break
                    data += chunk
                try:
                    message = json.loads(data) if len(data) <= MAX_REQUEST else None
                except ValueError:
                    message = None
                reply = self.handle(message)
                connection.sendall(json.dumps(reply).encode() + b'\n')
            except OSError:
                pass
        return True

    def close(self):
        self.server.close()
        try:
            self.path.unlink()
        except OSError:
            pass


class Events:
    """Hyprland's event socket (socket2), line by line."""

    def __init__(self, env, on_event, fd_add, GLib):
        self.on_event, self.buffer = on_event, b''
        path = Path(env.get('XDG_RUNTIME_DIR', '')) / 'hypr' / env.get('HYPRLAND_INSTANCE_SIGNATURE', '') / '.socket2.sock'
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(str(path))
        self.sock.setblocking(False)
        self.watch = fd_add(GLib.PRIORITY_DEFAULT, self.sock.fileno(),
                            GLib.IOCondition.IN | GLib.IOCondition.HUP | GLib.IOCondition.ERR, self.readable)

    def readable(self, *_):
        try:
            chunk = self.sock.recv(65536)
        except (BlockingIOError, InterruptedError):
            return True
        except OSError:
            chunk = b''
        if not chunk:
            log('the desktop event stream ended')
            self.sock.close()
            return False
        self.buffer += chunk
        if len(self.buffer) > MAX_EVENTS:
            self.buffer = b''
        while b'\n' in self.buffer:
            line, self.buffer = self.buffer.split(b'\n', 1)
            name, found, data = line.decode('utf-8', 'replace').partition('>>')
            if found and name in ('openwindow', 'closewindow', 'monitorremoved', 'monitoraddedv2'):
                self.on_event(name, data)
        return True

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


def serve(core, origin='manual', mirror=None, target=None):
    """The worker's main loop, in goose-present.service until it is stopped (present off, logout) or its PDF ends."""
    if not os.environ.get('NOTIFY_SOCKET'):
        raise core.PresentationError('Presenting runs in its own service: use desktop-presentation present on.')
    from gi.repository import Gio, GLib
    fd_add, signal_add = glib_unix()
    loop = GLib.MainLoop()
    children = {}

    def spawn(argv, env):
        process = subprocess.Popen(argv, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL, close_fds=True)
        started = time.monotonic()
        children[process.pid] = process
        pidfd = os.pidfd_open(process.pid)

        def gone(*_):
            os.close(pidfd)
            status = process.wait()
            children.pop(process.pid, None)
            try:
                ending = session.child_exited(process.pid, status, time.monotonic() - started)
            except (core.PresentationError, OSError) as error:
                log(str(error) if isinstance(error, core.PresentationError) else 'the PDF ended uncleanly')
                ending = session.origin == 'pdf'
            settle(ending)
            return False
        fd_add(GLib.PRIORITY_DEFAULT, pidfd, GLib.IOCondition.IN, gone)
        return process.pid

    session = Session(core, origin=origin, mirror=mirror, target=target, spawn=spawn)

    def later(function):
        def fire():
            try:
                function()
            except (core.PresentationError, OSError) as error:
                log(str(error) if isinstance(error, core.PresentationError) else 'a delayed step failed')
            settle()
            return False
        return fire

    def settle(ending=False):
        """After every call into the session: run the timers it asked for, and stop when it ended."""
        while session.timers:
            seconds, function = session.timers.pop(0)
            GLib.timeout_add(int(seconds * 1000), later(function))
        if ending or session.ended:
            loop.quit()

    def handle(message):
        reply = session.request(message)
        settle()
        return reply

    def event(name, data):
        try:
            session.event(name, data)
        except (core.PresentationError, OSError) as error:
            log(str(error) if isinstance(error, core.PresentationError) else 'a desktop event could not be handled')
        settle()

    def ready(value):
        try:
            session.clicker(value)
        except (core.PresentationError, OSError) as error:
            log(str(error) if isinstance(error, core.PresentationError) else 'the clicker state was not saved')

    def stop(*_):
        loop.quit()
        return False

    # The private socket comes first: a request sent once the lease shows (the dock, the menu) waits in its
    # queue until the loop runs, instead of finding no socket.
    core.initialize()
    control = ControlServer(core.ROOT / 'present.sock', handle, fd_add, GLib)
    session.begin()
    inhibitor = take_inhibitor(Gio, GLib)
    try:
        player = Player(Gio, GLib, Gio.bus_get_sync(Gio.BusType.SESSION, None), session.click, ready)
    except GLib.Error as error:
        player = None
        log('no phone clicker: the session bus is unavailable (%s)' % type(error).__name__)
    try:
        events = Events(core.session_env(), event, fd_add, GLib)
    except OSError:
        events = None
        log('no desktop events: a projector plugged in later is not mirrored by itself')
    if session.want_mirror:
        session.mirror_on(target=target, quiet=True)
    settle()
    for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal_add(GLib.PRIORITY_HIGH, number, stop)
    notify_ready()
    try:
        loop.run()
    finally:
        control.close()
        if events:
            events.close()
        if player:
            player.close()
        if inhibitor is not None:
            os.close(inhibitor)
        for process in list(children.values()):
            if process.poll() is None:
                process.terminate()
    return 0
