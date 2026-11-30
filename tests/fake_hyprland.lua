-- A scripted Hyprland 0.56.2 for the workspace swap tests: no compositor is contacted.
-- It models only what desktop-workspaces relies on, the way the compositor's source does it:
--   * rules belong to a workspace by NUMBER (CWorkspace::matchesStaticSelector) and are merged left
--     to right (CWorkspaceRuleManager::getWorkspaceRuleFor); hl.workspace_rule updates the enabled
--     rule of the same selector (replaceOrAdd, mergeLeft) and schedules a refresh;
--   * that refresh (CPropRefresher -> ensurePersistentWorkspacesPresent) creates missing persistent
--     workspaces, MOVES persistent ones to the monitor their rule names, and withdraws persistence
--     that no rule asks for;
--   * hl.dsp.workspace.change_id (CWorkspace::changeID) refuses a taken id, keeps windows, layout,
--     monitor and focus where they are, and renames only a workspace that was never renamed;
--   * a workspace nobody holds (no windows, not persistent, not shown) is destroyed.
-- A workspace's `tag` says what is on it, so tests can follow content across renumbering.
local Fake = {}
Fake.__index = Fake

local function merge(rule, spec)
    if spec.monitor and spec.monitor ~= "" then rule.monitor = spec.monitor end
    if spec.persistent ~= nil then rule.persistent = spec.persistent end
    if spec.default_name ~= nil then rule.default_name = spec.default_name end
end

function Fake.new(monitor_names)
    local self = setmetatable({monitors = {}, workspaces = {}, rules = {}, handlers = {}, timers = {}, log = {},
        moves = {}, scheduled = false, refused = {}}, Fake)
    for _, name in ipairs(monitor_names) do
        self.monitors[#self.monitors + 1] = {name = name, is_mirror = false}
    end
    self.focused = self.monitors[1]
    self:install()
    return self
end

function Fake:monitor(name)
    for _, monitor in ipairs(self.monitors) do if monitor.name == name then return monitor end end
    return nil
end

function Fake:find(id)
    for _, ws in ipairs(self.workspaces) do if ws.id == id then return ws end end
    return nil
end

function Fake:post(event, data) self.log[#self.log + 1] = event .. " " .. data end

function Fake:emit(event, ...)
    for _, handler in ipairs(self.handlers[event] or {}) do handler(...) end
end

-- What a workspace created now would be like (CWorkspace::init reads the rules for its number).
function Fake:rule_for(id)
    local merged = {}
    for _, rule in ipairs(self.rules) do
        if rule.enabled and tonumber(rule.workspace) == id then merge(merged, rule) end
    end
    return merged
end

function Fake:open(id, monitor_name, windows, tag, shown)
    assert(not self:find(id), "workspace " .. id .. " already open")
    local monitor = assert(self:monitor(monitor_name), monitor_name)
    local rule = self:rule_for(id)
    local ws = {id = id, special = false, monitor = monitor, windows = windows or 0, tag = tag,
        name = rule.default_name or tostring(id), renamed = false, persistent = rule.persistent == true}
    self.workspaces[#self.workspaces + 1] = ws
    if shown or not monitor.active_workspace then monitor.active_workspace = ws end
    self:post("createworkspacev2", id .. "," .. ws.name)
    self:emit("workspace.created", ws)
    return ws
end

function Fake:destroy(ws)
    for index, candidate in ipairs(self.workspaces) do
        if candidate == ws then table.remove(self.workspaces, index) break end
    end
    self:post("destroyworkspacev2", ws.id .. "," .. ws.name)
    self:emit("workspace.removed", ws)
end

-- The refresh Hyprland schedules after a rule change, a rename or a renumbering.
function Fake:refresh()
    self.scheduled = false
    local found = {}
    for _, rule in ipairs(self.rules) do
        local id = tonumber(rule.workspace)
        if rule.enabled and rule.persistent == true and id then
            -- A rule for a screen that is not there is skipped until it comes back.
            local monitor = rule.monitor and self:monitor(rule.monitor) or (not rule.monitor and self.focused or nil)
            if monitor then
                local ws = self:find(id) or self:open(id, monitor.name, 0)
                ws.persistent = true
                found[ws] = true
                if ws.monitor ~= monitor then
                    self.moves[#self.moves + 1] = {id = id, from = ws.monitor.name, to = monitor.name, tag = ws.tag}
                    if ws.monitor.active_workspace == ws then ws.monitor.active_workspace = nil end
                    ws.monitor = monitor
                    if not monitor.active_workspace then monitor.active_workspace = ws end
                    self:post("moveworkspacev2", id .. "," .. ws.name .. "," .. monitor.name)
                end
            end
        end
    end
    for _, ws in ipairs({table.unpack(self.workspaces)}) do
        if ws.persistent and not found[ws] then ws.persistent = false end
    end
    for _, ws in ipairs({table.unpack(self.workspaces)}) do
        if not ws.persistent and ws.windows == 0 and ws.monitor.active_workspace ~= ws then self:destroy(ws) end
    end
end

-- What runs after the code that scheduled it: the deferred refresh, then the 50 ms docking timers.
function Fake:flush()
    if self.scheduled then self:refresh() end
end

function Fake:tick()
    local timers = self.timers
    self.timers = {}
    for _, timer in ipairs(timers) do if timer.enabled then timer.callback() end end
    self:flush()
end

function Fake:refuse_change(id) self.refused[id] = true end

function Fake:summary()
    local rows = {}
    for _, ws in ipairs(self.workspaces) do
        rows[#rows + 1] = string.format("%d name=%s tag=%s monitor=%s windows=%d persistent=%s", ws.id, ws.name,
            tostring(ws.tag), ws.monitor.name, ws.windows, tostring(ws.persistent))
    end
    table.sort(rows)
    return table.concat(rows, "\n")
end

function Fake:install()
    local world = self
    local function workspace_of(selector)
        if type(selector) == "table" then return selector end
        local text = tostring(selector)
        if text:match("^%d+$") then return world:find(tonumber(text)) end
        local name = text:gsub("^name:", "")
        for _, ws in ipairs(world.workspaces) do if ws.name == name then return ws end end
        return nil
    end
    local api = {dsp = {workspace = {}}}
    function api.get_workspace(selector) return workspace_of(selector) end
    function api.get_workspaces() return {table.unpack(world.workspaces)} end
    function api.get_monitors() return {table.unpack(world.monitors)} end
    function api.get_active_monitor() return world.focused end
    function api.get_active_workspace() return world.focused and world.focused.active_workspace end
    function api.on(event, callback)
        world.handlers[event] = world.handlers[event] or {}
        table.insert(world.handlers[event], callback)
        return {remove = function() end}
    end
    function api.timer(callback, options)
        assert(options.type == "oneshot")
        local timer = {callback = callback, enabled = true}
        function timer:set_enabled(value) self.enabled = value end
        world.timers[#world.timers + 1] = timer
        return timer
    end
    function api.workspace_rule(spec)
        assert(type(spec) == "table" and spec.workspace ~= nil, "workspace is required")
        local selector = tostring(spec.workspace)
        local rule
        for _, candidate in ipairs(world.rules) do
            if candidate.enabled and candidate.workspace == selector then rule = candidate break end
        end
        if not rule then
            rule = {workspace = selector, enabled = true}
            world.rules[#world.rules + 1] = rule
        end
        merge(rule, spec)
        world.scheduled = true
        return {set_enabled = function(_, value) rule.enabled = value end, is_enabled = function() return rule.enabled end}
    end
    function api.exec_scheduled_prop_refresh_immediately()
        if world.scheduled then world:refresh() end
    end
    function api.dispatch(action)
        if type(action) ~= "function" then return nil end
        return action()
    end
    function api.dsp.workspace.change_id(spec)
        if type(spec) ~= "table" or spec.workspace == nil or type(spec.id) ~= "number" or spec.id <= 0 then return nil end
        return function()
            local ws = workspace_of(spec.workspace)
            if not ws or ws.id <= 0 then return {ok = false, error = "Bad workspace"} end
            if world.refused[ws.id] then return {ok = false, error = "Bad workspace"} end
            if world:find(spec.id) then return {ok = false, error = "ID is taken"} end
            local old = ws.id
            ws.id = spec.id
            if not ws.renamed then ws.name = tostring(spec.id) end
            world.scheduled = true
            world:post("changeworkspaceid", old .. "," .. ws.id)
            return {ok = true, pass_event = false}
        end
    end
    function api.dsp.workspace.rename(spec)
        return function()
            local ws = workspace_of(spec.workspace)
            if not ws then return {ok = false, error = "no such workspace"} end
            ws.name, ws.renamed, world.scheduled = spec.name or "", true, true
            world:post("renameworkspace", ws.id .. "," .. ws.name)
            return {ok = true, pass_event = false}
        end
    end
    _G.hl = api
end

-- As a script (`lua fake_hyprland.lua MONITOR...`) it stands in for `hyprctl repl`: it reads requests
-- ("<byte count>\n<Lua code>") on stdin and answers like Hyprland's evaluator does ("<byte count>\n<result>"),
-- the code seeing the same `hl`, plus `world` to script the scene. State lives as long as the process.
local function serve(monitor_names)
    _G.world = Fake.new(monitor_names)
    while true do
        local count = io.read("l")
        if not count then return end
        local code = io.read(tonumber(count))
        local chunk = load("return " .. code, "=repl") or load(code, "=repl")
        local answer
        if not chunk then
            answer = "error: cannot compile"
        else
            local results = table.pack(pcall(chunk))
            if results[1] then
                local parts = {}
                for index = 2, results.n do parts[#parts + 1] = tostring(results[index]) end
                answer = table.concat(parts, "\t")
            else
                answer = "error: " .. tostring(results[2])
            end
        end
        io.write(#answer, "\n", answer)
        io.flush()
        _G.world:flush()   -- Hyprland runs the refresh it scheduled before it reads the next request,
        _G.world:tick()    -- and the 50 ms docking timers fire before the next command line is typed.
    end
end

if arg and arg[0] and arg[0]:match("fake_hyprland%.lua$") then serve({table.unpack(arg)}) end

return Fake
