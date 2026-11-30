-- A scripted Hyprland 0.56.2 with windows, workspaces, monitors, focus and events, shared by the Lua checks
-- that move windows about (test-window-minimize.lua, test-notes-peek.lua). No compositor is contacted.
--     local f = dofile(<this file>)()  -- a fresh world; f.hl is the fake `hl`, the f:... helpers script it
-- The fake follows Hyprland 0.56.2's source and what was verified live on 2026-10-06:
--   * a silent move (follow = false) to "special:NAME" creates that workspace hidden, on the FOCUSED monitor;
--     a following one would show it. A workspace left empty and shown nowhere is destroyed at once;
--   * a silent move of the focused window focuses the window under its old centre, else the one under the
--     pointer (on any monitor), else nothing;
--   * focusing a window on a hidden special workspace shows that workspace on the focused monitor first: the
--     window last focused there (or the one under the pointer) gets window.active, then workspace.special_active;
--   * events are delivered from inside the dispatch that causes them, and a callback that is still running is
--     not entered again (LuaEventHandler::dispatch); a callback's error is caught and logged;
--   * a closed window's object reads nil everywhere. Passed as `window`, the builder drops it and the action
--     falls on the ACTIVE window; an address selector that matches nothing does nothing;
--   * a floating window moved to another monitor is translated by the monitors' offset and clamped into the work
--     area there (not shrunk); a pinned window refuses a special workspace, answering ok;
--   * fullscreen_state "set" sets exactly (internal, client); hl.dsp.focus warps the pointer to the window's
--     centre unless cursor:no_warps; tags are a sorted set.
local GAP = 14 -- gaps_out, as goose_ui has it

return function()
    local f = {monitors = {}, workspaces = {}, windows = {}, history = {}, handlers = {}, timers = {}, dispatches = {},
        violations = {}, errors = {}, reveals = {}, focus_log = {}, special_calls = {}, globals = {}, configs = {}, lookups = 0,
        config = {["cursor.no_warps"] = false}, warps = 0, suppressed = 0, delivered = 0, depth = 0, fail = {}, next_id = 1}
    local proxies = setmetatable({}, {__mode = "k"}) -- proxy -> {kind, state}
    local function violation(text) f.violations[#f.violations + 1] = text end

    -- Monitor geometry: the logical size (an odd transform swaps the axes, the scale shrinks them), and the
    -- floating work area, less the reservations and gaps_out.
    local function logical(m)
        local w, h = m.width, m.height
        if m.transform % 2 == 1 then w, h = h, w end
        return w / m.scale, h / m.scale
    end
    local function area(m)
        local w, h = logical(m)
        local r = m.reserved
        return {x = m.x + r.left + GAP, y = m.y + r.top + GAP, width = math.floor(w) - r.left - r.right - 2 * GAP,
            height = math.floor(h) - r.top - r.bottom - 2 * GAP}
    end
    local function inside(m, x, y)
        local w, h = logical(m)
        return x >= m.x and x < m.x + w and y >= m.y and y < m.y + h
    end
    local function monitor_at(x, y)
        for _, m in ipairs(f.monitors) do if inside(m, x, y) then return m end end
    end
    -- A window's box: its own, maximized into the work area, or fullscreen over the whole monitor.
    local function box(s)
        if s.fullscreen == 2 and s.monitor then local w, h = logical(s.monitor) return s.monitor.x, s.monitor.y, w, h end
        if s.fullscreen == 1 and s.monitor then local a = area(s.monitor) return a.x, a.y, a.width, a.height end
        return s.x, s.y, s.width, s.height
    end
    local function centre(s)
        local x, y, w, h = box(s)
        return x + w / 2, y + h / 2
    end

    -- Objects are read-only proxies over the fake's state, one per window, workspace or monitor; a destroyed
    -- one reads nil everywhere (or raises, as LuaEventHandler.hpp says it may).
    local wrap, set_special
    local fields = {}
    local PLAIN = {address = true, stable_id = true, pid = true, class = true, title = true, mapped = true,
        hidden = true, floating = true, pinned = true, fullscreen = true, group = true}
    local function shown(ws)
        local m = ws and not ws.dead and ws.monitor
        return m and (m.active == ws or m.special == ws) or false
    end
    local function count(ws)
        local n = 0
        for _, s in ipairs(f.windows) do if s.mapped and s.workspace == ws then n = n + 1 end end
        return n
    end
    function fields.window(s, key)
        if key == "at" then local x, y = box(s) return {x = x, y = y} end
        if key == "size" then local _, _, w, h = box(s) return {x = w, y = h} end
        if key == "workspace" then return wrap("workspace", s.workspace) end
        if key == "monitor" then return wrap("monitor", s.monitor) end
        if key == "tags" then
            local out = {}
            for tag in pairs(s.tags) do out[#out + 1] = tag end
            table.sort(out)
            return out
        end
        if key == "focus_history_id" then
            for i, other in ipairs(f.history) do if other == s then return i - 1 end end
            return -1
        end
        if key == "active" then return f.focused == s end
        if key == "fullscreen_client" then return s.client end
        if key == "fullscreen_handler" then return s.handler end
        if key == "initial_class" then return s.class end
        if PLAIN[key] then return s[key] end
        return nil
    end
    function fields.workspace(ws, key)
        if key == "id" or key == "name" or key == "special" then return ws[key] end
        if key == "monitor" then return wrap("monitor", ws.monitor) end
        if key == "windows" then return count(ws) end
        if key == "is_empty" then return count(ws) == 0 end
        if key == "visible" or key == "active" then return shown(ws) end
        if key == "is_persistent" then return ws.persistent == true end
        return nil
    end
    function fields.monitor(m, key)
        if key == "id" or key == "name" or key == "x" or key == "y" or key == "width" or key == "height"
            or key == "scale" or key == "transform" then return m[key] end
        if key == "reserved" then
            local r = m.reserved
            return {top = r.top, right = r.right, bottom = r.bottom, left = r.left}
        end
        if key == "active_workspace" then return wrap("workspace", m.active) end
        if key == "active_special_workspace" then return wrap("workspace", m.special) end
        if key == "focused" then return f.focused_monitor == m end
        if key == "set_special_workspace" then return set_special end
        if key == "set_workspace" then return function() violation("a monitor was switched to another workspace") end end
        return nil
    end
    function wrap(kind, state)
        if state == nil then return nil end
        if not state.proxy then
            local proxy = setmetatable({}, {
                __index = function(_, key)
                    if state.dead then
                        if state.raising then error("[lua] Tried to access an expired object") end
                        return nil
                    end
                    return fields[kind](state, key)
                end,
                __newindex = function(_, key) error("HL." .. kind .. " objects are read-only: " .. tostring(key)) end,
            })
            state.proxy = proxy
            proxies[proxy] = {kind = kind, state = state}
        end
        return state.proxy
    end
    local function state_of(proxy, kind)
        local known = proxies[proxy]
        return known and known.kind == kind and known.state or nil
    end
    function f:s(w) return state_of(w, "window") end

    function f:emit(event, ...)
        if f.depth >= 32 then violation("events nested 32 deep: " .. event) return end
        for _, handler in ipairs({table.unpack(f.handlers[event] or {})}) do
            if not handler.removed then
                if handler.running then
                    f.suppressed = f.suppressed + 1 -- "suppressed recursive hl.on(...) callback invocation"
                else
                    handler.running = true
                    f.depth = f.depth + 1
                    f.delivered = f.delivered + 1
                    local ok, err = pcall(handler.callback, ...)
                    f.depth = f.depth - 1
                    handler.running = false
                    if not ok then f.errors[#f.errors + 1] = event .. ": " .. tostring(err) end
                end
            end
        end
    end

    local function by_id(id) for _, ws in ipairs(f.workspaces) do if ws.id == id then return ws end end end
    local function by_name(name) for _, ws in ipairs(f.workspaces) do if ws.name == name then return ws end end end
    local function create(id, name, special, m)
        local ws = {id = id, name = name, special = special, monitor = m}
        f.workspaces[#f.workspaces + 1] = ws
        f:emit("workspace.created", wrap("workspace", ws))
        return ws
    end
    -- CWorkspaceQueryCore: special ids count up from -98, named ones down from -1337.
    local function new_special_id()
        local highest = -99
        for _, ws in ipairs(f.workspaces) do if ws.special and ws.id > highest then highest = ws.id end end
        return highest + 1
    end
    local function new_named_id()
        local lowest = -1336
        for _, ws in ipairs(f.workspaces) do if ws.id < -1 and ws.id < lowest then lowest = ws.id end end
        return lowest - 1
    end
    local function collect(ws)
        if not ws or ws.dead or ws.persistent or shown(ws) or count(ws) > 0 then return end
        for i, other in ipairs(f.workspaces) do if other == ws then table.remove(f.workspaces, i); break end end
        ws.dead = true
        f:emit("workspace.removed", wrap("workspace", ws))
    end

    -- The window at a point, on what that monitor shows: the special workspace above, floating windows above
    -- tiled ones, the most recently focused on top (window-stacking raises a floating window on focus).
    local function window_at(x, y, exclude)
        local m = monitor_at(x, y)
        local best, best_rank
        for _, s in ipairs(f.windows) do
            if m and s ~= exclude and s.mapped and not s.hidden and s.monitor == m and shown(s.workspace) then
                local wx, wy, ww, wh = box(s)
                if x >= wx and x < wx + ww and y >= wy and y < wy + wh then
                    local history = #f.history + 1
                    for i, other in ipairs(f.history) do if other == s then history = i end end
                    local rank = ((s.workspace.special and 0 or 2) + (s.floating and 0 or 1)) * 10000 + history
                    if not best_rank or rank < best_rank then best, best_rank = s, rank end
                end
            end
        end
        return best
    end

    local focus_window, show_special, hide_special, refocus, switch
    -- CFocusState::rawWindowFocus: a window on a hidden workspace shows that workspace first (a special one on
    -- the FOCUSED monitor), which focuses it in turn.
    function focus_window(s, reason)
        if not s then
            f.focused = nil
            f.focus_log[#f.focus_log + 1] = "nothing"
            f:emit("window.active", wrap("window", {dead = true}), reason or 0)
            return
        end
        local ws = s.workspace
        if not shown(ws) then
            ws.last = s
            if ws.special then return show_special(f.focused_monitor, ws) end
            return switch(s.monitor, ws)
        end
        if f.focused == s then return end
        if s.monitor and not s.pinned then f.focused_monitor = s.monitor end
        f.focused = s
        ws.last = s
        for i, other in ipairs(f.history) do if other == s then table.remove(f.history, i); break end end
        table.insert(f.history, 1, s)
        f.focus_log[#f.focus_log + 1] = s.address
        -- A window taking the focus under another special workspace closes that one.
        local m = s.monitor
        if m and m.special and m.special ~= ws and not s.pinned then hide_special(m, true) end
        f:emit("window.active", wrap("window", s), reason)
    end
    -- CMonitor::setSpecialWorkspace(ws)
    function show_special(m, ws)
        f.reveals[#f.reveals + 1] = ws.name .. " on " .. m.name
        local before = m.special
        local owner = ws.monitor
        if owner and owner ~= m and owner.special == ws then owner.special = nil end
        ws.monitor, m.special = m, ws
        for _, s in ipairs(f.windows) do
            if s.mapped and s.workspace == ws then
                s.monitor = m
                local cx, cy = centre(s)
                if s.floating and not inside(m, cx, cy) then
                    local from = monitor_at(cx, cy)
                    if from then
                        s.x, s.y = s.x - from.x + m.x, s.y - from.y + m.y
                    else
                        local w, h = logical(m)
                        s.x, s.y = math.floor(m.x + (w - s.width) / 2), math.floor(m.y + (h - s.height) / 2)
                    end
                end
            end
        end
        if not (f.focused and f.focused.pinned and f.focused.monitor == m) then
            local last = ws.last
            if last and last.mapped and last.workspace == ws then focus_window(last, 12) else refocus() end
        end
        f:emit("workspace.special_active", wrap("workspace", ws), wrap("monitor", m))
        if before and before ~= ws then collect(before) end
    end
    -- CMonitor::setSpecialWorkspace(nullptr): focus goes to the monitor's own workspace.
    function hide_special(m, quiet)
        local before = m.special
        m.special = nil
        if not quiet and not (f.focused and f.focused.pinned and f.focused.monitor == m) then
            local last = m.active and m.active.last
            if last and last.mapped and last.workspace == m.active then focus_window(last, 12) else refocus() end
        end
        f:emit("workspace.special_active", wrap("workspace", {dead = true}), wrap("monitor", m))
        collect(before)
    end
    -- CInputManager::refocus: whatever is under the pointer, on any monitor, or nothing.
    function refocus()
        local m = monitor_at(f.cursor.x, f.cursor.y)
        if m then f.focused_monitor = m end
        local under = window_at(f.cursor.x, f.cursor.y)
        if under then focus_window(under, 1) elseif f.focused then focus_window(nil, 1) end
    end
    -- CMonitor::changeWorkspace
    function switch(m, ws)
        local before = m.active
        if before == ws then return end
        m.active, ws.monitor = ws, m
        for _, s in ipairs(f.windows) do
            if s.mapped and s.pinned and s.monitor == m then s.workspace = ws end
        end
        f:emit("workspace.active", wrap("workspace", ws))
        local last = ws.last
        if last and last.mapped and last.workspace == ws then focus_window(last, 11)
        elseif f.focused and f.focused.monitor == m then focus_window(nil, 11) end
        collect(before)
    end

    -- getWorkspaceIDNameFromString: "special:" and "name:" by name, created when missing (on the focused
    -- monitor); a number by id; a leading sign is a step from the focused monitor's workspace.
    local function resolve_workspace(selector)
        if type(selector) == "table" then
            violation("a workspace object as a target: Hyprland passes its id, a negative one read as a relative step")
            local known = state_of(selector, "workspace")
            selector = known and tostring(known.id) or "?"
        end
        if math.type(selector) == "float" then violation("a fractional workspace id") end
        local text = tostring(selector)
        if text:sub(1, 8) == "special:" then
            return by_name(text) or create(new_special_id(), text, true, f.focused_monitor)
        end
        if text:sub(1, 5) == "name:" then
            return by_name(text:sub(6)) or create(new_named_id(), text:sub(6), false, f.focused_monitor)
        end
        if text:match("^[%+%-]") then
            violation("a relative workspace step: " .. text)
            local id = math.max(f.focused_monitor.active.id + (tonumber(text) or 0), 1)
            return by_id(id) or create(id, tostring(id), false, f.focused_monitor)
        end
        local n = tonumber(text)
        if n then
            local id = math.max(math.floor(n), 1)
            return by_id(id) or create(id, tostring(id), false, f.focused_monitor)
        end
        return by_name(text), "Invalid workspace"
    end

    -- What a builder makes of `window`: an object becomes its address selector while building; an expired one
    -- is dropped with a config error, and the action then falls on the active window (xtract).
    local function upvalue(window)
        if window == nil then return {fallback = true} end
        if type(window) == "string" then return {selector = window} end
        local s = state_of(window, "window")
        if not s then violation("a dispatch target that is neither a window nor a selector"); return {fallback = true} end
        if s.dead then
            violation("an expired window object as a dispatch target: Hyprland acts on the active window")
            return {fallback = true}
        end
        return {selector = "address:" .. s.address}
    end
    local function target(up)
        if up.fallback then return f.focused end
        local address = up.selector:match("^address:(0x%x+)$")
        if not address then violation("a window selector other than an address: " .. up.selector); return nil end
        for _, s in ipairs(f.windows) do if s.mapped and s.address == address then return s end end
        return nil -- an optional holding nothing: no fallback
    end
    local function build(kind, values) return {kind = kind, values = values, up = upvalue(values.window)} end

    local dsp = {window = {}, workspace = {}}
    function dsp.no_op() return {kind = "no_op", values = {}, up = {}} end
    -- hl.dsp.workspace.toggle_special("name") (Hyprland's own example config binds it to Super+S): shows
    -- special:name on the focused monitor, creating it when missing, or hides it when it is shown there.
    function dsp.workspace.toggle_special(name)
        if type(name) ~= "string" or name == "" then return nil end
        return {kind = "toggle_special", values = {name = name}, up = {}}
    end
    -- hl.dsp.global("app:name"): what a shortcut handled by a shell sends; recorded in f.globals.
    function dsp.global(name)
        if type(name) ~= "string" then return nil end
        return {kind = "global", values = {name = name}, up = {}}
    end
    function dsp.focus(values)
        if type(values) ~= "table" then return nil end
        if values.window == nil then
            violation("hl.dsp.focus by direction, workspace or monitor")
            return {kind = "focus.other", values = values, up = {}}
        end
        local action = build("focus", values)
        if action.up.fallback then return nil end -- no selector left: "unrecognized arguments", no dispatcher
        return action
    end
    function dsp.window.move(values)
        if type(values) ~= "table" then return nil end
        if values.direction ~= nil then return build("window.move.direction", values) end
        if values.x ~= nil and values.y ~= nil then return build("window.move.xy", values) end
        if values.workspace ~= nil then return build("window.move.workspace", values) end
        return nil
    end
    function dsp.window.resize(values)
        if type(values) ~= "table" or type(values.x) ~= "number" or type(values.y) ~= "number" then return nil end
        return build("window.resize", values)
    end
    function dsp.window.fullscreen_state(values)
        if type(values) ~= "table" or type(values.internal) ~= "number" or type(values.client) ~= "number" then return nil end
        if values.action ~= nil and values.action ~= "set" and values.action ~= "toggle" and values.action ~= "unset" then
            return nil
        end
        return build("window.fullscreen_state", values)
    end
    function dsp.window.pin(values) return build("window.pin", type(values) == "table" and values or {}) end
    function dsp.window.tag(values)
        if type(values) ~= "table" or type(values.tag) ~= "string" then return nil end
        return build("window.tag", values)
    end

    local function ok() return {ok = true, pass_event = false} end
    local function refused(message) return {ok = false, error = "?:?: " .. message, level = "warning", code = "invalid_state"} end
    local function absolute(values, what)
        if values.relative ~= false then violation(what .. " must be absolute") end
        if math.type(values.x) ~= "integer" or math.type(values.y) ~= "integer" then
            violation(what .. " in whole pixels, got " .. tostring(values.x) .. ", " .. tostring(values.y))
        end
    end
    local run = {}
    run["no_op"] = function() return ok() end
    run["focus.other"] = function() return ok() end
    run["global"] = function(action) f.globals[#f.globals + 1] = action.values.name; return ok() end
    run["toggle_special"] = function(action)
        local m = f.focused_monitor
        local name = "special:" .. action.values.name
        local ws = by_name(name) or create(new_special_id(), name, true, m)
        if m.special == ws then hide_special(m) else show_special(m, ws) end
        return ok()
    end
    run["window.move.direction"] = function() violation("a move in the layout"); return ok() end
    run["window.move.workspace"] = function(action)
        local s = target(action.up)
        if not s then return ok() end
        local ws, problem = resolve_workspace(action.values.workspace)
        if not ws then return refused(problem or "Invalid workspace") end
        if s.workspace == ws then return ok() end
        local silent = action.values.follow == false
        if not silent and ws.special then violation("a following move shows " .. ws.name) end
        local focused = f.focused == s
        local cx, cy = centre(s)
        local before = s.workspace
        if not (s.pinned and ws.special) then
            local from = s.monitor
            s.workspace = ws
            f:emit("window.move_to_workspace", wrap("window", s), wrap("workspace", ws)) -- before the monitor changes
            s.monitor = ws.monitor
            if s.floating and from and ws.monitor then
                local a = area(ws.monitor)
                s.x, s.y = s.x - from.x + ws.monitor.x, s.y - from.y + ws.monitor.y
                s.x = math.min(math.max(s.x, a.x), a.x + a.width - s.width)
                s.y = math.min(math.max(s.y, a.y), a.y + a.height - s.height)
            end
            if s.fullscreen ~= 0 then
                s.client = s.fullscreen -- set again there, the client mode synced to it
                f:emit("window.fullscreen", wrap("window", s))
            end
        end
        if silent then
            if focused then
                local under = window_at(cx, cy, s)
                if under then focus_window(under, 2) else refocus() end
            end
        else
            if ws.special then show_special(ws.monitor, ws) else switch(ws.monitor, ws) end
            focus_window(s, 2)
        end
        collect(before)
        return ok()
    end
    run["window.move.xy"] = function(action)
        local s = target(action.up)
        if not s then return ok() end
        if s.fullscreen ~= 0 then return refused("Window is fullscreen") end
        absolute(action.values, "a move")
        if s.floating then s.x, s.y = action.values.x, action.values.y end
        return ok()
    end
    -- A floating resize keeps the centre.
    run["window.resize"] = function(action)
        local s = target(action.up)
        if not s then return ok() end
        if s.fullscreen ~= 0 then return refused("Window is fullscreen") end
        local v = action.values
        absolute(v, "a resize")
        if v.x < 1 or v.y < 1 then return refused("Invalid size") end
        if s.floating then
            s.x, s.y = math.floor(s.x - (v.x - s.width) / 2 + 0.5), math.floor(s.y - (v.y - s.height) / 2 + 0.5)
            s.width, s.height = v.x, v.y
        end
        return ok()
    end
    run["window.fullscreen_state"] = function(action)
        local s = target(action.up)
        if not s then return ok() end
        local v = action.values
        if type(v.layout_aware) ~= "boolean" then violation("layout_aware left to Hyprland's default (true)") end
        if (v.action or "set") ~= "set" then violation("fullscreen_state " .. v.action .. " toggles") end
        local internal = math.max(0, math.min(math.floor(v.internal), 2))
        local client = math.max(0, math.min(math.floor(v.client), 2))
        if s.fullscreen == internal and s.client == client then return ok() end
        s.fullscreen, s.client = internal, client
        if internal ~= 0 then -- one fullscreen window per workspace
            for _, other in ipairs(f.windows) do
                if other ~= s and other.workspace == s.workspace and other.fullscreen ~= 0 then other.fullscreen = 0 end
            end
        end
        f:emit("window.fullscreen", wrap("window", s))
        return ok()
    end
    run["window.pin"] = function(action)
        local s = target(action.up)
        if not s then return ok() end
        if not s.floating or s.fullscreen ~= 0 then return refused("Window does not qualify to be pinned") end
        local a = action.values.action
        local want
        if a == "enable" or a == "on" then want = true elseif a == "disable" or a == "off" then want = false
        else want = not s.pinned end
        if want == s.pinned then return ok() end
        s.pinned = want
        if want and s.monitor and s.monitor.active then s.workspace = s.monitor.active end
        f:emit("window.pin", wrap("window", s))
        return ok()
    end
    run["window.tag"] = function(action)
        local s = target(action.up)
        if not s then return ok() end
        local tag = action.values.tag
        if tag:find("[^A-Za-z0-9_.:+%-]") then violation("a tag Hyprland would write into its JSON unescaped: " .. tag) end
        local sign, name = tag:sub(1, 1), tag:sub(2)
        if sign == "+" then s.tags[name] = true
        elseif sign == "-" then s.tags[name] = nil
        else s.tags[tag] = not s.tags[tag] or nil end
        return ok()
    end
    -- Actions::focus: its workspace shown (a special one on the focused monitor), the window focused, the
    -- pointer warped to its centre.
    run["focus"] = function(action)
        local s = target(action.up)
        if not s then return refused("hl.focus: window not found") end
        local m = f.focused_monitor
        local ws = s.workspace
        if ws and m.active ~= ws and m.special ~= ws then
            if ws.special then show_special(m, ws) else f.focused_monitor = ws.monitor; switch(ws.monitor, ws) end
        end
        focus_window(s, 3)
        local cx, cy = centre(s)
        if f.config["cursor.no_warps"] then
            f.focused_monitor = monitor_at(cx, cy) or f.focused_monitor
        else
            f.cursor = {x = cx, y = cy}
            f.warps = f.warps + 1
        end
        return ok()
    end
    -- f.fail[kind]: "refuse", "raise", "nil" (answers nothing) or "ignore" (answers ok, does nothing); or a
    -- function of the action giving one of those.
    local function dispatch(action)
        if type(action) ~= "table" or not run[action.kind] then error("hl.dispatch: expected a dispatcher") end
        f.dispatches[#f.dispatches + 1] = action
        local failure = f.fail[action.kind]
        if type(failure) == "function" then failure = failure(action) end
        if failure == "raise" then error("the dispatch raised") end
        if failure == "nil" then return nil end
        if failure == "refuse" then return refused("refused by the test") end
        if failure == "ignore" then return ok() end
        return run[action.kind](action)
    end
    -- HL.Monitor:set_special_workspace, as Hyprland 0.57.2 (LuaMonitor.cpp monitorSetSpecialWorkspace) has it:
    --   * an explicit nil hides whatever special workspace this monitor shows;
    --   * a string or number is a NAME: "x" means special:x ("" special:special), created when missing, shown;
    --   * a workspace object shows that workspace when it is a special one;
    --   * anything else (a table, no argument at all) is a config error that Hyprland reports to the user
    --     (pcall does not catch it), and then hides: a violation here.
    function set_special(self, ...)
        local m = state_of(self, "monitor")
        if not m then error("bad argument #1 to 'set_special_workspace' (HL.Monitor expected)") end
        local count, spec = select("#", ...), ...
        if count >= 1 and spec == nil then
            f.special_calls[#f.special_calls + 1] = m.name .. " nil"
            return hide_special(m)
        end
        local ws
        if type(spec) == "string" or type(spec) == "number" then
            local name = "special:" .. (tostring(spec) == "" and "special" or tostring(spec))
            ws = by_name(name) or create(new_special_id(), name, true, m)
        else
            ws = state_of(spec, "workspace")
            if not ws then
                violation("HLMonitor.set_special_workspace: expected a workspace object or selector")
                f.special_calls[#f.special_calls + 1] = m.name .. " error"
                return hide_special(m)
            end
            if not ws.special then return end
        end
        f.special_calls[#f.special_calls + 1] = m.name .. " " .. ws.name
        show_special(m, ws)
    end

    f.hl = {
        dsp = dsp,
        dispatch = dispatch,
        get_windows = function()
            local out = {}
            for _, s in ipairs(f.windows) do out[#out + 1] = wrap("window", s) end
            return out
        end,
        get_window = function(selector)
            local address = type(selector) == "string" and selector:match("^address:(0x%x+)$")
            if not address then violation("hl.get_window by " .. tostring(selector)); return nil end
            for _, s in ipairs(f.windows) do if s.mapped and s.address == address then return wrap("window", s) end end
        end,
        get_active_window = function() return wrap("window", f.focused) end,
        get_active_monitor = function() return wrap("monitor", f.focused_monitor) end,
        get_monitor = function(selector)
            for _, m in ipairs(f.monitors) do if m.name == selector or m.id == selector then return wrap("monitor", m) end end
        end,
        get_monitors = function()
            local out = {}
            for _, m in ipairs(f.monitors) do out[#out + 1] = wrap("monitor", m) end
            return out
        end,
        get_workspace = function(selector)
            f.lookups = f.lookups + 1
            local ws
            if type(selector) == "number" then ws = by_id(selector)
            elseif type(selector) == "string" then
                if selector:sub(1, 5) == "name:" then ws = by_name(selector:sub(6))
                elseif selector:sub(1, 8) == "special:" then ws = by_name(selector)
                elseif tonumber(selector) then ws = by_id(tonumber(selector))
                else ws = by_name(selector) end
            end
            return wrap("workspace", ws)
        end,
        get_workspaces = function()
            local out = {}
            for _, ws in ipairs(f.workspaces) do out[#out + 1] = wrap("workspace", ws) end
            return out
        end,
        get_config = function(key)
            if f.config[key] == nil then return nil, "unknown config key '" .. tostring(key) .. "'" end
            return f.config[key]
        end,
        config = function(values)
            for section, entries in pairs(values) do
                for key, value in pairs(entries) do
                    f.config[section .. "." .. key] = value
                    f.configs[#f.configs + 1] = section .. "." .. key .. "=" .. tostring(value)
                end
            end
        end,
        on = function(event, callback)
            local handler = {callback = callback}
            f.handlers[event] = f.handlers[event] or {}
            table.insert(f.handlers[event], handler)
            return {remove = function() handler.removed = true end, is_active = function() return not handler.removed end}
        end,
        -- Hyprland arms a new timer at once.
        timer = function(callback, options)
            if type(options) ~= "table" or options.type ~= "oneshot" or options.timeout ~= 1 then
                violation("a timer other than a 1 ms oneshot")
            end
            local timer = {callback = callback, enabled = true}
            function timer:set_enabled(value) self.enabled = value end
            function timer:set_timeout(value) self.timeout = value end
            function timer:is_enabled() return self.enabled end
            f.timers[#f.timers + 1] = timer
            return timer
        end,
        exec_cmd = function() error("Unexpected process launch") end,
    }

    -- The live layout: the Dell on the left with the 62 px dock at its bottom (a float, as Hyprland reports
    -- reservations), the laptop on the right. Workspace 2 on HDMI-A-1, 1 on eDP-1; the pointer in HDMI-A-1's middle.
    f.hdmi = {id = 1, name = "HDMI-A-1", x = -2566, y = 0, width = 2560, height = 1440, scale = 1, transform = 0,
        reserved = {top = 0.0, right = 0.0, bottom = 62.0, left = 0.0}}
    f.edp = {id = 0, name = "eDP-1", x = -6, y = 360, width = 1920, height = 1080, scale = 1, transform = 0,
        reserved = {top = 0.0, right = 0.0, bottom = 0.0, left = 0.0}}
    f.monitors = {f.hdmi, f.edp}
    f.hdmi.active = create(2, "2", false, f.hdmi)
    f.edp.active = create(1, "1", false, f.edp)
    f.focused_monitor = f.hdmi
    f.cursor = {x = -1286, y = 720}

    -- A workspace by number (on `m`, or HDMI-A-1), "special:NAME" (hidden, on the focused monitor) or "name:NAME".
    function f:workspace(selector, m)
        if type(selector) == "number" then return by_id(selector) or create(selector, tostring(selector), false, m or f.hdmi) end
        if selector:sub(1, 8) == "special:" then return by_name(selector) or create(new_special_id(), selector, true, m or f.focused_monitor) end
        local name = selector:gsub("^name:", "")
        return by_name(name) or create(new_named_id(), name, false, m or f.hdmi)
    end
    -- A mapped window, never focused yet (focus_history_id -1).
    function f:window(spec)
        spec = spec or {}
        local id = f.next_id
        f.next_id = id + 1
        local ws = f:workspace(spec.workspace or 2)
        local s = {address = string.format("0x5566e2%06x", id * 0x1c40), stable_id = 18000000 + id, pid = 4000 + id,
            class = spec.class or ("app" .. id), title = spec.title or ("Window " .. id), mapped = true,
            hidden = spec.hidden or false, floating = spec.floating ~= false, pinned = spec.pinned or false,
            fullscreen = spec.fullscreen or 0, client = spec.client or spec.fullscreen or 0,
            handler = spec.handler or "default", group = spec.group, tags = {}, x = spec.x or -2000, y = spec.y or 200,
            width = spec.w or 800, height = spec.h or 600, workspace = ws, monitor = ws.monitor}
        for _, tag in ipairs(spec.tags or {}) do s.tags[tag] = true end
        f.windows[#f.windows + 1] = s
        return wrap("window", s)
    end
    -- The user clicks these windows in turn: the last has the focus.
    function f:focus(...)
        for _, w in ipairs({...}) do focus_window(f:s(w), 5) end
    end
    function f:unfocus() f.focused = nil end
    function f:switch_to(m, selector) switch(m, f:workspace(selector, m)) end
    function f:point(x, y) f.cursor = {x = x, y = y} end
    function f:show(m, ws) show_special(m, ws) end
    -- A window that closes: still mapped while window.close runs, then gone; its object reads nil (or raises).
    function f:close(w, raising)
        local s = f:s(w)
        f:emit("window.close", w)
        local ws = s.workspace
        s.mapped, s.workspace, s.dead, s.raising = false, nil, true, raising
        for i, other in ipairs(f.windows) do if other == s then table.remove(f.windows, i); break end end
        for i, other in ipairs(f.history) do if other == s then table.remove(f.history, i); break end end
        if f.focused == s then f.focused = nil end
        collect(ws)
    end
    -- The next turn of the event loop: every armed timer fires once.
    function f:tick()
        local due = {}
        for _, timer in ipairs(f.timers) do if timer.enabled then due[#due + 1] = timer end end
        for _, timer in ipairs(due) do
            timer.enabled = false -- a oneshot
            local done, err = pcall(timer.callback)
            if not done then f.errors[#f.errors + 1] = "timer: " .. tostring(err) end
        end
        return #due
    end
    function f:armed()
        local n = 0
        for _, timer in ipairs(f.timers) do if timer.enabled then n = n + 1 end end
        return n
    end
    function f:listeners()
        local n = 0
        for _, list in pairs(f.handlers) do for _, handler in ipairs(list) do if not handler.removed then n = n + 1 end end end
        return n
    end
    function f:kinds(from)
        local out = {}
        for i = from or 1, #f.dispatches do out[#out + 1] = f.dispatches[i].kind end
        return out
    end
    function f:mark() return #f.dispatches + 1 end
    function f:clean()
        assert(#f.violations == 0, f.violations[1])
        assert(#f.errors == 0, f.errors[1])
    end
    return f
end
