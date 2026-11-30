-- Shortcut keys on screen while presenting: the feed behind the overlay's key chips, and Super+Shift+K.
--
-- Hyprland sees every key before the binds do (input.keyboard.key: the XKB keycode, the time and the
-- state). While the overlay shows keys, and only then, this module listens and sends the shortcuts
-- among them as the custom event goose-keys:<mods>+<keycode> (mods in the order Super, Ctrl, Alt,
-- Shift; the overlay names the key). Plain typing never leaves the compositor:
--   - a key counts only with Ctrl, Super or the left Alt held, or when it is a named non-text key
--     (Esc, Tab, Enter, Backspace, F1-F12, the arrows, Home/End, Page Up/Down, Insert, Delete, Print,
--     Pause); Shift alone makes text, and AltGr (Alt_R) types characters, so neither counts;
--   - modifiers come from Hyprland's own record of the keys held down (hl.is_key_down), never from
--     a count of our own that could miss a release;
--   - nothing is sent while GoOSe's lock screen is up or a password manager (or an authentication
--     prompt) has focus.
-- Super+Shift+K toggles the chips through desktop-present-overlay, so it works whether or not the
-- overlay runs. The overlay switches the feed through goose_present_keys.set(pid, on) with its pid; a
-- watchdog drops the feed once that process is gone. Hyprland drops hl.on subscriptions when the
-- config reloads (0.56 builds a fresh Lua state), and the overlay switches the feed back on then.
local M = {}

M.OVERLAY = "/home/xhr1s/.local/bin/desktop-present-overlay"
M.CONFIG = "/home/xhr1s/.local/lib/goose-present-overlay/shell.qml"
M.EVENT = "goose-keys:"
M.WATCH_MS = 2000

-- XKB keycodes (evdev + 8).
local CTRL_L, CTRL_R, ALT_L, SUPER_L, SUPER_R, SHIFT_L, SHIFT_R = 37, 105, 64, 133, 134, 50, 62
-- Keys never shown by themselves: the modifiers, AltGr (Alt_R, 108), Caps Lock and Num Lock.
M.MODIFIERS = {[CTRL_L] = true, [CTRL_R] = true, [ALT_L] = true, [108] = true, [SUPER_L] = true,
    [SUPER_R] = true, [SHIFT_L] = true, [SHIFT_R] = true, [66] = true, [77] = true}
-- Named keys that never type text, shown even without a modifier.
M.NAMED = {}
for _, code in ipairs({9, 22, 23, 36, 104, 107, 110, 111, 112, 113, 114, 115, 116, 117, 118, 119, 127, 95, 96}) do
    M.NAMED[code] = true -- Esc BackSpace Tab Return KP_Enter Print Home Up Prior Left Right End Down Next Insert Delete Pause F11 F12
end
for code = 67, 76 do M.NAMED[code] = true end -- F1-F10
-- Windows whose keys stay private (class or initial class, any case): password managers, polkit and
-- pinentry prompts, the keyring's prompter and the dictation preview, as clipboard history uses.
M.PRIVATE = {"bitwarden", "keepass", "1password", "lastpass", "proton.?pass", "password", "polkit", "pinentry",
    "authenticator", "authentication", "gcr%-prompter", "xhr1s%-dictation%-preview"}

-- The event for a key press, or nil when it stays private. `down(code)` says whether a key is held.
function M.event(code, down)
    if math.type(code) ~= "integer" or M.MODIFIERS[code] then return nil end
    local super = down(SUPER_L) or down(SUPER_R)
    local ctrl = down(CTRL_L) or down(CTRL_R)
    local alt = down(ALT_L)
    local shift = down(SHIFT_L) or down(SHIFT_R)
    if not (super or ctrl or alt or M.NAMED[code]) then return nil end
    return M.EVENT .. (super and "Super+" or "") .. (ctrl and "Ctrl+" or "") .. (alt and "Alt+" or "")
        .. (shift and "Shift+" or "") .. code
end

local function read(open, path, format)
    local file = open(path, "r")
    if not file then return nil end
    local text = file:read(format)
    file:close()
    return text
end

-- Whether GoOSe's lock screen is up: desktop-lock holds $XDG_RUNTIME_DIR/goose-lock/lock for as long as
-- the session is locked and writes its pid into it. Lua cannot probe the flock, so the pid stands in:
-- the session is locked while that pid is a running desktop-lock.
function M.locked(open, runtime)
    local pid = (read(open, runtime .. "/goose-lock/lock", "l") or ""):match("^%s*(%d+)%s*$")
    if not pid then return false end
    local command = read(open, "/proc/" .. pid .. "/cmdline", "a")
    return command ~= nil and command:find("desktop-lock", 1, true) ~= nil
end

-- Whether a window's keys stay private.
function M.private_window(window)
    if not window then return false end
    local ok, names = pcall(function() return string.lower((window.class or "") .. " " .. (window.initial_class or "")) end)
    if not ok then return true end -- a window that went away under us: say nothing
    for _, pattern in ipairs(M.PRIVATE) do
        if names:find(pattern) then return true end
    end
    return false
end

-- Whether `pid` is a running overlay (see presenter-ink.lua).
function M.alive(pid, open)
    if math.type(pid) ~= "integer" or pid < 2 then return false end
    local command = read(open or io.open, "/proc/" .. pid .. "/cmdline", "a")
    return command ~= nil and command:find(M.CONFIG, 1, true) ~= nil
end

function M.start(options)
    options = options or {}
    local open = options.open or io.open
    local runtime = options.runtime or os.getenv("XDG_RUNTIME_DIR") or "/run/user/1000"
    local self = {owner = nil, subscription = nil, stopped = false, binds = {}}
    local function down(code) return hl.is_key_down(code) == true end

    local function on_key(code, _, state)
        if self.stopped or state ~= 1 then return end -- presses only: no releases, no repeats
        local event = M.event(code, down)
        if not event or M.locked(open, runtime) or M.private_window(hl.get_active_window()) then return end
        hl.dispatch(hl.dsp.event(event))
    end

    local watchdog
    local function listen(on)
        if on and not self.subscription and not self.stopped then
            self.subscription = hl.on("input.keyboard.key", on_key)
        elseif not on and self.subscription then
            self.subscription:remove()
            self.subscription = nil
        end
        watchdog:set_enabled(self.subscription ~= nil)
    end
    watchdog = hl.timer(function()
        if not M.alive(self.owner, open) then
            self.owner = nil
            listen(false)
        end
    end, {timeout = M.WATCH_MS, type = "repeat"})
    watchdog:set_enabled(false)
    self.watchdog = watchdog

    -- From the overlay: its pid and whether it shows keys.
    function self.set(pid, on)
        if self.stopped then return end
        if math.type(pid) == "integer" and pid > 1 then self.owner = pid end
        listen(on == true and M.alive(self.owner, open))
    end
    function self.listening() return self.subscription ~= nil end

    local handle = hl.bind("SUPER + SHIFT + K", hl.dsp.exec_cmd("uwsm-app -- " .. M.OVERLAY .. " --notify-errors keys toggle"),
        {description = "Show shortcut keys on screen", submap_universal = true})
    if handle then self.binds[1] = handle end

    function self:stop()
        if self.stopped then return end
        listen(false)
        self.stopped = true
        watchdog:set_enabled(false)
        for _, bind in ipairs(self.binds) do
            if bind.set_enabled then bind:set_enabled(false) end
        end
        self.binds = {}
    end

    return self
end

return M
