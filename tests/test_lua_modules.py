"""The Lua checks (tests/test-*.lua) against the Hyprland modules they exercise, with lua5.4.
Each script fakes the `hl` API; no compositor is contacted."""
from pathlib import Path
import shutil
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
HYPR = ROOT / 'home/.config/hypr'
# Hyprland 0.56 embeds Lua 5.5 (where for-loop variables are read-only); 5.4 is still common.
LUAS = sorted({path for path in (shutil.which('lua5.4'), shutil.which('lua5.5'), shutil.which('lua')) if path})
LUA = LUAS[0] if LUAS else ''
CHECKS = {
    'test-docking.lua': HYPR / 'desktop-docking.lua',
    'test-dock-pointer.lua': HYPR / 'dock-pointer.lua',
    'test-games.lua': HYPR / 'games.lua',
    'test-main-screen.lua': HYPR / 'main-screen.lua',
    'test-viewer-place.lua': HYPR / 'viewer-place.lua',
    'test-desktop-switcher.lua': HYPR / 'desktop-switcher.lua',
    'test-desktop-switcher-minimize.lua': HYPR / 'desktop-switcher.lua',
    'test-window-memory.lua': HYPR / 'window-memory.lua',
    'test-window-grid.lua': HYPR / 'window-grid.lua',
    'test-window-stacking.lua': HYPR / 'window-stacking.lua',
    'test-window-minimize.lua': HYPR / 'window-minimize.lua',
    'test-notes-peek.lua': HYPR / 'notes-peek.lua',
    'test-hyprland-binds.lua': HYPR / 'hyprland.lua',
    'test-mouse-release-capture.lua': HYPR / 'mouse-escape.lua',
    'test-mouse-release-pointer.lua': HYPR / 'mouse-escape.lua',
    'test-presenter.lua': HYPR / 'presenter-mirror.lua',
    'test-presenter-ink.lua': HYPR / 'presenter-ink.lua',
    'test-presenter-keys.lua': HYPR / 'presenter-keys.lua',
}


@unittest.skipUnless(LUA, 'needs lua5.4')
class LuaModuleTests(unittest.TestCase):
    def test_every_lua_check_is_listed(self):
        self.assertEqual(sorted(path.name for path in (ROOT / 'tests').glob('test-*.lua')), sorted(CHECKS))

    def test_lua_checks_pass(self):
        for lua in LUAS:
            for script, module in CHECKS.items():
                with self.subTest(lua=lua, script=script):
                    result = subprocess.run([lua, str(ROOT / 'tests' / script), str(module)], capture_output=True,
                                            text=True, timeout=60, stdin=subprocess.DEVNULL, cwd=ROOT)
                    self.assertEqual(result.returncode, 0, (result.stdout + result.stderr)[-3000:])


if __name__ == '__main__':
    unittest.main()
