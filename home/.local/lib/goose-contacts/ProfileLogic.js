.pragma library

// The words and arithmetic of the profile view and the editor's generated field blocks (CONTACTS-HUB.md 10), in plain JS.
// Everything here is driven by the field registry (profile_schema.json, op profile-schema): a field is
// {key, section, label, type, repeatable, core, model, known, params, storage, placeholder, help, derived, precision}.
// A contact is a `get` reply: the card model plus `profile` {known, derived, countries, languages, relations, suggestions}.

var NOTE_MARK = "Facts:";

function squash(text) {
    return String(text === undefined || text === null ? "" : text).replace(/\s+/g, " ").trim();
}

// A field whose model value is a list: every repeatable one, and the one-property lists (a channel ranking, the heat grid).
function isListField(field) {
    return !!field.repeatable || field.type === "rank" || field.type === "heatgrid" || field.type === "hours";
}

function fieldsOf(schema, section) {
    var all = schema && schema.fields ? schema.fields : [];
    var found = [];
    for (var at = 0; at < all.length; at++) {
        if (all[at].section === section)
            found.push(all[at]);
    }
    return found;
}

// The card model's value of a field: core fields live under their own model key, the rest under the registry key.
function valueOf(contact, field) {
    if (!contact)
        return isListField(field) ? [] : "";
    var value = contact[field.core ? field.model : field.key];
    return value === undefined || value === null ? (isListField(field) ? [] : "") : value;
}

// The trailing "Facts:" block of a note: its "- " lines.
function factLines(note) {
    var lines = String(note || "").split("\n");
    var mark = -1;
    for (var at = 0; at < lines.length; at++) {
        if (squash(lines[at]) === NOTE_MARK)
            mark = at;
    }
    if (mark < 0)
        return [];
    var found = [];
    for (var next = mark + 1; next < lines.length; next++) {
        if (!squash(lines[next]).length)
            continue;
        if (lines[next].indexOf("- ") !== 0)
            return [];
        found.push(lines[next].slice(2).trim());
    }
    return found;
}

function noteBody(note) {
    var lines = String(note || "").split("\n");
    var mark = -1;
    for (var at = 0; at < lines.length; at++) {
        if (squash(lines[at]) === NOTE_MARK)
            mark = at;
    }
    if (mark < 0)
        return String(note || "").replace(/\s+$/, "");
    for (var next = mark + 1; next < lines.length; next++) {
        if (squash(lines[next]).length && lines[next].indexOf("- ") !== 0)
            return String(note || "").replace(/\s+$/, "");
    }
    return lines.slice(0, mark).join("\n").replace(/\s+$/, "");
}

// Whether a field has something in it (the same rule as profile_schema.is_filled; the backend's `known.keys` is what the
// meter shows, this covers the fields that are not counted too: website and note).
function isFilled(contact, field) {
    if (!contact)
        return false;
    var value = valueOf(contact, field);
    if (field.type === "facts")
        return factLines(contact.note).length > 0;
    if (field.key === "note")
        return squash(noteBody(contact.note)).length > 0;
    if (field.type === "address") {
        for (var at = 0; at < value.length; at++) {
            var entry = value[at];
            if (squash(entry.street + entry.city + entry.region + entry.code + entry.country).length)
                return true;
        }
        return false;
    }
    if (field.type === "typedlist") {
        for (var each = 0; each < value.length; each++) {
            if (squash(value[each].value).length)
                return true;
        }
        return false;
    }
    if (isListField(field))
        return value.length > 0;
    return squash(value).length > 0;
}

function knownLine(contact) {
    var known = contact && contact.profile ? contact.profile.known : null;
    return known && known.m > 0 ? "Known: " + known.n + " of " + known.m : "";
}

function suggestionsFor(contact, key) {
    var found = [];
    var all = contact && contact.profile ? contact.profile.suggestions || [] : [];
    for (var at = 0; at < all.length; at++) {
        if (all[at].field === key)
            found.push(all[at]);
    }
    return found;
}

var LEVELS = {native: 3, fluent: 2, basic: 1};

function levelDots(level) {
    return LEVELS[level] || 0;
}

function optionLabel(options, key) {
    for (var at = 0; at < options.length; at++) {
        if (options[at].key === key)
            return options[at].label;
    }
    return key ? key.charAt(0).toUpperCase() + key.slice(1) : "";
}

// The vocabulary list of a param ("relation_kinds" is a name in vocab, or an inline list).
function optionsOf(schema, param) {
    if (!param)
        return [];
    var options = param.options;
    if (typeof options === "string")
        return (schema && schema.vocab && schema.vocab[options]) || [];
    var found = [];
    for (var at = 0; options && at < options.length; at++)
        found.push(typeof options[at] === "string" ? {key: options[at], label: options[at].charAt(0).toUpperCase() + options[at].slice(1)} : options[at]);
    return found;
}

function paramOf(field, key) {
    var params = field.params || [];
    for (var at = 0; at < params.length; at++) {
        if (params[at].key === key)
            return params[at];
    }
    return null;
}

// "15:00 Wed" and how far it is from here: "same time as you", "2 h ahead", "9 h behind".
function localTimeLine(derived, hereOffsetHours) {
    var found = derived ? derived.local_time : null;
    if (!found)
        return "";
    if (found.several)
        return "Several time zones";
    var head = found.time + " " + found.weekday;
    if (hereOffsetHours === undefined || hereOffsetHours === null)
        return head;
    var diff = found.offset - hereOffsetHours;
    if (Math.abs(diff) < 0.01)
        return head + " · same time as you";
    var hours = Math.abs(diff);
    var text = (hours % 1 === 0 ? hours : hours.toFixed(1)) + " h " + (diff > 0 ? "ahead" : "behind");
    return head + " · " + text;
}

function firstContactLine(derived) {
    var found = derived ? derived.first_contact : null;
    return found ? "First contact " + found.label + " via " + found.channel_name : "";
}

function ageLine(derived) {
    return derived && derived.age ? "Age " + derived.age.value : "";
}

// Derived lines for a field: [{text, source}] in a lighter style; the registry says which one a field has (`derived`).
function derivedFor(contact, field, hereOffsetHours) {
    var derived = contact && contact.profile ? contact.profile.derived : null;
    if (!derived || !field.derived)
        return [];
    if (field.derived === "age" && derived.age)
        return [{text: ageLine(derived), source: "from the birthday"}];
    if (field.derived === "local_time" && derived.local_time) {
        var text = localTimeLine(derived, hereOffsetHours);
        return [{text: (derived.local_time.several ? "" : "Local time ") + text, source: derived.local_time.several ? "add a city to see it" : "from " + derived.local_time.source}];
    }
    if (field.derived === "first_contact" && derived.first_contact)
        return [{text: firstContactLine(derived), source: "from your activity"}];
    return [];
}

// "6 Mar 2019" style labels for the date field in the editor: the precision of a value.
function precisionOf(value) {
    var text = squash(value);
    if (/^\d{4}$/.test(text))
        return "year";
    if (/^\d{4}-\d{2}$/.test(text))
        return "month";
    if (/^\d{4}-\d{2}-\d{2}$/.test(text))
        return "day";
    return text.length ? "invalid" : "";
}

function dateValid(value, precisions) {
    var text = squash(value);
    if (!text.length)
        return true;
    var level = precisionOf(text);
    if (level === "invalid" || precisions.indexOf(level) < 0)
        return false;
    var parts = text.split("-");
    var month = parts.length > 1 ? parseInt(parts[1], 10) : 1;
    var day = parts.length > 2 ? parseInt(parts[2], 10) : 1;
    if (month < 1 || month > 12 || day < 1)
        return false;
    var last = new Date(parseInt(parts[0], 10), month, 0).getDate();
    return day <= last && parseInt(parts[0], 10) >= 1;
}

function emptyValue(field) {
    return isListField(field) ? [] : "";
}

function clone(value) {
    return JSON.parse(JSON.stringify(value === undefined ? null : value));
}

function same(left, right) {
    return JSON.stringify(left) === JSON.stringify(right);
}

// Drops blank rows from a draft value before it is sent (an unfinished row is not an entry).
function cleanForSave(field, value) {
    if (!isListField(field))
        return squash(value);
    if (!field.repeatable) {   // a ranking or the heat grid: a plain list, kept as it is
        var plain = [];
        var source = value && value.length !== undefined ? value : [];
        for (var at = 0; at < source.length; at++)
            plain.push(typeof source[at] === "string" ? squash(source[at]) : source[at]);
        return plain;
    }
    var found = [];
    for (var at = 0; at < value.length; at++) {
        var entry = value[at];
        if (typeof entry === "string") {
            if (squash(entry).length)
                found.push(squash(entry));
            continue;
        }
        if (!squash(entry.value).length)
            continue;
        var copy = {};
        for (var key in entry)
            copy[key] = typeof entry[key] === "string" && key !== "value" ? squash(entry[key]) : entry[key];
        copy.value = squash(entry.value);
        found.push(copy);
    }
    return found;
}

// The fields a save sends: only the registry fields whose draft differs from what was loaded (so a card with a value the
// editor does not understand is not rewritten just because it was opened).
function changedFields(schema, draft, loaded) {
    var sent = {};
    var all = schema && schema.fields ? schema.fields : [];
    for (var at = 0; at < all.length; at++) {
        var field = all[at];
        if (field.core)
            continue;
        var now = cleanForSave(field, draft[field.key] === undefined ? emptyValue(field) : draft[field.key]);
        var before = cleanForSave(field, loaded[field.key] === undefined ? emptyValue(field) : loaded[field.key]);
        if (!same(now, before))
            sent[field.key] = now;
    }
    return sent;
}

// A relation entry in the editor's draft: {value, kind, name}.
function relationEntry(uid, kind, name) {
    return {value: uid, kind: kind || "friend", name: name || ""};
}

// Picker rows for a vocabulary list: [{key, label, flag, sub}] filtered by a query (case and diacritics folded).
function fold(text) {
    var folded = String(text === undefined || text === null ? "" : text).toLowerCase();
    if (folded.normalize)
        folded = folded.normalize("NFD");
    return folded.replace(/[̀-ͯ]/g, "");
}

function filterRows(rows, query) {
    var needle = fold(squash(query));
    if (!needle.length)
        return rows;
    var starts = [];
    var inside = [];
    for (var at = 0; at < rows.length; at++) {
        var hay = fold(rows[at].label + " " + (rows[at].key || "") + " " + (rows[at].sub || ""));
        var words = hay.split(/[^a-z0-9]+/);
        var begins = false;
        for (var each = 0; each < words.length; each++) {
            if (words[each].indexOf(needle) === 0)
                begins = true;
        }
        if (begins)
            starts.push(rows[at]);
        else if (hay.indexOf(needle) >= 0)
            inside.push(rows[at]);
    }
    return starts.concat(inside);
}

var MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

// "2019" -> "2019", "2019-03" -> "Mar 2019", "2019-03-14" -> "14 Mar 2019", "--03-14" -> "14 Mar"; anything else as written.
function dateLabel(value) {
    var text = squash(value);
    var found = /^(\d{4})(?:-(\d{2})(?:-(\d{2}))?)?$/.exec(text);
    if (found) {
        if (!found[2])
            return found[1];
        var name = MONTHS[parseInt(found[2], 10) - 1] || found[2];
        return found[3] ? parseInt(found[3], 10) + " " + name + " " + found[1] : name + " " + found[1];
    }
    var yearless = /^--(\d{2})-(\d{2})$/.exec(text);
    if (yearless)
        return parseInt(yearless[2], 10) + " " + (MONTHS[parseInt(yearless[1], 10) - 1] || yearless[1]);
    return text;
}
