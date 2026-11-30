#!/usr/bin/env python3
"""Prove a mouse-release plugin build works: run the isolated Hyprland suite against it.

    verify.py --plugin SO --tree REPO_ROOT [--workdir DIR] --result FILE
    verify.py --prepare-only --tree REPO_ROOT [--workdir DIR] [--result FILE]

Exit 0: every test passed with the expected number of cases. 1: a test failed. 2: the harness itself
could not be prepared (download, signature or fixture build failed), so nothing was judged.
--prepare-only stops after preparing the fixtures (0 ready, 2 not) and needs no plugin build.

Everything runs inside launch.py's bwrap sandbox (private namespaces, no host input or DRM card).
The fixtures are copied to a private working directory, and the production Lua, popup QML, wrapper
and GooseStyle.js are copied from --tree, so the tests exercise the tree under test.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
TESTS = ("x11-final", "fullscreen-short-a", "fullscreen-short-b", "windowed-final", "held-final", "layer-final", "reentrant-final", "late-load")
EXPECTED_CASES = 30
PACKAGES = (("wlroots0.20", "wlroots0.20-package"), ("libliftoff", "libliftoff-package"))
CACHE = Path.home() / ".cache/goose-desktop/mouse-release-fixtures"
WORK_ROOT = Path.home() / ".cache/goose-desktop/mouse-release-verify"
VERSION_HEADER = Path("/usr/include/hyprland/src/version.h")
# Sources that, with the Hyprland commit, decide whether the built fixtures are still current.
FIXTURE_SOURCES = ("tinywl.c", "x11-raw-client.c", "virtual-input.c", "sdl-client.c", "wayland-raw-client.c", "reentrant-aux.cpp",
                   "protocols/wlr-virtual-pointer-unstable-v1.xml", "protocols/virtual-keyboard-unstable-v1.xml")
# What a test run leaves behind in the working directory; cleared before each run.
RUN_FILES = ("*.log", "*.out", "*-results.json", "*-ipc.json", "*-lifetimes.json", "*-input-receipts.json", "*-hyprland.lua", "plugin-final-*.so", "late-copy-*.so")
DOWNLOAD_TIMEOUT = 300
BUILD_TIMEOUT = 240
TEST_TIMEOUT = 120     # launch.py itself stops a test after 55 s
# One more attempt for a test that fails, to absorb load flakes. Keep this low: x11-final failing 10 runs in 24 was a real
# plugin race (fixed in focusSource), and more retries would have hidden it.
RETRIES = 1


class HarnessError(Exception):
    """The fixtures could not be prepared; nothing was judged."""


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def hyprland_commit(header=VERSION_HEADER):
    match = re.search(r'#define\s+GIT_COMMIT_HASH\s+"([0-9a-f]{40})"', Path(header).read_text())
    if not match:
        raise HarnessError(f"no Hyprland commit in {header}")
    return match.group(1)


def judge_test(name, returncode, results, plugin_sha):
    """One attempt of one test -> {name, passed, cases, error, case_total, case_passed}; raises HarnessError when a case failed
    with a session setup problem marked "HARNESS:" (see session.py).

    The test script writes its result file even when it fails, so a missing or foreign file is a failure
    and the exit code alone is not enough: the file must name the plugin under test and hold only passes."""
    entry = {"name": name, "passed": False, "cases": 0, "error": None, "case_total": 0, "case_passed": 0}
    cases = results.get("cases") if isinstance(results, dict) else None
    if not isinstance(cases, list):
        entry["error"] = f"exit {returncode}, no result file" if returncode else "no result file"
        return entry
    entry["cases"] = entry["case_total"] = len(cases)
    entry["case_passed"] = sum(1 for case in cases if isinstance(case, dict) and case.get("passed") is True)
    failed = [case for case in cases if not (isinstance(case, dict) and case.get("passed") is True)]
    for case in failed:
        # session.py marks "the compositor answered but the test session could not be set up as designed" with HARNESS:.
        # That is a fixture problem, not a verdict on the plugin: exit 2, so nobody pays a worker to change the plugin for it.
        error = case.get("error") if isinstance(case, dict) else None
        if isinstance(error, str) and "HARNESS:" in error:
            raise HarnessError(f"{name}: {error[error.index('HARNESS:'):][:400]}")
    if results.get("plugin_sha256") != plugin_sha:
        entry["error"] = "result file is for a different plugin build"
    elif returncode:
        entry["error"] = f"exit {returncode}" + (": " + str(failed[0].get("error", failed[0]))[:200] if failed else "")
    elif failed or not cases:
        entry["error"] = "a case failed" if failed else "no cases recorded"
    else:
        entry["passed"] = True
    return entry


def summarise(plugin_sha, attempts, commit, expected=EXPECTED_CASES):
    """attempts: [{name, retried, entry}] in run order -> the result document (see module docstring)."""
    tests = [{"name": item["name"], "passed": item["entry"]["passed"], "cases": item["entry"]["cases"],
              "retried": item["retried"], "error": item["entry"]["error"]} for item in attempts]
    passed = sum(item["entry"]["case_passed"] for item in attempts)
    total = sum(item["entry"]["case_total"] for item in attempts)
    ok = bool(tests) and all(test["passed"] for test in tests) and passed == total == expected
    document = {"ok": ok, "plugin_sha256": plugin_sha, "hyprland_commit": commit, "passed": passed, "total": total,
                "expected": expected, "tests": tests, "harness_error": None, "at": time.time()}
    if all(test["passed"] for test in tests) and not ok:
        document["note"] = f"{passed}/{total} cases ran but {expected} are expected"
    return document


def write_result(path, document):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(f".{path.name}.{os.getpid()}")
    descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(descriptor, "w") as handle:
        json.dump(document, handle, indent=2)
        handle.write("\n")
    os.replace(temporary, path)


def execute(argv, cwd, timeout, env=None):
    try:
        return subprocess.run(argv, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              text=True, errors="replace", timeout=timeout)
    except subprocess.TimeoutExpired as error:
        raise HarnessError(f"{Path(argv[0]).name} timed out after {timeout} s") from error
    except OSError as error:
        raise HarnessError(f"{argv[0]}: {error.strerror or error}") from error


def checked(argv, cwd, timeout=BUILD_TIMEOUT):
    result = execute(argv, cwd, timeout)
    if result.returncode:
        tail = " ".join(result.stdout.strip().splitlines()[-3:])[:300]
        raise HarnessError(f"{' '.join(shlex.quote(a) for a in argv[:2])} failed: {tail}")
    return result.stdout


def fetch_packages(work):
    """wlroots and libliftoff for the sandboxed parent compositor, extracted without root.

    Downloads are cached and must carry a signature that the system pacman keyring accepts."""
    CACHE.mkdir(parents=True, exist_ok=True)
    urls = [line.strip() for line in checked(["pacman", "-Sp", *(name for name, _ in PACKAGES)], work, 60).splitlines()
            if re.match(r"(https?|file)://", line.strip())]
    for name, directory in PACKAGES:
        url = next((u for u in urls if re.fullmatch(re.escape(name) + r"-\d[^/]*\.pkg\.tar\.zst", u.rsplit("/", 1)[-1])), None)
        if url is None:
            raise HarnessError(f"pacman -Sp lists no download for {name}")
        archive = CACHE / url.rsplit("/", 1)[-1]
        stamp = work / directory / ".archive"
        if stamp.exists() and stamp.read_text() == archive.name:
            continue
        if not archive.exists():
            partial = archive.with_name(archive.name + ".part")
            signature = archive.with_name(archive.name + ".sig")
            checked(["curl", "-fsSL", "--retry", "2", "-o", str(partial), url], CACHE, DOWNLOAD_TIMEOUT)
            checked(["curl", "-fsSL", "--retry", "2", "-o", str(signature), url + ".sig"], CACHE, DOWNLOAD_TIMEOUT)
            checked(["gpgv", "--keyring", "/etc/pacman.d/gnupg/pubring.gpg", str(signature), str(partial)], CACHE, 60)
            os.replace(partial, archive)
        target = work / directory
        shutil.rmtree(target, ignore_errors=True)
        target.mkdir()
        checked(["tar", "--zstd", "-xf", str(archive), "-C", str(target), "usr"], work, 120)
        stamp.write_text(archive.name)


def fixture_stamp(commit):
    digest = hashlib.sha256(commit.encode())
    for name in FIXTURE_SOURCES:
        digest.update(name.encode() + (HERE / name).read_bytes())
    return digest.hexdigest()


def build_fixtures(work, commit):
    """The tinywl parent compositor and the client programs, exactly as the 2026-11-01 recipe built them."""
    stamp_file = work / ".fixtures-built"
    stamp = fixture_stamp(commit)
    if stamp_file.exists() and stamp_file.read_text() == stamp and all((work / name).exists() for name in (
            "tinywl", "x11-raw-client", "virtual-input", "sdl-client", "wayland-raw-client", "reentrant-aux.so")):
        return
    stamp_file.unlink(missing_ok=True)
    (work / "generated").mkdir(exist_ok=True)
    protocols = checked(["pkg-config", "--variable=pkgdatadir", "wayland-protocols"], work, 30).strip()
    wlr, liftoff = "wlroots0.20-package/usr", "libliftoff-package/usr/lib"

    def pkg(option, *names):
        return shlex.split(checked(["pkg-config", option, *names], work, 30))

    def scan(kind, xml, out):
        checked(["wayland-scanner", kind, xml, out], work, 60)

    xdg = f"{protocols}/stable/xdg-shell/xdg-shell.xml"
    scan("server-header", xdg, "generated/xdg-shell-protocol.h")
    shutil.copyfile(work / "generated/xdg-shell-protocol.h", work / "xdg-shell-protocol.h")
    scan("client-header", xdg, "generated/xdg-shell-client.h")
    scan("private-code", xdg, "generated/xdg-shell.c")
    checked(["gcc", "-std=c11", "-DWLR_USE_UNSTABLE", "-D_POSIX_C_SOURCE=200809L", "-I.", "-Igenerated", f"-I{wlr}/include/wlroots-0.20",
             *pkg("--cflags", "pixman-1", "libdrm", "wayland-server", "xkbcommon"), "tinywl.c", "generated/xdg-shell.c", "-o", "tinywl",
             f"-L{wlr}/lib", "-lwlroots-0.20", f"-Wl,-rpath-link,{liftoff}", *pkg("--libs", "pixman-1", "wayland-server", "xkbcommon")], work)
    checked(["gcc", "-std=gnu11", "x11-raw-client.c", "-o", "x11-raw-client", "-lX11", "-lXi", "-lXfixes"], work)
    scan("client-header", "protocols/wlr-virtual-pointer-unstable-v1.xml", "wlr-virtual-pointer-unstable-v1-client.h")
    scan("client-header", "protocols/virtual-keyboard-unstable-v1.xml", "virtual-keyboard-unstable-v1-client.h")
    scan("private-code", "protocols/wlr-virtual-pointer-unstable-v1.xml", "generated/vp.c")
    scan("private-code", "protocols/virtual-keyboard-unstable-v1.xml", "generated/vk.c")
    checked(["gcc", "-std=gnu11", "-I.", "virtual-input.c", "generated/vp.c", "generated/vk.c", "-o", "virtual-input",
             "-lwayland-client", "-lxkbcommon", "-lm"], work)
    checked(["gcc", "-std=gnu11", "sdl-client.c", "-o", "sdl-client", *pkg("--cflags", "sdl3"), *pkg("--libs", "sdl3"), "-lX11", "-lXi"], work)
    constraints = f"{protocols}/unstable/pointer-constraints/pointer-constraints-unstable-v1.xml"
    relative = f"{protocols}/unstable/relative-pointer/relative-pointer-unstable-v1.xml"
    scan("client-header", constraints, "generated/pointer-constraints-client.h")
    scan("private-code", constraints, "generated/pc.c")
    scan("client-header", relative, "generated/relative-pointer-client.h")
    scan("private-code", relative, "generated/rp.c")
    checked(["gcc", "-std=gnu11", "-I.", "wayland-raw-client.c", "generated/xdg-shell.c", "generated/pc.c", "generated/rp.c",
             "-o", "wayland-raw-client", "-lwayland-client", "-lrt"], work)
    checked(["c++", "-std=c++23", "-O2", "-fPIC", "-fno-gnu-unique", "-shared", "-Wl,-z,nodelete", *pkg("--cflags", "hyprland", "lua"),
             "reentrant-aux.cpp", "-o", "reentrant-aux.so", *pkg("--libs", "hyprland", "lua")], work)
    stamp_file.write_text(stamp)


def goose_style(tree):
    """The kit's GooseStyle.js for the tree under test.

    The popup's copy is a symlink to the live kit; prefer the same file inside the tree so a checkout
    is judged by its own kit rather than whatever happens to be deployed."""
    link = tree / "home/.config/xhr1s-mouse-release/GooseStyle.js"
    fallback = tree / "home/.local/lib/goose-style/GooseStyle.js"
    candidates = []
    if link.is_symlink():
        target = Path(os.readlink(link))
        try:
            candidates.append(tree / "home" / target.relative_to(Path.home()))
        except ValueError:
            pass
        candidates.append(Path(os.path.realpath(link)))
    else:
        candidates.append(link)
    for candidate in [*candidates, fallback]:
        if candidate.is_file():
            return candidate
    raise HarnessError("GooseStyle.js is not in the tree")


def materialise(work, tree):
    """Copy the fixtures and the production files under test into the working directory."""
    for item in HERE.iterdir():
        if item.name in {"__pycache__", "verify.py"}:
            continue
        target = work / item.name
        if item.is_dir():
            shutil.copytree(item, target, dirs_exist_ok=True)
        else:
            shutil.copy2(item, target)
    production = {
        "mouse-escape.lua": tree / "home/.config/hypr/mouse-escape.lua",
        "controller.qml": tree / "home/.config/xhr1s-mouse-release/shell.qml",
        "desktop-mouse-release": tree / "home/.local/bin/desktop-mouse-release",
        "GooseStyle.js": goose_style(tree),
    }
    for name, source in production.items():
        if not source.is_file():
            raise HarnessError(f"{source.relative_to(tree) if source.is_relative_to(tree) else source} is missing")
        shutil.copyfile(source, work / name)
    (work / "desktop-mouse-release").chmod(0o755)
    (work / "ctl-sib").mkdir(exist_ok=True)
    shutil.copyfile(work / "GooseStyle.js", work / "ctl-sib/GooseStyle.js")


def clear_run_files(work):
    for pattern in RUN_FILES:
        for path in work.glob(pattern):
            path.unlink()
    for path in work.glob("r-*"):
        shutil.rmtree(path, ignore_errors=True)


def run_test(work, name, snapshot, plugin_sha):
    result_file = work / f"{name}-results.json"
    result_file.unlink(missing_ok=True)
    try:
        with (work / f"{name}.out").open("w") as output:
            returncode = subprocess.run(["/usr/bin/python3", "launch.py", f"{name}.py", snapshot], cwd=work, stdin=subprocess.DEVNULL,
                                        stdout=output, stderr=subprocess.STDOUT, timeout=TEST_TIMEOUT).returncode
    except subprocess.TimeoutExpired:
        returncode = 124
    try:
        results = json.loads(result_file.read_text())
    except (OSError, ValueError):
        results = None
    entry = judge_test(name, returncode, results, plugin_sha)
    if returncode == 124 and not entry["error"]:
        entry["error"] = "timed out"
    return entry


def prepare(work, tree, commit):
    """Everything the tests need besides the plugin; raises HarnessError when the sandbox cannot be set up."""
    work.mkdir(parents=True, exist_ok=True)
    for tool in ("bwrap", "wayland-scanner", "pkg-config", "gcc", "tar", "curl", "gpgv", "pacman", "quickshell"):
        if not shutil.which(tool):
            raise HarnessError(f"{tool} is not installed")
    if not Path("/dev/dri/renderD128").exists():
        raise HarnessError("no /dev/dri/renderD128 render node for the sandboxed compositor")
    materialise(work, tree)
    fetch_packages(work)
    build_fixtures(work, commit)


def verify(plugin, tree, work, tests=TESTS):
    commit = hyprland_commit()
    plugin_sha = sha256(plugin)
    document = {"ok": False, "plugin_sha256": plugin_sha, "hyprland_commit": commit, "passed": 0, "total": 0,
                "expected": EXPECTED_CASES, "tests": [], "harness_error": None, "at": time.time()}
    try:
        prepare(work, tree, commit)
    except HarnessError as error:
        document["harness_error"] = str(error)
        return document
    snapshot = f"plugin-final-{plugin_sha[:12]}.so"
    attempts = []
    try:
        run_all(plugin, work, snapshot, plugin_sha, tests, attempts)
    except HarnessError as error:
        document["harness_error"] = str(error)
        return document
    return summarise(plugin_sha, attempts, commit)


def run_all(plugin, work, snapshot, plugin_sha, tests, attempts):
    for name in tests:
        clear_run_files(work)
        shutil.copyfile(plugin, work / snapshot)
        entry = run_test(work, name, snapshot, plugin_sha)
        retried = False
        for _ in range(RETRIES):
            if entry["passed"]:
                break
            print(f"retrying {name}: {entry['error']}", file=sys.stderr, flush=True)
            retried = True
            clear_run_files(work)
            shutil.copyfile(plugin, work / snapshot)
            entry = run_test(work, name, snapshot, plugin_sha)
        print(f"{name}: {'ok' if entry['passed'] else 'FAILED'} ({entry['case_passed']}/{entry['case_total']}){' after a retry' if retried else ''}", flush=True)
        attempts.append({"name": name, "retried": retried, "entry": entry})


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--plugin", type=Path)
    parser.add_argument("--tree", type=Path, required=True)
    parser.add_argument("--workdir", type=Path)
    parser.add_argument("--result", type=Path)
    parser.add_argument("--prepare-only", action="store_true", help="prepare the fixtures and stop; needs no plugin")
    args = parser.parse_args(argv)
    if not args.prepare_only and not (args.plugin and args.result):
        parser.error("--plugin and --result are required unless --prepare-only")
    tree = args.tree.resolve()
    if args.prepare_only:
        try:
            commit = hyprland_commit()
            prepare((args.workdir or WORK_ROOT / commit).resolve(), tree, commit)
            error = None
        except HarnessError as raised:
            error = str(raised)
        if args.result:
            write_result(args.result, {"prepared": error is None, "harness_error": error, "at": time.time()})
        print("harness ready" if error is None else f"harness error: {error}", file=sys.stderr if error else sys.stdout)
        return 2 if error else 0
    plugin = args.plugin.resolve()
    if not plugin.is_file():
        parser.error(f"no plugin at {args.plugin}")
    try:
        work = (args.workdir or WORK_ROOT / hyprland_commit()).resolve()
        document = verify(plugin, tree, work)
    except HarnessError as error:
        document = {"ok": False, "plugin_sha256": sha256(plugin), "hyprland_commit": None, "passed": 0, "total": 0,
                    "expected": EXPECTED_CASES, "tests": [], "harness_error": str(error), "at": time.time()}
    write_result(args.result, document)
    if document["harness_error"]:
        print(f"harness error: {document['harness_error']}", file=sys.stderr)
        return 2
    print(f"{document['passed']}/{document['total']} cases, expected {document['expected']}: {'OK' if document['ok'] else 'FAILED'}")
    return 0 if document["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
