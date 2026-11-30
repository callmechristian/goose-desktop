-- desktop-switcher.lua against a scripted Hyprland: no compositor is contacted.
--     lua5.4 tests/test-desktop-switcher.lua home/.config/hypr/desktop-switcher.lua
-- The keyboard flow (Alt+Tab holds, Alt release commits, Escape cancels) and the mouse's part in it:
-- select and hover from the picker, and clicks and the wheel inside or outside the picker's card.
local source = assert(arg[1])
local tests = 0
local function check(name, fn)
    fn(); tests = tests + 1; print("PASS " .. name)
end
local function equal(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end

local world
local function window(address, history, over)
    local w = {address = address, mapped = true, hidden = false, workspace = {special = false},
        focus_history_id = history}
    for k, v in pairs(over or {}) do w[k] = v end
    return w
end

-- A scripted compositor: three windows in recently used order (a, b, c), the card of the picker at
-- (100, 200) on a surface 400 x 300 whose panel sits at (20, 10) inside it, 360 x 240.
local function reset()
    world = {binds = {}, log = {}, submap = "", cursor = {x = 0, y = 0}, layers = {}}
    world.windows = {window("0xa", 0), window("0xb", 1), window("0xc", 2)}
    world.active = world.windows[1]
    local object = {}
    local function dispatcher(kind, arg) local o = {kind = kind, arg = arg}; object[o] = true; return o end
    local building
    hl = {
        bind = function(key, fn, opts)
            world.binds[#world.binds + 1] = {key = key, fn = fn, opts = opts or {}, submap = building or ""}
        end,
        define_submap = function(name, fn) building = name; fn(); building = nil end,
        on = function() return {remove = function() end} end,
        get_active_window = function() return world.active end,
        get_active_monitor = function() return {name = "HDMI-A-1"} end,
        get_windows = function() return world.windows end,
        get_layers = function(filter)
            local out = {}
            for _, layer in ipairs(world.layers) do
                if not filter or layer.namespace == filter.namespace then out[#out + 1] = layer end
            end
            return out
        end,
        get_cursor_pos = function() return world.cursor end,
        dsp = {
            event = function(text) return dispatcher("event", text) end,
            submap = function(name) return dispatcher("submap", name) end,
            focus = function(arg) return dispatcher("focus", arg.window) end,
        },
        dispatch = function(o)
            assert(object[o], "dispatched something that is not a dispatcher")
            if o.kind == "submap" then world.submap = o.arg == "reset" and "" or o.arg end
            if o.kind == "focus" then world.active = o.arg end
            world.log[#world.log + 1] = o.kind .. " " .. (o.kind == "focus" and o.arg.address or tostring(o.arg))
        end,
    }
end

local function load()
    reset()
    local self = dofile(source).start()
    world.layers = {{namespace = "goose-window-switcher", mapped = true, x = 100, y = 200, w = 400, h = 300}}
    return self
end
local function press(key, submap)
    for _, b in ipairs(world.binds) do
        if b.key == key and b.submap == (submap or "") then b.fn(); return b end
    end
    error("no bind " .. key .. " in " .. tostring(submap))
end
local function bind(key, submap)
    for _, b in ipairs(world.binds) do if b.key == key and b.submap == submap then return b end end
    error("no bind " .. key)
end
local SUBMAP = "goose-window-switcher"
local function events() -- the goose-switcher events, in order
    local out = {}
    for _, line in ipairs(world.log) do
        local e = line:match("^event goose%-switcher:(.*)$")
        if e then out[#out + 1] = e end
    end
    return out
end
local function last_event()
    local e = events()
    return e[#e]
end
local function opened() -- Alt+Tab: a (focused) -> b selected
    local self = load()
    press("ALT + Tab")
    return self
end
local function click(button) world.log[#world.log + 1] = "--"; press("mouse:" .. button, SUBMAP) end
local function focused() return world.active.address end

check("Alt+Tab opens the picker on the previous window and Alt release commits it", function()
    local self = opened()
    equal(self.active, true); equal(self.index, 2); equal(world.submap, SUBMAP)
    equal(last_event(), "HDMI-A-1;0xb;0xa,0xb,0xc")
    press("Alt_L")
    equal(self.active, false); equal(focused(), "0xb"); equal(world.submap, "")
end)

check("a GoOSe Notes window is not in the picker: the dock's Notes browser has it", function()
    local self = load()
    local note = window("0xn", 1, {class = "goose-notes", title = "Note · 574233"})
    world.windows = {world.windows[1], note, world.windows[2], world.windows[3]}
    press("ALT + Tab")
    equal(last_event(), "HDMI-A-1;0xb;0xa,0xb,0xc")
    equal(self:hover("0xn"), false); equal(self:select("0xn", true), false)
    press("Alt_L")
    equal(focused(), "0xb")
end)

check("a note's suffix is everything after the last separator, whatever bytes it holds; an empty one is no note", function()
    local self = load()
    -- A suffix the old byte class [^·] refused (it holds a byte of "·"): a hand-named note's °, £ or ©; and titles with an inner " · ".
    local hand = {"Note · 574233", "Temp · 21°", "Price · £5", "Rights · © 2026", "Café ☕ · A · B · 574233", "Weird · x · y", "a · · b"}
    world.windows = {world.windows[1], world.windows[2], world.windows[3]}
    for i, title in ipairs(hand) do
        world.windows[#world.windows + 1] = window("0xn" .. i, 10 + i, {class = "goose-notes", title = title})
    end
    press("ALT + Tab")
    equal(last_event(), "HDMI-A-1;0xb;0xa,0xb,0xc", "every one of them is a note, however odd its suffix")
    press("Alt_L")
    local library = {"Note · ", "Note ·", "· 574233", "Note 574233", "", "a · · "}
    for i, title in ipairs(library) do
        world.windows[#world.windows + 1] = window("0xl" .. i, 30 + i, {class = "goose-notes", title = title})
    end
    press("ALT + Tab")
    equal(last_event(), "HDMI-A-1;0xc;0xa,0xb,0xc,0xl1,0xl2,0xl3,0xl4,0xl5,0xl6", "no suffix, no note: these stay ordinary windows")
    press("Alt_L")
end)

check("the All notes library and the app's dialogs stay in the picker: only a note's own title makes a note window", function()
    local self = load()
    local library = window("0xl", 3, {class = "goose-notes", title = "GoOSe Notes"})
    local dialog = window("0xd", 4, {class = "goose-notes", title = "Could not move note to Trash"})
    world.windows = {world.windows[1], library, dialog, world.windows[2], world.windows[3]}
    press("ALT + Tab")
    equal(last_event(), "HDMI-A-1;0xb;0xa,0xb,0xc,0xl,0xd")
    equal(self:hover("0xl"), true)
    press("Alt_L")
    equal(focused(), "0xl")
end)

check("the switcher exposes select, hover and card", function()
    local self = load()
    equal(type(self.select), "function"); equal(type(self.hover), "function"); equal(type(self.card), "function")
end)

check("hover moves the selection and emits, without focusing or closing", function()
    local self = opened()
    equal(self:hover("0xc"), true)
    equal(self.index, 3); equal(self.active, true); equal(world.submap, SUBMAP)
    equal(last_event(), "HDMI-A-1;0xc;0xa,0xb,0xc"); equal(focused(), "0xa")
end)

check("hover over the selected window emits nothing new", function()
    local self = opened()
    local before = #events()
    equal(self:hover("0xb"), true)
    equal(#events(), before)
end)

check("hover of an unknown, dead or any window outside the picker does nothing", function()
    local self = opened()
    local before = #events()
    equal(self:hover("0xzzz"), false)
    world.windows[3].mapped = false
    equal(self:hover("0xc"), false)
    equal(self.index, 2); equal(#events(), before)
    local idle = load()
    equal(idle:hover("0xb"), false); equal(idle.active, false)
    equal(idle:select("0xb", true), false); equal(focused(), "0xa")
end)

check("select without commit moves the selection and keeps the picker open", function()
    local self = opened()
    equal(self:select("0xc", false), true)
    equal(self.index, 3); equal(self.active, true)
    equal(last_event(), "HDMI-A-1;0xc;0xa,0xb,0xc"); equal(focused(), "0xa")
end)

check("select with commit focuses that window and closes the picker while Alt is held", function()
    local self = opened()
    equal(self:select("0xc", true), true)
    equal(self.active, false); equal(focused(), "0xc"); equal(world.submap, "")
    equal(last_event(), "HDMI-A-1;;")
end)

check("releasing Alt after a click commits nothing else", function()
    local self = opened()
    self:hover("0xa")
    self:select("0xc", true)
    local log = #world.log
    press("Alt_L")
    press("Alt_R")
    equal(#world.log, log); equal(focused(), "0xc")
end)

check("a click on a window that closed meanwhile focuses nothing", function()
    local self = opened()
    world.windows[3].mapped = false
    equal(self:select("0xc", true), false)
    equal(self.active, true); equal(focused(), "0xa")
    press("Alt_L") -- the keyboard flow is unchanged: the selected window is still b
    equal(focused(), "0xb")
end)

check("the keyboard flow still works after a mouse commit while Alt is held", function()
    local self = opened()
    self:select("0xc", true)
    press("ALT + Tab")
    equal(self.active, true); equal(self.index, 1) -- c is now the active window; the next one is a
    equal(world.submap, SUBMAP)
    press("Return", SUBMAP)
    equal(self.active, false); equal(focused(), "0xa")
end)

check("the card report is kept while the picker is open and forgotten when it closes", function()
    local self = opened()
    equal(self:card(20, 10, 360, 240), true)
    equal(self.card_rect.w, 360)
    equal(self:card(0, 0, 0, 10), false)
    equal(self:card(0 / 0, 0, 10, 10), false)
    equal(self:card("1", 0, 10, 10), false)
    self:select("0xc", true)
    equal(self.card_rect, nil)
    equal(self:card(20, 10, 360, 240), false) -- a late report of a closed picker is ignored
end)

local function cursor(x, y) world.cursor = {x = x, y = y} end

check("on_card is the report's rectangle on the surface, or the whole surface without a report", function()
    local M = dofile(source)
    local layers = {{namespace = "goose-window-switcher", mapped = true, x = 100, y = 200, w = 400, h = 300}}
    local panel = {x = 20, y = 10, w = 360, h = 240}
    equal(M.on_card(layers, {x = 120, y = 210}, panel), true)       -- the panel's corner
    equal(M.on_card(layers, {x = 479, y = 449}, panel), true)
    equal(M.on_card(layers, {x = 119, y = 300}, panel), false)      -- the shadow beside it
    equal(M.on_card(layers, {x = 480, y = 300}, panel), false)
    equal(M.on_card(layers, {x = 300, y = 459}, panel), false)
    equal(M.on_card(layers, {x = 101, y = 201}, nil), true)         -- unreported: the whole surface
    equal(M.on_card(layers, {x = 500, y = 300}, nil), false)
    equal(M.on_card({}, {x = 300, y = 300}, nil), false)            -- no surface: the shell is down
    equal(M.on_card({{namespace = "goose-window-switcher", mapped = false, x = 0, y = 0, w = 9, h = 9}}, {x = 1, y = 1}), false)
    equal(M.on_card({{namespace = "other", mapped = true, x = 0, y = 0, w = 9, h = 9}}, {x = 1, y = 1}), false)
    equal(M.on_card(layers, nil, nil), false)
    equal(M.on_card(layers, {x = 0 / 0, y = 300}, nil), false)
end)

for _, button in ipairs({272, 273, 274}) do
    check("mouse:" .. button .. " outside the card cancels and is not consumed", function()
        local self = opened()
        self:card(20, 10, 360, 240)
        cursor(50, 50)
        local b = bind("mouse:" .. button, SUBMAP)
        equal(b.opts.non_consuming, true); equal(b.opts.ignore_mods, true)
        b.fn()
        equal(self.active, false); equal(focused(), "0xa"); equal(world.submap, "")
    end)

    check("mouse:" .. button .. " on the card leaves the picker to the card", function()
        local self = opened()
        self:card(20, 10, 360, 240)
        cursor(300, 300)
        click(button)
        equal(self.active, true); equal(world.submap, SUBMAP); equal(focused(), "0xa")
        equal(self.index, 2)
    end)
end

check("a click in the shadow around the card cancels", function()
    local self = opened()
    self:card(20, 10, 360, 240)
    cursor(105, 205) -- on the surface, off the panel
    click(272)
    equal(self.active, false)
end)

check("with the card not reported yet, a click on its surface is the card's", function()
    local self = opened()
    cursor(105, 205)
    click(272)
    equal(self.active, true)
end)

check("with no switcher surface mapped, any click cancels, so a dead shell cannot trap the picker", function()
    local self = opened()
    world.layers = {}
    cursor(300, 300)
    click(272)
    equal(self.active, false)
end)

check("a click on the card then the picker's own commit focuses the clicked window once", function()
    local self = opened()
    self:card(20, 10, 360, 240)
    cursor(300, 300)
    click(272)                 -- the compositor's bind sees the card and leaves it alone
    self:select("0xc", true)   -- the card's tile click, arriving through hyprctl
    equal(focused(), "0xc"); equal(self.active, false)
    local focuses = 0
    for _, line in ipairs(world.log) do if line:match("^focus") then focuses = focuses + 1 end end
    equal(focuses, 1)
end)

check("the wheel cycles on the card only: down is next, up is previous", function()
    local self = opened()
    self:card(20, 10, 360, 240)
    local down, up = bind("mouse_down", SUBMAP), bind("mouse_up", SUBMAP)
    equal(down.opts.non_consuming, true); equal(up.opts.non_consuming, true)
    cursor(50, 50)
    down.fn()
    equal(self.index, 2)       -- outside: nothing
    cursor(300, 300)
    down.fn()
    equal(self.index, 3); equal(last_event(), "HDMI-A-1;0xc;0xa,0xb,0xc")
    down.fn()
    equal(self.index, 1)       -- wraps
    up.fn()
    equal(self.index, 3)
    equal(self.active, true); equal(focused(), "0xa")
end)

check("the keyboard binds of the submap are unchanged", function()
    opened()
    local keys = {}
    for _, b in ipairs(world.binds) do if b.submap == SUBMAP then keys[#keys + 1] = b.key end end
    local joined = table.concat(keys, " ")
    for _, key in ipairs({"ALT + Tab", "ALT + SHIFT + Tab", "Escape", "Return", "catchall"}) do
        assert(joined:find(key, 1, true), key .. " missing from " .. joined)
    end
    press("Escape", SUBMAP)
    equal(focused(), "0xa")
end)

print(string.format("%d checks passed", tests))
