-- Targeted placement and reversible maximize. Loading never moves a window.
-- Hyprland 0.56: float uses enable/disable; set/unset silently mean toggle!
local M = {}
local fractions = {
    left = {0, 0, 0.5, 1}, right = {0.5, 0, 0.5, 1},
    top = {0, 0, 1, 0.5}, bottom = {0, 0.5, 1, 0.5},
    top_left = {0, 0, 0.5, 0.5}, top_right = {0.5, 0, 0.5, 0.5},
    bottom_left = {0, 0.5, 0.5, 0.5}, bottom_right = {0.5, 0.5, 0.5, 0.5},
    center = {0.1, 0.1, 0.8, 0.8},
}

function M.rect(monitor, zone)
    local f = fractions[zone]
    if not f or not monitor or not monitor.scale or monitor.scale <= 0 then return nil end
    local width, height = monitor.width, monitor.height
    if (monitor.transform or 0) % 2 == 1 then width, height = height, width end
    width, height = math.floor(width / monitor.scale), math.floor(height / monitor.scale)
    local r = monitor.reserved or {}
    local left, top, right, bottom = r.left or 0, r.top or 0, r.right or 0, r.bottom or 0
    local area_width, area_height = width - left - right, height - top - bottom
    local x0, y0 = math.floor(area_width * f[1]), math.floor(area_height * f[2])
    local x1, y1 = math.floor(area_width * (f[1] + f[3])), math.floor(area_height * (f[2] + f[4]))
    -- Same spacing as tiling: gap at screen edges, gap/2 per side between windows.
    local ui = rawget(_G, "goose_ui") or {}
    local edge, inner = ui.gaps_out or 14, ui.gaps_in or 7
    local il, it = f[1] == 0 and edge or inner, f[2] == 0 and edge or inner
    local ir, ib = f[1] + f[3] == 1 and edge or inner, f[2] + f[4] == 1 and edge or inner
    local w, h = x1 - x0 - il - ir, y1 - y0 - it - ib
    if w < 100 or h < 80 then return nil end
    return {x = monitor.x + left + x0 + il, y = monitor.y + top + y0 + it, width = w, height = h}
end

local function geometry(w)
    local at, size = w.at, w.size
    return {x = at.x, y = at.y, width = size.x, height = size.y}
end
local function same(a, b, tolerance)
    if not a or not b then return false end
    for _, key in ipairs({"x", "y", "width", "height"}) do
        if math.abs(a[key] - b[key]) > (tolerance or 0) then return false end
    end
    return true
end
local function same_position(a, b)
    return a and b and math.abs(a.x - b.x) <= 2 and math.abs(a.y - b.y) <= 2
end
local function identity(w)
    return {address = w.address, id = w.stable_id, pid = w.pid, class = w.initial_class}
end
local function matches(w, id)
    return w and w.mapped and w.monitor and w.workspace and w.stable_id == id.id
        and w.address == id.address and w.pid == id.pid and w.initial_class == id.class
end

function M.start(options)
    options = options or {}
    local api, previous = options.hl or hl, options.previous
    local self = {states = previous and previous.states or {}, pending = {}, subscriptions = {}, stopped = false}
    if previous and previous.stop then previous.stop() end
    local function resolve(id)
        local w = api.get_window("address:" .. id.address)
        return matches(w, id) and w or nil
    end
    local function context(w, state)
        return w.monitor.name == state.monitor and w.workspace.id == state.workspace
    end
    local function dispatch(name, values, w)
        values.window = w
        local result = api.dispatch(api.dsp.window[name](values))
        -- 0.56.2 answers {ok = false, error = ...} for a dispatch it refused.
        return result ~= false and not (type(result) == "table" and (result.ok == false or result.success == false))
    end
    local function fullscreen(w, internal, client, handler)
        return dispatch("fullscreen_state", {internal = internal, client = client, action = "set",
            layout_aware = handler == "layout"}, w)
    end
    local function place(w, rect)
        if not w.floating and not dispatch("float", {action = "enable"}, w) then return false end
        if not dispatch("resize", {x = rect.width, y = rect.height, relative = false}, w) then return false end
        return dispatch("move", {x = rect.x, y = rect.y, relative = false}, w)
    end
    local function clean()
        for id, state in pairs(self.states) do
            if not resolve(state.identity) then self.states[id], self.pending[id] = nil, nil end
        end
        for id, pending in pairs(self.pending) do
            if not resolve(pending.state.identity) then self.pending[id] = nil end
        end
        if not next(self.pending) then self.timer:set_enabled(false) end
    end
    -- The first placement happens synchronously. Only the same captured window
    -- may receive bounded corrections while fullscreen/panel reservations settle.
    local function settle()
        for id, pending in pairs(self.pending) do
            local state = pending.state
            local w = resolve(state.identity)
            if not w or not context(w, state) or w.fullscreen ~= 0 or not w.floating
                or not same_position(geometry(w), pending.actual) then
                self.pending[id], self.states[id] = nil, nil
            else
                -- Client minimum-size/configure responses may change size after a
                -- dispatch. Keep the original restore snapshot; only a move or
                -- mode/context change cancels the settling operation.
                pending.actual, state.applied = geometry(w), geometry(w)
                local rect = M.rect(w.monitor, state.operation)
                if rect and not same(rect, pending.requested) then
                    place(w, rect)
                    pending.requested, pending.actual = rect, geometry(w)
                    state.applied = pending.actual
                end
                pending.ticks = pending.ticks - 1
                if pending.ticks <= 0 then self.pending[id] = nil end
            end
        end
        if not next(self.pending) then self.timer:set_enabled(false) end
    end
    self.timer = api.timer(settle, {timeout = 50, type = "repeat"})
    self.timer:set_enabled(false)
    local function schedule(state, w, requested)
        self.pending[state.identity.id] = {state = state, ticks = 16, requested = requested,
            actual = geometry(w)}
        self.timer:set_timeout(50)
        self.timer:set_enabled(true)
    end
    local function restore(w, state)
        self.pending[state.identity.id] = nil
        if not fullscreen(w, 0, 0, state.handler) then return false end
        if not place(w, state.original) then return false end
        if not state.floating then dispatch("float", {action = "disable"}, w) end
        if state.fullscreen ~= 0 or state.client ~= 0 then
            fullscreen(w, state.fullscreen, state.client, state.handler)
        end
        self.states[state.identity.id] = nil
        return true
    end
    local function apply(operation, target)
        if self.stopped then return false end
        local w = target or api.get_active_window()
        if not w or not w.mapped or not w.monitor or not w.workspace then return false end
        local id = identity(w)
        w = resolve(id) -- Never let a dead reference fall back to the active window.
        if not w then return false end
        if operation ~= "maximize" and not M.rect(w.monitor, operation) then return false end
        clean()
        local state = self.states[id.id]
        if state and (not matches(w, state.identity) or not context(w, state)
            or w.fullscreen ~= (state.operation == "maximize" and 1 or 0)
            or w.fullscreen_client ~= (state.operation == "maximize" and 1 or 0)
            or (state.operation ~= "maximize" and (not w.floating or not same_position(geometry(w), state.applied)
                or (not self.pending[id.id] and not same(geometry(w), state.applied, 2))))) then
            self.states[id.id], self.pending[id.id], state = nil, nil, nil
        end
        if state and state.operation == operation then return restore(w, state) end
        -- A maximize made by an application/native binding has its own native
        -- restore geometry. Super+M should unmaximize it on the first press.
        if not state and operation == "maximize" and w.fullscreen == 1 then
            return fullscreen(w, 0, 0, w.fullscreen_handler)
        end
        if not state then
            state = {identity = id, monitor = w.monitor.name, workspace = w.workspace.id,
                floating = w.floating, fullscreen = w.fullscreen, client = w.fullscreen_client,
                handler = w.fullscreen_handler}
            if not fullscreen(w, 0, 0, state.handler) then return false end
            state.original = geometry(w) -- Native restored geometry, even if initially fullscreen.
            self.states[id.id] = state
        else
            self.pending[id.id] = nil
            if not fullscreen(w, 0, 0, state.handler) then return false end
        end
        state.operation = operation
        if operation == "maximize" then
            -- Native maximize preserves client semantics and tracks usable area.
            if not fullscreen(w, 1, 1, "default") then return false end
            state.applied = geometry(w)
        else
            local rect = M.rect(w.monitor, operation)
            if not place(w, rect) then return false end
            state.applied = geometry(w)
            schedule(state, w, rect)
        end
        return true
    end
    function self.snap(zone, target) return apply(zone, target) end
    function self.maximize(target) return apply("maximize", target) end
    function self.stop()
        self.stopped = true
        self.timer:set_enabled(false)
        self.pending = {}
        for _, subscription in ipairs(self.subscriptions) do subscription:remove() end
        self.subscriptions = {}
    end
    self.subscriptions[1] = api.on("window.close", clean)
    clean()
    return self
end
return M
