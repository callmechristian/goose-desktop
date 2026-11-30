-- games.lua against a scripted hl: which windows are games, and the rules it registers.
--     lua5.4 tests/test-games.lua home/.config/hypr/games.lua
local M = dofile(arg[1] or "games.lua")
local count = 0
local function test(name, fn) fn(); count = count + 1; print("PASS " .. name) end
local function equal(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end

test("game classes", function()
    for _, class in ipairs({"cs2", "CS2", "steam_app_123", "steam_app_230410", "Warframe", "warframe.x64.exe",
        "Warframe.x64.exe", "From_The_Depths.x86_64", "from_the_depths"}) do
        assert(M.is_game_class(class), class)
    end
end)

test("ordinary apps are no games", function()
    for _, class in ipairs({"zen", "steam", "Steam", "steam_app", "steam_app_", "steam_app_x", "steam_icon_12",
        "cs2-launcher", "mycs2", "foot", "", "org.quickshell", "notfrom_the_depths"}) do
        assert(not M.is_game_class(class), class)
    end
    assert(not M.is_game_class(nil) and not M.is_game_class(42))
end)

test("the tag counts, in both spellings, whatever the class", function()
    assert(M.is_game({class = "zen", tags = {"game*"}}))
    assert(M.is_game({class = "zen", tags = {"floating*", "game"}}))
    assert(not M.is_game({class = "zen", tags = {"gamer*", "games"}}))
    assert(not M.is_game({class = "zen", tags = {}}))
    assert(not M.is_game({class = "zen"}))
    assert(M.is_game({class = "cs2"}), "class fallback without tags")
    assert(not M.is_game(nil))
end)

test("the Hyprland class regex is the Lua list (anchors, digits) and case-insensitive", function()
    equal(M.class_regex(), "(?i)(?:^steam_app_\\d+$|^warframe.*|^cs2$|^from_the_depths.*)")
end)

-- `files`: the sysfs files the scripted kernel has ({[path] = text}); none by default, so the tests never
-- read this machine's /sys.
local function start(monitors, files)
    local rules, configs = {}, {}
    local api = {
        window_rule = function(rule) rules[#rules + 1] = rule; return rule end,
        config = function(c) configs[#configs + 1] = c end,
        get_monitors = function() return monitors end,
    }
    M.start({hl = api, read = function(path) return (files or {})[path] end})
    local by = {}
    for _, rule in ipairs(rules) do by[rule.name] = rule end
    return by, configs, rules
end

test("rules: tag by class, tag by content type, tearing on, VRR for fullscreen games only", function()
    local by, configs = start({{name = "eDP-1"}, {name = "HDMI-A-1"}})
    equal(by["goose-games-class"].tag, "+game")
    equal(by["goose-games-class"].match.class, M.class_regex())
    -- Mode 3 turns VRR on only for a fullscreen `game` (or `video`) content type, so listed games get it.
    equal(by["goose-games-class"].content, "game")
    equal(by["goose-games-content"].tag, "+game")
    equal(by["goose-games-content"].match.content, "game")
    equal(#configs, 1); equal(configs[1].general.allow_tearing, true); equal(configs[1].misc.vrr, 3)
end)

test("rules: only cs2 gets fullscreen and tearing; cs2 and From the Depths get the panel", function()
    local by, _, rules = start({{name = "eDP-1"}, {name = "HDMI-A-1"}})
    local cs2, ftd = by["goose-games-cs2"], by["goose-games-ftd"]
    equal(cs2.match.class, "^cs2$"); equal(cs2.monitor, "eDP-1")
    equal(cs2.fullscreen, true); equal(cs2.immediate, true)
    equal(ftd.match.class, "(?i)^(?:from_the_depths.*|steam_app_268650)$"); equal(ftd.monitor, "eDP-1")
    assert(ftd.fullscreen == nil and ftd.immediate == nil and ftd.tag == nil, "ftd: the panel only")
    for _, rule in ipairs(rules) do
        if rule ~= cs2 and rule ~= ftd then
            assert(rule.monitor == nil and rule.fullscreen == nil and rule.immediate == nil, rule.name)
        end
    end
end)

test("the panel is eDP-2 in dGPU mode, eDP-1 when nothing is known", function()
    equal(start({{name = "HDMI-A-1"}, {name = "eDP-2"}})["goose-games-cs2"].monitor, "eDP-2")
    equal(start({{name = "eDP-1"}, {name = "eDP-2"}})["goose-games-cs2"].monitor, "eDP-1")
    equal(start({})["goose-games-cs2"].monitor, "eDP-1")
end)

test("the kernel's connected panel wins over Hyprland's monitors (at login there are none yet)", function()
    local dgpu = {["/sys/class/drm/card0-eDP-2/status"] = "connected",
                  ["/sys/class/drm/card1-eDP-1/status"] = "disconnected"}
    equal(start({}, dgpu)["goose-games-cs2"].monitor, "eDP-2")
    equal(start({}, dgpu)["goose-games-ftd"].monitor, "eDP-2")
    equal(start({{name = "eDP-1"}}, dgpu)["goose-games-cs2"].monitor, "eDP-2")
    local hybrid = {["/sys/class/drm/card0-eDP-2/status"] = "disconnected",
                    ["/sys/class/drm/card1-eDP-1/status"] = "connected"}
    equal(start({}, hybrid)["goose-games-cs2"].monitor, "eDP-1")
    -- Nothing connected (lid-closed or unreadable): Hyprland's monitors, then eDP-1.
    local none = {["/sys/class/drm/card0-eDP-2/status"] = "disconnected"}
    equal(start({{name = "eDP-2"}}, none)["goose-games-cs2"].monitor, "eDP-2")
    equal(start({}, none)["goose-games-cs2"].monitor, "eDP-1")
end)

test("a reader that throws falls back to the monitors", function()
    local rules = {}
    local api = {window_rule = function(rule) rules[#rules + 1] = rule end, config = function() end,
                 get_monitors = function() return {{name = "eDP-2"}} end}
    M.start({hl = api, read = function() error("no sysfs") end})
    for _, rule in ipairs(rules) do if rule.name == "goose-games-cs2" then equal(rule.monitor, "eDP-2") end end
end)

print(count .. " games checks passed")
