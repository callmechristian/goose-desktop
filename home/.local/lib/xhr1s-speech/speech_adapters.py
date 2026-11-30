#!/usr/bin/python3
"""Local speech adapters. Text crosses stdin only; no transcript discovery."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import stat
import subprocess
import sys

HOME = Path.home()
SPEECH = HOME / ".local/bin/desktop-speech"
MAX_TEXT = 16000
MAX_EVENT = 256 * 1024


def owned_file(path, executable=False):
    try:
        info = path.lstat()
        return (stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
                and not info.st_mode & 0o022
                and (not executable or os.access(path, os.X_OK)))
    except OSError:
        return False


def speak(text, source):
    """Best effort: audio failure must never fail an agent task or expose text."""
    if (source not in {"voice", "agent", "codex"} or not isinstance(text, str)
            or not text.strip() or len(text) > MAX_TEXT or not owned_file(SPEECH, True)):
        return False
    try:
        data = text.encode("utf-8", "strict")
        result = subprocess.run([str(SPEECH), "speak", "--source", source],
                                input=data, stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, timeout=6, check=False)
        return result.returncode == 0
    except (OSError, UnicodeError, subprocess.TimeoutExpired):
        return False


def codex_stop(event):
    """Ignore Stop events retained by already-running Codex sessions.

    GoOSe submits replies from its own conversation service. A global Codex
    hook cannot identify the selected Super+A conversation.
    """
    return False


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("codex-stop")
    parser.parse_args(argv)
    # Always emit valid non-blocking hook JSON, including on malformed input.
    # Do not propagate raw parse errors or speech output into Codex's context.
    try:
        raw = sys.stdin.buffer.read(MAX_EVENT + 1)
        if len(raw) <= MAX_EVENT:
            codex_stop(json.loads(raw))
    except (ValueError, UnicodeError, RecursionError, OSError):
        pass
    print("{}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
