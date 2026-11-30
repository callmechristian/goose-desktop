.pragma library

// The world map's logic (WorldMap.qml), in plain JS so node can test it. The map data is the backend's `world-map` op
// (world_map.json: country shapes as SVG paths in a 2000-unit Miller projection, keyed by ISO alpha-2).

var COLORS = {home: "#F2803A", origin: "#E9C75F", visited: "#86B5AE", wish: "#9AADB8"};
var PRIORITY = ["home", "origin", "visited", "wish"];
var rings = {};         // code -> parsed rings, filled on demand by hit()

// {code: role} from the profile's countries (role home / origin) and travel (visited / wish); the strongest role wins.
function roles(profile) {
    var found = {};
    var sources = [profile.countries || [], profile.travel || []];
    for (var s = 0; s < sources.length; s++) {
        for (var at = 0; at < sources[s].length; at++) {
            var item = sources[s][at];
            var role = item.role || "visited";
            if (PRIORITY.indexOf(role) < 0)
                continue;
            if (!found[item.code] || PRIORITY.indexOf(role) < PRIORITY.indexOf(found[item.code]))
                found[item.code] = role;
        }
    }
    return found;
}

function counts(map) {
    var n = {home: 0, origin: 0, visited: 0, wish: 0};
    for (var code in map)
        n[map[code]]++;
    return n;
}

// The path of every country in one string (the dim land layer of the map).
function allPath(data) {
    var parts = [];
    for (var code in data.countries)
        parts.push(data.countries[code].d);
    return parts.join("");
}

// [[x, y, x, y, ...], ...] of a path "M x y L x y ... Z M ..." (whole units only).
function parseRings(d) {
    var found = [];
    var pieces = String(d).split("Z");
    for (var at = 0; at < pieces.length; at++) {
        var numbers = pieces[at].match(/-?\d+(?:\.\d+)?/g);
        if (numbers && numbers.length >= 6)
            found.push(numbers.map(Number));
    }
    return found;
}

function inside(flat, px, py) {
    var hit = false;
    var n = flat.length / 2;
    for (var i = 0, j = n - 1; i < n; j = i++) {
        var xi = flat[2 * i];
        var yi = flat[2 * i + 1];
        var xj = flat[2 * j];
        var yj = flat[2 * j + 1];
        if ((yi > py) !== (yj > py) && px < (xj - xi) * (py - yi) / (yj - yi) + xi)
            hit = !hit;
    }
    return hit;
}

// The country code under a map point (map units), "" for the sea. Holes count (Lesotho is not South Africa).
function hit(data, px, py) {
    for (var code in data.countries) {
        var box = data.countries[code].bb;
        if (px < box[0] || px > box[2] || py < box[1] || py > box[3])
            continue;
        if (!rings[code])
            rings[code] = parseRings(data.countries[code].d);
        var odd = false;
        for (var r = 0; r < rings[code].length; r++) {
            if (inside(rings[code][r], px, py))
                odd = !odd;
        }
        if (odd)
            return code;
    }
    return "";
}

// A dot's spot: the country's centre, or its dot for the countries too small for a shape ([x, y] or null).
function spot(data, code) {
    if (data.countries[code])
        return data.countries[code].c;
    return data.points && data.points[code] ? data.points[code] : null;
}

// Whether any of the countries lie in the Europe inset.
function anyEuropean(codes, europe) {
    var set = {};
    for (var at = 0; at < europe.codes.length; at++)
        set[europe.codes[at]] = true;
    for (var c = 0; c < codes.length; c++) {
        if (set[codes[c]])
            return true;
    }
    return false;
}

// The travel list after a click on a country: nothing -> visited -> wish list -> nothing. Home and origin countries are left to the
// country picker (null). Returns the new [{value, role}] list, or null when the click does not change travel.
function cycleTravel(travel, code, rolesOf) {
    if (rolesOf[code] === "home" || rolesOf[code] === "origin")
        return null;
    var list = [];
    var current = "";
    for (var at = 0; at < travel.length; at++) {
        if (travel[at].code === code || travel[at].value === code)
            current = travel[at].role || "visited";
        else
            list.push({value: travel[at].value || travel[at].code, role: travel[at].role || "visited"});
    }
    var next = current === "" ? "visited" : current === "visited" ? "wish" : "";
    if (next)
        list.push({value: code, role: next});
    return list;
}
