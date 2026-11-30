-- The GoOSe desktop, Hyprland 0.57.0.
-- External monitors are left of the internal display. Native modes, readable scaling.
hl.monitor({ output = "", mode = "preferred", position = "auto-left", scale = "auto" })
hl.monitor({ output = "eDP-2", mode = "preferred", position = "auto-right", scale = 1 })
-- Use the saved layout when present; keep the first-boot arrangement as fallback.
if not pcall(dofile, "/home/xhr1s/.config/hypr/display-layout.generated.lua") then
    hl.monitor({ output = "eDP-1", mode = "preferred", position = "auto-right", scale = 1 })
    hl.monitor({ output = "HDMI-A-1", mode = "2560x1440@59.95", position = "auto-left", scale = 1 })
end

hl.env("XCURSOR_SIZE", "24")
hl.env("HYPRCURSOR_SIZE", "24")

-- Gap/border come from ~/.config/goose/ui.json via goose-ui-apply; defaults if not generated yet.
local ui_ok, ui = pcall(dofile, "/home/xhr1s/.config/hypr/goose-ui.generated.lua")
if not ui_ok or type(ui) ~= "table" then
    ui = {gap = 14, gaps_out = 14, gaps_in = 7, border_size = 1}
    goose_ui = ui
end

hl.config({
    general = {
        layout = "dwindle", gaps_in = ui.gaps_in, gaps_out = ui.gaps_out, border_size = ui.border_size,
        resize_on_border = true,
        -- Mouse moves and resizes snap to other windows and the screen edges (distances in px).
        -- respect_gaps keeps the same gaps the grid keeps: gaps_in on both sides of a window, so
        -- 2 x gaps_in between windows, and gaps_out at the screen edges.
        snap = { enabled = true, respect_gaps = true, window_gap = 12, monitor_gap = 12 },
        col = { active_border = "rgb(34383b)", inactive_border = "rgb(24272a)" },
    },
    decoration = { rounding = 10, blur = { enabled = false }, shadow = { enabled = false } },
    -- Motion policy is loaded below, with persisted Subtle/Reduced/Off modes.
    dwindle = { preserve_split = true },
    input = {
        kb_layout = "us", follow_mouse = 0,
        accel_profile = "flat", -- Constant pointer response; no mouse acceleration.
        touchpad = { natural_scroll = true, tap_to_click = true },
    },
    -- allow_session_lock_restore: a lock screen that crashes leaves the session locked, and desktop-lock's new
    -- one takes over (the old client is gone) instead of Hyprland refusing it.
    misc = { disable_hyprland_logo = true, force_default_wallpaper = 0, allow_session_lock_restore = true },
    -- Hyprland logs nothing by default. Keep the log (with timestamps) so a window or app that
    -- vanishes, e.g. a client dropped for a protocol error, leaves a reason. The file under
    -- $XDG_RUNTIME_DIR/hypr/<instance>/ is in RAM and gone after a reboot; stdout goes to the
    -- journal on disk (journalctl --user -u wayland-wm@hyprland.desktop.service).
    -- Applies on reload, not via hyprctl eval.
    debug = { disable_logs = false, disable_time = false, enable_stdout_logs = true },
})

-- This static rule applies when a window opens; Super+V can then tile it.
hl.window_rule({ name = "float-by-default", match = { class = ".*" }, float = true, center = true })

-- System authentication prompts (the keyring unlock, the polkit agent, pinentry) are pinned: a pinned
-- float is drawn after every other window, above fullscreen ones too, and is hit-tested first, so a
-- window that opens later cannot bury the prompt. (Pinning does not keep the keyboard: window-stacking.lua
-- hands focus back.) The class list lives in window-stacking.lua. Rule regexes are RE2 and must match
-- the whole app id; each name is escaped and matched without regard to case.
local stacking_ok, stacking_module = pcall(dofile, "/home/xhr1s/.config/hypr/window-stacking.lua")
if stacking_ok and type(stacking_module) == "table" and type(stacking_module.AUTH_PROMPTS) == "table" then
    local alternatives = {}
    for i, class in ipairs(stacking_module.AUTH_PROMPTS) do alternatives[i] = class:gsub("%p", "\\%0") end
    hl.window_rule({ name = "auth-prompts-above",
        match = { class = "(?i)^(?:" .. table.concat(alternatives, "|") .. ")$" },
        float = true, pin = true })
end

-- Let Chromium hide its PWA title bar while the window stays floating and resizable.
-- Match only these installed apps; ordinary Chromium windows keep their controls.
hl.window_rule({ name = "clean-pwa-gemini",
    match = { class = "^chrome-gdfaincndogidkdcdkhapmbffkckdkhn-Default$" },
    fullscreen_state = "0 2" })
hl.window_rule({ name = "clean-pwa-whatsapp",
    match = { class = "^chrome-hnpfjngllnobngcgfapefoaidbinmjnm-Default$" },
    fullscreen_state = "0 2" })

-- uwsm-app is the client of uwsm's app daemon, which runs uwsm's own `app` code: the same scope and
-- slice as `uwsm app --`, in about a third of the time (28 ms against 78 ms per launch).
local function app(command) return hl.dsp.exec_cmd("uwsm-app -- " .. command) end
hl.bind("SUPER + Return", app("foot"))
-- The full path, as for zen below: the session PATH has no ~/.local/bin, so a bare name reaches /usr/bin/thunar and
-- never the wrapper that runs the patched build (GoOSe-styled copy progress window).
hl.bind("SUPER + E", app("/home/xhr1s/.local/bin/thunar"))
hl.bind("SUPER + B", app("/home/xhr1s/.local/bin/zen"))
-- Super+D / Super+R (apps), Super+Space (menu) and Super+/ (keys): the resident palette
-- (goose-launcher/resident.qml) opens on the key press itself, a global shortcut with no process to
-- start, so typing straight away lands in its search field. Until it runs (before it loads at
-- login, after a crash) the one-shot launcher opens instead, and the resident starts for the next
-- press.
-- Hyprland drops a global shortcut nobody registered without a word, so a key must not rely on a
-- resident that predates its mode: a deploy makes these binds live before it restarts the resident,
-- and --no-restart never does. The resident says what it serves: resident.pid holds its pid and, on a
-- second line, the modes it registers ("menu apps actions keys"). A file of one line is an instance
-- from before that line existed, which registers `apps` alone; a mode it lacks opens the one-shot.
local resident_launcher = "/home/xhr1s/.local/lib/goose-launcher/resident.qml"
local launcher_pid_file = (os.getenv("XDG_RUNTIME_DIR") or "/run/user/1000") .. "/goose-launcher/resident.pid"
-- Whether an instance of the resident runs, and whether it serves `mode`.
local function launcher_state(mode)
    local file = io.open(launcher_pid_file, "r")
    if not file then return false, false end
    local text = file:read("a") or ""
    file:close()
    local first, rest = text:match("^([^\n]*)\n?(.*)")
    local pid = first:match("^%d+$")
    if not pid then return false, false end
    local cmdline = io.open("/proc/" .. pid .. "/cmdline", "r")
    if not cmdline then return false, false end
    local command = cmdline:read("a") or ""
    cmdline:close()
    if not command:find(resident_launcher, 1, true) then return false, false end
    if mode == "apps" then return true, true end
    for served in rest:match("^[^\n]*"):gmatch("%S+") do
        if served == mode then return true, true end
    end
    return true, false
end
-- The window a menu acts on is the one focused when its key went down, not whatever has focus once
-- the palette holds the keyboard. The palette's window actions apply only while that window is
-- still the active one (desktop-commands run-action); with none focused there is nothing to act on.
local function remember_palette_target()
    local window = hl.get_active_window()
    if window and window.mapped and not window.hidden and window.workspace then
        desktop_palette_target = {id = window.stable_id, pid = window.pid, workspace = window.workspace.id}
    else
        desktop_palette_target = nil
    end
end
local function open_palette(mode)
    local running, serves = launcher_state(mode)
    if serves then
        if mode == "menu" or mode == "actions" then remember_palette_target() end
        hl.dispatch(hl.dsp.global("goose-launcher:" .. mode))
        return
    end
    hl.dispatch(app("/home/xhr1s/.local/bin/desktop-commands --notify-errors " .. mode))
    -- A resident that runs but lacks this mode is left alone (a second one would be turned away).
    -- A new one serves only the next press, so it starts through `uwsm app --`, which does not use
    -- the daemon: two uwsm-app clients at once, with this and the one-shot, would each restart a
    -- daemon whose pipes are missing, as they are at the first press after login (see hyprland.start).
    if not running then
        hl.dispatch(hl.dsp.exec_cmd("uwsm app -- /usr/bin/quickshell --no-duplicate --path " .. resident_launcher))
    end
end
hl.bind("SUPER + D", function() open_palette("apps") end, { description = "Find an app" })
hl.bind("SUPER + R", function() open_palette("apps") end, { description = "Find an app" })
hl.bind("SUPER + Space", function() open_palette("menu") end, { description = "Search desktop commands" })
hl.bind("SUPER + slash", function() open_palette("keys") end, { description = "Show keyboard shortcuts" })
-- Super+. (quick reply): goose-notify's overlay (goose-notify/notify.qml hosts QuickReply.qml) opens on the
-- key press itself, a global shortcut with no process to start, so typing straight away lands in its reply
-- field. Hyprland drops a global shortcut nobody registered without a word, so the key relies on the
-- instance only while $XDG_RUNTIME_DIR/goose-notify/notify.pid names a live one (its cmdline holds the
-- path) and lists `quick-reply` on its second line. Otherwise the key leaves a request
-- (quick-reply.request, the epoch time in ms) for the instance to find, and starts goose-notify when none
-- runs (the same command as hyprland.start, so the Task Manager knows it): the new instance reads a
-- request younger than 5 s, removes it, says "Quick reply is starting" from inside and opens quick reply
-- when it is ready. No notify-send here: with the notification name free it would D-Bus-activate a second
-- goose-notify at the moment this one starts, and two instances racing for the name and the shortcuts.
local notify_qml = "/home/xhr1s/.local/lib/goose-notify/notify.qml"
local notify_dir = (os.getenv("XDG_RUNTIME_DIR") or "/run/user/1000") .. "/goose-notify"
-- Whether an instance of goose-notify runs, and whether it serves quick reply.
local function notify_state()
    local file = io.open(notify_dir .. "/notify.pid", "r")
    if not file then return false, false end
    local text = file:read("a") or ""
    file:close()
    local first, rest = text:match("^([^\n]*)\n?(.*)")
    local pid = first:match("^%d+$")
    if not pid then return false, false end
    local cmdline = io.open("/proc/" .. pid .. "/cmdline", "r")
    if not cmdline then return false, false end
    local command = cmdline:read("a") or ""
    cmdline:close()
    if not command:find(notify_qml, 1, true) then return false, false end
    for served in rest:match("^[^\n]*"):gmatch("%S+") do
        if served == "quick-reply" then return true, true end
    end
    return true, false
end
local function open_quick_reply()
    local running, serves = notify_state()
    if serves then
        hl.dispatch(hl.dsp.global("goose-notify:quick-reply"))
        return
    end
    hl.dispatch(hl.dsp.exec_cmd(
        [[/bin/sh -c 'd="${XDG_RUNTIME_DIR:-/run/user/1000}/goose-notify" && mkdir -p -m 700 "$d" && ]]
        .. [[date +%s%3N > "$d/quick-reply.request.$$" && mv -f "$d/quick-reply.request.$$" "$d/quick-reply.request"']]))
    if not running then
        hl.dispatch(hl.dsp.exec_cmd("uwsm app -- /usr/bin/quickshell --no-duplicate --path " .. notify_qml))
    end
end
hl.bind("SUPER + period", open_quick_reply, { description = "Quick reply" })
hl.bind("SUPER + comma", app("/home/xhr1s/.config/hypr/desktop-menu"))
-- desktop-lock supervises the Quickshell lock screen and is single-instance.
hl.bind("SUPER + L", app("/home/xhr1s/.local/bin/desktop-lock"))
hl.bind("SUPER + Q", hl.dsp.window.close())
hl.bind("SUPER + V", hl.dsp.window.float({ action = "toggle" }))
hl.bind("SUPER + F", hl.dsp.window.fullscreen({ mode = "fullscreen", action = "toggle" }))
-- Reversible Super+M is installed with the shared placement controls below.
hl.bind("SUPER + J", hl.dsp.layout("togglesplit"))
hl.bind("SUPER + SHIFT + R", hl.dsp.exec_cmd("hyprctl reload"))
hl.bind("SUPER + CTRL + R", app("quickshell --no-duplicate"))

-- A quiet edge at rest; a short neutral cue only for keyboard navigation.
-- The reusable timer is disarmed at rest: no polling or idle wakeups.
local selectorTimer
local function clearSelector()
    selectorTimer:set_enabled(false)
    hl.config({general = {col = {active_border = "rgb(34383b)"}}})
end
selectorTimer = hl.timer(clearSelector, {timeout = 650, type = "repeat"})
selectorTimer:set_enabled(false)
local function selectWindow(action)
    return function()
        hl.dispatch(action)
        hl.config({general = {col = {active_border = "rgb(989c9f)"}}})
        selectorTimer:set_timeout(650)
    end
end

-- Super+Shift+arrows move the window on a grid that follows its size, the screen edges and the other
-- windows (window-grid.lua, loaded with desktop-controls.lua); holding the keys keeps stepping, and a
-- tiled window moves that way in the layout. Holding Space as well sends it to that edge.
-- Super+Ctrl+arrows resize it by its right/bottom edge on the same stops (grow: Right/Down, shrink:
-- Left/Up); a tiled window adjusts its split instead.
local edge = { left = "left", right = "right", up = "top", down = "bottom" }
for _, direction in ipairs({"left", "right", "up", "down"}) do
    hl.bind("SUPER + " .. direction, selectWindow(hl.dsp.focus({ direction = direction })))
    hl.bind("SUPER + SHIFT + " .. direction, function() desktop_grid.move(direction) end,
        { repeating = true, description = "Move window " .. direction .. " on the grid" })
    hl.bind("SUPER + SHIFT + Space + " .. direction, function() desktop_grid.edge(direction) end,
        { description = "Move window to the " .. edge[direction] .. " edge" })
    hl.bind("SUPER + CTRL + " .. direction, function() desktop_grid.resize(direction) end,
        { repeating = true, description = "Resize window " .. direction .. " on the grid" })
end
for i = 1, 10 do
    local key = i % 10
    hl.bind("SUPER + " .. key, hl.dsp.focus({ workspace = i }))
    hl.bind("SUPER + SHIFT + " .. key, hl.dsp.window.move({ workspace = i }))
end
hl.bind("SUPER + mouse_down", hl.dsp.focus({ workspace = "m+1" }))
hl.bind("SUPER + mouse_up", hl.dsp.focus({ workspace = "m-1" }))
hl.bind("SUPER + mouse:272", hl.dsp.window.drag(), { mouse = true })
hl.bind("SUPER + mouse:273", hl.dsp.window.resize(), { mouse = true })

hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd("/home/xhr1s/.local/bin/desktop-feedback volume-up"), { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd("/home/xhr1s/.local/bin/desktop-feedback volume-down"), { locked = true, repeating = true })
hl.bind("XF86AudioMute", hl.dsp.exec_cmd("/home/xhr1s/.local/bin/desktop-feedback mute"), { locked = true })
hl.bind("XF86AudioMicMute", hl.dsp.exec_cmd("/home/xhr1s/.local/bin/desktop-feedback mic-mute"), { locked = true })
hl.bind("XF86MonBrightnessUp", hl.dsp.exec_cmd("/home/xhr1s/.local/bin/desktop-feedback brightness-up"), { locked = true, repeating = true })
hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd("/home/xhr1s/.local/bin/desktop-feedback brightness-down"), { locked = true, repeating = true })

hl.on("hyprland.start", function()
    -- UWSM finalizes the compositor environment before these applications start.
    hl.exec_cmd("uwsm finalize")
    -- The app daemon behind uwsm-app (every bind above): start it now, so the first launch after login
    -- finds it running. These login launches keep `uwsm app --`: uwsm-app restarts a daemon whose pipes
    -- are missing before it takes its lock, so several of them at once could restart it under each
    -- other's requests, and a lost reply is a ten-second timeout, an app that never starts.
    hl.exec_cmd("systemctl --user start wayland-wm-app-daemon.service")
    -- goose-notify owns org.freedesktop.Notifications (the notification cards, their history and quick reply).
    -- A notification sent while it is down starts it through goose-notify.service, so this only starts it early.
    hl.exec_cmd("uwsm app -- /usr/bin/quickshell --no-duplicate --path /home/xhr1s/.local/lib/goose-notify/notify.qml")
    hl.exec_cmd("uwsm app -- /usr/lib/hyprpolkitagent/hyprpolkitagent")
    hl.exec_cmd("uwsm app -- quickshell --no-duplicate")
    hl.exec_cmd("uwsm app -- /home/xhr1s/.local/bin/desktop-background-start")
    hl.exec_cmd("uwsm app -- /usr/bin/quickshell --no-duplicate --path /home/xhr1s/.local/lib/goose-launcher/resident.qml")
    -- The image viewer (goose-view): a resident that starts hidden, so opening a picture is instant.
    hl.exec_cmd("uwsm app -- /usr/bin/quickshell --no-duplicate --path /home/xhr1s/.local/lib/goose-viewer/shell.qml")
end)

-- Load this before desktop-controls.lua / generated workspace name rules.
-- The installer must create ~/.local/state/xhr1s-desktop/docking with mode 0700.
if rawget(_G, "desktop_docking") then desktop_docking:stop() end
desktop_docking = dofile("/home/xhr1s/.config/hypr/desktop-docking.lua").start({
    state_path = "/home/xhr1s/.local/state/xhr1s-desktop/docking/affinities.tsv",
})

-- The laptop panel takes the focus at login, so prompts and notifications open there (main-screen.lua).
if rawget(_G, "desktop_main_screen") then desktop_main_screen:stop() end
desktop_main_screen = dofile("/home/xhr1s/.config/hypr/main-screen.lua").start()

-- Additional desktop controls; loading does not move existing windows.
dofile("/home/xhr1s/.config/hypr/desktop-controls.lua")

-- Keep floating-window stacking aligned with mouse, keyboard and taskbar focus.
local previous_stacking = rawget(_G, "desktop_window_stacking")
if previous_stacking then previous_stacking:stop() end
desktop_window_stacking = dofile("/home/xhr1s/.config/hypr/window-stacking.lua").start({
    previous = previous_stacking, -- stopped above; its dialog relations carry over a reload
})

-- Remember each app's floating window size across closes and logins (window-memory.lua).
-- The installer must create ~/.local/state/xhr1s-desktop/window-memory with mode 0700.
desktop_window_memory = dofile("/home/xhr1s/.config/hypr/window-memory.lua").start({
    state_path = "/home/xhr1s/.local/state/xhr1s-desktop/window-memory/sizes.tsv",
    previous = rawget(_G, "desktop_window_memory"), -- stopped by start(), which keeps its window baselines
})

-- Dismiss transient GoOSe pickers on outside clicks, including empty desktop.
if rawget(_G, "desktop_popup_dismissal") then desktop_popup_dismissal:stop() end
desktop_popup_dismissal = dofile("/home/xhr1s/.config/hypr/popup-dismiss.lua").start()

-- Which windows are games (the `game` tag) and the Counter-Strike 2 rules; before the motion
-- policy, whose game rule matches the tag. A failure here leaves the old class checks in place.
local games_ok, games_error = pcall(function() dofile("/home/xhr1s/.config/hypr/games.lua").start() end)
if not games_ok then print("games.lua: " .. tostring(games_error)) end

-- Shared GoOSe motion policy.
dofile("/home/xhr1s/.config/hypr/goose-motion.lua")

-- Native MRU switching and non-intercepting edge-cue pointer telemetry.
if rawget(_G, "desktop_switcher") then desktop_switcher:stop() end
desktop_switcher = dofile("/home/xhr1s/.config/hypr/desktop-switcher.lua").start()
if rawget(_G, "desktop_dock_pointer") then desktop_dock_pointer:stop() end
desktop_dock_pointer = dofile("/home/xhr1s/.config/hypr/dock-pointer.lua").start()

-- The image viewer opens on the screen the owner is on (goose-view calls place_on_active before each open).
local viewer_place_ok, viewer_place = pcall(function() return dofile("/home/xhr1s/.config/hypr/viewer-place.lua").start() end)
if viewer_place_ok then desktop_viewer_place = viewer_place else print("viewer-place.lua: " .. tostring(viewer_place)) end

-- Cues vanish as soon as the pointer leaves; reservation surfaces are invisible.
hl.layer_rule({name="goose-dock-cues", match={namespace="^xhr1s-panel-(hints|reservation)$"},no_anim=true})
