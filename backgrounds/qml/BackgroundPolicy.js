.pragma library

function fallbackConfig() {
    return { version: 3, mode: "empty", default: {
        name: "GoOSe Ember", poster: "/home/xhr1s/.local/share/xhr1s-backgrounds/goose-ember.svg",
        animation: { kind: "none" }, grade: defaultGrade(), interaction: defaultInteraction()
    }, workspaces: {}, flows: {}, paused_workspaces: [] };
}

function defaultGrade() {
    return { shadow: "#000000", midtone: "#808080", highlight: "#FFFFFF",
        exposure: 0, contrast: 1, saturation: 1, temperature: 0, glow: 0 };
}

function defaultInteraction() {
    return { level: "off", input_mode: "passive", cursor: "none", click: "none", drag: "none",
        radius: 180, strength: 0.5, decay_ms: 800 };
}

function gradePaletteActive(grade) {
    var value = grade || defaultGrade();
    return String(value.shadow || "#000000").toUpperCase() !== "#000000"
        || String(value.midtone || "#808080").toUpperCase() !== "#808080"
        || String(value.highlight || "#FFFFFF").toUpperCase() !== "#FFFFFF";
}

function gradeNeedsProcessing(grade) {
    var value = grade || defaultGrade();
    return gradePaletteActive(value) || Number(value.exposure || 0) !== 0
        || Number(value.contrast === undefined ? 1 : value.contrast) !== 1
        || Number(value.saturation === undefined ? 1 : value.saturation) !== 1
        || Number(value.temperature || 0) !== 0;
}

function absolutePath(value) {
    return typeof value === "string" && value.startsWith("/")
        && !/[\x00-\x1f\x7f-\x9f]/.test(value);
}

function exactKeys(value, keys) {
    if (!value || typeof value !== "object" || Array.isArray(value)) return false;
    var actual = Object.keys(value);
    return actual.length === keys.length && keys.every(function(key) {
        return Object.prototype.hasOwnProperty.call(value, key);
    });
}

function requiredOptionalKeys(value, required, optional) {
    if (!value || typeof value !== "object" || Array.isArray(value)) return false;
    var actual = Object.keys(value);
    return required.every(function(key) { return Object.prototype.hasOwnProperty.call(value, key); })
        && actual.every(function(key) { return required.indexOf(key) !== -1 || optional.indexOf(key) !== -1; });
}

function finiteRange(value, low, high) {
    return typeof value === "number" && Number.isFinite(value) && value >= low && value <= high;
}

function validName(value, limit) {
    return typeof value === "string" && value.length > 0 && value.length <= limit
        && !/[\x00-\x1f\x7f-\x9f]/.test(value);
}

function validateGrade(grade) {
    if (!exactKeys(grade, ["shadow", "midtone", "highlight", "exposure", "contrast",
            "saturation", "temperature", "glow"])) throw new Error("Invalid color grade");
    ["shadow", "midtone", "highlight"].forEach(function(field) {
        if (typeof grade[field] !== "string" || !/^#[0-9a-fA-F]{6}$/.test(grade[field]))
            throw new Error("Invalid grade color");
    });
    [["exposure", -2, 2], ["contrast", 0, 2], ["saturation", 0, 2],
     ["temperature", -1, 1], ["glow", 0, 1]].forEach(function(rule) {
        if (!finiteRange(grade[rule[0]], rule[1], rule[2])) throw new Error("Invalid grade value");
    });
}

function validateInteraction(interaction) {
    if (!exactKeys(interaction, ["level", "input_mode", "cursor", "click", "drag",
            "radius", "strength", "decay_ms"])) throw new Error("Invalid interaction");
    var choices = {level:["off", "subtle", "playful"], input_mode:["passive", "desktop"],
        cursor:["none", "attract", "repel", "tilt", "light", "trail"],
        click:["none", "ripple", "burst"], drag:["none", "trail", "spin"]};
    Object.keys(choices).forEach(function(field) {
        if (choices[field].indexOf(interaction[field]) === -1) throw new Error("Invalid interaction choice");
    });
    if (!finiteRange(interaction.radius, 16, 800) || !finiteRange(interaction.strength, 0, 1)
            || !Number.isInteger(interaction.decay_ms)
            || !finiteRange(interaction.decay_ms, 100, 5000)) throw new Error("Invalid interaction value");
    if (interaction.input_mode === "passive"
            && (interaction.click !== "none" || interaction.drag !== "none"))
        throw new Error("Click and drag need desktop input");
}

function validGrid(grid, heavy) {
    if (!grid || typeof grid !== "object" || Array.isArray(grid)) return false;
    if (["auto", "low", "high"].indexOf(grid.mode) !== -1)
        return exactKeys(grid, ["mode"]);
    var maximum = heavy ? 12000 : 20000;
    return grid.mode === "custom" && exactKeys(grid, ["mode", "cols", "rows"])
        && Number.isInteger(grid.cols) && Number.isInteger(grid.rows)
        && finiteRange(grid.cols, 16, 340) && finiteRange(grid.rows, 8, 130)
        && grid.cols * grid.rows <= maximum;
}

function validFrameInterval(animation) {
    return animation.frame_interval_ms === undefined
        || Number.isInteger(animation.frame_interval_ms)
            && finiteRange(animation.frame_interval_ms, 84, 60000);
}

function validateAnimation(animation) {
    if (!animation || typeof animation !== "object") throw new Error("Invalid wallpaper animation");
    var kind = animation.kind;
    if (kind === "none") {
        if (!exactKeys(animation, ["kind"])) throw new Error("Invalid static animation");
    } else if (kind === "gif" || kind === "ascii-file") {
        if (!requiredOptionalKeys(animation, ["kind", "path"], ["frame_interval_ms"])
                || !absolutePath(animation.path) || !validFrameInterval(animation))
            throw new Error("Invalid wallpaper source path");
    } else if (kind === "ascii-preset") {
        if (!requiredOptionalKeys(animation, ["kind", "id", "options"], ["frame_interval_ms"])
                || !validFrameInterval(animation)
                || ["character-rain", "ember-drift", "starfield", "flow-field", "plasma"].indexOf(animation.id) === -1)
            throw new Error("Invalid ASCII preset");
        var options = animation.options;
        if (!requiredOptionalKeys(options, ["palette", "motion_rate", "density", "font_px", "seed"],
                ["pattern", "scale", "complexity", "distortion", "contrast", "charset", "grid"])
                || ["goose", "ember", "amber", "aurora", "cyan", "mono"].indexOf(options.palette) === -1
                || !finiteRange(options.motion_rate, 0, 4) || !finiteRange(options.density, 0, 1)
                || !Number.isInteger(options.font_px) || !finiteRange(options.font_px, 8, 48)
                || !Number.isInteger(options.seed) || !finiteRange(options.seed, 0, 4294967295))
            throw new Error("Invalid ASCII preset options");
        if (options.grid !== undefined && !validGrid(options.grid,
                animation.id === "plasma" || animation.id === "flow-field"))
            throw new Error("Invalid ASCII grid resolution");
        if (animation.id !== "plasma" && ["pattern", "scale", "complexity", "distortion",
                "contrast", "charset"].some(function(field) { return options[field] !== undefined; }))
            throw new Error("Plasma controls require the Plasma preset");
        if (options.pattern !== undefined && ["classic", "waves", "ripple", "spiral", "vortex",
                "interference", "checkerboard", "diamond", "kaleidoscope", "matrix", "metaballs",
                "moire", "pulse", "tunnel", "warp"].indexOf(options.pattern) === -1)
            throw new Error("Invalid ASCII pattern");
        if (options.scale !== undefined && !finiteRange(options.scale, 0.25, 3))
            throw new Error("Invalid ASCII scale");
        if (options.complexity !== undefined && (!Number.isInteger(options.complexity)
                || !finiteRange(options.complexity, 1, 8)))
            throw new Error("Invalid ASCII complexity");
        if (options.distortion !== undefined && !finiteRange(options.distortion, 0, 1))
            throw new Error("Invalid ASCII distortion");
        if (options.contrast !== undefined && !finiteRange(options.contrast, 0.5, 2))
            throw new Error("Invalid ASCII contrast");
        if (options.charset !== undefined && ["classic", "dense", "minimal", "dots"].indexOf(options.charset) === -1)
            throw new Error("Invalid ASCII charset");
    } else if (kind === "ascii-3d") {
        if (!requiredOptionalKeys(animation, ["kind", "model", "options"], ["frame_interval_ms"])
                || !validFrameInterval(animation)) throw new Error("Invalid ASCII 3D animation");
        var model = animation.model;
        if (model && model.kind === "builtin") {
            if (!exactKeys(model, ["kind", "id"])
                    || ["torus", "sphere", "cube", "goose"].indexOf(model.id) === -1)
                throw new Error("Invalid built-in 3D model");
        } else if (!model || model.kind !== "prepared"
                || !exactKeys(model, ["kind", "path"]) || !absolutePath(model.path))
            throw new Error("Invalid prepared 3D model");
        var modelOptions = animation.options;
        if (!requiredOptionalKeys(modelOptions, ["palette", "font_px", "spin_deg_s", "zoom", "ramp"],
                ["yaw_deg", "tilt_deg", "roll_deg", "light_x", "light_y", "light_z", "spin_axis", "grid"])
                || ["goose", "ember", "amber", "aurora", "cyan", "mono"].indexOf(modelOptions.palette) === -1
                || !Number.isInteger(modelOptions.font_px) || !finiteRange(modelOptions.font_px, 8, 48)
                || !finiteRange(modelOptions.spin_deg_s, -30, 30)
                || (modelOptions.spin_axis !== undefined
                    && ["x", "y", "z", "xy", "xz", "yz", "xyz"].indexOf(modelOptions.spin_axis) === -1)
                || !finiteRange(modelOptions.zoom, 0.5, 2)
                || typeof modelOptions.ramp !== "string" || modelOptions.ramp.length < 2
                || modelOptions.ramp.length > 16 || !/^[\x20-\x7e]+$/.test(modelOptions.ramp))
            throw new Error("Invalid ASCII 3D options");
        if (modelOptions.grid !== undefined && !validGrid(modelOptions.grid, true))
            throw new Error("Invalid ASCII 3D grid resolution");
        [["yaw_deg", -180, 180], ["tilt_deg", -89, 89], ["roll_deg", -180, 180],
         ["light_x", -1, 1], ["light_y", -1, 1], ["light_z", -1, 1]].forEach(function(rule) {
            if (modelOptions[rule[0]] !== undefined && !finiteRange(modelOptions[rule[0]], rule[1], rule[2]))
                throw new Error("Invalid ASCII 3D " + rule[0]);
        });
        var lx = modelOptions.light_x === undefined ? -0.38 : modelOptions.light_x;
        var ly = modelOptions.light_y === undefined ? 0.55 : modelOptions.light_y;
        var lz = modelOptions.light_z === undefined ? 0.74 : modelOptions.light_z;
        if (lx * lx + ly * ly + lz * lz < 0.000001)
            throw new Error("ASCII 3D light vector must be nonzero");
    } else throw new Error("Unsupported wallpaper animation");
}

function migrateV2(value) {
    value.version = 3;
    var walls = [value.default];
    if (value.workspaces && typeof value.workspaces === "object")
        Object.keys(value.workspaces).forEach(function(id) { walls.push(value.workspaces[id]); });
    if (value.flows && typeof value.flows === "object")
        Object.keys(value.flows).forEach(function(id) {
            if (value.flows[id] && typeof value.flows[id] === "object")
                walls.push(value.flows[id].wallpaper);
        });
    walls.forEach(function(wall) {
        if (!wall || !wall.animation || typeof wall.animation !== "object") return;
        var animation = wall.animation;
        if (animation.kind === "ascii-preset") {
            var options = animation.options;
            if (!exactKeys(animation, ["kind", "id", "options"])
                    || !requiredOptionalKeys(options,
                        ["palette", "speed", "density", "font_px", "seed"],
                        ["pattern", "scale", "complexity", "distortion", "contrast", "charset"])
                    || !finiteRange(options.speed, 0.25, 2)
                    || !Number.isInteger(options.font_px) || !finiteRange(options.font_px, 18, 28))
                throw new Error("Invalid version 2 ASCII preset");
            options.motion_rate = options.speed;
            delete options.speed;
        } else if (animation.kind === "ascii-3d") {
            if (!exactKeys(animation, ["kind", "model", "options"])
                    || !animation.options || animation.options.grid !== undefined
                    || !Number.isInteger(animation.options.font_px)
                    || !finiteRange(animation.options.font_px, 18, 28))
                throw new Error("Invalid version 2 ASCII 3D animation");
        } else if ((animation.kind === "gif" || animation.kind === "ascii-file")
                && !exactKeys(animation, ["kind", "path"]))
            throw new Error("Invalid version 2 file animation");
        else if (animation.kind === "none" && !exactKeys(animation, ["kind"]))
            throw new Error("Invalid version 2 static animation");
    });
    return value;
}

function parseConfig(text) {
    if (typeof text !== "string" || text.length > 256 * 1024)
        throw new Error("Background configuration too large");
    var value = JSON.parse(text);
    if (!value || ["empty", "visible", "off"].indexOf(value.mode) === -1)
        throw new Error("Invalid background mode");
    if (value.version === 1) {
        if (!exactKeys(value, ["version", "name", "poster", "animation", "mode"])
                || !validName(value.name, 100) || !absolutePath(value.poster)
                || typeof value.animation !== "string"
                || (value.animation !== "" && !absolutePath(value.animation)))
            throw new Error("Invalid version 1 background configuration");
        return { version: 3, mode: value.mode, default: {
            name: value.name, poster: value.poster,
            animation: value.animation ? { kind: "gif", path: value.animation } : { kind: "none" },
            grade: defaultGrade(), interaction: defaultInteraction()
        }, workspaces: {}, flows: {}, paused_workspaces: [] };
    }
    if (value.version === 2) value = migrateV2(value);
    if (value.version !== 3
            || !requiredOptionalKeys(value, ["version", "mode", "default", "workspaces", "flows"],
                ["paused_workspaces"])
            || !value.workspaces || typeof value.workspaces !== "object" || Array.isArray(value.workspaces)
            || !value.flows || typeof value.flows !== "object" || Array.isArray(value.flows)
            || Object.keys(value.workspaces).length > 128 || Object.keys(value.flows).length > 16)
        throw new Error("Invalid version 3 background configuration");
    if (value.paused_workspaces === undefined) value.paused_workspaces = [];
    if (!Array.isArray(value.paused_workspaces) || value.paused_workspaces.length > 128
            || value.paused_workspaces.some(function(id) {
                return !Number.isInteger(id) || id < 1 || id > 999;
            }) || new Set(value.paused_workspaces).size !== value.paused_workspaces.length)
        throw new Error("Invalid paused workspace list");
    validateDescriptor(value.default);
    Object.keys(value.workspaces).forEach(function(id) {
        if (!/^[1-9][0-9]{0,2}$/.test(id)) throw new Error("Invalid workspace ID");
        validateDescriptor(value.workspaces[id]);
    });
    var memberships = {};
    Object.keys(value.flows).forEach(function(id) {
        var flow = value.flows[id];
        if (!/^[a-zA-Z0-9_-]{1,40}$/.test(id)
                || !exactKeys(flow, ["workspace_ids", "output_slots", "wallpaper"])
                || !Array.isArray(flow.workspace_ids) || flow.workspace_ids.length < 2
                || flow.workspace_ids.length > 16
                || !flow.output_slots || typeof flow.output_slots !== "object"
                || Array.isArray(flow.output_slots)
                || Object.keys(flow.output_slots).length !== flow.workspace_ids.length)
            throw new Error("Invalid Flow group");
        validateDescriptor(flow.wallpaper);
        var connectors = {};
        flow.workspace_ids.forEach(function(workspaceId) {
            var slot = flow.output_slots[String(workspaceId)];
            if (!Number.isInteger(workspaceId) || workspaceId < 1 || workspaceId > 999
                    || memberships[workspaceId] || !slot
                    || !(exactKeys(slot, ["connector"]) || exactKeys(slot, ["connector", "identity"]))
                    || !validName(slot.connector, 80) || connectors[slot.connector]
                    || (slot.identity !== undefined && !validName(slot.identity, 160)))
                throw new Error("Invalid Flow workspace membership");
            memberships[workspaceId] = true;
            connectors[slot.connector] = true;
        });
    });
    return value;
}

function validateDescriptor(value) {
    if (!exactKeys(value, ["name", "poster", "animation", "grade", "interaction"])
            || !validName(value.name, 100) || !absolutePath(value.poster))
        throw new Error("Invalid wallpaper descriptor");
    validateAnimation(value.animation);
    validateGrade(value.grade);
    validateInteraction(value.interaction);
    if ((value.animation.kind === "none" || value.animation.kind === "gif")
            && (value.interaction.cursor !== "none" || value.interaction.drag !== "none"))
        throw new Error("Raster wallpaper supports click reactions only");
}

function animationKind(descriptor) {
    return descriptor && descriptor.animation && descriptor.animation.kind || "none";
}

function isAnimated(descriptor) {
    var kind = animationKind(descriptor);
    if (kind === "none") {
        var rasterInteraction = descriptor && descriptor.interaction || defaultInteraction();
        return rasterInteraction.level !== "off" && rasterInteraction.input_mode === "desktop"
            && (rasterInteraction.click === "ripple" || rasterInteraction.click === "burst");
    }
    if (kind !== "ascii-3d") return true;
    var animation = descriptor.animation || {};
    var interaction = descriptor.interaction || defaultInteraction();
    return Number(animation.options && animation.options.spin_deg_s || 0) !== 0
        || interaction.level !== "off" && (interaction.cursor !== "none"
            || interaction.click !== "none" || interaction.drag !== "none");
}

function resolve(config, workspaceId) {
    var id = Number(workspaceId);
    var flowId = "";
    if (Number.isInteger(id) && id > 0) {
        Object.keys(config.flows).some(function(key) {
            if (config.flows[key].workspace_ids.indexOf(id) !== -1) { flowId = key; return true; }
            return false;
        });
    }
    if (flowId) return { descriptor: config.flows[flowId].wallpaper, flowId: flowId, key: "flow:" + flowId };
    if (id > 0 && config.workspaces[String(id)])
        return { descriptor: config.workspaces[String(id)], flowId: "", key: "workspace:" + id };
    return { descriptor: config.default, flowId: "", key: "default:" + id };
}

function outputRect(monitor) {
    var value = monitor && monitor.lastIpcObject || {};
    var x = Number(value.x), y = Number(value.y);
    var width = Number(value.width), height = Number(value.height);
    if (![x, y, width, height].every(Number.isFinite) || width <= 0 || height <= 0)
        return null;
    return { x: x, y: y, width: width, height: height };
}

function flowCanvas(config, flowId, monitors) {
    if (!flowId || !config.flows[flowId]) return null;
    var group = config.flows[flowId];
    var names = group.workspace_ids.map(function(id) { return group.output_slots[String(id)].connector; });
    var moved = names.slice();
    group.workspace_ids.forEach(function(id, index) {
        var current = monitors.find(function(monitor) {
            return monitor.activeWorkspace && monitor.activeWorkspace.id === id;
        });
        if (current) moved[index] = current.name;
    });
    // Two members sharing one output temporarily retain the saved transform.
    if (new Set(moved).size === moved.length) names = moved;
    var rectangles = monitors.filter(function(monitor) { return names.indexOf(monitor.name) !== -1; })
        .map(outputRect).filter(function(rect) { return rect !== null; });
    if (!rectangles.length) return null;
    var left = Math.min.apply(null, rectangles.map(function(rect) { return rect.x; }));
    var top = Math.min.apply(null, rectangles.map(function(rect) { return rect.y; }));
    var right = Math.max.apply(null, rectangles.map(function(rect) { return rect.x + rect.width; }));
    var bottom = Math.max.apply(null, rectangles.map(function(rect) { return rect.y + rect.height; }));
    return { x: left, y: top, width: right - left, height: bottom - top };
}

function fileUrl(path) {
    if (!absolutePath(path)) return "";
    return "file://" + path.split("/").map(function(part) { return encodeURIComponent(part); }).join("/");
}

// The runtime helper (background_runtime.py) reports the session lock, display
// power per output (a closed lid turns the laptop panel off) and the power
// source. Until its first sample all of it is unknown, and unknown never
// pauses: animation starts at once and the helper's first report (well under a
// second) pauses a locked or dark output.
//
// Only positive evidence pauses. The helper marks what one sample could not
// establish: a lock it could not determine (lockSource "unknown") and a failed
// compositor query (reason "compositor-unavailable", when it also reports every
// output off); both count as unknown here. Battery power counts only when the
// helper saw it ("battery-discharging", or "battery-power" for an adapter that
// is offline), never for "power-unknown", "power-conflict" or
// "power-unavailable".
function unknownRuntime() {
    return { known: false, ac: false, battery: false, locked: false, monitors: {}, reasons: [] };
}

function parseRuntime(text) {
    var value = JSON.parse(text);
    if (!value || typeof value.ac !== "boolean" || typeof value.locked !== "boolean"
            || !value.monitors || typeof value.monitors !== "object" || Array.isArray(value.monitors))
        throw new Error("Invalid runtime status");
    var reasons = typeof value.reason === "string" && value.reason !== ""
        ? value.reason.split(",").slice(0, 16) : [];
    var monitors = {};
    Object.keys(value.monitors).forEach(function(name) {
        if (typeof value.monitors[name] !== "boolean") throw new Error("Invalid monitor status");
        monitors[name] = value.monitors[name];
    });
    if (reasons.indexOf("compositor-unavailable") !== -1) monitors = {};
    return { known: true, ac: value.ac,
        battery: value.ac === false && (reasons.indexOf("battery-discharging") !== -1
            || reasons.indexOf("battery-power") !== -1),
        locked: value.locked === true && value.lockSource !== "unknown",
        monitors: monitors, reasons: reasons };
}

// ---- Visibility --------------------------------------------------------------
// An output animates exactly when its wallpaper can be seen. Keyboard focus
// never pauses it. The wallpaper is hidden when the output's active workspace,
// or the special workspace open on that output, shows a fullscreen or
// maximized window or one that covers the output's whole work area (a
// borderless game, a floating window sized to the screen), while its display
// is off (or its lid closed), or while the session is locked. Tiled and
// floating windows that leave gaps or edges of the wallpaper in view never
// pause it. Two holds keep power use down where nobody is watching: battery
// power (from the runtime helper) and ten minutes without input (the shell's
// idle monitor, which respects idle inhibitors such as video playback).
//
// Inputs mirror `hyprctl -j` replies, so test fixtures can be literal captures:
//   monitors:   [{name, id, x, y, width, height, scale, transform, reserved,
//                 activeWorkspace: {id, name}, specialWorkspace: {id, name}}]
//   workspaces: [{id, name, monitor, hasfullscreen}]
//   clients:    [{address, mapped, hidden, pinned, monitor, workspace: {id, name},
//                 fullscreen, at: [x, y], size: [width, height]}]
// A client's `monitor` is a connector name or Hyprland's numeric monitor ID.
// `fullscreen` is Hyprland's internal mode: 0 none, 1 maximized, 2 fullscreen,
// 3 both. The shell adds Quickshell's live Wayland states as `waylandMaximized`
// and `waylandFullscreen`; they change before the next IPC snapshot does.

// Quickshell creates a workspace it first meets by name (in a window list or
// an event that arrives before Hyprland's workspace reply) with the
// placeholder ID -1, Hyprland's invalid ID, until its next workspaces reply
// repairs it. Until then a reference with the placeholder takes Hyprland's own
// reply (`ipc`, shaped {id, name}) when that reply names the same workspace,
// else the ID a regular workspace's name spells ("3" is workspace 3).
function workspaceRef(native, ipc) {
    if (native && typeof native.id === "number" && native.id !== -1)
        return { id: native.id, name: String(native.name || "") };
    var name = native ? String(native.name || "") : "";
    if (ipc && typeof ipc.id === "number" && (!native || String(ipc.name || "") === name))
        return { id: ipc.id, name: String(ipc.name || "") };
    if (/^[1-9][0-9]{0,2}$/.test(name)) return { id: Number(name), name: name };
    return native ? { id: -1, name: name } : null;
}

// The regular workspace whose wallpaper an output shows: a temporary Show
// Desktop workspace (mouse-free-*) keeps the wallpaper of the workspace it
// was opened from.
function effectiveWorkspaceId(view, rememberedId) {
    if (view && String(view.workspaceName || "").startsWith("mouse-free-"))
        return Number(rememberedId || 0);
    return view ? view.workspaceId : 0;
}

function fullscreenMode(client) {
    var mode = Number(client && client.fullscreen);
    mode = Number.isInteger(mode) && mode >= 0 && mode <= 3 ? mode : 0;
    if (client && client.waylandMaximized === true) mode |= 1;
    if (client && client.waylandFullscreen === true) mode |= 2;
    return mode;
}

// Hyprland's workspace IDs are never 0 or -1 (its invalid ID); a reference
// without a usable ID is matched by name.
function sameWorkspace(workspace, id, name) {
    if (!workspace || typeof workspace !== "object") return false;
    if (typeof workspace.id === "number" && workspace.id !== 0 && workspace.id !== -1
            && id !== 0 && id !== -1)
        return workspace.id === id;
    return name !== "" && workspace.name === name;
}

function monitorMatches(value, monitor) {
    if (typeof value === "string") return value === monitor.name;
    if (typeof value === "number") return value === monitor.id;
    return false;
}

// `count` finite numbers from an array or array-like (a list inside a
// Quickshell lastIpcObject is a sequence that Array.isArray rejects), as a
// plain array; null otherwise.
function numberList(value, count) {
    if (!value || typeof value !== "object" || value.length !== count) return null;
    var list = [];
    for (var i = 0; i < count; ++i) {
        var item = value[i];
        if (typeof item !== "number" || !Number.isFinite(item)) return null;
        list.push(item);
    }
    return list;
}

// The part of an output that windows can occupy, in the layout's logical
// coordinates: the mode size (turned for a 90° or 270° transform) divided by
// the scale, less the space bars reserve (Hyprland lists it as [left, top,
// right, bottom]). null when the monitor's geometry is not known yet.
function workArea(monitor) {
    if (!monitor) return null;
    var x = Number(monitor.x), y = Number(monitor.y);
    var width = Number(monitor.width), height = Number(monitor.height);
    var scale = monitor.scale === undefined || monitor.scale === null ? 1 : Number(monitor.scale);
    if (![x, y, width, height, scale].every(Number.isFinite) || width <= 0 || height <= 0 || scale <= 0)
        return null;
    if (Number(monitor.transform) % 2 === 1) {
        var turned = width;
        width = height;
        height = turned;
    }
    width /= scale;
    height /= scale;
    var reserved = numberList(monitor.reserved, 4);
    if (!reserved || reserved.some(function(value) { return value < 0; })) reserved = [0, 0, 0, 0];
    var area = { x: x + reserved[0], y: y + reserved[1],
        width: width - reserved[0] - reserved[2], height: height - reserved[1] - reserved[3] };
    return area.width > 0 && area.height > 0 ? area : null;
}

// Does a client's rectangle cover the whole area? Two pixels of slack let a
// window keep its one-pixel border inside the screen.
var coverSlack = 2;
function coversArea(client, area) {
    var at = numberList(client.at, 2), size = numberList(client.size, 2);
    if (!area || !at || !size) return false;
    var x = at[0], y = at[1], width = size[0], height = size[1];
    if (width <= 0 || height <= 0) return false;
    return x <= area.x + coverSlack && y <= area.y + coverSlack
        && x + width >= area.x + area.width - coverSlack
        && y + height >= area.y + area.height - coverSlack;
}

function outputView(name, hypr) {
    var source = hypr || {};
    var monitors = Array.isArray(source.monitors) ? source.monitors : [];
    var clients = Array.isArray(source.clients) ? source.clients : [];
    var workspaces = Array.isArray(source.workspaces) ? source.workspaces : [];
    var view = { known: false, workspaceId: 0, workspaceName: "", specialId: 0, specialName: "",
        windows: 0, obstruction: "" };
    var monitor = null;
    for (var m = 0; m < monitors.length; ++m) {
        if (monitors[m] && monitors[m].name === name) { monitor = monitors[m]; break; }
    }
    var active = monitor && monitor.activeWorkspace;
    if (!active || typeof active.id !== "number" || active.id === 0
            || (active.id === -1 && !active.name)) return view;
    view.known = true;
    view.workspaceId = active.id;
    view.workspaceName = String(active.name || "");
    var special = monitor.specialWorkspace;
    if (special && typeof special.id === "number" && special.id !== 0) {
        view.specialId = special.id;
        view.specialName = String(special.name || "");
    }
    var area = workArea(monitor);
    var fullscreen = false, maximized = false, covered = false;
    var activeClassified = false, specialClassified = false;
    for (var c = 0; c < clients.length; ++c) {
        var client = clients[c];
        if (!client || client.mapped === false || client.hidden === true) continue;
        var onActive = sameWorkspace(client.workspace, view.workspaceId, view.workspaceName);
        var onSpecial = view.specialId !== 0
            && sameWorkspace(client.workspace, view.specialId, view.specialName);
        var pinned = client.pinned === true && monitorMatches(client.monitor, monitor);
        if (!onActive && !onSpecial && !pinned) continue;
        view.windows += 1;
        var mode = fullscreenMode(client);
        if (mode & 2) fullscreen = true;
        else if (mode & 1) maximized = true;
        else if (coversArea(client, area)) covered = true;
        if (mode && onActive) activeClassified = true;
        if (mode && onSpecial) specialClassified = true;
    }
    // Hyprland flags a workspace's fullscreen window (any mode) as soon as it
    // changes, while a new window can be missing from the client snapshot.
    for (var w = 0; w < workspaces.length; ++w) {
        var workspace = workspaces[w];
        if (!workspace || workspace.hasfullscreen !== true) continue;
        if (!activeClassified && sameWorkspace(workspace, view.workspaceId, view.workspaceName))
            fullscreen = true;
        if (!specialClassified && view.specialId !== 0
                && sameWorkspace(workspace, view.specialId, view.specialName))
            fullscreen = true;
    }
    view.obstruction = fullscreen ? "fullscreen" : maximized ? "maximized" : covered ? "covered" : "";
    return view;
}

// Why one output's wallpaper does not advance. `hidden` holds what the output
// shows now: an obstruction, `workspace-unknown` before Hyprland has answered,
// and the runtime helper's `locked`, `display-off` and `on-battery` (the last
// is not about sight, but like the others it must not stop the helper that
// reports its end). `localHidden` is the obstructions alone. `held` reasons
// are settings, a still source, or `idle`, on an output that can be seen.
// `eligible` is true when only the runtime's state could still pause the
// output: the shell runs the runtime helper exactly while some output is
// eligible.
function outputReasons(input) {
    var config = input.config || {};
    var view = input.view || { known: false, windows: 0, obstruction: "" };
    var runtime = input.runtime || unknownRuntime();
    var visibility = [], held = [], hiddenByRuntime = [];
    if (!view.known) visibility.push("workspace-unknown");
    else if (view.obstruction) visibility.push(view.obstruction);
    if (runtime.known && runtime.locked === true) hiddenByRuntime.push("locked");
    if (runtime.known && runtime.monitors && runtime.monitors[input.output] === false)
        hiddenByRuntime.push("display-off");
    if (runtime.known && runtime.battery === true) hiddenByRuntime.push("on-battery");
    var source = input.descriptor || config.default
        || { animation: { kind: config.animation ? "gif" : "none" } };
    if (!isAnimated(source)) held.push("static-image");
    if (config.mode === "off") held.push("motion-off");
    if (input.globalMotion === false) held.push("global-motion-off");
    if (Array.isArray(config.paused_workspaces)
            && config.paused_workspaces.indexOf(input.workspaceId) !== -1)
        held.push("workspace-animation-paused");
    if (config.mode === "empty" && view.windows > 0) held.push("workspace-has-windows");
    if (input.idle === true) held.push("idle");
    return { hidden: visibility.concat(hiddenByRuntime), localHidden: visibility, held: held,
        eligible: visibility.length === 0 && held.length === 0 };
}

// A Flow group shares one scene clock across its member outputs. The clock
// runs while any member shows the scene; a hidden member keeps its last frame.
// A setting that holds a visible member holds the whole group, so the crops on
// different outputs never drift apart in view. Pass `local` to ignore the
// runtime's lock and display state.
function flowMotion(members, local) {
    var shown = members.filter(function(member) {
        return (local ? member.localHidden : member.hidden).length === 0;
    });
    var held = shown.some(function(member) { return member.held.length > 0; });
    return { runs: !held && shown.length > 0, held: held, shown: shown.length };
}

function pauseReasons(own, flow) {
    var reasons = own.hidden.concat(own.held);
    if (flow && reasons.length === 0 && !flow.runs) reasons.push("flow-member-paused");
    return reasons;
}
