.pragma library

// Steam games run as windows of class "steam_app_<N>". The desktop entries Steam writes for installed games
// (Exec=steam steam://rungameid/<N>, Icon=steam_icon_<N>) name them: this module is the one place that maps the
// class to such an entry, so the dock, the Alt+Tab switcher and every icon agree. It is pure (the callers pass
// DesktopEntries.applications.values) and indexes the entries once per set, not per call.
//
// Native Linux games keep their own class instead, usually the executable's name (From the Depths is
// "From_The_Depths.x86_64"). appEntry() finds their Steam entry by name once the ordinary lookup has failed,
// and ALIASES covers a class that looks nothing like the game's name.

var CLASS_RE = /^steam_app_([0-9]+)$/i;
var RUN_RE = /steam:\/\/(?:rungameid|run|launch)\/([0-9]+)/i;
var GENERIC = "Steam game";

// Lower-cased native class -> Steam app number, for classes the name match cannot find.
var ALIASES = {"cs2": "730"};

// Executable suffixes a native game's class carries: "From_The_Depths.x86_64", "Game.x64.exe", "Game-linux".
var SUFFIX_RE = /(\.(exe|x86_64|x86|x64|amd64|bin|appimage|sh)|[-_. ]?linux(64)?)$/i;

var cache = {entries: null, size: -1, map: {}, names: {}};

function appNumber(appId) {
    var m = CLASS_RE.exec(String(appId || "").trim());
    return m ? m[1] : "";
}

function isSteamApp(appId) {
    return appNumber(appId) !== "";
}

function execText(entry) {
    var parts = [];
    if (entry.execString)
        parts.push(String(entry.execString));
    if (entry.command)
        parts.push(Array.prototype.join.call(entry.command, " "));
    return parts.join(" ");
}

function index(entries) {
    var list = entries || [];
    var size = list.length === undefined ? -1 : list.length;
    if (cache.entries === entries && cache.size === size)
        return cache.map;
    var map = {};
    var names = {};
    for (var i = 0; i < size; i++) {
        var entry = list[i];
        if (!entry || !entry.name)
            continue;
        var m = RUN_RE.exec(execText(entry));
        if (!m)
            continue;
        if (!map[m[1]])
            map[m[1]] = entry;
        var key = nameKey(entry.name);
        if (key && !names[key])
            names[key] = entry;
    }
    cache = {entries: entries, size: size, map: map, names: names};
    return map;
}

// Letters and digits only, lower-cased: "From The Depths" and "From_The_Depths" both give "fromthedepths".
function nameKey(text) {
    return String(text || "").toLowerCase().replace(/[^a-z0-9]/g, "");
}

// A native class without its executable suffixes: "From_The_Depths.x86_64" -> "From_The_Depths".
function stem(appId) {
    var s = String(appId || "").trim();
    for (var prev = ""; prev !== s; ) {
        prev = s;
        s = s.replace(SUFFIX_RE, "");
    }
    return s;
}

// The Steam entry of a native game's window class (alias, else the same name as the entry), or null.
function nativeEntryFor(entries, appId) {
    if (!appId || isSteamApp(appId))
        return null;
    var map = index(entries);
    var alias = ALIASES[String(appId).trim().toLowerCase()];
    if (alias)
        return map[alias] || null;
    var key = nameKey(stem(appId));
    return key ? cache.names[key] || null : null;
}

// The desktop entry for any window class: a steam_app class by its number; otherwise `heuristic` (the
// caller's DesktopEntries.heuristicLookup, so a real entry always wins), then a native Steam game.
function appEntry(entries, appId, heuristic) {
    if (!appId)
        return null;
    if (isSteamApp(appId))
        return entryFor(entries, appId);
    var entry = heuristic ? heuristic(appId) : null;
    return entry || nativeEntryFor(entries, appId);
}

// The icon name of an entry. Steam writes Icon=steam when it saved no icon for the game (From the Depths),
// which would show the Steam client's own logo; such a game gets steam_icon_<N>, the glyph other games get.
function iconFor(entry) {
    if (!entry)
        return "";
    var icon = String(entry.icon || "");
    if (icon.toLowerCase() !== "steam")
        return icon;
    var m = RUN_RE.exec(execText(entry));
    return m ? "steam_icon_" + m[1] : icon;
}

// The name to show for any window class: its entry's name, "Steam game" for an unknown steam_app class,
// else "" (the caller falls back to WindowGroups.fallbackName).
function appName(entries, appId, heuristic) {
    var entry = appEntry(entries, appId, heuristic);
    if (entry && entry.name)
        return entry.name;
    return isSteamApp(appId) ? GENERIC : "";
}

// The desktop entry of the game behind `appId`, or null (not a steam_app class, or no entry for that game).
function entryFor(entries, appId) {
    var n = appNumber(appId);
    return n ? index(entries)[n] || null : null;
}

// The game's name: its desktop entry's, else the generic "Steam game"; "" when appId is not a steam_app class.
function nameFor(entries, appId) {
    var n = appNumber(appId);
    if (!n)
        return "";
    var entry = index(entries)[n];
    return entry ? entry.name : GENERIC;
}
