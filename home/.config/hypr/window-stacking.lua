-- Hyprland 0.57.0: focus alone does not raise ordinary floating windows,
-- and returning to a maximized/fullscreen owner leaves old floats above it.
-- Correct both through the shared focus event, for mouse, keys and taskbar.
--
-- Authentication prompts. Every newly mapped floating window is raised to the top and takes the
-- keyboard (Window.cpp: FOCUS_REASON_NEW_WINDOW), so at login the keyring's "Unlock Keyring" prompt
-- (gcr-prompter) was buried and unfocused when GoOSe Notes restored its note windows a moment later.
-- Two parts keep a prompt usable (the class list is AUTH_PROMPTS, below):
--   * hyprland.lua pins them with a static window rule ("auth-prompts-above"): a pinned float is drawn
--     after all other windows, above fullscreen ones, and hit-tested first. Pinning does not stop a new
--     window from taking focus, and stay_focused must not be used (it blocks pointer input to
--     everything else, the dock included);
--   * M.start gives the keyboard back. Hyprland 0.57 focuses a new window, announces window.active,
--     and only then window.open. If the window that just opened is not itself a prompt and a prompt on
--     the same workspace has focus_history_id == 1, that prompt held focus until this very window took
--     it, so the user has not clicked anywhere else: focus returns to the prompt. A prompt further back
--     in the focus history (the user clicked another window since) is left alone, and so is a
--     prompt that is unmapped or hidden. A prompt that opens while another one is focused keeps focus.
--
-- Dialogs. Everything floats here, and 0.56.2's Lua window has no parent/transient/dialog field
-- (the same gap window-memory.lua notes), so a dialog is recognised by how it appears:
--   * a window that opens while another window of the same process and class is mapped, and looks
--     like a dialog (clearly smaller than that window, or titled like a dialog: Evolution's event
--     editor, a GTK file chooser, a preferences window), is that window's dialog. A second window of
--     similar size is a peer (two Nautilus windows, a second Evolution main window), and so is any
--     window of an app whose windows are all peers (browsers, terminals, file managers, Steam,
--     GoOSe's own surfaces);
--   * a window of a single-purpose dialog class (portal pickers, zenity, pinentry) has its own
--     process, so it is the dialog of whichever window had focus before it.
-- The relation is fixed when the window opens. Raising or activating any window of such a family
-- raises the whole family, parents first, the activated window's own line last, so a dialog is
-- always above its parent. A fullscreen window's family is not lowered with the other floats.
-- Windows with no relation are stacked exactly as before: one raise for the focused float.
local M = {}

-- Classes (lower-cased initial class) whose windows are peers, never dialogs of each other.
local PEERS = {
    "^chrom", "^google%-chrome", "^brave", "^vivaldi", "^firefox", "^zen", "^librewolf",
    "^foot", "^kitty", "^alacritty", "^wezterm", "^ghostty",
    "^goose%-", "^claude%-", "^org%.quickshell$",
    "nautilus", "^thunar", "dolphin", "^nemo$", "^pcmanfm", "^steam",
}
-- A window smaller than this share of its would-be parent's area, and smaller in both directions,
-- is a dialog; the same app's second main window opens at the remembered main size instead.
local DIALOG_AREA = 0.75
-- Titles (lower-cased) that name a dialog whatever its size.
local DIALOG_TITLES = {
    "preferences", "properties$", "dialog", "^open files?$", "^save as", "^select ", "^choose ",
}
-- Single-purpose dialog classes: their own process, so no sibling of their class to name the parent.
local DIALOGS = {
    "^xdg%-desktop%-portal", "^org%.freedesktop%.impl%.portal%.", "polkit", "pinentry",
    "^gcr%-prompter$", "^zenity$", "^kdialog$", "^yad$",
}

-- System authentication prompts, as exact (case-insensitive) Wayland app ids or X11 classes. Not the
-- portal pickers or zenity: those are dialogs of an app, not a request that must stay in front.
--   gcr-prompter                       GNOME keyring unlock, pinentry-gnome3 (gcr)
--   hyprpolkitagent                    hyprpolkitagent 0.2.0 (appClass in src/ui/Dialog.cpp)
--   org.gnupg.pinentry-qt, pinentry-qt pinentry-qt (desktop id, binary name)
--   pinentry-gtk, pinentry-gtk-2       pinentry-gtk (an X11 client: class Pinentry-gtk-2)
--   polkit-*                           the GNOME and KDE polkit agents, should one be installed
-- hyprland.lua builds the "auth-prompts-above" pin rule from this list.
M.AUTH_PROMPTS = {
    "gcr-prompter", "hyprpolkitagent", "org.gnupg.pinentry-qt", "pinentry-qt", "pinentry-gtk",
    "pinentry-gtk-2", "polkit-gnome-authentication-agent-1", "org.kde.polkit-kde-authentication-agent-1",
}
local AUTH_SET = {}
for _, class in ipairs(M.AUTH_PROMPTS) do AUTH_SET[class] = true end

local function is_auth(w)
    local class = w and (w.initial_class or w.class)
    return type(class) == "string" and AUTH_SET[class:lower()] == true
end

local function matches(patterns, class)
    if type(class) ~= "string" then return false end
    local lower = class:lower()
    for _, pattern in ipairs(patterns) do
        if lower:find(pattern) then return true end
    end
    return false
end

local function title_of(w)
    local title = w.initial_title
    if type(title) ~= "string" or title == "" then title = w.title end
    return title
end

-- Whether a same-process window w looks like a dialog of other rather than a second main window.
local function dialog_like(w, other)
    if matches(DIALOG_TITLES, title_of(w)) then return true end
    local a, b = w.size, other.size
    if type(a) ~= "table" or type(b) ~= "table" then return false end
    if not (a.x and a.y and b.x and b.y) or a.x <= 0 or a.y <= 0 or b.x <= 0 or b.y <= 0 then return false end
    return a.x < b.x and a.y < b.y and a.x * a.y <= DIALOG_AREA * b.x * b.y
end

local function key(w) return w.stable_id or w.address end

local function usable(w)
    return w and w.mapped and not w.hidden and w.workspace
end

-- Mapped windows by key. relations maps a window key to {parent = key, seq = open order}.
local function index_of(api)
    local index = {}
    for _, w in ipairs(api.get_windows()) do
        if w.mapped and key(w) ~= nil then index[key(w)] = w end
    end
    return index
end

local function parent_of(relations, index, w)
    local relation = relations[key(w)]
    local parent = relation and index[relation.parent]
    if parent and key(parent) ~= key(w) then return parent end
end

-- The window at the top of w's family (w itself when it has no parent).
local function root_of(relations, index, w)
    for _ = 1, 32 do
        local parent = parent_of(relations, index, w)
        if not parent then return w end
        w = parent
    end
    return w
end

local function descends_from(relations, index, w, ancestor)
    for _ = 1, 32 do
        w = parent_of(relations, index, w)
        if not w then return false end
        if key(w) == key(ancestor) then return true end
    end
    return true -- a chain this long is a cycle: refuse the relation
end

local function focus_rank(w)
    local rank = w.focus_history_id
    return type(rank) == "number" and rank >= 0 and rank or math.huge
end

-- Who a window that just opened is a dialog of, or nil for an ordinary window.
function M.parent_for(window, relations, api)
    if not usable(window) or key(window) == nil then return nil end
    local standalone = matches(DIALOGS, window.initial_class)
    if not standalone and matches(PEERS, window.initial_class) then return nil end
    local index = index_of(api)
    local best
    for _, other in pairs(index) do
        if key(other) ~= key(window) and usable(other) and other.workspace.id == window.workspace.id
            and not descends_from(relations, index, other, window) then
            local candidate = standalone
                or (type(window.pid) == "number" and window.pid > 1 and other.pid == window.pid
                    and other.initial_class == window.initial_class and dialog_like(window, other))
            if candidate then
                local relation = relations[key(other)]
                -- Most recently focused first; among never-focused windows the older opening.
                local seq, best_seq = (relation or {}).seq or 0, (relations[best and key(best)] or {}).seq or 0
                if not best or focus_rank(other) < focus_rank(best)
                    or (focus_rank(other) == focus_rank(best)
                        and (seq < best_seq or (seq == best_seq and tostring(key(other)) < tostring(key(best))))) then
                    best = other
                end
            end
        end
    end
    return best
end

-- The windows of w's family in raising order: parents before their dialogs, siblings in opening
-- order, the line that leads to w last. Only w itself is listed for a window with no family.
local function family(relations, index, w)
    local root = root_of(relations, index, w)
    local children = {}
    for child_key, relation in pairs(relations) do
        local child, parent = index[child_key], index[relation.parent]
        if child and parent then
            children[relation.parent] = children[relation.parent] or {}
            table.insert(children[relation.parent], {window = child, seq = relation.seq or 0})
        end
    end
    local on_path = {}
    local walker = w
    for _ = 1, 32 do
        if not walker then break end
        on_path[key(walker)] = true
        walker = parent_of(relations, index, walker)
    end
    local order, seen = {}, {}
    local function visit(node, depth)
        if seen[key(node)] or depth > 32 then return end
        seen[key(node)] = true
        order[#order + 1] = node
        local list = children[key(node)] or {}
        table.sort(list, function(a, b)
            local pa, pb = on_path[key(a.window)] and 1 or 0, on_path[key(b.window)] and 1 or 0
            if pa ~= pb then return pa < pb end
            return a.seq < b.seq
        end)
        for _, child in ipairs(list) do visit(child.window, depth + 1) end
    end
    visit(root, 0)
    return order, root
end

local function raise(api, w)
    api.dispatch(api.dsp.window.alter_zorder({mode = "top", window = w}))
end

function M.apply(window, relations, api)
    relations = relations or {}
    api = api or hl
    if not window or not window.active or not window.mapped or window.hidden
        or not window.workspace then return end

    local index = index_of(api)
    local order, root = family(relations, index, window)

    if window.fullscreen > 0 then
        local windows = api.get_windows({workspace = window.workspace})
        -- Lower in reverse stack order to preserve the other windows' order.
        for i = #windows, 1, -1 do
            if not window.active then return end
            local other = windows[i]
            if other.address ~= window.address and other.mapped and not other.hidden
                and other.workspace and other.workspace.id == window.workspace.id
                and other.floating and other.fullscreen == 0 and not other.pinned
                and other.allowed_over_fullscreen
                -- The dialogs of the fullscreen window's own family stay above it.
                and key(root_of(relations, index, other)) ~= key(root) then
                -- Lowering clears the compositor's over-fullscreen flag and
                -- updates both rendering and input eligibility.
                api.dispatch(api.dsp.window.alter_zorder({mode = "bottom", window = other}))
            end
        end
    end

    if #order > 1 then
        -- Parents first, the activated window's line last: dialogs end above their parents.
        for _, member in ipairs(order) do
            if key(member) == key(window) then
                if window.active and window.floating then raise(api, member) end
            elseif usable(member) and member.floating and member.fullscreen == 0
                and member.workspace.id == window.workspace.id then
                raise(api, member)
            end
        end
        return
    end

    if window.active and window.floating then
        raise(api, window)
    end
end

function M.start(options)
    options = options or {}
    local api = options.hl or hl
    local previous = options.previous
    local self = { subscriptions = {}, stopped = false, applying = false,
        -- Window key -> {parent = key, seq = n}; kept over a reload so open dialogs stay dialogs.
        relations = previous and type(previous.relations) == "table" and previous.relations or {},
        seq = previous and tonumber(previous.seq) or 0 }
    local function guarded(fn, ...)
        if self.stopped or self.applying then return end
        -- alter_zorder also refreshes pointer focus; prevent nested dispatch.
        self.applying = true
        local ok, err = pcall(fn, ...)
        self.applying = false
        if not ok then error(err) end
    end
    local function apply(window)
        guarded(M.apply, window, self.relations, api)
    end

    -- A window that just opened: file it under its parent, and lift it above that parent. Hyprland
    -- focuses a new window before it announces it, so the activation did not know the relation yet.
    function self:opened(window)
        guarded(function()
            if not window or key(window) == nil or self.relations[key(window)] then return end
            local parent = M.parent_for(window, self.relations, api)
            if not parent then return end
            self.seq = self.seq + 1
            self.relations[key(window)] = {parent = key(parent), seq = self.seq}
            if window.active then
                M.apply(window, self.relations, api)
            elseif window.floating and usable(window) then
                raise(api, window)
            end
        end)
    end

    -- Hyprland focuses a new window before it announces it. When that window is not an authentication
    -- prompt and took the keyboard from a prompt on its workspace (the prompt is one step back in the
    -- focus history), the prompt gets it back. Not inside guarded(): the prompt's own activation then
    -- runs the normal stacking, and self.restoring stops a nested open from restoring again.
    function self:restore_prompt(window)
        if self.stopped or self.restoring then return end
        if not usable(window) or not window.active or is_auth(window) then return end
        for _, prompt in ipairs(api.get_windows()) do
            if is_auth(prompt) and usable(prompt) and prompt.focus_history_id == 1
                and key(prompt) ~= key(window) and prompt.workspace.id == window.workspace.id then
                self.restoring = true
                local ok, err = pcall(function() api.dispatch(api.dsp.focus({window = prompt})) end)
                self.restoring = false
                if not ok then error(err) end
                return
            end
        end
    end

    -- A closing window leaves its dialogs to its own parent.
    function self:closed(window)
        if not window or key(window) == nil then return end
        local relation = self.relations[key(window)]
        self.relations[key(window)] = nil
        for child, other in pairs(self.relations) do
            if other.parent == key(window) then
                if relation then other.parent = relation.parent else self.relations[child] = nil end
            end
        end
    end

    self.subscriptions[1] = api.on("window.active", apply)
    self.subscriptions[2] = api.on("window.fullscreen", apply)
    -- One subscription, in this order: file the window under its parent (and raise it), then let a
    -- prompt it displaced take the keyboard back and be raised above it.
    -- An error while filing the window must not cost the prompt its keyboard: it is re-raised after.
    self.subscriptions[3] = api.on("window.open", function(w)
        local ok, err = pcall(self.opened, self, w)
        self:restore_prompt(w)
        if not ok then error(err) end
    end)
    self.subscriptions[4] = api.on("window.close", function(w) self:closed(w) end)

    function self:stop()
        if self.stopped then return end
        self.stopped = true
        for _, subscription in ipairs(self.subscriptions) do subscription:remove() end
        self.subscriptions = {}
    end

    apply(api.get_active_window())
    return self
end

return M
