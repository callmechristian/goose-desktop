#!/usr/bin/env python3
"""Prepare bounded local wallpaper assets and update the desktop background."""

from __future__ import annotations

import argparse
import copy
import base64
import binascii
import hashlib
import json
import math
import os
from pathlib import Path
import resource
import stat
import struct
import subprocess
import sys
import tempfile
import unicodedata

VERSION = 3
PIPELINE = "background-v1"
MAX_SOURCE_BYTES = 64 * 1024 * 1024
MAX_SOURCE_DIMENSION = 4096
MAX_SOURCE_FRAMES = 600
MAX_DECODED_PIXELS = 1_500_000_000
MAX_DURATION_MS = 20_000
MAX_OUTPUT_BYTES = 128 * 1024 * 1024
WORKER_TIMEOUT = 90
GIF_SIZE = (960, 540)
STATIC_SIZE = (3840, 2160)
# GIF delays are multiples of 10 ms. 90 ms is the smallest delay <= 12 fps.
MIN_FRAME_MS = 90
MODES = {"empty", "visible", "off"}
PRESETS = {"character-rain", "ember-drift", "starfield", "flow-field", "plasma"}
BUILTIN_MODELS = {"torus", "sphere", "cube", "goose"}
PALETTES = {"goose", "ember", "amber", "aurora", "cyan", "mono"}
ASCII_PATTERNS = {"classic", "waves", "ripple", "spiral", "vortex", "interference",
                  "checkerboard", "diamond", "kaleidoscope", "matrix", "metaballs",
                  "moire", "pulse", "tunnel", "warp"}
ASCII_CHARSETS = {"classic", "dense", "minimal", "dots"}
ASCII_OPTION_REQUIRED = {"palette", "motion_rate", "density", "font_px", "seed"}
ASCII_PLASMA_FIELDS = {"pattern", "scale", "complexity", "distortion", "contrast", "charset"}
ASCII_OPTION_FIELDS = ASCII_OPTION_REQUIRED | ASCII_PLASMA_FIELDS | {"grid"}
GRID_MODES = {"auto", "low", "high", "custom"}
MIN_ANIMATION_INTERVAL_MS = 84
MAX_ANIMATION_INTERVAL_MS = 60_000
MAX_CONFIG_BYTES = 256 * 1024
MAX_ASCII_BYTES = 16 * 1024 * 1024
MAX_MODEL_BYTES = 32 * 1024 * 1024
MAX_RENDER_VERTICES = 4000
MAX_RENDER_FACES = 8000
MAX_RENDER_MESH_BYTES = 2 * 1024 * 1024
GRADE_FIELDS = {"shadow", "midtone", "highlight", "exposure", "contrast", "saturation", "temperature", "glow"}
INTERACTION_FIELDS = {"level", "input_mode", "cursor", "click", "drag", "radius", "strength", "decay_ms"}
SPIN_AXES = {"x", "y", "z", "xy", "xz", "yz", "xyz"}
MODEL_FIELDS = {"yaw_deg", "tilt_deg", "roll_deg", "spin_axis", "spin_deg_s", "zoom", "ramp",
                "light_x", "light_y", "light_z"}
MODEL_LIGHT_DEFAULTS = {"light_x": -0.38, "light_y": 0.55, "light_z": 0.74}


class BackgroundError(ValueError):
    pass


def safe_text(value):
    return "".join(c for c in str(value) if not unicodedata.category(c).startswith("C"))


def default_config():
    return Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "xhr1s-backgrounds/config.json"


def default_assets():
    return Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share") / "xhr1s-backgrounds"


def private_directory(path):
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid():
        raise BackgroundError("Background storage must be a directory owned by this user, without a symlink.")


def default_grade():
    return {"shadow": "#000000", "midtone": "#808080", "highlight": "#FFFFFF",
            "exposure": 0.0, "contrast": 1.0, "saturation": 1.0, "temperature": 0.0, "glow": 0.0}


def default_interaction():
    return {"level": "off", "input_mode": "passive", "cursor": "none", "click": "none",
            "drag": "none", "radius": 120, "strength": 0.5, "decay_ms": 600}


def descriptor(name, poster, animation=None):
    return {"name": name, "poster": str(poster), "animation": animation or {"kind": "none"},
            "grade": default_grade(), "interaction": default_interaction()}


def _source_identity(wall):
    """Identify the selected scene independently of its editable controls."""
    animation = wall["animation"]
    kind = animation["kind"]
    if kind == "none":
        return kind, wall["poster"]
    if kind in {"gif", "ascii-file"}:
        return kind, animation["path"]
    if kind == "ascii-preset":
        return kind, animation["id"]
    model = animation["model"]
    return kind, model["kind"], model.get("id", model.get("path"))


def _select_source(wall, *, name, animation, poster=None, preserve_animation_if_same=True):
    """A different scene starts with neutral grade and disabled interaction."""
    previous = _source_identity(wall)
    chosen = {"name": name, "animation": animation,
              "poster": str(poster) if poster is not None else wall["poster"]}
    changed = previous != _source_identity(chosen)
    if not changed and preserve_animation_if_same:
        chosen["animation"] = wall["animation"]
    wall.update(chosen)
    if changed:
        wall["grade"] = default_grade()
        wall["interaction"] = default_interaction()
    return changed


def initial_config(assets):
    return {"version": VERSION, "mode": "empty", "default": descriptor("Aurora", assets / "dark-aurora.svg"),
            "workspaces": {}, "flows": {}, "paused_workspaces": []}


def _keys(value, expected, label):
    if not isinstance(value, dict) or set(value) != set(expected):
        raise BackgroundError(f"{label} has unsupported fields.")


def _number(value, low, high, label):
    if type(value) not in (int, float) or not low <= value <= high or not math.isfinite(value):
        raise BackgroundError(f"{label} must be between {low} and {high}.")


def _path(value, label):
    if not isinstance(value, str) or not value or safe_text(value) != value or not Path(value).is_absolute():
        raise BackgroundError(f"{label} must use an absolute local file path.")


def validate_grade(grade):
    _keys(grade, GRADE_FIELDS, "Color grade")
    for field in ("shadow", "midtone", "highlight"):
        color = grade[field]
        if not isinstance(color, str) or len(color) != 7 or color[0] != "#" or any(c not in "0123456789ABCDEFabcdef" for c in color[1:]):
            raise BackgroundError(f"Color grade {field} must be #RRGGBB.")
    for field, bounds in {"exposure": (-2, 2), "contrast": (0, 2), "saturation": (0, 2),
                          "temperature": (-1, 1), "glow": (0, 1)}.items():
        _number(grade[field], *bounds, f"Color grade {field}")


def validate_interaction(interaction):
    _keys(interaction, INTERACTION_FIELDS, "Interaction")
    choices = {"level": {"off", "subtle", "playful"}, "input_mode": {"passive", "desktop"},
               "cursor": {"attract", "repel", "tilt", "light", "trail", "none"},
               "click": {"ripple", "burst", "none"}, "drag": {"trail", "spin", "none"}}
    for field, allowed in choices.items():
        if not isinstance(interaction[field], str) or interaction[field] not in allowed:
            raise BackgroundError(f"Interaction {field} is unsupported.")
    _number(interaction["radius"], 16, 800, "Interaction radius")
    _number(interaction["strength"], 0, 1, "Interaction strength")
    if type(interaction["decay_ms"]) is not int or not 100 <= interaction["decay_ms"] <= 5000:
        raise BackgroundError("Interaction decay_ms must be between 100 and 5000.")
    if interaction["input_mode"] == "passive" and (interaction["click"] != "none" or interaction["drag"] != "none"):
        raise BackgroundError("Click and drag effects require desktop input mode.")


def validate_grid(grid, heavy):
    if (not isinstance(grid, dict) or not isinstance(grid.get("mode"), str)
            or grid["mode"] not in GRID_MODES):
        raise BackgroundError("ASCII grid resolution is invalid.")
    if grid["mode"] == "custom":
        _keys(grid, {"mode", "cols", "rows"}, "Custom ASCII grid")
        cols, rows = grid["cols"], grid["rows"]
        maximum = 12_000 if heavy else 20_000
        if (type(cols) is not int or type(rows) is not int or not 16 <= cols <= 340
                or not 8 <= rows <= 130 or cols * rows > maximum):
            raise BackgroundError(f"Custom ASCII grid must be 16–340 columns, 8–130 rows, and at most {maximum} cells.")
    else:
        _keys(grid, {"mode"}, "ASCII grid")


def validate_frame_interval(animation):
    if "frame_interval_ms" in animation:
        value = animation["frame_interval_ms"]
        if type(value) is not int or not MIN_ANIMATION_INTERVAL_MS <= value <= MAX_ANIMATION_INTERVAL_MS:
            raise BackgroundError("Frame interval must be 84–60000 milliseconds.")


def validate_animation(animation):
    if not isinstance(animation, dict) or "kind" not in animation:
        raise BackgroundError("Wallpaper animation is invalid.")
    kind = animation["kind"]
    if not isinstance(kind, str):
        raise BackgroundError("Wallpaper animation kind is invalid.")
    if kind == "none":
        _keys(animation, {"kind"}, "Static wallpaper")
    elif kind in {"gif", "ascii-file"}:
        if set(animation) not in ({"kind", "path"}, {"kind", "path", "frame_interval_ms"}):
            raise BackgroundError("File animation has unsupported fields.")
        _path(animation["path"], "Animation")
        validate_frame_interval(animation)
    elif kind == "ascii-preset":
        if set(animation) not in ({"kind", "id", "options"}, {"kind", "id", "options", "frame_interval_ms"}):
            raise BackgroundError("ASCII preset has unsupported fields.")
        validate_frame_interval(animation)
        if not isinstance(animation["id"], str) or animation["id"] not in PRESETS:
            raise BackgroundError("Unknown ASCII preset.")
        options = animation["options"]
        if not isinstance(options, dict) or not ASCII_OPTION_REQUIRED.issubset(options) or set(options) - ASCII_OPTION_FIELDS:
            raise BackgroundError("ASCII preset options have unsupported or missing fields.")
        if animation["id"] != "plasma" and set(options) & ASCII_PLASMA_FIELDS:
            raise BackgroundError("Plasma controls require the Plasma preset.")
        if not isinstance(options["palette"], str) or options["palette"] not in PALETTES:
            raise BackgroundError("Unknown ASCII palette.")
        _number(options["motion_rate"], 0, 4, "ASCII motion rate")
        _number(options["density"], 0, 1, "ASCII density")
        if type(options["font_px"]) is not int or not 8 <= options["font_px"] <= 48:
            raise BackgroundError("ASCII font size must be 8–48 pixels.")
        if "grid" in options:
            validate_grid(options["grid"], animation["id"] in {"plasma", "flow-field"})
        if type(options["seed"]) is not int or not 0 <= options["seed"] <= 0xFFFFFFFF:
            raise BackgroundError("ASCII seed must be an unsigned 32-bit integer.")
        if "pattern" in options and (not isinstance(options["pattern"], str) or options["pattern"] not in ASCII_PATTERNS):
            raise BackgroundError("Unknown ASCII pattern.")
        if "scale" in options:
            _number(options["scale"], 0.25, 3, "ASCII scale")
        if "complexity" in options and (type(options["complexity"]) is not int or not 1 <= options["complexity"] <= 8):
            raise BackgroundError("ASCII complexity must be 1–8.")
        if "distortion" in options:
            _number(options["distortion"], 0, 1, "ASCII distortion")
        if "contrast" in options:
            _number(options["contrast"], 0.5, 2, "ASCII contrast")
        if "charset" in options and (not isinstance(options["charset"], str) or options["charset"] not in ASCII_CHARSETS):
            raise BackgroundError("Unknown ASCII charset.")
    elif kind == "ascii-3d":
        if set(animation) not in ({"kind", "model", "options"}, {"kind", "model", "options", "frame_interval_ms"}):
            raise BackgroundError("ASCII 3D animation has unsupported fields.")
        validate_frame_interval(animation)
        model = animation["model"]
        if not isinstance(model, dict) or "kind" not in model:
            raise BackgroundError("ASCII 3D model is invalid.")
        if model["kind"] == "builtin":
            _keys(model, {"kind", "id"}, "Built-in 3D model")
            if not isinstance(model["id"], str) or model["id"] not in BUILTIN_MODELS:
                raise BackgroundError("Unknown built-in 3D model.")
        elif model["kind"] == "prepared":
            _keys(model, {"kind", "path"}, "Prepared 3D model")
            _path(model["path"], "Prepared 3D model")
        else:
            raise BackgroundError("Unsupported 3D model kind.")
        options = animation["options"]
        required = {"palette", "font_px", "spin_deg_s", "zoom", "ramp"}
        optional = {"yaw_deg", "tilt_deg", "roll_deg", "spin_axis", "light_x", "light_y", "light_z", "grid"}
        if not isinstance(options, dict) or not required.issubset(options) or set(options) - required - optional:
            raise BackgroundError("ASCII 3D options have unsupported or missing fields.")
        if not isinstance(options["palette"], str) or options["palette"] not in PALETTES:
            raise BackgroundError("Unknown ASCII palette.")
        if type(options["font_px"]) is not int or not 8 <= options["font_px"] <= 48:
            raise BackgroundError("ASCII font size must be 8–48 pixels.")
        if "grid" in options:
            validate_grid(options["grid"], True)
        if "spin_axis" in options and (not isinstance(options["spin_axis"], str) or options["spin_axis"] not in SPIN_AXES):
            raise BackgroundError("3D spin axis must be x, y, z, xy, xz, yz or xyz.")
        _number(options["spin_deg_s"], -30, 30, "3D spin")
        _number(options["zoom"], 0.5, 2, "3D zoom")
        for field, bounds in {"yaw_deg": (-180, 180), "tilt_deg": (-89, 89),
                              "roll_deg": (-180, 180), "light_x": (-1, 1),
                              "light_y": (-1, 1), "light_z": (-1, 1)}.items():
            if field in options:
                _number(options[field], *bounds, f"3D {field}")
        light = [options.get(field, MODEL_LIGHT_DEFAULTS[field]) for field in ("light_x", "light_y", "light_z")]
        if sum(component * component for component in light) < 1e-6:
            raise BackgroundError("3D light direction cannot be zero.")
        ramp = options["ramp"]
        if not isinstance(ramp, str) or not 2 <= len(ramp) <= 16 or any(not 32 <= ord(c) <= 126 for c in ramp):
            raise BackgroundError("3D character ramp must have 2–16 printable ASCII characters.")
    else:
        raise BackgroundError("Unsupported wallpaper animation kind.")


def validate_descriptor(value):
    _keys(value, {"name", "poster", "animation", "grade", "interaction"}, "Wallpaper")
    if not isinstance(value["name"], str) or not 1 <= len(value["name"]) <= 100 or safe_text(value["name"]) != value["name"]:
        raise BackgroundError("Wallpaper name is invalid.")
    _path(value["poster"], "Poster")
    validate_animation(value["animation"])
    validate_grade(value["grade"])
    validate_interaction(value["interaction"])
    if value["animation"]["kind"] in {"none", "gif"} and (value["interaction"]["cursor"] != "none" or
                                                               value["interaction"]["drag"] != "none"):
        raise BackgroundError("Cursor and drag effects need an ASCII wallpaper; raster wallpapers support desktop clicks only.")


def validate_config(config):
    required = {"version", "mode", "default", "workspaces", "flows"}
    if not isinstance(config, dict) or not required.issubset(config) or set(config) - required - {"paused_workspaces"}:
        raise BackgroundError("Background settings have unsupported fields.")
    if type(config["version"]) is not int or config["version"] != VERSION:
        raise BackgroundError("Background settings have an unsupported version.")
    if not isinstance(config["mode"], str) or config["mode"] not in MODES:
        raise BackgroundError("Background animation mode must be empty, visible or off.")
    paused = config.get("paused_workspaces", [])
    if (not isinstance(paused, list) or len(paused) > 128 or
            any(type(workspace) is not int or not 1 <= workspace <= 999 for workspace in paused) or
            len(set(paused)) != len(paused)):
        raise BackgroundError("Paused workspaces must be at most 128 distinct regular workspace IDs (1–999).")
    validate_descriptor(config["default"])
    workspaces = config["workspaces"]
    if not isinstance(workspaces, dict) or len(workspaces) > 128:
        raise BackgroundError("Background settings exceed 128 workspace overrides.")
    for key, value in workspaces.items():
        if not isinstance(key, str) or not key.isascii() or not key.isdigit() or str(int(key)) != key or not 1 <= int(key) <= 999:
            raise BackgroundError("Workspace IDs must be 1–999.")
        validate_descriptor(value)
    flows = config["flows"]
    if not isinstance(flows, dict) or len(flows) > 16:
        raise BackgroundError("Background settings exceed 16 Flow groups.")
    members = set()
    for flow_id, flow in flows.items():
        if not isinstance(flow_id, str) or not 1 <= len(flow_id) <= 40 or any(c not in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-" for c in flow_id):
            raise BackgroundError("Flow IDs must be 1–40 letters, digits, hyphens or underscores.")
        _keys(flow, {"workspace_ids", "output_slots", "wallpaper"}, "Flow group")
        ids = flow["workspace_ids"]
        if not isinstance(ids, list) or not 2 <= len(ids) <= 16 or any(type(i) is not int or not 1 <= i <= 999 for i in ids) or len(set(ids)) != len(ids):
            raise BackgroundError("Flow needs 2–16 distinct regular workspace IDs.")
        if members.intersection(ids):
            raise BackgroundError("A workspace can belong to only one Flow group.")
        members.update(ids)
        slots = flow["output_slots"]
        if not isinstance(slots, dict) or set(slots) != {str(i) for i in ids}:
            raise BackgroundError("Flow output slots must match its workspace IDs.")
        connectors = set()
        for slot in slots.values():
            if not isinstance(slot, dict) or set(slot) not in ({"connector"}, {"connector", "identity"}):
                raise BackgroundError("Flow output slot has unsupported fields.")
            connector = slot["connector"]
            if not isinstance(connector, str) or not 1 <= len(connector) <= 80 or safe_text(connector) != connector:
                raise BackgroundError("Flow connector is invalid.")
            if "identity" in slot and (not isinstance(slot["identity"], str) or not 1 <= len(slot["identity"]) <= 160 or safe_text(slot["identity"]) != slot["identity"]):
                raise BackgroundError("Flow monitor identity is invalid.")
            if connector in connectors:
                raise BackgroundError("Flow output slots must use distinct connectors.")
            connectors.add(connector)
        validate_descriptor(flow["wallpaper"])
    # Existing v2 settings may omit this optional field. Normalize in memory so
    # status consumers can always use the same shape without rewriting a file.
    config.setdefault("paused_workspaces", [])
    return config


def migrate_v1(config):
    _keys(config, {"version", "name", "poster", "animation", "mode"}, "Version 1 settings")
    if type(config["version"]) is not int or config["version"] != 1 or not isinstance(config["mode"], str) or config["mode"] not in MODES:
        raise BackgroundError("Background settings have an unsupported version.")
    if not isinstance(config["animation"], str):
        raise BackgroundError("Version 1 animation path is invalid.")
    animation = {"kind": "gif", "path": config["animation"]} if config["animation"] else {"kind": "none"}
    migrated = {"version": VERSION, "mode": config["mode"],
                "default": descriptor(config["name"], config["poster"], animation),
                "workspaces": {}, "flows": {}, "paused_workspaces": []}
    return validate_config(migrated)


def migrate_v2(config):
    """Validate old option boundaries, then retain its font/grid appearance."""
    if type(config.get("version")) is not int or config["version"] != 2:
        raise BackgroundError("Background settings have an unsupported version.")
    migrated = copy.deepcopy(config)
    migrated["version"] = VERSION
    walls = [migrated.get("default")]
    if isinstance(migrated.get("workspaces"), dict):
        walls.extend(migrated["workspaces"].values())
    if isinstance(migrated.get("flows"), dict):
        walls.extend(group.get("wallpaper") for group in migrated["flows"].values()
                     if isinstance(group, dict))
    for wall in walls:
        if not isinstance(wall, dict) or not isinstance(wall.get("animation"), dict):
            continue
        animation = wall["animation"]
        kind = animation.get("kind")
        if kind == "ascii-preset":
            if set(animation) != {"kind", "id", "options"} or not isinstance(animation.get("options"), dict):
                raise BackgroundError("Invalid version 2 ASCII preset.")
            options = animation["options"]
            old_required = {"palette", "speed", "density", "font_px", "seed"}
            if not old_required.issubset(options) or set(options) - old_required - ASCII_PLASMA_FIELDS:
                raise BackgroundError("Invalid version 2 ASCII options.")
            _number(options["speed"], 0.25, 2, "Version 2 ASCII speed")
            if type(options["font_px"]) is not int or not 18 <= options["font_px"] <= 28:
                raise BackgroundError("Invalid version 2 ASCII font size.")
            options["motion_rate"] = options.pop("speed")
        elif kind == "ascii-3d":
            if set(animation) != {"kind", "model", "options"} or not isinstance(animation.get("options"), dict):
                raise BackgroundError("Invalid version 2 ASCII 3D animation.")
            options = animation["options"]
            if "grid" in options or type(options.get("font_px")) is not int or not 18 <= options["font_px"] <= 28:
                raise BackgroundError("Invalid version 2 ASCII 3D options.")
        elif kind in {"gif", "ascii-file"} and set(animation) != {"kind", "path"}:
            raise BackgroundError("Invalid version 2 file animation.")
        elif kind == "none" and set(animation) != {"kind"}:
            raise BackgroundError("Invalid version 2 static wallpaper.")
    return validate_config(migrated)


def _unique_pairs(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise BackgroundError(f"Duplicate JSON key: {key}")
        result[key] = value
    return result


def _read_one(path):
    with path.open("rb") as stream:
        raw = stream.read(MAX_CONFIG_BYTES + 1)
    if len(raw) > MAX_CONFIG_BYTES:
        raise BackgroundError("Background settings are too large.")
    try:
        config = json.loads(raw, object_pairs_hook=_unique_pairs)
    except (ValueError, UnicodeError, RecursionError) as exc:
        raise BackgroundError("Background settings could not be read.") from exc
    if isinstance(config, dict) and config.get("version") == 1:
        return migrate_v1(config)
    if isinstance(config, dict) and config.get("version") == 2:
        return migrate_v2(config)
    return validate_config(config)


def read_config(path, assets):
    try:
        return _read_one(path)
    except FileNotFoundError:
        try:
            return _read_one(path.with_name("config.last-good.json"))
        except FileNotFoundError:
            return initial_config(assets)
        except (BackgroundError, OSError):
            raise BackgroundError("Background settings are missing and the last-good copy is invalid.")
    except (BackgroundError, OSError):
        try:
            return _read_one(path.with_name("config.last-good.json"))
        except (BackgroundError, OSError):
            raise BackgroundError("Background settings are invalid and no usable last-good copy exists.")


def atomic_config(path, config):
    validate_config(config)
    serialized = json.dumps(config, ensure_ascii=False, indent=2) + "\n"
    if len(serialized.encode("utf-8")) > MAX_CONFIG_BYTES:
        raise BackgroundError("Background settings exceed 256 KiB.")
    private_directory(path.parent)
    if path.is_symlink() or (path.exists() and not path.is_file()):
        raise BackgroundError("Refusing to replace an unexpected background settings path.")
    backup = path.with_name("config.last-good.json")
    if backup.is_symlink() or (backup.exists() and not backup.is_file()):
        raise BackgroundError("Refusing to replace an unexpected background backup path.")
    _atomic_json(backup, serialized)
    _atomic_json(path, serialized)


def _atomic_json(path, serialized):
    file_descriptor, temporary = tempfile.mkstemp(prefix=".config-", dir=path.parent)
    try:
        with os.fdopen(file_descriptor, "w", encoding="utf-8") as stream:
            stream.write(serialized)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
        directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        Path(temporary).unlink(missing_ok=True)


def snapshot_source(source, destination, maximum=MAX_SOURCE_BYTES, pipeline=PIPELINE):
    """Copy a bounded regular file; hashing the copy prevents source TOCTOU."""
    try:
        source = source.expanduser().absolute()
        if source.is_symlink():
            raise BackgroundError("Choose a regular local file, not a symlink.")
        source.lstat()
    except (OSError, RuntimeError) as exc:
        raise BackgroundError("Choose an existing local file.") from exc
    descriptor = os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    digest = hashlib.sha256((pipeline + "\0").encode())
    try:
        info = os.fstat(descriptor)
        if not stat.S_ISREG(info.st_mode):
            raise BackgroundError("Choose a regular local file.")
        if info.st_size > maximum:
            raise BackgroundError(f"The source exceeds {maximum // (1024 * 1024)} MiB.")
        total = 0
        with os.fdopen(descriptor, "rb", closefd=False) as reader, destination.open("xb") as writer:
            while chunk := reader.read(1024 * 1024):
                total += len(chunk)
                if total > maximum:
                    raise BackgroundError(f"The source exceeds {maximum // (1024 * 1024)} MiB.")
                writer.write(chunk)
                digest.update(chunk)
        if total == 0:
            raise BackgroundError("The selected file is empty.")
    finally:
        os.close(descriptor)
    return digest.hexdigest(), source


def frame_schedule(duration_ms):
    """Even frame spacing, exact GIF tick duration and no playback slowdown."""
    ticks = max(1, round(duration_ms / 10))
    count = max(1, (ticks * 10) // MIN_FRAME_MS)
    base, remainder = divmod(ticks, count)
    durations = [(base + (1 if i < remainder else 0)) * 10 for i in range(count)]
    timestamps, elapsed = [], 0
    for duration in durations:
        timestamps.append(elapsed)
        elapsed += duration
    return timestamps, durations


def check_size(size):
    if not all(0 < dimension <= MAX_SOURCE_DIMENSION for dimension in size):
        raise BackgroundError("Source dimensions exceed 4096 × 4096. Resize the image before importing.")


def prepare(source, output):
    """Runs only in the bounded worker; Pillow never handles imports in the UI."""
    from PIL import Image, ImageOps, UnidentifiedImageError

    Image.MAX_IMAGE_PIXELS = MAX_SOURCE_DIMENSION ** 2
    output.mkdir(mode=0o700)
    try:
        with Image.open(source) as image:
            if image.format not in {"PNG", "JPEG", "WEBP", "GIF"}:
                raise BackgroundError("Choose a PNG, JPEG, WebP or GIF image.")
            check_size(image.size)
            source_format = image.format
            animated = getattr(image, "is_animated", False)
            if animated and source_format != "GIF":
                raise BackgroundError("Animated PNG/WebP is not supported yet. Convert it to a GIF before importing.")
            if not animated:
                image.load()
                poster = ImageOps.exif_transpose(image).convert("RGBA")
                poster.thumbnail(STATIC_SIZE, Image.Resampling.LANCZOS)
                poster.info.clear()
                poster.save(output / "poster.png", format="PNG")
                return {"width": poster.width, "height": poster.height, "frames": 1, "duration_ms": 0, "animation": False}

            canvas = image.size
            source_durations = []
            work = 0
            total_duration = 0
            for index in range(MAX_SOURCE_FRAMES + 1):
                try:
                    image.seek(index)
                except EOFError:
                    break
                check_size(image.size)
                if image.size != canvas:
                    raise BackgroundError("The GIF changes its canvas dimensions; re-export it before importing.")
                if index >= MAX_SOURCE_FRAMES:
                    raise BackgroundError("The GIF exceeds 600 source frames. Reduce its frame rate before importing.")
                work += image.width * image.height
                if work > MAX_DECODED_PIXELS:
                    raise BackgroundError("This GIF needs too much decoding work. Reduce its dimensions or frame rate before importing.")
                delay = image.info.get("duration", 100)
                delay = int(delay) if isinstance(delay, (int, float)) and math.isfinite(delay) else 100
                if delay <= 0:
                    delay = 100
                total_duration += delay
                if total_duration > MAX_DURATION_MS:
                    raise BackgroundError("The GIF is longer than 20 seconds. Trim the loop before importing; no partial loop was saved.")
                source_durations.append(delay)
                image.load()

        if total_duration < MIN_FRAME_MS * 2:
            raise BackgroundError("This GIF loop is shorter than 0.18 seconds. Use a longer loop to preserve animation within the 12 fps limit.")
        timestamps, output_durations = frame_schedule(total_duration)
        frames = []
        wanted = 0
        elapsed = 0
        with Image.open(source) as image:
            for index, delay in enumerate(source_durations):
                image.seek(index)
                if wanted >= len(timestamps):
                    break
                if timestamps[wanted] >= elapsed + delay:
                    elapsed += delay
                    continue
                rgba = image.convert("RGBA")
                if not frames:
                    poster = rgba.copy()
                    poster.thumbnail(STATIC_SIZE, Image.Resampling.LANCZOS)
                    poster.info.clear()
                    poster.save(output / "poster.png", format="PNG")
                    poster.close()
                rgba.thumbnail(GIF_SIZE, Image.Resampling.LANCZOS)
                # A palette frame is four times smaller than retained RGBA.
                # Reserve index 255 for transparency and use complete frames.
                palette = rgba.convert("RGB").quantize(colors=255, method=Image.Quantize.FASTOCTREE)
                colors = palette.getpalette()
                palette.putpalette(colors[:765] + [0] * (768 - min(765, len(colors))))
                palette.paste(255, mask=rgba.getchannel("A").point(lambda alpha: 255 if alpha < 128 else 0))
                palette.info["transparency"] = 255
                while wanted < len(timestamps) and timestamps[wanted] < elapsed + delay:
                    frames.append(palette.copy())
                    wanted += 1
                elapsed += delay

        if not frames:
            raise BackgroundError("No playable GIF frames were found.")
        if len(frames) > 1:
            frames[0].save(output / "animation.gif", format="GIF", save_all=True,
                           append_images=frames[1:], duration=output_durations,
                           loop=0, disposal=2, transparency=255, optimize=False)
            # Pillow may merge identical samples. Validate the actual output.
            with Image.open(output / "animation.gif") as result:
                durations = []
                for index in range(len(frames)):
                    try:
                        result.seek(index)
                    except EOFError:
                        break
                    result.load()
                    durations.append(result.info.get("duration", 0))
                if len(durations) > 1 and (min(durations) < MIN_FRAME_MS or abs(sum(durations) - total_duration) > 10):
                    raise BackgroundError("The GIF could not be prepared at the required frame rate and duration.")
            if len(durations) > 1:
                return {"width": frames[0].width, "height": frames[0].height, "frames": len(durations),
                        "duration_ms": sum(durations), "animation": True}
            (output / "animation.gif").unlink()
        return {"width": frames[0].width, "height": frames[0].height, "frames": 1, "duration_ms": 0, "animation": False}
    except (UnidentifiedImageError, Image.DecompressionBombError, Image.DecompressionBombWarning, EOFError, OSError) as exc:
        raise BackgroundError("The image is unsupported, damaged or exceeds decoding limits. The previous background was kept.") from exc


def worker(source, output):
    # These limits apply only to this import process, never the panel/session.
    resource.setrlimit(resource.RLIMIT_AS, (1536 * 1024 * 1024, 1536 * 1024 * 1024))
    resource.setrlimit(resource.RLIMIT_CPU, (60, 65))
    resource.setrlimit(resource.RLIMIT_FSIZE, (MAX_OUTPUT_BYTES, MAX_OUTPUT_BYTES))
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    try:
        result = prepare(source, output)
        print(json.dumps({"ok": True, "result": result}))
        return 0
    except (BackgroundError, MemoryError, ValueError) as exc:
        message = str(exc) if not isinstance(exc, MemoryError) else "The image needs too much memory. Reduce its size before importing."
        print(json.dumps({"ok": False, "error": safe_text(message)[:500]}))
        return 1


def _target_descriptor(config, workspace=None, flow=None):
    if flow is not None:
        if flow not in config["flows"]:
            raise BackgroundError("Unknown Flow group.")
        return config["flows"][flow]["wallpaper"]
    if workspace is None:
        return config["default"]
    key = str(workspace)
    if not key.isascii() or not key.isdigit() or str(int(key)) != key or not 1 <= int(key) <= 999:
        raise BackgroundError("Workspace IDs must be 1–999.")
    if key not in config["workspaces"]:
        config["workspaces"][key] = copy.deepcopy(config["default"])
    for flow_id, group in list(config["flows"].items()):
        if int(key) in group["workspace_ids"]:
            group["workspace_ids"].remove(int(key))
            del group["output_slots"][key]
            if len(group["workspace_ids"]) < 2:
                del config["flows"][flow_id]
    return config["workspaces"][key]


def resolved_descriptor(config, workspace=None, flow=None):
    if flow is not None:
        if flow not in config["flows"]:
            raise BackgroundError("Unknown Flow group.")
        return config["flows"][flow]["wallpaper"]
    if workspace is not None:
        key = str(workspace)
        if not key.isascii() or not key.isdigit() or str(int(key)) != key or not 1 <= int(key) <= 999:
            raise BackgroundError("Workspace IDs must be 1–999.")
        for group in config["flows"].values():
            if int(key) in group["workspace_ids"]:
                return group["wallpaper"]
        return config["workspaces"].get(key, config["default"])
    return config["default"]


def _assign(config_path, assets, updater, workspace=None, flow=None):
    config = read_config(config_path, assets)
    target = _target_descriptor(config, workspace, flow)
    updater(target)
    atomic_config(config_path, config)
    return config


def import_image(source, config_path, assets, workspace=None, flow=None):
    config = read_config(config_path, assets)
    private_directory(assets)
    with tempfile.TemporaryDirectory(prefix=".prepare-", dir=assets) as temporary:
        staging = Path(temporary)
        digest, original = snapshot_source(source, staging / "source")
        target = assets / digest
        try:
            process = subprocess.run([sys.executable, str(Path(__file__).resolve()), "_prepare",
                                      str(staging / "source"), str(staging / "prepared")],
                                     capture_output=True, text=True, timeout=WORKER_TIMEOUT, check=False)
        except subprocess.TimeoutExpired as exc:
            raise BackgroundError("Image preparation took too long. Reduce its dimensions or frame rate before importing.") from exc
        try:
            result = json.loads(process.stdout)
        except (ValueError, UnicodeError) as exc:
            raise BackgroundError("Image preparation exceeded its limits or failed. The previous background was kept.") from exc
        if process.returncode or not result.get("ok"):
            raise BackgroundError(result.get("error", "Image preparation failed; the previous background was kept."))
        metadata = result["result"]
        prepared = staging / "prepared"
        files = ["poster.png"] + (["animation.gif"] if metadata["animation"] else [])
        hashes = {}
        for name in files:
            path = prepared / name
            if not path.is_file() or path.stat().st_size > MAX_OUTPUT_BYTES:
                raise BackgroundError("Prepared image exceeds the output limit.")
            with path.open("rb") as stream:
                hashes[name] = hashlib.file_digest(stream, "sha256").hexdigest()
        manifest = {"pipeline": PIPELINE, "source_sha256": digest, "files": hashes, "result": metadata}
        (prepared / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        if target.exists() or target.is_symlink():
            if target.is_symlink() or not target.is_dir():
                raise BackgroundError("A generated background cache path is occupied; existing files were kept.")
            try:
                old_manifest = json.loads((target / "manifest.json").read_text())
                if old_manifest != manifest:
                    raise ValueError("manifest mismatch")
                for name, digest_expected in hashes.items():
                    path = target / name
                    if path.is_symlink() or not path.is_file() or path.stat().st_size > MAX_OUTPUT_BYTES:
                        raise ValueError("unexpected cached file")
                    with path.open("rb") as stream:
                        if hashlib.file_digest(stream, "sha256").hexdigest() != digest_expected:
                            raise ValueError("changed cached file")
            except (OSError, ValueError) as exc:
                raise BackgroundError("The prepared background cache was modified or is incomplete; existing files were kept.") from exc
        else:
            os.rename(prepared, target)
        # Re-read to preserve a mode changed from another menu during decoding.
        config = read_config(config_path, assets)
        wallpaper = _target_descriptor(config, workspace, flow)
        animation = ({"kind": "gif", "path": str(target / "animation.gif")}
                     if metadata["animation"] else {"kind": "none"})
        _select_source(wallpaper, name=safe_text(original.stem)[:100] or "Imported background",
                       poster=target / "poster.png", animation=animation)
        atomic_config(config_path, config)
        return {"config": config, "prepared": metadata}


def notify(title, message):
    try:
        subprocess.run(["notify-send", "--app-name=Backgrounds", title, safe_text(message)[:600]],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5, check=False)
    except (OSError, subprocess.TimeoutExpired):
        pass


def set_mode(mode, config_path, assets):
    if mode not in MODES:
        raise BackgroundError("Choose empty, visible or off for animation mode.")
    config = read_config(config_path, assets)
    config["mode"] = mode
    atomic_config(config_path, config)
    return config


def set_workspace_motion(config_path, assets, workspace, action):
    if type(workspace) is not int or not 1 <= workspace <= 999:
        raise BackgroundError("Workspace IDs must be 1–999.")
    if action not in {"toggle", "on", "off"}:
        raise BackgroundError("Workspace motion must be toggle, on or off.")
    config = read_config(config_path, assets)
    paused = set(config["paused_workspaces"])
    if action == "off" or (action == "toggle" and workspace not in paused):
        paused.add(workspace)
    else:
        paused.discard(workspace)
    config["paused_workspaces"] = sorted(paused)
    atomic_config(config_path, config)
    return config


def preset(config_path, assets, name="aurora", workspace=None, flow=None):
    config = read_config(config_path, assets)
    poster = assets / ("goose-ember.svg" if name == "ember" else "dark-aurora.svg")
    if not poster.is_file():
        raise BackgroundError("The selected preset is not installed yet.")
    wallpaper = _target_descriptor(config, workspace, flow)
    _select_source(wallpaper, name="GoOSe Ember" if name == "ember" else "Aurora",
                   poster=poster, animation={"kind": "none"})
    atomic_config(config_path, config)
    return config


def default_ascii_preset_options(name):
    options = {"palette": "goose", "motion_rate": 1.0, "density": 0.5,
               "font_px": 20, "seed": 42, "grid": {"mode": "auto"}}
    if name == "plasma":
        options.update(pattern="classic", scale=1.0, complexity=3, distortion=0.5,
                       contrast=1.0, charset="classic")
    return options


def parse_resolution(value):
    if isinstance(value, str) and value in {"auto", "low", "high"}:
        return {"mode": value}
    if isinstance(value, str) and "x" in value.lower():
        parts = value.lower().split("x")
        if len(parts) == 2 and all(part.isascii() and part.isdigit() for part in parts):
            return {"mode": "custom", "cols": int(parts[0]), "rows": int(parts[1])}
    raise BackgroundError("Resolution must be auto, low, high, or COLSxROWS.")


def parse_frame_interval(value):
    try:
        interval = int(value)
    except (TypeError, ValueError) as exc:
        raise BackgroundError("Frame interval requires a whole number of milliseconds.") from exc
    if str(interval) != str(value) or not MIN_ANIMATION_INTERVAL_MS <= interval <= MAX_ANIMATION_INTERVAL_MS:
        raise BackgroundError("Frame interval must be 84–60000 milliseconds.")
    return interval


def ascii_preset(config_path, assets, name, workspace=None, flow=None):
    if name not in PRESETS:
        raise BackgroundError("Unknown ASCII preset.")
    options = default_ascii_preset_options(name)
    return _assign(config_path, assets, lambda wall: _select_source(
        wall, name=name.replace("-", " ").title(),
        animation={"kind": "ascii-preset", "id": name, "options": options}), workspace, flow)


def set_ascii_options(config_path, assets, pairs, workspace=None, flow=None, preset_name=None):
    if not pairs or len(pairs) % 2:
        raise BackgroundError("Give ASCII options as FIELD VALUE pairs.")
    if preset_name is not None and preset_name not in PRESETS:
        raise BackgroundError("Unknown ASCII preset.")
    updates = {}
    integer_fields = {"font_px", "seed", "complexity"}
    number_fields = {"speed", "motion_rate", "density", "scale", "distortion", "contrast"}
    allowed_fields = (ASCII_OPTION_FIELDS - {"grid"}) | {"speed", "resolution", "frame_interval_ms"}
    for field, value in zip(pairs[::2], pairs[1::2]):
        if field not in allowed_fields:
            raise BackgroundError(f"Unknown ASCII option: {safe_text(field)[:40]}")
        if field == "speed":
            field = "motion_rate"
        if field == "resolution":
            value = parse_resolution(value)
            field = "grid"
        elif field == "frame_interval_ms":
            value = parse_frame_interval(value)
        elif field in integer_fields | number_fields:
            try:
                value = int(value) if field in integer_fields else float(value)
            except (TypeError, ValueError) as exc:
                raise BackgroundError(f"ASCII option {field} requires a number.") from exc
        if field in updates:
            raise BackgroundError(f"ASCII option {field} was given twice.")
        updates[field] = value

    def update(wall):
        if preset_name is not None:
            current = wall["animation"]
            if current["kind"] != "ascii-preset" or current["id"] != preset_name:
                _select_source(wall, name=preset_name.replace("-", " ").title(),
                               animation={"kind": "ascii-preset", "id": preset_name,
                                          "options": default_ascii_preset_options(preset_name)})
        if wall["animation"]["kind"] != "ascii-preset":
            raise BackgroundError("Select an ASCII preset before setting ASCII options.")
        if "font_px" in updates and "grid" not in wall["animation"]["options"] and "grid" not in updates:
            wall["animation"]["options"]["grid"] = {"mode": "auto"}
        if "frame_interval_ms" in updates:
            wall["animation"]["frame_interval_ms"] = updates["frame_interval_ms"]
        wall["animation"]["options"].update({key: value for key, value in updates.items()
                                               if key != "frame_interval_ms"})

    return _assign(config_path, assets, update, workspace, flow)


def default_model_options():
    return {"palette": "goose", "font_px": 20, "spin_axis": "y", "spin_deg_s": 12.0,
            "zoom": 1.0, "ramp": " .:-=+*#%@", "grid": {"mode": "auto"}}


def ascii_builtin(config_path, assets, name, workspace=None, flow=None):
    if name not in BUILTIN_MODELS:
        raise BackgroundError("Unknown built-in 3D model.")
    return _assign(config_path, assets, lambda wall: _select_source(
        wall, name=f"ASCII {name.title()}",
        animation={"kind": "ascii-3d", "model": {"kind": "builtin", "id": name},
                   "options": default_model_options()}), workspace, flow)


def set_grade(config_path, assets, field, value, workspace=None, flow=None):
    if field not in GRADE_FIELDS:
        raise BackgroundError("Unknown color grade field.")
    if field not in {"shadow", "midtone", "highlight"}:
        try:
            value = float(value)
        except (TypeError, ValueError) as exc:
            raise BackgroundError(f"Color grade {field} requires a number.") from exc
    return _assign(config_path, assets, lambda wall: wall["grade"].__setitem__(field, value), workspace, flow)


def set_interaction(config_path, assets, field, value, workspace=None, flow=None):
    if field not in INTERACTION_FIELDS:
        raise BackgroundError("Unknown interaction field.")
    if field in {"radius", "strength", "decay_ms"}:
        try:
            value = int(value) if field == "decay_ms" else float(value)
        except (TypeError, ValueError) as exc:
            raise BackgroundError(f"Interaction {field} requires a number.") from exc
    def update(wall):
        wall["interaction"][field] = value
        if field in {"cursor", "click", "drag"} and value != "none" and wall["interaction"]["level"] == "off":
            wall["interaction"]["level"] = "subtle"
        if field == "input_mode" and value == "passive":
            wall["interaction"]["click"] = "none"
            wall["interaction"]["drag"] = "none"
        elif field in {"click", "drag"} and value != "none":
            wall["interaction"]["input_mode"] = "desktop"
    return _assign(config_path, assets, update, workspace, flow)


def set_model_options(config_path, assets, pairs, workspace=None, flow=None, builtin_name=None):
    if not pairs or len(pairs) % 2:
        raise BackgroundError("Give 3D model options as FIELD VALUE pairs.")
    if builtin_name is not None and builtin_name not in BUILTIN_MODELS:
        raise BackgroundError("Unknown built-in 3D model.")
    updates = {}
    allowed_fields = MODEL_FIELDS | {"palette", "font_px", "resolution", "frame_interval_ms"}
    for field, value in zip(pairs[::2], pairs[1::2]):
        if field not in allowed_fields:
            raise BackgroundError("Unknown 3D model option.")
        if field == "resolution":
            field = "grid"
            value = parse_resolution(value)
        elif field == "frame_interval_ms":
            value = parse_frame_interval(value)
        elif field == "font_px":
            try:
                value = int(value)
            except (TypeError, ValueError) as exc:
                raise BackgroundError("3D font_px requires an integer.") from exc
        elif field not in {"ramp", "spin_axis", "palette"}:
            try:
                value = float(value)
            except (TypeError, ValueError) as exc:
                raise BackgroundError(f"3D {field} requires a number.") from exc
        if field in updates:
            raise BackgroundError(f"3D model option {field} was given twice.")
        updates[field] = value

    def update(wall):
        if builtin_name is not None:
            current = wall["animation"]
            if current["kind"] != "ascii-3d" or current["model"] != {"kind": "builtin", "id": builtin_name}:
                _select_source(wall, name=f"ASCII {builtin_name.title()}",
                               animation={"kind": "ascii-3d", "model": {"kind": "builtin", "id": builtin_name},
                                          "options": default_model_options()})
        if wall["animation"]["kind"] != "ascii-3d":
            raise BackgroundError("Select an ASCII 3D wallpaper before setting model controls.")
        if "font_px" in updates and "grid" not in wall["animation"]["options"] and "grid" not in updates:
            wall["animation"]["options"]["grid"] = {"mode": "auto"}
        if "frame_interval_ms" in updates:
            wall["animation"]["frame_interval_ms"] = updates["frame_interval_ms"]
        wall["animation"]["options"].update({key: value for key, value in updates.items()
                                               if key != "frame_interval_ms"})

    return _assign(config_path, assets, update, workspace, flow)


def set_model(config_path, assets, field, value, workspace=None, flow=None):
    return set_model_options(config_path, assets, [field, value], workspace, flow)


def set_animation_interval(config_path, assets, value, workspace=None, flow=None):
    interval = None if value == "source" else parse_frame_interval(value)

    def update(wall):
        animation = wall["animation"]
        if animation["kind"] == "none":
            raise BackgroundError("Select an animated wallpaper before changing its frame interval.")
        if interval is None:
            animation.pop("frame_interval_ms", None)
        else:
            animation["frame_interval_ms"] = interval

    return _assign(config_path, assets, update, workspace, flow)


def reset_workspace(config_path, assets, workspace):
    config = read_config(config_path, assets)
    key = str(workspace)
    if not key.isascii() or not key.isdigit() or str(int(key)) != key or not 1 <= int(key) <= 999:
        raise BackgroundError("Workspace IDs must be 1–999.")
    config["workspaces"].pop(key, None)
    for flow_id, group in list(config["flows"].items()):
        if int(key) in group["workspace_ids"]:
            group["workspace_ids"].remove(int(key))
            del group["output_slots"][key]
            if len(group["workspace_ids"]) < 2:
                del config["flows"][flow_id]
    atomic_config(config_path, config)
    return config


def create_flow(config_path, assets, flow_id, workspaces, outputs, preset_name=None, model_builtin=None):
    config = read_config(config_path, assets)
    if flow_id in config["flows"]:
        raise BackgroundError("A Flow group with that ID already exists.")
    if len(workspaces) != len(outputs):
        raise BackgroundError("Give one output connector for each Flow workspace.")
    wallpaper = copy.deepcopy(config["default"])
    if preset_name:
        if preset_name not in PRESETS:
            raise BackgroundError("Unknown ASCII preset.")
        _select_source(wallpaper, name=preset_name.replace("-", " ").title(),
                       animation={"kind": "ascii-preset", "id": preset_name,
                                  "options": default_ascii_preset_options(preset_name)},
                       preserve_animation_if_same=False)
        wallpaper["grade"] = default_grade()
        wallpaper["interaction"] = default_interaction()
    if model_builtin:
        if model_builtin not in BUILTIN_MODELS:
            raise BackgroundError("Unknown built-in 3D model.")
        _select_source(wallpaper, name=f"ASCII {model_builtin.title()}",
                       animation={"kind": "ascii-3d", "model": {"kind": "builtin", "id": model_builtin},
                                  "options": default_model_options()},
                       preserve_animation_if_same=False)
        wallpaper["grade"] = default_grade()
        wallpaper["interaction"] = default_interaction()
    config["flows"][flow_id] = {"workspace_ids": workspaces,
                                "output_slots": {str(wid): {"connector": output} for wid, output in zip(workspaces, outputs)},
                                "wallpaper": wallpaper}
    atomic_config(config_path, config)
    return config


def remove_flow(config_path, assets, flow_id):
    config = read_config(config_path, assets)
    if flow_id not in config["flows"]:
        raise BackgroundError("Unknown Flow group.")
    del config["flows"][flow_id]
    atomic_config(config_path, config)
    return config


def _validated_loop(path):
    try:
        with path.open("rb") as stream:
            raw = stream.read(MAX_ASCII_BYTES + 1)
        if len(raw) > MAX_ASCII_BYTES:
            raise BackgroundError("ASCII loop exceeds 16 MiB.")
        value = json.loads(raw, object_pairs_hook=_unique_pairs)
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise BackgroundError("ASCII loop is not valid UTF-8 JSON.") from exc
    _keys(value, {"format", "version", "cols", "rows", "palette", "frames"}, "ASCII loop")
    if value["format"] != "goose-ascii-loop" or type(value["version"]) is not int or value["version"] != 1:
        raise BackgroundError("Unsupported ASCII loop format or version.")
    cols, rows = value["cols"], value["rows"]
    if type(cols) is not int or type(rows) is not int or not 1 <= cols <= 160 or not 1 <= rows <= 60:
        raise BackgroundError("ASCII loop grid must fit within 160 × 60 cells.")
    palette = value["palette"]
    if not isinstance(palette, list) or not 1 <= len(palette) <= 8:
        raise BackgroundError("ASCII loop needs 1–8 palette colors.")
    for color in palette:
        if not isinstance(color, str) or len(color) != 7 or color[0] != "#" or any(c not in "0123456789ABCDEFabcdef" for c in color[1:]):
            raise BackgroundError("ASCII palette colors must be #RRGGBB.")
    frames = value["frames"]
    if not isinstance(frames, list) or not 2 <= len(frames) <= 238:
        raise BackgroundError("ASCII loop needs 2–238 frames.")
    total = 0
    states = set()
    for frame in frames:
        if not isinstance(frame, dict) or set(frame) not in ({"duration_ms", "glyphs"}, {"duration_ms", "glyphs", "ink"}):
            raise BackgroundError("ASCII frame has unsupported fields.")
        duration = frame["duration_ms"]
        if type(duration) is not int or not 84 <= duration <= 1000:
            raise BackgroundError("ASCII frame duration must be 84–1000 ms.")
        total += duration
        glyphs = frame["glyphs"]
        if not isinstance(glyphs, list) or len(glyphs) != rows or any(not isinstance(row, str) or len(row) != cols or any(not 32 <= ord(c) <= 126 for c in row) for row in glyphs):
            raise BackgroundError("ASCII frame glyphs must be complete printable ASCII rows.")
        ink = frame.get("ink")
        if ink is not None and (not isinstance(ink, list) or len(ink) != rows or
                                any(not isinstance(row, str) or len(row) != cols or any(c not in "01234567" or int(c) >= len(palette) for c in row) for row in ink)):
            raise BackgroundError("ASCII frame ink rows must index its palette.")
        states.add((tuple(glyphs), tuple(ink) if ink is not None else None))
    if total > MAX_DURATION_MS or len(states) < 2:
        raise BackgroundError("ASCII loop must have distinct frames and last at most 20 seconds.")
    return {"cols": cols, "rows": rows, "frames": len(frames), "duration_ms": total}


def _parse_obj(path):
    vertices, faces = [], []
    try:
        with path.open("r", encoding="utf-8-sig") as stream:
            for line in stream:
                if len(line) > 4096:
                    raise BackgroundError("OBJ line exceeds 4096 characters.")
                parts = line.split()
                if not parts or parts[0].startswith("#"):
                    continue
                if parts[0] == "v":
                    if len(parts) < 4:
                        raise BackgroundError("OBJ vertex is incomplete.")
                    vertex = tuple(float(item) for item in parts[1:4])
                    if any(not math.isfinite(item) for item in vertex):
                        raise BackgroundError("OBJ contains nonfinite coordinates.")
                    vertices.append(vertex)
                    if len(vertices) > 60000:
                        raise BackgroundError("Model exceeds 60,000 vertices.")
                elif parts[0] == "f":
                    if not 4 <= len(parts) <= 33:
                        raise BackgroundError("OBJ polygon must have 3–32 vertices.")
                    indices = []
                    for token in parts[1:]:
                        index = int(token.split("/")[0])
                        index = index - 1 if index > 0 else len(vertices) + index
                        if not 0 <= index < len(vertices):
                            raise BackgroundError("OBJ face has an invalid vertex index.")
                        indices.append(index)
                    for offset in range(1, len(indices) - 1):
                        faces.append((indices[0], indices[offset], indices[offset + 1]))
                    if len(faces) > 20000:
                        raise BackgroundError("Model exceeds 20,000 triangles.")
    except (UnicodeError, ValueError) as exc:
        raise BackgroundError("OBJ geometry is malformed.") from exc
    return vertices, faces


def _parse_stl(path):
    raw = path.read_bytes()
    vertices, faces = [], []
    if len(raw) >= 84 and (len(raw) - 84) % 50 == 0 and struct.unpack_from("<I", raw, 80)[0] == (len(raw) - 84) // 50:
        count = struct.unpack_from("<I", raw, 80)[0]
        if count > 20000:
            raise BackgroundError("Model exceeds 20,000 triangles.")
        for index in range(count):
            numbers = struct.unpack_from("<12f", raw, 84 + index * 50)
            base = len(vertices)
            vertices.extend((tuple(numbers[3:6]), tuple(numbers[6:9]), tuple(numbers[9:12])))
            faces.append((base, base + 1, base + 2))
    else:
        try:
            pending = []
            for line in raw.decode("utf-8").splitlines():
                parts = line.strip().split()
                if parts and parts[0].lower() == "vertex":
                    if len(parts) != 4:
                        raise BackgroundError("STL vertex is malformed.")
                    pending.append(tuple(float(item) for item in parts[1:]))
                    if len(pending) == 3:
                        base = len(vertices)
                        vertices.extend(pending)
                        faces.append((base, base + 1, base + 2))
                        pending = []
                    if len(faces) > 20000:
                        raise BackgroundError("Model exceeds 20,000 triangles.")
            if pending:
                raise BackgroundError("STL triangle is incomplete.")
        except (UnicodeError, ValueError) as exc:
            raise BackgroundError("STL geometry is malformed.") from exc
    if any(not math.isfinite(component) for vertex in vertices for component in vertex):
        raise BackgroundError("STL contains nonfinite coordinates.")
    return vertices, faces


def _matrix_multiply(left, right):
    return [sum(left[k * 4 + row] * right[col * 4 + k] for k in range(4))
            for col in range(4) for row in range(4)]


def _node_matrix(node):
    if "matrix" in node:
        matrix = node["matrix"]
        if not isinstance(matrix, list) or len(matrix) != 16 or any(type(x) not in (int, float) or not -1e12 <= x <= 1e12 or not math.isfinite(x) for x in matrix):
            raise BackgroundError("glTF node matrix is invalid.")
        return matrix
    translation = node.get("translation", [0, 0, 0])
    rotation = node.get("rotation", [0, 0, 0, 1])
    scale = node.get("scale", [1, 1, 1])
    if (not isinstance(translation, list) or len(translation) != 3 or
            not isinstance(rotation, list) or len(rotation) != 4 or
            not isinstance(scale, list) or len(scale) != 3 or
            any(type(x) not in (int, float) or not -1e12 <= x <= 1e12 or not math.isfinite(x) for x in translation + rotation + scale)):
        raise BackgroundError("glTF node transform is invalid.")
    x, y, z, w = rotation
    magnitude = math.sqrt(x * x + y * y + z * z + w * w)
    if magnitude <= 1e-12:
        raise BackgroundError("glTF node rotation is invalid.")
    x, y, z, w = (item / magnitude for item in (x, y, z, w))
    sx, sy, sz = scale
    return [(1 - 2 * (y * y + z * z)) * sx, 2 * (x * y + z * w) * sx, 2 * (x * z - y * w) * sx, 0,
            2 * (x * y - z * w) * sy, (1 - 2 * (x * x + z * z)) * sy, 2 * (y * z + x * w) * sy, 0,
            2 * (x * z + y * w) * sz, 2 * (y * z - x * w) * sz, (1 - 2 * (x * x + y * y)) * sz, 0,
            *translation, 1]


def _parse_gltf(path, extension):
    raw = path.read_bytes()
    binary_chunk = None
    if extension == ".glb":
        if len(raw) < 20 or raw[:4] != b"glTF":
            raise BackgroundError("GLB header is invalid.")
        version, total = struct.unpack_from("<II", raw, 4)
        if version != 2 or total != len(raw):
            raise BackgroundError("Only complete glTF 2.0 GLB files are supported.")
        offset = 12
        json_chunk = None
        while offset + 8 <= len(raw):
            length, chunk_kind = struct.unpack_from("<II", raw, offset)
            offset += 8
            if length % 4 or offset + length > len(raw):
                raise BackgroundError("GLB chunk length is invalid.")
            chunk = raw[offset:offset + length]
            offset += length
            if chunk_kind == 0x4E4F534A and json_chunk is None:
                json_chunk = chunk
            elif chunk_kind == 0x004E4942 and binary_chunk is None:
                binary_chunk = chunk
        if offset != len(raw) or json_chunk is None:
            raise BackgroundError("GLB JSON chunk is missing or damaged.")
        raw_json = json_chunk.rstrip(b" \x00")
    else:
        raw_json = raw
    try:
        data = json.loads(raw_json, object_pairs_hook=_unique_pairs)
    except (UnicodeError, json.JSONDecodeError) as exc:
        raise BackgroundError("glTF JSON is malformed.") from exc
    if not isinstance(data, dict) or not isinstance(data.get("asset"), dict) or data["asset"].get("version") != "2.0":
        raise BackgroundError("Only glTF 2.0 models are supported.")
    if data.get("extensionsRequired"):
        raise BackgroundError("Model requires unsupported glTF extensions.")
    buffers = data.get("buffers", [])
    if not isinstance(buffers, list) or len(buffers) > 16:
        raise BackgroundError("glTF buffer list is invalid.")
    decoded = []
    for buffer in buffers:
        if not isinstance(buffer, dict) or type(buffer.get("byteLength")) is not int or not 0 <= buffer["byteLength"] <= MAX_MODEL_BYTES:
            raise BackgroundError("glTF buffer length is invalid.")
        uri = buffer.get("uri")
        if uri is None:
            if binary_chunk is None or decoded:
                raise BackgroundError("glTF buffer is missing embedded data.")
            payload = binary_chunk
        elif isinstance(uri, str) and uri.startswith("data:") and ";base64," in uri:
            header, encoded = uri.split(",", 1)
            if not header.startswith("data:application/"):
                raise BackgroundError("glTF embedded buffer type is unsupported.")
            try:
                payload = base64.b64decode(encoded, validate=True)
            except (ValueError, binascii.Error) as exc:
                raise BackgroundError("glTF embedded buffer is malformed.") from exc
        else:
            raise BackgroundError("External glTF buffers or URLs are not loaded.")
        if len(payload) < buffer["byteLength"] or len(payload) > MAX_MODEL_BYTES + 3:
            raise BackgroundError("glTF buffer size does not match its declaration.")
        decoded.append(payload)
    views = data.get("bufferViews", [])
    accessors = data.get("accessors", [])
    meshes = data.get("meshes", [])
    nodes = data.get("nodes", [])
    if (not isinstance(views, list) or not isinstance(accessors, list) or not isinstance(meshes, list) or
            not isinstance(nodes, list) or len(views) > 1024 or len(accessors) > 1024 or len(meshes) > 256 or len(nodes) > 256):
        raise BackgroundError("glTF structure exceeds import limits.")

    def accessor_values(index, scalar=False):
        if type(index) is not int or not 0 <= index < len(accessors):
            raise BackgroundError("glTF accessor index is invalid.")
        accessor = accessors[index]
        if not isinstance(accessor, dict) or "sparse" in accessor or type(accessor.get("count")) is not int or not 0 <= accessor["count"] <= 60000:
            raise BackgroundError("glTF accessor is unsupported or too large.")
        component = accessor.get("componentType")
        shape = accessor.get("type")
        if scalar:
            if shape != "SCALAR" or component not in (5121, 5123, 5125):
                raise BackgroundError("glTF triangle indices are unsupported.")
            fmt, width = {5121: ("B", 1), 5123: ("H", 2), 5125: ("I", 4)}[component]
            elements = 1
        else:
            if shape != "VEC3" or component != 5126:
                raise BackgroundError("glTF POSITION must be float VEC3.")
            fmt, width, elements = "fff", 4, 3
        view_index = accessor.get("bufferView")
        if type(view_index) is not int or not 0 <= view_index < len(views):
            raise BackgroundError("glTF accessor needs an embedded buffer view.")
        view = views[view_index]
        if not isinstance(view, dict):
            raise BackgroundError("glTF buffer view is invalid.")
        buffer_index = view.get("buffer")
        view_start, view_length = view.get("byteOffset", 0), view.get("byteLength")
        accessor_start = accessor.get("byteOffset", 0)
        stride = view.get("byteStride", width * elements)
        if (type(buffer_index) is not int or not 0 <= buffer_index < len(decoded) or
                any(type(x) is not int or x < 0 for x in (view_start, view_length, accessor_start, stride)) or
                stride < width * elements or stride > 256):
            raise BackgroundError("glTF buffer view bounds are invalid.")
        payload = decoded[buffer_index]
        end = view_start + accessor_start + (accessor["count"] - 1) * stride + width * elements if accessor["count"] else view_start + accessor_start
        if end > view_start + view_length or end > len(payload):
            raise BackgroundError("glTF accessor extends beyond its buffer.")
        start = view_start + accessor_start
        return [struct.unpack_from("<" + fmt, payload, start + n * stride) for n in range(accessor["count"])]

    identity = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
    vertices, faces = [], []
    scenes = data.get("scenes", [])
    if scenes:
        if not isinstance(scenes, list):
            raise BackgroundError("glTF scenes are invalid.")
        scene_index = data.get("scene", 0)
        if type(scene_index) is not int or not 0 <= scene_index < len(scenes) or not isinstance(scenes[scene_index], dict):
            raise BackgroundError("glTF default scene is invalid.")
        roots = scenes[scene_index].get("nodes", [])
    else:
        child_ids = set()
        for node in nodes:
            if not isinstance(node, dict) or not isinstance(node.get("children", []), list):
                raise BackgroundError("glTF node graph is invalid.")
            for child in node.get("children", []):
                if type(child) is not int or not 0 <= child < len(nodes):
                    raise BackgroundError("glTF child node index is invalid.")
                child_ids.add(child)
        roots = [index for index in range(len(nodes)) if index not in child_ids]
    if not isinstance(roots, list):
        raise BackgroundError("glTF scene roots are invalid.")

    def visit(index, parent, lineage):
        if type(index) is not int or not 0 <= index < len(nodes) or index in lineage:
            raise BackgroundError("glTF node graph is invalid or cyclic.")
        node = nodes[index]
        if not isinstance(node, dict):
            raise BackgroundError("glTF node is invalid.")
        matrix = _matrix_multiply(parent, _node_matrix(node))
        mesh_index = node.get("mesh")
        if mesh_index is not None:
            if type(mesh_index) is not int or not 0 <= mesh_index < len(meshes) or not isinstance(meshes[mesh_index], dict):
                raise BackgroundError("glTF mesh index is invalid.")
            primitives = meshes[mesh_index].get("primitives", [])
            if not isinstance(primitives, list) or len(primitives) > 128:
                raise BackgroundError("glTF mesh primitive list is invalid.")
            for primitive in primitives:
                if not isinstance(primitive, dict) or primitive.get("mode", 4) != 4 or not isinstance(primitive.get("attributes"), dict) or "POSITION" not in primitive["attributes"]:
                    raise BackgroundError("glTF primitive must contain triangle POSITION geometry.")
                if primitive.get("extensions"):
                    raise BackgroundError("Compressed glTF mesh extensions are unsupported.")
                points = accessor_values(primitive["attributes"]["POSITION"])
                if len(vertices) + len(points) > 60000:
                    raise BackgroundError("Model exceeds 60,000 vertices.")
                base = len(vertices)
                for point in points:
                    x, y, z = point
                    transformed = [matrix[0] * x + matrix[4] * y + matrix[8] * z + matrix[12],
                                   matrix[1] * x + matrix[5] * y + matrix[9] * z + matrix[13],
                                   matrix[2] * x + matrix[6] * y + matrix[10] * z + matrix[14]]
                    if any(not math.isfinite(component) for component in transformed):
                        raise BackgroundError("glTF contains nonfinite coordinates.")
                    vertices.append(transformed)
                indices_index = primitive.get("indices")
                sequence = [item[0] for item in accessor_values(indices_index, True)] if indices_index is not None else list(range(len(points)))
                if len(sequence) % 3:
                    raise BackgroundError("glTF triangle index count must be divisible by three.")
                for offset in range(0, len(sequence), 3):
                    tri = sequence[offset:offset + 3]
                    if any(type(i) is not int or not 0 <= i < len(points) for i in tri):
                        raise BackgroundError("glTF triangle index is out of range.")
                    faces.append((base + tri[0], base + tri[1], base + tri[2]))
                if len(faces) > 20000:
                    raise BackgroundError("Model exceeds 20,000 triangles.")
        children = node.get("children", [])
        if not isinstance(children, list) or len(children) > 256:
            raise BackgroundError("glTF node children are invalid.")
        for child in children:
            visit(child, matrix, lineage | {index})

    for root in roots:
        visit(root, identity, set())
    return vertices, faces


def _normalized_mesh(vertices, faces):
    if not vertices or not faces or len(vertices) > 60000 or len(faces) > 20000:
        raise BackgroundError("Model needs 1–20,000 triangles and at most 60,000 vertices.")
    # STL and glTF primitives commonly repeat shared points. Compact before
    # applying the renderer's much smaller active-scene budget.
    unique, lookup, remap = [], {}, []
    for vertex in vertices:
        key = tuple(vertex)
        if key not in lookup:
            lookup[key] = len(unique)
            unique.append(vertex)
        remap.append(lookup[key])
    vertices = unique
    faces = [[remap[index] for index in face] for face in faces]
    if len(vertices) > MAX_RENDER_VERTICES or len(faces) > MAX_RENDER_FACES:
        raise BackgroundError("Model exceeds the active renderer limit of 4,000 unique vertices or 8,000 triangles.")
    bounds = [(min(vertex[i] for vertex in vertices), max(vertex[i] for vertex in vertices)) for i in range(3)]
    extent = max(high - low for low, high in bounds)
    if not math.isfinite(extent) or extent <= 1e-12:
        raise BackgroundError("Model bounds are degenerate.")
    center = [(low + high) / 2 for low, high in bounds]
    normalized = [[round((vertex[i] - center[i]) * 2 / extent, 7) for i in range(3)] for vertex in vertices]
    return {"vertices": normalized, "faces": faces}


def _prepare_model(source, extension, output):
    if extension == ".obj":
        vertices, faces = _parse_obj(source)
    elif extension == ".stl":
        vertices, faces = _parse_stl(source)
    elif extension in {".gltf", ".glb"}:
        vertices, faces = _parse_gltf(source, extension)
    else:
        raise BackgroundError("Choose an OBJ, STL, glTF or GLB model.")
    mesh = _normalized_mesh(vertices, faces)
    output.mkdir(mode=0o700)
    encoded = json.dumps(mesh, separators=(",", ":")).encode("utf-8")
    if len(encoded) > MAX_RENDER_MESH_BYTES:
        raise BackgroundError("Prepared model exceeds the 2 MiB active renderer limit.")
    (output / "mesh.json").write_bytes(encoded)
    return {"vertices": len(mesh["vertices"]), "faces": len(mesh["faces"])}


def _asset_worker(kind, source, output, extension=""):
    resource.setrlimit(resource.RLIMIT_AS, (512 * 1024 * 1024, 512 * 1024 * 1024))
    resource.setrlimit(resource.RLIMIT_CPU, (15, 16))
    resource.setrlimit(resource.RLIMIT_FSIZE, (64 * 1024 * 1024, 64 * 1024 * 1024))
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    try:
        if kind == "ascii":
            metadata = _validated_loop(source)
            output.mkdir(mode=0o700)
            (output / "animation.asciiwall").write_bytes(source.read_bytes())
        else:
            metadata = _prepare_model(source, extension, output)
        print(json.dumps({"ok": True, "result": metadata}))
        return 0
    except (BackgroundError, OSError, MemoryError, ValueError, TypeError, KeyError, IndexError, OverflowError, struct.error, RecursionError) as exc:
        print(json.dumps({"ok": False, "error": safe_text(exc)[:500]}))
        return 1


def _import_asset(source, config_path, assets, kind, workspace=None, flow=None):
    private_directory(assets)
    maximum = MAX_ASCII_BYTES if kind == "ascii" else MAX_MODEL_BYTES
    pipeline = "background-asciiwall-v1" if kind == "ascii" else "background-mesh-v1"
    filename = "animation.asciiwall" if kind == "ascii" else "mesh.json"
    with tempfile.TemporaryDirectory(prefix=".prepare-", dir=assets) as temporary:
        staging = Path(temporary)
        digest, original = snapshot_source(source, staging / "source", maximum, pipeline)
        target = assets / digest
        try:
            process = subprocess.run([sys.executable, str(Path(__file__).resolve()), "_prepare_asset", kind,
                                      str(staging / "source"), str(staging / "prepared"), original.suffix.lower()],
                                     capture_output=True, text=True, timeout=18, check=False)
        except subprocess.TimeoutExpired as exc:
            raise BackgroundError("Asset preparation took too long.") from exc
        try:
            result = json.loads(process.stdout)
        except (ValueError, UnicodeError) as exc:
            raise BackgroundError("Asset preparation exceeded its limits or failed.") from exc
        if process.returncode or not result.get("ok"):
            raise BackgroundError(result.get("error", "Asset preparation failed."))
        prepared = staging / "prepared"
        path = prepared / filename
        if not path.is_file() or path.stat().st_size > 64 * 1024 * 1024:
            raise BackgroundError("Prepared asset exceeds its output limit.")
        with path.open("rb") as stream:
            prepared_hash = hashlib.file_digest(stream, "sha256").hexdigest()
        manifest = {"pipeline": pipeline, "source_sha256": digest, "files": {filename: prepared_hash},
                    "result": result["result"]}
        (prepared / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        if target.exists() or target.is_symlink():
            try:
                if target.is_symlink() or not target.is_dir() or json.loads((target / "manifest.json").read_text()) != manifest:
                    raise ValueError("cache mismatch")
                cached = target / filename
                if cached.is_symlink() or not cached.is_file():
                    raise ValueError("asset missing")
                with cached.open("rb") as stream:
                    if hashlib.file_digest(stream, "sha256").hexdigest() != prepared_hash:
                        raise ValueError("asset changed")
            except (OSError, ValueError) as exc:
                raise BackgroundError("Prepared asset cache was modified or is incomplete.") from exc
        else:
            os.rename(prepared, target)
        config = read_config(config_path, assets)
        wall = _target_descriptor(config, workspace, flow)
        if kind == "ascii":
            _select_source(wall, name=safe_text(original.stem)[:100] or "ASCII loop",
                           animation={"kind": "ascii-file", "path": str(target / filename)})
        else:
            _select_source(wall, name=safe_text(original.stem)[:100] or "ASCII model",
                           animation={"kind": "ascii-3d", "model": {"kind": "prepared", "path": str(target / filename)},
                                      "options": default_model_options()})
        atomic_config(config_path, config)
        return {"config": config, "prepared": result["result"]}


def import_ascii_loop(source, config_path, assets, workspace=None, flow=None):
    return _import_asset(source, config_path, assets, "ascii", workspace, flow)


def import_model(source, config_path, assets, workspace=None, flow=None):
    return _import_asset(source, config_path, assets, "model", workspace, flow)


def prompt(label, entries=""):
    try:
        result = subprocess.run(["fuzzel", "--dmenu", "--prompt", label], input=entries,
                                capture_output=True, text=True, check=False)
    except FileNotFoundError as exc:
        raise BackgroundError("Fuzzel is unavailable; use backgroundctl from a terminal.") from exc
    if result.returncode in (1, 2, -15):
        return None
    if result.returncode:
        raise BackgroundError("The background menu could not open.")
    return result.stdout.removesuffix("\n")


def menu(config_path, assets):
    picker = Path.home() / ".local/bin/desktop-background-picker"
    subprocess.Popen([str(picker)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True)


def parser():
    result = argparse.ArgumentParser(description=__doc__)
    result.add_argument("--config", type=Path, default=default_config())
    result.add_argument("--assets", type=Path, default=default_assets())
    result.add_argument("--no-notify", action="store_true")
    target = result.add_mutually_exclusive_group()
    target.add_argument("--workspace", type=int, help="edit a regular workspace ID (1–999)")
    target.add_argument("--flow", help="edit an existing Flow group")
    target.add_argument("--default", action="store_true", help="edit the default wallpaper")
    commands = result.add_subparsers(dest="command", required=True)
    importing = commands.add_parser("import", help="prepare a local PNG/JPEG/WebP/GIF; leave its source untouched")
    importing.add_argument("path", type=Path)
    importing.add_argument("--json", action="store_true")
    preset = commands.add_parser("preset")
    preset.add_argument("name", choices=["aurora", "ember"])
    mode = commands.add_parser("mode")
    mode.add_argument("value", choices=sorted(MODES))
    motion = commands.add_parser("motion", help="toggle animation for --workspace without changing its wallpaper")
    motion.add_argument("action", choices=["toggle", "on", "off"])
    ascii_command = commands.add_parser("ascii", help="select an ASCII animation")
    ascii_command.add_argument("source", choices=["preset", "builtin", "file", "model"])
    ascii_command.add_argument("value")
    ascii_options = commands.add_parser("ascii-options", help="set ASCII preset controls atomically")
    ascii_options.add_argument("--preset", choices=sorted(PRESETS),
                               help="select this preset with the options in one write")
    ascii_options.add_argument("pairs", nargs="+", metavar="FIELD VALUE",
                               help="one or more FIELD VALUE pairs, such as pattern vortex scale 1.4")
    grade = commands.add_parser("grade", help="set a color grade control")
    grade.add_argument("field", choices=sorted(GRADE_FIELDS))
    grade.add_argument("value")
    interaction = commands.add_parser("interaction", help="set a cursor/click/drag control")
    interaction.add_argument("field", choices=sorted(INTERACTION_FIELDS))
    interaction.add_argument("value")
    model = commands.add_parser("model", help="set an ASCII 3D pose, light or rendering control")
    model.add_argument("field", choices=sorted(MODEL_FIELDS))
    model.add_argument("value")
    model_options = commands.add_parser("model-options", help="set 3D controls atomically")
    model_options.add_argument("--builtin", choices=sorted(BUILTIN_MODELS),
                               help="select this built-in object with its controls in one write")
    model_options.add_argument("pairs", nargs="+", metavar="FIELD VALUE",
                               help="one or more FIELD VALUE pairs, such as spin_axis xy spin_deg_s -12")
    interval = commands.add_parser("interval", help="set frame interval (84–60000 ms) or source timing")
    interval.add_argument("value", help="milliseconds, or source for original timing/default 100 ms")
    workspace_command = commands.add_parser("workspace", help="reset a workspace override")
    workspace_command.add_argument("action", choices=["reset"])
    workspace_command.add_argument("id", type=int)
    flow_command = commands.add_parser("flow", help="create or remove a Flow group")
    flow_commands = flow_command.add_subparsers(dest="flow_action", required=True)
    create = flow_commands.add_parser("create")
    create.add_argument("id")
    create.add_argument("--workspaces", required=True, help="comma-separated IDs, ordered like --outputs")
    create.add_argument("--outputs", required=True, help="comma-separated monitor connectors")
    animation = create.add_mutually_exclusive_group()
    animation.add_argument("--preset", choices=sorted(PRESETS))
    animation.add_argument("--model-builtin", choices=sorted(BUILTIN_MODELS))
    remove = flow_commands.add_parser("remove")
    remove.add_argument("id")
    status = commands.add_parser("status")
    status.add_argument("--json", action="store_true")
    commands.add_parser("menu")
    preparing = commands.add_parser("_prepare", help=argparse.SUPPRESS)
    preparing.add_argument("source", type=Path)
    preparing.add_argument("output", type=Path)
    preparing_asset = commands.add_parser("_prepare_asset", help=argparse.SUPPRESS)
    preparing_asset.add_argument("kind", choices=["ascii", "model"])
    preparing_asset.add_argument("source", type=Path)
    preparing_asset.add_argument("output", type=Path)
    preparing_asset.add_argument("extension")
    return result


def main(argv=None):
    args = parser().parse_args(argv)
    if args.command == "_prepare":
        return worker(args.source, args.output)
    if args.command == "_prepare_asset":
        return _asset_worker(args.kind, args.source, args.output, args.extension)
    config_path = args.config.expanduser().absolute()
    assets = args.assets.expanduser().absolute()
    try:
        if args.command in {"flow", "workspace", "mode", "menu"} and (args.workspace is not None or args.flow is not None):
            raise BackgroundError("This command does not use a wallpaper target.")
        if args.command == "motion" and (args.workspace is None or args.flow is not None or args.default):
            raise BackgroundError("Choose a regular workspace with --workspace N for motion.")
        if args.command == "import":
            result = import_image(args.path, config_path, assets, args.workspace, args.flow)
            if args.json:
                print(json.dumps(result, ensure_ascii=False))
            else:
                prepared = result["prepared"]
                print(f"Background set to {args.path.stem} ({prepared['width']} × {prepared['height']}, {prepared['frames']} frame(s)).")
        elif args.command == "preset":
            preset(config_path, assets, args.name, args.workspace, args.flow)
        elif args.command == "mode":
            set_mode(args.value, config_path, assets)
        elif args.command == "motion":
            set_workspace_motion(config_path, assets, args.workspace, args.action)
        elif args.command == "ascii":
            if args.source == "preset":
                ascii_preset(config_path, assets, args.value, args.workspace, args.flow)
            elif args.source == "builtin":
                ascii_builtin(config_path, assets, args.value, args.workspace, args.flow)
            elif args.source == "file":
                import_ascii_loop(Path(args.value), config_path, assets, args.workspace, args.flow)
            else:
                import_model(Path(args.value), config_path, assets, args.workspace, args.flow)
        elif args.command == "ascii-options":
            set_ascii_options(config_path, assets, args.pairs, args.workspace, args.flow, args.preset)
        elif args.command == "grade":
            set_grade(config_path, assets, args.field, args.value, args.workspace, args.flow)
        elif args.command == "interaction":
            set_interaction(config_path, assets, args.field, args.value, args.workspace, args.flow)
        elif args.command == "model":
            set_model(config_path, assets, args.field, args.value, args.workspace, args.flow)
        elif args.command == "model-options":
            set_model_options(config_path, assets, args.pairs, args.workspace, args.flow, args.builtin)
        elif args.command == "interval":
            set_animation_interval(config_path, assets, args.value, args.workspace, args.flow)
        elif args.command == "workspace":
            reset_workspace(config_path, assets, args.id)
        elif args.command == "flow":
            if args.flow_action == "remove":
                remove_flow(config_path, assets, args.id)
            else:
                try:
                    ids = [int(item) for item in args.workspaces.split(",")]
                except ValueError as exc:
                    raise BackgroundError("Flow workspace IDs must be comma-separated numbers.") from exc
                outputs = args.outputs.split(",")
                create_flow(config_path, assets, args.id, ids, outputs, args.preset, args.model_builtin)
        elif args.command == "menu":
            menu(config_path, assets)
        else:
            config = read_config(config_path, assets)
            wall = resolved_descriptor(config, args.workspace, args.flow)
            animation = wall["animation"]
            cadence = animation.get("frame_interval_ms")
            if cadence is None and animation["kind"] in {"ascii-preset", "ascii-3d"}:
                cadence = 100
            timing = (f" · frame interval: {cadence} ms" if cadence is not None
                      else " · source timing" if animation["kind"] in {"gif", "ascii-file"} else "")
            print(json.dumps(config, ensure_ascii=False) if args.json else
                  f"{wall['name']} · mode: {config['mode']} · {animation['kind']}{timing}")
        return 0
    except (BackgroundError, OSError) as exc:
        message = safe_text(exc)[:600]
        print("backgroundctl: " + message, file=sys.stderr)
        if not args.no_notify:
            notify("Background import/settings failed", message)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
