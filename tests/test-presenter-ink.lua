-- presenter-ink.lua against a scripted Hyprland: the goose-ink submap and its keys, Super+Shift+I, the
-- pointer feed for the laser and the spotlight, and the watchdog that undoes them when the overlay is gone.
-- No compositor is contacted; /proc is a table.
--     lua5.4 tests/test-presenter-ink.lua home/.config/hypr/presenter-ink.lua
local source = assert(arg[1])
local CONFIG = "/home/xhr1s/.local/lib/goose-present-overlay/shell.qml"
local OVERLAY_CMD = "uwsm-app -- /home/xhr1s/.local/bin/desktop-present-overlay --notify-errors ink on"

local rec, files, now, module, ink
local count = 0

local function dsp(name)
    return setmetatable({}, {
        __index = function(_, key) return dsp(name == "" and key or name .. "." .. key) end,
        __call = function(_, ...) return {dsp = name, args = {...}} end,
    })
end

local function reset()
    rec = {binds = {}, dispatched = {}, timers = {}, rules = {}, handlers = {}, submap = "", cursor = {x = 10.7, y = 20.2},
           defining = nil, invisible = false, configs = 0}
    files = {}
    now = 1000
    hl = {
        dsp = dsp(""),
        bind = function(keys, action, options)
            local bind = {keys = keys, action = action, options = options or {}, submap = rec.defining, enabled = true}
            function bind:set_enabled(on) self.enabled = on end
            rec.binds[#rec.binds + 1] = bind
            return bind
        end,
        define_submap = function(name, fn)
            assert(type(fn) == "function", "define_submap(name, fn)")
            rec.defining = name; fn(); rec.defining = nil
        end,
        timer = function(callback, options)
            local timer = {callback = callback, options = options, enabled = true}
            function timer:set_enabled(on) self.enabled = on end
            rec.timers[#rec.timers + 1] = timer
            return timer
        end,
        -- Hyprland changes the submap inside the dispatch and tells hl.on("keybinds.submap") there and then.
        dispatch = function(action)
            rec.dispatched[#rec.dispatched + 1] = action
            if action.dsp == "submap" then
                local name = action.args[1] == "reset" and "" or action.args[1]
                if name ~= rec.submap then
                    rec.submap = name
                    for _, handler in ipairs(rec.handlers) do
                        if handler.active then handler.callback(name) end
                    end
                end
            end
            return {ok = true}
        end,
        on = function(event, callback)
            assert(event == "keybinds.submap", "unexpected event " .. event)
            local handler = {callback = callback, active = true}
            function handler:remove() self.active = false end
            rec.handlers[#rec.handlers + 1] = handler
            return handler
        end,
        get_current_submap = function() return rec.submap end,
        get_cursor_pos = function() return rec.cursor end,
        -- Two screens side by side: HDMI-A-1 left of x = 0, eDP-1 from x = 0.
        get_monitor_at = function(x, y) return {name = x < 0 and "HDMI-A-1" or "eDP-1"} end,
        get_config = function(key)
            assert(key == "cursor.invisible", "unexpected option " .. key)
            return rec.invisible
        end,
        config = function(options)
            assert(options.cursor and options.cursor.invisible ~= nil and next(options) == "cursor")
            rec.invisible = options.cursor.invisible
            rec.configs = rec.configs + 1
        end,
        layer_rule = function(spec) rec.rules[#rec.rules + 1] = spec; return {} end,
    }
    module = dofile(source)
    ink = module.start({clock = function() return now end,
        open = function(path)
            local text = files[path]
            if not text then return nil end
            return {read = function(_, format) return format == "l" and text:match("^[^\n]*") or text end, close = function() end}
        end})
end

local function test(name, fn)
    reset()
    fn()
    count = count + 1
    print("PASS " .. name)
end
local function equal(a, b, what) assert(a == b, (what or "") .. ": " .. tostring(a) .. " ~= " .. tostring(b)) end

local function bind_for(keys, submap)
    local found
    for _, bind in ipairs(rec.binds) do
        if bind.keys == keys and bind.submap == submap and bind.enabled then
            assert(not found, "bound twice: " .. keys)
            found = bind
        end
    end
    return assert(found, "no bind for " .. keys .. " in " .. tostring(submap))
end
local function press(keys, submap)
    local action = bind_for(keys, submap).action
    if type(action) == "function" then
        local result = action()
        assert(result == nil, keys .. " returned a value: a callback's table is read as its result")
    else
        hl.dispatch(action)
    end
end
local function sent(kind)
    local out = {}
    for _, action in ipairs(rec.dispatched) do
        if action.dsp == kind then out[#out + 1] = action.args[1] end
    end
    return out
end
local function feed() return rec.timers[1] end
local function watchdog() return rec.timers[2] end
local function overlay_running(pid) files["/proc/" .. pid .. "/cmdline"] = "/usr/bin/quickshell\0--no-duplicate\0--path\0" .. CONFIG .. "\0" end
local function tick(timer) timer.callback() end

test("loading binds the keys and rules and switches nothing on", function()
    equal(#rec.dispatched, 0, "dispatches at load")
    equal(rec.submap, "", "submap")
    equal(#rec.timers, 2, "timers")
    equal(feed().options.timeout, 16, "feed period"); equal(feed().options.type, "repeat")
    equal(watchdog().options.timeout, 2000, "watchdog period")
    equal(feed().enabled, false, "feed at load"); equal(watchdog().enabled, false, "watchdog at load")
    local start = bind_for("SUPER + SHIFT + I")
    equal(type(start.action), "function"); equal(start.options.description, "Draw on screen")
    local expected = {P = "pen", H = "highlighter", A = "arrow", R = "rect", L = "laser", S = "spotlight", E = "eraser",
        C = "clear", ["CTRL + Z"] = "undo", ["1"] = "ember", ["2"] = "red", ["3"] = "yellow", ["4"] = "white",
        minus = "smaller", equal = "bigger"}
    local listed = 0
    for keys, name in pairs(expected) do
        local bind = bind_for(keys, "goose-ink")
        equal(bind.action.dsp, "global", keys); equal(bind.action.args[1], "goose-ink:" .. name, keys)
        assert(bind.options.description and #bind.options.description > 0, keys .. " has no description")
        assert(not bind.options.repeating, keys .. " repeats")
        listed = listed + 1
    end
    equal(type(bind_for("Escape", "goose-ink").action), "function")
    equal(type(bind_for("SUPER + SHIFT + I", "goose-ink").action), "function")
    -- Nothing else in the submap: the clicker's keys and Space reach the slides.
    local in_submap = 0
    for _, bind in ipairs(rec.binds) do if bind.submap == "goose-ink" then in_submap = in_submap + 1 end end
    equal(in_submap, listed + 2, "submap binds")
    for _, bind in ipairs(rec.binds) do
        for _, key in ipairs({"Next", "Prior", "Right", "Left", "Up", "Down", "space", "B", "catchall"}) do
            assert(bind.keys ~= key, "the submap binds " .. key)
        end
    end
    local inkRule, keysRule = rec.rules[1], rec.rules[2]
    equal(inkRule.match.namespace, "^goose-present-ink$"); equal(inkRule.no_anim, true); equal(inkRule.order, 1)
    equal(keysRule.match.namespace, "^goose-present-keys$"); equal(keysRule.no_anim, true); equal(keysRule.order, nil)
    for _, rule in ipairs(rec.rules) do equal(rule.no_screen_share, nil, "no_screen_share") end
end)

test("Super+Shift+I starts drawing through the helper and takes the keys at once", function()
    press("SUPER + SHIFT + I")
    local launches = sent("exec_cmd")
    equal(#launches, 1); equal(launches[1], OVERLAY_CMD)
    equal(rec.submap, "goose-ink")
    equal(watchdog().enabled, true); equal(feed().enabled, false)
    -- Pressing it again inside the submap stops drawing.
    rec.dispatched = {}
    press("SUPER + SHIFT + I", "goose-ink")
    equal(sent("global")[1], "goose-ink:off")
    equal(rec.submap, ""); equal(watchdog().enabled, false)
end)

test("the overlay switches the submap and the feed, and the feed sends only moves", function()
    overlay_running(4242)
    ink.set(4242, true, false)
    equal(rec.submap, "goose-ink"); equal(feed().enabled, false); equal(watchdog().enabled, true)
    ink.set(4242, true, true)
    equal(feed().enabled, true)
    equal(sent("event")[1], "goose-ink-pointer:10,20", "the first position goes at once")
    tick(feed())
    equal(#sent("event"), 1, "a pointer at rest sends nothing")
    rec.cursor = {x = -2500.4, y = 300.9}
    tick(feed())
    equal(sent("event")[2], "goose-ink-pointer:-2501,300")
    -- Off and on again: the first position is sent again.
    ink.set(4242, true, false)
    equal(feed().enabled, false)
    ink.set(4242, true, true)
    equal(sent("event")[3], "goose-ink-pointer:-2501,300")
    -- The feed needs drawing to be on; stopping leaves the submap.
    ink.set(4242, false, true)
    equal(feed().enabled, false); equal(rec.submap, ""); equal(watchdog().enabled, false)
    local resets = 0
    for _, name in ipairs(sent("submap")) do if name == "reset" then resets = resets + 1 end end
    equal(resets, 1, "leaving the submap once")
    ink.set(4242, false, false)
    equal(#sent("submap"), 2, "a second stop does not leave again")
end)

test("Escape stops drawing: the overlay hears it, the feed stops and the keys are free", function()
    overlay_running(4242)
    ink.set(4242, true, true)
    rec.dispatched = {}
    press("Escape", "goose-ink")
    equal(sent("global")[1], "goose-ink:off")
    equal(rec.submap, ""); equal(feed().enabled, false); equal(watchdog().enabled, false)
end)

test("the watchdog undoes everything once the overlay is gone", function()
    overlay_running(4242)
    ink.set(4242, true, true)
    tick(watchdog())
    equal(rec.submap, "goose-ink", "a running overlay keeps its keys")
    files["/proc/4242/cmdline"] = nil -- it crashed
    tick(watchdog())
    equal(rec.submap, ""); equal(feed().enabled, false); equal(watchdog().enabled, false)
    -- A pid that another program took over is no overlay either.
    overlay_running(4243)
    ink.set(4243, true, false)
    files["/proc/4243/cmdline"] = "/usr/bin/foot\0"
    tick(watchdog())
    equal(rec.submap, "")
end)

test("after Super+Shift+I the overlay has its grace to start, then the keys are freed", function()
    press("SUPER + SHIFT + I")
    now = now + 5
    tick(watchdog())
    equal(rec.submap, "goose-ink", "still starting")
    now = now + 4
    tick(watchdog())
    equal(rec.submap, "", "it never came")
    -- One that attaches in time keeps the keys after the grace.
    rec.dispatched = {}
    press("SUPER + SHIFT + I")
    overlay_running(5000)
    ink.set(5000, true, false)
    now = now + 60
    tick(watchdog())
    equal(rec.submap, "goose-ink")
end)

test("a submap change from elsewhere stops drawing; the module's own never echoes back", function()
    overlay_running(4242)
    ink.set(4242, true, true)
    rec.dispatched = {}
    ink.set(4242, false, false)
    equal(#sent("global"), 0, "its own leaving is no news to the overlay")
    ink.set(4242, true, true)
    rec.dispatched = {}
    hl.dispatch(hl.dsp.submap("reset")) -- a script, or another submap
    equal(sent("global")[1], "goose-ink:off")
    equal(feed().enabled, false); equal(watchdog().enabled, false)
    -- Escape: one off, not two.
    ink.set(4242, true, false)
    rec.dispatched = {}
    press("Escape", "goose-ink")
    equal(#sent("global"), 1)
end)

test("the laser hides the arrow on its own screen only, and always puts it back", function()
    overlay_running(4242)
    ink.set(4242, true, true, "eDP-1")
    equal(rec.invisible, true, "on the laser's screen")
    rec.cursor = {x = -400, y = 300}
    tick(feed())
    equal(rec.invisible, false, "on another screen the arrow shows")
    rec.cursor = {x = 500, y = 300}
    tick(feed())
    equal(rec.invisible, true)
    -- The spotlight keeps the arrow; so does drawing; so does stopping.
    ink.set(4242, true, true)
    equal(rec.invisible, false, "spotlight")
    ink.set(4242, true, true, "eDP-1")
    equal(rec.invisible, true)
    ink.set(4242, true, false, "eDP-1")
    equal(rec.invisible, false, "a draw tool needs no feed and keeps the arrow")
    ink.set(4242, true, true, "eDP-1")
    press("Escape", "goose-ink")
    equal(rec.invisible, false, "Escape")
    ink.set(4242, true, true, "eDP-1")
    files["/proc/4242/cmdline"] = nil
    tick(watchdog())
    equal(rec.invisible, false, "the overlay crashed")
    overlay_running(4242)
    ink.set(4242, true, true, "eDP-1")
    hl.dispatch(hl.dsp.submap("reset"))
    equal(rec.invisible, false, "the submap ended elsewhere")
    ink.set(4242, true, true, "eDP-1")
    ink:stop()
    equal(rec.invisible, false, "the module stopped")
end)

test("an arrow hidden by someone else stays as they left it", function()
    overlay_running(4242)
    rec.invisible = true                  -- the user's own setting
    ink.set(4242, true, true, "eDP-1")
    ink.set(4242, false, false)
    equal(rec.invisible, true); equal(rec.configs, 0, "never written")
    rec.invisible = false
    ink.set(4242, true, true, "eDP-1")
    equal(rec.invisible, true)
    rec.invisible = false                 -- changed by hand while the laser was on
    rec.configs = 0
    ink.set(4242, true, true)
    equal(rec.configs, 0, "not put back over a change made meanwhile")
    -- A monitor name that is no string is no laser.
    ink.set(4242, true, true, 7)
    equal(rec.invisible, false)
end)

test("stopping the module disables its binds and timers and ignores the overlay", function()
    overlay_running(4242)
    ink.set(4242, true, true)
    ink:stop()
    equal(feed().enabled, false); equal(watchdog().enabled, false)
    for _, bind in ipairs(rec.binds) do equal(bind.enabled, false, bind.keys) end
    equal(rec.handlers[1].active, false, "the submap watch")
    rec.dispatched = {}
    ink.set(4242, true, true)
    ink.begin()
    equal(#rec.dispatched, 0)
    ink:stop() -- twice is fine
end)

test("the helpers: pointer events and overlay pids", function()
    equal(module.pointer_event(1.9, -0.1), "goose-ink-pointer:1,-1")
    overlay_running(77)
    local open = function(path)
        local text = files[path]
        return text and {read = function() return text end, close = function() end} or nil
    end
    equal(module.alive(77, open), true)
    equal(module.alive(78, open), false)
    equal(module.alive(1, open), false)
    equal(module.alive("77", open), false)
    equal(module.alive(77.5, open), false)
end)

print(string.format("%d checks passed", count))
