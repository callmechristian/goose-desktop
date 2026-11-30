.pragma library

// The resident launcher's two contracts with the rest of the desktop, as pure functions
// (tests/qml checks them):
// - what a chosen row runs: desktop-commands by the row's identity (an app's desktop id, an
//   action's catalogue id, a home file's path and inode), never by the text it shows;
// - what its socket accepts (goose-pick, desktop-commands): one JSON object per line, a pick
//   (rows, a title, a text prompt), open, dismiss, or a chosen file's details (file). Requests
//   beyond the limits are refused, never cut short: a menu shows all of its rows or none.

var MODES = ["menu", "apps", "actions", "keys"];
var TEXT_MODES = ["none", "allow", "only"];
var LIMITS = {line: 16 * 1024 * 1024, rows: 20000, text: 4096, placeholder: 512, icon: 256, verb: 64,
              parts: 256};

// The same shapes desktop-commands checks again before it runs anything.
var CATALOGUE_ID = /^[a-z][a-z0-9_.-]{0,79}$/;
// Spaces are allowed: Steam names its game shortcuts after the game ("From The Depths.desktop").
var DESKTOP_ID = /^[A-Za-z0-9_][A-Za-z0-9_.+ -]{0,250}\.desktop$/;
// A chosen home file waits in the resident under one of these, the only thing open-file's
// command line carries (see fileRequest).
var TOKEN = /^[0-9a-f]{32}$/;

// A row's kind; an older apps list sends a desktop id without one.
function kindOf(entry) {
    return typeof entry.kind === "string" ? entry.kind : typeof entry.id === "string" ? "app" : "";
}

// A row's identity across refreshes of its list: its kind and its desktop or catalogue id, or
// its home path; a shortcut (listed only) by its title and where it works.
function rowKey(entry) {
    if (!entry || typeof entry !== "object")
        return "";
    var kind = kindOf(entry);
    if ((kind === "file" || kind === "folder") && Array.isArray(entry.path))
        return kind + ":" + entry.path.join("/");
    if (typeof entry.id === "string" && entry.id.length)
        return kind + ":" + entry.id;
    if (typeof entry.title === "string" && entry.title.length)
        return kind + ":" + entry.title + "\n" + (typeof entry.subtitle === "string" ? entry.subtitle : "");
    return typeof entry.label === "string" && entry.label.length ? kind + ":" + entry.label : "";
}

// "dev:ino" for a [dev, ino] pair or two numbers, or "" when they are not whole numbers.
function identity(device, inode) {
    var parts = [device, inode];
    for (var i = 0; i < parts.length; ++i)
        if (typeof parts[i] !== "number" || !Number.isSafeInteger(parts[i]) || parts[i] < 0)
            return "";
    return device + ":" + inode;
}

function pathParts(path) {
    if (!Array.isArray(path) || !path.length || path.length > LIMITS.parts)
        return null;
    for (var i = 0; i < path.length; ++i) {
        var part = path[i];
        if (typeof part !== "string" || !part.length || part === "." || part === ".."
                || part.indexOf("/") >= 0 || part.indexOf("\u0000") >= 0)
            return null;
    }
    return path.slice();
}

// What open-file needs of a chosen home file or folder: {root, entry: "<dev>:<ino>", kind, path:
// [part, ...]}, or null when the row is no valid file row. payload is the list the row came from
// (its home root identity travels once per list).
function fileRequest(entry, payload) {
    if (!entry || typeof entry !== "object")
        return null;
    var kind = kindOf(entry);
    if (kind !== "file" && kind !== "folder")
        return null;
    var root = payload && Array.isArray(payload.root) && payload.root.length === 2
             ? identity(payload.root[0], payload.root[1]) : "";
    var item = identity(entry.dev, entry.ino);
    var parts = pathParts(entry.path);
    return root && item && parts ? {root: root, entry: item, kind: kind, path: parts} : null;
}

// The argv a chosen row runs, or null when it runs nothing (a shortcut is only listed; a row
// without a valid identity is never guessed at). payload is the list the row came from;
// prefix starts the command in a scope of its own (uwsm-app), empty for checks.
// - An app, or a home file (its app), opens through the prefix, so it never runs in the
//   palette's own scope. A file's path never shows in the command line: uwsm-app's daemon logs
//   every command it starts, so the row waits in the resident under `token` (fileRequest) and
//   open-file asks for it by that alone.
// - An action runs desktop-commands directly: it opens no window of its own (whatever it
//   launches goes through uwsm by itself), so it starts at once (runsAtOnce).
function command(entry, payload, commands, prefix, token) {
    if (!entry || typeof entry !== "object")
        return null;
    var direct = [commands, "--notify-errors"];
    var base = (prefix || []).concat(direct);
    var kind = kindOf(entry);
    if (kind === "app")
        return typeof entry.id === "string" && DESKTOP_ID.test(entry.id) ? base.concat(["open-app", entry.id]) : null;
    if (kind === "action")
        return typeof entry.id === "string" && CATALOGUE_ID.test(entry.id) ? direct.concat(["run-action", entry.id]) : null;
    if (kind === "file" || kind === "folder")
        return fileRequest(entry, payload) && typeof token === "string" && TOKEN.test(token)
               ? base.concat(["open-file", "--token", token]) : null;
    return null;
}

// Whether a chosen row runs the moment it is chosen rather than once the palette has faded:
// an action, which opens no window to wait for (a window action then also finds the window it
// was chosen for still focused).
function runsAtOnce(entry) {
    return !!entry && typeof entry === "object" && kindOf(entry) === "action";
}

// A request its caller has given up on: `until` (milliseconds since the epoch) has passed. The
// caller then shows the menu itself (fuzzel, the one-shot launcher), so the palette must not.
function isLate(request, now) {
    return !!request && typeof request.until === "number" && request.until > 0 && now > request.until;
}

// A string field: absent is the fallback; anything else must be a string within its limit.
function field(data, name, limit, fallback) {
    var value = data[name];
    if (value === undefined || value === null)
        return fallback;
    return typeof value === "string" && value.length <= limit ? value : null;
}

// One request line -> {op: "pick" | "open" | "dismiss", ...} or {error}. The error says what
// is wrong with the request, never what it contains.
function parseRequest(line) {
    if (typeof line !== "string" || line.length > LIMITS.line)
        return {error: "The request is too large."};
    var data;
    try {
        data = JSON.parse(line);
    } catch (error) {
        return {error: "The request is not JSON."};
    }
    if (!data || typeof data !== "object" || Array.isArray(data))
        return {error: "The request is not an object."};
    if (data.v !== 1)
        return {error: "Unsupported protocol version."};
    if (data.op === "dismiss")
        return {op: "dismiss"};
    if (data.op === "file")
        return typeof data.token === "string" && TOKEN.test(data.token) ? {op: "file", token: data.token}
                                                                       : {error: "Unknown file."};
    var until = deadline(data);
    if (until === null)
        return {error: "The until field is not a time."};
    if (data.op === "open")
        return MODES.indexOf(data.mode) >= 0 ? {op: "open", mode: data.mode, until: until} : {error: "Unknown launcher mode."};
    if (data.op === "pick") {
        var pick = parsePick(data);
        if (!pick.error)
            pick.until = until;
        return pick;
    }
    return {error: "Unknown request."};
}

// A request's `until` (when its caller stops waiting for the acknowledgement): 0 when absent,
// null when it is no time.
function deadline(data) {
    var until = data.until;
    if (until === undefined || until === null)
        return 0;
    return typeof until === "number" && Number.isSafeInteger(until) && until > 0 ? until : null;
}

function parsePick(data) {
    var rows = data.rows === undefined || data.rows === null ? [] : data.rows;
    if (!Array.isArray(rows))
        return {error: "Rows must be a list."};
    if (rows.length > LIMITS.rows)
        return {error: "Too many rows (at most " + LIMITS.rows + ")."};
    var text = field(data, "text", 8, rows.length ? "none" : "only");
    if (TEXT_MODES.indexOf(text) < 0)
        return {error: "Text must be none, allow or only."};
    // A menu with no rows is still a menu (fuzzel --only-match with nothing on stdin: one that
    // can only be cancelled), so it shows here rather than in fuzzel.
    var out = [];
    if (text !== "only") {
        for (var i = 0; i < rows.length; ++i) {
            var row = rows[i];
            if (!row || typeof row !== "object" || Array.isArray(row))
                return {error: "Each row must be an object."};
            var title = field(row, "title", LIMITS.text, null);
            var subtitle = field(row, "subtitle", LIMITS.text, "");
            var icon = field(row, "icon", LIMITS.icon, "");
            // What the query matches instead of the title and note (goose-pick: fuzzel's --match-nth).
            var search = field(row, "search", LIMITS.text, "");
            if (title === null || subtitle === null || icon === null || search === null)
                return {error: "Row " + i + " has a missing or oversized field."};
            out.push({title: title, subtitle: subtitle, icon: icon, search: search});
        }
    }
    var pick = {op: "pick", rows: out, text: text,
                title: field(data, "title", LIMITS.text, ""),
                placeholder: field(data, "placeholder", LIMITS.placeholder, ""),
                message: field(data, "message", LIMITS.text, ""),
                query: field(data, "query", LIMITS.text, ""),
                verb: field(data, "verb", LIMITS.verb, ""),
                icon: field(data, "icon", LIMITS.icon, "")};
    for (var name in pick)
        if (pick[name] === null)
            return {error: "The " + name + " field is not text within its limit."};
    // A chooser's current value (goose-pick --goose-selected): one of its rows, shown checked.
    var selected = data.selected === undefined || data.selected === null ? -1 : data.selected;
    if (!Number.isSafeInteger(selected) || selected < -1 || selected >= out.length)
        return {error: "The selected row is not one of the rows."};
    pick.selected = selected;
    return pick;
}
