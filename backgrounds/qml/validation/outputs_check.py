#!/usr/bin/env python3
"""End-to-end check of per-output wallpaper visibility, animation and frames.

Runs the production WallpaperController and WallpaperOutput (through
outputs_shell.qml) in a Sandbox: a private X server, a private session bus with
no service directories and a private runtime directory, against FakeHyprland
and a scripted runtime helper. Nothing reaches the desktop session: no Wayland
display, no real Hyprland socket, no session bus, no window on a real monitor.
The production shell.qml (a layer-shell PanelWindow per screen) cannot run on
X11, so that host is only compile-checked; everything it hosts runs here.

The scenario mirrors the live desktop: eDP-1 shows workspace 1 and HDMI-A-1
workspace 2 with the user's own configuration shape. It checks that

- at login, a window list that arrives before Hyprland's workspace reply (so
  Quickshell holds a placeholder workspace ID) still gives workspace 1 its own
  wallpaper,
- both outputs animate whichever monitor has focus,
- a fullscreen or maximized window, a window covering the whole output (a
  borderless game), an open special workspace showing one, a dark display, a
  locked session or battery power pauses exactly the outputs it should, and
  uncertain helper samples pause nothing,
- floating and tiled windows that leave the wallpaper in view never pause,
- a paused output generates no frames and no timer runs once every output is
  paused, and a resumed output continues from the frame it held,
- a Flow group keeps its shared clock while one member is hidden,
- a workspace Quickshell first meets through a window gets its own wallpaper,
- switching from a still to an ASCII scene draws one frame, with its inputs,
- an unplugged monitor waits and resumes when it returns,
- workspace 1's ASCII scene draws glyphs on eDP-1, and
- the runtime helper exits when the wallpaper is SIGKILLed.

Usage: outputs_check.py [OUT_DIR]   (renders and the Quickshell logs land there)
Exit status 0 when every check passes.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
QML = HERE.parent
BACKGROUNDS = QML.parent
REPO_STYLE = BACKGROUNDS.parent / "home/.local/lib/goose-style/GooseStyle.js"
sys.path.insert(0, str(HERE))
from fake_hyprland import FakeHyprland, client, monitor, workspace  # noqa: E402
from sandbox import Sandbox  # noqa: E402

PRODUCTION = ("WallpaperController.qml", "WallpaperOutput.qml", "WallpaperView.qml", "BackgroundPolicy.js",
              "AsciiScene.qml", "AsciiEngine.js", "GifScene.qml", "GradeEffect.qml", "RasterRipple.qml")
QML_PROBLEMS = ("TypeError", "ReferenceError", "Binding loop", "binding loop", "Cannot read property",
                "is not a type", "Unable to assign", "is not installed")


def descriptor(name, poster, animation):
    return {"name": name, "poster": poster, "animation": animation,
            "grade": {"shadow": "#000000", "midtone": "#808080", "highlight": "#FFFFFF", "exposure": 0.0,
                      "contrast": 1.0, "saturation": 1.0, "temperature": 0.0, "glow": 0.0},
            "interaction": {"level": "off", "input_mode": "passive", "cursor": "none", "click": "none",
                            "drag": "none", "radius": 120, "strength": 0.5, "decay_ms": 600}}


def live_shaped_config(posters: Path) -> dict:
    """The user's configuration shape on 2026-10-02 (workspace 1 Ember Drift,
    workspace 2 Plasma, Flow `current-flow` on 3 and 4), with fixture posters."""
    ember, aurora = str(posters / "goose-ember.svg"), str(posters / "dark-aurora.svg")
    return {
        "version": 3, "mode": "visible",
        "default": descriptor("GoOSe Ember", ember, {"kind": "none"}),
        "workspaces": {
            "1": descriptor("Ember Drift", ember, {"kind": "ascii-preset", "id": "ember-drift", "options": {
                "palette": "goose", "motion_rate": 1.0, "density": 0.5, "font_px": 20, "seed": 42,
                "grid": {"mode": "auto"}}, "frame_interval_ms": 100}),
            "2": descriptor("Plasma", aurora, {"kind": "ascii-preset", "id": "plasma", "options": {
                "palette": "goose", "motion_rate": 0.1, "density": 0.33, "font_px": 20, "seed": 42,
                "grid": {"mode": "auto"}, "pattern": "classic", "scale": 1.0, "complexity": 2,
                "distortion": 1.0, "contrast": 1.2, "charset": "dots"}, "frame_interval_ms": 200}),
        },
        "flows": {"current-flow": {
            "workspace_ids": [3, 4],
            "output_slots": {"3": {"connector": "HDMI-A-1"}, "4": {"connector": "eDP-1"}},
            "wallpaper": descriptor("Flow Field", ember, {"kind": "ascii-preset", "id": "flow-field", "options": {
                "palette": "goose", "density": 0.5, "font_px": 20, "seed": 42, "motion_rate": 1.0}})}},
        "paused_workspaces": [],
    }


def live_layout(hypr: FakeHyprland) -> None:
    """eDP-1 (1920x1080 at -6,360) on workspace 1, HDMI-A-1 (2560x1440 at -2566,0, a 62 px
    bar at the bottom) on workspace 2, floating windows on both: the live desktop."""
    hypr.monitors = [monitor("eDP-1", 0, -6, 360, 1920, 1080, (1, "1"), focused=True),
                     monitor("HDMI-A-1", 1, -2566, 0, 2560, 1440, (2, "2"), reserved=(0, 0, 0, 62))]
    hypr.workspaces = [workspace(1, "1", "eDP-1", 0), workspace(2, "2", "HDMI-A-1", 1),
                       workspace(3, "3", "HDMI-A-1", 1), workspace(4, "4", "eDP-1", 0),
                       workspace(5, "5", "eDP-1", 0)]
    hypr.clients = [client("0x56149c78fd20", 1, "1", 0), client("0x56149ce3d500", 1, "1", 0),
                    client("0x56149be01c80", 2, "2", 1), client("0x56149c859510", 2, "2", 1)]
    hypr.sync_workspaces()


class Check:
    def __init__(self):
        self.passed = 0
        self.failed = 0

    def __call__(self, condition: bool, name: str, detail: object = "") -> bool:
        if condition:
            self.passed += 1
            print("PASS", name, flush=True)
        else:
            self.failed += 1
            print("FAIL", name, json.dumps(detail, default=str)[:900] if detail != "" else "", flush=True)
        return condition


def stage(work: Path, fixture: Path) -> None:
    work.mkdir()
    fixture.mkdir()
    for name in PRODUCTION:
        shutil.copy2(QML / name, work / name)
    shutil.copy2(HERE / "outputs_shell.qml", work / "shell.qml")
    shutil.copy2(REPO_STYLE, work / "GooseStyle.js")
    (work / "shaders").mkdir()
    shutil.copy2(QML / "shaders/grade.frag.qsb", work / "shaders/grade.frag.qsb")
    posters = fixture / "posters"
    posters.mkdir(parents=True)
    for name in ("goose-ember.svg", "dark-aurora.svg"):
        shutil.copy2(BACKGROUNDS / "assets" / name, posters / name)
    config = json.dumps(live_shaped_config(posters), indent=2) + "\n"
    (fixture / "config.json").write_text(config)
    (fixture / "config.last-good.json").write_text(config)
    (fixture / "motion-mode").write_text("subtle\n")
    shutil.copy2(HERE / "fake_runtime.py", fixture / "fake_runtime.py")
    write_runtime(fixture, locked=False, displays={"eDP-1": True, "HDMI-A-1": True})


def write_config(fixture: Path, config: dict) -> None:
    temporary = fixture / ".config.json"
    temporary.write_text(json.dumps(config, indent=2) + "\n")
    os.replace(temporary, fixture / "config.json")


def write_runtime(fixture: Path, locked: bool, displays: dict, ac: bool = True, reason: str = "",
                  lock_source: str = "fixture") -> None:
    """A sample in the real helper's shape (background_runtime.py)."""
    state = {"ac": ac, "locked": locked, "monitors": displays, "lockSource": lock_source, "reason": reason}
    temporary = fixture / ".runtime.json"
    temporary.write_text(json.dumps(state))
    os.replace(temporary, fixture / "runtime.json")


def helpers_running(fixture: Path) -> list[int]:
    """PIDs of this user's processes whose command line names the fixture directory."""
    found = []
    needle = str(fixture).encode()
    for entry in Path("/proc").iterdir():
        if not entry.name.isdigit() or int(entry.name) == os.getpid():
            continue
        try:
            if entry.stat().st_uid == os.getuid() and needle in (entry / "cmdline").read_bytes():
                found.append(int(entry.name))
        except OSError:
            continue
    return found


class Shell:
    """One Quickshell running outputs_shell.qml in the sandbox, and ways to drive it."""

    def __init__(self, box: Sandbox, hypr: FakeHyprland, work: Path, fixture: Path, log_path: Path):
        self.box, self.hypr, self.fixture, self.log_path = box, hypr, fixture, log_path
        self.environ = box.environ(
            QT_QPA_PLATFORM="xcb", HYPRLAND_INSTANCE_SIGNATURE=hypr.signature, WALLPAPER_FIXTURE_DIR=str(fixture),
            QML_IMPORT_PATH=os.pathsep.join([str(BACKGROUNDS / "native"), str(BACKGROUNDS / "gif_native")]))
        self.log = log_path.open("w")
        self.process = box.spawn(["quickshell", "--no-color", "-p", str(work / "shell.qml")],
                                 env=self.environ, stdout=self.log, stderr=subprocess.STDOUT)

    def stop(self) -> None:
        if self.process in self.box.groups:
            self.box.kill(self.process)
        self.log.close()

    def problems(self) -> list[str]:
        text = self.log_path.read_text(errors="replace")
        return [line for line in text.splitlines() if any(word in line for word in QML_PROBLEMS)]

    def ipc(self, *args: str) -> str:
        result = subprocess.run(["quickshell", "ipc", "--pid", str(self.process.pid), "call", *args],
                                env=self.environ, capture_output=True, text=True, timeout=10)
        return result.stdout.strip()

    def status(self) -> dict:
        try:
            return json.loads(self.ipc("background", "status"))
        except ValueError:
            return {"outputs": []}

    def outputs(self) -> dict:
        return {item["monitor"]: item for item in self.status().get("outputs", [])}

    def wait_for(self, predicate, timeout: float = 6.0) -> dict:
        deadline = time.monotonic() + timeout
        state = self.outputs()
        while time.monotonic() < deadline:
            if state and predicate(state):
                return state
            time.sleep(0.15)
            state = self.outputs()
        return state

    def emit(self, *events: tuple) -> None:
        for name, data in events:
            self.hypr.emit(name, data)

    def subscribed(self) -> bool:
        for _ in range(150):
            if self.hypr.subscribers:
                return True
            time.sleep(0.05)
        return False

    def announce_monitors(self) -> None:
        # Quickshell tracks only the monitors something asks for. The live shell
        # asks with Hyprland.monitorFor(screen); this host has no such screens, so
        # the outputs arrive the way a hotplug announces them.
        for item in self.hypr.monitors:
            self.emit(("monitoraddedv2", f"{item['id']},{item['name']},{item['description']}"))


def animating(state: dict, name: str) -> bool:
    item = state.get(name) or {}
    return item.get("pauseReasons") == [] and item.get("active") is True


def renderer(item: dict) -> dict:
    return item.get("renderer") or {}


def frames(item: dict) -> tuple:
    return renderer(item).get("generatedFrames", -1), renderer(item).get("nativeBuiltFrames", -1)


def run(out: Path) -> int:
    out.mkdir(parents=True, exist_ok=True)
    check = Check()
    with Sandbox(x_server=True) as box:
        startup_race(box, check, out)
        main_scenario(box, check, out)
    print(f"OUTPUTS RESULT {check.passed} passed {check.failed} failed", flush=True)
    return 0 if check.failed == 0 else 1


def startup_race(box: Sandbox, check: Check, out: Path) -> None:
    """Login: Hyprland answers the window list at once but its workspace list late,
    and a window opens on workspace 1 meanwhile. Quickshell meets workspace "1" by
    name first and gives it the placeholder ID -1 until the workspaces reply."""
    work, fixture = box.root / "race-qml", box.root / "race-fixture"
    stage(work, fixture)
    hypr = FakeHyprland(box.runtime, signature="wallpaper-race", threaded=True)
    live_layout(hypr)
    hypr.delays = {"workspaces": 3.0}
    shell = Shell(box, hypr, work, fixture, out / "quickshell-startup-race.log")
    try:
        check(shell.subscribed(), "startup race: wallpaper subscribed to Hyprland events")
        shell.emit(("openwindow", "56149c78fd20,1,fake,Fake window"))
        shell.announce_monitors()
        placeholder, during = False, {}
        deadline = time.monotonic() + 2.5
        while time.monotonic() < deadline:
            try:
                native = json.loads(shell.ipc("fixture", "workspaces") or "[]")
            except ValueError:
                native = []
            if [-1, "1"] in native:
                placeholder = True
                during = shell.outputs().get("eDP-1", {})
                if during.get("key") == "workspace:1":
                    break
            time.sleep(0.1)
        if placeholder:
            check(during.get("key") == "workspace:1" and during.get("source") == "Ember Drift",
                  "while Quickshell holds placeholder workspace -1, eDP-1 shows workspace 1's own wallpaper",
                  during)
        else:
            print("NOTE startup race: Quickshell never held the placeholder ID this run", flush=True)
        hypr.delays = {}
        state = shell.wait_for(lambda s: s.get("eDP-1", {}).get("key") == "workspace:1"
                               and animating(s, "eDP-1") and animating(s, "HDMI-A-1"), 12)
        edp = state.get("eDP-1", {})
        check(edp.get("key") == "workspace:1" and edp.get("source") == "Ember Drift" and animating(state, "eDP-1"),
              "startup race: workspace 1 animates its own Ember Drift on eDP-1", edp)
        # The delayed workspaces reply (3 s) is still on its way; it repairs the ID.
        deadline = time.monotonic() + 8
        native = []
        while time.monotonic() < deadline:
            native = json.loads(shell.ipc("fixture", "workspaces") or "[]")
            if [1, "1"] in native and not any(item[0] == -1 for item in native):
                break
            time.sleep(0.2)
        check([1, "1"] in native and not any(item[0] == -1 for item in native),
              "startup race: Hyprland's workspaces reply repairs the placeholder ID", native)
        state = shell.outputs()
        check(state.get("eDP-1", {}).get("key") == "workspace:1" and animating(state, "eDP-1"),
              "startup race: eDP-1 keeps workspace 1's wallpaper once the ID is repaired", state.get("eDP-1"))
    finally:
        shell.stop()
        hypr.close()
    check(not shell.problems(), "startup race: no QML errors or binding loops", shell.problems()[:8])


def main_scenario(box: Sandbox, check: Check, out: Path) -> None:
    work, fixture = box.root / "qml", box.root / "fixture"
    stage(work, fixture)
    hypr = FakeHyprland(box.runtime)
    live_layout(hypr)
    shell = Shell(box, hypr, work, fixture, out / "quickshell.log")
    try:
        scenario(check, shell, fixture, out)
        # Quickshell does not stop its children when SIGKILLed (a crash, a kill by
        # pid, an older launcher's --replace): the runtime helper must not outlive it
        # even when nothing collects it.
        check(len(helpers_running(fixture)) == 1, "one runtime helper runs beside the wallpaper",
              helpers_running(fixture))
        os.kill(shell.process.pid, signal.SIGKILL)
        shell.process.wait()
        deadline = time.monotonic() + 3
        while helpers_running(fixture) and time.monotonic() < deadline:
            time.sleep(0.1)
        check(not helpers_running(fixture), "the runtime helper exits when the wallpaper is SIGKILLed",
              helpers_running(fixture))
    finally:
        shell.stop()
        hypr.close()
    check(not shell.problems(), "no QML errors or binding loops in the run", shell.problems()[:8])


def scenario(check: Check, shell: Shell, fixture: Path, out: Path) -> None:
    hypr = shell.hypr
    ipc, outputs, status, wait_for, emit = shell.ipc, shell.outputs, shell.status, shell.wait_for, shell.emit

    def focus(name: str) -> None:
        for item in hypr.monitors:
            item["focused"] = item["name"] == name
        active = hypr.monitor(name)["activeWorkspace"]
        emit(("focusedmon", f"{name},{active['name']}"), ("focusedmonv2", f"{name},{active['id']}"))

    def switch(name: str, workspace_id: int) -> None:
        focus(name)
        hypr.monitor(name)["activeWorkspace"] = {"id": workspace_id, "name": str(workspace_id)}
        emit(("workspace", str(workspace_id)), ("workspacev2", f"{workspace_id},{workspace_id}"))

    def set_mode(address: str, mode: int) -> None:
        window = hypr.client(address)
        window["fullscreen"] = mode
        window["fullscreenClient"] = mode
        hypr.sync_workspaces()
        emit(("fullscreen", "1" if mode else "0"))

    def advancing(name: str, seconds: float = 1.2) -> tuple:
        before = outputs().get(name, {})
        time.sleep(seconds)
        after = outputs().get(name, {})
        return before, after

    def settle(name: str, scene: str) -> dict:
        """Wait until the output's native grid has drawn a frame of `scene`."""
        start = renderer(outputs().get(name, {})).get("nativeBuiltFrames", 0)
        return wait_for(lambda s: renderer(s.get(name, {})).get("scene") == scene
                        and renderer(s.get(name, {})).get("nativeBuiltFrames", 0) >= start + 2)

    def grab(name: str, path: Path) -> bool:
        if path.exists():
            path.unlink()
        ipc("fixture", "grab", name, str(path))
        for _ in range(60):
            if path.exists() and path.stat().st_size > 0:
                time.sleep(0.1)
                return True
            time.sleep(0.1)
        return False

    def reasons(state: dict, name: str) -> list:
        return state.get(name, {}).get("pauseReasons", [])

    check(shell.subscribed(), "wallpaper subscribed to Hyprland events")
    shell.announce_monitors()

    state = wait_for(lambda s: animating(s, "eDP-1") and animating(s, "HDMI-A-1"), 12)
    check(animating(state, "eDP-1") and animating(state, "HDMI-A-1"),
          "both visible outputs animate at start (eDP-1 focused)", state)
    edp = state.get("eDP-1", {})
    check(edp.get("source") == "Ember Drift" and edp.get("key") == "workspace:1"
          and edp.get("grid", {}).get("sourceLoaded") is True,
          "workspace 1 resolves to its own Ember Drift wallpaper on eDP-1", edp)
    state = wait_for(lambda s: renderer(s.get("eDP-1", {})).get("drawnCells", 0) > 200)
    check(renderer(state.get("eDP-1", {})).get("drawnCells", 0) > 200,
          "workspace 1 draws ASCII glyphs on eDP-1", state.get("eDP-1"))
    whole = status()
    check(whole.get("idle") is False and whole.get("idleTimeoutSeconds") == 600,
          "the idle hold is armed at ten minutes and not idle", {k: whole.get(k) for k in ("idle", "idleTimeoutSeconds")})
    # Grab once both scenes have advanced past their first frames.
    wait_for(lambda s: all(s.get(name, {}).get("sceneTimeMs", 0) >= 400 for name in ("eDP-1", "HDMI-A-1")))
    settle("eDP-1", "ember-drift")
    settle("HDMI-A-1", "plasma")
    scenes = json.loads(ipc("fixture", "scenes", "eDP-1") or "[]")
    check(len(scenes) == 1 and scenes[0].get("scene") == "ember-drift" and scenes[0].get("live") is True,
          "eDP-1 holds exactly one live Ember Drift scene", scenes)
    edp = outputs().get("eDP-1", {})
    check(renderer(edp).get("scene") == "ember-drift",
          "the frame on eDP-1 is Ember Drift's own, not a default scene", edp.get("renderer"))
    if grab("eDP-1", out / "workspace-1-eDP-1.png"):
        check(True, "workspace 1 render saved")
    grab("HDMI-A-1", out / "workspace-2-HDMI-A-1.png")

    # Focus moves to the other monitor: nothing pauses.
    focus("HDMI-A-1")
    time.sleep(0.4)
    before, after = advancing("eDP-1")
    check(after.get("pauseReasons") == []
          and after.get("sceneTimeMs", 0) > before.get("sceneTimeMs", 0)
          and frames(after)[0] > frames(before)[0],
          "eDP-1 keeps animating after focus moves to HDMI-A-1", {"before": before, "after": after})
    focus("eDP-1")
    before, after = advancing("HDMI-A-1")
    check(after.get("pauseReasons") == [] and after.get("sceneTimeMs", 0) > before.get("sceneTimeMs", 0),
          "HDMI-A-1 keeps animating while eDP-1 has focus", {"before": before, "after": after})

    # A fullscreen window hides eDP-1's wallpaper: it pauses and makes no frames.
    set_mode("0x56149c78fd20", 2)
    state = wait_for(lambda s: "fullscreen" in reasons(s, "eDP-1"))
    check("fullscreen" in reasons(state, "eDP-1") and animating(state, "HDMI-A-1"),
          "a fullscreen window pauses only the output it covers", state)
    held = state.get("eDP-1", {})
    time.sleep(1.2)
    later = outputs().get("eDP-1", {})
    check(later.get("sceneTimeMs") == held.get("sceneTimeMs") and frames(later) == frames(held),
          "the covered output generates no frames while paused",
          {"held": [held.get("sceneTimeMs"), frames(held)], "later": [later.get("sceneTimeMs"), frames(later)]})
    set_mode("0x56149c78fd20", 0)
    wait_for(lambda s: reasons(s, "eDP-1") == [])
    time.sleep(0.25)
    resumed = outputs().get("eDP-1", {})
    check(resumed.get("pauseReasons") == []
          and held.get("sceneTimeMs", 0) < resumed.get("sceneTimeMs", 0) <= held.get("sceneTimeMs", 0) + 800,
          "leaving fullscreen resumes from the held frame without catching up wall time",
          {"held": held.get("sceneTimeMs"), "resumed": resumed.get("sceneTimeMs")})

    # Maximize (Hyprland mode 1) on HDMI-A-1.
    set_mode("0x56149be01c80", 1)
    state = wait_for(lambda s: "maximized" in reasons(s, "HDMI-A-1"))
    check("maximized" in reasons(state, "HDMI-A-1") and animating(state, "eDP-1"),
          "a maximized window pauses only the output it covers", state)
    set_mode("0x56149be01c80", 0)
    state = wait_for(lambda s: animating(s, "HDMI-A-1"))
    check(animating(state, "HDMI-A-1"), "un-maximizing resumes HDMI-A-1", state.get("HDMI-A-1"))

    # A borderless game: a window as large as eDP-1 that is neither fullscreen nor
    # maximized for Hyprland. It opens at full size (openwindow refreshes).
    game = client("0x56149cbeef00", 1, "1", 0, at=(-6, 360), size=(1920, 1080))
    hypr.clients.append(game)
    hypr.sync_workspaces()
    emit(("openwindow", "56149cbeef00,1,steam_app_1,Game"), ("activewindowv2", "56149cbeef00"))
    state = wait_for(lambda s: "covered" in reasons(s, "eDP-1"))
    check(reasons(state, "eDP-1") == ["covered"] and animating(state, "HDMI-A-1"),
          "a window covering all of eDP-1 (fullscreen 0) pauses only eDP-1", state)
    held = state.get("eDP-1", {})
    time.sleep(1.0)
    later = outputs().get("eDP-1", {})
    check(frames(later) == frames(held), "the covered output generates no frames",
          {"held": frames(held), "later": frames(later)})
    # The game shrinks to a window that leaves the wallpaper in view; Hyprland has no
    # resize event, so the next focus change catches it.
    game["size"] = [1280, 720]
    emit(("activewindowv2", "56149ce3d500"))
    state = wait_for(lambda s: animating(s, "eDP-1"))
    check(animating(state, "eDP-1"), "a smaller window seen at the next focus change resumes eDP-1",
          state.get("eDP-1"))
    hypr.clients.remove(game)
    hypr.sync_workspaces()
    emit(("closewindow", "56149cbeef00"))
    # A floating window filling HDMI-A-1 above its 62 px bar covers what windows can.
    window = hypr.client("0x56149c859510")
    window["at"], window["size"] = [-2566, 0], [2560, 1378]
    emit(("activewindowv2", "56149c859510"))
    state = wait_for(lambda s: "covered" in reasons(s, "HDMI-A-1"))
    check(reasons(state, "HDMI-A-1") == ["covered"] and animating(state, "eDP-1"),
          "a floating window filling HDMI-A-1's work area pauses HDMI-A-1", state)
    window["at"], window["size"] = [-2552, 14], [2532, 1350]
    emit(("activewindowv2", "56149c859510"))
    state = wait_for(lambda s: animating(s, "HDMI-A-1"))
    check(animating(state, "HDMI-A-1"), "a window inside the 14 px gaps keeps HDMI-A-1 animating",
          state.get("HDMI-A-1"))

    # A floating window covering most of the screen, and a tiled one, keep motion.
    window = hypr.client("0x56149ce3d500")
    window["floating"] = False
    window["at"], window["size"] = [8, 374], [1892, 1052]
    emit(("changefloatingmode", "56149ce3d500,1"))
    time.sleep(0.8)
    state = outputs()
    check(animating(state, "eDP-1"), "a tiled window that leaves gaps keeps eDP-1 animating", state.get("eDP-1"))

    # A special workspace with a maximized window, opened over eDP-1.
    hypr.workspaces.append(workspace(-98, "special:magic", "eDP-1", 0))
    hypr.clients.append(client("0x56149cfeed00", -98, "special:magic", 0, fullscreen=1))
    hypr.sync_workspaces()
    emit(("openwindow", "56149cfeed00,special:magic,fake,Scratch"))
    time.sleep(0.4)
    check(animating(outputs(), "eDP-1"), "a closed special workspace does not pause eDP-1")
    hypr.monitor("eDP-1")["specialWorkspace"] = {"id": -98, "name": "special:magic"}
    emit(("activespecial", "special:magic,eDP-1"), ("activespecialv2", "-98,special:magic,eDP-1"))
    state = wait_for(lambda s: "maximized" in reasons(s, "eDP-1"))
    check("maximized" in reasons(state, "eDP-1") and animating(state, "HDMI-A-1"),
          "an open special workspace with a maximized window pauses its output", state)
    hypr.monitor("eDP-1")["specialWorkspace"] = {"id": 0, "name": ""}
    emit(("activespecial", ",eDP-1"), ("activespecialv2", ",,eDP-1"))
    state = wait_for(lambda s: animating(s, "eDP-1"))
    check(animating(state, "eDP-1"), "closing the special workspace resumes eDP-1", state.get("eDP-1"))

    # A dark display and a locked session come from the runtime helper.
    write_runtime(fixture, locked=False, displays={"eDP-1": False, "HDMI-A-1": True})
    state = wait_for(lambda s: "display-off" in reasons(s, "eDP-1"))
    check("display-off" in reasons(state, "eDP-1") and animating(state, "HDMI-A-1"),
          "a display that is off pauses only that output", state)
    write_runtime(fixture, locked=True, displays={"eDP-1": True, "HDMI-A-1": True})
    state = wait_for(lambda s: all("locked" in reasons(s, name) for name in ("eDP-1", "HDMI-A-1")))
    check(all("locked" in reasons(state, name) for name in ("eDP-1", "HDMI-A-1")),
          "a locked session pauses every output", state)
    time.sleep(0.6)
    whole = status()
    check(whole.get("sceneTimerRunning") is False and all(item.get("frameSchedule", {}).get("nextDueInMs") is None
                                                          for item in whole.get("outputs", [])),
          "no scene timer runs while every output is paused",
          {"timer": whole.get("sceneTimerRunning"),
           "schedules": [item.get("frameSchedule") for item in whole.get("outputs", [])]})
    paused = outputs()
    time.sleep(1.0)
    still = outputs()
    check(all(frames(paused.get(name, {})) == frames(still.get(name, {})) for name in ("eDP-1", "HDMI-A-1")),
          "no output generates frames while the session is locked",
          {name: [frames(paused.get(name, {})), frames(still.get(name, {}))] for name in ("eDP-1", "HDMI-A-1")})
    write_runtime(fixture, locked=False, displays={"eDP-1": True, "HDMI-A-1": True})
    state = wait_for(lambda s: animating(s, "eDP-1") and animating(s, "HDMI-A-1"))
    check(animating(state, "eDP-1") and animating(state, "HDMI-A-1"), "unlocking resumes both outputs", state)

    # Battery power holds every output; the helper keeps running to see the charger.
    write_runtime(fixture, locked=False, displays={"eDP-1": True, "HDMI-A-1": True}, ac=False,
                  reason="battery-discharging")
    state = wait_for(lambda s: all("on-battery" in reasons(s, name) for name in ("eDP-1", "HDMI-A-1")))
    whole = status()
    check(all(reasons(state, name) == ["on-battery"] for name in ("eDP-1", "HDMI-A-1"))
          and whole.get("runtimeRunning") is True and whole.get("sceneTimerRunning") is False,
          "battery power holds both outputs and keeps the helper running",
          {"state": {name: reasons(state, name) for name in state}, "runtime": whole.get("runtimeRunning")})
    write_runtime(fixture, locked=False, displays={"eDP-1": True, "HDMI-A-1": True})
    state = wait_for(lambda s: animating(s, "eDP-1") and animating(s, "HDMI-A-1"))
    check(animating(state, "eDP-1") and animating(state, "HDMI-A-1"), "plugging the charger in resumes both",
          state)
    # Samples that establish nothing pause nothing.
    for name, sample in (("unknown power", {"ac": False, "reason": "power-unknown"}),
                         ("an undetermined lock", {"locked": True, "lock_source": "unknown",
                                                   "reason": "lock-state-unavailable"}),
                         ("a failed compositor query", {"locked": True, "lock_source": "unknown",
                                                        "displays": {"eDP-1": False, "HDMI-A-1": False},
                                                        "reason": "compositor-unavailable"})):
        arguments = {"locked": False, "displays": {"eDP-1": True, "HDMI-A-1": True}}
        arguments.update(sample)
        write_runtime(fixture, **arguments)
        time.sleep(0.6)
        state = outputs()
        check(animating(state, "eDP-1") and animating(state, "HDMI-A-1"),
              f"a helper sample with {name} pauses nothing",
              {output: reasons(state, output) for output in state})
    write_runtime(fixture, locked=False, displays={"eDP-1": True, "HDMI-A-1": True})

    # Flow: eDP-1 shows workspace 4 and HDMI-A-1 workspace 3, one shared scene.
    switch("eDP-1", 4)
    switch("HDMI-A-1", 3)
    state = wait_for(lambda s: all(s.get(name, {}).get("flow") == "current-flow" and animating(s, name)
                                   for name in ("eDP-1", "HDMI-A-1")))
    check(all(state.get(name, {}).get("flow") == "current-flow" and animating(state, name)
              for name in ("eDP-1", "HDMI-A-1")), "both Flow members animate one shared scene", state)
    state = settle("eDP-1", "flow-field")
    check(renderer(state.get("eDP-1", {})).get("scene") == "flow-field",
          "eDP-1 redraws its crop of the Flow scene after the workspace switch", state.get("eDP-1"))
    settle("HDMI-A-1", "flow-field")
    grab("eDP-1", out / "flow-eDP-1.png")
    grab("HDMI-A-1", out / "flow-HDMI-A-1.png")
    hypr.clients.append(client("0x56149cabcd00", 3, "3", 1, fullscreen=2))
    hypr.sync_workspaces()
    emit(("openwindow", "56149cabcd00,3,fake,Game"), ("fullscreen", "1"))
    state = wait_for(lambda s: "fullscreen" in reasons(s, "HDMI-A-1"))
    hidden = state.get("HDMI-A-1", {})
    check("fullscreen" in hidden.get("pauseReasons", []) and animating(state, "eDP-1"),
          "a hidden Flow member pauses while the visible member keeps the shared clock", state)
    time.sleep(1.0)
    state = outputs()
    check(frames(state.get("HDMI-A-1", {})) == frames(hidden)
          and state.get("eDP-1", {}).get("sceneTimeMs", 0) > hidden.get("sceneTimeMs", 0),
          "the hidden Flow member generates no frames while the shared clock advances",
          {"hidden": [frames(hidden), hidden.get("sceneTimeMs")],
           "later": [frames(state.get("HDMI-A-1", {})), state.get("eDP-1", {}).get("sceneTimeMs")]})
    hypr.clients = [item for item in hypr.clients if item["address"] != "0x56149cabcd00"]
    hypr.sync_workspaces()
    emit(("closewindow", "56149cabcd00"), ("fullscreen", "0"))
    state = wait_for(lambda s: animating(s, "HDMI-A-1"))
    check(animating(state, "HDMI-A-1"), "the Flow member resumes when the fullscreen window closes",
          state.get("HDMI-A-1"))

    # Back to the regular workspaces.
    switch("HDMI-A-1", 2)
    switch("eDP-1", 1)
    state = wait_for(lambda s: s.get("eDP-1", {}).get("key") == "workspace:1" and animating(s, "eDP-1"))
    check(state.get("eDP-1", {}).get("key") == "workspace:1" and animating(state, "eDP-1"),
          "returning to workspace 1 shows and animates its wallpaper", state.get("eDP-1"))
    # Settings writes a new scene for workspace 1 while its motion is paused by
    # the user: the held output must show the new scene at once, still paused.
    config = json.loads((fixture / "config.json").read_text())
    config["paused_workspaces"] = [1]
    write_config(fixture, config)
    state = wait_for(lambda s: "workspace-animation-paused" in reasons(s, "eDP-1"))
    check("workspace-animation-paused" in reasons(state, "eDP-1"),
          "the per-workspace motion switch holds workspace 1", state.get("eDP-1"))
    ember = config["workspaces"]["1"]
    config["workspaces"]["1"] = dict(ember, name="Character Rain", animation={
        "kind": "ascii-preset", "id": "character-rain", "options": {
            "palette": "goose", "motion_rate": 1.0, "density": 0.5, "font_px": 20, "seed": 42,
            "grid": {"mode": "auto"}}})
    write_config(fixture, config)
    state = settle("eDP-1", "character-rain")
    changed = state.get("eDP-1", {})
    check(changed.get("source") == "Character Rain" and renderer(changed).get("scene") == "character-rain"
          and changed.get("pauseReasons") == ["workspace-animation-paused"],
          "a scene saved for a held workspace shows at once", changed)
    if grab("eDP-1", out / "workspace-1-held-new-scene.png"):
        check(True, "held new-scene render saved")
    # Still (workspace 5, the default) -> ASCII (held workspace 1): the new scene
    # draws exactly one frame, with its real time and canvas, never defaults first.
    config["workspaces"]["1"] = ember
    write_config(fixture, config)
    settle("eDP-1", "ember-drift")
    switch("eDP-1", 5)
    state = wait_for(lambda s: s.get("eDP-1", {}).get("key") == "default:5"
                     and s.get("eDP-1", {}).get("renderer") is None)
    check(state.get("eDP-1", {}).get("key") == "default:5" and state.get("eDP-1", {}).get("kind") == "none",
          "workspace 5 shows the default still", state.get("eDP-1"))
    switch("eDP-1", 1)
    state = wait_for(lambda s: renderer(s.get("eDP-1", {})).get("generatedFrames", 0) >= 1)
    time.sleep(0.5)
    edp = outputs().get("eDP-1", {})
    drawn = renderer(edp)
    check(edp.get("key") == "workspace:1" and drawn.get("scene") == "ember-drift"
          and drawn.get("generatedFrames") == 1
          and drawn.get("frameTimeMs") == edp.get("sceneTimeMs") and edp.get("sceneTimeMs", 0) > 0
          and drawn.get("canvas") == [-6, 360, 1920, 1080],
          "a still-to-ASCII switch draws one frame with the scene's time and canvas", edp)
    config["paused_workspaces"] = []
    write_config(fixture, config)
    state = wait_for(lambda s: animating(s, "eDP-1"))
    check(animating(state, "eDP-1"), "releasing the motion switch resumes workspace 1", state.get("eDP-1"))

    # A workspace Quickshell first meets through a window (placeholder ID) still
    # finds its own wallpaper once eDP-1 switches to it.
    config["workspaces"]["7"] = dict(ember, name="Starfield", animation={
        "kind": "ascii-preset", "id": "starfield", "options": {
            "palette": "goose", "motion_rate": 1.0, "density": 0.2, "font_px": 20, "seed": 42,
            "grid": {"mode": "auto"}}})
    write_config(fixture, config)
    time.sleep(0.4)
    hypr.clients.append(client("0x56149c770700", 7, "7", 0))
    emit(("openwindow", "56149c770700,7,fake,Fresh"))
    hypr.workspaces.append(workspace(7, "7", "eDP-1", 0))
    hypr.sync_workspaces()
    switch("eDP-1", 7)
    state = wait_for(lambda s: s.get("eDP-1", {}).get("key") == "workspace:7" and animating(s, "eDP-1"))
    check(state.get("eDP-1", {}).get("key") == "workspace:7" and state.get("eDP-1", {}).get("source") == "Starfield"
          and animating(state, "eDP-1"),
          "a workspace first met through a window shows its own wallpaper", state.get("eDP-1"))
    switch("eDP-1", 1)
    wait_for(lambda s: s.get("eDP-1", {}).get("key") == "workspace:1" and animating(s, "eDP-1"))

    # HDMI-A-1 is unplugged: it waits, eDP-1 carries on; plugged back, it resumes.
    external = hypr.monitor("HDMI-A-1")
    hypr.monitors.remove(external)
    emit(("monitorremoved", "HDMI-A-1"), ("monitorremovedv2", "1,HDMI-A-1,Fake HDMI-A-1"))
    state = wait_for(lambda s: "workspace-unknown" in reasons(s, "HDMI-A-1"))
    check("workspace-unknown" in reasons(state, "HDMI-A-1") and animating(state, "eDP-1"),
          "an unplugged monitor's output waits while eDP-1 keeps animating", state)
    hypr.monitors.append(external)
    emit(("monitoradded", "HDMI-A-1"), ("monitoraddedv2", "1,HDMI-A-1,Fake HDMI-A-1"))
    state = wait_for(lambda s: animating(s, "HDMI-A-1") and s.get("HDMI-A-1", {}).get("key") == "workspace:2")
    check(animating(state, "HDMI-A-1") and state.get("HDMI-A-1", {}).get("key") == "workspace:2",
          "plugged back in, HDMI-A-1 resumes workspace 2's wallpaper", state.get("HDMI-A-1"))

    events = hypr.requests.count("clients")
    check(events > 0, "window snapshots are refreshed after events", events)
    time.sleep(1.0)  # let the settle refresh after the last event finish
    idle_before = hypr.requests.count("clients")
    time.sleep(2.0)
    check(hypr.requests.count("clients") == idle_before,
          "no Hyprland polling without events", hypr.requests.count("clients") - idle_before)


if __name__ == "__main__":
    target = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(tempfile.mkdtemp(prefix="wallpaper-outputs-"))
    raise SystemExit(run(target))
