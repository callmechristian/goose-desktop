-- The one place that decides "this window is a game", and the rules for games that are not Proton.
--
-- A window is tagged `game` (a dynamic tag: the compositor lists it as `game*` in `hyprctl clients -j`
-- and in a Lua window's `tags`, and a rule's `match = {tag = "game"}` matches it) when
--   * its class is in CLASSES below, or
--   * it declares itself a game through content-type-v1 (content type `game`).
-- The dock, its edge cues, window-memory, the motion rules and the capture tool read the tag
-- (`M.is_game(window)` for Lua) instead of each keeping a class list. They keep the old
-- `steam_app_<N>` class check as a fallback, so nothing regresses if this file fails to load.
--
-- Loaded from hyprland.lua BEFORE goose-motion.lua: rules are evaluated in order when a window
-- maps, so a rule that matches the tag has to come after the rule that sets it.
local M = {}

-- Game window classes, as Lua patterns on the lower-cased class. A new native Linux game is one
-- line here: run `hyprctl clients` with the game open and use its `class`.
M.CLASSES = {
    "^steam_app_%d+$",  -- every Proton game
    "^warframe",        -- Warframe outside Steam's own class
    "^cs2$",            -- Counter-Strike 2 (native Linux, XWayland)
    "^from_the_depths", -- From the Depths (native Unity 6 player, XWayland): From_The_Depths.x86_64
}

-- The one game that gets the full treatment (the laptop panel, fullscreen, tearing).
M.CS2 = "^cs2$"

-- From the Depths (class From_The_Depths.x86_64, seen 2026-11-19) opens on the laptop panel and
-- nothing more: the game picks its own window mode.
-- Unity 6 misplaces mouse clicks in Fullscreen Window on a secondary screen (Unity issue 24153),
-- and the panel is XWayland's first output. The Steam class is a fallback should Steam ever set it.
M.FTD = "(?i)^(?:from_the_depths.*|steam_app_268650)$"

function M.is_game_class(class)
    if type(class) ~= "string" then return false end
    local lower = class:lower()
    for _, pattern in ipairs(M.CLASSES) do
        if lower:find(pattern) then return true end
    end
    return false
end

-- Whether a window carries the tag. A dynamic tag is stored with a trailing `*`.
function M.has_tag(w)
    local tags = w and w.tags
    if type(tags) ~= "table" then return false end
    for _, tag in ipairs(tags) do
        if tag == "game" or tag == "game*" then return true end
    end
    return false
end

function M.is_game(w)
    return M.has_tag(w) or M.is_game_class(w and (w.class or w.initial_class))
end

-- The class patterns as the RE2 expression Hyprland matches a class with (case-insensitive).
-- Hyprland's rule regexes must match the WHOLE class, so a pattern that is open at the end
-- ("^warframe", "^from_the_depths") gets `.*`; the Lua list keeps find() semantics.
function M.class_regex()
    local parts = {}
    for _, pattern in ipairs(M.CLASSES) do
        local re = pattern:gsub("%%(.)", function(c) return c == "d" and "\\d" or "\\" .. c end)
        if re:sub(-1) ~= "$" then re = re .. ".*" end
        parts[#parts + 1] = re
    end
    return "(?i)(?:" .. table.concat(parts, "|") .. ")"
end

-- Which internal panel connector the kernel reports connected: /sys/class/drm/card<N>-eDP-<M>/status.
-- At login the config loads before Hyprland has any monitors, so the kernel is asked, not Hyprland.
local function connected_panel(read)
    for card = 0, 7 do
        for _, name in ipairs({"eDP-1", "eDP-2"}) do
            local status = read(string.format("/sys/class/drm/card%d-%s/status", card, name))
            if type(status) == "string" and status:match("^connected") then return name end
        end
    end
    return nil
end

local function read_file(path)
    local file = io and io.open(path, "r")
    if not file then return nil end
    local text = file:read("l")
    file:close()
    return text
end

-- The laptop's own panel: eDP-1 on the Intel GPU, eDP-2 when the ASUS MUX switches it to the NVIDIA
-- one. A rule's monitor is fixed when the config loads (a MUX change needs a reboot anyway), so the
-- kernel's connector status decides first, then Hyprland's monitors (desktop-docking.lua's
-- preference), then eDP-1. `read` replaces the file reader in tests.
function M.panel(api, read)
    local ok_read, from_kernel = pcall(connected_panel, read or read_file)
    if ok_read and from_kernel then return from_kernel end
    local found = {}
    local ok, monitors = pcall(api.get_monitors)
    for _, monitor in ipairs(ok and type(monitors) == "table" and monitors or {}) do
        if type(monitor.name) == "string" then found[monitor.name] = true end
    end
    if found["eDP-1"] then return "eDP-1" end
    if found["eDP-2"] then return "eDP-2" end
    return "eDP-1"
end

function M.start(options)
    local api = options and options.hl or hl
    local read = options and options.read
    -- Master switch for tearing: only windows with `immediate` tear (the cs2 rule below).
    -- VRR 3 = adaptive sync only while a fullscreen window's content type is `game` (or `video`), so
    -- games below 144 fps stay smooth while fullscreen videos keep the fixed 144 Hz: switching VRR on
    -- blanks the panel for a moment, which the user does not want for every fullscreen video
    -- (2026-11-20; mode 2 did it for all fullscreen windows). XWayland games can't declare a content
    -- type, so the class rule sets `game` on every listed game; Zen and VLC declare none.
    -- Only the laptop panel is vrr_capable (60-144 Hz on the Intel side); the Dell is not.
    api.config({general = {allow_tearing = true}, misc = {vrr = 3}})
    api.window_rule({name = "goose-games-class", match = {class = M.class_regex()}, tag = "+game",
        content = "game"})
    api.window_rule({name = "goose-games-content", match = {content = "game"}, tag = "+game"})
    -- Counter-Strike 2 opens on whichever screen has the focus; the user plays on the laptop panel.
    api.window_rule({name = "goose-games-cs2", match = {class = M.CS2}, monitor = M.panel(api, read),
        fullscreen = true, immediate = true})
    api.window_rule({name = "goose-games-ftd", match = {class = M.FTD}, monitor = M.panel(api, read)})
    return M
end

return M
