-- window-stacking.lua against a scripted Hyprland: no compositor is contacted.
--     lua5.4 tests/test-window-stacking.lua home/.config/hypr/window-stacking.lua
local M = dofile(arg[1] or "window-stacking.lua")
local tests = 0
local function check(name, fn)
    fn(); tests = tests + 1; print("PASS " .. name)
end
local function equal(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end

local DIALOG = {size = {x = 400, y = 300}}
local SUB_DIALOG = {size = {x = 200, y = 150}}
local function with(base, extra)
    local out = {}
    for k, v in pairs(base) do out[k] = v end
    for k, v in pairs(extra or {}) do out[k] = v end
    return out
end

-- The calls as "top <name>" / "bottom <name>", in order.
local function fixture()
    local f = {windows = {}, mru = {}, events = {}, calls = {}, next_id = 1, focus_calls = 0}
    f.hl = {
        get_windows = function(filter)
            local out = {}
            for _, w in ipairs(f.windows) do
                if w.mapped and (not filter or not filter.workspace or filter.workspace.id == w.workspace.id) then
                    out[#out + 1] = w
                end
            end
            return out
        end,
        get_active_window = function()
            for _, w in ipairs(f.windows) do if w.active then return w end end
        end,
        on = function(event, callback)
            assert(not f.events[event], "one listener per event: " .. event)
            f.events[event] = callback
            return {remove = function() f.events[event] = nil end}
        end,
        dsp = {window = {alter_zorder = function(values) return {values = values} end},
            focus = function(values) return {focus = values} end},
        dispatch = function(action)
            if action.focus then
                -- hl.dsp.focus takes a window object; the compositor announces window.active before returning.
                local w = action.focus.window
                assert(type(w) == "table" and w.mapped, "focus needs a mapped window")
                f.calls[#f.calls + 1] = "focus " .. w.name
                f.focus_calls = f.focus_calls + 1
                f:focus(w)
                return {ok = true}
            end
            local v = action.values
            f.calls[#f.calls + 1] = v.mode .. " " .. v.window.name
            return {ok = true}
        end,
    }
    function f:start(options)
        options = options or {}
        options.hl = f.hl
        f.instance = M.start(options)
        return f.instance
    end
    function f:emit(event, w) assert(self.events[event], event)(w) end
    -- Hyprland focuses a new window before it announces it; an unfocused one keeps the old focus.
    function f:open(name, class, pid, spec)
        spec = spec or {}
        local id = f.next_id
        f.next_id = id + 1
        local w = {name = name, address = string.format("0x%x", 0x5500 + id), stable_id = id, pid = pid,
            class = class, initial_class = class, mapped = true, hidden = false, floating = spec.floating ~= false,
            fullscreen = spec.fullscreen or 0, workspace = {id = spec.workspace or 1}, active = false,
            focus_history_id = 99, allowed_over_fullscreen = true, pinned = false,
            title = spec.title or name, size = spec.size == nil and {x = 1000, y = 700} or spec.size or nil}
        f.windows[#f.windows + 1] = w
        if not spec.unfocused then f:focus(w) end
        if not spec.silent then f:emit("window.open", w) end
        return w
    end
    function f:focus(w)
        for i, other in ipairs(f.mru) do
            if other == w then table.remove(f.mru, i); break end
        end
        table.insert(f.mru, 1, w)
        for i, other in ipairs(f.mru) do other.focus_history_id, other.active = i - 1, i == 1 end
        f:emit("window.active", w)
    end
    function f:close(w)
        f:emit("window.close", w)
        w.mapped = false
        for i, other in ipairs(f.mru) do
            if other == w then table.remove(f.mru, i); break end
        end
        for i, other in ipairs(f.windows) do
            if other == w then table.remove(f.windows, i); break end
        end
    end
    function f:fullscreen(w, state)
        w.fullscreen = state
        f:emit("window.fullscreen", w)
    end
    -- The calls since the last take.
    function f:take()
        local calls = f.calls
        f.calls = {}
        return table.concat(calls, ", ")
    end
    return f
end

check("an ordinary window is raised alone when it takes focus, as before", function()
    local f = fixture()
    f:start()
    f:open("a", "app-a", 10)
    f:open("b", "app-b", 20)
    f:take()
    f:focus(f.windows[1])
    equal(f:take(), "top a")
    f:focus(f.windows[2])
    equal(f:take(), "top b")
end)

check("a window that is not floating is not raised", function()
    local f = fixture()
    f:start()
    local tiled = f:open("tiled", "app-a", 10, {floating = false})
    equal(f:take(), "")
    f:focus(tiled)
    equal(f:take(), "")
end)

check("a fullscreen window lowers the other floats and is raised, as before", function()
    local f = fixture()
    f:start()
    f:open("a", "app-a", 10)
    f:open("b", "app-b", 20)
    local c = f:open("c", "app-c", 30)
    f:take()
    f:fullscreen(c, 2)
    equal(f:take(), "bottom b, bottom a, top c")
end)

check("a dialog of the focused app stays above its parent when the parent is clicked", function()
    local f = fixture()
    f:start()
    local main = f:open("evolution", "evolution", 100)
    f:take()
    local dialog = f:open("event", "evolution", 100, DIALOG)
    -- Focus came first, so the activation raised the dialog alone; its opening files it away.
    equal(f:take(), "top event, top evolution, top event")
    f:focus(main)
    equal(f:take(), "top evolution, top event")
    f:focus(dialog)
    equal(f:take(), "top evolution, top event")
end)

check("a dialog of a background app opens above its own parent and returns with it", function()
    local f = fixture()
    f:start()
    local main = f:open("evolution", "evolution", 100)
    local other = f:open("editor", "editor", 200)
    f:take()
    local dialog = f:open("reminder", "evolution", 100, with(DIALOG, {unfocused = true}))
    equal(f:take(), "top reminder")
    f:focus(main)
    equal(f:take(), "top evolution, top reminder")
    f:focus(other)
    equal(f:take(), "top editor")
    f:focus(dialog)
    equal(f:take(), "top evolution, top reminder")
end)

check("a dialog of a dialog is raised with the whole family, the activated line last", function()
    local f = fixture()
    f:start()
    local main = f:open("main", "app", 11)
    local first = f:open("first", "app", 11, DIALOG)
    local second = f:open("second", "app", 11, SUB_DIALOG) -- the most recently focused window is the parent
    f:take()
    f:focus(main)
    equal(f:take(), "top main, top first, top second")
    f:focus(first)
    equal(f:take(), "top main, top first, top second")
end)

check("two dialogs of one parent are both above it whichever is activated", function()
    local f = fixture()
    f:start()
    local main = f:open("main", "app", 11)
    local one = f:open("one", "app", 11, DIALOG)
    f:focus(main)
    local two = f:open("two", "app", 11, DIALOG)
    f:take()
    f:focus(one)
    equal(f:take(), "top main, top two, top one")
    f:focus(main)
    equal(f:take(), "top main, top one, top two")
end)

check("windows of another app or process are never dialogs", function()
    local f = fixture()
    f:start()
    f:open("a1", "app-a", 10)
    f:open("a-other-process", "app-a", 11)
    f:open("b", "app-b", 10)
    f:take()
    f:focus(f.windows[1])
    equal(f:take(), "top a1")
end)

check("peer windows of a browser, terminal or GoOSe app are not dialogs", function()
    for _, class in ipairs({"chromium", "chrome-abc-Default", "firefox", "foot", "goose-notes", "org.quickshell"}) do
        local f = fixture()
        f:start()
        local one = f:open("one", class, 7)
        local two = f:open("two", class, 7)
        f:take()
        f:focus(one)
        equal(f:take(), "top one")
        f:focus(two)
        equal(f:take(), "top two")
    end
end)

check("a file chooser of the portal belongs to the window that was focused before it", function()
    local f = fixture()
    f:start()
    local app = f:open("app", "evolution", 100)
    local other = f:open("other", "editor", 200)
    f:focus(app)
    f:take()
    local chooser = f:open("chooser", "xdg-desktop-portal-gtk", 555)
    f:take()
    f:focus(app)
    equal(f:take(), "top app, top chooser")
    f:focus(other)
    equal(f:take(), "top other")
    f:focus(chooser)
    equal(f:take(), "top app, top chooser")
end)

check("the fullscreen window's own dialogs are not lowered; other floats still are", function()
    local f = fixture()
    f:start()
    local bystander = f:open("bystander", "editor", 200)
    local game = f:open("game", "game", 300)
    local dialog = f:open("dialog", "game", 300, DIALOG)
    f:focus(game)
    f:take()
    f:fullscreen(game, 2)
    equal(f:take(), "bottom bystander, top game, top dialog")
end)

check("a dialog of another app is lowered like any float when a window goes fullscreen", function()
    local f = fixture()
    f:start()
    local main = f:open("main", "evolution", 100)
    local dialog = f:open("dialog", "evolution", 100, DIALOG)
    local game = f:open("game", "game", 300)
    f:take()
    f:fullscreen(game, 2)
    equal(f:take(), "bottom dialog, bottom main, top game")
    f:focus(dialog)
    equal(f:take(), "top main, top dialog")
end)

check("closing a parent hands its dialogs to the grandparent", function()
    local f = fixture()
    f:start()
    local main = f:open("main", "app", 11)
    local middle = f:open("middle", "app", 11, DIALOG)
    local leaf = f:open("leaf", "app", 11, SUB_DIALOG)
    f:close(middle)
    f:take()
    f:focus(main)
    equal(f:take(), "top main, top leaf")
end)

check("a closed dialog leaves its parent an ordinary window", function()
    local f = fixture()
    f:start()
    local main = f:open("main", "app", 11)
    local dialog = f:open("dialog", "app", 11, DIALOG)
    f:close(dialog)
    f:take()
    f:focus(main)
    equal(f:take(), "top main")
end)

check("two windows that open together are not each other's parent", function()
    local f = fixture()
    f:start()
    -- Both are mapped before either is announced.
    local a = f:open("a", "app", 11, {silent = true, title = "Preferences"})
    local b = f:open("b", "app", 11, {silent = true, title = "Properties"})
    f:emit("window.open", a)
    f:emit("window.open", b)
    f:take()
    f:focus(a)
    equal(f:take(), "top b, top a")
    f:focus(b)
    equal(f:take(), "top b, top a")
end)

check("two same-process, same-class windows of similar size stay peers", function()
    local f = fixture()
    f:start()
    local one = f:open("one", "evolution", 100)
    local two = f:open("two", "evolution", 100)
    local third = f:open("third", "evolution", 100, {size = {x = 950, y = 680}})
    -- Opening them raised only the focused one each time, exactly as for unrelated apps.
    equal(f:take(), "top one, top two, top third")
    f:focus(one)
    equal(f:take(), "top one")
    f:focus(two)
    equal(f:take(), "top two")
    f:focus(third)
    equal(f:take(), "top third")
end)

check("ordinary multi-window apps never become families, even with a smaller window", function()
    for _, class in ipairs({"org.gnome.Nautilus", "steam", "thunar", "dolphin"}) do
        local f = fixture()
        f:start()
        local one = f:open("one", class, 7)
        local small = f:open("small", class, 7, DIALOG)
        f:take()
        f:focus(one)
        equal(f:take(), "top one")
        f:focus(small)
        equal(f:take(), "top small")
    end
end)

check("a window without a size is a dialog only when its title says so", function()
    local f = fixture()
    f:start()
    local main = f:open("main", "app", 11)
    local blind = f:open("blind", "app", 11, {size = false, title = "Inbox"})
    f:take()
    f:focus(main)
    equal(f:take(), "top main")
    f:close(blind)
    local titled = f:open("titled", "app", 11, {size = false, title = "Preferences"})
    f:take()
    f:focus(main)
    equal(f:take(), "top main, top titled")
end)

check("a same-size window titled like a dialog is a dialog", function()
    local f = fixture()
    f:start()
    local main = f:open("main", "app", 11)
    f:open("prefs", "app", 11, {title = "Preferences"})
    f:take()
    f:focus(main)
    equal(f:take(), "top main, top prefs")
end)

check("a reload keeps the open dialogs", function()
    local f = fixture()
    local first = f:start()
    local main = f:open("main", "app", 11)
    f:open("dialog", "app", 11, DIALOG)
    first:stop()
    f.events = {}
    f:start({previous = first})
    f:take()
    f:focus(main)
    equal(f:take(), "top main, top dialog")
end)

check("a stopped module raises nothing and leaves no listeners", function()
    local f = fixture()
    local instance = f:start()
    f:open("a", "app", 11)
    instance:stop()
    equal(next(f.events), nil)
    equal(f:take(), "top a")
end)

-- Authentication prompts. Hyprland focuses a new window (window.active), then announces it (window.open);
-- the fixture's open() does the same, so the prompt is one step back in the focus history by then.
local function focused(f)
    local w = f.hl.get_active_window()
    return w and w.name
end

check("a prompt keeps the keyboard while eight notes open one after another", function()
    local f = fixture()
    f:start()
    local prompt = f:open("keyring", "gcr-prompter", 900)
    f:take()
    for i = 1, 8 do
        local note = f:open("note" .. i, "goose-notes", 700)
        equal(focused(f), "keyring")
        equal(prompt.focus_history_id, 0)
        equal(note.focus_history_id, 1)
        equal(f.focus_calls, i) -- one hand-back per window, no repeats
    end
end)

check("handing the keyboard back raises the prompt once, above the new window", function()
    local f = fixture()
    f:start()
    f:open("keyring", "gcr-prompter", 900)
    f:take()
    f:open("note", "goose-notes", 700)
    -- the note's activation raised it, its opening was a no-op, then the prompt is focused and raised
    equal(f:take(), "top note, focus keyring, top keyring")
end)

check("every authentication prompt class is handed the keyboard back", function()
    for _, class in ipairs(M.AUTH_PROMPTS) do
        for _, spelled in ipairs({class, class:upper()}) do
            local f = fixture()
            f:start()
            f:open("prompt", spelled, 900)
            f:open("other", "goose-notes", 700)
            equal(focused(f), "prompt")
        end
    end
    for _, class in ipairs({"gcr-prompter", "hyprpolkitagent", "org.gnupg.pinentry-qt", "pinentry-qt"}) do
        local found = false
        for _, listed in ipairs(M.AUTH_PROMPTS) do found = found or listed == class end
        assert(found, class)
    end
end)

check("a user who clicked another window after the prompt keeps their focus", function()
    local f = fixture()
    f:start()
    local mine = f:open("mine", "editor", 200)
    local prompt = f:open("keyring", "gcr-prompter", 900)
    f:focus(mine)                      -- the user clicked away: mine 0, keyring 1
    equal(prompt.focus_history_id, 1)
    f:take()
    -- A new window now takes the keyboard from mine, and the prompt is two steps back.
    local note = f:open("note", "goose-notes", 700)
    equal(prompt.focus_history_id, 2)
    equal(focused(f), "note")
    equal(f.focus_calls, 0)
    equal(f:take(), "top note")
    f:open("note2", "goose-notes", 700)
    equal(focused(f), "note2")
    equal(f.focus_calls, 0)
end)

check("a second prompt that opens while a prompt is focused keeps the focus", function()
    local f = fixture()
    f:start()
    f:open("keyring", "gcr-prompter", 900)
    f:take()
    local second = f:open("polkit", "hyprpolkitagent", 901)
    equal(focused(f), "polkit")
    equal(f.focus_calls, 0)
    -- the notes that follow go back to the newest prompt, not the older one
    f:open("note", "goose-notes", 700)
    equal(focused(f), "polkit")
    equal(second.focus_history_id, 0)
end)

check("a hidden or unmapped prompt is left alone", function()
    local f = fixture()
    f:start()
    local prompt = f:open("keyring", "gcr-prompter", 900)
    prompt.hidden = true
    f:open("note", "goose-notes", 700)
    equal(focused(f), "note")
    equal(f.focus_calls, 0)

    local g = fixture()
    g:start()
    local gone = g:open("keyring", "gcr-prompter", 900)
    g:close(gone)
    g:open("note", "goose-notes", 700)
    equal(focused(g), "note")
    equal(g.focus_calls, 0)
end)

check("a prompt on another workspace is not chased", function()
    local f = fixture()
    f:start()
    f:open("keyring", "gcr-prompter", 900, {workspace = 2})
    f:open("note", "goose-notes", 700, {workspace = 1})
    equal(focused(f), "note")
    equal(f.focus_calls, 0)
end)

check("a window that did not take the focus does not call the prompt back", function()
    local f = fixture()
    f:start()
    f:open("keyring", "gcr-prompter", 900)
    f:open("quiet", "goose-notes", 700, {unfocused = true})
    equal(focused(f), "keyring")
    equal(f.focus_calls, 0)
end)

check("handing the keyboard back does not recurse", function()
    local f = fixture()
    local instance = f:start()
    f:open("keyring", "gcr-prompter", 900)
    f:open("a", "goose-notes", 700)
    f:open("b", "goose-notes", 700)
    equal(f.focus_calls, 2) -- one per opening window; the prompt's own activation starts none
    equal(instance.restoring, false)
end)

check("a stopped module hands nothing back and leaves no listeners", function()
    local f = fixture()
    local instance = f:start()
    f:open("keyring", "gcr-prompter", 900)
    instance:stop()
    equal(next(f.events), nil)
    f.hl.on("window.active", function() end)
    f.hl.on("window.open", function() end)
    f:open("late", "goose-notes", 700)
    equal(f.focus_calls, 0)
    -- Even a stale handler that fires after stop() does nothing.
    equal(instance:restore_prompt(f.windows[2]), nil)
    equal(f.focus_calls, 0)
end)

check("the dialog family logic still runs when a prompt takes the keyboard back", function()
    local f = fixture()
    f:start()
    local main = f:open("evolution", "evolution", 100)
    f:open("keyring", "gcr-prompter", 900)       -- a dialog of evolution, the window focused before it
    f:take()
    f:open("note", "goose-notes", 700)
    equal(focused(f), "keyring")
    -- the prompt's activation raised its family: parent first, the prompt last
    equal(f:take(), "top note, focus keyring, top evolution, top keyring")
    f:focus(main)
    equal(f:take(), "top evolution, top keyring")
end)

print(string.format("%d checks passed", tests))
