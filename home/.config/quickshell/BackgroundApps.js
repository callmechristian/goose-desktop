.pragma library

// The logic behind the dock's background apps slot, with no Quickshell and no kit in it, so
// tests/qml/tst_background_apps.qml runs it as it is. BackgroundAppsModel keeps the state,
// BackgroundApps and BackgroundAppsPanel draw it; what they show and send is decided here.
//
//   snapshot     what desktop-background-apps prints becomes plain, bounded app objects
//   order        apps keep the place they first showed, so a list never moves under the pointer
//   cluster      the slot's icons: up to three, from four on two and "+N"
//   tray         a tray item belongs to a listed app when its id, title or icon name matches
//                one of the app's `tray_hint`s (lowercase letters and digits only)
//   requests     a quit or force quit that was sent: "Quitting…", then after STUCK_MS "Still running"
//   row          what one row shows for its app, its request, its error and its open question; a row
//                whose app left says "Closed" while it fades out

var STUCK_MS = 10000;                   // a quit that takes longer offers Force quit
var MAX_APPS = 24;
var MAX_MENU_ENTRIES = 14;
var GAME_NAME_CUT = 40;                 // a game's name in a sentence
var DESKTOP_COMMANDS = "/home/xhr1s/.local/bin/desktop-commands";
var TASK_MANAGER = "/home/xhr1s/.local/bin/desktop-taskmanager";
var DESKTOP_ID = /^[A-Za-z0-9_][A-Za-z0-9_.+-]{0,250}\.desktop$/;
// Control, zero-width and bidi characters. A RegExp from text: the lexer reads a literal U+2028 as a line end.
var UNSAFE = new RegExp("[\\u0000-\\u001f\\u007f-\\u009f\\u200b-\\u200f\\u2028\\u2029\\u202a-\\u202e\\u2066-\\u2069]", "g");
// QsMenuButtonType and Qt.CheckState values: a tray menu entry hands them over as numbers.
var BUTTON_CHECKBOX = 1;
var BUTTON_RADIO = 2;
var STATE_CHECKED = 2;

function own(map, key) {
    return Object.prototype.hasOwnProperty.call(map, key);
}
function clean(value, limit) {
    return typeof value === "string" ? value.replace(UNSAFE, "").trim().slice(0, limit) : "";
}
function whole(value, limit) {
    var n = Number(value);
    return isFinite(n) && n >= 0 ? Math.min(Math.floor(n), limit) : 0;
}

// ---- What the helper sends

function sanitizeApp(raw) {
    if (!raw || typeof raw !== "object" || Array.isArray(raw))
        return null;
    var key = clean(raw.key, 200);
    // Keys index plain objects (requests, errors, rows): never one an object already has ("constructor").
    if (key === "" || key in Object.prototype)
        return null;
    var desktop = typeof raw.desktop === "string" && DESKTOP_ID.test(raw.desktop) ? raw.desktop : "";
    var hints = [];
    if (Array.isArray(raw.tray_hint)) {
        for (var i = 0; i < raw.tray_hint.length && hints.length < 12; i++) {
            var hint = clean(raw.tray_hint[i], 80);
            if (hint !== "")
                hints.push(hint);
        }
    }
    var games = [];
    if (Array.isArray(raw.games)) {
        for (var j = 0; j < raw.games.length && games.length < 12; j++) {
            var game = clean(raw.games[j], 80);
            if (game !== "")
                games.push(game);
        }
    }
    return {
        key: key,
        name: clean(raw.name, 80) || key,
        icon: clean(raw.icon, 80),
        desktop: desktop,
        kind: raw.kind === "service" ? "service" : "app",
        unit: clean(raw.unit, 200),
        procs: whole(raw.procs, 99999),
        mem: whole(raw.mem, 1e13),
        since: whole(raw.since, 1e11),
        subtitle: clean(raw.subtitle, 160),
        quit: ["steam", "unit", "terminate"].indexOf(raw.quit) >= 0 ? raw.quit : "terminate",
        open: raw.open === "desktop" && desktop !== "" ? "desktop" : "",
        // The running containers, when the helper counts them; -1 reads them from the subtitle.
        containers: Number.isInteger(raw.containers) && raw.containers >= 0 ? Math.min(raw.containers, 9999) : -1,
        // The names of the games Steam runs, which quitting Steam may end; none for any other app.
        games: games,
        trayHint: hints
    };
}

// One `apps` message: {seq, apps}, or null for anything else. Duplicates and extras are dropped.
function sanitizeSnapshot(message) {
    if (!message || typeof message !== "object" || message.type !== "apps" || !Array.isArray(message.apps))
        return null;
    var seen = {}, apps = [];
    for (var i = 0; i < message.apps.length && apps.length < MAX_APPS; i++) {
        var app = sanitizeApp(message.apps[i]);
        if (app && !own(seen, app.key)) {
            seen[app.key] = true;
            apps.push(app);
        }
    }
    return {seq: whole(message.seq, 1e12), apps: apps};
}

// A quit or force quit answer: {op, key, ok, error, code}, or null. `code` is why the helper refused
// ("gone" when the app had already closed, "protected", "not_yours", "failed"), or "".
function sanitizeResult(message) {
    if (!message || typeof message !== "object" || message.type !== "result"
            || (message.op !== "quit" && message.op !== "force"))
        return null;
    var key = clean(message.key, 200);
    if (key === "")
        return null;
    return {op: message.op, key: key, ok: message.ok === true, error: clean(message.error, 160), code: clean(message.code, 24)};
}

// Apps keep the place they first showed in; new ones join the end, in the order they came.
function orderApps(previousKeys, apps) {
    var rank = {};
    for (var i = 0; i < previousKeys.length; i++)
        rank[previousKeys[i]] = i;
    var known = apps.filter(function (app) { return own(rank, app.key); });
    known.sort(function (a, b) { return rank[a.key] - rank[b.key]; });
    return known.concat(apps.filter(function (app) { return !own(rank, app.key); }));
}

function sameApps(a, b) {
    return JSON.stringify(a) === JSON.stringify(b);
}

// ---- The slot

// Up to three icons; with four apps or more, two icons and "+N" for the rest.
function cluster(apps) {
    var n = apps.length;
    if (n <= 3)
        return {icons: apps.slice(0, n), more: 0};
    return {icons: apps.slice(0, 2), more: n - 2};
}

function slotHint(apps) {
    var names = apps.slice(0, 4).map(function (app) { return app.name; }).join(", ");
    if (apps.length > 4)
        names += " and " + (apps.length - 4) + " more";
    return "Running in the background" + (names !== "" ? " · " + names : "");
}

// The desktop entry's id as the icon lookup knows it ("steam.desktop" -> "steam").
function appId(app) {
    return app.desktop.replace(/\.desktop$/, "");
}

// ---- Tray items

// Lowercase letters and digits only: "Steam", "steam", "nm-applet" and "nm_applet" compare equal.
function normalize(text) {
    return String(text === undefined || text === null ? "" : text).toLowerCase().replace(/[^a-z0-9]/g, "");
}

// The icon's name from the url a tray item gives ("image://icon/steam_tray_mono?path=/x/y" -> "steam_tray_mono").
function iconName(source) {
    var text = String(source === undefined || source === null ? "" : source);
    var query = text.indexOf("?");
    if (query >= 0)
        text = text.slice(0, query);
    return text.slice(text.lastIndexOf("/") + 1).replace(/\.(png|svg|xpm)$/i, "");
}

// A name's comparable forms: normalised, and without trailing digits too ("discord1" is Discord's).
function forms(text) {
    var normal = normalize(text);
    if (normal === "")
        return [];
    var bare = normal.replace(/[0-9]+$/, "");
    return bare !== "" && bare !== normal ? [normal, bare] : [normal];
}

// Does the tray item {id, title, icon} belong to this app? Its id or title equals a hint; its icon
// name equals one or starts with one of four letters or more ("steam_tray_mono" starts with "steam").
function matchesTray(app, item) {
    var hints = [];
    for (var i = 0; i < app.trayHint.length; i++) {
        forms(app.trayHint[i]).forEach(function (form) {
            if (form.length >= 2 && hints.indexOf(form) < 0)
                hints.push(form);
        });
    }
    if (hints.length === 0 || !item)
        return false;
    var names = forms(item.id).concat(forms(item.title));
    if (names.some(function (name) { return hints.indexOf(name) >= 0; }))
        return true;
    return forms(iconName(item.icon)).some(function (name) {
        return hints.some(function (hint) { return name === hint || (hint.length >= 4 && name.indexOf(hint) === 0); });
    });
}

// Which tray item goes with which app: {key: index into items}. An item serves one app.
function assignTray(apps, items) {
    var taken = {}, out = {};
    apps.forEach(function (app) {
        for (var i = 0; i < items.length; i++) {
            if (!own(taken, i) && matchesTray(app, items[i])) {
                taken[i] = true;
                out[app.key] = i;
                return;
            }
        }
    });
    return out;
}

// The tray menu's own way out: "Exit Steam", "Quit Discord", "_Quit". An entry that is
// disabled, a separator or a submenu does not count.
function quitEntry(entries) {
    for (var i = 0; i < entries.length; i++) {
        var entry = entries[i];
        if (!entry || entry.isSeparator === true || entry.enabled === false || entry.hasChildren === true)
            continue;
        if (/^(quit|exit)\b/i.test(String(entry.text || "").replace(/&/g, "").replace(/^_/, "")))
            return entry;
    }
    return null;
}

// What the row's "..." menu lists from a tray menu: every entry but the quit one (the Quit
// button runs that), separators only between entries, submenus left out. Each item keeps its
// entry, which the menu triggers.
function menuItems(entries, quit) {
    var out = [];
    for (var i = 0; i < entries.length && out.length < MAX_MENU_ENTRIES * 2; i++) {
        var entry = entries[i];
        if (!entry || entry === quit || entry.hasChildren === true)
            continue;
        if (entry.isSeparator === true) {
            if (out.length > 0 && !out[out.length - 1].separator)
                out.push({entry: entry, separator: true, text: "", enabled: false, checkable: false, checked: false});
            continue;
        }
        var text = String(entry.text || "").replace(/&/g, "").replace(/^_/, "").trim();
        if (text === "")
            continue;
        out.push({entry: entry, separator: false, text: text, enabled: entry.enabled !== false,
                  checkable: entry.buttonType === BUTTON_CHECKBOX || entry.buttonType === BUTTON_RADIO,
                  checked: entry.checkState === STATE_CHECKED});
    }
    while (out.length > 0 && out[out.length - 1].separator)
        out.pop();
    return out.slice(0, MAX_MENU_ENTRIES);
}

// ---- Requests: a quit that was sent, until the app is gone

// {key: {op: "quit" | "force", via: "tray" | "helper", at: ms}}
function begin(requests, key, op, via, now) {
    var next = Object.assign({}, requests);
    next[key] = {op: op, via: via, at: now};
    return next;
}

// The map without the keys that left the apps (the same map when nothing did).
function keep(map, apps) {
    var present = {}, next = {}, dropped = false;
    apps.forEach(function (app) { present[app.key] = true; });
    Object.keys(map).forEach(function (key) {
        if (own(present, key))
            next[key] = map[key];
        else
            dropped = true;
    });
    return dropped ? next : map;
}

// Without one key (the same map when it was not there).
function without(map, key) {
    if (!own(map, key))
        return map;
    var next = Object.assign({}, map);
    delete next[key];
    return next;
}

// The requests that have waited STUCK_MS: {key: true}.
function stuckKeys(requests, now) {
    var out = {};
    Object.keys(requests).forEach(function (key) {
        if (now - requests[key].at >= STUCK_MS)
            out[key] = true;
    });
    return out;
}

// What a row says when the helper is not there to take a request (it starts again by itself).
var NOT_RUNNING = "The background apps list is restarting. Try again in a moment.";

// What a row calls taking its app away: a service is stopped (as the Task Manager's Services page says), an
// app quit. One set of words for the button, the waiting line, the question and the refusal.
function verbs(app) {
    return app.kind === "service"
        ? {quit: "Stop", force: "Force stop", quitting: "Stopping…", forcing: "Force stopping…"}
        : {quit: "Quit", force: "Force quit", quitting: "Quitting…", forcing: "Force quitting…"};
}

// The sentence under the row for a refused or failed request: what failed, then the helper's words.
function failure(result, app) {
    var v = verbs(app);
    var head = "Couldn't " + (result.op === "force" ? v.force : v.quit).toLowerCase() + " " + app.name + ".";
    if (result.error === "")
        return head;
    return head + " " + (/[.!?]$/.test(result.error) ? result.error : result.error + ".");
}

// ---- One row

// The running containers: the helper's count, or the "2 containers running" in its subtitle.
function containers(app) {
    if (app.containers >= 0)
        return app.containers;
    var match = /(\d+)\s+(?:running\s+)?containers?\b/i.exec(app.subtitle);
    return match ? parseInt(match[1], 10) : 0;
}

// "Warframe is running", "2 games are running": one game by its name (cut when it is long: the end of the
// sentence is what matters), more by their number.
function gamesRunning(games) {
    if (games.length !== 1)
        return games.length + " games are running";
    var name = games[0];
    return (name.length <= GAME_NAME_CUT ? name : name.slice(0, GAME_NAME_CUT - 1).trim() + "\u2026") + " is running";
}

// The question a quit asks first, or null when it needs none. Stopping a service that runs
// containers stops them too, quitting Steam may end the games it runs; a force quit always
// loses what is unsaved.
function question(app, op) {
    var v = verbs(app);
    if (op === "force")
        return {text: v.force + " " + app.name + "? Anything unsaved is lost.", accept: v.force};
    var n = containers(app);
    if (n > 0)
        return {text: v.quit + " " + app.name + "? " + n + " running container" + (n === 1 ? "" : "s") + " will stop.",
                accept: v.quit};
    if (app.games.length > 0)
        return {text: v.quit + " " + app.name + "? " + gamesRunning(app.games) + " and may close.", accept: v.quit};
    return null;
}

// What one row shows. `request` is the row's quit or force quit that is out (or undefined),
// `stuck` whether it has waited too long, `error` the last refusal (or ""), `ask` the open
// question's op ("quit", "force" or ""), `hasTray` that a tray item can bring the app back,
// `gone` that its app left and the row is fading out (it keeps no action: it is already over).
//   phase     idle | asking | quitting | forcing | stuck | closed
//   subtitle  the line under the name
//   canOpen   Open is offered; openEnabled whether it works right now
//   quit      "quit" the Quit button, "force" the Force quit button, "" neither (the question has its own)
//   label     that button's words (Quit, Stop, Force quit, Force stop)
//   busy      that button is waiting for the app to go
//   more      the "..." menu is offered
function rowView(app, request, stuck, error, ask, hasTray, gone) {
    var v = verbs(app);
    if (gone === true)
        return {phase: "closed", subtitle: "Closed", accept: "", canOpen: false, openEnabled: false, quit: "", label: v.quit,
                busy: false, more: false, error: ""};
    // A question that no longer applies (the containers are gone) is not asked.
    var asked = ask !== "" ? question(app, ask) : null;
    var phase = asked ? "asking"
        : !request ? "idle"
        : stuck ? "stuck"
        : request.op === "force" ? "forcing" : "quitting";
    var forced = phase === "stuck" || phase === "forcing";
    return {
        phase: phase,
        subtitle: phase === "asking" ? asked.text
            : phase === "quitting" ? v.quitting
            : phase === "forcing" ? v.forcing
            : phase === "stuck" ? "Still running" : app.subtitle,
        accept: asked ? asked.accept : "",
        canOpen: phase !== "asking" && (app.open === "desktop" || hasTray),
        openEnabled: phase === "idle" || phase === "stuck",
        quit: phase === "asking" ? "" : forced ? "force" : "quit",
        label: forced ? v.force : v.quit,
        busy: phase === "quitting" || phase === "forcing",
        more: phase !== "asking",
        error: phase === "asking" ? "" : error
    };
}

// What Quit does when pressed: "ask" (the question first), "tray" (the app's own menu entry),
// "helper" (desktop-background-apps quits it).
function quitRoute(app, hasQuitEntry, asked) {
    if (!asked && question(app, "quit") !== null)
        return "ask";
    return hasQuitEntry ? "tray" : "helper";
}

// The command that brings an app back by its desktop entry (the way the launcher starts an app
// row), or null when it has none.
function openCommand(app) {
    return app.open === "desktop" && app.desktop !== "" ? [DESKTOP_COMMANDS, "--notify-errors", "open-app", app.desktop] : null;
}

// The command that shows the Task Manager: on the page where the app is (a service on Services, an app
// on Apps), or just the window for no app.
function taskManagerCommand(app) {
    return app ? [TASK_MANAGER, "--page", app.kind === "service" ? "services" : "apps"] : [TASK_MANAGER];
}

// ---- The popover's list: apps keep their rows

// How the list's rows follow a new set of apps: rows whose app left are marked (they fade
// out, then go), rows whose app is back are revived, rows are updated where their fields
// changed and new apps are appended. `rows` are the list's rows with `key`, `gone` and the
// app's fields; the fields that change are compared one by one.
var FIELDS = ["name", "icon", "desktop", "kind", "subtitle", "open", "containers", "games"];

function rowFields(app) {
    var out = {};
    FIELDS.forEach(function (field) { out[field] = app[field]; });
    // A ListModel role holds text, not a list: one game to a line (a name has no line break in it).
    out.games = app.games.join("\n");
    return out;
}

// The games of a row's role.
function gamesOf(text) {
    return text === "" ? [] : text.split("\n");
}

function syncPlan(rows, apps) {
    var present = {}, have = {};
    apps.forEach(function (app) { present[app.key] = app; });
    var plan = {leave: [], revive: [], update: [], append: []};
    rows.forEach(function (row, index) {
        have[row.key] = true;
        if (!own(present, row.key)) {
            if (!row.gone)
                plan.leave.push(index);
            return;
        }
        if (row.gone)
            plan.revive.push(index);
        var fields = rowFields(present[row.key]);
        if (FIELDS.some(function (field) { return row[field] !== fields[field]; }))
            plan.update.push({index: index, fields: fields});
    });
    apps.forEach(function (app) {
        if (!own(have, app.key))
            plan.append.push(Object.assign({key: app.key, gone: false}, rowFields(app)));
    });
    return plan;
}
