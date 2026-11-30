-- Click-away dismissal for GoOSe's transient Fuzzel pickers and the command palette. No timers or
-- polling.
local M = {}
local NAMESPACE = "goose-launcher"
local HELPER = "/home/xhr1s/.local/bin/desktop-popup-dismiss"
-- The resident command palette (goose-launcher/resident.qml) covers the screen it opens on and
-- closes itself on a click there; a click on another screen reaches it as its dismiss shortcut.
local PALETTE = "goose-command-menu"
local PALETTE_DISMISS = "goose-launcher:dismiss"
-- Quick reply (goose-notify/QuickReply.qml) is the same kind of overlay: it covers the screen it opens on,
-- and a click on another screen reaches it as its own dismiss shortcut. Only this namespace: the cards of
-- notifications (goose-notifications) and the "Sent" toast (goose-quick-reply-sent) are not overlays to
-- click away from.
local QUICK_REPLY = "goose-quick-reply"
local QUICK_REPLY_DISMISS = "goose-notify:dismiss"

local function finite(value)
    return type(value) == "number" and value == value
        and value > -math.huge and value < math.huge
end

-- Pure hit test; live LayerSurface x/y and cursor coordinates are global.
function M.target_pids(layers, cursor)
    if not cursor or not finite(cursor.x) or not finite(cursor.y) then return {} end
    local targets, seen = {}, {}
    for _, layer in ipairs(layers or {}) do
        if layer.namespace == NAMESPACE and layer.mapped
            and finite(layer.x) and finite(layer.y)
            and finite(layer.w) and layer.w > 0
            and finite(layer.h) and layer.h > 0 then
            local left, top = layer.x, layer.y
            if cursor.x >= left and cursor.x < left + layer.w
                and cursor.y >= top and cursor.y < top + layer.h then
                return {} -- A click inside any picker belongs to that picker.
            end
            local pid = layer.pid
            if finite(pid) and pid > 1 and pid <= 2147483647
                and pid == math.floor(pid) and not seen[pid] then
                targets[#targets + 1], seen[pid] = pid, true
            end
        end
    end
    return targets
end

-- Pure hit test: whether a palette is up and the cursor is outside every palette surface. `namespace`
-- names the overlay (the command palette's by default).
function M.palette_outside(layers, cursor, namespace)
    if not cursor or not finite(cursor.x) or not finite(cursor.y) then return false end
    namespace = namespace or PALETTE
    local open = false
    for _, layer in ipairs(layers or {}) do
        if layer.namespace == namespace and layer.mapped
            and finite(layer.x) and finite(layer.y)
            and finite(layer.w) and layer.w > 0
            and finite(layer.h) and layer.h > 0 then
            if cursor.x >= layer.x and cursor.x < layer.x + layer.w
                and cursor.y >= layer.y and cursor.y < layer.y + layer.h then
                return false -- Its own screen: the palette handles the click itself.
            end
            open = true
        end
    end
    return open
end

-- The number of pickers (and palettes) a click dismissed.
function M.dismiss()
    local dismissed = 0
    local layers = hl.get_layers({ namespace = NAMESPACE })
    local targets = #layers > 0 and M.target_pids(layers, hl.get_cursor_pos()) or {}
    if #targets > 0 then
        local args = {}
        for _, pid in ipairs(targets) do args[#args + 1] = string.format("%d", pid) end
        -- Only numeric compositor-owned PIDs reach the shell; never menu contents.
        hl.exec_cmd(HELPER .. " " .. table.concat(args, " "))
        dismissed = #targets
    end
    for _, overlay in ipairs({ { PALETTE, PALETTE_DISMISS }, { QUICK_REPLY, QUICK_REPLY_DISMISS } }) do
        local palettes = hl.get_layers({ namespace = overlay[1] })
        if #palettes > 0 and M.palette_outside(palettes, hl.get_cursor_pos(), overlay[1]) then
            -- A global shortcut the resident registers: nothing to start, and without a resident
            -- (an older one) Hyprland drops it.
            hl.dispatch(hl.dsp.global(overlay[2]))
            dismissed = dismissed + 1
        end
    end
    return dismissed
end

-- A click on empty desktop need not change keyboard focus. Give the active
-- note an explicit commit signal; clicks on the note or its pills stay local.
function M.notes_outside()
    local window = hl.get_active_window()
    if not window or window.class ~= "goose-notes" then return end
    local cursor, at, size = hl.get_cursor_pos(), window.at, window.size
    if not cursor or not at or not size then return end
    if cursor.x >= at.x - 8 and cursor.x <= at.x + size.x + 8
        and cursor.y >= at.y - 76 and cursor.y <= at.y + size.y + 8 then return end
    local address = window.address
    if type(address) == "string" and address:match("^0x%x+$") then
        hl.exec_cmd("/home/xhr1s/.local/bin/desktop-notes outside " .. address)
    end
end

function M.start()
    local self = { bindings = {}, stopped = false }
    for _, button in ipairs({ 272, 273, 274 }) do
        self.bindings[#self.bindings + 1] = hl.bind("mouse:" .. button, function()
            if not self.stopped then M.dismiss(); M.notes_outside() end
        end, {
            non_consuming = true,
            description = "Dismiss desktop picker or command palette when clicking outside",
        })
    end
    function self:stop()
        if self.stopped then return end
        self.stopped = true
        -- Disable only our exact handles. Removing by key would also remove
        -- unrelated bindings that might later share these mouse buttons.
        for _, binding in ipairs(self.bindings) do binding:set_enabled(false) end
        self.bindings = {}
    end
    return self
end

return M
