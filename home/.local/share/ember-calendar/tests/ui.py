#!/usr/bin/env python3
"""Run real Qt editor controls against a disposable offline EDS calendar."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

app = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parent))
from private_bus import run_in_private_bus  # noqa: E402
composition = "--app" in sys.argv
selected_case = sys.argv[sys.argv.index("--only") + 1] if "--only" in sys.argv else None
with tempfile.TemporaryDirectory(prefix="ember-calendar-ui-") as temporary:
    env = os.environ.copy()
    fixture_app = Path(temporary) / "app"
    shutil.copytree(app, fixture_app, ignore=shutil.ignore_patterns("__pycache__"))
    fixture_name = "tst_app.qml" if composition else "tst_editor.qml"
    fixture_source = (app / "tests" / fixture_name).read_text()
    fixture_source = fixture_source.replace('import ".." as Ember', 'import "." as Ember')
    fixture_source = fixture_source.replace('import "../Calendar.js" as Calendar', 'import "Calendar.js" as Calendar')
    fixture_path = fixture_app / fixture_name
    fixture_path.write_text(fixture_source)
    for variable, folder in [("XDG_CONFIG_HOME", "config"), ("XDG_DATA_HOME", "data"),
                             ("XDG_CACHE_HOME", "cache"), ("XDG_STATE_HOME", "state"),
                             ("XDG_RUNTIME_DIR", "runtime")]:
        path = Path(temporary) / folder
        path.mkdir(mode=0o700)
        env[variable] = str(path)
    env["EMBER_CALENDAR_APP_DIR"] = str(fixture_app)
    env["EMBER_CALENDAR_SOURCE_ID"] = "ember-ui-verification-" + uuid.uuid4().hex
    env["QT_QPA_PLATFORM"] = "offscreen"
    env["QT_QUICK_BACKEND"] = "software"
    env["QT_QUICK_CONTROLS_STYLE"] = "Basic"
    env["TZ"] = "Europe/Bucharest"
    if selected_case:
        env["EMBER_CALENDAR_UI_CASE"] = selected_case
    env.pop("WAYLAND_DISPLAY", None)
    result = run_in_private_bus(["quickshell", "--no-color", "--path", str(fixture_path)], env, timeout=150,
                                capture_output=True, text=True)
    print(result.stdout, end="")
    print(result.stderr, end="")
    output = result.stdout + result.stderr
    marker = "APP-CHECK" if composition else "UI-CHECK"
    passed = re.findall(marker + r" PASS (test_\w+)", output)
    failed = result.returncode or marker + " FAIL " in output or "FAIL!" in output
    expected = 1 if selected_case else 6 if composition else 5
    if len(set(passed)) != expected:
        failed = True
    print(f"{'Application' if composition else 'Editor'} checks: {len(set(passed))}/{expected} passed")
    raise SystemExit(1 if failed else 0)
