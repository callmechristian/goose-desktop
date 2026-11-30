from contextlib import redirect_stderr, redirect_stdout
import base64
import copy
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import stat
import struct
import subprocess
import tempfile
import unittest
from unittest import mock

from PIL import Image

SCRIPT = Path(__file__).with_name("backgroundctl.py")
spec = importlib.util.spec_from_file_location("backgroundctl", SCRIPT)
background = importlib.util.module_from_spec(spec)
spec.loader.exec_module(background)


class BackgroundTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="background-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.assets = self.root / "assets"
        self.config = self.root / "config" / "config.json"

    def gif(self, name="source.gif", size=(40, 24), durations=None, colors=None):
        durations = durations or [40] * 30
        colors = colors or [(i * 43 % 256, i * 71 % 256, i * 113 % 256) for i in range(len(durations))]
        frames = [Image.new("RGB", size, color) for color in colors]
        path = self.root / name
        frames[0].save(path, save_all=True, append_images=frames[1:], duration=durations, loop=0, disposal=2, optimize=False)
        return path

    def durations(self, path):
        result = []
        with Image.open(path) as image:
            for index in range(image.n_frames):
                image.seek(index)
                image.load()
                result.append(image.info.get("duration", 0))
        return result

    def customize_appearance(self, workspace=None, flow=None, cursor=False):
        background.set_grade(self.config, self.assets, "exposure", "0.7", workspace, flow)
        background.set_interaction(self.config, self.assets, "click", "ripple", workspace, flow)
        if cursor:
            background.set_interaction(self.config, self.assets, "cursor", "attract", workspace, flow)
        wall = background.resolved_descriptor(background.read_config(self.config, self.assets), workspace, flow)
        return copy.deepcopy(wall["grade"]), copy.deepcopy(wall["interaction"])

    def assert_neutral_appearance(self, wall):
        self.assertEqual(wall["grade"], background.default_grade())
        self.assertEqual(wall["interaction"], background.default_interaction())

    def test_import_resamples_without_slowing_down_or_touching_source(self):
        source = self.gif(name="café $example; test.gif", durations=[40] * 30)
        original = source.read_bytes()
        result = background.import_image(source, self.config, self.assets)
        config = json.loads(self.config.read_text())
        self.assertEqual(source.read_bytes(), original)
        self.assertEqual(config["default"]["name"], "café $example; test")
        self.assertEqual(config["mode"], "empty")
        self.assertEqual(config["version"], 3)
        self.assertTrue(Path(config["default"]["animation"]["path"]).is_absolute())
        durations = self.durations(config["default"]["animation"]["path"])
        self.assertLess(len(durations), 30)
        self.assertGreater(len(durations), 1)
        self.assertGreaterEqual(min(durations), 90)
        self.assertEqual(sum(durations), 1200)
        self.assertEqual(result["prepared"]["duration_ms"], 1200)
        self.assertEqual(stat.S_IMODE(self.config.stat().st_mode), 0o600)
        self.assertEqual(list(self.assets.glob(".prepare-*")), [])

    def test_poster_stays_sharp_while_animation_is_bounded(self):
        source = self.gif(size=(1600, 900), durations=[100, 100, 100], colors=["red", "green", "blue"])
        result = background.import_image(source, self.config, self.assets)
        with Image.open(result["config"]["default"]["poster"]) as poster:
            self.assertEqual(poster.size, (1600, 900))
        with Image.open(result["config"]["default"]["animation"]["path"]) as animation:
            self.assertEqual(animation.size, (960, 540))

    def test_single_frame_gif_keeps_sharp_poster(self):
        source = self.root / "single.gif"
        Image.new("RGB", (1600, 900), "blue").save(source)
        result = background.import_image(source, self.config, self.assets)
        self.assertEqual(result["config"]["default"]["animation"], {"kind": "none"})
        with Image.open(result["config"]["default"]["poster"]) as poster:
            self.assertEqual(poster.size, (1600, 900))

    def test_variable_frame_durations_and_last_remainder_preserved(self):
        source = self.gif(durations=[10, 130, 40, 210, 60, 170])
        result = background.import_image(source, self.config, self.assets)
        durations = self.durations(result["config"]["default"]["animation"]["path"])
        self.assertEqual(sum(durations), 620)
        self.assertTrue(all(delay >= 90 for delay in durations))
        self.assertLessEqual(len(durations), 620 // 90)

    def test_overlong_loop_rejected_without_partial_config_or_source_changes(self):
        source = self.gif(durations=[10000, 10010])
        original = source.read_bytes()
        background.set_mode("off", self.config, self.assets)
        previous = self.config.read_bytes()
        with self.assertRaisesRegex(background.BackgroundError, "longer than 20 seconds"):
            background.import_image(source, self.config, self.assets)
        self.assertEqual(self.config.read_bytes(), previous)
        self.assertEqual(source.read_bytes(), original)
        self.assertEqual(list(self.assets.iterdir()), [])

    def test_overlarge_source_and_frame_count_rejected(self):
        source = self.root / "large.png"
        Image.new("RGB", (4097, 2), "red").save(source)
        with self.assertRaisesRegex(background.BackgroundError, "4096"):
            background.import_image(source, self.config, self.assets)
        source = self.gif(durations=[10] * 601)
        with self.assertRaisesRegex(background.BackgroundError, "600"):
            background.import_image(source, self.config, self.assets)
        self.assertFalse(self.config.exists())

    def test_static_formats_and_mode_preservation(self):
        background.set_mode("visible", self.config, self.assets)
        for image_format, extension in (("PNG", "png"), ("JPEG", "jpg"), ("WEBP", "webp"), ("GIF", "gif")):
            with self.subTest(image_format=image_format):
                source = self.root / ("still." + extension)
                Image.new("RGB", (60, 40), "blue").save(source, format=image_format)
                result = background.import_image(source, self.config, self.assets)
                self.assertEqual(result["config"]["default"]["animation"], {"kind": "none"})
                self.assertEqual(result["config"]["mode"], "visible")
                with Image.open(result["config"]["default"]["poster"]) as poster:
                    self.assertEqual(poster.format, "PNG")
                    self.assertEqual(poster.size, (60, 40))

    def test_corrupt_image_and_fifo_cannot_change_configuration(self):
        background.set_mode("off", self.config, self.assets)
        previous = self.config.read_bytes()
        source = self.root / "bad.gif"
        source.write_bytes(b"GIF89a garbage")
        with self.assertRaises(background.BackgroundError):
            background.import_image(source, self.config, self.assets)
        fifo = self.root / "pipe.gif"
        os.mkfifo(fifo)
        with self.assertRaisesRegex(background.BackgroundError, "regular local"):
            background.import_image(fifo, self.config, self.assets)
        link = self.root / "linked.gif"
        link.symlink_to(source)
        with self.assertRaisesRegex(background.BackgroundError, "symlink"):
            background.import_image(link, self.config, self.assets)
        self.assertEqual(self.config.read_bytes(), previous)

    def test_cache_is_content_addressed_and_modified_asset_is_not_overwritten(self):
        source = self.gif()
        first = background.import_image(source, self.config, self.assets)
        second = background.import_image(source, self.config, self.assets)
        self.assertEqual(first, second)
        poster = Path(first["config"]["default"]["poster"])
        poster.write_bytes(b"user changed this")
        previous = self.config.read_bytes()
        with self.assertRaisesRegex(background.BackgroundError, "modified or is incomplete"):
            background.import_image(source, self.config, self.assets)
        self.assertEqual(poster.read_bytes(), b"user changed this")
        self.assertEqual(self.config.read_bytes(), previous)

    def test_atomic_write_failure_preserves_previous_configuration(self):
        previous = background.set_mode("off", self.config, self.assets)
        raw = self.config.read_bytes()
        with mock.patch.object(background.os, "replace", side_effect=OSError("synthetic commit failure")):
            with self.assertRaises(OSError):
                background.atomic_config(self.config, {**previous, "mode": "visible"})
        self.assertEqual(self.config.read_bytes(), raw)
        self.assertEqual(list(self.config.parent.glob(".config-*")), [])

    def test_worker_timeout_keeps_previous_background(self):
        source = self.gif()
        background.set_mode("off", self.config, self.assets)
        raw = self.config.read_bytes()
        with mock.patch.object(background.subprocess, "run", side_effect=subprocess.TimeoutExpired("synthetic", 90)):
            with self.assertRaisesRegex(background.BackgroundError, "took too long"):
                background.import_image(source, self.config, self.assets)
        self.assertEqual(self.config.read_bytes(), raw)
        self.assertEqual(list(self.assets.iterdir()), [])

    def test_pause_during_preparation_is_preserved(self):
        source = self.gif()
        background.set_mode("visible", self.config, self.assets)
        real_run = subprocess.run

        def pause_then_prepare(*args, **kwargs):
            background.set_mode("off", self.config, self.assets)
            return real_run(*args, **kwargs)

        with mock.patch.object(background.subprocess, "run", side_effect=pause_then_prepare):
            result = background.import_image(source, self.config, self.assets)
        self.assertEqual(result["config"]["mode"], "off")
        self.assertEqual(json.loads(self.config.read_text())["mode"], "off")

    def test_preset_and_mode_have_exact_qml_contract(self):
        self.assets.mkdir()
        (self.assets / "dark-aurora.svg").write_text('<svg xmlns="http://www.w3.org/2000/svg"/>')
        background.set_mode("off", self.config, self.assets)
        config = background.preset(self.config, self.assets)
        self.assertEqual(set(config), {"version", "default", "workspaces", "flows", "mode", "paused_workspaces"})
        self.assertEqual(config["default"]["name"], "Aurora")
        self.assertEqual(config["mode"], "off")
        self.assertEqual(config["paused_workspaces"], [])
        self.assertEqual(config["default"]["animation"], {"kind": "none"})

    def test_ascii_preset_selection_resets_appearance_only_for_new_source(self):
        background.ascii_preset(self.config, self.assets, "plasma", workspace=1)
        grade, interaction = self.customize_appearance(workspace=1, cursor=True)
        background.set_ascii_options(self.config, self.assets,
                                     ["pattern", "vortex", "motion_rate", "0.3"],
                                     workspace=1, preset_name="plasma")
        same = background.ascii_preset(self.config, self.assets, "plasma", workspace=1)["workspaces"]["1"]
        self.assertEqual((same["grade"], same["interaction"]), (grade, interaction))
        self.assertEqual(same["animation"]["options"]["pattern"], "vortex")
        selected = background.set_ascii_options(self.config, self.assets,
                                                ["density", "0.8"], workspace=1,
                                                preset_name="starfield")["workspaces"]["1"]
        self.assertEqual(selected["animation"]["id"], "starfield")
        self.assert_neutral_appearance(selected)
        self.customize_appearance(workspace=1, cursor=True)
        self.assert_neutral_appearance(background.ascii_preset(
            self.config, self.assets, "plasma", workspace=1)["workspaces"]["1"])

    def test_builtin_model_selection_resets_appearance_only_for_new_object(self):
        background.ascii_builtin(self.config, self.assets, "torus", workspace=2)
        grade, interaction = self.customize_appearance(workspace=2, cursor=True)
        background.set_model_options(self.config, self.assets,
                                     ["yaw_deg", "33", "spin_deg_s", "0"],
                                     workspace=2, builtin_name="torus")
        same = background.ascii_builtin(self.config, self.assets, "torus", workspace=2)["workspaces"]["2"]
        self.assertEqual((same["grade"], same["interaction"]), (grade, interaction))
        self.assertEqual(same["animation"]["options"]["yaw_deg"], 33.0)
        changed = background.set_model_options(self.config, self.assets,
                                               ["spin_axis", "xz"], workspace=2,
                                               builtin_name="sphere")["workspaces"]["2"]
        self.assertEqual(changed["animation"]["model"]["id"], "sphere")
        self.assert_neutral_appearance(changed)
        self.customize_appearance(workspace=2, cursor=True)
        self.assert_neutral_appearance(background.ascii_builtin(
            self.config, self.assets, "cube", workspace=2)["workspaces"]["2"])

    def test_builtin_still_selection_resets_appearance_and_ascii_interaction(self):
        self.assets.mkdir()
        for name in ("dark-aurora.svg", "goose-ember.svg"):
            (self.assets / name).write_text('<svg xmlns="http://www.w3.org/2000/svg"/>')
        background.preset(self.config, self.assets, "aurora")
        grade, interaction = self.customize_appearance()
        same = background.preset(self.config, self.assets, "aurora")["default"]
        self.assertEqual((same["grade"], same["interaction"]), (grade, interaction))
        self.assert_neutral_appearance(background.preset(self.config, self.assets, "ember")["default"])
        background.ascii_preset(self.config, self.assets, "plasma")
        self.customize_appearance(cursor=True)
        self.assert_neutral_appearance(background.preset(self.config, self.assets, "aurora")["default"])

    def test_image_and_gif_import_reset_only_when_prepared_source_changes(self):
        first = self.root / "first.png"
        second = self.root / "second.png"
        Image.new("RGB", (16, 16), "red").save(first)
        Image.new("RGB", (16, 16), "blue").save(second)
        background.import_image(first, self.config, self.assets)
        grade, interaction = self.customize_appearance()
        same = background.import_image(first, self.config, self.assets)["config"]["default"]
        self.assertEqual((same["grade"], same["interaction"]), (grade, interaction))
        self.assert_neutral_appearance(background.import_image(
            second, self.config, self.assets)["config"]["default"])
        self.customize_appearance()
        animated = self.gif(name="moving.gif", durations=[100, 100, 100])
        self.assert_neutral_appearance(background.import_image(
            animated, self.config, self.assets)["config"]["default"])
        grade, interaction = self.customize_appearance()
        background.set_animation_interval(self.config, self.assets, "60000")
        same = background.import_image(animated, self.config, self.assets)["config"]["default"]
        self.assertEqual((same["grade"], same["interaction"]), (grade, interaction))
        self.assertEqual(same["animation"]["frame_interval_ms"], 60000)

    def test_imported_ascii_and_model_reset_only_when_prepared_source_changes(self):
        loop = {"format": "goose-ascii-loop", "version": 1, "cols": 2, "rows": 1,
                "palette": ["#FFAA00"], "frames": [
                    {"duration_ms": 100, "glyphs": ["* "]},
                    {"duration_ms": 100, "glyphs": [" *"]}]}
        first_loop = self.root / "first.asciiwall"
        second_loop = self.root / "second.asciiwall"
        first_loop.write_text(json.dumps(loop))
        loop["frames"][0]["glyphs"] = ["# "]
        second_loop.write_text(json.dumps(loop))
        background.import_ascii_loop(first_loop, self.config, self.assets)
        grade, interaction = self.customize_appearance(cursor=True)
        background.set_animation_interval(self.config, self.assets, "60000")
        same = background.import_ascii_loop(first_loop, self.config, self.assets)["config"]["default"]
        self.assertEqual((same["grade"], same["interaction"]), (grade, interaction))
        self.assertEqual(same["animation"]["frame_interval_ms"], 60000)
        self.assert_neutral_appearance(background.import_ascii_loop(
            second_loop, self.config, self.assets)["config"]["default"])

        first_model = self.root / "first.obj"
        second_model = self.root / "second.obj"
        first_model.write_text("v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n")
        second_model.write_text("v 0 0 0\nv 1 0 0\nv 0 2 0\nf 1 2 3\n")
        self.assert_neutral_appearance(background.import_model(
            first_model, self.config, self.assets)["config"]["default"])
        grade, interaction = self.customize_appearance(cursor=True)
        background.set_model_options(self.config, self.assets, ["yaw_deg", "30"])
        same = background.import_model(first_model, self.config, self.assets)["config"]["default"]
        self.assertEqual((same["grade"], same["interaction"]), (grade, interaction))
        self.assertEqual(same["animation"]["options"]["yaw_deg"], 30.0)
        self.assert_neutral_appearance(background.import_model(
            second_model, self.config, self.assets)["config"]["default"])

    def test_flow_source_selection_starts_neutral_and_existing_edits_survive(self):
        background.ascii_preset(self.config, self.assets, "plasma")
        grade, interaction = self.customize_appearance(cursor=True)
        same_source = background.create_flow(self.config, self.assets, "scene", [10, 11],
                                             ["HDMI-A-1", "eDP-1"], preset_name="plasma")
        self.assert_neutral_appearance(same_source["flows"]["scene"]["wallpaper"])
        inherited = background.create_flow(self.config, self.assets, "inherited", [12, 13],
                                           ["HDMI-A-1", "eDP-1"])
        copied = inherited["flows"]["inherited"]["wallpaper"]
        self.assertEqual((copied["grade"], copied["interaction"]), (grade, interaction))
        model = background.create_flow(self.config, self.assets, "model", [14, 15],
                                       ["HDMI-A-1", "eDP-1"], model_builtin="torus")
        self.assert_neutral_appearance(model["flows"]["model"]["wallpaper"])
        grade, interaction = self.customize_appearance(flow="scene", cursor=True)
        edited = background.set_ascii_options(self.config, self.assets, ["scale", "1.5"],
                                              flow="scene", preset_name="plasma")["flows"]["scene"]["wallpaper"]
        self.assertEqual((edited["grade"], edited["interaction"]), (grade, interaction))

    def test_workspace_motion_cli_is_independent_and_persists(self):
        prefix = ["--config", str(self.config), "--assets", str(self.assets), "--no-notify"]
        background.ascii_preset(self.config, self.assets, "plasma", workspace=1)
        background.ascii_builtin(self.config, self.assets, "torus", workspace=2)
        background.create_flow(self.config, self.assets, "span", [3, 4], ["HDMI-A-1", "eDP-1"],
                               preset_name="flow-field")
        original = background.read_config(self.config, self.assets)
        with mock.patch.object(background, "atomic_config", wraps=background.atomic_config) as write:
            self.assertEqual(background.main(prefix + ["--workspace", "2", "motion", "off"]), 0)
            self.assertEqual(write.call_count, 1)
        self.assertEqual(background.main(prefix + ["--workspace", "3", "motion", "toggle"]), 0)
        paused = background.read_config(self.config, self.assets)
        self.assertEqual(paused["paused_workspaces"], [2, 3])
        self.assertEqual(paused["mode"], original["mode"])
        self.assertEqual(paused["default"], original["default"])
        self.assertEqual(paused["workspaces"], original["workspaces"])
        self.assertEqual(paused["flows"], original["flows"])
        self.assertEqual(background.main(prefix + ["--workspace", "2", "motion", "on"]), 0)
        self.assertEqual(background.main(prefix + ["--workspace", "3", "motion", "toggle"]), 0)
        self.assertEqual(background.read_config(self.config, self.assets)["paused_workspaces"], [])
        self.assertEqual(json.loads(self.config.read_text())["paused_workspaces"], [])
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertEqual(background.main(prefix + ["status", "--json"]), 0)
        self.assertEqual(json.loads(output.getvalue())["paused_workspaces"], [])

    def test_workspace_motion_accepts_old_v2_without_rewriting_until_command(self):
        old = background.initial_config(self.assets)
        old["version"] = 2
        old.pop("paused_workspaces")
        self.config.parent.mkdir()
        self.config.write_text(json.dumps(old))
        previous = self.config.read_bytes()
        loaded = background.read_config(self.config, self.assets)
        self.assertEqual(loaded["paused_workspaces"], [])
        self.assertEqual(self.config.read_bytes(), previous)
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertEqual(background.main(["--config", str(self.config), "--assets", str(self.assets),
                                              "--no-notify", "status", "--json"]), 0)
        self.assertEqual(json.loads(output.getvalue())["paused_workspaces"], [])
        background.set_workspace_motion(self.config, self.assets, 5, "off")
        self.assertEqual(json.loads(self.config.read_text())["paused_workspaces"], [5])

    def test_workspace_motion_rejects_invalid_ids_targets_and_lists_without_writing(self):
        background.set_mode("visible", self.config, self.assets)
        before = self.config.read_bytes()
        for workspace in (0, 1000, -1, True, "2"):
            with self.subTest(workspace=workspace), self.assertRaisesRegex(background.BackgroundError, "1–999"):
                background.set_workspace_motion(self.config, self.assets, workspace, "off")
            self.assertEqual(self.config.read_bytes(), before)
        with self.assertRaisesRegex(background.BackgroundError, "toggle, on or off"):
            background.set_workspace_motion(self.config, self.assets, 2, "unknown")
        self.assertEqual(self.config.read_bytes(), before)
        prefix = ["--config", str(self.config), "--assets", str(self.assets), "--no-notify"]
        for command in (["motion", "toggle"], ["--flow", "missing", "motion", "off"],
                        ["--default", "motion", "off"], ["--workspace", "0", "motion", "off"],
                        ["--workspace", "1000", "motion", "off"]):
            with self.subTest(command=command), redirect_stderr(io.StringIO()):
                self.assertEqual(background.main(prefix + command), 1)
            self.assertEqual(self.config.read_bytes(), before)
        for paused in ([2, 2], [0], [1000], ["2"], [True], list(range(1, 130)), "2"):
            with self.subTest(paused=paused), self.assertRaisesRegex(background.BackgroundError, "Paused workspaces"):
                malformed = copy.deepcopy(background.read_config(self.config, self.assets))
                malformed["paused_workspaces"] = paused
                background.validate_config(malformed)
            self.assertEqual(self.config.read_bytes(), before)

    def test_menu_launches_native_picker_without_shell(self):
        with mock.patch.object(background, "prompt") as prompt, mock.patch.object(background.subprocess, "Popen") as launch:
            background.menu(self.config, self.assets)
        prompt.assert_not_called()
        self.assertEqual(launch.call_args.args[0], [str(Path.home() / ".local/bin/desktop-background-picker")])
        self.assertNotIn("shell", launch.call_args.kwargs)

    def test_cli_failure_is_concise_without_notification_in_batch_mode(self):
        stdout, stderr = io.StringIO(), io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr), mock.patch.object(background, "notify") as notification:
            code = background.main(["--config", str(self.config), "--assets", str(self.assets), "--no-notify", "import", str(self.root / "absent.gif"), "--json"])
        self.assertEqual(code, 1)
        self.assertEqual(stdout.getvalue(), "")
        self.assertIn("existing local file", stderr.getvalue())
        notification.assert_not_called()

    def test_version_one_migrates_only_after_successful_write_and_has_last_good(self):
        legacy = {"version": 1, "name": "Old GIF", "poster": "/tmp/poster.png",
                  "animation": "/tmp/animation.gif", "mode": "visible"}
        self.config.parent.mkdir()
        self.config.write_text(json.dumps(legacy))
        migrated = background.read_config(self.config, self.assets)
        self.assertEqual(migrated["default"]["animation"], {"kind": "gif", "path": "/tmp/animation.gif"})
        self.assertEqual(migrated["paused_workspaces"], [])
        self.assertEqual(json.loads(self.config.read_text()), legacy)
        background.set_grade(self.config, self.assets, "exposure", "0.3")
        self.assertEqual(json.loads(self.config.read_text())["version"], 3)
        self.assertEqual(json.loads((self.config.parent / "config.last-good.json").read_text())["version"], 3)
        self.config.write_text('{"version":2,"version":2}')
        self.assertEqual(background.read_config(self.config, self.assets)["default"]["grade"]["exposure"], 0.3)

    def test_workspace_flow_assignment_and_restore(self):
        background.ascii_preset(self.config, self.assets, "character-rain", workspace=1)
        background.ascii_builtin(self.config, self.assets, "torus", workspace=2)
        config = background.create_flow(self.config, self.assets, "orbit", [1, 2], ["HDMI-A-1", "eDP-1"], model_builtin="sphere")
        self.assertEqual(config["flows"]["orbit"]["wallpaper"]["animation"]["model"]["id"], "sphere")
        self.assertEqual(config["flows"]["orbit"]["wallpaper"]["animation"]["options"]["palette"], "goose")
        self.assertEqual(config["flows"]["orbit"]["wallpaper"]["animation"]["options"]["spin_axis"], "y")
        background.set_grade(self.config, self.assets, "shadow", "#112233", flow="orbit")
        background.remove_flow(self.config, self.assets, "orbit")
        restored = background.read_config(self.config, self.assets)
        self.assertEqual(restored["workspaces"]["1"]["animation"]["id"], "character-rain")
        self.assertEqual(restored["workspaces"]["2"]["animation"]["model"]["id"], "torus")
        self.assertEqual(restored["workspaces"]["1"]["animation"]["options"]["palette"], "goose")
        self.assertEqual(restored["workspaces"]["2"]["animation"]["options"]["palette"], "goose")
        with self.assertRaisesRegex(background.BackgroundError, "distinct connectors"):
            background.create_flow(self.config, self.assets, "bad", [1, 2], ["eDP-1", "eDP-1"])

    def test_plasma_defaults_are_available_for_workspace_and_flow(self):
        workspace = background.ascii_preset(self.config, self.assets, "plasma", workspace=2)
        flow = background.create_flow(self.config, self.assets, "plasma-flow", [3, 4],
                                      ["HDMI-A-1", "eDP-1"], preset_name="plasma")
        expected = {"palette": "goose", "motion_rate": 1.0, "density": 0.5,
                    "font_px": 20, "grid": {"mode": "auto"},
                    "seed": 42, "pattern": "classic", "scale": 1.0, "complexity": 3,
                    "distortion": 0.5, "contrast": 1.0, "charset": "classic"}
        self.assertEqual(workspace["workspaces"]["2"]["animation"]["options"], expected)
        self.assertEqual(flow["flows"]["plasma-flow"]["wallpaper"]["animation"]["options"], expected)

    def test_ascii_options_cli_updates_only_target_and_selects_atomically(self):
        prefix = ["--config", str(self.config), "--assets", str(self.assets), "--no-notify"]
        background.ascii_preset(self.config, self.assets, "starfield", workspace=1)
        background.ascii_builtin(self.config, self.assets, "torus", workspace=2)
        background.create_flow(self.config, self.assets, "scene", [3, 4], ["HDMI-A-1", "eDP-1"],
                               preset_name="plasma")
        before = background.read_config(self.config, self.assets)
        self.assertEqual(background.main(prefix + ["--workspace", "1", "ascii-options", "--preset", "plasma",
                                                   "pattern", "vortex", "scale", "1.4", "complexity", "5",
                                                   "distortion", "0.25", "contrast", "1.3", "charset", "dense",
                                                   "palette", "goose", "speed", "0.8", "density", "0.65",
                                                   "font_px", "22", "seed", "17"]), 0)
        self.assertEqual(background.main(prefix + ["--flow", "scene", "ascii-options", "pattern", "waves",
                                                   "scale", "1.7", "speed", "0.9"]), 0)
        after = background.read_config(self.config, self.assets)
        plasma = after["workspaces"]["1"]["animation"]
        self.assertEqual(plasma["id"], "plasma")
        self.assertEqual(plasma["options"], {"palette": "goose", "motion_rate": 0.8,
                                             "grid": {"mode": "auto"}, "density": 0.65,
                                             "font_px": 22, "seed": 17, "pattern": "vortex", "scale": 1.4,
                                             "complexity": 5, "distortion": 0.25, "contrast": 1.3,
                                             "charset": "dense"})
        self.assertEqual(background.main(prefix + ["--workspace", "1", "ascii-options", "--preset", "plasma",
                                                   "contrast", "1.8"]), 0)
        retained = background.read_config(self.config, self.assets)["workspaces"]["1"]["animation"]["options"]
        self.assertEqual(retained["pattern"], "vortex")
        self.assertEqual(retained["complexity"], 5)
        self.assertEqual(retained["contrast"], 1.8)
        self.assertEqual(after["flows"]["scene"]["wallpaper"]["animation"]["options"]["pattern"], "waves")
        self.assertEqual(after["flows"]["scene"]["wallpaper"]["animation"]["options"]["density"], 0.5)
        self.assertEqual(after["workspaces"]["2"], before["workspaces"]["2"])
        self.assertEqual(after["default"], before["default"])

    def test_ascii_options_reject_invalid_input_without_writing(self):
        background.ascii_preset(self.config, self.assets, "plasma", workspace=1)
        background.ascii_builtin(self.config, self.assets, "torus", workspace=2)
        previous = self.config.read_bytes()
        invalid = [(["pattern", "unknown"], "pattern"),
                   (["scale", "3.1"], "scale"),
                   (["complexity", "0"], "complexity"),
                   (["complexity", "1.5"], "requires a number"),
                   (["distortion", "-0.1"], "distortion"),
                   (["contrast", "0.4"], "contrast"),
                   (["charset", "emoji"], "charset"),
                   (["speed", "nan"], "motion rate"),
                   (["seed", "-1"], "seed"),
                   (["scale"], "FIELD VALUE"),
                   (["scale", "1", "scale", "2"], "twice"),
                   (["made-up", "1"], "Unknown ASCII option")]
        for pairs, message in invalid:
            with self.subTest(pairs=pairs), self.assertRaisesRegex(background.BackgroundError, message):
                background.set_ascii_options(self.config, self.assets, pairs, workspace=1)
            self.assertEqual(self.config.read_bytes(), previous)
        with self.assertRaisesRegex(background.BackgroundError, "Select an ASCII preset"):
            background.set_ascii_options(self.config, self.assets, ["scale", "1"], workspace=2)
        self.assertEqual(self.config.read_bytes(), previous)
        with self.assertRaisesRegex(background.BackgroundError, "Unknown ASCII preset"):
            background.set_ascii_options(self.config, self.assets, ["scale", "1"], workspace=1,
                                         preset_name="unknown")
        self.assertEqual(self.config.read_bytes(), previous)

    def test_v2_ascii_migration_preserves_legacy_grid_until_font_edit(self):
        old = background.initial_config(self.assets)
        old["version"] = 2
        old["workspaces"]["2"] = background.descriptor(
            "Old Plasma", self.assets / "poster.svg",
            {"kind": "ascii-preset", "id": "plasma", "options": {
                "palette": "goose", "speed": 0.25, "density": 0.5, "font_px": 20,
                "seed": 42, "pattern": "classic"}})
        self.config.parent.mkdir()
        self.config.write_text(json.dumps(old))
        before = self.config.read_bytes()
        loaded = background.read_config(self.config, self.assets)
        options = loaded["workspaces"]["2"]["animation"]["options"]
        self.assertEqual(loaded["version"], 3)
        self.assertEqual(options["motion_rate"], 0.25)
        self.assertNotIn("speed", options)
        self.assertNotIn("grid", options)
        self.assertEqual(self.config.read_bytes(), before)
        background.set_grade(self.config, self.assets, "contrast", "1.2", workspace=2)
        self.assertNotIn("grid", background.read_config(self.config, self.assets)["workspaces"]["2"]["animation"]["options"])
        background.set_ascii_options(self.config, self.assets, ["font_px", "28"], workspace=2)
        saved = background.read_config(self.config, self.assets)
        self.assertEqual(saved["workspaces"]["2"]["animation"]["options"]["grid"], {"mode": "auto"})
        self.assertEqual(json.loads(self.config.read_text())["version"], 3)

    def test_frame_interval_density_resolution_and_model_controls(self):
        background.ascii_preset(self.config, self.assets, "plasma", workspace=1)
        background.ascii_builtin(self.config, self.assets, "torus", workspace=2)
        background.set_ascii_options(self.config, self.assets,
                                     ["resolution", "high", "font_px", "28",
                                      "frame_interval_ms", "60000", "motion_rate", "0",
                                      "density", "0.001"], workspace=1)
        background.set_model_options(self.config, self.assets,
                                     ["palette", "mono", "font_px", "32", "resolution", "120x60",
                                      "frame_interval_ms", "60000", "spin_axis", "xz"], workspace=2)
        saved = background.read_config(self.config, self.assets)
        plasma = saved["workspaces"]["1"]["animation"]
        model = saved["workspaces"]["2"]["animation"]
        self.assertEqual(plasma["frame_interval_ms"], 60000)
        self.assertEqual(plasma["options"]["grid"], {"mode": "high"})
        self.assertEqual(plasma["options"]["motion_rate"], 0)
        self.assertEqual(plasma["options"]["density"], 0.001)
        self.assertEqual(model["options"]["grid"], {"mode": "custom", "cols": 120, "rows": 60})
        self.assertEqual(model["options"]["font_px"], 32)
        self.assertEqual(model["options"]["palette"], "mono")
        self.assertEqual(model["frame_interval_ms"], 60000)
        background.set_animation_interval(self.config, self.assets, "source", workspace=1)
        self.assertNotIn("frame_interval_ms", background.read_config(self.config, self.assets)["workspaces"]["1"]["animation"])

    def test_interval_override_for_gif_and_bounds_leave_prior_config(self):
        config = background.initial_config(self.assets)
        config["default"]["animation"] = {"kind": "gif", "path": "/tmp/loop.gif"}
        background.atomic_config(self.config, config)
        background.set_animation_interval(self.config, self.assets, "60000")
        self.assertEqual(background.read_config(self.config, self.assets)["default"]["animation"]["frame_interval_ms"], 60000)
        background.set_animation_interval(self.config, self.assets, "source")
        self.assertEqual(background.read_config(self.config, self.assets)["default"]["animation"],
                         {"kind": "gif", "path": "/tmp/loop.gif"})
        background.ascii_preset(self.config, self.assets, "plasma", workspace=1)
        before = self.config.read_bytes()
        for pairs in (["resolution", "340x130"], ["resolution", "15x8"],
                      ["resolution", "auto", "resolution", "low"],
                      ["font_px", "49"], ["frame_interval_ms", "60001"],
                      ["motion_rate", "5"]):
            with self.subTest(pairs=pairs), self.assertRaises(background.BackgroundError):
                background.set_ascii_options(self.config, self.assets, pairs, workspace=1)
            self.assertEqual(self.config.read_bytes(), before)
        with self.assertRaises(background.BackgroundError):
            background.set_animation_interval(self.config, self.assets, "83")
        self.assertEqual(self.config.read_bytes(), before)

    def test_ascii_option_validation_rejects_unknown_fields_and_wrong_types(self):
        config = background.ascii_preset(self.config, self.assets, "plasma")
        animation = config["default"]["animation"]
        for field, value in (("complexity", True), ("scale", float("inf")), ("charset", "unicode"),
                             ("pattern", "laser"), ("unknown", 1)):
            with self.subTest(field=field), self.assertRaises(background.BackgroundError):
                background.validate_animation({**animation, "options": {**animation["options"], field: value}})

    def test_plasma_controls_rejected_for_other_presets_without_writing(self):
        config = background.ascii_preset(self.config, self.assets, "flow-field", workspace=5)
        previous = self.config.read_bytes()
        for field in background.ASCII_PLASMA_FIELDS:
            value = background.default_ascii_preset_options("plasma")[field]
            with self.subTest(field=field), self.assertRaisesRegex(background.BackgroundError, "Plasma controls"):
                background.validate_animation({**config["workspaces"]["5"]["animation"],
                                               "options": {**config["workspaces"]["5"]["animation"]["options"],
                                                           field: value}})
            with self.subTest(field=field), self.assertRaisesRegex(background.BackgroundError, "Plasma controls"):
                background.set_ascii_options(self.config, self.assets, [field, str(value)], workspace=5)
            self.assertEqual(self.config.read_bytes(), previous)

    def test_interaction_controls_require_desktop_input_and_are_validated(self):
        background.set_interaction(self.config, self.assets, "click", "ripple", workspace=3)
        wall = background.read_config(self.config, self.assets)["workspaces"]["3"]
        self.assertEqual(wall["interaction"]["input_mode"], "desktop")
        self.assertEqual(wall["interaction"]["click"], "ripple")
        self.assertEqual(wall["interaction"]["level"], "subtle")
        background.set_interaction(self.config, self.assets, "input_mode", "passive", workspace=3)
        wall = background.read_config(self.config, self.assets)["workspaces"]["3"]
        self.assertEqual(wall["interaction"]["click"], "none")
        before = self.config.read_bytes()
        with self.assertRaisesRegex(background.BackgroundError, "between 0 and 1"):
            background.set_interaction(self.config, self.assets, "strength", "4", workspace=3)
        self.assertEqual(self.config.read_bytes(), before)

    def test_raster_wallpaper_allows_desktop_clicks_but_rejects_cursor_and_drag(self):
        background.set_interaction(self.config, self.assets, "click", "ripple")
        config = background.read_config(self.config, self.assets)
        self.assertEqual(config["default"]["animation"]["kind"], "none")
        self.assertEqual(config["default"]["interaction"]["click"], "ripple")
        before = self.config.read_bytes()
        for field, value in (("cursor", "attract"), ("drag", "trail")):
            with self.subTest(field=field), self.assertRaisesRegex(background.BackgroundError, "need an ASCII wallpaper"):
                background.set_interaction(self.config, self.assets, field, value)
            self.assertEqual(self.config.read_bytes(), before)
        gif = self.root / "animation.gif"
        self.gif(name=gif.name)
        background.import_image(gif, self.config, self.assets)
        before = self.config.read_bytes()
        with self.assertRaisesRegex(background.BackgroundError, "need an ASCII wallpaper"):
            background.set_interaction(self.config, self.assets, "cursor", "light")
        self.assertEqual(self.config.read_bytes(), before)

    def test_ascii_loop_import_checks_shape_and_keeps_source(self):
        loop = {"format": "goose-ascii-loop", "version": 1, "cols": 2, "rows": 1,
                "palette": ["#FFAA00"], "frames": [
                    {"duration_ms": 100, "glyphs": ["* "], "ink": ["00"]},
                    {"duration_ms": 100, "glyphs": [" *"], "ink": ["00"]}]}
        source = self.root / "orbit.asciiwall"
        source.write_text(json.dumps(loop))
        original = source.read_bytes()
        result = background.import_ascii_loop(source, self.config, self.assets, workspace=4)
        self.assertEqual(source.read_bytes(), original)
        wall = result["config"]["workspaces"]["4"]
        self.assertEqual(wall["animation"]["kind"], "ascii-file")
        self.assertEqual(Path(wall["animation"]["path"]).read_bytes(), original)
        before = self.config.read_bytes()
        loop["frames"][1]["glyphs"] = ["\x1b["]
        source.write_text(json.dumps(loop))
        with self.assertRaises(background.BackgroundError):
            background.import_ascii_loop(source, self.config, self.assets, workspace=4)
        self.assertEqual(self.config.read_bytes(), before)

    def test_obj_import_prepares_bounded_json_mesh(self):
        source = self.root / "triangle.obj"
        source.write_text("v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n")
        result = background.import_model(source, self.config, self.assets)
        animation = result["config"]["default"]["animation"]
        self.assertEqual(animation["kind"], "ascii-3d")
        self.assertEqual(animation["options"]["spin_axis"], "y")
        mesh = json.loads(Path(animation["model"]["path"]).read_text())
        self.assertEqual(mesh["faces"], [[0, 1, 2]])
        self.assertEqual(len(mesh["vertices"]), 3)
        updated = background.set_model_options(self.config, self.assets,
                                               ["spin_axis", "xz", "spin_deg_s", "-4"])
        imported = updated["default"]["animation"]
        self.assertEqual(imported["model"], animation["model"])
        self.assertEqual(imported["options"]["spin_axis"], "xz")
        self.assertEqual(imported["options"]["spin_deg_s"], -4.0)

    def test_embedded_gltf_and_glb_import_apply_node_transform(self):
        binary = struct.pack("<9f3H", 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 1, 2)
        model = {"asset": {"version": "2.0"}, "buffers": [{"byteLength": len(binary),
                 "uri": "data:application/octet-stream;base64," + base64.b64encode(binary).decode()}],
                 "bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": 36},
                                 {"buffer": 0, "byteOffset": 36, "byteLength": 6}],
                 "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"},
                               {"bufferView": 1, "componentType": 5123, "count": 3, "type": "SCALAR"}],
                 "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "indices": 1}]}],
                 "nodes": [{"mesh": 0, "translation": [3, 0, 0], "scale": [2, 1, 1]}],
                 "scenes": [{"nodes": [0]}], "scene": 0}
        source = self.root / "triangle.gltf"
        source.write_text(json.dumps(model))
        result = background.import_model(source, self.config, self.assets)
        mesh = json.loads(Path(result["config"]["default"]["animation"]["model"]["path"]).read_text())
        self.assertEqual(mesh["faces"], [[0, 1, 2]])
        self.assertEqual(mesh["vertices"], [[-1.0, -0.5, 0.0], [1.0, -0.5, 0.0], [-1.0, 0.5, 0.0]])
        del model["buffers"][0]["uri"]
        json_bytes = json.dumps(model, separators=(",", ":")).encode()
        json_bytes += b" " * (-len(json_bytes) % 4)
        bin_bytes = binary + b"\x00" * (-len(binary) % 4)
        total = 12 + 8 + len(json_bytes) + 8 + len(bin_bytes)
        glb = struct.pack("<4sII", b"glTF", 2, total) + struct.pack("<II", len(json_bytes), 0x4E4F534A) + json_bytes
        glb += struct.pack("<II", len(bin_bytes), 0x004E4942) + bin_bytes
        source = self.root / "triangle.glb"
        source.write_bytes(glb)
        result = background.import_model(source, self.config, self.assets)
        self.assertEqual(result["prepared"]["faces"], 1)

    def test_external_gltf_buffer_and_oversized_render_mesh_are_rejected(self):
        source = self.root / "external.gltf"
        source.write_text(json.dumps({"asset": {"version": "2.0"}, "buffers": [{"byteLength": 4, "uri": "../private.bin"}]}))
        with self.assertRaisesRegex(background.BackgroundError, "External glTF buffers"):
            background.import_model(source, self.config, self.assets)
        self.assertFalse(self.config.exists())
        source = self.root / "too-many.obj"
        with source.open("w") as stream:
            for index in range(4001):
                stream.write(f"v {index} {index % 3} 0\n")
            for index in range(1, 3998, 3):
                stream.write(f"f {index} {index + 1} {index + 2}\n")
        with self.assertRaisesRegex(background.BackgroundError, "4,000 unique vertices"):
            background.import_model(source, self.config, self.assets)
        self.assertFalse(self.config.exists())

    def test_cli_targets_and_json_status(self):
        prefix = ["--config", str(self.config), "--assets", str(self.assets), "--no-notify"]
        for command in (["--workspace", "2", "ascii", "preset", "character-rain"],
                        ["--workspace", "3", "ascii", "builtin", "torus"],
                        ["flow", "create", "orbit", "--workspaces", "2,3", "--outputs", "HDMI-A-1,eDP-1", "--model-builtin", "sphere"],
                        ["--flow", "orbit", "interaction", "click", "ripple"],
                        ["--flow", "orbit", "grade", "highlight", "#FFAACC"]):
            self.assertEqual(background.main(prefix + command), 0)
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertEqual(background.main(prefix + ["status", "--json"]), 0)
        config = json.loads(output.getvalue())
        self.assertEqual(config["flows"]["orbit"]["wallpaper"]["interaction"]["click"], "ripple")
        self.assertEqual(config["flows"]["orbit"]["wallpaper"]["grade"]["highlight"], "#FFAACC")
        self.assertEqual(config["workspaces"]["2"]["animation"]["id"], "character-rain")

    def wallpaper_accepts(self, path):
        """Parse a written config with the wallpaper's own validator (BackgroundPolicy.js)."""
        policy = Path(__file__).with_name("qml") / "BackgroundPolicy.js"
        script = ("const fs=require('fs'),vm=require('vm');const c=vm.createContext({});"
                  "vm.runInContext(fs.readFileSync(process.argv[1],'utf8').replace(/^\\.pragma library\\s*\\n/,''),c);"
                  "const cfg=c.parseConfig(fs.readFileSync(process.argv[2],'utf8'));"
                  "const pick=id=>{const s=c.resolve(cfg,id);return [s.key,s.descriptor.name];};"
                  "console.log(JSON.stringify({1:pick(1),2:pick(2),3:pick(3),4:pick(4),5:pick(5)}));")
        result = subprocess.run(["node", "-e", script, str(policy), str(path)], capture_output=True, text=True, timeout=20)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    @unittest.skipUnless(shutil.which("node"), "node is not installed")
    def test_live_config_shape_resolves_and_settings_write_workspace_one(self):
        # The user's configuration on 2026-10-02: workspace 1 Ember Drift,
        # workspace 2 Plasma, Flow current-flow on 3 and 4.
        fixture = Path(__file__).with_name("qml") / "validation/fixtures/config-live-2026-10-02.json"
        self.config.parent.mkdir(parents=True)
        self.config.write_text(fixture.read_text())
        config = background.read_config(self.config, self.assets)
        self.assertEqual([background.resolved_descriptor(config, ws)["name"] for ws in (1, 2, 3, 4, 5)],
                         ["Ember Drift", "Plasma", "Flow Field", "Flow Field", "GoOSe Ember"])
        self.assertEqual(self.wallpaper_accepts(self.config), {
            "1": ["workspace:1", "Ember Drift"], "2": ["workspace:2", "Plasma"],
            "3": ["flow:current-flow", "Flow Field"], "4": ["flow:current-flow", "Flow Field"],
            "5": ["default:5", "GoOSe Ember"]})
        before = background.read_config(self.config, self.assets)
        # The command Settings > Backgrounds runs for workspace 1.
        prefix = ["--config", str(self.config), "--assets", str(self.assets), "--no-notify"]
        self.assertEqual(background.main(prefix + [
            "--workspace", "1", "ascii-options", "--preset", "plasma", "palette", "goose",
            "frame_interval_ms", "200", "resolution", "auto", "motion_rate", "0.1", "density", "0.33",
            "font_px", "20", "seed", "42", "scale", "1", "complexity", "2", "distortion", "1",
            "contrast", "1.2", "pattern", "classic", "charset", "dots"]), 0)
        after = background.read_config(self.config, self.assets)
        self.assertEqual(after["workspaces"]["1"]["animation"]["id"], "plasma")
        self.assertEqual(after["workspaces"]["2"], before["workspaces"]["2"])
        self.assertEqual(after["flows"], before["flows"])
        self.assertEqual(after["default"], before["default"])
        self.assertEqual(self.wallpaper_accepts(self.config)["1"], ["workspace:1", "Plasma"])

    def test_image_import_target_preserves_other_workspace_and_mode(self):
        background.ascii_preset(self.config, self.assets, "starfield", workspace=1)
        background.set_mode("visible", self.config, self.assets)
        source = self.root / "still.png"
        Image.new("RGB", (16, 16), "green").save(source)
        background.import_image(source, self.config, self.assets, workspace=2)
        config = background.read_config(self.config, self.assets)
        self.assertEqual(config["mode"], "visible")
        self.assertEqual(config["workspaces"]["1"]["animation"]["id"], "starfield")
        self.assertEqual(config["workspaces"]["2"]["animation"], {"kind": "none"})
        self.assertEqual(config["default"]["animation"], {"kind": "none"})

    def test_existing_3d_options_remain_valid_and_pose_persists_by_workspace(self):
        background.ascii_builtin(self.config, self.assets, "torus", workspace=7)
        original = background.read_config(self.config, self.assets)["workspaces"]["7"]["animation"]["options"]
        self.assertEqual(set(original), {"palette", "font_px", "spin_axis", "spin_deg_s", "zoom", "ramp", "grid"})
        self.assertEqual(original["spin_axis"], "y")
        legacy = background.read_config(self.config, self.assets)
        legacy["workspaces"]["7"]["animation"]["options"].pop("spin_axis")
        background.validate_config(legacy)
        background.validate_config(background.read_config(self.config, self.assets))
        for field, value in (("yaw_deg", "-135"), ("tilt_deg", "45"), ("roll_deg", "180"),
                             ("spin_axis", "xyz"), ("spin_deg_s", "-12.5"), ("zoom", "1.5"), ("ramp", " .:+#"),
                             ("light_x", "-0.5"), ("light_y", "0.2"), ("light_z", "0.9")):
            background.set_model(self.config, self.assets, field, value, workspace=7)
        options = background.read_config(self.config, self.assets)["workspaces"]["7"]["animation"]["options"]
        self.assertEqual(options["yaw_deg"], -135.0)
        self.assertEqual(options["tilt_deg"], 45.0)
        self.assertEqual(options["roll_deg"], 180.0)
        self.assertEqual(options["spin_axis"], "xyz")
        self.assertEqual(options["spin_deg_s"], -12.5)
        self.assertEqual(options["zoom"], 1.5)
        self.assertEqual(options["ramp"], " .:+#")
        self.assertEqual([options[field] for field in ("light_x", "light_y", "light_z")], [-0.5, 0.2, 0.9])
        self.assertEqual(json.loads(self.config.read_text())["workspaces"]["7"]["animation"]["options"], options)

    def test_3d_controls_reject_bad_values_atomically(self):
        background.ascii_builtin(self.config, self.assets, "cube", workspace=2)
        for field, value in (("yaw_deg", "181"), ("tilt_deg", "-90"), ("roll_deg", "-181"),
                             ("spin_deg_s", "31"), ("spin_deg_s", "-31"), ("spin_axis", "YX"),
                             ("spin_axis", ""), ("zoom", "0.1"), ("light_x", "1.1"),
                             ("ramp", "\x1b["), ("light_y", "nan")):
            with self.subTest(field=field):
                before = self.config.read_bytes()
                with self.assertRaises(background.BackgroundError):
                    background.set_model(self.config, self.assets, field, value, workspace=2)
                self.assertEqual(self.config.read_bytes(), before)
        for field in ("light_x", "light_y"):
            background.set_model(self.config, self.assets, field, "0", workspace=2)
        before = self.config.read_bytes()
        with self.assertRaisesRegex(background.BackgroundError, "cannot be zero"):
            background.set_model(self.config, self.assets, "light_z", "0", workspace=2)
        self.assertEqual(self.config.read_bytes(), before)
        with self.assertRaisesRegex(background.BackgroundError, "Select an ASCII 3D wallpaper"):
            background.set_model(self.config, self.assets, "yaw_deg", "10", workspace=3)
        self.assertNotIn("3", background.read_config(self.config, self.assets)["workspaces"])

    def test_model_options_select_and_update_in_one_validated_write(self):
        background.ascii_preset(self.config, self.assets, "plasma", workspace=7)
        with mock.patch.object(background, "atomic_config", wraps=background.atomic_config) as write:
            selected = background.set_model_options(self.config, self.assets,
                                                    ["spin_axis", "xy", "spin_deg_s", "-12", "yaw_deg", "40"],
                                                    workspace=7, builtin_name="cube")
            self.assertEqual(write.call_count, 1)
        animation = selected["workspaces"]["7"]["animation"]
        self.assertEqual(animation["model"], {"kind": "builtin", "id": "cube"})
        self.assertEqual(animation["options"]["spin_axis"], "xy")
        self.assertEqual(animation["options"]["spin_deg_s"], -12.0)
        self.assertEqual(animation["options"]["yaw_deg"], 40.0)
        with mock.patch.object(background, "atomic_config", wraps=background.atomic_config) as write:
            updated = background.set_model_options(self.config, self.assets,
                                                   ["spin_axis", "z", "spin_deg_s", "0"], workspace=7)
            self.assertEqual(write.call_count, 1)
        self.assertEqual(updated["workspaces"]["7"]["animation"]["model"], animation["model"])
        self.assertEqual(updated["workspaces"]["7"]["animation"]["options"]["yaw_deg"], 40.0)
        self.assertEqual(updated["workspaces"]["7"]["animation"]["options"]["spin_deg_s"], 0.0)

    def test_model_options_invalid_pairs_leave_config_untouched(self):
        background.ascii_builtin(self.config, self.assets, "torus", workspace=2)
        for pairs in (["spin_axis"], ["spin_axis", "x", "spin_axis", "y"],
                      ["spin_axis", "yx"], ["spin_deg_s", "-31"],
                      ["spin_axis", "xz", "light_x", "0", "light_y", "0", "light_z", "0"]):
            with self.subTest(pairs=pairs):
                before = self.config.read_bytes()
                with self.assertRaises(background.BackgroundError):
                    background.set_model_options(self.config, self.assets, pairs, workspace=2)
                self.assertEqual(self.config.read_bytes(), before)
        before = self.config.read_bytes()
        with self.assertRaisesRegex(background.BackgroundError, "Select an ASCII 3D wallpaper"):
            background.set_model_options(self.config, self.assets, ["spin_axis", "x"], workspace=3)
        self.assertEqual(self.config.read_bytes(), before)

    def test_cli_model_flow_target_and_invalid_target(self):
        background.create_flow(self.config, self.assets, "orbit", [2, 3], ["HDMI-A-1", "eDP-1"], model_builtin="torus")
        prefix = ["--config", str(self.config), "--assets", str(self.assets), "--no-notify"]
        self.assertEqual(background.main(prefix + ["--workspace", "5", "ascii", "builtin", "cube"]), 0)
        self.assertEqual(background.main(prefix + ["--workspace", "5", "model", "tilt_deg", "-30"]), 0)
        self.assertEqual(background.main(prefix + ["--workspace", "5", "model", "spin_axis", "xz"]), 0)
        self.assertEqual(background.main(prefix + ["--workspace", "5", "model", "spin_deg_s", "-8"]), 0)
        self.assertEqual(background.main(prefix + ["--flow", "orbit", "model", "yaw_deg", "45"]), 0)
        self.assertEqual(background.main(prefix + ["--flow", "orbit", "model", "spin_axis", "z"]), 0)
        self.assertEqual(background.main(prefix + ["--flow", "orbit", "model", "light_x", "0.1"]), 0)
        self.assertEqual(background.main(prefix + ["--flow", "orbit", "model-options",
                                                     "spin_axis", "xy", "spin_deg_s", "-18"]), 0)
        self.assertEqual(background.main(prefix + ["--workspace", "6", "model-options", "--builtin", "goose",
                                                     "spin_axis", "yz", "spin_deg_s", "-6"]), 0)
        config = background.read_config(self.config, self.assets)
        self.assertEqual(config["workspaces"]["5"]["animation"]["options"]["tilt_deg"], -30.0)
        self.assertEqual(config["workspaces"]["5"]["animation"]["options"]["spin_axis"], "xz")
        self.assertEqual(config["workspaces"]["5"]["animation"]["options"]["spin_deg_s"], -8.0)
        self.assertEqual(config["flows"]["orbit"]["wallpaper"]["animation"]["options"]["yaw_deg"], 45.0)
        self.assertEqual(config["flows"]["orbit"]["wallpaper"]["animation"]["options"]["spin_axis"], "xy")
        self.assertEqual(config["flows"]["orbit"]["wallpaper"]["animation"]["options"]["spin_deg_s"], -18.0)
        self.assertEqual(config["flows"]["orbit"]["wallpaper"]["animation"]["options"]["light_x"], 0.1)
        self.assertEqual(config["workspaces"]["6"]["animation"]["model"]["id"], "goose")
        self.assertEqual(config["workspaces"]["6"]["animation"]["options"]["spin_axis"], "yz")
        before = self.config.read_bytes()
        stderr = io.StringIO()
        with redirect_stderr(stderr):
            self.assertEqual(background.main(prefix + ["--flow", "orbit", "model", "zoom", "infinite"]), 1)
        self.assertIn("requires a number", stderr.getvalue())
        self.assertEqual(self.config.read_bytes(), before)


if __name__ == "__main__":
    unittest.main()
