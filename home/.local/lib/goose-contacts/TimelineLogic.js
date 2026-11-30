.pragma library

// The geometry of the life timeline (LifeTimeline.qml), in plain JS so it can be tested under node: year ticks that do not
// collide, clusters of marks that sit too close to draw apart, and the stacking of labels (below, above, a second line below)
// with abbreviation when a label still does not fit. Inputs come from the backend's `timeline` op (timeline.py): positions are
// fractional years. cluster() is the same algorithm as timeline.cluster, with the gap given in pixels' worth of years.

var CHAR_PX = 6.3;           // one mono capital at 10 px with its letter spacing: the width estimate of a label
var LABEL_GAP = 8;
var MAX_LABEL = 132;

function x(at, start, ppy) {
    return (at - start) * ppy;
}

// The years between two labels of the axis: 1, 2, 5, 10, 20, 50, 100 (and 0.5 when zoomed far in), so they are >= minPx apart.
function tickStep(ppy, minPx) {
    var steps = [0.5, 1, 2, 5, 10, 20, 50, 100];
    for (var at = 0; at < steps.length; at++) {
        if (steps[at] * ppy >= minPx)
            return steps[at];
    }
    return 100;
}

// [{at, label, major}] for every step between start and end; labels are years (half years only show the year).
function ticks(start, end, ppy, minPx) {
    var step = tickStep(ppy, minPx || 58);
    var found = [];
    var first = Math.ceil(start / step) * step;
    for (var at = first; at <= end + 1e-9; at += step) {
        var whole = Math.round(at) === at;
        found.push({at: at, label: whole ? String(Math.round(at)) : "", major: whole});
    }
    return found;
}

// Groups of two or more items of one lane and one weight within `gap` years of the previous one (ticks, the minor marks, within
// `minorGap`, a quarter of gap unless given). Mutates `cluster` on every
// item ("" when it stands alone) and returns [{id, lane, minor, at, from, to, count, ids}].
function cluster(items, gap, minorGap) {
    var sorted = items.slice().sort(function (a, b) {
        if (a.lane !== b.lane)
            return a.lane < b.lane ? -1 : 1;
        if (!!a.minor !== !!b.minor)
            return a.minor ? 1 : -1;
        return a.at - b.at;
    });
    var groups = [];
    var current = null;
    for (var at = 0; at < sorted.length; at++) {
        var item = sorted[at];
        item.cluster = "";
        var limit = item.minor ? (minorGap === undefined || minorGap === null ? gap / 4 : minorGap) : gap;
        var same = current && item.lane === current.lane && !!item.minor === current.minor;
        if (same && item.at - current.items[current.items.length - 1].at <= limit) {
            current.items.push(item);
        } else {
            current = {lane: item.lane, minor: !!item.minor, items: [item]};
            groups.push(current);
        }
    }
    var result = [];
    for (var g = 0; g < groups.length; g++) {
        var members = groups[g].items;
        if (members.length < 2)
            continue;
        var id = "c" + result.length;
        var sum = 0;
        var ids = [];
        for (var m = 0; m < members.length; m++) {
            members[m].cluster = id;
            sum += members[m].at;
            ids.push(members[m].id);
        }
        result.push({id: id, lane: groups[g].lane, minor: groups[g].minor, at: sum / members.length, from: members[0].at,
                     to: members[members.length - 1].at, count: members.length, ids: ids});
    }
    return result;
}

function labelWidth(text) {
    return Math.min(MAX_LABEL, String(text || "").length * CHAR_PX + 4);
}

function abbreviate(text, chars) {
    var s = String(text || "");
    return s.length <= chars ? s : s.slice(0, Math.max(1, chars - 1)).replace(/\s+$/, "") + "…";
}

// The drawable units of one lane of marks: a unit is a lone mark (a dot, or a tick when minor) or a cluster (a dot with a
// count). Every labelled unit gets `slot` 0 (below the dot), 1 (above) or 2 (a second line below), the (possibly shortened)
// `text` and its box `left` .. `left + width`; slot -1 means the label stays hidden (its hover card still names it).
// lane: {marks}, clusters: the groups of that lane (from cluster()), width: the track's width in px.
function layoutMarks(marks, clusters, start, ppy, width) {
    var byCluster = {};
    for (var c = 0; c < clusters.length; c++)
        byCluster[clusters[c].id] = {kind: "cluster", id: clusters[c].id, items: [], minor: clusters[c].minor, count: clusters[c].count};
    var units = [];
    for (var at = 0; at < marks.length; at++) {
        var mark = marks[at];
        if (mark.cluster && byCluster[mark.cluster])
            byCluster[mark.cluster].items.push(mark);
        else
            units.push({kind: "mark", id: mark.id, items: [mark], minor: !!mark.minor, count: 1});
    }
    for (var id in byCluster) {
        if (byCluster[id].items.length)
            units.push(byCluster[id]);
    }
    for (var u = 0; u < units.length; u++) {
        var sum = 0;
        for (var k = 0; k < units[u].items.length; k++)
            sum += units[u].items[k].at;
        units[u].at = sum / units[u].items.length;
        units[u].x = x(units[u].at, start, ppy);
        units[u].slot = -1;
        units[u].text = "";
        units[u].left = units[u].x;
        units[u].width = 0;
    }
    units.sort(function (a, b) { return a.x - b.x; });
    var right = [-1e9, -1e9, -1e9];
    for (var i = 0; i < units.length; i++) {
        var unit = units[i];
        if (unit.minor || unit.kind === "cluster")
            continue;
        var full = unit.items[0].label;
        var tries = [abbreviate(full, Math.floor(MAX_LABEL / CHAR_PX)), abbreviate(full, 14), abbreviate(full, 8)];
        for (var t = 0; t < tries.length && unit.slot < 0; t++) {
            var w = labelWidth(tries[t]);
            var left = Math.max(0, Math.min(width - w, unit.x - w / 2));
            for (var slot = 0; slot < 3; slot++) {
                if (left >= right[slot] + LABEL_GAP) {
                    unit.slot = slot;
                    unit.text = tries[t];
                    unit.left = left;
                    unit.width = w;
                    right[slot] = left + w;
                    break;
                }
            }
        }
    }
    return units;
}

// How many label lines a lane needs above and below its dots.
function slotUse(units) {
    var use = {above: 0, below: 0};
    for (var at = 0; at < units.length; at++) {
        if (units[at].slot === 0)
            use.below = Math.max(use.below, 1);
        else if (units[at].slot === 1)
            use.above = Math.max(use.above, 1);
        else if (units[at].slot === 2)
            use.below = Math.max(use.below, 2);
    }
    return use;
}

// The bar of a span: {left, width, text, showLabel}. The text is "label · sub" when that fits, else the label, else the label cut
// short; a bar narrower than ~30 px carries no text (its hover card names it). `suffix` is the quiet part ("16 years", "lead").
function bar(span, start, ppy, endAt) {
    var from = span.from === null || span.from === undefined ? start : span.from;
    var left = x(from, start, ppy);
    var width = Math.max(4, x(span.to, start, ppy) - left - 3);
    var room = Math.floor((width - 38) / (CHAR_PX * 0.95));
    var label = span.label || "";
    var full = span.suffix ? label + " \u00b7 " + span.suffix : label;
    var text = room < 3 ? "" : full.length <= room ? full : label.length <= room ? label : abbreviate(label, room);
    return {left: left, width: width, text: text, showLabel: text.length > 0};
}

// The 5-year (or any) window: the content width for a viewport so that `years` years fill it.
function contentWidth(viewport, axisYears, years) {
    return years >= axisYears ? viewport : viewport * axisYears / years;
}

// Representative positions (0..1) for the collapsed row's mini strip: up to `max` dots spread over the lanes' items.
function strip(timeline, max) {
    var points = [];
    var lanes = timeline && timeline.lanes ? timeline.lanes : [];
    var span = Math.max(1e-6, timeline ? timeline.end - timeline.start : 1);
    for (var l = 0; l < lanes.length; l++) {
        var lane = lanes[l];
        var first = null;
        var last = null;
        for (var s = 0; s < lane.spans.length; s++) {
            if (lane.spans[s].kind === "bond")
                continue;
            var f = lane.spans[s].from === null ? timeline.start : lane.spans[s].from;
            if (first === null || f < first)
                first = f;
            if (last === null || lane.spans[s].to > last)
                last = lane.spans[s].to;
        }
        for (var m = 0; m < lane.marks.length; m++) {
            if (first === null || lane.marks[m].at < first)
                first = lane.marks[m].at;
            if (last === null || lane.marks[m].at > last)
                last = lane.marks[m].at;
        }
        if (first !== null)
            points.push({at: (first - timeline.start) / span, lane: lane.key});
        if (last !== null && last !== first)
            points.push({at: (last - timeline.start) / span, lane: lane.key});
    }
    points.sort(function (a, b) { return a.at - b.at; });
    return points.slice(0, max || 6);
}
