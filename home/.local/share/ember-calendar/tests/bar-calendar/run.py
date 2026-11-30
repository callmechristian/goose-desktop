#!/usr/bin/env python3
"""Test the real bottom-bar calendar with disposable EDS data and Qt controls.

This never joins the desktop D-Bus session, writes to Personal, or maps a window
on the live Wayland display. Run: python tests/bar-calendar/run.py
"""
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

HERE = Path(__file__).resolve().parent
APP = HERE.parents[1]
sys.path.insert(0, str(HERE.parent))
from private_bus import run_in_private_bus  # noqa: E402
DOCK = Path.home() / ".config/quickshell"
only = sys.argv[sys.argv.index("--only") + 1] if "--only" in sys.argv else None

with tempfile.TemporaryDirectory(prefix="ember-bar-calendar-check-") as temporary:
    workspace = Path(temporary)
    configuration = workspace / "shell"
    shutil.copytree(DOCK, configuration, symlinks=True,
                    ignore=lambda _folder, names: [name for name in names if name.startswith(".")])
    fixture = HERE / "tst_bar_calendar.qml"
    shutil.copy2(fixture, configuration / fixture.name)
    env = os.environ.copy()
    for key, folder in [("XDG_CONFIG_HOME", "config"), ("XDG_DATA_HOME", "data"),
                        ("XDG_CACHE_HOME", "cache"), ("XDG_STATE_HOME", "state"),
                        ("XDG_RUNTIME_DIR", "runtime")]:
        path = workspace / folder
        path.mkdir(mode=0o700)
        env[key] = str(path)
    env["EMBER_CALENDAR_APP_DIR"] = str(APP)
    env["EMBER_CALENDAR_BACKEND"] = str(APP / "backend.py")
    env["EMBER_CALENDAR_SOURCE_ID"] = "ember-bar-verification-" + uuid.uuid4().hex
    env["QT_QPA_PLATFORM"] = "offscreen"
    env["QT_QUICK_BACKEND"] = "software"
    env["QT_QUICK_CONTROLS_STYLE"] = "Basic"
    env["GIO_USE_VFS"] = "local"
    env["TZ"] = "Europe/Bucharest"
    env.pop("WAYLAND_DISPLAY", None)
    if only:
        env["EMBER_BAR_CALENDAR_CASE"] = only
    result = run_in_private_bus(["quickshell", "--no-color", "--path", str(configuration / fixture.name)], env,
                                timeout=180, capture_output=True, text=True)
    output = result.stdout + result.stderr
    print(output, end="")
    passed = set(re.findall(r"BAR-CHECK PASS (test_\w+)", output))
    expected = len(only.split(",")) if only else len(re.findall(r"function (test_\w+)\(", fixture.read_text()))
    failed = result.returncode or "BAR-CHECK FAIL " in output or "BAR-FINAL FAIL" in output or "FAIL!" in output
    failed = failed or len(passed) != expected
    print(f"Bottom-bar calendar checks: {len(passed)}/{expected} passed")
    raise SystemExit(1 if failed else 0)
