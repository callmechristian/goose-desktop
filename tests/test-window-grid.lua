-- window-grid.lua against a scripted Hyprland: no compositor is contacted.
--     lua5.4 tests/test-window-grid.lua home/.config/hypr/window-grid.lua
-- The expected positions are worked out by hand from the model: 6 divisions per 660 px, lines at
-- floor(length * k / n), the leading edge gaps_in before a line and gaps_out at the screen, stops one
-- gap (2 * gaps_in) beside other windows, and stops that crowd a stronger one (within a quarter cell)
-- left out: ranked screen edge, beside a window, lined up with a window in the way, centre, lined up
-- with a window apart, grid line.
local path = arg[1] or "window-grid.lua"
local M = dofile(path)
local zones_path = path:gsub("[^/]*$", "window-zones.lua")
local ZONES = dofile(zones_path)
local tests = 0
local function check(name, fn)
    fn(); tests = tests + 1; print("PASS " .. name)
end
local function equal(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end
-- Lists compare element by element, so a failure names the first difference.
local function same(actual, expected)
    for i = 1, math.max(#actual, #expected) do
        assert(actual[i] == expected[i], "differs at " .. i .. ": " .. tostring(actual[i]) .. " ~= "
            .. tostring(expected[i]) .. " (got {" .. table.concat(actual, ", ") .. "})")
    end
end
local function positions(stops)
    local out = {}
    for _, stop in ipairs(stops) do out[#out + 1] = stop.position end
    return out
end
local function kinds(stops)
    local out = {}
    for _, stop in ipairs(stops) do out[#out + 1] = stop.kind:sub(1, 1) end
    return table.concat(out)
end
-- position -> kind: asks of one position whether it is a stop.
local function by_position(stops)
    local out = {}
    for _, stop in ipairs(stops) do out[stop.position] = stop.kind end
    return out
end

-- The live layout: the Dell on the left with a 62 px dock at its bottom (a float, as Hyprland
-- reports reservations), the laptop on the right.
local function monitors()
    return {
        {id = 1, name = "HDMI-A-1", x = -2566, y = 0, width = 2560, height = 1440, scale = 1, transform = 0,
            reserved = {top = 0.0, right = 0.0, bottom = 62.0, left = 0.0}},
        {id = 0, name = "eDP-1", x = -6, y = 360, width = 1920, height = 1080, scale = 1, transform = 0,
            reserved = {top = 0.0, right = 0.0, bottom = 0.0, left = 0.0}},
    }
end
-- The HDMI-A-1 usable area as axes: 2560 wide from x = -2566, 1378 high (the dock's 62 px reserved).
local function axis_x() return {start = -2566, length = 2560, edge = 14, inner = 7} end
local function axis_y() return {start = 0, length = 1378, edge = 14, inner = 7} end

local function fixture()
    local f = {windows = {}, dispatches = {}, resizes = {}, violations = {}, monitors = monitors(), next_id = 1}
    f.hl = {
        -- Everything, mapped or not: the module has to filter for itself.
        get_windows = function() return {table.unpack(f.windows)} end,
        get_window = function(selector)
            local address = selector:match("^address:(0x%x+)$")
            for _, w in ipairs(f.windows) do
                if w.mapped and w.address == address then return w end
            end
        end,
        get_active_window = function() return f.active end,
        dsp = {window = {move = function(values) return {kind = "move", values = values} end,
            resize = function(values) return {kind = "resize", values = values} end}},
        -- Actions::move: absolute coordinates move a floating window (a tiled one silently not, yet it
        -- answers ok), the native direction move goes to the layout; both refuse a fullscreen or
        -- maximized window.
        dispatch = function(action)
            if f.raise then error("dispatch raised") end
            if f.silent then return nil end
            local v = action.values
            local w = v.window
            f.dispatches[#f.dispatches + 1] = {window = w, x = v.x, y = v.y, relative = v.relative, direction = v.direction}
            if not w or not w.address then
                f.violations[#f.violations + 1] = "a dispatch must name a live window: an expired object targets the active one"
                return {ok = false}
            end
            if w.fullscreen ~= 0 then return {ok = false, error = "Window is fullscreen"} end
            if f.refuse then return {ok = false, error = "refused"} end
            if v.direction then return {ok = f.native_ok ~= false} end
            if action.kind == "resize" then
                f.resizes[#f.resizes + 1] = v
                if v.relative then return {ok = true} end -- a tiled window's split moves
                if math.type(v.x) ~= "integer" or math.type(v.y) ~= "integer" or v.x < 1 or v.y < 1 then
                    f.violations[#f.violations + 1] = "a whole, positive size, got " .. tostring(v.x) .. ", " .. tostring(v.y)
                end
                if w.floating then w.size = {x = v.x, y = v.y} end
                return {ok = true}
            end
            if v.relative ~= false then f.violations[#f.violations + 1] = "only absolute placement" end
            if math.type(v.x) ~= "integer" or math.type(v.y) ~= "integer" then
                f.violations[#f.violations + 1] = "whole pixels, got " .. tostring(v.x) .. ", " .. tostring(v.y)
            end
            if w.floating then w.at = {x = v.x, y = v.y} end
            return {ok = true}
        end,
    }
    function f:window(spec)
        local id = f.next_id
        f.next_id = id + 1
        local w = {address = string.format("0x%x", 0x5500 + id), stable_id = id, pid = 1000 + id,
            mapped = spec.mapped ~= false, floating = spec.floating ~= false, fullscreen = spec.fullscreen or 0,
            hidden = spec.hidden or false, pinned = spec.pinned or false, monitor = f.monitors[spec.monitor or 1],
            workspace = {id = spec.workspace or 1}, at = {x = spec.x, y = spec.y}, size = {x = spec.w, y = spec.h}}
        f.windows[#f.windows + 1] = w
        if spec.focus then f.active = w end
        return w
    end
    -- A closed window's fields read as nil.
    function f:close(w)
        for i, other in ipairs(f.windows) do
            if other == w then table.remove(f.windows, i); break end
        end
        for key in pairs(w) do w[key] = nil end
        if f.active == w then f.active = nil end
    end
    function f:start(options)
        options = options or {}
        options.hl = f.hl
        local grid = M.start(options)
        -- C3: a boolean, never a table (a bind callback's table would be read as its result); a false
        -- says why, a true does not.
        local reasons = {parked = true, refused = true, unavailable = true}
        for _, name in ipairs({"move", "edge", "resize"}) do
            local raw = grid[name]
            grid[name] = function(...)
                local result, reason = raw(...)
                assert(type(result) == "boolean", name .. " answered " .. type(result))
                assert(result and reason == nil or not result and reasons[reason], name .. " answered " .. tostring(reason))
                return result, reason
            end
        end
        f.grid = grid
        return grid
    end
    -- Presses a key until the window stops, and lists where it was after each accepted press.
    function f:walk(w, direction, presses)
        local horizontal = direction == "left" or direction == "right"
        local seen = {}
        for _ = 1, presses or 100 do
            if not f.grid.move(direction, w) then break end
            seen[#seen + 1] = horizontal and w.at.x or w.at.y
        end
        assert(#f.violations == 0, f.violations[1])
        return seen
    end
    f:start()
    return f
end

------------------------------------------------------------------------------------------------
-- The grid and the usable area

check("six divisions per 660 px, in whole blocks", function()
    equal(M.divisions(2560), 24); equal(M.divisions(1378), 12); equal(M.divisions(1920), 18)
    equal(M.divisions(1080), 12); equal(M.divisions(5120), 48)
    equal(M.divisions(1), 6); equal(M.divisions(300), 6)
    equal(M.divisions(989), 6); equal(M.divisions(990), 12) -- 1.5 blocks rounds up
end)
check("the usable area: logical size less the reservations, in layout coordinates", function()
    local hdmi = M.area(monitors()[1])
    equal(hdmi.x, -2566); equal(hdmi.y, 0); equal(hdmi.width, 2560); equal(hdmi.height, 1378)
    local laptop = M.area(monitors()[2])
    equal(laptop.x, -6); equal(laptop.y, 360); equal(laptop.width, 1920); equal(laptop.height, 1080)
    -- A scale shrinks it, an odd transform swaps the axes (a rotated screen), an even one does not.
    local scaled = M.area({x = 0, y = 0, width = 2560, height = 1440, scale = 1.5, transform = 0, reserved = {top = 30.0}})
    equal(scaled.width, 1706); equal(scaled.height, 930); equal(scaled.y, 30)
    local portrait = M.area({x = 10, y = 20, width = 2560, height = 1440, scale = 1, transform = 1})
    equal(portrait.width, 1440); equal(portrait.height, 2560)
    equal(M.area({x = 0, y = 0, width = 2560, height = 1440, scale = 1, transform = 2}).width, 2560)
    equal(M.area({x = 0, y = 0, width = 2560, height = 1440, scale = 1, transform = 3}).width, 1440)
    -- Fractional reservations: the start keeps them, the lengths are whole pixels.
    local odd = M.area({x = 0, y = 0, width = 2560, height = 1440, scale = 1,
        reserved = {top = 0.0, right = 0.0, bottom = 41.5, left = 7.25}})
    equal(odd.x, 7.25); equal(odd.width, 2552); equal(odd.height, 1398)
    equal(M.area(nil), nil)
    equal(M.area({x = 0, y = 0, width = 100, height = 100, scale = 0}), nil)
    equal(M.area({x = 0, y = 0, width = 100, height = 100}), nil)
    equal(M.area({x = 0, y = 0, width = 100, height = 100, scale = 1, reserved = {top = 60, bottom = 40}}), nil)
end)
check("the area agrees with window-zones.lua on every screen", function()
    local screens = {
        monitors()[1], monitors()[2],
        {x = 0, y = 0, width = 2560, height = 1440, scale = 1.5, transform = 0,
            reserved = {top = 41.5, right = 0.0, bottom = 20.25, left = 7.0}},
        {x = 100, y = -50, width = 2560, height = 1440, scale = 1, transform = 1,
            reserved = {top = 0.0, right = 0.0, bottom = 62.0, left = 0.0}},
        {x = 0, y = 0, width = 3840, height = 2160, scale = 2, transform = 0,
            reserved = {top = 0.0, right = 0.0, bottom = 124.0, left = 0.0}},
    }
    for i, screen in ipairs(screens) do
        local a = M.area(screen)
        local function rect(zone) return assert(ZONES.rect(screen, zone), "screen " .. i .. " has no " .. zone) end
        equal(rect("left").x, a.x + 14); equal(rect("left").y, a.y + 14)
        equal(rect("right").x + rect("right").width, a.x + a.width - 14)
        equal(rect("top").y, a.y + 14)
        equal(rect("bottom").y + rect("bottom").height, a.y + a.height - 14)
        -- The middle grid line is where the zones split: a window moving right stops where the right half starts.
        local n = M.divisions(a.width)
        equal(rect("right").x, a.x + math.floor(a.width * (n // 2) / n) + 7)
        local m = M.divisions(a.height)
        equal(rect("bottom").y, a.y + math.floor(a.height * (m // 2) / m) + 7)
    end
end)

------------------------------------------------------------------------------------------------
-- Stops (pure)

check("the stops of a 1260 px window on an empty HDMI-A-1: lines, the centre and the screen gaps", function()
    local right = M.stops(axis_x(), 1260, {}, 1)
    same(positions(right), {-2552, -2447, -2340, -2233, -2127, -2020, -1916, -1807, -1700, -1593, -1487, -1380, -1280})
    equal(kinds(right), "egggggcggggge")
    -- Moving left it is the left edge that meets the lines, gaps_in after them: other positions, still
    -- one stop per cell.
    local left = M.stops(axis_x(), 1260, {}, -1)
    same(positions(left), {-2552, -2453, -2346, -2239, -2133, -2026, -1916, -1813, -1706, -1599, -1493, -1386, -1280})
    equal(kinds(left), "egggggcggggge")
end)
check("the stops down the 1378 px usable height: the dock's reservation is not a place", function()
    same(positions(M.stops(axis_y(), 668, {}, 1)), {14, 128, 243, 355, 473, 588, 696})
    same(positions(M.stops(axis_y(), 668, {}, -1)), {14, 121, 236, 355, 466, 581, 696})
end)
check("a grid stop within a quarter cell (26.7 px) of the centre or a screen edge is dropped", function()
    -- Moving left, a 1260 px window's line stop at -1919 is 3 px from the centre (-1916) and gone; the
    -- line at -1279 is past the right limit. A 700 px window's line stop at -2527 is 25 px from the
    -- left gap and gone, while the one at -1673 is 37 px from the centre and stays.
    for _, p in ipairs(positions(M.stops(axis_x(), 1260, {}, -1))) do assert(p ~= -1919 and p ~= -1279, "stop " .. p) end
    local narrow = positions(M.stops(axis_x(), 700, {}, 1))
    same({narrow[1], narrow[2], narrow[3]}, {-2552, -2420, -2313})
    local at = {}
    for _, p in ipairs(narrow) do at[p] = true end
    assert(not at[-2527] and at[-1673] and at[-1636], "stops next to the screen gap and the centre")
end)
check("another window gives alignment stops, and a stop one gap short of it and one gap beyond it", function()
    -- A 500 px window; a 400 px neighbour at -2000..-1600 that overlaps it on the other axis.
    local at = {}
    for _, stop in ipairs(M.stops(axis_x(), 500, {{low = -2000, high = -1600, blocks = true}}, 1)) do
        at[stop.position] = stop.kind
    end
    equal(at[-2000], "window")      -- left edges aligned
    equal(at[-1600 - 500], "window") -- right edges aligned: -2100
    equal(at[-2000 - 14 - 500], "window") -- one gap short of it: -2514
    equal(at[-1600 + 14], "window")  -- one gap beyond it: -1586
    -- A neighbour apart on the other axis is lined up with, never stopped at.
    at = {}
    for _, stop in ipairs(M.stops(axis_x(), 500, {{low = -2000, high = -1600, blocks = false}}, 1)) do
        at[stop.position] = stop.kind
    end
    equal(at[-2000], "window"); equal(at[-2100], "window"); equal(at[-2514], nil); equal(at[-1586], nil)
end)
check("stops outside the limits are dropped", function()
    -- A 1260 px window cannot reach the neighbour's left edge (-1100) or its far side (-586).
    local others = {{low = -1100, high = -600, blocks = true}}
    for _, p in ipairs(positions(M.stops(axis_x(), 1260, others, 1))) do
        assert(p >= -2552 and p <= -1280, "stop " .. p .. " outside the limits")
    end
end)
check("stops a pixel apart are one stop; a screen edge wins; a gap beyond two windows stays exact 2 px apart", function()
    local x = axis_x()
    -- The far edges of two windows in the way, 1 px apart: one stop a gap beyond them. 2 px apart: two,
    -- the window comes out a gap from each.
    local close = {{low = -2000, high = -1500, blocks = true}, {low = -1900, high = -1499, blocks = true}}
    local at = by_position(M.stops(x, 1260, close, 1))
    assert(at[-1486] and not at[-1485], "a pixel apart")
    close[2].high = -1498
    at = by_position(M.stops(x, 1260, close, 1))
    assert(at[-1486] and at[-1484], "two pixels apart")
    local nearly = positions(M.stops(x, 1260, {{low = -2551, high = -2000, blocks = false}}, 1))
    equal(nearly[1], -2552); equal(nearly[2], -2447) -- the window edge a pixel from the screen gap merged into it
    local edge = M.stops(x, 1260, {{low = -2551, high = -2000, blocks = false}}, 1)
    equal(edge[1].kind, "edge")
end)
-- A 500 px window on HDMI-A-1 has its limits at -2552 and -520 and its centre at -1536; a quarter cell
-- is 26.7 px. The ranks, strongest first: the screen edges; a gap short of a window in the way and a gap
-- beyond it; lined up with a window in the way; the centre; lined up with a window apart; grid lines.
check("lined up with a window in the way beats the centre, the centre beats lined up with a window apart", function()
    local x = axis_x()
    local way = by_position(M.stops(x, 500, {{low = -1520, high = -1200, blocks = true}}, 1))
    assert(way[-1520] == "window" and not way[-1536], "16 px from the centre: the window in the way's edge stays")
    local apart = by_position(M.stops(x, 500, {{low = -1520, high = -1200, blocks = false}}, 1))
    assert(apart[-1536] == "centre" and not apart[-1520], "the centre stays, the window apart's edge goes")
    local far = by_position(M.stops(x, 500, {{low = -1504, high = -1200, blocks = false}}, 1))
    assert(far[-1536] == "centre" and far[-1504] == "window", "32 px from the centre both stay")
end)
check("lined up near the screen gap is the screen gap; a quarter cell away it is a stop of its own", function()
    local x = axis_x()
    local near = by_position(M.stops(x, 500, {{low = -2540, high = -2200, blocks = true}}, 1))
    assert(near[-2552] == "edge" and not near[-2540], "12 px from the screen gap")
    local far = by_position(M.stops(x, 500, {{low = -2520, high = -2200, blocks = true}}, 1))
    assert(far[-2552] == "edge" and far[-2520] == "window", "32 px from it")
end)
check("a stop beside a window is never thinned: 10 px from the screen gap, 2 px from another one", function()
    local x = axis_x()
    -- A neighbour whose near side is 10 px further than a gap from where the window rests at the screen gap.
    local near = by_position(M.stops(x, 500, {{low = -2028, high = -1700, blocks = true}}, 1))
    assert(near[-2552] == "edge" and near[-2542] == "window", "a gap short of it, 10 px from the screen gap's stop")
    -- Two neighbours 2 px apart: a gap from each, short of them and beyond them; but their edges that
    -- are lined up with make one stop each.
    local pair = by_position(M.stops(x, 500, {{low = -2028, high = -1700, blocks = true},
        {low = -2026, high = -1698, blocks = true}}, 1))
    assert(pair[-2542] and pair[-2540], "a gap short of each")
    assert(pair[-1686] and pair[-1684], "a gap beyond each")
    assert(pair[-2028] and not pair[-2026], "their left edges")
    assert(pair[-2200] and not pair[-2198], "their right edges")
end)
check("which of two crowding stops stays does not depend on the order the windows are listed in", function()
    local x = axis_x()
    local others = {{low = -2000, high = -1500, blocks = true}, {low = -1990, high = -1490, blocks = true},
        {low = -1980, high = -1700, blocks = false}}
    local forward = M.stops(x, 700, others, 1)
    local reversed = M.stops(x, 700, {others[3], others[2], others[1]}, 1)
    same(positions(forward), positions(reversed))
    equal(kinds(forward), kinds(reversed))
    local at = by_position(forward)
    assert(at[-2000] and not at[-1990] and not at[-1980], "the lowest of the left edges within a quarter cell stays")
    assert(at[-2200] and not at[-2190], "and of the right edges")
    assert(at[-1486] and at[-1476], "a gap beyond each window, 10 px apart: both")
end)
check("a quarter cell is measured from the stop that stayed: of edges 20 px apart the first and the third stay", function()
    local x = axis_x()
    local at = by_position(M.stops(x, 500, {{low = -1750, high = -1400, blocks = false},
        {low = -1730, high = -1400, blocks = false}, {low = -1710, high = -1400, blocks = false}}, 1))
    assert(at[-1750] and not at[-1730] and at[-1710])
end)
check("a grid stop within a quarter cell (26.7 px) of a window stop is dropped; one further stays", function()
    local near = positions(M.stops(axis_x(), 1260, {{low = -2427, high = -2000, blocks = false}}, 1))
    same({near[1], near[2], near[3]}, {-2552, -2427, -2340}) -- -2447 is 20 px from -2427: gone
    local far = positions(M.stops(axis_x(), 1260, {{low = -2420, high = -2000, blocks = false}}, 1))
    same({far[1], far[2], far[3], far[4]}, {-2552, -2447, -2420, -2340}) -- 27 px: both stay
end)
check("the next stop: strictly beyond the window, a pixel short of it is where it already is", function()
    local x = axis_x()
    equal(M.next_stop(x, 1260, {}, -1282, 1), -1280)
    equal(M.next_stop(x, 1260, {}, -1281, 1), nil) -- 1 px from the right gap: parked
    equal(M.next_stop(x, 1260, {}, -2550, -1), -2552)
    equal(M.next_stop(x, 1260, {}, -2551, -1), nil)
    equal(M.next_stop(x, 1260, {}, -1280, 1), nil)
    equal(M.next_stop(x, 1260, {}, -2552, -1), nil)
end)
check("a window a few pixels short of a line passes it: a grid stop needs a quarter cell", function()
    local x = axis_x()
    local p, kind = M.next_stop(x, 1260, {}, -2457, 1) -- the line's stop at -2447 is 10 px ahead
    equal(p, -2340); equal(kind, "grid")
    equal(M.next_stop(x, 1260, {}, -2477, 1), -2447) -- 30 px ahead: far enough
    equal(M.next_stop(x, 1260, {}, -2450, 1), -2340)
    -- Moving left too: the line stop at -2453 is only 7 px from a window at -2446.
    equal(M.next_stop(x, 1260, {}, -2446, -1), -2552)
end)
check("a window outside the limits is brought back and cannot go further out", function()
    local x = axis_x()
    equal(M.next_stop(x, 1260, {}, -2600, 1), -2552)
    equal(M.next_stop(x, 1260, {}, -2600, -1), nil)
    equal(M.next_stop(x, 1260, {}, -1200, -1), -1280)
    equal(M.next_stop(x, 1260, {}, -1200, 1), nil)
end)
check("a window larger than the area slides between the limits, flipped, through the centre", function()
    local lo, hi = M.limits(axis_x(), 2600)
    equal(lo, -2620); equal(hi, -2552)
    same(positions(M.stops(axis_x(), 2600, {}, 1)), {-2620, -2586, -2552})
    same(positions(M.stops(axis_x(), 2600, {}, -1)), {-2620, -2586, -2552})
    local lo2, hi2 = M.limits(axis_x(), 1260)
    equal(lo2, -2552); equal(hi2, -1280)
end)
check("the gaps come from the arguments: gaps_out 20 and gaps_in 10 move every stop", function()
    local axis = {start = -2566, length = 2560, edge = 20, inner = 10}
    local others = {{low = -1100, high = -600, blocks = true}}
    same(positions(M.stops(axis, 1260, others, 1)), {-2546, -2450, -2380, -2343, -2236, -2130, -2023, -1916, -1860,
        -1810, -1703, -1596, -1490, -1383, -1286})
end)

------------------------------------------------------------------------------------------------
-- Moving windows

check("an empty monitor: leading edges land on grid lines, and the window parks at the screen gap", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 1260, h = 668, focus = true})
    local xs = f:walk(w, "right")
    same(xs, {-2447, -2340, -2233, -2127, -2020, -1916, -1807, -1700, -1593, -1487, -1380, -1280})
    local lines = {}
    for k = 0, 24 do lines[-2566 + (2560 * k) // 24] = true end
    for i, x in ipairs(xs) do
        -- The right edge is gaps_in before a line; the centre and the screen gap are their own stops.
        if i ~= 6 and i ~= #xs then assert(lines[x + 1260 + 7], "off the grid: " .. x) end
    end
    equal(w.at.y, 14) -- the other axis is untouched
    equal(-6 - (w.at.x + 1260), 14) -- 14 px from the screen's right edge, like a zone
    for _, d in ipairs(f.dispatches) do
        equal(d.window, w); equal(d.relative, false); equal(d.y, 14); equal(d.direction, nil)
    end
    local sent = #f.dispatches
    local moved, why = f.grid.move("right", w) -- parked: further presses do nothing
    equal(moved, false); equal(why, "parked")
    equal(f.grid.move("right", w), false)
    equal(#f.dispatches, sent)
    same(f:walk(w, "left"), {-1386, -1493, -1599, -1706, -1813, -1916, -2026, -2133, -2239, -2346, -2453, -2552})
    equal(f.grid.move("left", w), false)
    equal(w.at.x, -2552)
end)
check("down and up the dock's side of HDMI-A-1: 14 px above the dock, 14 px below the top", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 1260, h = 668, focus = true})
    same(f:walk(w, "down"), {128, 243, 355, 473, 588, 696})
    equal(1378 - (w.at.y + 668), 14)
    equal(w.at.x, -2552)
    same(f:walk(w, "up"), {581, 466, 355, 236, 121, 14})
    equal(f.grid.move("up", w), false)
end)
check("the user's case: a 1260x668 window meets another window, stops a gap short, then goes over it", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 1260, h = 668, focus = true})
    local o = f:window({x = -1100, y = 100, w = 500, h = 400})
    local xs = f:walk(w, "right", 2)
    same(xs, {-2447, -2374})
    equal(o.at.x - (w.at.x + w.size.x), 14) -- one gap short of it, the same gap as between tiled windows
    equal(f.grid.move("right", w), true) -- the next press goes on over it
    equal(w.at.x, -2340)
    assert(w.at.x + w.size.x > o.at.x, "overlapping now")
    same(f:walk(w, "right"), {-2233, -2127, -2020, -1916, -1860, -1807, -1700, -1593, -1487, -1380, -1280})
    equal(w.at.x + w.size.x, -20); equal(-6 - (w.at.x + w.size.x), 14) -- parked, 14 px from the right edge
    local sent = #f.dispatches
    equal(f.grid.move("right", w), false); equal(#f.dispatches, sent)
end)
check("a window comes out the far side of another one, a gap beyond it, then parks at the right edge", function()
    -- A 1260 px window cannot both touch and clear a neighbour on a 2560 px screen; 700 px can.
    local f = fixture()
    local w = f:window({x = -2552, y = 100, w = 700, h = 500, focus = true})
    local o = f:window({x = -1700, y = 150, w = 300, h = 400})
    local xs = f:walk(w, "right", 1)
    same(xs, {-2414})
    equal(o.at.x - (w.at.x + w.size.x), 14) -- touch
    local rest = f:walk(w, "right")
    same(rest, {-2313, -2207, -2100, -1993, -1887, -1780, -1700, -1673, -1636, -1567, -1460, -1386, -1353, -1247,
        -1140, -1033, -927, -820, -720})
    -- -1386 is where it clears the neighbour: its left edge a gap beyond the neighbour's right edge.
    local cleared = false
    for _, x in ipairs(rest) do cleared = cleared or x == o.at.x + o.size.x + 14 end
    assert(cleared)
    equal(-6 - (w.at.x + w.size.x), 14)
    -- And back the other way: a gap after it on the right, over it, a gap before it on the left.
    same(f:walk(w, "left"), {-853, -959, -1066, -1173, -1279, -1386, -1493, -1599, -1636, -1700, -1813, -1919, -2026,
        -2100, -2133, -2239, -2346, -2414, -2453, -2552})
end)
check("a window that overlaps a small neighbour comes out beyond its far edge", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 1260, h = 668, focus = true})
    local o = f:window({x = -2400, y = 200, w = 200, h = 200})
    local xs = f:walk(w, "right")
    same(xs, {-2447, -2400, -2340, -2233, -2186, -2127, -2020, -1916, -1807, -1700, -1593, -1487, -1380, -1280})
    local cleared = false
    for _, x in ipairs(xs) do cleared = cleared or x == o.at.x + o.size.x + 14 end
    assert(cleared, "never came out at the far edge plus the gap")
end)
check("windows lined up by eye: left edges 3 and 8 px apart are one stop, so a held key steps evenly", function()
    -- Each of the three edges used to be a stop (-2000, -1997, -1992): presses of 3 and 5 px, a stall.
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 500, h = 300, focus = true})
    f:window({x = -2000, y = 100, w = 300, h = 300}) -- overlaps it on the other axis: in its way
    f:window({x = -1997, y = 700, w = 500, h = 300}) -- apart from it, its left edge 3 px past that one's
    f:window({x = -1992, y = 1000, w = 400, h = 300}) -- apart, 8 px past
    local right = f:walk(w, "right")
    -- The edge stops and the gap short of the window in the way (-2514) stay; the grid lines within a
    -- quarter cell of a window's edge (-2113, -2007, -1687, ...) are left out, as they were.
    same(right, {-2514, -2433, -2327, -2200, -2092, -2000, -1900, -1793, -1686, -1580, -1536, -1473, -1367, -1260,
        -1153, -1047, -940, -833, -727, -620, -520})
    local left = f:walk(w, "left")
    same(left, {-639, -746, -853, -959, -1066, -1173, -1279, -1386, -1493, -1536, -1599, -1686, -1813, -1919, -2000,
        -2092, -2133, -2200, -2239, -2346, -2453, -2514, -2552})
    local from = -2552
    for _, p in ipairs(right) do assert(p - from >= 27, "a step of " .. p - from .. " px"); from = p end
    for _, p in ipairs(left) do assert(from - p >= 27, "a step of " .. from - p .. " px"); from = p end
end)
check("vertical neighbours work the same way", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 400, h = 300, focus = true})
    f:window({x = -2552, y = 500, w = 400, h = 300})
    same(f:walk(w, "down"), {152, 186, 267, 382, 500, 539, 611, 726, 814, 956, 1064})
    equal(f.windows[2].at.y - 14 - 300, 186) -- the touch stop: a gap above the neighbour
    same(f:walk(w, "up"), {925, 814, 696, 581, 539, 500, 466, 351, 236, 186, 121, 14})
end)
check("windows apart on the other axis are lined up with, never stopped at; touching is apart", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 500, h = 300, focus = true})
    -- Its rows start at 314, where the moving window's end: touching, no overlap.
    f:window({x = -2000, y = 314, w = 300, h = 300})
    same(f:walk(w, "right"), {-2433, -2327, -2200, -2113, -2000, -1900, -1793, -1687, -1580, -1536, -1473, -1367,
        -1260, -1153, -1047, -940, -833, -727, -620, -520})
    -- A pixel of overlap makes it an obstacle: a stop a gap short (-2514) and one a gap beyond (-1686).
    local g = fixture()
    local v = g:window({x = -2552, y = 14, w = 500, h = 300, focus = true})
    g:window({x = -2000, y = 313, w = 300, h = 300})
    same(g:walk(v, "right"), {-2514, -2433, -2327, -2200, -2113, -2000, -1900, -1793, -1686, -1580, -1536, -1473,
        -1367, -1260, -1153, -1047, -940, -833, -727, -620, -520})
end)
check("only windows the moving one could meet count: its workspace, pinned on its monitor, shown, not fullscreen", function()
    local clear = {-2447, -2340, -2233, -2127, -2020, -1916, -1807, -1700, -1593, -1487, -1380, -1280}
    local function walk_with(spec)
        local f = fixture()
        local w = f:window({x = -2552, y = 14, w = 1260, h = 668, focus = true})
        spec.x, spec.y, spec.w, spec.h = spec.x or -1100, spec.y or 100, spec.w or 500, spec.h or 400
        f:window(spec)
        return f:walk(w, "right")
    end
    same(walk_with({workspace = 2}), clear) -- another workspace
    same(walk_with({workspace = 2, pinned = true, monitor = 2}), clear) -- pinned, but on the other screen
    same(walk_with({hidden = true}), clear)
    same(walk_with({fullscreen = 2}), clear)
    same(walk_with({fullscreen = 1}), clear) -- maximized
    same(walk_with({mapped = false}), clear)
    same(walk_with({w = 0}), clear)
    -- A pinned window on this monitor is on every workspace; a window of this workspace is too.
    local touch = {-2447, -2374, -2340, -2233, -2127, -2020, -1916, -1860, -1807, -1700, -1593, -1487, -1380, -1280}
    same(walk_with({workspace = 2, pinned = true}), touch)
    same(walk_with({}), touch)
end)
check("a window is not its own obstacle, and neither is another monitor's window", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 1260, h = 668, focus = true})
    f:window({x = 100, y = 400, w = 500, h = 400, monitor = 2})
    same(f:walk(w, "right"), {-2447, -2340, -2233, -2127, -2020, -1916, -1807, -1700, -1593, -1487, -1380, -1280})
    -- A small window shows it: it would stop a gap beyond its own far edge every 54 px.
    local g = fixture()
    local small = g:window({x = -2552, y = 14, w = 40, h = 40, focus = true})
    same(g:walk(small, "right", 8), {-2507, -2400, -2293, -2187, -2080, -1973, -1867, -1760})
end)
check("a window larger than the area slides between the limits", function()
    local f = fixture()
    local w = f:window({x = -2620, y = 100, w = 2600, h = 300, focus = true})
    same(f:walk(w, "right"), {-2586, -2552})
    same(f:walk(w, "left"), {-2586, -2620})
    equal(f.grid.edge("right", w), true); equal(w.at.x, -2552)
    equal(f.grid.edge("left", w), true); equal(w.at.x, -2620)
end)
check("a window outside the screen's limits is pulled back, then cannot go further out", function()
    local f = fixture()
    local w = f:window({x = -2600, y = 14, w = 1260, h = 668, focus = true})
    equal(f.grid.move("left", w), false)
    equal(f.grid.move("right", w), true); equal(w.at.x, -2552)
    local v = f:window({x = -1200, y = 14, w = 1260, h = 668})
    equal(f.grid.move("right", v), false)
    equal(f.grid.move("left", v), true); equal(v.at.x, -1280)
end)
check("the laptop screen has its own grid: 18 columns and 12 rows", function()
    local f = fixture()
    local w = f:window({x = 8, y = 374, w = 800, h = 600, monitor = 2, focus = true})
    same(f:walk(w, "right"), {40, 147, 253, 360, 467, 554, 680, 787, 893, 1000, 1100})
    equal(-6 + 1920 - (w.at.x + 800), 14)
    same(f:walk(w, "down"), {473, 563, 600, 653, 743, 826})
    equal(360 + 1080 - (w.at.y + 600), 14) -- no dock: the screen gap alone
end)
check("fractional panel reservations still dispatch whole pixels, rounded to the nearest", function()
    local f = fixture()
    f.monitors[1].reserved = {top = 0.5, right = 0.0, bottom = 41.5, left = 7.25}
    -- The usable area starts at (-2558.75, 0.5) and is 2552 x 1398: the limits are -2544.75 and -1020.75
    -- across, 14.5 and 884.5 down for a 1000 x 500 window.
    local w = f:window({x = -2000, y = 300, w = 1000, h = 500, focus = true})
    local xs = f:walk(w, "left")
    equal(xs[#xs], -2545)
    local ys = f:walk(w, "up")
    equal(ys[#ys], 15)
    xs = f:walk(w, "right")
    equal(xs[#xs], -1021)
    ys = f:walk(w, "down")
    equal(ys[#ys], 885)
    assert(#f.dispatches > 8)
    equal(#f.violations, 0)
    equal(f.grid.edge("left", w), true); equal(w.at.x, -2545)
    equal(f.grid.edge("up", w), true); equal(w.at.y, 15)
end)
check("gaps_out and gaps_in come from goose_ui when it is set", function()
    local f = fixture()
    local w = f:window({x = -2546, y = 14, w = 1260, h = 668, focus = true})
    f:window({x = -1100, y = 100, w = 500, h = 400})
    _G.goose_ui = {gaps_out = 20, gaps_in = 10}
    local xs = f:walk(w, "right")
    _G.goose_ui = nil
    same(xs, {-2450, -2380, -2343, -2236, -2130, -2023, -1916, -1860, -1810, -1703, -1596, -1490, -1383, -1286})
    equal(w.at.x + 1260, -26) -- 20 px from the screen's right edge at -6
    _G.goose_ui = {gaps_out = 20}
    local g = fixture()
    local v = g:window({x = -2546, y = 14, w = 1260, h = 668, focus = true})
    g:walk(v, "right")
    _G.goose_ui = nil
    equal(v.at.x, -1286)
end)

check("any windows and neighbours: a held key moves strictly the pressed way, inside the limits, and parks", function()
    local seed = 12345
    local function random(n)
        seed = (seed * 1103515245 + 12345) % 2147483648
        return (seed >> 8) % n
    end
    for _ = 1, 120 do
        local f = fixture()
        local index = random(2) + 1
        local area = M.area(f.monitors[index])
        local function spot() return math.floor(area.x) + random(area.width), math.floor(area.y) + random(area.height) end
        local x, y = spot()
        local w = f:window({x = x, y = y, w = 100 + random(1500), h = 100 + random(900), monitor = index, focus = true})
        for _ = 1, random(6) do
            x, y = spot()
            f:window({x = x, y = y, w = 50 + random(900), h = 50 + random(700), monitor = index})
        end
        for _, direction in ipairs({"left", "right", "up", "down"}) do
            local horizontal = direction == "left" or direction == "right"
            local sign = (direction == "left" or direction == "up") and -1 or 1
            local axis = {start = horizontal and area.x or area.y, length = horizontal and area.width or area.height,
                edge = 14, inner = 7}
            local lo, hi = M.limits(axis, horizontal and w.size.x or w.size.y)
            local here = horizontal and w.at.x or w.at.y
            local across = horizontal and w.at.y or w.at.x
            local presses = 0
            while f.grid.move(direction, w) do
                presses = presses + 1
                assert(presses <= 200, "a held key never parks")
                local now = horizontal and w.at.x or w.at.y
                assert(sign * (now - here) >= 2, "moved " .. (now - here) .. " px the wrong way or too little")
                assert(now >= lo - 0.5 and now <= hi + 0.5, "left the screen's limits: " .. now)
                here = now
            end
            equal(horizontal and w.at.y or w.at.x, across) -- the other axis never changes
        end
        equal(#f.violations, 0)
    end
end)

check("crowded layouts: a held key steps evenly and still stops a gap short of every window in its way", function()
    local seed = 8642
    local function random(n)
        seed = (seed * 1103515245 + 12345) % 2147483648
        return (seed >> 8) % n
    end
    local crowded, presses = 0, 0
    for _ = 1, 150 do
        local f = fixture()
        local index = random(2) + 1
        local area = M.area(f.monitors[index])
        -- Windows lined up by eye: their edges fall within a few pixels of a handful of shared lines.
        local lines = {x = {}, y = {}}
        for i = 1, 4 do
            lines.x[i] = math.floor(area.x) + 200 + random(area.width - 400)
            lines.y[i] = math.floor(area.y) + 150 + random(area.height - 300)
        end
        local function edges(axis, spread)
            local low, high = lines[axis][random(4) + 1] + random(2 * spread + 1) - spread,
                lines[axis][random(4) + 1] + random(2 * spread + 1) - spread
            if high < low + 80 then high = low + 80 + random(400) end
            return low, high
        end
        local function add(spread, focus)
            local x1, x2 = edges("x", spread)
            local y1, y2 = edges("y", spread)
            return f:window({x = x1, y = y1, w = x2 - x1, h = y2 - y1, monitor = index, focus = focus})
        end
        local mover = add(40, true)
        for _ = 1, 3 + random(6) do add(12) end
        local lows = {}
        for i = 2, #f.windows do lows[#lows + 1] = f.windows[i].at.x end
        for i = 1, #lows do
            for j = i + 1, #lows do
                if math.abs(lows[i] - lows[j]) >= 1 and math.abs(lows[i] - lows[j]) <= 10 then crowded = crowded + 1; break end
            end
        end
        for _, direction in ipairs({"left", "right", "up", "down"}) do
            local horizontal = direction == "left" or direction == "right"
            local sign = (direction == "left" or direction == "up") and -1 or 1
            local length = horizontal and area.width or area.height
            local quarter = length / M.divisions(length) / 4
            local size = horizontal and mover.size.x or mover.size.y
            local lo, hi = (horizontal and area.x or area.y) + 14, (horizontal and area.x or area.y) + length - 14 - size
            if hi < lo then lo, hi = hi, lo end
            -- Where the window meets the screen or a window in its way, from the geometry alone.
            local contacts = {lo, hi}
            local c_low = horizontal and mover.at.y or mover.at.x
            local c_high = c_low + (horizontal and mover.size.y or mover.size.x)
            for _, o in ipairs(f.windows) do
                local low = horizontal and o.at.x or o.at.y
                local high = low + (horizontal and o.size.x or o.size.y)
                local across = horizontal and o.at.y or o.at.x
                if o ~= mover and math.max(c_low, across) < math.min(c_high, across + (horizontal and o.size.y or o.size.x)) then
                    contacts[#contacts + 1] = low - 14 - size
                    contacts[#contacts + 1] = high + 14
                end
            end
            local function contact(p)
                for _, c in ipairs(contacts) do
                    if c >= lo and c <= hi and math.abs(p - c) <= 1 then return true end
                end
                return false
            end
            local here, count = horizontal and mover.at.x or mover.at.y, 0
            while f.grid.move(direction, mover) do
                count = count + 1
                assert(count <= 200, "a held key never parks")
                local now = horizontal and mover.at.x or mover.at.y
                -- No contact is passed unannounced (a stop within a pixel of it counts).
                for _, c in ipairs(contacts) do
                    if c >= lo and c <= hi and sign * (c - here) >= 3 then
                        assert(sign * (now - c) <= 1, direction .. ": from " .. here .. " to " .. now .. " over the stop at " .. c)
                    end
                end
                -- After the first press the window is on a stop. From there steps are even: a quarter cell
                -- at least, unless both ends are where the window meets the screen or a window in its way.
                if count > 1 then
                    assert(math.abs(now - here) >= quarter or (contact(here) and contact(now)),
                        direction .. ": a step of " .. math.abs(now - here) .. " px, from " .. here .. " to " .. now)
                end
                here = now
                presses = presses + 1
            end
        end
        equal(#f.violations, 0)
    end
    assert(crowded >= 60 and presses >= 3000, "too few crowded layouts (" .. crowded .. ") or presses (" .. presses .. ")")
end)

------------------------------------------------------------------------------------------------
-- Edges, tiled windows, windows that cannot move

check("edge(): flush with the gaps, the other axis untouched, nothing when already there", function()
    local f = fixture()
    local w = f:window({x = -1900, y = 300, w = 1260, h = 668, focus = true})
    equal(f.grid.edge("right", w), true); equal(w.at.x, -1280); equal(w.at.y, 300)
    equal(f.grid.edge("left", w), true); equal(w.at.x, -2552)
    equal(f.grid.edge("up", w), true); equal(w.at.y, 14); equal(w.at.x, -2552)
    equal(f.grid.edge("down", w), true); equal(w.at.y, 696)
    local sent = #f.dispatches
    local moved, why = f.grid.edge("down", w)
    equal(moved, false); equal(why, "parked")
    equal(f.grid.edge("left", w), false)
    w.at = {x = -2551, y = 695} -- a pixel off, as a rounded box can be
    equal(f.grid.edge("left", w), false)
    equal(f.grid.edge("down", w), false)
    equal(#f.dispatches, sent)
    w.at = {x = -2550, y = 694}
    equal(f.grid.edge("left", w), true); equal(w.at.x, -2552)
    equal(f.grid.edge("down", w), true); equal(w.at.y, 696)
    for _, d in ipairs(f.dispatches) do equal(d.relative, false); equal(d.direction, nil) end
    equal(#f.violations, 0)
end)
check("edge() sends a window past other windows: only the screen decides", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 500, h = 300, focus = true})
    f:window({x = -2000, y = 100, w = 300, h = 300})
    equal(f.grid.edge("right", w), true); equal(w.at.x, -520)
end)
check("a tiled window moves natively, in the layout", function()
    local f = fixture()
    local w = f:window({x = 100, y = 100, w = 800, h = 600, floating = false, focus = true})
    for _, direction in ipairs({"left", "right", "up", "down"}) do
        equal(f.grid.move(direction, w), true)
        local d = f.dispatches[#f.dispatches]
        equal(d.direction, direction); equal(d.window, w); equal(d.x, nil)
    end
    equal(f.grid.edge("up", w), true)
    equal(f.dispatches[#f.dispatches].direction, "up") -- no grid for a tiled window, edge or step
    equal(w.at.x, 100); equal(w.at.y, 100)
    f.native_ok = false
    local moved, why = f.grid.move("left", w) -- the layout refused: its answer is ours
    equal(moved, false); equal(why, "refused")
    equal(f.grid.edge("left", w), false)
end)
check("nothing fullscreen, maximized, hidden or unmapped moves, floating or tiled", function()
    local f = fixture()
    local cases = {{fullscreen = 2}, {fullscreen = 1}, {hidden = true}, {mapped = false}}
    for _, spec in ipairs(cases) do
        for _, floating in ipairs({true, false}) do
            spec.x, spec.y, spec.w, spec.h, spec.floating, spec.focus = -2000, 100, 500, 300, floating, true
            local w = f:window(spec)
            for _, direction in ipairs({"left", "right", "up", "down"}) do
                local moved, why = f.grid.move(direction, w)
                equal(moved, false); equal(why, "unavailable")
                equal(select(2, f.grid.edge(direction, w)), "unavailable")
                equal(select(2, f.grid.move(direction)), "unavailable") -- the active window too
            end
        end
    end
    equal(#f.dispatches, 0)
    f.active = nil -- no focused window at all
    equal(select(2, f.grid.move("right")), "unavailable"); equal(select(2, f.grid.edge("left")), "unavailable")
    equal(#f.dispatches, 0)
end)
check("a window with a monitor or workspace missing, or no size, does not move", function()
    local f = fixture()
    local w = f:window({x = -2000, y = 100, w = 500, h = 300, focus = true})
    w.monitor = nil
    equal(f.grid.move("right", w), false)
    w.monitor = f.monitors[1]; w.workspace = nil
    equal(f.grid.move("right", w), false)
    w.workspace = {id = 1}; w.size = {x = 0, y = 300}
    equal(f.grid.move("right", w), false); equal(f.grid.edge("right", w), false)
    w.size = {x = 500, y = 300}
    equal(f.grid.move("down", w), true)
    equal(#f.dispatches, 1)
end)
check("an unknown direction does nothing", function()
    local f = fixture()
    local w = f:window({x = -2000, y = 100, w = 500, h = 300, focus = true})
    equal(select(2, f.grid.move("sideways", w)), "unavailable"); equal(f.grid.edge(nil, w), false)
    equal(f.grid.move(nil, w), false)
    equal(#f.dispatches, 0)
end)

------------------------------------------------------------------------------------------------
-- Targets and failures

check("the active window is the default target; an explicit one moves instead", function()
    local f = fixture()
    local a = f:window({x = -2552, y = 14, w = 500, h = 300, focus = true})
    local b = f:window({x = -2552, y = 500, w = 500, h = 300})
    equal(f.grid.move("right"), true)
    equal(a.at.x, -2433); equal(b.at.x, -2552)
    equal(f.grid.move("right", b), true)
    equal(b.at.x, -2433); equal(a.at.x, -2433)
    equal(f.dispatches[1].window, a); equal(f.dispatches[2].window, b)
    equal(f.grid.edge("left"), true); equal(a.at.x, -2552)
    equal(b.at.x, -2433)
    equal(f.grid.edge("left", b), true); equal(b.at.x, -2552)
end)
check("a closed window never falls back to the active one", function()
    local f = fixture()
    local a = f:window({x = -2552, y = 14, w = 500, h = 300, focus = true})
    local b = f:window({x = -2552, y = 500, w = 500, h = 300})
    f:close(b)
    equal(select(2, f.grid.move("right", b)), "unavailable"); equal(f.grid.edge("right", b), false)
    equal(#f.dispatches, 0); equal(a.at.x, -2552)
    -- An object that still reads like a window but no longer resolves (unmapped), or whose address
    -- now belongs to another window.
    local c = f:window({x = -2552, y = 500, w = 500, h = 300})
    local ghost = {address = c.address, stable_id = 999, pid = 1, mapped = true, floating = true, fullscreen = 0,
        monitor = c.monitor, workspace = c.workspace, at = {x = -2552, y = 500}, size = {x = 500, y = 300}}
    equal(f.grid.move("right", ghost), false)
    c.mapped = false
    equal(f.grid.move("right", c), false)
    equal(#f.dispatches, 0)
end)
check("a refused, failed or silent dispatch is false, never an error", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 500, h = 300, focus = true})
    f.refuse = true
    equal(select(2, f.grid.move("right", w)), "refused"); equal(select(2, f.grid.edge("right", w)), "refused")
    f.refuse = false; f.raise = true
    equal(select(2, f.grid.move("right", w)), "refused"); equal(select(2, f.grid.edge("right", w)), "refused")
    f.raise = false; f.silent = true -- hl.dispatch answering nothing
    equal(select(2, f.grid.move("right", w)), "refused")
    f.silent = false
    equal(f.grid.move("right", w), true)
    equal(w.at.x, -2433)
end)
check("start() stops the instance it replaces; a stopped instance does nothing", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 500, h = 300, focus = true})
    local first = f.grid
    local second = f:start({previous = first})
    equal(first.move("right", w), false); equal(first.edge("right", w), false)
    equal(second.move("right", w), true)
    second.stop()
    equal(second.move("right", w), false)
    -- A previous instance without a stop (a reload from an older config) is tolerated.
    f:start({previous = {}})
    equal(f.grid.move("right", w), true)
end)
check("loading dispatches nothing and reads nothing", function()
    local reads = 0
    local quiet = setmetatable({}, {__index = function(_, key) reads = reads + 1; error("unexpected hl." .. key) end})
    local grid = M.start({hl = quiet})
    equal(reads, 0); equal(type(grid.move), "function"); equal(type(grid.edge), "function")
end)

------------------------------------------------------------------------------------------------
-- resize(): the right or bottom edge goes to the next stop outward or inward; the top-left stays

-- HDMI-A-1 has 24 columns (4 x 660 px) of 106.67 px and 12 rows (2 x 660 px) of 114.83 px; a window's
-- far edge rests gaps_in (7 px) short of a line.
local function column_edge(k) return -2566 + math.floor(2560 * k / 24) - 7 end
local function row_edge(k) return math.floor(1378 * k / 12) - 7 end
-- Presses a resize key until the window stops, and lists the far edge after each accepted press.
local function squeeze(f, w, direction, presses)
    local horizontal = direction == "left" or direction == "right"
    local seen = {}
    for _ = 1, presses or 100 do
        if not f.grid.resize(direction, w) then break end
        seen[#seen + 1] = horizontal and w.at.x + w.size.x or w.at.y + w.size.y
    end
    assert(#f.violations == 0, f.violations[1])
    return seen
end

check("resize() grows the right edge to the next grid line, gaps_in short of it; the corner stays", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 500, h = 300, focus = true})
    equal(f.grid.resize("right", w), true)
    equal(w.at.x + w.size.x, column_edge(6)) -- the line at k = 5 is 19 px away: under a quarter cell
    equal(w.size.x, 619); equal(w.at.x, -2552); equal(w.at.y, 14); equal(w.size.y, 300)
    equal(#f.dispatches, 1)
    local sent = f.resizes[1]
    equal(sent.relative, false); equal(sent.window, w); equal(sent.y, 300)
    equal(f.grid.resize("right", w), true)
    equal(w.at.x + w.size.x, column_edge(7))
    equal(f.grid.resize("down", w), true)
    equal(w.at.y + w.size.y, row_edge(4)) -- row 3 is 23 px away
    equal(w.size.y, 438); equal(w.size.x, column_edge(7) + 2552)
end)
check("resize() shrinks the same edge to the previous stop, and back again", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 619, h = 438, focus = true})
    equal(f.grid.resize("left", w), true)
    equal(w.at.x + w.size.x, column_edge(5)); equal(w.size.x, 512)
    equal(f.grid.resize("right", w), true)
    equal(w.at.x + w.size.x, column_edge(6))
    equal(f.grid.resize("up", w), true)
    equal(w.at.y + w.size.y, row_edge(3)); equal(w.size.y, 323)
    equal(f.grid.resize("down", w), true)
    equal(w.at.y + w.size.y, row_edge(4))
    equal(w.at.x, -2552); equal(w.at.y, 14)
end)
check("resize() stops at the screen edge less gaps_out, then parks", function()
    local f = fixture()
    local w = f:window({x = -1300, y = 14, w = 1200, h = 300, focus = true})
    same(squeeze(f, w, "right"), {-20})
    equal(-6 - (w.at.x + w.size.x), 14)
    local sent = #f.dispatches
    local ok, why = f.grid.resize("right", w)
    equal(ok, false); equal(why, "parked"); equal(#f.dispatches, sent)
    -- the bottom stops 14 px above the dock's 62 px
    local v = f:window({x = 100, y = 1000, w = 300, h = 200})
    same(squeeze(f, v, "down"), {row_edge(11), 1364}) -- the last grid line, then the dock's gap
    equal(1440 - 62 - 14, 1364)
end)
check("resize() stops one gap short of a window in the way, then goes over it", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 500, h = 300, focus = true})
    local o = f:window({x = -1500, y = 100, w = 400, h = 400})
    local edges = squeeze(f, w, "right", 40)
    local at
    for i, edge in ipairs(edges) do if edge == o.at.x - 14 then at = i end end
    assert(at, "never stopped a gap short of the neighbour: " .. table.concat(edges, ", "))
    assert(edges[at - 1] < o.at.x - 14 and edges[at + 1] > o.at.x - 14, "not in order")
    -- no stop between the gap and the neighbour's own edge: it came to the gap exactly
    for _, edge in ipairs(edges) do assert(edge <= o.at.x - 14 or edge > o.at.x, "stopped inside the gap: " .. edge) end
    equal(edges[#edges], -20)
    -- a neighbour apart on the other axis is no obstacle: no gap stop
    o.at.y = 900
    local v = f:window({x = -2552, y = 14, w = 500, h = 300})
    for _, edge in ipairs(squeeze(f, v, "right", 40)) do assert(edge ~= o.at.x - 14, "stopped for a window apart") end
end)
check("resize() shrinks back to a gap short of a window and lined up edges, never below one cell", function()
    local f = fixture()
    local o = f:window({x = -1500, y = 100, w = 400, h = 400})
    local w = f:window({x = -2552, y = 14, w = 1200, h = 300, focus = true}) -- right edge -1352, over o
    local edges = squeeze(f, w, "left", 100)
    local seen = {}
    for _, edge in ipairs(edges) do seen[edge] = true end
    assert(seen[o.at.x - 14], "no stop a gap short of the neighbour")
    -- the smallest width is one cell (106.67 px), the last stop above it
    assert(w.size.x >= 107, "below one cell: " .. w.size.x)
    equal(w.at.x, -2552)
    local ok, why = f.grid.resize("left", w)
    equal(ok, false); equal(why, "parked")
end)
check("resize() never goes below one grid cell, and a window already that small parks", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 300, h = 300, focus = true})
    equal(f.grid.resize("left", w), true)
    equal(w.size.x, -2360 + 2552) -- column 2; column 1 is under the 106.67 px minimum
    local ok, why = f.grid.resize("left", w)
    equal(ok, false); equal(why, "parked")
    local small = f:window({x = 200, y = 14, w = 100, h = 100})
    ok, why = f.grid.resize("left", small)
    equal(ok, false); equal(why, "parked"); equal(small.size.x, 100)
    ok, why = f.grid.resize("up", small)
    equal(ok, false); equal(why, "parked"); equal(small.size.y, 100)
end)
check("resize() stays on the window's own monitor: the laptop screen has its own edge, the Dell's neighbour is no obstacle", function()
    local f = fixture()
    local laptop = f:window({x = 100, y = 400, w = 500, h = 300, monitor = 2, focus = true})
    local edges = squeeze(f, laptop, "right")
    equal(edges[#edges], -6 + 1920 - 14)
    equal(laptop.at.x, 100)
    edges = squeeze(f, laptop, "down")
    equal(edges[#edges], 360 + 1080 - 14)
    -- a window on the Dell next to the laptop screen's edge: the laptop's window never stops for it
    local dell = f:window({x = -700, y = 14, w = 500, h = 300})
    local other = f:window({x = 50, y = 400, w = 500, h = 300, monitor = 2})
    for _, edge in ipairs(squeeze(f, dell, "right")) do assert(edge <= -20, "left the Dell: " .. edge) end
    assert(dell.at.x + dell.size.x <= -6 - 14)
    equal(other.at.x, 50)
end)
check("resize() on a tiled window adjusts the split by a fixed step, as before", function()
    local f = fixture()
    local w = f:window({x = 0, y = 0, w = 500, h = 300, floating = false, focus = true})
    equal(f.grid.resize("right", w), true)
    equal(f.grid.resize("up", w), true)
    equal(f.resizes[1].relative, true); equal(f.resizes[1].x, 40); equal(f.resizes[1].y, 0)
    equal(f.resizes[2].x, 0); equal(f.resizes[2].y, -40); equal(f.resizes[2].window, w)
    equal(w.size.x, 500)
end)
check("resize(): nothing fullscreen, hidden, unmapped or unknown, a refused dispatch is false", function()
    local f = fixture()
    local w = f:window({x = -2552, y = 14, w = 500, h = 300, focus = true})
    local ok, why = f.grid.resize("diagonal", w)
    equal(ok, false); equal(why, "unavailable")
    for _, change in ipairs({{fullscreen = 1}, {fullscreen = 2}, {hidden = true}, {mapped = false}}) do
        local v = f:window(change[1] and {x = 0, y = 0, w = 300, h = 300} or {x = 0, y = 0, w = 300, h = 300})
        for key, value in pairs(change) do v[key] = value end
        ok, why = f.grid.resize("right", v)
        equal(ok, false); equal(why, "unavailable")
    end
    f.refuse = true
    ok, why = f.grid.resize("right", w)
    equal(ok, false); equal(why, "refused")
    f.refuse = false; f.raise = true
    ok, why = f.grid.resize("right", w)
    equal(ok, false); equal(why, "refused")
    f.raise = false
    equal(f.grid.resize("right"), true) -- the active window is the default target
    equal(w.size.x, 619)
    f:close(w)
    ok, why = f.grid.resize("right")
    equal(ok, false); equal(why, "unavailable")
end)
check("resize() takes gaps_out and gaps_in from goose_ui", function()
    local f = fixture()
    _G.goose_ui = {gaps_out = 20, gaps_in = 10}
    local w = f:window({x = -2546, y = 20, w = 1200, h = 300, focus = true})
    local edges = squeeze(f, w, "right")
    equal(edges[1], -1286) -- the centre first, then the line 10 px short of it, not 7
    equal(edges[2], -2566 + math.floor(2560 * 13 / 24) - 10)
    equal(edges[#edges], -6 - 20)
    _G.goose_ui = nil
end)

print(string.format("%d checks passed", tests))
