#!/usr/bin/env python3
"""Stress the native wallpaper plugins offscreen; it must not crash.

stress.qml runs in a throwaway Quickshell under a private Xvfb (GPU path:
RHI/OpenGL, threaded render loop, one render thread per window) with a private
runtime directory, through uishot.py, and a private session bus (a dbus-daemon
with no service directories: nothing is activated and the desktop's bus and
portals are never reached). Nothing is shown on a monitor and no running
Quickshell is touched. Pass: the process survives, logs STRESS PASS,
prints no QML warning (uishot --strict) and saves a final frame.

    run.py --out DIR [--seconds 25] [--modules DIR ...]   built plugins (default: this checkout's)
    run.py --out DIR --asan [--seconds 15]                ASan+UBSan build of the same sources

--modules takes QML import roots holding Goose/Ascii and Goose/Gif (for example
an older build, to compare). --asan builds instrumented copies into a temporary
directory (never into the repo) and runs the plugin part of the fixture (no
WallpaperView, which needs Quickshell) under Qt's `qml` runtime with libasan
preloaded into that process only: Quickshell links jemalloc, which crashes
under a preloaded ASan.
--surface is the wallpaper QML directory the fixture runs beside (default
backgrounds/qml; for example a `git archive` of another revision).
"""
import argparse
import contextlib
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
NATIVE = HERE.parent
BACKGROUNDS = NATIVE.parent
UISHOT_DIR = Path.home() / 'goose-agent-rebuild/validation'
UISHOT = UISHOT_DIR / 'uishot.py'


def make_media(directory):
    """Two GIFs (one wide and long, one small), a truncated copy and a poster."""
    from PIL import Image, ImageDraw
    paths = {}
    for name, size, count in (('a', (320, 180), 24), ('b', (96, 54), 8)):
        frames = []
        for index in range(count):
            image = Image.new('RGB', size, (12, 14, 18))
            draw = ImageDraw.Draw(image)
            x = int(index * size[0] / count)
            draw.rectangle([x, 0, x + size[0] // 6, size[1] - 1], fill=(240, 120 + 4 * index, 40))
            draw.text((4, 4), f'{name}{index}', fill=(230, 230, 230))
            frames.append(image)
        path = directory / f'{name}.gif'
        frames[0].save(path, save_all=True, append_images=frames[1:], duration=100, loop=0)
        paths[name] = path
    data = paths['a'].read_bytes()
    truncated = directory / 'truncated.gif'
    truncated.write_bytes(data[:int(len(data) * 0.6)])
    poster = directory / 'poster.svg'
    poster.write_text('<svg xmlns="http://www.w3.org/2000/svg" width="480" height="270">'
                      '<rect width="480" height="270" fill="#182630"/><circle cx="240" cy="135" r="60" fill="#c8643c"/></svg>')
    return paths['a'], paths['b'], truncated, poster


def fixture_text(seconds, gif_a, gif_b, truncated, poster, wallpaper=True):
    text = (HERE / 'stress.qml').read_text()
    if not wallpaper:
        begin, end = text.index('// @WALLPAPER-BEGIN@'), text.index('// @WALLPAPER-END@')
        text = text[:begin] + text[end + len('// @WALLPAPER-END@'):]
    for token, value in (('@DURATION_MS@', str(int(seconds * 1000))), ('@GIF_A@', str(gif_a)),
                         ('@GIF_B@', str(gif_b)), ('@GIF_TRUNCATED@', str(truncated)), ('@POSTER@', str(poster))):
        text = text.replace(token, value)
    return text


@contextlib.contextmanager
def private_bus():
    """A session dbus-daemon of our own: no service directories (it activates
    nothing), its socket in a private directory. Yields its address; only the
    daemon started here is stopped, and its directory is always removed. The
    directory sits directly under /tmp whatever TMPDIR says: a unix socket path
    stops at 107 bytes."""
    root = Path(tempfile.mkdtemp(prefix='goose-bus-', dir='/tmp'))
    pid = None
    try:
        run = root / 'run'
        run.mkdir(mode=0o700)
        if len(str(run)) + len('/dbus-0123456789') > 107:
            raise SystemExit(f'private bus: {run} is too long for a unix socket path')
        config = root / 'bus.conf'
        config.write_text('<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" '
                          '"http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">'
                          f'<busconfig><type>session</type><listen>unix:tmpdir={run}</listen><auth>EXTERNAL</auth>'
                          '<policy context="default"><allow send_destination="*" eavesdrop="true"/>'
                          '<allow eavesdrop="true"/><allow own="*"/></policy></busconfig>')
        try:
            lines = subprocess.run(['dbus-daemon', f'--config-file={config}', '--fork', '--print-address=1',
                                    '--print-pid=1'], capture_output=True, text=True, check=True, timeout=10,
                                   env=dict(os.environ, XDG_RUNTIME_DIR=str(run))).stdout.splitlines()
            address, pid = lines[0].strip(), int(lines[1])
        except (OSError, subprocess.SubprocessError, IndexError, ValueError) as error:
            detail = getattr(error, 'stderr', '') or error
            raise SystemExit(f'private bus: dbus-daemon did not start: {str(detail).strip()}') from None
        yield address
    finally:
        if pid:
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
        shutil.rmtree(root, ignore_errors=True)


def stress_environment(modules, bus):
    env = dict(os.environ)
    env['DBUS_SESSION_BUS_ADDRESS'] = bus
    env['NO_AT_BRIDGE'] = '1'
    env['QML_IMPORT_PATH'] = os.pathsep.join(str(Path(m).resolve()) for m in modules)
    env['QSG_RENDER_LOOP'] = 'threaded'
    # A crash is a plain crash: no relaunch, no report in ~/.cache/quickshell.
    env['QS_DISABLE_CRASH_HANDLER'] = '1'
    for name in ('WAYLAND_DISPLAY', 'HYPRLAND_INSTANCE_SIGNATURE', 'QS_CONFIG_PATH'):
        env.pop(name, None)
    return env


def verdict(code, logs, png):
    passed = code == 0 and 'STRESS PASS' in logs and png.exists()
    summary = next((line.strip() for line in logs.splitlines() if 'STRESS PASS' in line), 'no STRESS PASS line')
    print(('PASS ' if passed else 'FAIL ') + summary + f' (exit {code}, frame {"saved" if png.exists() else "missing"})')
    return passed


def run_uishot(surface, fixture, png, env, log):
    """The normal run: exactly `uishot.py fixture --gpu --strict`."""
    command = [sys.executable, str(UISHOT), 'fixture', '--surface', str(surface),
               '--qml', str(fixture), '--out', str(png), '--gpu', '--strict', '--verbose']
    result = subprocess.run(command, env=env, capture_output=True, text=True, timeout=120)
    logs = result.stdout + result.stderr
    log.write_text(logs)
    return result.returncode, logs


def build_asan(modules_root):
    env = dict(os.environ, GOOSE_PLUGIN_SANITIZE='address,undefined', GOOSE_PLUGIN_OUT=str(modules_root))
    for script in (NATIVE / 'build.sh', BACKGROUNDS / 'gif_native/build.sh'):
        subprocess.run(['bash', str(script)], env=env, check=True)
    for module, source in (('Ascii', NATIVE / 'Goose/Ascii/qmldir'), ('Gif', BACKGROUNDS / 'gif_native/Goose/Gif/qmldir')):
        shutil.copy2(source, modules_root / 'Goose' / module / 'qmldir')


def run_asan(surface, fixture_source, png, env, log, timeout):
    """ASan needs its runtime preloaded into the QML process alone (not Xvfb), so
    this path drives uishot's own pieces: its private Xvfb (:200 and up) and
    runtime directory, and its surface copy. The process is Qt's plain `qml`
    runtime: Quickshell links jemalloc, which crashes under a preloaded ASan,
    so the fixture runs without its WallpaperView block (that part needs
    Quickshell and is covered by the normal run)."""
    sys.path.insert(0, str(UISHOT_DIR))
    import qsruntime
    import uishot
    libasan = subprocess.run(['gcc', '-print-file-name=libasan.so'], capture_output=True, text=True).stdout.strip()
    with tempfile.TemporaryDirectory(prefix='goose-stress-asan-') as work:
        target = Path(work)
        uishot.copy_surface(surface, target, uishot.REPO_STYLE, uishot.REPO_MOTION)
        (target / 'main.qml').write_text(fixture_source.replace('DEST', '"' + str(png) + '"'))
        env = dict(env, QT_QPA_PLATFORM='xcb', LD_PRELOAD=os.path.realpath(libasan),
                   ASAN_OPTIONS='detect_leaks=0:abort_on_error=1:symbolize=1:detect_odr_violation=0',
                   UBSAN_OPTIONS='print_stacktrace=1:halt_on_error=1',
                   QT_LOGGING_RULES='qml.debug=true', QT_FORCE_STDERR_LOGGING='1')
        env.pop('QT_QUICK_BACKEND', None)
        with qsruntime.private_dir() as runtime, uishot.Xvfb() as display:
            env = qsruntime.environ(runtime, env)
            env['DISPLAY'] = display.display
            try:
                result = subprocess.run(['/usr/lib/qt6/bin/qml', str(target / 'main.qml')], env=env,
                                        capture_output=True, text=True, timeout=timeout)
                code, logs = result.returncode, result.stdout + result.stderr
            except subprocess.TimeoutExpired as error:
                code, logs = 124, str(error.stdout or '') + str(error.stderr or '') + '\nTIMEOUT'
        uishot.compose(png, logs)
    log.write_text(logs)
    for marker in ('ERROR: AddressSanitizer', 'runtime error:', 'SUMMARY: '):
        if marker in logs:
            print('     ' + next(line for line in logs.splitlines() if marker in line)[:300])
            code = code or 1
    return code, logs


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--out', required=True, help='directory for the frame and the log')
    parser.add_argument('--seconds', type=float, default=25)
    parser.add_argument('--modules', nargs='+', default=[str(NATIVE), str(BACKGROUNDS / 'gif_native')])
    parser.add_argument('--asan', action='store_true')
    parser.add_argument('--surface', default=str(BACKGROUNDS / 'qml'))
    parser.add_argument('--name', default='stress')
    args = parser.parse_args()
    if not UISHOT.exists():
        raise SystemExit(f'uishot.py not found at {UISHOT}')
    out = Path(args.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    png, log = out / f'{args.name}.png', out / f'{args.name}.log'
    png.unlink(missing_ok=True)
    with tempfile.TemporaryDirectory(prefix='goose-stress-') as work:
        work = Path(work)
        source = fixture_text(args.seconds, *make_media(work), wallpaper=not args.asan)
        with private_bus() as bus:
            if args.asan:
                build_asan(work / 'modules')
                code, logs = run_asan(Path(args.surface), source, png, stress_environment([work / 'modules'], bus),
                                      log, timeout=args.seconds + 90)
            else:
                if args.seconds > 35:
                    raise SystemExit('uishot gives Quickshell 45 s: use --seconds 35 or less')
                fixture = work / 'stress-fixture.qml'
                fixture.write_text(source)
                code, logs = run_uishot(Path(args.surface), fixture, png, stress_environment(args.modules, bus), log)
    return 0 if verdict(code, logs, png) else 1


if __name__ == '__main__':
    sys.exit(main())
