#!/usr/bin/python3
"""Scripted stand-in for desktop-background-runtime in outputs_check.py.

Prints the JSON state in the file named on the command line, then again each
time a test rewrites it, like the real helper prints a changed sample. Like the
real helper it exits with the Quickshell that started it (the parent-death
signal, and a check of its parent on every poll), and also once the fixture
directory is gone: a SIGKILLed test shell never leaves it running.
"""
import json
import os
import signal
import sys
import time

PR_SET_PDEATHSIG = 1


def exit_with_parent():
    parent = os.getppid()
    try:
        import ctypes
        ctypes.CDLL(None, use_errno=True).prctl(PR_SET_PDEATHSIG, int(signal.SIGTERM), 0, 0, 0)
    except (OSError, AttributeError):
        pass
    return lambda: os.getppid() == parent


def main(path):
    alive = exit_with_parent()
    directory = os.path.dirname(os.path.abspath(path))
    previous = None
    while alive() and os.path.isdir(directory):
        try:
            with open(path, encoding="utf-8") as stream:
                state = json.load(stream)
        except (OSError, ValueError):
            state = None
        if state is not None and state != previous:
            try:
                print(json.dumps(state, separators=(",", ":"), sort_keys=True), flush=True)
            except BrokenPipeError:
                return 0
            previous = state
        time.sleep(0.05)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1]))
