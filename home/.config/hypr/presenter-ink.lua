-- On-screen drawing while presenting: the goose-ink keys, the pointer feed that the laser and the
-- spotlight follow, and Super+Shift+I. The drawing itself is a Quickshell instance of its own,
-- ~/.local/lib/goose-present-overlay/shell.qml, which desktop-present-overlay starts and steers.
--
-- Keys. While the overlay draws, the submap goose-ink is on: P H A R L S E pick the pen, highlighter,
-- arrow, rectangle, laser, spotlight and eraser, 1-4 a colour, - and = the size, C clears, Ctrl+Z
-- undoes, and Escape (or Super+Shift+I again) stops drawing. Each key reaches the overlay as a global
-- shortcut (appid goose-ink). The submap binds nothing else, so the clicker's Page Up/Down, the arrows,
-- Space and B still reach the slides: the overlay never takes the keyboard.
--
-- Pointer. The laser and the spotlight let clicks and scrolling through to the slides, so the overlay
-- sees no pointer motion of its own then. While one of them is on, a 16 ms timer sends the pointer as
-- the custom event goose-ink-pointer:X,Y (layout pixels), and only when it moved. The laser draws its own
-- dot, so while it is on and the pointer is on the overlay's screen the arrow is hidden (cursor.invisible,
-- put back as it was whenever the laser, the feed or the overlay goes).
--
-- The overlay switches both through goose_present_ink.set(pid, ink, feed), passing its own pid. A
-- watchdog (every 2 s, only while something is on) stops the feed and leaves the submap once that
-- process is gone, so a crashed overlay never leaves the letter keys captured. Super+Shift+I enters the
-- submap at once, before the overlay is up; the overlay then has GRACE_S to attach. When anything else
-- ends the submap while the overlay draws, the overlay is told to stop (goose-ink:off), so it never
-- keeps the pointer without its keys.
--
-- Hyprland 0.56 builds a fresh Lua state on every config reload: this module starts again with
-- nothing on, and the overlay switches it back (it listens for configreloaded).
local M = {}

M.SUBMAP = "goose-ink"
M.OVERLAY = "/home/xhr1s/.local/bin/desktop-present-overlay"
M.CONFIG = "/home/xhr1s/.local/lib/goose-present-overlay/shell.qml"
M.EVENT = "goose-ink-pointer:"
M.FEED_MS = 16
M.WATCH_MS = 2000
M.GRACE_S = 8

-- The submap's keys: {keys, the goose-ink shortcut it sends, description}.
M.KEYS = {
    {"P", "pen", "Draw with the pen"},
    {"H", "highlighter", "Draw with the highlighter"},
    {"A", "arrow", "Draw arrows"},
    {"R", "rect", "Draw rectangles"},
    {"L", "laser", "Laser pointer"},
    {"S", "spotlight", "Spotlight"},
    {"E", "eraser", "Erase strokes"},
    {"C", "clear", "Clear the drawing"},
    {"CTRL + Z", "undo", "Undo the last change to the drawing"},
    {"1", "ember", "Ember ink"},
    {"2", "red", "Red ink"},
    {"3", "yellow", "Yellow ink"},
    {"4", "white", "White ink"},
    {"minus", "smaller", "Thinner ink or a smaller spotlight"},
    {"equal", "bigger", "Thicker ink or a bigger spotlight"},
}

-- Whether `pid` is a running overlay: its command line names the overlay's config. A pid that was
-- reused by anything else does not count.
function M.alive(pid, open)
    if math.type(pid) ~= "integer" or pid < 2 then return false end
    local file = (open or io.open)("/proc/" .. pid .. "/cmdline", "r")
    if not file then return false end
    local command = file:read("a") or ""
    file:close()
    return command:find(M.CONFIG, 1, true) ~= nil
end

-- The event text for a pointer position (layout pixels, whole).
function M.pointer_event(x, y)
    return M.EVENT .. math.floor(x) .. "," .. math.floor(y)
end

function M.start(options)
    options = options or {}
    local clock = options.clock or os.time
    local open = options.open or io.open
    local self = {owner = nil, inking = false, feeding = false, grace = 0, last = "", stopped = false, binds = {},
        laser = nil, saved_cursor = nil}

    -- Hide or show the arrow for the laser. The setting it had is saved and put back, unless something
    -- else changed it meanwhile.
    local function hide_cursor(hide)
        if hide == (self.saved_cursor ~= nil) then return end
        local now = hl.get_config("cursor.invisible")
        now = now == true or now == 1
        if hide then
            self.saved_cursor = now
            if not now then hl.config({cursor = {invisible = true}}) end
        else
            local saved = self.saved_cursor
            self.saved_cursor = nil
            if now and not saved then hl.config({cursor = {invisible = false}}) end
        end
    end

    local function sample()
        if self.stopped or not self.feeding then return end
        local position = hl.get_cursor_pos()
        if not position then return end
        local event = M.pointer_event(position.x, position.y)
        if event ~= self.last then
            self.last = event
            hl.dispatch(hl.dsp.event(event))
            if self.laser then
                local monitor = hl.get_monitor_at(position.x, position.y)
                hide_cursor(monitor ~= nil and monitor.name == self.laser)
            end
        end
    end
    self.feed = hl.timer(sample, {timeout = M.FEED_MS, type = "repeat"})
    self.feed:set_enabled(false)

    local function in_submap() return hl.get_current_submap() == M.SUBMAP end
    local function enter() if not in_submap() then hl.dispatch(hl.dsp.submap(M.SUBMAP)) end end
    local function leave() if in_submap() then hl.dispatch(hl.dsp.submap("reset")) end end

    local function set_feed(on)
        on = on == true and not self.stopped
        if not on then
            self.laser = nil
            hide_cursor(false)
        end
        if on == self.feeding then return end
        self.feeding = on
        -- A fresh start always sends the first position, even one that did not move.
        self.last = ""
        self.feed:set_enabled(on)
        if on then sample() end
    end

    local watchdog
    local function watch() watchdog:set_enabled(not self.stopped and (self.inking or self.feeding)) end
    -- The overlay is gone (or never came): undo what it had switched on.
    local function release()
        self.inking, self.owner = false, nil
        set_feed(false)
        leave()
        watch()
    end
    watchdog = hl.timer(function()
        if self.stopped or M.alive(self.owner, open) or clock() < self.grace then return end
        release()
    end, {timeout = M.WATCH_MS, type = "repeat"})
    watchdog:set_enabled(false)
    self.watchdog = watchdog

    -- From the overlay: its pid, whether it draws (the submap is on while it does), whether the laser or
    -- the spotlight needs the pointer, and the laser's screen (a monitor name) while the laser is on.
    function self.set(pid, ink, feed, laser)
        if self.stopped then return end
        if math.type(pid) == "integer" and pid > 1 then self.owner = pid end
        self.inking = ink == true
        if self.inking then enter() else leave() end
        set_feed(self.inking and feed == true)
        local was = self.laser
        self.laser = self.feeding and type(laser) == "string" and laser ~= "" and laser or nil
        if not self.laser then
            hide_cursor(false)
        elseif self.laser ~= was then
            self.last = "" -- look at the pointer now, moved or not
            sample()
        end
        watch()
    end

    -- Super+Shift+I: start drawing through the helper (it starts the overlay when needed) and take
    -- the keys at once, so a P pressed right after it already picks the pen.
    function self.begin()
        if self.stopped then return end
        self.grace = clock() + M.GRACE_S
        self.inking = true
        hl.dispatch(hl.dsp.exec_cmd("uwsm-app -- " .. M.OVERLAY .. " --notify-errors ink on"))
        enter()
        watch()
    end

    -- Escape, or Super+Shift+I again: stop drawing. The overlay also stops when the submap ends.
    function self.finish()
        if self.stopped then return end
        hl.dispatch(hl.dsp.global("goose-ink:off"))
        self.inking = false
        set_feed(false)
        leave()
        watch()
    end

    -- Something else ended the drawing keys (another submap, a reset from a script): drawing stops too, so
    -- the overlay never keeps the pointer without its keys. Changes this module makes itself clear
    -- `inking` first, so they never land here.
    self.subscription = hl.on("keybinds.submap", function(name)
        if self.stopped or not self.inking or name == M.SUBMAP then return end
        self.inking = false
        set_feed(false)
        hl.dispatch(hl.dsp.global("goose-ink:off"))
        watch()
    end)

    local function bind(keys, action, opts)
        local handle = hl.bind(keys, action, opts)
        if handle then self.binds[#self.binds + 1] = handle end
    end
    hl.define_submap(M.SUBMAP, function()
        for _, key in ipairs(M.KEYS) do
            bind(key[1], hl.dsp.global("goose-ink:" .. key[2]), {description = key[3]})
        end
        bind("Escape", function() self.finish() end, {description = "Stop drawing"})
        bind("SUPER + SHIFT + I", function() self.finish() end, {description = "Stop drawing"})
    end)
    bind("SUPER + SHIFT + I", function() self.begin() end, {description = "Draw on screen"})

    -- The drawing (full screen, below other overlays such as menus and the volume display: a
    -- higher order is drawn first) and the shortcut chips. No open or close animation: they
    -- fade themselves. Never no_screen_share: the mirror and recordings must show the ink.
    hl.layer_rule({name = "goose-present-ink", match = {namespace = "^goose-present-ink$"}, no_anim = true, order = 1})
    hl.layer_rule({name = "goose-present-keys", match = {namespace = "^goose-present-keys$"}, no_anim = true})

    function self:stop()
        if self.stopped then return end
        set_feed(false)
        self.stopped = true
        self.inking = false
        watchdog:set_enabled(false)
        if self.subscription then self.subscription:remove(); self.subscription = nil end
        for _, handle in ipairs(self.binds) do
            if handle.set_enabled then handle:set_enabled(false) end
        end
        self.binds = {}
    end

    return self
end

return M
