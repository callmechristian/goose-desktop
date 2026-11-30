-- presenter-keys.lua against a scripted Hyprland: which key presses become goose-keys events (shortcuts and
-- named keys, never typing), the lock screen and password managers, the subscription's lifetime and Super+Shift+K.
-- No compositor is contacted; /proc and the runtime directory are a table.
--     lua5.4 tests/test-presenter-keys.lua home/.config/hypr/presenter-keys.lua
local source = assert(arg[1])
local CONFIG = "/home/xhr1s/.local/lib/goose-present-overlay/shell.qml"
local RUNTIME = "/run/user/1000"

local rec, files, module, keys
local count = 0

local function dsp(name)
    return setmetatable({}, {
        __index = function(_, key) return dsp(name == "" and key or name .. "." .. key) end,
        __call = function(_, ...) return {dsp = name, args = {...}} end,
    })
end

local function open(path)
    local text = files[path]
    if not text then return nil end
    return {read = function(_, format) return format == "l" and text:match("^[^\n]*") or text end, close = function() end}
end

local function reset()
    rec = {binds = {}, dispatched = {}, timers = {}, handlers = {}, removed = 0, down = {}, active = nil}
    files = {}
    hl = {
        dsp = dsp(""),
        bind = function(keys_, action, options)
            local bind = {keys = keys_, action = action, options = options or {}, enabled = true}
            function bind:set_enabled(on) self.enabled = on end
            rec.binds[#rec.binds + 1] = bind
            return bind
        end,
        timer = function(callback, options)
            local timer = {callback = callback, options = options, enabled = true}
            function timer:set_enabled(on) self.enabled = on end
            rec.timers[#rec.timers + 1] = timer
            return timer
        end,
        on = function(event, callback)
            assert(event == "input.keyboard.key", "unexpected event " .. event)
            local subscription = {active = true}
            function subscription:remove() self.active = false; rec.removed = rec.removed + 1 end
            rec.handlers[#rec.handlers + 1] = {callback = callback, subscription = subscription}
            return subscription
        end,
        dispatch = function(action) rec.dispatched[#rec.dispatched + 1] = action; return {ok = true} end,
        is_key_down = function(code)
            assert(math.type(code) == "integer", "is_key_down takes a keycode")
            return rec.down[code] == true
        end,
        get_active_window = function() return rec.active end,
    }
    module = dofile(source)
    keys = module.start({open = open, runtime = RUNTIME})
end

local function test(name, fn)
    reset()
    fn()
    count = count + 1
    print("PASS " .. name)
end
local function equal(a, b, what) assert(a == b, (what or "") .. ": " .. tostring(a) .. " ~= " .. tostring(b)) end
local function overlay_running(pid) files["/proc/" .. pid .. "/cmdline"] = "/usr/bin/quickshell\0--path\0" .. CONFIG .. "\0" end
local function listening()
    local live = 0
    for _, handler in ipairs(rec.handlers) do if handler.subscription.active then live = live + 1 end end
    return live
end
-- A key press (state 1; 0 is a release, 2 a repeat) with these keycodes held.
local function press(code, held, state)
    rec.down = {}
    for _, key in ipairs(held or {}) do rec.down[key] = true end
    rec.dispatched = {}
    for _, handler in ipairs(rec.handlers) do
        if handler.subscription.active then handler.callback(code, 123456, state or 1) end
    end
    local out = {}
    for _, action in ipairs(rec.dispatched) do
        assert(action.dsp == "event", "dispatched " .. tostring(action.dsp))
        out[#out + 1] = action.args[1]
    end
    return out[1], #out
end

local CTRL, SHIFT, ALT, SUPER, ALTGR = 37, 50, 64, 133, 108

test("Super+Shift+K toggles the keys through the helper, also inside the drawing submap", function()
    local bind = rec.binds[1]
    equal(#rec.binds, 1)
    equal(bind.keys, "SUPER + SHIFT + K")
    equal(bind.action.dsp, "exec_cmd")
    equal(bind.action.args[1], "uwsm-app -- /home/xhr1s/.local/bin/desktop-present-overlay --notify-errors keys toggle")
    equal(bind.options.submap_universal, true); equal(bind.options.description, "Show shortcut keys on screen")
    equal(listening(), 0, "nothing listens at load")
    equal(rec.timers[1].enabled, false)
end)

test("the overlay switches the feed; a dead or foreign pid gets none", function()
    keys.set(4242, true)
    equal(listening(), 0, "no such process")
    files["/proc/4242/cmdline"] = "/usr/bin/foot\0"
    keys.set(4242, true)
    equal(listening(), 0, "a pid that is no overlay")
    overlay_running(4242)
    keys.set(4242, true)
    equal(listening(), 1); equal(rec.timers[1].enabled, true)
    keys.set(4242, true)
    equal(#rec.handlers, 1, "one subscription")
    keys.set(4242, false)
    equal(listening(), 0); equal(rec.removed, 1); equal(rec.timers[1].enabled, false)
    equal(keys.listening(), false)
end)

test("shortcuts and named keys are sent, typing never", function()
    overlay_running(4242)
    keys.set(4242, true)
    -- Plain letters, digits, space and punctuation are typing.
    for _, code in ipairs({38, 24, 10, 65, 59, 20}) do equal(press(code), nil, "plain " .. code) end
    -- Shift makes capitals and symbols: still typing.
    equal(press(38, {SHIFT}), nil, "Shift+A")
    equal(press(10, {62}), nil, "Shift_R+1")
    -- AltGr types characters.
    equal(press(26, {ALTGR}), nil, "AltGr+E")
    -- Modifiers alone, Caps Lock and Num Lock are never shown.
    for _, code in ipairs({CTRL, 105, SHIFT, 62, ALT, ALTGR, SUPER, 134, 66, 77}) do equal(press(code, {CTRL}), nil, "modifier " .. code) end
    -- Shortcuts, with the modifiers in one order.
    equal(press(38, {CTRL}), "goose-keys:Ctrl+38")
    equal(press(54, {105}), "goose-keys:Ctrl+54", "the right Ctrl")
    equal(press(40, {SUPER, SHIFT}), "goose-keys:Super+Shift+40")
    equal(press(28, {SHIFT, CTRL, SUPER, ALT}), "goose-keys:Super+Ctrl+Alt+Shift+28")
    equal(press(70, {ALT}), "goose-keys:Alt+70", "Alt+F4")
    equal(press(23, {134}), "goose-keys:Super+23", "the right Super")
    -- Named keys need no modifier.
    for _, code in ipairs({9, 22, 23, 36, 104, 67, 76, 95, 96, 107, 110, 111, 112, 113, 114, 115, 116, 117, 118, 119, 127}) do
        equal(press(code), "goose-keys:" .. code, "named " .. code)
    end
    equal(press(23, {SHIFT}), "goose-keys:Shift+23", "Shift+Tab")
    -- Releases and repeats are not presses.
    equal(press(38, {CTRL}, 0), nil, "release")
    equal(press(38, {CTRL}, 2), nil, "repeat")
end)

test("nothing leaves while GoOSe's lock screen is up", function()
    overlay_running(4242)
    keys.set(4242, true)
    files[RUNTIME .. "/goose-lock/lock"] = "777\n"
    equal(press(9), "goose-keys:9", "the pid in the lock file is not running: unlocked")
    files["/proc/777/cmdline"] = "/usr/bin/python3\0-I\0/home/xhr1s/.local/bin/desktop-lock\0"
    equal(press(9), nil, "locked")
    equal(press(38, {CTRL}), nil, "locked")
    files["/proc/777/cmdline"] = "/usr/bin/foot\0"
    equal(press(9), "goose-keys:9", "the pid now belongs to another program")
    files[RUNTIME .. "/goose-lock/lock"] = "garbage"
    equal(press(9), "goose-keys:9")
end)

test("nothing leaves while a password manager or an authentication prompt has focus", function()
    overlay_running(4242)
    keys.set(4242, true)
    for _, class in ipairs({"Bitwarden", "org.keepassxc.KeePassXC", "1Password", "polkit-gnome-authentication-agent-1",
                            "pinentry-qt", "gcr-prompter", "xhr1s-dictation-preview", "Proton Pass"}) do
        rec.active = {class = class, initial_class = ""}
        equal(press(38, {CTRL}), nil, class)
    end
    rec.active = {class = "zen", initial_class = "org.keepassxc.KeePassXC"}
    equal(press(9), nil, "by initial class")
    rec.active = setmetatable({}, {__index = function() error("the window is gone") end})
    equal(press(9), nil, "a window that went away")
    rec.active = {class = "zen", initial_class = "zen"}
    equal(press(9), "goose-keys:9")
    rec.active = nil
    equal(press(38, {CTRL}), "goose-keys:Ctrl+38", "no window")
end)

test("the watchdog drops the feed once the overlay is gone", function()
    overlay_running(4242)
    keys.set(4242, true)
    rec.timers[1].callback()
    equal(listening(), 1)
    files["/proc/4242/cmdline"] = nil
    rec.timers[1].callback()
    equal(listening(), 0); equal(rec.timers[1].enabled, false)
    keys.set(nil, true)
    equal(listening(), 0, "no owner left")
end)

test("stopping the module ends the feed and disables Super+Shift+K", function()
    overlay_running(4242)
    keys.set(4242, true)
    keys:stop()
    equal(listening(), 0); equal(rec.binds[1].enabled, false); equal(rec.timers[1].enabled, false)
    keys.set(4242, true)
    equal(listening(), 0)
    keys:stop()
end)

test("the pure helpers", function()
    local down = function() return false end
    equal(module.event(9, down), "goose-keys:9")
    equal(module.event(38, down), nil)
    equal(module.event("38", down), nil)
    equal(module.private_window(nil), false)
    equal(module.private_window({class = "Bitwarden"}), true)
    equal(module.locked(open, RUNTIME), false)
end)

print(string.format("%d checks passed", count))
