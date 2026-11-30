.pragma library

// Return original indices: filtering never changes which backend entry runs.
// info (optional) is describeAll(entries): its lowercased search text saves
// lowercasing every entry again on each keystroke.
function filter(entries, query, info) {
    var words = query.trim().toLowerCase().split(/\s+/).filter(Boolean);
    var matches = [];
    for (var i = 0; i < entries.length; ++i) {
        var text = info && info[i] ? info[i].search : searchText(entries[i], "");
        var extra = info && info[i] && info[i].keywords ? info[i].keywords : keywordsOf(entries[i]);
        var score = 0, found = true, via = "";
        for (var w = 0; w < words.length; ++w) {
            var at = text.indexOf(words[w]);
            if (at >= 0) { score += at; continue; }
            // A word the name lacks may be one of the row's own keywords (GenericName, Keywords,
            // Comment, GoOSe's extra words). It always ranks below a name match, so a name wins.
            // A longer word tries the keywords before the loose subsequence match below, which
            // would otherwise let "sketch" find any title with those letters in order.
            var kw = words[w].length >= 4 ? keywordAt(extra, words[w]) : -1;
            if (kw >= 0) { score += KEYWORD_SCORE + kw; via = via || keywordHint(extra[kw], words[w]); continue; }
            // Subsequence matching retains the useful abbreviated-app search.
            var cursor = 0;
            for (var c = 0; c < words[w].length; ++c) {
                cursor = text.indexOf(words[w][c], cursor);
                if (cursor < 0) { found = false; break; }
                ++cursor;
            }
            if (found) { score += 1000 + cursor; continue; }
            kw = keywordAt(extra, words[w]);
            if (kw < 0) break;
            found = true;
            score += KEYWORD_SCORE + kw;
            via = via || keywordHint(extra[kw], words[w]);
        }
        if (found) matches.push({sourceIndex:i, label:entries[i].label, icon:entries[i].icon, score:score, via:via});
    }
    if (words.length) matches.sort(function(a,b) { return a.score-b.score || a.sourceIndex-b.sourceIndex; });
    return matches;
}

// A keyword-only match scores above (so ranks below) every name match, subsequence ones too.
var KEYWORD_SCORE = 5000;

// The extra words a row is found by besides its name: desktop-commands sends them as the entry's
// keywords (a list of strings), lowercased here once.
function keywordsOf(entry) {
    var list = entry && Array.isArray(entry.keywords) ? entry.keywords : [];
    var out = [];
    for (var i = 0; i < list.length; ++i)
        if (typeof list[i] === "string" && list[i].trim().length)
            out.push(list[i].trim().toLowerCase());
    return out;
}

// The index of the first keyword containing the word, or -1.
function keywordAt(list, word) {
    for (var i = 0; i < list.length; ++i)
        if (list[i].indexOf(word) >= 0)
            return i;
    return -1;
}

// What the row shows as the reason it matched: the keyword, or for a sentence (a Comment) just
// the word in it that matched.
function keywordHint(keyword, word) {
    if (keyword.length <= 24)
        return keyword;
    var parts = keyword.split(/\s+/);
    for (var i = 0; i < parts.length; ++i)
        if (parts[i].indexOf(word) >= 0)
            return parts[i].replace(/^[^\w]+|[^\w]+$/g, "");
    return word;
}

// What a query is matched against: the label (as before, so ranking is unchanged),
// then the raw category when the row shows another name for it ("Images" for a
// shortcut shown "In Swayimg"). An entry without a label matches on its fields.
function searchText(entry, category) {
    var text = typeof entry.label === "string" && entry.label.length ? entry.label
             : [entry.title, entry.subtitle, keyList(entry.keys).join(" ")].filter(function (part) {
                   return typeof part === "string" && part.length > 0; }).join("  ");
    if (category && text.toLowerCase().indexOf(category.toLowerCase()) < 0)
        text += "  " + category;
    return String(text).toLowerCase();
}

// ---- Presentation only. Nothing below changes which entries match, their
// order, or which backend index runs; it only gives each row its display parts.
//
// desktop-commands sends structured fields with each entry (title, subtitle,
// category, keys, kind, icon, and context: "In Swayimg" for keys that work only
// inside one app), and the launcher shows them as they are. Older data has only a
// label: "Title  ·  Category  [Keys]" for actions, "Name  ·  App" for apps and
// "relative/path  ·  File|Folder" for home files, which describe() still splits.
// Every row gets the same shape: a title, muted meta (category, "App" or the
// folder) and, for actions and shortcuts, the keys.

var sections = {action: "Actions", app: "Apps", file: "Files", folder: "Files", shortcut: "Shortcuts"};
// Action categories shown under another name (label data only: structured data
// names them itself). "Applications" actions open an app; shown as is, they
// would read like rows of the Apps section.
var categoryNames = {Applications: "Launch"};
// A file's glyph from its extension; the home's own folders use their GoOSe outlines.
var fileGlyphs = {};
[["file-image", "png jpg jpeg gif webp avif heic bmp svg tif tiff"],
 ["file-archive", "zip tar gz tgz xz bz2 zst 7z rar deb rpm appimage"],
 ["file-code", "py js mjs ts qml json toml yaml yml sh rs go c cc cpp h hpp css html htm lua java kt rb php sql"],
 ["file-text", "md txt pdf doc docx odt rtf csv log"],
 ["music", "mp3 flac ogg opus wav m4a aac"],
 ["film", "mp4 mkv webm mov avi m4v"]].forEach(function (group) {
    group[1].split(" ").forEach(function (ext) { fileGlyphs[ext] = group[0]; });
});
var homeFolders = {Desktop: "goose-folder-desktop", Documents: "goose-folder-documents",
                   Downloads: "goose-folder-download", Music: "goose-folder-music",
                   Notes: "goose-folder-notes", Pictures: "goose-folder-pictures",
                   Projects: "goose-folder-projects", Public: "goose-folder-publicshare",
                   Videos: "goose-folder-videos"};
function fileGlyph(name, folder, topLevel) {
    if (folder)
        return topLevel && homeFolders.hasOwnProperty(name) ? homeFolders[name] : "folder";
    var dot = name.lastIndexOf(".");
    var ext = dot > 0 ? name.slice(dot + 1).toLowerCase() : "";
    return fileGlyphs.hasOwnProperty(ext) ? fileGlyphs[ext] : "file";
}
var kinds = {action: "Action", app: "App", file: "File", folder: "Folder", shortcut: "Shortcut"};
// What Enter does to a row. The keyboard shortcuts guide only lists: its rows have no verb.
var verbs = {action: "Run", app: "Open", file: "Open", folder: "Open"};

// Key combinations as a list: ["Super+D", "Super+R"] (a string is one combination).
function keyList(value) {
    if (typeof value === "string")
        return value.trim().length ? [value.trim()] : [];
    if (!Array.isArray(value))
        return [];
    var out = [];
    for (var i = 0; i < value.length; ++i)
        if (typeof value[i] === "string" && value[i].trim().length)
            out.push(value[i].trim());
    return out;
}

// {title, subtitle, kind, keys, glyph, category, context, search} for one entry (glyph:
// an icon override or ""; keys: every combination, in order; context: "In Swayimg" or "").
function describe(entry) {
    entry = entry || {};
    var d = typeof entry.title === "string" && entry.title.trim().length ? fields(entry) : parse(entry.label);
    d.search = searchText(entry, d.category);
    d.keywords = keywordsOf(entry);
    return d;
}

// Structured data, shown as it is.
function fields(entry) {
    var kind = kinds.hasOwnProperty(entry.kind) ? entry.kind : "action";
    var title = entry.title.trim();
    var subtitle = typeof entry.subtitle === "string" ? entry.subtitle.trim() : "";
    return {title: title, subtitle: subtitle, kind: kind, keys: keyList(entry.keys),
            category: typeof entry.category === "string" ? entry.category : "",
            context: typeof entry.context === "string" ? entry.context.trim() : "",
            glyph: kind === "file" || kind === "folder" ? fileGlyph(title, kind === "folder", subtitle === "~") : ""};
}

// Label data (older desktop-commands): split the label into the same parts.
function parse(label) {
    var text = String(label || "").trim();
    var keys = [];
    // Only actions end in "[Keys]"; most labels (files) skip the pattern entirely.
    var shortcut = text.charAt(text.length - 1) === "]" ? text.match(/^(.*?)\s+\[([^\]]*)\]$/) : null;
    if (shortcut) {
        text = shortcut[1].trim();
        keys = keyList(shortcut[2].split(" / "));
    }
    var title = text, tail = "";
    var cut = text.lastIndexOf("·");
    if (cut > 0) {
        title = text.slice(0, cut).trim();
        tail = text.slice(cut + 1).trim();
    }
    if (tail === "App")
        return {title: title, subtitle: "", kind: "app", keys: keys, glyph: "", category: "", context: ""};
    if (tail === "File" || tail === "Folder") {
        var path = title.replace(/\/+$/, "");
        var slash = path.lastIndexOf("/");
        // File search is always rooted at the home folder.
        var name = slash >= 0 ? path.slice(slash + 1) : path;
        return {title: name, subtitle: slash >= 0 ? "~/" + path.slice(0, slash) : "~",
                kind: tail === "File" ? "file" : "folder", keys: keys,
                glyph: fileGlyph(name, tail === "Folder", slash < 0), category: "", context: ""};
    }
    return {title: title, subtitle: categoryNames.hasOwnProperty(tail) ? categoryNames[tail] : tail,
            kind: "action", keys: keys, glyph: "", category: tail, context: ""};
}

// Display parts per entry, computed once when the launcher data loads.
function describeAll(entries) {
    var out = [];
    for (var i = 0; i < entries.length; ++i)
        out.push(describe(entries[i]));
    return out;
}

// The filter's matches, in the same order, with display fields and section
// marks. Without a query the backend order (actions, apps, files) is shown in
// sections; with one, the ranked list is a single "Results" section. The
// keyboard shortcuts guide (mode "keys") shows the backend's sections ("Launch",
// "Windows", "In Swayimg"), whose labels then name each row's category, until a
// query ranks it into one "Shortcuts" list with the category back as meta. It
// shows every key combination; elsewhere the first one is enough for a hint.
function present(matches, info, query, mode) {
    var ranked = String(query || "").trim().length > 0;
    var guide = mode === "keys";
    var grouped = guide && !ranked;
    var out = [];
    var counts = {};
    for (var i = 0; i < matches.length; ++i) {
        var m = matches[i];
        var d = info[m.sourceIndex] || describe({label: m.label});
        var section = guide ? (grouped && d.subtitle ? d.subtitle : "Shortcuts")
                    : ranked ? "Results" : sections[d.kind] || "Results";
        // "App" tells kinds apart in mixed results; the Apps section already says it.
        var subtitle = d.subtitle || (d.kind === "app" && ranked ? kinds.app : "");
        // A row found only through a keyword says which, so the name gets learned ("Rnote · App · whiteboard").
        if (ranked && !guide && m.via)
            subtitle = subtitle ? subtitle + " · " + m.via : m.via;
        var row = {sourceIndex: m.sourceIndex, label: m.label, icon: m.icon, score: m.score,
                   title: d.title, subtitle: subtitle,
                   // The inline meta; a grouped guide's section label already says it.
                   meta: grouped ? "" : subtitle,
                   // Keys that work only inside one app say so at any width.
                   metaEssential: guide && d.context.length > 0,
                   kind: d.kind, keys: guide ? d.keys.slice() : d.keys.slice(0, 1), glyph: d.glyph,
                   tile: true, typed: false,
                   kindLabel: kinds[d.kind] || "", verb: guide ? "" : verbs[d.kind] || "Open",
                   ranked: ranked, section: section,
                   // What the section counts: "4 shortcuts", "122 actions", "1 result".
                   countNoun: guide ? "shortcut" : section.toLowerCase().replace(/s$/, ""),
                   sectionStart: i === 0 || out[i - 1].section !== section, sectionCount: 0};
        counts[section] = (counts[section] || 0) + 1;
        out.push(row);
    }
    for (var j = 0; j < out.length; ++j)
        if (out[j].sectionStart) out[j].sectionCount = counts[out[j].section];
    return out;
}

// ---- Picks: a desktop menu's own rows (goose-pick, through the resident's socket), shown
// in the palette's look. The pick's title is the rows' group label (a fixed heading over
// them, see pickHeading), Enter's verb is the pick's, and the rows keep the order they came
// in until a query ranks them. Indices still point into the pick's rows: the answer is the
// chosen row's index or the typed text, never a row's text.

// Enter's verb when the pick names none: a menu chooses, a text prompt is done.
var pickVerbs = {none: "Choose", allow: "Choose", only: "Done"};

// One pick row, {title, subtitle?, icon?, search?}, shown as it is. The subtitle is the muted
// meta goose-pick split off the row ("Davefx · Spanish (Spain)": "Spanish (Spain)"); the query
// matches both, or the row's own search text when it has one (fuzzel's --match-nth: Find files
// shows "2025.pdf  ~/Documents/Taxes" and matches "Documents/Taxes/2025.pdf", as Super+Space does).
function describeChoice(row) {
    row = row || {};
    var title = typeof row.title === "string" ? row.title.trim() : "";
    var subtitle = typeof row.subtitle === "string" ? row.subtitle.trim() : "";
    var search = typeof row.search === "string" && row.search.length ? row.search
               : subtitle.length ? title + "  " + subtitle : title;
    return {title: title, subtitle: subtitle, kind: "choice", keys: [],
            glyph: typeof row.icon === "string" ? row.icon.trim() : "", category: "", context: "",
            search: search.toLowerCase()};
}

function describeChoices(rows) {
    var out = [];
    for (var i = 0; i < rows.length; ++i)
        out.push(describeChoice(rows[i]));
    return out;
}

// Icon tiles on every row or on none (goose-style DESIGN): a pick shows them only when each
// of its rows names an icon; otherwise its rows keep the query's text edge.
function choiceIcons(info) {
    if (!info.length)
        return false;
    for (var i = 0; i < info.length; ++i)
        if (!info[i].glyph)
            return false;
    return true;
}

function pickVerb(pick) {
    pick = pick || {};
    return typeof pick.verb === "string" && pick.verb.trim().length ? pick.verb.trim()
         : pickVerbs[pick.text] || pickVerbs.none;
}

// The heading over a pick's rows: its title, and while a query filters the rows, how many
// match ("12 results"). A pick without a title shows no heading.
function pickHeading(pick, query, count) {
    var title = pick && typeof pick.title === "string" ? pick.title.trim() : "";
    var ranked = String(query || "").trim().length > 0;
    return {title: title, count: title.length && ranked && count > 0 ? count : -1};
}

// The filter's matches as pick rows, in the same order, then (text "allow") one row for the
// typed text: after the matches, the only row when nothing matches, and absent when the query
// is a row's own title. A row whose title is the query comes first, so Enter takes the row the
// query names ("1" among "10" and "1"). pick: {title, verb, text: "none" | "allow" | "only",
// icons, selected: the index of a chooser's current value, or -1}.
function presentPick(matches, info, query, pick) {
    pick = pick || {};
    var typed = String(query || "").trim();
    var wanted = typed.toLowerCase();
    var verb = pickVerb(pick);
    var tile = pick.icons === true;
    var exact = -1;
    var out = [];
    for (var i = 0; i < matches.length; ++i) {
        var m = matches[i];
        var d = info[m.sourceIndex] || describeChoice({});
        if (exact < 0 && wanted.length && d.title.toLowerCase() === wanted)
            exact = out.length;
        out.push(choiceRow(m.sourceIndex, d.title, d.subtitle, tile ? d.glyph : "", pick, verb));
    }
    if (exact > 0)
        out.unshift(out.splice(exact, 1)[0]);
    if (pick.text === "allow" && wanted.length && exact < 0) {
        var row = choiceRow(-1, "Use “" + typed + "”", "", tile ? "pencil" : "", pick, verb);
        row.typed = true;
        out.push(row);
    }
    return out;
}

function choiceRow(sourceIndex, title, subtitle, glyph, pick, verb) {
    return {sourceIndex: sourceIndex, label: "", icon: "", score: 0, title: title, subtitle: subtitle,
            meta: subtitle, metaEssential: false, kind: "choice", keys: [], glyph: glyph,
            tile: pick.icons === true, typed: false, kindLabel: "", verb: verb,
            // A chooser's current value: the picker check (never the cursor's Ember).
            selected: sourceIndex >= 0 && sourceIndex === pick.selected,
            // The heading over the rows (pickHeading) is the pick's one group label.
            section: "", countNoun: "result", sectionStart: false, sectionCount: -1};
}

// ---- Keys beyond the arrows, Enter and Esc: fuzzel's defaults, so a menu that moved from
// fuzzel to the palette answers the same keys. Tab chooses the only match or moves on (wrapping,
// as Shift+Tab does back), Ctrl+N/P move, Ctrl+Y chooses, Ctrl+G, Ctrl+[ and Ctrl+C close
// (Ctrl+C still copies a selection), Ctrl+Home/End go to the first or last row, Page Up/Down move
// by a page. The palette's action for a key press, or "" for the field's own keys.
var KEY = {tab: 0x01000001, backtab: 0x01000002, home: 0x01000010, end: 0x01000011, pageUp: 0x01000016,
           pageDown: 0x01000017, c: 0x43, g: 0x47, n: 0x4e, p: 0x50, y: 0x59, bracketLeft: 0x5b};
var MODIFIER = {shift: 0x02000000, control: 0x04000000, alt: 0x08000000, meta: 0x10000000};
function keyAction(key, modifiers, hasSelection) {
    var others = modifiers & (MODIFIER.alt | MODIFIER.meta);
    var control = (modifiers & MODIFIER.control) !== 0;
    var shift = (modifiers & MODIFIER.shift) !== 0;
    if (others)
        return "";
    if (!control) {
        if (key === KEY.tab) return shift ? "previousWrap" : "acceptOrNext";
        if (key === KEY.backtab) return "previousWrap";
        if (key === KEY.pageDown) return "pageDown";
        if (key === KEY.pageUp) return "pageUp";
        return "";
    }
    if (shift)
        return "";
    if (key === KEY.n) return "next";
    if (key === KEY.p) return "previous";
    if (key === KEY.y) return "accept";
    if (key === KEY.g || key === KEY.bracketLeft) return "cancel";
    if (key === KEY.c) return hasSelection ? "" : "cancel";
    if (key === KEY.home) return "first";
    if (key === KEY.end) return "last";
    return "";
}

// Whether a hover position (in window coordinates) is the pointer really moving, given where
// it last was ({x: -1, y: -1} before any hover). When the arrows scroll the list, rows slide
// under a still pointer and Qt sends the row now under it a hover move of its own; taking that
// as a pick pulled the cursor back up to wherever the pointer rested. The first hover after
// opening only says where the pointer rests.
function pointerMoved(last, at) {
    if (last.x < 0 && last.y < 0) return false;
    return Math.abs(at.x - last.x) >= 1 || Math.abs(at.y - last.y) >= 1;
}
