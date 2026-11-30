#!/usr/bin/env python3
"""Send bounded Hyprland cursor-position samples to the wallpaper process.

The wallpaper starts it while a cursor reaction is visible and stops it
otherwise. It also exits when the wallpaper dies (SIGKILLed on a restart): at
once through the parent-death signal, and otherwise within one sample.
"""
from __future__ import annotations

import json
import math
import os
from pathlib import Path
import signal
import socket
import sys
import time

INTERVAL = 0.125
MAX_REPLY = 512
PR_SET_PDEATHSIG = 1


def exit_with_parent(sig: int = signal.SIGTERM):
    """Have Linux send `sig` when the parent (the wallpaper) dies, and return a check that
    turns false once the parent has gone (this process was reparented)."""
    parent = os.getppid()
    try:
        import ctypes
        ctypes.CDLL(None, use_errno=True).prctl(PR_SET_PDEATHSIG, int(sig), 0, 0, 0)
    except (OSError, AttributeError):
        pass
    return lambda: os.getppid() == parent


def socket_path() -> Path:
    runtime = os.environ.get("XDG_RUNTIME_DIR", "")
    signature = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE", "")
    if not runtime.startswith("/") or not signature or "/" in signature or "\0" in signature:
        raise ValueError("Hyprland session unavailable")
    return Path(runtime) / "hypr" / signature / ".socket.sock"


def read_cursor(path: Path) -> dict[str, float]:
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.settimeout(0.2)
        connection.connect(str(path))
        connection.sendall(b"j/cursorpos")
        parts = []
        size = 0
        while size < MAX_REPLY:
            block = connection.recv(MAX_REPLY - size)
            if not block:
                break
            parts.append(block)
            size += len(block)
    if size >= MAX_REPLY:
        raise ValueError("Cursor reply exceeds limit")
    payload = json.loads(b"".join(parts))
    x = float(payload["x"])
    y = float(payload["y"])
    if not math.isfinite(x) or not math.isfinite(y):
        raise ValueError("Cursor position invalid")
    return {"x": x, "y": y}


def main() -> int:
    alive = exit_with_parent()
    try:
        path = socket_path()
    except ValueError:
        print("{}", flush=True)
        return 1
    last = None
    while alive():
        started = time.monotonic()
        try:
            point = read_cursor(path)
            if point != last:
                print(json.dumps(point, separators=(",", ":")), flush=True)
                last = point
        except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError):
            if last is not None:
                print("{}", flush=True)
                last = None
        time.sleep(max(0, INTERVAL - (time.monotonic() - started)))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except BrokenPipeError:
        sys.exit(0)
