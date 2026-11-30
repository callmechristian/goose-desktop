-- Presenting: one screen (the laptop's own panel) shown on a projector by wl-mirror. It starts through
-- wl-present, so the picture can be frozen, rescaled or narrowed to a region while it runs
-- (`desktop-presentation mirror freeze|fit|cover|region`), and desktop-presentation drives this module
-- with `hyprctl repl 'goose_mirror.start(...)'` / `goose_mirror.stop()`. Loading it changes nothing.
--
-- The mirror window (app id at.yrlf.wl_mirror; every window floats by default) is placed by a named rule:
-- fullscreen on the projector with ' silent', so neither the projector nor the window takes focus (the
-- slides keep the keyboard; wl-mirror's own --fullscreen-output would focus the projector), and
-- idle_inhibit so the projector never blanks. A rule that is declared again appends its effects instead
-- of replacing them, so every projector gets a rule of its own, declared once per config load, and the
-- others are switched off.
local M = {}
M.CLASS = "at.yrlf.wl_mirror"
local MATCH = "^at[.]yrlf[.]wl_mirror$"
-- auto tries wl-mirror's backends in order; the shared-memory ones are the fallback for a projector that
-- stays black (the panel is drawn by the Intel GPU, an HDMI port may be the NVIDIA one's).
M.BACKENDS = {auto = true, ["screencopy-shm"] = true, ["extcopy-shm"] = true}

-- Output names go into a shell command line: connector names only.
function M.valid_name(name)
    return type(name) == "string" and #name >= 1 and #name <= 64 and name:match("^[%w._-]+$") ~= nil
end
-- The laptop's own panel: eDP-1 on the Intel GPU, eDP-2 when the MUX switches it to the NVIDIA one.
function M.internal(name)
    return type(name) == "string" and name:match("^eDP%-%d+$") ~= nil
end

-- What may be mirrored or mirrored to: every output that is not itself a (native) mirror.
local function outputs()
    local list = {}
    for _, monitor in ipairs(hl.get_monitors() or {}) do
        if not monitor.is_mirror and M.valid_name(monitor.name) then list[#list + 1] = monitor end
    end
    return list
end

-- (source, target) for a mirror: the source defaults to the internal panel, the target to the first other
-- output that is not internal. A third value names what is missing: "NO_SOURCE" or "NO_TARGET".
function M.pick(source, target)
    local monitors = outputs()
    local present = {}
    for _, monitor in ipairs(monitors) do present[monitor.name] = true end
    if source == nil then
        for _, monitor in ipairs(monitors) do
            if M.internal(monitor.name) then source = monitor.name; break end
        end
    end
    if not present[source] then return nil, nil, "NO_SOURCE" end
    if target == nil then
        for _, monitor in ipairs(monitors) do
            if monitor.name ~= source and not M.internal(monitor.name) then target = monitor.name; break end
        end
    end
    if not present[target] or target == source then return source, nil, "NO_TARGET" end
    return source, target, nil
end

-- The mirror windows that are open now (by app id), wherever they came from.
function M.windows()
    local found = {}
    for _, window in ipairs(hl.get_windows() or {}) do
        if window.class == M.CLASS then found[#found + 1] = window end
    end
    return found
end

function M.load(options)
    options = options or {}
    if options.previous and options.previous.unload then options.previous.unload() end
    local self = {rules = {}, source = nil, target = nil, subscriptions = {}, unloaded = false}

    local function place_on(target)
        for name, rule in pairs(self.rules) do rule:set_enabled(name == target) end
        if not self.rules[target] then
            self.rules[target] = hl.window_rule({
                name = "goose-present-mirror-" .. target,
                match = {class = MATCH},
                monitor = target .. " silent",
                fullscreen = true,
                idle_inhibit = "always",
            })
        end
    end

    function self.running() return #M.windows() > 0 end

    -- Mirror `source` (default: the internal panel) onto `target` (default: the first external output).
    -- Returns "STARTED", "RUNNING" (a mirror is open already), "NO_SOURCE", "NO_TARGET" or "BAD_BACKEND".
    function self.start(source, target, backend)
        backend = backend or "auto"
        if not M.BACKENDS[backend] then return "BAD_BACKEND" end
        local problem
        source, target, problem = M.pick(source, target)
        if problem then return problem end
        if self.running() then return "RUNNING" end
        place_on(target)
        self.source, self.target = source, target
        local command = "uwsm-app -- /usr/bin/wl-present mirror " .. source
        if backend ~= "auto" then command = command .. " -b " .. backend end
        hl.exec_cmd(command)
        return "STARTED"
    end

    -- Close every mirror window (wl-mirror exits, and wl-present's pipe with it).
    -- Returns "STOPPED" or "NONE".
    function self.stop()
        local closed = 0
        for _, window in ipairs(M.windows()) do
            hl.dispatch(hl.dsp.window.close({window = "address:" .. window.address}))
            closed = closed + 1
        end
        for _, rule in pairs(self.rules) do rule:set_enabled(false) end
        self.source, self.target = nil, nil
        return closed > 0 and "STOPPED" or "NONE"
    end

    -- A projector that goes away takes the mirror with it: Hyprland would move the fullscreen mirror onto
    -- the screen that is left, the panel it mirrors (an endless tunnel on the laptop's own screen). The
    -- mirror's own screen counts too, so a mirror that outlived a config reload (this module starts
    -- empty then) still goes.
    self.subscriptions[1] = hl.on("monitor.removed", function(monitor)
        if self.unloaded or type(monitor) ~= "table" or monitor.name == nil then return end
        local gone = monitor.name == self.target or monitor.name == self.source
        for _, window in ipairs(M.windows()) do
            if window.monitor and window.monitor.name == monitor.name then gone = true end
        end
        if gone then self.stop() end
    end)

    function self.unload()
        if self.unloaded then return end
        self.unloaded = true
        for _, subscription in ipairs(self.subscriptions) do subscription:remove() end
        self.subscriptions = {}
    end
    return self
end

return M
