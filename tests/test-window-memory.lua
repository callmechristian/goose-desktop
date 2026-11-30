-- window-memory.lua against a scripted Hyprland: no compositor is contacted.
--     lua5.4 tests/test-window-memory.lua home/.config/hypr/window-memory.lua
local M = dofile(arg[1] or "window-memory.lua")
local tests = 0
local function check(name, fn)
    fn(); tests = tests + 1; print("PASS " .. name)
end
local function equal(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end

local GEMINI = "chrome-gdfaincndogidkdcdkhapmbffkckdkhn-Default"
local WHATSAPP = "chrome-hnpfjngllnobngcgfapefoaidbinmjnm-Default"
-- The live layout: the Dell on the left with a 62 px dock at its bottom, the laptop on the right.
local function monitors()
    return {
        {name = "HDMI-A-1", x = -2566, y = 0, width = 2560, height = 1440, scale = 1, transform = 0,
            reserved = {top = 0, right = 0, bottom = 62, left = 0}},
        {name = "eDP-1", x = -6, y = 360, width = 1920, height = 1080, scale = 1, transform = 0,
            reserved = {top = 0, right = 0, bottom = 0, left = 0}},
    }
end
local function round(n) return math.floor(n + 0.5) end

-- saved: the entries the state file holds (nil with read_error: a file that cannot be read).
local function fixture(saved, read_error)
    local f = {windows = {}, events = {}, timers = {}, writes = {}, dispatches = {}, monitors = monitors(), next_id = 1}
    f.hl = {
        get_windows = function(filter)
            local out = {}
            for _, w in ipairs(f.windows) do
                if w.mapped or not (filter and filter.mapped) then out[#out + 1] = w end
            end
            return out
        end,
        get_window = function(selector)
            local address = selector:match("^address:(0x%x+)$")
            for _, w in ipairs(f.windows) do
                if w.address == address then return w end
            end
        end,
        on = function(event, callback)
            assert(not f.events[event], "one listener per event: " .. event)
            f.events[event] = callback
            return {remove = function() f.events[event] = nil end}
        end,
        timer = function(callback, options)
            equal(options.type, "repeat"); equal(options.timeout, 50)
            -- Hyprland arms a new timer at once; the module must disarm it.
            local timer = {callback = callback, enabled = true}
            function timer:set_enabled(value) self.enabled = value end
            f.timers[#f.timers + 1] = timer
            return timer
        end,
        dsp = {window = {
            resize = function(values) return {kind = "resize", values = values} end,
            move = function(values) return {kind = "move", values = values} end,
        }},
        -- Hyprland's Actions::resize/move: a resize keeps the centre, both refuse fullscreen windows.
        dispatch = function(action)
            local w = action.values.window
            if w.fullscreen ~= 0 then return {ok = false, error = "Window is fullscreen"} end
            local v = action.values
            assert(v.relative == false, "only absolute placement")
            f.dispatches[#f.dispatches + 1] = {kind = action.kind, address = w.address, x = v.x, y = v.y}
            if action.kind == "resize" then
                w.at = {x = round(w.at.x - (v.x - w.size.x) / 2), y = round(w.at.y - (v.y - w.size.y) / 2)}
                w.size = {x = v.x, y = v.y}
            else
                w.at = {x = v.x, y = v.y}
            end
            return {ok = true}
        end,
        exec_cmd = function() error("Unexpected process launch") end,
    }
    function f:start(options)
        options = options or {}
        options.hl, options.state_path = f.hl, "test"
        options.read = function() return saved, read_error end
        options.write = function(_, entries) f.writes[#f.writes + 1] = M.encode(entries); return true end
        f.instance = M.start(options)
        return f.instance
    end
    function f:emit(event, w) assert(self.events[event], event)(w) end
    -- A new window as the float rule leaves it: centred in the monitor less its reservations.
    function f:open(spec)
        local mon = f.monitors[spec.monitor or 1]
        local r = mon.reserved
        local width, height = spec.size and spec.size[1] or 800, spec.size and spec.size[2] or 600
        local id = f.next_id
        f.next_id = id + 1
        for _, other in ipairs(f.windows) do other.focus_history_id = other.focus_history_id + 1 end
        local w = {address = string.format("0x%x", 0x5500 + id), stable_id = id, pid = spec.pid or 1000 + id,
            class = spec.class, initial_class = spec.class, initial_title = spec.title, tags = spec.tags or {},
            mapped = true, floating = spec.floating ~= false, xwayland = spec.xwayland or false,
            fullscreen = spec.fullscreen or 0, fullscreen_client = 0, hidden = spec.hidden or false,
            group = spec.group, monitor = mon, workspace = {id = 1}, focus_history_id = 0, active = false,
            size = {x = width, y = height},
            at = {x = mon.x + r.left + math.floor((mon.width - r.left - r.right - width) / 2),
                y = mon.y + r.top + math.floor((mon.height - r.top - r.bottom - height) / 2)}}
        f.windows[#f.windows + 1] = w
        -- Hyprland focuses a new window before it announces it; a silent one keeps the old focus.
        if not spec.unfocused and not spec.silent then f:focus(w) end
        if not spec.silent then f:emit("window.open", w) end
        return w
    end
    function f:focus(w)
        for _, other in ipairs(f.windows) do other.active = false end
        w.active = true
        if f.events["window.active"] then f:emit("window.active", w) end
    end
    function f:close(w)
        f:emit("window.close", w) -- still mapped while the listeners run
        w.mapped = false
        for i, other in ipairs(f.windows) do
            if other == w then table.remove(f.windows, i); break end
        end
    end
    -- The user resizes a floating window (a drag keeps nothing fixed; keep the centre here).
    function f:resize(w, width, height)
        w.at = {x = round(w.at.x - (width - w.size.x) / 2), y = round(w.at.y - (height - w.size.y) / 2)}
        w.size = {x = width, y = height}
    end
    -- A client enforcing its minimum size on commit: Actions::clampWindowSize, around the centre.
    function f:commit(w, min_width, min_height)
        local width, height = math.max(w.size.x, min_width), math.max(w.size.y, min_height)
        w.at = {x = round(w.at.x - (width - w.size.x) / 2), y = round(w.at.y - (height - w.size.y) / 2)}
        w.size = {x = width, y = height}
    end
    function f:tick(count)
        for _ = 1, count or 1 do
            for _, timer in ipairs(self.timers) do if timer.enabled then timer.callback() end end
        end
    end
    function f:armed() return f.timers[1] and f.timers[1].enabled end
    function f:size(class)
        for _, e in ipairs(f.instance.entries) do
            if e.class == class then return e.width, e.height end
        end
    end
    -- The rectangle a window of that size has when centred on a monitor with the edge gap.
    function f:centre(monitor, width, height)
        local mon = f.monitors[monitor or 1]
        local r = mon.reserved
        local aw, ah = mon.width - r.left - r.right - 28, mon.height - r.top - r.bottom - 28
        return mon.x + r.left + 14 + math.floor((aw - width) / 2), mon.y + r.top + 14 + math.floor((ah - height) / 2)
    end
    function f:dispatched(kind)
        local n = 0
        for _, d in ipairs(f.dispatches) do if d.kind == kind then n = n + 1 end end
        return n
    end
    f:start()
    return f
end
local function saved(...) return {...} end
local function app(class, width, height) return {class = class, width = width, height = height} end

------------------------------------------------------------------------------------------------
-- State file

check("canonical state round trip", function()
    local text = M.encode({app("foot", 1260, 668), app(GEMINI, 1001, 690)})
    equal(text, "window-memory-v1\nfoot\t1260\t668\n" .. GEMINI .. "\t1001\t690\n")
    local entries = M.decode(text)
    equal(#entries, 2); equal(entries[1].class, "foot"); equal(entries[2].width, 1001)
    equal(M.encode(entries), text)
    equal(#M.decode("window-memory-v1\n"), 0)
end)
check("classes with spaces, percent signs and non-ASCII bytes stay on one ASCII line", function()
    local odd = "Tor Browser with\195\169 %"
    local text = M.encode({app(odd, 800, 600)})
    assert(not text:sub(#"window-memory-v1\n" + 1):find("[^%w_.%%\t\n%-]"), text)
    equal(M.decode(text)[1].class, odd)
end)
local bad = {
    bad_header = "return os.execute('false')", empty = "", wrong_version = "window-memory-v2\nfoot\t800\t600\n",
    truncated = "window-memory-v1\nfoot\t800\t600", duplicate = "window-memory-v1\nfoot\t1\t1\nfoot\t2\t2\n",
    zero = "window-memory-v1\nfoot\t0\t600\n", negative = "window-memory-v1\nfoot\t-5\t600\n",
    too_big = "window-memory-v1\nfoot\t16385\t600\n", leading_zero = "window-memory-v1\nfoot\t0800\t600\n",
    decimal = "window-memory-v1\nfoot\t800.5\t600\n", huge_number = "window-memory-v1\nfoot\t" .. string.rep("9", 30) .. "\t600\n",
    blank_line = "window-memory-v1\n\n", missing_field = "window-memory-v1\nfoot\t800\n",
    extra_field = "window-memory-v1\nfoot\t800\t600\tx\n", space_key = "window-memory-v1\nfo ot\t800\t600\n",
    raw_tab_key = "window-memory-v1\nfoot\ttab\t800\t600\n", crlf = "window-memory-v1\nfoot\t800\t600\r\n",
    lowercase_escape = "window-memory-v1\nfoo%2ft\t800\t600\n", needless_escape = "window-memory-v1\n%66oot\t800\t600\n",
    stray_percent = "window-memory-v1\nfoo%\t800\t600\n", control_key = "window-memory-v1\nfoo%01\t800\t600\n",
    nul_key = "window-memory-v1\nfoo%00\t800\t600\n", injected = "window-memory-v1\n$(touch pwned)\t800\t600\n",
    huge = "window-memory-v1\n" .. string.rep("x", 131072), long_key = "window-memory-v1\n" .. string.rep("k", 129) .. "\t800\t600\n",
}
for name, text in pairs(bad) do
    check("reject " .. name, function() equal(M.decode(text), nil) end)
end
check("reject more than 200 apps", function()
    local lines = {"window-memory-v1\n"}
    for i = 1, 201 do lines[#lines + 1] = "app" .. i .. "\t800\t600\n" end
    equal(M.decode(table.concat(lines)), nil)
    lines[#lines] = nil
    equal(#M.decode(table.concat(lines)), 200)
end)
check("the state file survives a write and read, leaves no temporary behind", function()
    local path = os.tmpname()
    os.remove(path)
    equal(#M.read_state(path), 0) -- first run: no file yet
    assert(M.write_state(path, {app("foot", 1260, 668), app(GEMINI, 1001, 690)}))
    local entries = M.read_state(path)
    equal(entries[2].class, GEMINI); equal(entries[2].height, 690)
    assert(M.write_state(path, {app("foot", 1, 1)}))
    equal(#M.read_state(path), 1)
    equal(io.open(path .. ".tmp", "r"), nil)
    local file = io.open(path, "w"); file:write("not a state file"); file:close()
    local none, err = M.read_state(path)
    equal(none, nil); assert(err and err:find("not overwritten"), err)
    os.remove(path)
    local missing, why = M.write_state(path .. ".missing-dir/state", {})
    equal(missing, nil); assert(why)
end)

------------------------------------------------------------------------------------------------
-- Save and restore

check("loading changes nothing and polls nothing", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    equal(#f.dispatches, 0); equal(#f.writes, 0); equal(#f.timers, 1); equal(f:armed(), false)
    equal(#f.instance.subscriptions, 4)
end)
check("a resized window is remembered on close and restored, centred, on the next open", function()
    local f = fixture(saved())
    local w = f:open({class = GEMINI, size = {800, 600}})
    equal(#f.dispatches, 0) -- nothing remembered yet: the app's own size stands
    f:resize(w, 1001, 690)
    f:close(w)
    equal(#f.writes, 1)
    equal(M.decode(f.writes[1])[1].class, GEMINI)
    local width, height = f:size(GEMINI)
    equal(width, 1001); equal(height, 690)
    local again = f:open({class = GEMINI, size = {800, 600}})
    equal(again.size.x, 1001); equal(again.size.y, 690)
    local x, y = f:centre(1, 1001, 690)
    equal(again.at.x, x); equal(again.at.y, y)
    equal(f:dispatched("resize"), 1); equal(f:dispatched("move"), 1)
end)
check("the PWAs are separate apps even in one browser process", function()
    local f = fixture(saved())
    local gemini = f:open({class = GEMINI, pid = 12230})
    local whatsapp = f:open({class = WHATSAPP, pid = 12230})
    local browser = f:open({class = "chromium", pid = 12230})
    f:resize(gemini, 1001, 690); f:resize(whatsapp, 700, 900); f:resize(browser, 926, 1040)
    f:close(gemini); f:close(whatsapp); f:close(browser)
    local g, h = f:size(GEMINI); equal(g, 1001); equal(h, 690)
    g, h = f:size(WHATSAPP); equal(g, 700); equal(h, 900)
    g, h = f:size("chromium"); equal(g, 926); equal(h, 1040)
    equal(f:open({class = WHATSAPP}).size.x, 700)
end)
check("memory outlives the session: a new instance reads what the last one wrote", function()
    local f = fixture(saved())
    local w = f:open({class = "foot"})
    f:resize(w, 1260, 668); f:close(w)
    local g = fixture(M.decode(f.writes[#f.writes]))
    local again = g:open({class = "foot"})
    equal(again.size.x, 1260); equal(again.size.y, 668)
end)
check("the size is kept when the window reopens on the other monitor", function()
    local f = fixture(saved(app("foot", 1260, 668)))
    local w = f:open({class = "foot", monitor = 2})
    equal(w.size.x, 1260)
    local x, y = f:centre(2, 1260, 668)
    equal(w.at.x, x); equal(w.at.y, y)
end)
check("an unchanged size is not written again, a changed one is", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    local w = f:open({class = "foot"})
    f:close(w)
    equal(#f.writes, 0) -- restored and untouched: nothing new to remember
    w = f:open({class = "foot"})
    f:resize(w, 900, 650); f:close(w)
    equal(#f.writes, 1)
    equal(f:size("foot"), 900)
    w = f:open({class = "foot"})
    f:resize(w, 900, 650); f:resize(w, 1100, 800)
    f:close(w)
    equal(#f.writes, 2)
end)
check("resizing back to the app's own default size is a change worth remembering", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    local w = f:open({class = "foot", size = {800, 600}})
    f:resize(w, 800, 600); f:close(w)
    equal(f:size("foot"), 800)
end)
check("a window nobody resized leaves no entry", function()
    local f = fixture(saved())
    local w = f:open({class = "thunar"})
    f:close(w)
    equal(#f.writes, 0); equal(#f.instance.entries, 0)
end)
check("the least recently used app is dropped beyond 200", function()
    local f = fixture(saved())
    for i = 1, 201 do
        local w = f:open({class = "app" .. i})
        f:resize(w, 900, 700); f:close(w)
    end
    equal(#f.instance.entries, 200)
    equal(f:size("app1"), nil); equal(f:size("app2"), 900)
    equal(#M.decode(f.writes[#f.writes]), 200)
    -- A restore counts as use, so app2 outlives the next newcomer.
    f:close(f:open({class = "app2"}))
    local w = f:open({class = "newcomer"})
    f:resize(w, 900, 700); f:close(w)
    equal(f:size("app2"), 900); equal(f:size("app3"), nil)
end)
check("a window that closes after its class changed is still filed under its initial class", function()
    local f = fixture(saved())
    local w = f:open({class = "kate"})
    w.class = "steam_app_730"
    f:resize(w, 1286, 800); f:close(w)
    equal(f:size("kate"), 1286)
end)

------------------------------------------------------------------------------------------------
-- Clamping

check("a remembered size larger than the work area is fitted to it", function()
    local f = fixture(saved(app("big", 3000, 2000)))
    local w = f:open({class = "big"})
    -- 2560x1440 less the 62 px dock and a 14 px gap on every side.
    equal(w.size.x, 2532); equal(w.size.y, 1350)
    equal(w.at.x, -2566 + 14); equal(w.at.y, 14)
end)
check("a size from the big monitor is fitted on the laptop screen", function()
    local f = fixture(saved(app("big", 2400, 1300)))
    local w = f:open({class = "big", monitor = 2})
    equal(w.size.x, 1892); equal(w.size.y, 1052)
    equal(w.at.x, -6 + 14); equal(w.at.y, 360 + 14)
end)
check("sizes below the minimum are raised to it", function()
    local f = fixture(saved(app("tiny", 40, 30)))
    local w = f:open({class = "tiny"})
    equal(w.size.x, 200); equal(w.size.y, 120)
end)
check("scale and rotation are honoured", function()
    local f = fixture(saved(app("big", 3000, 3000)))
    f.monitors[2].width, f.monitors[2].height, f.monitors[2].scale = 3840, 2160, 2
    local w = f:open({class = "big", monitor = 2})
    equal(w.size.x, 1920 - 28); equal(w.size.y, 1080 - 28)
    f:close(w)
    f.monitors[2].width, f.monitors[2].height, f.monitors[2].scale, f.monitors[2].transform = 1920, 1080, 1, 1
    w = f:open({class = "big", monitor = 2})
    equal(w.size.x, 1080 - 28); equal(w.size.y, 1920 - 28)
end)
check("all four reservations are subtracted", function()
    local f = fixture(saved(app("big", 3000, 3000)))
    f.monitors[1].reserved = {left = 100, top = 40, right = 60, bottom = 62}
    local w = f:open({class = "big"})
    equal(w.size.x, 2560 - 160 - 28); equal(w.size.y, 1440 - 102 - 28)
    equal(w.at.x, -2566 + 100 + 14); equal(w.at.y, 40 + 14)
end)
check("a screen smaller than the minimum is never exceeded", function()
    local f = fixture(saved(app("big", 800, 600)))
    f.monitors[2].width, f.monitors[2].height = 220, 150
    local w = f:open({class = "big", monitor = 2})
    equal(w.size.x, 192); equal(w.size.y, 122)
end)
check("a monitor with no usable work area leaves the window alone", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    f.monitors[2].width, f.monitors[2].height = 20, 20
    local w = f:open({class = "foot", monitor = 2, size = {800, 600}})
    equal(#f.dispatches, 0); equal(w.size.x, 800); equal(f:armed(), false)
    f.monitors[2].scale = 0
    f:close(w)
    w = f:open({class = "foot", monitor = 2, size = {800, 600}})
    equal(#f.dispatches, 0)
end)
check("the work area helpers", function()
    equal(M.work_area(nil), nil)
    equal(M.work_area({width = 100, height = 100, scale = 0, x = 0, y = 0}), nil)
    equal(M.work_area({width = 20, height = 20, scale = 1, x = 0, y = 0}), nil)
    local area = M.work_area({width = 1000, height = 800, scale = 1, x = 10, y = 20})
    equal(area.x, 24); equal(area.y, 34); equal(area.width, 972); equal(area.width, 972); equal(area.height, 772)
    goose_ui = {gaps_out = 0}
    area = M.work_area({width = 1000, height = 800, scale = 1, x = 10, y = 20})
    goose_ui = nil
    equal(area.x, 10); equal(area.width, 1000)
end)

------------------------------------------------------------------------------------------------
-- A new window too big for its screen

check("a window taller than the work area is fitted and centred, with no memory needed", function()
    local f = fixture(saved())
    -- What Chromium asks for on the Dell: half the width, the height less 20 px, the dock unseen.
    local w = f:open({class = "chromium", size = {1265, 1420}})
    equal(w.size.x, 1265); equal(w.size.y, 1350)
    equal(w.at.x, f:centre(1, 1265, 1350)); equal(w.at.y, 14)
    f:tick(10)
    equal(w.size.y, 1350); equal(f:armed(), false)
end)
check("the Dell's size is fitted when it lands on the laptop screen", function()
    local f = fixture(saved())
    local w = f:open({class = "chromium", size = {1265, 1420}, monitor = 2})
    equal(w.size.x, 1265); equal(w.size.y, 1052)
    equal(w.at.y, 360 + 14)
end)
check("too wide alone is fitted too, and keeps its height", function()
    local f = fixture(saved())
    local w = f:open({class = "wide", size = {3000, 600}})
    equal(w.size.x, 2532); equal(w.size.y, 600)
    equal(w.at.x, -2566 + 14)
end)
check("a window that opens without focus is fitted", function()
    local f = fixture(saved())
    local other = f:open({class = "foot"})
    local w = f:open({class = "chromium", size = {1265, 1420}, unfocused = true})
    equal(w.size.y, 1350); equal(w.active, false); equal(other.active, true)
end)
check("a window that opens without focus takes no remembered size, only the fit", function()
    local f = fixture(saved(app("chromium", 1382, 1250)))
    local w = f:open({class = "chromium", size = {1265, 1420}, unfocused = true})
    equal(w.size.x, 1265); equal(w.size.y, 1350)
end)
check("a second window of an app is fitted even though it takes no remembered size", function()
    local f = fixture(saved(app("chromium", 1382, 1250)))
    local first = f:open({class = "chromium", size = {1265, 1420}})
    equal(first.size.x, 1382); equal(first.size.y, 1250)
    local second = f:open({class = "chromium", size = {1265, 1420}})
    equal(second.size.x, 1265); equal(second.size.y, 1350)
end)
check("a window that fits is not touched, up to the last pixel of the work area", function()
    local f = fixture(saved())
    f:open({class = "small", size = {800, 600}})
    f:open({class = "tall", size = {2532, 1350}})
    equal(#f.dispatches, 0); equal(f:armed(), false)
end)
check("a window exactly the size of its monitor is a borderless one and stays", function()
    local f = fixture(saved())
    local w = f:open({class = "someGame", size = {2560, 1440}})
    equal(#f.dispatches, 0); equal(w.size.x, 2560)
    local laptop = f:open({class = "someGame2", size = {1920, 1080}, monitor = 2})
    equal(#f.dispatches, 0); equal(laptop.size.x, 1920)
end)
check("a monitor-sized window from a bigger screen is not mistaken for a borderless one", function()
    local f = fixture(saved())
    local w = f:open({class = "chromium", size = {2560, 1440}, monitor = 2})
    equal(w.size.x, 1892); equal(w.size.y, 1052)
end)
check("excluded classes and pop-outs may be any size", function()
    local f = fixture(saved())
    f:open({class = "steam_app_1234", size = {3000, 2000}})
    f:open({class = "Game.exe", size = {3000, 2000}})
    f:open({class = "org.quickshell", size = {3000, 2000}})
    f:open({class = "gaggle", title = "gaggle-popout:chat:1", size = {3000, 2000}})
    equal(#f.dispatches, 0)
end)
check("tiled, fullscreen, grouped and hidden windows are not fitted", function()
    local f = fixture(saved())
    f:open({class = "a", floating = false, size = {3000, 2000}})
    f:open({class = "b", fullscreen = 1, size = {3000, 2000}})
    f:open({class = "c", group = {}, size = {3000, 2000}})
    f:open({class = "d", hidden = true, size = {3000, 2000}})
    equal(#f.dispatches, 0)
end)
check("an X11 window without focus may be a popup and stays; with focus it is fitted", function()
    local f = fixture(saved())
    local other = f:open({class = "foot"})
    local popup = f:open({class = "x11app", size = {1000, 1420}, unfocused = true, xwayland = true})
    equal(#f.dispatches, 0); equal(popup.size.y, 1420)
    local main = f:open({class = "x11main", size = {1000, 1420}, xwayland = true})
    equal(main.size.y, 1350); equal(main.active, true); equal(other.active, false)
end)
check("a fitted window that nobody resized leaves nothing behind", function()
    local f = fixture(saved())
    local w = f:open({class = "chromium", size = {1265, 1420}})
    f:tick(10)
    f:close(w)
    equal(#f.writes, 0); equal(f:size("chromium"), nil)
end)
check("a fitted window the user resized is remembered as usual", function()
    local f = fixture(saved())
    local w = f:open({class = "chromium", size = {1265, 1420}})
    f:tick(10)
    f:resize(w, 1100, 900)
    f:close(w)
    equal(f:size("chromium"), 1100)
end)
check("a client insisting on its minimum is not fought", function()
    local f = fixture(saved())
    local w = f:open({class = "stubborn", size = {1000, 1420}})
    equal(w.size.y, 1350)
    local dispatches = #f.dispatches
    f:commit(w, 1000, 1400)
    f:tick(10)
    equal(w.size.y, 1400); equal(#f.dispatches, dispatches); equal(f:armed(), false)
end)
check("a dock that reserves its edge after the window opened fits it again", function()
    local f = fixture(saved())
    f.monitors[1].reserved = {top = 0, right = 0, bottom = 0, left = 0}
    local w = f:open({class = "chromium", size = {1265, 1420}})
    equal(w.size.y, 1412)
    f.monitors[1].reserved = {top = 0, right = 0, bottom = 62, left = 0}
    f:tick()
    equal(w.size.y, 1350); equal(w.at.y, 14)
end)
check("fitting again does not count as the window having had focus", function()
    local f = fixture(saved())
    f.monitors[1].reserved = {top = 0, right = 0, bottom = 0, left = 0}
    f:open({class = "foot"})
    local w = f:open({class = "chromium", size = {1265, 1420}, unfocused = true})
    f.monitors[1].reserved = {top = 0, right = 0, bottom = 62, left = 0}
    f:tick()
    f:resize(w, 1100, 900)
    f:close(w)
    equal(f:size("chromium"), nil)
end)

------------------------------------------------------------------------------------------------
-- Exclusions

local function never_restored(class, spec)
    local f = fixture(saved(app(class, 1000, 700)))
    spec = spec or {}
    spec.class = class
    local w = f:open(spec)
    equal(#f.dispatches, 0)
    equal(f:armed(), false)
    return f, w
end
local function never_saved(class, spec, change)
    local f = fixture(saved())
    spec = spec or {}
    spec.class = class
    local w = f:open(spec)
    if change then change(f, w) else f:resize(w, 1000, 700) end
    f:close(w)
    equal(#f.writes, 0); equal(#f.instance.entries, 0)
end
for _, class in ipairs({"steam_app_230410", "steam_app_1", "steam", "Steam", "warframe.x64.exe", "Warframe", "Setup.EXE", "org.quickshell",
    "goose-notes", "xhr1s-dictation-preview", "xdg-desktop-portal-gtk", "org.freedesktop.impl.portal.desktop.gtk",
    "hyprpolkitagent", "polkit-gnome-authentication-agent-1", "org.kde.polkit-kde-authentication-agent-1",
    "pinentry-gtk-2", "gcr-prompter", "zenity", "kdialog", "yad", "XDG-Desktop-Portal-Gtk"}) do
    check("never restored or remembered: " .. class, function()
        never_restored(class)
        never_saved(class)
    end)
end
check("a window tagged game (games.lua) is never restored or remembered, whatever its class", function()
    for _, tags in ipairs({{"game*"}, {"game"}, {"floating*", "game*"}}) do
        never_restored("cs2", {tags = tags})
        never_saved("cs2", {tags = tags})
    end
end)
check("other tags do not exclude an app", function()
    local f = fixture(saved(app("cs2", 1000, 700)))
    equal(f:open({class = "cs2", tags = {"floating*", "gamer*"}}).size.x, 1000)
end)
check("look-alike classes are ordinary apps", function()
    for _, class in ipairs({"steamy", "steam_app", "mesa", "exe", "quickshell", "goose-notes-extra", "foot"}) do
        local f = fixture(saved(app(class, 1000, 700)))
        equal(f:open({class = class}).size.x, 1000)
    end
end)
check("windows without a usable class are left alone", function()
    for _, class in ipairs({"", "has\ttab", "new\nline", string.rep("k", 129)}) do
        never_restored(class)
        never_saved(class)
    end
    local f = fixture(saved())
    local w = f:open({class = ""})
    w.initial_class = nil
    f:emit("window.close", w)
    equal(#f.writes, 0)
end)
check("fullscreen and maximized windows are not restored into or remembered", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    for _, mode in ipairs({1, 2}) do
        local w = f:open({class = "foot", fullscreen = mode})
        equal(#f.dispatches, 0); f:close(w)
    end
    never_saved("foot", nil, function(_, w)
        f:resize(w, 1000, 700); w.fullscreen = 2; w.size = {x = 2560, y = 1440}
    end)
    never_saved("foot", nil, function(_, w) f:resize(w, 1000, 700); w.fullscreen = 1 end)
end)
check("a window closed while fullscreen keeps the size remembered before", function()
    local f = fixture(saved())
    local w = f:open({class = "foot"})
    f:resize(w, 1000, 700); f:close(w)
    w = f:open({class = "foot"})
    f:resize(w, 900, 600); w.fullscreen = 2; w.size = {x = 2560, y = 1440}
    f:close(w)
    equal(f:size("foot"), 1000); equal(#f.writes, 1)
end)
check("the PWAs' client fullscreen state does not hide a normal window", function()
    local f = fixture(saved())
    local w = f:open({class = GEMINI})
    w.fullscreen_client = 2 -- fullscreen_state "0 2": the app believes it is maximized
    f:resize(w, 1001, 690); f:close(w)
    equal(f:size(GEMINI), 1001)
    local again = f:open({class = GEMINI})
    again.fullscreen_client = 2
    equal(again.size.x, 1001)
end)
check("tiled windows are neither restored nor remembered", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    local w = f:open({class = "foot", floating = false})
    equal(#f.dispatches, 0)
    f:resize(w, 640, 480); f:close(w)
    equal(#f.writes, 0)
    never_saved("foot", {floating = false})
    -- Tiled when it closes, floating when it opened: its tiled size is the layout's, not the user's.
    never_saved("foot", nil, function(_, win) f:resize(win, 1000, 700); win.floating = false end)
end)
check("grouped and hidden windows are left alone", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    f:open({class = "foot", group = {}})
    f:open({class = "foot2", hidden = true})
    equal(#f.dispatches, 0)
    never_saved("foot", {group = {}})
end)
check("sizes under the minimum are not remembered", function()
    never_saved("popup", nil, function(f, w) f:resize(w, 199, 400) end)
    never_saved("popup", nil, function(f, w) f:resize(w, 400, 119) end)
    never_saved("popup", nil, function(f, w) f:resize(w, 30, 30) end)
    local f = fixture(saved())
    local w = f:open({class = "small"})
    f:resize(w, 200, 120); f:close(w)
    equal(f:size("small"), 200)
end)
check("a window that fills its monitor is borderless fullscreen, not a size", function()
    never_saved("game", nil, function(f, w) f:resize(w, 2560, 1440) end)
    never_saved("game", {monitor = 2}, function(f, w) f:resize(w, 1920, 1080) end)
    never_saved("game", {monitor = 2}, function(f, w) f:resize(w, 1919, 1079) end)
    local f = fixture(saved())
    local w = f:open({class = "almost", monitor = 2})
    f:resize(w, 1892, 1052); f:close(w)
    equal(f:size("almost"), 1892) -- the work area, not the monitor
    never_saved("huge", nil, function(f, w) f:resize(w, 20000, 700) end)
end)
check("a window with no geometry or no monitor is skipped without error", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    local w = f:open({class = "foot", silent = true})
    w.at = nil
    f:emit("window.open", w)
    f:emit("window.close", w)
    w = f:open({class = "foot", silent = true})
    w.monitor = nil
    f:emit("window.open", w)
    f:emit("window.close", w)
    equal(#f.dispatches, 0); equal(#f.writes, 0)
    f:emit("window.open", nil); f:emit("window.close", nil)
    f:emit("window.open", {}); f:emit("window.close", {})
end)
check("the agent sidebar's squeezed rectangle is never remembered", function()
    local f = fixture(saved())
    local w = f:open({class = "foot", size = {1000, 700}})
    -- workspace-layout.lua squeezes the width and keeps the original in entries[id].before.
    goose_agent_workspace = {entries = {[w.stable_id] = {before = {w.at.x, w.at.y, 1000, 700}}}}
    f:resize(w, 800, 700)
    goose_agent_workspace.entries[w.stable_id].after = {w.at.x, w.at.y, w.size.x, w.size.y}
    f:close(w)
    goose_agent_workspace = nil
    equal(#f.writes, 0) -- 1000x700 is what it appeared with: nothing changed
    w = f:open({class = "foot", size = {1000, 700}})
    goose_agent_workspace = {entries = {[w.stable_id] = {before = {w.at.x, w.at.y, 1000, 700}}}}
    f:resize(w, 800, 700)
    goose_agent_workspace.entries[w.stable_id].after = {w.at.x, w.at.y, w.size.x, w.size.y}
    f:resize(w, 900, 700) -- the user then resized it themselves: that is theirs
    f:close(w)
    goose_agent_workspace = nil
    equal(f:size("foot"), 900)
    -- Squeezed and then closed at the squeezed size, having been resized before the sidebar opened.
    w = f:open({class = "thunar", size = {800, 600}})
    f:resize(w, 1100, 700)
    goose_agent_workspace = {entries = {[w.stable_id] = {before = {w.at.x, w.at.y, 1100, 700}}}}
    f:resize(w, 900, 700)
    goose_agent_workspace.entries[w.stable_id].after = {w.at.x, w.at.y, w.size.x, w.size.y}
    f:close(w)
    goose_agent_workspace = nil
    equal(f:size("thunar"), 1100)
    -- Junk in the foreign global is ignored.
    for _, junk in ipairs({"x", {entries = "x"}, {entries = {[1] = "x"}}, {entries = {[1] = {before = 1, after = {}}}}}) do
        goose_agent_workspace = junk
        w = f:open({class = "thunar"})
        f:resize(w, 1234, 700); f:close(w)
        equal(f:size("thunar"), 1234)
    end
    goose_agent_workspace = nil
end)

check("a window that never had focus is not restored: a toast must not inherit the main window's size", function()
    local f = fixture(saved(app("toasty", 1000, 700)))
    local toast = f:open({class = "toasty", size = {360, 120}, unfocused = true})
    equal(#f.dispatches, 0); equal(toast.size.x, 360); equal(f:armed(), false)
    f:close(toast)
    -- A silently launched window is not active either.
    f:open({class = "toasty", silent = true})
    equal(#f.dispatches, 0)
end)
check("a window that never had focus is not remembered, one focused later is", function()
    local f = fixture(saved())
    local toast = f:open({class = "toasty", size = {360, 120}, unfocused = true})
    f:resize(toast, 400, 200); f:close(toast)
    equal(#f.writes, 0)
    local helper = f:open({class = "helper", unfocused = true})
    f:focus(helper)
    f:resize(helper, 900, 700); f:close(helper)
    equal(f:size("helper"), 900)
    -- A focus event for something else, or for nothing, changes nothing.
    local other = f:open({class = "other", unfocused = true})
    f:focus(f:open({class = "third"}))
    f:emit("window.active", nil); f:emit("window.active", {}); f:emit("window.active", other)
    f:resize(other, 900, 700); f:close(other)
    equal(f:size("other"), nil)
end)
check("a window already open before the first load counts as the user's own", function()
    local f = fixture(saved())
    local w = f:open({class = "foot", unfocused = true})
    f.instance:stop()
    f.instance = nil
    f:start()
    f:resize(w, 1100, 750); f:close(w)
    equal(f:size("foot"), 1100)
end)

------------------------------------------------------------------------------------------------
-- Several windows of one app

check("a second window of an app is not restored: it would sit exactly on the first", function()
    local f = fixture(saved(app("thunar", 1000, 700)))
    local first = f:open({class = "thunar", size = {800, 600}})
    equal(first.size.x, 1000)
    local dispatches = #f.dispatches
    local second = f:open({class = "thunar", size = {800, 600}})
    equal(#f.dispatches, dispatches); equal(second.size.x, 800)
    equal(f:armed(), true) -- only the first window is still settling
    f:tick(10)
    equal(f:armed(), false)
end)
check("the last window to close speaks for the app", function()
    local f = fixture(saved())
    local first = f:open({class = "thunar"})
    local second = f:open({class = "thunar"})
    f:resize(first, 1000, 700); f:resize(second, 900, 650)
    f:close(first)
    equal(#f.writes, 0)
    f:close(second)
    equal(#f.writes, 1); equal(f:size("thunar"), 900)
    first, second = f:open({class = "thunar"}), f:open({class = "thunar"})
    f:resize(first, 1000, 700); f:resize(second, 900, 650)
    f:close(second)
    equal(#f.writes, 1)
    f:close(first)
    equal(#f.writes, 2); equal(f:size("thunar"), 1000)
end)
check("a resized dialog does not overwrite its parent's size", function()
    local f = fixture(saved(app("chromium", 926, 1040)))
    local main = f:open({class = "chromium", size = {800, 600}})
    equal(main.size.x, 926)
    local dialog = f:open({class = "chromium", size = {640, 480}})
    equal(dialog.size.x, 640)
    f:resize(dialog, 700, 500)
    f:close(dialog)
    equal(#f.writes, 0)
    f:resize(main, 1000, 1000)
    f:close(main)
    equal(f:size("chromium"), 1000)
end)
check("windows of other apps never count as siblings", function()
    local f = fixture(saved(app("thunar", 1000, 700)))
    f:open({class = "foot"})
    f:open({class = GEMINI})
    equal(f:open({class = "thunar"}).size.x, 1000)
end)
check("a window that reopens after every sibling closed is the first again", function()
    local f = fixture(saved(app("thunar", 1000, 700)))
    local a, b = f:open({class = "thunar"}), f:open({class = "thunar"})
    f:close(a); f:close(b)
    equal(f:open({class = "thunar", size = {800, 600}}).size.x, 1000)
end)

------------------------------------------------------------------------------------------------
-- Settling

check("a restore arms the one timer, which disarms itself after a bounded time", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    equal(f:armed(), false)
    f:open({class = "foot"})
    equal(f:armed(), true); equal(#f.timers, 1)
    local dispatches = #f.dispatches
    f:tick(9)
    equal(f:armed(), true)
    f:tick(1)
    equal(f:armed(), false)
    equal(#f.dispatches, dispatches) -- nothing moved: nothing to correct
end)
check("a window already at the remembered size and place is not touched or watched", function()
    local f = fixture(saved(app("foot", 800, 600)))
    f:open({class = "foot", size = {800, 600}})
    equal(#f.dispatches, 0); equal(f:armed(), false)
end)
check("a panel reserving its edge after the window opened re-fits it", function()
    local f = fixture(saved(app("big", 3000, 2000)))
    f.monitors[1].reserved.bottom = 0
    local w = f:open({class = "big"})
    equal(w.size.y, 1440 - 28)
    f.monitors[1].reserved.bottom = 62 -- the dock appears
    f:tick()
    equal(w.size.x, 2532); equal(w.size.y, 1350)
    equal(w.at.y, 14)
    local resizes = f:dispatched("resize")
    f:tick(9)
    equal(f:dispatched("resize"), resizes) -- one correction, then stable
    equal(f:armed(), false)
end)
check("the panel arriving moves a window that fits as it was, centred anew", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    f.monitors[1].reserved.bottom = 0
    local w = f:open({class = "foot"})
    local before = w.at.y
    f.monitors[1].reserved.bottom = 62
    f:tick()
    equal(w.size.x, 1000); equal(w.size.y, 700)
    local _, y = f:centre(1, 1000, 700)
    equal(w.at.y, y); assert(w.at.y ~= before)
end)
check("a user who moves the window during the settle is never fought", function()
    local f = fixture(saved(app("big", 3000, 2000)))
    f.monitors[1].reserved.bottom = 0
    local w = f:open({class = "big"})
    w.at = {x = w.at.x + 300, y = w.at.y + 40} -- dragged
    f.monitors[1].reserved.bottom = 62
    local dispatches = #f.dispatches
    f:tick()
    equal(#f.dispatches, dispatches)
    equal(f:armed(), false)
    equal(w.size.y, 1440 - 28) -- left as the user has it
end)
check("a user who resizes during the settle keeps the size, and it is what gets remembered", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    local w = f:open({class = "foot"})
    f.monitors[1].reserved.bottom = 0
    f:resize(w, 1200, 900) -- keyboard resizes keep the centre; still not the size we set
    f:tick()
    equal(w.size.x, 1200); equal(w.size.y, 900)
    f:tick(9)
    equal(w.size.x, 1200)
    equal(f:armed(), false)
    f:close(w)
    equal(f:size("foot"), 1200)
end)
check("a client enforcing its minimum size is accepted, not argued with", function()
    local f = fixture(saved(app("foot", 500, 300)))
    local w = f:open({class = "foot"})
    f:commit(w, 640, 400)
    local dispatches = #f.dispatches
    f:tick(10)
    equal(#f.dispatches, dispatches)
    equal(w.size.x, 640); equal(w.size.y, 400)
    local x, y = f:centre(1, 640, 400)
    assert(math.abs(w.at.x - x) <= 1 and math.abs(w.at.y - y) <= 1) -- still centred: the clamp keeps the centre
    equal(f:armed(), false)
end)
check("a window that leaves its context stops being watched", function()
    local function stops(change)
        local f = fixture(saved(app("big", 3000, 2000)))
        f.monitors[1].reserved.bottom = 0
        local w = f:open({class = "big"})
        change(f, w)
        f.monitors[1].reserved.bottom = 62
        local dispatches = #f.dispatches
        f:tick()
        equal(#f.dispatches, dispatches); equal(f:armed(), false)
    end
    stops(function(_, w) w.fullscreen = 1 end)
    stops(function(_, w) w.floating = false end)
    stops(function(f, w) w.monitor = f.monitors[2] end)
    stops(function(_, w) w.workspace = {id = 2} end)
    stops(function(_, w) w.mapped = false end)
    stops(function(f, w) for i, o in ipairs(f.windows) do if o == w then table.remove(f.windows, i) end end end)
    stops(function(_, w) w.address = "0xdead" end) -- the address now belongs to nothing known
    stops(function(_, w) w.pid = w.pid + 1 end)
    stops(function(_, w) w.stable_id = w.stable_id + 100 end)
    stops(function(_, w) w.initial_class = "other" end)
end)
check("a window that closes during the settle disarms the timer", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    local w = f:open({class = "foot"})
    equal(f:armed(), true)
    f:close(w)
    equal(f:armed(), false)
end)
check("the timer follows several windows at once and stops with the last", function()
    local f = fixture(saved(app("foot", 1000, 700), app("thunar", 900, 650)))
    local a, b = f:open({class = "foot"}), f:open({class = "thunar"})
    f:close(a)
    equal(f:armed(), true)
    f:close(b)
    equal(f:armed(), false)
    equal(#f.timers, 1)
end)
check("a failing dispatch gives up quietly", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    local real = f.hl.dispatch
    f.hl.dispatch = function() return {ok = false, error = "no"} end
    local w = f:open({class = "foot"})
    equal(w.size.x, 800); equal(f:armed(), false)
    f.hl.dispatch = function() return false end
    f:open({class = "foot"})
    f.hl.dispatch = real
    f:close(w)
end)
check("a re-mapped window starts over", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    local w = f:open({class = "foot"})
    f:emit("window.close", w)
    equal(f:armed(), false)
    w.size, w.at = {x = 800, y = 600}, {x = 0, y = 0}
    f:emit("window.open", w)
    equal(w.size.x, 1000); equal(f:armed(), true)
end)

------------------------------------------------------------------------------------------------
-- Bad or unwritable state

check("a state file that cannot be read stays untouched, and memory lasts the session", function()
    local f = fixture(nil, "Invalid window memory header or size; state was not overwritten.")
    equal(f.instance.error, "Invalid window memory header or size; state was not overwritten.")
    local w = f:open({class = "foot"})
    f:resize(w, 1200, 800); f:close(w)
    equal(#f.writes, 0)
    equal(f:open({class = "foot"}).size.x, 1200)
    f.instance:snapshot()
    equal(#f.writes, 0)
end)
check("a failing write is reported and the session goes on", function()
    local f = fixture(saved())
    f.instance:stop()
    local fails = true
    f.instance = M.start({hl = f.hl, state_path = "test", read = function() return {} end,
        write = function() if fails then return nil, "disk full" end return true end})
    local w = f:open({class = "foot"})
    f:resize(w, 1200, 800); f:close(w)
    equal(f.instance.error, "disk full")
    equal(f:open({class = "foot"}).size.x, 1200)
    fails = false
    w = f:open({class = "thunar"}); f:resize(w, 900, 700); f:close(w)
    equal(f.instance.error, nil)
end)
check("an unreadable file is not mistaken for a first run", function()
    local path = os.tmpname()
    local file = io.open(path, "w"); file:write("window-memory-v1\nfoot\t0\t0\n"); file:close()
    local f = fixture(saved())
    f.instance:stop()
    local before = io.open(path):read("a")
    local instance = M.start({hl = f.hl, state_path = path})
    assert(instance.error)
    local w = f:open({class = "foot"})
    f:resize(w, 1200, 800); f:close(w)
    equal(io.open(path):read("a"), before)
    instance:stop()
    os.remove(path); os.remove(path .. ".tmp")
end)

------------------------------------------------------------------------------------------------
-- Session end, reload and stop

check("exit records windows still open: the most recently focused of each app", function()
    local f = fixture(saved(app("thunar", 700, 500)))
    local foot = f:open({class = "foot"})
    local old = f:open({class = "kate"})
    local recent = f:open({class = "kate"})
    local gemini = f:open({class = GEMINI})
    local game = f:open({class = "steam_app_230410"})
    local untouched = f:open({class = "mpv"})
    local tiled = f:open({class = "tiledapp", floating = false})
    f:resize(foot, 1260, 668); f:resize(old, 500, 500); f:resize(recent, 1100, 800)
    f:resize(gemini, 1001, 690); f:resize(game, 1000, 700); f:resize(tiled, 600, 600)
    f:emit("hyprland.shutdown")
    equal(#f.writes, 1)
    local entries = M.decode(f.writes[1])
    local names = {}
    for _, e in ipairs(entries) do names[#names + 1] = e.class end
    -- Least recently focused first, so the app in use ends up the most recently used.
    equal(table.concat(names, ","), "thunar,foot,kate," .. GEMINI)
    equal(entries[3].width, 1100)
    f:close(untouched)
    -- Nothing changed since: exiting twice writes nothing more.
    f:emit("hyprland.shutdown")
    equal(#f.writes, 1)
end)
check("exit with nothing worth keeping writes nothing", function()
    local f = fixture(saved())
    f:open({class = "foot"})
    f:emit("hyprland.shutdown")
    equal(#f.writes, 0)
end)
check("reload: the old instance stops and the new one keeps what the old knew of its windows", function()
    local f = fixture(saved())
    local w = f:open({class = "foot"})
    local old = f.instance
    f:start({previous = old})
    equal(old.stopped, true)
    equal(#f.timers, 2); equal(f.timers[1].enabled, false)
    f:close(w) -- never resized since it opened: the new instance knows that from the old one
    equal(#f.writes, 0)
    w = f:open({class = "foot"})
    local current = f.instance
    f:start({previous = current})
    f:resize(w, 1200, 800); f:close(w)
    equal(#f.writes, 1)
end)
check("reload keeps whether a window ever had focus", function()
    local f = fixture(saved())
    local toast = f:open({class = "toasty", unfocused = true})
    f:start({previous = f.instance})
    f:resize(toast, 500, 300); f:close(toast)
    equal(#f.writes, 0)
end)
check("reload without the old instance's knowledge still remembers a window it cannot judge", function()
    local f = fixture(saved())
    local w = f:open({class = "foot"})
    f.instance:stop()
    f:start()
    f:close(w)
    equal(#f.writes, 1) -- unknown history counts as changed: the user's last look is the best guess
end)
check("reload: a previous instance from before the update is accepted", function()
    local f = fixture(saved())
    f.instance:stop()
    local stopped = false
    f:start({previous = {stop = function() stopped = true end}}) -- an older version: no born, no stopped flag
    equal(stopped, true)
    f.instance:stop()
    f:start({previous = {stopped = true, stop = function() error("already stopped") end}})
    equal(f.instance.stopped, false)
end)
check("stop cancels pending work and listeners", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    local w = f:open({class = "foot"})
    equal(f:armed(), true)
    f.instance:stop()
    equal(f:armed(), false)
    equal(next(f.events), nil); equal(f.instance.stopped, true)
    f:tick(3)
    -- A listener the compositor had already queued is ignored too.
    f.instance:opened(f:open({class = "foot", silent = true}))
    f.instance:closed(w); f.instance:snapshot()
    equal(#f.writes, 0)
    f.instance:stop()
end)
check("a conversation pop-out is neither restored nor remembered, and is no sibling of the main window", function()
    local popout = "gaggle-popout:person:12"
    local f = fixture(saved(app("gaggle", 1000, 700)))
    -- Opened while the main window sits in the tray: it keeps its own size, not the app's remembered one.
    local p = f:open({class = "gaggle", title = popout, size = {400, 700}})
    equal(p.size.x, 400)
    equal(#f.dispatches, 0)
    f:resize(p, 420, 700); f:close(p)
    equal(#f.writes, 0)
    equal(f:size("gaggle"), 1000)
    -- Closing last (the main window left first) does not leave 400x700 as the app's size.
    local main = f:open({class = "gaggle", size = {900, 650}})
    local q = f:open({class = "gaggle", title = popout})
    f:close(main)
    f:close(q)
    equal(#f.writes, 0)
    equal(f:size("gaggle"), 1000)
    -- The main window opening while a pop-out is open is still the app's first window: restored, and remembered when it closes.
    local g = fixture(saved(app("gaggle", 1000, 700)))
    local open = g:open({class = "gaggle", title = popout, size = {400, 700}})
    local m = g:open({class = "gaggle", size = {800, 600}})
    equal(m.size.x, 1000)
    g:resize(m, 1100, 800); g:close(m)
    equal(g:size("gaggle"), 1100)
    -- A snapshot at exit sees only the main window.
    g:close(open)
    equal(M.app_key({initial_class = "gaggle", initial_title = popout}), nil)
    equal(M.app_key({initial_class = "gaggle", initial_title = "Gaggle"}), "gaggle")
end)
check("no polling at rest", function()
    local f = fixture(saved(app("foot", 1000, 700)))
    equal(f:armed(), false)
    f:tick(5)
    equal(#f.dispatches, 0)
    f:open({class = "fresh"})
    equal(f:armed(), false)
    f:tick(5)
    equal(#f.dispatches, 0)
end)
check("a start without a state path is refused", function()
    local f = fixture(saved())
    assert(not pcall(M.start, {hl = f.hl}))
end)
check("the encoder refuses what the decoder would", function()
    assert(not pcall(M.encode, {app("foot", 0, 600)}))
    assert(not pcall(M.encode, {app("", 800, 600)}))
    assert(not pcall(M.encode, {app("foot", 800, 600), app("foot", 900, 700)}))
    assert(not pcall(M.encode, {{class = "foot", width = 800.5, height = 600}}))
    local many = {}
    for i = 1, 201 do many[i] = app("app" .. i, 800, 600) end
    assert(not pcall(M.encode, many))
end)

print(tests .. " window memory checks passed")
