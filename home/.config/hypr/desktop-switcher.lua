-- A frozen MRU order while Alt is held. Focus changes only on commit.
-- All behavior is compositor native: it still works if the desktop shell is down.
-- The picker (WindowSwitcher.qml) also takes the mouse: it asks for select/hover through
-- `hyprctl eval`, and reports where its card is (card), so a click on the card is the shell's
-- and a click anywhere else still cancels.
-- Minimized windows (window-minimize.lua) follow the others, the most recently minimized first.
-- Note windows (GoOSe Notes, class goose-notes, titled "<note title> · <suffix>") are not in the list, live or
-- minimized: they have their own browser in the dock. The app's other windows (the All notes library, its
-- dialogs) have no such title and stay ordinary windows.
local M = {}
local NAMESPACE = "goose-window-switcher"
local MINIMIZED = "special:goose-minimized"
local NOTES_CLASS = "goose-notes"

local function finite(value)
    return type(value) == "number" and value == value and value > -math.huge and value < math.huge
end

-- Pure hit test: whether the cursor (global coordinates) is on the switcher's card. `layers` are the
-- switcher's layer surfaces; `card` is the panel's rectangle the shell reported, relative to its
-- surface (x, y, w, h), which leaves out the shadow around it. Without a report the whole surface
-- counts. Without a mapped surface (the shell is down) nothing is the card.
function M.on_card(layers, cursor, card)
    if not cursor or not finite(cursor.x) or not finite(cursor.y) then return false end
    for _, layer in ipairs(layers or {}) do
        if layer.namespace == NAMESPACE and layer.mapped
            and finite(layer.x) and finite(layer.y) and finite(layer.w) and layer.w > 0
            and finite(layer.h) and layer.h > 0 then
            local left, top, width, height = layer.x, layer.y, layer.w, layer.h
            if card then left, top, width, height = layer.x + card.x, layer.y + card.y, card.w, card.h end
            if cursor.x >= left and cursor.x < left + width and cursor.y >= top and cursor.y < top + height then
                return true
            end
        end
    end
    return false
end
-- The suffix a note window's title ends with: everything after the LAST " · ", "" without one or with nothing after
-- it (Notes.titleKey in the shell, notes_core.title_key in the app). Plain finds, not a byte class: "·" is two bytes.
local function title_key(title)
    local last, from = nil, 1
    while true do
        local start, stop = string.find(title, " · ", from, true)
        if not start then break end
        -- From the match's start, not its end: " · · b" ends in "b", as rsplit and lastIndexOf have it.
        last, from = stop, start + 1
    end
    return last and string.sub(title, last + 1) or ""
end
-- Exported for notes-peek.lua (Super+Ctrl+N), which asks the same question: the rule stays in this one place here.
M.title_key = title_key
function M.start()
    local self = {active = false, order = {}, index = 1, subscriptions = {}}
    local function emit()
        local addresses = {}
        for _, w in ipairs(self.order) do addresses[#addresses + 1] = w.address end
        hl.dispatch(hl.dsp.event("goose-switcher:" .. (self.monitor or "") .. ";"
            .. (self.active and self.order[self.index] and self.order[self.index].address or "")
            .. ";" .. (self.active and table.concat(addresses, ",") or "")))
    end
    local function live(w)
        local ok, valid = pcall(function() return w and w.mapped and not w.hidden and w.workspace and not w.workspace.special end)
        return ok and valid
    end
    local function minimized(w)
        local ok, valid = pcall(function() return w and w.mapped and not w.hidden and w.workspace and w.workspace.name == MINIMIZED end)
        return ok and valid
    end
    local function note(w)
        local ok, is_note = pcall(function()
            return w.class == NOTES_CLASS and type(w.title) == "string" and title_key(w.title) ~= ""
        end)
        return ok and is_note
    end
    -- Its minimize order, from the record window-minimize.lua tags it with (goose-minimized:<seq>:…); 0 without one.
    local function sequence(w)
        local ok, tags = pcall(function() return w.tags end)
        local seq = 0
        for _, tag in ipairs(ok and type(tags) == "table" and tags or {}) do
            local n = type(tag) == "string" and tonumber(tag:match("^goose%-minimized:(%d+):") or "")
            if n and n > seq then seq = n end
        end
        return seq
    end
    function self:finish(cancel)
        if not self.active then return end
        self.active = false
        self.card_rect = nil
        hl.dispatch(hl.dsp.submap("reset"))
        local chosen = self.order[self.index]
        if not cancel and live(chosen) then
            hl.dispatch(hl.dsp.focus({window = chosen}))
        elseif not cancel and minimized(chosen) then
            -- Never a focus: Hyprland would show the whole minimize workspace. The module brings it home.
            local minimize = rawget(_G, "desktop_minimize")
            if type(minimize) == "table" and type(minimize.restore) == "function" then pcall(minimize.restore, chosen) end
        end
        emit()
        self.order = {}
    end
    function self:cycle(step)
        if not self.active then
            self.original = hl.get_active_window()
            local monitor = hl.get_active_monitor()
            self.monitor = monitor and monitor.name or ""
            self.order = {}
            local waiting = {} -- the minimized windows, after the live ones
            for _, w in ipairs(hl.get_windows()) do
                if not note(w) then
                    if live(w) then self.order[#self.order + 1] = w
                    elseif minimized(w) then waiting[#waiting + 1] = {window = w, seq = sequence(w)} end
                end
            end
            table.sort(self.order, function(a, b)
                local ar = a.focus_history_id >= 0 and a.focus_history_id or 100000
                local br = b.focus_history_id >= 0 and b.focus_history_id or 100000
                return ar == br and a.address < b.address or ar < br
            end)
            table.sort(waiting, function(a, b)
                return a.seq == b.seq and a.window.address < b.window.address or a.seq > b.seq
            end)
            for _, entry in ipairs(waiting) do self.order[#self.order + 1] = entry.window end
            -- From a note (not in the list) a single other window is still somewhere to go.
            if #self.order < (self.original and note(self.original) and 1 or 2) then self.order = {}; return end
            self.card_rect = nil
            -- With no window focused (the last one of a workspace minimized), the first step lands on the first.
            self.index = step > 0 and #self.order or 1
            for i, w in ipairs(self.order) do if self.original and w.address == self.original.address then self.index = i end end
            self.active = true
            hl.dispatch(hl.dsp.submap("goose-window-switcher"))
        end
        for _ = 1, #self.order do
            self.index = (self.index - 1 + step) % #self.order + 1
            local w = self.order[self.index]
            if live(w) or minimized(w) then
                emit()
                return
            end
        end
        self:finish(true)
    end
    -- The window with this address, if it is in the frozen order and can still be shown.
    local function find(address)
        for i, w in ipairs(self.order) do
            if w.address == address then return live(w) and i or nil end
        end
        return nil
    end
    -- Mouse: pick a window. With commit the window is focused and the picker closes, though Alt is
    -- still held; releasing Alt then finds the picker closed and commits nothing.
    function self:select(address, commit)
        if not self.active then return false end
        local i = find(address)
        if not i then return false end
        self.index = i
        if commit then self:finish(false) else emit() end
        return true
    end
    -- Mouse: only move the selection, as the arrow keys do.
    function self:hover(address)
        if not self.active then return false end
        local i = find(address)
        if not i then return false end
        if i ~= self.index then self.index = i; emit() end
        return true
    end
    -- The shell reports its card: the panel's rectangle relative to its surface.
    function self:card(x, y, w, h)
        if not self.active or not finite(x) or not finite(y) or not finite(w) or not finite(h) or w <= 0 or h <= 0 then
            return false
        end
        self.card_rect = {x = x, y = y, w = w, h = h}
        return true
    end
    local function on_card()
        return M.on_card(hl.get_layers({namespace = NAMESPACE}), hl.get_cursor_pos(), self.card_rect)
    end
    hl.bind("ALT + Tab", function() self:cycle(1) end, {description = "Switch windows (hold Alt, release to select)"})
    hl.bind("ALT + SHIFT + Tab", function() self:cycle(-1) end, {description = "Switch windows in reverse"})
    hl.define_submap("goose-window-switcher", function()
        hl.bind("ALT + Tab", function() self:cycle(1) end, {repeating = true})
        hl.bind("ALT + SHIFT + Tab", function() self:cycle(-1) end, {repeating = true})
        hl.bind("Escape", function() self:finish(true) end, {ignore_mods = true, description = "Cancel window switch"})
        hl.bind("Return", function() self:finish(false) end, {ignore_mods = true})
        -- A click on the card belongs to the card (non_consuming lets it through); anywhere else cancels.
        for _, button in ipairs({"mouse:272", "mouse:273", "mouse:274"}) do
            hl.bind(button, function() if not on_card() then self:finish(true) end end,
                {ignore_mods = true, non_consuming = true})
        end
        -- The catchall below swallows the wheel, so the card cycles it here: down is next.
        hl.bind("mouse_down", function() if on_card() then self:cycle(1) end end,
            {ignore_mods = true, non_consuming = true})
        hl.bind("mouse_up", function() if on_card() then self:cycle(-1) end end,
            {ignore_mods = true, non_consuming = true})
        hl.bind("catchall", function() end, {ignore_mods = true})
    end)
    -- Hyprland matches releases against the submap at key press. Alt was
    -- pressed before the switcher submap, so release binds must be universal.
    -- Transparent also prevents Tab from shadowing the already-held Alt key.
    for _, key in ipairs({"Alt_L", "Alt_R"}) do
        hl.bind(key, function() self:finish(false) end,
            {release = true, ignore_mods = true, non_consuming = true, submap_universal = true, transparent = true})
    end
    self.subscriptions[1] = hl.on("keybinds.submap", function(name)
        if self.active and name ~= "goose-window-switcher" then self.active = false; emit(); self.order = {} end
    end)
    function self:stop()
        self:finish(true)
        for _, sub in ipairs(self.subscriptions) do sub:remove() end
    end
    return self
end
return M
