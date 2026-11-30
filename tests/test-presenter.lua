-- presenter-mirror.lua, presenter-zoom.lua and the zoom animation in goose-motion.lua against a scripted Hyprland:
-- no compositor is contacted, no window opens and no file outside the checkout is read.
--     lua5.4 tests/test-presenter.lua home/.config/hypr/presenter-mirror.lua
local path = assert(arg[1], "usage: test-presenter.lua <presenter-mirror.lua>")
local dir = path:match("^(.*/)") or "./"
local count = 0
local function test(name, fn) fn(); count = count + 1; print("PASS " .. name) end
local function equal(a, b, what) assert(a == b, (what and what .. ": " or "") .. tostring(a) .. " ~= " .. tostring(b)) end

-- The fake hl: rules, launches, dispatches and options are recorded; monitors and windows are scripted.
local rec
local function fake()
    rec = {rules = {}, execs = {}, dispatched = {}, config = {}, options = {["cursor.zoom_factor"] = 1.0},
           monitors = {}, windows = {}, handlers = {}, animations = {}}
    hl = {}
    hl.get_monitors = function() return rec.monitors end
    hl.get_windows = function() return rec.windows end
    hl.window_rule = function(spec)
        local rule = {spec = spec, enabled = spec.enabled ~= false}
        function rule:set_enabled(on) self.enabled = on end
        rec.rules[#rec.rules + 1] = rule
        return rule
    end
    hl.exec_cmd = function(command) rec.execs[#rec.execs + 1] = command end
    hl.dispatch = function(action) rec.dispatched[#rec.dispatched + 1] = action; return {ok = true} end
    hl.dsp = {window = {close = function(args) return {dsp = "window.close", args = args} end}}
    hl.on = function(event, callback)
        rec.handlers[event] = rec.handlers[event] or {}
        local list = rec.handlers[event]
        list[#list + 1] = callback
        return {remove = function()
            for index = #list, 1, -1 do
                if list[index] == callback then table.remove(list, index) end
            end
        end}
    end
    hl.get_config = function(key) return rec.options[key] end
    hl.config = function(options)
        rec.config[#rec.config + 1] = options
        if options.cursor and options.cursor.zoom_factor ~= nil then rec.options["cursor.zoom_factor"] = options.cursor.zoom_factor end
    end
    hl.animation = function(spec) rec.animations[spec.leaf] = spec end
    hl.curve = function() end
    hl.layer_rule = function() end
end
local function monitor(name, extra)
    local m = {name = name, is_mirror = false}
    for key, value in pairs(extra or {}) do m[key] = value end
    rec.monitors[#rec.monitors + 1] = m
    return m
end
local function fire(event, ...)
    for _, callback in ipairs(rec.handlers[event] or {}) do callback(...) end
end
local function closes()
    local found = {}
    for _, action in ipairs(rec.dispatched) do
        if action.dsp == "window.close" then found[#found + 1] = action.args.window end
    end
    return found
end

fake()
local Mirror = dofile(dir .. "presenter-mirror.lua")
local Zoom = dofile(dir .. "presenter-zoom.lua")

------------------------------------------------------------------------------------------------------------------
-- Zoom
------------------------------------------------------------------------------------------------------------------

test("clamp keeps 1..5, snaps near-1 to 1 and reads anything else as 1", function()
    equal(Zoom.clamp(nil), 1.0); equal(Zoom.clamp("2"), 1.0); equal(Zoom.clamp(0 / 0), 1.0)
    equal(Zoom.clamp(0.5), 1.0); equal(Zoom.clamp(1.04), 1.0); equal(Zoom.clamp(1.05), 1.05)
    equal(Zoom.clamp(2.5), 2.5); equal(Zoom.clamp(7), 5.0); equal(Zoom.clamp(math.huge), 5.0)
end)

test("loading the zoom changes nothing; step, toggle and reset set cursor.zoom_factor", function()
    fake()
    local zoom = Zoom.load()
    equal(#rec.config, 0, "loading set an option")
    equal(zoom.step(1.25), 1.25)
    equal(rec.config[1].cursor.zoom_factor, 1.25)
    equal(zoom.step(1.25), 1.5625)
    for _ = 1, 12 do zoom.step(1.25) end
    equal(zoom.get(), 5.0, "zooming in stops at 5x")
    for _ = 1, 6 do zoom.step(0.8) end
    assert(math.abs(zoom.get() - 1.31072) < 1e-9, "six steps out from 5x: " .. zoom.get())
    zoom.step(0.8)                                 -- 1.048576 is under the snap
    equal(zoom.get(), 1.0, "zooming back out lands on 1 exactly")
    zoom.step(0.8)
    equal(zoom.get(), 1.0, "and stays there")
    equal(zoom.toggle(), 2.0); equal(zoom.toggle(), 1.0)
    rec.options["cursor.zoom_factor"] = 3.2
    equal(zoom.toggle(2), 1.0, "a toggle from any zoom goes back to 1")
    equal(zoom.toggle(3), 3.0)
    equal(zoom.reset(), 1.0)
    equal(zoom.step(-2), 1.0, "a bad multiplier changes nothing")
    equal(zoom.step("x"), 1.0)
end)

test("an unreadable zoom option counts as off", function()
    fake()
    local zoom = Zoom.load()
    rec.options["cursor.zoom_factor"] = nil
    equal(zoom.get(), 1.0)
    equal(zoom.step(1.25), 1.25)
    rec.options["cursor.zoom_factor"] = true
    equal(zoom.toggle(), 2.0)
end)

------------------------------------------------------------------------------------------------------------------
-- Mirror
------------------------------------------------------------------------------------------------------------------

test("pick: the internal panel to the first external output; eDP-2 counts as internal", function()
    fake()
    monitor("HDMI-A-1"); monitor("eDP-1")
    local source, target, problem = Mirror.pick()
    equal(source, "eDP-1"); equal(target, "HDMI-A-1"); equal(problem, nil)
    fake()
    monitor("eDP-2"); monitor("DP-3")
    source, target = Mirror.pick()
    equal(source, "eDP-2"); equal(target, "DP-3")
end)

test("pick: native mirrors, missing outputs and odd names are refused", function()
    fake()
    monitor("eDP-1")
    equal(select(3, Mirror.pick()), "NO_TARGET", "one screen")
    monitor("HDMI-A-1", {is_mirror = true})
    equal(select(3, Mirror.pick()), "NO_TARGET", "a native mirror is no target")
    monitor("DP-1")
    local _, target = Mirror.pick()
    equal(target, "DP-1")
    equal(select(3, Mirror.pick("eDP-1", "DP-9")), "NO_TARGET", "an output that is not there")
    equal(select(3, Mirror.pick("eDP-1", "eDP-1")), "NO_TARGET", "itself")
    equal(select(3, Mirror.pick("HDMI-A-1")), "NO_SOURCE", "a native mirror is no source")
    fake()
    monitor("HDMI-A-1"); monitor("DP-1")
    equal(select(3, Mirror.pick()), "NO_SOURCE", "no internal panel (lid closed)")
    local source, target = Mirror.pick("HDMI-A-1", "DP-1")
    equal(source, "HDMI-A-1"); equal(target, "DP-1")
    fake()
    monitor("eDP-1"); monitor("HDMI-A-1; rm -rf ~")
    equal(select(3, Mirror.pick()), "NO_TARGET", "a name that is no connector name never reaches a command line")
    equal(Mirror.valid_name("HDMI-A-1"), true); equal(Mirror.valid_name("a b"), false); equal(Mirror.valid_name(""), false)
    equal(Mirror.valid_name(string.rep("a", 65)), false)
end)

test("loading the mirror changes nothing", function()
    fake()
    monitor("eDP-1"); monitor("HDMI-A-1")
    local mirror = Mirror.load()
    equal(#rec.rules, 0); equal(#rec.execs, 0); equal(#rec.dispatched, 0)
    equal(#rec.handlers["monitor.removed"], 1)
    equal(mirror.running(), false)
end)

test("start places the mirror on the projector silently, fullscreen, kept awake, and launches wl-present", function()
    fake()
    monitor("eDP-1"); monitor("HDMI-A-1")
    local mirror = Mirror.load()
    equal(mirror.start(), "STARTED")
    equal(#rec.rules, 1)
    local rule = rec.rules[1].spec
    equal(rule.name, "goose-present-mirror-HDMI-A-1"); equal(rule.match.class, "^at[.]yrlf[.]wl_mirror$")
    equal(rule.monitor, "HDMI-A-1 silent"); equal(rule.fullscreen, true); equal(rule.idle_inhibit, "always")
    equal(rule.no_initial_focus, nil, "no_initial_focus would cancel the fullscreen")
    equal(rec.execs[1], "uwsm-app -- /usr/bin/wl-present mirror eDP-1")
    equal(mirror.source, "eDP-1"); equal(mirror.target, "HDMI-A-1")
end)

test("start with a backend, a bad backend, and an open mirror", function()
    fake()
    monitor("eDP-1"); monitor("HDMI-A-1")
    local mirror = Mirror.load()
    equal(mirror.start("eDP-1", "HDMI-A-1", "screencopy-shm"), "STARTED")
    equal(rec.execs[1], "uwsm-app -- /usr/bin/wl-present mirror eDP-1 -b screencopy-shm")
    equal(mirror.start("eDP-1", "HDMI-A-1", "export-dmabuf; reboot"), "BAD_BACKEND")
    rec.windows = {{address = "0xabc", class = "at.yrlf.wl_mirror", monitor = {name = "HDMI-A-1"}}}
    equal(mirror.start(), "RUNNING")
    equal(#rec.execs, 1, "nothing else was launched")
    rec.windows = {}
    fake()
    monitor("eDP-1")
    mirror = Mirror.load()
    equal(mirror.start(), "NO_TARGET")
    equal(#rec.rules + #rec.execs, 0)
end)

test("each projector has its own rule, declared once; the others are switched off", function()
    fake()
    monitor("eDP-1"); monitor("HDMI-A-1"); monitor("DP-1")
    local mirror = Mirror.load()
    equal(mirror.start("eDP-1", "HDMI-A-1"), "STARTED")
    equal(mirror.start("eDP-1", "DP-1"), "STARTED")
    equal(#rec.rules, 2)
    equal(rec.rules[1].enabled, false, "HDMI-A-1's rule is off while mirroring to DP-1")
    equal(rec.rules[2].enabled, true)
    equal(mirror.start("eDP-1", "HDMI-A-1"), "STARTED")
    equal(#rec.rules, 2, "a rule is never declared twice (it would append its effects)")
    equal(rec.rules[1].enabled, true); equal(rec.rules[2].enabled, false)
end)

test("stop closes every mirror window and switches the rules off", function()
    fake()
    monitor("eDP-1"); monitor("HDMI-A-1")
    local mirror = Mirror.load()
    mirror.start()
    rec.windows = {{address = "0x1", class = "at.yrlf.wl_mirror"}, {address = "0x2", class = "foot"},
                   {address = "0x3", class = "at.yrlf.wl_mirror"}}
    equal(mirror.stop(), "STOPPED")
    local closed = closes()
    equal(#closed, 2); equal(closed[1], "address:0x1"); equal(closed[2], "address:0x3")
    equal(rec.rules[1].enabled, false)
    equal(mirror.target, nil)
    rec.windows = {}
    rec.dispatched = {}
    equal(mirror.stop(), "NONE")
    equal(#closes(), 0)
end)

test("a projector that goes away takes the mirror with it", function()
    fake()
    monitor("eDP-1"); monitor("HDMI-A-1")
    local mirror = Mirror.load()
    mirror.start()
    rec.windows = {{address = "0x9", class = "at.yrlf.wl_mirror", monitor = {name = "HDMI-A-1"}}}
    fire("monitor.removed", {name = "DP-7"})
    equal(#closes(), 0, "another screen leaving changes nothing")
    fire("monitor.removed", {name = "HDMI-A-1"})
    equal(closes()[1], "address:0x9")
    rec.dispatched = {}
    fire("monitor.removed", nil)
    fire("monitor.removed", {})
    equal(#closes(), 0)
end)

test("a mirror that outlived a config reload still goes with its screen; the old module stops listening", function()
    fake()
    monitor("eDP-1"); monitor("HDMI-A-1")
    local old = Mirror.load()
    old.start()
    rec.windows = {{address = "0x5", class = "at.yrlf.wl_mirror", monitor = {name = "HDMI-A-1"}}}
    local fresh = Mirror.load({previous = old})
    equal(old.unloaded, true)
    equal(#rec.handlers["monitor.removed"], 1, "only the new module listens")
    equal(fresh.target, nil)
    fire("monitor.removed", {name = "HDMI-A-1"})
    equal(#closes(), 1)
    equal(closes()[1], "address:0x5")
    fresh.unload(); fresh.unload()
    equal(#rec.handlers["monitor.removed"], 0)
end)

------------------------------------------------------------------------------------------------------------------
-- goose-motion.lua: the zoom glides in subtle and reduced motion, and jumps with motion off
------------------------------------------------------------------------------------------------------------------

test("the zoomFactor leaf animates by motion mode", function()
    fake()
    local real_open = io.open
    io.open = function() return nil end           -- no motion-mode file: the default (subtle)
    local ok, problem = pcall(dofile, dir .. "goose-motion.lua")
    io.open = real_open
    assert(ok, problem)
    local leaf = rec.animations.zoomFactor
    equal(leaf.enabled, true); equal(leaf.speed, 2.5); equal(leaf.bezier, "gooseOut")
    goose_motion_apply("reduced")
    equal(rec.animations.zoomFactor.enabled, true); equal(rec.animations.zoomFactor.speed, 1.0)
    goose_motion_apply("off")
    equal(rec.animations.zoomFactor.enabled, false)
    equal(rec.animations.border.enabled, false, "the leaves that stay off are still off")
end)

print(string.format("%d checks passed", count))
