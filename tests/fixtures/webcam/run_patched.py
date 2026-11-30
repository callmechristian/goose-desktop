#!/usr/bin/python3 -I
"""desktop-webcam's main() in a process of its own, with a check's patched paths: how the checks run what
the bubble starts detached (its `_watch` watcher), each with a lock of its own, as in the session. A
fork of the test runner would share its lock depth and may deadlock once the runner has threads.

    python3 -I -B run_patched.py SCRIPT PATCHES ARG...

PATCHES is JSON, {"NAME": ["path" | "value", VALUE]}: the module constants the check patched.
"""
import importlib.machinery
import importlib.util
import json
from pathlib import Path
import sys

sys.dont_write_bytecode = True       # the script lives in the checkout: no __pycache__ beside it


def main(argv):
    script, patches, *args = argv
    loader = importlib.machinery.SourceFileLoader('desktop_webcam_patched', script)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    for name, (kind, value) in json.loads(patches).items():
        if not hasattr(module, name):
            raise SystemExit('desktop-webcam has no ' + name)
        setattr(module, name, Path(value) if kind == 'path' else value)
    return module.main(args)


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
