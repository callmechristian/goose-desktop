-- Remembers each app's last floating size across closes and logins (Hyprland 0.56.2), and fits a
-- new window that is too big for the screen it opened on.
-- Loading has no effects. start() installs four listeners and one settle timer that is armed
-- only for half a second after a restore. No polling and no processes; nothing moves on load.
--
-- Identity is the window's initial_class: it survives an app renaming itself and tells the
-- Chromium PWAs apart (chrome-<id>-Default), which share one browser process.
--
-- 0.56.2's Lua window has no parent/transient/dialog/X11-type field (LuaWindow.cpp) and the
-- "modal" rule matcher is X11-only, so a dialog cannot be recognised directly. It is kept out by
-- what only a dialog does instead:
--   * it opens while another window of its app is open, so it is never restored (a second main
--     window would only stack exactly on the first) and the app's size is saved only by the
--     last window to close;
--   * nobody resizes it, and a window that never changed since it appeared has nothing to remember.
-- (window-stacking.lua recognises dialogs by the same sibling rule to keep them above their parent.)
-- A Messenger conversation pop-out is mapped with the title "gaggle-popout:<kind>:<id>" (Messenger's popout.rs; Hyprland keeps it as
-- initial_title). It is not the app's window: it keeps its own size and position per conversation (tauri-plugin-window-state),
-- must not take the app's remembered size when it opens while the main window sits in the tray, must not leave its 400x700 as
-- the app's size when it closes last, and does not count as "another window of the app" for the main window.
-- A window that never had focus (X11 toasts, menus and other popups, silently launched helpers) is
-- neither restored nor remembered: a toast must not inherit the size of its app's main window.
-- Fullscreen, maximized, tiled, grouped and monitor-sized windows, anything under 200x120 and the
-- EXCLUDED classes are never restored or remembered either.
--
-- Too big for the screen: Wayland does not tell a client what the panels reserve, and it cannot know
-- which screen it lands on. Chromium asks for half the monitor's width and its height less 20 px, or
-- the size it saved on another screen, and Hyprland's float rule keeps the bottom edge above the dock
-- and pushes the rest off the top, tab strip included. So any new floating window larger than the
-- work area is fitted and centred, focused or not, second window or not. Not remembering it: an
-- untouched window has nothing to remember. Left alone are the EXCLUDED classes, a window exactly the
-- size of its monitor (a borderless game) and an X11 window that never had focus (it may be a popup).
local M = {}
local HEADER = "window-memory-v1\n"
local LIMIT = 131072        -- bytes; a full file is about 13 kB
local MAX_APPS = 200        -- the least recently used beyond this are dropped
local MAX_KEY = 128
local MAX_SIZE = 16384
local MIN_WIDTH, MIN_HEIGHT = 200, 120
local TOLERANCE = 2         -- px: Hyprland rounds boxes, and centring an odd remainder
local SETTLE_MS, SETTLE_TICKS = 50, 10

-- Windows that are never restored or remembered, matched on the lower-cased initial class.
local EXCLUDED = {
    -- Games and Wine/Proton windows own their surface; a borderless one fills the monitor (the
    -- motion rules in goose-motion.lua name Warframe the same way). The Steam client keeps its own
    -- geometry, and its toasts would inherit the main window's size whenever it is closed to the tray.
    "^steam_app_", "%.exe$", "^steam$", "^warframe",   -- the class fallback; games.lua's `game` tag is checked first
    -- GoOSe surfaces that fit themselves. org.quickshell is Quickshell's default app id, shared by
    -- every toplevel without a pragma AppId: Settings and the Backgrounds picker fit the screen
    -- at the interface scale, the agent's chat and prompt windows fit their content. Notes place
    -- themselves, many at once; the dictation review is a fixed dialog.
    "^org%.quickshell$", "^xhr1s%-dictation%-preview$", "^goose%-notes$",
    -- Single-purpose helper dialogs: their own process, so no parent of their class to exclude them.
    "^xdg%-desktop%-portal", "^org%.freedesktop%.impl%.portal%.", "polkit", "^pinentry",
    "^gcr%-prompter$", "^zenity$", "^kdialog$", "^yad$",
}

local function valid_key(key)
    return type(key) == "string" and #key >= 1 and #key <= MAX_KEY and not key:find("[\0-\31\127]")
end
local function valid_size(n)
    return type(n) == "number" and n % 1 == 0 and n >= 1 and n <= MAX_SIZE
end
-- A class may hold spaces, percent signs or non-ASCII bytes; the file keeps to one ASCII line per app.
local function escape(key)
    return (key:gsub("[^A-Za-z0-9_.%-]", function(c) return string.format("%%%02X", c:byte()) end))
end
local function unescape(text)
    return (text:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

function M.decode(text)
    if type(text) ~= "string" or #text > LIMIT or text:sub(1, #HEADER) ~= HEADER then
        return nil, "Invalid window memory header or size; state was not overwritten."
    end
    local body = text:sub(#HEADER + 1)
    if body ~= "" and body:sub(-1) ~= "\n" then return nil, "Incomplete window memory state." end
    local entries, seen = {}, {}
    for line in body:gmatch("([^\n]*)\n") do
        local name, width, height = line:match("^([A-Za-z0-9_.%%%-]+)\t(%d+)\t(%d+)$")
        local key, w, h = name and unescape(name), tonumber(width), tonumber(height)
        if not valid_key(key) or escape(key) ~= name or seen[key] or #entries >= MAX_APPS
            or not valid_size(w) or tostring(w) ~= width or not valid_size(h) or tostring(h) ~= height then
            return nil, "Invalid, duplicate or surplus window memory entry; state was not overwritten."
        end
        seen[key] = true
        entries[#entries + 1] = {class = key, width = w, height = h}
    end
    return entries
end

-- Entries run from the least to the most recently used app.
function M.encode(entries)
    assert(#entries <= MAX_APPS, "Too many window memory entries")
    local lines, seen = {HEADER}, {}
    for _, entry in ipairs(entries) do
        assert(valid_key(entry.class) and not seen[entry.class]
            and valid_size(entry.width) and valid_size(entry.height), "Invalid window memory entry")
        seen[entry.class] = true
        lines[#lines + 1] = string.format("%s\t%d\t%d\n", escape(entry.class), entry.width, entry.height)
    end
    return table.concat(lines)
end

function M.read_state(path)
    local file, err, code = io.open(path, "r")
    if not file then
        if code == 2 then return {} end -- First run; the installer creates the 0700 parent directory.
        return nil, err
    end
    local text = file:read(LIMIT + 1)
    file:close()
    return M.decode(text)
end

function M.write_state(path, entries)
    -- Never execute saved text; only the bounded, validated tab-separated format is accepted.
    local temporary = path .. ".tmp"
    local file, err = io.open(temporary, "w")
    if not file then return nil, err end
    local ok, write_error = file:write(M.encode(entries))
    local closed, close_error = file:close()
    if not ok or not closed then os.remove(temporary); return nil, write_error or close_error end
    local renamed, rename_error = os.rename(temporary, path)
    if not renamed then os.remove(temporary) end
    return renamed, rename_error
end

-- The app a window belongs to, or nil for windows that must not be remembered or restored.
function M.is_popout(w)
    local title = w and w.initial_title
    return type(title) == "string" and title:find("^gaggle%-popout:") ~= nil
end

function M.app_key(w)
    if M.is_popout(w) then return nil end
    local class = w.initial_class
    if not valid_key(class) then return nil end
    -- games.lua's dynamic tag (`game*`); rules run in mapWindow before window.open, so it is there at once.
    for _, tag in ipairs(type(w.tags) == "table" and w.tags or {}) do
        if tag == "game" or tag == "game*" then return nil end
    end
    local lower = class:lower()
    for _, pattern in ipairs(EXCLUDED) do
        if lower:find(pattern) then return nil end
    end
    return class
end

-- Logical size of a monitor: transform swaps the axes, scale shrinks them.
function M.logical_size(monitor)
    if not monitor or not monitor.scale or monitor.scale <= 0 then return nil end
    local width, height = monitor.width, monitor.height
    if (monitor.transform or 0) % 2 == 1 then width, height = height, width end
    return math.floor(width / monitor.scale), math.floor(height / monitor.scale)
end

-- What the float rule centres in: the monitor less panel reservations less the screen-edge gap
-- (the same gap window-zones leaves).
function M.work_area(monitor)
    local width, height = M.logical_size(monitor)
    if not width then return nil end
    local r = type(monitor.reserved) == "table" and monitor.reserved or {}
    local left, top, right, bottom = r.left or 0, r.top or 0, r.right or 0, r.bottom or 0
    local gap = (rawget(_G, "goose_ui") or {}).gaps_out or 14
    local w, h = width - left - right - 2 * gap, height - top - bottom - 2 * gap
    if w < 1 or h < 1 then return nil end
    return {x = monitor.x + left + gap, y = monitor.y + top + gap, width = w, height = h}
end

-- Never beyond the work area, whatever the minimum: a tiny screen wins over a sane size.
function M.fit(area, width, height)
    return math.min(math.max(width, MIN_WIDTH), area.width), math.min(math.max(height, MIN_HEIGHT), area.height)
end

local function centered(area, width, height)
    return {x = area.x + math.floor((area.width - width) / 2), y = area.y + math.floor((area.height - height) / 2),
        width = width, height = height}
end
local function geometry(w)
    local at, size = w.at, w.size
    if not at or not size then return nil end
    return {x = at.x, y = at.y, width = size.x, height = size.y}
end
local function same(a, b)
    if not a or not b then return false end
    for _, field in ipairs({"x", "y", "width", "height"}) do
        if math.abs(a[field] - b[field]) > TOLERANCE then return false end
    end
    return true
end
-- Larger than the work area, and not one of the windows that may be: see the top of this file.
local function overflows(w, g, area)
    if g.width <= area.width and g.height <= area.height then return false end
    if w.xwayland and not w.active then return false end
    local full_width, full_height = M.logical_size(w.monitor)
    return not (math.abs(g.width - full_width) <= TOLERANCE and math.abs(g.height - full_height) <= TOLERANCE)
end
local function same_size(a, b)
    return a and b and math.abs(a.width - b.width) <= TOLERANCE and math.abs(a.height - b.height) <= TOLERANCE
end
local function identity(w)
    return {address = w.address, id = w.stable_id, pid = w.pid, class = w.initial_class}
end
local function matches(w, id)
    return w and w.mapped and w.monitor and w.workspace and w.stable_id == id.id
        and w.address == id.address and w.pid == id.pid and w.initial_class == id.class
end

-- Ordinary floating window: the only kind whose size is the user's to keep. Only the internal
-- fullscreen state counts: the PWA rule's fullscreen_state "0 2" gives the client state 2 on a
-- window that is still an ordinary floating one.
local function ordinary(w)
    return w.mapped and w.floating and w.fullscreen == 0 and not w.group and w.monitor and w.workspace
end
-- Worth keeping: not a popup or an animation frame, and not a borderless fullscreen in disguise.
local function keepable(w, width, height)
    if width < MIN_WIDTH or height < MIN_HEIGHT or width > MAX_SIZE or height > MAX_SIZE then return false end
    local full_width, full_height = M.logical_size(w.monitor)
    return not (full_width and width >= full_width - TOLERANCE and height >= full_height - TOLERANCE)
end

-- The agent sidebar (goose-agent/ui/workspace-layout.lua, global goose_agent_workspace, loaded on
-- demand) squeezes floating windows while it is open. A window still at its squeezed rectangle
-- keeps its real size in entry.before; remembering the squeezed one would shrink it on every cycle.
local function finite(n) return type(n) == "number" and n == n and n > -math.huge and n < math.huge end
local function rectangle(array)
    if type(array) == "table" and finite(array[1]) and finite(array[2]) and finite(array[3]) and finite(array[4]) then
        return {x = array[1], y = array[2], width = array[3], height = array[4]}
    end
end
local function natural_size(w, g)
    local layout = rawget(_G, "goose_agent_workspace")
    local entries = type(layout) == "table" and layout.entries
    local entry = type(entries) == "table" and entries[w.stable_id]
    local before = type(entry) == "table" and rectangle(entry.before)
    local after = type(entry) == "table" and rectangle(entry.after)
    if before and after and same(g, after) then return before.width, before.height end
    return g.width, g.height
end

function M.start(options)
    assert(type(options.state_path) == "string", "A private window memory state path is required")
    local api = options.hl or hl
    local read = options.read or M.read_state
    local write = options.write or M.write_state
    local previous = options.previous
    if previous and previous.stop and not previous.stopped then previous:stop() end
    local entries, err = read(options.state_path)
    local self = {entries = entries or {}, error = err, pending = {}, subscriptions = {}, stopped = false,
        -- How each open window looked once it appeared, and whether it ever had focus; kept over
        -- a reload so that untouched windows are not mistaken for resized ones.
        born = previous and type(previous.born) == "table" and previous.born or {}}
    -- A state file that cannot be read is left exactly as it is; memory then lasts the session.
    local writable = entries ~= nil

    function self:save()
        if not writable then return end
        local ok, failure = write(options.state_path, self.entries)
        self.error = not ok and (failure or "Unable to save window memory") or nil
    end

    local function index_of(key)
        for i, entry in ipairs(self.entries) do
            if entry.class == key then return i end
        end
    end
    local function touch(key)
        local i = index_of(key)
        if i and i < #self.entries then table.insert(self.entries, table.remove(self.entries, i)) end
    end
    -- True when the memory changed. Callers save, so a batch writes once.
    local function remember(key, width, height)
        local i = index_of(key)
        local entry = i and self.entries[i]
        if entry and entry.width == width and entry.height == height and i == #self.entries then return false end
        if i then table.remove(self.entries, i) end
        self.entries[#self.entries + 1] = {class = key, width = width, height = height}
        while #self.entries > MAX_APPS do table.remove(self.entries, 1) end
        return true
    end

    -- Other mapped windows of the same app.
    local function others(w, key)
        local count = 0
        for _, other in ipairs(api.get_windows({mapped = true})) do
            if other.stable_id ~= w.stable_id and other.initial_class == key and not M.is_popout(other) then
                count = count + 1
            end
        end
        return count
    end
    local function dispatch(name, values, w)
        values.window = w
        local result = api.dispatch(api.dsp.window[name](values))
        return result ~= false and not (type(result) == "table" and result.ok == false)
    end
    local function place(w, rect)
        return dispatch("resize", {x = rect.width, y = rect.height, relative = false}, w)
            and dispatch("move", {x = rect.x, y = rect.y, relative = false}, w)
    end
    local function resolve(id)
        local w = api.get_window("address:" .. id.address)
        return matches(w, id) and w or nil
    end
    local function disarm_when_idle()
        if not next(self.pending) then self.timer:set_enabled(false) end
    end

    -- Bounded, single-window correction after a restore, like window-zones: only the window we
    -- placed, only while nothing but us has changed it. The first foreign change (the user, a
    -- client enforcing its minimum size, another module) ends it, so nobody is ever fought.
    -- What can still legitimately move under us is the work area: a panel reserving its edge a
    -- moment after the window opened. Then it is placed again for the new area.
    local function settle()
        for id, pending in pairs(self.pending) do
            local w = resolve(pending.identity)
            local g = w and ordinary(w) and w.monitor.name == pending.monitor
                and w.workspace.id == pending.workspace and geometry(w)
            if not g or not same(g, pending.actual) then
                self.pending[id] = nil
            else
                local area = M.work_area(w.monitor)
                if area then
                    local rect = centered(area, M.fit(area, pending.width, pending.height))
                    if not same(rect, pending.requested) and place(w, rect) then
                        pending.requested, pending.actual = rect, geometry(w) or rect
                        local born = self.born[id]
                        self.born[id] = {width = pending.actual.width, height = pending.actual.height,
                            focused = born ~= nil and born.focused}
                    end
                end
                pending.ticks = pending.ticks - 1
                if pending.ticks <= 0 then self.pending[id] = nil end
            end
        end
        disarm_when_idle()
    end
    self.timer = api.timer(settle, {timeout = SETTLE_MS, type = "repeat"})
    self.timer:set_enabled(false)

    function self:opened(w)
        if self.stopped then return end
        local id = w and w.stable_id
        local key = id and M.app_key(w)
        if not key then return end
        self.pending[id] = nil
        local g = geometry(w)
        if not g then return end
        local focused = w.active == true
        self.born[id] = {width = g.width, height = g.height, focused = focused}
        -- A hidden window has no real size yet.
        if not ordinary(w) or w.hidden then return end
        local area = M.work_area(w.monitor)
        if not area then return end
        local width, height
        local i = index_of(key)
        -- A second window of an app would sit on the first, so only the first takes the remembered size.
        if i and focused and others(w, key) == 0 then
            width, height = self.entries[i].width, self.entries[i].height
            touch(key)
        elseif overflows(w, g, area) then
            width, height = g.width, g.height
        else
            return
        end
        local rect = centered(area, M.fit(area, width, height))
        if same(rect, g) or not place(w, rect) then return end
        local actual = geometry(w) or rect
        self.born[id] = {width = actual.width, height = actual.height, focused = focused}
        self.pending[id] = {identity = identity(w), monitor = w.monitor.name, workspace = w.workspace.id,
            width = width, height = height, requested = rect, actual = actual, ticks = SETTLE_TICKS}
        self.timer:set_enabled(true)
    end

    function self:activated(w)
        local record = not self.stopped and w and w.stable_id and self.born[w.stable_id]
        if record and w.active then record.focused = true end
    end

    -- The size a closing window leaves behind, if it is the user's to keep.
    local function consider(w, key)
        if not ordinary(w) then return false end
        local g = geometry(w)
        if not g then return false end
        local width, height = natural_size(w, g)
        width, height = math.floor(width + 0.5), math.floor(height + 0.5)
        if not keepable(w, width, height) then return false end
        -- A window this module never saw open (it predates a first load) is the user's own.
        local born = self.born[w.stable_id]
        if born and (not born.focused or same_size(born, {width = width, height = height})) then return false end
        return remember(key, width, height)
    end

    function self:closed(w)
        if self.stopped then return end
        local id = w and w.stable_id
        if not id then return end
        self.pending[id] = nil
        disarm_when_idle()
        local key = M.app_key(w)
        -- Only the last window of an app to close speaks for it: a dialog closing under its
        -- parent must not overwrite the main window's size.
        if key and others(w, key) == 0 and consider(w, key) then self:save() end
        self.born[id] = nil
    end

    -- hyprland.shutdown only comes with the exit dispatcher; a logout or shutdown through systemd
    -- sends SIGTERM and the apps close first, so they are recorded as they close. For the exit
    -- dispatcher, record the windows still open: per app the most recently focused window,
    -- least recently focused app first.
    function self:snapshot()
        if self.stopped then return end
        local best = {}
        for _, w in ipairs(api.get_windows({mapped = true})) do
            local key = M.app_key(w)
            if key and ordinary(w) then
                local history = w.focus_history_id or 0
                local rank = history >= 0 and history or math.huge
                if not best[key] or rank < best[key].rank then best[key] = {window = w, key = key, rank = rank} end
            end
        end
        local list = {}
        for _, candidate in pairs(best) do list[#list + 1] = candidate end
        table.sort(list, function(a, b)
            if a.rank ~= b.rank then return a.rank > b.rank end
            return a.key < b.key
        end)
        local before = M.encode(self.entries)
        for _, candidate in ipairs(list) do consider(candidate.window, candidate.key) end
        -- Re-filing apps in the same order leaves the file as it was; write only a real difference.
        if M.encode(self.entries) ~= before then self:save() end
    end

    function self:stop()
        self.stopped = true
        self.timer:set_enabled(false)
        self.pending = {}
        for _, subscription in ipairs(self.subscriptions) do subscription:remove() end
        self.subscriptions = {}
    end

    local function on(event, callback) self.subscriptions[#self.subscriptions + 1] = api.on(event, callback) end
    on("window.open", function(w) self:opened(w) end)
    on("window.close", function(w) self:closed(w) end)
    on("window.active", function(w) self:activated(w) end)
    on("hyprland.shutdown", function() self:snapshot() end)
    return self
end

return M
