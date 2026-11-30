.pragma library

// The Edit screen's pure logic (crop and mark up): no items, no I/O, so tests/qml/tst_viewer_edit_logic.qml can
// check all of it. Editor.qml wires it. Sections: tools and inks, the picture's geometry, the crop (clamping,
// ratios, handles, drags), the mark up ops (one model, validation, sizes), the drawing geometry (arrow, box, pen,
// highlighter; adapted from goose-present-overlay/Ink.js, so the two draw alike), undo and redo, what may be
// edited and overwritten, and the save spec the helper's `save-edit` takes.
//
// Everything the editor keeps is in "edit pixels": the picture as it is shown, turned by `quarter` quarter turns
// clockwise and then mirrored left-right when `flip` is set, at its full size (so width and height swap for odd
// quarters). The screen shows it at `k` screen pixels per edit pixel.

// ---- Tools and inks

var TOOLS = [
    {id: "crop", label: "Crop", key: "C", icon: "square-dashed"},
    {id: "arrow", label: "Arrow", key: "A", icon: "arrow-up-right"},
    {id: "box", label: "Box", key: "B", icon: "square"},
    {id: "pen", label: "Pen", key: "P", icon: "pen-line"},
    {id: "highlighter", label: "Highlighter", key: "H", icon: "highlighter"},
    {id: "text", label: "Text", key: "T", icon: "text-align-start"},
    {id: "blur", label: "Blur to hide", key: "X", icon: "eye-off"}
];
var INKS = [
    {id: "ember", label: "Ember", key: "1"},
    {id: "red", label: "Red", key: "2"},
    {id: "yellow", label: "Yellow", key: "3"},
    {id: "white", label: "White", key: "4"}
];
// The ratio pills. `w` and `h` are the shape in its default orientation; `follows` says the default turns
// with the picture (4:3 and 16:9 are landscape on a landscape picture), the phone's is always portrait.
var RATIOS = [
    {id: "free", label: "Free", w: 0, h: 0, follows: false},
    {id: "1:1", label: "1:1", w: 1, h: 1, follows: false},
    {id: "4:3", label: "4:3", w: 4, h: 3, follows: true},
    {id: "16:9", label: "16:9", w: 16, h: 9, follows: true},
    {id: "phone", label: "Phone", w: 9, h: 19.5, follows: false}
];
var KINDS = ["arrow", "box", "pen", "highlighter", "text", "blur"];

function find(list, id) {
    for (var i = 0; i < list.length; ++i)
        if (list[i].id === id)
            return list[i];
    return null;
}
function isTool(id) { return find(TOOLS, id) !== null; }
function isInk(id) { return find(INKS, id) !== null; }
function isRatio(id) { return find(RATIOS, id) !== null; }
function isKind(kind) { return KINDS.indexOf(kind) >= 0; }
// The tool a drawing kind comes from (they share their names, except that "crop" draws nothing).
function drawsOps(toolId) { return toolId !== "crop" && isTool(toolId); }

// ---- Limits

var MIN_CROP = 16;               // the smallest crop side in edit pixels
var HANDLE_PX = 24;              // a crop handle is at least this long on screen
var MIN_SHAPE = 6;               // a shorter arrow, or a smaller box, is a slip and is dropped (edit px)
var MIN_BLUR = 8;                // a blur smaller than this on a side is a slip
var HISTORY = 100;               // undo steps kept
var MAX_POINTS = 4000;           // a pen stroke keeps at most this many points
var MAX_TEXT = 300;
var MAX_SIDE = 16384;            // a picture longer than this is not edited
var MAX_PIXELS = 120000000;      // nor one past this many pixels (the viewer decodes it smaller)
var OVERLAY_SIDE = 8192;         // the overlay PNG's longest side
var OVERLAY_PIXELS = 36000000;   // and its pixel count
var HIGHLIGHTER_OPACITY = 0.35;
var WRITABLE = ["jpg", "jpeg", "jpe", "png", "webp", "tif", "tiff"];

function whole(value) {
    return Math.round(Number(value));
}
function clamp(value, low, high) {
    return Math.max(low, Math.min(high, value));
}
function finite(value) {
    return typeof value === "number" && isFinite(value);
}

// ---- The picture

// The size of the picture as it is shown: the natural size, swapped for an odd number of quarter turns.
function orientedSize(natW, natH, quarter) {
    var turned = ((Math.round(quarter) % 4) + 4) % 2 === 1;
    return turned ? {w: natH, h: natW} : {w: natW, h: natH};
}
// A w x h picture fitted into an area of areaW x areaH (centred), at k screen px per edit px, at most maxScale.
function fitRect(w, h, areaW, areaH, maxScale) {
    if (!(w > 0 && h > 0 && areaW > 0 && areaH > 0))
        return {k: 1, x: 0, y: 0, width: Math.max(0, w), height: Math.max(0, h)};
    var k = Math.min(areaW / w, areaH / h, maxScale > 0 ? maxScale : 16);
    return {k: k, x: (areaW - w * k) / 2, y: (areaH - h * k) / 2, width: w * k, height: h * k};
}
// Why a picture can't be edited ("" when it can). `p`: {path, failed, decoded, frames, capped, width, height};
// `frames` is how many frames the decoded picture has (a still GIF or WebP has one and is edited like any other;
// left out, a gif, webp or apng counts as animated).
function unavailableReason(p) {
    var path = String(p.path || "");
    if (path.length === 0)
        return "There is no picture to edit";
    if (/\.svgz?$/i.test(path))
        return "SVG pictures can't be edited";
    if (p.failed)
        return "This picture couldn't be loaded";
    if (!p.decoded)
        return "Wait for the picture to load";
    if (/\.(gif|webp|apng)$/i.test(path) && !(Number(p.frames) <= 1))
        return "Animated pictures can't be edited";
    var w = Number(p.width) || 0;
    var h = Number(p.height) || 0;
    if (p.capped || Math.max(w, h) > MAX_SIDE || w * h > MAX_PIXELS)
        return "This picture is too large to edit";
    return "";
}
function extension(path) {
    var name = String(path || "");
    name = name.slice(name.lastIndexOf("/") + 1);
    var dot = name.lastIndexOf(".");
    return dot > 0 ? name.slice(dot + 1).toLowerCase() : "";
}
// Why Overwrite is not offered ("" when it is): only formats the helper can write back as they are.
function overwriteReason(path) {
    var ext = extension(path);
    if (WRITABLE.indexOf(ext) >= 0)
        return "";
    return ext.length > 0 ? "Only a copy can be saved for ." + ext + " pictures" : "Only a copy can be saved for this kind of picture";
}

// ---- The crop: {x, y, w, h} in whole edit pixels, inside the picture, at least `minSize` on a side

function fullCrop(w, h) {
    return {x: 0, y: 0, w: Math.max(1, whole(w)), h: Math.max(1, whole(h))};
}
function sameCrop(a, b) {
    return !!a && !!b && a.x === b.x && a.y === b.y && a.w === b.w && a.h === b.h;
}
function isFullCrop(crop, w, h) {
    return sameCrop(crop, fullCrop(w, h));
}
function cropFrom(crop) {
    return {x: crop.x, y: crop.y, w: crop.w, h: crop.h};
}
// The crop rounded, no smaller than `minSize` (default MIN_CROP; a picture smaller than that is kept whole) and
// moved inside the picture. Junk gives the whole picture.
function normalizeCrop(crop, w, h, minSize) {
    var c = crop || {};
    if (!finite(c.x) || !finite(c.y) || !finite(c.w) || !finite(c.h))
        return fullCrop(w, h);
    var min = minSize > 0 ? minSize : MIN_CROP;
    var cw = clamp(whole(c.w), Math.min(min, w), w);
    var ch = clamp(whole(c.h), Math.min(min, h), h);
    return {x: clamp(whole(c.x), 0, w - cw), y: clamp(whole(c.y), 0, h - ch), w: cw, h: ch};
}
// The shape of a ratio (width / height) for this picture: 0 for Free. 4:3 and 16:9 follow the picture's own
// orientation, the phone is portrait; `turned` swaps.
function ratioValue(id, turned, w, h) {
    var ratio = find(RATIOS, id);
    if (!ratio || !(ratio.w > 0))
        return 0;
    var value = ratio.w / ratio.h;
    if (ratio.follows && h > w)
        value = 1 / value;
    return turned ? 1 / value : value;
}
// The largest crop of `ratio` (width / height) centred on the current crop's centre and inside the picture. A crop
// too near an edge for that (it would be tiny) gets the largest one that fits the picture, kept as near the centre as it can.
function fitRatio(crop, ratio, w, h, minSize) {
    if (!(ratio > 0))
        return cropFrom(crop);
    var min = minSize > 0 ? minSize : MIN_CROP;
    var cx = crop.x + crop.w / 2;
    var cy = crop.y + crop.h / 2;
    var halfW = Math.min(cx, w - cx);
    var halfH = Math.min(cy, h - cy);
    var cw = Math.min(2 * halfW, 2 * halfH * ratio);
    var ch = cw / ratio;
    if (cw < Math.min(min, w) || ch < Math.min(min, h)) {
        cw = Math.min(w, h * ratio);
        ch = cw / ratio;
    }
    return normalizeCrop({x: cx - cw / 2, y: cy - ch / 2, w: cw, h: ch}, w, h, minSize);
}

// The crop turned the other way round about its centre (a 4:3 crop becomes 3:4, the same area), shrunk evenly if
// that no longer fits the picture, and kept inside it.
function turnCrop(crop, w, h, minSize) {
    var cx = crop.x + crop.w / 2;
    var cy = crop.y + crop.h / 2;
    var nw = crop.h;
    var nh = crop.w;
    var k = Math.min(1, w / nw, h / nh);
    nw *= k;
    nh *= k;
    return normalizeCrop({x: cx - nw / 2, y: cy - nh / 2, w: nw, h: nh}, w, h, minSize);
}
// What a press at (px, py) (screen pixels in the picture's frame) grabs on a crop drawn as `rect` (screen
// pixels): a corner ("nw" "ne" "sw" "se"), an edge ("n" "s" "e" "w"), the inside ("move") or the dimmed outside
// ("new"). `tol` is the reach of a handle; a small crop keeps its inside (the reach shrinks to a third).
function hitCrop(px, py, rect, tol) {
    var reach = Math.max(1, Math.min(tol, rect.w / 3, rect.h / 3));
    var right = rect.x + rect.w;
    var bottom = rect.y + rect.h;
    var nearLeft = Math.abs(px - rect.x) <= reach;
    var nearRight = Math.abs(px - right) <= reach;
    var nearTop = Math.abs(py - rect.y) <= reach;
    var nearBottom = Math.abs(py - bottom) <= reach;
    var inX = px >= rect.x - reach && px <= right + reach;
    var inY = py >= rect.y - reach && py <= bottom + reach;
    if (nearLeft && nearTop) return "nw";
    if (nearRight && nearTop) return "ne";
    if (nearLeft && nearBottom) return "sw";
    if (nearRight && nearBottom) return "se";
    if (nearLeft && inY) return "w";
    if (nearRight && inY) return "e";
    if (nearTop && inX) return "n";
    if (nearBottom && inX) return "s";
    if (px >= rect.x && px <= right && py >= rect.y && py <= bottom)
        return "move";
    return "new";
}
// A crop with one corner at the anchor (ax, ay) and the opposite one at the pointer (px, py), in edit pixels,
// inside the picture, keeping `ratio` (0 = free) and the minimum size.
function cornerCrop(ax, ay, px, py, ratio, w, h, minSize) {
    var min = minSize > 0 ? minSize : MIN_CROP;
    var minW = Math.min(min, w);
    var minH = Math.min(min, h);
    var sx = px >= ax ? 1 : -1;
    var sy = py >= ay ? 1 : -1;
    var maxW = sx > 0 ? w - ax : ax;
    var maxH = sy > 0 ? h - ay : ay;
    var cw = Math.abs(px - ax);
    var ch = Math.abs(py - ay);
    if (ratio > 0) {
        cw = Math.max(cw, ch * ratio);
        cw = Math.min(cw, maxW, maxH * ratio);
        cw = Math.max(cw, minW, minH * ratio);
        ch = cw / ratio;
    } else {
        cw = Math.max(Math.min(cw, maxW), minW);
        ch = Math.max(Math.min(ch, maxH), minH);
    }
    return normalizeCrop({x: sx > 0 ? ax : ax - cw, y: sy > 0 ? ay : ay - ch, w: cw, h: ch}, w, h, minSize);
}
// The crop `start` after a drag by (dx, dy) edit pixels on `handle` (see hitCrop). "new" starts a crop at
// start.x, start.y (start.w and start.h are ignored). With a ratio the crop keeps it: a corner follows the pointer's
// larger move, an edge grows the other side evenly around the crop's centre.
function dragCrop(handle, start, dx, dy, ratio, w, h, minSize) {
    var min = minSize > 0 ? minSize : MIN_CROP;
    var minW = Math.min(min, w);
    var minH = Math.min(min, h);
    var x0 = start.x;
    var y0 = start.y;
    var x1 = start.x + start.w;
    var y1 = start.y + start.h;
    var cx = (x0 + x1) / 2;
    var cy = (y0 + y1) / 2;
    var nw;
    var nh;
    switch (handle) {
    case "move":
        return normalizeCrop({x: clamp(start.x + dx, 0, w - start.w), y: clamp(start.y + dy, 0, h - start.h), w: start.w, h: start.h}, w, h, minSize);
    case "nw": return cornerCrop(x1, y1, x0 + dx, y0 + dy, ratio, w, h, minSize);
    case "ne": return cornerCrop(x0, y1, x1 + dx, y0 + dy, ratio, w, h, minSize);
    case "sw": return cornerCrop(x1, y0, x0 + dx, y1 + dy, ratio, w, h, minSize);
    case "se": return cornerCrop(x0, y0, x1 + dx, y1 + dy, ratio, w, h, minSize);
    case "new": return cornerCrop(x0, y0, x0 + dx, y0 + dy, ratio, w, h, minSize);
    case "e":
    case "w":
        if (ratio > 0) {
            nw = handle === "e" ? start.w + dx : start.w - dx;
            nw = Math.min(nw, handle === "e" ? w - x0 : x1, 2 * Math.min(cy, h - cy) * ratio);
            nw = Math.max(nw, minW, minH * ratio);
            nh = nw / ratio;
            return normalizeCrop({x: handle === "e" ? x0 : x1 - nw, y: cy - nh / 2, w: nw, h: nh}, w, h, minSize);
        }
        if (handle === "e")
            return normalizeCrop({x: x0, y: y0, w: clamp(x1 + dx, x0 + minW, w) - x0, h: start.h}, w, h, minSize);
        return normalizeCrop({x: clamp(x0 + dx, 0, x1 - minW), y: y0, w: x1 - clamp(x0 + dx, 0, x1 - minW), h: start.h}, w, h, minSize);
    case "n":
    case "s":
        if (ratio > 0) {
            nh = handle === "s" ? start.h + dy : start.h - dy;
            nh = Math.min(nh, handle === "s" ? h - y0 : y1, 2 * Math.min(cx, w - cx) / ratio);
            nh = Math.max(nh, minH, minW / ratio);
            nw = nh * ratio;
            return normalizeCrop({x: cx - nw / 2, y: handle === "s" ? y0 : y1 - nh, w: nw, h: nh}, w, h, minSize);
        }
        if (handle === "s")
            return normalizeCrop({x: x0, y: y0, w: start.w, h: clamp(y1 + dy, y0 + minH, h) - y0}, w, h, minSize);
        return normalizeCrop({x: x0, y: clamp(y0 + dy, 0, y1 - minH), w: start.w, h: y1 - clamp(y0 + dy, 0, y1 - minH)}, w, h, minSize);
    default:
        return cropFrom(start);
    }
}
// The crop from "x,y,w,h" (the test hook), or null.
function parseCrop(text) {
    var parts = String(text === undefined || text === null ? "" : text).split(",");
    if (parts.length !== 4)
        return null;
    var numbers = parts.map(function (part) { return part.trim().length > 0 ? Number(part) : NaN; });
    for (var i = 0; i < 4; ++i)
        if (!isFinite(numbers[i]))
            return null;
    return {x: numbers[0], y: numbers[1], w: numbers[2], h: numbers[3]};
}
// The cursor a handle shows: a Qt.CursorShape name.
function cursorName(handle) {
    switch (handle) {
    case "nw": case "se": return "SizeFDiagCursor";
    case "ne": case "sw": return "SizeBDiagCursor";
    case "n": case "s": return "SizeVerCursor";
    case "e": case "w": return "SizeHorCursor";
    case "move": return "SizeAllCursor";
    default: return "CrossCursor";
    }
}

// ---- Mark up ops: {kind, ink, width, points: [{x, y}], text, size}, in edit pixels

// The line width of arrows, boxes and the pen; the highlighter's is four times that.
function strokeWidth(w, h) {
    return Math.max(3, Math.round(Math.max(w, h) * 0.004));
}
function opWidth(kind, w, h) {
    var base = strokeWidth(w, h);
    return kind === "highlighter" ? base * 4 : base;
}
function textSize(w, h) {
    return Math.max(14, Math.round(Math.min(w, h) * 0.035));
}
function round2(value) {
    return Math.round(value * 100) / 100;
}
function dist(a, b) {
    return Math.sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y));
}
// {op, reason}: the op made from a drawn or handed-in one, its points clamped into the picture, its widths set
// from the picture's size; or op null and why not. Arrow, box and blur keep the first and last point only.
// Used by the pointer's gestures and the test hook alike.
function validateOp(raw, w, h, inkNow) {
    var bad = function (reason) { return {op: null, reason: reason}; };
    if (!raw || typeof raw !== "object")
        return bad("Not an op");
    if (!isKind(raw.kind))
        return bad("Unknown kind");
    var ink = raw.ink === undefined || raw.ink === null || raw.ink === "" ? inkNow : raw.ink;
    if (!isInk(ink))
        return bad("Unknown ink");
    if (!Array.isArray(raw.points) || raw.points.length === 0)
        return bad("No points");
    var points = [];
    for (var i = 0; i < raw.points.length; ++i) {
        var p = raw.points[i];
        if (!p || !finite(p.x) || !finite(p.y))
            return bad("Bad point");
        points.push({x: round2(clamp(p.x, 0, w)), y: round2(clamp(p.y, 0, h))});
    }
    var first = points[0];
    var last = points[points.length - 1];
    var op = {kind: raw.kind, ink: ink, width: opWidth(raw.kind, w, h), points: points, text: "", size: 0};
    switch (raw.kind) {
    case "arrow":
        if (points.length < 2 || dist(first, last) < MIN_SHAPE)
            return bad("Too short");
        op.points = [first, last];
        break;
    case "box":
        if (points.length < 2 || (Math.abs(last.x - first.x) < MIN_SHAPE && Math.abs(last.y - first.y) < MIN_SHAPE))
            return bad("Too small");
        op.points = [first, last];
        break;
    case "blur":
        if (points.length < 2 || Math.abs(last.x - first.x) < MIN_BLUR || Math.abs(last.y - first.y) < MIN_BLUR)
            return bad("Too small");
        op.points = [first, last];
        break;
    case "text":
        var text = typeof raw.text === "string" ? raw.text.trim() : "";
        if (text.length === 0)
            return bad("No text");
        op.text = text.length > MAX_TEXT ? text.slice(0, MAX_TEXT) : text;
        op.size = textSize(w, h);
        op.points = [first];
        break;
    default:
        if (points.length > MAX_POINTS) {
            var stride = Math.ceil(points.length / MAX_POINTS);
            op.points = points.filter(function (point, at) { return at % stride === 0 || at === points.length - 1; });
        }
        break;
    }
    return {op: op, reason: ""};
}
// The box of a two-point op (box, blur): {x, y, w, h}.
function opRect(op) {
    var a = op.points[0];
    var b = op.points[op.points.length - 1];
    return {x: Math.min(a.x, b.x), y: Math.min(a.y, b.y), w: Math.abs(b.x - a.x), h: Math.abs(b.y - a.y)};
}
function isBlur(op) { return op.kind === "blur"; }
function drawn(ops) { return ops.filter(function (op) { return op.kind !== "blur"; }); }
function blurs(ops) { return ops.filter(isBlur); }
function needsOverlay(ops) { return drawn(ops).length > 0; }
// The op moved by (-ox, -oy) and scaled by s: what an export at scale s with its left-top at (ox, oy) draws.
function scaledOp(op, s, ox, oy) {
    return {kind: op.kind, ink: op.ink, width: op.width * s, text: op.text, size: op.size * s,
            points: op.points.map(function (p) { return {x: (p.x - ox) * s, y: (p.y - oy) * s}; })};
}

// ---- Drawing geometry (adapted from goose-present-overlay/Ink.js: the same arrow, dot and highlighter)

function needsHalo(inkId) { return inkId === "yellow" || inkId === "white"; }
// An arrow from a to b drawn `width` wide: {shaft: [a, end], head: [tip, left, right]}. The shaft stops inside
// the head, so its round cap never shows past the point.
function arrowParts(a, b, width) {
    var len = dist(a, b);
    var head = Math.min(Math.max(4 * width, 14), len * 0.6);
    var half = head * 0.55;
    var ux = len > 0 ? (b.x - a.x) / len : 1;
    var uy = len > 0 ? (b.y - a.y) / len : 0;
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
// A box's outline with rounded corners as one closed polyline: the corner radius is twice the line width, never more
// than half of a side.
function roundedBox(a, b, width) {
    var x0 = Math.min(a.x, b.x);
    var y0 = Math.min(a.y, b.y);
    var x1 = Math.max(a.x, b.x);
    var y1 = Math.max(a.y, b.y);
    var r = Math.max(0, Math.min(2 * width, (x1 - x0) / 2, (y1 - y0) / 2));
    var steps = 6;
    var out = [];
    // Corners clockwise from the top left: centre and the angle the arc starts at.
    var corners = [{x: x0 + r, y: y0 + r, from: Math.PI}, {x: x1 - r, y: y0 + r, from: 1.5 * Math.PI},
                   {x: x1 - r, y: y1 - r, from: 0}, {x: x0 + r, y: y1 - r, from: 0.5 * Math.PI}];
    for (var c = 0; c < corners.length; ++c) {
        for (var i = 0; i <= steps; ++i) {
            var t = corners[c].from + (Math.PI / 2) * i / steps;
            out.push({x: corners[c].x + r * Math.cos(t), y: corners[c].y + r * Math.sin(t)});
        }
    }
    out.push({x: out[0].x, y: out[0].y});
    return out;
}
// What an op draws, in its own coordinates: {lines: [[point]], head: [point] (a filled polygon: the arrow's head,
// or the dot a click leaves, twice the line's width across)}. Text is not a line: it has no shape.
function shape(op) {
    var p = op.points;
    if (p.length === 0 || op.kind === "text" || op.kind === "blur")
        return {lines: [], head: []};
    if (op.kind === "box")
        return p.length < 2 ? {lines: [], head: []} : {lines: [roundedBox(p[0], p[p.length - 1], op.width)], head: []};
    if (op.kind === "arrow") {
        if (p.length < 2)
            return {lines: [], head: []};
        var parts = arrowParts(p[0], p[p.length - 1], op.width);
        return {lines: [parts.shaft], head: parts.head};
    }
    if (p.length === 1)
        return {lines: [], head: circle(p[0], op.width, 24)};
    return {lines: [p], head: []};
}
// Everything the stroke item needs: its box (whole pixels, with room for the line's width, the halo and
// anti-aliasing) and the lines and head relative to that box.
function geometry(op, halo) {
    var s = shape(op);
    var minX = Infinity;
    var minY = Infinity;
    var maxX = -Infinity;
    var maxY = -Infinity;
    function grow(point) {
        minX = Math.min(minX, point.x);
        minY = Math.min(minY, point.y);
        maxX = Math.max(maxX, point.x);
        maxY = Math.max(maxY, point.y);
    }
    s.lines.forEach(function (line) { line.forEach(grow); });
    s.head.forEach(grow);
    if (minX === Infinity)
        return {box: {x: 0, y: 0, w: 0, h: 0}, lines: [], head: []};
    var pad = op.width / 2 + (halo || 0) + 2;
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

// ---- Undo and redo: one entry per finished gesture. A state is {crop, ratio, turned, ops}.

function newHistory() {
    return {past: [], future: []};
}
function snapshot(state) {
    return {crop: cropFrom(state.crop), ratio: state.ratio, turned: !!state.turned, ops: state.ops};
}
// A new action: `before` (the state before it) is kept, redo is gone.
function record(history, before) {
    var past = history.past.concat([snapshot(before)]);
    return {past: past.length > HISTORY ? past.slice(past.length - HISTORY) : past, future: []};
}
// {history, state} after undo, or null when there is nothing to undo. `current` goes onto the redo side.
function undo(history, current) {
    if (history.past.length === 0)
        return null;
    return {history: {past: history.past.slice(0, -1), future: history.future.concat([snapshot(current)])},
            state: snapshot(history.past[history.past.length - 1])};
}
function redo(history, current) {
    if (history.future.length === 0)
        return null;
    return {history: {past: history.past.concat([snapshot(current)]), future: history.future.slice(0, -1)},
            state: snapshot(history.future[history.future.length - 1])};
}
// Is there anything to lose: a drawn op, a blur, or a crop that isn't the whole picture.
function isDirty(state, w, h) {
    return state.ops.length > 0 || !isFullCrop(state.crop, w, h);
}

// ---- Saving

// The overlay's size: the crop at scale s, at most OVERLAY_SIDE on its longer side and OVERLAY_PIXELS in all.
function exportSize(crop) {
    var cw = Math.max(1, crop.w);
    var ch = Math.max(1, crop.h);
    var s = Math.min(1, OVERLAY_SIDE / Math.max(cw, ch), Math.sqrt(OVERLAY_PIXELS / (cw * ch)));
    return {s: s, w: Math.max(1, Math.round(cw * s)), h: Math.max(1, Math.round(ch * s))};
}
// The blur ops' rectangles in the cropped output's pixels (whole numbers, rounded outwards so the hidden
// part is covered), the part outside the crop cut off; a blur wholly outside the crop is left out.
function blurRects(ops, crop) {
    var out = [];
    blurs(ops).forEach(function (op) {
        var r = opRect(op);
        var x0 = Math.max(r.x, crop.x);
        var y0 = Math.max(r.y, crop.y);
        var x1 = Math.min(r.x + r.w, crop.x + crop.w);
        var y1 = Math.min(r.y + r.h, crop.y + crop.h);
        if (x1 - x0 < 1 || y1 - y0 < 1)
            return;
        var fx0 = Math.floor(x0 - crop.x);
        var fy0 = Math.floor(y0 - crop.y);
        var fx1 = Math.min(crop.w, Math.ceil(x1 - crop.x));
        var fy1 = Math.min(crop.h, Math.ceil(y1 - crop.y));
        if (fx1 > fx0 && fy1 > fy0)
            out.push({x: fx0, y: fy0, w: fx1 - fx0, h: fy1 - fy0});
    });
    return out;
}
// The one JSON object `goose-view helper save-edit` takes. p: {source, quarter, flip, crop, width, height (the
// oriented picture), ops, overlay (a path or ""), mode}. A crop that is the whole picture is null. `size` is the
// oriented size the editor used: the helper refuses to save when its own turn gives another one.
function saveSpec(p) {
    return {
        source: p.source,
        size: {w: whole(p.width), h: whole(p.height)},
        quarter: ((Math.round(p.quarter) % 4) + 4) % 4,
        flip: !!p.flip,
        crop: isFullCrop(p.crop, p.width, p.height) ? null : cropFrom(p.crop),
        blurs: blurRects(p.ops, p.crop),
        overlay: p.overlay && p.overlay.length > 0 ? p.overlay : null,
        mode: p.mode === "overwrite" ? "overwrite" : "copy"
    };
}
// The text of the toast after a save: "Saved IMG_2041-edited.jpg" or "Saved over IMG_2041.jpg".
function savedText(mode, name) {
    return mode === "overwrite" ? "Saved over " + name : "Saved " + name;
}
