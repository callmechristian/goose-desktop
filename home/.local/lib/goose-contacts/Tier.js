.pragma library

// Tier palette and wording for the Rings look of GoOSe Contacts (CONTACTS-HUB.md 9.1): a warm-to-cool ramp,
// closest first. The backend's tier list (op tiers) decides the names and how many there are; the ring has
// one segment per tier and lights as many as the tier is close (Family lights all seven). Plain JS.

// Closest first: Family .. Recognisable.
var PALETTE = ["#F2803A", "#EBA14F", "#E9C75F", "#A8B99A", "#86B5AE", "#9AADB8", "#6A7378"];
var DEFAULT_TIERS = [
    {slug: "family", name: "Family", description: "Relatives, and people who are family to you"},
    {slug: "inner", name: "Inner circle", description: "The people who know you best, and you them"},
    {slug: "close", name: "Close friends", description: "Real friends you trust and confide in, even if you rarely talk now"},
    {slug: "friends", name: "Friends", description: "You know each other well and enjoy each other's company"},
    {slug: "good", name: "Good acquaintances", description: "You know them personally, their life and story, but you're not close"},
    {slug: "acquaintances", name: "Acquaintances", description: "You've met or dealt with them and know who they are, not much more"},
    {slug: "recognisable", name: "Recognisable", description: "A name or face you'd recognise, nothing more"}];
// Shown near every tier picker (CONTACTS-HUB.md 9.7): tier is familiarity, not frequency.
var PRINCIPLE = "Tier is how well you know someone, not how often you talk.";
var UNTIERED = "#555C5B";   // the dashed ring of a person without a tier
var BUSINESS = "#9AADB8";   // Theme.info: the business tile
var DIM = "#26272B";        // an unlit segment (warm white at 15% over the canvas)

function list(tiers) {
    return tiers && tiers.length ? tiers : DEFAULT_TIERS;
}

// Position of a tier slug in the list (0 = closest), -1 for none.
function indexOf(tiers, slug) {
    var all = list(tiers);
    for (var at = 0; at < all.length; at++) {
        if (all[at].slug === slug)
            return at;
    }
    return -1;
}

// How many segments light up: Family (first) = all of them, the furthest = 1; 0 for no tier.
function level(tiers, slug) {
    var at = indexOf(tiers, slug);
    return at < 0 ? 0 : list(tiers).length - at;
}

function segments(tiers) {
    return list(tiers).length;
}

// The colour of the tier at `at`; with other than seven tiers the ramp is stretched.
function colorAt(tiers, at) {
    var count = list(tiers).length;
    if (at < 0)
        return UNTIERED;
    var step = count <= 1 ? 0 : Math.round(at * (PALETTE.length - 1) / (count - 1));
    return PALETTE[Math.min(PALETTE.length - 1, step)];
}

// What a tier means ("" when the list has no wording for it).
function describe(tiers, slug) {
    var at = indexOf(tiers, slug);
    return at < 0 ? "" : (list(tiers)[at].description || "");
}

function color(tiers, slug) {
    return colorAt(tiers, indexOf(tiers, slug));
}

function name(tiers, slug) {
    var at = indexOf(tiers, slug);
    return at < 0 ? "" : list(tiers)[at].name;
}

// {slug: count} over contact summaries, with "" for people without a tier and "business".
function counts(tiers, contacts) {
    var found = {"": 0, business: 0};
    for (var at = 0; at < list(tiers).length; at++)
        found[list(tiers)[at].slug] = 0;
    for (var each = 0; each < contacts.length; each++) {
        var entry = contacts[each];
        if (entry.kind === "business")
            found.business++;
        else if (found[entry.tier || ""] === undefined)
            found[""]++;
        else
            found[entry.tier || ""]++;
    }
    return found;
}

// The strip filter a contact falls under: a tier slug, "" (no tier yet) or "business".
function bucket(tiers, entry) {
    if (entry.kind === "business")
        return "business";
    return indexOf(tiers, entry.tier || "") < 0 ? "" : entry.tier;
}

// ---- Time wording for the last-contact pill: "1 d", "2 w", "3 mo", "1 y".
function daysSince(epochSeconds, nowMs) {
    var at = Number(epochSeconds);
    if (!isFinite(at) || at <= 0)
        return -1;
    var now = nowMs === undefined || nowMs === null ? Date.now() : Number(nowMs);
    return Math.max(0, Math.floor((now - at * 1000) / 86400000));
}

function short(days) {
    if (days < 0)
        return "";
    if (days < 1)
        return "today";
    if (days < 14)
        return days + " d";
    if (days < 60)
        return Math.floor(days / 7) + " w";
    if (days < 365)
        return Math.floor(days / 30) + " mo";
    return Math.floor(days / 365) + " y";
}

// The big number and its unit for the last-contact panel: {n: "6", unit: "d"}; "today" is {n: "Today", unit: ""}.
function shortParts(days) {
    var text = short(days);
    if (!text.length)
        return {n: "", unit: ""};
    var at = text.indexOf(" ");
    return at < 0 ? {n: text.charAt(0).toUpperCase() + text.slice(1), unit: ""} : {n: text.slice(0, at), unit: text.slice(at + 1)};
}

// "hot" within a week (Ember-tinted pill), "warm" within a month, else "cold".
function warmth(days) {
    if (days < 0)
        return "none";
    return days <= 7 ? "hot" : days <= 30 ? "warm" : "cold";
}

// 1.0 this week .. 0.1 a year or more: the fading recency dot.
function recency(days) {
    if (days < 0)
        return 0;
    var steps = [[7, 1.0], [30, 0.72], [90, 0.48], [200, 0.3], [400, 0.16]];
    for (var at = 0; at < steps.length; at++) {
        if (days <= steps[at][0])
            return steps[at][1];
    }
    return 0.1;
}

var CHANNEL_ICONS = {whatsapp: "message-circle", telegram: "send-horizontal", mail: "mail", call: "phone", sms: "message-square"};

function channelIcon(channel) {
    return CHANNEL_ICONS[channel] || "message-circle";
}

// Newest first, then by name; people with no known contact last, by name.
function byLastContact(left, right) {
    var a = left.last_contact ? left.last_contact.at : 0;
    var b = right.last_contact ? right.last_contact.at : 0;
    if (a !== b)
        return b - a;
    var x = String(left.fn).toLowerCase();
    var y = String(right.fn).toLowerCase();
    return x < y ? -1 : x > y ? 1 : 0;
}

// Sweep's default for a person nobody marked (CONTACTS-HUB.md 9.7): the "ever" rule (default) says an acquaintance when
// there is any recorded interaction at any time, the "days" rule only when the last contact is within `days` days.
function recentContact(entry, days, nowMs) {
    var since = entry && entry.last_contact ? daysSince(entry.last_contact.at, nowMs) : -1;
    return since >= 0 && since <= days;
}

function everInTouch(entry) {
    return !!(entry && entry.last_contact && Number(entry.last_contact.at) > 0);
}

function knownContact(entry, rule, days, nowMs) {
    return rule === "days" ? recentContact(entry, days, nowMs) : everInTouch(entry);
}

// Sweep's two default tiers: the slugs when the list has them, else the last two (nearest of the pair first).
function sweepDefaults(tiers) {
    var all = list(tiers);
    var recent = indexOf(all, "acquaintances") >= 0 ? "acquaintances" : all[Math.max(0, all.length - 2)].slug;
    var older = indexOf(all, "recognisable") >= 0 ? "recognisable" : all[all.length - 1].slug;
    return {recent: recent, older: older};
}

function initials(text) {
    var parts = String(text || "").trim().split(/\s+/).filter(function (part) { return part.length > 0; });
    parts = parts.filter(function (part) { return /^[A-Za-zÀ-ɏ]/.test(part); });
    if (!parts.length)
        return "?";
    var first = parts[0].charAt(0);
    var last = parts.length > 1 ? parts[parts.length - 1].charAt(0) : "";
    return (first + last).toUpperCase();
}

var ARCHIVE_LABELS = {"dont-know": "Not known", spam: "Spam", temporary: "Temporary", automated: "Automated", other: "Other"};

function archiveLabel(reason) {
    return ARCHIVE_LABELS[reason] || "Archived";
}

// "archived 3 d ago" from a YYYY-MM-DD day.
function archivedAgo(day, nowMs) {
    var at = Date.parse(String(day || "") + "T12:00:00");
    if (!isFinite(at))
        return "";
    var days = daysSince(at / 1000, nowMs);
    return days < 1 ? "archived today" : "archived " + short(days) + " ago";
}

var MONTH_NAMES = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

// The 12 months ending now as [{key: "2026-10", label: "Oct", counts: {channel: n}, total}], oldest first,
// from the activity op's monthly rows [{channel, month, count}].
function monthBars(monthly, nowMs) {
    var now = new Date(nowMs === undefined || nowMs === null ? Date.now() : Number(nowMs));
    var bars = [];
    for (var back = 11; back >= 0; back--) {
        var index = now.getFullYear() * 12 + now.getMonth() - back;
        var year = Math.floor(index / 12);
        var month = index % 12;
        bars.push({key: year + "-" + (month < 9 ? "0" : "") + (month + 1), label: MONTH_NAMES[month], counts: {}, total: 0});
    }
    for (var at = 0; at < (monthly || []).length; at++) {
        var row = monthly[at];
        for (var each = 0; each < bars.length; each++) {
            if (bars[each].key === row.month) {
                bars[each].counts[row.channel] = (bars[each].counts[row.channel] || 0) + row.count;
                bars[each].total += row.count;
            }
        }
    }
    return bars;
}
