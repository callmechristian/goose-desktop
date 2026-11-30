"""A scripted stand-in for Hyprland's two IPC sockets, for offscreen wallpaper checks.

It serves `hyprctl -j` style replies on `$XDG_RUNTIME_DIR/hypr/<signature>/.socket.sock`
and pushes `event>>data` lines on `.socket2.sock`, so a Quickshell instance started
with that runtime directory and signature (never the session's) sees a compositor
whose monitors, workspaces and windows a test changes step by step.

Only read requests are answered; `dispatch` and anything else gets "unknown request".
With `threaded`, every request is answered on its own thread and `delays` (seconds
per request name, such as {"workspaces": 1.5}) holds chosen replies back, so a
test can make Hyprland answer `j/clients` before `j/workspaces`, as a busy
compositor at login can.
"""
from __future__ import annotations

import copy
import json
import os
from pathlib import Path
import socket
import threading
import time


class FakeHyprland:
    def __init__(self, runtime_dir: str | os.PathLike, signature: str = "wallpaper-check",
                 threaded: bool = False):
        self.directory = Path(runtime_dir) / "hypr" / signature
        self.directory.mkdir(parents=True, exist_ok=True)
        self.signature = signature
        self.threaded = threaded
        self.delays: dict[str, float] = {}
        self.lock = threading.Lock()
        self.monitors: list[dict] = []
        self.workspaces: list[dict] = []
        self.clients: list[dict] = []
        self.cursor = {"x": 0, "y": 0}
        self.requests: list[str] = []
        self.listeners: list[socket.socket] = []
        self.stopping = False
        self.request_socket = self._listen(".socket.sock")
        self.event_socket = self._listen(".socket2.sock")
        self.threads = [threading.Thread(target=self._serve_requests, daemon=True),
                        threading.Thread(target=self._serve_events, daemon=True)]
        for thread in self.threads:
            thread.start()

    def _listen(self, name: str) -> socket.socket:
        path = self.directory / name
        if path.exists():
            path.unlink()
        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        server.bind(str(path))
        server.listen(16)
        server.settimeout(0.2)
        return server

    # ------------------------------------------------------------------ requests
    def reply(self, request: str) -> bytes:
        command = request.strip()
        if command.startswith("[[BATCH]]"):
            return b"unknown request"
        flags, _, name = command.rpartition("/")
        delay = self.delays.get(name, 0)
        if delay:
            time.sleep(delay)
        with self.lock:
            self.requests.append(name)
            if name == "monitors" or name.startswith("monitors "):
                data = self.monitors
            elif name == "workspaces":
                data = self.workspaces
            elif name == "clients":
                data = self.clients
            elif name == "activeworkspace":
                focused = next((m for m in self.monitors if m.get("focused")), None)
                data = next((w for w in self.workspaces if focused
                             and w["id"] == focused["activeWorkspace"]["id"]), {})
            elif name == "activewindow":
                data = {}
            elif name == "status":
                data = {"configProvider": "lua", "backend": "headless"}
            elif name == "version":
                data = {"tag": "v0.56.2", "commit": "fake", "flags": []}
            elif name == "cursorpos":
                data = self.cursor
            else:
                return b"unknown request"
            return json.dumps(copy.deepcopy(data)).encode()

    def _answer(self, connection: socket.socket) -> None:
        with connection:
            connection.settimeout(5.0)
            try:
                request = connection.recv(8192).decode(errors="replace")
                connection.sendall(self.reply(request))
            except OSError:
                pass

    def _serve_requests(self) -> None:
        while not self.stopping:
            try:
                connection, _ = self.request_socket.accept()
            except (socket.timeout, OSError):
                continue
            if self.threaded:
                threading.Thread(target=self._answer, args=(connection,), daemon=True).start()
            else:
                self._answer(connection)

    # -------------------------------------------------------------------- events
    def _serve_events(self) -> None:
        while not self.stopping:
            try:
                connection, _ = self.event_socket.accept()
            except (socket.timeout, OSError):
                continue
            with self.lock:
                self.listeners.append(connection)

    def emit(self, name: str, data: str = "") -> None:
        line = f"{name}>>{data}\n".encode()
        with self.lock:
            alive = []
            for connection in self.listeners:
                try:
                    connection.sendall(line)
                    alive.append(connection)
                except OSError:
                    connection.close()
            self.listeners = alive

    @property
    def subscribers(self) -> int:
        with self.lock:
            return len(self.listeners)

    def close(self) -> None:
        self.stopping = True
        for thread in self.threads:
            thread.join(timeout=2)
        with self.lock:
            for connection in self.listeners:
                connection.close()
            self.listeners = []
        for server in (self.request_socket, self.event_socket):
            server.close()

    # ----------------------------------------------------------- state helpers
    def monitor(self, name: str) -> dict:
        return next(m for m in self.monitors if m["name"] == name)

    def client(self, address: str) -> dict:
        return next(c for c in self.clients if c["address"] == address)

    def workspace(self, workspace_id: int) -> dict | None:
        return next((w for w in self.workspaces if w["id"] == workspace_id), None)

    def sync_workspaces(self) -> None:
        """Recount windows and fullscreen flags after a client change."""
        for workspace in self.workspaces:
            members = [c for c in self.clients if c["workspace"]["id"] == workspace["id"]]
            workspace["windows"] = len(members)
            workspace["hasfullscreen"] = any(c.get("fullscreen", 0) for c in members)


def monitor(name: str, monitor_id: int, x: int, y: int, width: int, height: int,
            workspace: tuple[int, str], focused: bool = False,
            reserved: tuple[int, int, int, int] = (0, 0, 0, 0)) -> dict:
    """A `j/monitors` entry; `reserved` is Hyprland's [left, top, right, bottom] bar space."""
    return {"id": monitor_id, "name": name, "description": f"Fake {name}", "make": "Fake",
            "model": name, "serial": "", "width": width, "height": height, "refreshRate": 60.0,
            "x": x, "y": y, "activeWorkspace": {"id": workspace[0], "name": workspace[1]},
            "specialWorkspace": {"id": 0, "name": ""}, "reserved": list(reserved), "scale": 1.0,
            "transform": 0, "focused": focused, "dpmsStatus": True, "vrr": False, "disabled": False}


def workspace(workspace_id: int, name: str, monitor_name: str, monitor_id: int) -> dict:
    return {"id": workspace_id, "name": name, "monitor": monitor_name, "monitorID": monitor_id,
            "windows": 0, "hasfullscreen": False, "lastwindow": "0x0", "lastwindowtitle": "",
            "ispersistent": False}


def client(address: str, workspace_id: int, workspace_name: str, monitor_id: int,
           floating: bool = True, fullscreen: int = 0, at: tuple[int, int] = (40, 40),
           size: tuple[int, int] = (800, 600)) -> dict:
    return {"address": address, "mapped": True, "hidden": False, "at": list(at), "size": list(size),
            "workspace": {"id": workspace_id, "name": workspace_name}, "floating": floating,
            "pseudo": False, "monitor": monitor_id, "class": "fake", "title": "Fake window",
            "initialClass": "fake", "initialTitle": "Fake window", "pid": 1, "xwayland": False,
            "pinned": False, "fullscreen": fullscreen, "fullscreenClient": fullscreen,
            "grouped": [], "tags": [], "swallowing": "0x0", "focusHistoryID": 0,
            "inhibitingIdle": False, "xdgTag": "", "xdgDescription": "", "contentType": "none"}
