-- Minimizes windows (Hyprland 0.56.2 has no minimize of its own). Super+H puts the focused window on the
-- hidden special workspace special:goose-minimized; Super+Shift+H, Alt+Tab (desktop-switcher.lua), the dock
-- and the command palette bring a window back to where it was. Loading has no effects: start() reads the
-- windows and installs three listeners, and its timer is armed only for one of their events, so nothing polls.
--
-- Hyprland rebuilds the whole Lua state on every reload, so nothing this module needs lives only in Lua
-- memory. A minimized window carries its own record in a tag, set before the move and removed after the
-- restore (a static tag survives a reload, and the shell reads it from `hyprctl clients`):
--     goose-minimized:<seq>:<home>:<monitor>:<x>:<y>:<w>:<h>:<fs>:<fsc>:<handler>:<pinned>
--   * seq: the minimize order, higher is more recent; start() numbers on from the highest it finds;
--   * home: w<id> for a numbered workspace, n<name> for a named one (Show Desktop's), x when unknown;
--   * monitor: the screen it was on (x when its name has other characters); x, y, w, h: its rectangle in
--     layout coordinates, taken after it left fullscreen, and as it was before the agent sidebar squeezed it;
--   * fs, fsc: its internal and client fullscreen modes; handler: l when the layout handles its fullscreen,
--     d otherwise; pinned: 0 or 1.
-- Hyprland writes tags into its JSON unescaped, so nothing but [A-Za-z0-9_.:-] ever goes into one.
--
-- Any focus request for a window on a hidden special workspace shows that workspace on the focused monitor
-- (a taskbar's activate, hl.dsp.focus by address, xdg-activation with a focus rule). So every way back goes
-- through restore(), and when something shows the workspace anyway, the window focused there comes home on
-- the next turn of the event loop (see settle).
--
-- minimize(), restore(), restore_last() and renumber() answer true, or false and why: "none" (no such window,
-- or it is closed, unmapped or hidden), "minimized", "not_minimized", "special" (it is on another special
-- workspace), "grouped", "released" (a game whose pointer Super+Escape released), "fullscreen" (it would not
-- leave fullscreen), "refused" (the compositor said no; what had changed is put back), "busy" or "stopped".
-- Never a table: a bind callback's table would be read as its result.
local M = {}

local SPECIAL = "special:goose-minimized"
local PREFIX = "goose-minimized:"
local TOLERANCE = 2 -- px: Hyprland rounds boxes, as window-memory.lua knows
local LIMIT = 1000000 -- px: no coordinate of a real layout comes near this
M.SPECIAL = SPECIAL

local function safe(text, longest)
    return type(text) == "string" and #text >= 1 and #text <= longest and text:match("^[A-Za-z0-9_.%-]+$") ~= nil
end
local function integer(n, low, high) return math.type(n) == "integer" and n >= low and n <= high end
local function finite(n) return type(n) == "number" and n == n and n > -math.huge and n < math.huge end
local function whole(n) return math.floor(n + 0.5) end

-- A field of a window, workspace or monitor, or nil. An event may hand over an object Hyprland has
-- destroyed: it reads nil everywhere (and may raise).
local function read(object, key)
    local ok, value = pcall(function() return object[key] end)
    if ok then return value end
end
local function on_special(w) return read(read(w, "workspace"), "name") == SPECIAL end

local function valid_home(home)
    if home == "x" then return true end
    local id = type(home) == "string" and home:match("^w(%d+)$")
    if id then return integer(tonumber(id), 1, math.maxinteger) and tostring(tonumber(id)) == id end
    return type(home) == "string" and safe(home:match("^n(.+)$"), 64)
end

-- The tag for a record, or nil when a field is out of range.
function M.encode(r)
    if type(r) ~= "table" or not integer(r.seq, 1, math.maxinteger) or not valid_home(r.home)
        or not (r.monitor == "x" or safe(r.monitor, 32))
        or not integer(r.x, -LIMIT, LIMIT) or not integer(r.y, -LIMIT, LIMIT)
        or not integer(r.width, 0, LIMIT) or not integer(r.height, 0, LIMIT)
        or not integer(r.fullscreen, 0, 2) or not integer(r.client, 0, 3)
        or (r.handler ~= "l" and r.handler ~= "d") or type(r.pinned) ~= "boolean" then
        return nil
    end
    return string.format("%s%d:%s:%s:%d:%d:%d:%d:%d:%d:%s:%d", PREFIX, r.seq, r.home, r.monitor, r.x, r.y,
        r.width, r.height, r.fullscreen, r.client, r.handler, r.pinned and 1 or 0)
end

-- The record a tag holds, or nil. Only M.encode's own spelling counts: leading zeros, a "-0" or anything
-- after the last field make it junk.
function M.decode(tag)
    if type(tag) ~= "string" then return nil end
    local seq, home, monitor, x, y, width, height, fs, fsc, handler, pinned = tag:match(
        "^goose%-minimized:(%d+):([^:]+):([^:]+):(%-?%d+):(%-?%d+):(%d+):(%d+):(%d):(%d):([ld]):([01])$")
    if not seq then return nil end
    local record = {seq = tonumber(seq), home = home, monitor = monitor, x = tonumber(x), y = tonumber(y),
        width = tonumber(width), height = tonumber(height), fullscreen = tonumber(fs), client = tonumber(fsc),
        handler = handler, pinned = pinned == "1"}
    if M.encode(record) ~= tag then return nil end
    return record
end

local function tagged(w, tag)
    local tags = read(w, "tags")
    for _, held in ipairs(type(tags) == "table" and tags or {}) do
        if held == tag then return true end
    end
    return false
end
-- A window's goose-minimized tags, and the record of the most recent valid one (nil when none is).
local function records(w)
    local tags, mine, best = read(w, "tags"), {}, nil
    if type(tags) ~= "table" then return nil, mine end
    for _, tag in ipairs(tags) do
        if type(tag) == "string" and tag:sub(1, #PREFIX) == PREFIX then
            mine[#mine + 1] = tag
            local record = M.decode(tag)
            if record and (not best or record.seq > best.seq) then best = record end
        end
    end
    return best, mine
end

-- How a record names a workspace: a numbered one by its id, a named one by its name.
local function home_of(workspace)
    local id, name = read(workspace, "id"), read(workspace, "name")
    if integer(id, 1, math.maxinteger) then return "w" .. id end
    if not read(workspace, "special") and safe(name, 64) then return "n" .. name end
    return "x"
end

-- Where a minimized window goes back to: its rectangle now, or, while the agent sidebar
-- (goose-agent's workspace-layout.lua, global goose_agent_workspace, loaded on demand) has it squeezed,
-- the rectangle it had before. Restoring the squeezed one would keep it squeezed once the sidebar is gone.
local function rectangle(array)
    if type(array) == "table" and finite(array[1]) and finite(array[2]) and finite(array[3]) and finite(array[4]) then
        return {x = array[1], y = array[2], width = array[3], height = array[4]}
    end
end
local function near(a, b)
    for _, key in ipairs({"x", "y", "width", "height"}) do
        if math.abs(a[key] - b[key]) > TOLERANCE then return false end
    end
    return true
end
local function rectangle_of(w)
    local at, size = w.at, w.size
    if type(at) ~= "table" or type(size) ~= "table" or not finite(at.x) or not finite(at.y)
        or not finite(size.x) or not finite(size.y) then
        return {x = 0, y = 0, width = 0, height = 0} -- no rectangle: the restore leaves it where it lands
    end
    local rect = {x = at.x, y = at.y, width = size.x, height = size.y}
    local layout = rawget(_G, "goose_agent_workspace")
    local entries = type(layout) == "table" and layout.entries
    local entry = type(entries) == "table" and entries[w.stable_id]
    local before = type(entry) == "table" and rectangle(entry.before)
    local after = type(entry) == "table" and rectangle(entry.after)
    if before and after and near(rect, after) then rect = before end
    return {x = whole(rect.x), y = whole(rect.y), width = math.max(0, whole(rect.width)),
        height = math.max(0, whole(rect.height))}
end

-- A monitor's logical size: an odd transform swaps the axes, the scale shrinks them. nil when unreadable.
local function logical_size(monitor)
    local scale, width, height = read(monitor, "scale"), read(monitor, "width"), read(monitor, "height")
    if not finite(scale) or scale <= 0 or not finite(width) or not finite(height) then return nil end
    if (read(monitor, "transform") or 0) % 2 == 1 then width, height = height, width end
    return math.floor(width / scale), math.floor(height / scale)
end

-- The part of a monitor a floating window may cover: its logical size less the panels' reservations and
-- gaps_out at every edge. The same area as window-memory.lua's M.work_area, where a new window is centred.
local function work_area(monitor)
    local width, height = logical_size(monitor)
    if not width then return nil end
    local r = read(monitor, "reserved")
    r = type(r) == "table" and r or {}
    local gap = (rawget(_G, "goose_ui") or {}).gaps_out or 14
    local left, top = (r.left or 0) + gap, (r.top or 0) + gap
    local w, h = width - left - (r.right or 0) - gap, height - top - (r.bottom or 0) - gap
    if w < 1 or h < 1 then return nil end
    return {x = monitor.x + left, y = monitor.y + top, width = w, height = h}
end

-- A rectangle moved into an area: no larger than the area, and inside it. Whole pixels.
local function fit(rect, area)
    local width, height = math.min(rect.width, area.width), math.min(rect.height, area.height)
    return {x = whole(math.max(area.x, math.min(rect.x, area.x + area.width - width))),
        y = whole(math.max(area.y, math.min(rect.y, area.y + area.height - height))),
        width = whole(width), height = whole(height)}
end

function M.start(options)
    options = options or {}
    local api, previous = options.hl or hl, options.previous
    local self = {seq = 0, busy = false, subscriptions = {}, stopped = false}
    if previous and previous.stop then previous.stop() end

    -- true only when the compositor took the dispatch: 0.56.2 answers {ok = false, error = ...} for one it
    -- refused, and a builder given bad arguments gives nil to dispatch. Every dispatch names its window by
    -- address: a selector that matches nothing does nothing, where an expired window object is dropped by
    -- the builder and Hyprland then acts on the ACTIVE window.
    local function send(build)
        local sent, result = pcall(function() return api.dispatch(build()) end)
        return sent and (result == true or (type(result) == "table" and result.ok == true))
    end
    local function act(name, values, address)
        values.window = "address:" .. address
        return send(function() return api.dsp.window[name](values) end)
    end
    local function focus(address)
        return send(function() return api.dsp.focus({window = "address:" .. address}) end)
    end

    local function identity(w)
        return {address = w.address, id = w.stable_id, pid = w.pid, class = w.initial_class}
    end
    local function matches(w, id)
        return w and w.mapped and w.monitor and w.workspace and w.stable_id == id.id
            and w.address == id.address and w.pid == id.pid and w.initial_class == id.class
    end
    local function lookup(id)
        local w = api.get_window("address:" .. id.address)
        return matches(w, id) and w or nil
    end
    -- The live window a target names, and its address: a window object (looked up again, and it must still
    -- be that window), "address:0x…" or "0x…"; nil is the active window. A target that names nothing is
    -- nothing, never the active window.
    local function resolve(target)
        if target == nil then target = api.get_active_window() end
        if type(target) == "string" then
            local address = (target:match("^address:(0x%x+)$") or target:match("^(0x%x+)$") or ""):lower()
            if address == "" then return nil end
            local w = api.get_window("address:" .. address)
            if not w or not w.mapped or not w.monitor or not w.workspace then return nil end
            return w, address
        end
        local ok, id = pcall(identity, target)
        if not ok or type(id.address) ~= "string" or not id.address:match("^0x%x+$") then return nil end
        local w = lookup(id)
        return w, w and id.address
    end

    -- Every minimized window, the most recently minimized first; those without a record of ours last.
    local function minimized()
        local out = {}
        for _, w in ipairs(api.get_windows()) do
            if w.mapped and on_special(w) then
                local record = records(w)
                out[#out + 1] = {window = w, address = w.address, stable_id = w.stable_id, record = record,
                    seq = record and record.seq or 0}
            end
        end
        table.sort(out, function(a, b)
            if a.seq ~= b.seq then return a.seq > b.seq end
            return (a.stable_id or 0) < (b.stable_id or 0)
        end)
        return out
    end

    -- Hides the minimize workspace wherever it is shown. Hyprland then focuses that monitor's last window
    -- (or the one under the pointer). Another special workspace, a scratchpad, stays as it is. Hyprland 0.57
    -- hides on an EXPLICIT nil only: a table (or no argument) is a config error shown to the user, past pcall.
    local function conceal()
        for _, monitor in ipairs(api.get_monitors()) do
            if read(read(monitor, "active_special_workspace"), "name") == SPECIAL then
                pcall(function() monitor:set_special_workspace(nil) end)
            end
        end
    end

    -- hl.dsp.focus also warps the pointer to the window's centre (Actions::focus) unless cursor:no_warps
    -- is set. Handing the focus on after a minimize must not move the pointer, which was never pointed at
    -- that window, so the warp is off for the one dispatch. (A restore warps like any activation.)
    local function hand_focus(address)
        local read_ok, no_warps = pcall(api.get_config, "cursor.no_warps")
        local quiet = read_ok and no_warps == false and pcall(api.config, {cursor = {no_warps = true}})
        local focused = focus(address)
        if quiet then pcall(api.config, {cursor = {no_warps = false}}) end
        return focused
    end

    -- Who has the focus once the active window is minimized: the most recently used other window of its
    -- workspace. Hyprland's own choice is the window under its centre, else the one under the pointer,
    -- which may be on the other screen (a game).
    local function successor(w)
        local workspace, best, rank = w.workspace.id, nil, nil
        for _, other in ipairs(api.get_windows()) do
            local history = other.focus_history_id
            if other.address ~= w.address and other.mapped and not other.hidden and other.workspace
                and other.workspace.id == workspace and type(history) == "number" and history >= 0
                and (not rank or history < rank) then
                best, rank = other, history
            end
        end
        return best and identity(best)
    end

    local function minimize(target)
        local w, address = resolve(target)
        if not w or w.hidden then return false, "none" end
        local workspace = w.workspace
        if workspace.name == SPECIAL then return false, "minimized" end
        if workspace.special then return false, "special" end
        if w.group then return false, "grouped" end
        -- The release popup of a game whose pointer Super+Escape freed would be left with nothing to resume.
        local escape = rawget(_G, "desktop_mouse_escape")
        if type(escape) == "table" and type(escape.status) == "function" then
            local ok, status = pcall(escape.status, address)
            if ok and status == "RELEASED" then return false, "released" end
        end
        local next_id = w.active and successor(w) -- read before anything changes
        local fs, fsc, pinned = w.fullscreen or 0, w.fullscreen_client or 0, w.pinned == true
        -- l when the layout handles its fullscreen: 0.56.2 reports "default", "unknown" or "scrolling", the one
        -- layout that does ("layout" is what window-zones.lua looks for).
        local handler = (w.fullscreen_handler == "layout" or w.fullscreen_handler == "scrolling") and "l" or "d"
        local monitor = w.monitor.name
        local record = {seq = self.seq + 1, home = home_of(workspace), monitor = safe(monitor, 32) and monitor or "x",
            fullscreen = math.max(0, math.min(fs, 2)), client = math.max(0, math.min(fsc, 3)), handler = handler,
            pinned = pinned}
        local function refullscreen()
            if fs ~= 0 then
                act("fullscreen_state", {internal = fs, client = fsc, action = "set", layout_aware = handler == "l"}, address)
            end
        end
        -- Out of fullscreen and maximize first, the client keeping its own mode: the PWAs' 2 hides their
        -- title bar, a game keeps its buffer. A special workspace holds one fullscreen window at most.
        if fs ~= 0 and (not act("fullscreen_state", {internal = 0, client = fsc, action = "set",
            layout_aware = handler == "l"}, address) or w.fullscreen ~= 0) then
            refullscreen()
            return false, "fullscreen"
        end
        -- Hyprland leaves a pinned window where it is, and answers ok.
        if pinned and (not act("pin", {action = "disable"}, address) or w.pinned) then
            refullscreen()
            return false, "refused"
        end
        local rect = rectangle_of(w)
        record.x, record.y, record.width, record.height = rect.x, rect.y, rect.width, rect.height
        local tag = M.encode(record)
        local function undo()
            if tag then act("tag", {tag = "-" .. tag}, address) end
            if pinned then act("pin", {action = "enable"}, address) end
            refullscreen()
        end
        -- The record first: a window must never be minimized without one.
        if not tag or not act("tag", {tag = "+" .. tag}, address) or not tagged(w, tag) then
            undo()
            return false, "refused"
        end
        -- The focus moves on before the window does. A silent move of the focused window makes Hyprland
        -- focus whatever is under the pointer, on any screen: a game there would get the keyboard, and maybe
        -- the pointer, for a moment.
        local handed = next_id and hand_focus(next_id.address)
        act("move", {workspace = SPECIAL, follow = false}, address)
        if not on_special(w) then -- whether it moved, the window says
            undo()
            if handed then hand_focus(address) end
            return false, "refused"
        end
        conceal()
        -- Hiding the workspace on a monitor focuses that monitor's last window; the hand-over may have failed.
        local successor_window = next_id and lookup(next_id)
        if successor_window and not successor_window.active then hand_focus(next_id.address) end
        self.seq = record.seq
        return true
    end

    -- A minimized window goes back to its own workspace if it is still there, else to the workspace shown on
    -- the focused monitor. A positive id goes as a number and a named workspace by name: a workspace object
    -- or a negative id would be taken for a step from the active workspace.
    local function destination_of(record)
        local home = record and record.home or "x"
        local id, name = home:match("^w(%d+)$"), home:match("^n(.+)$")
        if id and api.get_workspace(tonumber(id)) then return tonumber(id) end
        if name and api.get_workspace("name:" .. name) then return "name:" .. name end
        local monitor = api.get_active_monitor()
        local shown = read(monitor, "active_workspace")
        local shown_id, shown_name = read(shown, "id"), read(shown, "name")
        if integer(shown_id, 1, math.maxinteger) then return shown_id end
        if type(shown_name) == "string" and shown_name ~= "" and not read(shown, "special") then
            return "name:" .. shown_name
        end
    end

    -- Where a floating window goes on `monitor`: exactly where it was on its own screen while that is still on
    -- the screen (else clamped or centred, see below); on another, moved by the difference of the screens'
    -- origins (centred when its screen is gone) and kept inside the work area.
    local function placement(record, monitor)
        local rect = {x = record.x, y = record.y, width = record.width, height = record.height}
        local area = work_area(monitor)
        if read(monitor, "name") == record.monitor then
            -- The rectangle is in layout coordinates, and a minimized window can wait for hours: the screen may
            -- have moved or changed its mode since. Where it was is kept while it still lies inside the screen;
            -- a rectangle that sticks out is brought back in, and one whose centre is off the screen altogether
            -- is centred.
            local width, height = logical_size(monitor)
            local x, y = read(monitor, "x"), read(monitor, "y")
            if not area or not width or not finite(x) or not finite(y) then return rect end
            if rect.x >= x and rect.y >= y and rect.x + rect.width <= x + width and rect.y + rect.height <= y + height then
                return rect
            end
            local cx, cy = rect.x + rect.width / 2, rect.y + rect.height / 2
            if cx >= x and cx < x + width and cy >= y and cy < y + height then return fit(rect, area) end
            rect.x = area.x + (area.width - math.min(rect.width, area.width)) / 2
            rect.y = area.y + (area.height - math.min(rect.height, area.height)) / 2
            return fit(rect, area)
        end
        if not area then return nil end
        -- By its exact name: hl.get_monitor would read a name like "l" or "1" as a direction or an index.
        local old
        for _, candidate in ipairs(api.get_monitors()) do
            if record.monitor ~= "x" and read(candidate, "name") == record.monitor then old = candidate end
        end
        local old_x, old_y = read(old, "x"), read(old, "y")
        if finite(old_x) and finite(old_y) then
            rect.x, rect.y = rect.x - old_x + monitor.x, rect.y - old_y + monitor.y
        else
            rect.x = area.x + (area.width - math.min(rect.width, area.width)) / 2
            rect.y = area.y + (area.height - math.min(rect.height, area.height)) / 2
        end
        return fit(rect, area)
    end

    local function restore(target, focused)
        local w, address = resolve(target)
        if not w then return false, "none" end
        if not on_special(w) then return false, "not_minimized" end
        local record, tags = records(w)
        local destination = destination_of(record)
        if not destination then return false, "refused" end
        -- Hidden first: a silent move of a window focused there would hand the focus to another minimized one.
        conceal()
        act("move", {workspace = destination, follow = false}, address)
        if on_special(w) then return false, "refused" end
        -- Hyprland moves a floating window by the screens' offset and clamps it, which does not survive a
        -- round trip between screens of different sizes. A resize keeps the centre, so it goes first.
        if record and record.width > 0 and record.height > 0 and w.floating then
            local rect = placement(record, w.monitor)
            if rect then
                act("resize", {x = rect.width, y = rect.height, relative = false}, address)
                act("move", {x = rect.x, y = rect.y, relative = false}, address)
            end
        end
        -- A fullscreen window cannot be pinned, so the pin goes first.
        if record and record.pinned then act("pin", {action = "enable"}, address) end
        if record and record.fullscreen ~= 0 then
            act("fullscreen_state", {internal = record.fullscreen, client = record.client, action = "set",
                layout_aware = record.handler == "l"}, address)
        end
        for _, tag in ipairs(tags) do act("tag", {tag = "-" .. tag}, address) end
        -- The focus also brings its workspace up on its own monitor when another one is shown there.
        if focused then focus(address) end
        return true
    end

    -- Everything our own dispatches make Hyprland emit arrives while busy, from inside the dispatch, and is
    -- ignored. busy is cleared whatever happens; an error is a refusal, never a raise.
    local function guarded(operation, ...)
        if self.stopped then return false, "stopped" end
        if self.busy then return false, "busy" end
        self.busy = true
        local ok, result, reason = pcall(operation, ...)
        self.busy = false
        if not ok then
            self.error = tostring(result)
            return false, "refused"
        end
        if result == true then return true end
        return false, type(reason) == "string" and reason or "refused"
    end

    -- The safety net, one turn of the event loop after something showed the minimize workspace, focused a
    -- window on it or moved a minimized window off it: hide the workspace, bring home the window it focused,
    -- and drop the record of a window that is no longer minimized (Notes moves its own windows back).
    -- Untagged windows on the workspace are left alone; they come back to the focused screen when asked.
    local function settle()
        self.timer = nil
        guarded(function()
            local active = api.get_active_window()
            local target = on_special(active) and active or nil
            conceal()
            if target then restore(target, true) end
            for _, w in ipairs(api.get_windows()) do
                if w.mapped and not on_special(w) then
                    local _, tags = records(w)
                    for _, tag in ipairs(tags) do act("tag", {tag = "-" .. tag}, w.address) end
                end
            end
            return true
        end)
    end
    -- Not from inside the event: the code that emitted it goes on with its own idea of the screen after the
    -- callback returns. A fresh oneshot each time, so no timer is armed at rest.
    local function schedule()
        if self.stopped or self.busy or self.timer then return end
        self.timer = api.timer(settle, {timeout = 1, type = "oneshot"})
    end

    function self.minimize(target) return guarded(minimize, target) end
    function self.restore(target, restore_options)
        return guarded(restore, target, not (type(restore_options) == "table" and restore_options.focus == false))
    end
    -- The most recently minimized window, preferring one whose home is shown on the focused monitor.
    function self.restore_last()
        return guarded(function()
            local list = minimized()
            if #list == 0 then return false, "none" end
            local here = home_of(read(api.get_active_monitor(), "active_workspace"))
            local chosen = list[1]
            for _, entry in ipairs(list) do
                if here ~= "x" and entry.record and entry.record.home == here then chosen = entry; break end
            end
            return restore(chosen.window, true)
        end)
    end
    function self.is_minimized(w)
        if self.stopped then return false end
        if type(w) == "string" then w = resolve(w) end
        return w ~= nil and on_special(w)
    end
    -- {address, stable_id, seq, home} of every minimized window, the most recent first; plain values only.
    function self.list()
        local out = {}
        if self.stopped then return out end
        pcall(function()
            for _, entry in ipairs(minimized()) do
                out[#out + 1] = {address = entry.address, stable_id = entry.stable_id, seq = entry.seq,
                    home = entry.record and entry.record.home or "x"}
            end
        end)
        return out
    end
    -- desktop-workspaces swap renumbers workspaces in place: a minimized window from workspace a now
    -- belongs on b, and the other way round. The new record goes on before the old one comes off.
    -- a and b are workspace ids from 1; anything else is "none".
    function self.renumber(a, b)
        if not integer(a, 1, math.maxinteger) or not integer(b, 1, math.maxinteger) then return false, "none" end
        return guarded(function()
            if a == b then return true end
            local swap = {["w" .. a] = "w" .. b, ["w" .. b] = "w" .. a}
            for _, entry in ipairs(minimized()) do
                local record, tags = records(entry.window)
                if record and swap[record.home] then
                    record.home = swap[record.home]
                    local tag = M.encode(record)
                    if tag and act("tag", {tag = "+" .. tag}, entry.address) then
                        for _, old in ipairs(tags) do
                            if old ~= tag then act("tag", {tag = "-" .. old}, entry.address) end
                        end
                    end
                end
            end
            return true
        end)
    end
    -- For the shell: Hyprland.dispatch(X) evaluates `return hl.dispatch(X)`, so X must give a dispatcher.
    -- desktop_minimize.dsp("restore", "0x…") does the work and gives a no-op one back. Never raises.
    function self.dsp(op, address)
        if type(address) == "string" and address:match("^0x%x+$") then
            if op == "minimize" then self.minimize(address) elseif op == "restore" then self.restore(address) end
        end
        local ok, no_op = pcall(function() return api.dsp.no_op() end)
        return ok and no_op or nil
    end
    function self.stop()
        self.stopped = true
        if self.timer then self.timer:set_enabled(false); self.timer = nil end
        for _, subscription in ipairs(self.subscriptions) do subscription:remove() end
        self.subscriptions = {}
    end

    -- The tags outlive a reload: number on from the most recent, and leave whatever happened while no
    -- instance was listening (the workspace left shown, a window moved home) to the safety net.
    local untidy = false
    for _, w in ipairs(api.get_windows()) do
        local record, tags = records(w)
        if record and record.seq > self.seq then self.seq = record.seq end
        if #tags > 0 and w.mapped and not on_special(w) then untidy = true end
    end
    for _, monitor in ipairs(api.get_monitors()) do
        if read(read(monitor, "active_special_workspace"), "name") == SPECIAL then untidy = true end
    end
    local function on(event, callback) self.subscriptions[#self.subscriptions + 1] = api.on(event, callback) end
    on("window.active", function(w) if on_special(w) then schedule() end end)
    on("workspace.special_active", function(workspace) if read(workspace, "name") == SPECIAL then schedule() end end)
    on("window.move_to_workspace", function(w, workspace)
        local _, tags = records(w)
        if #tags > 0 and read(workspace, "name") ~= SPECIAL then schedule() end
    end)
    if untidy then schedule() end
    return self
end

return M
