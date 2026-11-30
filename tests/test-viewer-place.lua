-- viewer-place.lua against a scripted hl: the viewer's window rule follows the active monitor.
--     lua5.4 tests/test-viewer-place.lua home/.config/hypr/viewer-place.lua
local M = dofile(arg[1] or "viewer-place.lua")
local count = 0
local function test(name, fn) fn(); count = count + 1; print("PASS " .. name) end
local function equal(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end

local function session(active)
    local s = {active = active, rules = {}}
    s.api = {
        get_active_monitor = function() return s.active and {name = s.active} or nil end,
        window_rule = function(spec)
            local rule = {spec = spec, enabled = true}
            s.rules[#s.rules + 1] = rule
            return {set_enabled = function(_, value) rule.enabled = value end}
        end,
    }
    s.place = M.start({hl = s.api})
    function s:enabled()
        local out = {}
        for _, rule in ipairs(self.rules) do if rule.enabled then out[#out + 1] = rule.spec.monitor end end
        return table.concat(out, ",")
    end
    return s
end

test("the rule matches only the viewer and names the active monitor", function()
    local s = session("HDMI-A-1")
    equal(s.place:place_on_active(), "PLACED HDMI-A-1")
    equal(#s.rules, 1)
    equal(s.rules[1].spec.match.class, "^goose-viewer$")
    equal(s.rules[1].spec.monitor, "HDMI-A-1")
    equal(s:enabled(), "HDMI-A-1")
end)

test("moving to another screen enables only that screen's rule", function()
    local s = session("HDMI-A-1")
    s.place:place_on_active()
    s.active = "eDP-1"
    equal(s.place:place_on_active(), "PLACED eDP-1")
    equal(#s.rules, 2)
    equal(s:enabled(), "eDP-1")
    s.active = "HDMI-A-1"
    s.place:place_on_active()
    equal(#s.rules, 2)          -- reused, not a third rule
    equal(s:enabled(), "HDMI-A-1")
end)

test("no active monitor leaves the rules alone", function()
    local s = session(nil)
    equal(s.place:place_on_active(), "NO_MONITOR")
    equal(#s.rules, 0)
end)

print(count .. " tests passed")
