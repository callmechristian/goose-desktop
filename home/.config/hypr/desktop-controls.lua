-- Explicit workspace and placement controls. No window moves on config load.
desktop_zones = dofile("/home/xhr1s/.config/hypr/window-zones.lua").start({previous = rawget(_G, "desktop_zones")})
-- Super+Shift+arrows (bound in hyprland.lua) and the command menu's window moves step on this grid.
desktop_grid = dofile("/home/xhr1s/.config/hypr/window-grid.lua").start({previous = rawget(_G, "desktop_grid")})
hl.bind("SUPER + M", function() desktop_zones.maximize() end, {description = "Maximize window / restore its previous geometry"})

local config_root = os.getenv("XDG_CONFIG_HOME")
if not config_root or config_root == "" then config_root = "/home/xhr1s/.config" end
local workspace_rules = config_root .. "/hypr/desktop-workspaces.generated.lua"
local rules_file = io.open(workspace_rules, "r")
if rules_file then
    rules_file:close()
    dofile(workspace_rules)
end

local function app(command) return hl.dsp.exec_cmd("uwsm-app -- " .. command) end

-- A module that throws while loading must not stop the rest of the config chain: the error becomes a fixed-text
-- notice (the module's label, never the error's text) and the module's global stays nil, which its users tolerate.
local function load_module(label, file, start)
    local ok, result = pcall(function()
        local module = dofile("/home/xhr1s/.config/hypr/" .. file)
        return start(module)
    end)
    if ok then return result end
    hl.exec_cmd("notify-send --app-name='Desktop controls' -- 'Desktop controls' '" .. label
        .. " did not load. The rest of the desktop settings did.'")
    return nil
end

-- Minimize: the window waits on a hidden workspace; Alt+Tab, the dock and the palette bring it back too. Should the
-- module not load, the keys do nothing and the rest of the config still loads.
if rawget(_G, "desktop_minimize") and desktop_minimize.stop then desktop_minimize.stop() end
desktop_minimize = load_module("Minimize", "window-minimize.lua", function(m) return m.start() end)
hl.bind("SUPER + H", function() if desktop_minimize then desktop_minimize.minimize() end end, {description = "Minimize window"})
hl.bind("SUPER + SHIFT + H", function() if desktop_minimize then desktop_minimize.restore_last() end end, {description = "Restore the last minimized window"})
hl.bind("SUPER + W", app("/home/xhr1s/.local/bin/desktop-workspaces --notify-errors choose"))
hl.bind("SUPER + SHIFT + W", app("/home/xhr1s/.local/bin/desktop-workspaces --notify-errors rename"))
hl.bind("SUPER + CTRL + W", app("/home/xhr1s/.local/bin/desktop-workspaces --notify-errors swap"),
    {description = "Swap this workspace's number with another"})
hl.bind("SUPER + Z", app("/home/xhr1s/.local/bin/desktop-window-layout"))

-- Cycle through open workspaces in numeric order, across monitors, with wraparound.
-- e selectors skip nonexistent workspaces; the normal move follows the window.
hl.bind("SUPER + CTRL + SHIFT + left", hl.dsp.window.move({workspace="e-1"}),
    {description="Move window to previous open workspace (circular)"})
hl.bind("SUPER + CTRL + SHIFT + right", hl.dsp.window.move({workspace="e+1"}),
    {description="Move window to next open workspace (circular)"})

local zone_keys = {
    {"left", "left"}, {"right", "right"}, {"up", "top"}, {"down", "bottom"},
    {"1", "top_left"}, {"2", "top_right"}, {"3", "bottom_left"}, {"4", "bottom_right"},
    {"C", "center"},
}
for _, binding in ipairs(zone_keys) do
    local zone = binding[2]
    hl.bind("SUPER + ALT + " .. binding[1], function() desktop_zones.snap(zone) end)
end

hl.bind("SUPER + A", app("/home/xhr1s/.local/bin/desktop-agent toggle"), {description = "Toggle agent workspace"})
hl.bind("SUPER + SHIFT + F", app("/home/xhr1s/.local/bin/desktop-file-search --notify-errors menu"))
hl.bind("SUPER + CTRL + F", app("/home/xhr1s/.local/bin/desktop-file-search-window"))

-- Escape a captured game pointer without closing or moving the game.
-- This registers the configured path, even when the plugin is already loaded.
-- Hyprland loads it after parsing and keeps it registered across reloads.
hl.plugin.load("/home/xhr1s/.local/lib/xhr1s-mouse-release/hyprland-mouse-release.so")
if rawget(_G, "desktop_mouse_escape") and desktop_mouse_escape.stop then desktop_mouse_escape:stop() end
desktop_mouse_escape = dofile("/home/xhr1s/.config/hypr/mouse-escape.lua").start()
hl.bind("SUPER + Escape", desktop_mouse_escape.release, {
    dont_inhibit = true,
    submap_universal = true,
    description = "Release captured mouse without hiding the app",
})

-- Alternate release: keep the earlier same-screen desktop/return behavior.
hl.bind("SUPER + SHIFT + Escape", desktop_mouse_escape.show_desktop, {
    dont_inhibit = true,
    submap_universal = true,
    description = "Show free desktop on this screen / return",
})

-- The camera bubble: a round camera view in a screen corner, over everything and click-through, so
-- it shows in recordings and calls. Its menu (the palette) picks the camera, position and size. It
-- fades and scales in by itself, so Hyprland adds no animation of its own.
hl.bind("SUPER + ALT + W", app("/home/xhr1s/.local/bin/desktop-webcam toggle"), {description = "Show or hide the camera bubble"})
hl.layer_rule({name = "goose-camera-bubble", match = {namespace = "^goose-camera-bubble$"}, no_anim = true})

-- Screenshots and desktop recordings with optional audio.
-- Region shortcuts open screenshot actions; Shift+Print captures all outputs.
hl.bind("Print", app("/home/xhr1s/.local/bin/desktop-capture region"), {description = "Screenshot region: choose save, copy, edit, or discard"})
hl.bind("SHIFT + Print", app("/home/xhr1s/.local/bin/desktop-capture full"), {description = "Screenshot all outputs: save and copy"})
hl.bind("SUPER + Print", app("/home/xhr1s/.local/bin/desktop-capture region"), {description = "Screenshot region: choose save, copy, edit, or discard"})
hl.bind("SUPER + SHIFT + S", app("/home/xhr1s/.local/bin/desktop-capture region"), {description = "Screenshot region: choose save, copy, edit, or discard"})
hl.bind("SUPER + SHIFT + Print", app("/home/xhr1s/.local/bin/desktop-capture record-stop"), {description = "Stop desktop recording"})
-- Recording keys start one and, pressed again, stop it: a region, or the focused screen.
hl.bind("CTRL + Print", app("/home/xhr1s/.local/bin/desktop-capture record-toggle --region"), {description = "Record a region / stop recording"})
hl.bind("SUPER + CTRL + Print", app("/home/xhr1s/.local/bin/desktop-capture record-toggle --screen"), {description = "Record the screen / stop recording"})
-- Instant replay keeps the last seconds of a screen in memory until a save. The save works while a game
-- holds the keyboard and inside submaps, and answers on screen (banners are hidden over games).
hl.bind("SUPER + ALT + R", app("/home/xhr1s/.local/bin/desktop-capture replay toggle"), {description = "Turn instant replay on or off"})
hl.bind("ALT + F10", app("/home/xhr1s/.local/bin/desktop-capture replay save"), {dont_inhibit = true, submap_universal = true, description = "Save instant replay"})


-- Clipboard and presentation utilities; preserve Super+V window floating.
hl.bind("SUPER + SHIFT + V", app("/home/xhr1s/.local/bin/desktop-clipboard menu"), {description = "Search clipboard history"})
hl.bind("SUPER + ALT + Print", app("/home/xhr1s/.local/bin/desktop-capture menu"), {description = "Recording controls and audio settings"})
hl.bind("SUPER + SHIFT + D", app("/home/xhr1s/.local/bin/desktop-presentation toggle"), {description = "Toggle presentation mode"})

-- Presenting: Super+Shift+P starts or ends a presentation (privacy on, the screen kept awake, the panel
-- mirrored to a projector); Super+Shift+D above stays the privacy switch alone. The
-- mirror and the pointer zoom are modules desktop-presentation also drives (`hyprctl eval`).
if rawget(_G, "goose_mirror") and goose_mirror.unload then goose_mirror.unload() end
goose_mirror = load_module("The presenting mirror", "presenter-mirror.lua", function(m) return m.load() end)
goose_zoom = load_module("The presenting zoom", "presenter-zoom.lua", function(m) return m.load() end)
hl.bind("SUPER + SHIFT + P", app("/home/xhr1s/.local/bin/desktop-presentation --notify-errors present toggle"), {description = "Start or stop presenting"})
hl.bind("SUPER + equal", function() if goose_zoom then goose_zoom.step(1.25) end end, {repeating = true, description = "Zoom in at the pointer"})
hl.bind("SUPER + minus", function() if goose_zoom then goose_zoom.step(0.8) end end, {repeating = true, description = "Zoom out"})
hl.bind("SUPER + CTRL + Z", function() if goose_zoom then goose_zoom.toggle(2) end end, {description = "Zoom 2x at the pointer, or back"})
-- pdfpc (desktop-presentation pdf) asks for its presenter console and its slides fullscreen on the screens it is
-- given, which Hyprland honours over the float-by-default rule; they only need to appear at once and keep their
-- screens awake. Its app id is its program name (it has no GApplication id or desktop file; verify live with
-- `hyprctl clients -j`), the other spelling its D-Bus name.
hl.window_rule({name = "goose-present-pdfpc", match = {class = "^(pdfpc|io[.]github[.]pdfpc)$"},
    no_anim = true, idle_inhibit = "fullscreen"})

-- Explicit local microphone capture; second press stops and transcribes.
hl.bind("SUPER + CTRL + Space", app("/home/xhr1s/.local/bin/desktop-dictation toggle"), {description = "Dictate text: start / stop microphone"})
hl.bind("SUPER + SHIFT + A", app("/home/xhr1s/.local/bin/desktop-dictation agent-toggle"), {description = "Voice question to GoOSe: start / stop microphone"})
hl.bind("SUPER + CTRL + A", app("/home/xhr1s/.local/bin/desktop-live-talk toggle"), {description = "Live talk: listen and reply until toggled off"})

-- Local reading and speech controls, available while a game owns the keyboard.
hl.bind("SUPER + CTRL + S", app("/home/xhr1s/.local/bin/desktop-speech selected"), {description = "Read selected text aloud"})
-- One command stops every voice at once: desktop speech and its queue, and GoOSe's own voice,
-- which desktop speech doesn't own (through the agent UI, then the agent service).
hl.bind("SUPER + CTRL + Escape", app("/home/xhr1s/.local/bin/desktop-agent stop-speech --all"), {dont_inhibit = true, submap_universal = true, description = "Stop speech and clear its queue"})
hl.bind("SUPER + CTRL + M", app("/home/xhr1s/.local/bin/desktop-speech mute toggle"), {dont_inhibit = true, submap_universal = true, description = "Mute / unmute text to speech"})

-- Drawing on screen (Super+Shift+I, then the goose-ink keys) and shortcut keys on screen (Super+Shift+K),
-- shown by the presenting overlay (desktop-present-overlay); the modules bind their own keys.
if rawget(_G, "goose_present_ink") and goose_present_ink.stop then goose_present_ink:stop() end
goose_present_ink = load_module("Drawing on screen", "presenter-ink.lua", function(m) return m.start() end)
if rawget(_G, "goose_present_keys") and goose_present_keys.stop then goose_present_keys:stop() end
goose_present_keys = load_module("Shortcut keys on screen", "presenter-keys.lua", function(m) return m.start() end)

-- Task manager: opens even while a game owns the keyboard, since a frozen game is the usual reason to want it.
hl.bind("CTRL + SHIFT + Escape", app("/home/xhr1s/.local/bin/desktop-taskmanager"), {description = "Task manager", dont_inhibit = true, submap_universal = true})

-- Ordinary local Markdown notes; no cloud or system-backup inclusion.
hl.bind("SUPER + SHIFT + N", app("/home/xhr1s/.local/bin/desktop-notes new"), {description = "New GoOSe Markdown note"})
-- Super+N: the dock's Notes menu on the focused screen (shell.qml's goose-dock:notes), where an open note is
-- one click or Enter away; its All notes button opens the library window.
hl.bind("SUPER + N", hl.dsp.global("goose-dock:notes"), {description = "Notes menu in the dock"})
-- Super+Ctrl+N: every open note onto this screen, and the same key puts them back where they were (notes-peek.lua).
-- What counts as a note is desktop-switcher.lua's title_key, handed over so the rule has no copy of its own here.
-- Should the module not load, the key does nothing and the rest of the config still loads.
if rawget(_G, "desktop_notes_peek") and desktop_notes_peek.stop then desktop_notes_peek.stop() end
desktop_notes_peek = load_module("Notes peek", "notes-peek.lua", function(m)
    return m.start({title_key = dofile("/home/xhr1s/.config/hypr/desktop-switcher.lua").title_key})
end)
hl.bind("SUPER + CTRL + N", function() if desktop_notes_peek then desktop_notes_peek.toggle() end end,
    {description = "Show all notes / put them back"})

