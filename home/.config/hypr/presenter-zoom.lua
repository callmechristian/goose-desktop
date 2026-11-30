-- Zoom at the pointer while presenting: Super+= and Super+- step it (held, they repeat), Super+Ctrl+Z
-- toggles 2x, and `desktop-presentation zoom in|out|reset|toggle` calls the same functions through
-- `hyprctl eval`. Hyprland has no zoom dispatcher: cursor.zoom_factor is one global option (1 is off)
-- that it renders on the monitor under the pointer, animated by the zoomFactor leaf (goose-motion.lua).
-- While it is above 1 every output draws a software cursor, so a presentation that ends sets it back
-- to 1 (desktop-presentation's cleanup). Loading this file changes nothing.
local M = {}
M.MIN, M.MAX = 1.0, 5.0
-- Steps from below this land on 1 exactly, so zooming back out always ends at "off".
M.SNAP = 1.05

-- A factor Hyprland can take: 1..5, near-1 snapped to 1; anything that is not a number is 1.
function M.clamp(factor)
    if type(factor) ~= "number" or factor ~= factor then return M.MIN end
    factor = math.max(M.MIN, math.min(M.MAX, factor))
    if factor < M.SNAP then factor = M.MIN end
    return factor
end

function M.load()
    local self = {}
    -- The factor in force (an unreadable option counts as off).
    function self.get()
        local value = hl.get_config("cursor.zoom_factor")
        return type(value) == "number" and value or M.MIN
    end
    function self.set(factor)
        factor = M.clamp(factor)
        hl.config({cursor = {zoom_factor = factor}})
        return factor
    end
    function self.step(multiplier)
        if type(multiplier) ~= "number" or multiplier <= 0 then return self.get() end
        return self.set(self.get() * multiplier)
    end
    -- Zoomed in at all: back to 1; otherwise to `level` (2x by default).
    function self.toggle(level)
        return self.set(self.get() > M.MIN and M.MIN or (level or 2.0))
    end
    function self.reset() return self.set(M.MIN) end
    return self
end

return M
