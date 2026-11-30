-- The dock's edge-cue sampler: when it samples, and what it sends; no compositor is contacted.
local source = assert(arg[1])
local monitor, game, events, timer, released, pointer

local function reset()
    monitor = {id = 0, name = "eDP-1", x = 0, y = 0, size = {width = 1920, height = 1080}}
    monitor.active_workspace = {id = 1}
    game = {address = "0x123", class = "steam_app_230410", mapped = true, hidden = false,
        focus_history_id = 0, fullscreen = 2}
    events, released = {}, ""
    timer = nil
    desktop_mouse_escape = {status = function(address) return address == released and "RELEASED" or "IDLE" end}
    hl = {
        get_monitors = function() return {monitor} end,
        get_windows = function() return {game} end,
        get_cursor_pos = function() return {x = 900, y = 1070} end,
        get_monitor_at = function() return monitor end,
        timer = function(fn, options)
            timer = {fn = fn, options = options, enabled = true}
            function timer:set_enabled(on) self.enabled = on end
            return timer
        end,
        on = function() return {remove = function() end} end,
        dsp = {event = function(data) return data end},
        dispatch = function(data) events[#events + 1] = data end,
    }
    pointer = dofile(source).start()
end

local count = 0
local function test(name, fn)
    reset()
    fn()
    count = count + 1
    print("PASS " .. name)
end

test("a fullscreen game is left alone", function()
    assert(not timer.enabled)
    assert(#events == 1 and events[1] == "goose-panel-pointer:-100000,-100000")
end)

test("a fullscreen app gets the cues", function()
    game.class = "zen"
    pointer:refresh()
    assert(timer.enabled and events[#events] == "goose-panel-pointer:900,1070")
end)

test("a game whose mouse Super+Escape released gets them too, until it takes the mouse back", function()
    released = "0x123"
    pointer:refresh()
    assert(timer.enabled and events[#events] == "goose-panel-pointer:900,1070")
    -- A click into the game resumes it inside the helper: the next tick stops the sampling by itself.
    released = ""
    timer.fn()
    assert(not timer.enabled and events[#events] == "goose-panel-pointer:-100000,-100000")
end)

test("a window tagged game is left alone, whatever its class (native Linux games)", function()
    game.class = "cs2"
    game.tags = {"game*"}
    pointer:refresh()
    assert(not timer.enabled)
    game.tags = {"game"}
    pointer:refresh()
    assert(not timer.enabled)
    -- Released mouse: it gets the cues like any game.
    released = "0x123"
    pointer:refresh()
    assert(timer.enabled)
end)

test("untagged native apps with other tags still get the cues", function()
    game.class = "cs2"
    game.tags = {"floating*"}
    pointer:refresh()
    assert(timer.enabled)
end)

test("the Proton class is the fallback when the tag is missing", function()
    game.tags = {}
    pointer:refresh()
    assert(not timer.enabled)
end)

test("a broken mouse-escape module counts as not released", function()
    desktop_mouse_escape = {status = function() error("gone") end}
    pointer:refresh()
    assert(not timer.enabled)
    desktop_mouse_escape = nil
    pointer:refresh()
    assert(not timer.enabled)
end)

test("a stopped sampler ignores refreshes", function()
    pointer:stop()
    released = "0x123"
    pointer:refresh()
    assert(not timer.enabled)
end)

print(count .. " dock pointer checks passed")
