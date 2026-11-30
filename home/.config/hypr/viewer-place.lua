-- The image viewer opens on the screen the owner is on (2026-11-12).
-- Hyprland puts a new window on the workspace its process was started from (initial workspace tracking), and the
-- viewer is a resident started at login or by a deploy, so its window kept opening on whatever screen was active
-- back then. goose-view calls desktop_viewer_place:place_on_active() right before each open: one window rule per
-- monitor, only the active monitor's enabled, so the next map of the viewer's window lands there.
local M = {}

M.CLASS = "^goose-viewer$"

function M.start(options)
    options = options or {}
    local api = options.hl or hl
    local self = {rules = {}}

    -- "PLACED <monitor>" or "NO_MONITOR" (then the window maps wherever Hyprland puts it).
    function self:place_on_active()
        local monitor = api.get_active_monitor()
        local target = monitor and monitor.name
        if type(target) ~= "string" or target == "" then return "NO_MONITOR" end
        if not self.rules[target] then
            self.rules[target] = api.window_rule({
                name = "goose-viewer-on-" .. target,
                match = {class = M.CLASS},
                monitor = target,
            })
        end
        for name, rule in pairs(self.rules) do rule:set_enabled(name == target) end
        return "PLACED " .. target
    end

    return self
end

return M
