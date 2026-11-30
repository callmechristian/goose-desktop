"""QML checks (tests/qml/tst_*.qml) under qmltestrunner, offscreen, with a private runtime
directory and no session bus or display: nothing reaches the desktop."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
# Qt 6's runner: /usr/bin/qmltestrunner on Arch is Qt 5's.
RUNNER = next((path for path in ('/usr/lib/qt6/bin/qmltestrunner', shutil.which('qmltestrunner6') or '')
               if path and os.access(path, os.X_OK)), '')


@unittest.skipUnless(RUNNER, 'needs qmltestrunner (qt6-declarative)')
class QmlChecks(unittest.TestCase):
    def test_qml_checks_pass(self):
        for check in sorted((ROOT / 'tests/qml').glob('tst_*.qml')):
            with self.subTest(check=check.name), tempfile.TemporaryDirectory(prefix='qml-check-') as runtime:
                os.chmod(runtime, 0o700)
                env = {key: value for key, value in os.environ.items()
                       if key not in ('DISPLAY', 'WAYLAND_DISPLAY', 'DBUS_SESSION_BUS_ADDRESS', 'QT_QPA_PLATFORMTHEME', 'HYPRLAND_INSTANCE_SIGNATURE')}
                # The compiled-QML cache goes with the runtime folder, never to ~/.cache.
                env.update(XDG_RUNTIME_DIR=runtime, XDG_CACHE_HOME=os.path.join(runtime, 'cache'),
                           QT_QPA_PLATFORM='offscreen', NO_AT_BRIDGE='1')
                result = subprocess.run([RUNNER, '-input', str(check)], capture_output=True, text=True,
                                        timeout=120, env=env, stdin=subprocess.DEVNULL, cwd=ROOT)
                self.assertEqual(result.returncode, 0, (result.stdout + result.stderr)[-3000:])


if __name__ == '__main__':
    unittest.main()
