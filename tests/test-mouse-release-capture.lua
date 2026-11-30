-- Actual-capture gating and failure cleanup; no compositor is contacted.
local source = assert(arg[1])
local monitor, workspace, active, state, capture, calls, fail, module, refreshed

local function reset()
    monitor = {id = 0, name = "eDP-1"}
    workspace = {id = 1, monitor = monitor}
    monitor.active_workspace = workspace
    active = {address = "0x123", class = "steam_app_230410", mapped = true,
        floating = true, fullscreen = 2, monitor = monitor, workspace = workspace,
        at = {0, 0}, size = {1920, 1080}}
    workspace.fullscreen_window = active
    state = {released = false, source = ""}
    capture = {constrained = true, locked = true, window = active.address}
    calls, fail, refreshed = {}, "", 0
    desktop_dock_pointer = {refresh = function() refreshed = refreshed + 1 end}
    local objects = {}
    local function dispatcher(kind, args)
        local object = {}
        objects[object] = {kind = kind, args = args}
        return object
    end
    local helper = {
        state = function() return state end,
        capture = function() return capture end,
        begin = function(address)
            calls[#calls + 1] = {kind = "begin", args = address}
            if fail == "begin" then return false end
            state = {released = true, source = address}
            return true
        end,
        resume = function()
            calls[#calls + 1] = {kind = "resume"}
            state = {released = false, source = ""}
            return true
        end,
        acquire = function()
            calls[#calls + 1] = {kind = "acquire"}
            return fail ~= "acquire"
        end,
    }
    hl = {
        plugin = {goose_mouse = helper},
        get_active_monitor = function() return monitor end,
        get_active_window = function() return active end,
        get_window = function(selector)
            local window = workspace.fullscreen_window
            if window and selector == "address:" .. window.address then return window end
        end,
        dsp = {exec_cmd = function(command) return dispatcher("popup", command) end,
            event = function(data) return dispatcher("event", data) end,
            window = {alter_zorder = function(args) return dispatcher("lower", args) end}},
        dispatch = function(object)
            local call = assert(objects[object])
            calls[#calls + 1] = call
            return {ok = fail ~= call.kind}
        end,
    }
    module = dofile(source)
    assert(#calls == 0)
end

local count = 0
local function test(name, fn)
    reset()
    fn()
    count = count + 1
    print("PASS " .. name)
end
local function noop()
    assert(not module.release() and #calls == 0)
end

test("captured game is isolated before lowering or popup launch", function()
    local game = active
    assert(module.release() and #calls == 4)
    assert(calls[1].kind == "begin" and calls[1].args == game.address)
    assert(calls[2].kind == "lower" and calls[2].args.window == game)
    assert(calls[3].kind == "popup")
    assert(calls[3].args == "uwsm-app -- /home/xhr1s/.local/bin/desktop-mouse-release --output 'eDP-1' --source '0x123'")
    -- The dock hears of it (its edge reveals over the game) and the edge cues start sampling.
    assert(calls[4].kind == "event" and calls[4].args == "goose-mouse-release-started:0x123")
    assert(refreshed == 1)
    assert(game.fullscreen == 2 and game.workspace == workspace and game.monitor == monitor)
    assert(game.at[1] == 0 and game.size[1] == 1920)
end)

test("uncaptured game is a no-op", function()
    capture.constrained = false
    noop()
end)

test("ordinary browser with no grab is a no-op", function()
    active.class = "zen"
    active.fullscreen = 0
    capture.constrained = false
    noop()
end)

test("fullscreen ordinary app is not mistaken for capture", function()
    active.class = "foot"
    capture.constrained = false
    noop()
end)

test("captured non-game app uses the same source isolation", function()
    active.class = "zen"
    active.fullscreen = 0
    assert(module.release() and #calls == 3)
    assert(calls[1].kind == "begin" and calls[2].kind == "popup" and calls[3].kind == "event")
end)

test("a constraint owned by another window is not released", function()
    capture.window = "0x456"
    noop()
end)

test("no active app or monitor has no popup", function()
    active = nil
    noop()
    reset()
    monitor = nil
    noop()
end)

test("unmapped and hidden source windows are ignored", function()
    active.mapped = false
    noop()
    reset()
    active.hidden = true
    noop()
end)

test("source on another monitor or workspace is ignored", function()
    active.monitor = {id = 1}
    noop()
    reset()
    active.workspace = {id = 2}
    noop()
end)

test("missing native helper is a no-op", function()
    hl.plugin = nil
    noop()
    reset()
    hl.plugin.goose_mouse = {}
    noop()
    reset()
    hl.plugin.goose_mouse.begin = nil
    noop()
    reset()
    hl.plugin.goose_mouse.acquire = nil
    noop()
end)

test("invalid output or source never begins isolation", function()
    monitor.name = nil
    noop()
    reset()
    active.address, capture.window = "0x123';oops", "0x123';oops"
    noop()
end)

test("native rejection cannot lower or launch windows", function()
    fail = "begin"
    assert(not module.release() and #calls == 1 and calls[1].kind == "begin")
end)

test("failed lowering resumes source and does not launch", function()
    fail = "lower"
    assert(not module.release() and #calls == 3)
    assert(calls[3].kind == "resume" and not state.released)
end)

test("failed popup dispatch restores the isolated source", function()
    fail = "popup"
    assert(not module.release() and #calls == 4)
    assert(calls[4].kind == "resume" and not state.released)
    assert(refreshed == 0, "no release, nothing to tell the dock")
end)

test("same shortcut in the controller resumes rather than relaunching", function()
    state = {released = true, source = active.address, controller_focused = true}
    active = nil
    assert(module.release() and #calls == 1 and calls[1].kind == "resume")
end)

test("unrelated desktop layer cannot resume a released source", function()
    state = {released = true, source = active.address, controller_focused = false}
    active = nil
    noop()
    assert(state.released)
end)

test("ordinary app stays a no-op during an existing release", function()
    local game = active
    state = {released = true, source = game.address}
    active = {address = "0x456", class = "foot", monitor = monitor, workspace = workspace}
    noop()
    assert(state.released)
end)

test("another monitor cannot resume this source", function()
    state = {released = true, source = active.address, controller_focused = true}
    active = nil
    monitor = {id = 1, name = "HDMI-A-1", active_workspace = workspace}
    noop()
    assert(state.released)
end)

test("verification is tied to the released source address", function()
    assert(module.status("0x123") == "IDLE")
    state = {released = true, source = "0x123"}
    assert(module.status("0x123") == "RELEASED")
    assert(module.status("0x456") == "IDLE")
end)

test("pointer acquisition requires the same released source", function()
    assert(not module.acquire("0x123") and #calls == 0)
    state = {released = true, source = "0x123"}
    assert(not module.acquire("0x456") and #calls == 0)
    assert(module.acquire("0x123") and #calls == 1 and calls[1].kind == "acquire")
end)

test("failed native pointer acquisition preserves release for timeout cleanup", function()
    state = {released = true, source = "0x123"}
    fail = "acquire"
    assert(not module.acquire("0x123") and state.released)
    assert(#calls == 1 and calls[1].kind == "acquire")
end)

test("a dock pointer that is gone or broken never fails the release", function()
    desktop_dock_pointer = nil
    assert(module.release())
    reset()
    desktop_dock_pointer = {refresh = function() error("broken") end}
    assert(module.release())
end)

test("monitor name stays shell quoted", function()
    monitor.name = "name'$(false)"
    assert(module.release())
    assert(calls[3].args == "uwsm-app -- /home/xhr1s/.local/bin/desktop-mouse-release --output 'name'\\''$(false)' --source '0x123'")
end)

print(count .. " isolated capture-gating checks passed")
