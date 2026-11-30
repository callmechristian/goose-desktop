#!/usr/bin/env python3
"""Playback rules of Goose.Gif, offscreen: smoke.qml, then resume, seek and pause costs.

    python3 gif_native/playback_check.py [--modules DIR]    default: gif_native/ (this build)

Generates a 960x540, 238-frame GIF (the importer's limits) and checks, under Qt's
`qml` runtime with a private runtime directory and a private session bus:

- a resume far into the GIF returns at once and reads up to the wanted frame in
  slices from the event loop, showing the held frame meanwhile (the event loop
  never stalls for long);
- a short pause keeps the decoder, so a resume reads only the due frame; the
  decoder goes once nothing has played for the hold time
  (GOOSE_GIF_DECODER_HOLD_MS, 400 ms here);
- a paused Flow member keeps its frame while the other member plays, and takes
  the playing frame when it resumes.
"""
import argparse
import contextlib
from pathlib import Path
import subprocess
import sys
import tempfile

from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / 'native/stress'))
import run as stress  # noqa: E402  (private_bus, UISHOT_DIR)
sys.path.insert(0, str(stress.UISHOT_DIR))
import qsruntime  # noqa: E402

QML = '/usr/lib/qt6/bin/qml'

CHECK = r'''import QtQuick
import QtQuick.Window
import Goose.Gif 1.0 as Gif

Window {
    id: root
    width: 600; height: 200; visible: true
    property string gif: "@GIF@"
    property int failed: 0
    property int step: 0
    property real waitStart: 0
    property real maxGap: 0
    property real lastTick: 0
    property int pausedChanges: 0
    function check(ok, what) { if (!ok) failed++; console.log(ok ? "ok  " : "FAIL", what); }
    function timed(f) { var t = Date.now(); f(); return Date.now() - t; }

    Timer {     // event-loop probe: the largest gap between 1 ms ticks
        interval: 1; repeat: true; running: true
        onTriggered: {
            var now = Date.now();
            if (root.lastTick) root.maxGap = Math.max(root.maxGap, now - root.lastTick);
            root.lastTick = now;
        }
    }
    Gif.SharedGifFrame { id: solo; width: 192; height: 108; source: root.gif; sceneKey: "solo"; durationMs: 23800 }
    Gif.SharedGifFrame { id: playing; x: 200; width: 192; height: 108; source: root.gif; sceneKey: "flow"
        durationMs: 23800; motionAllowed: true }
    Gif.SharedGifFrame { id: paused; x: 400; width: 192; height: 108; source: root.gif; sceneKey: "flow"
        durationMs: 23800; onCurrentFrameChanged: root.pausedChanges++ }

    Timer {
        interval: 20; repeat: true; running: true
        onTriggered: {
            var s = root.step;
            if (s === 0) {
                check(solo.ready && solo.currentFrame === 0 && !solo.decoderActive,
                      "a paused new scene shows frame 0 and gives its decoder up (cheap to read again)");
                solo.sceneTimeMs = 23750;                    // paused: the clock moves, nothing is read
                root.maxGap = 0; root.lastTick = 0;
                var call = timed(function() { solo.motionAllowed = true; });   // resume at frame 237
                console.log("RESUME_AT_237_CALL_MS", call);
                check(call < 50, "a resume at frame 237 returns at once (" + call + " ms)");
                check(solo.currentFrame === 0, "the held frame stays until the wanted one is read");
                root.waitStart = Date.now(); root.step = 1;
            } else if (s === 1) {
                if (solo.currentFrame !== 237 && Date.now() - root.waitStart < 20000) return;
                console.log("CATCH_UP_TO_237_MS", Date.now() - root.waitStart, "MAX_EVENT_LOOP_GAP_MS", root.maxGap);
                check(solo.currentFrame === 237, "frame 237 is reached in slices");
                check(root.maxGap < 80, "the event loop keeps running meanwhile (largest gap " + root.maxGap + " ms)");
                solo.sceneTimeMs = 23850;
                check(solo.currentFrame === 0, "the loop wraps to frame 0");
                solo.sceneTimeMs = 12050;                    // seek ahead to frame 120
                root.waitStart = Date.now(); root.step = 2;
            } else if (s === 2) {
                if (solo.currentFrame !== 120 && Date.now() - root.waitStart < 20000) return;
                check(solo.currentFrame === 120, "a seek ahead reaches frame 120");
                solo.motionAllowed = false;
                check(solo.decoderActive, "a pause past the first frames keeps the decoder");
                var resume = timed(function() { solo.motionAllowed = true; });
                var next = timed(function() { solo.sceneTimeMs = 12150; });
                console.log("SHORT_PAUSE_RESUME_MS", resume, "NEXT_FRAME_MS", next);
                check(solo.currentFrame === 121 && resume + next < 50,
                      "after a short pause only the due frame is read (" + (resume + next) + " ms)");
                solo.motionAllowed = false;
                root.waitStart = Date.now(); root.step = 3;
            } else if (s === 3) {
                if (solo.decoderActive && Date.now() - root.waitStart < 5000) return;
                console.log("DECODER_RELEASED_AFTER_MS", Date.now() - root.waitStart);
                check(!solo.decoderActive && solo.currentFrame === 121 && solo.ready,
                      "the decoder goes after the hold time; the frame stays");
                root.pausedChanges = 0;
                root.waitStart = Date.now(); root.step = 4;
            } else if (s === 4) {
                playing.sceneTimeMs += 100;                  // one Flow clock for both members
                paused.sceneTimeMs = playing.sceneTimeMs;
                if (Date.now() - root.waitStart < 1000) return;
                console.log("FLOW_PLAYING_FRAME", playing.currentFrame, "PAUSED_FRAME", paused.currentFrame,
                            "PAUSED_FRAME_CHANGES", root.pausedChanges);
                check(playing.currentFrame >= 8 && paused.currentFrame === 0 && root.pausedChanges === 0,
                      "a paused Flow member keeps its frame while the other one plays");
                paused.motionAllowed = true;
                check(paused.currentFrame === playing.currentFrame, "a resumed Flow member shows the playing frame");
                playing.motionAllowed = false; paused.motionAllowed = false;
                root.step = 5;
            } else {
                console.log("PLAYBACK", root.failed ? "FAIL" : "PASS");
                Qt.quit();
            }
        }
    }
}
'''


def make_gif(path):
    """960x540, 238 frames of 100 ms: a static backdrop, a noise band that changes every
    frame (so frames cost real decoding) and a moving block."""
    palette = []
    for index in range(256):
        palette += [index, (index * 3) % 256, 255 - index]
    noise = Image.effect_noise((960, 140), 70).convert('L')
    for index in range(238):
        band = Image.frombytes('P', noise.size, noise.point(lambda v, i=index: (v + 5 * i) % 256).tobytes())
        frame = Image.new('P', (960, 540), 20)
        frame.putpalette(palette)
        frame.paste(band, (0, 200))
        draw = ImageDraw.Draw(frame)
        x = (index * 4) % 880
        draw.rectangle((x, 60, x + 80, 160), fill=200)
        draw.text((10, 10), f'frame {index}', fill=255)
        yield frame


def run_qml(path, modules, env_extra=None, timeout=90):
    with contextlib.ExitStack() as isolation:
        bus = isolation.enter_context(stress.private_bus())
        runtime = isolation.enter_context(qsruntime.private_dir())
        env = qsruntime.environ(runtime)
        for key in ('WAYLAND_DISPLAY', 'HYPRLAND_INSTANCE_SIGNATURE', 'DISPLAY', 'QT_QPA_PLATFORMTHEME'):
            env.pop(key, None)
        env.update(QT_QPA_PLATFORM='offscreen', NO_AT_BRIDGE='1', QML_IMPORT_PATH=str(modules),
                   DBUS_SESSION_BUS_ADDRESS=bus, QT_FORCE_STDERR_LOGGING='1', QT_LOGGING_RULES='qml.debug=true',
                   **(env_extra or {}))
        result = subprocess.run([QML, str(path)], env=env, capture_output=True, text=True, timeout=timeout)
    return result.returncode, (result.stdout + result.stderr).replace('qml: ', '')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--modules', default=str(HERE), help='QML import root holding Goose/Gif')
    args = parser.parse_args()
    passed = True
    code, out = run_qml(HERE / 'smoke.qml', args.modules)
    print(out.strip())
    passed &= code == 0 and 'GIF SMOKE PASS' in out
    with tempfile.TemporaryDirectory(prefix='goose-gif-playback-') as work:
        gif = Path(work) / 'big.gif'
        frames = make_gif(gif)
        first = next(frames)
        first.save(gif, save_all=True, append_images=list(frames), duration=100, loop=0)
        check = Path(work) / 'check.qml'
        check.write_text(CHECK.replace('@GIF@', str(gif)))
        code, out = run_qml(check, args.modules, {'GOOSE_GIF_DECODER_HOLD_MS': '400'})
    print(out.strip())
    passed &= code == 0 and 'PLAYBACK PASS' in out
    print('PASS' if passed else 'FAIL')
    return 0 if passed else 1


if __name__ == '__main__':
    sys.exit(main())
