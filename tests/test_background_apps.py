"""The background-apps helper (home/.local/lib/goose-taskmanager/background.py, run as sampler.py --background).

It runs against the fake /proc, /sys, home and run trees of the sampler's tests.  Every effect is injected:
the signal function, the systemctl runner, the Hyprland client list, the program spawner and the Docker
API, so nothing real is ever signalled, stopped or started.  The few tests that start the helper as a
process give it those fake roots, and nothing it can reach is real.

    python3 -m unittest tests.test_background_apps -v
"""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "home/.local/lib/goose-taskmanager"


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


tm = _load("tm_sampler_fixtures", ROOT / "tests/test_taskmanager_sampler.py")  # the fake machine of the sampler's tests
sm = tm.sm
bgm = _load("goose_taskmanager_background", LIB / "background.py")
cg_app, cg_service, cg_session, cg_system = tm.cg_app, tm.cg_service, tm.cg_session, tm.cg_system
UID, SELF_PID, PARENT_PID, USER_CG = tm.UID, tm.SELF_PID, tm.PARENT_PID, tm.USER_CG

_real_stderr = None


def setUpModule():
    """The sampler logs one stderr line per action; keep the test output quiet."""
    import io

    global _real_stderr
    _real_stderr = sys.stderr
    sys.stderr = io.StringIO()


def tearDownModule():
    sys.stderr = _real_stderr


STEAM_SCOPE = "app-Hyprland-desktop\\x2dcommands-13863e01.scope"
# the user's own steam.desktop: it runs Steam through prime-run
STEAM_ENTRY = ("[Desktop Entry]\nName=Steam\nIcon=steam\nExec=/usr/bin/prime-run /usr/bin/steam %U\nType=Application\n"
               "Categories=Network;FileTransfer;Game;\n")
STEAM_BIN = "/home/x/.local/share/Steam/ubuntu12_32/steam"


def entry(name, exec_="x", **keys):
    text = "[Desktop Entry]\nType=Application\nName=%s\nExec=%s\n" % (name, exec_)
    return text + "".join("%s=%s\n" % kv for kv in keys.items())


def proc_state(pid):
    """(state letter, start time in ticks) of a process from /proc, or None when it is gone."""
    try:
        with open("/proc/%d/stat" % pid) as f:
            raw = f.read()
    except OSError:
        return None
    fields = raw[raw.rindex(")") + 2:].split()
    return fields[0], int(fields[19])


def wait_gone(pid, timeout):
    """True once the process has exited (or is a zombie waiting for its parent) within `timeout` seconds."""
    deadline = time.monotonic() + timeout
    while True:
        state = proc_state(pid)
        if state is None or state[0] == "Z":
            return True
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.02)


def kill_ours(pid, start):
    """SIGKILL a process this test started, and only that one: a pid that was reused has another start time."""
    state = proc_state(pid)
    if state is not None and state[1] == start:
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass


class BgEnv(tm.Env):
    """The sampler's fake machine with the background helper bound to it, and every effect recorded."""

    def __init__(self, test, **kw):
        kw.setdefault("use_units", False)
        super().__init__(test, nvidia="suspended", **kw)
        self.cfg.env = {"WAYLAND_DISPLAY": "wayland-1", "PATH": "/nowhere"}
        self.spawned = []
        self.docker_calls = []
        self.containers = 0  # what the fake Docker API answers (None: it doesn't)
        self.systemctl_rc = 0
        self.exes = {"/usr/bin/steam"}
        self.bg = None
        cg = self.m.sys / "fs/cgroup/user.slice/user-1000.slice/user@1000.service/app.slice"
        (cg / "app-graphical.slice").mkdir(parents=True)
        self.app_slice = cg

    # -- effects ------------------------------------------------------------

    def systemctl(self, args):
        self.systemctl_calls.append(list(args))
        if "stop" in args or "kill" in args:
            return self.systemctl_rc, "", "Failed to stop: boom" if self.systemctl_rc else ""
        return super().systemctl(args)

    def spawn(self, argv, env):
        self.spawned.append((list(argv), dict(env)))
        return True, ""

    def docker(self, path):
        self.docker_calls.append(path)
        return self.containers

    def helper(self):
        if self.bg is None:
            self.bg = bgm.Background(sm, self.sampler(), spawn=self.spawn, docker=self.docker,
                                     is_exe=lambda p: p in self.exes, getppid=lambda: PARENT_PID)
        return self.bg

    def start(self):
        """The first message of a fresh helper."""
        return self.helper().start(self.clock())

    def apps(self):
        """The apps of the current list, as the dock would see them, by name."""
        bg = self.helper()
        return {a["name"]: a for a, _lead in (bg._app(r) for r in bg.listed.values())}

    def step(self, advance=0.0):
        self.clock.advance(advance)
        return self.helper().step(self.clock())

    # -- fake things to find -------------------------------------------------

    def cgdir(self, rel):
        """A unit directory of the user manager's app.slice (what the helper watches)."""
        (self.app_slice / rel).mkdir(parents=True, exist_ok=True)

    def steam(self, base=600, scope=STEAM_SCOPE, **kw):
        """Steam without a window: bash steam.sh at the root of its scope."""
        m, cg = self.m, cg_app(scope)
        m.desktop("steam.desktop", STEAM_ENTRY)
        m.add(base, "bash", cgroup=cg, cmd=["bash", "/home/x/.local/share/Steam/steam.sh", "-srt-logger-opened", "steam://x"], **kw)
        m.add(base + 1, "srt-logger", ppid=base, cgroup=cg, cmd=["/home/x/.local/share/Steam/srt-logger", "--sh-syntax"], **kw)
        m.add(base + 2, "steam", ppid=base, cgroup=cg, cmd=[STEAM_BIN, "-srt-logger-opened"], exe=STEAM_BIN, **kw)
        m.add(base + 3, "steamwebhelper", ppid=base + 2, cgroup=cg, cmd=["./steamwebhelper", "-nocrashdialog"], **kw)
        self.cgdir("app-graphical.slice/" + scope)
        return list(range(base, base + 4))

    def game(self, app_id=230410, name="Warframe", base=620, window=True, scope=STEAM_SCOPE):
        """A Steam game under Steam's client: its reaper and the game inside Steam's scope, with a window or still loading."""
        m, cg = self.m, cg_app(scope)
        m.write(m.home / (".local/share/Steam/steamapps/appmanifest_%d.acf" % app_id), '"AppState"\n{\n\t"name"\t\t"%s"\n}\n' % name)
        m.add(base, "reaper", ppid=602, cgroup=cg, cmd=["reaper", "SteamLaunch", "AppId=%d" % app_id, "--", "game"])
        m.add(base + 1, "game.exe", ppid=base, cgroup=cg, cmd=["Z:\\game.exe"])
        if window:
            self.clients = self.clients + [{"pid": base + 1, "cls": "steam_app_%d" % app_id, "title": name, "address": "0x%x" % (base + 1)}]
        return [base, base + 1]

    def docker_unit(self, base=650):
        cg = cg_service("docker.service")
        self.m.add(base, "rootlesskit", cgroup=cg, cmd=["rootlesskit", "--state-dir=/run/user/1000/dockerd-rootless"])
        self.m.add(base + 1, "dockerd", ppid=base, cgroup=cg, cmd=["dockerd", "--host=unix:///run/user/1000/docker.sock"])
        self.m.add(base + 2, "containerd", ppid=base, cgroup=cg, cmd=["/usr/bin/containerd"])
        self.cgdir("docker.service")
        return [base, base + 1, base + 2]


class Case(unittest.TestCase):
    def setUp(self):
        self.env = BgEnv(self)
        self.m = self.env.m


class Classification(Case):
    """What counts as a background app."""

    def test_the_steam_scope_with_a_bash_root_and_no_window_is_listed_as_steam(self):
        self.env.steam()
        msg = self.env.start()
        self.assertEqual(msg["type"], "apps")
        self.assertEqual(msg["seq"], 1)
        (app,) = msg["apps"]
        self.assertEqual(app["key"], "scope:" + STEAM_SCOPE)
        self.assertEqual((app["name"], app["icon"], app["desktop"]), ("Steam", "steam", "steam.desktop"))
        self.assertEqual((app["kind"], app["quit"], app["open"]), ("app", "steam", "desktop"))
        self.assertEqual(app["unit"], STEAM_SCOPE)
        self.assertEqual(app["procs"], 4)
        self.assertEqual(app["mem"], 4 * 900 * 4096)
        self.assertEqual(app["subtitle"], "No window · 14 MB")
        self.assertEqual(app["since"], 1700000000 + 106)  # the earliest member's start: 10600 ticks after boot
        self.assertEqual(app["tray_hint"], ["steam"])
        self.assertNotIn("containers", app)

    def test_docker_service_is_listed_as_a_service_with_its_container_count(self):
        self.env.docker_unit()
        self.env.containers = 2
        (app,) = self.env.start()["apps"]
        self.assertEqual((app["key"], app["name"], app["kind"]), ("svc:docker.service", "Docker Engine", "service"))
        self.assertEqual((app["unit"], app["quit"], app["open"], app["desktop"]), ("docker.service", "unit", None, ""))
        self.assertEqual(app["icon"], "box")  # the kit has no container glyph (yet): the resolver falls back
        self.assertEqual(app["subtitle"], "2 containers running · 11 MB")
        self.assertEqual(app["containers"], 2)
        self.assertEqual(app["procs"], 3)
        self.assertEqual(app["tray_hint"], ["docker", "dockerd", "docker engine"])

    def test_docker_subtitles(self):
        self.env.docker_unit()
        for count, lead in ((0, "No containers running"), (1, "1 container running"), (5, "5 containers running"),
                            (None, "Running")):
            self.env.containers = count
            self.env.bg = None
            (app,) = self.env.start()["apps"]
            self.assertEqual(app["subtitle"], lead + " · 11 MB")
            self.assertEqual("containers" in app, count is not None)

    def test_the_other_known_services_are_listed_when_they_run(self):
        for n, unit in enumerate(("podman.service", "ollama.service", "syncthing.service", "dconf.service")):
            self.m.add(700 + n, unit.split(".")[0], cgroup=cg_service(unit))
        apps = self.env.start()["apps"]
        self.assertEqual([(a["name"], a["kind"], a["quit"], a["icon"]) for a in apps],
                         [("Ollama", "service", "unit", "brain"), ("Podman", "service", "unit", "box"),
                          ("Syncthing", "service", "unit", "refresh-cw")])  # dconf is no app

    def test_nm_applet_autostart_is_not_listed(self):
        self.m.desktop("nm-applet.desktop", entry("NetworkManager Applet", "nm-applet", NoDisplay="true", Icon="nm-device-wireless"))
        self.m.add(710, "nm-applet", cgroup=cg_app("app-nm\\x2dapplet@autostart.service"), cmd=["nm-applet"],
                   exe="/usr/bin/nm-applet")
        self.assertEqual(self.env.start()["apps"], [])

    def test_an_app_with_a_window_is_not_listed(self):
        self.m.desktop("zen.desktop", entry("Zen Browser", "/home/x/.local/bin/zen %u", StartupWMClass="zen"))
        scope = "app-Hyprland-zen-b393f14a.scope"
        self.m.add(720, "zen", cgroup=cg_app(scope), cmd=["/opt/zen/zen"], exe="/opt/zen/zen")
        self.m.add(721, "Web Content", ppid=720, cgroup=cg_app(scope), cmd=["/opt/zen/zen", "-contentproc"])
        self.env.clients = [{"pid": 720, "cls": "zen", "title": "t", "address": "0x1"}]
        self.assertEqual(self.env.start()["apps"], [])
        self.env.clients = []  # the window closed: it is a background app now, once it settles
        self.assertEqual(self.env.step(10), [])
        (msg,) = self.env.step(bgm.SETTLE_S)
        self.assertEqual([a["name"] for a in msg["apps"]], ["Zen Browser"])

    def test_the_protected_shell_is_not_listed(self):
        self.m.desktop("quickshell.desktop", entry("Quickshell", "quickshell"))  # even with a visible entry
        self.m.add(730, "quickshell", cgroup=cg_app("app-Hyprland-quickshell-d440fb9e.scope"), cmd=["/usr/bin/quickshell"],
                   exe="/usr/bin/quickshell")
        self.m.add(731, "quickshell", cgroup=cg_app("app-Hyprland-quickshell-8c0c63f6.scope"),
                   cmd=["/usr/bin/quickshell", "-p", "/h/.local/lib/goose-launcher/resident.qml"], exe="/usr/bin/quickshell")
        self.m.add(732, "Hyprland", cgroup=cg_session("wayland-wm@hyprland.desktop.service"), cmd=["Hyprland"])
        self.m.desktop("hyprland.desktop", entry("Hyprland", "Hyprland"))
        self.m.add(733, "pipewire", cgroup=cg_session("pipewire.service"), cmd=["/usr/bin/pipewire"])
        self.m.desktop("pipewire.desktop", entry("PipeWire", "pipewire"))
        self.assertEqual(self.env.start()["apps"], [])

    def test_the_agents_are_not_listed(self):
        self.m.desktop("goose-agent.desktop", entry("GoOSe agent", "goose-agent"))
        self.m.desktop("claude.desktop", entry("Claude", "claude"))
        self.m.add(740, "python3", cgroup=cg_service("goose-agent.service"), cmd=["python3", "service.py"])
        self.m.add(741, "claude", cgroup=cg_app("app-Hyprland-claude-1.scope"), cmd=["claude"])
        self.m.add(742, "codex", cgroup=cg_app("app-Hyprland-codex-1.scope"), cmd=["codex"])
        self.m.desktop("codex.desktop", entry("Codex", "codex"))
        self.assertEqual(self.env.start()["apps"], [])

    def test_the_desktops_own_parts_are_not_listed_even_with_an_entry(self):
        m = self.m
        for n, (comm, unit, cmd) in enumerate((
                ("python3", cg_service("goose-notes.service"), ["python3", "/x/app.py", "restore"]),
                ("python3", cg_service("xhr1s-clipboard.service"), ["python3", "/x/clipboard.py"]),
                ("python3", cg_service("desktop-thing.service"), ["python3", "/x/thing.py"]),
                ("worker", cg_service("wayland-wm-app-daemon.service"), ["worker"]),
                ("uwsm", cg_app("app-Hyprland-uwsm-1.scope"), ["uwsm", "app"]),
                ("quickshell", cg_app("app-Hyprland-qs-1.scope"), ["/usr/bin/quickshell", "-p", "/h/.local/lib/goose-settings/main.qml"]),
                ("desktop-power", cg_app("app-Hyprland-qs-2.scope"), ["/usr/bin/python3", "-I", "/h/.local/bin/desktop-power", "watch"]),
                ("desktop-pick", cg_app("app-Hyprland-pick-3.scope"), ["/h/.local/bin/desktop-pick"]))):
            m.add(750 + n, comm, cgroup=unit, cmd=cmd)
        for did in ("goose-notes", "xhr1s-clipboard", "desktop-thing", "wayland-wm-app-daemon", "uwsm", "quickshell",
                    "desktop-power", "desktop-pick", "goose-settings"):
            m.desktop(did + ".desktop", entry(did.title(), did))
        self.assertEqual(self.env.start()["apps"], [])

    def test_an_entry_that_is_not_a_real_app_does_not_count(self):
        m = self.m
        m.desktop("hid.desktop", entry("Hidden thing", "hid", Hidden="true"))
        m.desktop("nod.desktop", entry("No display thing", "nod", NoDisplay="true"))
        m.desktop("lnk.desktop", entry("A link", "lnk").replace("Type=Application", "Type=Link"))
        m.desktop("ok.desktop", entry("Fine", "ok"))
        for n, comm in enumerate(("hid", "nod", "lnk", "ok")):
            m.add(770 + n, comm, cgroup=cg_app("app-Hyprland-%s-1.scope" % comm), cmd=["/usr/bin/" + comm], exe="/usr/bin/" + comm)
        self.assertEqual([a["name"] for a in self.env.start()["apps"]], ["Fine"])

    def test_a_service_nobody_has_an_entry_for_is_not_listed(self):
        self.m.add(780, "hypridle", cgroup=cg_service("hypridle.service"), cmd=["/usr/bin/hypridle"])
        self.m.add(781, "mako", cgroup=cg_app("app-Hyprland-mako-1.scope"), cmd=["/usr/bin/mako"])
        self.assertEqual(self.env.start()["apps"], [])

    def test_a_steam_game_without_a_window_is_not_a_background_app(self):
        # a game is not an app with a desktop entry of its own here (its row belongs to the Task Manager)
        self.m.add(790, "reaper", cgroup=cg_app("app-Hyprland-steam-1.scope"), cmd=["reaper", "SteamLaunch", "AppId=230410", "--", "game"])
        self.m.add(791, "game.exe", ppid=790, cgroup=cg_app("app-Hyprland-steam-1.scope"))
        self.assertEqual(self.env.start()["apps"], [])

    def test_an_app_with_a_window_is_not_listed_for_a_leftover_of_its_own_beside_the_window(self):
        # Electron apps detach a crash handler named like the app; it is outside the window's process tree and
        # still in its scope, and would read as "Discord, no window" while Discord's window is open
        self.m.desktop("discord.desktop", entry("Discord", "/opt/discord/Discord", StartupWMClass="discord"))
        scope = "app-Hyprland-discord-1.scope"
        self.m.add(725, "Discord", cgroup=cg_app(scope), cmd=["/opt/discord/Discord"], exe="/opt/discord/Discord")
        self.m.add(726, "Discord", ppid=725, cgroup=cg_app(scope), cmd=["/opt/discord/Discord", "--type=renderer"], exe="/opt/discord/Discord")
        self.m.add(727, "Discord", ppid=1, cgroup=cg_app(scope), cmd=["/opt/discord/Discord", "--type=crashpad-handler"],
                   exe="/opt/discord/Discord")
        self.env.clients = [{"pid": 725, "cls": "discord", "title": "Discord", "address": "0x1"}]
        self.assertEqual(self.env.start()["apps"], [])
        self.env.clients = []  # the window closes: the whole of it is in the background now
        self.assertEqual(self.env.step(2.1), [])
        (msg,) = self.env.step(bgm.SETTLE_S)
        (app,) = msg["apps"]
        self.assertEqual((app["name"], app["procs"]), ("Discord", 3))

    def test_a_window_of_one_app_does_not_hide_another_apps_background_scope(self):
        self.m.desktop("zen.desktop", entry("Zen Browser", "/opt/zen/zen", StartupWMClass="zen"))
        self.m.desktop("fooapp.desktop", entry("Foo App", "fooapp"))
        self.m.add(728, "zen", cgroup=cg_app("app-Hyprland-zen-3.scope"), cmd=["/opt/zen/zen"], exe="/opt/zen/zen")
        self.m.add(729, "fooapp", cgroup=cg_app("app-Hyprland-fooapp-3.scope"), cmd=["/usr/bin/fooapp"], exe="/usr/bin/fooapp")
        self.env.clients = [{"pid": 728, "cls": "zen", "title": "t", "address": "0x1"}]
        self.assertEqual([a["name"] for a in self.env.start()["apps"]], ["Foo App"])

    def test_steam_with_a_game_running_says_which_and_the_games_processes_are_not_steams(self):
        self.env.steam()
        self.env.game()
        (app,) = self.env.start()["apps"]
        self.assertEqual((app["name"], app["games"], app["subtitle"]), ("Steam", ["Warframe"], "Running Warframe · 14 MB"))
        self.assertEqual((app["procs"], app["quit"]), (4, "steam"))  # the game is a group of its own: Steam's are four

    def test_a_game_that_is_still_loading_counts_and_one_is_named_but_more_are_counted(self):
        self.env.steam()
        self.env.game(230410, "Warframe", base=620, window=False)  # no window yet
        self.assertEqual(self.env.start()["apps"][0]["subtitle"], "Running Warframe · 14 MB")
        self.env.game(1245620, "Elden Ring", base=630)
        self.env.bg = None
        (app,) = self.env.start()["apps"]
        self.assertEqual((app["games"], app["subtitle"]), (["Elden Ring", "Warframe"], "Running 2 games · 14 MB"))  # all of them in `games`
        self.env.game(70, "Half-Life", base=640)
        self.env.bg = None
        (app,) = self.env.start()["apps"]
        self.assertEqual((app["games"], app["subtitle"]), (["Elden Ring", "Half-Life", "Warframe"], "Running 3 games · 14 MB"))

    def test_a_long_game_name_is_cut_in_the_subtitle_only(self):
        long_name = "The Witcher 3: Wild Hunt - Game of the Year Edition (Complete)"
        self.env.steam()
        self.env.game(292030, long_name)
        (app,) = self.env.start()["apps"]
        self.assertEqual(app["games"], [long_name])
        self.assertEqual(app["subtitle"], "Running The Witcher 3: Wild Hunt - Game of the\u2026 \u00b7 14 MB")
        self.assertEqual(bgm.games_text(["x" * bgm.GAME_NAME_CUT]), "x" * bgm.GAME_NAME_CUT)

    def test_only_steam_has_games_and_without_one_the_field_is_absent(self):
        self.env.steam()
        self.env.docker_unit()
        self.m.desktop("fooapp.desktop", entry("Foo App", "fooapp"))
        self.m.add(721, "fooapp", cgroup=cg_app("app-Hyprland-fooapp-4.scope"), cmd=["/usr/bin/fooapp"], exe="/usr/bin/fooapp")
        self.env.game(window=False)
        apps = self.env.start()["apps"]
        self.assertEqual({a["name"]: "games" in a for a in apps}, {"Steam": True, "Foo App": False, "Docker Engine": False})
        self.env.m.remove(620)
        self.env.m.remove(621)
        self.env.bg = None
        self.assertNotIn("games", {a["name"]: a for a in self.env.start()["apps"]}["Steam"])

    def test_an_autostarted_app_in_a_service_unit_is_an_app_that_quits_by_its_unit(self):
        self.m.desktop("bitwarden.desktop", entry("Bitwarden", "/h/.local/bin/desktop-bitwarden %U", Icon="bitwarden",
                                                  StartupWMClass="Bitwarden"))
        self.m.add(795, "bitwarden", cgroup=cg_app("app-bitwarden@autostart.service"), cmd=["/tmp/.mount_x/bitwarden"],
                   exe="/tmp/.mount_x/bitwarden")
        (app,) = self.env.start()["apps"]
        self.assertEqual((app["name"], app["kind"], app["quit"], app["open"], app["desktop"]),
                         ("Bitwarden", "app", "unit", "desktop", "bitwarden.desktop"))
        self.assertEqual(app["tray_hint"], ["bitwarden"])  # the id, the name, the window class and the icon, once

    def test_the_list_is_apps_first_then_services_by_name(self):
        self.env.docker_unit()
        self.env.steam()
        self.m.desktop("aaa.desktop", entry("Zebra", "zebra"))
        self.m.add(799, "zebra", cgroup=cg_app("app-Hyprland-zebra-1.scope"), cmd=["/usr/bin/zebra"], exe="/usr/bin/zebra")
        self.m.add(798, "podman", cgroup=cg_service("podman.service"))
        self.assertEqual([a["name"] for a in self.env.start()["apps"]], ["Steam", "Zebra", "Docker Engine", "Podman"])

    def test_the_shell_wrapper_and_the_wrapped_program(self):
        self.env.steam()
        self.env.start()
        rec = self.env.helper().listed["scope:" + STEAM_SCOPE]
        self.assertEqual(rec["roots"], [(600, 10600)])
        self.assertEqual(rec["wrapped"], [(602, 10602)])  # the program Steam's desktop entry answers to, not the logger
        self.assertEqual(rec["members"], [(p, 10000 + p) for p in (600, 601, 602, 603)])

    def test_a_group_the_helper_runs_in_is_not_listed(self):
        # the helper's own group (its parent shell's scope) is the sampler's own
        self.m.desktop("python3.desktop", entry("Python", "python3"))
        self.assertEqual(self.env.start()["apps"], [])


class LiveLike(Case):
    """The processes of the real desktop (2026-10-05): only Steam and Docker are background apps."""

    def build(self):
        m, env = self.m, self.env
        for name, text in (
                ("steam.desktop", STEAM_ENTRY),
                ("Warframe.desktop", entry("Warframe", "steam steam://rungameid/230410", Icon="steam_icon_230410")),
                ("nm-applet.desktop", entry("NetworkManager Applet", "nm-applet", NoDisplay="true")),
                ("goose-notes.desktop", entry("GoOSe Notes", "/h/.local/bin/desktop-notes list", Icon="notebook-pen")),
                ("goose-settings.desktop", entry("GoOSe Settings", "/h/.local/bin/desktop-settings")),
                ("goose-taskmanager.desktop", entry("GoOSe Task Manager", "/h/.local/bin/desktop-taskmanager")),
                ("desktop-command-menu.desktop", entry("GoOSe command menu", "/h/.local/bin/desktop-commands --notify-errors menu")),
                ("xdg-desktop-portal-gtk.desktop", entry("Portal", "/usr/lib/xdg-desktop-portal-gtk", NoDisplay="true")),
                ("org.quickshell.desktop", entry("Quickshell", "quickshell", NoDisplay="true")),
                ("bitwarden.desktop", entry("Bitwarden", "/h/.local/bin/desktop-bitwarden %U", StartupWMClass="Bitwarden")),
                ("zen.desktop", entry("Zen Browser", "/h/.local/bin/zen %u", Icon="globe", StartupWMClass="zen")),
                ("foot.desktop", entry("Foot", "foot", StartupWMClass="foot")),
                ("foot-server.desktop", entry("Foot Server", "foot --server"))):
            m.desktop(name, text)
        qs = ["/usr/bin/quickshell"]
        # the shell, the launcher and the wallpaper, and two orphaned `desktop-power watch`
        m.add(800, "quickshell", cgroup=cg_app("app-Hyprland-quickshell-d440fb9e.scope"), cmd=qs, exe="/usr/bin/quickshell")
        m.add(801, "quickshell", cgroup=cg_app("app-Hyprland-quickshell-8c0c63f6.scope"),
              cmd=qs + ["-p", "/h/.local/lib/goose-launcher/resident.qml"], exe="/usr/bin/quickshell")
        m.add(802, "quickshell", cgroup=cg_app("app-Hyprland-desktop\\x2dbackground\\x2dstart-802af2b7.scope"),
              cmd=qs + ["-p", "/h/.config/xhr1s-backgrounds/qml/shell.qml"], exe="/usr/bin/quickshell")
        for n in (0, 1):
            scope = cg_app("app-Hyprland-quickshell-%d.scope" % (869183 + n))
            m.add(803 + 2 * n, "python3", ppid=1825, cgroup=scope, cmd=["/usr/bin/python3", "-I", "/h/.local/bin/desktop-power", "watch"])
            m.add(804 + 2 * n, "gdbus", ppid=803 + 2 * n, cgroup=scope, cmd=["gdbus", "monitor", "--system"])
        m.add(810, "mako", cgroup=cg_app("app-Hyprland-mako-6ff34f12.scope"), cmd=["/usr/bin/mako"], exe="/usr/bin/mako")
        m.add(811, "hyprpolkitagent", cgroup=cg_app("app-Hyprland-hyprpolkitagent-2ccbe780.scope"),
              cmd=["/usr/lib/hyprpolkitagent/hyprpolkitagent"])
        m.add(812, "foot", cgroup=cg_app("app-Hyprland-foot-2dbc12ec.scope"), cmd=["foot"], exe="/usr/bin/foot")
        m.add(813, "bash", ppid=812, cgroup=cg_app("app-Hyprland-foot-2dbc12ec.scope"), cmd=["bash"])
        m.add(814, "zen", cgroup=cg_app("app-Hyprland-zen-b393f14a.scope"), cmd=["/h/.local/bin/zen"], exe="/opt/zen/zen")
        m.add(815, "goose-notes", cgroup=cg_service("goose-notes.service"), cmd=["python3", "/x/app.py", "restore"])
        m.add(816, "nm-applet", cgroup=cg_app("app-nm\\x2dapplet@autostart.service"), cmd=["nm-applet"], exe="/usr/bin/nm-applet")
        env.clients = [{"pid": 812, "cls": "foot", "title": "t", "address": "1"}, {"pid": 814, "cls": "zen", "title": "z", "address": "2"},
                       {"pid": 815, "cls": "goose-notes", "title": "n", "address": "3"}]
        # services
        for n, (comm, unit, cmd) in enumerate((
                ("python3", "goose-agent.service", ["python3", "service.py"]), ("dconf-service", "dconf.service", ["/usr/lib/dconf-service"]),
                ("gnome-keyring-d", "gnome-keyring-daemon.service", ["/usr/bin/gnome-keyring-daemon", "--foreground"]),
                ("hypridle", "hypridle.service", ["/usr/bin/hypridle"]), ("xdg-desktop-por", "xdg-desktop-portal-gtk.service", ["/usr/lib/xdg-desktop-portal-gtk"]),
                ("python3", "xhr1s-clipboard.service", ["python3", "clipboard.py"]), ("python3", "xhr1s-presentation.service", ["python3", "p.py"]),
                ("registryd", "dbus-:1.24-org.a11y.atspi.Registry@0.service", ["/usr/lib/at-spi2-registryd"]))):
            m.add(820 + n, comm, cgroup=cg_service(unit), cmd=cmd)
        for n, (comm, unit) in enumerate((("pipewire", "pipewire.service"), ("wireplumber", "wireplumber.service"),
                                          ("Hyprland", "wayland-wm@hyprland.desktop.service"), ("dbus-broker", "dbus-broker.service"),
                                          ("xdg-desktop-por", "xdg-desktop-portal.service"), ("gvfsd", "gvfs-daemon.service"))):
            m.add(840 + n, comm, cgroup=cg_session(unit), cmd=["/usr/bin/" + comm])
        m.add(850, "systemd", cgroup=USER_CG + "init.scope", cmd=["/usr/lib/systemd/systemd", "--user"])
        m.add(851, "bash", cgroup="0::/user.slice/user-1000.slice/session-3.scope", cmd=["-bash"])
        m.add(852, "goose-netacct", cgroup=cg_system("goose-netacct.service"), cmd=["/usr/lib/goose-netacct/helper"])
        # what is left: Steam without a window, and Docker
        env.steam(base=860)
        env.docker_unit(base=870)
        env.containers = 1

    def test_only_steam_and_docker_are_listed(self):
        self.build()
        apps = self.env.start()["apps"]
        self.assertEqual([(a["name"], a["kind"]) for a in apps], [("Steam", "app"), ("Docker Engine", "service")])
        self.assertEqual(apps[0]["tray_hint"], ["steam"])  # never "desktop-commands", the launcher the scope is named after

    def test_everything_else_is_excluded_for_a_reason(self):
        self.build()
        self.env.start()
        s, bg = self.env.sampler(), self.env.helper()
        groups = {k: g for k, g in s.build_groups(s._procs, False).items() if g.section == "background"}

        def reason(g):
            if g.protected or g.own:
                return "the sampler's protection"
            if bg._record(g):
                return "listed"
            roots = [p for p in g.members if p.pid in g.roots]
            if bg._plumbing(g, roots):
                return "a part of the desktop"
            entry = s.group_entry(roots + [p for p in g.members if p not in roots])
            return "no desktop entry" if entry is None else "not a real app"

        by = {}
        for key, g in groups.items():
            by.setdefault(reason(g), set()).add(key.split("-Hyprland-", 1)[-1] if "-Hyprland-" in key else key)
        self.assertEqual(by["listed"], {"svc:docker.service", "desktop\\x2dcommands-13863e01.scope"})
        self.assertEqual(by["a part of the desktop"], {"quickshell-869183.scope", "quickshell-869184.scope",
                                                       "svc:xhr1s-clipboard.service", "svc:xhr1s-presentation.service"})
        self.assertEqual(by["no desktop entry"], {"hyprpolkitagent-2ccbe780.scope", "mako-6ff34f12.scope", "svc:dconf.service",
                                                   "svc:hypridle.service", "svc:dbus-:1.24-org.a11y.atspi.Registry@0.service"})
        self.assertEqual(by["not a real app"], {"svc:app-nm\\x2dapplet@autostart.service", "svc:xdg-desktop-portal-gtk.service"})
        protected = by["the sampler's protection"]
        for key in ("svc:pipewire.service", "svc:wireplumber.service", "svc:wayland-wm@hyprland.desktop.service", "svc:dbus-broker.service",
                    "svc:gnome-keyring-daemon.service", "svc:goose-netacct.service", "scope:init.scope", "scope:session-3.scope",
                    "svc:xdg-desktop-portal.service", "quickshell-d440fb9e.scope", "quickshell-8c0c63f6.scope"):
            self.assertIn(key, protected)


class Settling(Case):
    """A windowless app is listed after SETTLE_S, and once it has run STARTUP_S: no flashes."""

    def test_what_already_runs_is_listed_at_once(self):
        self.env.steam()
        self.assertEqual([a["name"] for a in self.env.start()["apps"]], ["Steam"])

    def test_an_app_that_lost_its_window_is_listed_after_it_settles(self):
        self.env.steam()
        self.env.clients = [{"pid": 603, "cls": "steam", "title": "Steam", "address": "1"}]
        self.assertEqual(self.env.start()["apps"], [])
        self.env.clients = []  # the window is closed (to the tray)
        self.assertEqual(self.env.step(3), [])  # the look notices, and the app is not listed yet
        self.assertEqual(self.env.helper().pending_at, self.env.clock() + bgm.SETTLE_S)
        self.assertEqual(self.env.step(bgm.SETTLE_S - 0.1), [])
        (msg,) = self.env.step(0.2)
        self.assertEqual([a["name"] for a in msg["apps"]], ["Steam"])

    def test_an_app_that_is_still_starting_is_not_listed_yet(self):
        now = self.env.clock.t
        self.env.steam(start=int((now - 6) * 100))  # six seconds old, and no window yet
        self.assertEqual(self.env.start()["apps"], [])
        self.assertAlmostEqual(self.env.helper().pending_at, now + 14.05)  # when it is STARTUP_S old (and a hair)
        self.assertEqual(self.env.step(13), [])
        (msg,) = self.env.step(1.1)
        self.assertEqual([a["name"] for a in msg["apps"]], ["Steam"])

    def test_launching_an_app_never_lists_it(self):
        self.m.desktop("zen.desktop", entry("Zen Browser", "zen", StartupWMClass="zen"))
        self.env.start()
        self.m.add(880, "zen", cgroup=cg_app("app-Hyprland-zen-1.scope"), cmd=["/opt/zen/zen"], exe="/opt/zen/zen",
                   start=int(self.env.clock.t * 100))
        self.env.cgdir("app-graphical.slice/app-Hyprland-zen-1.scope")
        self.assertEqual(self.env.step(2.1), [])  # the new unit is seen, and has no window yet
        self.env.clients = [{"pid": 880, "cls": "zen", "title": "t", "address": "1"}]
        self.env.helper().want = True
        self.assertEqual(self.env.step(1), [])
        self.assertEqual(self.env.step(30), [])  # the window is there: never listed
        self.assertEqual(self.env.apps(), {})

    def test_closing_an_app_does_not_flash_the_slot(self):
        self.m.desktop("zen.desktop", entry("Zen Browser", "zen", StartupWMClass="zen"))
        self.m.add(881, "zen", cgroup=cg_app("app-Hyprland-zen-2.scope"), cmd=["/opt/zen/zen"], exe="/opt/zen/zen")
        self.env.clients = [{"pid": 881, "cls": "zen", "title": "t", "address": "1"}]
        self.env.start()
        self.env.clients = []
        self.assertEqual(self.env.step(2.1), [])  # the window closed: pending
        self.m.remove(881)  # ... and the app quit a moment later
        self.assertEqual(self.env.step(1.0), [])
        self.assertEqual(self.env.step(10), [])
        self.assertEqual(self.env.apps(), {})
        self.assertEqual(self.env.helper().first, {})


class Quitting(Case):
    """Quit and force quit: the recipes and their guards; the executors are fakes."""

    def quit(self, key, op="quit"):
        return self.env.helper().handle({"op": op, "key": key})

    def setUp(self):
        super().setUp()
        self.steam_pids = self.env.steam()
        self.env.start()
        self.key = "scope:" + STEAM_SCOPE

    def again(self):
        """A fresh helper that sees the machine as it is now: what was added counts as already running."""
        self.env.s = self.env.bg = None  # (a new sampler reads the desktop entries again)
        self.env.start()

    def test_steam_is_asked_to_shut_down_with_the_users_environment(self):
        (res,) = self.quit(self.key)
        self.assertEqual(res, {"type": "result", "op": "quit", "key": self.key, "ok": True, "error": "", "code": ""})
        self.assertEqual(self.env.spawned, [(["/usr/bin/steam", "-shutdown"], {"WAYLAND_DISPLAY": "wayland-1", "PATH": "/nowhere"})])
        self.assertEqual(self.env.kills, [])
        self.assertEqual(self.env.systemctl_calls, [])

    def test_a_quit_with_a_game_running_still_goes_through_steam_and_leaves_the_game_alone(self):
        # the dock asked the person first (the app's `games`); the helper does what it is told and signals no game
        game = self.env.game()
        self.again()
        (res,) = self.quit(self.key)
        self.assertTrue(res["ok"])
        self.assertEqual([argv for argv, _env in self.env.spawned], [["/usr/bin/steam", "-shutdown"]])
        (res,) = self.quit(self.key, "force")
        self.assertTrue(res["ok"])
        self.assertEqual(sorted(self.env.kills), [(p, signal.SIGKILL) for p in self.steam_pids])  # Steam's, not the game's
        self.assertFalse(set(game) & {pid for pid, _sig in self.env.kills})

    def test_steam_falls_back_to_its_own_script_then_to_a_signal(self):
        self.env.exes = {str(self.m.home / ".local/share/Steam/steam.sh")}
        (res,) = self.quit(self.key)
        self.assertTrue(res["ok"])
        self.assertEqual(self.env.spawned[0][0], [str(self.m.home / ".local/share/Steam/steam.sh"), "-shutdown"])
        self.env.exes = set()
        self.env.spawned.clear()
        (res,) = self.quit(self.key)
        self.assertTrue(res["ok"])
        self.assertEqual(self.env.spawned, [])
        self.assertEqual(self.env.kills, [(602, signal.SIGTERM), (600, signal.SIGTERM)])  # the program, then its wrapper

    def test_steam_is_not_asked_to_shut_down_once_its_client_is_gone(self):
        # only the wrapper's logger is left: `steam -shutdown` would start a Steam, not end one
        for pid in (600, 602, 603):
            self.m.remove(pid)
        (res,) = self.quit(self.key)
        self.assertEqual((res["ok"], res["code"]), (False, "gone"))
        (res,) = self.quit(self.key, "force")  # (a force quit still ends what is left)
        self.assertEqual((res["ok"], self.env.kills), (True, [(601, signal.SIGKILL)]))
        self.assertEqual(self.env.spawned, [])

    def test_steam_whose_wrapper_outlives_its_client_is_ended_through_the_wrapper(self):
        for pid in (602, 603):
            self.m.remove(pid)
        (res,) = self.quit(self.key)
        self.assertTrue(res["ok"])
        self.assertEqual((self.env.spawned, self.env.kills), ([], [(600, signal.SIGTERM)]))

    def test_a_steam_that_cannot_be_started_is_reported(self):
        self.env.spawn = lambda argv, env: (False, "no such file")
        self.env.bg = None
        self.env.start()
        (res,) = self.quit(self.key)
        self.assertEqual((res["ok"], res["code"], res["error"]), (False, "failed", "The system refused"))

    def test_a_service_is_stopped_through_its_unit_without_waiting(self):
        self.env.docker_unit()
        self.again()
        (res,) = self.quit("svc:docker.service")
        self.assertTrue(res["ok"])
        self.assertEqual(self.env.systemctl_calls, [["--user", "stop", "--no-block", "docker.service"]])
        self.assertEqual(self.env.kills, [])
        self.assertEqual(self.env.spawned, [])

    def test_force_quitting_a_service_stops_it_for_good_and_kills_what_is_left(self):
        self.env.docker_unit()
        self.again()
        (res,) = self.quit("svc:docker.service", "force")
        self.assertEqual((res["op"], res["ok"]), ("force", True))
        self.assertEqual(self.env.systemctl_calls, [["--user", "stop", "--no-block", "docker.service"],
                                                    ["--user", "kill", "-s", "SIGKILL", "docker.service"]])
        self.assertEqual(self.env.kills, [])

    def test_force_quit_of_a_unit_is_recorded(self):
        rows = []
        self.env.cfg.ledger_fn = lambda path, entry: rows.append((path, entry))
        self.env.docker_unit()
        self.again()
        (res,) = self.quit("svc:docker.service", "force")
        self.assertTrue(res["ok"])
        ((path, entry),) = rows
        self.assertEqual(path, str(self.m.home / ".local/state/goose-desktop/ended-by-user.jsonl"))
        self.assertIsInstance(entry.pop("ts"), float)
        self.assertEqual(entry, {"pid": 0, "ppid": 0, "start": 0, "comm": "", "unit": "docker.service",
                                 "sig": "KILL", "via": "background"})
        # a plain quit and a failed kill record nothing
        rows.clear()
        self.quit("svc:docker.service")
        self.env.systemctl_rc = 5
        (res,) = self.quit("svc:docker.service", "force")
        self.assertFalse(res["ok"])
        self.assertEqual(rows, [])

    def test_a_failing_systemctl_is_reported(self):
        self.env.docker_unit()
        self.again()
        self.env.systemctl_rc = 5
        (res,) = self.quit("svc:docker.service")
        self.assertEqual((res["ok"], res["code"]), (False, "failed"))

    def test_a_generic_app_gets_a_term_for_its_roots_only(self):
        m = self.m
        m.desktop("fooapp.desktop", entry("Foo App", "fooapp"))
        cg = cg_app("app-Hyprland-fooapp-1.scope")
        m.add(900, "fooapp", cgroup=cg, cmd=["/usr/bin/fooapp"], exe="/usr/bin/fooapp")
        m.add(901, "fooapp-helper", ppid=900, cgroup=cg)
        m.add(902, "fooapp-helper", ppid=900, cgroup=cg)
        self.again()
        key = "scope:app-Hyprland-fooapp-1.scope"
        self.assertEqual(self.env.apps()["Foo App"]["quit"], "terminate")
        (res,) = self.quit(key)
        self.assertTrue(res["ok"])
        self.assertEqual(self.env.kills, [(900, signal.SIGTERM)])  # not every member, and no systemctl on the scope
        self.assertEqual(self.env.systemctl_calls, [])
        self.assertEqual(self.env.spawned, [])

    def test_force_quit_kills_every_member(self):
        (res,) = self.quit(self.key, "force")
        self.assertTrue(res["ok"])
        self.assertEqual(sorted(self.env.kills), [(p, signal.SIGKILL) for p in self.steam_pids])
        self.assertEqual(self.env.spawned, [])

    def test_a_shell_wrapped_app_is_signalled_at_its_program_and_its_wrapper(self):
        m = self.m
        m.desktop("fooapp.desktop", entry("Foo App", "fooapp"))
        cg = cg_app("app-Hyprland-fooapp-2.scope")
        m.add(910, "bash", cgroup=cg, cmd=["bash", "/opt/fooapp/run.sh"])
        m.add(911, "tail", ppid=910, cgroup=cg, cmd=["tail", "-f", "log"])
        m.add(912, "bash", ppid=910, cgroup=cg, cmd=["bash", "/opt/fooapp/inner.sh"])
        m.add(913, "fooapp", ppid=912, cgroup=cg, cmd=["/opt/fooapp/fooapp"], exe="/opt/fooapp/fooapp")
        self.again()
        key = "scope:app-Hyprland-fooapp-2.scope"
        (res,) = self.quit(key)
        self.assertTrue(res["ok"])
        # through the inner shell, to the program the entry answers to: not the tail beside it
        self.assertEqual(self.env.kills, [(913, signal.SIGTERM), (910, signal.SIGTERM)])

    def test_a_vanished_group_is_refused_and_nothing_is_signalled(self):
        for pid in self.steam_pids:
            self.m.remove(pid)
        (res,) = self.quit(self.key)
        self.assertEqual((res["ok"], res["code"], res["error"]), (False, "gone", "It already closed"))
        (res,) = self.quit(self.key, "force")
        self.assertEqual((res["ok"], res["code"]), (False, "gone"))
        self.assertEqual((self.env.spawned, self.env.kills, self.env.systemctl_calls), ([], [], []))

    def test_an_answer_of_gone_makes_the_list_look_again(self):
        bg = self.env.helper()
        for pid in self.steam_pids:
            self.m.remove(pid)
        bg.want = False
        self.quit(self.key)
        self.assertTrue(bg.want)  # the list was out of date: it is rebuilt at once

    def test_a_pid_that_was_reused_is_not_signalled(self):
        for pid in self.steam_pids:
            self.m.add(pid, "other", cgroup=cg_app("app-Hyprland-other-1.scope"), start=777)  # new process, same pid
        (res,) = self.quit(self.key, "force")
        self.assertEqual((res["ok"], res["code"]), (False, "gone"))
        self.assertEqual(self.env.kills, [])

    def test_a_key_that_is_not_in_the_list_is_gone(self):
        for key in ("svc:docker.service", "scope:nothing", "", None, 7, ["scope"]):
            (res,) = self.quit(key)
            self.assertEqual((res["ok"], res["code"]), (False, "gone"), key)
            self.assertIsInstance(res["key"], str)
        self.assertEqual((self.env.spawned, self.env.kills, self.env.systemctl_calls), ([], [], []))

    def test_a_group_that_became_protected_is_refused(self):
        # the root of Steam's scope turns out to be the desktop's: its cgroup moves into session.slice
        self.m.write(self.m.proc / "602/cgroup", cg_session("pipewire.service") + "\n")
        for op in ("quit", "force"):
            (res,) = self.quit(self.key, op)
            self.assertEqual((res["ok"], res["code"], res["error"]), (False, "protected", "It's part of the desktop"), op)
        self.assertEqual((self.env.spawned, self.env.kills), ([], []))  # neither Steam's own quit nor a signal

    def test_a_protected_unit_is_never_stopped(self):
        self.env.docker_unit()
        self.again()
        self.m.write(self.m.proc / "651/cgroup", cg_session("pipewire.service") + "\n")
        for op in ("quit", "force"):
            (res,) = self.quit("svc:docker.service", op)
            self.assertEqual((res["ok"], res["code"]), (False, "protected"), op)
        self.assertEqual(self.env.systemctl_calls, [])

    def test_unit_names_that_could_be_options_are_refused(self):
        self.env.docker_unit()
        self.again()
        rec = self.env.helper().listed["svc:docker.service"]
        for unit in ("-h.service", "../x.service", "a b.service", "wayland-wm@x.service", "dbus.service"):
            rec["unit"] = unit
            self.assertIsNotNone(self.env.helper()._refusal(rec), unit)
        self.assertEqual(self.env.systemctl_calls, [])

    def test_a_successful_quit_makes_the_list_follow_closely_for_a_while(self):
        bg = self.env.helper()
        self.quit(self.key)
        self.assertTrue(bg.want)
        self.assertGreater(bg.follow_until, self.env.clock())
        self.env.step(0.3)
        for pid in self.steam_pids:
            self.m.remove(pid)
        self.env.cfg.clients_fn = lambda: []
        (msg,) = self.env.step(1.0)  # one second later, not at the 30 s mark
        self.assertEqual(msg["apps"], [])
        self.assertEqual(msg["seq"], 2)

    def test_the_result_comes_from_a_worker_thread_in_the_app(self):
        self.env.cfg.async_restart = True
        out = []
        bg = self.env.helper()
        bg.emit = out.append
        self.assertEqual(self.quit(self.key), [])
        deadline = time.monotonic() + 5
        while not out and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertEqual([(m["type"], m["op"], m["ok"]) for m in out], [("result", "quit", True)])

    def test_one_stderr_line_per_action(self):
        import io

        buf, old = io.StringIO(), sys.stderr
        sys.stderr = buf
        try:
            self.quit(self.key)
            self.quit("scope:nothing")
        finally:
            sys.stderr = old
        lines = buf.getvalue().splitlines()
        self.assertEqual(len(lines), 2, lines)
        self.assertIn("quit %s -> ok" % self.key, lines[0])
        self.assertIn("gone", lines[1])


class ChangeDetection(Case):
    """Nothing is sampled on a timer; a snapshot goes out only when the list changed."""

    def setUp(self):
        super().setUp()
        self.env.steam()
        self.scans = []
        self.env.start()
        s = self.env.sampler()
        real = s._scan

        def counting(*a, **kw):
            self.scans.append(1)
            return real(*a, **kw)

        s._scan = counting

    def test_nothing_changed_nothing_is_sent_and_nothing_is_scanned(self):
        for _ in range(14):  # 28 s of 2 s looks
            self.assertEqual(self.env.step(2.0), [])
        self.assertEqual(self.scans, [])  # no scan on a timer
        self.assertEqual(self.env.step(2.5), [])  # the 30 s mark: one rebuild, and nothing to tell
        self.assertEqual(len(self.scans), 1)
        self.assertEqual(self.env.helper().seq, 1)

    def test_the_first_message_is_always_sent_even_without_apps(self):
        env = BgEnv(self)
        msg = env.start()
        self.assertEqual((msg["type"], msg["seq"], msg["apps"]), ("apps", 1, []))

    def test_a_new_unit_directory_triggers_a_rebuild(self):
        self.env.m.desktop("zen.desktop", entry("Zen Browser", "zen"))
        self.env.sampler().desktop.refresh(force=True)
        self.env.m.add(920, "zen", cgroup=cg_app("app-Hyprland-zen-9.scope"), cmd=["/opt/zen/zen"], exe="/opt/zen/zen")
        self.assertEqual(self.env.step(0.5), [])  # not looked at yet
        self.assertEqual(self.scans, [])
        self.env.cgdir("app-graphical.slice/app-Hyprland-zen-9.scope")
        self.env.step(2.0)
        self.assertEqual(len(self.scans), 1)
        self.assertEqual(self.env.helper().first.get("scope:app-Hyprland-zen-9.scope"), self.env.clock())

    def test_a_removed_unit_directory_triggers_a_rebuild_and_the_app_leaves_the_list(self):
        for pid in range(600, 604):
            self.m.remove(pid)
        shutil.rmtree(str(self.env.app_slice / "app-graphical.slice" / STEAM_SCOPE))
        (msg,) = self.env.step(2.0)
        self.assertEqual((msg["seq"], msg["apps"]), (2, []))

    def test_the_two_signals_are_a_unit_directory_and_a_window(self):
        calls = []
        self.env.cfg.clients_fn = lambda: calls.append(1) or [{"pid": 1, "cls": "x", "title": "t", "address": "0x9"}]
        self.env.helper().win_seen = frozenset()
        self.env.step(2.0)
        self.assertEqual(len(self.scans), 1)  # the window set moved
        self.env.step(2.0)
        self.assertEqual(len(self.scans), 1)  # and is the same now

    def test_hyprland_events_make_a_rebuild_without_polling(self):
        import socket as socketlib

        a, b = socketlib.socketpair()
        a.setblocking(False)
        self.addCleanup(a.close)
        self.addCleanup(b.close)
        self.env.sampler().hypr.events = a
        polled = []
        self.env.cfg.clients_fn = lambda: polled.append(1) or []
        bg = self.env.helper()
        self.assertEqual(self.env.step(2.0), [])
        self.assertEqual(polled, [])  # socket2 is connected: the window list is not asked for
        b.sendall(b"openwindow>>0x1,1,foot,x\n")
        self.assertTrue(self.env.sampler().hypr.drain_events())
        bg.want = True
        self.env.step(0.3)
        self.assertEqual(len(self.scans), 1)

    def test_a_burst_of_events_costs_one_rebuild(self):
        bg = self.env.helper()
        for _ in range(10):  # ten window events within a tenth of a second
            bg.want = True
            self.env.step(0.01)
        self.assertEqual(len(self.scans), 0)  # the last rebuild was too close: it waits
        self.env.step(0.3)
        self.assertEqual(len(self.scans), 1)
        self.env.step(0.01)
        self.assertEqual(len(self.scans), 1)

    def test_memory_jitter_under_five_percent_is_not_news(self):
        self.m.set_cpu_ticks(602, 5)  # (any change of the process)
        mem0 = self.env.helper().listed["scope:" + STEAM_SCOPE]["mem"]
        for rss in (1000, 1020, 1030):  # +2%, +3% of the figure
            self.m.pids[602]["rss"] = rss
            self.m.rewrite(602)
            self.m.write(self.m.proc / "602/statm", "%d %d 100 0 0 0 0\n" % (rss + 50, rss))
            self.env.helper().want = True
            self.assertEqual(self.env.step(1.0), [], rss)
        self.assertEqual(self.env.helper().seq, 1)
        # a big step is news, and carries the new figure and the new subtitle
        self.m.pids[602]["rss"] = 100000
        self.m.rewrite(602)
        self.m.write(self.m.proc / "602/statm", "100050 100000 100 0 0 0 0\n")
        self.env.helper().want = True
        (msg,) = self.env.step(1.0)
        self.assertGreater(msg["apps"][0]["mem"], 10 * mem0)
        self.assertEqual(msg["apps"][0]["subtitle"], "No window · " + bgm.fmt_bytes(msg["apps"][0]["mem"]))

    def test_slow_memory_creep_is_compared_with_what_was_last_sent(self):
        sent = self.env.helper().sent[0][0]["mem"]
        total = 0
        for step in range(1, 30):  # +1 page of the process every look: the sum drifts past 5% at some point
            rss = 1000 + step * 60
            self.m.pids[602]["rss"] = rss
            self.m.rewrite(602)
            self.m.write(self.m.proc / "602/statm", "%d %d 100 0 0 0 0\n" % (rss + 50, rss))
            self.env.helper().want = True
            msgs = self.env.step(1.0)
            if msgs:
                total += 1
                self.assertGreater(abs(msgs[0]["apps"][0]["mem"] - sent), 0.05 * sent)
                break
        self.assertEqual(total, 1)

    def test_refresh_rebuilds_now_and_sends_only_what_changed(self):
        bg = self.env.helper()
        self.assertEqual(bg.handle({"op": "refresh"}), [])
        self.assertTrue(bg.want)
        self.assertEqual(self.env.step(0.3), [])  # rebuilt, nothing changed
        self.assertEqual(len(self.scans), 1)
        self.env.docker_unit()
        bg.handle({"op": "refresh"})
        self.assertEqual(self.env.step(0.3), [])  # a new app settles first
        (msg,) = self.env.step(bgm.SETTLE_S + 0.1)
        self.assertEqual([a["name"] for a in msg["apps"]], ["Steam", "Docker Engine"])
        self.assertEqual(msg["seq"], 2)

    def test_an_app_that_appears_and_goes_changes_the_list_each_time(self):
        bg = self.env.helper()
        self.env.docker_unit()
        bg.want = True
        self.assertEqual(self.env.step(1), [])  # settling
        (msg,) = self.env.step(bgm.SETTLE_S)
        self.assertEqual([a["name"] for a in msg["apps"]], ["Steam", "Docker Engine"])
        for pid in (650, 651, 652):
            self.m.remove(pid)
        bg.want = True
        (msg,) = self.env.step(1)  # and a quit app leaves at once
        self.assertEqual([a["name"] for a in msg["apps"]], ["Steam"])
        self.assertEqual(msg["seq"], 3)

    def test_unreadable_hyprland_keeps_the_list(self):
        self.env.cfg.clients_fn = lambda: None
        bg = self.env.helper()
        bg.want = True
        self.assertEqual(self.env.step(1.0), [])  # with no window list every app would look windowless
        self.assertEqual(len(self.scans), 0)
        self.assertEqual(list(bg.listed), ["scope:" + STEAM_SCOPE])

    def test_a_game_that_starts_and_ends_is_news(self):
        bg = self.env.helper()
        self.env.game()
        bg.want = True
        (msg,) = self.env.step(1.0)
        self.assertEqual((msg["seq"], msg["apps"][0]["games"], msg["apps"][0]["subtitle"]), (2, ["Warframe"], "Running Warframe · 14 MB"))
        bg.want = True
        self.assertEqual(self.env.step(1.0), [])  # the same game: nothing to tell
        self.m.remove(620)
        self.m.remove(621)
        self.env.clients = []
        bg.want = True
        (msg,) = self.env.step(1.0)
        self.assertEqual((msg["seq"], "games" in msg["apps"][0], msg["apps"][0]["subtitle"]), (3, False, "No window · 14 MB"))

    def test_a_pending_app_does_not_make_the_helper_spin_while_hyprland_is_unreadable(self):
        now = self.env.clock.t
        self.m.desktop("zen.desktop", entry("Zen Browser", "zen", StartupWMClass="zen"))
        self.env.sampler().desktop.refresh(force=True)
        self.m.add(930, "zen", cgroup=cg_app("app-Hyprland-zen-7.scope"), cmd=["/opt/zen/zen"], exe="/opt/zen/zen", start=int((now - 6) * 100))
        self.env.cgdir("app-graphical.slice/app-Hyprland-zen-7.scope")
        bg = self.env.helper()
        bg.want = True
        self.env.step(1.0)  # a new unit that started six seconds ago: pending, and due in about fourteen
        self.assertIsNotNone(bg.pending_at)
        scanned = len(self.scans)
        reads = []
        self.env.cfg.clients_fn = lambda: reads.append(1) or None  # Hyprland stops answering
        until = self.env.clock() + 60  # a minute, in the helper's own steps
        while self.env.clock() < until:
            self.env.step(max(bg.wake_in(self.env.clock()), 0.05))
        self.assertEqual(len(self.scans), scanned)  # nothing can be told without the window list
        self.assertLessEqual(len(reads), 60 / bgm.WATCH_S + 60 / bgm.BLIND_S + 4, len(reads))  # looks and a try every few seconds, not four a second
        self.assertEqual(self.env.step(2.0), [])
        self.env.cfg.clients_fn = lambda: []  # it answers again: the app settles and is listed
        msgs = []
        for _ in range(40):
            msgs += self.env.step(max(bg.wake_in(self.env.clock()), 0.05))
        self.assertEqual([[a["name"] for a in m["apps"]] for m in msgs], [["Steam", "Zen Browser"]])

    def test_an_unreadable_cgroup_tree_means_a_rebuild_every_five_seconds(self):
        shutil.rmtree(str(self.env.app_slice))
        bg = self.env.helper()
        self.assertIsNone(bg.cgroup_dirs())
        self.env.step(2.0)  # the look finds the tree gone: blind from here
        before = len(self.scans)
        self.assertEqual(before, 1)
        self.env.step(2.0)
        self.assertEqual(len(self.scans), before)  # the next look is five seconds away
        self.env.step(3.1)
        self.assertEqual(len(self.scans), before + 1)

    def test_the_wait_is_never_longer_than_the_next_thing_due(self):
        bg = self.env.helper()
        now = self.env.clock()
        self.assertAlmostEqual(bg.wake_in(now), bgm.WATCH_S)
        self.assertAlmostEqual(bg.wake_in(now + 1.5), 0.5)
        self.assertAlmostEqual(bg.wake_in(now + 5), 0.0)  # a look is overdue
        bg.next_watch = now + 100
        self.assertAlmostEqual(bg.wake_in(now), bgm.FULL_S)
        bg.want = True
        self.assertAlmostEqual(bg.wake_in(now), bgm.MIN_GAP_S)  # asked for, but never sooner than the gap after a rebuild
        self.assertAlmostEqual(bg.wake_in(now + 1), 0.0)
        bg.want = False
        bg.pending_at = now + 3
        self.assertAlmostEqual(bg.wake_in(now), 3)
        bg.pending_at = now - 1  # overdue: it waits for the gap only, it never spins
        self.assertAlmostEqual(bg.wake_in(now), bgm.MIN_GAP_S)
        bg.pending_at = None
        bg.follow_until = now + 10
        self.assertAlmostEqual(bg.wake_in(now), bgm.FOLLOW_EVERY_S)

    def test_no_per_process_io_is_read(self):
        io_reads = []
        real = sm.read_small

        def spy(path):
            if path.endswith("/io"):
                io_reads.append(path)
            return real(path)

        with mock.patch.object(sm, "read_small", spy):
            self.env.helper().want = True
            self.env.step(1.0)
        self.assertEqual(io_reads, [])
        self.assertEqual(len(self.scans), 1)


class DockerCount(Case):
    """The running containers, from the API's unix socket, at most every 10 s, only while the unit runs."""

    def test_the_socket_is_read_while_the_unit_has_processes_and_at_most_every_ten_seconds(self):
        self.env.docker_unit()
        self.env.containers = 3
        msg = self.env.start()
        self.assertEqual(msg["apps"][0]["containers"], 3)
        self.assertEqual(self.env.docker_calls, [str(self.m.run / "docker.sock")])
        self.env.containers = 4
        bg = self.env.helper()
        bg.want = True
        self.assertEqual(self.env.step(5.0), [])  # five seconds on: the old count stands
        self.assertEqual(len(self.env.docker_calls), 1)
        bg.want = True
        (msg,) = self.env.step(5.1)
        self.assertEqual(msg["apps"][0]["containers"], 4)
        self.assertEqual(len(self.env.docker_calls), 2)

    def test_an_inactive_unit_is_never_asked(self):
        self.env.steam()
        self.env.start()
        self.assertEqual(self.env.docker_calls, [])
        self.env.helper().handle({"op": "docker_status"})
        self.assertEqual(self.env.docker_calls, [])  # not running: no look at its socket either
        (reply,) = self.env.helper().handle({"op": "docker_status"})
        self.assertEqual(reply, {"type": "docker", "containers": None})

    def test_a_unit_that_stops_forgets_the_count(self):
        self.env.docker_unit()
        self.env.containers = 2
        self.env.start()
        for pid in (650, 651, 652):
            self.m.remove(pid)
        bg = self.env.helper()
        bg.want = True
        self.env.step(1)
        self.assertEqual(bg.docker_n, None)
        self.assertEqual(bg.docker_at, None)

    def test_a_refresh_reads_the_count_afresh_because_a_person_asked(self):
        self.env.docker_unit()
        self.env.containers = 1
        self.env.start()
        bg = self.env.helper()
        self.env.containers = 3
        bg.want = True
        self.assertEqual(self.env.step(2.0), [])  # a rebuild on its own keeps the count it has for ten seconds
        self.assertEqual(len(self.env.docker_calls), 1)
        bg.handle({"op": "refresh"})  # the popover opened
        (msg,) = self.env.step(0.5)
        self.assertEqual(msg["apps"][0]["containers"], 3)
        self.assertEqual(len(self.env.docker_calls), 2)
        self.env.containers = 4
        bg.handle({"op": "refresh"})
        self.assertEqual(self.env.step(0.3), [])  # not more than once a second, whoever asks
        self.assertEqual(len(self.env.docker_calls), 2)

    def test_docker_status_is_a_fresh_count_but_not_a_flood(self):
        self.env.docker_unit()
        self.env.containers = 1
        self.env.start()
        bg = self.env.helper()
        self.env.containers = 2
        self.env.clock.advance(0.5)
        self.assertEqual(bg.handle({"op": "docker_status"}), [{"type": "docker", "containers": 1}])  # asked a moment ago
        self.env.clock.advance(1.0)
        self.assertEqual(bg.handle({"op": "docker_status"}), [{"type": "docker", "containers": 2}])
        self.assertEqual(len(self.env.docker_calls), 2)

    def test_an_unreachable_daemon_is_a_running_service_with_no_count(self):
        self.env.docker_unit()
        self.env.containers = None
        (app,) = self.env.start()["apps"]
        self.assertEqual(app["subtitle"], "Running · 11 MB")
        self.assertNotIn("containers", app)


class FakeDockerApi:
    """An HTTP server on a unix socket that answers GET /containers/json the way the daemon does."""

    def __init__(self, test, reply):
        self.dir = tempfile.mkdtemp(prefix="bg-docker-")
        test.addCleanup(shutil.rmtree, self.dir, True)
        self.path = os.path.join(self.dir, "docker.sock")
        self.reply = reply  # bytes, or a function of the request
        self.requests = []
        self.srv = socket.socket(socket.AF_UNIX)
        self.srv.bind(self.path)
        self.srv.listen(4)
        test.addCleanup(self.srv.close)
        self.th = threading.Thread(target=self.run, daemon=True)
        self.th.start()

    def run(self):
        while True:
            try:
                conn, _ = self.srv.accept()
            except OSError:
                return
            with conn:
                conn.settimeout(2)
                data = b""
                try:
                    while b"\r\n\r\n" not in data:
                        chunk = conn.recv(4096)
                        if not chunk:
                            break
                        data += chunk
                except OSError:
                    continue
                self.requests.append(data)
                out = self.reply(data) if callable(self.reply) else self.reply
                try:
                    conn.sendall(out)
                except OSError:
                    pass


def containers(n):
    return json.dumps([{"Id": "c%d" % i, "Names": ["/c%d" % i], "State": "running", "Labels": {"a": "b" * 50}} for i in range(n)]).encode()


def ok_reply(body, chunked=False, length=True):
    head = b"HTTP/1.1 200 OK\r\nApi-Version: 1.47\r\nContent-Type: application/json\r\nServer: Docker/27.0.0 (linux)\r\n"
    if chunked:
        mid = len(body) // 2
        parts = [body[:mid], body[mid:]]
        return head + b"Transfer-Encoding: chunked\r\n\r\n" + b"".join(b"%x\r\n%s\r\n" % (len(p), p) for p in parts if p) + b"0\r\n\r\n"
    return head + (b"Content-Length: %d\r\n" % len(body) if length else b"") + b"\r\n" + body


class DockerClient(unittest.TestCase):
    def count(self, reply, **kw):
        api = FakeDockerApi(self, reply)
        n = bgm.docker_running(api.path, **kw)
        self.api = api
        return n

    def test_it_counts_the_running_containers(self):
        self.assertEqual(self.count(ok_reply(containers(3))), 3)
        self.assertEqual(self.count(ok_reply(containers(0))), 0)
        self.assertEqual(self.count(ok_reply(containers(40))), 40)  # a big body comes in several reads
        self.assertTrue(self.api.requests[0].startswith(b"GET /containers/json HTTP/1.0\r\n"))
        self.assertIn(b"\r\nHost: docker\r\n", self.api.requests[0])

    def test_chunked_and_connection_delimited_bodies(self):
        self.assertEqual(self.count(ok_reply(containers(5), chunked=True)), 5)
        self.assertEqual(self.count(ok_reply(containers(2), length=False)), 2)  # the end of the connection ends it

    def test_anything_but_a_container_list_is_no_count(self):
        self.assertIsNone(self.count(b"HTTP/1.1 500 Internal Server Error\r\nContent-Length: 2\r\n\r\n[]"))
        self.assertIsNone(self.count(ok_reply(b'{"message":"nope"}')))
        self.assertIsNone(self.count(ok_reply(b"not json")))
        self.assertIsNone(self.count(b"garbage"))
        self.assertIsNone(self.count(b""))
        self.assertIsNone(self.count(b"HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n[]"))  # cut short

    def test_a_missing_or_dead_socket_is_no_count(self):
        d = tempfile.mkdtemp(prefix="bg-docker-")
        self.addCleanup(shutil.rmtree, d, True)
        self.assertIsNone(bgm.docker_running(os.path.join(d, "docker.sock")))
        dead = socket.socket(socket.AF_UNIX)
        dead.bind(os.path.join(d, "dead.sock"))  # bound, never listening
        self.addCleanup(dead.close)
        self.assertIsNone(bgm.docker_running(os.path.join(d, "dead.sock")))

    def test_a_daemon_that_stalls_costs_the_timeout_and_no_more(self):
        def stall(request):
            time.sleep(1.5)
            return ok_reply(containers(1))

        started = time.monotonic()
        self.assertIsNone(self.count(stall, timeout=0.3))
        self.assertLess(time.monotonic() - started, 1.2)

    def test_a_daemon_that_never_answers_is_cut_off_at_the_deadline(self):
        api = FakeDockerApi(self, lambda r: (time.sleep(2), b"")[1])
        started = time.monotonic()
        self.assertIsNone(bgm.docker_running(api.path, timeout=0.3))
        self.assertLess(time.monotonic() - started, 1.2)

    def test_http_reply_parsing(self):
        full = ok_reply(b"[1]")
        self.assertEqual(bgm.http_reply(full, False), (200, b"[1]"))
        self.assertIsNone(bgm.http_reply(full[:-1], False))  # the body is not all there
        self.assertIsNone(bgm.http_reply(b"HTTP/1.1 200 OK\r\nServer: x", False))  # no end of the head
        self.assertEqual(bgm.http_reply(b"HTTP/1.0 200 OK\r\n\r\nrest", True), (200, b"rest"))
        self.assertIsNone(bgm.http_reply(b"HTTP/1.0 200 OK\r\n\r\nrest", False))
        self.assertIsNone(bgm.http_reply(b"SPAM 200\r\n\r\n", True))
        self.assertEqual(bgm._unchunk(b"3\r\nabc\r\n2;x=1\r\nde\r\n0\r\n\r\n"), b"abcde")
        self.assertIsNone(bgm._unchunk(b"3\r\nab"))
        self.assertIsNone(bgm._unchunk(b"zz\r\n"))

    def test_the_default_runs_through_the_helper_against_the_fake_api(self):
        api = FakeDockerApi(self, ok_reply(containers(2)))
        env = BgEnv(self)
        env.docker_unit()
        env.cfg.run = str(Path(api.path).parent)  # <run>/docker.sock is where the helper looks
        bg = bgm.Background(sm, env.sampler(), spawn=env.spawn, getppid=lambda: PARENT_PID)
        (app,) = bg.start(env.clock())["apps"]
        self.assertEqual((app["containers"], app["subtitle"]), (2, "2 containers running · 11 MB"))
        self.assertEqual(len(api.requests), 1)


class Running:
    """serve() on a thread, fed through a pipe, with the loop's timings shortened.  Messages out are
    parsed as they come; `wait` polls for the one a test expects instead of sleeping."""

    def __init__(self, test, bg, **patch):
        self.test, self.bg = test, bg
        self.lines = []
        self.patch = dict({"WATCH_S": 0.1, "MIN_GAP_S": 0.02, "FULL_S": 30.0}, **patch)

    def __enter__(self):
        c = self.bg.cfg
        c.clock, c.wall, c.sleep, c.async_restart = time.monotonic, time.time, time.sleep, True
        self.r_in, self.w_in = os.pipe()
        self.patcher = mock.patch.multiple(bgm, **self.patch)
        self.patcher.start()
        self.th = threading.Thread(target=self.bg.serve, args=(self.r_in, self.lines.append), daemon=True)
        self.th.start()
        return self

    def __exit__(self, *exc):
        os.close(self.w_in)
        self.th.join(10)
        self.patcher.stop()
        os.close(self.r_in)
        self.test.assertFalse(self.th.is_alive(), "EOF on stdin must end the helper")

    def send(self, cmd):
        os.write(self.w_in, (cmd if isinstance(cmd, bytes) else json.dumps(cmd).encode()) + b"\n")

    def msgs(self, kind=None):
        out = [json.loads(x) for x in list(self.lines)]
        return [m for m in out if kind is None or m["type"] == kind]

    def wait(self, pred, timeout=8.0):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if pred(self):
                return
            time.sleep(0.01)
        self.test.fail("timed out waiting; messages so far: %s" % self.lines)

    def alive(self):
        """Prove the loop is still answering: a docker_status gets its reply."""
        n = len(self.msgs("docker"))
        self.send({"op": "docker_status"})
        self.wait(lambda h: len(h.msgs("docker")) > n)


class Protocol(Case):
    """The JSON lines, through the helper's own loop."""

    def test_hello_then_the_first_snapshot_then_only_what_changes(self):
        self.env.steam()
        with Running(self, self.env.helper()) as h:
            h.wait(lambda h: len(h.msgs()) >= 2)
            time.sleep(0.3)  # and nothing else comes
        msgs = h.msgs()
        self.assertEqual([m["type"] for m in msgs], ["hello", "apps"])
        self.assertEqual(msgs[0], {"type": "hello", "version": 1})
        self.assertEqual([a["name"] for a in msgs[1]["apps"]], ["Steam"])
        self.assertEqual(msgs[1]["seq"], 1)

    def test_a_new_unit_is_seen_and_sent(self):
        self.env.steam()
        with Running(self, self.env.helper(), SETTLE_S=0.2) as h:
            h.wait(lambda h: len(h.msgs("apps")) >= 1)
            self.env.docker_unit()
            h.wait(lambda h: len(h.msgs("apps")) >= 2)
        apps = h.msgs("apps")
        self.assertEqual([[a["name"] for a in m["apps"]] for m in apps], [["Steam"], ["Steam", "Docker Engine"]])
        self.assertEqual([m["seq"] for m in apps], [1, 2])

    def test_quit_over_the_pipe(self):
        self.env.steam()
        key = "scope:" + STEAM_SCOPE
        with Running(self, self.env.helper()) as h:
            h.wait(lambda h: h.msgs("apps"))
            h.send({"op": "quit", "key": key})
            h.wait(lambda h: len(h.msgs("result")) >= 1)
            h.send({"op": "force", "key": "scope:nope"})
            h.wait(lambda h: len(h.msgs("result")) >= 2)
        self.assertEqual([(r["op"], r["key"], r["ok"], r["code"]) for r in h.msgs("result")],
                         [("quit", key, True, ""), ("force", "scope:nope", False, "gone")])
        self.assertEqual([a[0] for a in self.env.spawned], [["/usr/bin/steam", "-shutdown"]])

    def test_refresh_and_docker_status_and_unknown_ops(self):
        self.env.docker_unit()
        self.env.containers = 7
        with Running(self, self.env.helper()) as h:
            h.wait(lambda h: h.msgs("apps"))
            h.send({"op": "refresh"})
            h.alive()
            for junk in ({"op": "frobnicate"}, {"op": 5}, {"nothing": True}):
                h.send(junk)
            h.wait(lambda h: len(h.msgs("error")) >= 2)
            h.alive()
        msgs = h.msgs()
        self.assertIn({"type": "docker", "containers": 7}, msgs)
        errors = h.msgs("error")
        self.assertEqual([(e["where"], e["message"]) for e in errors], [("command", "unknown op frobnicate"), ("command", "unknown op 5")])
        self.assertEqual(len(h.msgs("apps")), 1)  # nothing changed: nothing was sent again

    def test_malformed_input_is_ignored(self):
        with Running(self, self.env.helper()) as h:
            h.wait(lambda h: h.msgs("apps"))
            h.send(b"not json")
            h.send(b"{}")
            h.send(b"[1,2]")
            h.send(b"")
            h.send(b"[" * 100000)
            h.alive()
        self.assertEqual([m["type"] for m in h.msgs()], ["hello", "apps", "docker"])

    def test_a_bad_action_does_not_end_the_helper(self):
        self.env.steam()

        def boom(*a):
            raise RuntimeError("boom")

        self.env.spawn = boom
        self.env.bg = None
        key = "scope:" + STEAM_SCOPE
        with Running(self, self.env.helper()) as h:
            h.wait(lambda h: h.msgs("apps"))
            h.send({"op": "quit", "key": key})
            h.wait(lambda h: h.msgs("result"))
            h.alive()
        self.assertEqual([(r["ok"], r["code"]) for r in h.msgs("result")], [(False, "failed")])

    def test_the_helper_ends_when_the_parent_goes(self):
        env = self.env
        env.cfg.clock = time.monotonic
        parent = [PARENT_PID]
        bg = bgm.Background(sm, env.sampler(), getppid=lambda: parent[0])
        r_in, w_in = os.pipe()  # stdin stays open: only the parent check can end it
        th = threading.Thread(target=bg.serve, args=(r_in, lambda line: None), daemon=True)
        with mock.patch.multiple(bgm, WATCH_S=0.1):
            th.start()
            time.sleep(0.3)
            self.assertTrue(th.is_alive())
            parent[0] = 1  # re-parented to init
            th.join(5)
        os.close(w_in)
        os.close(r_in)
        self.assertFalse(th.is_alive(), "a dead parent must end the helper within a look")

    def test_run_returns_at_once_for_a_parent_that_is_already_gone(self):
        env = self.env
        env.cfg.ppid = os.getppid() + 100000  # not our parent
        out = []
        with mock.patch.object(bgm, "die_with_parent", lambda *a: True):
            bgm.run(sm, env.cfg, 0, out.append)
        self.assertEqual(out, [])


class FakeHyprland:
    """Hyprland's two sockets in a fake run dir: j/clients answers, socket2 events are pushed by the test."""

    def __init__(self, test, run, sig="sig"):
        self.dir = Path(run) / "hypr" / sig
        self.dir.mkdir(parents=True)
        self.clients = []
        self.requests = 0
        self.conns = []
        self.req = socket.socket(socket.AF_UNIX)
        self.req.bind(str(self.dir / ".socket.sock"))
        self.req.listen(4)
        self.ev = socket.socket(socket.AF_UNIX)
        self.ev.bind(str(self.dir / ".socket2.sock"))
        self.ev.listen(4)
        for s in (self.req, self.ev):
            test.addCleanup(s.close)
        test.addCleanup(self.close_connections)
        threading.Thread(target=self.serve_requests, daemon=True).start()
        threading.Thread(target=self.accept_events, daemon=True).start()

    def serve_requests(self):
        while True:
            try:
                conn, _ = self.req.accept()
            except OSError:
                return
            with conn:
                conn.recv(100)
                self.requests += 1
                try:
                    conn.sendall(json.dumps(self.clients).encode())
                except OSError:
                    pass

    def accept_events(self):
        while True:
            try:
                conn, _ = self.ev.accept()
            except OSError:
                return
            self.conns.append(conn)

    def push(self, text):
        for c in self.conns:
            c.sendall(text.encode())

    def close_connections(self):
        for c in self.conns:
            c.close()


class HyprlandEvents(Case):
    def test_a_window_event_rebuilds_without_the_window_list_being_polled(self):
        env = self.env
        hypr = FakeHyprland(self, env.m.run)
        env.cfg.env = {"HYPRLAND_INSTANCE_SIGNATURE": "sig"}
        env.cfg.clients_fn = None
        env.steam()
        hypr.clients = [{"pid": 603, "class": "steam", "initialClass": "steam", "title": "Steam", "address": "0x1", "mapped": True}]
        with Running(self, env.helper(), WATCH_S=60.0, SETTLE_S=0.0) as h:
            h.wait(lambda h: h.msgs("apps") and hypr.conns)
            self.assertEqual(h.msgs("apps")[0]["apps"], [])  # Steam has a window
            polled = hypr.requests
            hypr.clients = []
            hypr.push("closewindow>>0x1\n")
            h.wait(lambda h: len(h.msgs("apps")) >= 2)
        self.assertEqual([a["name"] for a in h.msgs("apps")[1]["apps"]], ["Steam"])
        self.assertEqual(hypr.requests, polled + 1)  # one j/clients for the one rebuild, none from a poll


    def test_a_flood_of_events_is_read_a_few_times_a_second(self):
        env = self.env
        hypr = FakeHyprland(self, env.m.run)
        env.cfg.env = {"HYPRLAND_INSTANCE_SIGNATURE": "sig"}
        env.cfg.clients_fn = None
        reads = []
        real = env.sampler().hypr.drain_events
        env.sampler().hypr.drain_events = lambda: reads.append(1) or real()
        with Running(self, env.helper(), WATCH_S=60.0) as h:
            h.wait(lambda h: h.msgs("apps") and hypr.conns)
            started = time.monotonic()
            for _ in range(100):  # a pointer sweeping over windows: 100 events in about a second
                hypr.push("activewindow>>foot,x\n")
                time.sleep(0.01)
            elapsed = time.monotonic() - started
            time.sleep(0.4)
        self.assertLessEqual(len(reads), (elapsed + 0.4) / bgm.EVENTS_EVERY_S + 3, reads)  # a few a second, not 100
        self.assertGreaterEqual(len(reads), 2)


class AsAProcess(Case):
    """The helper started the way the shell starts it (sampler.py --background), on fake roots.  These
    tests never send it a quit: there the program recipes would be the real ones."""

    def roots(self):
        env = self.env
        return ["--proc", str(env.m.proc), "--sys", str(env.m.sys), "--home", str(env.m.home), "--run", str(env.m.run)]

    def spawn(self, extra_env=None, stdin=None):
        empty = tempfile.mkdtemp(prefix="bg-path-")
        self.addCleanup(shutil.rmtree, empty, True)
        env = {k: v for k, v in os.environ.items() if k not in ("XDG_RUNTIME_DIR", "HYPRLAND_INSTANCE_SIGNATURE")}
        env["PATH"] = empty  # no hyprctl, no systemctl, no steam
        env.update(extra_env or {})
        return subprocess.Popen([sys.executable, "-I", str(LIB / "sampler.py"), "--background"] + self.roots(),
                                stdin=stdin if stdin is not None else subprocess.PIPE, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, env=env)

    def test_hello_and_the_first_snapshot_then_exit_on_eof(self):
        self.env.steam()
        hypr = FakeHyprland(self, self.env.m.run)
        hypr.clients = []
        proc = self.spawn({"HYPRLAND_INSTANCE_SIGNATURE": "sig", "XDG_RUNTIME_DIR": str(self.env.m.run)})
        self.addCleanup(proc.kill)
        hello = json.loads(proc.stdout.readline())
        apps = json.loads(proc.stdout.readline())
        proc.stdin.close()
        self.assertEqual(proc.wait(10), 0, proc.stderr.read())
        self.assertEqual(hello, {"type": "hello", "version": 1})
        self.assertEqual(apps["type"], "apps")
        self.assertEqual([a["name"] for a in apps["apps"]], ["Steam"])

    def test_the_launcher_runs_the_helper_the_same_way(self):
        # the launcher's text, pointed at this tree's sampler instead of the installed one
        text = (ROOT / "home/.local/bin/desktop-background-apps").read_text()
        text = text.replace("/home/xhr1s/.local/lib/goose-taskmanager/sampler.py", str(LIB / "sampler.py"))
        self.assertIn(str(LIB / "sampler.py"), text)
        d = tempfile.mkdtemp(prefix="bg-launcher-")
        self.addCleanup(shutil.rmtree, d, True)
        launcher = os.path.join(d, "desktop-background-apps")
        with open(launcher, "w") as f:
            f.write(text)
        self.env.steam()
        hypr = FakeHyprland(self, self.env.m.run)
        hypr.clients = []
        env = {k: v for k, v in os.environ.items() if k not in ("XDG_RUNTIME_DIR", "HYPRLAND_INSTANCE_SIGNATURE")}
        env.update(HYPRLAND_INSTANCE_SIGNATURE="sig", XDG_RUNTIME_DIR=str(self.env.m.run), PATH="/nonexistent")
        proc = subprocess.Popen([sys.executable, "-I", "-B", launcher] + self.roots(), stdin=subprocess.PIPE,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
        self.addCleanup(proc.kill)
        self.assertEqual(json.loads(proc.stdout.readline()), {"type": "hello", "version": 1})
        self.assertEqual([a["name"] for a in json.loads(proc.stdout.readline())["apps"]], ["Steam"])
        proc.stdin.close()
        self.assertEqual(proc.wait(10), 0, proc.stderr.read())

    def test_without_hyprland_there_is_no_list_and_it_still_ends_cleanly(self):
        self.env.steam()
        proc = self.spawn()  # no hypr socket, and no hyprctl on PATH: the windows are unknown
        self.addCleanup(proc.kill)
        self.assertEqual(json.loads(proc.stdout.readline())["type"], "hello")
        self.assertEqual(json.loads(proc.stdout.readline())["apps"], [])
        proc.stdin.close()
        self.assertEqual(proc.wait(10), 0)

    def test_it_ends_when_its_parent_dies_even_with_stdin_still_open(self):
        env = self.env
        env.steam()
        hypr = FakeHyprland(self, env.m.run)
        r_in, w_in = os.pipe()  # the test keeps the write end: stdin never reaches EOF
        launcher = (
            "import subprocess, sys, time\n"
            "p = subprocess.Popen(%r, stdin=0, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)\n"
            "print(p.pid, flush=True)\n"
            "time.sleep(60)\n"
        ) % ([sys.executable, "-I", str(LIB / "sampler.py"), "--background"] + self.roots(),)
        child_env = dict(os.environ, HYPRLAND_INSTANCE_SIGNATURE="sig", XDG_RUNTIME_DIR=str(env.m.run), PATH="/nonexistent")
        parent = subprocess.Popen([sys.executable, "-c", launcher], stdin=r_in, stdout=subprocess.PIPE, env=child_env)
        os.close(r_in)
        helper_pid = int(parent.stdout.readline())
        helper_start = proc_state(helper_pid)[1]

        def cleanup():
            parent.kill()
            parent.wait()
            kill_ours(helper_pid, helper_start)
            os.close(w_in)

        self.addCleanup(cleanup)
        time.sleep(0.5)  # let it arm and settle into its loop
        self.assertIn(proc_state(helper_pid)[0], ("S", "R"), "the helper should be running")
        parent.kill()  # the parent dies; the helper's stdin is still open
        parent.wait()
        self.assertTrue(wait_gone(helper_pid, 5), "a helper whose parent died must not live on")


class Helpers(unittest.TestCase):
    def test_sizes_are_written_like_the_kit_writes_them(self):
        f = bgm.fmt_bytes
        self.assertEqual([f(n) for n in (0, 1, 1023, 1024, 1536, 10 * 1024, 130 * 2**20, 2**30, 1.1 * 2**30, 9.96 * 2**20)],
                         ["0 B", "1 B", "1023 B", "1.0 KB", "1.5 KB", "10 KB", "130 MB", "1.0 GB", "1.1 GB", "10 MB"])
        self.assertEqual(f(1023.6 * 2**10), "1.0 MB")
        self.assertEqual(f(-5), "0 B")
        self.assertEqual(f(3 * 2**40), "3.0 TB")

    def test_the_module_is_stdlib_only_and_the_sampler_loads_it_like_its_other_backends(self):
        text = (LIB / "background.py").read_text()
        imported = set()
        for line in text.splitlines():
            line = line.strip()
            if line.startswith("import "):
                imported.update(x.strip().split(" ")[0].split(".")[0] for x in line[7:].split(","))
            elif line.startswith("from ") and " import " in line:
                imported.add(line.split()[1].split(".")[0])
        self.assertLessEqual(imported, set(sys.stdlib_module_names))
        self.assertNotIn("http", imported)  # http.client alone costs 3.5 MB of resident memory
        self.assertEqual(sm.BACKENDS["background"], "background.py")
        cfg = sm.Config(here=str(LIB))
        self.assertTrue(hasattr(sm.load_backend(cfg, "background"), "Background"))

    def test_the_launcher_imports_the_sampler_in_background_mode(self):
        path = ROOT / "home/.local/bin/desktop-background-apps"
        text = path.read_text()
        self.assertTrue(text.startswith("#!/usr/bin/python3 -I\n"))
        self.assertTrue(os.access(path, os.X_OK))
        self.assertIn("/home/xhr1s/.local/lib/goose-taskmanager/sampler.py", text)
        self.assertIn("['--background']+sys.argv[1:]", text)
        self.assertIn("exec_module", text)  # imported, so its bytecode is cached
        compile(text, str(path), "exec")

    def test_a_missing_module_is_a_clear_failure_not_a_crash(self):
        empty = tempfile.mkdtemp(prefix="bg-here-")
        self.addCleanup(shutil.rmtree, empty, True)
        res = subprocess.run([sys.executable, "-I", "-c",
                              "import importlib.util, sys\n"
                              "spec = importlib.util.spec_from_file_location('s', %r)\n"
                              "m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)\n"
                              "m.Config.__init__.__defaults__\n"
                              "orig = m.Config.__init__\n"
                              "m.Config.__init__ = lambda self, **kw: orig(self, here=%r, **kw)\n"
                              "sys.exit(m.main(['--background']))\n" % (str(LIB / "sampler.py"), empty)],
                             capture_output=True, text=True, timeout=30, stdin=subprocess.DEVNULL)
        self.assertEqual(res.returncode, 1)
        self.assertIn("background.py is missing", res.stderr)

    def test_the_kernel_ends_a_process_whose_parent_died(self):
        """PR_SET_PDEATHSIG alone, with no loop of its own to notice anything: a child that armed it dies of
        SIGTERM at once when its parent is killed."""
        child_code = (
            "import importlib.util, sys, time\n"
            "spec = importlib.util.spec_from_file_location('b', %r)\n"
            "m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)\n"
            "print(m.die_with_parent(), flush=True)\n"
            "time.sleep(60)\n" % str(LIB / "background.py"))
        parent_code = (
            "import subprocess, sys, time\n"
            "c = subprocess.Popen([sys.executable, '-I', '-c', %r], stdout=subprocess.PIPE, text=True)\n"
            "print(c.pid, c.stdout.readline().strip(), flush=True)\n"
            "time.sleep(60)\n" % child_code)
        parent = subprocess.Popen([sys.executable, "-I", "-c", parent_code], stdout=subprocess.PIPE, text=True)
        child_pid, armed = parent.stdout.readline().split()
        child_pid = int(child_pid)
        child_start = proc_state(child_pid)[1]
        self.assertEqual(armed, "True")

        def cleanup():
            parent.kill()
            parent.wait()
            kill_ours(child_pid, child_start)

        self.addCleanup(cleanup)
        parent.kill()
        parent.wait()
        self.assertTrue(wait_gone(child_pid, 1.5), "the child outlived its parent")


if __name__ == "__main__":
    unittest.main()
