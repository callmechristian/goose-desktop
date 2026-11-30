-- GoOSe motion: bounded, interruptible transitions with no looping effects.
local path = "/home/xhr1s/.config/xhr1s-desktop/motion-mode"
function goose_motion_apply(mode)
    assert(mode == "subtle" or mode == "reduced" or mode == "off", "Invalid motion mode")
    local enabled = mode ~= "off"
    local move = mode == "subtle"
    hl.config({ animations = { enabled = enabled } })
    hl.curve("gooseOut", { type = "bezier", points = { {0.16, 1.0}, {0.3, 1.0} } })
    hl.curve("gooseIn", { type = "bezier", points = { {0.4, 0.0}, {1.0, 1.0} } })
    hl.curve("gooseReveal", { type = "bezier", points = { {0.22, 0.8}, {0.25, 1.0} } })
    local function anim(leaf, on, speed, curve, style)
        local value = { leaf = leaf, enabled = on, speed = speed, bezier = curve }
        if style then value.style = style end
        hl.animation(value)
    end
    anim("global", enabled, 1.4, "gooseOut")
    anim("windowsIn", move, 2.6, "gooseReveal", "popin 92%")
    anim("windowsOut", move, 1.5, "gooseIn", "popin 96%")
    anim("windowsMove", move, 1.4, "gooseOut")
    anim("workspaces", move, 1.8, "gooseOut", "slidefade 4%")
    anim("specialWorkspace", move, 1.6, "gooseOut", "slidefadevert 4%")
    -- Layers must animate for launcher scale transitions; other layers only fade.
    anim("layers", enabled, 2.4, "gooseReveal", "fade")
    anim("layersIn", enabled, mode == "reduced" and 0.8 or 2.4, "gooseReveal", "fade")
    anim("layersOut", enabled, mode == "reduced" and 0.8 or 1.5, "gooseIn", "fade")
    hl.layer_rule({name="goose-motion-launcher",match={namespace="^(goose-launcher|fuzzel)$"},
        animation=move and "popin 92%" or "fade"})
    anim("fade", enabled, mode == "reduced" and 0.8 or 1.2, "gooseOut")
    anim("fadeIn", enabled, mode == "reduced" and 0.8 or 2.0, "gooseReveal")
    anim("fadeOut", enabled, mode == "reduced" and 0.8 or 1.5, "gooseIn")
    anim("fadeLayers", enabled, mode == "reduced" and 0.8 or 2.0, "gooseReveal")
    anim("fadeLayersOut", enabled, mode == "reduced" and 0.8 or 1.5, "gooseIn")
    anim("fadePopups", enabled, 0.9, "gooseOut")
    -- The pointer zoom (presenter-zoom.lua) glides instead of jumping: calm for an audience, quicker
    -- when motion is reduced, at once when it is off.
    anim("zoomFactor", enabled, mode == "reduced" and 1.0 or 2.5, "gooseOut")
    for _, leaf in ipairs({"border", "borderangle", "shadowangle", "glowangle", "monitorAdded"}) do
        hl.animation({leaf=leaf, enabled=false})
    end
end
local mode = "subtle"
local f = io.open(path, "r")
if f then local v=f:read("*l");f:close();if v=="subtle" or v=="reduced" or v=="off" then mode=v end end
goose_motion_apply(mode)
-- The command menu unfolds its clipped content itself; avoid double animation.
hl.layer_rule({name="goose-motion-command-menu",match={namespace="^goose-command-menu$"},no_anim=true})
-- Quick reply runs its own entrance and exit (fade, rise, scale), as the command menu does.
hl.layer_rule({name="goose-motion-quick-reply",match={namespace="^goose-quick-reply$"},no_anim=true})
-- Dock islands animate independently inside their fixed input regions.
hl.layer_rule({name="goose-motion-dock",match={namespace="^(xhr1s-panel|xhr1s-panel-edge)$"},no_anim=true})
-- Preserve immediate game interaction; these rules do not change game geometry.
-- Games are the windows tagged `game` by games.lua; the class rule is the fallback if that file did not load.
hl.window_rule({name="goose-motion-games",match={tag="game"},no_anim=true})
hl.window_rule({name="goose-motion-games-fallback",match={class="(?i)(steam_app_.*|warframe.*)"},no_anim=true})
