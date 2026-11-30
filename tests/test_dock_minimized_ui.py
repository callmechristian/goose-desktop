"""Minimized windows in the dock and Alt+Tab, under a real Quickshell, offscreen: the running apps' buttons (Taskbar and
PanelButton), the window chooser and the switcher's panel on fake windows, the dock's minimized slot and background
apps slot on the real DesktopDock, and the Lua a click hands to Hyprland, run under Lua.

tests/fixtures/dock_minimized.qml runs on a private Quickshell with a private runtime directory, a scratch HOME, no display,
no Wayland or Hyprland and no session bus (the harness of tests/test_background_apps_ui.py): what each button shows (count,
rings and dots, ink, the Ember bar, the tooltip), what a click decides (restore, minimize or focus) with the focus as it
was when the click began, the chooser's rows, header and Enter verb, and the switcher's minimized tiles (badge, ink,
caption). tests/fixtures/dock_minimized_slot.qml runs the real DesktopDock: the background apps slot at the end of the
left island (its popover keeps that island up), the minimized windows' slot at the end of the center island (newest
first, "+N" and its chooser, the running apps giving up room first on a narrow screen; the popups following their
islands when those move, the chooser's keys and a switch of workspace, the left island's smart-hide). Each fixture logs PASS and FAIL
lines and ends with ALL PASSED or FAILED n. Each minimize or restore a click would
dispatch is a LUA line: this test runs each one under every Lua it finds, against a stand-in `hl` and
window-minimize.lua's global, loaded or not. The pure logic has its own checks (tests/qml/tst_minimized.qml).

    python3 -m unittest tests.test_dock_minimized_ui -v
Skipped without Quickshell; the Lua part also needs lua5.4 or lua5.5.
"""
import importlib.util
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / 'tests/fixtures'
LUAS = sorted({path for path in (shutil.which('lua5.4'), shutil.which('lua5.5')) if path})


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


ui = load('dock_minimized_ui_harness', ROOT / 'tests/test_background_apps_ui.py')  # the way to run a fixture offscreen

# The WindowSwitcher.qml lines that make it a layer-shell window, which offscreen Quickshell has no backend for, and what an
# Item needs instead. The fixture uses the copy's Card, the panel Alt+Tab shows. `pragma ComponentBehavior: Bound` binds a
# file's inline components to that file, so another file can't create them (Quickshell 0.3.1 hangs trying): the copy
# drops it, which changes none of the Card's bindings. If these lines change, the swap says so and this harness needs
# the same edit.
BOUND = '''pragma ComponentBehavior: Bound
'''
LAYER_SHELL = '''    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    exclusiveZone: 0
    // Only the card takes the pointer; the shadow around it and the rest of the screen stay click-through.
    mask: Region { item: card.panelItem }
    WlrLayershell.namespace: "goose-window-switcher"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
'''
ITEM_WINDOW = '''    property var screen: null
'''


def switcher_item(surface: Path):
    text = (ui.SHELL / 'WindowSwitcher.qml').read_text()
    if text.count('PanelWindow {') != 1 or text.count(LAYER_SHELL) != 1 or not text.startswith(BOUND):
        raise AssertionError("WindowSwitcher.qml's pragma or window block changed: update BOUND and LAYER_SHELL in this harness")
    (surface / 'WindowSwitcherItem.qml').write_text(
        text[len(BOUND):].replace('PanelWindow {', 'Item {', 1).replace(LAYER_SHELL, ITEM_WINDOW, 1))


# Hyprland runs a dispatch as `return hl.dispatch(<call>)`: the call must hand back a dispatcher whether
# window-minimize.lua is loaded or not, and ask the module only when it is. Prints what the module was asked.
RUN_CALL = '''
local asked = {}
hl = {dsp = {no_op = function() return "no_op" end}}
local function call() return CALL end
desktop_minimize = {dsp = function(op, address) asked[#asked + 1] = op .. " " .. address; return "module" end}
assert(call() == "module", "the module's dispatcher")
desktop_minimize = nil
assert(call() == "no_op", "no module: a no_op of its own")
desktop_minimize = {}
assert(call() == "no_op", "a module without dsp()")
desktop_minimize = "loading"
assert(call() == "no_op", "a global that is not the module")
print(table.concat(asked, "\\n"))
'''


def run_fixture(name):
    """Runs tests/fixtures/<name> on a private Quickshell and returns (exit code, logs)."""
    with tempfile.TemporaryDirectory(prefix='dockmin-') as folder:
        folder = Path(folder)
        runtime = Path(tempfile.mkdtemp(prefix='goose-qs-rt-', dir='/tmp'))
        try:
            os.chmod(runtime, 0o700)
            ui.surface(folder / 'surface')
            switcher_item(folder / 'surface')
            env = ui.quickshell_environment(runtime, folder / 'home', 'unix:path=%s/no-session-bus' % runtime)
            return ui.run_quickshell(folder, (FIXTURES / name).read_text(), env)
        finally:
            shutil.rmtree(runtime, ignore_errors=True)


@unittest.skipUnless(ui.QUICKSHELL, 'needs quickshell')
class DockMinimizedUi(unittest.TestCase):
    def assert_passes(self, code, logs, allowed=()):
        # (the offscreen platform cannot cut an input mask into the chooser's window)
        allowed = ('does not support setting window masks',) + allowed
        failed = [line for line in logs.splitlines() if 'FAIL' in line]
        bad = [line.strip() for line in logs.splitlines() if any(word in line for word in ui.BAD_OUTPUT)
               and 'PASS' not in line and 'FAIL' not in line and not any(text in line for text in allowed)]
        self.assertEqual((code, failed, bad), (0, [], []), logs[-4000:])
        self.assertIn('ALL PASSED', logs)

    def run_lua_calls(self, logs, expected):
        calls = re.findall(r'LUA (minimize|restore) (\(function\(\) .* end\)\(\))\s*$', logs, re.M)
        self.assertEqual([(op, re.search(r'"(0x[0-9a-f]+)"', call).group(1)) for op, call in calls], expected,
                         'a minimize or restore for each click that asks for one, and nothing for a focus')
        if not LUAS:
            self.skipTest('needs lua5.4 or lua5.5 to run the calls')
        for lua in LUAS:
            for op, call in calls:
                with self.subTest(lua=lua, call=call):
                    result = subprocess.run([lua, '-'], input=RUN_CALL.replace('CALL', call), capture_output=True,
                                            text=True, timeout=30)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertEqual(result.stdout.split(), [op, re.search(r'"(0x[0-9a-f]+)"', call).group(1)])

    def test_buttons_marks_the_chooser_and_what_a_click_does(self):
        code, logs = run_fixture('dock_minimized.qml')
        self.assert_passes(code, logs)
        self.run_lua_calls(logs, [('restore', '0xd4'), ('minimize', '0xc3'), ('minimize', '0xc3'), ('restore', '0xb2'),
                                  ('restore', '0xd4')])

    def test_the_minimized_slot_and_the_background_apps_slot_on_the_real_dock(self):
        code, logs = run_fixture('dock_minimized_slot.qml')
        # (the dock's status island starts its system services: with no session, system bus or pipewire they say so)
        self.assert_passes(code, logs, allowed=('quickshell.service.upower', 'quickshell.service.pipewire', 'quickshell.network'))
        self.run_lua_calls(logs, [('restore', '0xb1'), ('restore', '0xb3'), ('restore', '0xb1')])


if __name__ == '__main__':
    unittest.main()
