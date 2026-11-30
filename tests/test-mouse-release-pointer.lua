-- Exercise the temporary pointer policy without contacting a compositor.
local source = assert(arg[1])
local callbacks, values, writes, existing, removed, module

local function reset(follow, override)
    callbacks, writes, existing, removed = {}, {}, {}, 0
    values = {follow_mouse = follow or 0, float_switch_override_focus = override or 1}
    hl = {
        get_config = function(key)
            local name = assert(key:match("^input%.(.+)$"))
            return assert(values[name])
        end,
        config = function(config)
            assert(config.input and next(config) == "input")
            local copy = {}
            for key, value in pairs(config.input) do
                assert(values[key] ~= nil and type(value) == "number")
                values[key], copy[key] = value, value
            end
            writes[#writes + 1] = copy
        end,
        get_layers = function() return existing end,
        on = function(event, callback)
            assert(event == "layer.opened" or event == "layer.closed")
            callbacks[event] = callback
            return {remove = function() removed = removed + 1 end}
        end,
    }
    module = dofile(source)
end

local function popup(address)
    return {address = address or "0x1", namespace = "desktop-mouse-release", mapped = true}
end
local function event(kind, layer) callbacks["layer." .. kind](layer) end
local count = 0
local function test(name, fn)
    reset()
    fn()
    count = count + 1
    print("PASS " .. name)
end

test("loading and idle startup preserve click-to-focus", function()
    assert(#writes == 0)
    local guard = module.start()
    assert(type(guard.release) == "function" and type(guard.show_desktop) == "function")
    assert(#writes == 0 and values.follow_mouse == 0)
    guard:stop()
    assert(#writes == 0 and removed == 2)
end)

test("unrelated and unmapped layers do not change input policy", function()
    module.start()
    event("opened", {address = "0x2", namespace = "launcher", mapped = true})
    event("opened", {address = "0x3", namespace = "desktop-mouse-release", mapped = false})
    event("closed", popup("0x4"))
    assert(#writes == 0)
end)

test("popup follows pointer without keyboard hover focus", function()
    module.start()
    event("opened", popup())
    assert(#writes == 1 and values.follow_mouse == 2 and values.float_switch_override_focus == 0)
end)

test("close before mapped is cleared restores both preferences", function()
    module.start()
    local layer = popup()
    event("opened", layer)
    event("closed", layer)
    assert(layer.mapped and #writes == 2)
    assert(values.follow_mouse == 0 and values.float_switch_override_focus == 1)
end)

test("duplicate events cannot replace original preferences", function()
    module.start()
    local layer = popup()
    event("opened", layer)
    event("opened", layer)
    assert(#writes == 1)
    event("closed", layer)
    event("closed", layer)
    assert(#writes == 2 and values.follow_mouse == 0)
end)

test("unrelated close keeps active popup policy", function()
    module.start()
    event("opened", popup())
    event("closed", popup("0x2"))
    assert(#writes == 1 and values.follow_mouse == 2)
end)

test("overlapping release layers restore after the last close", function()
    module.start()
    event("opened", popup("0x1"))
    event("opened", popup("0x2"))
    event("closed", popup("0x1"))
    assert(values.follow_mouse == 2 and #writes == 1)
    event("closed", popup("0x2"))
    assert(values.follow_mouse == 0 and #writes == 2)
end)

test("custom previous preferences are restored", function()
    reset(3, 2)
    module.start()
    event("opened", popup())
    event("closed", popup())
    assert(values.follow_mouse == 3 and values.float_switch_override_focus == 2)
end)

test("intervening preference changes are preserved individually", function()
    module.start()
    event("opened", popup())
    values.follow_mouse = 3
    event("closed", popup())
    assert(values.follow_mouse == 3 and values.float_switch_override_focus == 1)
    assert(writes[2].follow_mouse == nil)
end)

test("all intervening changes avoid a restore write", function()
    module.start()
    event("opened", popup())
    values.follow_mouse, values.float_switch_override_focus = 1, 2
    event("closed", popup())
    assert(#writes == 1 and values.follow_mouse == 1 and values.float_switch_override_focus == 2)
end)

test("stopping is idempotent and cleans up an open popup", function()
    local guard = module.start()
    event("opened", popup())
    guard:stop()
    guard:stop()
    event("opened", popup("0x2"))
    event("closed", popup())
    assert(#writes == 2 and removed == 2 and values.follow_mouse == 0)
end)

test("existing popup is adopted during reload", function()
    existing = {popup()}
    local first = module.start()
    assert(values.follow_mouse == 2)
    first:stop()
    assert(values.follow_mouse == 0)
    local second = module.start()
    assert(values.follow_mouse == 2)
    event("closed", existing[1])
    assert(values.follow_mouse == 0 and values.float_switch_override_focus == 1)
    second:stop()
    assert(removed == 4)
end)

test("multiple release cycles save fresh preferences", function()
    module.start()
    event("opened", popup())
    event("closed", popup())
    values.follow_mouse = 3
    event("opened", popup("0x2"))
    event("closed", popup("0x2"))
    assert(values.follow_mouse == 3 and #writes == 4)
end)

print(count .. " isolated pointer-policy checks passed")
