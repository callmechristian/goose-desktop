"""End-to-end wallpaper outputs check (qml/validation/outputs_check.py).

Needs Xvfb, dbus-daemon and quickshell; it runs on a private X server, session
bus and runtime directory against a scripted Hyprland, never the desktop's.
Renders and the Quickshell log go to $WALLPAPER_CHECK_OUT when set.
"""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

CHECK = Path(__file__).parent / "qml" / "validation" / "outputs_check.py"
TOOLS = ("Xvfb", "dbus-daemon", "quickshell")


@unittest.skipUnless(all(shutil.which(tool) for tool in TOOLS), "Xvfb, dbus-daemon or quickshell missing")
class WallpaperOutputsTest(unittest.TestCase):
    def test_outputs(self):
        out = os.environ.get("WALLPAPER_CHECK_OUT") or tempfile.mkdtemp(prefix="wallpaper-outputs-")
        result = subprocess.run([sys.executable, str(CHECK), out], text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=300)
        self.assertEqual(result.returncode, 0, result.stdout[-6000:])
        self.assertRegex(result.stdout, r"OUTPUTS RESULT \d+ passed 0 failed")


if __name__ == "__main__":
    unittest.main()
