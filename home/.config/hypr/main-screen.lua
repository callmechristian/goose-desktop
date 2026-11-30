-- The laptop panel is the main screen: right after login it gets the focus (and the pointer), so what
-- opens "on the focused screen" opens there: the keyring and polkit prompts, GoOSe approvals,
-- notification cards and the first apps.
--
-- Hyprland focuses the first monitor it adds. With the ASUS MUX in hybrid mode that was the panel (the
-- Intel GPU reports first); in dGPU mode the NVIDIA GPU reports HDMI-A-1 first and the panel about 1.5 s
-- later, so the external screen kept the focus. This module focuses the panel once, when it is there at
-- login or arrives within LOGIN_SECONDS of it. A config reload, or a panel that comes back later (lid
-- opened), does not move the focus: the user may be working on the other screen.
local M = {}

M.LOGIN_SECONDS = 30

function M.is_panel(name)
    return type(name) == "string" and name:match("^eDP%-%d+$") ~= nil
end

local function panel(api)
    local ok, monitors = pcall(api.get_monitors)
    for _, monitor in ipairs(ok and type(monitors) == "table" and monitors or {}) do
        if M.is_panel(monitor.name) then return monitor.name end
    end
    return nil
end

-- options: hl (the API, for tests), now (seconds clock, for tests).
function M.start(options)
    local api = options and options.hl or hl
    local now = options and options.now or os.time
    local self = {subscriptions = {}, login_until = nil, done = false}

    local function try()
        if self.done or not self.login_until or now() > self.login_until then return end
        local name = panel(api)
        if not name then return end
        self.done = true
        api.dispatch(api.dsp.focus({monitor = name}))
    end

    local function on(event, callback)
        self.subscriptions[#self.subscriptions + 1] = api.on(event, callback)
    end
    -- hyprland.start fires once per session, never on a reload.
    on("hyprland.start", function()
        self.login_until = now() + M.LOGIN_SECONDS
        try()
    end)
    on("monitor.added", try)

    function self:stop()
        for _, subscription in ipairs(self.subscriptions) do subscription:remove() end
        self.subscriptions = {}
    end
    return self
end

return M
