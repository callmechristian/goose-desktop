.pragma library

// Messenger's open conversations as the dock's bubbles ("beads"), with no Quickshell in it, so
// tests/qml/tst_gaggle_beads.qml runs it as it is. docs/messenger-beads.md has the whole picture.
//
//   api       api.json -> a connection (loopback only, the token only in a header)
//   request   one HTTP request, as goose-notify's GaggleClient.js makes them (the caller keeps the clock)
//   items     GET /v1/beads -> the beads: counts, last line, avatar link (only a signed one)
//   close     POST /v1/beads/close: the user closes one bubble, all of them, or all but one
//   menu      the right-click menu: its entries for a bead, the requests each one makes, the snooze times
//   reorder   the order the dock shows: stable while the user aims (a cleared ring never moves a bead)
//   layout    how many beads fit the free space between the left and the center island, and "+N"
//   badge     the mark on a bead for an unread count, a mention or a reaction
//   hover     the preview card's words
//   window    which of the shell's windows is Messenger's (goose-notify's Focus.js, kept equal by the tests)
//
// Privacy: nothing here logs. The names and the message words go nowhere but into the items and the
// preview card, and the token only to the loopback address api.json names, only in a header (an Image
// cannot send a header and Qt logs the whole URL of a failed load, so photos carry the core's own
// per-thumbnail signature instead: a link without one is no photo).

// ---- The wire (docs/phase17-beads.md in the Messenger repo)
//   GET /v1/beads?wait=25&etag=<rev> -> {rev, items: [Bead]}
//     Bead {key: "person:12" | "chat:5", type: "person" | "group", person_id?, chat_id?, name,
//           avatar_thumb?: "/v1/media/<id>/thumbnail?size=96&sig=<hex>", networks: ["whatsapp", ...],
//           quiet?, news, unread, mentions, reactions, reaction_emoji?, opened_at, last_at,
//           last?: {from_me, sender?, text, at}}
//   A bead stays until the user closes it (phase 19): no time window and no fading.
//   POST /v1/ui/open {person_id | chat_id, popout?: true} -> 202 {delivered, started}
//   POST /v1/beads/close {key} | {all: true} | {except: key} -> 200 {rev, items: [Bead]} (the new list)
//   The right-click menu (phase 20): POST /v1/chats/{id}/read, POST /v1/snooze {person_id | chat_id, until},
//   PATCH /v1/chats/{id} {quiet}; a person's Bead carries unread_chats: [chat id] for the first.

var WAIT_SECONDS = 25;                  // the long poll's wait; the core caps it at 30
var DEADMAN_MS = 40000;                 // no answer this long after a 25 s wait: the request is dropped
var MAX_ITEMS = 100;                    // the core's BeadLimit
var MAX_BEADS = 5;                      // beads before "+N"
var OPEN_TIMEOUT = 5000;

// api.json is {"addr": "127.0.0.1:47317", "token": "..."}; anything else, or an address that is not
// this machine (the token must never leave it), is no connection.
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

function sameApi(a, b) {
    return !!a && !!b && a.addr === b.addr && a.token === b.token;
}

function baseUrl(api) {
    return "http://" + api.addr;
}

// A photo is a link the core signed for that one thumbnail; anything else (no signature, a token in
// the link) is no photo and the initials show.
function photoUrl(api, thumb) {
    if (!api || typeof thumb !== "string")
        return "";
    if (!/^\/v1\/media\/[0-9]+\/thumbnail\?([^#]*&)?sig=[0-9a-f]{16,}(&[^#]*)?$/.test(thumb) || /[?&]token=/.test(thumb))
        return "";
    return baseUrl(api) + thumb;
}

function pollPath(rev) {
    var path = "/v1/beads?wait=" + WAIT_SECONDS;
    if (typeof rev === "string" && /^[0-9a-f]{1,64}$/.test(rev))
        path += "&etag=" + rev;
    return path;
}

// One request. done({status, json}) comes once: status 0 means the core could not be reached (not
// running, refused). Returns a handle: abort() drops the request silently, fail() ends it as
// unreachable (the owner's timer calls it). QML's XMLHttpRequest has no timeout of its own.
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
        done({status: status, json: json});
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
            done({status: 0, json: null});
        }
    };
}

// ---- Items

function _time(value) {
    if (typeof value === "number")
        return isFinite(value) ? (value < 1e11 ? value * 1000 : value) : 0;
    var parsed = Date.parse(String(value || ""));
    return isFinite(parsed) ? parsed : 0;
}

function _text(value) {
    return typeof value === "string" ? value : "";
}

function _count(value) {
    var n = Number(value);
    return isFinite(n) && n > 0 ? Math.floor(n) : 0;
}

// The one line the card shows: my own as "You: ...", a group's with the sender's name, newlines as spaces.
function normalizeLast(raw, group) {
    if (!raw || typeof raw !== "object")
        return null;
    var text = _text(raw.text).replace(/\s*[\r\n\u0085]+\s*/g, " ").trim();
    if (!text.length)
        return null;
    var fromMe = raw.from_me === true;
    var sender = _text(raw.sender).trim();
    return {fromMe: fromMe, sender: sender, text: text, atMs: _time(raw.at),
            line: (fromMe ? "You: " : (group && sender.length ? sender + ": " : "")) + text};
}

// A list of chat ids (positive whole numbers, no repeats).
function ids(value) {
    var out = [];
    if (Array.isArray(value))
        for (var i = 0; i < value.length; ++i)
            if (typeof value[i] === "number" && value[i] > 0 && value[i] % 1 === 0 && out.indexOf(value[i]) < 0)
                out.push(value[i]);
    return out;
}

// One bead, or null for a row that cannot be used.
function normalizeItem(raw, api) {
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
    return {
        key: key, group: group, personId: personId, chatId: chatId,
        name: _text(raw.name).trim() || (group ? "Group" : "Unknown"),
        photo: photoUrl(api, _text(raw.avatar_thumb)), networks: networks,
        quiet: raw.quiet === true, news: raw.news === true, unreadChats: ids(raw.unread_chats),
        unread: _count(raw.unread), mentions: _count(raw.mentions), reactions: _count(raw.reactions),
        reactionEmoji: _text(raw.reaction_emoji), atMs: _time(raw.last_at), openedMs: _time(raw.opened_at),
        last: normalizeLast(raw.last, group)
    };
}

// The beads in the order the core gave (news first, then the newest activity); unusable rows and repeated keys are dropped.
function normalizeList(body, api) {
    var out = [];
    var seen = {};
    var items = body && Array.isArray(body.items) ? body.items : [];
    for (var i = 0; i < items.length && out.length < MAX_ITEMS; ++i) {
        var item = normalizeItem(items[i], api);
        if (item && !seen[item.key]) {
            seen[item.key] = true;
            out.push(item);
        }
    }
    return out;
}

// The body of POST /v1/ui/open for a bead: exactly one of person_id and chat_id.
function openBody(item) {
    if (!item)
        return null;
    if (item.personId > 0)
        return {person_id: item.personId};
    if (item.chatId > 0)
        return {chat_id: item.chatId};
    return null;
}

// The body of POST /v1/beads/close for one bead, and for all of them.
var CLOSE_PATH = "/v1/beads/close";

function closeBody(item) {
    return item && /^(person|chat):[0-9]+$/.test(item.key) ? {key: item.key} : null;
}

function closeAllBody() {
    return {all: true};
}

// "Close other bubbles" in one atomic call (a core from before phase 20 answers 400 to it: the model then closes the others one by one).
function closeOthersBody(item) {
    return item && /^(person|chat):[0-9]+$/.test(item.key) ? {except: item.key} : null;
}

// ---- The right-click menu (phase 20)

var CHAT_PATH = "/v1/chats/";
var SNOOZE_PATH = "/v1/snooze";

// The body of POST /v1/ui/open for "Pop out" (which is what a click on a bead does): the same as a plain open, and the app opens the conversation in its own window.
function popoutBody(item) {
    var body = openBody(item);
    if (body !== null)
        body.popout = true;
    return body;
}

// The chats "Mark as read" reads: a group's own chat, a person's direct chats that have something unread (the core names them in
// unread_chats; an older core does not, and then there is nothing to read from here).
function readTargets(item) {
    if (!item || !item.news)
        return [];
    if (item.personId > 0)
        return item.unreadChats.slice();
    return item.chatId > 0 ? [item.chatId] : [];
}

// The next multiple of five minutes at or after `ms` (the app's "In 1 hour" does the same).
function ceil5(ms) {
    return Math.ceil(ms / 300000) * 300000;
}

// When a snooze ends: "hour" is one hour on, rounded up to five minutes; "tomorrow" is 09:00 tomorrow in local time (the app's
// "Tomorrow morning", app/src/ui/later/presets.ts). An ISO time, the way POST /v1/snooze takes it.
function snoozeUntil(kind, nowMs) {
    var now = new Date(nowMs);
    if (kind === "hour")
        return new Date(ceil5(nowMs + 3600000)).toISOString();
    return new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1, 9, 0, 0, 0).toISOString();
}

// The body of POST /v1/snooze for a bead, or null.
function snoozeBody(item, kind, nowMs) {
    var target = openBody(item);
    if (target === null)
        return null;
    target.until = snoozeUntil(kind, nowMs);
    return target;
}

// The chat a bell belongs to: a group (or a chat no person owns) is one chat. A person's bubble has no bell here.
function quietChat(item) {
    return item && item.group && item.chatId > 0 ? item.chatId : 0;
}

// The menu of a bubble: what it offers, in order, each entry only when it applies. `reachable` is whether the core answers (without it
// every action is disabled, with a line that says why); `count` is how many bubbles there are in all.
//   {id, text, enabled}  an action      {separator: true}      a hairline      {note: true, text}  a line that explains
var MENU_UNREACHABLE = "Gaggle is not reachable right now";
function menuEntries(item, reachable, count) {
    if (!item)
        return [];
    var on = reachable !== false;
    var out = [];
    if (!on)
        out.push({note: true, text: MENU_UNREACHABLE}, {separator: true});
    var action = function (id, text) { out.push({id: id, text: text, enabled: on}); };
    action("popout", "Pop out");
    action("open", "Open in Gaggle");
    if (readTargets(item).length > 0)
        action("read", "Mark as read");
    action("snooze-hour", "Snooze for 1 hour");
    action("snooze-tomorrow", "Snooze until tomorrow morning");
    if (quietChat(item) > 0)
        action("quiet", item.quiet ? "Turn notifications on" : "Turn notifications off");
    out.push({separator: true});
    action("close", "Close bubble");
    if (count > 1) {
        action("close-others", "Close other bubbles");
        action("close-all", "Close all bubbles");
    }
    return out;
}

// ---- Order

// What the dock shows, in what order. The core sends news first, then the newest activity, but that order would
// move a bead under the pointer whenever a ring clears or a count changes, so the dock keeps its own:
//   - beads already shown keep their places, whatever the core's order says now;
//   - a bead that is new, or has newer activity (a later last_at), or has just got news, moves to the front
//     (several of those in the core's order), like a chat head that jumps up on a new message;
//   - while `hold` is set (the pointer is on the strip or the "+N" list is open) nothing moves: the beads
//     that arrive go to the end, and the ones that moved up wait for the pointer to leave.
// `order` is the keys as shown now, `meta` what each bead was when it last had its turn ({atMs, news}), `list`
// the core's list. Returns {items, meta}: items for the model, meta to hand back next time.
function reorder(order, meta, list, hold) {
    var byKey = {};
    for (var i = 0; i < list.length; ++i)
        byKey[list[i].key] = list[i];
    var kept = [];
    var known = {};
    for (var k = 0; k < order.length; ++k) {
        if (byKey[order[k]] && !known[order[k]]) {
            known[order[k]] = true;
            kept.push(order[k]);
        }
    }
    var front = [];
    var back = [];
    var next = {};
    for (var j = 0; j < list.length; ++j) {
        var item = list[j];
        var before = meta ? meta[item.key] : null;
        var moved = !before || item.atMs > before.atMs || (item.news && !before.news);
        if (hold) {
            if (!known[item.key])
                back.push(item.key);
            // The turn is not taken: the bead is judged again when the hold ends.
            if (before)
                next[item.key] = before;
        } else {
            if (!known[item.key] || moved)
                front.push(item.key);
            next[item.key] = {atMs: item.atMs, news: item.news};
        }
    }
    var frontSet = {};
    front.forEach(function (key) { frontSet[key] = true; });
    var keys = front.concat(kept.filter(function (key) { return !frontSet[key]; }), back);
    return {items: keys.map(function (key) { return byKey[key]; }), meta: next};
}

// ---- Layout

// How many whole beads fit `available` pixels.
function fit(available, size, gap) {
    if (!(available >= size) || !(size > 0))
        return 0;
    return Math.floor((available + gap) / (size + gap));
}

// What the slot shows for `total` active conversations in `available` pixels: whole beads, at most
// MAX_BEADS of them, and when more are active than are shown, the last place is "+N" (the beads that
// are not shown). With room for one place only, "+N" is all of them.
//   {beads, hidden, places, width}   places = beads + (hidden > 0 ? 1 : 0)
function layout(total, available, size, gap, maxBeads) {
    var cap = maxBeads === undefined ? MAX_BEADS : maxBeads;
    var none = {beads: 0, hidden: 0, places: 0, width: 0};
    if (!(total > 0))
        return none;
    var room = fit(available, size, gap);
    if (room <= 0)
        return none;
    var beads = total;
    var hidden = 0;
    if (total > cap || total > room) {
        var places = Math.min(room, cap + 1);
        beads = places - 1;
        hidden = total - beads;
    }
    var shown = beads + (hidden > 0 ? 1 : 0);
    return {beads: beads, hidden: hidden, places: shown, width: shown * size + (shown - 1) * gap};
}

// Where the strip of beads starts so that it is centred in the free space [from, to].
function centre(from, to, width) {
    return from + Math.max(0, (to - from - width) / 2);
}

// ---- Marks

// The mark at a bead's corner, or null: "@" for an unread mention or reply (a quiet group is here for
// nothing else), the unread count, or the newest reaction's emoji when that is all there is.
function badge(item) {
    if (!item)
        return null;
    if (item.mentions > 0)
        return {kind: "mention", text: "@"};
    if (item.unread > 0 && !item.quiet)
        return {kind: "unread", text: item.unread > 99 ? "99+" : String(item.unread)};
    if (item.reactions > 0)
        return {kind: "reaction", text: item.reactionEmoji.length ? item.reactionEmoji : "♥"};
    return null;
}

// The first letters of a name for a bead without a photo.
function initials(name) {
    var words = String(name || "").trim().split(/\s+/).filter(function (word) { return word.length; });
    if (!words.length)
        return "?";
    var letter = function (word) {
        var chars = Array.from(word);
        for (var i = 0; i < chars.length; ++i)
            if (chars[i].toUpperCase() !== chars[i].toLowerCase() || /[0-9]/.test(chars[i]))
                return chars[i].toUpperCase();
        return "";
    };
    var first = letter(words[0]);
    var second = words.length > 1 ? letter(words[words.length - 1]) : "";
    return (first + second) || "?";
}

// The six tints Messenger's own avatars use (docs/design/p17/gaggle.css .a1-.a8), picked by the key so a
// person keeps their colour.
var TINTS = ["#56713a", "#47235f", "#b65f3f", "#2f6a35", "#236150", "#6d1f4b", "#2d4a6e", "#2c4a44"];
function tint(key) {
    var h = 0;
    var text = String(key || "");
    for (var i = 0; i < text.length; ++i)
        h = (h * 31 + text.charCodeAt(i)) >>> 0;
    return TINTS[h % TINTS.length];
}

// The network's brand colour, the one Messenger draws on its own badges.
function networkColor(network) {
    return network === "telegram" ? "#2AABEE" : "#25D366";
}

// "12:06".
function clock(ms) {
    if (!(ms > 0))
        return "";
    var d = new Date(ms);
    return (d.getHours() < 10 ? "0" : "") + d.getHours() + ":" + (d.getMinutes() < 10 ? "0" : "") + d.getMinutes();
}

// What the preview card says: the name, the network, the time of the last message, its line.
function hover(item) {
    if (!item)
        return {name: "", network: "", time: "", line: "", unread: 0};
    return {name: item.name, network: item.networks.length ? item.networks[0] : "",
            time: clock(item.last ? item.last.atMs : item.atMs), line: item.last ? item.last.line : ""};
}

// The accessible name and tooltip fallback of a bead.
function describe(item) {
    if (!item)
        return "";
    var parts = [item.name];
    var mark = badge(item);
    if (mark && mark.kind === "mention")
        parts.push("mentions you");
    else if (mark && mark.kind === "unread")
        parts.push(item.unread === 1 ? "1 unread message" : item.unread + " unread messages");
    else if (mark && mark.kind === "reaction")
        parts.push("new reaction");
    return parts.join(", ");
}

// ---- Messenger's window (goose-notify's Focus.js: the same match, held equal by tests/qml/tst_gaggle_beads.qml)

var ENTRY = "gaggle";

function normalizeId(id) {
    var text = typeof id === "string" ? id.trim().toLowerCase() : "";
    if (text.length > ".desktop".length && text.slice(-8) === ".desktop")
        text = text.slice(0, -8);
    return text;
}

function windowIds(window) {
    var ipc = window && window.lastIpcObject ? window.lastIpcObject : {};
    var wayland = window && window.wayland ? window.wayland : {};
    var out = [];
    var all = [wayland.appId, ipc.class, ipc.initialClass];
    for (var i = 0; i < all.length; i++) {
        var id = normalizeId(all[i]);
        if (id !== "" && out.indexOf(id) < 0)
            out.push(id);
    }
    return out;
}

// A window that can be brought forward: mapped and not hidden (a minimized one is both).
function usable(window) {
    var ipc = window && window.lastIpcObject ? window.lastIpcObject : {};
    return !!window && ipc.mapped !== false && ipc.hidden !== true;
}

// A pop-out is mapped with the title "gaggle-popout:<person|chat>:<id>"; Hyprland keeps it as initialTitle (Focus.js has the same rule
// for goose-notify, and tests/qml holds the two together).
var POPOUT_TITLE = /^gaggle-popout:((?:person|chat):[1-9][0-9]*)$/;

function popoutKey(window) {
    var ipc = window && window.lastIpcObject ? window.lastIpcObject : {};
    var match = POPOUT_TITLE.exec(typeof ipc.initialTitle === "string" ? ipc.initialTitle : "");
    return match ? match[1] : "";
}

// The window "Open in Messenger" brings forward (a click on a bead waits for its pop-out, strict), or null: the bead's own pop-out (`key`, "person:12") when it has one that can be
// shown, else Messenger's main window. Of several the first listed: Quickshell lists windows in creation order and the main window
// comes before a pop-out or the player, which have the same app id. Another conversation's pop-out is never the answer.
// With `strict` only the bead's own pop-out is an answer (null while it is not mapped yet): a click (Pop out) waits for the window it asked for
// and never brings the main window forward in its place.
function pickWindow(windows, key, strict) {
    var list = windows || [];
    var main = null;
    for (var i = 0; i < list.length; i++) {
        if (!usable(list[i]) || windowIds(list[i]).indexOf(ENTRY) < 0)
            continue;
        var popout = popoutKey(list[i]);
        if (popout !== "") {
            if (key && popout === key)
                return list[i];
        } else if (main === null) {
            main = list[i];
        }
    }
    return strict ? null : main;
}
