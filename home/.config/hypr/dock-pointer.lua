-- The Lua API has no pointer-motion signal. A cheap native timer samples only
-- while a maximized/fullscreen ordinary app (or a game whose mouse Super+Escape
-- released) needs edge cues; no processes, broad input overlays, or polling
-- when normal windows/games are foreground.
local M = {}
-- games.lua tags games `game` (listed as `game*`, a dynamic tag); the Proton class is the fallback.
local function is_game(w)
    for _, tag in ipairs(type(w.tags) == "table" and w.tags or {}) do
        if tag == "game" or tag == "game*" then return true end
    end
    return (w.class or ""):match("^steam_app_%d+$") ~= nil
end
function M.start()
    local self = {subscriptions = {}, last = "", stopped = false}
    local function emit(x, y)
        local value = tostring(math.floor(x)) .. "," .. tostring(math.floor(y))
        if value ~= self.last then
            self.last = value
            hl.dispatch(hl.dsp.event("goose-panel-pointer:" .. value))
        end
    end
    local function released(window)
        local escape = rawget(_G, "desktop_mouse_escape")
        if type(escape) ~= "table" or type(escape.status) ~= "function" then return false end
        local ok, status = pcall(escape.status, window.address)
        return ok and status == "RELEASED"
    end
    local function eligible(monitor)
        if not monitor then return false end
        local ws = monitor.active_special_workspace or monitor.active_workspace
        if not ws then return false end
        local foreground, rank = nil, math.huge
        for _, w in ipairs(hl.get_windows({workspace = ws})) do
            if w.mapped and not w.hidden and w.focus_history_id >= 0 and w.focus_history_id < rank then
                foreground, rank = w, w.focus_history_id
            end
        end
        return foreground and foreground.fullscreen > 0
            and (not is_game(foreground) or released(foreground))
    end
    local function sample()
        local p = hl.get_cursor_pos()
        local m = p and hl.get_monitor_at(p.x, p.y)
        local size = m and m.size
        if m and size and eligible(m) and p.y >= m.y + size.height - 64 then emit(p.x, p.y)
        else emit(-100000, -100000) end
    end
    local function update()
        if self.stopped then return end
        local enabled = false
        for _, m in ipairs(hl.get_monitors()) do if eligible(m) then enabled = true; break end end
        self.timer:set_enabled(enabled)
        if enabled then sample() else emit(-100000, -100000) end
    end
    -- Each tick checks again: a click that gives a released game its mouse back raises no event here.
    self.timer = hl.timer(update, {timeout = 80, type = "repeat"})
    self.timer:set_enabled(false)
    for _, event in ipairs({"window.active", "window.fullscreen", "window.close", "workspace.active", "workspace.special_active", "monitor.removed", "monitor.layout_changed"}) do
        self.subscriptions[#self.subscriptions + 1] = hl.on(event, update)
    end
    -- mouse-escape.lua, once Super+Escape released a game's mouse.
    function self:refresh() update() end
    function self:stop()
        self.stopped = true; self.timer:set_enabled(false)
        for _, sub in ipairs(self.subscriptions) do sub:remove() end
    end
    update()
    return self
end
return M
