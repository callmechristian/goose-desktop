#!/usr/bin/python3
"""Wallpaper motion hints: external power, the session lock, output DPMS and the lid.

The Quickshell wallpaper owns this process's lifetime: it starts it while some
output could animate and stops it otherwise; the helper also exits when the
wallpaper dies (SIGKILLed on a restart), at once through the parent-death
signal and otherwise at its next sample. It prints one JSON state per change:

    {"ac": bool, "locked": bool, "monitors": {connector: bool}, "lockSource": str, "reason": "a,b"}

`monitors` is false for an output whose display is off or disabled, and for a
laptop panel (eDP, LVDS, DSI) while the lid is closed: docked with the lid shut,
the panel stays enabled, but nobody can see it. The state is conservative: a
sample that cannot establish the lock reports locked with lockSource "unknown",
and a failed compositor query also reports every known output off with reason
"compositor-unavailable". The wallpaper reads those markers as unknown, which
never pauses it (BackgroundPolicy.parseRuntime). `ac` is false unless an
external supply is positively online; `reason` says why ("battery-discharging"
and "battery-power" are positive battery evidence, "power-unknown",
"power-conflict" and "power-unavailable" are not).

Hyprland 0.56.2 status has no session-lock field, so lock detection falls back
to this desktop's own lockers: GoOSe's lock screen (desktop-lock holds a flock on
$XDG_RUNTIME_DIR/goose-lock/lock for as long as the session is locked). This is
not a universal lock protocol implementation. No window titles, arguments, or process environments
are inspected, and no child process is launched.
"""

import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import signal
import socket
import struct
import sys
import threading
import time

INTERVAL = 3.0
IPC_TIMEOUT = 0.4
MAX_RESPONSE = 256 * 1024
MAX_MONITORS = 64
MAX_SYSFS_TEXT = 128


INTERNAL_PANEL = re.compile(r"(eDP|LVDS|DSI)-")
PR_SET_PDEATHSIG = 1


class Unavailable(ValueError):
    """Input was unavailable or failed validation."""


def exit_with_parent(sig=signal.SIGTERM):
    """Have Linux send `sig` when the parent (the wallpaper) dies, and return a check that
    turns false once the parent has gone (this process was reparented)."""
    parent = os.getppid()
    try:
        import ctypes
        ctypes.CDLL(None, use_errno=True).prctl(PR_SET_PDEATHSIG, int(sig), 0, 0, 0)
    except (OSError, AttributeError):
        pass
    return lambda: os.getppid() == parent


def read_small(path, limit=MAX_SYSFS_TEXT):
    with Path(path).open("rb") as stream:
        value = stream.read(limit + 1)
    if len(value) > limit:
        raise Unavailable("Oversized input")
    return value.decode("utf-8").strip()


def external_power(root=Path("/sys/class/power_supply")):
    """Require a positively online mains/USB supply, never a mouse battery.

    Battery status is only a conservative cross-check for a system battery;
    charging/full peripheral batteries never imply the laptop is on AC.
    """
    online = False
    found = False
    unknown = False
    discharging = False
    try:
        entries = list(Path(root).iterdir())
    except OSError:
        return False, "power-unavailable"
    if len(entries) > 128:
        return False, "power-unavailable"
    for supply in entries:
        try:
            kind = read_small(supply / "type")
        except FileNotFoundError:
            # Supplies can disappear while a cable/device is being unplugged.
            unknown = True
            continue
        except (OSError, ValueError, UnicodeError):
            unknown = True
            continue
        try:
            scope = read_small(supply / "scope")
        except FileNotFoundError:
            scope = ""
        except (OSError, ValueError, UnicodeError):
            unknown = True
            continue
        if scope == "Device":
            continue
        if kind == "Mains" or kind == "USB" or kind.startswith("USB_"):
            found = True
            try:
                value = read_small(supply / "online")
                if value not in {"0", "1"}:
                    unknown = True
                else:
                    online |= value == "1"
            except (OSError, ValueError, UnicodeError):
                unknown = True
        elif kind == "Battery" and (scope == "System" or (not scope and re.fullmatch(r"BAT[0-9]+", supply.name))):
            try:
                state = read_small(supply / "status")
            except (OSError, ValueError, UnicodeError):
                # An absent battery status does not invalidate a positively
                # online adapter; it simply cannot provide a cross-check.
                continue
            discharging |= state == "Discharging"
    if discharging:
        return False, "battery-discharging" if not online else "power-conflict"
    if online and not unknown:
        return True, ""
    if unknown or not found:
        return False, "power-unknown"
    return False, "battery-power"


def goose_lock_held(path=None):
    """Is GoOSe's lock file held (desktop-lock is locking the session)? A shared, non-blocking probe: it
    fails only while the exclusive lock is held, and never creates the file."""
    if path is None:
        path = Path(os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}") / "goose-lock" / "lock"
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


def lid_closed(root=Path("/proc/acpi/button/lid")):
    """Does a laptop lid switch read closed? Absent or unreadable switches read as open."""
    try:
        entries = sorted(Path(root).iterdir())[:8]
    except OSError:
        return False
    for entry in entries:
        try:
            state = read_small(entry / "state")
        except (OSError, ValueError, UnicodeError):
            continue
        # "state:      closed"
        if state.partition(":")[2].strip() == "closed":
            return True
    return False


def socket_path(environment=None):
    env = os.environ if environment is None else environment
    runtime = env.get("XDG_RUNTIME_DIR", "")
    signature = env.get("HYPRLAND_INSTANCE_SIGNATURE", "")
    if not runtime or not Path(runtime).is_absolute() or not re.fullmatch(r"[A-Za-z0-9_.-]{1,100}", signature):
        raise Unavailable("Compositor socket is not configured")
    return Path(runtime) / "hypr" / signature / ".socket.sock"


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise Unavailable("Duplicate JSON field")
        result[key] = value
    return result


def reject_constant(_value):
    raise Unavailable("Invalid JSON number")


class HyprIPC:
    def __init__(self, path=None, timeout=IPC_TIMEOUT):
        self.path = path
        self.timeout = timeout

    def query(self, command):
        if command not in {"status", "monitors"}:
            raise Unavailable("Only read-only status requests are supported")
        path = self.path if self.path is not None else socket_path()
        deadline = time.monotonic() + self.timeout
        response = bytearray()
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
            connection.settimeout(self.timeout)
            connection.connect(str(path))
            credentials = connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i"))
            if struct.unpack("3i", credentials)[1] != os.getuid():
                raise Unavailable("Compositor socket belongs to another user")
            connection.sendall(("j/" + command).encode("ascii"))
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise Unavailable("Compositor request timed out")
                connection.settimeout(remaining)
                chunk = connection.recv(min(8192, MAX_RESPONSE + 1 - len(response)))
                if not chunk:
                    break
                response.extend(chunk)
                if len(response) > MAX_RESPONSE:
                    raise Unavailable("Compositor reply exceeds the limit")
        return json.loads(response, object_pairs_hook=unique_object, parse_constant=reject_constant)


def parse_status(status):
    if not isinstance(status, dict):
        raise Unavailable("Malformed compositor status")
    # Use a future native field only when its type is unambiguous. The actual
    # installed 0.56.2 response contains configProvider/backend and neither key.
    present = [status[key] for key in ("sessionLocked", "locked") if key in status]
    if present:
        if any(type(value) is not bool for value in present) or len(set(present)) != 1:
            raise Unavailable("Malformed compositor lock status")
        return present[0]
    if not isinstance(status.get("backend"), str) or not status["backend"] or not isinstance(status.get("configProvider"), str):
        raise Unavailable("Unrecognized compositor status")
    return None


def parse_monitors(monitors):
    if not isinstance(monitors, list) or len(monitors) > MAX_MONITORS:
        raise Unavailable("Malformed monitor status")
    result = {}
    for monitor in monitors:
        if not isinstance(monitor, dict):
            raise Unavailable("Malformed monitor entry")
        name = monitor.get("name")
        enabled = monitor.get("dpmsStatus")
        disabled = monitor.get("disabled", False)
        if not isinstance(name, str) or not 1 <= len(name) <= 128 or any(ord(char) < 32 or ord(char) == 127 for char in name):
            raise Unavailable("Invalid output name")
        if name in result or type(enabled) is not bool or type(disabled) is not bool:
            raise Unavailable("Malformed monitor power state")
        result[name] = enabled and not disabled
    return result


class RuntimeMonitor:
    def __init__(self, ipc=None, power_root=Path("/sys/class/power_supply"), proc_root=Path("/proc"),
                 lid_root=Path("/proc/acpi/button/lid"), lock_file=None):
        self.ipc = HyprIPC() if ipc is None else ipc
        self.power_root = power_root
        self.proc_root = proc_root
        self.lid_root = lid_root
        self.lock_file = lock_file
        self.known_outputs = set()

    def sample(self):
        ac, power_reason = external_power(self.power_root)
        reasons = [power_reason] if power_reason else []
        lock_source = "unknown"
        locked = True
        monitors = {name: False for name in self.known_outputs}
        try:
            native_lock = parse_status(self.ipc.query("status"))
            monitors = parse_monitors(self.ipc.query("monitors"))
            self.known_outputs = set(monitors)
            if lid_closed(self.lid_root):
                reasons.append("lid-closed")
                for name in monitors:
                    if INTERNAL_PANEL.match(name):
                        monitors[name] = False
            goose_locked = goose_lock_held(self.lock_file)
            if native_lock is True:
                locked, lock_source = True, "hyprland"
            else:
                # GoOSe's lock file is the lock state: held means locked.
                locked = goose_locked
                lock_source = "hyprland+goose-lock" if native_lock is False else "goose-lock"
        except (OSError, ValueError, UnicodeError, struct.error, RecursionError):
            monitors = {name: False for name in self.known_outputs}
            locked = True
            reasons.append("compositor-unavailable")
        return {"ac": ac, "locked": locked, "monitors": monitors,
                "lockSource": lock_source, "reason": ",".join(reasons)}


def run(monitor, stop, emit, once=False, clock=time.monotonic, alive=lambda: True):
    previous = None
    while not stop.is_set() and alive():
        started = clock()
        state = monitor.sample()
        if state != previous:
            try:
                emit(state)
            except BrokenPipeError:
                return
            previous = state
        if once:
            return
        stop.wait(max(0, INTERVAL - (clock() - started)))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--once", action="store_true", help="print one state snapshot and exit")
    arguments = parser.parse_args(argv)
    stop = threading.Event()

    def finish(*_args):
        # Ignore further stops before Event.set() takes its (non-reentrant) lock: at shutdown systemd's
        # SIGTERM and the parent-death SIGTERM arrive together, and a second handler run inside set()
        # deadlocked the helper, holding the whole session (and the shutdown screen) for 90 s.
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        stop.set()

    signal.signal(signal.SIGTERM, finish)
    signal.signal(signal.SIGINT, finish)
    alive = exit_with_parent()

    def emit(state):
        print(json.dumps(state, ensure_ascii=False, separators=(",", ":"), sort_keys=True), flush=True)

    run(RuntimeMonitor(), stop, emit, arguments.once, alive=alive)
    # Prevent a second BrokenPipeError during Python's final stdout flush after
    # Quickshell stops reading. No state or files are created by this helper.
    try:
        sys.stdout.flush()
    except BrokenPipeError:
        descriptor = os.open(os.devnull, os.O_WRONLY)
        try:
            os.dup2(descriptor, sys.stdout.fileno())
        finally:
            os.close(descriptor)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
