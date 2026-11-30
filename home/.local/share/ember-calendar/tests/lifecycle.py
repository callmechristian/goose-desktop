#!/usr/bin/env python3
"""Check actual application close behavior while real EDS operations are pending.

Each scenario runs an offscreen production app in a separate session bus with
temporary XDG directories. A proxy delays real backend dispatch for half a
second. Receipts prove that writes finish before the application exits; a fresh
backend subsequently reads the same isolated EDS calendar.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent))
from private_bus import run_in_private_bus  # noqa: E402


APP = Path(__file__).resolve().parents[1]
CASES = ("save-close", "settings-close", "settings-disconnect")
PROXY = r'''import importlib.util
import json
import os
from pathlib import Path
import time

app = Path(os.environ["EMBER_CALENDAR_APP_DIR"])
spec = importlib.util.spec_from_file_location("real_calendar_backend", app / "backend.py")
backend = importlib.util.module_from_spec(spec)
spec.loader.exec_module(backend)

def receipt(phase, request, data=None):
    value = {"phase": phase, "op": request["op"], "time": time.monotonic()}
    if data is not None:
        value["data"] = data
    with open(os.environ["EMBER_LIFECYCLE_RECEIPT"], "a", encoding="utf-8") as output:
        output.write(json.dumps(value) + "\n")
        output.flush()
        os.fsync(output.fileno())

class DelayedBackend(backend.CalendarBackend):
    def dispatch(self, request):
        if request.get("op") in ("save", "settings"):
            receipt("pending", request)
            time.sleep(0.5)
            if os.environ["EMBER_LIFECYCLE_CASE"] == "settings-disconnect" and request["op"] == "settings":
                receipt("interrupted", request)
                os._exit(42)
            result = super().dispatch(request)
            receipt("confirmed", request, result)
            return result
        return super().dispatch(request)

backend.CalendarBackend = DelayedBackend
backend.serve()
'''


def fresh_backend(request: dict) -> dict:
    result = subprocess.run(
        [sys.executable, str(APP / "backend.py"), "--serve"],
        input=json.dumps(dict(id=1, **request)) + "\n",
        capture_output=True, text=True, timeout=20,
    )
    if result.returncode:
        raise AssertionError(f"Fresh backend exited {result.returncode}: {result.stderr}")
    response = json.loads(result.stdout.strip())
    if not response.get("ok"):
        raise AssertionError(f"Fresh backend read failed: {response}")
    return response["data"]


def private_case(scenario: str) -> None:
    # This child remains alive after Quickshell exits, keeping the private bus and
    # native EDS services available for the independent persistence read.
    fixture_app = Path(os.environ["EMBER_CALENDAR_APP_DIR"])
    fixture = fixture_app / "lifecycle.qml"
    result = subprocess.run(
        ["quickshell", "--no-color", "--path", str(fixture)],
        capture_output=True, text=True, timeout=35,
    )
    output = result.stdout + result.stderr
    log = fixture_app.parent / f"{scenario}.log"
    log.write_text(output)
    try:
        if result.returncode or "LIFECYCLE FAIL " in output:
            raise AssertionError(f"Application lifecycle failed (exit {result.returncode})")
        if f"LIFECYCLE CHECK PASS pending {scenario}" not in output:
            raise AssertionError("The application did not survive its pending-close checkpoint")
        receipts = [json.loads(line) for line in Path(os.environ["EMBER_LIFECYCLE_RECEIPT"]).read_text().splitlines()]
        operation = "save" if scenario == "save-close" else "settings"
        pending = next(value for value in receipts if value["phase"] == "pending" and value["op"] == operation)
        if scenario == "settings-disconnect":
            if f"LIFECYCLE CHECK PASS reopened-preserved-draft {scenario}" not in output:
                raise AssertionError("Interrupted preferences did not reopen with preserved fields")
            if any(value["phase"] == "confirmed" for value in receipts):
                raise AssertionError("Interrupted settings unexpectedly reached real persistence")
            if fresh_backend({"op": "settings"})["settings"]["accent"] != "#D98B5F":
                raise AssertionError("Failed settings were written despite interruption")
        else:
            confirmed = next(value for value in receipts if value["phase"] == "confirmed" and value["op"] == operation)
            if confirmed["time"] - pending["time"] < 0.45:
                raise AssertionError("Fixture did not exercise a delayed backend response")
            ack = "event" if scenario == "save-close" else "settings"
            if f"LIFECYCLE ACK {ack} {scenario}" not in output:
                raise AssertionError("The UI exited without acknowledging the real backend write")
            if scenario == "save-close":
                events = fresh_backend({"op": "list", "start": "2026-09-28", "end": "2026-10-05"})["events"]
                if len(events) != 1 or events[0]["uid"] != confirmed["data"]["uid"]:
                    raise AssertionError(f"Saved event is missing after application exit: {events}")
                if events[0]["summary"] != "Lifecycle save before closing" or events[0]["location"] != "Disposable fixture":
                    raise AssertionError("Saved event fields changed during application close")
            else:
                settings = fresh_backend({"op": "settings"})["settings"]
                if settings["accent"] != "#7C91A2" or settings["fontFamily"] != "DejaVu Sans":
                    raise AssertionError("Confirmed settings are missing after application exit")
        print(f"LIFECYCLE RESULT PASS {scenario}", flush=True)
    except Exception:
        print(output, end="", flush=True)
        print(f"Lifecycle diagnostic log: {log}", flush=True)
        raise


def run() -> int:
    if len(sys.argv) == 3 and sys.argv[1] == "--private-case":
        private_case(sys.argv[2])
        return 0
    passed = 0
    for scenario in CASES:
        temporary = Path(tempfile.mkdtemp(prefix=f"ember-calendar-lifecycle-{scenario}-"))
        try:
            env = os.environ.copy()
            fixture_app = temporary / "app"
            shutil.copytree(APP, fixture_app, ignore=shutil.ignore_patterns("__pycache__"))
            # Renaming a copy permits nesting the actual production ShellRoot in
            # the test controller without adding test hooks to app code.
            shutil.copyfile(APP / "shell.qml", fixture_app / "CalendarApp.qml")
            shutil.copyfile(APP / "tests/lifecycle.qml", fixture_app / "lifecycle.qml")
            proxy = temporary / "delayed_backend.py"
            proxy.write_text(PROXY)
            for variable, folder in (("XDG_CONFIG_HOME", "config"), ("XDG_DATA_HOME", "data"),
                                     ("XDG_CACHE_HOME", "cache"), ("XDG_STATE_HOME", "state"),
                                     ("XDG_RUNTIME_DIR", "runtime")):
                directory = temporary / folder
                directory.mkdir(mode=0o700)
                env[variable] = str(directory)
            env.update(
                EMBER_CALENDAR_APP_DIR=str(fixture_app),
                EMBER_CALENDAR_SOURCE_ID="ember-lifecycle-" + uuid.uuid4().hex,
                EMBER_CALENDAR_BACKEND=str(proxy),
                EMBER_LIFECYCLE_CASE=scenario,
                EMBER_LIFECYCLE_RECEIPT=str(temporary / "backend-receipt.jsonl"),
                QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software",
                QT_QUICK_CONTROLS_STYLE="Basic", TZ="Europe/Bucharest",
            )
            env.pop("WAYLAND_DISPLAY", None)
            result = run_in_private_bus(
                [sys.executable, str(Path(__file__).resolve()), "--private-case", scenario],
                env, capture_output=True, text=True, timeout=65,
            )
            print(result.stdout, end="")
            if result.returncode:
                print(result.stderr, end="")
                print(f"Preserved failed lifecycle artifacts: {temporary}")
                return 1
            passed += 1
            shutil.rmtree(temporary)
        except Exception:
            print(f"Preserved failed lifecycle artifacts: {temporary}")
            raise
    print(f"Application lifecycle checks: {passed}/{len(CASES)} passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(run())
