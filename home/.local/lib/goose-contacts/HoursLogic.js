.pragma library

// Opening hours (CONTACTS-HUB.md 12.1) in plain JS: a week is seven lists of "HH:MM-HH:MM" ranges, Monday first (the registry's
// `hours` type). The strip, the editor and the "open now" line all work on this shape.

var DAYS = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
var LONG_DAYS = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"];

function emptyWeek() {
    return [[], [], [], [], [], [], []];
}

function weekOf(value) {
    var week = emptyWeek();
    if (!value || value.length !== 7)
        return week;
    for (var day = 0; day < 7; day++) {
        var ranges = value[day] || [];
        for (var at = 0; at < ranges.length; at++)
            week[day].push(String(ranges[at]));
    }
    return week;
}

function filled(week) {
    for (var day = 0; day < 7; day++) {
        if (week[day] && week[day].length)
            return true;
    }
    return false;
}

// "09:30" gives 570; "24:00" gives 1440; anything else -1.
function minutes(text) {
    var match = /^(\d{1,2}):(\d{2})$/.exec(String(text));
    if (!match)
        return -1;
    var hour = parseInt(match[1], 10);
    var minute = parseInt(match[2], 10);
    if (minute > 59 || hour > 24 || (hour === 24 && minute > 0))
        return -1;
    return hour * 60 + minute;
}

function clock(total) {
    var hour = Math.floor(total / 60);
    var minute = total % 60;
    return (hour < 10 ? "0" : "") + hour + ":" + (minute < 10 ? "0" : "") + minute;
}

// {from, to} in minutes of one "HH:MM-HH:MM"; null when it is not one. to <= from means it runs past midnight.
function parseRange(text) {
    var parts = String(text).split("-");
    if (parts.length !== 2)
        return null;
    var from = minutes(parts[0]);
    var to = minutes(parts[1]);
    if (from < 0 || to < 0 || from === to || from >= 1440)
        return null;
    return {from: from, to: to};
}

// The bars to draw per day: [[{from, to, carried}] x 7], minutes 0..1440. A range past midnight is cut at the end of its day and
// carried into the start of the next one (carried: true).
function segments(week) {
    var days = [[], [], [], [], [], [], []];
    for (var day = 0; day < 7; day++) {
        var ranges = week[day] || [];
        for (var at = 0; at < ranges.length; at++) {
            var range = parseRange(ranges[at]);
            if (!range)
                continue;
            if (range.to > range.from) {
                days[day].push({from: range.from, to: range.to, carried: false});
            } else {
                days[day].push({from: range.from, to: 1440, carried: false});
                if (range.to > 0)
                    days[(day + 1) % 7].push({from: 0, to: range.to, carried: true});
            }
        }
    }
    return days;
}

// Monday-first index of a JS Date's day.
function dayIndex(date) {
    return (date.getDay() + 6) % 7;
}

// Is the business open at `date`, and until / from when. {state: "open"|"closed"|"unknown", text}
function status(week, date) {
    if (!filled(week))
        return {state: "unknown", text: "Hours unknown"};
    var bars = segments(week);
    var today = dayIndex(date);
    var now = date.getHours() * 60 + date.getMinutes();
    var list = bars[today];
    for (var at = 0; at < list.length; at++) {
        if (now >= list[at].from && now < list[at].to) {
            var end = list[at].to;
            if (end >= 1440) {
                var next = bars[(today + 1) % 7].filter(function (bar) { return bar.from === 0 && bar.carried; });
                if (next.length)
                    end = next[0].to;
            }
            return {state: "open", text: "Open until " + (end >= 1440 ? "24:00" : clock(end))};
        }
    }
    for (var step = 0; step < 8; step++) {
        var day = (today + step) % 7;
        var starts = bars[day].filter(function (bar) { return !bar.carried && (step > 0 || bar.from > now); }).map(function (bar) { return bar.from; });
        if (starts.length) {
            starts.sort(function (a, b) { return a - b; });
            return {state: "closed", text: "Closed · opens " + (step === 0 ? "" : step === 1 ? "tomorrow " : DAYS[day] + " ") + clock(starts[0])};
        }
    }
    return {state: "closed", text: "Closed"};
}

// "Mon-Fri 09:00-18:00 · Sat 10:00-14:00", days with the same hours joined.
function summary(week) {
    var groups = [];
    var start = 0;
    for (var day = 1; day <= 7; day++) {
        if (day === 7 || JSON.stringify(week[day]) !== JSON.stringify(week[start])) {
            if (week[start].length)
                groups.push((day - 1 === start ? DAYS[start] : DAYS[start] + "-" + DAYS[day - 1]) + " " + week[start].join(", "));
            start = day;
        }
    }
    return groups.join(" · ");
}

// Presets for the editor.
function preset(name) {
    var week = emptyWeek();
    if (name === "weekdays") {
        for (var day = 0; day < 5; day++)
            week[day] = ["09:00-18:00"];
    } else if (name === "daily") {
        for (var each = 0; each < 7; each++)
            week[each] = ["09:00-18:00"];
    } else if (name === "always") {
        for (var all = 0; all < 7; all++)
            week[all] = ["00:00-24:00"];
    }
    return week;
}

function setDay(week, day, ranges) {
    var next = weekOf(week);
    next[day] = ranges.slice();
    return next;
}

// Copy one day's hours onto others (the editor's "same as Monday").
function copyDay(week, from, targets) {
    var next = weekOf(week);
    for (var at = 0; at < targets.length; at++)
        next[targets[at]] = next[from].slice();
    return next;
}

// Is a typed "09:00-18:00" fit to store?
function validRange(text) {
    return parseRange(String(text).replace(/\s+/g, "")) !== null;
}

function normalizeRange(text) {
    var range = parseRange(String(text).replace(/\s+/g, ""));
    return range ? clock(range.from) + "-" + clock(range.to) : "";
}
