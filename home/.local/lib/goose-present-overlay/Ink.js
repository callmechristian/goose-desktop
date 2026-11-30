.pragma library

// The presenting overlay's logic (goose-present-overlay): its tools, colours and sizes, the commands that
// change them, the drawing (strokes and undo), stroke geometry and hit-testing, the laser's trail, the screen
// it draws on and what it reports. Plain JS on plain values, checked by tests/qml/tst_present_overlay.qml.

// Tools in toolbar order. A pointer tool lets clicks and scrolling through to the slides (it follows the
// compositor's pointer feed); the others take the pointer to draw.
var TOOLS = [
    {id: "pen", glyph: "pen-line", key: "P", label: "Pen", pointer: false},
    {id: "highlighter", glyph: "highlighter", key: "H", label: "Highlighter", pointer: false},
    {id: "arrow", glyph: "move-up-right", key: "A", label: "Arrow", pointer: false},
    {id: "rect", glyph: "square", key: "R", label: "Rectangle", pointer: false},
    {id: "laser", glyph: "circle-dot", key: "L", label: "Laser pointer", pointer: true},
    {id: "spotlight", glyph: "flashlight", key: "S", label: "Spotlight", pointer: true},
    {id: "eraser", glyph: "eraser", key: "E", label: "Eraser", pointer: false}
];
// Ink colours, by key 1-4. The overlay resolves them through the kit (Theme.ink).
var COLORS = [
    {id: "ember", key: "1", label: "Ember"},
    {id: "red", key: "2", label: "Red"},
    {id: "yellow", key: "3", label: "Yellow"},
    {id: "white", key: "4", label: "White"}
];
// Sizes in px at 100% interface size (the overlay scales them with GooseMetrics.px): line widths for the pen,
// arrows and rectangles, highlighter widths and the spotlight's radius. A tool's size is an index into its row.
var SIZES = {
    line: [3, 5, 8, 12],
    highlighter: [12, 18, 26, 36],
    spotlight: [110, 150, 200, 260, 330]
};
var HIGHLIGHTER_OPACITY = 0.35;
var ERASER_RADIUS = 14;          // px at 100%
var STEP = 2;                    // a pen point is kept once the pointer moved this far (px)
var MIN_SHAPE = 6;               // a shorter arrow, or a smaller rectangle, is a slip and is dropped (px)
var HISTORY = 100;               // undo steps kept
var TRAIL_MS = 320;              // the laser's trail fades over this long
var TRAIL_POINTS = 32;
var POINTER_EVENT = "goose-ink-pointer:";
var PRESENT_MAX = 8192;          // the presentation status file is refused past this many characters
var SHORTCUTS = ["pen", "highlighter", "arrow", "rect", "laser", "spotlight", "eraser", "undo", "clear", "off",
                 "ember", "red", "yellow", "white", "bigger", "smaller"];

function find(list, id) {
    for (var i = 0; i < list.length; ++i)
        if (list[i].id === id)
            return list[i];
    return null;
}
function tool(id) { return find(TOOLS, id); }
function color(id) { return find(COLORS, id); }
// The light inks get a faint dark halo, so they still read on a light slide; ember and red need none.
function needsHalo(colorId) { return colorId === "yellow" || colorId === "white"; }
function isTool(id) { return tool(id) !== null; }
function isColor(id) { return color(id) !== null; }
function pointerTool(id) { var t = tool(id); return t !== null && t.pointer; }
function drawTool(id) { var t = tool(id); return t !== null && !t.pointer; }
// A tool drawing can start with: not the eraser (a new drawing is empty) nor the spotlight (it has a switch of its
// own: spotlight on|off|toggle, the present menu, the palette).
function startTool(id) { return isTool(id) && id !== "eraser" && id !== "spotlight"; }

// The size row a tool uses ("" for the laser and the eraser, which have none).
function sizeFamily(toolId) {
    if (toolId === "pen" || toolId === "arrow" || toolId === "rect")
        return "line";
    if (toolId === "highlighter" || toolId === "spotlight")
        return toolId;
    return "";
}
function sizeValue(sizes, family) {
    var row = SIZES[family];
    if (!row)
        return 0;
    var index = sizes && typeof sizes[family] === "number" ? sizes[family] : defaultSizes()[family];
    return row[Math.max(0, Math.min(row.length - 1, Math.round(index)))];
}
function defaultSizes() { return {line: 1, highlighter: 1, spotlight: 2}; }

// lastTool: the tool the next drawing starts with (a startTool, the last one picked). back: while the spotlight
// is on, the tool it goes back to when it goes off ("" when the spotlight started drawing, so off ends it).
function initialState() {
    return {ink: false, tool: "pen", color: "ember", keys: false, sizes: defaultSizes(), lastTool: "pen", back: ""};
}
function copy(state) {
    return {ink: state.ink, tool: state.tool, color: state.color, keys: state.keys,
            sizes: {line: state.sizes.line, highlighter: state.sizes.highlighter, spotlight: state.sizes.spotlight},
            lastTool: startTool(state.lastTool) ? state.lastTool : "pen",
            back: typeof state.back === "string" && isTool(state.back) && state.back !== "spotlight" ? state.back : ""};
}
function spotlightShown(state) { return state.ink && state.tool === "spotlight"; }
function onOff(current, action) {
    if (action === "on")
        return true;
    if (action === "off")
        return false;
    if (action === "toggle")
        return !current;
    return null;
}

// A command from the helper (IPC), a key (the goose-ink shortcuts) or the toolbar: {state, effect, error}.
// effect is "reset" (drawing ended: the strokes go), "undo", "clear" or "". An unknown command or value
// leaves the state as it was and says why.
// The spotlight: turned on while drawing (its key, the toolbar, `spotlight on`), turning it off goes back to the
// tool in hand with the drawing kept; turned on by itself, turning it off ends drawing. Drawing never starts with
// it, nor with the eraser: they make way for the last tool picked.
function command(state, name, arg) {
    var next = copy(state);
    var out = {state: next, effect: "", error: ""};
    var wasDrawing = state.ink;
    var on;
    switch (name) {
    case "ink":
        on = onOff(state.ink, arg);
        if (on === null)
            return fail(state, "Say on, off or toggle");
        next.ink = on;
        if (on && !state.ink && !startTool(next.tool))
            next.tool = next.lastTool;
        break;
    case "off":
        next.ink = false;
        break;
    case "tool":
        if (!isTool(arg))
            return fail(state, "Unknown tool");
        if (arg === "spotlight") {
            if (!spotlightShown(state))
                next.back = state.ink ? state.tool : "";
        } else {
            next.back = "";
            if (startTool(arg))
                next.lastTool = arg;
        }
        next.tool = arg;
        next.ink = true;
        break;
    case "color":
        if (!isColor(arg))
            return fail(state, "Unknown colour");
        next.color = arg;
        // A colour is for drawing: the eraser and the spotlight make way for the pen (the laser takes it).
        if (next.ink && (next.tool === "eraser" || next.tool === "spotlight")) {
            next.tool = "pen";
            next.lastTool = "pen";
            next.back = "";
        }
        break;
    case "keys":
        on = onOff(state.keys, arg);
        if (on === null)
            return fail(state, "Say on, off or toggle");
        next.keys = on;
        break;
    case "spotlight":
        on = onOff(spotlightShown(state), arg);
        if (on === null)
            return fail(state, "Say on, off or toggle");
        if (on && !spotlightShown(state)) {
            next.back = state.ink ? state.tool : "";
            next.ink = true;
            next.tool = "spotlight";
        } else if (!on && spotlightShown(state)) {
            if (next.back.length)
                next.tool = next.back;
            else
                next.ink = false;
            next.back = "";
        }
        break;
    case "size":
        if (arg !== "bigger" && arg !== "smaller")
            return fail(state, "Say bigger or smaller");
        var family = sizeFamily(state.tool);
        if (family) {
            var row = SIZES[family];
            var index = Math.max(0, Math.min(row.length - 1, state.sizes[family] + (arg === "bigger" ? 1 : -1)));
            next.sizes[family] = index;
        }
        break;
    case "undo":
    case "clear":
        out.effect = name;
        break;
    case "quit":
        next.ink = false;
        next.keys = false;
        break;
    default:
        return fail(state, "Unknown command");
    }
    // Drawing ended: what it starts with next time is the last tool picked.
    if (!next.ink) {
        if (!startTool(next.tool))
            next.tool = next.lastTool;
        next.back = "";
    }
    if (wasDrawing && !next.ink)
        out.effect = "reset";
    return out;
}
// The helper's remembered tool and colour, for a new overlay (nothing turns on): a tool drawing can start with,
// and a known colour; anything else is ignored.
function restore(state, toolId, colorId) {
    var next = copy(state);
    if (!next.ink && startTool(toolId)) {
        next.tool = toolId;
        next.lastTool = toolId;
    }
    if (isColor(colorId))
        next.color = colorId;
    return next;
}
function fail(state, why) {
    return {state: copy(state), effect: "", error: why};
}
// A goose-ink global shortcut (the submap's keys) as a command.
function shortcut(state, name) {
    if (isTool(name))
        return command(state, "tool", name);
    if (isColor(name))
        return command(state, "color", name);
    if (name === "bigger" || name === "smaller")
        return command(state, "size", name);
    if (name === "undo" || name === "clear" || name === "off")
        return command(state, name, "");
    return fail(state, "Unknown shortcut");
}

// What the overlay reports (its status file, the helper's status and every IPC answer).
function statusObject(state, extra) {
    extra = extra || {};
    return {
        version: 1,
        running: true,
        pid: typeof extra.pid === "number" && extra.pid > 0 ? Math.floor(extra.pid) : null,
        screen: extra.screen ? String(extra.screen) : null,
        ink: {active: state.ink, tool: state.tool, color: state.color},
        keys: {active: state.keys},
        spotlight: {active: state.ink && state.tool === "spotlight"},
        updated_at: typeof extra.now === "number" ? Math.floor(extra.now) : 0
    };
}

// ---- The drawing: {strokes, history (earlier stroke lists, oldest first), next (the next stroke id)}.

function newDocument() {
    return {strokes: [], history: [], next: 1};
}
function remember(doc) {
    var history = doc.history.concat([doc.strokes]);
    return history.length > HISTORY ? history.slice(history.length - HISTORY) : history;
}
function addStroke(doc, stroke) {
    var added = {id: doc.next, tool: stroke.tool, color: stroke.color, width: stroke.width, points: stroke.points};
    return {strokes: doc.strokes.concat([added]), history: remember(doc), next: doc.next + 1};
}
function undo(doc) {
    if (doc.history.length === 0)
        return doc;
    return {strokes: doc.history[doc.history.length - 1], history: doc.history.slice(0, -1), next: doc.next};
}
function clearDocument(doc) {
    if (doc.strokes.length === 0)
        return doc;
    return {strokes: [], history: remember(doc), next: doc.next};
}
// Erase the strokes within `radius` of (x, y). `record` makes this an undo step of its own (the first
// erase of a drag); later erases of the same drag join it. {document, removed}.
function eraseAt(doc, x, y, radius, record) {
    var kept = [];
    var removed = 0;
    for (var i = 0; i < doc.strokes.length; ++i) {
        if (hitStroke(doc.strokes[i], x, y, radius))
            removed++;
        else
            kept.push(doc.strokes[i]);
    }
    if (removed === 0)
        return {document: doc, removed: 0};
    return {document: {strokes: kept, history: record ? remember(doc) : doc.history, next: doc.next}, removed: removed};
}

// ---- Strokes being drawn: {tool, color, width, points: [{x, y}]}. The pen and the highlighter keep a point
// every STEP px; an arrow and a rectangle keep where they started and where the pointer is.

function beginStroke(toolId, colorId, width, x, y) {
    return {tool: toolId, color: colorId, width: width, points: [{x: x, y: y}]};
}
function extendStroke(stroke, x, y) {
    var points = stroke.points;
    if (stroke.tool === "arrow" || stroke.tool === "rect")
        return {tool: stroke.tool, color: stroke.color, width: stroke.width, points: [points[0], {x: x, y: y}]};
    var last = points[points.length - 1];
    if (Math.abs(x - last.x) < STEP && Math.abs(y - last.y) < STEP)
        return stroke;
    return {tool: stroke.tool, color: stroke.color, width: stroke.width, points: points.concat([{x: x, y: y}])};
}
// The finished stroke, or null when it was a slip (a click with the arrow or the rectangle).
function finishStroke(stroke) {
    if (!stroke || stroke.points.length === 0)
        return null;
    if (stroke.tool === "arrow") {
        if (stroke.points.length < 2 || length(stroke.points[0], stroke.points[1]) < MIN_SHAPE)
            return null;
    } else if (stroke.tool === "rect") {
        if (stroke.points.length < 2)
            return null;
        var a = stroke.points[0], b = stroke.points[1];
        if (Math.abs(b.x - a.x) < MIN_SHAPE && Math.abs(b.y - a.y) < MIN_SHAPE)
            return null;
    }
    return stroke;
}

function length(a, b) {
    return Math.sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y));
}

// An arrow from a to b drawn `width` wide: {shaft: [a, end], head: [tip, left, right]}. The shaft stops inside
// the head, so its round cap never shows past the point.
function arrowParts(a, b, width) {
    var len = length(a, b);
    var head = Math.min(Math.max(4 * width, 14), len * 0.6);
    var half = head * 0.55;
    var ux = len > 0 ? (b.x - a.x) / len : 1, uy = len > 0 ? (b.y - a.y) / len : 0;
    var base = {x: b.x - ux * head, y: b.y - uy * head};
    return {
        shaft: [{x: a.x, y: a.y}, {x: b.x - ux * head * 0.7, y: b.y - uy * head * 0.7}],
        head: [{x: b.x, y: b.y}, {x: base.x - uy * half, y: base.y + ux * half}, {x: base.x + uy * half, y: base.y - ux * half}]
    };
}
function circle(c, r, n) {
    var out = [];
    for (var i = 0; i < n; ++i) {
        var t = 2 * Math.PI * i / n;
        out.push({x: c.x + r * Math.cos(t), y: c.y + r * Math.sin(t)});
    }
    return out;
}

// What a stroke draws, in screen coordinates: {lines: [[point]], head: [point] (a filled polygon: the arrow's
// head, or the dot a click leaves, twice the line's width across)}.
function shape(stroke) {
    var p = stroke.points;
    if (p.length === 0)
        return {lines: [], head: []};
    if (stroke.tool === "rect") {
        var a = p[0], b = p[p.length - 1];
        return {lines: [[{x: a.x, y: a.y}, {x: b.x, y: a.y}, {x: b.x, y: b.y}, {x: a.x, y: b.y}, {x: a.x, y: a.y}]], head: []};
    }
    if (stroke.tool === "arrow") {
        if (p.length < 2)
            return {lines: [], head: []};
        var parts = arrowParts(p[0], p[p.length - 1], stroke.width);
        return {lines: [parts.shaft], head: parts.head};
    }
    if (p.length === 1)
        return {lines: [], head: circle(p[0], stroke.width, 24)};
    return {lines: [p], head: []};
}

// Everything the stroke item needs: its box on the screen (whole pixels, with room for the line's width,
// the halo and anti-aliasing) and the lines and head relative to that box.
function geometry(stroke, halo) {
    var s = shape(stroke);
    var minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
    function grow(point) {
        minX = Math.min(minX, point.x); minY = Math.min(minY, point.y);
        maxX = Math.max(maxX, point.x); maxY = Math.max(maxY, point.y);
    }
    s.lines.forEach(function (line) { line.forEach(grow); });
    s.head.forEach(grow);
    if (minX === Infinity)
        return {box: {x: 0, y: 0, w: 0, h: 0}, lines: [], head: []};
    var pad = stroke.width / 2 + (halo || 0) + 2;
    var box = {x: Math.floor(minX - pad), y: Math.floor(minY - pad)};
    box.w = Math.ceil(maxX + pad) - box.x;
    box.h = Math.ceil(maxY + pad) - box.y;
    function local(point) { return {x: point.x - box.x, y: point.y - box.y}; }
    return {
        box: box,
        lines: s.lines.map(function (line) { return line.map(local); }),
        head: s.head.map(local)
    };
}

function distanceToSegment(px, py, ax, ay, bx, by) {
    var dx = bx - ax, dy = by - ay;
    var span = dx * dx + dy * dy;
    var t = span > 0 ? Math.max(0, Math.min(1, ((px - ax) * dx + (py - ay) * dy) / span)) : 0;
    var cx = ax + t * dx - px, cy = ay + t * dy - py;
    return Math.sqrt(cx * cx + cy * cy);
}
function insidePolygon(points, x, y) {
    var inside = false;
    for (var i = 0, j = points.length - 1; i < points.length; j = i++) {
        var a = points[i], b = points[j];
        if ((a.y > y) !== (b.y > y) && x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x)
            inside = !inside;
    }
    return inside;
}
// Whether the pointer at (x, y), `radius` around it, touches the stroke's ink.
function hitStroke(stroke, x, y, radius) {
    var reach = radius + stroke.width / 2;
    var s = shape(stroke);
    var rings = s.lines.slice();
    if (s.head.length > 2) {
        if (insidePolygon(s.head, x, y))
            return true;
        rings.push(s.head.concat([s.head[0]]));
    }
    for (var r = 0; r < rings.length; ++r) {
        var line = rings[r];
        if (line.length === 1 && length(line[0], {x: x, y: y}) <= reach)
            return true;
        for (var i = 1; i < line.length; ++i) {
            if (distanceToSegment(x, y, line[i - 1].x, line[i - 1].y, line[i].x, line[i].y) <= reach)
                return true;
        }
    }
    return false;
}

// Which stroke items to make and which to drop, by id, so the drawn strokes match the drawing.
function syncPlan(have, want) {
    var wanted = {}, had = {};
    want.forEach(function (id) { wanted[id] = true; });
    have.forEach(function (id) { had[id] = true; });
    return {
        create: want.filter(function (id) { return !had[id]; }),
        destroy: have.filter(function (id) { return !wanted[id]; })
    };
}

// ---- The laser's trail: recent pointer positions {x, y, t} (t in ms), newest last.

function trailAdd(trail, x, y, t) {
    var last = trail.length ? trail[trail.length - 1] : null;
    if (last && last.x === x && last.y === y)
        return trail;
    var next = trail.concat([{x: x, y: y, t: t}]);
    return next.length > TRAIL_POINTS ? next.slice(next.length - TRAIL_POINTS) : next;
}
function trailPrune(trail, now) {
    return trail.filter(function (p) { return now - p.t < TRAIL_MS; });
}
// The trail as segments for the view: {x, y (the midpoint), length, angle (degrees), life (1 new .. 0 gone)}.
function trailSegments(trail, now) {
    var out = [];
    for (var i = 1; i < trail.length; ++i) {
        var a = trail[i - 1], b = trail[i];
        var life = Math.max(0, Math.min(1, 1 - (now - b.t) / TRAIL_MS));
        if (life <= 0)
            continue;
        out.push({x: (a.x + b.x) / 2, y: (a.y + b.y) / 2, length: length(a, b),
                  angle: Math.atan2(b.y - a.y, b.x - a.x) * 180 / Math.PI, life: life});
    }
    return out;
}

// ---- Where the overlay draws.

// The presentation's status file (desktop-presentation): its "present" object, or null. Bounded and strict;
// a reader that predates it, or junk, gives null.
function parsePresent(text) {
    if (typeof text !== "string" || text.length === 0 || text.length > PRESENT_MAX)
        return null;
    var value;
    try {
        value = JSON.parse(text);
    } catch (error) {
        return null;
    }
    var present = value && typeof value === "object" ? value.present : null;
    if (!present || typeof present !== "object" || typeof present.active !== "boolean")
        return null;
    var mirror = present.mirror;
    var validMirror = mirror && typeof mirror === "object" && typeof mirror.from === "string" && typeof mirror.to === "string"
        && mirror.from.length > 0 && mirror.from.length <= 64;
    return {active: present.active, mirror: validMirror ? {from: mirror.from, to: mirror.to} : null};
}
// The screen to draw on: while presenting with a mirror, the screen being mirrored (the projector shows it);
// otherwise the focused one; otherwise the first.
function chooseScreen(names, focused, present) {
    if (present && present.active && present.mirror && names.indexOf(present.mirror.from) >= 0)
        return present.mirror.from;
    if (focused && names.indexOf(focused) >= 0)
        return focused;
    return names.length ? names[0] : "";
}
// Whether chooseScreen had nothing to go on (no mirror, no known focused screen) and took the first one: a new
// overlay can get its first command before Hyprland has said which monitor has focus.
function screenGuessed(names, focused, present) {
    if (present && present.active && present.mirror && names.indexOf(present.mirror.from) >= 0)
        return false;
    return !(focused && names.indexOf(focused) >= 0);
}
// The compositor's pointer feed: "goose-ink-pointer:X,Y" (layout pixels, whole) as {x, y}, or null.
function parsePointer(data) {
    if (typeof data !== "string" || data.indexOf(POINTER_EVENT) !== 0)
        return null;
    var match = /^(-?\d{1,6}),(-?\d{1,6})$/.exec(data.slice(POINTER_EVENT.length));
    return match ? {x: Number(match[1]), y: Number(match[2])} : null;
}
// A layout position on `screen` ({x, y, width, height}): {x, y, inside}.
function localPoint(x, y, screen) {
    var lx = x - screen.x, ly = y - screen.y;
    return {x: lx, y: ly, inside: lx >= 0 && ly >= 0 && lx < screen.width && ly < screen.height};
}

// ---- The compositor side (presenter-ink.lua, presenter-keys.lua), called through Hyprland's dispatch.

function luaPid(pid) {
    return typeof pid === "number" && pid > 1 && Math.floor(pid) === pid ? String(pid) : "nil";
}
// A monitor name as a Lua string, or nil: only plain connector names ever reach the code.
function luaName(name) {
    return typeof name === "string" && /^[A-Za-z0-9_.-]{1,64}$/.test(name) ? "\"" + name + "\"" : "nil";
}
// `laser`: the laser's screen (the arrow hides there), or "" when the laser is off.
function inkCall(pid, ink, feed, laser) {
    return "(function() if goose_present_ink then goose_present_ink.set(" + luaPid(pid) + ", " + (ink === true)
        + ", " + (feed === true) + ", " + luaName(laser) + ") end; return hl.dsp.no_op() end)()";
}
function keysCall(pid, on) {
    return "(function() if goose_present_keys then goose_present_keys.set(" + luaPid(pid) + ", " + (on === true)
        + ") end; return hl.dsp.no_op() end)()";
}
