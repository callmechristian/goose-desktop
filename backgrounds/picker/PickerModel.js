.pragma library

// The wallpaper picker's state, without Qt: what each choice is called, a draft made
// from a saved wallpaper, the preview of a draft and the backgroundctl commands that
// apply it. validation/test_picker_model.cjs runs this file in node.
//
// A target is where a wallpaper applies: a regular workspace (1–999), the default
// (every workspace without its own) or a Flow group. Its draft holds every field the
// picker edits; plan() turns a draft into the CLI calls that make the saved wallpaper
// match it, with only the fields that differ.

var PRESETS = [
    {id: "plasma", label: "Plasma", caption: "Flowing patterns"},
    {id: "character-rain", label: "Character rain", caption: "Falling glyphs"},
    {id: "ember-drift", label: "Ember drift", caption: "Rising sparks"},
    {id: "starfield", label: "Starfield", caption: "Passing stars"},
    {id: "flow-field", label: "Flow field", caption: "Drifting currents"}
];
var MODELS = [
    {id: "torus", label: "Torus"}, {id: "sphere", label: "Sphere"},
    {id: "cube", label: "Cube"}, {id: "goose", label: "GoOSe"}
];
var STILLS = [
    {id: "ember", label: "GoOSe Ember", file: "goose-ember.svg"},
    {id: "aurora", label: "Aurora", file: "dark-aurora.svg"}
];
var PALETTES = [
    {id: "goose", label: "GoOSe"}, {id: "ember", label: "Ember"}, {id: "amber", label: "Amber"},
    {id: "aurora", label: "Aurora"}, {id: "cyan", label: "Cyan"}, {id: "mono", label: "Mono"}
];
var PATTERNS = [
    {id: "classic", label: "Classic"}, {id: "waves", label: "Waves"}, {id: "ripple", label: "Ripple"},
    {id: "spiral", label: "Spiral"}, {id: "vortex", label: "Vortex"}, {id: "interference", label: "Interference"},
    {id: "checkerboard", label: "Checkerboard"}, {id: "diamond", label: "Diamond"},
    {id: "kaleidoscope", label: "Kaleidoscope"}, {id: "matrix", label: "Matrix"}, {id: "metaballs", label: "Metaballs"},
    {id: "moire", label: "Moiré"}, {id: "pulse", label: "Pulse"}, {id: "tunnel", label: "Tunnel"}, {id: "warp", label: "Warp"}
];
var CHARSETS = [
    {id: "classic", label: "Classic"}, {id: "dense", label: "Dense"},
    {id: "minimal", label: "Minimal"}, {id: "dots", label: "Dots"}
];
var SPIN_AXES = [
    {id: "x", label: "X"}, {id: "y", label: "Y"}, {id: "z", label: "Z"}, {id: "xy", label: "X and Y"},
    {id: "xz", label: "X and Z"}, {id: "yz", label: "Y and Z"}, {id: "xyz", label: "All three"}
];
// Frame intervals the generated scenes and file overrides offer; anything else is "custom".
var FRAME_STOPS = [
    {ms: 84, label: "12 fps"}, {ms: 100, label: "10 fps"}, {ms: 200, label: "5 fps"}, {ms: 1000, label: "1 fps"},
    {ms: 10000, label: "Every 10 s"}, {ms: 30000, label: "Every 30 s"}, {ms: 60000, label: "Every minute"}
];
var GRID_MODES = [
    {id: "auto", label: "Auto"}, {id: "low", label: "Low"}, {id: "high", label: "High"}, {id: "custom", label: "Custom"}
];
var LEVELS = [{id: "off", label: "Off"}, {id: "subtle", label: "Subtle"}, {id: "playful", label: "Playful"}];
var INPUTS = [{id: "passive", label: "Pointer only"}, {id: "desktop", label: "Clicks and drags"}];
var CLICKS = [{id: "none", label: "None"}, {id: "ripple", label: "Ripple"}, {id: "burst", label: "Burst"}];
// Global animation policy (`desktop-background mode`).
var MODES = [
    {id: "visible", label: "While no window fills the screen", short: "Pauses when covered",
     detail: "Pauses behind maximized and fullscreen windows"},
    {id: "empty", label: "Only on an empty desktop", short: "Empty desktop only",
     detail: "Pauses as soon as a window opens on that workspace"},
    {id: "off", label: "Never", short: "Never", detail: "Every wallpaper holds a still frame"}
];
var GRADE_FIELDS = ["shadow", "midtone", "highlight", "exposure", "contrast", "saturation", "temperature", "glow"];
var INTERACTION_FIELDS = ["level", "input_mode", "cursor", "click", "drag", "radius", "strength", "decay_ms"];
var DEFAULT_RAMP = " .:-=+*#%@";

function clone(value) { return value === undefined ? undefined : JSON.parse(JSON.stringify(value)); }
function isObject(value) { return value !== null && typeof value === "object" && !Array.isArray(value); }
function ids(list) { return list.map(function(entry) { return entry.id; }); }
function has(list, id) { return ids(list).indexOf(id) >= 0; }
function num(value, fallback) {
    var n = Number(value);
    return value === undefined || value === null || value === "" || !isFinite(n) ? fallback : n;
}
function rounded(value, places) {
    var f = Math.pow(10, places === undefined ? 4 : places);
    return Math.round(Number(value) * f) / f;
}
// A number as the CLI reads it: no float noise ("0.30000000000000004" -> "0.3").
function fmt(value, places) { return String(rounded(value, places)); }
function label(list, id, fallback) {
    for (var i = 0; i < list.length; ++i) if (list[i].id === id) return list[i].label;
    return fallback === undefined ? String(id) : fallback;
}
function basename(path) { return String(path || "").split("/").pop(); }
function validHex(value) { return /^#[0-9A-Fa-f]{6}$/.test(String(value || "").trim()); }
function hexOr(value, fallback) { return validHex(value) ? String(value).trim().toUpperCase() : fallback; }
function validInterval(ms) { return Number.isInteger(ms) && ms >= 84 && ms <= 60000; }
function frameLabel(ms) {
    for (var i = 0; i < FRAME_STOPS.length; ++i) if (FRAME_STOPS[i].ms === ms) return FRAME_STOPS[i].label;
    return ms + " ms";
}

function defaultGrade() {
    return {shadow: "#000000", midtone: "#808080", highlight: "#FFFFFF", exposure: 0, contrast: 1,
            saturation: 1, temperature: 0, glow: 0};
}
function defaultInteraction() {
    return {level: "off", input_mode: "passive", cursor: "none", click: "none", drag: "none",
            radius: 120, strength: 0.5, decay_ms: 600};
}
// Custom grid sizes persist in the draft while another mode is chosen, as the old fields did.
function defaultGrid() { return {mode: "auto", cols: 120, rows: 40}; }
function defaultPresetOptions() {
    return {palette: "goose", motion_rate: 1, density: 0.5, font_px: 20, seed: "42", grid: defaultGrid(),
            legacyGrid: false, pattern: "classic", scale: 1, complexity: 3, distortion: 0.5, contrast: 1,
            charset: "classic"};
}
function defaultModelOptions() {
    return {palette: "goose", font_px: 20, grid: defaultGrid(), legacyGrid: false, yaw_deg: 0, tilt_deg: 16,
            roll_deg: 0, spin_axis: "y", spin_deg_s: 12, zoom: 1, light_x: -0.38, light_y: 0.55, light_z: 0.74,
            ramp: DEFAULT_RAMP};
}

function gridFrom(value) {
    var grid = defaultGrid();
    if (isObject(value) && has(GRID_MODES, value.mode)) {
        grid.mode = value.mode;
        if (value.mode === "custom") {
            grid.cols = Math.round(num(value.cols, 120));
            grid.rows = Math.round(num(value.rows, 40));
        }
    }
    return grid;
}
function gradeFrom(value) {
    var grade = defaultGrade(), source = isObject(value) ? value : {};
    ["shadow", "midtone", "highlight"].forEach(function(field) {
        if (typeof source[field] === "string") grade[field] = source[field].toUpperCase();
    });
    ["exposure", "contrast", "saturation", "temperature", "glow"].forEach(function(field) {
        grade[field] = num(source[field], grade[field]);
    });
    return grade;
}
function interactionFrom(value) {
    var interaction = defaultInteraction(), source = isObject(value) ? value : {};
    ["level", "input_mode", "cursor", "click", "drag"].forEach(function(field) {
        if (typeof source[field] === "string") interaction[field] = source[field];
    });
    ["radius", "strength", "decay_ms"].forEach(function(field) {
        interaction[field] = num(source[field], interaction[field]);
    });
    return interaction;
}
function presetOptionsFrom(value) {
    var options = defaultPresetOptions(), source = isObject(value) ? value : {};
    if (has(PALETTES, source.palette)) options.palette = source.palette;
    options.motion_rate = num(source.motion_rate, num(source.speed, 1));
    options.density = num(source.density, 0.5);
    options.font_px = Math.round(num(source.font_px, 20));
    options.seed = String(source.seed === undefined ? 42 : source.seed);
    // Migrated v2 scenes keep their glyph sizing until the grid or the font changes.
    options.legacyGrid = source.grid === undefined;
    options.grid = gridFrom(source.grid);
    if (has(PATTERNS, source.pattern)) options.pattern = source.pattern;
    options.scale = num(source.scale, 1);
    options.complexity = Math.round(num(source.complexity, 3));
    options.distortion = num(source.distortion, 0.5);
    options.contrast = num(source.contrast, 1);
    if (has(CHARSETS, source.charset)) options.charset = source.charset;
    return options;
}
function modelOptionsFrom(value) {
    var options = defaultModelOptions(), source = isObject(value) ? value : {};
    if (has(PALETTES, source.palette)) options.palette = source.palette;
    options.font_px = Math.round(num(source.font_px, 20));
    options.legacyGrid = source.grid === undefined;
    options.grid = gridFrom(source.grid);
    ["yaw_deg", "tilt_deg", "roll_deg", "spin_deg_s", "zoom", "light_x", "light_y", "light_z"].forEach(function(field) {
        options[field] = num(source[field], options[field]);
    });
    if (has(SPIN_AXES, source.spin_axis)) options.spin_axis = source.spin_axis;
    if (typeof source.ramp === "string") options.ramp = source.ramp;
    return options;
}

// Which kind of wallpaper a saved descriptor is. A still built in to GoOSe is the
// `preset ember|aurora` poster; any other poster is an imported image.
function stillOf(wall) {
    var file = basename(wall && wall.poster);
    for (var i = 0; i < STILLS.length; ++i) if (STILLS[i].file === file) return STILLS[i].id;
    if (wall && wall.name === "Aurora") return "aurora";
    if (wall && wall.name === "GoOSe Ember") return "ember";
    return "";
}
function sourceOf(wall) {
    var animation = wall && isObject(wall.animation) ? wall.animation : {kind: "none"};
    if (animation.kind === "ascii-preset") return "preset";
    if (animation.kind === "ascii-3d") return "model";
    if (animation.kind === "ascii-file") return "loop";
    if (animation.kind === "gif") return "gif";
    return stillOf(wall) ? "still" : "image";
}
function isAscii(source) { return source === "preset" || source === "model" || source === "loop"; }
// Whether a saved wallpaper moves on the desktop at all (BackgroundPolicy.isAnimated): scenes,
// loops and GIFs; a 3D object that spins or answers the pointer; a picture with click effects.
function animates(wall) {
    if (!isObject(wall)) return false;
    var animation = isObject(wall.animation) ? wall.animation : {kind: "none"};
    var interaction = isObject(wall.interaction) ? wall.interaction : defaultInteraction();
    var effects = interaction.level !== "off";
    if (animation.kind === "none" || !animation.kind)
        return effects && interaction.input_mode === "desktop"
            && (interaction.click === "ripple" || interaction.click === "burst");
    if (animation.kind !== "ascii-3d") return true;
    return Number(animation.options && animation.options.spin_deg_s || 0) !== 0
        || effects && (interaction.cursor !== "none" || interaction.click !== "none" || interaction.drag !== "none");
}

function emptyDraft() {
    return {source: "still", preset: "plasma", options: defaultPresetOptions(), interval: 100,
            model: {kind: "builtin", id: "torus"}, modelOptions: defaultModelOptions(), still: "ember",
            path: "", file: "", mediaInterval: null, name: "", grade: defaultGrade(),
            interaction: defaultInteraction()};
}

// Everything the picker edits, from a saved wallpaper descriptor.
function draftFrom(wall) {
    var draft = emptyDraft();
    if (!isObject(wall)) return draft;
    var animation = isObject(wall.animation) ? wall.animation : {kind: "none"};
    draft.source = sourceOf(wall);
    draft.name = typeof wall.name === "string" ? wall.name : "";
    draft.grade = gradeFrom(wall.grade);
    draft.interaction = interactionFrom(wall.interaction);
    if (draft.source === "preset") {
        draft.preset = has(PRESETS, animation.id) ? animation.id : "plasma";
        draft.options = presetOptionsFrom(animation.options);
        draft.interval = Math.round(num(animation.frame_interval_ms, 100));
    } else if (draft.source === "model") {
        var model = isObject(animation.model) ? animation.model : {kind: "builtin", id: "torus"};
        draft.model = model.kind === "prepared" ? {kind: "prepared", path: String(model.path || "")}
                                                : {kind: "builtin", id: has(MODELS, model.id) ? model.id : "torus"};
        draft.modelOptions = modelOptionsFrom(animation.options);
        draft.interval = Math.round(num(animation.frame_interval_ms, 100));
    } else if (draft.source === "loop" || draft.source === "gif") {
        draft.path = String(animation.path || "");
        draft.mediaInterval = animation.frame_interval_ms === undefined ? null : Math.round(num(animation.frame_interval_ms, 100));
    } else if (draft.source === "image") {
        draft.path = String(wall.poster || "");
    } else {
        draft.still = stillOf(wall) || "ember";
    }
    return draft;
}

// A different source starts from its defaults with a neutral grade and no
// interaction (the CLI resets them the same way); the saved source keeps all of it.
function chooseSource(draft, saved, choice) {
    var savedDraft = draftFrom(saved);
    var next = emptyDraft();
    next.source = choice.source;
    if (choice.source === "preset") next.preset = choice.preset;
    if (choice.source === "model") next.model = {kind: "builtin", id: choice.model || "torus"};
    if (choice.source === "still") next.still = choice.still || "ember";
    if (choice.file) next.file = choice.file;
    if (!choice.file && sourceKey(next) === sourceKey(savedDraft)) return savedDraft;
    if (!choice.file && (choice.source === "image" || choice.source === "gif" || choice.source === "loop")
            && savedDraft.source === choice.source) return savedDraft;
    return next;
}

// Another built-in 3D object: the object's controls stay, its grade and interaction start
// over (backgroundctl resets them for a new object); the saved object comes back whole.
function chooseModel(draft, saved, id) {
    var savedDraft = draftFrom(saved);
    if (savedDraft.source === "model" && savedDraft.model.kind === "builtin" && savedDraft.model.id === id)
        return savedDraft;
    var next = clone(draft);
    next.source = "model";
    next.model = {kind: "builtin", id: id};
    next.file = "";
    next.grade = defaultGrade();
    next.interaction = defaultInteraction();
    return next;
}

// The gallery: every kind of wallpaper, grouped. A card's draft is its defaults.
function galleryCards() {
    var cards = PRESETS.map(function(preset) {
        return {section: "animated", key: "preset:" + preset.id, title: preset.label, caption: preset.caption,
                choice: {source: "preset", preset: preset.id}, file: ""};
    });
    cards.push({section: "animated", key: "model", title: "3D object", caption: "A turning shape",
                choice: {source: "model", model: "torus"}, file: ""});
    STILLS.forEach(function(still) {
        cards.push({section: "stills", key: "still:" + still.id, title: still.label, caption: "Still",
                    choice: {source: "still", still: still.id}, file: ""});
    });
    cards.push({section: "files", key: "image", title: "Image", caption: "PNG, JPEG or WebP", choice: {source: "image"},
                file: "image", icon: "image"},
               {section: "files", key: "gif", title: "GIF", caption: "An animated GIF", choice: {source: "gif"},
                file: "gif", icon: "film"},
               {section: "files", key: "loop", title: "ASCII loop", caption: "An .asciiwall file", choice: {source: "loop"},
                file: "loop", icon: "file-code"});
    return cards;
}
function cardKey(draft) {
    return draft.source === "preset" ? "preset:" + draft.preset : draft.source === "still" ? "still:" + draft.still
         : draft.source;
}
function choiceDraft(choice) { return chooseSource(emptyDraft(), null, choice); }

// The identity of a draft's scene, independent of its editable controls (backgroundctl's
// _source_identity): changing it resets the saved grade and interaction.
function sourceKey(draft) {
    if (draft.source === "preset") return "preset:" + draft.preset;
    if (draft.source === "model")
        return draft.file ? "model-file:" + draft.file
                          : "model:" + draft.model.kind + ":" + (draft.model.kind === "prepared" ? draft.model.path : draft.model.id);
    if (draft.source === "still") return "still:" + draft.still;
    return draft.source + ":" + (draft.file || draft.path);
}
function needsFile(draft) {
    return (draft.source === "image" || draft.source === "gif" || draft.source === "loop") && !(draft.file || draft.path);
}

function gridArgument(grid) {
    return grid.mode === "custom" ? Math.round(grid.cols) + "x" + Math.round(grid.rows) : grid.mode;
}
function gridValue(options) {
    return options.legacyGrid ? undefined
        : options.grid.mode === "custom" ? {mode: "custom", cols: Math.round(options.grid.cols), rows: Math.round(options.grid.rows)}
        : {mode: options.grid.mode};
}
function seedNumber(text) { return /^[0-9]+$/.test(String(text)) && Number(text) <= 4294967295 ? Number(text) : 42; }

// ---- Preview: what AsciiScene / the raster preview show for a draft.

function previewAnimation(draft) {
    if (draft.source === "preset") {
        var o = draft.options;
        return {kind: "ascii-preset", id: draft.preset, frame_interval_ms: draft.interval, options: {
            palette: o.palette, motion_rate: o.motion_rate, density: o.density, font_px: o.font_px,
            seed: seedNumber(o.seed), grid: gridValue(o), pattern: o.pattern, scale: o.scale,
            complexity: o.complexity, distortion: o.distortion, contrast: o.contrast, charset: o.charset}};
    }
    if (draft.source === "model") {
        if (draft.file) return {kind: "none"};      // an import is prepared on Apply
        var m = draft.modelOptions;
        return {kind: "ascii-3d", model: clone(draft.model), frame_interval_ms: draft.interval, options: {
            palette: m.palette, font_px: m.font_px, grid: gridValue(m), yaw_deg: m.yaw_deg, tilt_deg: m.tilt_deg,
            roll_deg: m.roll_deg, spin_axis: m.spin_axis, spin_deg_s: m.spin_deg_s, zoom: m.zoom,
            light_x: m.light_x, light_y: m.light_y, light_z: m.light_z, ramp: m.ramp}};
    }
    if (draft.source === "loop" && (draft.file || draft.path)) {
        var loop = {kind: "ascii-file", path: draft.file || draft.path};
        if (draft.mediaInterval !== null) loop.frame_interval_ms = draft.mediaInterval;
        return loop;
    }
    return {kind: "none"};
}
function previewGrade(draft) {
    var g = draft.grade;
    return {shadow: hexOr(g.shadow, "#000000"), midtone: hexOr(g.midtone, "#808080"),
            highlight: hexOr(g.highlight, "#FFFFFF"), exposure: g.exposure, contrast: g.contrast,
            saturation: g.saturation, temperature: g.temperature, glow: isAscii(draft.source) ? g.glow : 0};
}
// Whether a grade changes a raster at all (the shader layer is skipped when it doesn't).
function gradeActive(grade) {
    var g = isObject(grade) ? grade : {}, neutral = defaultGrade();
    return hexOr(g.shadow, neutral.shadow) !== neutral.shadow || hexOr(g.midtone, neutral.midtone) !== neutral.midtone
        || hexOr(g.highlight, neutral.highlight) !== neutral.highlight
        || ["exposure", "contrast", "saturation", "temperature"].some(function(field) {
            return num(g[field], neutral[field]) !== neutral[field];
        });
}
function cursorOptions(source) {
    var list = [{id: "none", label: "None"}, {id: "attract", label: "Attract"}, {id: "repel", label: "Repel"}];
    if (source === "model") list.push({id: "tilt", label: "Tilt the object"}, {id: "light", label: "Move the light"});
    list.push({id: "trail", label: "Trail"});
    return list;
}
function dragOptions(source) {
    var list = [{id: "none", label: "None"}, {id: "trail", label: "Trail"}];
    if (source === "model") list.push({id: "spin", label: "Spin the object"});
    return list;
}
// The interaction a draft actually saves: effects its source or input can't use are off.
function effectiveInteraction(draft) {
    var i = draft.interaction, on = i.level !== "off", ascii = isAscii(draft.source);
    var input = on ? i.input_mode : "passive";
    return {level: i.level, input_mode: input,
            cursor: on && ascii && has(cursorOptions(draft.source), i.cursor) ? i.cursor : "none",
            click: on && input === "desktop" ? i.click : "none",
            drag: on && input === "desktop" && ascii && has(dragOptions(draft.source), i.drag) ? i.drag : "none",
            radius: i.radius, strength: i.strength, decay_ms: Math.round(i.decay_ms)};
}
function hasEffect(interaction) {
    return interaction.cursor !== "none" || interaction.click !== "none" || interaction.drag !== "none";
}

// ---- Editing

// A copy of the draft with one dotted path set ("options.palette", "grade.exposure").
function withValue(draft, path, value) {
    var next = clone(draft), parts = path.split("."), node = next;
    for (var i = 0; i < parts.length - 1; ++i) node = node[parts[i]];
    node[parts[parts.length - 1]] = value;
    // A glyph size or grid edit ends a migrated scene's legacy sizing (backgroundctl does the same).
    if (/^(options|modelOptions)\.(font_px|grid\.)/.test(path)) next[parts[0]].legacyGrid = false;
    return next;
}

// ---- Validation: field -> message. Apply stays off while any is set.

function problems(draft) {
    var found = {};
    function checkGrid(options, maximum) {
        if (options.legacyGrid || options.grid.mode !== "custom") return;
        var cols = options.grid.cols, rows = options.grid.rows;
        if (!(cols >= 16 && cols <= 340 && rows >= 8 && rows <= 130 && cols * rows <= maximum))
            found.grid = "Use 16–340 columns and 8–130 rows, at most " + maximum + " cells in all.";
    }
    if (draft.source === "preset") {
        if (!/^[0-9]+$/.test(String(draft.options.seed)) || Number(draft.options.seed) > 4294967295)
            found.seed = "Use a whole number from 0 to 4294967295.";
        checkGrid(draft.options, draft.preset === "plasma" || draft.preset === "flow-field" ? 12000 : 20000);
        if (!validInterval(draft.interval)) found.interval = "Use 84–60000 ms.";
    } else if (draft.source === "model") {
        var m = draft.modelOptions;
        if (m.ramp.length < 2 || m.ramp.length > 16 || !/^[\x20-\x7e]+$/.test(m.ramp))
            found.ramp = "Use 2–16 printable ASCII characters, darkest first.";
        if (Math.hypot(m.light_x, m.light_y, m.light_z) < 0.001)
            found.light = "The light needs a direction: move one of its sliders off zero.";
        checkGrid(m, 12000);
        if (!validInterval(draft.interval)) found.interval = "Use 84–60000 ms.";
    } else if ((draft.source === "gif" || draft.source === "loop") && draft.mediaInterval !== null
               && !validInterval(draft.mediaInterval)) {
        found.mediaInterval = "Use 84–60000 ms.";
    }
    if (needsFile(draft)) found.file = "Choose a file first.";
    ["shadow", "midtone", "highlight"].forEach(function(field) {
        if (!validHex(draft.grade[field])) found[field] = "Use a six-digit hex color, such as #D98B5F.";
    });
    return found;
}

// ---- Commands

function targetArgs(target) {
    if (target.kind === "default") return ["--default"];
    if (target.kind === "flow") return ["--flow", String(target.id)];
    return ["--workspace", String(target.id)];
}

// FIELD VALUE pairs for `ascii-options`: every field when `base` is null (a new scene),
// otherwise only those that differ from it.
function presetPairs(draft, base) {
    var o = draft.options, b = base ? base.options : null, pairs = [];
    function add(field, value, baseValue) { if (!b || value !== baseValue) pairs.push(field, value); }
    add("palette", o.palette, b && b.palette);
    add("frame_interval_ms", String(draft.interval), base && String(base.interval));
    if (!o.legacyGrid && (!b || b.legacyGrid || gridArgument(o.grid) !== gridArgument(b.grid)))
        pairs.push("resolution", gridArgument(o.grid));
    add("motion_rate", fmt(o.motion_rate), b && fmt(b.motion_rate));
    add("density", fmt(o.density), b && fmt(b.density));
    add("font_px", String(o.font_px), b && String(b.font_px));
    add("seed", String(Number(o.seed)), b && String(Number(b.seed)));
    if (draft.preset === "plasma") {
        add("pattern", o.pattern, b && b.pattern);
        add("charset", o.charset, b && b.charset);
        add("scale", fmt(o.scale), b && fmt(b.scale));
        add("complexity", String(o.complexity), b && String(b.complexity));
        add("distortion", fmt(o.distortion), b && fmt(b.distortion));
        add("contrast", fmt(o.contrast), b && fmt(b.contrast));
    }
    return pairs;
}
function modelPairs(draft, base) {
    var m = draft.modelOptions, b = base ? base.modelOptions : null, pairs = [];
    function add(field, value, baseValue) { if (!b || value !== baseValue) pairs.push(field, value); }
    add("palette", m.palette, b && b.palette);
    add("font_px", String(m.font_px), b && String(b.font_px));
    if (!m.legacyGrid && (!b || b.legacyGrid || gridArgument(m.grid) !== gridArgument(b.grid)))
        pairs.push("resolution", gridArgument(m.grid));
    add("frame_interval_ms", String(draft.interval), base && String(base.interval));
    ["yaw_deg", "tilt_deg", "roll_deg", "spin_deg_s", "zoom", "light_x", "light_y", "light_z"].forEach(function(field) {
        add(field, fmt(m[field]), b && fmt(b[field]));
    });
    add("spin_axis", m.spin_axis, b && b.spin_axis);
    add("ramp", m.ramp, b && b.ramp);
    return pairs;
}
function gradeValue(grade, field) {
    return field === "shadow" || field === "midtone" || field === "highlight"
        ? String(grade[field]).trim().toUpperCase() : fmt(grade[field]);
}
function interactionValue(interaction, field) {
    return field === "radius" || field === "strength" ? fmt(interaction[field])
         : field === "decay_ms" ? String(Math.round(interaction[field])) : String(interaction[field]);
}

// The CLI calls (without the leading target) that turn `wall` into `draft`, or null
// when they can't: an imported 3D model can only come from its own file again.
function commandsFor(wall, draft) {
    var base = draftFrom(wall), commands = [];
    var changed = !isObject(wall) || sourceKey(draft) !== sourceKey(base);
    var ascii = isAscii(draft.source);
    if (draft.source === "preset") {
        var pairs = presetPairs(draft, changed ? null : base);
        if (changed) commands.push(["ascii-options", "--preset", draft.preset].concat(pairs));
        else if (pairs.length) commands.push(["ascii-options"].concat(pairs));
    } else if (draft.source === "model") {
        if (draft.file) {
            commands.push(["ascii", "model", draft.file]);
            commands.push(["model-options"].concat(modelPairs(draft, null)));
        } else if (changed && draft.model.kind === "builtin") {
            commands.push(["model-options", "--builtin", draft.model.id].concat(modelPairs(draft, null)));
        } else if (changed) {
            return null;
        } else {
            var modelChanges = modelPairs(draft, base);
            if (modelChanges.length) commands.push(["model-options"].concat(modelChanges));
        }
    } else if (draft.source === "still") {
        if (changed) commands.push(["preset", draft.still]);
    } else if (draft.file || changed) {
        // A Flow member that gets its own copy of the group's file re-imports the prepared one.
        var path = draft.file || draft.path;
        commands.push(draft.source === "loop" ? ["ascii", "file", path] : ["import", path]);
    }
    if (draft.source === "gif" || draft.source === "loop") {
        var before = changed ? null : base.mediaInterval;
        if (draft.mediaInterval !== before)
            commands.push(["interval", draft.mediaInterval === null ? "source" : String(draft.mediaInterval)]);
    }
    var grade = changed ? defaultGrade() : base.grade;
    GRADE_FIELDS.forEach(function(field) {
        if (field === "glow" && !ascii) return;
        var value = gradeValue(draft.grade, field);
        if (value !== gradeValue(grade, field)) commands.push(["grade", field, value]);
    });
    var wanted = effectiveInteraction(draft);
    var current = changed ? effectiveInteraction({source: draft.source, interaction: defaultInteraction()})
                          : effectiveInteraction({source: draft.source, interaction: base.interaction});
    INTERACTION_FIELDS.forEach(function(field) {
        var value = interactionValue(wanted, field);
        if (value !== interactionValue(current, field)) commands.push(["interaction", field, value]);
    });
    return commands;
}

// The one call that takes a Flow member out of its group when its draft already is the
// wallpaper it falls back to. Without a wallpaper of its own it shows the default again:
// `workspace reset N` (that verb takes no --workspace target). With one, a write that changes
// nothing does it: backgroundctl moves a workspace it edits out of its group, and its own
// wallpaper shows again.
function leaveGroupCommand(target, base) {
    if (!target.own) return ["workspace", "reset", String(target.id)];
    var exposure = isObject(base) && isObject(base.grade) ? num(base.grade.exposure, 0) : 0;
    return ["--workspace", String(target.id), "grade", "exposure", String(exposure)];
}

// What Apply does for a target. `shown` is the wallpaper the target shows now (a Flow
// member shows its group's); `base` is the one backgroundctl edits (a workspace without
// its own wallpaper starts from a copy of the default, and leaves its Flow group).
function plan(target, shown, base, draft) {
    var found = problems(draft);
    var changes = commandsFor(shown, draft) || [];
    var dirty = changes.length > 0;
    var list = dirty ? commandsFor(base, draft) : [];
    if (list === null) {
        found.source = "An imported model can't move to one workspace. Import its file again here, or edit the group.";
        list = [];
    }
    var args = targetArgs(target);
    var commands = list.map(function(command) { return args.concat(command); });
    // A Flow member whose draft is what it shows without the group (the default, or its own
    // hidden wallpaper) differs from what it shows but from nothing it saves: leaving is the change.
    if (dirty && commands.length === 0 && !found.source && target.kind === "workspace" && target.flowId)
        commands = [leaveGroupCommand(target, base)];
    return {dirty: dirty, commands: commands, problems: found, valid: Object.keys(found).length === 0};
}

// ---- Words

function wallLabel(wall) {
    if (!isObject(wall)) return "";
    var source = sourceOf(wall), animation = wall.animation || {};
    if (source === "preset") return label(PRESETS, animation.id, wall.name);
    if (source === "model" && animation.model && animation.model.kind === "builtin")
        return label(MODELS, animation.model.id, wall.name);
    if (source === "still") return label(STILLS, stillOf(wall), wall.name);
    return wall.name || basename(source === "image" ? wall.poster : animation.path);
}
function draftLabel(draft) {
    if (draft.source === "preset") return label(PRESETS, draft.preset);
    if (draft.source === "model") return draft.file ? basename(draft.file)
        : draft.model.kind === "builtin" ? label(MODELS, draft.model.id) : draft.name || "Imported model";
    if (draft.source === "still") return label(STILLS, draft.still);
    return draft.file ? basename(draft.file) : draft.name || basename(draft.path);
}
function kindLabel(source) {
    return ({preset: "Animated scene", model: "3D object", loop: "ASCII loop", gif: "GIF", image: "Image",
             still: "Still"})[source] || "";
}
function monitorLabel(monitor) {
    if (!monitor) return "";
    if (/^eDP/.test(monitor.name)) return "the laptop screen";
    return monitor.model || monitor.name;
}
// A title for a monitor ("Laptop screen", "DELL S2817Q").
function monitorTitle(monitor) { return sentence(monitorLabel(monitor).replace(/^the /, "")); }
function sentence(text) { text = String(text || ""); return text.charAt(0).toUpperCase() + text.slice(1); }
function countWords(list) {
    if (list.length < 2) return list.join("");
    return list.slice(0, -1).join(", ") + " and " + list[list.length - 1];
}
// "Workspaces 3 and 4": a Flow group by its members (Settings names it the same way).
function flowTitle(members) {
    return (members.length === 1 ? "Workspace " : "Workspaces ") + countWords(members.map(String));
}
// What the rest of a member's Flow group does once it leaves, mid-sentence: "workspace 4 goes
// back to the default, GoOSe Ember" when the group ends (backgroundctl removes a group left
// with one workspace), else "workspaces 4 and 5 keep sharing it". "" outside a group.
function partnersAfter(target) {
    var partners = target && target.flowId ? target.partners || [] : [];
    if (!partners.length) return "";
    if (target.endsGroup) {
        return countWords(partners.map(function(partner) {
            return "workspace " + partner.id + " goes back to "
                + (partner.own ? "its own wallpaper, " : "the default, ") + partner.label;
        }));
    }
    return (partners.length === 1 ? "workspace " : "workspaces ")
        + countWords(partners.map(function(partner) { return String(partner.id); }))
        + (partners.length === 1 ? " keeps sharing it" : " keep sharing it");
}

// ---- Hyprland

// A workspace's ID from Quickshell's Hyprland model. Quickshell gives a workspace it first
// meets by name the placeholder ID -1 until its next workspaces reply, so Hyprland's own
// reply (lastIpcObject) wins meanwhile when it names the same workspace, and a numeric name
// is the last resort (as BackgroundPolicy.workspaceRef). 0 when unknown.
function workspaceId(native, ipc) {
    if (native && typeof native.id === "number" && native.id !== -1) return native.id;
    var name = String(native && native.name || ipc && ipc.name || "");
    if (ipc && typeof ipc.id === "number" && ipc.id !== -1 && (!native || String(ipc.name || "") === name))
        return ipc.id;
    return /^[1-9][0-9]{0,2}$/.test(name) ? Number(name) : 0;
}
// A regular workspace: 1–999, not a special one nor a temporary show-desktop one.
function regularWorkspace(id, name) {
    return id >= 1 && id <= 999 && !String(name || "").startsWith("mouse-free-");
}

// ---- Targets: every workspace the picker lists, the default and each Flow group.
//   config: `desktop-background status --json`; workspaces: [{id, name, monitor}] from Hyprland;
//   monitors: [{name, model, width, height, workspace, focused}]; extra: workspace ids added here.

// A monitor as targets keep it: where and how big, not whether it has focus (so focus changes
// leave the target list as it is).
function screenOf(monitor) {
    return monitor ? {name: monitor.name, model: monitor.model || "", x: monitor.x || 0, y: monitor.y || 0,
                      width: monitor.width, height: monitor.height} : null;
}
function workspaceTarget(config, id, workspaces, monitors) {
    var key = String(id), flowId = "";
    Object.keys(config.flows || {}).forEach(function(name) {
        if (!flowId && config.flows[name].workspace_ids.indexOf(id) >= 0) flowId = name;
    });
    var own = config.workspaces && config.workspaces[key] ? config.workspaces[key] : null;
    var shown = flowId ? config.flows[flowId].wallpaper : own || config.default;
    var shownOn = monitors.filter(function(monitor) { return monitor.workspace === id; })[0] || null;
    var known = workspaces.filter(function(workspace) { return workspace.id === id; })[0] || null;
    var lastOn = shownOn || (known ? monitors.filter(function(monitor) { return monitor.name === known.monitor; })[0] || null : null);
    var where = shownOn ? "Shown on " + monitorLabel(shownOn) : "";
    var subtitle = wallLabel(shown) + (flowId ? " · " + flowId : own ? "" : " · default");
    // The rest of its Flow group, and what each shows without the group.
    var partners = flowId ? config.flows[flowId].workspace_ids.filter(function(other) { return other !== id; })
        .map(function(other) {
            var theirs = config.workspaces && config.workspaces[String(other)] || null;
            return {id: other, own: !!theirs, label: wallLabel(theirs || config.default)};
        }) : [];
    return {key: "workspace:" + id, kind: "workspace", id: id, title: "Workspace " + id, subtitle: subtitle,
            shown: shown, base: own || config.default, own: !!own, flowId: flowId, monitor: screenOf(lastOn),
            visibleOn: screenOf(shownOn), where: where, paused: (config.paused_workspaces || []).indexOf(id) >= 0,
            partners: partners, endsGroup: !!flowId && partners.length < 2, defaultLabel: wallLabel(config.default)};
}
function buildTargets(config, workspaces, monitors, focused, extra) {
    if (!isObject(config)) return {workspaces: [], shared: []};
    workspaces = workspaces || [];
    monitors = monitors || [];
    var seen = {};
    function add(id) {
        id = Number(id);
        if (Number.isInteger(id) && id >= 1 && id <= 999) seen[id] = true;
    }
    add(1);
    workspaces.forEach(function(workspace) { add(workspace.id); });
    monitors.forEach(function(monitor) { add(monitor.workspace); });
    Object.keys(config.workspaces || {}).forEach(add);
    Object.keys(config.flows || {}).forEach(function(name) { config.flows[name].workspace_ids.forEach(add); });
    add(focused);
    (extra || []).forEach(add);
    var list = Object.keys(seen).map(Number).sort(function(a, b) { return a - b; }).map(function(id) {
        return workspaceTarget(config, id, workspaces, monitors);
    });
    var shared = [{key: "default", kind: "default", id: "", title: "Other workspaces",
                   subtitle: wallLabel(config.default), shown: config.default, base: config.default, own: true,
                   flowId: "", monitor: null, visibleOn: null, where: "", paused: false}];
    // A Flow group is named by its workspaces, as Settings names it; its ID follows its wallpaper.
    Object.keys(config.flows || {}).sort().forEach(function(name) {
        var flow = config.flows[name];
        var members = flow.workspace_ids.slice();
        var screens = members.map(function(id) {
            var slot = flow.output_slots[String(id)] || {};
            return monitors.filter(function(monitor) { return monitor.name === slot.connector; })[0] || null;
        });
        shared.push({key: "flow:" + name, kind: "flow", id: name, title: flowTitle(members),
                     subtitle: wallLabel(flow.wallpaper) + " · " + name,
                     shown: flow.wallpaper, base: flow.wallpaper, own: true, flowId: name, members: members,
                     monitor: screenOf(screens.filter(function(monitor) { return !!monitor; })[0] || null),
                     visibleOn: null, where: "", paused: false,
                     slots: members.map(function(id, index) {
                         var slot = flow.output_slots[String(id)] || {};
                         return {workspace: id, connector: slot.connector || "", monitor: screenOf(screens[index])};
                     })});
    });
    return {workspaces: list, shared: shared};
}
// The screen a target's preview draws: its workspace's monitor (the focused one when it is
// on none), or for a Flow group the rectangle around its members' monitors.
function canvasFor(target, monitors) {
    monitors = monitors || [];
    var fallback = {width: 1920, height: 1080};
    if (target && target.kind === "flow") {
        var rects = (target.slots || []).map(function(slot) { return slot.monitor; })
            .filter(function(monitor) { return !!monitor && monitor.width > 0 && monitor.height > 0; });
        if (rects.length) {
            var left = Math.min.apply(null, rects.map(function(r) { return r.x || 0; }));
            var top = Math.min.apply(null, rects.map(function(r) { return r.y || 0; }));
            var right = Math.max.apply(null, rects.map(function(r) { return (r.x || 0) + r.width; }));
            var bottom = Math.max.apply(null, rects.map(function(r) { return (r.y || 0) + r.height; }));
            return {width: right - left, height: bottom - top};
        }
    }
    var monitor = target && target.monitor ? target.monitor
        : monitors.filter(function(m) { return m.focused; })[0] || monitors[0];
    return monitor && monitor.width > 0 && monitor.height > 0 ? {width: monitor.width, height: monitor.height} : fallback;
}
function findTarget(targets, key) {
    var all = targets.workspaces.concat(targets.shared);
    for (var i = 0; i < all.length; ++i) if (all[i].key === key) return all[i];
    return null;
}
