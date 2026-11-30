#!/usr/bin/env python3
"""The older isolated QML checks: policy and engine (check.qml), the native-module
fallback (fallback.qml) and raster ripples (ripple_check.qml).

    python3 qml/validation/run.py [LOG]

Each runs offscreen in a Sandbox (a private runtime directory and a private
session bus with no service directories), from a temporary copy of the
production QML beside the check: nothing reaches the desktop session and
nothing in the repo is written. The combined output also goes to LOG if given.
"""
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
QML = HERE.parent
BACKGROUNDS = QML.parent
REPO_STYLE = BACKGROUNDS.parent / "home/.local/lib/goose-style/GooseStyle.js"
sys.path.insert(0, str(HERE))
from sandbox import Sandbox  # noqa: E402

PRODUCTION = ("WallpaperView.qml", "BackgroundPolicy.js", "AsciiScene.qml", "AsciiEngine.js", "GifScene.qml",
              "GradeEffect.qml", "RasterRipple.qml")
CHECKS = ("check.qml", "fallback.qml", "ripple_check.qml")
# Two DISTINCT 1x1 frames, 100 ms each, infinite loop. Distinct palette indices
# prevent an importer from coalescing identical frames into a static image.
GIF = (bytes.fromhex("474946383961010001008000000020404080a0") + bytes.fromhex("21ff0b4e45545343415045322e300301000000")
       + bytes.fromhex("21f904000a0000002c0000000001000100000202440100")
       + bytes.fromhex("21f904000a0000002c00000000010001000002024c0100") + b";")
POSTER = '<svg xmlns="http://www.w3.org/2000/svg" width="480" height="270"><rect width="480" height="270" fill="#182630"/></svg>'


def stage(work: Path) -> None:
    for name in PRODUCTION:
        shutil.copyfile(QML / name, work / name)
    shutil.copyfile(REPO_STYLE, work / "GooseStyle.js")
    for name in CHECKS:
        shutil.copyfile(HERE / name, work / name)
    (work / "shaders").mkdir()
    shutil.copyfile(QML / "shaders/grade.frag.qsb", work / "shaders/grade.frag.qsb")
    (work / "poster.svg").write_text(POSTER)
    (work / "motion.gif").write_bytes(GIF)


def quickshell(box: Sandbox, work: Path, name: str, timeout: int, native: bool = True) -> str:
    modules = [str(BACKGROUNDS / "native"), str(BACKGROUNDS / "gif_native")] if native else []
    env = box.environ(QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software")
    if modules:
        env["QML_IMPORT_PATH"] = os.pathsep.join(modules)
    else:
        env.pop("QML_IMPORT_PATH", None)
    process = box.spawn(["quickshell", "--no-color", "--path", str(work / name)], env=env, text=True,
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        output, _ = process.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, 9)
        output, _ = process.communicate()
        output += f"\n{name} timed out after {timeout} seconds"
    box.kill(process)  # its group: nothing it started outlives the check
    return output


def main(argv: list) -> int:
    log = []
    failed = False
    with Sandbox(prefix="wp-check-") as box, tempfile.TemporaryDirectory(prefix="wp-check-qml-") as directory:
        work = Path(directory)
        stage(work)
        result = quickshell(box, work, "check.qml", 20)
        log.append(result)
        summary = re.search(r"RESULT (\d+) passed (\d+) failed", result)
        if not summary or int(summary.group(1)) < 56 or int(summary.group(2)) != 0 or "FAIL" in result:
            failed = True
        # The main view must still show its poster if a native module is absent.
        result = quickshell(box, work, "fallback.qml", 10, native=False)
        log.append(result)
        failed |= "FALLBACK RESULT 3 passed 0 failed" not in result
        result = quickshell(box, work, "ripple_check.qml", 10)
        log.append(result)
        failed |= "RIPPLE RESULT 7 passed 0 failed" not in result
    text = "\n".join(log)
    print(text)
    if len(argv) > 1:
        Path(argv[1]).write_text(text)
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
