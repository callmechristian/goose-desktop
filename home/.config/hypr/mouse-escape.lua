-- Release capture without changing monitor, workspace or game fullscreen state.
-- Loading this helper has no desktop side effects. Click the source to recapture.
local M = {}
local returns = {}

local function dispatch(action)
    local result = hl.dispatch(action)
    return type(result) == "table" and result.ok == true
end

local function native()
    local helper = hl.plugin and hl.plugin.goose_mouse
    if helper and type(helper.state) == "function" and type(helper.capture) == "function"
        and type(helper.begin) == "function" and type(helper.resume) == "function"
        and type(helper.acquire) == "function" then return helper end
end

function M.status(address)
    local helper = native()
    if not helper then return "IDLE" end
    local state = helper.state()
    return state.released and state.source == address and "RELEASED" or "IDLE"
end

function M.resume()
    local helper = native()
    return helper and helper.resume() == true or false
end

function M.acquire(address)
    local helper = native()
    if not helper then return false end
    local state = helper.state()
    if not state.released or state.source ~= address then return false end
    return helper.acquire() == true
end

-- Click-to-focus normally leaves pointer focus with the last app too. While
-- the release popup owns the keyboard, follow only the pointer so a game's
-- hidden cursor cannot remain in use above other applications.
function M.start()
    local self = {release = M.release, resume = M.resume, acquire = M.acquire, status = M.status, show_desktop = M.show_desktop,
        subscriptions = {}, layers = {}, saved = nil, stopped = false}
    local temporary = {follow_mouse = 2, float_switch_override_focus = 0}

    local function restore()
        local saved = self.saved
        self.saved = nil
        if not saved then return end
        local values = {}
        for key, value in pairs(temporary) do
            -- Respect a preference changed while the popup was open.
            if hl.get_config("input." .. key) == value and saved[key] ~= value then
                values[key] = saved[key]
            end
        end
        if next(values) then hl.config({input = values}) end
    end

    local function opened(layer)
        if self.stopped or not layer or not layer.mapped
            or layer.namespace ~= "desktop-mouse-release" or self.layers[layer.address] then return end
        self.layers[layer.address] = true
        if self.saved then return end
        self.saved = {}
        for key in pairs(temporary) do
            self.saved[key] = hl.get_config("input." .. key)
        end
        hl.config({input = temporary})
    end

    local function closed(layer)
        -- layer.closed is delivered before the layer's mapped flag is cleared.
        if self.stopped or not layer or not self.layers[layer.address] then return end
        self.layers[layer.address] = nil
        if not next(self.layers) then restore() end
    end

    self.subscriptions[1] = hl.on("layer.opened", opened)
    self.subscriptions[2] = hl.on("layer.closed", closed)

    function self:stop()
        if self.stopped then return end
        self.stopped = true
        for _, subscription in ipairs(self.subscriptions) do subscription:remove() end
        self.subscriptions = {}
        self.layers = {}
        restore()
    end

    -- Reloading the helper while its popup is open keeps the guard attached.
    for _, layer in ipairs(hl.get_layers()) do opened(layer) end
    return self
end

function M.release()
    local helper = native()
    if not helper then return false end
    local monitor = hl.get_active_monitor()
    if not monitor then return false end
    local workspace = monitor.active_special_workspace or monitor.active_workspace
    if not workspace then return false end
    local active = hl.get_active_window()

    local state = helper.state()
    if state.released then
        -- A layer popup has no active app. Resume only if this controller owns
        -- the keyboard; other desktop popups must remain a no-op too.
        local source = hl.get_window("address:" .. state.source)
        if source and ((not active and state.controller_focused == true)
            or (active and active.address == source.address))
            and source.monitor and source.monitor.id == monitor.id
            and source.workspace and source.workspace.id == workspace.id then
            return M.resume()
        end
        return false
    end

    -- A global binding must not open a release popup in an uncaptured app.
    -- This reads the real constraint owner, including browsers and VMs, rather
    -- than treating every fullscreen window or Steam window as mouse capture.
    local capture = helper.capture()
    if not active or not active.mapped or active.hidden or not active.monitor
        or active.monitor.id ~= monitor.id or not active.workspace
        or active.workspace.id ~= workspace.id or not capture.constrained
        or capture.window ~= active.address then return false end
    if not monitor.name or monitor.name == "" then return false end
    if not active.address or not active.address:match("^0x%x+$") then return false end
    if not helper.begin(active.address) then return false end

    -- Floating fullscreen owners can remain above visible app windows in the
    -- input stack even when those apps are drawn over them. Lower only the
    -- fullscreen owner on this workspace; preserve its fullscreen and geometry.
    -- A normal click back into the game raises it again.
    local fullscreen = workspace.fullscreen_window
    if fullscreen and fullscreen.mapped and fullscreen.floating
        and fullscreen.fullscreen == 2 and fullscreen.monitor
        and fullscreen.monitor.id == monitor.id and fullscreen.workspace
        and fullscreen.workspace.id == workspace.id then
        if not dispatch(hl.dsp.window.alter_zorder({mode = "bottom", window = fullscreen})) then
            M.resume()
            return false
        end
    end

    -- Native isolation owns the source until an explicit return or source click.
    -- The small controller acquires a visible arrow and stays alive with an
    -- empty input mask after another app takes keyboard focus.
    local output = "'" .. monitor.name:gsub("'", "'\\''") .. "'"
    local launched = dispatch(hl.dsp.exec_cmd("uwsm-app -- /home/xhr1s/.local/bin/desktop-mouse-release --output "
        .. output .. " --source '" .. active.address .. "'"))
    if not launched then M.resume() end
    if launched then
        -- The dock (shell.qml) reveals from this screen's edge as over a fullscreen app until the
        -- game takes the mouse back (the helper's resumed or cancelled event), and the edge cues follow.
        dispatch(hl.dsp.event("goose-mouse-release-started:" .. active.address))
        local pointer = rawget(_G, "desktop_dock_pointer")
        if type(pointer) == "table" and type(pointer.refresh) == "function" then pcall(pointer.refresh, pointer) end
    end
    return launched
end

-- Alternate shortcut: show a free desktop here; press again there to return.
local function focus_workspace(workspace)
    return dispatch(hl.dsp.focus({workspace = workspace, on_current_monitor = true}))
end

function M.show_desktop()
    local monitor = hl.get_active_monitor()
    if not monitor or not monitor.active_workspace or monitor.active_special_workspace then return false end
    local current = monitor.active_workspace
    local saved = returns[monitor.name]
    if saved and current.id == saved.free then
        local original = hl.get_workspace(saved.original)
        if original and original.monitor and original.monitor.id == monitor.id then
            local restored = focus_workspace(original)
            if restored then returns[monitor.name] = nil end
            return restored
        end
        returns[monitor.name] = nil
        return false
    end
    returns[monitor.name] = nil
    if current.is_empty then return true end

    for index = 1, 16 do
        local selector = "name:mouse-free-" .. monitor.name .. "-" .. index
        local candidate = hl.get_workspace(selector)
        if not candidate or (candidate.is_empty and candidate.monitor and candidate.monitor.id == monitor.id) then
            local original_id = current.id
            if not focus_workspace(candidate or selector) then return false end
            local after = hl.get_active_monitor()
            if after and after.id == monitor.id and after.active_workspace
                and after.active_workspace.id ~= original_id then
                returns[monitor.name] = {original = original_id, free = after.active_workspace.id}
                return true
            end
            return false
        end
    end
    return false
end

return M
