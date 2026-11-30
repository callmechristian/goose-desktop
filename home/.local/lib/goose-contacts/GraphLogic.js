.pragma library

// The layout of the relationship graph (RelationGraph.qml), in plain JS so it can be tested under node. The person sits in
// the middle; family fans out on the left, everyone else on the right, the closest tiers nearest the middle and drawn bigger.
// Inputs come from the backend's `graph` op (relgraph.py); `level` (the number of lit ring segments, 0..7) is added by the view.

var FAMILY_KINDS = ["partner", "spouse", "ex", "parent", "child", "sibling", "cousin", "in-law", "godparent", "relative"];

function sizeOf(level) {
    return 34 + Math.max(0, Math.min(7, level || 0)) * 2.2;
}

// Positions on an ellipse around the centre. Returns {id: {x, y, size, angle, ring}} for every node (centre included) and the
// centre {x, y}. width/height are the free area; room is left at the bottom for the labels.
function layout(nodes, width, height) {
    var cx = width / 2;
    var cy = height * 0.5;
    var rx = Math.max(60, width * 0.36);
    var ry = Math.max(50, height * 0.36);
    var others = [];
    var family = [];
    var friends = [];
    for (var at = 0; at < nodes.length; at++) {
        if (nodes[at].id === "self")
            continue;
        others.push(nodes[at]);
        (nodes[at].family ? family : friends).push(nodes[at]);
    }
    var out = {};
    var self = null;
    for (var s = 0; s < nodes.length; s++) {
        if (nodes[s].id === "self")
            self = nodes[s];
    }
    out.self = {x: cx, y: cy, size: 70, angle: 0, ring: 0};
    function place(list, from, to) {
        var count = list.length;
        for (var i = 0; i < count; i++) {
            var t = count === 1 ? 0.5 : i / (count - 1);
            var degrees = from + (to - from) * t;
            // a second, slightly nearer ring takes every other node when a side gets crowded
            var ring = count > 5 && i % 2 === 1 ? 1 : 0;
            var scale = ring ? 0.66 : 1;
            var radians = degrees * Math.PI / 180;
            var level = list[i].level || 0;
            out[list[i].id] = {x: cx + Math.sin(radians) * rx * scale, y: cy - Math.cos(radians) * ry * scale, size: sizeOf(level),
                               angle: degrees, ring: ring};
        }
    }
    if (family.length && friends.length) {
        place(family, -28, -152);
        place(friends, 28, 152);
    } else if (others.length) {
        var list = others;
        var count = list.length;
        var step = count === 1 ? 0 : Math.min(360 / count, 72);
        var begin = count === 1 ? 90 : -step * (count - 1) / 2 + 90;
        for (var i = 0; i < count; i++) {
            var radians = (begin + i * step) * Math.PI / 180;
            var scale = count > 7 && i % 2 === 1 ? 0.66 : 1;
            out[list[i].id] = {x: cx + Math.sin(radians) * rx * scale, y: cy - Math.cos(radians) * ry * scale, size: sizeOf(list[i].level),
                               angle: begin + i * step, ring: scale < 1 ? 1 : 0};
        }
    }
    return {pos: out, centre: {x: cx, y: cy}};
}

// The six ghost spots of an empty graph (the relation kinds a person usually has), around the middle.
var GHOST_SPOTS = [
    {kind: "partner", x: 0.21, y: 0.20}, {kind: "parent", x: 0.50, y: 0.11}, {kind: "friend", x: 0.82, y: 0.17},
    {kind: "child", x: 0.15, y: 0.62}, {kind: "colleague", x: 0.93, y: 0.50}, {kind: "sibling", x: 0.77, y: 0.82}];

function ghosts(width, height) {
    var found = [];
    for (var at = 0; at < GHOST_SPOTS.length; at++)
        found.push({kind: GHOST_SPOTS[at].kind, x: GHOST_SPOTS[at].x * width, y: GHOST_SPOTS[at].y * height});
    return found;
}

// A point part of the way along the straight edge a -> b (the relation emblem sits at 0.62).
function along(a, b, t) {
    return {x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t};
}

// SVG path of a second-degree edge: a curve between two nodes bent toward the middle so it does not cut other nodes.
function arc(a, b, centre) {
    var mid = {x: (a.x + b.x) / 2, y: (a.y + b.y) / 2};
    var control = {x: mid.x + (centre.x - mid.x) * 0.45, y: mid.y + (centre.y - mid.y) * 0.45};
    return "M " + a.x.toFixed(1) + " " + a.y.toFixed(1) + " Q " + control.x.toFixed(1) + " " + control.y.toFixed(1) + " " + b.x.toFixed(1) + " " + b.y.toFixed(1);
}

// Shorten "Dimitri Ionescu" to fit a label: first name, then initial of the last.
function shortName(name, maxChars) {
    var text = String(name || "");
    if (text.length <= maxChars)
        return text;
    var parts = text.split(/\s+/);
    if (parts.length > 1) {
        var short = parts[0] + " " + parts[parts.length - 1].charAt(0) + ".";
        if (short.length <= maxChars)
            return short;
        text = parts[0];
    }
    return text.length <= maxChars ? text : text.slice(0, Math.max(1, maxChars - 1)) + "…";
}
