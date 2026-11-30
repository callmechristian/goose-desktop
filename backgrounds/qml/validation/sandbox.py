"""A private session for offscreen wallpaper checks.

    with Sandbox(x_server=True) as box:
        process = box.spawn(["quickshell", "-p", path], env=box.environ(QT_QPA_PLATFORM="xcb"))

Sandbox gives a check its own runtime directory and session bus: a dbus-daemon
whose configuration has no service directories, so nothing on it can be
activated and nothing reaches the desktop's bus. With `x_server` it also starts
a private Xvfb on a display from :200 up, and only after confirming the lock
file is its own (never -displayfd: it can take :0, and an Xvfb leaving :0
deletes the desktop's Xwayland socket). `environ()` drops every variable that
leads to the desktop session (Wayland, Hyprland, X display, session bus).

Each process `spawn` starts leads its own process group, and leaving the block
kills those groups, so children a process started (Quickshell's helpers) go
with it. Nothing the sandbox did not start is ever signalled.
"""
from __future__ import annotations

import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time

SESSION_VARIABLES = {"WAYLAND_DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE", "DISPLAY", "DBUS_SESSION_BUS_ADDRESS",
                     "QT_QPA_PLATFORMTHEME", "QT_QUICK_BACKEND", "SWAYSOCK", "I3SOCK", "QS_CONFIG_PATH"}


class Sandbox:
    def __init__(self, x_server: bool = False, screen: str = "4520x1500x24", prefix: str = "wp-out-"):
        self.x_server = x_server
        self.screen = screen
        self.prefix = prefix
        self.groups: list[subprocess.Popen] = []
        self.display = ""
        self.bus_address = ""

    def __enter__(self) -> "Sandbox":
        # Short, so Unix socket paths under it stay within 108 bytes.
        self.root = Path(tempfile.mkdtemp(prefix=self.prefix, dir="/tmp"))
        os.chmod(self.root, 0o700)
        self.runtime = self.root / "rt"
        self.runtime.mkdir(mode=0o700)
        try:
            self._start_bus()
            if self.x_server:
                self._start_xvfb()
        except BaseException:
            self.__exit__(None, None, None)
            raise
        return self

    def _start_bus(self) -> None:
        config = self.root / "bus.conf"
        config.write_text(f"""<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig><type>session</type><listen>unix:path={self.root / 'bus'}</listen>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/>
<allow own="*"/></policy></busconfig>
""")
        bus = self.spawn(["dbus-daemon", f"--config-file={config}", "--nofork", "--print-address=1"],
                         env=self.environ(), stdout=subprocess.PIPE, text=True)
        self.bus_address = bus.stdout.readline().strip()
        if not self.bus_address.startswith("unix:path=" + str(self.root)):
            raise RuntimeError(f"private session bus did not start: {self.bus_address!r}")

    def _start_xvfb(self) -> None:
        first = 200 + os.getpid() % 300
        for number in list(range(first, 520)) + list(range(200, first)):
            lock, sock = Path(f"/tmp/.X{number}-lock"), Path(f"/tmp/.X11-unix/X{number}")
            if lock.exists() or sock.exists():
                continue
            server = self.spawn(["Xvfb", f":{number}", "-screen", "0", self.screen,
                                 "-nolisten", "tcp", "-nolisten", "local"],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            for _ in range(200):
                if server.poll() is not None or sock.exists():
                    break
                time.sleep(0.025)
            try:
                ours = server.poll() is None and sock.exists() and int(lock.read_text().strip()) == server.pid
            except (OSError, ValueError):
                ours = False
            if ours:
                self.display = f":{number}"
                return
            self._stop(server)
        raise RuntimeError("no free X display in :200-:519")

    def environ(self, **extra: str) -> dict:
        env = {key: value for key, value in os.environ.items() if key not in SESSION_VARIABLES}
        env["XDG_RUNTIME_DIR"] = str(self.runtime)
        if self.bus_address:
            env["DBUS_SESSION_BUS_ADDRESS"] = self.bus_address
        if self.display:
            env["DISPLAY"] = self.display
        env.update(extra)
        return env

    def spawn(self, argv: list, **options) -> subprocess.Popen:
        """Start a process leading its own process group; leaving the sandbox kills the group."""
        process = subprocess.Popen(argv, start_new_session=True, **options)
        self.groups.append(process)
        return process

    def kill(self, process: subprocess.Popen) -> None:
        """Kill one spawned process and everything left in its group, at once."""
        self._stop(process, hard=True)

    def _stop(self, process: subprocess.Popen, hard: bool = False) -> None:
        if process not in self.groups:
            raise ValueError("not started by this sandbox")
        try:
            os.killpg(process.pid, signal.SIGKILL if hard else signal.SIGTERM)
        except ProcessLookupError:
            pass
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            process.wait()
        if not hard:
            # Descendants that ignored SIGTERM, or outlived their leader.
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        self.groups.remove(process)

    def __exit__(self, *exc) -> None:
        for process in reversed(list(self.groups)):
            self._stop(process, hard=process.args[0] not in ("Xvfb", "dbus-daemon"))
        shutil.rmtree(self.root, ignore_errors=True)
