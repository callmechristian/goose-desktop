-- window-minimize.lua against a scripted Hyprland: no compositor is contacted.
--     lua5.4 tests/test-window-minimize.lua home/.config/hypr/window-minimize.lua
-- The scripted Hyprland is tests/fake_hyprland_windows.lua (what it models is described there).
local path = arg[1] or "window-minimize.lua"
local M = dofile(path)
local SPECIAL = "special:goose-minimized"
local tests = 0
local function check(name, fn)
    fn(); tests = tests + 1; print("PASS " .. name)
end
local function equal(a, b, what) assert(a == b, (what and what .. ": " or "") .. tostring(a) .. " ~= " .. tostring(b)) end
-- Lists compare element by element, so a failure names the first difference.
local function same(actual, expected)
    for i = 1, math.max(#actual, #expected) do
        assert(actual[i] == expected[i], "differs at " .. i .. ": " .. tostring(actual[i]) .. " ~= "
            .. tostring(expected[i]) .. " (got {" .. table.concat(actual, ", ") .. "})")
    end
end
local function seq_of(w) return tonumber(w.tags[1]:match("^goose%-minimized:(%d+):")) end

local REASONS = {none = true, minimized = true, not_minimized = true, special = true, grouped = true,
    released = true, fullscreen = true, refused = true, busy = true, stopped = true}
local function fixture()
    local f = dofile((arg[0]:match("^(.*/)") or "./") .. "fake_hyprland_windows.lua")()
    -- Every answer is a boolean, and a false one says why: a bind callback's table would be read as its result.
    function f:start(options)
        options = options or {}
        options.hl = f.hl
        local instance = M.start(options)
        for _, name in ipairs({"minimize", "restore", "restore_last", "renumber"}) do
            local raw = instance[name]
            instance[name] = function(...)
                local result, reason, extra = raw(...)
                assert(type(result) == "boolean", name .. " answered " .. type(result))
                assert(extra == nil, name .. " answered a third value")
                assert(result and reason == nil or not result and REASONS[reason], name .. " answered " .. tostring(reason))
                return result, reason
            end
        end
        f.instance = instance
        return instance
    end
    -- hyprctl reload: Hyprland rebuilds the Lua state, so listeners and timers go and no global survives.
    function f:reload()
        for _, list in pairs(f.handlers) do for _, handler in ipairs(list) do handler.removed = true end end
        for _, timer in ipairs(f.timers) do timer.enabled = false end
        return f:start()
    end
    return f
end

------------------------------------------------------------------------------------------------
-- Loading and the record

check("loading the file reads and dispatches nothing", function()
    local reads = 0
    local saved = rawget(_G, "hl")
    hl = setmetatable({}, {__index = function(_, key) reads = reads + 1; error("unexpected hl." .. key) end})
    local loaded = dofile(path)
    hl = saved
    equal(reads, 0); equal(type(loaded.start), "function"); equal(loaded.SPECIAL, SPECIAL)
end)
check("start() reads the windows, listens to three events and arms nothing at rest", function()
    local f = fixture()
    local a = f:window({})
    f:focus(a)
    local m = f:start()
    equal(#f.dispatches, 0); equal(#f.timers, 0); equal(f:listeners(), 3); equal(m.seq, 0)
    equal(f:tick(), 0)
    f:clean()
end)
check("the record: the contract's example, both ways", function()
    local tag = "goose-minimized:12:w2:HDMI-A-1:-1748:377:924:624:0:0:d:0"
    local record = M.decode(tag)
    equal(record.seq, 12); equal(record.home, "w2"); equal(record.monitor, "HDMI-A-1")
    equal(record.x, -1748); equal(record.y, 377); equal(record.width, 924); equal(record.height, 624)
    equal(record.fullscreen, 0); equal(record.client, 0); equal(record.handler, "d"); equal(record.pinned, false)
    equal(M.encode(record), tag)
    for _, other in ipairs({"goose-minimized:1:nmouse-free-HDMI-A-1-1:eDP-1:0:-5:1:1:2:2:l:1",
        "goose-minimized:999999:x:x:-1000000:1000000:0:0:1:3:d:0", "goose-minimized:7:w1000:DP-3.1_a:5:5:5:5:0:2:d:0"}) do
        equal(M.encode(M.decode(other)), other)
    end
    -- The shell's parse (^goose-minimized:(\d+):(w\d+|n[A-Za-z0-9_.-]+|x):) reads the same seq and home.
    equal(M.decode("goose-minimized:1:nmouse-free-HDMI-A-1-1:eDP-1:0:-5:1:1:2:2:l:1").home, "nmouse-free-HDMI-A-1-1")
end)
local junk = {
    ["no prefix"] = "minimized:1:w2:HDMI-A-1:0:0:1:1:0:0:d:0", ["a capital"] = "Goose-minimized:1:w2:HDMI-A-1:0:0:1:1:0:0:d:0",
    ["seq 0"] = "goose-minimized:0:w2:HDMI-A-1:0:0:1:1:0:0:d:0", ["a leading zero"] = "goose-minimized:01:w2:HDMI-A-1:0:0:1:1:0:0:d:0",
    ["workspace 0"] = "goose-minimized:1:w0:HDMI-A-1:0:0:1:1:0:0:d:0", ["w007"] = "goose-minimized:1:w007:HDMI-A-1:0:0:1:1:0:0:d:0",
    ["a negative workspace"] = "goose-minimized:1:w-2:HDMI-A-1:0:0:1:1:0:0:d:0",
    ["a space in a name"] = "goose-minimized:1:nfoo bar:HDMI-A-1:0:0:1:1:0:0:d:0",
    ["a name of 65"] = "goose-minimized:1:n" .. string.rep("a", 65) .. ":HDMI-A-1:0:0:1:1:0:0:d:0",
    ["an empty name"] = "goose-minimized:1:n:HDMI-A-1:0:0:1:1:0:0:d:0", ["another home"] = "goose-minimized:1:y2:HDMI-A-1:0:0:1:1:0:0:d:0",
    ["a monitor of 33"] = "goose-minimized:1:w2:" .. string.rep("M", 33) .. ":0:0:1:1:0:0:d:0",
    ["a slash"] = "goose-minimized:1:w2:HDMI/A:0:0:1:1:0:0:d:0", ["-0"] = "goose-minimized:1:w2:HDMI-A-1:-0:0:1:1:0:0:d:0",
    ["a negative width"] = "goose-minimized:1:w2:HDMI-A-1:0:0:-1:1:0:0:d:0", ["fs 3"] = "goose-minimized:1:w2:HDMI-A-1:0:0:1:1:3:0:d:0",
    ["fsc 4"] = "goose-minimized:1:w2:HDMI-A-1:0:0:1:1:0:4:d:0", ["handler x"] = "goose-minimized:1:w2:HDMI-A-1:0:0:1:1:0:0:x:0",
    ["pinned 2"] = "goose-minimized:1:w2:HDMI-A-1:0:0:1:1:0:0:d:2", ["a field short"] = "goose-minimized:1:w2:HDMI-A-1:0:0:1:1:0:0:d",
    ["a field more"] = "goose-minimized:1:w2:HDMI-A-1:0:0:1:1:0:0:d:0:0", ["a rule's star"] = "goose-minimized:1:w2:HDMI-A-1:0:0:1:1:0:0:d:0*",
    ["far off"] = "goose-minimized:1:w2:HDMI-A-1:1000001:0:1:1:0:0:d:0", ["a huge seq"] = "goose-minimized:" .. string.rep("9", 30) .. ":w2:HDMI-A-1:0:0:1:1:0:0:d:0",
    ["a fraction"] = "goose-minimized:1:w2:HDMI-A-1:0.5:0:1:1:0:0:d:0", ["empty"] = "", ["a newline"] = "goose-minimized:1:w2:HDMI-A-1:0:0:1:1:0:0:d:0\n",
}
for name, tag in pairs(junk) do
    check("junk is no record: " .. name, function() equal(M.decode(tag), nil) end)
end
check("the encoder refuses what the decoder would, and writes only [A-Za-z0-9_.:-]", function()
    local function record(changes)
        local r = {seq = 3, home = "w2", monitor = "HDMI-A-1", x = -10, y = 20, width = 30, height = 40, fullscreen = 0,
            client = 2, handler = "d", pinned = false}
        for key, value in pairs(changes) do r[key] = value end
        return r
    end
    local tag = M.encode(record({}))
    equal(tag, "goose-minimized:3:w2:HDMI-A-1:-10:20:30:40:0:2:d:0")
    assert(not tag:find("[^A-Za-z0-9_.:%-]"), tag)
    for _, changes in ipairs({{seq = 0}, {seq = 1.5}, {home = "w0"}, {home = "nfoo:bar"}, {home = "n\"x"}, {home = 2},
        {monitor = "HDMI A"}, {monitor = ""}, {x = 0.5}, {y = 1e7}, {width = -1}, {fullscreen = 3}, {client = -1},
        {handler = "layout"}, {pinned = 1}, {pinned = "0"}}) do
        local _, value = next(changes)
        equal(M.encode(record(changes)), nil, next(changes) .. "=" .. tostring(value))
    end
    equal(M.encode(nil), nil); equal(M.decode(nil), nil); equal(M.decode(42), nil)
end)

------------------------------------------------------------------------------------------------
-- Minimize and restore

check("a floating window goes, never shown, and comes back exactly where it was", function()
    local f = fixture()
    local b = f:window({x = -2400, y = 100, w = 700, h = 500})
    local a = f:window({x = -1748, y = 377, w = 924, h = 624})
    f:focus(b, a)
    local m = f:start()
    local first = f:mark()
    equal(m.minimize(), true)
    equal(a.workspace.name, SPECIAL); equal(a.workspace.special, true); equal(a.workspace.id, -98)
    equal(a.workspace.monitor.name, "HDMI-A-1") -- made on the focused monitor
    same(a.tags, {"goose-minimized:1:w2:HDMI-A-1:-1748:377:924:624:0:0:d:0"})
    same(f.reveals, {}) -- never shown, anywhere
    for _, monitor in ipairs(f.hl.get_monitors()) do equal(monitor.active_special_workspace, nil) end
    equal(m.is_minimized(a), true)
    -- The focus went on to the most recently used window of the workspace, and the pointer did not move.
    equal(f.hl.get_active_window(), b)
    equal(f.warps, 0); equal(f.cursor.x, -1286); equal(f.cursor.y, 720)
    same(f.configs, {"cursor.no_warps=true", "cursor.no_warps=false"})
    same(f:kinds(first), {"window.tag", "focus", "window.move.workspace"})
    equal(f:armed(), 0)
    first = f:mark()
    equal(m.restore(a), true)
    equal(a.workspace.id, 2); equal(a.monitor.name, "HDMI-A-1")
    equal(a.at.x, -1748); equal(a.at.y, 377); equal(a.size.x, 924); equal(a.size.y, 624)
    same(a.tags, {})
    equal(f.hl.get_active_window(), a); equal(f.warps, 1) -- a restore focuses like any activation
    equal(f.hl.get_workspace(SPECIAL), nil) -- emptied while hidden: destroyed
    same(f:kinds(first), {"window.move.workspace", "window.resize", "window.move.xy", "window.tag", "focus"})
    equal(m.is_minimized(a), false); equal(f:armed(), 0)
    f:clean()
end)
check("with the minimize workspace on the other screen the round trip is still exact", function()
    local f = fixture()
    local game = f:window({workspace = 1, x = 300, y = 500, w = 900, h = 600, class = "steam_app_230410"})
    local a = f:window({x = -1000, y = 800, w = 900, h = 600})
    local b = f:window({x = -2200, y = 700, w = 900, h = 600})
    f:focus(a, b, game) -- the game on eDP-1 has the focus
    local m = f:start()
    equal(m.minimize(a.address), true) -- the dock names a window by address
    equal(m.minimize("address:" .. b.address), true)
    equal(a.workspace.monitor.name, "eDP-1") -- made on the focused monitor
    -- Hyprland moved them over by the screens' offset and clamped them into eDP-1's work area.
    equal(a.at.x, 1000); equal(a.at.y, 826); equal(b.at.x, 360); equal(b.at.y, 826)
    same(a.tags, {"goose-minimized:1:w2:HDMI-A-1:-1000:800:900:600:0:0:d:0"})
    equal(f.hl.get_active_window(), game) -- neither had the focus: it stays put
    equal(m.restore(a), true)
    equal(a.monitor.name, "HDMI-A-1"); equal(a.at.x, -1000); equal(a.at.y, 800) -- Hyprland alone: (-1560, 466)
    -- With the placement refused, the window is home anyway, where Hyprland put it.
    f.fail["window.move.xy"] = "refuse"
    equal(m.restore(b), true)
    equal(b.workspace.id, 2); equal(b.at.x, -2200); equal(b.at.y, 466); same(b.tags, {}) -- not 700: clamped on the way
    f:clean()
end)
check("back on another screen: moved by the screens' origins and kept inside its work area", function()
    local f = fixture()
    local game = f:window({workspace = 1, x = 300, y = 500, w = 900, h = 600})
    local a = f:window({x = -1200, y = 900, w = 1000, h = 500})
    local big = f:window({x = -2552, y = 14, w = 2400, h = 1300})
    f:focus(game, big, a)
    local m = f:start()
    equal(m.minimize(), true)
    equal(f.hl.get_active_window(), big)
    equal(m.minimize(), true)
    f:switch_to(f.hdmi, 3) -- the user goes to workspace 3: 2, empty and hidden, is destroyed
    equal(f.hl.get_workspace(2), nil)
    f:focus(game) -- and clicks the laptop's screen
    equal(m.restore(a), true)
    equal(a.workspace.id, 1); equal(a.monitor.name, "eDP-1") -- the workspace on the focused monitor
    equal(a.at.x, 900); equal(a.at.y, 926); equal(a.size.x, 1000); equal(a.size.y, 500) -- (1360, 1260) clamped
    equal(m.restore(big), true)
    equal(big.at.x, 8); equal(big.at.y, 374); equal(big.size.x, 1892); equal(big.size.y, 1052) -- fitted to the area
    f:clean()
end)
check("on its own screen after the screen moved: a rectangle left outside it is centred, never lost off-screen", function()
    local f = fixture()
    local a = f:window({x = -1748, y = 377, w = 924, h = 624})
    f:focus(a)
    local m = f:start()
    equal(m.minimize(), true)
    same(a.tags, {"goose-minimized:1:w2:HDMI-A-1:-1748:377:924:624:0:0:d:0"})
    f.hdmi.x = 1914 -- the layout was edited meanwhile: HDMI-A-1 now lies to the right of the laptop
    equal(m.restore(a), true)
    equal(a.monitor.name, "HDMI-A-1")
    -- Centred in the work area (1928, 14, 2532 x 1350): the 2560x1440 screen less the gaps and the 62 px dock.
    equal(a.at.x, 2732); equal(a.at.y, 377); equal(a.size.x, 924); equal(a.size.y, 624)
    f:clean()
end)
check("on its own screen after a smaller mode: what sticks out is pulled in, what is inside stays, what is off is centred", function()
    local f = fixture()
    local out = f:window({x = -1400, y = 700, w = 900, h = 600}) -- sticks out right and below, its centre is inside
    local inside = f:window({x = -2400, y = 100, w = 700, h = 500})
    local off = f:window({x = -1700, y = 1000, w = 1500, h = 440}) -- its centre is below the screen
    f:focus(out, inside, off)
    local m = f:start()
    equal(m.minimize(out), true); equal(m.minimize(inside), true); equal(m.minimize(off), true)
    f.hdmi.width, f.hdmi.height = 1920, 1080 -- a lower resolution: x -2566..-646, y 0..1080
    equal(m.restore(out), true)
    equal(out.at.x, -1560); equal(out.at.y, 404); equal(out.size.x, 900); equal(out.size.y, 600) -- in (-2552, 14, 1892 x 990)
    equal(m.restore(inside), true)
    equal(inside.at.x, -2400); equal(inside.at.y, 100); equal(inside.size.x, 700); equal(inside.size.y, 500)
    equal(m.restore(off), true)
    equal(off.at.x, -2356); equal(off.at.y, 289); equal(off.size.x, 1500); equal(off.size.y, 440)
    f:clean()
end)
check("a window whose screen is gone is centred on the one it comes back to", function()
    local f = fixture()
    local w = f:window({workspace = SPECIAL, x = 100, y = 100, w = 800, h = 600,
        tags = {"goose-minimized:4:w7:DP-9:100:100:800:600:0:0:d:0"}})
    local m = f:start()
    equal(m.seq, 4); equal(f:armed(), 0)
    equal(m.restore(w), true)
    equal(w.workspace.id, 2) -- workspace 7 is gone too: the focused monitor's
    equal(w.at.x, -1686); equal(w.at.y, 389); equal(w.size.x, 800); equal(w.size.y, 600)
    f:clean()
end)
check("whole pixels on a scaled screen with fractional reservations", function()
    local f = fixture()
    f.edp.scale, f.edp.reserved = 1.5, {top = 0.5, right = 0.0, bottom = 41.5, left = 7.25}
    local game = f:window({workspace = 1, x = 100, y = 400, w = 600, h = 400})
    local a = f:window({x = -1200, y = 900, w = 1000, h = 500})
    f:focus(game, a)
    local m = f:start()
    equal(m.minimize(), true)
    f:switch_to(f.hdmi, 3)
    f:focus(game)
    equal(m.restore(a), true)
    -- eDP-1 is 1280x720 logical; its area runs from (15.25, 374.5), 1244.75 by 650: the window's far edges
    -- meet the area's at 260 and 524.5, rounded.
    equal(a.at.x, 260); equal(a.at.y, 525); equal(a.size.x, 1000); equal(a.size.y, 500)
    f:clean() -- (the fake flags any coordinate that is not a whole number)
end)
check("a tiled window comes back where the layout puts it: no geometry is sent", function()
    local f = fixture()
    local a = f:window({floating = false, x = -2552, y = 14, w = 1266, h = 1350})
    f:focus(a)
    local m = f:start()
    equal(m.minimize(), true)
    same(a.tags, {"goose-minimized:1:w2:HDMI-A-1:-2552:14:1266:1350:0:0:d:0"})
    local first = f:mark()
    equal(m.restore(a), true)
    same(f:kinds(first), {"window.move.workspace", "window.tag", "focus"})
    equal(a.floating, false); equal(a.workspace.id, 2)
    f:clean()
end)
check("maximized, fullscreen games and the PWAs' client state come back as they were", function()
    local cases = {
        {fullscreen = 1, client = 1, gone = {0, 1}, tail = ":1:1:d:0"},
        {fullscreen = 2, client = 2, gone = {0, 2}, tail = ":2:2:d:0"},
        {fullscreen = 0, client = 2, gone = {0, 2}, tail = ":0:2:d:0"}, -- fullscreen_state "0 2": the PWAs
        {fullscreen = 2, client = 0, gone = {0, 0}, tail = ":2:0:d:0"},
        {fullscreen = 1, client = 1, gone = {0, 1}, tail = ":1:1:l:0", handler = "scrolling"},
    }
    for _, case in ipairs(cases) do
        local f = fixture()
        local a = f:window({x = -2000, y = 300, w = 1000, h = 700, fullscreen = case.fullscreen, client = case.client,
            handler = case.handler})
        f:focus(a)
        local m = f:start()
        equal(m.minimize(), true)
        equal(a.fullscreen, case.gone[1]); equal(a.fullscreen_client, case.gone[2])
        -- The rectangle out of fullscreen, not the screen it covered.
        same(a.tags, {"goose-minimized:1:w2:HDMI-A-1:-2000:300:1000:700" .. case.tail})
        equal(m.restore(a), true)
        equal(a.fullscreen, case.fullscreen); equal(a.fullscreen_client, case.client)
        local sets = 0
        for _, d in ipairs(f.dispatches) do
            if d.kind == "window.fullscreen_state" then
                sets = sets + 1
                equal(d.values.action, "set"); equal(d.values.layout_aware, case.handler == "scrolling")
            end
        end
        equal(sets, case.fullscreen == 0 and 0 or 2) -- the PWAs' state is never touched
        f:clean()
    end
end)
check("a pinned window is unpinned to go, and pinned again when it comes back", function()
    local f = fixture()
    local a = f:window({pinned = true, x = -900, y = 900, w = 400, h = 300})
    f:focus(a)
    local m = f:start()
    local first = f:mark()
    equal(m.minimize(), true)
    equal(a.pinned, false); equal(a.workspace.name, SPECIAL)
    same(a.tags, {"goose-minimized:1:w2:HDMI-A-1:-900:900:400:300:0:0:d:1"})
    same(f:kinds(first), {"window.pin", "window.tag", "window.move.workspace"})
    first = f:mark()
    equal(m.restore(a), true)
    equal(a.pinned, true); equal(a.workspace.id, 2)
    same(f:kinds(first), {"window.move.workspace", "window.resize", "window.move.xy", "window.pin", "window.tag", "focus"})
    f:clean()
end)
check("a window from a named workspace (Show Desktop's) goes back to it by name", function()
    local f = fixture()
    f:switch_to(f.hdmi, "name:mouse-free-HDMI-A-1-1")
    local a = f:window({workspace = "name:mouse-free-HDMI-A-1-1", x = -1500, y = 200})
    local game = f:window({workspace = 1, x = 100, y = 400, w = 600, h = 400})
    f:focus(a)
    local m = f:start()
    equal(m.minimize(), true)
    same(a.tags, {"goose-minimized:1:nmouse-free-HDMI-A-1-1:HDMI-A-1:-1500:200:800:600:0:0:d:0"})
    f:focus(game)
    local first = f:mark()
    equal(m.restore(a), true)
    equal(a.workspace.name, "mouse-free-HDMI-A-1-1"); equal(a.workspace.id, -1337)
    equal(f.dispatches[first].values.workspace, "name:mouse-free-HDMI-A-1-1") -- by name, never its negative id
    f:clean()
end)
check("a window put there by someone else, with no record, comes back to the focused screen as it is", function()
    local f = fixture()
    f:switch_to(f.hdmi, "name:mouse-free-HDMI-A-1-1") -- that screen shows a named workspace
    local w = f:window({workspace = SPECIAL, x = -2000, y = 200, w = 800, h = 600})
    local m = f:start()
    equal(f:armed(), 0) -- an untagged window there is left alone
    equal(#m.list(), 1); equal(m.list()[1].home, "x"); equal(m.is_minimized(w), true)
    local first = f:mark()
    equal(m.restore(w), true)
    equal(w.workspace.name, "mouse-free-HDMI-A-1-1") -- the shown one, by name: never a negative number
    equal(f.dispatches[first].values.workspace, "name:mouse-free-HDMI-A-1-1")
    same(f:kinds(first), {"window.move.workspace", "focus"}) -- no geometry, pin or fullscreen to put back
    f:clean()
end)
check("restore(w, {focus = false}) leaves the focus alone", function()
    local f = fixture()
    local b = f:window({x = -2400, y = 100})
    local a = f:window({x = -1500, y = 300})
    f:focus(b, a)
    local m = f:start()
    m.minimize()
    local first = f:mark()
    equal(m.restore(a, {focus = false}), true)
    equal(a.workspace.id, 2); equal(f.hl.get_active_window(), b)
    for _, kind in ipairs(f:kinds(first)) do assert(kind ~= "focus", "focused") end
    f:clean()
end)
check("a window that the agent sidebar squeezed is recorded as it was before", function()
    local f = fixture()
    local a = f:window({x = -2552, y = 100, w = 1600, h = 900})
    local b = f:window({x = -2000, y = 300, w = 600, h = 400})
    f:focus(b, a)
    goose_agent_workspace = {entries = {
        [a.stable_id] = {before = {-2552, 100, 2200, 900}, after = {-2551, 101, 1600, 900}}, -- within the 2 px
        [b.stable_id] = {before = {-2400, 300, 900, 400}, after = {-2100, 300, 600, 400}}, -- moved since: its own
    }}
    local m = f:start()
    equal(m.minimize(a), true); equal(m.minimize(b), true)
    goose_agent_workspace = nil
    same(a.tags, {"goose-minimized:1:w2:HDMI-A-1:-2552:100:2200:900:0:0:d:0"})
    same(b.tags, {"goose-minimized:2:w2:HDMI-A-1:-2000:300:600:400:0:0:d:0"})
    equal(m.restore(a), true)
    equal(a.size.x, 2200)
    f:clean()
end)

------------------------------------------------------------------------------------------------
-- Focus

check("the focus goes to the most recently used window of its workspace, and never visits the other screen", function()
    local f = fixture()
    local game = f:window({workspace = 1, x = 200, y = 400, w = 1600, h = 1000, class = "steam_app_230410"})
    local b = f:window({x = -2500, y = 50, w = 600, h = 400})
    local c = f:window({x = -2500, y = 700, w = 600, h = 400})
    local a = f:window({x = -1500, y = 300, w = 900, h = 700})
    f:focus(game, b, c, a)
    f:point(1000, 900) -- the pointer rests on the game
    local m = f:start()
    local log = #f.focus_log
    equal(m.minimize(), true)
    equal(f.hl.get_active_window(), c); equal(f.hl.get_active_monitor().name, "HDMI-A-1")
    for i = log + 1, #f.focus_log do assert(f.focus_log[i] ~= game.address, "the game had the focus for a moment") end
    equal(f.warps, 0); equal(f.cursor.x, 1000); equal(f.cursor.y, 900) -- the pointer stays on the game's screen
    -- A hidden (swallowed) window takes no focus, nor does one of another workspace: with c minimized too,
    -- nothing on 2 is left to take it, and Hyprland gives it to what is under the pointer.
    f:s(b).hidden = true
    log = #f.focus_log
    equal(m.minimize(), true)
    for i = log + 1, #f.focus_log do assert(f.focus_log[i] ~= f:s(b).address, "a hidden window got the focus") end
    equal(f.hl.get_active_window(), game)
    f:clean()
end)
check("alone on its workspace: Hyprland's own choice stands, and no screen or workspace is focused by force", function()
    local f = fixture()
    local game = f:window({workspace = 1, x = 200, y = 400, w = 1600, h = 1000})
    local a = f:window({x = -1500, y = 300, w = 900, h = 700})
    f:focus(game, a)
    f:point(1000, 900)
    local m = f:start()
    local first = f:mark()
    equal(m.minimize(), true)
    same(f:kinds(first), {"window.tag", "window.move.workspace"})
    equal(f.hl.get_active_window(), game) -- what is under the pointer (CInputManager::refocus)
    equal(m.restore(a), true) -- (a restore warps the pointer onto the window)
    f:point(-1286, 720)
    equal(m.minimize(), true)
    equal(f.hl.get_active_window(), nil) -- with the pointer on its own, now empty, screen: nothing
    f:clean()
end)
check("a user who keeps cursor:no_warps keeps it", function()
    local f = fixture()
    f.config["cursor.no_warps"] = true
    local b = f:window({x = -2400, y = 100})
    local a = f:window({x = -1500, y = 300})
    f:focus(b, a)
    local m = f:start()
    equal(m.minimize(), true)
    equal(f.hl.get_active_window(), b); same(f.configs, {}); equal(f.config["cursor.no_warps"], true)
    f:clean()
end)

------------------------------------------------------------------------------------------------
-- Refusals and failures

check("no window, a closed or unmapped or hidden one, or an address of nothing: \"none\", and nothing happens", function()
    local f = fixture()
    local a = f:window({x = -1500, y = 300})
    local b = f:window({x = -2400, y = 100})
    local c = f:window({x = -2400, y = 800})
    local d = f:window({x = -1000, y = 800})
    f:focus(c, b, d, a)
    local m = f:start()
    f:close(b)
    f:close(c, true) -- one whose object raises once it is gone
    f:s(d).hidden = true
    local function none(...)
        local result, why = m.minimize(...)
        equal(result, false); equal(why, "none")
        result, why = m.restore(...)
        equal(result, false); equal(why, "none")
    end
    -- A closed window never falls back to the active one.
    none(b); none(c)
    local result, why = m.minimize(d) -- a hidden (swallowed) window is not one to minimize
    equal(result, false); equal(why, "none")
    result, why = m.restore(d)
    equal(result, false); equal(why, "not_minimized")
    none("0xdeadbeef"); none("address:0xdeadbeef"); none("foo"); none(""); none(42); none({}); none(true)
    -- An object that reads like a window but is not that window any more.
    none({address = a.address, stable_id = 1, pid = a.pid, initial_class = a.class, mapped = true})
    f:unfocus()
    none()
    equal(#f.dispatches, 0)
    equal(a.workspace.id, 2); same(a.tags, {})
    f:s(d).hidden = false; f:s(d).mapped = false
    none(d)
    f:clean()
end)
check("already minimized, on another special workspace, grouped, a released game: refused, untouched", function()
    local f = fixture()
    local a = f:window({x = -1500, y = 300})
    local scratch = f:window({workspace = "special:scratch"})
    local grouped = f:window({x = -2400, y = 100, group = {}})
    local game = f:window({workspace = 1, x = 100, y = 400, w = 1600, h = 900, fullscreen = 2})
    f:focus(a)
    local m = f:start()
    equal(m.minimize(a), true)
    local function refused(w, reason)
        local result, why = m.minimize(w)
        equal(result, false); equal(why, reason)
    end
    local first = f:mark()
    refused(a, "minimized"); refused(scratch, "special"); refused(grouped, "grouped")
    desktop_mouse_escape = {status = function(address) return address == game.address and "RELEASED" or "IDLE" end}
    refused(game, "released")
    equal(#f.dispatches, first - 1)
    -- A status that fails is no release.
    desktop_mouse_escape = {status = function() error("helper gone") end}
    equal(m.minimize(game), true)
    desktop_mouse_escape = nil
    local result, why = m.restore(grouped)
    equal(result, false); equal(why, "not_minimized")
    f:clean()
end)
check("a refused, raising, silent or ignored move: false, and the window keeps its place, pin, tags and focus", function()
    for _, failure in ipairs({"refuse", "raise", "nil", "ignore"}) do
        local f = fixture()
        local b = f:window({x = -2400, y = 100})
        local a = f:window({x = -1500, y = 300, w = 400, h = 300, pinned = true})
        f:focus(b, a)
        local m = f:start()
        f.fail["window.move.workspace"] = failure
        local result, why = m.minimize()
        equal(result, false); equal(why, "refused")
        equal(a.workspace.id, 2); same(a.tags, {}); equal(a.pinned, true)
        equal(f.hl.get_active_window(), a) -- the focus handed over is handed back
        equal(f:armed(), 0); equal(m.busy, false); equal(f.warps, 0)
        f.fail = {}
        equal(m.minimize(), true); equal(seq_of(a), 1) -- the failure used no number
        f:clean()
    end
end)
check("a window that will not leave fullscreen is left as it was: \"fullscreen\"", function()
    for _, failure in ipairs({"refuse", "raise", "nil", "ignore"}) do
        local f = fixture()
        local a = f:window({fullscreen = 1, client = 1})
        f:focus(a)
        local m = f:start()
        f.fail["window.fullscreen_state"] = function(action) return action.values.internal == 0 and failure or nil end
        local result, why = m.minimize()
        equal(result, false); equal(why, "fullscreen")
        equal(a.fullscreen, 1); equal(a.fullscreen_client, 1); equal(a.workspace.id, 2); same(a.tags, {})
        f:clean()
    end
end)
check("an unpin or a tag that fails: refused, and fullscreen and the pin are put back", function()
    for _, kind in ipairs({"window.pin", "window.tag"}) do
        for _, failure in ipairs({"refuse", "raise", "nil", "ignore"}) do
            local f = fixture()
            local a = f:window({pinned = kind == "window.pin", fullscreen = kind == "window.tag" and 1 or 0, client = 1})
            f:focus(a)
            local m = f:start()
            f.fail[kind] = function(action)
                if kind == "window.tag" and action.values.tag:sub(1, 1) == "-" then return nil end
                if kind == "window.pin" and action.values.action == "enable" then return nil end
                return failure
            end
            local result, why = m.minimize()
            equal(result, false); equal(why, "refused") -- a tag that answers ok yet is not there too
            equal(a.workspace.id, 2); equal(a.pinned, kind == "window.pin")
            equal(a.fullscreen, kind == "window.tag" and 1 or 0); same(a.tags, {})
            f:clean()
        end
    end
end)
check("the fake: an expired window object as a target falls on the active window, a dead selector on nothing", function()
    -- What the module avoids by naming every window by address.
    local f = fixture()
    local a = f:window({}); local b = f:window({x = -1000})
    f:focus(a)
    f:close(b)
    equal(f.hl.dispatch(f.hl.dsp.window.tag({tag = "+oops", window = b})).ok, true)
    same(a.tags, {"oops"}); equal(#f.violations, 1)
    equal(f.hl.dispatch(f.hl.dsp.window.tag({tag = "+fine", window = "address:" .. f:s(b).address})).ok, true)
    same(a.tags, {"oops"})
    equal(f.hl.dsp.focus({window = b}), nil) -- hl.focus is left with no selector: no dispatcher at all
end)

------------------------------------------------------------------------------------------------
-- Restore paths

check("Super+Shift+H brings back the last one minimized from the focused screen's workspace, else the last one", function()
    local f = fixture()
    local x = f:window({workspace = 2, x = -2400, y = 100})
    local y = f:window({workspace = 1, x = 100, y = 400})
    local z = f:window({workspace = 2, x = -1500, y = 300})
    local m = f:start()
    for _, w in ipairs({x, y, z}) do equal(m.minimize(w), true) end
    equal(seq_of(x), 1); equal(seq_of(y), 2); equal(seq_of(z), 3)
    equal(m.restore_last(), true); equal(z.workspace.id, 2) -- 3, from 2, shown here
    equal(m.restore_last(), true); equal(x.workspace.id, 2) -- 1 before 2: y belongs to the other screen
    equal(m.restore_last(), true); equal(y.workspace.id, 1); equal(f.hl.get_active_window(), y)
    local result, why = m.restore_last()
    equal(result, false); equal(why, "none")
    -- From the laptop's screen its own come first.
    for _, w in ipairs({x, y, z}) do equal(m.minimize(w), true) end
    f:focus(f:window({workspace = 1, x = 900, y = 900}))
    equal(m.restore_last(), true); equal(y.workspace.id, 1)
    equal(m.restore_last(), true); equal(z.workspace.id, 2) -- then simply the most recent
    f:clean()
end)
check("after a reload the numbering goes on from the windows' own records", function()
    local f = fixture()
    local a, b, c = f:window({x = -2400}), f:window({x = -1800}), f:window({x = -1200})
    local m = f:start()
    equal(m.minimize(a), true); equal(m.minimize(b), true)
    local again = f:reload() -- the Lua state is rebuilt: no previous instance, no listeners
    equal(again.seq, 2); equal(f:listeners(), 3); equal(f:armed(), 0)
    equal(again.minimize(c), true); equal(seq_of(c), 3)
    local order = {}
    for _, entry in ipairs(again.list()) do order[#order + 1] = entry.address end
    same(order, {c.address, b.address, a.address})
    equal(again.restore_last(), true); equal(c.workspace.id, 2)
    f:clean()
end)
check("list(): the most recently minimized first, then those without a record; plain values only", function()
    local f = fixture()
    local a, b, c = f:window({x = -2400}), f:window({x = -1800}), f:window({x = -1200})
    local untagged = f:window({workspace = SPECIAL})
    local junked = f:window({workspace = SPECIAL, tags = {"goose-minimized:x"}})
    local m = f:start()
    for _, w in ipairs({b, a, c}) do m.minimize(w) end
    local list = m.list()
    local order = {}
    for _, entry in ipairs(list) do
        order[#order + 1] = entry.address
        local keys = 0
        for key, value in pairs(entry) do
            keys = keys + 1
            assert(type(value) == "string" or type(value) == "number", key .. " is a " .. type(value))
        end
        equal(keys, 4); equal(getmetatable(entry), nil)
    end
    same(order, {c.address, a.address, b.address, untagged.address, junked.address})
    equal(list[1].seq, 3); equal(list[1].home, "w2"); equal(list[1].stable_id, c.stable_id)
    equal(list[4].seq, 0); equal(list[4].home, "x"); equal(list[5].home, "x")
    f:clean()
end)
check("renumber(a, b) swaps the workspaces minimized windows belong to, even ones that are not open", function()
    local f = fixture()
    local two = f:window({workspace = 2, x = -2400})
    local five = f:window({workspace = 5, x = -1800})
    local seven = f:window({workspace = 7, x = -1200})
    local one = f:window({workspace = 1, x = 100, y = 400})
    local m = f:start()
    for _, w in ipairs({two, five, seven, one}) do equal(m.minimize(w), true) end
    equal(f.hl.get_workspace(5), nil) -- emptied while hidden: workspace 5 is not open
    local lookups = f.lookups
    equal(m.renumber(2, 5), true)
    equal(f.lookups, lookups) -- no workspace is looked up
    same(two.tags, {"goose-minimized:1:w5:HDMI-A-1:-2400:200:800:600:0:0:d:0"})
    same(five.tags, {"goose-minimized:2:w2:HDMI-A-1:-1800:200:800:600:0:0:d:0"})
    same(seven.tags, {"goose-minimized:3:w7:HDMI-A-1:-1200:200:800:600:0:0:d:0"})
    same(one.tags, {"goose-minimized:4:w1:eDP-1:100:400:800:600:0:0:d:0"})
    local first = f:mark()
    equal(m.renumber(5, 5), true); equal(#f.dispatches, first - 1)
    for _, bad in ipairs({{0, 3}, {1.5, 2}, {"2", 3}, {nil, 2}, {-1, 2}, {2, math.huge}}) do
        local result, why = m.renumber(bad[1], bad[2])
        equal(result, false); equal(why, "none")
    end
    equal(m.restore(five), true); equal(five.workspace.id, 2)
    f:clean()
end)
check("dsp(): the shell's way in gives a no-op dispatcher back, whatever it is given, and never raises", function()
    local f = fixture()
    local a = f:window({x = -1500, y = 300})
    local b = f:window({x = -2400, y = 100})
    f:focus(b, a)
    local m = f:start()
    equal(m.dsp("minimize", a.address).kind, "no_op"); equal(a.workspace.name, SPECIAL)
    equal(m.dsp("restore", a.address).kind, "no_op"); equal(a.workspace.id, 2)
    equal(m.dsp("minimize", (a.address:upper():gsub("^0X", "0x"))).kind, "no_op") -- the same window
    equal(a.workspace.name, SPECIAL)
    local first = f:mark()
    for _, bad in ipairs({{"minimize"}, {"minimize", 42}, {"minimize", "address:" .. b.address}, {"minimize", "0x"},
        {"minimize", "0xzz"}, {"minimize", b.address .. "'"}, {"maximize", b.address}, {nil, b.address},
        {"restore", "0x1 0x2"}, {"restore", b.address}}) do
        equal(m.dsp(bad[1], bad[2]).kind, "no_op")
    end
    equal(#f.dispatches, first - 1)
    f.fail = setmetatable({}, {__index = function() return "raise" end})
    equal(m.dsp("minimize", b.address).kind, "no_op") -- the compositor raising on every dispatch
    equal(b.workspace.id, 2)
    f:clean()
end)
check("is_minimized(): a window object or an address", function()
    local f = fixture()
    local a = f:window({}); local b = f:window({x = -1000})
    local m = f:start()
    equal(m.is_minimized(a), false)
    m.minimize(a)
    equal(m.is_minimized(a), true); equal(m.is_minimized(a.address), true); equal(m.is_minimized("address:" .. a.address), true)
    equal(m.is_minimized(b), false); equal(m.is_minimized("0xdead"), false); equal(m.is_minimized(nil), false)
    f:close(a)
    equal(m.is_minimized(a), false)
    f:clean()
end)

------------------------------------------------------------------------------------------------
-- The safety net

check("something else focuses a minimized window: it comes home a turn later, the others stay hidden", function()
    local f = fixture()
    local b = f:window({x = -2500, y = 50, w = 600, h = 400})
    local a = f:window({x = -1500, y = 300, w = 900, h = 700})
    local c = f:window({x = -1000, y = 700, w = 600, h = 500})
    f:focus(b, c, a)
    local m = f:start()
    equal(m.minimize(a), true); equal(m.minimize(c), true)
    equal(f.hl.get_active_window(), b)
    -- The Task Manager focuses its own window by address: Hyprland shows the workspace on the focused monitor.
    equal(f.hl.dispatch(f.hl.dsp.focus({window = "address:" .. a.address})).ok, true)
    same(f.reveals, {SPECIAL .. " on HDMI-A-1"})
    equal(f.hl.get_active_window(), a)
    equal(f:armed(), 1) -- one timer, however many events
    equal(f:tick(), 1)
    equal(a.workspace.id, 2); same(a.tags, {}); equal(f.hl.get_active_window(), a)
    equal(a.at.x, -1500); equal(a.at.y, 300)
    equal(c.workspace.name, SPECIAL); equal(#c.tags, 1) -- still minimized
    equal(f.hl.get_monitor("HDMI-A-1").active_special_workspace, nil)
    equal(f:armed(), 0)
    f:clean()
end)
check("someone shows the minimize workspace: hidden a turn later, and the window it focused comes home", function()
    local f = fixture()
    local b = f:window({x = -2500, y = 50, w = 600, h = 400})
    local a = f:window({x = -1500, y = 300, w = 900, h = 700})
    f:focus(b, a)
    local m = f:start()
    m.minimize(a)
    f:point(1200, 800) -- on the laptop's screen, where the window will appear
    f.hl.get_monitor("eDP-1"):set_special_workspace(SPECIAL:sub(9)) -- a toggle there
    equal(f.hl.get_active_window(), a) -- it came up under the pointer
    equal(f:armed(), 1)
    f:tick()
    equal(f.hl.get_monitor("eDP-1").active_special_workspace, nil)
    equal(a.workspace.id, 2); same(a.tags, {})
    equal(a.at.x, -1500); equal(a.at.y, 300) -- back from the other screen exactly
    -- Shown with nothing to focus there: only hidden.
    equal(m.minimize(a), true)
    f:point(1900, 1430) -- a corner of eDP-1 nothing covers
    f.hl.get_monitor("eDP-1"):set_special_workspace(SPECIAL:sub(9))
    f:tick()
    equal(f.hl.get_monitor("eDP-1").active_special_workspace, nil); equal(a.workspace.name, SPECIAL)
    equal(f:armed(), 0)
    f:clean()
end)
check("restoring while the workspace is shown hides it first: the focus never lands on another minimized window", function()
    local f = fixture()
    local b = f:window({x = -2500, y = 50, w = 600, h = 400})
    local a = f:window({x = -1500, y = 300, w = 900, h = 700})
    local c = f:window({x = -1400, y = 400, w = 900, h = 700})
    f:focus(b, a, c)
    local m = f:start()
    m.minimize(a); m.minimize(c)
    f.hl.get_monitor("HDMI-A-1"):set_special_workspace(SPECIAL:sub(9))
    f:focus(c)
    local log = #f.focus_log
    equal(m.restore(c), true)
    for i = log + 1, #f.focus_log do assert(f.focus_log[i] ~= a.address, "a minimized window got the focus") end
    equal(f.hl.get_active_window(), c); equal(c.workspace.id, 2)
    equal(f.hl.get_monitor("HDMI-A-1").active_special_workspace, nil)
    f:tick() -- the reveal's own turn: nothing left to do
    equal(a.workspace.name, SPECIAL); equal(f.hl.get_active_window(), c); equal(f:armed(), 0)
    f:clean()
end)
check("minimizing while the workspace is shown somewhere hides it at once, and the focus still goes on", function()
    local f = fixture()
    local b = f:window({x = -2400, y = 100, w = 600, h = 400})
    local a = f:window({x = -1500, y = 300})
    local old = f:window({x = -1000, y = 800, w = 500, h = 400})
    f:focus(b, old, a)
    local m = f:start()
    equal(m.minimize(old), true)
    f:point(1900, 1430) -- nothing under the pointer on eDP-1
    f.hl.get_monitor("eDP-1"):set_special_workspace(SPECIAL:sub(9)) -- shown there, the turn not come yet
    f:focus(a)
    equal(f:armed(), 1)
    equal(m.minimize(), true)
    -- It landed on a shown workspace: hidden again before the call returned. Hiding it focused nothing on
    -- eDP-1, so the focus was handed to b once more.
    equal(f.hl.get_monitor("eDP-1").active_special_workspace, nil); equal(a.workspace.name, SPECIAL)
    equal(f.hl.get_active_window(), b)
    f:tick()
    equal(f:armed(), 0); equal(a.workspace.name, SPECIAL); equal(old.workspace.name, SPECIAL)
    f:clean()
end)
check("a user's own special workspace (a scratchpad) is never hidden", function()
    local f = fixture()
    local note = f:window({workspace = "special:scratch", x = 300, y = 500})
    local a = f:window({x = -1500, y = 300})
    f:focus(a)
    f:show(f.edp, f:workspace("special:scratch"))
    f:focus(a)
    local m = f:start()
    equal(f:armed(), 0) -- not ours
    equal(m.minimize(), true); equal(m.restore(a), true)
    equal(m.minimize(a), true)
    f.hl.get_monitor("HDMI-A-1"):set_special_workspace(SPECIAL:sub(9))
    f:tick()
    equal(f.hl.get_monitor("HDMI-A-1").active_special_workspace, nil)
    equal(f.hl.get_monitor("eDP-1").active_special_workspace.name, "special:scratch")
    equal(note.workspace.name, "special:scratch")
    for _, call in ipairs(f.special_calls) do assert(not call:find("^eDP%-1 nil"), "hid eDP-1's scratchpad") end
    f:clean()
end)
check("a restore the compositor refuses leaves the window minimized, with its record", function()
    for _, failure in ipairs({"refuse", "raise", "nil", "ignore"}) do
        local f = fixture()
        local a = f:window({x = -1500, y = 300})
        f:focus(a)
        local m = f:start()
        equal(m.minimize(), true)
        local tag = a.tags[1]
        f.fail["window.move.workspace"] = failure
        local result, why = m.restore(a)
        equal(result, false); equal(why, "refused")
        equal(a.workspace.name, SPECIAL); same(a.tags, {tag}); equal(f:armed(), 0)
        f.fail = {}
        equal(m.restore_last(), true); equal(a.workspace.id, 2)
        f:clean()
    end
end)
check("a window moved home by someone else loses its record a turn later; untagged moves are none of ours", function()
    local f = fixture()
    local a = f:window({x = -1500, y = 300})
    local b = f:window({x = -2400, y = 100})
    f:focus(b, a)
    local m = f:start()
    m.minimize(a)
    -- Notes moves its own window back with a plain silent move.
    f.hl.dispatch(f.hl.dsp.window.move({workspace = 2, follow = false, window = "address:" .. a.address}))
    equal(a.workspace.id, 2); equal(#a.tags, 1); equal(f:armed(), 1)
    f:tick()
    same(a.tags, {}); equal(f:armed(), 0)
    -- Others' windows moving about arm nothing, even into the minimize workspace.
    f.hl.dispatch(f.hl.dsp.window.move({workspace = 3, follow = false, window = "address:" .. b.address}))
    f.hl.dispatch(f.hl.dsp.window.move({workspace = "special:scratch", follow = false, window = "address:" .. b.address}))
    f.hl.dispatch(f.hl.dsp.window.move({workspace = SPECIAL, follow = false, window = "address:" .. b.address}))
    equal(f:armed(), 0); equal(b.workspace.name, SPECIAL); same(b.tags, {})
    f:clean()
end)
check("start() leaves what happened while nobody listened to the safety net: nothing is dispatched at once", function()
    local f = fixture()
    local stale = f:window({x = -1500, y = 300, tags = {"goose-minimized:9:w2:HDMI-A-1:-1500:300:800:600:0:0:d:0", "keep"}})
    local hidden = f:window({workspace = SPECIAL, tags = {"goose-minimized:4:w2:HDMI-A-1:-2000:200:800:600:0:0:d:0"}})
    f:show(f.edp, f:workspace(SPECIAL))
    local m = f:start()
    equal(#f.dispatches, 0); equal(f:armed(), 1)
    equal(m.seq, 9)
    f:tick()
    same(stale.tags, {"keep"})
    equal(f.hl.get_monitor("eDP-1").active_special_workspace, nil)
    equal(hidden.workspace.name, SPECIAL) -- nobody focused it there: it stays minimized
    equal(f:armed(), 0)
    f:clean()
end)
check("event arguments may be destroyed objects: the listeners read them safely", function()
    local f = fixture()
    local m = f:start()
    local gone = {}
    for _, raising in ipairs({false, true}) do
        local w = f:window({tags = {"goose-minimized:1:w2:HDMI-A-1:0:0:1:1:0:0:d:0"}})
        f:close(w, raising)
        gone[#gone + 1] = w
    end
    f:switch_to(f.hdmi, 9)
    local nine = f.hl.get_workspace(9)
    f:switch_to(f.hdmi, 2) -- 9, empty and hidden, is destroyed
    equal(nine.id, nil)
    f:emit("window.active", gone[1], 0); f:emit("window.active", gone[2], 0)
    f:emit("workspace.special_active", nine, f.hl.get_monitor("HDMI-A-1")); f:emit("workspace.special_active", gone[2], nil)
    f:emit("window.move_to_workspace", gone[1], nine); f:emit("window.move_to_workspace", gone[2], gone[2])
    equal(f:armed(), 0); equal(m.stopped, false)
    f:clean()
end)

------------------------------------------------------------------------------------------------
-- Re-entrancy, stop and rest

check("what our own dispatches make Hyprland emit reaches the listeners and is ignored; others calling in meanwhile get \"busy\"", function()
    local f = fixture()
    local b = f:window({x = -2400, y = 100})
    local a = f:window({x = -1500, y = 300})
    local c = f:window({x = -1000, y = 800})
    f:focus(c, b, a)
    local m = f:start()
    local answers = {}
    f.hl.on("window.move_to_workspace", function()
        local result, why = m.minimize(c)
        answers[#answers + 1] = tostring(result) .. " " .. tostring(why)
    end)
    local delivered = f.delivered
    equal(m.minimize(a), true)
    assert(f.delivered > delivered + 2, "no events reached the listeners")
    same(answers, {"false busy"})
    equal(f:armed(), 0); equal(m.busy, false)
    equal(m.restore(a), true)
    same(answers, {"false busy", "false busy"})
    equal(f:armed(), 0); equal(c.workspace.id, 2)
    f:clean()
end)
check("an error inside is a refusal: busy is cleared and the next call works", function()
    local f = fixture()
    local a = f:window({x = -1500, y = 300})
    f:focus(a)
    local m = f:start()
    local real = f.hl.get_windows
    f.hl.get_windows = function() error("boom") end
    local result, why = m.minimize()
    equal(result, false); equal(why, "refused"); equal(m.busy, false)
    assert(m.error and m.error:find("boom"), tostring(m.error))
    equal(#f.dispatches, 0); same(a.tags, {}) -- everything it needs is read before anything changes
    same(m.list(), {})
    f.hl.get_windows = real
    equal(m.minimize(), true)
end)
check("start() stops the instance it replaces; a stopped one does nothing; a previous without stop is fine", function()
    local f = fixture()
    local a = f:window({x = -1500, y = 300})
    local b = f:window({x = -2400, y = 100})
    f:focus(b, a)
    local first = f:start()
    local second = f:start({previous = first})
    equal(first.stopped, true); equal(f:listeners(), 3)
    for _, call in ipairs({function() return first.minimize(a) end, function() return first.restore(a) end,
        function() return first.restore_last() end, function() return first.renumber(1, 2) end}) do
        local result, why = call()
        equal(result, false); equal(why, "stopped")
    end
    equal(first.is_minimized(a), false); same(first.list(), {}); equal(first.dsp("minimize", a.address).kind, "no_op")
    equal(a.workspace.id, 2)
    equal(second.minimize(a), true)
    equal(first.is_minimized(a), false)
    -- stop() disarms a pending turn and takes its listeners.
    f.hl.get_monitor("HDMI-A-1"):set_special_workspace(SPECIAL:sub(9))
    equal(f:armed(), 1)
    second.stop()
    equal(f:armed(), 0); equal(f:listeners(), 0)
    equal(f:tick(), 0)
    equal(f.hl.get_monitor("HDMI-A-1").active_special_workspace.name, SPECIAL) -- nobody hides it now
    local third = f:start({previous = {}})
    equal(third.stopped, false); equal(f:listeners(), 3); equal(f:armed(), 1) -- it finds the workspace shown
    f:tick()
    equal(f.hl.get_monitor("HDMI-A-1").active_special_workspace, nil)
    f:clean()
end)
check("nothing is armed at rest, however much goes on", function()
    local f = fixture()
    local windows = {}
    for i = 1, 6 do windows[i] = f:window({workspace = i % 2 + 1, x = (i % 2 == 0) and 100 or -2400 + i * 100, y = 400}) end
    f:focus(table.unpack(windows))
    local m = f:start()
    for round = 1, 3 do
        for _, w in ipairs(windows) do m.minimize(w) end
        equal(f:armed(), 0, "round " .. round)
        for _ = 1, 3 do m.restore_last() end
        for _, w in ipairs(windows) do m.restore(w) end
        equal(f:armed(), 0, "round " .. round)
    end
    equal(#f.timers, 0)
    f:clean()
end)

print(string.format("%d checks passed", tests))
