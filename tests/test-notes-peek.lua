-- notes-peek.lua against a scripted Hyprland: no compositor is contacted.
--     lua5.4 tests/test-notes-peek.lua home/.config/hypr/notes-peek.lua
-- The scripted Hyprland is tests/fake_hyprland_windows.lua (what it models is described there): HDMI-A-1 (2560x1440
-- at -2566,0, a 62 px dock at its bottom) is the focused monitor with workspace 2 shown, eDP-1 (1920x1080 at -6,360)
-- shows workspace 1. The note rule is desktop-switcher.lua's title_key, loaded from its file next to this module's.
local path = arg[1] or "notes-peek.lua"
local dir = path:match("^(.*/)") or "./" -- the modules
local here = arg[0]:match("^(.*/)") or "./" -- the tests
local M = dofile(path)
local title_key = dofile(dir .. "desktop-switcher.lua").title_key
local SPECIAL = "special:goose-notes"
local MINIMIZED = "special:goose-minimized"
local tests = 0
local function check(name, fn)
    fn(); tests = tests + 1; print("PASS " .. name)
end
local function equal(a, b, what) assert(a == b, (what and what .. ": " or "") .. tostring(a) .. " ~= " .. tostring(b)) end
local function same(actual, expected)
    for i = 1, math.max(#actual, #expected) do
        assert(actual[i] == expected[i], "differs at " .. i .. ": " .. tostring(actual[i]) .. " ~= "
            .. tostring(expected[i]) .. " (got {" .. table.concat(actual, ", ") .. "})")
    end
end

local REASONS = {none = true, peeking = true, refused = true, busy = true, stopped = true}

local function fixture()
    local f = dofile(here .. "fake_hyprland_windows.lua")()
    -- Every answer is a boolean, and a false one says why: a bind callback's table would be read as its result.
    function f:start(options)
        options = options or {}
        options.hl = f.hl
        options.title_key = options.title_key or title_key
        local instance = M.start(options)
        for _, name in ipairs({"show", "restore", "toggle"}) do
            local raw = instance[name]
            instance[name] = function(...)
                local result, reason, extra = raw(...)
                assert(type(result) == "boolean", name .. " answered " .. type(result))
                assert(extra == nil, name .. " answered a third value")
                assert(result and reason == nil or not result and REASONS[reason], name .. " answered " .. tostring(reason))
                return result, reason
            end
        end
        f.instance = instance
        return instance
    end
    -- hyprctl reload: Hyprland rebuilds the Lua state, so listeners and timers go and no global survives.
    function f:reload()
        for _, list in pairs(f.handlers) do for _, handler in ipairs(list) do handler.removed = true end end
        for _, timer in ipairs(f.timers) do timer.enabled = false end
        return f:start()
    end
    -- A note window (class goose-notes, titled "<note> · <suffix>"), floating on workspace 2 of HDMI-A-1 by default.
    function f:note(spec)
        spec = spec or {}
        spec.class, spec.title = "goose-notes", spec.title or "Note · 574233"
        return f:window(spec)
    end
    function f:rect(w)
        local s = f:s(w)
        return string.format("%d,%d,%d,%d", s.x, s.y, s.width, s.height)
    end
    function f:home(w) local s = f:s(w); return s.workspace.name .. "@" .. s.monitor.name end
    function f:peeked(w) return f:s(w).workspace.name == SPECIAL end
    return f
end

-- The scene most checks start from: two notes on workspace 2 and one on the hidden workspace 3 (all HDMI-A-1), one
-- on eDP-1's workspace 1, a plain window focused, the All notes library, a hidden note and a minimized note.
local function scene()
    local f = fixture()
    local scene = {f = f}
    f:workspace(3, f.hdmi)
    scene.app = f:window({class = "foot", title = "shell", x = -2400, y = 800, w = 700, h = 500})
    scene.a = f:note({x = -2000, y = 200, w = 800, h = 600, title = "Alpha · 100001"})
    scene.b = f:note({x = -1000, y = 300, w = 400, h = 300, title = "Beta · 100002"})
    scene.c = f:note({workspace = 3, x = -1500, y = 100, w = 300, h = 200, title = "Gamma · 100003"})
    scene.d = f:note({workspace = 1, x = 100, y = 500, w = 500, h = 400, title = "Delta · 100004"})
    scene.library = f:window({class = "goose-notes", title = "GoOSe Notes", x = -800, y = 600, w = 300, h = 300})
    scene.hidden = f:note({hidden = true, title = "Hidden · 100005"})
    scene.waiting = f:note({workspace = MINIMIZED, x = -700, y = 100, w = 200, h = 200, title = "Waiting · 100006"})
    f:focus(scene.app)
    scene.peek = f:start()
    return scene
end

------------------------------------------------------------------------------------------------
-- Loading and the record

check("loading the file reads and dispatches nothing", function()
    local reads = 0
    local saved = rawget(_G, "hl")
    hl = setmetatable({}, {__index = function(_, key) reads = reads + 1; error("unexpected hl." .. key) end})
    local loaded = dofile(path)
    hl = saved
    equal(reads, 0); equal(type(loaded.start), "function"); equal(loaded.SPECIAL, SPECIAL)
end)
check("start() needs the switcher's title_key, listens to one event and arms nothing at rest", function()
    local f = fixture()
    assert(not pcall(M.start, {hl = f.hl}), "started without a title_key")
    f:note({})
    f:start()
    equal(#f.dispatches, 0); equal(#f.timers, 0); equal(f:listeners(), 1)
    equal(f:tick(), 0)
    f:clean()
end)
check("the note rule is the switcher's own title_key", function()
    equal(title_key("Alpha · 100001"), "100001"); equal(title_key("A · B · 574233"), "574233")
    equal(title_key("GoOSe Notes"), ""); equal(title_key("Trailing · "), "")
end)
check("the record: both ways, and junk is no record", function()
    local tag = "goose-notes-peek:w2:HDMI-A-1:-2000:200:800:600"
    local record = M.decode(tag)
    equal(record.home, "w2"); equal(record.monitor, "HDMI-A-1"); equal(record.x, -2000); equal(record.y, 200)
    equal(record.width, 800); equal(record.height, 600)
    equal(M.encode(record), tag)
    for _, other in ipairs({"goose-notes-peek:nmouse-free-HDMI-A-1-1:eDP-1:0:-5:1:1", "goose-notes-peek:x:x:-1000000:1000000:0:0"}) do
        equal(M.encode(M.decode(other)), other)
    end
    for _, junk in ipairs({"", "goose-minimized:1:w2:HDMI-A-1:0:0:1:1:0:0:d:0", "goose-notes-peek:w0:HDMI-A-1:0:0:1:1",
        "goose-notes-peek:w02:HDMI-A-1:0:0:1:1", "goose-notes-peek:w-2:HDMI-A-1:0:0:1:1", "goose-notes-peek:w2:HDMI/A:0:0:1:1",
        "goose-notes-peek:w2:HDMI-A-1:-0:0:1:1", "goose-notes-peek:w2:HDMI-A-1:0:0:-1:1", "goose-notes-peek:w2:HDMI-A-1:0:0:1",
        "goose-notes-peek:w2:HDMI-A-1:0:0:1:1:0", "goose-notes-peek:w2:HDMI-A-1:0.5:0:1:1", "goose-notes-peek:w2:HDMI-A-1:1000001:0:1:1",
        "goose-notes-peek:w2:HDMI-A-1:0:0:1:1\n", "goose-notes-peek:nfoo bar:HDMI-A-1:0:0:1:1", "goose-notes-peek:w2:HDMI-A-1:0:0:1:1*"}) do
        equal(M.decode(junk), nil, junk)
    end
    equal(M.encode({home = "w2", monitor = "HDMI-A-1", x = 0.5, y = 0, width = 1, height = 1}), nil)
    equal(M.encode({home = "w2", monitor = "a b", x = 0, y = 0, width = 1, height = 1}), nil)
end)

------------------------------------------------------------------------------------------------
-- Showing

check("show: every shown note on every workspace and screen comes to the focused screen, where it was", function()
    local s = scene()
    local f = s.f
    equal(s.peek.show(), true)
    for _, note in ipairs({s.a, s.b, s.c, s.d}) do assert(f:peeked(note), "a note was left behind") end
    -- Not notes, not shown, or not shown now: left where they are.
    equal(f:home(s.app), "2@HDMI-A-1"); equal(f:home(s.library), "2@HDMI-A-1"); equal(f:home(s.hidden), "2@HDMI-A-1")
    equal(f:s(s.waiting).workspace.name, MINIMIZED)
    equal(#s.waiting.tags, 0); equal(#s.library.tags, 0); equal(#s.app.tags, 0)
    -- The special workspace is shown on the focused screen, and nowhere else.
    equal(f.hdmi.special.name, SPECIAL); equal(f.edp.special, nil)
    same(f.reveals, {SPECIAL .. " on HDMI-A-1"})
    -- Their records.
    same(s.a.tags, {"goose-notes-peek:w2:HDMI-A-1:-2000:200:800:600"})
    same(s.b.tags, {"goose-notes-peek:w2:HDMI-A-1:-1000:300:400:300"})
    same(s.c.tags, {"goose-notes-peek:w3:HDMI-A-1:-1500:100:300:200"})
    same(s.d.tags, {"goose-notes-peek:w1:eDP-1:100:500:500:400"})
    -- Each keeps its place on its screen: the one from eDP-1 is shifted by the screens' offset.
    equal(f:rect(s.a), "-2000,200,800,600"); equal(f:rect(s.b), "-1000,300,400,300"); equal(f:rect(s.c), "-1500,100,300,200")
    equal(f:rect(s.d), "-2460,140,500,400")
    for _, note in ipairs({s.a, s.b, s.c, s.d}) do equal(f:s(note).monitor.name, "HDMI-A-1") end
    equal(s.peek.is_peeking(), true)
    f:clean()
end)
check("show while a peek is on is refused, and changes nothing", function()
    local s = scene()
    equal(s.peek.show(), true)
    local mark = s.f:mark()
    local result, reason = s.peek.show()
    equal(result, false); equal(reason, "peeking"); equal(#s.f.dispatches + 1, mark)
end)
check("a note too far off the focused screen for its smaller screen is brought inside; one that fits is not", function()
    local f = fixture()
    -- The peek is on eDP-1 (1920x1080 at -6,360) now: HDMI-A-1's notes come over by the offset (+2560, +360).
    f.focused_monitor = f.edp
    f.cursor = {x = 900, y = 900}
    local fits = f:note({x = -2000, y = 200, w = 500, h = 300})
    local far = f:note({x = -1000, y = 1000, w = 600, h = 300})
    local tall = f:note({x = -2200, y = 100, w = 700, h = 1200})
    local peek = f:start()
    equal(peek.show(), true)
    equal(f:rect(fits), "560,560,500,300")
    -- (1560,1360) would lie below eDP-1: into its work area (14 px of gap at each edge).
    equal(f:rect(far), "1300,1126,600,300")
    -- Taller than the area: no larger than it.
    equal(f:s(tall).height, 1052); equal(f:s(tall).width, 700)
    equal(f.edp.special.name, SPECIAL)
    -- Put back: untouched notes get the exact rectangle back, on their own screen.
    equal(peek.toggle(), true)
    equal(f:rect(fits), "-2000,200,500,300"); equal(f:rect(far), "-1000,1000,600,300")
    equal(f:rect(tall), "-2200,100,700,1200")
    f:clean()
end)
check("pinned, fullscreen and grouped notes are not moved", function()
    local f = fixture()
    local pinned = f:note({pinned = true})
    local full = f:note({fullscreen = 1})
    local grouped = f:note({group = {"0x1"}})
    local plain = f:note({})
    local peek = f:start()
    equal(peek.show(), true)
    equal(f:peeked(plain), true)
    for _, w in ipairs({pinned, full, grouped}) do equal(f:peeked(w), false); equal(#w.tags, 0) end
    f:clean()
end)
check("with no note to show, the dock's Notes menu opens instead, and nothing else happens", function()
    local f = fixture()
    f:window({class = "foot", title = "shell"})
    f:window({class = "goose-notes", title = "GoOSe Notes"}) -- the library is not a note
    f:note({workspace = MINIMIZED, title = "Waiting · 100006"})
    f:note({hidden = true})
    local peek = f:start()
    equal(peek.toggle(), true)
    same(f.globals, {"goose-dock:notes"})
    equal(#f.reveals, 0); equal(f.hdmi.special, nil); equal(peek.is_peeking(), false)
    equal(f:armed(), 0)
    f:clean()
end)

------------------------------------------------------------------------------------------------
-- Putting back

check("the key again puts every note back, to the pixel, and hands the focus back", function()
    local s = scene()
    local f = s.f
    equal(s.peek.toggle(), true)
    equal(s.peek.is_peeking(), true)
    equal(s.peek.toggle(), true)
    equal(f:home(s.a), "2@HDMI-A-1"); equal(f:home(s.b), "2@HDMI-A-1"); equal(f:home(s.c), "3@HDMI-A-1")
    equal(f:home(s.d), "1@eDP-1")
    equal(f:rect(s.a), "-2000,200,800,600"); equal(f:rect(s.b), "-1000,300,400,300"); equal(f:rect(s.c), "-1500,100,300,200")
    equal(f:rect(s.d), "100,500,500,400")
    for _, w in ipairs({s.a, s.b, s.c, s.d}) do equal(#w.tags, 0) end
    equal(f.hdmi.special, nil); equal(s.peek.is_peeking(), false)
    assert(f.focused == f:s(s.app), "the window focused before the peek has the focus again")
    equal(f:s(s.app).workspace.name, "2")
    -- The workspace a note's home needed is back (workspace 3 was gone with its only window).
    equal(f.hl.get_workspace(3) ~= nil, true)
    f:clean()
    -- And a peek can start again.
    equal(s.peek.toggle(), true); equal(f:peeked(s.a), true)
end)
check("a note moved or resized during the peek keeps its new place on the screen, put onto its home screen", function()
    local s = scene()
    local f = s.f
    equal(s.peek.show(), true)
    -- The user drags a, resizes b, and drags d (from eDP-1) to the middle of the Dell.
    local a, b, d = f:s(s.a), f:s(s.b), f:s(s.d)
    a.x = a.x + 50
    b.width, b.height = 520, 410
    d.x, d.y = -2000, 300
    equal(s.peek.toggle(), true)
    equal(f:rect(s.a), "-1950,200,800,600"); equal(f:rect(s.b), "-1000,300,520,410")
    equal(f:rect(s.c), "-1500,100,300,200")
    -- Its own screen is eDP-1: (-2000,300) on the Dell is (560,660) there.
    equal(f:home(s.d), "1@eDP-1"); equal(f:rect(s.d), "560,660,500,400")
    for _, w in ipairs({s.a, s.b, s.c, s.d}) do equal(#w.tags, 0) end
    f:clean()
end)
check("a note dragged over the Dell's edge toward a smaller screen is clamped onto that screen", function()
    local s = scene()
    local f = s.f
    equal(s.peek.show(), true)
    f:s(s.d).x, f:s(s.d).y = -300, 1000 -- the Dell's bottom right: (2260,1360) on eDP-1, past its edges
    equal(s.peek.toggle(), true)
    equal(f:home(s.d), "1@eDP-1"); equal(f:rect(s.d), "1400,1026,500,400") -- into the work area, 14 px of gap at the edges
end)
check("a note made during the peek (and a dialog) goes to the workspace shown on the screen the peek was on", function()
    local s = scene()
    local f = s.f
    equal(s.peek.show(), true)
    local fresh = f:note({workspace = SPECIAL, x = -1200, y = 400, w = 300, h = 300, title = "Fresh · 100099"})
    local dialog = f:window({workspace = SPECIAL, class = "goose-notes", title = "Delete this note?", x = -1100, y = 500, w = 200, h = 100})
    equal(f:s(fresh).workspace.name, SPECIAL)
    equal(s.peek.toggle(), true)
    equal(f:home(fresh), "2@HDMI-A-1"); equal(f:rect(fresh), "-1200,400,300,300")
    equal(f:home(dialog), "2@HDMI-A-1"); equal(#fresh.tags, 0)
    equal(f:home(s.a), "2@HDMI-A-1")
    f:clean()
end)
check("the focus goes back only if that window is still there and shown", function()
    -- Gone: closed during the peek.
    local s = scene()
    local f = s.f
    equal(s.peek.show(), true)
    f:close(s.app)
    equal(s.peek.toggle(), true)
    equal(f:peeked(s.a), false)
    f:clean()
    -- Not shown: the screen's workspace changed during the peek; the window must not pull it back.
    local t = scene()
    local g = t.f
    equal(t.peek.show(), true)
    g:switch_to(g.hdmi, 3)
    equal(t.peek.toggle(), true)
    equal(g.hdmi.active.id, 3)
    assert(g.focused ~= g:s(t.app), "the hidden window was focused")
    g:clean()
end)
check("a note focused before the peek is moved last, and has the focus back after it", function()
    local s = scene()
    local f = s.f
    f:focus(s.b)
    equal(s.peek.show(), true)
    equal(f:peeked(s.b), true)
    equal(f.hdmi.special.name, SPECIAL)
    equal(s.peek.toggle(), true)
    equal(f:home(s.b), "2@HDMI-A-1")
    assert(f.focused == f:s(s.b), "the note has the focus again")
    f:clean()
end)

------------------------------------------------------------------------------------------------
-- The peek ending by other means

check("clicking a regular window ends the peek: the notes go home on the next turn, and the focus stays put", function()
    local s = scene()
    local f = s.f
    equal(s.peek.show(), true)
    equal(f:armed(), 0)
    local other = f:window({class = "foot", title = "other", x = -2300, y = 100, w = 400, h = 300})
    f:focus(other) -- the click: the screen's own window takes the focus, which closes the special workspace
    equal(f.hdmi.special, nil)
    equal(f:armed(), 1)
    equal(f:peeked(s.a), true) -- not from inside the event
    equal(f:tick(), 1)
    for _, w in ipairs({s.a, s.b, s.c, s.d}) do equal(f:peeked(w), false); equal(#w.tags, 0) end
    equal(f:home(s.c), "3@HDMI-A-1"); equal(f:rect(s.a), "-2000,200,800,600"); equal(f:rect(s.d), "100,500,500,400")
    assert(f.focused == f:s(other), "the clicked window keeps the focus")
    equal(f:armed(), 0); equal(s.peek.is_peeking(), false)
    f:clean()
end)
check("toggling the workspace away (another special workspace, or its own toggle) also puts them back", function()
    local s = scene()
    local f = s.f
    equal(s.peek.show(), true)
    f.hl.get_monitor("HDMI-A-1"):set_special_workspace(nil)
    equal(f:tick(), 1)
    equal(f:peeked(s.a), false); equal(f:home(s.b), "2@HDMI-A-1")
    -- Another special workspace taking its place on the screen.
    equal(s.peek.show(), true)
    f:show(f.hdmi, f:workspace("special:scratch", f.hdmi))
    equal(f:tick(), 1)
    equal(f:peeked(s.a), false); equal(f.hdmi.special.name, "special:scratch")
    f:clean()
end)
check("our own dispatches arm nothing, and a peek that is still shown is left alone by the safety net", function()
    local s = scene()
    local f = s.f
    equal(s.peek.show(), true)
    equal(f:armed(), 0)
    equal(s.peek.toggle(), true)
    equal(f:armed(), 0)
    -- An event for a peek still shown (a second event for it) puts nothing back.
    equal(s.peek.show(), true)
    f:emit("workspace.special_active", f.hl.get_workspace("special:goose-notes"), f.hl.get_monitor("HDMI-A-1"))
    f:tick()
    equal(f:peeked(s.a), true)
    f:clean()
end)
check("start() after a reload: a hidden peek left behind is put back, a shown one is carried on", function()
    local s = scene()
    local f = s.f
    equal(s.peek.show(), true)
    f.hl.get_monitor("HDMI-A-1"):set_special_workspace(nil) -- the peek is hidden, the notes still on it, tagged
    f:reload()
    equal(f:armed(), 1)
    equal(f:peeked(s.a), true)
    equal(f:tick(), 1)
    for _, w in ipairs({s.a, s.b, s.c, s.d}) do equal(f:peeked(w), false); equal(#w.tags, 0) end
    equal(f:rect(s.a), "-2000,200,800,600"); equal(f:rect(s.d), "100,500,500,400"); equal(f:home(s.c), "3@HDMI-A-1")
    f:clean()
    -- Reloaded while shown: nothing is touched, the key puts them back.
    local t = scene()
    local g = t.f
    equal(t.peek.show(), true)
    local again = g:reload()
    equal(g:armed(), 0)
    equal(again.is_peeking(), true)
    equal(g:peeked(t.a), true)
    equal(again.toggle(), true)
    equal(g:peeked(t.a), false); equal(g:rect(t.d), "100,500,500,400"); equal(g.hdmi.special, nil)
    -- No memory of what was focused: nothing is focused for it.
    g:clean()
    -- The old instance does nothing after a reload replaced it.
    local old = t.peek
    old.stop()
    local result, reason = old.toggle()
    equal(result, false); equal(reason, "stopped")
end)
check("a stale tag on a note that is not waiting is taken off", function()
    local f = fixture()
    local w = f:note({tags = {"goose-notes-peek:w2:HDMI-A-1:0:0:1:1"}})
    local peek = f:start()
    equal(f:armed(), 1)
    f:tick()
    equal(#w.tags, 0)
    equal(f.hdmi.special, nil)
    f:clean()
end)
check("restore() with nothing peeked changes nothing and answers true", function()
    local f = fixture()
    f:note({})
    local peek = f:start()
    equal(peek.restore(), true); equal(peek.restore({focus = false}), true)
    equal(#f.dispatches, 0); equal(f.hdmi.special, nil)
    f:clean()
end)

------------------------------------------------------------------------------------------------
-- A compositor that says no

check("a refused tag leaves the note where it is, and the peek is not started", function()
    local f = fixture()
    local w = f:note({})
    local peek = f:start()
    f.fail["window.tag"] = "refuse"
    local result, reason = peek.show()
    equal(result, false); equal(reason, "refused")
    equal(f:peeked(w), false); equal(#w.tags, 0); equal(f.hdmi.special, nil); equal(peek.is_peeking(), false)
    f.fail["window.tag"] = "raise"
    result, reason = peek.show()
    equal(result, false); equal(reason, "refused")
    f.fail["window.tag"] = nil
    equal(peek.show(), true) -- not stuck busy
    f:clean()
end)
check("a move that does nothing (answered ok) takes the tag back off", function()
    local f = fixture()
    local w = f:note({})
    local peek = f:start()
    f.fail["window.move.workspace"] = "ignore"
    local result, reason = peek.show()
    equal(result, false); equal(reason, "refused")
    equal(#w.tags, 0); equal(f:peeked(w), false); equal(f.hdmi.special, nil)
    f.fail["window.move.workspace"] = nil
    f:clean()
end)
check("one note that cannot move does not hold the others back", function()
    local f = fixture()
    local stuck = f:note({title = "Stuck · 1"})
    local fine = f:note({title = "Fine · 2"})
    local peek = f:start()
    f.fail["window.move.workspace"] = function(action)
        if action.up.selector == "address:" .. stuck.address then return "ignore" end
    end
    equal(peek.show(), true)
    equal(f:peeked(fine), true); equal(f:peeked(stuck), false); equal(#stuck.tags, 0)
    f.fail["window.move.workspace"] = nil
    f:clean()
end)
check("a refused toggle falls back to the monitor's own way of showing the workspace", function()
    local f = fixture()
    local w = f:note({})
    local peek = f:start()
    f.fail["toggle_special"] = "refuse"
    equal(peek.show(), true)
    equal(f.hdmi.special.name, SPECIAL)
    f:clean()
    f.fail["toggle_special"] = nil
end)
check("a note that cannot move home keeps its tag, the answer is false, and the next key tries again", function()
    local s = scene()
    local f = s.f
    equal(s.peek.show(), true)
    f.fail["window.move.workspace"] = function(action)
        if action.up.selector == "address:" .. s.b.address then return "ignore" end
    end
    local result, reason = s.peek.toggle()
    equal(result, false); equal(reason, "refused")
    equal(f:peeked(s.b), true); equal(#s.b.tags, 1); equal(f:peeked(s.a), false); equal(#s.a.tags, 0)
    equal(f.hdmi.special, nil)
    f.fail["window.move.workspace"] = nil
    equal(s.peek.is_peeking(), true) -- it waits, hidden, with its record
    equal(s.peek.toggle(), true)
    equal(f:home(s.b), "2@HDMI-A-1"); equal(f:rect(s.b), "-1000,300,400,300"); equal(#s.b.tags, 0)
    f:clean()
end)
check("an error inside is a refusal, never a raise, and does not leave the module busy", function()
    local f = fixture()
    f:note({})
    local peek = f:start()
    local real = f.hl.get_windows
    f.hl.get_windows = function() error("boom") end
    local result, reason = peek.show()
    equal(result, false); equal(reason, "refused")
    f.hl.get_windows = real
    equal(peek.show(), true)
    f:clean()
end)
check("a closed window object handed to an event or read late changes nothing", function()
    local s = scene()
    local f = s.f
    equal(s.peek.show(), true)
    f:close(s.a, true) -- raises on every read
    f:emit("workspace.special_active", f.hl.get_workspace("special:goose-notes"), f.hl.get_monitor("HDMI-A-1"))
    f:tick() -- the net sees the workspace still shown, and does nothing
    equal(f:peeked(s.b), true)
    equal(s.peek.toggle(), true)
    equal(f:home(s.b), "2@HDMI-A-1")
    f:clean()
end)
check("stop() removes the listener and the timer", function()
    local s = scene()
    local f = s.f
    equal(s.peek.show(), true)
    f.hl.get_monitor("HDMI-A-1"):set_special_workspace(nil)
    equal(f:armed(), 1)
    s.peek.stop()
    equal(f:armed(), 0); equal(f:listeners(), 0)
    local result, reason = s.peek.show()
    equal(result, false); equal(reason, "stopped")
    equal(s.peek.is_peeking(), false)
end)

print(tests .. " checks passed")
