-- main-screen.lua against a scripted hl: the laptop panel gets the focus once, only right after login.
--     lua5.4 tests/test-main-screen.lua home/.config/hypr/main-screen.lua
local M = dofile(arg[1] or "main-screen.lua")
local count = 0
local function test(name, fn) fn(); count = count + 1; print("PASS " .. name) end
local function equal(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end

-- A scripted session: monitors that come and go, events, a clock, and the focus dispatches made.
local function session(monitors)
    local s = {monitors = monitors or {}, handlers = {}, focused = {}, clock = 1000}
    s.api = {
        get_monitors = function() return s.monitors end,
        on = function(event, callback)
            s.handlers[event] = s.handlers[event] or {}
            table.insert(s.handlers[event], callback)
            return {remove = function() s.handlers[event] = nil end}
        end,
        dsp = {focus = function(args) return {focus = args} end},
        dispatch = function(action) s.focused[#s.focused + 1] = action.focus.monitor end,
    }
    function s:fire(event) for _, callback in ipairs(self.handlers[event] or {}) do callback() end end
    function s:add(name) self.monitors[#self.monitors + 1] = {name = name}; self:fire("monitor.added") end
    s.module = M.start({hl = s.api, now = function() return s.clock end})
    return s
end

test("panel names", function()
    assert(M.is_panel("eDP-1") and M.is_panel("eDP-2"))
    assert(not M.is_panel("HDMI-A-1") and not M.is_panel("DP-1") and not M.is_panel("eDP") and not M.is_panel(nil))
end)

test("dGPU login: HDMI first, the panel 1.5 s later gets the focus, once", function()
    local s = session({{name = "HDMI-A-1"}})
    s:fire("hyprland.start")
    equal(#s.focused, 0)
    s.clock = s.clock + 2
    s:add("eDP-1")
    equal(#s.focused, 1); equal(s.focused[1], "eDP-1")
    s:add("DP-1")
    equal(#s.focused, 1)
end)

test("hybrid login: the panel is already there at start", function()
    local s = session({{name = "eDP-1"}, {name = "HDMI-A-1"}})
    s:fire("hyprland.start")
    equal(#s.focused, 1); equal(s.focused[1], "eDP-1")
end)

test("eDP-2 counts as the panel too", function()
    local s = session({{name = "HDMI-A-1"}, {name = "eDP-2"}})
    s:fire("hyprland.start")
    equal(s.focused[1], "eDP-2")
end)

test("a reload (no hyprland.start) never moves the focus", function()
    local s = session({{name = "HDMI-A-1"}})
    s:add("eDP-1")
    equal(#s.focused, 0)
end)

test("a panel that comes back after the login window (lid opened) leaves the focus alone", function()
    local s = session({{name = "HDMI-A-1"}})
    s:fire("hyprland.start")
    s.clock = s.clock + M.LOGIN_SECONDS + 1
    s:add("eDP-1")
    equal(#s.focused, 0)
end)

test("no panel at all (lid closed): nothing happens", function()
    local s = session({{name = "HDMI-A-1"}})
    s:fire("hyprland.start")
    equal(#s.focused, 0)
end)

test("stop removes the subscriptions", function()
    local s = session({{name = "HDMI-A-1"}})
    s.module:stop()
    equal(next(s.handlers), nil)
end)

print(count .. " main-screen checks passed")
