#!/usr/bin/python3 -I
"""The dock's real background-apps helper on a fake machine, for tests/test_background_apps_integration.py: it is
home/.local/lib/goose-taskmanager/background.py itself (its loop, classification, recipes and protocol), started by the
model the way the model starts desktop-background-apps, but over the sampler tests' fake /proc, /sys and home, and with
every effect a fake.  Nothing real is signalled, stopped or started, and no Hyprland, systemd or Docker is asked:

    a signal, `systemctl --user ...`, `steam -shutdown` and the Docker API  record what they were asked ($BACKGROUND_HOST_LOG,
    one JSON object per line) and make the fake machine act on it (the app's processes and unit directory go, a moment later).

The model steers the fake world with one command the real helper does not know, {"op":"sim","do":...}:
    vanish APP       the app quits by itself (its processes and its unit directory go)
    containers N     the Docker API now counts N running containers
    stubborn APP     the app ignores SIGTERM (only SIGKILL ends it)
    game NAME        Steam starts a game (its reaper and the game, with a window, inside Steam's scope)
Run by hand it reads commands on stdin and prints messages on stdout, like the real one, and ends with its parent."""
import atexit
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import sys
import threading
import time

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


backend = load("background_apps_backend_tests", ROOT / "tests/test_background_apps.py")  # the fake machine of its tests
bgm, sm = backend.bgm, backend.sm


class Cleanup:
    """What BgEnv wants of a test case."""

    @staticmethod
    def addCleanup(function, *args):
        atexit.register(function, *args)


note_file = open(os.environ["BACKGROUND_HOST_LOG"], "a", buffering=1) if os.environ.get("BACKGROUND_HOST_LOG") else None
note_lock = threading.Lock()


def note(**record):
    if note_file:
        with note_lock:
            note_file.write(json.dumps(record, separators=(",", ":")) + "\n")


env = backend.BgEnv(Cleanup())
machine = env.m
apps = {}  # name -> (pids, its unit directory under app.slice)
owner = {}  # pid -> name


def add(name, pids, directory):
    apps[name] = (pids, directory)
    owner.update({pid: name for pid in pids})


add("steam", env.steam(), "app-graphical.slice/" + backend.STEAM_SCOPE)
add("docker", env.docker_unit(), "docker.service")
machine.add(700, "ollama", cgroup=backend.cg_service("ollama.service"), cmd=["/usr/bin/ollama", "serve"], exe="/usr/bin/ollama")
env.cgdir("ollama.service")
add("ollama", [700], "ollama.service")
machine.desktop("bitwarden.desktop", backend.entry("Bitwarden", "/h/.local/bin/desktop-bitwarden %U", Icon="bitwarden",
                                                  StartupWMClass="Bitwarden"))
BITWARDEN = "app-Hyprland-bitwarden-1111.scope"
machine.add(710, "bitwarden", cgroup=backend.cg_app(BITWARDEN), cmd=["/tmp/.mount_x/bitwarden"], exe="/tmp/.mount_x/bitwarden")
machine.add(711, "bitwarden", ppid=710, cgroup=backend.cg_app(BITWARDEN), cmd=["/tmp/.mount_x/bitwarden", "--type=renderer"],
            exe="/tmp/.mount_x/bitwarden")
env.cgdir("app-graphical.slice/" + BITWARDEN)
add("bitwarden", [710, 711], "app-graphical.slice/" + BITWARDEN)

stubborn = set()
containers = [2]


def vanish(name):
    pids, directory = apps.get(name, ([], ""))
    for pid in pids:
        machine.remove(pid)
    if directory:
        shutil.rmtree(env.app_slice / directory, ignore_errors=True)


def later(seconds, function, *args):
    timer = threading.Timer(seconds, function, args)
    timer.daemon = True
    timer.start()


def systemctl(args):
    note(call="systemctl", args=list(args))
    unit = args[-1] if args else ""
    if "stop" in args and unit == "ollama.service":
        return 1, "", "Failed to stop ollama.service: Access denied"
    if unit == "docker.service" and ("stop" in args or "kill" in args):
        later(0.3, vanish, "docker")
    return 0, "", ""


def kill(pid, sig):
    name = owner.get(pid)
    note(call="kill", app=name, pid=pid, sig=signal.Signals(sig).name)
    if name and (sig == signal.SIGKILL or (sig == signal.SIGTERM and name not in stubborn)):
        later(0.2, vanish, name)


def spawn(argv, _env):
    note(call="spawn", argv=list(argv))
    if list(argv) == ["/usr/bin/steam", "-shutdown"]:
        later(0.3, vanish, "steam")
    return True, ""


class Host(bgm.Background):
    def handle(self, cmd):
        if isinstance(cmd, dict) and cmd.get("op") == "sim":
            note(call="sim", cmd=cmd)
            if cmd.get("do") == "vanish":
                vanish(cmd.get("app"))
            elif cmd.get("do") == "containers":
                containers[0] = int(cmd["n"])
            elif cmd.get("do") == "stubborn":
                stubborn.add(cmd.get("app"))
            elif cmd.get("do") == "game":
                env.game(name=str(cmd.get("name", "Warframe")))
            return []
        return super().handle(cmd)


def write(text):
    sys.stdout.write(text)
    sys.stdout.flush()


def main():
    c = env.cfg
    c.clock, c.wall, c.sleep, c.async_restart = time.monotonic, time.time, time.sleep, True
    c.systemctl, c.kill_fn = systemctl, kill
    if os.environ.get("BACKGROUND_HOST_LOG"):
        sys.stderr = open(os.environ["BACKGROUND_HOST_LOG"] + ".stderr", "a", buffering=1)
    parent = os.getppid()
    bgm.die_with_parent()
    if os.getppid() != parent:  # the parent was gone before the signal was armed
        return
    note(call="start", pid=os.getpid(), parent=parent)
    host = Host(sm, env.sampler(), spawn=spawn, docker=lambda _path: containers[0], is_exe=lambda path: path in env.exes,
                getppid=os.getppid)
    host.serve(sys.stdin.fileno(), write)
    note(call="exit")


main()
