-- Notes peek (Super+Ctrl+N): every open note window comes onto the focused screen at once, and the same key (or
-- clicking a regular window, or any other way the workspace stops being shown) puts them all back. The notes
-- wait on the special workspace special:goose-notes, shown over the focused screen, so the user's regular
-- workspaces and windows are not touched. Loading has no effects: start() reads the windows and installs one
-- listener; its timer is armed only for one of that listener's events, so nothing polls.
--
-- A note is a window of class goose-notes whose title ends in " · <suffix>" (desktop-switcher.lua's title_key,
-- which the caller hands to start(): the one place that rule lives next to the shell's and the app's copies).
-- The app's other windows (the All notes library, its dialogs) are not notes and stay where they are.
--
-- Like window-minimize.lua, whose structure this follows, nothing the put-back needs lives only in Lua memory
-- (Hyprland rebuilds the Lua state on every reload). A note on the peek workspace carries a record of its home
-- in a tag, set before the move and removed after the put-back (a static tag survives a reload):
--     goose-notes-peek:<home>:<monitor>:<x>:<y>:<w>:<h>
--   * home: w<id> for a numbered workspace, n<name> for a named one, x when unknown;
--   * monitor: the screen it was on (x when its name has other characters); x, y, w, h: its rectangle in
--     layout coordinates.
-- Hyprland writes tags into its JSON unescaped, so nothing but [A-Za-z0-9_.:-] ever goes into one.
-- Only the window focused before the peek is kept in memory (a reload loses it, which just means no focus is
-- handed back).
--
-- Any focus request for a window on a hidden special workspace shows that workspace, so a note is never
-- focused while the peek is hidden. A note put back is not focused either (only the window that had the focus
-- before the peek is, and only when the key ended the peek).
--
-- show(), restore(), toggle() answer true, or false and why: "none" (no screen), "peeking" (show() while a peek
-- is on), "refused" (the compositor said no: what had changed is put back), "busy" or "stopped". Never a table:
-- a bind callback's table would be read as its result.
local M = {}

local SPECIAL = "special:goose-notes"
local SPECIAL_NAME = "goose-notes" -- hl.dsp.workspace.toggle_special takes the name without "special:"
local PREFIX = "goose-notes-peek:"
local NOTES_CLASS = "goose-notes"
local DOCK_NOTES = "goose-dock:notes" -- the dock's Notes menu: what Super+N opens
local TOLERANCE = 2 -- px: Hyprland rounds boxes, as window-minimize.lua knows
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
    if type(r) ~= "table" or not valid_home(r.home) or not (r.monitor == "x" or safe(r.monitor, 32))
        or not integer(r.x, -LIMIT, LIMIT) or not integer(r.y, -LIMIT, LIMIT)
        or not integer(r.width, 0, LIMIT) or not integer(r.height, 0, LIMIT) then
        return nil
    end
    return string.format("%s%s:%s:%d:%d:%d:%d", PREFIX, r.home, r.monitor, r.x, r.y, r.width, r.height)
end

-- The record a tag holds, or nil. Only M.encode's own spelling counts: leading zeros, a "-0" or anything
-- after the last field make it junk.
function M.decode(tag)
    if type(tag) ~= "string" then return nil end
    local home, monitor, x, y, width, height = tag:match("^goose%-notes%-peek:([^:]+):([^:]+):(%-?%d+):(%-?%d+):(%d+):(%d+)$")
    if not home then return nil end
    local record = {home = home, monitor = monitor, x = tonumber(x), y = tonumber(y), width = tonumber(width),
        height = tonumber(height)}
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
-- A window's peek tags, and the record of the first valid one (nil when none is).
local function records(w)
    local tags, mine, best = read(w, "tags"), {}, nil
    if type(tags) ~= "table" then return nil, mine end
    for _, tag in ipairs(tags) do
        if type(tag) == "string" and tag:sub(1, #PREFIX) == PREFIX then
            mine[#mine + 1] = tag
            local record = M.decode(tag)
            if record and not best then best = record end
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

local function near(a, b)
    for _, key in ipairs({"x", "y", "width", "height"}) do
        if math.abs(a[key] - b[key]) > TOLERANCE then return false end
    end
    return true
end
local function rectangle_of(w)
    local at, size = read(w, "at"), read(w, "size")
    if type(at) ~= "table" or type(size) ~= "table" or not finite(at.x) or not finite(at.y)
        or not finite(size.x) or not finite(size.y) then
        return nil
    end
    return {x = whole(at.x), y = whole(at.y), width = math.max(0, whole(size.x)), height = math.max(0, whole(size.y))}
end

-- A monitor's logical size: an odd transform swaps the axes, the scale shrinks them. nil when unreadable.
local function logical_size(monitor)
    local scale, width, height = read(monitor, "scale"), read(monitor, "width"), read(monitor, "height")
    if not finite(scale) or scale <= 0 or not finite(width) or not finite(height) then return nil end
    if (read(monitor, "transform") or 0) % 2 == 1 then width, height = height, width end
    return math.floor(width / scale), math.floor(height / scale)
end

-- The part of a monitor a floating window may cover: its logical size less the panels' reservations and
-- gaps_out at every edge (window-minimize.lua's work_area, window-memory.lua's M.work_area).
local function work_area(monitor)
    local width, height = logical_size(monitor)
    local x, y = read(monitor, "x"), read(monitor, "y")
    if not width or not finite(x) or not finite(y) then return nil end
    local r = read(monitor, "reserved")
    r = type(r) == "table" and r or {}
    local gap = (rawget(_G, "goose_ui") or {}).gaps_out or 14
    local left, top = (r.left or 0) + gap, (r.top or 0) + gap
    local w, h = width - left - (r.right or 0) - gap, height - top - (r.bottom or 0) - gap
    if w < 1 or h < 1 then return nil end
    return {x = x + left, y = y + top, width = w, height = h}
end

-- A rectangle moved into an area: no larger than the area, and inside it. Whole pixels.
local function fit(rect, area)
    local width, height = math.min(rect.width, area.width), math.min(rect.height, area.height)
    return {x = whole(math.max(area.x, math.min(rect.x, area.x + area.width - width))),
        y = whole(math.max(area.y, math.min(rect.y, area.y + area.height - height))),
        width = whole(width), height = whole(height)}
end

-- Where a rectangle of monitor `from` goes on monitor `to`, keeping its place on the screen (the offset from the
-- screen's corner). On the same screen it is not touched at all. On another it is brought into the work area
-- only when it would not lie wholly on that screen (it came from a bigger one); a screen that is gone (nil
-- `from`) centres it.
local function place(rect, from, to)
    local out = {x = rect.x, y = rect.y, width = rect.width, height = rect.height}
    local name = read(from, "name")
    if name ~= nil and name == read(to, "name") then return out end
    local area, width, height = work_area(to), logical_size(to)
    local tx, ty = read(to, "x"), read(to, "y")
    if not area or not width or not finite(tx) or not finite(ty) then return out end
    local fx, fy = read(from, "x"), read(from, "y")
    if not finite(fx) or not finite(fy) then
        out.x = area.x + (area.width - math.min(out.width, area.width)) / 2
        out.y = area.y + (area.height - math.min(out.height, area.height)) / 2
        return fit(out, area)
    end
    out.x, out.y = out.x - fx + tx, out.y - fy + ty
    if out.x >= tx and out.y >= ty and out.x + out.width <= tx + width and out.y + out.height <= ty + height then
        out.x, out.y = whole(out.x), whole(out.y)
        return out
    end
    return fit(out, area)
end

function M.start(options)
    options = options or {}
    local api, previous, title_key = options.hl or hl, options.previous, options.title_key
    assert(type(title_key) == "function", "notes-peek: start() needs the switcher's title_key")
    local self = {busy = false, subscriptions = {}, stopped = false}
    if previous and previous.stop then previous.stop() end

    -- true only when the compositor took the dispatch: 0.57 answers {ok = false, error = ...} for one it
    -- refused, and a builder given bad arguments gives nil to dispatch. Every window dispatch names its window
    -- by address: a selector that matches nothing does nothing, where an expired window object is dropped by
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
        local ok, id = pcall(function() return {address = w.address, id = w.stable_id, pid = w.pid, class = w.initial_class} end)
        if ok and type(id.address) == "string" and id.address:match("^0x%x+$") then return id end
    end
    local function lookup(id)
        local w = api.get_window("address:" .. id.address)
        if w and w.mapped and w.monitor and w.workspace and w.stable_id == id.id and w.address == id.address
            and w.pid == id.pid and w.initial_class == id.class then
            return w
        end
    end

    -- A note we may move: mapped, shown, on a regular workspace, of the app, with a title key. A window on any
    -- special workspace (the minimized ones, the peek) is left alone, so are pinned, fullscreen and grouped
    -- ones: a special workspace holds one fullscreen window at most, and Hyprland leaves a pinned one where it is.
    local function candidate(w)
        local workspace = read(w, "workspace")
        local title = read(w, "title")
        return read(w, "mapped") == true and read(w, "hidden") ~= true and workspace ~= nil
            and not read(workspace, "special") and read(w, "class") == NOTES_CLASS and type(title) == "string"
            and title_key(title) ~= "" and read(w, "pinned") ~= true and (read(w, "fullscreen") or 0) == 0
            and not read(w, "group")
    end
    -- The mapped windows on the peek workspace, in a fixed order.
    local function on_peek()
        local out = {}
        for _, w in ipairs(api.get_windows()) do
            if read(w, "mapped") == true and on_special(w) then out[#out + 1] = w end
        end
        table.sort(out, function(a, b) return (read(a, "stable_id") or 0) < (read(b, "stable_id") or 0) end)
        return out
    end
    -- The monitors showing the peek workspace.
    local function shown()
        local out = {}
        for _, monitor in ipairs(api.get_monitors()) do
            if read(read(monitor, "active_special_workspace"), "name") == SPECIAL then out[#out + 1] = monitor end
        end
        return out
    end
    local function monitor_named(name)
        if type(name) ~= "string" or name == "x" then return nil end
        -- By its exact name: hl.get_monitor would read a name like "l" or "1" as a direction or an index.
        for _, monitor in ipairs(api.get_monitors()) do
            if read(monitor, "name") == name then return monitor end
        end
    end

    -- Hides the peek workspace wherever it is shown. Hyprland then focuses that monitor's last window (or the
    -- one under the pointer). Another special workspace, a scratchpad, stays as it is. Hyprland 0.57 hides on an
    -- EXPLICIT nil only: a table (or no argument) is a config error it shows the user, which pcall does not catch.
    local function conceal()
        for _, monitor in ipairs(shown()) do
            pcall(function() monitor:set_special_workspace(nil) end)
        end
    end
    -- Shows it on the focused monitor: the toggle Hyprland's own example config binds to Super+S, or, should
    -- that not take, the monitor's set_special_workspace, which takes the bare name ("x" means special:x).
    local function reveal(monitor)
        if #shown() > 0 then return true end
        send(function() return api.dsp.workspace.toggle_special(SPECIAL_NAME) end)
        if #shown() > 0 then return true end
        pcall(function() monitor:set_special_workspace(SPECIAL_NAME) end)
        return #shown() > 0
    end

    -- A workspace a note goes to: its home by id or name (Hyprland makes it when it is gone), or, without a
    -- usable home, the workspace shown on `monitor`. A positive id goes as a number and a named workspace by
    -- name: a workspace object or a negative id would be taken for a step from the active workspace.
    local function shown_destination(monitor)
        local active = read(monitor, "active_workspace")
        local id, name = read(active, "id"), read(active, "name")
        if integer(id, 1, math.maxinteger) then return id end
        if type(name) == "string" and name ~= "" and not read(active, "special") then return "name:" .. name end
    end
    local function home_destination(record)
        local home = record and record.home or "x"
        local id, name = home:match("^w(%d+)$"), home:match("^n(.+)$")
        if id then return tonumber(id) end
        if name then return "name:" .. name end
    end

    -- A floating window brought to a rectangle: the resize first (it keeps the centre), then the move.
    local function apply_rect(address, w, rect)
        local now = rectangle_of(w)
        if now and near(now, rect) then return end
        if rect.width > 0 and rect.height > 0 then
            act("resize", {x = rect.width, y = rect.height, relative = false}, address)
            act("move", {x = rect.x, y = rect.y, relative = false}, address)
        end
    end

    -- Every peek tag off every window that is not on the peek workspace.
    local function strip_stale()
        for _, w in ipairs(api.get_windows()) do
            if read(w, "mapped") == true and not on_special(w) then
                local _, tags = records(w)
                for _, tag in ipairs(tags) do act("tag", {tag = "-" .. tag}, w.address) end
            end
        end
    end

    -- Everything on the peek workspace goes home (focus: and the window focused before the peek gets the
    -- focus back). Tagged notes return to their home workspace and screen: a note nobody moved or resized gets
    -- its exact rectangle back; one the user moved or resized keeps its new place on the screen, put onto its
    -- home screen. Untagged windows (a note made during the peek, a dialog) go to the workspace shown on the
    -- screen the peek was on. A window that will not move keeps its tag, and the answer is false.
    local function put_back(with_focus)
        local peek = self.peek
        local entries = {}
        for _, w in ipairs(on_peek()) do
            local record = records(w)
            entries[#entries + 1] = {window = w, address = w.address, record = record, now = rectangle_of(w),
                floating = read(w, "floating") == true}
        end
        -- The screen the peek is on: the one it was started on, else (after a reload) the one that holds the
        -- workspace, else the one its first window reports.
        local on = peek and peek.monitor
        if not on and entries[1] then
            on = read(read(read(entries[1].window, "workspace"), "monitor"), "name")
                or read(read(entries[1].window, "monitor"), "name")
        end
        local peek_monitor = monitor_named(on) or api.get_active_monitor()
        for _, entry in ipairs(entries) do entry.from = peek_monitor end
        conceal()
        local failed = 0
        for _, entry in ipairs(entries) do
            local w, record = entry.window, entry.record
            local destination = home_destination(record) or shown_destination(peek_monitor)
            if destination == nil then
                failed = failed + 1
            else
                act("move", {workspace = destination, follow = false}, entry.address)
                if on_special(w) then
                    failed = failed + 1
                elseif record and entry.floating and entry.now then
                    local home = read(w, "monitor")
                    local old = monitor_named(record.monitor)
                    local tag_rect = {x = record.x, y = record.y, width = record.width, height = record.height}
                    local moved = true
                    if old and entry.from and tag_rect.width > 0 then
                        moved = not near(entry.now, place(tag_rect, old, entry.from))
                    end
                    local rect
                    if not moved then
                        -- Nobody touched it: where it was, to the pixel, on its own screen.
                        rect = place(tag_rect, old, home)
                    else
                        rect = place(entry.now, entry.from, home)
                    end
                    apply_rect(entry.address, w, rect)
                end
            end
        end
        strip_stale()
        self.peek = nil
        local previous_window = with_focus and peek and peek.previous and lookup(peek.previous)
        if previous_window then
            local workspace = read(previous_window, "workspace")
            local visible = workspace ~= nil and not read(workspace, "special")
                and read(read(read(previous_window, "monitor"), "active_workspace"), "id") == read(workspace, "id")
            if visible then focus(peek.previous.address) end
        end
        if failed > 0 then return false, "refused" end
        return true
    end

    local function show()
        if #shown() > 0 or #on_peek() > 0 then return false, "peeking" end
        local monitor = api.get_active_monitor()
        local monitor_name = read(monitor, "name")
        if not monitor or type(monitor_name) ~= "string" then return false, "none" end
        local active = api.get_active_window()
        local active_id = identity(active)
        local notes = {}
        for _, w in ipairs(api.get_windows()) do
            if candidate(w) then notes[#notes + 1] = w end
        end
        if #notes == 0 then
            -- Nothing to peek at: what Super+N does, so the key never silently does nothing.
            if send(function() return api.dsp.global(DOCK_NOTES) end) then return true end
            return false, "refused"
        end
        -- The focused note last: a silent move of the focused window makes Hyprland focus whatever is under
        -- the pointer, on any screen, so the peek is shown before it goes (its windows are then what is there).
        local focused_address = active_id and active_id.address
        table.sort(notes, function(a, b)
            local af, bf = a.address == focused_address, b.address == focused_address
            if af ~= bf then return bf end
            return (read(a, "stable_id") or 0) < (read(b, "stable_id") or 0)
        end)
        self.peek = {monitor = monitor_name, previous = active_id}
        local moved, revealed = 0, false
        local function put_on_peek(w)
            local address = w.address
            local rect = rectangle_of(w)
            local from = read(w, "monitor")
            local from_name = read(from, "name")
            local record = rect and {home = home_of(w.workspace), monitor = safe(from_name, 32) and from_name or "x",
                x = rect.x, y = rect.y, width = rect.width, height = rect.height}
            local tag = record and M.encode(record)
            if not tag then return end
            local _, old = records(w)
            for _, stale in ipairs(old) do act("tag", {tag = "-" .. stale}, address) end
            -- The record first: a note must never wait on the peek workspace without one.
            if not act("tag", {tag = "+" .. tag}, address) or not tagged(w, tag) then
                act("tag", {tag = "-" .. tag}, address)
                return
            end
            act("move", {workspace = SPECIAL, follow = false}, address)
            if not on_special(w) then -- whether it moved, the window says
                act("tag", {tag = "-" .. tag}, address)
                return
            end
            moved = moved + 1
            if read(w, "floating") == true then
                -- Hyprland moves it by the screens' offset and clamps it; the rule here is its own.
                apply_rect(address, w, place(rect, from, monitor))
            end
        end
        for index, w in ipairs(notes) do
            if index == #notes and w.address == focused_address and moved > 0 and not revealed then
                revealed = reveal(monitor)
                if not revealed then break end
            end
            put_on_peek(w)
        end
        if moved == 0 then
            self.peek = nil
            return false, "refused"
        end
        if not revealed then revealed = reveal(monitor) end
        if not revealed then
            put_back(false)
            return false, "refused"
        end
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

    -- One turn of the event loop after the peek workspace stopped being shown (the user clicked a regular window,
    -- toggled another special workspace, closed the last note): whatever still waits there goes home, and no
    -- focus is taken. While it is shown, or nothing waits, nothing is done.
    local function settle()
        self.timer = nil
        guarded(function()
            if #shown() > 0 then return true end
            if #on_peek() > 0 then return put_back(false) end
            strip_stale()
            self.peek = nil
            return true
        end)
    end
    -- Not from inside the event: the code that emitted it goes on with its own idea of the screen after the
    -- callback returns. A fresh oneshot each time, so no timer is armed at rest.
    local function schedule()
        if self.stopped or self.busy or self.timer then return end
        self.timer = api.timer(settle, {timeout = 1, type = "oneshot"})
    end

    function self.show() return guarded(show) end
    function self.restore(restore_options)
        return guarded(put_back, not (type(restore_options) == "table" and restore_options.focus == false))
    end
    -- The bind: shows the notes, or, with a peek on (shown, or left hidden with windows on it), puts them back.
    function self.toggle()
        return guarded(function()
            if #shown() > 0 or #on_peek() > 0 then return put_back(true) end
            return show()
        end)
    end
    function self.is_peeking()
        if self.stopped then return false end
        local ok, yes = pcall(function() return #shown() > 0 or #on_peek() > 0 end)
        return ok and yes
    end
    function self.stop()
        self.stopped = true
        if self.timer then self.timer:set_enabled(false); self.timer = nil end
        for _, subscription in ipairs(self.subscriptions) do subscription:remove() end
        self.subscriptions = {}
    end

    -- The tags outlive a reload. A peek left shown is carried on by this instance (the key puts it back); one
    -- left hidden, or a stale tag, is for the safety net, on the next turn of the event loop.
    local untidy = false
    for _, w in ipairs(api.get_windows()) do
        local _, tags = records(w)
        if #tags > 0 or (read(w, "mapped") == true and on_special(w)) then untidy = true end
    end
    if #shown() > 0 then
        self.peek = {} -- no memory of what was focused before it, but the workspace's closing is heard
    elseif untidy then
        self.peek = {}
        schedule()
    end
    self.subscriptions[1] = api.on("workspace.special_active", function()
        if self.peek then schedule() end
    end)
    return self
end

return M
