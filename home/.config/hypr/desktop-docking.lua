-- Durable numeric-workspace monitor affinities for Hyprland 0.56.2.
-- Loading this module has no effects. start() installs native rules and listeners;
-- Hyprland itself handles hotplug moves. No polling, processes or move dispatches.
local M = {}
local HEADER = "desktop-docking-v1\n"
local LIMIT = 131072

local function valid_id(id)
    return type(id) == "number" and id % 1 == 0 and id >= 1 and id <= 999
end
local function valid_monitor(name)
    return type(name) == "string" and #name <= 96 and name:match("^[%w_.-]+$") ~= nil
end

function M.decode(text)
    if type(text) ~= "string" or #text > LIMIT or text:sub(1, #HEADER) ~= HEADER then
        return nil, "Invalid docking state header or size; state was not overwritten."
    end
    local values = {}
    local body = text:sub(#HEADER + 1)
    if body ~= "" and body:sub(-1) ~= "\n" then return nil, "Incomplete docking state." end
    for line in body:gmatch("([^\n]*)\n") do
        local number, monitor = line:match("^(%d+)\t([%w_.-]+)$")
        local id = tonumber(number)
        if not valid_id(id) or not valid_monitor(monitor) or values[id] or tostring(id) ~= number then
            return nil, "Invalid or duplicate docking state entry; state was not overwritten."
        end
        values[id] = monitor
    end
    return values
end

function M.encode(values)
    local ids, lines = {}, {HEADER}
    for id, monitor in pairs(values) do
        assert(valid_id(id) and valid_monitor(monitor), "Invalid docking affinity")
        ids[#ids + 1] = id
    end
    table.sort(ids)
    for _, id in ipairs(ids) do lines[#lines + 1] = id .. "\t" .. values[id] .. "\n" end
    return table.concat(lines)
end

local function read_state(path)
    local file, err, code = io.open(path, "r")
    if not file then
        if code == 2 then return {} end -- First installation; parent directory must exist.
        return nil, err
    end
    local text = file:read(LIMIT + 1)
    file:close()
    return M.decode(text)
end

local function write_state(path, values)
    -- The installer creates the parent directory with mode 0700. Never execute
    -- saved text; only the bounded, validated tab-separated format is accepted.
    local temporary = path .. ".tmp"
    local file, err = io.open(temporary, "w")
    if not file then return nil, err end
    local ok, write_error = file:write(M.encode(values))
    local closed, close_error = file:close()
    if not ok or not closed then os.remove(temporary); return nil, write_error or close_error end
    local renamed, rename_error = os.rename(temporary, path)
    if not renamed then os.remove(temporary) end
    return renamed, rename_error
end

local function snapshot(api)
    local monitors, locations = {}, {}
    for _, monitor in ipairs(api.get_monitors()) do
        if not monitor.is_mirror and valid_monitor(monitor.name) then monitors[monitor.name] = true end
    end
    for _, workspace in ipairs(api.get_workspaces()) do
        if valid_id(workspace.id) and not workspace.special and workspace.monitor then
            local name = workspace.monitor.name
            if monitors[name] then locations[workspace.id] = name end
        end
    end
    return monitors, locations
end

local function same_monitors(a, b)
    for name in pairs(a) do if not b[name] then return false end end
    for name in pairs(b) do if not a[name] then return false end end
    return true
end

local function fallback(monitors)
    if monitors["eDP-1"] then return "eDP-1" end
    if monitors["eDP-2"] then return "eDP-2" end
    local names = {}
    for name in pairs(monitors) do names[#names + 1] = name end
    table.sort(names)
    return names[1]
end

function M.start(options)
    assert(type(options.state_path) == "string", "A private docking state path is required")
    local api = options.hl or hl
    local read = options.read or read_state
    local write = options.write or write_state
    local values, err = read(options.state_path)
    local self = { affinities = values or {}, error = err, subscriptions = {}, applied = {}, moved = {}, stopped = false }
    local writable = values ~= nil
    self.monitors, self.locations = snapshot(api)

    function self:save()
        if not writable then return end
        local ok, failure = write(options.state_path, self.affinities)
        self.error = not ok and (failure or "Unable to save docking state") or nil
    end

    function self:apply(force)
        local backup = fallback(self.monitors)
        for id, preferred in pairs(self.affinities) do
            -- Only a workspace that exists while its screen is away (moved to another one)
            -- is bound to the fallback. One that doesn't exist keeps its own screen's rule:
            -- Hyprland gives a connecting monitor the first free workspace that no rule
            -- binds elsewhere, before any event reaches this module, so binding the
            -- external screen's workspaces to eDP-1 while it connects at login gave it a
            -- brand-new workspace, one number higher each time.
            local target = preferred
            if not self.monitors[preferred] and self.locations[id] then target = backup or preferred end
            if force or self.applied[id] ~= target then
                api.workspace_rule({ workspace = tostring(id), monitor = target })
                self.applied[id] = target
            end
        end
    end

    function self:reconcile(force)
        if self.stopped then return end
        local monitors, locations = snapshot(api)
        local changed_topology = self.topology_dirty or not same_monitors(monitors, self.monitors)
        local changed = false
        for id, actual in pairs(locations) do
            local preferred = self.affinities[id]
            -- A disconnected preference survives all fallback moves. A move
            -- between present monitors outside a hotplug batch is intentional.
            if not preferred or (self.moved[id] and not changed_topology and monitors[preferred]) then
                if preferred ~= actual then self.affinities[id] = actual; changed = true end
            end
        end
        self.monitors, self.locations = monitors, locations
        self.topology_dirty, self.moved = false, {}
        self:apply(force)
        if changed then self:save() end
    end

    function self:schedule()
        if self.stopped or self.timer then return end
        -- One event-batch settle, not a recurring timer. The removed event is
        -- emitted AFTER the native fallback moves; this protects their origin.
        self.timer = api.timer(function()
            self.timer = nil
            self:reconcile(false)
        end, { timeout = 50, type = "oneshot" })
    end

    function self:refresh_rules()
        -- desktop-workspaces may replace/disable its old named rules. Restore
        -- the monitor field after its generated name/persistence update.
        self:reconcile(true)
    end

    function self:stop()
        self.stopped = true
        if self.timer then self.timer:set_enabled(false); self.timer = nil end
        for _, subscription in ipairs(self.subscriptions) do subscription:remove() end
        self.subscriptions = {}
    end

    -- Loading into an existing session adopts its current placements whenever
    -- both screens are present. Thus installation/reload never rearranges it.
    -- A saved disconnected preference is retained rather than learned as eDP.
    local seeded = false
    for id, actual in pairs(self.locations) do
        local preferred = self.affinities[id]
        if not preferred or self.monitors[preferred] then
            if preferred ~= actual then self.affinities[id] = actual; seeded = true end
        end
    end
    self:apply(false)
    if seeded then self:save() end

    local function on(event, callback) self.subscriptions[#self.subscriptions + 1] = api.on(event, callback) end
    on("workspace.move_to_monitor", function(workspace)
        if workspace and valid_id(workspace.id) then self.moved[workspace.id] = true end
        self:schedule()
    end)
    on("workspace.created", function() self:schedule() end)
    -- A fallback workspace that closes goes back under its own screen's rule.
    on("workspace.removed", function() self:schedule() end)
    for _, event in ipairs({"monitor.added", "monitor.removed", "hyprland.start"}) do
        on(event, function()
            self.topology_dirty = true
            -- Update rules synchronously on monitor.added, before Hyprland's
            -- deferred ensureWorkspacesOnAssignedMonitors callback executes.
            self.monitors, self.locations = snapshot(api)
            self:apply(false)
            self:schedule()
        end)
    end
    return self
end

return M
