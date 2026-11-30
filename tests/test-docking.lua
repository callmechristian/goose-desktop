-- desktop-docking.lua against a scripted Hyprland: no compositor is contacted.
--     lua5.4 tests/test-docking.lua home/.config/hypr/desktop-docking.lua
local M = dofile(arg[1] or "desktop-docking.lua")
local tests = 0
local function check(name, fn)
    fn(); tests = tests + 1; print("PASS " .. name)
end
local function equal(a, b) assert(a == b, tostring(a) .. " ~= " .. tostring(b)) end
local function fixture(saved, monitors, locations, read_error)
    local f = { monitors = monitors or {"eDP-1", "HDMI-A-1"}, locations = locations or {[1]="eDP-1", [2]="HDMI-A-1"}, events={}, timers={}, rules={}, writes={} }
    f.hl = {
        get_monitors = function()
            local out = {}
            for _, name in ipairs(f.monitors) do out[#out+1] = {name=name} end
            return out
        end,
        get_workspaces = function()
            local out = {}
            for id, name in pairs(f.locations) do out[#out+1] = {id=id, monitor={name=name}, special=id < 0} end
            return out
        end,
        workspace_rule = function(rule)
            assert(rule.monitor and rule.workspace)
            assert(rule.persistent == nil, "Docking must not make unnamed workspaces persistent")
            assert(rule.default_name == nil, "Docking must not rename workspaces")
            f.rules[tonumber(rule.workspace)] = rule.monitor
        end,
        on = function(event, callback)
            f.events[event] = callback
            return { remove=function() f.events[event] = nil end }
        end,
        timer = function(callback, options)
            equal(options.type, "oneshot"); equal(options.timeout, 50)
            local timer = {callback=callback, enabled=true}
            function timer:set_enabled(value) self.enabled=value end
            f.timers[#f.timers+1] = timer
            return timer
        end,
        -- Any dispatch, focus, monitor mode or process call is forbidden.
        dispatch = function() error("Unexpected compositor dispatch") end,
        exec_cmd = function() error("Unexpected process launch") end,
        monitor = function() error("Unexpected monitor mode change") end,
    }
    f.instance = M.start({hl=f.hl, state_path="test", read=function() return saved, read_error end,
        write=function(_, values) f.writes[#f.writes+1]=M.encode(values); return true end})
    function f:emit(event, id)
        assert(self.events[event], event)(id and {id=id} or nil)
    end
    -- Hyprland 0.56.2's CMonitor::findAvailableDefaultWS: the first workspace that doesn't
    -- exist and that no rule binds to another monitor. It runs while the monitor connects,
    -- before monitor.added reaches Lua.
    function f:default_for(monitor)
        for id = 1, 999 do
            local bound = self.rules[id]
            if not self.locations[id] and (bound == nil or bound == monitor) then return id end
        end
    end
    function f:flush()
        local timers = self.timers; self.timers={}
        for _, timer in ipairs(timers) do if timer.enabled then timer.callback() end end
    end
    return f
end

check("canonical state round trip", function()
    local encoded=M.encode({[999]="DP-2",[1]="eDP-1",[2]="HDMI-A-1"})
    equal(encoded,"desktop-docking-v1\n1\teDP-1\n2\tHDMI-A-1\n999\tDP-2\n")
    equal(M.decode(encoded)[2],"HDMI-A-1")
end)
for name, text in pairs({bad_header="return os.execute('false')", truncated="desktop-docking-v1\n1\teDP-1",
    duplicate="desktop-docking-v1\n1\teDP-1\n1\tDP-1\n", out_of_range="desktop-docking-v1\n1000\teDP-1\n",
    negative="desktop-docking-v1\n-1\teDP-1\n", leading_zero="desktop-docking-v1\n01\teDP-1\n",
    blank="desktop-docking-v1\n\n", control="desktop-docking-v1\n1\tDP-1\r\n", injected="desktop-docking-v1\n1\t$(touch pwned)\n",
    huge="desktop-docking-v1\n"..string.rep("x",131072)}) do
    check("reject "..name,function() equal(M.decode(text),nil) end)
end
check("install learns current layout without dispatches",function()
    local f=fixture({})
    equal(f.instance.affinities[1],"eDP-1"); equal(f.instance.affinities[2],"HDMI-A-1")
    equal(#f.writes,1); equal(#f.timers,0)
end)
check("same-session reload adopts actual connected placement",function()
    local f=fixture({[1]="HDMI-A-1",[2]="eDP-1"})
    equal(f.rules[1],"eDP-1"); equal(f.rules[2],"HDMI-A-1")
end)
check("unplug retains affinity despite fallback moves before removed event",function()
    local f=fixture({[1]="eDP-1",[2]="HDMI-A-1"})
    f.locations[2]="eDP-1"; f:emit("workspace.move_to_monitor",2)
    f.monitors={"eDP-1"}; f:emit("monitor.removed"); f:flush()
    equal(f.instance.affinities[2],"HDMI-A-1"); equal(f.rules[2],"eDP-1"); equal(#f.writes,0)
end)
check("reconnect rules set before native deferred restore",function()
    local f=fixture({[1]="eDP-1",[2]="HDMI-A-1"},{"eDP-1"},{[1]="eDP-1",[2]="eDP-1"})
    f.monitors={"eDP-1","HDMI-A-1"}; f:emit("monitor.added")
    equal(f.rules[2],"HDMI-A-1")
    f.locations[2]="HDMI-A-1"; f:emit("workspace.move_to_monitor",2); f:flush()
    equal(f.instance.affinities[2],"HDMI-A-1"); equal(#f.writes,0)
end)
check("explicit move with both monitors updates durable preference",function()
    local f=fixture({[1]="eDP-1",[2]="HDMI-A-1"})
    f.locations[2]="eDP-1"; f:emit("workspace.move_to_monitor",2); f:flush()
    equal(f.instance.affinities[2],"eDP-1"); equal(f.rules[2],"eDP-1"); equal(#f.writes,1)
end)
check("explicit monitor workspace swap updates both preferences",function()
    local f=fixture({[1]="eDP-1",[2]="HDMI-A-1"})
    f.locations[2]="eDP-1"; f.locations[1]="HDMI-A-1"
    f:emit("workspace.move_to_monitor",1); f:emit("workspace.move_to_monitor",2); equal(#f.timers,1); f:flush()
    equal(f.instance.affinities[1],"HDMI-A-1"); equal(f.instance.affinities[2],"eDP-1")
end)
check("new workspace remembers where created",function()
    local f=fixture({[1]="eDP-1",[2]="HDMI-A-1"})
    f.locations[3]="HDMI-A-1"; f:emit("workspace.created",3); f:flush()
    equal(f.instance.affinities[3],"HDMI-A-1")
end)
check("empty unnamed workspace affinity remains without making it persistent",function()
    local f=fixture({[1]="eDP-1",[2]="HDMI-A-1",[3]="HDMI-A-1"})
    equal(f.rules[3],"HDMI-A-1")
    equal(f.locations[3],nil)
end)
check("startup rules restore saved locations before any monitors exist",function()
    local f=fixture({[1]="eDP-1",[2]="HDMI-A-1"},{},{})
    equal(f.rules[2],"HDMI-A-1")
    f.monitors={"eDP-1"}; f.locations[1]="eDP-1"; f:emit("monitor.added")
    equal(f.rules[2],"HDMI-A-1")
    f.monitors={"eDP-1","HDMI-A-1"}; f.locations[2]="HDMI-A-1"; f:emit("monitor.added"); f:flush()
    equal(f.rules[2],"HDMI-A-1"); equal(#f.writes,0)
end)
check("an external screen connecting after eDP-1 at login takes its own first workspace",function()
    local saved={[1]="eDP-1"}
    for id=2,10 do saved[id]="HDMI-A-1" end
    local f=fixture(saved,{},{})
    f.monitors={"eDP-1"}; f.locations[1]=f:default_for("eDP-1"); equal(f.locations[1],1); f:emit("monitor.added")
    -- Before: workspaces 2-10 were bound to eDP-1 here, so HDMI-A-1 got 11, learned it,
    -- and the next login gave it 12.
    local first=f:default_for("HDMI-A-1"); equal(first,2)
    f.monitors={"eDP-1","HDMI-A-1"}; f.locations[first]="HDMI-A-1"
    f:emit("workspace.created",first); f:emit("monitor.added"); f:flush()
    equal(f.instance.affinities[11],nil); equal(#f.writes,0)
    for id=2,10 do equal(f.rules[id],"HDMI-A-1") end
end)
check("eDP-1 connecting after the external screen keeps workspace 1",function()
    local f=fixture({[1]="eDP-1",[2]="HDMI-A-1"},{},{})
    f.monitors={"HDMI-A-1"}; f.locations[2]=f:default_for("HDMI-A-1"); equal(f.locations[2],2); f:emit("monitor.added")
    equal(f.rules[1],"eDP-1"); equal(f:default_for("eDP-1"),1)
end)
check("laptop alone binds only open external workspaces to itself",function()
    local f=fixture({[1]="eDP-1",[2]="HDMI-A-1",[3]="HDMI-A-1"},{"eDP-1"},{[1]="eDP-1",[2]="eDP-1"})
    equal(f.rules[2],"eDP-1"); equal(f.rules[3],"HDMI-A-1")
end)
check("a fallback workspace that closes goes back under its own screen",function()
    local f=fixture({[1]="eDP-1",[2]="HDMI-A-1"},{"eDP-1"},{[1]="eDP-1",[2]="eDP-1"})
    equal(f.rules[2],"eDP-1")
    f.locations[2]=nil; f:emit("workspace.removed",2); f:flush()
    equal(f.rules[2],"HDMI-A-1"); equal(f.instance.affinities[2],"HDMI-A-1"); equal(#f.writes,0)
    f.monitors={"eDP-1","HDMI-A-1"}; equal(f:default_for("HDMI-A-1"),2)
end)
check("laptop-only login preserves external affinity",function()
    local f=fixture({[1]="eDP-1",[2]="HDMI-A-1"},{"eDP-1"},{[1]="eDP-1",[2]="eDP-1"})
    equal(f.instance.affinities[2],"HDMI-A-1"); equal(f.rules[2],"eDP-1")
    f:emit("workspace.move_to_monitor",2); f:flush()
    equal(f.instance.affinities[2],"HDMI-A-1"); equal(#f.writes,0)
end)
check("total disconnect keeps saved targets until a screen returns",function()
    local f=fixture({[1]="eDP-1",[2]="HDMI-A-1"})
    f.monitors={}; f.locations={}; f:emit("monitor.removed"); f:flush()
    equal(f.instance.affinities[2],"HDMI-A-1"); equal(f.rules[2],"HDMI-A-1")
end)
check("cascaded unplug does not overwrite original ownership",function()
    local f=fixture({[1]="eDP-1",[2]="HDMI-A-1",[3]="DP-1"},{"eDP-1","HDMI-A-1","DP-1"},{[1]="eDP-1",[2]="HDMI-A-1",[3]="DP-1"})
    f.monitors={"eDP-1","HDMI-A-1"}; f.locations[3]="HDMI-A-1"; f:emit("workspace.move_to_monitor",3); f:emit("monitor.removed"); f:flush()
    f.monitors={"eDP-1"}; f.locations[2]="eDP-1"; f.locations[3]="eDP-1"; f:emit("workspace.move_to_monitor",2); f:emit("workspace.move_to_monitor",3); f:emit("monitor.removed"); f:flush()
    equal(f.instance.affinities[2],"HDMI-A-1"); equal(f.instance.affinities[3],"DP-1")
end)
check("special and nonnumeric managed-range workspaces ignored",function()
    local f=fixture({}, {"eDP-1"}, {[-99]="eDP-1",[1001]="eDP-1",[1]="eDP-1"})
    equal(f.instance.affinities[-99],nil); equal(f.instance.affinities[1001],nil)
end)
check("named-rule regeneration reapplies preserved affinity",function()
    local f=fixture({[1]="eDP-1",[2]="HDMI-A-1"})
    f.rules[2]=nil; f.instance:refresh_rules(); equal(f.rules[2],"HDMI-A-1")
end)
check("bad saved state remains visible and is never overwritten",function()
    local f=fixture(nil,nil,nil,"Invalid state")
    equal(f.instance.error,"Invalid state"); equal(#f.writes,0)
    f.locations[3]="HDMI-A-1"; f:emit("workspace.created",3); f:flush(); equal(#f.writes,0)
end)
check("stop cancels pending work and listeners",function()
    local f=fixture({})
    f:emit("workspace.created",3); f.instance:stop(); f:flush()
    equal(next(f.events),nil); equal(f.instance.stopped,true)
end)
check("no polling on idle",function()
    local f=fixture({}); f:emit("hyprland.start"); f:flush(); equal(#f.timers,0)
end)
print(tests .. " docking checks passed")
