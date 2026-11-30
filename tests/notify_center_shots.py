#!/usr/bin/python3
"""Renders the dock's notification center offscreen to PNG files, for review: both of its switches ("Do not disturb" and
"Show banners while gaming") in their states, with and without a fullscreen game. The real NotificationCenter.qml on a
stand-in model (tests/fixtures/notify_center_shot.qml); private bus and runtime, stripped environment (see notify_support);
nothing touches the live desktop.

    python3 tests/notify_center_shots.py [OUTDIR]        # default /tmp/notify-center-shots
"""
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import notify_support as ns
from test_background_apps_ui import surface

FIXTURE = ns.ROOT / 'tests/fixtures/notify_center_shot.qml'
# name: (gaming, banners while gaming, Do not disturb)
SHOTS = {
    'center-idle': (0, 0, 0),
    'center-gaming-banners-off': (1, 0, 0),
    'center-gaming-banners-on': (1, 1, 0),
    'center-gaming-banners-on-dnd': (1, 1, 1),
}


def main(out):
    out.mkdir(parents=True, exist_ok=True)
    with ns.Rig() as rig:
        surface(rig.work / 'surface')
        (rig.work / 'surface/main.qml').write_text(FIXTURE.read_text())
        for name, (gaming, banners, dnd) in SHOTS.items():
            target = out / f'{name}.png'
            target.unlink(missing_ok=True)
            env = rig.env(SHOT_GAMING=str(gaming), SHOT_BANNERS=str(banners), SHOT_DND=str(dnd), SHOT_DEST=str(target))
            env['DBUS_SESSION_BUS_ADDRESS'] = 'unix:path=%s/no-session-bus' % rig.runtime
            result = subprocess.run([ns.QUICKSHELL, '-p', str(rig.work / 'surface/main.qml'), '--no-color'], env=env,
                                    capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
            if not target.exists():
                raise SystemExit(f'{name}: no picture\n' + (result.stdout + result.stderr)[-2000:])
            print(target)


if __name__ == '__main__':
    main(Path(sys.argv[1]) if len(sys.argv) > 1 else Path('/tmp/notify-center-shots'))
