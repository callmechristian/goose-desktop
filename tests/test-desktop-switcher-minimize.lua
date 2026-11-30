-- desktop-switcher.lua (Alt+Tab) against a scripted Hyprland: no compositor is contacted. (minimized windows)
--     lua5.4 tests/test-desktop-switcher-minimize.lua home/.config/hypr/desktop-switcher.lua
-- The module reads the global hl, which each fixture sets up before start(). Its payload is the contract
-- with the shell, goose-switcher:<monitor>;<selected>;<addresses>, unchanged by minimize: the shell works
-- out "minimized" from each window's workspace itself.
local M = dofile(arg[1] or "desktop-switcher.lua")
local SPECIAL = "special:goose-minimized"
local tests = 0
local function check(name, fn)
    fn(); tests = tests + 1; print("PASS " .. name)
end
local function equal(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end
local function same(actual, expected)
    for i = 1, math.max(#actual, #expected) do
        assert(actual[i] == expected[i], "differs at " .. i .. ": " .. tostring(actual[i]) .. " ~= "
            .. tostring(expected[i]) .. " (got {" .. table.concat(actual, ", ") .. "})")
    end
end

local function fixture()
    local f = {binds = {}, handlers = {}, dispatched = {}, payloads = {}, windows = {}, submap = "", next_id = 1}
    local defining -- the submap whose body is registering binds
    hl = {
        bind = function(keys, action, options)
            f.binds[#f.binds + 1] = {keys = keys, action = action, options = options or {}, submap = defining}
        end,
        define_submap = function(name, body) defining = name; body(); defining = nil end,
        on = function(event, callback)
            f.handlers[event] = callback
            return {remove = function() f.handlers[event] = nil end}
        end,
        dsp = {
            event = function(text) return {kind = "event", text = text} end,
            submap = function(name) return {kind = "submap", name = name} end,
            focus = function(values) return {kind = "focus", values = values} end,
        },
        -- A submap change is announced to keybinds.submap from inside the dispatch.
        dispatch = function(action)
            f.dispatched[#f.dispatched + 1] = action
            if action.kind == "event" then f.payloads[#f.payloads + 1] = action.text end
            if action.kind == "submap" then
                f.submap = action.name == "reset" and "" or action.name
                if f.handlers["keybinds.submap"] then f.handlers["keybinds.submap"](f.submap) end
            end
            return {ok = true}
        end,
        get_active_window = function() return f.active end,
        get_active_monitor = function() return {name = "HDMI-A-1"} end,
        get_windows = function() return {table.unpack(f.windows)} end,
    }
    f.switcher = M.start()
    -- A window as Hyprland reports it; `minimized` puts it on the minimize workspace, `seq` tags it.
    function f:window(spec)
        local id = f.next_id
        f.next_id = id + 1
        local w = {address = string.format("0x5566e2%06x", id * 0x100), mapped = spec.mapped ~= false,
            hidden = spec.hidden or false, focus_history_id = spec.history or -1, tags = spec.tags or {},
            class = spec.class or "foot", title = spec.title,
            workspace = {id = spec.workspace or 2, name = tostring(spec.workspace or 2), special = false}}
        if spec.minimized then w.workspace = {id = -98, name = SPECIAL, special = true} end
        if spec.special then w.workspace = {id = -97, name = spec.special, special = true} end
        if spec.seq then
            w.tags = {string.format("goose-minimized:%d:w2:HDMI-A-1:-1748:377:924:624:0:0:d:0", spec.seq)}
        end
        f.windows[#f.windows + 1] = w
        return w
    end
    -- A key goes to the binds of the submap in force, and to the universal ones.
    function f:press(keys)
        for _, bind in ipairs(f.binds) do
            if bind.keys == keys and (bind.submap == (f.submap ~= "" and f.submap or nil) or bind.options.submap_universal) then
                assert(bind.action() == nil, keys .. " answered a value")
                return
            end
        end
        error("nothing bound to " .. keys .. " in submap '" .. f.submap .. "'")
    end
    -- The last payload: the monitor, the selected address and the list.
    function f:shown()
        local monitor, selected, list = f.payloads[#f.payloads]:match("^goose%-switcher:([^;]*);([^;]*);(.*)$")
        local addresses = {}
        for address in list:gmatch("[^,]+") do addresses[#addresses + 1] = address end
        return monitor, selected, addresses
    end
    function f:focused()
        local out = {}
        for _, action in ipairs(f.dispatched) do
            if action.kind == "focus" then out[#out + 1] = action.values.window.address end
        end
        return out
    end
    return f
end
local function addresses(...)
    local out = {}
    for _, w in ipairs({...}) do out[#out + 1] = w.address end
    return out
end
-- A desktop_minimize that records what it is asked to restore.
local function minimize_stub()
    local restored = {}
    desktop_minimize = {restore = function(w, ...)
        assert(select("#", ...) == 0, "restore takes the window alone")
        restored[#restored + 1] = w.address
        return true
    end}
    return restored
end

-- The scene: three live windows, three minimized ones (one without a record) and windows Alt+Tab never shows.
local function scene()
    local f = fixture()
    local w = {}
    w.c = f:window({history = 1})
    w.m3 = f:window({minimized = true, seq = 3, history = 3})
    w.a = f:window({history = 0})
    w.untagged = f:window({minimized = true, history = 4})
    w.b = f:window({history = 2, workspace = 1})
    w.m7 = f:window({minimized = true, seq = 7, history = 5})
    f:window({hidden = true, history = 6})
    f:window({special = "special:scratch", history = 7})
    f:window({mapped = false})
    f:window({minimized = true, mapped = false, seq = 9})
    f.active = w.a
    return f, w
end

check("live windows by recent use, then minimized ones, the most recently minimized first, those without a record last", function()
    local f, w = scene()
    f:press("ALT + Tab")
    local monitor, selected, list = f:shown()
    equal(monitor, "HDMI-A-1"); equal(selected, w.c.address)
    same(list, addresses(w.a, w.c, w.b, w.m7, w.m3, w.untagged))
    equal(f.submap, "goose-window-switcher")
end)
check("committing on a minimized window restores it through window-minimize.lua, never by focusing it", function()
    local f, w = scene()
    local restored = minimize_stub()
    f:press("ALT + Tab"); f:press("ALT + Tab"); f:press("ALT + Tab")
    local _, selected = f:shown()
    equal(selected, w.m7.address)
    f:press("Alt_L")
    same(restored, {w.m7.address}); same(f:focused(), {})
    equal(f.payloads[#f.payloads], "goose-switcher:HDMI-A-1;;"); equal(f.submap, ""); equal(#f.switcher.order, 0)
    desktop_minimize = nil
end)
check("committing on a live window focuses it, as before", function()
    local f, w = scene()
    local restored = minimize_stub()
    f:press("ALT + Tab")
    f:press("Return")
    same(f:focused(), {w.c.address}); same(restored, {})
    desktop_minimize = nil
end)
check("without window-minimize.lua loaded a minimized window is never focused", function()
    local f, w = scene()
    desktop_minimize = nil
    f:press("ALT + SHIFT + Tab") -- backwards from a: the last one, the untagged minimized window
    local _, selected = f:shown()
    equal(selected, w.untagged.address)
    f:press("Alt_L")
    same(f:focused(), {})
    equal(f.payloads[#f.payloads], "goose-switcher:HDMI-A-1;;")
    desktop_minimize = {} -- one without restore() is no better
    f:press("ALT + SHIFT + Tab"); f:press("Alt_L")
    same(f:focused(), {})
    desktop_minimize = nil
end)
check("a restore that fails still closes the switcher", function()
    local f = scene()
    desktop_minimize = {restore = function() error("boom") end}
    f:press("ALT + SHIFT + Tab")
    f:press("Alt_L")
    equal(f.payloads[#f.payloads], "goose-switcher:HDMI-A-1;;"); equal(f.submap, ""); equal(#f.switcher.order, 0)
    desktop_minimize = nil
end)
check("Escape cancels: nothing is focused or restored", function()
    local f = scene()
    local restored = minimize_stub()
    f:press("ALT + SHIFT + Tab")
    f:press("Escape")
    same(restored, {}); same(f:focused(), {})
    f:press("Alt_L") -- the release after a cancel does nothing more
    same(restored, {}); equal(#f.switcher.order, 0)
    desktop_minimize = nil
end)
check("one live window and one minimized window are enough to switch", function()
    local f = fixture()
    local a = f:window({history = 0})
    local m = f:window({minimized = true, seq = 1, history = 1})
    f.active = a
    local restored = minimize_stub()
    f:press("ALT + Tab")
    local _, selected, list = f:shown()
    same(list, addresses(a, m)); equal(selected, m.address)
    f:press("Alt_L")
    same(restored, {m.address})
    desktop_minimize = nil
    -- A single window, live or minimized, is nothing to switch between.
    local g = fixture()
    g.active = g:window({history = 0})
    g:press("ALT + Tab")
    equal(#g.payloads, 0); equal(g.submap, "")
end)
check("with no window focused, the first press selects the first window and Shift the last", function()
    local f, w = scene()
    f.active = nil -- the last window of a workspace was minimized, nothing took the focus
    f:press("ALT + Tab")
    local _, selected = f:shown()
    equal(selected, w.a.address)
    f:press("Escape")
    f:press("ALT + SHIFT + Tab")
    _, selected = f:shown()
    equal(selected, w.untagged.address)
end)
check("a window that goes away while the switcher is open is skipped", function()
    local f, w = scene()
    f:press("ALT + Tab"); f:press("ALT + Tab") -- b
    -- m7 and m3 close: their objects read nil from now on (LuaWindow.cpp windowIndex).
    for key in pairs(w.m7) do w.m7[key] = nil end
    for key in pairs(w.m3) do w.m3[key] = nil end
    f:press("ALT + Tab")
    local _, selected, list = f:shown()
    equal(selected, w.untagged.address)
    same(list, addresses(w.a, w.c, w.b, w.untagged))
end)

-- GoOSe Notes windows (class goose-notes, titled "<note> · <suffix>") have the dock's Notes browser; Alt+Tab leaves them out.
check("note windows are never listed, live, on another workspace or minimized", function()
    local f, w = scene()
    local live = f:window({history = 8, class = "goose-notes", title = "Note · 574233"})
    local away = f:window({history = 9, class = "goose-notes", title = "Note · 574233", workspace = 4})
    local waiting = f:window({minimized = true, seq = 12, history = 10, class = "goose-notes", title = "Note · 574233"})
    f:press("ALT + Tab")
    local _, _, list = f:shown()
    same(list, addresses(w.a, w.c, w.b, w.m7, w.m3, w.untagged))
    for _, note in ipairs({live, away, waiting}) do
        equal(f.switcher:hover(note.address), false); equal(f.switcher:select(note.address, true), false)
    end
    f:press("Alt_L")
    same(f:focused(), {w.c.address}); equal(#f.switcher.order, 0)
end)
check("a minimized All notes library window is listed like any other minimized window", function()
    local f, w = scene()
    local library = f:window({minimized = true, seq = 30, history = 12, class = "goose-notes", title = "GoOSe Notes"})
    f:press("ALT + Tab")
    local _, _, list = f:shown()
    same(list, addresses(w.a, w.c, w.b, library, w.m7, w.m3, w.untagged))
    f:press("Escape")
end)
check("cycling past the minimized windows never lands on a minimized note", function()
    local f, w = scene()
    local restored = minimize_stub()
    f:window({minimized = true, seq = 20, history = 11, class = "goose-notes", title = "Note · 574233"})
    f:press("ALT + Tab"); f:press("ALT + Tab"); f:press("ALT + Tab")
    local _, selected = f:shown()
    equal(selected, w.m7.address) -- the note, minimized last of all, is not in between
    f:press("Alt_L")
    same(restored, {w.m7.address})
    desktop_minimize = nil
end)
check("from a note, Alt+Tab goes to the window used before it, and one other window is enough", function()
    local f, w = scene()
    local note = f:window({history = 0, class = "goose-notes", title = "Note · 574233"})
    f.active = note
    f:press("ALT + Tab")
    local _, selected, list = f:shown()
    equal(selected, w.a.address); same(list, addresses(w.a, w.c, w.b, w.m7, w.m3, w.untagged))
    f:press("Escape")
    f:press("ALT + SHIFT + Tab")
    _, selected = f:shown()
    equal(selected, w.untagged.address)
    f:press("Escape")
    -- a note and one other window: the picker is that window
    local g = fixture()
    g.active = g:window({history = 0, class = "goose-notes", title = "Note · 574233"})
    local other = g:window({history = 1})
    g:press("ALT + Tab")
    local _, chosen, only = g:shown()
    equal(chosen, other.address); same(only, addresses(other))
    g:press("Alt_L")
    same(g:focused(), {other.address})
    -- notes alone: nothing to switch to
    local h = fixture()
    h.active = h:window({history = 0, class = "goose-notes", title = "Note · 574233"})
    h:window({history = 1, class = "goose-notes", title = "Note · 574233"})
    h:press("ALT + Tab")
    equal(#h.payloads, 0); equal(h.submap, "")
    -- an ordinary window and a note: still nothing, as one window alone always was
    local k = fixture()
    k.active = k:window({history = 0})
    k:window({history = 1, class = "goose-notes", title = "Note · 574233"})
    k:press("ALT + Tab")
    equal(#k.payloads, 0); equal(k.submap, "")
end)
check("a window that cannot tell its class is an ordinary window", function()
    local f = fixture()
    local a = f:window({history = 0})
    local b = f:window({history = 1})
    b.class = nil
    setmetatable(b, {__index = function(_, key) if key == "class" then error("window gone") end end})
    f.active = a
    f:press("ALT + Tab")
    local _, selected = f:shown()
    equal(selected, b.address)
end)

print(string.format("%d switcher checks passed", tests))
