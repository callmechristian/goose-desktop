"""popup-dismiss.lua, Hyprland's click-away for menus, against a scripted `hl` under every Lua
installed (Hyprland 0.56 embeds 5.5): a click outside a fuzzel picker signals it through its helper,
and a click on another screen than the command palette's sends the palette its dismiss shortcut (the
palette covers its own screen and closes itself on a click there). Quick reply (goose-quick-reply, goose-notify)
is such an overlay too: a click on another screen sends goose-notify:dismiss; the notification cards and the
"Sent" toast (other namespaces) are never clicked away. A click inside, or with nothing open, does neither.
No compositor is contacted.

    python3 -m unittest discover -s tests          # from the repo root
"""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
MODULE = ROOT / 'home/.config/hypr/popup-dismiss.lua'
LUAS = sorted({path for path in (shutil.which('lua5.4'), shutil.which('lua5.5'), shutil.which('lua')) if path})

CHECK = r'''
local module = ...
local layers, cursor, calls = {}, nil, {}
hl = {
    get_layers = function(filter)
        local out = {}
        for _, layer in ipairs(layers) do
            if layer.namespace == filter.namespace then out[#out + 1] = layer end
        end
        return out
    end,
    get_cursor_pos = function() return cursor end,
    exec_cmd = function(command) calls[#calls + 1] = "exec " .. command end,
    dispatch = function(action) calls[#calls + 1] = "dispatch " .. tostring(action.global) return {ok = true} end,
    dsp = {global = function(name) return {global = name} end},
}
local M = dofile(module)
local function click(x, y)
    cursor, calls = {x = x, y = y}, {}
    local count = M.dismiss()
    return count, table.concat(calls, ";")
end
local function expect(count, done, want_count, want_done, what)
    if count ~= want_count or done ~= want_done then
        error(what .. ": " .. tostring(count) .. " [" .. done .. "]", 2)
    end
end
local HELPER = "exec /home/xhr1s/.local/bin/desktop-popup-dismiss "
local DISMISS = "dispatch goose-launcher:dismiss"
local QUICK_DISMISS = "dispatch goose-notify:dismiss"
-- Two screens: eDP-1 at 0,0 (1920x1080) and HDMI-A-1 to its left (2560x1440).
local palette = {namespace = "goose-command-menu", mapped = true, x = 0, y = 0, w = 1920, h = 1080, pid = 1950}
local fuzzel = {namespace = "goose-launcher", mapped = true, x = 700, y = 300, w = 520, h = 400, pid = 4321}

local count, done = click(10, 10)
expect(count, done, 0, "", "nothing open")

layers = {palette}
count, done = click(500, 500)
expect(count, done, 0, "", "a click on the palette's own screen is the palette's")
count, done = click(-100, 500)
expect(count, done, 1, DISMISS, "a click on the other screen")
count, done = click(1920, 500)
expect(count, done, 1, DISMISS, "just past the palette's right edge")
palette.mapped = false
count, done = click(-100, 500)
expect(count, done, 0, "", "an unmapped palette")
palette.mapped = true

layers = {fuzzel}
count, done = click(10, 10)
expect(count, done, 1, HELPER .. "4321", "outside fuzzel")
count, done = click(800, 400)
expect(count, done, 0, "", "inside fuzzel")

layers = {fuzzel, palette}
count, done = click(-100, 500)
expect(count, done, 2, HELPER .. "4321;" .. DISMISS, "both, from the other screen")
count, done = click(10, 10)
expect(count, done, 1, HELPER .. "4321", "both, on the palette's screen outside fuzzel")

-- Quick reply: the same, with its own namespace and shortcut.
local quick = {namespace = "goose-quick-reply", mapped = true, x = 0, y = 0, w = 1920, h = 1080, pid = 1951}
layers = {quick}
count, done = click(500, 500)
expect(count, done, 0, "", "a click on quick reply's own screen is its own")
count, done = click(-100, 500)
expect(count, done, 1, QUICK_DISMISS, "a click on the other screen closes quick reply")
count, done = click(1920, 500)
expect(count, done, 1, QUICK_DISMISS, "just past quick reply's right edge")
quick.mapped = false
count, done = click(-100, 500)
expect(count, done, 0, "", "an unmapped quick reply")
quick.mapped = true
-- The cards of notifications and the "Sent" toast are never clicked away.
layers = {
    {namespace = "goose-notifications", mapped = true, x = 1500, y = 12, w = 400, h = 300, pid = 1952},
    {namespace = "goose-quick-reply-sent", mapped = true, x = 700, y = 0, w = 520, h = 96, pid = 1951},
}
count, done = click(-100, 500)
expect(count, done, 0, "", "other goose-notify surfaces are no overlay")
layers = {palette, quick}
count, done = click(-100, 500)
expect(count, done, 2, DISMISS .. ";" .. QUICK_DISMISS, "both overlays from the other screen")
count, done = click(500, 500)
expect(count, done, 0, "", "both, on their own screen")
layers = {fuzzel, palette, quick}
count, done = click(-100, 500)
expect(count, done, 3, HELPER .. "4321;" .. DISMISS .. ";" .. QUICK_DISMISS, "a picker and both overlays")

assert(M.palette_outside({palette}, nil) == false, "no cursor")
assert(M.palette_outside({palette}, {x = 0 / 0, y = 5}) == false, "a cursor that is no number")
assert(M.palette_outside({{namespace = "goose-command-menu", mapped = true, x = 0, y = 0, w = 0, h = 10}},
                         {x = -5, y = 5}) == false, "an empty surface is no palette")
assert(M.palette_outside({fuzzel}, {x = -5, y = 5}) == false, "only the palette's namespace counts")
assert(M.palette_outside({quick}, {x = -5, y = 5}) == false, "quick reply is not the palette by default")
assert(M.palette_outside({quick}, {x = -5, y = 5}, "goose-quick-reply") == true, "but it is with its namespace")
print("ok")
'''


@unittest.skipUnless(LUAS, 'needs lua')
class PopupDismissTest(unittest.TestCase):
    def test_click_away(self):
        with tempfile.TemporaryDirectory() as folder:
            script = Path(folder) / 'check.lua'
            script.write_text(CHECK)
            for lua in LUAS:
                with self.subTest(lua=lua):
                    result = subprocess.run([lua, str(script), str(MODULE)], capture_output=True, text=True,
                                            timeout=30, stdin=subprocess.DEVNULL)
                    self.assertEqual((result.returncode, result.stdout.strip()), (0, 'ok'), result.stderr[-2000:])


if __name__ == '__main__':
    unittest.main()
