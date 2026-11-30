"""Instant replay for desktop-capture: its settings, its state file, and the worker that keeps
gpu-screen-recorder's replay buffer running in the transient unit xhr1s-screen-replay.service.

The buffer holds the last N seconds of one monitor in memory; nothing reaches the disk until a save.
desktop-capture turns it on and off, saves from it and shows its menu; this module holds what they
share and the worker, which supervises gsr:

- sleep: logind's PrepareForSleep stops gsr before the laptop sleeps (a delay inhibitor gives it the
  time; a stop already under way, say for the lock screen, is hurried) and starts it again on resume,
  unless the session is locked then.
- lock: while GoOSe's lock screen holds its lock file, gsr is stopped, so the buffer never holds the
  lock screen; it starts again on unlock. A stopped gsr drops its buffer: nothing from before survives.
- the screen it records leaving (Hyprland's monitorremoved): the replay turns off, and says why.
- gsr ending by itself: started again after a pause, at most three times within a minute; the
  third failure turns the replay off and says so. Some exits (no such screen, no encoder) are final.
- a save in progress is never cut off: a stop waits for it (the save lock).

State: $XDG_RUNTIME_DIR/desktop-capture/replay.json (0600, written whole under a lock by every writer:
the worker, the save, the on and off commands). It never says `recording: true` and takes no
presentation lease: the buffer is not a recording until it is saved.
"""
import collections
from contextlib import contextmanager
from datetime import datetime
import fcntl
import heapq
import itertools
import json
import os
from pathlib import Path
import re
import secrets
import select
import signal
import socket
import stat
import subprocess
import tempfile
import threading
import time
import warnings

import importlib.util as _importlib_util

_spec = _importlib_util.spec_from_file_location('goose_capture_gsr', str(Path(__file__).resolve().parent / 'gsr.py'))
gsr = _importlib_util.module_from_spec(_spec)
_spec.loader.exec_module(gsr)

STATE_VERSION = 1
SETTINGS_VERSION = 1
LENGTHS = (30, 60, 120, 300)
AUDIO = ('desktop', 'desktop_microphone', 'none')
PHASES = ('starting', 'buffering', 'paused', 'stopping', 'stopped', 'failed')
DEFAULT_SETTINGS = {'version': SETTINGS_VERSION, 'seconds': 30, 'audio': 'desktop', 'monitor': 'focused'}
SAVED_NAME = re.compile(r'Replay_\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}\.mp4\Z')
TOKEN = re.compile(r'[a-f0-9]{32}\Z')
STATE_FILE = 'replay.json'
STATE_LOCK = 'replay.lock'
SAVE_LOCK = 'replay-save.lock'
RUN_FILE = 'replay-run.json'
IPC_SOCKET = 'replay.sock'
LOG_FILE = 'replay.log'

READY_SECONDS = 30          # gsr answers its socket once it records; NVIDIA's start can take a while
STOP_GRACE = 8              # after SIGINT, before SIGKILL
SLEEP_GRACE = 2             # the same before sleep: logind waits 5 s for delay inhibitors
SAVE_WAIT = 8               # a stop waits this long for a save in progress
SLEEP_SAVE_WAIT = 1.0       # the same before sleep
TICK = 0.2
BACKOFF = (2.0, 5.0)        # before the second and third start after a failure
FAILURE_WINDOW = 60
MAX_FAILURES = 3
# gsr exits that a restart cannot mend: no such screen, nothing that can encode it. (Not 2: gsr also exits 2
# when the sound server has no default device to record, which a restart a moment later may well find.)
FINAL_EXITS = {gsr.EXIT_MONITOR_MISSING, 52, 53, 54}


class ReplayError(Exception):
    pass


class Busy(ReplayError):
    """A lock stayed taken for longer than the caller would wait."""


# ------------------------------------------------------------------------------------------------ private files

def read_private_json(path, default=None, limit=65536):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    except FileNotFoundError:
        return default
    with os.fdopen(fd, 'r') as source:
        info = os.fstat(source.fileno())
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or info.st_mode & 0o077 or info.st_size > limit):
            raise ReplayError('Instant replay metadata must be a private regular file.')
        try:
            return json.load(source)
        except (ValueError, UnicodeError):
            raise ReplayError('Instant replay metadata is invalid.') from None


def write_private_json(path, value):
    path = Path(path)
    descriptor, temporary = tempfile.mkstemp(prefix='.replay-', dir=path.parent)
    try:
        with os.fdopen(descriptor, 'w') as output:
            json.dump(value, output)
            output.write('\n')
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, path)
    finally:
        Path(temporary).unlink(missing_ok=True)


def open_lock(path):
    try:
        fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_CLOEXEC | os.O_NOFOLLOW, 0o600)
    except OSError as error:                # a link, a folder, no permission
        raise ReplayError('An instant replay lock is not a private regular file.') from error
    info = os.fstat(fd)
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
        os.close(fd)
        raise ReplayError('An instant replay lock is not a private regular file.')
    return fd


@contextmanager
def flocked(path, timeout=None):
    """Hold an exclusive lock on `path`: wait for it (up to `timeout` seconds; None waits for good)."""
    fd = open_lock(path)
    try:
        deadline = None if timeout is None else time.monotonic() + timeout
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | (0 if deadline is None else fcntl.LOCK_NB))
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise Busy('busy') from None
                time.sleep(0.05)
        yield fd
    finally:
        os.close(fd)


# ------------------------------------------------------------------------------------------------ settings

def validate_settings(value):
    if (not isinstance(value, dict) or set(value) != set(DEFAULT_SETTINGS)
            or type(value['version']) is not int or value['version'] != SETTINGS_VERSION
            or type(value['seconds']) is not int or value['seconds'] not in LENGTHS
            or value['audio'] not in AUDIO
            or not isinstance(value['monitor'], str)
            or not (value['monitor'] == 'focused' or gsr.MONITOR_NAME.fullmatch(value['monitor']))):
        raise ReplayError('Instant replay settings are invalid.')
    return dict(value)


def load_settings(path):
    """The saved settings; the defaults when there are none or they can't be read (the menu writes
    valid ones again)."""
    try:
        return validate_settings(read_private_json(path, dict(DEFAULT_SETTINGS)))
    except ReplayError:
        return dict(DEFAULT_SETTINGS)


def save_settings(path, settings):
    validate_settings(settings)
    write_private_json(path, settings)


def audio_arguments(audio):
    """The replay's sound as gsr's -a options: desktop-capture's system and both modes, on the default devices."""
    return gsr.audio_arguments({'desktop': 'system', 'desktop_microphone': 'both', 'none': 'none'}[audio])


# ------------------------------------------------------------------------------------------------ state

def read_state(runtime):
    value = read_private_json(Path(runtime) / STATE_FILE, {})
    if not isinstance(value, dict):
        raise ReplayError('Instant replay status is invalid.')
    return value


def update_state(runtime, changes, replace=False):
    """Change replay.json under its lock: `changes` merged into what is there (or, with replace, instead
    of it). Every writer goes through here, so none loses another's fields."""
    runtime = Path(runtime)
    with flocked(runtime / STATE_LOCK):
        state = {} if replace else read_state(runtime)
        state.update(changes)
        state['version'] = STATE_VERSION
        state['updated_at'] = time.time()
        write_private_json(runtime / STATE_FILE, state)
        return state


def starting_state(run, previous):
    """The state a new run starts from: the last saved replay is kept (the menu shares it)."""
    kept = {key: previous.get(key) for key in ('last_saved', 'saved_at', 'saved_seconds')}
    return {'version': STATE_VERSION, 'active': True, 'phase': 'starting', 'run_id': run['run_id'],
            'seconds': run['seconds'], 'target': run['target'], 'audio': run['audio'],
            'started_at': run['started_at'], 'buffer_since': None, 'paused_reason': None, 'saving': False,
            'error': None, 'reason': None, 'worker_pid': None, **kept}


def validate_run(run, token):
    if (not isinstance(run, dict) or run.get('version') != 1 or run.get('run_id') != token
            or not isinstance(run.get('target'), str) or not gsr.MONITOR_NAME.fullmatch(run['target'])
            or run.get('seconds') not in LENGTHS or run.get('audio') not in AUDIO
            or run.get('kbps') not in gsr.REPLAY_KBPS
            or type(run.get('started_at')) not in (int, float)):
        raise ReplayError('The instant replay job is invalid.')
    return run


def write_run(runtime, run):
    write_private_json(Path(runtime) / RUN_FILE, run)


def read_run(runtime, token):
    if not isinstance(token, str) or not TOKEN.fullmatch(token):
        raise ReplayError('Invalid instant replay job identity.')
    return validate_run(read_private_json(Path(runtime) / RUN_FILE), token)


def adopt_saved(reported, folder):
    """Give the file gsr saved (Replay_<date>.mp4 in `folder`) GoOSe's name, replay-<stamp>-<8hex>.mp4, without
    ever replacing a file. Returns the new path."""
    folder = Path(folder)
    if not isinstance(reported, str) or '\0' in reported:
        raise ReplayError('The recorder did not say where it saved the replay.')
    path = Path(reported)
    if not path.is_absolute() or path.parent != folder or not SAVED_NAME.fullmatch(path.name):
        raise ReplayError('The recorder saved the replay somewhere unexpected.')
    info = path.lstat()
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1
            or info.st_size == 0):
        raise ReplayError('The saved replay is not a complete private file.')
    stamp = datetime.now().strftime('%Y-%m-%d_%H-%M-%S')
    for _ in range(10):
        target = folder / ('replay-' + stamp + '-' + secrets.token_hex(4) + '.mp4')
        try:
            os.link(path, target, follow_symlinks=False)
        except FileExistsError:
            continue
        os.unlink(path)
        os.chmod(target, 0o600)            # private, like every capture (the unit's umask makes it so too)
        return target
    raise ReplayError('A unique replay file name could not be reserved.')


def lock_held(path):
    """Is GoOSe's lock screen up? desktop-lock holds an exclusive flock on its lock file while the session is
    locked; a shared, non-blocking probe fails only then, and never creates the file."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
    except OSError:
        return False
    try:
        fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    except OSError:
        return False
    finally:
        os.close(fd)
    return False


# ------------------------------------------------------------------------------------------------ supervisor

class Supervisor:
    """When gsr should run, as a state machine with no I/O of its own. The platform starts and stops gsr
    (stop_gsr, and hurry_stop when sleep comes while a stop is under way), publishes the state, keeps or
    releases the sleep inhibitor, runs timers and ends the worker; its events come back here:

        begin()                  once, at start
        ready()                  gsr answered its socket: it records
        ready_timeout()          it did not within READY_SECONDS
        exited(code)             the gsr that was started has exited (once per spawn)
        lock_changed(locked)     GoOSe's lock screen came or went
        sleep_changed(sleeping)  logind's PrepareForSleep(true / false)
        monitor_removed(name)    Hyprland removed a monitor
        session_ended()          Hyprland's event socket closed: the session is over
        stop()                   the unit is being stopped

    state: idle, starting, buffering, stopping, backoff, paused or done. `sound`: gsr records sound (it
    changes what some of its exits mean)."""

    def __init__(self, platform, target, sound=False):
        self.p = platform
        self.target = target
        self.sound = sound
        self.state = 'idle'
        self.pauses = set()
        self.paused_reason = None
        self.final = None                 # ('stopped' | 'failed', message or None)
        self.failures = collections.deque()
        self.retry = None
        self.start_failed = False
        self.exit_code = None

    @property
    def done(self):
        return self.state == 'done'

    def begin(self):
        self.p.hold_sleep()
        if self.p.locked():
            self.pauses.add('lock')
        self._settle()

    def ready(self):
        if self.state == 'starting':
            self.state = 'buffering'
            self.p.publish(phase='buffering', buffer_since=self.p.now(), paused_reason=None)

    def ready_timeout(self):
        if self.state == 'starting':
            self.start_failed = True
            self._stop()

    def exited(self, code):
        if self.state == 'stopping':
            self.state = 'idle'
            if self.start_failed:
                self.start_failed = False
                self._failed(None, "GPU Screen Recorder didn't start in time.")
            else:
                self._settle()
        elif self.state in ('starting', 'buffering'):
            self.state = 'idle'
            self._failed(code, gsr.exit_message(code, sound=self.sound))

    def lock_changed(self, locked):
        (self.pauses.add if locked else self.pauses.discard)('lock')
        self._settle()

    def sleep_changed(self, sleeping):
        if sleeping:
            self.pauses.add('sleep')
            if self.state == 'stopping':
                # A stop already under way (the lock screen, a start that never answered, off) was not in a
                # hurry: before sleep it must be, or gsr would still run when the inhibitor's delay is up.
                self.p.hurry_stop()
        else:
            self.pauses.discard('sleep')
            self.p.hold_sleep()
        self._settle()

    def monitor_removed(self, name):
        if name == self.target and self.final is None and not self.done:
            self.final = ('stopped', 'The screen it recorded was disconnected.')
            self.p.notify('Instant replay turned off: the screen it recorded was disconnected.')
            self._settle()

    def session_ended(self):
        if self.final is None and not self.done:
            self.final = ('stopped', 'The desktop session ended.')
            self._settle()

    def stop(self):
        if self.final is None and not self.done:
            self.final = ('stopped', None)
            self._settle()

    # ---- what the events lead to

    def _failed(self, code, message):
        now = self.p.now()
        self.failures.append(now)
        while self.failures and now - self.failures[0] > FAILURE_WINDOW:
            self.failures.popleft()
        if self.final is None and (code in FINAL_EXITS or len(self.failures) >= MAX_FAILURES):
            self.final = ('failed', message)
            self.p.notify('Instant replay turned off. ' + message)
        elif self.final is None and not self.pauses:
            self.state = 'backoff'
            self.p.publish(phase='starting', buffer_since=None)
            self.retry = self.p.call_later(BACKOFF[min(len(self.failures), len(BACKOFF)) - 1], self._retry)
            return
        self._settle()

    def _retry(self):
        self.retry = None
        if self.state == 'backoff':
            self.state = 'idle'
            self._settle()

    def _stop(self):
        self.state = 'stopping'
        self.p.publish(phase='stopping', buffer_since=None)
        self.p.stop_gsr(urgent='sleep' in self.pauses)

    def _settle(self):
        """Bring gsr in line with what is wanted now."""
        if self.state in ('done', 'stopping'):
            return
        wanted = self.final is None and not self.pauses
        if self.state in ('starting', 'buffering'):
            if not wanted:
                self._stop()
            return
        if self.state == 'backoff':
            if wanted:
                return                      # the timer starts it
            self.p.cancel(self.retry)
            self.retry = None
            self.state = 'idle'
        if self.final is not None:
            self._finish()
        elif not self.pauses:
            self.state = 'starting'
            self.paused_reason = None
            self.p.publish(phase='starting', buffer_since=None, paused_reason=None)
            if not self.p.spawn():
                self.state = 'idle'
                self.final = ('failed', getattr(self.p, 'spawn_error', None) or "GPU Screen Recorder couldn't be started.")
                self.p.notify('Instant replay turned off. ' + self.final[1])
                self._finish()
        else:
            reason = 'sleep' if 'sleep' in self.pauses else 'lock'
            if self.state != 'paused' or self.paused_reason != reason:
                self.p.publish(phase='paused', paused_reason=reason, buffer_since=None)
            self.state, self.paused_reason = 'paused', reason
            if 'sleep' in self.pauses:
                self.p.allow_sleep()        # gsr is down: the laptop may sleep now

    def _finish(self):
        self.state = 'done'
        kind, message = self.final
        self.exit_code = 0 if kind == 'stopped' else 1
        self.p.publish(active=False, phase=kind, buffer_since=None, paused_reason=None, worker_pid=None,
                       saving=False, error=message if kind == 'failed' else None,
                       reason=message if kind == 'stopped' else None)
        self.p.allow_sleep()
        self.p.finish(self.exit_code)


# ------------------------------------------------------------------------------------------------ worker

class Logind:
    """logind on the system bus (or a stand-in at `address`): PrepareForSleep and a delay inhibitor.
    Without a bus, there is no sleep handling and no inhibitor; the worker runs on."""

    def __init__(self, on_sleep, address=None):
        self.on_sleep = on_sleep
        self.connection = None
        self.subscription = None
        self.inhibitor = -1
        self.context = None
        try:
            # PyGObject itself reads deprecated names as it loads (not ours to fix): only the import goes quiet.
            with warnings.catch_warnings():
                warnings.simplefilter('ignore', DeprecationWarning)
                import gi
                gi.require_version('Gio', '2.0')
                from gi.repository import Gio, GLib
        except (ImportError, ValueError):
            return
        self.Gio, self.GLib = Gio, GLib
        try:
            if address:
                flags = (Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT
                         | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION)
                self.connection = Gio.DBusConnection.new_for_address_sync(address, flags, None, None)
            else:
                self.connection = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
        except Exception:                   # GLib.Error: no bus
            self.connection = None
            return
        self.context = GLib.MainContext.default()
        self.subscription = self.connection.signal_subscribe(
            'org.freedesktop.login1', 'org.freedesktop.login1.Manager', 'PrepareForSleep',
            '/org/freedesktop/login1', None, Gio.DBusSignalFlags.NONE, self._signal)

    def _signal(self, _connection, _sender, _path, _interface, _name, parameters):
        try:
            sleeping, = parameters.unpack()
        except (TypeError, ValueError):
            return
        self.on_sleep(bool(sleeping))

    def pump(self):
        while self.context is not None and self.context.pending():
            self.context.iteration(False)

    def hold(self):
        if self.connection is None or self.inhibitor >= 0:
            return
        Gio, GLib = self.Gio, self.GLib
        try:
            result, fds = self.connection.call_with_unix_fd_list_sync(
                'org.freedesktop.login1', '/org/freedesktop/login1', 'org.freedesktop.login1.Manager', 'Inhibit',
                GLib.Variant('(ssss)', ('sleep', 'GoOSe', 'Instant replay stops before the laptop sleeps', 'delay')),
                GLib.VariantType('(h)'), Gio.DBusCallFlags.NONE, 5000, None, None)
            index, = result.unpack()
            owned = fds.steal_fds() if fds is not None else []
        except Exception:                   # GLib.Error: no logind, refused
            return
        for position, fd in enumerate(owned):
            if position == index:
                self.inhibitor = fd
            else:
                os.close(fd)

    def release(self):
        if self.inhibitor >= 0:
            os.close(self.inhibitor)
            self.inhibitor = -1

    def close(self):
        self.release()
        if self.connection is not None and self.subscription is not None:
            self.connection.signal_unsubscribe(self.subscription)
            self.subscription = None


class Socket2:
    """Hyprland's event socket: monitorremoved>>NAME lines. Missing or closed: no events."""

    def __init__(self, path):
        self.sock = None
        self.buffer = b''
        self.closed = False
        if not path:
            return
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM | socket.SOCK_CLOEXEC)
        try:
            sock.settimeout(2)
            sock.connect(str(path))
            sock.setblocking(False)
            self.sock = sock
        except OSError:
            sock.close()

    def fileno(self):
        return self.sock.fileno()

    def removed(self):
        """The monitors named in removal events that arrived. The socket closing (Hyprland exited) leaves
        `closed` set."""
        names = []
        try:
            chunk = self.sock.recv(65536)
        except (BlockingIOError, InterruptedError):
            return names
        except OSError:
            chunk = b''
        if not chunk:
            self.close()
            self.closed = True
            return names
        self.buffer = (self.buffer + chunk)[-262144:]
        *lines, self.buffer = self.buffer.split(b'\n')
        for line in lines:
            event, _, data = line.decode('utf-8', 'replace').partition('>>')
            if event == 'monitorremoved':
                names.append(data.strip())
            elif event == 'monitorremovedv2':
                parts = data.split(',', 2)
                if len(parts) >= 2:
                    names.append(parts[1].strip())
        return names

    def close(self):
        if self.sock is not None:
            self.sock.close()
            self.sock = None


class Worker:
    """The real platform for a Supervisor: gsr as a child process, a 0.2 s loop over Hyprland's socket,
    logind's signals, the lock file, gsr's exit and readiness, and the timers."""

    def __init__(self, run, *, runtime, folder, notify, gsr_binary=gsr.GSR, lock_path=None,
                 socket2_path=None, bus_address=None, use_bus=True, kms_server=gsr.KMS_SERVER):
        self.run_info = run
        self.runtime = Path(runtime)
        self.folder = Path(folder)
        self.notify_user = notify
        self.gsr_binary = gsr_binary
        self.kms_server = kms_server
        self.spawn_error = None
        self.lock_path = lock_path
        self.ipc_path = self.runtime / IPC_SOCKET
        self.supervisor = Supervisor(self, run['target'], sound=run['audio'] != 'none')
        self.process = None
        self.generation = 0
        self.ready_generation = -1
        self.stop_phase = None              # None | 'saves' | 'signalled' | 'killed'
        self.stop_deadline = 0.0
        self.stop_urgent = False
        self.save_fd = -1
        self.timers = []
        self.sequence = itertools.count()
        self.cancelled = set()
        self.locked_now = False
        self.stop_requested = False
        self.exit_code = None
        self.socket2 = Socket2(socket2_path)
        self.logind = Logind(self._sleep_signal, bus_address) if use_bus else None
        self.sleep_events = []

    # ---- platform for the supervisor

    def now(self):
        return time.time()

    def locked(self):
        self.locked_now = bool(self.lock_path) and lock_held(self.lock_path)
        return self.locked_now

    def publish(self, **changes):
        try:
            update_state(self.runtime, changes)
        except (OSError, ReplayError):
            pass                            # the dock then shows what it last read

    def notify(self, message):
        try:
            self.notify_user(message)
        except Exception:
            pass

    def call_later(self, delay, callback):
        handle = next(self.sequence)
        heapq.heappush(self.timers, (time.monotonic() + delay, handle, callback))
        return handle

    def cancel(self, handle):
        if handle is not None:
            self.cancelled.add(handle)

    def hold_sleep(self):
        if self.logind is not None:
            self.logind.hold()

    def allow_sleep(self):
        if self.logind is not None:
            self.logind.release()

    def finish(self, code):
        self.exit_code = code

    def spawn(self):
        # Checked before every start: without its capability gsr-kms-server would ask for a password
        # (pkexec) out of nowhere, say after an unlock, instead of recording.
        usable, why = gsr.available(self.gsr_binary, self.kms_server) if self.kms_server else (True, '')
        if not usable:
            self.spawn_error = why
            return False
        args = gsr.replay_command(self.run_info['target'], self.folder, self.ipc_path, self.run_info['seconds'],
                                  self.run_info['kbps'], audio_arguments(self.run_info['audio']), gsr=self.gsr_binary)
        try:
            self.folder.mkdir(mode=0o700, parents=True, exist_ok=True)
            log = os.open(self.runtime / LOG_FILE, os.O_CREAT | os.O_TRUNC | os.O_WRONLY | os.O_CLOEXEC | os.O_NOFOLLOW, 0o600)
        except OSError:
            log = None
        try:
            self.process = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                            stderr=log if log is not None else subprocess.DEVNULL,
                                            start_new_session=True)
        except OSError:
            self.process = None
            return False
        finally:
            if log is not None:
                os.close(log)
        self.generation += 1
        generation, process = self.generation, self.process
        threading.Thread(target=self._probe, args=(generation, process), daemon=True).start()
        self.call_later(READY_SECONDS, lambda: self._ready_timeout(generation))
        return True

    def stop_gsr(self, urgent=False):
        if self.process is None:
            self.call_later(0, lambda: self.supervisor.exited(None))     # nothing to stop: it is over already
            return
        self.stop_urgent = urgent
        self.stop_phase = 'saves'
        self.stop_deadline = time.monotonic() + (SLEEP_SAVE_WAIT if urgent else SAVE_WAIT)

    def hurry_stop(self):
        """Sleep is coming while a stop is under way: from now on it takes no longer than one asked for
        before sleep (a save in progress gets SLEEP_SAVE_WAIT more, a signalled gsr SLEEP_GRACE)."""
        if self.stop_phase is None or self.stop_urgent:
            return
        self.stop_urgent = True
        now = time.monotonic()
        if self.stop_phase == 'saves':
            self.stop_deadline = min(self.stop_deadline, now + SLEEP_SAVE_WAIT)
        elif self.stop_phase == 'signalled':
            self.stop_deadline = min(self.stop_deadline, now + SLEEP_GRACE)

    # ---- the loop

    def _probe(self, generation, process):
        """Wait for gsr's first answer (it answers only once it records): any answer means ready."""
        try:
            gsr.request(self.ipc_path, 'set-paused', False, timeout=READY_SECONDS, connect_patience=READY_SECONDS,
                        abort=lambda: self.generation != generation or process.poll() is not None)
        except gsr.IpcError:
            return
        self.ready_generation = generation

    def _ready_timeout(self, generation):
        if generation == self.generation and self.process is not None and self.supervisor.state == 'starting':
            self.supervisor.ready_timeout()

    def _sleep_signal(self, sleeping):
        self.sleep_events.append(sleeping)

    def request_stop(self, *_):
        self.stop_requested = True

    def _advance_stop(self):
        process = self.process
        if self.stop_phase == 'saves':
            if self.save_fd < 0:
                try:
                    fd = open_lock(self.runtime / SAVE_LOCK)
                    try:
                        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        self.save_fd = fd
                    except BlockingIOError:
                        os.close(fd)
                except (OSError, ReplayError):
                    pass
            if self.save_fd >= 0 or time.monotonic() >= self.stop_deadline:
                gsr.signal_pid(process, signal.SIGINT)
                self.stop_phase = 'signalled'
                self.stop_deadline = time.monotonic() + (SLEEP_GRACE if self.stop_urgent else STOP_GRACE)
        elif self.stop_phase == 'signalled' and time.monotonic() >= self.stop_deadline:
            gsr.signal_pid(process, signal.SIGKILL)
            self.stop_phase = 'killed'

    def _check_process(self):
        process = self.process
        if process is None:
            return
        code = process.poll()
        if code is None:
            if self.stop_phase:
                self._advance_stop()
            elif self.ready_generation == self.generation and self.supervisor.state == 'starting':
                self.supervisor.ready()
            return
        self.process = None
        self.stop_phase = None
        if self.save_fd >= 0:
            os.close(self.save_fd)
            self.save_fd = -1
        try:
            self.ipc_path.unlink()          # gsr removes it; a killed one can't
        except OSError:
            pass
        self.supervisor.exited(code)

    def _run_timers(self):
        now = time.monotonic()
        while self.timers and self.timers[0][0] <= now:
            _, handle, callback = heapq.heappop(self.timers)
            if handle in self.cancelled:
                self.cancelled.discard(handle)
                continue
            callback()

    def tick(self, timeout=TICK):
        """One pass of the loop: wait up to `timeout` for Hyprland's events, then look at everything."""
        if self.logind is not None:
            self.logind.pump()
        waiting = [self.socket2] if self.socket2.sock is not None else []
        try:
            readable, _, _ = select.select(waiting, [], [], timeout)
        except InterruptedError:
            readable = []
        if self.socket2.sock is not None and self.socket2 in readable:
            for name in self.socket2.removed():
                self.supervisor.monitor_removed(name)
            if self.socket2.closed:
                # Hyprland is gone (its session ended or it crashed): KMS capture would go on recording
                # whatever shows next, a greeter or another session, so the replay ends here.
                self.supervisor.session_ended()
        if self.logind is not None:
            self.logind.pump()
        while self.sleep_events and not self.supervisor.done:
            self.supervisor.sleep_changed(self.sleep_events.pop(0))
        if self.stop_requested and not self.supervisor.done and self.supervisor.final is None:
            self.supervisor.stop()
        if not self.supervisor.done:
            locked = bool(self.lock_path) and lock_held(self.lock_path)
            if locked != self.locked_now:
                self.locked_now = locked
                self.supervisor.lock_changed(locked)
        if not self.supervisor.done:
            self._check_process()
        if not self.supervisor.done:
            self._run_timers()

    def run(self, install_signals=True):
        previous = {}
        if install_signals:
            previous = {sig: signal.signal(sig, self.request_stop) for sig in (signal.SIGINT, signal.SIGTERM)}
        try:
            self.publish(worker_pid=os.getpid())
            self.supervisor.begin()
            while not self.supervisor.done:
                self.tick()
        finally:
            if self.process is not None and self.process.poll() is None:
                gsr.signal_pid(self.process, signal.SIGINT)
                try:
                    self.process.wait(timeout=STOP_GRACE)
                except subprocess.TimeoutExpired:
                    gsr.signal_pid(self.process, signal.SIGKILL)
                    self.process.wait(timeout=3)
            if self.save_fd >= 0:
                os.close(self.save_fd)
            self.socket2.close()
            if self.logind is not None:
                self.logind.close()
            for sig, handler in previous.items():
                signal.signal(sig, handler)
        return self.exit_code if self.exit_code is not None else 1


def socket2_path(environ=None):
    environ = os.environ if environ is None else environ
    signature = environ.get('HYPRLAND_INSTANCE_SIGNATURE', '')
    runtime = environ.get('XDG_RUNTIME_DIR') or f'/run/user/{os.getuid()}'
    if not re.fullmatch(r'[A-Za-z0-9_.-]{1,200}', signature):
        return None
    return Path(runtime) / 'hypr' / signature / '.socket2.sock'
