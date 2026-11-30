.pragma library

// Quick capture's pure helpers (CONTACTS-HUB.md 11.3; QuickCapture.qml, CaptureChips.qml): the gaps chips that pre-fill the box,
// the numbered spans of the typed text, the Known count the chips would reach, and the wording of the toast. Plain JS, no Qt.

// Registry fields a capture cannot fill (capture.py keeps the same list): they have their own editors or are not text facts.
var NOT_CAPTURED = ["photos", "tier", "facts", "note", "phones", "emails", "addresses", "log", "custom", "best_time", "channel_rank"];

// The unknown fields worth asking about first (the sparse.png order); the rest follow in registry order.
var PRIORITY = ["birthday", "country", "met", "messengers", "title", "languages", "kids", "diet", "looks", "introduced_by",
                "going_through", "interests", "pets", "status", "pronouns", "coffee", "gifts"];

// What the chip says, where the registry's own label reads worse as a question.
var LABELS = {"country": "Lives in", "title": "Job", "gifts": "Gift ideas", "interests": "Hobbies", "org": "Company"};
var ICONS = {"birthday": "cake", "country": "globe", "met": "handshake", "messengers": "message-circle", "title": "briefcase",
             "languages": "languages", "kids": "baby", "diet": "utensils", "looks": "eye", "introduced_by": "user-plus",
             "going_through": "sparkles", "interests": "trophy", "pets": "paw", "status": "heart", "pronouns": "user-round",
             "coffee": "utensils", "gifts": "gift", "org": "building"};

function capturable(field) {
    return !!field && NOT_CAPTURED.indexOf(field.key) < 0 && ["photos", "tier", "facts", "heatgrid", "custom", "typedlist", "address", "multiline", "rank"].indexOf(field.type) < 0;
}

function labelOf(field) {
    return LABELS[field.key] || field.label;
}

// The text a gap chip starts the box with: "Introduced by: ".
function promptFor(field) {
    return labelOf(field) + ": ";
}

// {chips: [{key, label, icon, prompt}], more} for the empty fields (`missing`: the keys the Known meter lacks).
function gaps(schema, missing, limit) {
    var fields = (schema && schema.fields) || [];
    var wanted = [];
    for (var at = 0; at < fields.length; at++) {
        if (capturable(fields[at]) && (missing || []).indexOf(fields[at].key) >= 0)
            wanted.push(fields[at]);
    }
    wanted.sort(function (a, b) {
        var one = PRIORITY.indexOf(a.key), two = PRIORITY.indexOf(b.key);
        one = one < 0 ? 999 : one;
        two = two < 0 ? 999 : two;
        return one - two;
    });
    var chips = [];
    for (var each = 0; each < wanted.length && each < limit; each++)
        chips.push({key: wanted[each].key, label: labelOf(wanted[each]), icon: ICONS[wanted[each].key] || "plus", prompt: promptFor(wanted[each])});
    return {chips: chips, more: Math.max(0, wanted.length - chips.length)};
}

// The text with a gap's prompt added: on its own line after what is already typed.
function withPrompt(text, prompt) {
    var current = String(text || "");
    if (!current.trim().length)
        return prompt;
    return current.replace(/\s+$/, "") + "\n" + prompt;
}

// ---- spans ---------------------------------------------------------------------------------------------------------------

// The recognised spans in text order, numbered from 1: [{number, id, start, end, chip}] in UTF-16 positions (span16). A span
// that overlaps an earlier one starts where that one ends, and is left out when nothing remains.
function spans(chips, textLength) {
    var found = [];
    for (var at = 0; at < chips.length; at++) {
        var s = chips[at].span16;
        if (s && s.length === 2 && s[0] >= 0 && s[1] > s[0] && s[1] <= textLength)
            found.push({id: chips[at].id, start: s[0], end: s[1], order: at});
    }
    found.sort(function (a, b) { return a.start !== b.start ? a.start - b.start : a.order - b.order; });
    var result = [];
    var edge = 0;
    for (var each = 0; each < found.length; each++) {
        var start = Math.max(found[each].start, edge);
        if (start >= found[each].end)
            continue;
        edge = found[each].end;
        result.push({id: found[each].id, start: start, end: found[each].end});
    }
    return result;
}

// The number a chip's span carries in the text, 0 when it has none (a log entry).
function numberOf(chips, id) {
    var order = chips.filter(function (chip) { return chip.span16; });
    var list = spans(order, 1e9);
    for (var at = 0; at < list.length; at++) {
        if (list[at].id === id)
            return at + 1;
    }
    return 0;
}

// ---- the Known count the chips would reach ----------------------------------------------------------------------------------

// {before, after, total, newKeys} for the chips still on offer (not dismissed). `known` is the capture reply's known block.
function reach(known, chips) {
    var fresh = [];
    for (var at = 0; at < chips.length; at++) {
        var keys = chips[at].gain_keys || [];
        for (var each = 0; each < keys.length; each++) {
            if (known.keys_before.indexOf(keys[each]) < 0 && fresh.indexOf(keys[each]) < 0)
                fresh.push(keys[each]);
        }
    }
    return {before: known.before, after: known.before + fresh.length, total: known.total, newKeys: fresh,
            keysAfter: known.keys_before.concat(fresh)};
}

// ---- wording ------------------------------------------------------------------------------------------------------------------

function details(count) {
    return count + (count === 1 ? " detail" : " details");
}

function toastText(count) {
    return "Added " + details(count);
}

function readLine(ms, count) {
    var seconds = (ms / 1000).toFixed(1);
    return "Read in " + seconds + " s · " + count + (count === 1 ? " suggestion" : " suggestions");
}

// The kicker under a chip's name: "KIDS · ADD", "DIET · SET · WAS VEGAN", "LOG ENTRY · TODAY".
function kicker(chip) {
    var parts = [chip.field_label, chip.op];
    if (chip.previous && chip.previous.length)
        parts.push("was " + chip.previous.join(", "));
    return parts.join(" · ");
}

// The pending chips, in order.
function pending(chips, states) {
    return chips.filter(function (chip) { return !states[chip.id]; });
}
