"""Runs desktop-presentation's supervisor (`_present-worker`) for tests/test_present_worker.py with every path and tool
redirected into the test's folder: the state folder, the settings, hyprctl, busctl, wl-present and the preview
helpers come from the JSON file named in argv[1]. desktop-notifications is never run. Everything else (GLib, the session bus, the
event socket, NOTIFY_SOCKET) is whatever the test put in the environment: a private bus and its own sockets."""
import importlib.machinery
import importlib.util
import json
from pathlib import Path
import sys


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def main():
    sys.dont_write_bytecode = True
    config = json.loads(Path(sys.argv[1]).read_text())
    core = load('desktop_presentation_worker_run', config['helper'])
    for name, value in config['constants'].items():
        setattr(core, name, Path(value) if name in ('RUNTIME', 'ROOT', 'SETTINGS', 'WORKER', 'OVERLAY_STATUS') else value)
    core.notifications = lambda *argv: True
    worker = core.load_worker()
    return worker.serve(core.Core(), origin=config.get('origin', 'manual'), mirror=config.get('mirror'),
                        target=config.get('target'))


if __name__ == '__main__':
    sys.exit(main())
