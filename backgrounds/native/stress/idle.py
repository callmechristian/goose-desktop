#!/usr/bin/env python3
"""Measure the wallpaper's CPU cost at rest: a paused and an animating scene.

A throwaway Quickshell (private Xvfb, runtime directory and session bus, as in
run.py) shows the real WallpaperView in two windows sized like this desk's
outputs (1920x1080 ember-drift, 2560x1440 plasma). "animating" drives the scene
clock the way shell.qml's scheduler does (every frame_interval_ms); "paused"
holds it. After a warm-up, measure_process.py samples the process.

    idle.py [--modules DIR ...] [--surface DIR] [--seconds 20] [--mode paused|animating|both]

Under Xvfb the GPU work runs on llvmpipe threads (software GL), so read the
per-thread breakdown: the GUI thread ("quickshell") runs the scene engine and
bindings, QSGRenderThread builds geometry, llvmpipe-* rasterizes.
"""
import argparse
import json
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import run as stress  # noqa: E402  (private_bus, stress_environment, paths)

FIXTURE = r'''
import QtQuick
Item {
    id: root
    readonly property bool animating: @ANIMATING@
    readonly property var outputs: [
        {w: 1920, h: 1080, interval: 100, scene: {kind: "ascii-preset", id: "ember-drift", options: {palette: "goose", motion_rate: 1.0, density: 0.5, font_px: 20, seed: 42, grid: {mode: "auto"}}, frame_interval_ms: 100}},
        {w: 2560, h: 1440, interval: 200, scene: {kind: "ascii-preset", id: "plasma", options: {palette: "goose", motion_rate: 0.1, density: 0.33, font_px: 20, seed: 42, grid: {mode: "auto"}, pattern: "classic", scale: 1.0, complexity: 2, distortion: 1.0, contrast: 1.2, charset: "dots"}, frame_interval_ms: 200}}
    ]
    Repeater {
        model: root.outputs
        delegate: Item {
            id: output
            required property var modelData
            property real clock: 0
            Timer {
                interval: output.modelData.interval
                repeat: true
                running: root.animating
                onTriggered: output.clock += Math.min(output.modelData.interval, 100)
            }
            Window {
                visible: true
                width: output.modelData.w
                height: output.modelData.h
                color: "#0b0c0d"
                WallpaperView {
                    anchors.fill: parent
                    posterPath: "@POSTER@"
                    animation: output.modelData.scene
                    motionAllowed: root.animating
                    baseMotionActive: root.animating
                    sceneKey: "idle-" + output.modelData.w
                    sceneTimeMs: output.clock
                }
            }
        }
    }
}
'''


def measure(modules, surface, animating, seconds, warmup, poster):
    sys.path.insert(0, str(stress.UISHOT_DIR))
    import qsruntime
    import uishot
    with tempfile.TemporaryDirectory(prefix='goose-idle-') as work, stress.private_bus() as bus:
        target = Path(work)
        uishot.copy_surface(surface, target, uishot.REPO_STYLE, uishot.REPO_MOTION)
        (target / 'main.qml').write_text(FIXTURE.replace('@ANIMATING@', 'true' if animating else 'false')
                                         .replace('@POSTER@', str(poster)))
        env = stress.stress_environment(modules, bus)
        env.update(QT_QPA_PLATFORM='xcb')
        env.pop('QT_QUICK_BACKEND', None)
        with qsruntime.private_dir() as runtime, uishot.Xvfb() as display:
            env = qsruntime.environ(runtime, env)
            env['DISPLAY'] = display.display
            process = subprocess.Popen(['quickshell', '-p', str(target / 'main.qml'), '--no-color'], env=env,
                                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                time.sleep(warmup)
                if process.poll() is not None:
                    raise SystemExit(f'quickshell exited early ({process.returncode})')
                sample = subprocess.run([sys.executable, str(stress.BACKGROUNDS / 'measure_process.py'),
                                         str(process.pid), str(seconds), '--threads', '5'],
                                        capture_output=True, text=True, check=True).stdout
            finally:
                process.send_signal(signal.SIGKILL)      # our own instance only
                process.wait()
    return json.loads(sample)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--modules', nargs='+', default=[str(stress.NATIVE), str(stress.BACKGROUNDS / 'gif_native')])
    parser.add_argument('--surface', default=str(stress.BACKGROUNDS / 'qml'))
    parser.add_argument('--seconds', type=float, default=20)
    parser.add_argument('--warmup', type=float, default=6)
    parser.add_argument('--mode', choices=('paused', 'animating', 'both'), default='both')
    args = parser.parse_args()
    poster = stress.BACKGROUNDS / 'assets/goose-ember.svg'
    modes = ['paused', 'animating'] if args.mode == 'both' else [args.mode]
    for mode in modes:
        result = measure(args.modules, Path(args.surface), mode == 'animating', args.seconds, args.warmup, poster)
        result['mode'] = mode
        print(json.dumps(result))
    return 0


if __name__ == '__main__':
    sys.exit(main())
