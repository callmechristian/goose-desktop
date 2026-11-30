#!/usr/bin/env python3
"""Offscreen screenshots of the Backgrounds picker (PickerView) in its states.

Each state is a uishot fixture: PickerView in an ApplicationWindow with synthetic
data (fixture-config.json, two monitors), nothing shown on a real monitor and no
CLI run. Native plugins load from the repo's installed copy (QML_IMPORT_PATH).

    render.py --out DIR [--gpu] [--strict] [STATE ...]     (no STATE: all of them)
    render.py --list

--gpu renders through OpenGL under a private Xvfb (uishot's), which the ASCII
scenes (a native scene-graph node) and the rounded preview masks need; the
software path shows layout only. Every run's log is saved beside its image, and
any " WARN" line is reported.
"""
import argparse
import json
import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
PICKER = HERE.parent
REPO = PICKER.parent.parent
UISHOT_DIR = Path.home() / "goose-agent-rebuild/validation"
NATIVE = REPO / "home/.config/xhr1s-backgrounds/native"
ASSETS = PICKER.parent / "assets"

MONITORS = [
    {"name": "HDMI-A-1", "model": "DELL S2817Q", "x": -2566, "y": 0, "width": 2560, "height": 1440, "workspace": 2, "focused": True},
    {"name": "eDP-1", "model": "", "x": -6, "y": 360, "width": 1920, "height": 1080, "workspace": 1, "focused": False},
]
WORKSPACES = [{"id": 1, "name": "1", "monitor": "eDP-1"}, {"id": 2, "name": "2", "monitor": "HDMI-A-1"}]

# name -> settings: size, target, setup (JS run once layouts settle), config (False: none)
STATES = {
    "gallery": {},
    "workspace-1": {"setup": 'view.setDraft(Model.chooseSource(view.draft, view.shown, {source: "preset", preset: "plasma"}))'},
    "scene": {"setup": 'view.tab = "adjust"'},
    "scene-plasma": {"target": "workspace:2", "setup": 'view.tab = "adjust"'},
    "color": {"setup": 'view.tab = "color"; view.edit("grade.exposure", 0.4); view.edit("grade.midtone", "#8A7F70")'},
    "interaction": {"setup": 'view.tab = "interaction"; view.edit("interaction.level", "playful"); '
                             'view.edit("interaction.input_mode", "desktop"); view.edit("interaction.click", "ripple"); '
                             'view.edit("interaction.cursor", "attract")'},
    "object": {"setup": 'view.setDraft(Model.chooseSource(view.draft, view.shown, {source: "model", model: "torus"})); view.tab = "adjust"'},
    "still": {"target": "default"},
    "flow-member": {"target": "workspace:3"},
    # Workspace 3 takes the default still: Apply asks before it ends its two-workspace group.
    "end-group": {"target": "workspace:3",
                  "setup": 'view.setDraft(Model.chooseSource(view.draft, view.shown, {source: "still", still: "ember"})); '
                           'view.apply()'},
    "reset-member": {"target": "workspace:3", "setup": 'find(view, "resetDialog").ask(view.target)'},
    "flow-group": {"target": "flow:current-flow", "setup": 'view.tab = "adjust"'},
    # A paused workspace says so in the sidebar; its stage keeps the switch.
    "paused": {"target": "workspace:2", "patch": {"paused_workspaces": [2]}},
    # A GIF holds still with Motion = Never: the switch and the notice follow the saved wallpaper.
    "gif-held": {"target": "workspace:2", "patch": lambda config: config.update(mode="off") or config["workspaces"]["2"].update(
        name="animated-source", animation={"kind": "gif", "path": str(PICKER.parent / "installed-check/animated-source.gif")})},
    "motion": {"target": "motion"},
    "invalid": {"setup": 'view.tab = "adjust"; view.edit("options.seed", "12ab")'},
    "apply-error": {"setup": 'view.edit("options.palette", "cyan"); view.applyError = "Custom ASCII grid must be 16–340 columns, 8–130 rows, and at most 20000 cells."'},
    "applying": {"setup": 'view.edit("options.palette", "cyan"); view.busy = true; view.busyKind = "apply"'},
    "applied": {"setup": 'view.doneText = "Applied to workspace 1"'},
    "error": {"config": False, "loadError": "backgroundctl: Background settings are not valid JSON."},
    "loading": {"config": False, "setup": 'view.slowLoad = true'},
    "discard": {"setup": 'view.edit("options.palette", "cyan"); view.selectTarget("workspace:2")'},
    "flow-dialog": {"setup": 'find(view, "flowDialog").open()'},
    # Workspace 1 on the laptop screen has its own wallpaper: the group would hide it.
    "flow-dialog-own": {"setup": 'const d = find(view, "flowDialog"); d.open(); d.setSlot(1, "workspace", 1)'},
    "add-workspace": {"setup": 'find(view, "addWorkspaceDialog").open()'},
    "narrow": {"size": (420, 760)},
    "narrow-scene": {"size": (420, 760), "setup": 'view.tab = "adjust"'},
    "narrow-motion": {"size": (420, 760), "target": "motion"},
    "narrow-add": {"size": (420, 760), "setup": 'find(view, "addMenuButton").clicked()'},
    "medium": {"size": (720, 640), "setup": 'view.tab = "color"'},
    "w560": {"size": (560, 760), "setup": 'view.tab = "adjust"'},
    "scaled": {"size": (1250, 950), "setup": 'GooseMetrics.scale = 1.25; view.tab = "adjust"'},
    "scaled-narrow": {"size": (525, 950), "setup": 'GooseMetrics.scale = 1.25'},
    "focus": {"setup": 'find(view, "card-preset:ember-drift").forceActiveFocus(Qt.TabFocusReason); '
                       'find(view, "card-preset:plasma").previewState = "hover"'},
}

FIXTURE = r'''
import QtQuick
import QtQuick.Controls
import "style"
import "PickerModel.js" as Model
ApplicationWindow {
    id: win
    visible: true
    width: WIDTH
    height: HEIGHT
    color: Theme.bg
    font.family: Theme.font
    font.pixelSize: Theme.fontBody
    function find(o, name, depth) {
        depth = depth || 0
        if (!o || depth > 40) return null
        if (o.objectName === name) return o
        let d = []
        try { d = o.data || [] } catch (e) { return null }
        for (let i = 0; i < d.length; ++i) {
            const r = find(d[i], name, depth + 1)
            if (r) return r
        }
        return null
    }
    PickerView {
        id: view
        anchors.fill: parent
        focus: true
        config: CONFIG
        loadError: LOAD_ERROR
        monitors: MONITORS
        workspaces: WORKSPACES
        focusedWorkspace: 2
        assetsDir: ASSETS
        initialTarget: TARGET
    }
    Timer { interval: 700; running: true; onTriggered: { SETUP } }
    QtObject { id: noLayers }
    ShotHelper {
        target: win.contentItem.parent ? (win.contentItem.parent.parent || win.contentItem.parent) : win.contentItem
        scanRoot: noLayers
        dest: DEST
        delay: DELAY
    }
}
'''


def patched(config, patch):
    """The fixture config with `patch` merged in (objects by key, everything else replaced)."""
    for key, value in patch.items():
        if isinstance(value, dict) and isinstance(config.get(key), dict):
            patched(config[key], value)
        else:
            config[key] = value
    return config


def fixture(state):
    settings = STATES[state]
    width, height = settings.get("size", (1000, 760))
    config = settings.get("config", None)
    if config is None:
        config = json.loads((HERE / "fixture-config.json").read_text())
        patch = settings.get("patch", {})
        if callable(patch):
            patch(config)
        else:
            patched(config, patch)
    return (FIXTURE.replace("WIDTH", str(width)).replace("HEIGHT", str(height))
            .replace("CONFIG", json.dumps(config) if config else "null")
            .replace("LOAD_ERROR", json.dumps(settings.get("loadError", "")))
            .replace("MONITORS", json.dumps(MONITORS)).replace("WORKSPACES", json.dumps(WORKSPACES))
            .replace("ASSETS", json.dumps(str(ASSETS))).replace("TARGET", json.dumps(settings.get("target", "workspace:1")))
            .replace("SETUP", settings.get("setup", "")).replace("DELAY", str(settings.get("delay", 2600))))


# Lines that are about the harness, not the QML.
ENVIRONMENT = ("HYPRLAND_INSTANCE_SIGNATURE", "Failed to register with host portal", "qt.qpa.services")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", default=str(HERE / "previews"))
    parser.add_argument("--gpu", action="store_true")
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("--style", default=str(REPO / "home/.local/lib/goose-style"))
    parser.add_argument("--list", action="store_true")
    parser.add_argument("states", nargs="*")
    args = parser.parse_args()
    if args.list:
        print(" ".join(STATES))
        return 0
    os.environ["QML_IMPORT_PATH"] = str(NATIVE)
    os.environ["NO_AT_BRIDGE"] = "1"
    os.environ.pop("QT_QPA_PLATFORMTHEME", None)
    if not args.gpu:
        os.environ.pop("DISPLAY", None)
    sys.path.insert(0, str(UISHOT_DIR))
    import uishot  # noqa: E402  (its own private runtime directory per Quickshell run)
    uishot.GPU = args.gpu
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    failed = []
    for state in args.states or list(STATES):
        if state not in STATES:
            print("unknown state", state)
            failed.append(state)
            continue
        dest = out / f"picker-{state}{'-gpu' if args.gpu else ''}.png"
        good, logs = uishot.shoot(PICKER, fixture(state), dest, args.style, uishot.REPO_MOTION, timeout=90, strict=args.strict)
        (out / (dest.stem + ".log")).write_text(logs)
        warnings = [line.strip() for line in logs.splitlines()
                    if " WARN" in line and not any(token in line for token in ENVIRONMENT)]
        for line in warnings[:8]:
            print("     WARN " + line[:300])
        if not good or (args.strict and warnings):
            failed.append(state)
    print("failed:", " ".join(failed) if failed else "none")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
