#!/usr/bin/python3 -I
"""A stand-in for desktop-background-apps, for tests/test_background_apps_ui.py: it says hello, lists Steam and
Docker Engine, writes every command it is sent to the file in BACKGROUND_HELPER_LOG ("start" for each run), refuses
every quit and force with an error, and exits when told {"op": "die"} (the model must start it again)."""
import json
import os
import sys

log = open(os.environ['BACKGROUND_HELPER_LOG'], 'a', buffering=1)
steam = {"key": "scope:steam", "name": "Steam", "icon": "steam", "desktop": "steam.desktop", "kind": "app",
         "unit": "app-Hyprland-desktop\\x2dcommands-13863e01.scope", "procs": 17, "mem": 1073741824, "since": 1759700000,
         "subtitle": "No window · 1.0 GB", "quit": "steam", "open": "desktop", "tray_hint": ["steam", "Steam"]}
docker = {"key": "unit:docker.service", "name": "Docker Engine", "icon": "container", "desktop": "", "kind": "service",
          "unit": "docker.service", "procs": 5, "mem": 136314880, "since": 1759700100,
          "subtitle": "2 containers running · 130 MB", "quit": "unit", "open": None, "tray_hint": []}

log.write("start\n")
print(json.dumps({"type": "hello", "version": 1}), flush=True)
print(json.dumps({"type": "apps", "seq": 1, "apps": [steam, docker]}), flush=True)
for line in sys.stdin:
    log.write(line)
    command = json.loads(line)
    if command.get("op") == "die":
        sys.exit(3)
    if command.get("op") in ("quit", "force"):
        print(json.dumps({"type": "result", "op": command["op"], "key": command["key"], "ok": False,
                          "error": "Pretend refusal", "code": "failed"}), flush=True)
