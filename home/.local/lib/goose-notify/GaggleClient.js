.pragma library

// Messenger's local HTTP API as quick reply needs it: GET /v1/quick, GET /v1/quick/lines and POST /v1/send,
// plus the URL of a person's photo. Plain functions and no state: QuickReply.qml owns the connection
// (api.json), the list and the drafts.
//
// Privacy: nothing here logs. The token, the names and the message lines go nowhere but the
// requests (the token only to the loopback address api.json names, and only in a header: a URL
// an Image loads is logged whole by Qt when the load fails, so photos carry a signature, below).
//
// The wire shapes (contract section 6):
//   GET /v1/quick?hours=3&limit=8&lines=12 -> {items: [QuickItem]}
//     QuickItem {key: "person:12" | "chat:5", type: "person" | "group", person_id?, chat_id?, name,
//                avatar_thumb?: "/v1/media/<id>/thumbnail?size=96&sig=<hex>", networks: ["whatsapp", ...],
//                reply_network, unread, last_at, last_incoming_at?, recent: [QuickLine],
//                recent_more?: bool}   (recent_more: older live lines exist beyond recent)
//     QuickLine {id: int, from_me, sender?, text, at, kind: "text" | "voice" | "image" | ... | "system",
//                network: "whatsapp" | "telegram",
//                status?: "pending" | "sent" | "delivered" | "read" | "played" | "failed"  (only on from_me lines),
//                error?: string (only with failed; never logged), played_at?, edited?: bool,
//                unread?: bool (incoming, newer than the chat's read pointer)}
//       `lines=N` (default 3, 1..30) is how many of them recent holds, oldest first; media as words.
//       An OLD core has no id, kind, network, status or lines=: every field here reads as its default.
//   GET /v1/quick/lines?key=person:12|chat:5&before=<message id>&limit=N   (limit default 20, 1..50)
//     -> 200 {key, lines: [QuickLine] oldest first, has_more: bool}; omit before for the newest page.
//        400 bad key, before or scope; 404 unknown or hidden conversation or unknown before id. An OLD core
//        answers a text/plain 404 with no JSON error body: that is "no history on this core" (result.unsupported).
//   POST /v1/send {request_id, person_id | chat_id, network, text, mark_read: true}
//     -> 200/201 with the stored message ({id, status: "pending", sent_at, ...}; a repeated request_id answers
//        200 with the FIRST message and the same id); a failure after queueing arrives later as the line's
//        status "failed", so an error here is a request error only (bad target, network not linked, core down).

var HOURS = 3;
var LIMIT = 8;
// The lines the card shows (the last ones of the thread), and how many lines the list asks the core for (the
// thread under the card is read from them; older ones come one page at a time from /v1/quick/lines).
var MAX_LINES = 3;
var LINES = 12;
var STATUSES = ["pending", "sent", "delivered", "read", "played", "failed"];
// Messages of one sender closer together than this are one run (the Messenger app's RUN_GAP_MS).
var RUN_GAP_MS = 5 * 60000;
var REQUEST_TIMEOUT = 5000;
// A line shown at once for a send the list does not hold yet waits this long for the core's own copy.
var PENDING_MS = 30000;
// How much earlier than the send a stored line's time may read and still be that send when the send's own
// time is not known (the core stamps whole seconds).
var MATCH_SLACK_MS = 10000;
// The same when the core's answer gave the time it stored the message at (its own stamp, rounded down).
var EXACT_SLACK_MS = 1500;

// api.json is {"addr": "127.0.0.1:47317", "token": "..."}; anything else, or an address that is
// not this machine (the token must never leave it), is no connection.
function parseApi(text) {
    var data = null;
    try {
        data = JSON.parse(String(text));
    } catch (error) {
        return null;
    }
    if (!data || typeof data !== "object" || typeof data.addr !== "string" || typeof data.token !== "string")
        return null;
    if (!data.token.length || !/^(127\.0\.0\.1|localhost|\[::1\]):[0-9]{1,5}$/.test(data.addr))
        return null;
    return {addr: data.addr, token: data.token};
}

function baseUrl(api) {
    return "http://" + api.addr;
}

// A photo is loaded by an Image, which cannot send a header, and which Qt logs by its whole URL when
// the load fails (a 404 for a photo that is not downloaded yet). The full-access token must never be
// in that URL, so the core hands out a link that carries a signature for that one thumbnail
// ("...thumbnail?size=96&sig=<hex>") instead, and this only joins it to the address. A link without
// a signature, or with a token in it, is no photo (the initials show).
function photoUrl(api, thumb) {
    if (!api || typeof thumb !== "string")
        return "";
    if (!/^\/v1\/media\/[0-9]+\/thumbnail\?([^#]*&)?sig=[0-9a-f]{16,}(&[^#]*)?$/.test(thumb) || /[?&]token=/.test(thumb))
        return "";
    return baseUrl(api) + thumb;
}

function _time(value) {
    if (typeof value === "number")
        return isFinite(value) ? (value < 1e11 ? value * 1000 : value) : 0;
    var parsed = Date.parse(String(value || ""));
    return isFinite(parsed) ? parsed : 0;
}

function _text(value) {
    return typeof value === "string" ? value : "";
}

// The status a line may carry; anything else (an old core, a word this client does not know) is none.
function normalizeStatus(raw) {
    return typeof raw === "string" && STATUSES.indexOf(raw) >= 0 ? raw : "";
}

function _id(value) {
    var id = Number(value);
    return isFinite(id) && id > 0 ? Math.floor(id) : 0;
}

// One line. A status exists only on my own lines; an error only with "failed". A core that sends no id, kind,
// status or network (an old one) gives id 0, kind "text" and no status.
function normalizeLine(raw) {
    if (!raw || typeof raw !== "object")
        return null;
    var text = _text(raw.text).replace(/\r\n?/g, "\n").trim();
    if (!text.length)
        return null;
    var fromMe = raw.from_me === true;
    var status = fromMe ? normalizeStatus(raw.status) : "";
    return {
        id: _id(raw.id), fromMe: fromMe, sender: _text(raw.sender), text: text, atMs: _time(raw.at),
        kind: _text(raw.kind) || "text", network: _text(raw.network),
        status: status, error: status === "failed" ? _text(raw.error) : "",
        playedAtMs: _time(raw.played_at), edited: raw.edited === true, unread: !fromMe && raw.unread === true
    };
}

function _lines(list) {
    var out = [];
    if (Array.isArray(list))
        for (var i = 0; i < list.length; ++i) {
            var line = normalizeLine(list[i]);
            if (line)
                out.push(line);
        }
    return out;
}

// One conversation, or null for a row that cannot be used (no key, no target).
function normalizeItem(raw) {
    if (!raw || typeof raw !== "object")
        return null;
    var key = _text(raw.key);
    var group = raw.type === "group";
    var personId = Number(raw.person_id) || 0;
    var chatId = Number(raw.chat_id) || 0;
    if (!/^(person|chat):[0-9]+$/.test(key) || (!personId && !chatId))
        return null;
    var networks = [];
    if (Array.isArray(raw.networks))
        for (var i = 0; i < raw.networks.length; ++i)
            if (typeof raw.networks[i] === "string" && raw.networks[i].length && networks.indexOf(raw.networks[i]) < 0)
                networks.push(raw.networks[i]);
    var replyNetwork = _text(raw.reply_network);
    if (replyNetwork.length && networks.indexOf(replyNetwork) < 0)
        networks.push(replyNetwork);
    // `lines` is every line the core sent (oldest first); `recent` the last MAX_LINES of them, which the card draws.
    var lines = _lines(raw.recent);
    var recent = lines.slice(Math.max(0, lines.length - MAX_LINES));
    var lastAt = _time(raw.last_at);
    var lastIncoming = _time(raw.last_incoming_at);
    return {
        key: key, group: group, personId: personId, chatId: chatId,
        name: _text(raw.name).trim() || (group ? "Group" : "Unknown"),
        avatarThumb: _text(raw.avatar_thumb), networks: networks,
        replyNetwork: replyNetwork.length ? replyNetwork : (networks.length ? networks[0] : ""),
        unread: Number(raw.unread) || 0, lastAtMs: lastAt || lastIncoming, lastIncomingMs: lastIncoming,
        recent: recent, lines: lines, recentMore: raw.recent_more === true
    };
}

// The list in the order the server gave it (newest incoming message first); unusable rows and
// repeated keys are dropped.
function normalizeList(body) {
    var out = [];
    var seen = {};
    var items = body && Array.isArray(body.items) ? body.items : [];
    for (var i = 0; i < items.length; ++i) {
        var item = normalizeItem(items[i]);
        if (item && !seen[item.key]) {
            seen[item.key] = true;
            out.push(item);
        }
    }
    return out;
}

// The core keeps a message's words as one line (store.PreviewWords: every run of blanks and line breaks is one
// space), so a stored copy of "see you\nat  6" reads "see you at 6". Words are compared that way.
function words(text) {
    return String(text).split(/[\s\u0085]+/).filter(function (word) { return word.length; }).join(" ");
}

// The line a send adds to its conversation before the core has stored it: my own, as normalizeLine
// would make it from the stored copy. null for words that are only blanks. `sentAtMs` is the time the core's
// answer gave for the message (a retry the core had already stored answers with the first one's time): it is
// the line's time, and the copy to match. Without it the line is stamped `nowMs` and matches loosely. `id` is
// the message id the core's answer gave (0 or none: not known), the surest way to find the core's copy; until
// that copy arrives the line reads "pending".
function ownLine(text, nowMs, sentAtMs, id) {
    var line = normalizeLine({from_me: true, text: text, at: sentAtMs > 0 ? sentAtMs : nowMs});
    if (!line)
        return null;
    line.id = _id(id);
    line.status = "pending";
    line.madeMs = nowMs;
    line.exact = sentAtMs > 0;
    return line;
}

// `item` with `lines` after its last ones, the oldest dropped from recent so no more than MAX_LINES show (the
// item's `lines`, when it has them, keeps all of its own and gets the same added). The lines added are marked
// `pending` (the core has not stored them): a later call starts again from the item without them, and they
// never count as the core's copy of a send.
function withOwnLines(item, lines) {
    var shown = lines.map(function (line) { return Object.assign({}, line, {pending: true}); });
    var stored = function (line) { return !line.pending; };
    var recent = item.recent.filter(stored).concat(shown);
    var out = Object.assign({}, item, {recent: recent.slice(Math.max(0, recent.length - MAX_LINES))});
    if (Array.isArray(item.lines))
        out.lines = item.lines.filter(stored).concat(shown);
    return out;
}

// Where `item` already holds the core's copy of my line `line` (the index in item.lines, or item.recent for an
// item without them), skipping the indexes in `taken` (a copy already matched to an earlier send); -1 when it
// does not yet. The message id decides when both know one; otherwise the words and the time do.
function storedLine(item, line, taken) {
    var held = Array.isArray(item.lines) ? item.lines : item.recent;
    var i;
    if (line.id > 0)
        for (i = 0; i < held.length; ++i)
            if (!taken[i] && held[i].fromMe && held[i].id === line.id)
                return i;
    var slack = line.exact ? EXACT_SLACK_MS : MATCH_SLACK_MS;
    var wanted = words(line.text);
    for (i = 0; i < held.length; ++i) {
        var stored = held[i];
        // A copy that has another id of its own is another message, whatever its words.
        if (line.id > 0 && stored.id > 0 && stored.id !== line.id)
            continue;
        if (!taken[i] && stored.fromMe && words(stored.text) === wanted && stored.atMs >= line.atMs - slack)
            return i;
    }
    return -1;
}

// The list with my not yet stored lines applied. `waiting` is {key: [line]} (the sends of this
// overlay, oldest first); a line the list already holds is matched out (the core's copy replaces it, so it
// shows once), one that is older than PENDING_MS is given up. Returns {items, waiting} with what is left
// to wait for, by key; the inputs are not changed.
function applyOwnLines(list, waiting, nowMs) {
    var left = {};
    var out = list.map(function (shown) {
        var mine = waiting[shown.key];
        if (!mine || !mine.length)
            return shown;
        var item = withOwnLines(shown, []);     // without the lines an earlier call added
        var taken = {};
        var pending = [];
        mine.forEach(function (line) {
            if (nowMs - (line.madeMs || line.atMs) > PENDING_MS)
                return;
            var at = storedLine(item, line, taken);
            if (at >= 0)
                taken[at] = true;
            else
                pending.push(line);
        });
        if (!pending.length)
            return item;
        left[item.key] = pending;
        return withOwnLines(item, pending);
    });
    return {items: out, waiting: left};
}

// An optimistic line of mine: made by ownLine, not the core's copy (withOwnLines marks it `pending`), whatever id
// the send's answer gave it.
function _optimistic(line) {
    return line.pending === true || line.madeMs > 0;
}

// Two thread arrays as one: the lines of both by id (the newer array's copy wins, it has the fresher status,
// except that the core's stored copy always beats an optimistic one), a line without an id and an optimistic line
// (my own, not yet stored, id or not) only from `newer`, ordered by time and then id.
function mergeThread(older, newer) {
    var byId = {};
    var merged = [];
    var add = function (line, fromNewer) {
        if (!line)
            return;
        var optimistic = _optimistic(line);
        if (optimistic && !fromNewer)
            return;
        if (line.id > 0) {
            var at = byId[line.id];
            if (at === undefined) {
                byId[line.id] = merged.length;
                merged.push(line);
            } else if (_optimistic(merged[at]) ? true : (fromNewer && !optimistic)) {
                merged[at] = line;
            }
        } else if (fromNewer) {
            merged.push(line);
        }
    };
    (older || []).forEach(function (line) { add(line, false); });
    (newer || []).forEach(function (line) { add(line, true); });
    return merged.map(function (line, index) { return {line: line, index: index}; }).sort(function (a, b) {
        return (a.line.atMs - b.line.atMs) || (a.line.id - b.line.id) || (a.index - b.index);
    }).map(function (entry) { return entry.line; });
}

// The status as a word for a screen reader ("" for none).
function statusWord(status) {
    switch (status) {
    case "pending": return "Sending";
    case "sent": return "Sent";
    case "delivered": return "Delivered";
    case "read": return "Read";
    case "played": return "Played";
    case "failed": return "Failed";
    }
    return "";
}

var WEEKDAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
var MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

function _two(n) {
    return (n < 10 ? "0" : "") + n;
}

// A time that reads as a date: junk and the epoch (a missing time) do not.
function _date(ms) {
    var date = new Date(ms);
    return isFinite(date.getTime()) && date.getFullYear() > 1970 ? date : null;
}

// 24-hour local clock, "07:05" ("" for no time).
function clockTime(ms) {
    var date = _date(ms);
    return date ? _two(date.getHours()) + ":" + _two(date.getMinutes()) : "";
}

// The local calendar day, "2026-11-05" ("" for no time).
function dayKey(ms) {
    var date = _date(ms);
    if (!date)
        return "";
    var year = date.getFullYear();
    return (year < 1000 ? ("000" + year).slice(-4) : String(year)) + "-" + _two(date.getMonth() + 1) + "-" + _two(date.getDate());
}

// The day separator, the Messenger app's formatDay: Today, Yesterday, "Sat, 17 Oct" within a week (calendar days
// by local midnight), "1 Sep", and "1 Sep 2025" when it is not this year ("" for no time).
function dayLabel(ms, nowMs) {
    var date = _date(ms);
    var now = _date(nowMs);
    if (!date || !now)
        return "";
    var days = Math.round((Date.UTC(now.getFullYear(), now.getMonth(), now.getDate())
                           - Date.UTC(date.getFullYear(), date.getMonth(), date.getDate())) / 86400000);
    if (days <= 0)
        return "Today";
    if (days === 1)
        return "Yesterday";
    var day = date.getDate() + " " + MONTHS[date.getMonth()];
    if (days < 7)
        return WEEKDAYS[date.getDay()] + ", " + day;
    return date.getFullYear() === now.getFullYear() ? day : day + " " + date.getFullYear();
}

// Whether line `b` continues the run `a` is in: the same side and sender, the same local day, and no more than
// RUN_GAP_MS apart (a system line is never in a run).
function sameRun(a, b) {
    if (!a || !b || a.kind === "system" || b.kind === "system")
        return false;
    var day = dayKey(a.atMs);
    if (!day.length || !dayKey(b.atMs).length)     // lines without a time are no run
        return false;
    return a.fromMe === b.fromMe && a.sender === b.sender && day === dayKey(b.atMs)
        && Math.abs(b.atMs - a.atMs) <= RUN_GAP_MS;
}

// A time written for a reader who knows when the message was sent: the Messenger app's absoluteLabel (used for
// "Played"). `atMs` on the day the message was sent (`sentMs`) reads "09:41"; one to six days after, "Tue 09:41";
// otherwise "12 Oct 09:41", with the year ("12 Oct 2025 09:41") when it is not the year of `nowMs`. "" for no time.
function absoluteLabel(atMs, sentMs, nowMs) {
    var at = _date(atMs);
    if (!at)
        return "";
    var clock = clockTime(atMs);
    var sent = _date(sentMs);
    if (sent) {
        var days = Math.round((Date.UTC(at.getFullYear(), at.getMonth(), at.getDate())
                               - Date.UTC(sent.getFullYear(), sent.getMonth(), sent.getDate())) / 86400000);
        if (days === 0)
            return clock;
        if (days >= 1 && days < 7)
            return WEEKDAYS[at.getDay()] + " " + clock;
    }
    var now = _date(nowMs > 0 ? nowMs : Date.now());
    var year = now && now.getFullYear() !== at.getFullYear() ? " " + at.getFullYear() : "";
    return at.getDate() + " " + MONTHS[at.getMonth()] + year + " " + clock;
}

// What the status of one of my lines looks like in the bubble's meta row, the Messenger app's Status.tsx: nothing for
// a line that is not mine, a system line or one without a status (an old core: the time alone, never the clock);
// the clock while it is sent; one check once sent; two once delivered, in the accent once read; "· Played 09:41"
// (no ticks) once played; the alert, "Failed" and, for words, a Retry once it failed. `glyph` names a QuickReplyGlyph,
// `tone` the colour (subtle | accent | danger), `word` what a screen reader says.
function statusView(line, nowMs) {
    var none = {glyph: "", size: 0, tone: "", text: "", word: "", retry: false};
    if (!line || line.fromMe !== true || line.kind === "system")
        return none;
    switch (line.status) {
    case "pending":
        return {glyph: "clock", size: 13, tone: "subtle", text: "", word: "Sending", retry: false};
    case "sent":
        return {glyph: "check", size: 14, tone: "subtle", text: "", word: "Sent", retry: false};
    case "delivered":
        return {glyph: "check-check", size: 14, tone: "subtle", text: "", word: "Delivered", retry: false};
    case "read":
        return {glyph: "check-check", size: 14, tone: "accent", text: "", word: "Read", retry: false};
    case "played":
        var at = line.playedAtMs > 0 ? absoluteLabel(line.playedAtMs, line.atMs, nowMs) : "";
        return {glyph: "", size: 0, tone: "accent", text: at.length ? "· Played " + at : "· Played",
                word: at.length ? "Played at " + at : "Played", retry: false};
    case "failed":
        return {glyph: "alert", size: 13, tone: "danger", text: "Failed", word: "Failed", retry: line.kind === "text"};
    }
    return none;
}

// The drawings of the status row and the buttons, the Messenger app's own paths (app/src/ui/conversation/icons.tsx):
// a 24 unit box, round caps and joins. The kit has no double check (a missing name draws the app-window glyph), so
// these are drawn here, as an SVG a QuickReplyGlyph rasterises like the kit's icons.
var GLYPHS = {
    "clock": ['<circle cx="12" cy="12" r="8.5"/>', '<path d="M12 7.5V12l3 2"/>'],
    "check": ['<path d="M5 12.5l4.5 4.5L19 7.5"/>'],
    "check-check": ['<path d="M2.5 12.5L7 17l9-9.5"/>', '<path d="M12 15.5l1.5 1.5L22 8"/>'],
    "alert": ['<circle cx="12" cy="12" r="8.5"/>', '<path d="M12 7.5v5"/>', '<path d="M12 16.2v.1"/>'],
    "retry": ['<path d="M20 12a8 8 0 1 1-2.7-6"/>', '<path d="M20 4.5v4h-4"/>'],
    "arrow-down": ['<path d="M12 5v14"/>', '<path d="M6 13l6 6 6-6"/>']
};
var GLYPH_STROKE = 1.8;

// The SVG of glyph `name` drawn in the CSS colour `ink` ("" for a name that is not one).
function glyphSvg(name, ink, width) {
    var parts = GLYPHS[name];
    if (!parts)
        return "";
    return '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="' + ink
        + '" stroke-width="' + (width > 0 ? width : GLYPH_STROKE) + '" stroke-linecap="round" stroke-linejoin="round">'
        + parts.join("") + '</svg>';
}

// The key a line is known by in the thread, oldest first: its message id, else (an old core, or a line of mine the
// core has not stored) its time, side and words, with a count for two that read the same.
function lineKeys(lines) {
    var seen = {};
    return lines.map(function (line) {
        if (line.id > 0)
            return "id:" + line.id;
        var base = "t:" + (line.atMs || 0) + ":" + (line.fromMe ? "m" : "o") + ":" + words(line.text);
        var n = seen[base] || 0;
        seen[base] = n + 1;
        return base + "#" + n;
    });
}

// The thread's lines (oldest first) as the rows the card draws: each line's fields with safe defaults (the lines of
// a notification have no id, time, kind or status), its key, and where it stands among its neighbours: whether a run
// of one sender starts or ends with it, whether it is the first line of its day (a day pill goes before it), and
// whether it is the oldest line held.
function threadRows(lines) {
    var keys = lineKeys(lines);
    return lines.map(function (line, i) {
        var prev = i > 0 ? lines[i - 1] : null;
        var next = i + 1 < lines.length ? lines[i + 1] : null;
        var day = dayKey(line.atMs);
        return {
            rid: keys[i], lineId: line.id > 0 ? line.id : 0, fromMe: line.fromMe === true, sender: _text(line.sender),
            text: _text(line.text), atMs: line.atMs > 0 ? line.atMs : 0, kind: _text(line.kind) || "text",
            network: _text(line.network), status: line.fromMe === true ? _text(line.status) : "",
            error: _text(line.error), playedAtMs: line.playedAtMs > 0 ? line.playedAtMs : 0,
            runFirst: !sameRun(prev, line), runLast: !sameRun(line, next),
            dayStart: day.length > 0 && (!prev || dayKey(prev.atMs) !== day), oldest: i === 0
        };
    });
}

// The lines of a thread that are the core's own (not the optimistic copies of my sends it has not stored yet).
function storedLines(lines) {
    return (lines || []).filter(function (line) { return !_optimistic(line); });
}

// A conversation's loaded thread (`held`: the core's lines, oldest first, the pages of older lines included) once a look at
// the list brought `window` (the newest lines it gave, oldest first, not my waiting ones): the window's lines stand for
// everything held from the window's first line on (a line the core no longer gives, a deleted message, goes), what
// is older stays.
function absorbLines(held, window) {
    var first = window && window.length ? window[0] : null;
    var kept = (held || []).filter(function (line) {
        return !first || line.atMs < first.atMs || (line.atMs === first.atMs && line.id < first.id);
    });
    return mergeThread(kept, window || []);
}

// The newest line of mine that failed and is words (a Retry can send it again); null when there is none.
function newestFailed(lines) {
    for (var i = (lines || []).length - 1; i >= 0; --i)
        if (lines[i].fromMe === true && lines[i].status === "failed" && (lines[i].kind || "text") === "text")
            return lines[i];
    return null;
}

// Whether my newest line failed (the small card of a conversation then shows the alert, as the app's list does): the
// newest line of mine in `lines` (oldest first) has the status "failed", of whatever kind. A conversation with no line of
// mine, or whose newest one went well, is not.
function ownFailed(lines) {
    for (var i = (lines || []).length - 1; i >= 0; --i)
        if (lines[i].fromMe === true)
            return lines[i].status === "failed";
    return false;
}

// How many lines a conversation's loaded thread may hold, how many conversations keep one, and how many lines one
// page asks for (the core allows 50).
var THREAD_CAP = 300;
var THREADS_KEPT = 5;
var PAGE = 30;

function indexOfKey(items, key) {
    for (var i = 0; i < items.length; ++i)
        if (items[i].key === key)
            return i;
    return -1;
}

function networkLabel(network) {
    switch (network) {
    case "whatsapp": return "WhatsApp";
    case "telegram": return "Telegram";
    }
    return network ? network.charAt(0).toUpperCase() + network.slice(1) : "";
}

// The network's brand colour, the one Messenger draws on its own badges (core/internal/notify/avatar.go), so a
// card in quick reply and the same person's notification read as the same network at a glance.
function networkColor(network) {
    return network === "telegram" ? "#26A5E4" : "#25D366";
}

// The Lucide glyph standing in for a network's brand mark.
function networkIcon(network) {
    return network === "telegram" ? "send" : "message-circle";
}

// The person's first name for "Reply to Mina"; a group keeps its whole name.
function replyName(item) {
    if (!item)
        return "";
    if (item.group)
        return item.name;
    var first = item.name.split(/\s+/)[0];
    return first.length ? first : item.name;
}

function initials(name) {
    var words = String(name || "").trim().split(/\s+/).filter(function (word) { return word.length; });
    if (!words.length)
        return "?";
    // The first letter or digit of a word (a letter is a character that has a case, or a digit).
    var letters = function (word) {
        var chars = Array.from(word);
        for (var i = 0; i < chars.length; ++i)
            if (chars[i].toUpperCase() !== chars[i].toLowerCase() || /[0-9]/.test(chars[i]))
                return chars[i].toUpperCase();
        return "";
    };
    var first = letters(words[0]);
    var second = words.length > 1 ? letters(words[words.length - 1]) : "";
    return (first + second) || "?";
}

// One line for a small card: "You: ..." for my own, "Sender: ..." in a group, newlines as spaces.
function preview(item) {
    if (!item || !item.recent.length)
        return "";
    var line = item.recent[item.recent.length - 1];
    var who = line.fromMe ? "You: " : (item.group && line.sender.length ? line.sender + ": " : "");
    return who + line.text.replace(/\s*\n+\s*/g, " ");
}

// The next network of a person who has several, wrapping; the same one when there is no other.
function cycleNetwork(item, current, delta) {
    if (!item || item.networks.length < 2)
        return current;
    var at = Math.max(0, item.networks.indexOf(current));
    var count = item.networks.length;
    return item.networks[((at + delta) % count + count) % count];
}

// POST /v1/send's body: exactly one of person_id and chat_id.
function sendBody(item, network, text, requestId) {
    var body = {request_id: requestId, network: network, text: text, mark_read: true};
    if (item.group || !item.personId)
        body.chat_id = item.chatId;
    else
        body.person_id = item.personId;
    if (!network)
        delete body.network;
    return body;
}

function newRequestId() {
    return "qr-" + Date.now().toString(36) + "-" + Math.floor(Math.random() * 0x100000000).toString(36);
}

// The reason an error answer gives, as a short sentence for "Couldn't send: ...". The core's
// own wording (error.message) is shown; a status with no body gets a plain reason.
function errorText(result) {
    if (result && result.status === 0 && result.timedOut)
        return "Gaggle didn't answer";
    if (!result || result.status === 0)
        return "Gaggle isn't running";
    if (result.status === 401)
        return "Gaggle didn't accept the connection";
    var message = result.json && result.json.error && typeof result.json.error.message === "string"
        ? result.json.error.message.trim() : "";
    if (message.length)
        return message.charAt(0).toUpperCase() + message.slice(1).replace(/[.\s]+$/, "");
    return "Gaggle answered " + result.status;
}

// One request. done({status, json}) comes once: status 0 means the core could not be reached
// (not running, refused), with timedOut: true when it did not answer in time. Returns a handle:
// abort() drops the request silently (a newer one replaces it), fail() ends it as unreachable
// and timed out, which is what the owner's timer calls after REQUEST_TIMEOUT. QML's
// XMLHttpRequest has no timeout of its own (xhr.timeout reads back but nothing fires), so the
// caller keeps the clock: a Timer in QuickReply.qml.
function request(api, method, path, body, done) {
    var xhr = new XMLHttpRequest();
    var finished = false;
    var finish = function (status, text) {
        if (finished)
            return;
        finished = true;
        var json = null;
        if (text && text.length) {
            try {
                json = JSON.parse(text);
            } catch (error) {
                json = null;
            }
        }
        done({status: status, json: json, timedOut: false});
    };
    xhr.onreadystatechange = function () {
        if (xhr.readyState === XMLHttpRequest.DONE)
            finish(xhr.status, xhr.responseText);
    };
    xhr.onerror = function () { finish(0, ""); };
    xhr.open(method, baseUrl(api) + path);
    xhr.setRequestHeader("Authorization", "Bearer " + api.token);
    if (body !== null && body !== undefined) {
        xhr.setRequestHeader("Content-Type", "application/json");
        xhr.send(JSON.stringify(body));
    } else {
        xhr.send();
    }
    return {
        abort: function () {
            finished = true;
            xhr.abort();
        },
        fail: function () {
            if (finished)
                return;
            finished = true;
            xhr.abort();
            done({status: 0, json: null, timedOut: true});
        }
    };
}

function quickPath() {
    return "/v1/quick?hours=" + HOURS + "&limit=" + LIMIT + "&lines=" + LINES;
}

function fetchQuick(api, done) {
    return request(api, "GET", quickPath(), null, function (result) {
        if (result.status === 200 && result.json && Array.isArray(result.json.items))
            result.items = normalizeList(result.json);
        result.json = null;     // the raw rows are not kept
        done(result);
    });
}

// The path of one page of a thread: the newest `limit` lines, or the ones before message `beforeId` (> 0).
function linesPath(key, beforeId, limit) {
    var n = Math.floor(Number(limit));       // the core's range: 1..50, and 20 for none
    n = n >= 1 ? Math.min(n, 50) : 20;
    return "/v1/quick/lines?key=" + encodeURIComponent(key) + "&limit=" + n
        + (beforeId > 0 ? "&before=" + Math.floor(beforeId) : "");
}

// One page of a conversation's thread. done(result) has, for a 200, `lines` (oldest first) and `hasMore`; and
// `unsupported` when the core has no such route (an old core answers a plain 404 with no JSON error body, where
// a core that has it says "unknown conversation" in JSON). The raw rows are not kept.
function fetchLines(api, key, beforeId, limit, done) {
    return request(api, "GET", linesPath(key, beforeId, limit), null, function (result) {
        done(readLines(result));
    });
}

// A /v1/quick/lines answer ({status, json}) as fetchLines hands it on: `lines`, `hasMore`, `unsupported`, and the
// raw json dropped.
function readLines(result) {
    var json = result.json && typeof result.json === "object" ? result.json : null;
    result.lines = [];
    result.hasMore = false;
    if (result.status === 200 && json && Array.isArray(json.lines)) {
        result.lines = _lines(json.lines);
        result.hasMore = json.has_more === true;
    }
    result.unsupported = result.status === 404 && !(json && json.error);
    result.json = null;
    return result;
}

// done(result) has `ok` and, for an accepted send, `sentAtMs`: the time the core stored the message at (0 when
// its answer does not say), which a retry of a send the core already holds repeats, and `id`: the stored
// message's id (0 when its answer does not say).
function send(api, body, done) {
    return request(api, "POST", "/v1/send", body, function (result) {
        result.ok = result.status === 200 || result.status === 201;
        result.sentAtMs = result.ok && result.json && typeof result.json === "object" ? _time(result.json.sent_at) : 0;
        result.id = result.ok && result.json && typeof result.json === "object" ? _id(result.json.id) : 0;
        result.json = result.ok ? null : result.json;
        done(result);
    });
}
