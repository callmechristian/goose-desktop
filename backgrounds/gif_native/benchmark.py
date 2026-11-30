#!/usr/bin/env python3
"""Offscreen shared GIF decode/crop check; uses a generated bounded source.

The throwaway Quickshell runs offscreen with its own runtime directory and a
private session bus (native/stress/run.py's private_bus: no service
directories), so it never reaches the desktop's bus, portals or instances.
"""
import contextlib
from pathlib import Path
import json
import os
import subprocess
import sys
import tempfile
import time

from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / 'native/stress'))
import run as stress  # noqa: E402  (private_bus, UISHOT_DIR)
sys.path.insert(0, str(stress.UISHOT_DIR))
import qsruntime  # noqa: E402  (a short private XDG_RUNTIME_DIR per Quickshell)


def process_ticks(pid):
    fields = Path(f"/proc/{pid}/stat").read_text().split()
    return int(fields[13]) + int(fields[14])


with tempfile.TemporaryDirectory(prefix="gif-benchmark-") as temporary:
    work = Path(temporary)
    frames = []
    palette = [0, 0, 0, 220, 28, 28, 25, 40, 220, 240, 240, 240] + [0] * (768 - 12)
    for index in range(120):
        frame = Image.new("P", (960, 540), 0)
        frame.putpalette(palette)
        draw = ImageDraw.Draw(frame)
        draw.rectangle((0, 0, 479, 539), fill=1)
        draw.rectangle((480, 0, 959, 539), fill=2)
        x = (index * 7) % 960
        draw.rectangle((x, 245, min(x + 12, 959), 295), fill=3)
        frames.append(frame)
    gif = work / "motion.gif"
    frames[0].save(gif, save_all=True, append_images=frames[1:], duration=100,
                   loop=0, disposal=2, optimize=False)
    capture = work / "flow.png"
    qml = work / "check.qml"
    qml.write_text(f'''import QtQuick
import QtQuick.Window
import Goose.Gif 1.0 as Gif
Window {{
    id: root
    width: 800; height: 300; visible: true; color: "black"
    property real clock: 0
    Item {{
        x: 0; width: 400; height: 300; clip: true
        Gif.SharedGifFrame {{
            id: left; x: 0; width: 800; height: 300
            source: {json.dumps(str(gif))}; sceneKey: "flow:benchmark"
            durationMs: 12000; sceneTimeMs: root.clock; motionAllowed: true
        }}
    }}
    Item {{
        x: 400; width: 400; height: 300; clip: true
        Gif.SharedGifFrame {{
            id: right; x: -400; width: 800; height: 300
            source: left.source; sceneKey: left.sceneKey
            durationMs: left.durationMs; sceneTimeMs: root.clock; motionAllowed: left.motionAllowed
        }}
    }}
    Timer {{
        interval: 100; repeat: true; running: true
        property int ticks: 0
        onTriggered: {{
            ticks++;
            root.clock += 100;
            if (ticks === 2) root.contentItem.grabToImage(function(result) {{
                console.log("CAPTURE", result.saveToFile({json.dumps(str(capture))}));
            }});
            if (ticks === 120) {{
                left.motionAllowed = false;
                console.log("METRICS", left.decodedFrames, right.decodedFrames,
                            left.sharedViewers, right.sharedViewers,
                            left.decoderActive, right.decoderActive,
                            left.retainedBytes, right.retainedBytes,
                            left.error, right.error);
                Qt.quit();
            }}
        }}
    }}
}}''')
    with contextlib.ExitStack() as isolation:
        bus = isolation.enter_context(stress.private_bus())
        runtime = isolation.enter_context(qsruntime.private_dir())
        env = qsruntime.environ(runtime)
        for key in ("WAYLAND_DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE", "DISPLAY", "QT_QPA_PLATFORMTHEME",
                    "QS_CONFIG_PATH"):
            env.pop(key, None)
        env.update(QT_QPA_PLATFORM="offscreen", QT_QUICK_BACKEND="software", NO_AT_BRIDGE="1",
                   QML_IMPORT_PATH=str(Path(__file__).resolve().parent), DBUS_SESSION_BUS_ADDRESS=bus,
                   QS_DISABLE_CRASH_HANDLER="1")
        started = time.monotonic()
        process = subprocess.Popen(["quickshell", "--no-color", "-p", str(qml)], env=env,
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        try:
            initial_ticks = process_ticks(process.pid)
            latest_ticks = initial_ticks
            peak_rss = 0
            while process.poll() is None:
                try:
                    latest_ticks = process_ticks(process.pid)
                    status = Path(f"/proc/{process.pid}/status").read_text()
                except FileNotFoundError:
                    break
                for line in status.splitlines():
                    if line.startswith("VmRSS:"):
                        peak_rss = max(peak_rss, int(line.split()[1]))
                        break
                time.sleep(0.1)
            output = process.stdout.read()
        finally:
            if process.poll() is None:
                process.kill()                 # only the instance started above
            process.wait()
    elapsed = time.monotonic() - started
    print(output)
    print("WALL_SECONDS", round(elapsed, 2), "PEAK_RSS_KIB", peak_rss,
          "CPU_SECONDS", round((latest_ticks - initial_ticks) / os.sysconf("SC_CLK_TCK"), 2))
    if process.returncode or "METRICS" not in output or "CAPTURE true" not in output:
        raise SystemExit(1)
    with Image.open(capture) as image:
        left_color = image.convert("RGB").getpixel((180, 150))
        right_color = image.convert("RGB").getpixel((620, 150))
    print("FLOW_CROP_COLORS", left_color, right_color)
    if not (left_color[0] > left_color[2] * 3 and right_color[2] > right_color[0] * 3):
        raise SystemExit("Flow crops did not show opposite halves of the same GIF frame")
