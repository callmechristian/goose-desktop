.pragma library
.import "style/GooseStyle.js" as GooseStyle

// The viewer's pure logic: no items, no I/O, so tests/qml/tst_viewer_*.qml can check all of it.
// Viewer.qml wires it. Sections: paths and urls, zoom and pan, navigation and removal, auto-hide,
// names, the info panel's wording, the grid's selection, settings, the open payload and the key map.

// ---- Paths and urls

// file:///a/b%20c.jpg for /a/b c.jpg: each segment is encoded, so '#' and '?' stay part of the name. A
// revision above 0 adds `?r=N`: Qt's pixmap cache keys on the URL, so a file rewritten under the same path (an
// Overwrite, and its undo) is only read again under a new URL. Qt turns a file URL into a path without its query.
function fileUrl(path, revision) {
    if (typeof path !== "string" || path.length === 0)
        return "";
    var url = "file://" + path.split("/").map(function (part) { return encodeURIComponent(part); }).join("/");
    return revision > 0 ? url + "?r=" + Math.floor(revision) : url;
}
function baseName(path) {
    var text = String(path || "");
    return text.slice(text.lastIndexOf("/") + 1);
}
function dirPath(path) {
    var text = String(path || "");
    var at = text.lastIndexOf("/");
    return at <= 0 ? "/" : text.slice(0, at);
}
function folderName(path) {
    var dir = dirPath(path);
    return dir === "/" ? "/" : baseName(dir);
}
// The length of a file name without its extension ("IMG_2041.jpg" -> 8; "a.tar.gz" -> 5; ".hidden" -> 7).
function stemLength(name) {
    var text = String(name || "");
    var dot = text.lastIndexOf(".");
    return dot <= 0 ? text.length : dot;
}
// Formats Qt shows through AnimatedImage (a still WebP too: it is one frame).
function isAnimatedKind(path) {
    return /\.(gif|webp|apng)$/i.test(String(path || ""));
}
// "" when `name` can be a new file name; "same" when it is the current one; else the reason.
function nameProblem(name, current) {
    var text = String(name === undefined || name === null ? "" : name);
    if (text.trim().length === 0)
        return "Type a name";
    if (text.indexOf("/") >= 0 || text.indexOf("\u0000") >= 0)
        return "A name can't contain /";
    if (text === "." || text === "..")
        return "Pick another name";
    if (text.length > 255)
        return "That name is too long";
    if (text === current)
        return "same";
    return "";
}

// ---- Zoom and pan
//
// The picture is centred in the viewport (vw x vh) at the offset `pan`, drawn at `scale` (1 = real
// size). A quarter-turn count (0..3) says whether its width and height swap on screen.

var ZOOM_MIN = 0.02;
var ZOOM_MAX = 32;
var LADDER = [0.02, 0.03, 0.05, 0.07, 0.1, 0.15, 0.2, 0.25, 0.33, 0.5, 0.67, 1, 1.5, 2, 3, 4, 6, 8, 12, 16, 24, 32];

function clampScale(scale) {
    var value = Number(scale);
    if (!isFinite(value) || value <= 0)
        return 1;
    return Math.max(ZOOM_MIN, Math.min(ZOOM_MAX, value));
}
function normalizeQuarter(quarter) {
    return ((Math.round(quarter) % 4) + 4) % 4;
}
function turned(quarter) {
    return normalizeQuarter(quarter) % 2 === 1;
}
// The picture's size on screen at scale 1.
function shownSize(natW, natH, quarter) {
    return turned(quarter) ? {w: natH, h: natW} : {w: natW, h: natH};
}
// Fit: the whole picture in the viewport, never bigger than real size (a small icon is not blown up).
function fitScale(natW, natH, vw, vh, quarter) {
    var size = shownSize(natW, natH, quarter);
    if (!(size.w > 0 && size.h > 0 && vw > 0 && vh > 0))
        return 1;
    return Math.min(1, vw / size.w, vh / size.h);
}
// What the picture is drawn at: fit and real size follow the viewport, a zoom keeps its number.
function effectiveScale(mode, zoom, natW, natH, vw, vh, quarter) {
    if (mode === "actual")
        return 1;
    if (mode === "zoom")
        return clampScale(zoom);
    return fitScale(natW, natH, vw, vh, quarter);
}
// Keeps the picture covering the viewport where it is bigger than it, centred where it is smaller.
function clampPan(pan, scale, natW, natH, vw, vh, quarter) {
    var size = shownSize(natW, natH, quarter);
    var room = function (shown, view) { return Math.max(0, (shown * scale - view) / 2); };
    var rx = room(size.w, vw);
    var ry = room(size.h, vh);
    return {x: Math.max(-rx, Math.min(rx, pan.x)), y: Math.max(-ry, Math.min(ry, pan.y))};
}
// Zooms from `scale` to `target` keeping the picture point under (px, py), in viewport coordinates,
// where it is. Returns {scale, pan}.
function zoomAt(scale, pan, target, px, py, natW, natH, vw, vh, quarter) {
    var next = clampScale(target);
    var rx = px - vw / 2;
    var ry = py - vh / 2;
    var ratio = next / scale;
    var moved = {x: rx - (rx - pan.x) * ratio, y: ry - (ry - pan.y) * ratio};
    return {scale: next, pan: clampPan(moved, next, natW, natH, vw, vh, quarter)};
}
// A wheel notch (angle delta 120) is a 1.2x step; a touchpad's small deltas scale smoothly.
function wheelFactor(angleDeltaY) {
    var delta = Math.max(-480, Math.min(480, Number(angleDeltaY) || 0));
    return Math.pow(1.2, delta / 120);
}
// The next stop of the zoom ladder above (direction > 0) or below the scale.
function stepScale(scale, direction) {
    var value = clampScale(scale);
    var at;
    if (direction > 0) {
        for (at = 0; at < LADDER.length; ++at)
            if (LADDER[at] > value * 1.005)
                return LADDER[at];
        return ZOOM_MAX;
    }
    for (at = LADDER.length - 1; at >= 0; --at)
        if (LADDER[at] < value / 1.005)
            return LADDER[at];
    return ZOOM_MIN;
}
// 0 and a double click: fit <-> real size.
function toggleMode(mode) {
    return mode === "fit" ? "actual" : "fit";
}
// "150", "150%", " 37,5 % " -> 1.5, 0.375; NaN for anything else. Out of range is clamped.
function parsePercent(text) {
    var cleaned = String(text === undefined || text === null ? "" : text).replace(/%/g, "").replace(",", ".").trim();
    if (!/^\d+(\.\d+)?$/.test(cleaned))
        return NaN;
    var value = Number(cleaned) / 100;
    return value > 0 ? clampScale(value) : NaN;
}
function percentLabel(scale) {
    var percent = scale * 100;
    return (percent < 10 && percent > 0 ? Math.round(percent * 10) / 10 : Math.round(percent)) + "%";
}
function rotateQuarter(quarter, direction) {
    return normalizeQuarter(quarter + (direction < 0 ? -1 : 1));
}
// Background cycle: dark, light, checkerboard.
var BACKGROUNDS = ["dark", "light", "checker"];
function nextBackground(current) {
    var at = BACKGROUNDS.indexOf(current);
    return BACKGROUNDS[(at + 1) % BACKGROUNDS.length];
}
function backgroundLabel(id) {
    return id === "light" ? "Light background" : id === "checker" ? "Checkerboard background" : "Dark background";
}

// ---- Navigation and removal

function clampIndex(index, count) {
    if (!(count > 0))
        return 0;
    var at = Math.round(Number(index));
    return isFinite(at) ? Math.max(0, Math.min(count - 1, at)) : 0;
}
// One step along the folder; it stops at the ends.
function stepIndex(index, count, delta) {
    return clampIndex(index + delta, count);
}
// The neighbours worth decoding ahead.
function preloadIndices(index, count) {
    var out = [];
    if (index + 1 < count) out.push(index + 1);
    if (index - 1 >= 0) out.push(index - 1);
    return out;
}
// The paths without those at `indices`.
function without(paths, indices) {
    var gone = {};
    indices.forEach(function (at) { gone[at] = true; });
    return paths.filter(function (path, at) { return !gone[at]; });
}
// Where the viewer lands after `removed` (original indices) went from a list of `count`: the next
// photo that is left (it slides into the same slot), else the last one before.
function indexAfterRemoval(index, count, removed) {
    var gone = {};
    removed.forEach(function (at) { gone[at] = true; });
    var before = 0;
    var target = -1;
    for (var at = 0; at < count; ++at) {
        if (gone[at])
            continue;
        if (at >= index && target < 0)
            target = before;
        before += 1;
    }
    if (target >= 0)
        return target;
    return Math.max(0, before - 1);
}
// Puts trashed photos back: [{path, index}] with their original indices, inserted in ascending order.
function restoreInto(paths, entries) {
    var out = paths.slice();
    entries.slice().sort(function (a, b) { return a.index - b.index; }).forEach(function (entry) {
        out.splice(Math.min(entry.index, out.length), 0, entry.path);
    });
    return out;
}
// "3 / 48", for the pill that stays when the controls hide.
function counter(index, count) {
    return count > 0 ? (index + 1) + " / " + count : "";
}

// ---- Showing and hiding the controls

// Are the controls on screen? What the owner chose (a click on the photo, the top bar's button, t), unless
// something forces them: a field being edited (rename, the zoom box) or the grid. No timer, no pointer.
function controlsShown(wanted, forced) {
    return !!(wanted || forced);
}

// ---- The info panel and the top bar

var DAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
var MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

// The date a photo was taken as a Date (local time), from "2026-11-08T17:42:10", "2026-11-08 17:42"
// or EXIF's "2026:11:08 17:42:10"; null when it is none of them.
function parseTaken(text) {
    var match = /^(\d{4})[-:](\d{2})[-:](\d{2})[T ](\d{2}):(\d{2})(?::(\d{2}))?/.exec(String(text || ""));
    if (!match)
        return null;
    var date = new Date(Number(match[1]), Number(match[2]) - 1, Number(match[3]), Number(match[4]), Number(match[5]), Number(match[6] || 0));
    return isNaN(date.getTime()) ? null : date;
}
function two(n) {
    return (n < 10 ? "0" : "") + n;
}
// "Sat 8 Nov, 17:42" (with the year when it isn't `now`'s: "Sat 8 Nov 2025, 17:42").
function takenShort(text, now) {
    var date = parseTaken(text);
    if (!date)
        return "";
    var year = now && now.getFullYear() !== date.getFullYear() ? " " + date.getFullYear() : "";
    return DAYS[date.getDay()] + " " + date.getDate() + " " + MONTHS[date.getMonth()] + year + ", " + two(date.getHours()) + ":" + two(date.getMinutes());
}
function takenLong(text) {
    var date = parseTaken(text);
    if (!date)
        return "";
    return DAYS[date.getDay()] + " " + date.getDate() + " " + MONTHS[date.getMonth()] + " " + date.getFullYear() + ", " + two(date.getHours()) + ":" + two(date.getMinutes());
}
function have(value) {
    return value !== undefined && value !== null && value !== "" && !(typeof value === "number" && !isFinite(value));
}
function exposureText(value) {
    if (!have(value))
        return "";
    if (typeof value === "string")
        return /s$/.test(value.trim()) ? value.trim() : value.trim() + " s";
    if (value <= 0)
        return "";
    if (value < 0.95)
        return "1/" + Math.round(1 / value) + " s";
    return (Math.round(value * 10) / 10) + " s";
}
function apertureText(value) {
    if (!have(value))
        return "";
    var number = Number(value);
    return isFinite(number) && number > 0 ? "f/" + (Math.round(number * 10) / 10) : String(value);
}
function megapixels(width, height) {
    var mp = width * height / 1000000;
    return mp >= 1 ? (mp < 10 ? mp.toFixed(1) : String(Math.round(mp))) + " MP" : "";
}
function formatName(mime) {
    var text = String(mime || "").toLowerCase();
    var map = {"image/jpeg": "JPEG", "image/png": "PNG", "image/gif": "GIF", "image/webp": "WebP", "image/bmp": "BMP",
               "image/tiff": "TIFF", "image/svg+xml": "SVG", "image/avif": "AVIF", "image/heic": "HEIC", "image/jxl": "JPEG XL"};
    if (map[text])
        return map[text];
    return text.indexOf("image/") === 0 ? text.slice(6).toUpperCase() : "";
}
function degrees(value, positive, negative) {
    var number = Number(value);
    if (!isFinite(number))
        return "";
    return (Math.round(Math.abs(number) * 100) / 100).toFixed(2) + "° " + (number >= 0 ? positive : negative);
}
function placeText(lat, lon) {
    var a = degrees(lat, "N", "S");
    var b = degrees(lon, "E", "W");
    return a && b ? a + ", " + b : "";
}
function placeUrl(lat, lon) {
    var a = Number(lat).toFixed(5);
    var b = Number(lon).toFixed(5);
    return "https://www.openstreetmap.org/?mlat=" + a + "&mlon=" + b + "#map=16/" + a + "/" + b;
}
// The panel's rows, only for what is there: [{label, value, link: "" | "folder" | "place"}].
function infoRows(info, path) {
    var rows = [];
    var data = info || {};
    var add = function (label, value, link) {
        if (value !== "" && value !== undefined && value !== null)
            rows.push({label: label, value: value, link: link || ""});
    };
    var taken = takenLong(data.taken);
    add("Taken", taken || (have(data.taken) ? String(data.taken) : ""));
    add("Camera", have(data.camera) ? String(data.camera) : "");
    add("Lens", have(data.lens) ? String(data.lens) : "");
    var settings = [];
    if (apertureText(data.fnumber)) settings.push(apertureText(data.fnumber));
    if (exposureText(data.exposure)) settings.push(exposureText(data.exposure));
    if (have(data.iso)) settings.push("ISO " + data.iso);
    if (have(data.focal)) settings.push(typeof data.focal === "number" ? (Math.round(data.focal * 10) / 10) + " mm" : String(data.focal));
    add("Settings", settings.join(" · "));
    if (data.width > 0 && data.height > 0) {
        var size = data.width + " × " + data.height;
        var mp = megapixels(data.width, data.height);
        add("Size", mp ? size + " · " + mp : size);
    }
    var file = [];
    var bytes = have(data.bytes) ? GooseStyle.bytes(data.bytes) : "";
    if (bytes) file.push(bytes);
    if (formatName(data.mime)) file.push(formatName(data.mime));
    if (have(data.profile)) file.push(String(data.profile));
    add("File", file.join(" · "));
    if (path)
        add("Folder", folderName(path), "folder");
    if (have(data.lat) && have(data.lon))
        add("Place", placeText(data.lat, data.lon), "place");
    return rows;
}
// "3 of 48 · 4032 × 3024 · 2.1 MB · Sat 8 Nov, 17:42": only the parts that are known.
function metaLine(index, count, info, natW, natH, now) {
    var parts = [];
    if (count > 1)
        parts.push((index + 1) + " of " + count);
    var data = info || {};
    var w = data.width > 0 ? data.width : natW;
    var h = data.height > 0 ? data.height : natH;
    if (w > 0 && h > 0)
        parts.push(w + " × " + h);
    var bytes = have(data.bytes) ? GooseStyle.bytes(data.bytes) : "";
    if (bytes)
        parts.push(bytes);
    var taken = takenShort(data.taken, now);
    if (taken)
        parts.push(taken);
    return parts.join(" · ");
}

// ---- The grid

var SORTS = [{id: "date", label: "Date taken"}, {id: "name", label: "Name"}, {id: "mtime", label: "Modified"}];
var TILE_SIZES = [96, 128, 160, 200, 256];
function sortIndex(id) {
    for (var at = 0; at < SORTS.length; ++at)
        if (SORTS[at].id === id)
            return at;
    return 0;
}
function stepTile(size, direction) {
    var at = TILE_SIZES.indexOf(size);
    if (at < 0) at = 2;
    return TILE_SIZES[Math.max(0, Math.min(TILE_SIZES.length - 1, at + (direction > 0 ? 1 : -1)))];
}
function gridColumns(width, tile, gap) {
    return Math.max(1, Math.floor((width + gap) / (tile + gap)));
}
function numeric(a, b) {
    return a - b;
}
// A click on tile `at`: a plain click selects only it, Ctrl toggles it, Shift selects the range from
// the anchor (with Ctrl it adds the range). Returns {selected: [indices ascending], anchor}.
function selectClick(selected, anchor, at, ctrl, shift) {
    var chosen = selected.slice();
    if (shift && anchor >= 0) {
        var low = Math.min(anchor, at);
        var high = Math.max(anchor, at);
        var range = [];
        for (var i = low; i <= high; ++i)
            range.push(i);
        if (ctrl)
            range.forEach(function (n) { if (chosen.indexOf(n) < 0) chosen.push(n); });
        else
            chosen = range;
        return {selected: chosen.sort(numeric), anchor: anchor};
    }
    if (ctrl) {
        var found = chosen.indexOf(at);
        if (found >= 0)
            chosen.splice(found, 1);
        else
            chosen.push(at);
        return {selected: chosen.sort(numeric), anchor: at};
    }
    return {selected: [at], anchor: at};
}
// The cursor after an arrow key in a grid of `columns`, kept inside the list.
function gridMove(cursor, key, columns, count) {
    var delta = key === "left" ? -1 : key === "right" ? 1 : key === "up" ? -columns : key === "down" ? columns : 0;
    var next = cursor + delta;
    if (key === "up" && next < 0)
        return cursor;
    if (key === "down" && next >= count)
        return cursor;
    return clampIndex(next, count);
}
function selectionLabel(count) {
    return count > 0 ? count + " selected" : "";
}
function photosLabel(count) {
    return count + (count === 1 ? " photo" : " photos");
}

// ---- Send to (Messenger, the phone, a new email)

// The three doors of Send to, in the order of the menu. `targets` is the helper's `send-targets` answer
// ({phone: {name} | null, gaggle: bool, email: bool}); null until it has answered, and then nothing is
// blocked (the helper refuses with the real words if it can't).
var SEND_KINDS = ["gaggle", "phone", "email"];
function sendReason(kind, targets) {
    if (!targets || typeof targets !== "object")
        return "";
    if (kind === "gaggle")
        return targets.gaggle === false ? "Gaggle isn't running" : "";
    if (kind === "phone")
        return !targets.phone ? "Your phone isn't connected. Open KDE Connect on it." : "";
    if (kind === "email")
        return targets.email === false ? "Mailgoose isn't installed" : "";
    return "";
}
// The row's own words next to its label while it is blocked (a menu row has no tooltip).
function sendNote(kind, targets) {
    if (sendReason(kind, targets).length === 0)
        return kind === "phone" && targets && targets.phone && targets.phone.name ? targets.phone.name : "";
    return kind === "gaggle" ? "Not running" : kind === "phone" ? "Not connected" : "Not installed";
}
function sendRows(targets) {
    return [
        {kind: "gaggle", text: "Gaggle conversation\u2026", icon: "message-circle"},
        {kind: "phone", text: "Your phone", icon: "smartphone"},
        {kind: "email", text: "New email", icon: "mail"}
    ].map(function (row) {
        row.reason = sendReason(row.kind, targets);
        row.note = sendNote(row.kind, targets);
        return row;
    });
}
// The act a Send to row raises: sendGaggle, sendPhone, sendEmail for the photo on screen; gridSendGaggle, ... for the grid's selection.
function sendAct(kind, grid) {
    return (grid ? "gridSend" : "send") + String(kind).charAt(0).toUpperCase() + String(kind).slice(1);
}
function sendKindName(kind) {
    return kind === "gaggle" ? "Gaggle" : kind === "phone" ? "your phone" : "Mailgoose";
}

// Text for a search: case and accents do not count ("jose" finds "José", "ana" finds "Ana María").
function foldText(text) {
    var value = String(text === undefined || text === null ? "" : text);
    if (typeof value.normalize === "function")
        value = value.normalize("NFD").replace(/[\u0300-\u036f]/g, "");
    return value.toLowerCase();
}
// The conversations whose name holds every word of the query, in their order.
function filterChats(chats, query) {
    var words = foldText(query).split(/\s+/).filter(function (word) { return word.length > 0; });
    if (!Array.isArray(chats))
        return [];
    if (words.length === 0)
        return chats.slice();
    return chats.filter(function (chat) {
        var name = foldText(chat.name);
        return words.every(function (word) { return name.indexOf(word) >= 0; });
    });
}
// The id of the row `delta` steps from the selected one (none selected: the first going down, the last going up);
// stays on the first or last row at the ends. "" for an empty list.
function moveChat(chats, selectedId, delta) {
    if (!Array.isArray(chats) || chats.length === 0)
        return "";
    var at = -1;
    for (var i = 0; i < chats.length; ++i)
        if (chats[i].id === selectedId)
            at = i;
    if (at < 0)
        return chats[delta < 0 ? chats.length - 1 : 0].id;
    return chats[Math.max(0, Math.min(chats.length - 1, at + (delta < 0 ? -1 : 1)))].id;
}
function isLetterChar(c) {
    return /[A-Za-z0-9\u00C0-\u024F\u0370-\u1FFF\u3040-\uD7FF]/.test(c);
}
// "Ana María" -> "AM", "Mum" -> "M", "Book club \ud83d\udcda" -> "BC"; "?" when there is no letter.
function initials(name) {
    var words = String(name || "").split(/\s+/).map(function (word) {
        for (var i = 0; i < word.length; ++i)
            if (isLetterChar(word.charAt(i)))
                return word.charAt(i).toUpperCase();
        return "";
    }).filter(function (letter) { return letter.length > 0; });
    if (words.length === 0)
        return "?";
    return words.length === 1 ? words[0] : words[0] + words[words.length - 1];
}
var NETWORK_NAMES = {whatsapp: "WhatsApp", telegram: "Telegram"};
// "WhatsApp", "Telegram" or "WhatsApp \u00b7 Telegram" (a network Messenger adds later shows its own name, capitalised).
function networksLabel(networks) {
    return (Array.isArray(networks) ? networks : []).map(function (id) {
        var name = String(id);
        return NETWORK_NAMES[name] || name.charAt(0).toUpperCase() + name.slice(1);
    }).join(" \u00b7 ");
}
// An ISO 8601 time ("2026-11-20T09:14:05.123456789Z", with or without an offset) as milliseconds, NaN when it is not one.
function isoMs(text) {
    var match = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d+)?(Z|[+-]\d{2}:\d{2})?$/.exec(String(text || ""));
    if (!match)
        return NaN;
    var ms = Date.UTC(Number(match[1]), Number(match[2]) - 1, Number(match[3]), Number(match[4]), Number(match[5]), Number(match[6]));
    var zone = match[7];
    if (zone && zone !== "Z")
        ms -= (zone.charAt(0) === "-" ? -1 : 1) * (Number(zone.slice(1, 3)) * 60 + Number(zone.slice(4, 6))) * 60000;
    return ms;
}
// How long ago a conversation was last written to, in a few characters: "now", "5 min", "3 h", "Yesterday",
// "Tue" (within the week), "12 Nov" (with the year when it isn't `now`'s). "" when the time is unknown.
function relativeTime(iso, now) {
    var then = isoMs(iso);
    if (isNaN(then))
        return "";
    var current = now instanceof Date ? now : new Date();
    var diff = current.getTime() - then;
    if (diff < 60000)
        return "now";
    if (diff < 3600000)
        return Math.floor(diff / 60000) + " min";
    if (diff < 86400000)
        return Math.floor(diff / 3600000) + " h";
    if (diff < 172800000)
        return "Yesterday";
    var date = new Date(then);
    if (diff < 6 * 86400000)
        return DAYS[date.getDay()];
    return date.getDate() + " " + MONTHS[date.getMonth()] + (date.getFullYear() !== current.getFullYear() ? " " + date.getFullYear() : "");
}
// What the toast says after a send: "Sent to Ana", "Sent 3 photos to Ana".
function sentText(count, name) {
    return "Sent " + (count === 1 ? "" : count + " photos ") + "to " + name;
}
// Mail's own limit (its MAX_ATTACHMENTS): one more and it refuses after the viewer said "Opening a new email".
var EMAIL_MAX_FILES = 50;
function emailTooMany(count) {
    return count > EMAIL_MAX_FILES ? "A new email can take at most " + EMAIL_MAX_FILES + " files." : "";
}
// A message Messenger still holds when the wait ended is on its way, not failed (the core sends it exactly once): a neutral
// toast, never "Couldn't". "Messenger is still sending it to Ana"; "Sent 2 of 3 to Ana, the rest is still on its way".
function queuedText(sent, total, name) {
    if (sent === 0)
        return "Gaggle is still sending " + (total === 1 ? "it" : "them") + " to " + name;
    return "Sent " + sent + " of " + total + " to " + name + ", the rest is still on its way";
}
var STOPPED_TEXT = "That took too long.";           // HelperJob's own words when the viewer's limit stopped the helper
var GAGGLE_UNCONFIRMED = "Gaggle didn't confirm the send. Check the chat before sending again.";
var GAGGLE_MAYBE_SENT = "Gaggle may have sent some of them. Check the chat before sending again.";
var PHONE_UNCONFIRMED = "Your phone didn't confirm in time. The files may still arrive.";
// The toast for a finished `gaggle-send` reply ({code, data, error}): {text, tone}. A send that was stopped, or that the
// core never confirmed, may have gone: its words never say "Couldn't" (that invites a second send).
function gaggleOutcome(reply, name) {
    var data = reply ? reply.data : null;
    var error = reply && reply.error ? String(reply.error) : "";
    if (reply && reply.code === 0 && data && typeof data.total === "number") {
        var queued = typeof data.queued === "number" ? data.queued : 0;
        if (data.sent + queued === data.total)
            return queued > 0 ? {text: queuedText(data.sent, data.total, name), tone: "neutral"}
                              : {text: sentText(data.total, name), tone: "success"};
    }
    if (error === STOPPED_TEXT)
        return {text: GAGGLE_MAYBE_SENT, tone: "neutral"};
    if (error === GAGGLE_UNCONFIRMED)
        return {text: error, tone: "neutral"};
    var partial = /^Sent (\d+) of (\d+)\. (.*)$/.exec(error);
    if (partial)
        return {text: "Sent " + partial[1] + " of " + partial[2] + " to " + name + ": " + partial[3], tone: "danger"};
    return {text: error.length > 0 ? "Couldn't send to " + name + ": " + error : "Couldn't send to " + name, tone: "danger"};
}
// The same for `phone-send`: KDE Connect that did not confirm in time may still deliver the files.
function phoneOutcome(reply, count, name) {
    var error = reply && reply.error ? String(reply.error) : "";
    if (reply && reply.code === 0)
        return {text: sentText(count, name), tone: "success"};
    if (error === STOPPED_TEXT || error === PHONE_UNCONFIRMED)
        return {text: PHONE_UNCONFIRMED, tone: "neutral"};
    return {text: error.length > 0 ? "Couldn't send to your phone: " + error : "Couldn't send to your phone", tone: "danger"};
}

// ---- Settings (~/.local/state/goose-viewer/settings.json)

function cleanSettings(raw) {
    var data = raw && typeof raw === "object" ? raw : {};
    var whole = function (value, low, high, fallback) {
        var n = Math.round(Number(value));
        return isFinite(n) && n >= low && n <= high ? n : fallback;
    };
    return {
        width: whole(data.width, 360, 8000, 0),
        height: whole(data.height, 280, 8000, 0),
        background: BACKGROUNDS.indexOf(data.background) >= 0 ? data.background : "dark",
        sort: SORTS.some(function (sort) { return sort.id === data.sort; }) ? data.sort : "date",
        tile: TILE_SIZES.indexOf(data.tile) >= 0 ? data.tile : 160,
        controls: data.controls !== false
    };
}

// ---- Opening: the IPC payload

// {"paths": [...], "index": 0} -> {paths, index}, or null when it isn't a list of absolute paths.
function parseOpen(text) {
    var data = null;
    try {
        data = JSON.parse(text);
    } catch (error) {
        return null;
    }
    if (!data || typeof data !== "object" || !Array.isArray(data.paths) || data.paths.length === 0)
        return null;
    for (var at = 0; at < data.paths.length; ++at) {
        var path = data.paths[at];
        if (typeof path !== "string" || path.charAt(0) !== "/" || path.indexOf("\u0000") >= 0)
            return null;
    }
    var index = data.index === undefined ? 0 : data.index;
    if (typeof index !== "number" || index !== Math.floor(index) || index < 0 || index >= data.paths.length)
        return null;
    return {paths: data.paths, index: index};
}

// ---- Keys
//
// route() turns a key press into the name of an action; Viewer.qml's act() runs it. `ev` is
// {key, ctrl, shift, alt}; `ctx` is {mode: "view" | "grid" | "edit", editing, animated}. In edit mode the keys
// are the Edit screen's alone (editRoute); nothing navigates. Qt's key codes are
// written out so this file needs no Qt object (the test compares them with Qt.Key_*).

var KEY = {Escape: 0x01000000, Backspace: 0x01000003, Return: 0x01000004, Enter: 0x01000005, Delete: 0x01000007,
           Home: 0x01000010, End: 0x01000011, Left: 0x01000012, Up: 0x01000013, Right: 0x01000014, Down: 0x01000015,
           PageUp: 0x01000016, PageDown: 0x01000017, F2: 0x01000031, F11: 0x0100003a,
           Space: 0x20, Plus: 0x2b, Minus: 0x2d, Slash: 0x2f, Equal: 0x3d, Question: 0x3f, Underscore: 0x5f,
           Num0: 0x30, Num1: 0x31, Num2: 0x32, Num3: 0x33, Num4: 0x34, A: 0x41, B: 0x42, C: 0x43, E: 0x45, F: 0x46,
           G: 0x47, H: 0x48, I: 0x49, P: 0x50, Q: 0x51, R: 0x52, S: 0x53, T: 0x54, X: 0x58, Y: 0x59, Z: 0x5a};

function route(ev, ctx) {
    var key = ev.key;
    var ctrl = !!ev.ctrl;
    var shift = !!ev.shift;
    var grid = !!ctx && ctx.mode === "grid";
    if (ctx && ctx.editing)
        return "";
    if (ev.alt)
        return "";
    if (ctx && ctx.mode === "edit")
        return editRoute(ev);
    if (key === KEY.Escape)
        return "escape";
    if (ctrl && !shift && key === KEY.Z)
        return "undo";
    if (ctrl && !shift && key === KEY.C)
        return grid ? "gridCopy" : "copyImage";
    if (ctrl && shift && key === KEY.C)
        return "copyPath";
    if (ctrl && key === KEY.A && grid)
        return "gridSelectAll";
    if (ctrl && key === KEY.Num0 && !grid)
        return "fit";
    if (ctrl && key !== KEY.Plus && key !== KEY.Equal && key !== KEY.Minus)
        return "";
    if (key === KEY.Question || (key === KEY.Slash && shift))
        return "help";
    if (key === KEY.Delete)
        return grid ? "gridTrash" : "trash";
    if (key === KEY.Q && !shift)
        return "hide";
    if (key === KEY.G && !shift)
        return "grid";
    if (grid) {
        switch (key) {
        case KEY.Left: return shift ? "gridExtendLeft" : "gridLeft";
        case KEY.Right: return shift ? "gridExtendRight" : "gridRight";
        case KEY.Up: return shift ? "gridExtendUp" : "gridUp";
        case KEY.Down: return shift ? "gridExtendDown" : "gridDown";
        case KEY.Home: return "gridFirst";
        case KEY.End: return "gridLast";
        case KEY.Return: case KEY.Enter: return "gridOpen";
        case KEY.Space: return "gridToggle";
        case KEY.Plus: case KEY.Equal: return "tileBigger";
        case KEY.Minus: case KEY.Underscore: return "tileSmaller";
        default: return "";
        }
    }
    switch (key) {
    case KEY.F2:
        return "rename";
    case KEY.Left: case KEY.PageUp: case KEY.Backspace:
        return "prev";
    case KEY.Right: case KEY.PageDown:
        return "next";
    case KEY.Home:
        return "first";
    case KEY.End:
        return "last";
    case KEY.Space:
        return ctx && ctx.animated ? "pause" : "next";
    case KEY.Plus: case KEY.Equal:
        return "zoomIn";
    case KEY.Minus: case KEY.Underscore:
        return "zoomOut";
    case KEY.Num1:
        return "actual";
    case KEY.Num0:
        return "toggleFit";
    case KEY.F: case KEY.F11:
        return "fullscreen";
    case KEY.R:
        return shift ? "rotateLeft" : "rotateRight";
    case KEY.H:
        return "flip";
    case KEY.B:
        return "background";
    case KEY.I:
        return "info";
    case KEY.T:
        return "toggleControls";
    case KEY.C:
        return shift ? "" : "crop";
    case KEY.E:
        return shift ? "" : "markup";
    default:
        return "";
    }
}

// The keys of the Edit screen: tools and inks (the name carries its argument after a colon, "editTool:arrow", which
// act() splits), undo and redo, Save copy and Esc (which finishes the text being typed, else asks to cancel).
// Only reached while no field is being typed in: a text field gets its keys itself.
var EDIT_TOOL_KEYS = {};
EDIT_TOOL_KEYS[KEY.C] = "editTool:crop";
EDIT_TOOL_KEYS[KEY.A] = "editTool:arrow";
EDIT_TOOL_KEYS[KEY.B] = "editTool:box";
EDIT_TOOL_KEYS[KEY.P] = "editTool:pen";
EDIT_TOOL_KEYS[KEY.H] = "editTool:highlighter";
EDIT_TOOL_KEYS[KEY.T] = "editTool:text";
EDIT_TOOL_KEYS[KEY.X] = "editTool:blur";
EDIT_TOOL_KEYS[KEY.Num1] = "editInk:ember";
EDIT_TOOL_KEYS[KEY.Num2] = "editInk:red";
EDIT_TOOL_KEYS[KEY.Num3] = "editInk:yellow";
EDIT_TOOL_KEYS[KEY.Num4] = "editInk:white";
function editRoute(ev) {
    var key = ev.key;
    if (key === KEY.Escape)
        return "editEscape";
    if (ev.ctrl) {
        if (key === KEY.Z)
            return ev.shift ? "editRedo" : "editUndo";
        if (key === KEY.Y && !ev.shift)
            return "editRedo";
        if (key === KEY.S && !ev.shift)
            return "editSave";
        return "";
    }
    if (ev.shift)
        return "";
    return EDIT_TOOL_KEYS[key] || "";
}

// The key each action shows in menus and tooltips (GooseKbd text), one place for all of them.
var KEYS = {
    prev: "Left", next: "Right", first: "Home", last: "End", fit: "Ctrl+0", toggleFit: "0", actual: "1",
    zoomIn: "+", zoomOut: "-", fullscreen: "F", background: "B", rotateRight: "R", rotateLeft: "Shift+R", flip: "H",
    copyImage: "Ctrl+C", copyPath: "Ctrl+Shift+C", rename: "F2", trash: "Del", undo: "Ctrl+Z", info: "I", grid: "G",
    toggleControls: "T", help: "?", pause: "Space", escape: "Esc", hide: "Q",
    crop: "C", markup: "E", editUndo: "Ctrl+Z", editRedo: "Ctrl+Shift+Z", editSave: "Ctrl+S", editCancel: "Esc"
};
