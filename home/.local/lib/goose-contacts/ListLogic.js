.pragma library
.import "Tier.js" as Tier
.import "Titles.js" as Titles

// The main list's sort, letter sections and filters (ContactListPane.qml). Plain JS over the list summaries
// (backend summary(): fn, given, family, kind, tier, sources, has_photo, has_note, phone_count, email_count, birthday,
// last_contact). Nothing here touches the UI, so it can be read and tested on its own.

var SORTS = [
    {key: "first", label: "First name", businessLabel: "Name"},
    {key: "last", label: "Last name", businessLabel: ""},
    {key: "recent", label: "Last contact", businessLabel: "Last contact"},
    {key: "tier", label: "Tier (closest first)", businessLabel: ""}];

// The letter rail: A to Z, then "#" for names that do not start with a letter.
var LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZ#".split("");

// x-goose-source values the Source filter offers, in menu order (the label is what the menu shows).
var SOURCES = [
    {key: "google", label: "Google"},
    {key: "phone", label: "Phone"},
    {key: "sim", label: "SIM"},
    {key: "mail", label: "Mail"},
    {key: "gaggle", label: "WhatsApp / Telegram"},
    {key: "phonelog", label: "Phone log"}];

var HAS = [
    {key: "phone", label: "Phone"},
    {key: "email", label: "E-mail"},
    {key: "birthday", label: "Birthday"},
    {key: "photo", label: "Photo"},
    {key: "note", label: "Note"}];

var LAST = [
    {key: "week", label: "Within a week", days: 7},
    {key: "month", label: "Within a month", days: 30},
    {key: "year", label: "Within a year", days: 365},
    {key: "never", label: "Never", days: -1}];

var SPECIAL = {"ł": "l", "ø": "o", "đ": "d", "ß": "s", "æ": "a", "œ": "o", "ı": "i", "ð": "d", "þ": "t"};

// Lower case without diacritics: "Ș" -> "s", "Ö" -> "o".
function fold(text) {
    var folded = String(text === undefined || text === null ? "" : text).toLowerCase();
    if (folded.normalize)
        folded = folded.normalize("NFD");
    folded = folded.replace(/[\u0300-\u036f]/g, "");
    return folded.replace(/[\u0142\u00f8\u0111\u00df\u00e6\u0153\u0131\u00f0\u00fe]/g, function (ch) { return SPECIAL[ch]; });
}

function words(text) {
    return String(text || "").trim().split(/\s+/).filter(function (word) { return word.length > 0; });
}

function isBusiness(entry) {
    return entry.kind === "business";
}

// N.given, else the first word of FN. A business sorts by its whole name.
function firstName(entry) {
    if (isBusiness(entry))
        return String(entry.fn || "").trim();
    var given = String(entry.given || "").trim();
    if (given.length)
        return given;
    var all = words(Titles.stripHonorifics(entry.fn));
    return all.length ? all[0] : "";
}

// N.family, else the last word of FN.
function lastName(entry) {
    if (isBusiness(entry))
        return String(entry.fn || "").trim();
    var family = String(entry.family || "").trim();
    if (family.length)
        return family;
    var all = words(Titles.stripHonorifics(entry.fn));
    return all.length ? all[all.length - 1] : "";
}

// "A".."Z" for a name starting with a letter (diacritics folded), else "#".
function letterOf(name) {
    var first = fold(String(name || "").trim()).charAt(0);
    return first >= "a" && first <= "z" ? first.toUpperCase() : "#";
}

// The name the letter sections and the letter filter follow for a sort mode ("" when the sort has no letters).
function letterName(entry, mode) {
    return mode === "first" ? firstName(entry) : mode === "last" ? lastName(entry) : "";
}

function lettered(mode) {
    return mode === "first" || mode === "last";
}

function letterRank(letter) {
    return letter === "#" ? 99 : letter.charCodeAt(0) - 65;
}

function compareText(left, right) {
    return left < right ? -1 : left > right ? 1 : 0;
}

function byFullName(left, right) {
    return compareText(fold(left.fn), fold(right.fn)) || compareText(String(left.uid), String(right.uid));
}

function byName(first, second) {
    // `first` and `second` pick the primary and the tie-break name for the sort mode.
    return function (left, right) {
        var a = first(left), b = first(right);
        var rank = letterRank(letterOf(a)) - letterRank(letterOf(b));
        if (rank) return rank;
        return compareText(fold(a), fold(b)) || compareText(fold(second(left)), fold(second(right))) || byFullName(left, right);
    };
}

// Comparator for a sort mode: first, last, recent (Tier.byLastContact) or tier (closest first, no tier last).
function comparator(mode, tiers) {
    if (mode === "last")
        return byName(lastName, firstName);
    if (mode === "recent")
        return Tier.byLastContact;
    if (mode === "tier") {
        var order = function (entry) {
            var at = isBusiness(entry) ? -1 : Tier.indexOf(tiers, entry.tier || "");
            return at < 0 ? 1000 : at;
        };
        return function (left, right) {
            return order(left) - order(right) || byName(firstName, lastName)(left, right);
        };
    }
    return byName(firstName, lastName);
}

function toggled(list, value) {
    var at = list.indexOf(value);
    var next = list.slice();
    if (at >= 0)
        next.splice(at, 1);
    else
        next.push(value);
    return next;
}

function hasThing(entry, key) {
    if (key === "phone") return Number(entry.phone_count) > 0;
    if (key === "email") return Number(entry.email_count) > 0 || String(entry.email || "").length > 0;
    if (key === "birthday") return String(entry.birthday || "").length > 0;
    if (key === "photo") return entry.has_photo === true || String(entry.photo || "").length > 0;
    if (key === "note") return entry.has_note === true;
    return false;
}

function lastMatches(entry, key, nowMs) {
    var days = entry.last_contact ? Tier.daysSince(entry.last_contact.at, nowMs) : -1;
    if (key === "never")
        return days < 0;
    for (var at = 0; at < LAST.length; at++) {
        if (LAST[at].key === key)
            return days >= 0 && days <= LAST[at].days;
    }
    return true;
}

function matchesSearch(entry, needle) {
    if (!needle.length)
        return true;
    return fold(entry.fn).indexOf(needle) >= 0
        || fold(entry.nickname).indexOf(needle) >= 0
        || fold(entry.org).indexOf(needle) >= 0
        || String(entry.email || "").toLowerCase().indexOf(needle) >= 0;
}

// The filters a set of options asks for, as one predicate. options: {kind, needle (already folded), tiers [], sources [],
// has [], last "", tierList, nowMs}. `kind` "" means both kinds. Tier filters only apply to people.
function predicate(options) {
    var tiers = options.kind === "business" ? [] : (options.tiers || []);
    var sources = options.sources || [];
    var has = options.has || [];
    var last = options.last || "";
    return function (entry) {
        if (options.kind && (isBusiness(entry) ? "business" : "person") !== options.kind)
            return false;
        if (tiers.length) {
            var bucket = Tier.bucket(options.tierList, entry);
            if (tiers.indexOf(bucket === "" ? "~none" : bucket) < 0)
                return false;
        }
        if (sources.length) {
            var found = false;
            for (var at = 0; at < sources.length; at++) {
                if ((entry.sources || []).indexOf(sources[at]) >= 0)
                    found = true;
            }
            if (!found)
                return false;
        }
        for (var each = 0; each < has.length; each++) {
            if (!hasThing(entry, has[each]))
                return false;
        }
        if (last.length && !lastMatches(entry, last, options.nowMs))
            return false;
        return matchesSearch(entry, options.needle || "");
    };
}

function select(entries, options) {
    return entries.filter(predicate(options));
}

// {A: n, ...} how many entries fall under each letter of the sort's name.
function letterCounts(entries, mode) {
    var found = {};
    for (var at = 0; at < entries.length; at++) {
        var letter = letterOf(letterName(entries[at], mode));
        found[letter] = (found[letter] || 0) + 1;
    }
    return found;
}

// Entries sorted for a mode, optionally narrowed to one letter.
function arrange(entries, mode, tiers, letter) {
    var rows = entries;
    if (letter && lettered(mode))
        rows = rows.filter(function (entry) { return letterOf(letterName(entry, mode)) === letter; });
    return rows.slice().sort(comparator(mode, tiers));
}

// The letter of every row, parallel to `rows` ("" when the mode has no sections).
function rowLetters(rows, mode) {
    return rows.map(function (entry) { return lettered(mode) ? letterOf(letterName(entry, mode)) : ""; });
}

// Human text for a chip: {group, value, label}.
function labelFor(list, key) {
    for (var at = 0; at < list.length; at++) {
        if (list[at].key === key)
            return list[at].label;
    }
    return key;
}

// Clean a stored selection: only known keys, no duplicates.
function cleanSelection(value, list) {
    var out = [];
    if (!value || !value.length)
        return out;
    for (var at = 0; at < value.length; at++) {
        for (var each = 0; each < list.length; each++) {
            if (list[each].key === value[at] && out.indexOf(value[at]) < 0)
                out.push(value[at]);
        }
    }
    return out;
}

function cleanTiers(value, tiers) {
    var out = [];
    if (!value || !value.length)
        return out;
    for (var at = 0; at < value.length; at++) {
        var slug = String(value[at]);
        if ((slug === "~none" || Tier.indexOf(tiers, slug) >= 0) && out.indexOf(slug) < 0)
            out.push(slug);
    }
    return out;
}
