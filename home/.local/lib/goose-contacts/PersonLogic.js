.pragma library
.import "ProfileLogic.js" as Profile

// The arithmetic and vocabulary lookups of the person-database views (CONTACTS-HUB.md 11), in plain JS: vocab entries and
// emoji for chips, dates (next birthday, name day, known years), their local time, the sunburst's categories, the heat
// grid and rank encodings the editors work on. Everything is driven by the field registry (profile_schema.json).

var DAY_MS = 86400000;

// ---- vocabulary ------------------------------------------------------------------------------------------------

function vocabList(schema, name) {
    return (schema && schema.vocab && schema.vocab[name]) || [];
}

function humanise(key) {
    var text = String(key === undefined || key === null ? "" : key).replace(/[-_]+/g, " ");
    return text.length ? text.charAt(0).toUpperCase() + text.slice(1) : "";
}

// {key, label, emoji?, icon?} for a vocab key; an unknown key still gets a readable label.
function entryOf(schema, name, key) {
    var list = vocabList(schema, name);
    for (var at = 0; at < list.length; at++) {
        if (list[at].key === key)
            return list[at];
    }
    return {key: key, label: humanise(key)};
}

function fieldOf(schema, key) {
    var all = schema && schema.fields ? schema.fields : [];
    for (var at = 0; at < all.length; at++) {
        if (all[at].key === key)
            return all[at];
    }
    return null;
}

function paramVocab(schema, field, paramKey) {
    var param = Profile.paramOf(field, paramKey);
    return param ? Profile.optionsOf(schema, param) : [];
}

function fieldsOfPanel(schema, panel) {
    var all = schema && schema.fields ? schema.fields : [];
    var found = [];
    for (var at = 0; at < all.length; at++) {
        if (all[at].panel === panel)
            found.push(all[at]);
    }
    return found;
}

// Known N of M over a list of fields: counted fields only; `keys` are the filled counted ones from the backend (profile.known).
function pips(fields, knownKeys) {
    var m = 0;
    var n = 0;
    for (var at = 0; at < fields.length; at++) {
        if (!fields[at].known)
            continue;
        m++;
        if (knownKeys.indexOf(fields[at].key) >= 0)
            n++;
    }
    return {n: n, m: m};
}

// ---- flags -----------------------------------------------------------------------------------------------------------

// The flag emoji of an ISO 3166 country code.
function flagOf(code) {
    var text = String(code || "").toUpperCase();
    if (!/^[A-Z]{2}$/.test(text))
        return "";
    return String.fromCodePoint(0x1F1E6 + text.charCodeAt(0) - 65, 0x1F1E6 + text.charCodeAt(1) - 65);
}

// The country a language is drawn with (its best-known home); languages not listed show their code instead of a flag.
var LANG_COUNTRY = {en: "GB", ro: "RO", fr: "FR", de: "DE", es: "ES", it: "IT", pt: "PT", ru: "RU", uk: "UA", pl: "PL", nl: "NL",
    hu: "HU", el: "GR", tr: "TR", ar: "SA", he: "IL", hi: "IN", ja: "JP", zh: "CN", ko: "KR", sv: "SE", da: "DK", no: "NO", nb: "NO",
    nn: "NO", fi: "FI", cs: "CZ", sk: "SK", bg: "BG", sr: "RS", hr: "HR", sl: "SI", sq: "AL", mk: "MK", bs: "BA", lt: "LT", lv: "LV",
    et: "EE", ga: "IE", is: "IS", ca: "ES", eu: "ES", gl: "ES", vi: "VN", th: "TH", id: "ID", ms: "MY", fa: "IR", ur: "PK", bn: "BD",
    ka: "GE", hy: "AM", az: "AZ", kk: "KZ", sw: "KE", af: "ZA", mt: "MT", lb: "LU", be: "BY", mo: "MD"};

function langFlag(code) {
    return flagOf(LANG_COUNTRY[String(code || "").toLowerCase()] || "");
}

// ---- emoji for free-text chips: the interest catalogue, then a default per field -------------------------------------

var FIELD_EMOJI = {interests: "✨", sports: "⚽", music: "🎵", books: "📚", films: "🎬", games: "🎮", food_likes: "🍽️",
                   food_dislikes: "🚫", drinks: "🥤", coffee: "☕", going_through: "🌀", circles: "👥", memories: "✨",
                   ask_about: "💬", avoid: "🚫", skills: "🛠️", help: "🤝", education: "🎓"};

function foldText(text) {
    return Profile.fold(Profile.squash(text));
}

function catalogEmoji(schema, text) {
    var needle = foldText(text);
    var catalog = vocabList(schema, "interest_catalog");
    for (var at = 0; at < catalog.length; at++) {
        var items = catalog[at].items || [];
        for (var each = 0; each < items.length; each++) {
            if (foldText(items[each].label) === needle)
                return items[each].emoji || "";
        }
    }
    return "";
}

function chipEmoji(schema, field, text) {
    var found = catalogEmoji(schema, text);
    if (found.length)
        return found;
    return FIELD_EMOJI[field.key] || "";
}

// Sports, drinks... in the catalogue's own categories as picker tabs: [{key, label, icon, items}].
function catalogTabs(schema) {
    return vocabList(schema, "interest_catalog");
}

// A gift's emoji: the catalogue first, then a few everyday words, else a present.
var GIFT_WORDS = [["coffee", "☕"], ["tea", "🍵"], ["pour-over", "☕"], ["ticket", "🎫"], ["jazz", "🎷"], ["book", "📚"], ["dune", "📚"],
    ["plant", "🌿"], ["herb", "🌿"], ["bear", "🧸"], ["toy", "🧸"], ["apron", "🧵"], ["wine", "🍷"], ["flower", "💐"], ["boot", "🥾"],
    ["pole", "🥾"], ["watch", "⌚"], ["shirt", "👕"], ["shoe", "👟"], ["lunch", "🍽️"], ["photo", "📷"], ["camera", "📷"], ["music", "🎵"],
    ["game", "🎮"], ["chocolate", "🍫"], ["cake", "🍰"], ["perfume", "🌸"], ["bag", "👜"], ["card", "💌"]];

function giftEmoji(schema, text) {
    var hay = foldText(text);
    for (var at = 0; at < GIFT_WORDS.length; at++) {
        if (hay.indexOf(GIFT_WORDS[at][0]) >= 0)
            return GIFT_WORDS[at][1];
    }
    var found = catalogEmoji(schema, text);
    return found.length ? found : "🎁";
}

// ---- dates ---------------------------------------------------------------------------------------------------------

// "2019", "2019-03", "2019-03-14", "--03-14" -> {year, month, day, precision}; null for anything else.
function parseDate(text) {
    var value = Profile.squash(text);
    var found = /^(\d{4})(?:-(\d{2})(?:-(\d{2}))?)?$/.exec(value);
    if (found) {
        return {year: parseInt(found[1], 10), month: found[2] ? parseInt(found[2], 10) : 0, day: found[3] ? parseInt(found[3], 10) : 0,
                precision: found[3] ? "day" : found[2] ? "month" : "year"};
    }
    var yearless = /^--(\d{2})-(\d{2})$/.exec(value);
    if (yearless)
        return {year: 0, month: parseInt(yearless[1], 10), day: parseInt(yearless[2], 10), precision: "yearless"};
    return null;
}

function midnight(nowMs) {
    var now = new Date(nowMs === undefined || nowMs === null ? Date.now() : nowMs);
    return new Date(now.getFullYear(), now.getMonth(), now.getDate());
}

// The next time a month/day comes round: {days, date, year}; today is 0 days. Feb 29 in a common year falls on Mar 1.
function nextOccurrence(month, day, nowMs) {
    var today = midnight(nowMs);
    for (var year = today.getFullYear(); year <= today.getFullYear() + 1; year++) {
        var date = new Date(year, month - 1, day);
        if (date.getMonth() !== month - 1)
            date = new Date(year, month, 1);
        if (date.getTime() >= today.getTime())
            return {days: Math.round((date.getTime() - today.getTime()) / DAY_MS), date: date, year: year};
    }
    return null;
}

// Whole years between a date with a year and today.
function yearsBetween(year, month, day, nowMs) {
    var today = midnight(nowMs);
    var years = today.getFullYear() - year;
    if (month && (today.getMonth() + 1 < month || (today.getMonth() + 1 === month && day && today.getDate() < day)))
        years--;
    return Math.max(0, years);
}

function ageOf(birthday, nowMs) {
    var parsed = parseDate(birthday);
    if (!parsed || parsed.precision !== "day")
        return -1;
    return yearsBetween(parsed.year, parsed.month, parsed.day, nowMs);
}

// "13 Nov" for a yearless value or a date; "" when there is none.
function monthDay(text) {
    var parsed = parseDate(text);
    if (!parsed || !parsed.month || !parsed.day)
        return "";
    return parsed.day + " " + Profile.MONTHS[parsed.month - 1];
}

// {days, label: "13 Nov", turns} for the next birthday; null without a month and day.
function nextBirthday(birthday, nowMs) {
    var parsed = parseDate(birthday);
    if (!parsed || !parsed.month || !parsed.day)
        return null;
    var next = nextOccurrence(parsed.month, parsed.day, nowMs);
    if (!next)
        return null;
    return {days: next.days, label: parsed.day + " " + Profile.MONTHS[parsed.month - 1], turns: parsed.year ? next.year - parsed.year : -1};
}

function nextNameday(nameday, nowMs) {
    var parsed = parseDate(nameday);
    if (!parsed || !parsed.month || !parsed.day)
        return null;
    var next = nextOccurrence(parsed.month, parsed.day, nowMs);
    return next ? {days: next.days, label: parsed.day + " " + Profile.MONTHS[parsed.month - 1]} : null;
}

// {years, months, text: "13", unit: "years"} since a date of any precision; null when unknown or in the future.
function sinceParts(since, nowMs) {
    var parsed = parseDate(since);
    if (!parsed || !parsed.year)
        return null;
    var today = midnight(nowMs);
    var months = (today.getFullYear() - parsed.year) * 12 + (today.getMonth() + 1 - (parsed.month || 1));
    if (months < 0)
        return null;
    if (months >= 24 || !parsed.month)
        return {years: Math.floor(months / 12), months: months, value: String(Math.max(0, Math.floor(months / 12))), unit: "years"};
    return {years: 0, months: months, value: String(months), unit: months === 1 ? "month" : "months"};
}

// Days since a date (any precision, month = its first day); -1 when unknown or in the future.
function daysSince(text, nowMs) {
    var parsed = parseDate(text);
    if (!parsed || !parsed.year)
        return -1;
    var then = new Date(parsed.year, (parsed.month || 1) - 1, parsed.day || 1);
    var days = Math.round((midnight(nowMs).getTime() - then.getTime()) / DAY_MS);
    return days < 0 ? -1 : days;
}

// "5 wk", "3 mo", "2 y", "today": the short wording of a span of days.
function spanParts(days) {
    if (days < 0)
        return null;
    if (days < 1)
        return {value: "Today", unit: ""};
    if (days < 14)
        return {value: String(days), unit: "d"};
    if (days < 60)
        return {value: String(Math.floor(days / 7)), unit: "wk"};
    if (days < 730)
        return {value: String(Math.floor(days / 30)), unit: "mo"};
    return {value: String(Math.floor(days / 365)), unit: "y"};
}

// "13 Nov", "Nov 2024", "2019" for entries; "" when unset.
function entryDate(text) {
    var parsed = parseDate(text);
    if (!parsed)
        return "";
    if (parsed.precision === "day")
        return parsed.day + " " + Profile.MONTHS[parsed.month - 1] + (parsed.year ? " " + parsed.year : "");
    if (parsed.precision === "month")
        return Profile.MONTHS[parsed.month - 1] + " " + parsed.year;
    return parsed.year ? String(parsed.year) : "";
}

// Newest first for dated entries (no date last); stable otherwise.
function sortByDateDesc(entries) {
    var tagged = [];
    for (var at = 0; at < entries.length; at++)
        tagged.push({entry: entries[at], at: at, stamp: dateStamp(entries[at].date)});
    tagged.sort(function (a, b) { return b.stamp !== a.stamp ? b.stamp - a.stamp : a.at - b.at; });
    return tagged.map(function (item) { return item.entry; });
}

function dateStamp(text) {
    var parsed = parseDate(text);
    if (!parsed || !parsed.year)
        return -1;
    return parsed.year * 10000 + (parsed.month || 0) * 100 + (parsed.day || 0);
}

// ---- their local time -----------------------------------------------------------------------------------------------

var WEEKDAYS = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];

// {hour, minute, weekday (0 = Monday), text "21:34", name "Wed"} from derived.local_time, moved forward by the time that has
// passed since the contact was loaded.
function localClock(localTime, elapsedMs) {
    if (!localTime || localTime.several || !localTime.time)
        return null;
    var pieces = String(localTime.time).split(":");
    var minutes = parseInt(pieces[0], 10) * 60 + parseInt(pieces[1], 10) + Math.floor(Math.max(0, elapsedMs || 0) / 60000);
    var day = WEEKDAYS.indexOf(localTime.weekday);
    if (day < 0)
        day = 0;
    day = (day + Math.floor(minutes / 1440)) % 7;
    minutes = minutes % 1440;
    var hour = Math.floor(minutes / 60);
    var minute = minutes % 60;
    return {hour: hour, minute: minute, weekday: day, name: WEEKDAYS[day],
            text: (hour < 10 ? "0" : "") + hour + ":" + (minute < 10 ? "0" : "") + minute};
}

// "+1 h" / "-2 h" / "same time" against the viewer's own offset.
function offsetText(localTime) {
    if (!localTime || localTime.several)
        return "";
    var hours = localTime.offset_hours;
    if (hours === undefined || hours === null)
        return "";
    if (Math.abs(hours) < 0.01)
        return "same time";
    var shown = Math.abs(hours) % 1 === 0 ? String(Math.abs(hours)) : Math.abs(hours).toFixed(1);
    return (hours > 0 ? "+" : "-") + shown + " h";
}

// ---- the sunburst -----------------------------------------------------------------------------------------------------

// Categories = the registry's sections; outer ring = the counted fields of each; filled = known (profile.known.keys).
// [{key, label, short, icon, color, fields: [{key, label, known: bool, panel}], n, m}]; sections without counted fields
// are left out.
function sunburst(schema, knownKeys) {
    var sections = schema && schema.sections ? schema.sections : [];
    var fields = schema && schema.fields ? schema.fields : [];
    var found = [];
    for (var at = 0; at < sections.length; at++) {
        var section = sections[at];
        var slices = [];
        var n = 0;
        for (var each = 0; each < fields.length; each++) {
            if (fields[each].section !== section.key || !fields[each].known)
                continue;
            var on = knownKeys.indexOf(fields[each].key) >= 0;
            if (on)
                n++;
            slices.push({key: fields[each].key, label: fields[each].label, known: on, panel: fields[each].panel || "", section: section.key});
        }
        if (slices.length)
            found.push({key: section.key, label: section.label, short: section.short || section.label, icon: section.icon || "info",
                        color: section.color || "#9AADB8", fields: slices, n: n, m: slices.length});
    }
    return found;
}

// ---- rank ("whatsapp,signal,!call" as a list) ---------------------------------------------------------------------------

function rankOrder(list) {
    var found = [];
    for (var at = 0; at < list.length; at++) {
        if (String(list[at]).charAt(0) !== "!")
            found.push(list[at]);
    }
    return found;
}

function rankNever(list) {
    var found = [];
    for (var at = 0; at < list.length; at++) {
        if (String(list[at]).charAt(0) === "!")
            found.push(String(list[at]).slice(1));
    }
    return found;
}

function rankCompose(order, never) {
    return order.concat(never.map(function (key) { return "!" + key; }));
}

// ---- the 7 x 24 heat grid (a flat list of 168 levels; 0 unset, 1 best, 2 good, 3 ok, 4 avoid) -----------------------------

function emptyGrid() {
    var grid = [];
    for (var at = 0; at < 168; at++)
        grid.push(0);
    return grid;
}

function gridOf(value) {
    var list = value && value.length !== undefined ? Array.prototype.slice.call(value) : [];
    return list.length === 168 ? list : emptyGrid();
}

function gridFilled(grid) {
    for (var at = 0; at < grid.length; at++) {
        if (grid[at])
            return true;
    }
    return false;
}

// A new grid with the rectangle (day0..day1, hour0..hour1) painted with `level` (0 erases).
function paintGrid(grid, day0, hour0, day1, hour1, level) {
    var next = grid.slice();
    var lowDay = Math.min(day0, day1);
    var highDay = Math.max(day0, day1);
    var lowHour = Math.min(hour0, hour1);
    var highHour = Math.max(hour0, hour1);
    for (var day = lowDay; day <= highDay; day++) {
        for (var hour = lowHour; hour <= highHour; hour++)
            next[day * 24 + hour] = level;
    }
    return next;
}

// "SAT-SUN · 10:00-14:00 -> BEST" style description of a painted rectangle.
function rangeText(day0, hour0, day1, hour1, levelLabel) {
    var d0 = Math.min(day0, day1);
    var d1 = Math.max(day0, day1);
    var h0 = Math.min(hour0, hour1);
    var h1 = Math.max(hour0, hour1) + 1;
    var days = d0 === d1 ? WEEKDAYS[d0] : WEEKDAYS[d0] + "-" + WEEKDAYS[d1];
    var pad = function (n) { return (n < 10 ? "0" : "") + n; };
    return days.toUpperCase() + " · " + pad(h0) + ":00-" + pad(h1 % 24 === 0 && h1 === 24 ? 24 : h1) + ":00 → " + levelLabel.toUpperCase();
}

// What the grid says in words: the best weekday evenings etc. Cheap summary used by the Reach panel and the narrow preview.
function gridSummary(grid) {
    var best = 0;
    var avoid = 0;
    for (var at = 0; at < grid.length; at++) {
        if (grid[at] === 1)
            best++;
        else if (grid[at] === 4)
            avoid++;
    }
    return {best: best, avoid: avoid};
}

// ---- small helpers for the views ----------------------------------------------------------------------------------------

function listOf(value) {
    if (value === undefined || value === null)
        return [];
    if (Array.isArray(value))
        return value;
    if (typeof value === "object" && value.length !== undefined)
        return Array.prototype.slice.call(value);
    return [];
}

// Entries of an entry-list field filtered by a param value: byParam(entries, "status", "idea").
function byParam(entries, key, value) {
    var found = [];
    for (var at = 0; at < entries.length; at++) {
        if ((entries[at][key] || "") === value)
            found.push(entries[at]);
    }
    return found;
}

// The ledger's open amount of work: entries not done.
function openCount(entries) {
    var count = 0;
    for (var at = 0; at < entries.length; at++) {
        if (entries[at].status !== "done")
            count++;
    }
    return count;
}

// A kid's age line: "7" from a birth year; "" when unknown.
function ageFromYear(year, nowMs) {
    var value = parseInt(year, 10);
    if (!isFinite(value))
        return "";
    var now = new Date(nowMs === undefined || nowMs === null ? Date.now() : nowMs);
    return String(Math.max(0, now.getFullYear() - value));
}

// "Ana" from "Ana Rusu"; the first word for greetings and placeholders.
function firstName(contact) {
    var parts = contact && contact.name_parts ? contact.name_parts : {};
    return parts.given || String(contact && contact.fn ? contact.fn : "").split(" ")[0] || "them";
}

// Initial letters for the avatar when there is no photo come from Avatar.qml; this is for the narrow preview chips.
function initialsOf(name) {
    var words = String(name || "").split(/[\s.]+/).filter(function (word) { return word.length && /[A-Za-z]/.test(word.charAt(0)); });
    return ((words[0] || "").charAt(0) + (words.length > 1 ? words[words.length - 1].charAt(0) : "")).toUpperCase();
}

// A field's help line with the value count, for tooltips.
function describeValue(field, value) {
    var list = listOf(value);
    return field.label + (list.length ? " · " + list.length : "");
}

// ---- chips: what a field's value looks like as a row of emoji chips -----------------------------------------------------

function countryName(schema, code) {
    var list = schema && schema.reference && schema.reference.countries ? schema.reference.countries : [];
    for (var at = 0; at < list.length; at++) {
        if (list[at].code === code)
            return list[at].name;
    }
    return code;
}

function languageName(schema, code) {
    var list = schema && schema.reference && schema.reference.languages ? schema.reference.languages : [];
    for (var at = 0; at < list.length; at++) {
        if (list[at].code === code)
            return list[at].name;
    }
    return code;
}

var EVENT_ICON = {moved: "house", job: "briefcase", baby: "baby", wedding: "rings", loss: "heart-crack", graduated: "graduation-cap",
                  health: "heart-pulse", trip: "plane", other: "star"};

// [{emoji, iconName, flag, label, sub, tone, dots, key}] for a field and its value. The view draws EmojiChips from them.
function chipItems(schema, field, value, nowMs) {
    var found = [];
    var list = listOf(value);
    var type = field.type;
    var warn = field.tone === "warn" ? "warn" : "normal";
    if (type === "chips") {
        for (var at = 0; at < list.length; at++)
            found.push({emoji: chipEmoji(schema, field, list[at]), label: list[at], tone: warn, key: list[at]});
    } else if (type === "icon-enum" || type === "enum") {
        var keys = field.repeatable ? list : (Profile.squash(value).length ? [value] : []);
        for (var each = 0; each < keys.length; each++) {
            var entry = entryOf(schema, field.vocab, keys[each]);
            found.push({emoji: entry.emoji || "", iconName: entry.emoji ? "" : entry.icon || "", label: entry.label, tone: warn, key: keys[each]});
        }
    } else if (type === "people-list") {
        var species = Profile.paramOf(field, "species");
        for (var kid = 0; kid < list.length; kid++) {
            var person = list[kid];
            if (species) {
                var sp = entryOf(schema, "pet_species", person.species || "other");
                found.push({emoji: person.species ? sp.emoji || "🐾" : "🐾", label: person.value, sub: person.species ? sp.label.toLowerCase() : "", key: person.value});
            } else {
                var age = ageFromYear(person.year, nowMs);
                found.push({emoji: "🧒", label: person.value, sub: age, key: person.value});
            }
        }
    } else if (type === "country") {
        for (var land = 0; land < list.length; land++) {
            var role = list[land].role || "";
            found.push({emoji: flagOf(list[land].value), label: countryName(schema, list[land].value), sub: role === "wish" ? "wish" : "",
                        tone: "normal", key: list[land].value, wish: role === "wish"});
        }
    } else if (type === "level-list") {
        for (var lang = 0; lang < list.length; lang++)
            found.push({emoji: langFlag(list[lang].value), label: languageName(schema, list[lang].value), dots: Profile.levelDots(list[lang].level), key: list[lang].value});
    } else if (type === "entry-list") {
        for (var row = 0; row < list.length; row++) {
            var item = list[row];
            var kind = item.type ? entryOf(schema, field.key === "life_events" ? "event_types" : "log_types", item.type) : null;
            found.push({emoji: field.key === "important_dates" ? "📅" : "", iconName: field.key === "life_events" ? EVENT_ICON[item.type] || "star" : field.icon || "",
                        label: item.value, sub: entryDate(item.date || item.from || ""), key: String(row), kindLabel: kind ? kind.label : ""});
        }
    } else if (type === "date") {
        if (Profile.squash(value).length)
            found.push({iconName: "calendar", label: Profile.dateLabel(value), key: String(value)});
    } else if (type === "text" || type === "multiline") {
        if (Profile.squash(value).length)
            found.push({emoji: FIELD_EMOJI[field.key] || "", label: String(value), key: String(value)});
    }
    return found;
}
