-- Moves windows on a grid (Hyprland 0.56.2). Super+Shift+arrows step a floating window to the next
-- stop in that direction; Super+Shift+Space+arrows send it to that edge of the screen. Loading has no
-- effects: nothing polls, listens or starts a process, and a window only moves on a key press.
--
-- A stop is where the window may rest along the axis it moves on, and the next press goes to the
-- nearest one beyond it:
--   * a grid line, met by the window's leading edge and inset like a window snapped into a zone
--     (gaps_in from a neighbouring cell, gaps_out at the screen edge). The grid has 6 divisions per
--     660 px of usable length, so an arrow-placed window looks like a zone-placed one;
--   * the screen edges (gaps_out from the usable area) and the centre;
--   * another window of the workspace: its edges lined up with the moving window's, and, when the two
--     overlap on the other axis, one gap beside it on either side. Arriving from afar the window first
--     stops one gap short of the obstacle; the next press carries it over, and the stop beyond the far
--     edge lets it come out on the other side. Windows apart on the other axis are no obstacle.
-- Edges that nearly coincide (windows lined up by eye) make one stop, not several a few pixels apart:
-- a stop that crowds a stronger one is left out, so a held key does not stall however many windows
-- there are. Only where the window meets the screen or a neighbour is every stop kept, each exact.
-- At the screen edge the window stops: it never leaves its monitor, so holding the key parks it there.
-- resize() drives the same stops: Super+Ctrl+Right/Down puts the window's right/bottom edge on the
-- next stop outward, Left/Up on the previous one inward, while the top-left corner stays. The edge
-- meets the same stops as a moving window's far edge would (a zero-size window's stops: the grid line
-- gaps_in short of it, gaps_out at the screen, one gap short of or beyond a window in the way, aligned
-- with other windows, the centre). It never shrinks below one grid cell, and never leaves the screen.
-- A tiled window moves in the layout, as before. Geometry is read at the key press (panels reserve
-- space dynamically), from the window's own monitor, like window-zones.lua.
--
-- move(), edge() and resize() answer true when the compositor took the move or resize. Otherwise they answer false and, as
-- a second value, why: "parked" (nothing further that way; a held key has arrived), "refused" (the
-- compositor said no) or "unavailable" (no such window, or it is fullscreen, maximized, hidden or
-- unmapped). Never a table: a bind callback's table would be read as its result.
local M = {}

local PER_BLOCK, BLOCK = 6, 660 -- divisions per BLOCK px of usable length, rounded to whole blocks
local MIN_STEP = 2              -- px: a stop this close to the window is where it already is
local MERGE = 1                 -- px: stops this close are one stop

-- How firmly a stop holds its place, strongest first: the screen edges; a gap short of a window in
-- the way and a gap beyond it; lined up with a window in the way; the centre; lined up with a window
-- apart on the other axis; a grid line. A stop less than a quarter cell from a stronger one is left
-- out (grid lines always were), so near-equal edges read as one stop. The first two ranks are where
-- the window meets the screen or a neighbour: those merge only within MERGE px, so "a gap short of
-- it, then over it" stays exact however near some other window's edge is.
local EDGE, BESIDE, ALIGNED, CENTRE, APART, GRID = 1, 2, 3, 4, 5, 6

local DIRECTIONS = {
    left = {horizontal = true, sign = -1}, right = {horizontal = true, sign = 1},
    up = {horizontal = false, sign = -1}, down = {horizontal = false, sign = 1},
}

-- Hyprland rounds a window box; so do we, to whole pixels (reserved panel space can be fractional).
local function whole(n) return math.floor(n + 0.5) end

function M.divisions(length)
    return PER_BLOCK * math.max(1, math.floor(length / BLOCK + 0.5))
end

-- The part of a monitor windows may use, in layout coordinates: the logical size (an odd transform
-- swaps the axes, the scale shrinks them) less the panels' reservations, which are floats and may be
-- fractional. The same math as window-zones.lua M.rect, which cuts its cells at floor(area * fraction)
-- from the unrounded start: the lengths are whole pixels, the start is not rounded.
-- tests/test-window-grid.lua holds the two together.
function M.area(monitor)
    if not monitor or not monitor.scale or monitor.scale <= 0 then return nil end
    local width, height = monitor.width, monitor.height
    if (monitor.transform or 0) % 2 == 1 then width, height = height, width end
    width, height = math.floor(width / monitor.scale), math.floor(height / monitor.scale)
    local r = type(monitor.reserved) == "table" and monitor.reserved or {}
    local left, top = r.left or 0, r.top or 0
    width, height = math.floor(width - left - (r.right or 0)), math.floor(height - top - (r.bottom or 0))
    if width < 1 or height < 1 then return nil end
    return {x = monitor.x + left, y = monitor.y + top, width = width, height = height}
end

-- The lowest and highest position (left or top edge) a window of `size` can take on an axis
-- {start, length, edge, inner}: flush with the screen gaps. A window larger than the area has them
-- the other way round, and may slide between the two.
function M.limits(axis, size)
    local lo, hi = axis.start + axis.edge, axis.start + axis.length - axis.edge - size
    if hi < lo then lo, hi = hi, lo end
    return lo, hi
end

-- Every stop for a window of `size` on `axis`, sorted by position, as {position = , kind = }.
-- `others` lists the other windows' extents on that axis as {low = , high = , blocks = }, where
-- blocks is true for a window that overlaps the moving one on the other axis. `sign` (+1 right or
-- down, -1 left or up) says which edge of the window meets the grid lines.
-- kind is "edge", "centre", "window" or "grid". Positions outside the limits are no stops, and
-- crowding ones are thinned by rank (see EDGE above): stops MERGE px apart are one stop, and a stop that
-- is not at a screen edge or beside a window is also dropped within a quarter cell of a stronger one.
function M.stops(axis, size, others, sign)
    local lo, hi = M.limits(axis, size)
    local gap = 2 * axis.inner -- as between tiled windows and between zones
    local divisions = M.divisions(axis.length)
    local quarter = axis.length / divisions / 4
    local wanted = {
        {position = lo, kind = "edge", rank = EDGE},
        {position = hi, kind = "edge", rank = EDGE},
        {position = axis.start + math.floor((axis.length - size) / 2), kind = "centre", rank = CENTRE},
    }
    for _, other in ipairs(others) do
        local lined_up = other.blocks and ALIGNED or APART
        wanted[#wanted + 1] = {position = other.low, kind = "window", rank = lined_up}
        wanted[#wanted + 1] = {position = other.high - size, kind = "window", rank = lined_up}
        if other.blocks then
            wanted[#wanted + 1] = {position = other.low - gap - size, kind = "window", rank = BESIDE} -- short of it
            wanted[#wanted + 1] = {position = other.high + gap, kind = "window", rank = BESIDE}       -- beyond it
        end
    end
    -- Lines at floor(length * k / divisions), as window-zones.lua cuts its cells. The first and the
    -- last are the screen edges: stops already, with gaps_out instead of gaps_in.
    for k = 1, divisions - 1 do
        local line = axis.start + math.floor(axis.length * k / divisions)
        wanted[#wanted + 1] = {position = sign > 0 and line - axis.inner - size or line + axis.inner,
            kind = "grid", rank = GRID}
    end
    -- Strongest first and, within a rank, from the low end: which of two crowding stops stays then
    -- never depends on the order the windows are listed in.
    table.sort(wanted, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        return a.position < b.position
    end)
    local stops = {}
    for _, candidate in ipairs(wanted) do
        local position = candidate.position
        if position >= lo and position <= hi then
            local crowded = false
            for _, stop in ipairs(stops) do
                local apart = math.abs(stop.position - position)
                if apart <= MERGE or (candidate.rank > BESIDE and apart < quarter) then crowded = true; break end
            end
            if not crowded then stops[#stops + 1] = {position = position, kind = candidate.kind} end
        end
    end
    table.sort(stops, function(a, b) return a.position < b.position end)
    return stops
end

-- The position the window moves to from `position` in direction `sign`, and its kind: the nearest
-- stop strictly beyond it. A stop must be MIN_STEP px away, a grid stop a quarter cell, so a window
-- a few pixels short of a line does not shuffle. nil when nothing lies beyond: the window is parked.
function M.next_stop(axis, size, others, position, sign)
    local quarter = axis.length / M.divisions(axis.length) / 4
    local best, nearest
    for _, stop in ipairs(M.stops(axis, size, others, sign)) do
        local distance = sign * (stop.position - position)
        if distance >= (stop.kind == "grid" and quarter or MIN_STEP) and (not nearest or distance < nearest) then
            best, nearest = stop, distance
        end
    end
    if best then return best.position, best.kind end
end

-- The position the far (right or bottom) edge of a window goes to from `edge`, in direction `sign`
-- (+1 grows it, -1 shrinks it): the nearest stop strictly beyond it, as next_stop() finds for a
-- window of no size whose leading edge is on the grid, but never nearer than `minimum` (the smallest
-- the edge may be). nil when nothing lies that way: the window is parked.
function M.next_edge(axis, others, edge, sign, minimum)
    local quarter = axis.length / M.divisions(axis.length) / 4
    local best, nearest
    for _, stop in ipairs(M.stops(axis, 0, others, 1)) do
        local distance = sign * (stop.position - edge)
        if stop.position >= minimum and distance >= (stop.kind == "grid" and quarter or MIN_STEP)
            and (not nearest or distance < nearest) then
            best, nearest = stop, distance
        end
    end
    if best then return best.position, best.kind end
end

local function extent(w, horizontal)
    if horizontal then return w.at.x, w.at.x + w.size.x end
    return w.at.y, w.at.y + w.size.y
end

-- The windows `w` can meet: shown, not fullscreen, on its workspace, or pinned on its monitor (a
-- pinned window is on every workspace). Touching edges are not an overlap on the other axis.
local function others_of(api, w, horizontal)
    local cross_low, cross_high = extent(w, not horizontal)
    local others = {}
    for _, o in ipairs(api.get_windows()) do
        if o.address ~= w.address and o.mapped and not o.hidden and (o.fullscreen or 0) == 0
            and o.at and o.size and o.size.x > 0 and o.size.y > 0 and o.workspace and o.monitor
            and (o.workspace.id == w.workspace.id or (o.pinned and o.monitor.name == w.monitor.name)) then
            local low, high = extent(o, horizontal)
            local o_low, o_high = extent(o, not horizontal)
            others[#others + 1] = {low = low, high = high, blocks = math.max(cross_low, o_low) < math.min(cross_high, o_high)}
        end
    end
    return others
end

function M.start(options)
    options = options or {}
    local api, previous = options.hl or hl, options.previous
    local self = {stopped = false}
    if previous and previous.stop then previous.stop() end

    -- true only when the compositor took the dispatch. A refused or malformed one (0.56.2 answers
    -- {ok = false, error = ...}, or raises for a bad window object) must neither throw out of a key
    -- repeat nor reach the caller as anything but false.
    local function send(values)
        local sent, result = pcall(function() return api.dispatch(api.dsp.window.move(values)) end)
        if sent and (result == true or (type(result) == "table" and result.ok == true)) then return true end
        return false, "refused"
    end

    -- The window to move, looked up again: a dead window object would make Hyprland move the active
    -- window instead. Nothing fullscreen, maximized, unmapped or hidden moves.
    local function movable(target)
        local w = target or api.get_active_window()
        if self.stopped or not w or not w.mapped or w.hidden or (w.fullscreen or 0) ~= 0
            or not w.monitor or not w.workspace or not w.at or not w.size then return nil end
        local live = api.get_window("address:" .. w.address)
        if not live or live.stable_id ~= w.stable_id then return nil end
        return live
    end

    -- The axis the window moves on, from its monitor's usable area and the live gaps.
    local function axis_of(w, horizontal)
        local area = M.area(w.monitor)
        if not area then return nil end
        local ui = rawget(_G, "goose_ui") or {}
        return {start = horizontal and area.x or area.y, length = horizontal and area.width or area.height,
            edge = ui.gaps_out or 14, inner = ui.gaps_in or 7}
    end

    local function place(w, horizontal, position)
        local x, y = w.at.x, w.at.y -- the other axis stays
        if horizontal then x = whole(position) else y = whole(position) end
        return send({x = x, y = y, relative = false, window = w})
    end

    -- A tiled window moves in the layout (which may cross monitors); a floating one goes to the next
    -- stop, or to the edge of its screen: flush with the gaps and without moving the pointer, where
    -- the native move jumps to the bare screen edge and warps it. true when the move was accepted.
    local function step(direction, target, to_edge)
        local d = DIRECTIONS[direction]
        local w = d and movable(target)
        if not w then return false, "unavailable" end
        if not w.floating then return send({direction = direction, window = w}) end
        local axis = axis_of(w, d.horizontal)
        local size = d.horizontal and w.size.x or w.size.y
        if not axis or size <= 0 then return false, "unavailable" end
        local current = d.horizontal and w.at.x or w.at.y
        local position
        if to_edge then
            local lo, hi = M.limits(axis, size)
            position = d.sign > 0 and hi or lo
            if math.abs(position - current) < MIN_STEP then return false, "parked" end
        else
            position = M.next_stop(axis, size, others_of(api, w, d.horizontal), current, d.sign)
            if not position then return false, "parked" end
        end
        return place(w, d.horizontal, position)
    end

    -- Resizes by the right or bottom edge. A tiled window adjusts its split by a fixed step, as before.
    -- The size sent is absolute and whole pixels; the compositor keeps it above the window's minimum.
    function self.resize(direction, target)
        local d = DIRECTIONS[direction]
        local w = d and movable(target)
        if not w then return false, "unavailable" end
        local sent
        if not w.floating then
            local x, y = 0, 0
            if d.horizontal then x = 40 * d.sign else y = 40 * d.sign end
            sent = {x = x, y = y, relative = true, window = w}
        else
            local axis = axis_of(w, d.horizontal)
            local start = d.horizontal and w.at.x or w.at.y
            local size = d.horizontal and w.size.x or w.size.y
            if not axis or size <= 0 then return false, "unavailable" end
            local cell = axis.length / M.divisions(axis.length)
            local edge = M.next_edge(axis, others_of(api, w, d.horizontal), start + size, d.sign, start + cell)
            if not edge then return false, "parked" end
            local width, height = w.size.x, w.size.y
            if d.horizontal then width = whole(edge - start) else height = whole(edge - start) end
            sent = {x = width, y = height, relative = false, window = w}
        end
        local ok, result = pcall(function() return api.dispatch(api.dsp.window.resize(sent)) end)
        if ok and (result == true or (type(result) == "table" and result.ok == true)) then return true end
        return false, "refused"
    end
    function self.move(direction, target) return step(direction, target, false) end
    function self.edge(direction, target) return step(direction, target, true) end
    function self.stop() self.stopped = true end
    return self
end

return M
