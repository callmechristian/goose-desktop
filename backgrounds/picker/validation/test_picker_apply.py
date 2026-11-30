#!/usr/bin/env python3
"""The picker's Apply, end to end against backgroundctl, on a scratch config (never the user's).

Each scenario edits a target's draft the way the picker does (PickerModel.js, run in node),
applies the plan's commands with backgroundctl.main, then checks the round trip: against the
new config the same draft has nothing left to apply, so what was saved is what was shown.

    python3 -m unittest test_picker_apply      (from this directory; needs node)
"""
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
BACKGROUNDS = HERE.parent.parent
sys.path.insert(0, str(BACKGROUNDS))
import backgroundctl  # noqa: E402

MODEL = HERE.parent / 'PickerModel.js'
MONITORS = [
    {"name": "HDMI-A-1", "model": "DELL S2817Q", "x": -2566, "y": 0, "width": 2560, "height": 1440, "workspace": 2, "focused": True},
    {"name": "eDP-1", "model": "", "x": -6, "y": 360, "width": 1920, "height": 1080, "workspace": 1, "focused": False},
]
# Replays a scenario's edits on a target's draft and plans it against a config:
#   {config, key, steps, against?}: `against` (another config) plans the same draft there.
RUNNER = r'''
const fs = require("node:fs"), vm = require("node:vm");
const M = vm.createContext({});
vm.runInContext(fs.readFileSync(process.argv[1], "utf8").replace(/^\.pragma library\s*\n/, ""), M);
const input = JSON.parse(fs.readFileSync(0, "utf8"));
function targetIn(config) {
  const targets = M.buildTargets(config, [], input.monitors, 0, [Number((input.key.split(":")[1]) || 0)].filter(n => n > 0));
  return M.findTarget(targets, input.key);
}
const start = targetIn(input.config);
let draft = M.draftFrom(start.shown);
for (const [op, a, b] of input.steps) {
  if (op === "choose") draft = M.chooseSource(draft, start.shown, a);
  else if (op === "model") draft = M.chooseModel(draft, start.shown, a);
  else if (op === "set") draft = M.withValue(draft, a, b);
}
const where = input.against ? targetIn(input.against) : start;
process.stdout.write(JSON.stringify(M.plan(where, where.shown, where.base, draft)));
'''


def plan(config, key, steps, against=None):
    payload = json.dumps({"config": config, "key": key, "steps": steps, "against": against, "monitors": MONITORS})
    result = subprocess.run(["node", "-e", RUNNER, str(MODEL)], input=payload, capture_output=True, text=True, timeout=30)
    if result.returncode:
        raise AssertionError(result.stderr)
    return json.loads(result.stdout)


class PickerApply(unittest.TestCase):
    def setUp(self):
        self.temp = Path(tempfile.mkdtemp(prefix="picker-apply-"))
        self.assets = self.temp / "assets"
        self.assets.mkdir(mode=0o700)
        for name in ("goose-ember.svg", "dark-aurora.svg"):
            shutil.copy2(BACKGROUNDS / "assets" / name, self.assets / name)
        text = (HERE / "fixture-config.json").read_text().replace(str(BACKGROUNDS / "assets"), str(self.assets))
        self.config_path = self.temp / "config.json"
        self.config_path.write_text(text)
        self.config_path.chmod(0o600)

    def tearDown(self):
        shutil.rmtree(self.temp)

    def config(self):
        return json.loads(self.config_path.read_text())

    def cli(self, *args):
        code = backgroundctl.main(["--config", str(self.config_path), "--assets", str(self.assets), "--no-notify", *args])
        self.assertEqual(code, 0, f"backgroundctl {' '.join(args)} failed")

    def apply(self, key, steps):
        """Apply a scenario and check its round trip; returns the new config."""
        before = self.config()
        result = plan(before, key, steps)
        self.assertTrue(result["valid"], result["problems"])
        self.assertTrue(result["dirty"])
        for command in result["commands"]:
            self.cli(*command)
        after = self.config()
        again = plan(before, key, steps, against=after)
        self.assertFalse(again["dirty"], f"still differs after Apply: {again['commands']}")
        return after

    def test_workspace_1_palette(self):
        after = self.apply("workspace:1", [["set", "options.palette", "cyan"]])
        self.assertEqual(after["workspaces"]["1"]["animation"]["options"]["palette"], "cyan")
        self.assertEqual(after["workspaces"]["2"], self.config()["workspaces"]["2"])

    def test_workspace_1_new_scene_with_grade_and_interaction(self):
        after = self.apply("workspace:1", [["choose", {"source": "preset", "preset": "plasma"}],
                                           ["set", "options.pattern", "vortex"], ["set", "grade.exposure", 0.5],
                                           ["set", "interaction.level", "subtle"], ["set", "interaction.cursor", "attract"]])
        wall = after["workspaces"]["1"]
        self.assertEqual((wall["animation"]["id"], wall["animation"]["options"]["pattern"]), ("plasma", "vortex"))
        self.assertEqual(wall["grade"]["exposure"], 0.5)
        self.assertEqual((wall["interaction"]["level"], wall["interaction"]["cursor"]), ("subtle", "attract"))
        resolved = backgroundctl.resolved_descriptor(after, 1)
        self.assertEqual(resolved["animation"]["id"], "plasma")

    def test_workspace_1_still_from_scene(self):
        after = self.apply("workspace:1", [["choose", {"source": "still", "still": "aurora"}],
                                           ["set", "grade.highlight", "#EEEAE4"]])
        wall = after["workspaces"]["1"]
        self.assertEqual((wall["name"], wall["animation"]["kind"]), ("Aurora", "none"))
        self.assertEqual(wall["grade"]["highlight"], "#EEEAE4")

    def test_workspace_1_objects(self):
        self.apply("workspace:1", [["choose", {"source": "model", "model": "torus"}], ["set", "modelOptions.spin_deg_s", -12]])
        after = self.apply("workspace:1", [["model", "cube"], ["set", "modelOptions.zoom", 1.5]])
        options = after["workspaces"]["1"]["animation"]["options"]
        self.assertEqual(after["workspaces"]["1"]["animation"]["model"], {"kind": "builtin", "id": "cube"})
        self.assertEqual((options["spin_deg_s"], options["zoom"]), (-12.0, 1.5))

    def test_unconfigured_workspace_gets_its_own(self):
        after = self.apply("workspace:5", [["choose", {"source": "preset", "preset": "starfield"}]])
        self.assertEqual(after["workspaces"]["5"]["animation"]["id"], "starfield")
        self.assertEqual(after["default"], self.config()["default"])

    def test_flow_member_leaves_its_group(self):
        after = self.apply("workspace:3", [["set", "options.motion_rate", 2]])
        self.assertEqual(after["workspaces"]["3"]["animation"]["id"], "flow-field")
        self.assertEqual(after["workspaces"]["3"]["animation"]["options"]["motion_rate"], 2.0)
        self.assertNotIn("current-flow", after["flows"], "a group of one member is removed")

    def test_flow_member_back_to_the_default(self):
        # The default still is what workspace 3 shows without its group: Apply leaves the group.
        after = self.apply("workspace:3", [["choose", {"source": "still", "still": "ember"}]])
        self.assertNotIn("3", after["workspaces"], "it follows the default rather than a copy of it")
        self.assertNotIn("current-flow", after["flows"], "a group of one member is removed")
        self.assertEqual(backgroundctl.resolved_descriptor(after, 4), after["default"])

    def test_flow_member_shows_its_own_again(self):
        # Workspace 3 has a wallpaper of its own (Aurora), hidden while it is in the group.
        self.cli("--workspace", "6", "preset", "aurora")
        config = self.config()
        config["workspaces"]["3"] = config["workspaces"].pop("6")
        self.config_path.write_text(json.dumps(config))
        after = self.apply("workspace:3", [["choose", {"source": "still", "still": "aurora"}]])
        self.assertEqual(after["workspaces"]["3"], config["workspaces"]["3"], "its own wallpaper is unchanged")
        self.assertNotIn("current-flow", after["flows"])
        self.assertEqual(backgroundctl.resolved_descriptor(after, 3)["name"], "Aurora")

    def test_flow_group_and_legacy_grid(self):
        after = self.apply("flow:current-flow", [["set", "options.font_px", 24], ["set", "options.palette", "amber"]])
        options = after["flows"]["current-flow"]["wallpaper"]["animation"]["options"]
        self.assertEqual((options["font_px"], options["grid"], options["palette"]), (24, {"mode": "auto"}, "amber"))

    def test_default_still(self):
        after = self.apply("default", [["choose", {"source": "still", "still": "aurora"}]])
        self.assertEqual(after["default"]["name"], "Aurora")

    def test_interaction_on_and_off(self):
        self.apply("workspace:2", [["set", "interaction.level", "playful"], ["set", "interaction.input_mode", "desktop"],
                                   ["set", "interaction.click", "burst"], ["set", "interaction.drag", "trail"]])
        after = self.apply("workspace:2", [["set", "interaction.level", "off"]])
        interaction = after["workspaces"]["2"]["interaction"]
        self.assertEqual((interaction["level"], interaction["click"], interaction["drag"]), ("off", "none", "none"))

    def test_ascii_loop_import(self):
        loop = self.temp / "spin.asciiwall"
        frames = [{"duration_ms": 200, "glyphs": ["ab", "cd"]}, {"duration_ms": 200, "glyphs": ["ba", "dc"]}]
        loop.write_text(json.dumps({"format": "goose-ascii-loop", "version": 1, "cols": 2, "rows": 2,
                                    "palette": ["#D98B5F"], "frames": frames}))
        before = self.config()
        result = plan(before, "workspace:1", [["choose", {"source": "loop", "file": str(loop)}], ["set", "mediaInterval", 1000]])
        self.assertEqual(result["commands"], [["--workspace", "1", "ascii", "file", str(loop)],
                                              ["--workspace", "1", "interval", "1000"]])
        for command in result["commands"]:
            self.cli(*command)
        animation = self.config()["workspaces"]["1"]["animation"]
        self.assertEqual((animation["kind"], animation["frame_interval_ms"]), ("ascii-file", 1000))
        self.assertTrue(animation["path"].endswith("/animation.asciiwall"))


if __name__ == "__main__":
    unittest.main()
