.pragma library

// GoOSe / Ember legacy token mirror, plus the shared time wording (relativeTime,
// midSentence, duration, shortDate at the end) and the machine-number formatters (bytes,
// rate, percent, frequency). New UI reads Theme.qml for tokens; this file keeps
// the names older files use, with Theme's values. It is also symlinked into
// directories that cannot import Theme (the desktop shell), so it stays plain JS.
// Kit importers reach it as the GooseStyle namespace (qmldir), like Characters.
var background = "#0B0C0D";     // Theme.bg
var surface = "#121517";        // Theme.surface
var raised = "#1C2023";         // hover/selected fill on a surface (= Theme.hoverTint over surface)
var border = "#252A2E";         // opaque hairline on a surface (= Theme.line over surface)
var text = "#EEEAE4";           // Theme.text
var muted = "#A6ACA9";          // Theme.textMuted
var quiet = "#88908E";          // legacy tertiary text (4.4:1+ on legacy fills); new UI uses Theme.textSubtle
var accent = "#D98B5F";         // Theme.accent
var focus = "#E8A477";          // Theme.focus / Theme.accentText
var red = "#F2889B";            // Theme.danger
var green = "#A8B99A";          // Theme.success
var blue = "#9AADB8";           // Theme.info
var font = "Adwaita Sans";
var mono = "Adwaita Mono";
// Compact panel inset (Theme.s3); roomy panels use Theme.s4.
var windowPadding = 12;
var controlPadding = 8;
var sectionGap = 8;
var itemGap = 4;
// Compositor window rounding (Theme.radiusWindow); inner controls keep their own radius.
var radius = 10;
var windowRadius = radius;
var panelRadius = radius;
var dockSurface = "#121517";

// Shared interaction tones; keyboard focus is the 2px Theme.focus ring colour.
var pressed = "#262B2F";        // = Theme.pressTint over a surface
var keyboardFocus = "#E8A477";  // Theme.focus

// Menus and popups use Theme.radiusLg; legacy rows keep their 40px rhythm.
var menuRadius = 12;
var controlRadius = 8;
var rowHeight = 40;
var menuPadding = 12;
var rowGap = 4;

// Theme mirrors for files that cannot import Theme (#AARRGGBB for translucent lines).
var overlay = "#1A1E21";        // Theme.overlay: popups, menus, tooltips
var line = "#13EEEAE4";         // Theme.line (7.5% warm white)
var lineStrong = "#21EEEAE4";   // Theme.lineStrong (13% warm white)
var subtle = "#7D8583";         // Theme.textSubtle

// ---- Times and durations: one wording on every surface (History, notifications, agents,
// Nest, stats, goals). Plain JS, so the shell can use it too.
//     relativeTime(epochSeconds, nowMs, {ago, midSentence})
//                                                "Now", "5 min", "3 h", "2 d", then "Sep 26"
//     midSentence(text)                          "Just now" -> "just now", "In 5 min" -> "in 5 min"
//     duration(seconds)                          "45 s", "1 min 30 s", "1 h 5 min", "2 d 3 h"
//     shortDate(epochSeconds, nowMs)             "Sep 26"; "Sep 26, 2025" in another year
//     clockTime(epochSeconds, {seconds})         "14:02"; "14:02:09" with seconds (24 h, viewer's time zone)
// Pass a ticking clock as nowMs (a property the view updates), so bindings refresh.

var MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

// Epoch milliseconds from seconds (or a Date); NaN for nothing, zero or junk.
function _moment(epochSeconds) {
    if (epochSeconds === null || epochSeconds === undefined || epochSeconds === "")
        return NaN;
    var ms = typeof epochSeconds === "object" && typeof epochSeconds.getTime === "function"
             ? epochSeconds.getTime() : Number(epochSeconds) * 1000;
    return isFinite(ms) && ms > 0 ? ms : NaN;
}

function _clock(nowMs) {
    var now = nowMs === null || nowMs === undefined || nowMs === "" ? NaN : Number(nowMs);
    return isFinite(now) ? now : Date.now();
}

// A calendar date: "Sep 26", with the year when it isn't the current one ("Sep 26, 2025").
function shortDate(epochSeconds, nowMs) {
    var at = _moment(epochSeconds);
    if (!isFinite(at))
        return "";
    var date = new Date(at);
    var text = MONTHS[date.getMonth()] + " " + date.getDate();
    return date.getFullYear() === new Date(_clock(nowMs)).getFullYear() ? text : text + ", " + date.getFullYear();
}

// A time of day, 24-hour in the viewer's time zone: "14:02", or "14:02:09" with options.seconds.
// For a moment that has a place on today's clock (when a service last started, a timer's next
// run), where relativeTime would say "3 h". Empty for nothing, zero or junk.
function clockTime(epochSeconds, options) {
    var at = _moment(epochSeconds);
    if (!isFinite(at))
        return "";
    var date = new Date(at);
    var two = function (n) { return n < 10 ? "0" + n : String(n); };
    var text = two(date.getHours()) + ":" + two(date.getMinutes());
    return options && options.seconds ? text + ":" + two(date.getSeconds()) : text;
}

// When something happened, for list meta and running text:
//   under a minute "Now" · "5 min" · "3 h" · "2 d" (under a week) · then shortDate ("Sep 26").
//   options.ago adds "ago" for running text: "Just now", "5 min ago", "3 h ago" (a date never
//   takes it). A moment ahead reads "In 5 min", "In 3 h", "In 2 d". Units floor: 59 s is "Now".
//   options.midSentence words it for after other words, as midSentence() does:
//   "Last report " + relativeTime(t, now, {ago: true, midSentence: true}) is "Last report just
//   now", "Last report 5 min ago" or "Last report Sep 26".
// Empty for nothing, zero or junk.
function relativeTime(epochSeconds, nowMs, options) {
    var at = _moment(epochSeconds);
    if (!isFinite(at))
        return "";
    var ago = !!(options && options.ago);
    var seconds = Math.round((_clock(nowMs) - at) / 1000);
    var span = Math.abs(seconds);
    var text;
    if (span < 60) {
        text = ago ? "Just now" : "Now";
    } else if (span >= 7 * 86400) {
        text = shortDate(epochSeconds, nowMs);
    } else {
        var amount = span < 3600 ? Math.floor(span / 60) + " min"
                   : span < 86400 ? Math.floor(span / 3600) + " h"
                   : Math.floor(span / 86400) + " d";
        text = seconds < 0 ? "In " + amount : ago ? amount + " ago" : amount;
    }
    return options && options.midSentence ? midSentence(text) : text;
}

// relativeTime's wording after other words: the first word that only starts a sentence is
// lowered ("Just now" -> "just now", "In 5 min" -> "in 5 min", "Now" -> "now"), while "5 min ago"
// and a date ("Sep 26") stay as they are, and so does any other text (a raw value a view shows
// when it can't read a time). For text you already have:
//     "Last seen " + GooseStyle.midSentence(stamp(value))
// Empty for nothing.
function midSentence(text) {
    return String(text || "").replace(/^(Just|In|Now)\b/, function (word) { return word.toLowerCase(); });
}

// How long something took or has run: "45 s", "1 min 30 s", "5 min", "1 h 5 min", "2 d 3 h".
// Two units at most, the smaller one rounded and left out when zero (never "1 h 60 min").
// Empty for nothing, a negative or junk.
function duration(seconds) {
    if (seconds === null || seconds === undefined || seconds === "")
        return "";
    var value = Number(seconds);
    if (!isFinite(value) || value < 0)
        return "";
    var total = Math.round(value);
    if (total < 60)
        return total + " s";
    if (total < 3600) {
        var rest = total % 60;
        return Math.floor(total / 60) + " min" + (rest ? " " + rest + " s" : "");
    }
    var minutes = Math.round(total / 60);
    if (minutes < 24 * 60) {
        var minutesLeft = minutes % 60;
        return Math.floor(minutes / 60) + " h" + (minutesLeft ? " " + minutesLeft + " min" : "");
    }
    var hours = Math.round(total / 3600);
    var hoursLeft = hours % 24;
    return Math.floor(hours / 24) + " d" + (hoursLeft ? " " + hoursLeft + " h" : "");
}

// ---- Sizes, rates, percentages and clock speeds: one wording for the Task Manager's tables,
// graphs and meters, and anywhere else a machine number shows. Each gives "" for nothing, a
// negative, NaN, Infinity or junk, so a view hides the value (never a dash).
//     bytes(n)        "0 B", "512 B", "1.4 KB", "9.6 GB", "64 GB"   (base 1024; one decimal below 10, whole from 10)
//     rate(n)         "1.2 MB/s"                                     (bytes per second)
//     percent(x)      "0%", "0.4%", "12%"                            (x is already a percentage, 0..100)
//     frequency(mhz)  "800 MHz", "2.1 GHz"

// A non-negative finite number, or NaN for nothing, a negative or junk (a boolean is junk).
function _count(value) {
    if (value === null || value === undefined || value === "" || typeof value === "boolean")
        return NaN;
    if (typeof value !== "number" && typeof value !== "string")
        return NaN;
    var n = Number(value);
    return isFinite(n) && n >= 0 ? n : NaN;
}

// One decimal below 10, whole numbers from 10 up ("9.6", "10", "64"); a decimal that rounds
// up to 10 reads whole.
function _figure(value) {
    if (value < 10) {
        var tenth = Math.round(value * 10) / 10;
        if (tenth < 10)
            return tenth.toFixed(1);
    }
    return String(Math.round(value));
}

var BYTE_UNITS = ["B", "KB", "MB", "GB", "TB"];

function bytes(n) {
    var value = _count(n);
    if (!isFinite(value))
        return "";
    var unit = 0;
    while (unit < BYTE_UNITS.length - 1 && Math.round(value) >= 1024) {
        value /= 1024;
        unit += 1;
    }
    return (unit === 0 ? String(Math.round(value)) : _figure(value)) + " " + BYTE_UNITS[unit];
}

function rate(n) {
    var size = bytes(n);
    return size.length > 0 ? size + "/s" : "";
}

function percent(x) {
    var value = _count(x);
    if (!isFinite(value))
        return "";
    return (value < 0.05 ? "0" : _figure(value)) + "%";
}

function frequency(mhz) {
    var value = _count(mhz);
    if (!isFinite(value))
        return "";
    return Math.round(value) < 1000 ? Math.round(value) + " MHz" : _figure(value / 1000) + " GHz";
}

// ---- Chart helpers (GooseSparkline and GooseHistoryGraph use them; plain JS, so a test can too).
//     niceCeiling(value, binary)   the smallest round step at or above value: 1, 2, 5 x 10^k
//                                  (binary: steps of a 1024 decade, "500 KB" then "1.0 MB", for byte values)
//     chartPoints(values, capacity, max, x, y, w, h)
//                                  [{x, y}] for the newest `capacity` values, the newest on the right
//                                  edge of the box; a value is clamped to 0..max, junk reads 0

var DECIMAL_STEPS = [1, 2, 5, 10];
var BINARY_STEPS = [1, 2, 5, 10, 20, 50, 100, 200, 500, 1024];

function niceCeiling(value, binary) {
    var v = Number(value);
    if (!isFinite(v) || v <= 0)
        return 1;
    var base = binary ? 1024 : 10;
    if (binary && v < 1)
        return 1;
    var unit = Math.pow(base, Math.floor(Math.log(v) / Math.log(base) + 1e-12));
    var steps = binary ? BINARY_STEPS : DECIMAL_STEPS;
    for (var i = 0; i < steps.length; ++i) {
        if (steps[i] * unit >= v * (1 - 1e-12))
            return steps[i] * unit;
    }
    return steps[steps.length - 1] * unit;
}

function chartPoints(values, capacity, max, x, y, w, h) {
    var list = values || [];
    var slots = Math.max(2, Math.round(capacity) || 2);
    var count = Math.min(list.length, slots);
    var first = list.length - count;
    var scale = max > 0 ? max : 1;
    var step = w / (slots - 1);
    var out = [];
    for (var i = 0; i < count; ++i) {
        var raw = Number(list[first + i]);
        var v = isFinite(raw) ? Math.max(0, Math.min(scale, raw)) : 0;
        out.push({x: x + w - (count - 1 - i) * step, y: y + h - v / scale * h});
    }
    return out;
}
