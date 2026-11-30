-- hyprland.lua and desktop-controls.lua against a scripted Hyprland: they load under this Lua, register
-- the binds the desktop depends on, and those binds do what they say. No compositor is contacted and
-- no file outside the checkout is read: the config's absolute paths are redirected to the checkout's copies.
--     lua5.4 tests/test-hyprland-binds.lua home/.config/hypr/hyprland.lua
local path = arg[1] or "hyprland.lua"
local dir = path:match("^(.*/)") or "./"
local tests = 0
local function check(name, fn)
    fn(); tests = tests + 1; print("PASS " .. name)
end
local function equal(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end
local function same(actual, expected)
    for i = 1, math.max(#actual, #expected) do
        assert(actual[i] == expected[i], "differs at " .. i .. ": " .. tostring(actual[i]) .. " ~= " .. tostring(expected[i]))
    end
end

local LIVE = "/home/xhr1s/.config/hypr/"
local function redirect(p)
    if type(p) == "string" and p:sub(1, #LIVE) == LIVE then return dir .. p:sub(#LIVE + 1) end
    return p
end

-- Modules this change leaves alone are replaced by inert ones: their own checks cover them.
local STUBBED = {
    ["desktop-docking.lua"] = true, ["window-stacking.lua"] = true, ["window-memory.lua"] = true,
    ["popup-dismiss.lua"] = true, ["desktop-switcher.lua"] = true, ["dock-pointer.lua"] = true,
    ["main-screen.lua"] = true,
}
local real_dofile, real_open = dofile, io.open
local THROWS = {} -- module file names that fail to load in a check
function dofile(file)
    local name = file:match("([^/]+)$")
    if THROWS[name] then error("scripted failure in " .. name) end
    if STUBBED[name] then
        local stub = {start = function() return {stop = function() end} end}
        -- window-stacking.lua's class list feeds a window rule; the module itself is only loaded, not started.
        if name == "window-stacking.lua" then stub.AUTH_PROMPTS = real_dofile(redirect(file)).AUTH_PROMPTS end
        -- notes-peek.lua is started with the switcher's title_key (the one place the note rule lives).
        if name == "desktop-switcher.lua" then stub.title_key = real_dofile(redirect(file)).title_key end
        return stub
    end
    if name == "goose-motion.lua" then return end
    return real_dofile(redirect(file))
end
-- Fake files: the resident's pid file and /proc entries. Everything else is the checkout or nothing.
local files = {}
io.open = function(file, mode)
    if files[file] then
        local text = files[file]
        return {read = function(_, format) return format == "l" and text:match("^[^\n]*") or text end, close = function() end}
    end
    local mapped = redirect(file)
    if mapped ~= file then return real_open(mapped, mode) end
    return nil, file .. ": not available in the checks", 2
end
os.getenv = function() return nil end -- the config's defaults: /run/user/1000 and ~/.config

local PID_FILE = "/run/user/1000/goose-launcher/resident.pid"
local RESIDENT = "/home/xhr1s/.local/lib/goose-launcher/resident.qml"
-- The pid file's second line: the modes a resident of this tree registers a global shortcut for.
local ALL_MODES = "menu apps actions keys"
-- A running resident. Without `modes` its pid file has one line, as the resident wrote it before the
-- modes were listed: it registers the apps shortcut alone.
local function resident_running(modes)
    files[PID_FILE] = "4242\n" .. (modes and modes .. "\n" or "")
    files["/proc/4242/cmdline"] = "quickshell\0--no-duplicate\0--path\0" .. RESIDENT .. "\0"
end
local function resident_stopped() files[PID_FILE] = nil; files["/proc/4242/cmdline"] = nil end

-- hl: every call is recorded, every dispatcher is a tagged table.
local rec
local function dsp(name)
    return setmetatable({}, {
        __index = function(_, key) return dsp(name == "" and key or name .. "." .. key) end,
        __call = function(_, ...) return {dsp = name, args = {...}} end,
    })
end
local function new_hl()
    rec = {binds = {}, handlers = {}, dispatched = {}, execs = {}, windows = {}, active = nil, rules = {}}
    local api = {}
    api.monitor = function() end
    api.env = function() end
    api.config = function(options) rec.config = rec.config or {}; rec.config[#rec.config + 1] = options end
    api.window_rule = function(spec) rec.rules[#rec.rules + 1] = spec end
    api.layer_rule = function() end
    api.plugin = {load = function() end}
    api.get_layers = function() return {} end
    api.get_active_monitor = function() return nil end
    api.get_monitors = function() return {} end
    -- A bind made inside define_submap belongs to that submap; the others are the default submap's.
    api.bind = function(keys, action, options)
        rec.binds[#rec.binds + 1] = {keys = keys, action = action, options = options or {}, submap = rec.defining}
    end
    api.define_submap = function(name, fn) rec.defining = name; fn(); rec.defining = nil end
    api.get_current_submap = function() return rec.submap or "" end
    api.get_cursor_pos = function() return {x = 0, y = 0} end
    api.is_key_down = function() return false end
    api.on = function(event, callback)
        rec.handlers[event] = rec.handlers[event] or {}
        table.insert(rec.handlers[event], callback)
        return {remove = function() end}
    end
    api.timer = function() return {set_enabled = function() end, set_timeout = function() end} end
    api.exec_cmd = function(command) rec.execs[#rec.execs + 1] = command end
    -- Layer rules are kept (over the no-op above) so a check can find one by its name.
    api.layer_rule = function(spec) rec.layer_rules = rec.layer_rules or {}; table.insert(rec.layer_rules, spec) end
    -- The palette target is recorded as it was when the dispatch went out.
    api.dispatch = function(action)
        rec.dispatched[#rec.dispatched + 1] = {action = action, target = rawget(_G, "desktop_palette_target")}
        if type(action) == "table" and action.dsp == "submap" then
            rec.submap = action.args[1] == "reset" and "" or action.args[1]
        end
        return {ok = true}
    end
    api.get_active_window = function() return rec.active end
    api.get_windows = function() return {table.unpack(rec.windows)} end
    api.get_window = function(selector)
        for _, w in ipairs(rec.windows) do
            if selector == "address:" .. w.address then return w end
        end
    end
    -- Presenting's zoom (presenter-zoom.lua) reads back the cursor.zoom_factor it set.
    rec.options = {}
    local record_config = api.config
    api.config = function(options)
        record_config(options)
        if options.cursor and options.cursor.zoom_factor ~= nil then rec.options["cursor.zoom_factor"] = options.cursor.zoom_factor end
    end
    api.get_config = function(key) return rec.options[key] end
    api.dsp = dsp("")
    return api
end

local function load_config()
    hl = new_hl()
    real_dofile(path)
end
local function bind_for(keys, submap)
    local found
    for _, bind in ipairs(rec.binds) do
        if bind.keys == keys and bind.submap == submap then
            assert(not found, "bound twice: " .. keys)
            found = bind
        end
    end
    return assert(found, "no bind for " .. keys)
end
local function press(keys, submap)
    local result = bind_for(keys, submap).action()
    assert(result == nil, keys .. " returned " .. type(result) .. ": a callback's table is read as its result")
end
local function window(spec)
    local w = {address = "0x" .. string.format("%x", 0x6000 + #rec.windows), stable_id = spec.stable_id or 1, pid = spec.pid or 100,
        mapped = spec.mapped ~= false, hidden = spec.hidden or false, floating = spec.floating ~= false, fullscreen = 0,
        pinned = false, workspace = {id = spec.workspace or 1},
        monitor = {id = 1, name = "HDMI-A-1", x = -2566, y = 0, width = 2560, height = 1440, scale = 1, transform = 0,
            reserved = {top = 0.0, right = 0.0, bottom = 62.0, left = 0.0}},
        at = {x = spec.x or 0, y = spec.y or 0}, size = {x = spec.w or 100, y = spec.h or 100}}
    if spec.workspace == false then w.workspace = nil end
    rec.windows[#rec.windows + 1] = w
    return w
end

load_config()

------------------------------------------------------------------------------------------------

check("no key combination is bound twice in a submap, whatever order its modifiers are written in", function()
    local seen, count = {}, 0
    for _, bind in ipairs(rec.binds) do
        local parts = {}
        for part in bind.keys:gmatch("[^%+]+") do parts[#parts + 1] = (part:gsub("^%s+", ""):gsub("%s+$", ""):upper()) end
        local key = table.remove(parts)
        table.sort(parts)
        local id = (bind.submap or "") .. "|" .. table.concat(parts, "+") .. "+" .. key
        if seen[id] then error("bound twice: " .. bind.keys .. " (and " .. seen[id] .. ")") end
        seen[id] = bind.keys
        count = count + 1
    end
    assert(count > 100, "only " .. count .. " binds were scanned")
    print("  " .. count .. " binds scanned")
    -- Super+M maximizes; Super+H and Super+Shift+H are the minimize keys and nothing else's.
    equal(bind_for("SUPER + M").options.description, "Maximize window / restore its previous geometry")
    equal(bind_for("SUPER + H").options.description, "Minimize window")
    equal(bind_for("SUPER + SHIFT + H").options.description, "Restore the last minimized window")
end)
check("both files load and install the modules' globals", function()
    equal(type(desktop_grid.move), "function"); equal(type(desktop_grid.edge), "function")
    equal(type(desktop_grid.resize), "function")
    equal(type(desktop_zones.snap), "function")
    equal(type(desktop_mouse_escape.release), "function")
    for _, name in ipairs({"minimize", "restore", "restore_last", "is_minimized", "list", "renumber", "dsp", "stop"}) do
        equal(type(desktop_minimize[name]), "function")
    end
    equal(desktop_minimize.stopped, false)
    bind_for("SUPER + Return"); bind_for("SUPER + comma") -- some of hyprland.lua's
    bind_for("SUPER + M"); bind_for("SUPER + Escape"); bind_for("SUPER + N") -- and of desktop-controls.lua's
end)
check("no key is bound twice", function()
    local seen = {}
    for _, bind in ipairs(rec.binds) do
        local key = (bind.submap or "") .. ":" .. bind.keys
        assert(not seen[key], "bound twice: " .. bind.keys .. (bind.submap and " in " .. bind.submap or ""))
        seen[key] = true
    end
end)
check("every launch goes through uwsm-app, the daemon's client", function()
    local launches = 0
    for _, bind in ipairs(rec.binds) do
        local action = bind.action
        if type(action) == "table" and action.dsp == "exec_cmd" then
            local command = action.args[1]
            assert(not command:find("uwsm app", 1, true), bind.keys .. " still runs " .. command)
            if command:find("^uwsm%-app %-%- ") then launches = launches + 1 end
        end
    end
    assert(launches >= 20, "only " .. launches .. " binds launch through uwsm-app")
    equal(bind_for("SUPER + Return").action.args[1], "uwsm-app -- foot")
    equal(bind_for("SUPER + SHIFT + N").action.args[1], "uwsm-app -- /home/xhr1s/.local/bin/desktop-notes new")
    local taskmanager = bind_for("CTRL + SHIFT + Escape")
    equal(taskmanager.action.args[1], "uwsm-app -- /home/xhr1s/.local/bin/desktop-taskmanager")
    equal(taskmanager.options.description, "Task manager")
    equal(taskmanager.options.dont_inhibit, true); equal(taskmanager.options.submap_universal, true)
    equal(bind_for("SUPER + comma").action.args[1], "uwsm-app -- /home/xhr1s/.config/hypr/desktop-menu")
end)

check("recording keys start and stop a recording; the replay keys turn it on and save it, the save even over a game", function()
    local capture = "uwsm-app -- /home/xhr1s/.local/bin/desktop-capture "
    equal(bind_for("CTRL + Print").action.args[1], capture .. "record-toggle --region")
    equal(bind_for("SUPER + CTRL + Print").action.args[1], capture .. "record-toggle --screen")
    equal(bind_for("SUPER + SHIFT + Print").action.args[1], capture .. "record-stop")
    equal(bind_for("SUPER + ALT + R").action.args[1], capture .. "replay toggle")
    local save = bind_for("ALT + F10")
    equal(save.action.args[1], capture .. "replay save")
    equal(save.options.dont_inhibit, true); equal(save.options.submap_universal, true)
    equal(save.options.description, "Save instant replay")
    -- Region screenshots keep their keys.
    for _, keys in ipairs({"Print", "SUPER + Print", "SUPER + SHIFT + S"}) do
        equal(bind_for(keys).action.args[1], capture .. "region")
    end
end)
check("Super+L locks through desktop-lock, and Hyprland lets a new lock screen take over a crashed one", function()
    equal(bind_for("SUPER + L").action.args[1], "uwsm-app -- /home/xhr1s/.local/bin/desktop-lock")
    local restore
    for _, options in ipairs(rec.config) do
        if options.misc and options.misc.allow_session_lock_restore ~= nil then restore = options.misc.allow_session_lock_restore end
    end
    equal(restore, true)
end)

check("Super+Alt+W shows or hides the camera bubble, whose layer animates itself", function()
    local bubble = bind_for("SUPER + ALT + W")
    equal(bubble.action.args[1], "uwsm-app -- /home/xhr1s/.local/bin/desktop-webcam toggle")
    equal(bubble.options.description, "Show or hide the camera bubble")
    local rule
    for _, spec in ipairs(rec.layer_rules or {}) do
        if spec.name == "goose-camera-bubble" then rule = spec end
    end
    assert(rule, "no layer rule for the camera bubble")
    equal(rule.match.namespace, "^goose-camera-bubble$"); equal(rule.no_anim, true)
end)

check("Super+Shift+arrows step the grid, repeating; Super+Shift+Space+arrows go to the edge", function()
    local moves = {}
    local real = desktop_grid
    desktop_grid = {
        move = function(direction, target) moves[#moves + 1] = "move " .. direction .. " " .. tostring(target) end,
        edge = function(direction, target) moves[#moves + 1] = "edge " .. direction .. " " .. tostring(target) end,
        resize = function(direction, target) moves[#moves + 1] = "resize " .. direction .. " " .. tostring(target) end,
    }
    local edges = {left = "left", right = "right", up = "top", down = "bottom"}
    for _, direction in ipairs({"left", "right", "up", "down"}) do
        local step = bind_for("SUPER + SHIFT + " .. direction)
        equal(step.options.repeating, true)
        equal(step.options.description, "Move window " .. direction .. " on the grid")
        press("SUPER + SHIFT + " .. direction)
        local edge = bind_for("SUPER + SHIFT + Space + " .. direction)
        equal(edge.options.repeating, nil)
        equal(edge.options.description, "Move window to the " .. edges[direction] .. " edge")
        press("SUPER + SHIFT + Space + " .. direction)
        local resize = bind_for("SUPER + CTRL + " .. direction)
        equal(resize.options.repeating, true)
        equal(resize.options.description, "Resize window " .. direction .. " on the grid")
        press("SUPER + CTRL + " .. direction)
    end
    desktop_grid = real
    equal(table.concat(moves, ";"), "move left nil;edge left nil;resize left nil;move right nil;edge right nil;resize right nil;"
        .. "move up nil;edge up nil;resize up nil;move down nil;edge down nil;resize down nil")
end)
check("the arrow binds drive the real grid: an absolute move of the active window", function()
    local w = window({x = -2552, y = 14, w = 1260, h = 668})
    rec.active = w
    press("SUPER + SHIFT + right")
    local sent = rec.dispatched[#rec.dispatched].action
    equal(sent.dsp, "window.move")
    local values = sent.args[1]
    equal(values.x, -2447); equal(values.y, 14); equal(values.relative, false); equal(values.window, w)
    press("SUPER + SHIFT + Space + right")
    values = rec.dispatched[#rec.dispatched].action.args[1]
    equal(values.x, -1280); equal(values.y, 14)
    press("SUPER + SHIFT + Space + down")
    values = rec.dispatched[#rec.dispatched].action.args[1]
    equal(values.y, 696); equal(values.x, -2552)
    -- Super+Ctrl+arrows resize by the right / bottom edge, absolutely: the top-left corner stays.
    w.at = {x = -2552, y = 14}
    press("SUPER + CTRL + right")
    sent = rec.dispatched[#rec.dispatched].action
    equal(sent.dsp, "window.resize")
    values = sent.args[1]
    assert(values.x > 1260, "the window did not grow: " .. tostring(values.x))
    equal(values.y, 668); equal(values.relative, false); equal(values.window, w)
    press("SUPER + CTRL + up")
    values = rec.dispatched[#rec.dispatched].action.args[1]
    assert(values.y < 668, "the window did not shrink: " .. tostring(values.y))
    equal(values.x, 1260); equal(values.relative, false)
    -- A tiled window moves in the layout, and its split moves by a step.
    w.floating = false
    press("SUPER + CTRL + right")
    values = rec.dispatched[#rec.dispatched].action.args[1]
    equal(values.x, 40); equal(values.y, 0); equal(values.relative, true)
    press("SUPER + SHIFT + left")
    values = rec.dispatched[#rec.dispatched].action.args[1]
    equal(values.direction, "left"); equal(values.x, nil)
    -- Nothing focused: nothing happens.
    local before = #rec.dispatched
    rec.active = nil
    press("SUPER + SHIFT + left")
    equal(#rec.dispatched, before)
    rec.windows = {}
end)
check("native mouse snapping is on, with the gaps the grid keeps", function()
    local snap
    for _, options in ipairs(rec.config) do
        if options.general and options.general.snap then snap = options.general.snap end
    end
    assert(snap, "no general.snap in the config")
    equal(snap.enabled, true); equal(snap.respect_gaps, true)
    for _, key in ipairs({"window_gap", "monitor_gap"}) do
        assert(math.type(snap[key]) == "integer" and snap[key] >= 10 and snap[key] <= 15, key .. " = " .. tostring(snap[key]))
    end
end)
check("Super+arrows still focus; the zone and resize binds are still there", function()
    for _, key in ipairs({"left", "right", "up", "down"}) do bind_for("SUPER + " .. key) end
    for _, key in ipairs({"left", "right", "up", "down", "1", "2", "3", "4", "C"}) do bind_for("SUPER + ALT + " .. key) end
    for _, key in ipairs({"left", "right", "up", "down"}) do bind_for("SUPER + CTRL + " .. key) end
    equal(bind_for("SUPER + M").options.description, "Maximize window / restore its previous geometry")
end)
check("Super+H minimizes the focused window, Super+Shift+H brings the last one back; Super+M still maximizes", function()
    equal(bind_for("SUPER + H").options.description, "Minimize window")
    equal(bind_for("SUPER + SHIFT + H").options.description, "Restore the last minimized window")
    local calls = {}
    local real_minimize, real_zones = desktop_minimize, desktop_zones
    -- Answers the binds must swallow: a callback's value would be read as its result.
    desktop_minimize = {
        minimize = function(...) calls[#calls + 1] = "minimize " .. select("#", ...); return true end,
        restore_last = function(...) calls[#calls + 1] = "restore_last " .. select("#", ...); return false, "none" end,
    }
    desktop_zones = {maximize = function(...) calls[#calls + 1] = "maximize " .. select("#", ...); return true end}
    press("SUPER + H"); press("SUPER + SHIFT + H"); press("SUPER + M")
    desktop_minimize, desktop_zones = real_minimize, real_zones
    equal(table.concat(calls, ";"), "minimize 0;restore_last 0;maximize 0") -- the active window, chosen by the module
    -- The real module with nothing focused: nothing to minimize, nothing dispatched.
    rec.active = nil
    local before = #rec.dispatched
    press("SUPER + H"); press("SUPER + SHIFT + H")
    equal(#rec.dispatched, before)
end)
check("Super+Ctrl+N toggles the notes peek; Super+N and Super+Shift+N are as they were", function()
    local peek = bind_for("SUPER + CTRL + N")
    equal(peek.options.description, "Show all notes / put them back")
    equal(bind_for("SUPER + N").options.description, "Notes menu in the dock")
    equal(bind_for("SUPER + N").action.dsp, "global"); equal(bind_for("SUPER + N").action.args[1], "goose-dock:notes")
    equal(bind_for("SUPER + SHIFT + N").options.description, "New GoOSe Markdown note")
    for _, name in ipairs({"show", "restore", "toggle", "is_peeking", "stop"}) do equal(type(desktop_notes_peek[name]), "function") end
    equal(desktop_notes_peek.stopped, false)
    local calls = {}
    local real = desktop_notes_peek
    -- An answer the bind must swallow: a callback's value would be read as its result.
    desktop_notes_peek = {toggle = function(...) calls[#calls + 1] = "toggle " .. select("#", ...); return false, "refused" end}
    press("SUPER + CTRL + N")
    desktop_notes_peek = real
    equal(table.concat(calls, ";"), "toggle 0")
    -- The real module on a scripted compositor with no screen: nothing is dispatched, nothing raises. What it does
    -- with notes is tests/test-notes-peek.lua's.
    rec.dispatched = {}
    rec.windows = {}
    rec.active = nil
    press("SUPER + CTRL + N")
    equal(#rec.dispatched, 0)
end)

local function dispatched_globals()
    local out = {}
    for _, d in ipairs(rec.dispatched) do
        if d.action.dsp == "global" then out[#out + 1] = d.action.args[1] end
    end
    return out
end
local function dispatched_launches()
    local out = {}
    for _, d in ipairs(rec.dispatched) do
        if d.action.dsp == "exec_cmd" then out[#out + 1] = d.action.args[1] end
    end
    return out
end

check("with the resident running, the keys dispatch its global shortcuts", function()
    resident_running(ALL_MODES)
    rec.dispatched = {}
    local expected = {["SUPER + D"] = "apps", ["SUPER + R"] = "apps", ["SUPER + Space"] = "menu", ["SUPER + slash"] = "keys"}
    for keys, mode in pairs(expected) do
        rec.dispatched = {}
        press(keys)
        equal(#rec.dispatched, 1)
        local action = rec.dispatched[1].action
        equal(action.dsp, "global"); equal(action.args[1], "goose-launcher:" .. mode)
    end
    equal(bind_for("SUPER + Space").options.description, "Search desktop commands")
    equal(bind_for("SUPER + slash").options.description, "Show keyboard shortcuts")
    equal(bind_for("SUPER + D").options.description, "Find an app")
end)
check("Super+Space records the focused window before the palette takes the keyboard", function()
    resident_running(ALL_MODES)
    desktop_palette_target = {id = 1, pid = 1, workspace = 1}
    rec.active = window({stable_id = 77, pid = 4321, workspace = 3})
    rec.dispatched = {}
    press("SUPER + Space")
    local target = rec.dispatched[1].target -- as it was when the global went out
    equal(target.id, 77); equal(target.pid, 4321); equal(target.workspace, 3)
    equal(desktop_palette_target, target)
    -- A new focus, a new capture; no window, no target; a hidden or unmapped one counts as none.
    rec.active = window({stable_id = 78, pid = 4322, workspace = 4})
    press("SUPER + Space")
    equal(desktop_palette_target.id, 78); equal(desktop_palette_target.workspace, 4)
    for _, spec in ipairs({{mapped = false}, {hidden = true}, {workspace = false}}) do
        rec.active = window(spec)
        desktop_palette_target = {id = 1, pid = 1, workspace = 1}
        press("SUPER + Space")
        equal(desktop_palette_target, nil)
    end
    rec.active = nil
    desktop_palette_target = {id = 1, pid = 1, workspace = 1}
    press("SUPER + Space")
    equal(desktop_palette_target, nil)
    rec.windows = {}
end)
check("the apps and keys palettes leave the recorded window alone", function()
    resident_running(ALL_MODES)
    rec.active = window({stable_id = 5, pid = 6, workspace = 2})
    local sentinel = {id = 9, pid = 9, workspace = 9}
    desktop_palette_target = sentinel
    for _, keys in ipairs({"SUPER + D", "SUPER + R", "SUPER + slash"}) do
        press(keys)
        equal(desktop_palette_target, sentinel)
    end
    desktop_palette_target = nil
    rec.active = nil; rec.windows = {}
end)
check("without the resident, the one-shot opens and the resident starts for the next press", function()
    local cases = {
        function() resident_stopped() end,                                  -- no pid file
        function() files[PID_FILE] = "garbage\n" end,                       -- not a pid
        function() files[PID_FILE] = "4242\n" end,                          -- no such process
        function() files[PID_FILE] = "4242\n"; files["/proc/4242/cmdline"] = "firefox\0" end, -- a pid someone else owns now
    }
    local modes = {["SUPER + D"] = "apps", ["SUPER + R"] = "apps", ["SUPER + Space"] = "menu", ["SUPER + slash"] = "keys"}
    for _, setup in ipairs(cases) do
        for keys, mode in pairs(modes) do
            resident_stopped()
            setup()
            rec.dispatched = {}
            press(keys)
            equal(#dispatched_globals(), 0) -- a global with no listener would be dropped silently
            local launches = dispatched_launches()
            equal(#launches, 2)
            equal(launches[1], "uwsm-app -- /home/xhr1s/.local/bin/desktop-commands --notify-errors " .. mode)
            -- Not a second client of uwsm's app daemon: with its pipes missing (the first press after
            -- login) two clients at once would each restart it, and a lost reply is a 10 s timeout.
            equal(launches[2], "uwsm app -- /usr/bin/quickshell --no-duplicate --path " .. RESIDENT)
        end
    end
    resident_stopped()
end)
check("a resident from before the modes line serves apps only: the other keys open the one-shot, and no second resident starts", function()
    local sentinel = {id = 9, pid = 9, workspace = 9}
    for _, pid_file in ipairs({"4242\n", "4242", "4242\n\n", "4242\n   \n"}) do
        for keys, mode in pairs({["SUPER + D"] = "apps", ["SUPER + R"] = "apps", ["SUPER + Space"] = "menu", ["SUPER + slash"] = "keys"}) do
            resident_running()
            files[PID_FILE] = pid_file
            desktop_palette_target = sentinel
            rec.dispatched = {}
            press(keys)
            if mode == "apps" then
                same(dispatched_globals(), {"goose-launcher:apps"})
                equal(#dispatched_launches(), 0)
            else
                -- Hyprland would drop a global nobody registered, and the key would do nothing.
                equal(#dispatched_globals(), 0)
                -- The running resident is not started again; the one-shot captures the window itself.
                same(dispatched_launches(), {"uwsm-app -- /home/xhr1s/.local/bin/desktop-commands --notify-errors " .. mode})
                equal(desktop_palette_target, sentinel)
            end
        end
    end
    desktop_palette_target = nil
    resident_stopped()
end)
check("the second line names the modes: a listed one dispatches its global, any other opens the one-shot", function()
    local cases = {
        {"menu apps actions keys", {apps = true, menu = true, keys = true}},
        {"keys apps", {apps = true, keys = true}},               -- in any order
        {"  apps \t menu  ", {apps = true, menu = true}},       -- spacing is no part of it
        {"apps menus keyboard", {apps = true}},                  -- whole words
        {"menu", {apps = true, menu = true}},                    -- apps is served by any resident
        {"", {apps = true}},
    }
    local modes = {["SUPER + D"] = "apps", ["SUPER + Space"] = "menu", ["SUPER + slash"] = "keys"}
    for _, case in ipairs(cases) do
        for keys, mode in pairs(modes) do
            resident_running(case[1])
            rec.dispatched = {}
            press(keys)
            if case[2][mode] then
                same(dispatched_globals(), {"goose-launcher:" .. mode})
                equal(#dispatched_launches(), 0)
            else
                equal(#dispatched_globals(), 0)
                equal(#dispatched_launches(), 1)
            end
        end
    end
    -- The modes count on the second line only; a pid that is no resident (recycled) starts a new one.
    resident_running()
    files[PID_FILE] = "4242 menu keys\n"
    rec.dispatched = {}
    press("SUPER + Space")
    equal(#dispatched_globals(), 0); equal(#dispatched_launches(), 2)
    resident_running("menu keys")
    files["/proc/4242/cmdline"] = "firefox\0"
    rec.dispatched = {}
    press("SUPER + Space")
    equal(#dispatched_globals(), 0); equal(#dispatched_launches(), 2)
    resident_stopped()
end)
check("resident.qml lists every mode it registers on the pid file's second line", function()
    -- The contract behind the two checks above: a shortcut the resident registers but does not list
    -- stays on the slow one-shot path (a key that never reaches the resident), silently.
    local qml = assert(real_open(dir .. "../../.local/lib/goose-launcher/resident.qml", "r"))
    local text = qml:read("a")
    qml:close()
    local registered = {}
    for block in text:gmatch("GlobalShortcut%s*(%b{})") do
        if block:find('appid:%s*"goose%-launcher"') then registered[#registered + 1] = block:match('name:%s*"([%w_]+)"') end
    end
    assert(#registered >= 1, "no GlobalShortcut of goose-launcher found: this check needs updating")
    local writer
    for block in text:gmatch("Process%s*(%b{})") do
        if block:find("resident.pid", 1, true) then writer = block end
    end
    assert(writer, "the Process that writes resident.pid was not found: this check needs updating")
    for _, name in ipairs(registered) do
        -- (apps is served by a resident without the line; any other mode must be listed, spelled out
        -- or from Protocol.MODES.)
        assert(name == "apps" or writer:find("%f[%w]" .. name .. "%f[%W]") or writer:find("Protocol.MODES", 1, true),
            "resident.qml registers the " .. name .. " shortcut but its pid writer does not list it: Super+Space and "
            .. "Super+/ stay on the one-shot path. Write the modes as the pid file's second line, e.g. "
            .. "printf '%s\\n%s\\n' \"$PPID\" \"" .. ALL_MODES .. "\"")
    end
end)
check("hyprland.start brings up the app daemon and the session's programs", function()
    rec.execs = {}
    for _, handler in ipairs(rec.handlers["hyprland.start"]) do handler() end
    equal(rec.execs[1], "uwsm finalize")
    equal(rec.execs[2], "systemctl --user start wayland-wm-app-daemon.service")
    local resident, notify
    for _, command in ipairs(rec.execs) do
        if command:find("goose-launcher/resident.qml", 1, true) then resident = command end
        if command:find("goose-notify/notify.qml", 1, true) then notify = command end
        assert(not command:find("mako", 1, true), "mako is retired: " .. command)
    end
    -- (A login launch may use `uwsm app --` or uwsm-app; see the comment in hyprland.lua.)
    assert(resident and resident:find("^uwsm[ %-]app %-%- /usr/bin/quickshell %-%-no%-duplicate %-%-path "), tostring(resident))
    -- goose-notify takes mako's place: the same command the Task Manager identifies and the key bind starts.
    equal(notify, "uwsm app -- /usr/bin/quickshell --no-duplicate --path /home/xhr1s/.local/lib/goose-notify/notify.qml")
end)
check("system authentication prompts are pinned floats, from window-stacking.lua's class list", function()
    local rules = {}
    for _, rule in ipairs(rec.rules) do rules[rule.name or ""] = rule end
    local rule = assert(rules["auth-prompts-above"], "no pin rule for authentication prompts")
    equal(rule.pin, true); equal(rule.float, true)
    -- RE2, matched against the whole app id: case-insensitive, anchored, one alternative per class.
    local pattern = rule.match.class
    local list = assert(real_dofile(dir .. "window-stacking.lua").AUTH_PROMPTS)
    assert(pattern:find("^%(%?i%)%^%(%?:") and pattern:sub(-2) == ")$", pattern)
    local alternatives = {}
    for alternative in pattern:sub(9, -3):gmatch("[^|]+") do alternatives[#alternatives + 1] = alternative end
    equal(#alternatives, #list)
    for i, class in ipairs(list) do equal(alternatives[i], (class:gsub("%p", "\\%0"))) end
    local wanted = {["gcr-prompter"] = true, ["hyprpolkitagent"] = true, ["org.gnupg.pinentry-qt"] = true,
        ["pinentry-qt"] = true}
    for _, class in ipairs(list) do wanted[class] = nil end
    equal(next(wanted), nil)
    -- Not the dialogs of ordinary apps: portal pickers and zenity are not authentication prompts.
    for _, class in ipairs(list) do
        assert(not class:find("portal") and class ~= "zenity", class)
    end
    -- It sits beside float-by-default, which is what makes the prompt a float in the first place.
    assert(rules["float-by-default"], "float-by-default is gone")
end)
check("Super+Shift+I draws on screen: the helper starts through uwsm-app and the goose-ink keys take over", function()
    local draw = bind_for("SUPER + SHIFT + I")
    equal(type(draw.action), "function"); equal(draw.options.description, "Draw on screen")
    rec.dispatched = {}; rec.submap = ""
    press("SUPER + SHIFT + I")
    same(dispatched_launches(), {"uwsm-app -- /home/xhr1s/.local/bin/desktop-present-overlay --notify-errors ink on"})
    equal(rec.submap, "goose-ink")
    -- The submap's keys are global shortcuts of the overlay; Escape and Super+Shift+I stop drawing.
    for keys, name in pairs({P = "pen", H = "highlighter", A = "arrow", R = "rect", L = "laser", S = "spotlight",
                             E = "eraser", C = "clear", ["CTRL + Z"] = "undo", ["1"] = "ember", ["4"] = "white"}) do
        local bind = bind_for(keys, "goose-ink")
        equal(bind.action.dsp, "global"); equal(bind.action.args[1], "goose-ink:" .. name)
    end
    rec.dispatched = {}
    press("Escape", "goose-ink")
    same(dispatched_globals(), {"goose-ink:off"})
    equal(rec.submap, "")
    equal(type(goose_present_ink.set), "function")
end)
check("Super+Shift+K shows shortcut keys through the helper, also while drawing", function()
    local keys = bind_for("SUPER + SHIFT + K")
    equal(keys.action.dsp, "exec_cmd")
    equal(keys.action.args[1], "uwsm-app -- /home/xhr1s/.local/bin/desktop-present-overlay --notify-errors keys toggle")
    equal(keys.options.description, "Show shortcut keys on screen"); equal(keys.options.submap_universal, true)
    equal(type(goose_present_keys.set), "function")
end)
check("reloading the config replaces the grid and stops the old one", function()
    local old, old_minimize, old_peek = desktop_grid, desktop_minimize, desktop_notes_peek
    local w = window({x = -2552, y = 14, w = 1260, h = 668})
    load_config()
    rec.windows = {w}
    assert(desktop_grid ~= old, "the reload kept the old instance")
    assert(desktop_minimize ~= old_minimize, "the reload kept the old minimize instance")
    equal(old_minimize.stopped, true); equal(desktop_minimize.stopped, false)
    assert(desktop_notes_peek ~= old_peek, "the reload kept the old notes peek instance")
    equal(old_peek.stopped, true); equal(desktop_notes_peek.stopped, false)
    equal(old.move("right", w), false) -- the previous instance was stopped
    equal(desktop_grid.move("right", w), true)
    rec.active = w
    press("SUPER + SHIFT + right")
    equal(rec.dispatched[#rec.dispatched].action.args[1].window, w)
end)
check("Super+Shift+P starts or ends a presentation; Super+Shift+D stays the privacy switch", function()
    local present = bind_for("SUPER + SHIFT + P")
    equal(present.action.args[1], "uwsm-app -- /home/xhr1s/.local/bin/desktop-presentation --notify-errors present toggle")
    equal(present.options.description, "Start or stop presenting")
    equal(bind_for("SUPER + SHIFT + D").action.args[1], "uwsm-app -- /home/xhr1s/.local/bin/desktop-presentation toggle")
end)
check("Super+= and Super+- zoom at the pointer (held, they repeat); Super+Ctrl+Z toggles 2x", function()
    rec.options["cursor.zoom_factor"] = 1.0
    equal(bind_for("SUPER + equal").options.repeating, true)
    equal(bind_for("SUPER + minus").options.repeating, true)
    equal(bind_for("SUPER + CTRL + Z").options.repeating, nil)
    press("SUPER + equal")
    equal(rec.options["cursor.zoom_factor"], 1.25)
    press("SUPER + minus")
    equal(rec.options["cursor.zoom_factor"], 1.0)
    press("SUPER + CTRL + Z")
    equal(rec.options["cursor.zoom_factor"], 2.0)
    press("SUPER + CTRL + Z")
    equal(rec.options["cursor.zoom_factor"], 1.0)
end)
check("the mirror module loads with the controls (changing nothing) and a reload replaces it", function()
    equal(type(goose_mirror.start), "function"); equal(type(goose_mirror.stop), "function")
    equal(type(goose_zoom.set), "function")
    local old = goose_mirror
    load_config()
    assert(goose_mirror ~= old, "the reload kept the old mirror module")
    equal(old.unloaded, true)
    equal(#rec.execs, 0)
end)
check("a module that throws while loading notifies and leaves the rest of the config loading", function()
    for _, name in ipairs({"presenter-mirror.lua", "presenter-zoom.lua", "presenter-ink.lua", "presenter-keys.lua", "window-minimize.lua", "notes-peek.lua"}) do
        THROWS = {[name] = true}
        load_config()
        local notices = 0
        for _, command in ipairs(rec.execs) do
            if command:find("notify-send", 1, true) then
                notices = notices + 1
                assert(not command:find("scripted failure", 1, true), "the error text reached the notice")
            end
        end
        equal(notices, 1)
        -- The chain went on: the window grid and the task manager are still there.
        bind_for("CTRL + SHIFT + Escape")
        bind_for("SUPER + SHIFT + P")
        press("SUPER + equal") -- tolerates a zoom that did not load
        press("SUPER + CTRL + Z")
        if name == "notes-peek.lua" then -- Super+Ctrl+N does nothing, and presses nothing into an error
            equal(desktop_notes_peek, nil)
            press("SUPER + CTRL + N")
            equal(bind_for("SUPER + N").options.description, "Notes menu in the dock")
        end
        if name == "window-minimize.lua" then -- the minimize keys do nothing, and press nothing into an error
            equal(desktop_minimize, nil)
            press("SUPER + H"); press("SUPER + SHIFT + H")
            equal(bind_for("SUPER + M").options.description, "Maximize window / restore its previous geometry")
        end
    end
    THROWS = {}
    load_config()
end)


-- ---- Super+. : quick reply (goose-notify)
local NOTIFY_PID_FILE = "/run/user/1000/goose-notify/notify.pid"
local NOTIFY = "/home/xhr1s/.local/lib/goose-notify/notify.qml"
local NOTIFY_START = "uwsm app -- /usr/bin/quickshell --no-duplicate --path " .. NOTIFY
-- A running goose-notify. `served` is the pid file's second line (what it registers shortcuts for).
local function notify_running(served)
    files[NOTIFY_PID_FILE] = "5151\n" .. (served and served .. "\n" or "")
    files["/proc/5151/cmdline"] = "quickshell\0--no-duplicate\0--path\0" .. NOTIFY .. "\0"
end
local function notify_stopped() files[NOTIFY_PID_FILE] = nil; files["/proc/5151/cmdline"] = nil end
local function requests_written()
    local out = {}
    for _, command in ipairs(dispatched_launches()) do
        if command:find("quick-reply.request", 1, true) then out[#out + 1] = command end
    end
    return out
end

check("Super+. is bound as Quick reply, and nothing else uses it", function()
    local bind = bind_for("SUPER + period")
    equal(type(bind.action), "function")
    equal(bind.options.description, "Quick reply")
    local count = 0
    for _, b in ipairs(rec.binds) do if b.keys == "SUPER + period" and b.submap == nil then count = count + 1 end end
    equal(count, 1)
end)
check("with goose-notify serving quick-reply, Super+. dispatches its global shortcut and starts nothing", function()
    notify_running("notifications quick-reply")
    rec.dispatched = {}
    press("SUPER + period")
    same(dispatched_globals(), {"goose-notify:quick-reply"})
    equal(#dispatched_launches(), 0)
    notify_stopped()
end)
check("without goose-notify, Super+. leaves a request and starts it with the command hyprland.start uses", function()
    local cases = {
        function() notify_stopped() end,                                                    -- no pid file
        function() files[NOTIFY_PID_FILE] = "garbage\n" end,                                -- not a pid
        function() files[NOTIFY_PID_FILE] = "5151\n" end,                                   -- no such process
        function() files[NOTIFY_PID_FILE] = "5151\nnotifications quick-reply\n"; files["/proc/5151/cmdline"] = "firefox\0" end, -- a pid someone else owns now
        function() notify_running("notifications quick-reply"); files["/proc/5151/cmdline"] = "quickshell\0--path\0/home/xhr1s/.local/lib/goose-launcher/resident.qml\0" end,
    }
    for _, setup in ipairs(cases) do
        notify_stopped()
        setup()
        rec.dispatched = {}
        press("SUPER + period")
        equal(#dispatched_globals(), 0) -- a global with no listener would be dropped silently
        local launches = dispatched_launches()
        equal(#launches, 2)
        local request = launches[1]
        assert(request:find("goose-notify/quick-reply.request", 1, true) or request:find('/quick-reply.request', 1, true), request)
        assert(request:find("mkdir -p -m 700", 1, true), "the folder is private: " .. request)
        assert(request:find("date +%s%3N", 1, true), "the request holds the time in ms: " .. request)
        assert(request:find("mv -f", 1, true), "written atomically: " .. request)
        assert(not request:find("notify-send", 1, true), "no notify-send: it would D-Bus-activate a second goose-notify")
        equal(launches[2], NOTIFY_START)
    end
    notify_stopped()
end)
check("a goose-notify from before quick reply leaves a request but is not started a second time", function()
    for _, pid_file in ipairs({"5151\n", "5151", "5151\n\n", "5151\nnotifications\n", "5151\nquick\n"}) do
        notify_running()
        files[NOTIFY_PID_FILE] = pid_file
        rec.dispatched = {}
        press("SUPER + period")
        equal(#dispatched_globals(), 0)
        local launches = dispatched_launches()
        equal(#launches, 1)
        assert(launches[1]:find("quick-reply.request", 1, true), launches[1])
    end
    notify_stopped()
end)
check("QuickReply.qml registers the shortcuts the binds and popup-dismiss.lua dispatch", function()
    local qml = assert(real_open(dir .. "../../.local/lib/goose-notify/QuickReply.qml", "r"))
    local text = qml:read("a")
    qml:close()
    local registered = {}
    for block in text:gmatch("GlobalShortcut%s*(%b{})") do
        local appid, name = block:match('appid:%s*"([%w%-]+)"'), block:match('name:%s*"([%w_%-]+)"')
        assert(appid == "goose-notify", "QuickReply's shortcuts belong to goose-notify, not " .. tostring(appid))
        registered[name] = true
    end
    assert(registered["quick-reply"], "no quick-reply GlobalShortcut: Super+. would be dropped")
    assert(registered["dismiss"], "no dismiss GlobalShortcut: a click on another monitor would be dropped")
    assert(text:find('WlrLayershell.namespace: "goose-quick-reply"', 1, true), "popup-dismiss.lua watches this layer namespace")
    -- The bind and the dismiss go to exactly those names.
    local popup = assert(real_open(dir .. "popup-dismiss.lua", "r")):read("a")
    assert(popup:find('"goose-notify:dismiss"', 1, true), "popup-dismiss.lua sends goose-notify:dismiss")
    assert(popup:find('"goose-quick-reply"', 1, true), "popup-dismiss.lua watches goose-quick-reply")
    assert(not popup:find("\"goose-notifications\"", 1, true), "the notification cards must not be treated as an overlay to click away from")
end)
check("notify.qml loads QuickReply.qml and lists quick-reply on the pid file's second line", function()
    -- The gate above dispatches the global only when line 2 lists quick-reply; a host that loads
    -- QuickReply.qml (which registers the shortcut) but never lists it leaves Super+. on the request path.
    local qml = assert(real_open(dir .. "../../.local/lib/goose-notify/notify.qml", "r"))
    local text = qml:read("a")
    qml:close()
    assert(text:find('source:%s*"QuickReply.qml"'), "notify.qml no longer loads QuickReply.qml")
    -- The command is one property (pidCommand), run by the pid writer at start and again by the owner.
    local writer
    for block in text:gmatch("pidCommand%s*:%s*(%b[])") do
        if block:find("notify.pid", 1, true) then writer = block end
    end
    assert(writer, "the command that writes notify.pid was not found: this check needs updating")
    assert(writer:find('" quick%-reply"'), "notify.qml's pid writer does not list quick-reply")
    assert(writer:find('"notifications"', 1, true), "notify.qml's pid writer does not list notifications")
end)

print(string.format("%d checks passed", tests))
