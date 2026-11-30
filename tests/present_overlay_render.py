#!/usr/bin/env python3
"""Render the presenting overlay's fixture states (tests/fixtures/present_overlay.qml) with uishot: offscreen,
software, --strict, each Quickshell run in a private runtime folder; the kit is this checkout's.

    python3 tests/present_overlay_render.py OUT_DIR [MODE ...]     (UISHOT=path/to/uishot.py; UISHOT_GPU=1 for the GPU)
Prints uishot's verdict per picture and the fixture's PASS, FAIL and GEOM lines (where the toolbar's keys are); exit
status 0 when every picture rendered strictly and every fixture check passed."""
import os
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
UISHOT = Path(os.environ.get('UISHOT', Path.home() / 'goose-agent/validation/uishot.py'))
MODES = ['draw', 'dark', 'laser', 'laserbar', 'spotlight', 'eraser', 'blend', 'keys', 'toolbar']


def main(argv):
    out = Path(argv[1])
    modes = argv[2:] or MODES
    # The software path needs neither a display nor the session's platform theme.
    for name in ('DISPLAY', 'WAYLAND_DISPLAY', 'QT_QPA_PLATFORMTHEME', 'HYPRLAND_INSTANCE_SIGNATURE'):
        os.environ.pop(name, None)
    sys.path.insert(0, str(UISHOT.parent))
    import uishot
    template = (ROOT / 'tests/fixtures/present_overlay.qml').read_text()
    good = True
    for mode in modes:
        ok, logs = uishot.shoot(ROOT / 'home/.local/lib/goose-present-overlay', template.replace('MODE', mode),
                                out / (mode + '.png'), style=ROOT / 'home/.local/lib/goose-style', strict=True, timeout=120)
        for line in logs.splitlines():
            if ' WARN' in line or 'PASS' in line or 'FAIL' in line or 'ALL PASSED' in line or 'GEOM ' in line:
                print(mode + ': ' + line.strip())
        good = good and ok and 'ALL PASSED' in logs and ' WARN' not in logs
    return 0 if good else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv))
