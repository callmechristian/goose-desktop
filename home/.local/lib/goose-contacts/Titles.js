.pragma library

// Honorific titles and post-nominals in names (CONTACTS-HUB.md 10.1): the same recognition as titles.py, for the UI (initials,
// the list's first/last-name fallback, the merge sheet's name split). A title ("Prof. Dr.") is N's prefix and a post-nominal
// ("PhD", "Jr.") is its suffix; a name is never reduced to nothing.

var SUGGESTED_TITLES = ["Dr.", "Prof.", "Prof. Dr.", "Conf. Dr.", "Lect. Dr.", "Ing.", "Dr. Ing.", "Arh.", "Av.", "Ec.",
                        "Dipl.-Ing.", "Mag.", "Rev.", "Fr."];
var SUGGESTED_SUFFIXES = ["PhD", "MD", "MBA", "Jr.", "Sr."];

var PREFIX_PLAIN = ("dr prof professor doctor ing conf lect drd asist mr mrs ms mx miss sir madam rev dl dna avocat dipl dipl-ing dr-ing").split(" ");
var PREFIX_DOTTED = ("av ec arh mag fr sf pr").split(" ");
var PREFIX_AFTER = {univ: ["conf", "prof", "lect", "asist"]};
var SUFFIX_PLAIN = ("phd md mba jr sr iii iv esq msc bsc dds cpa dvm dphil").split(" ");
var SUFFIX_DOTTED = ["ii"];

function squash(text) {
    return String(text === undefined || text === null ? "" : text).replace(/\s+/g, " ").trim();
}

function fold(token) {
    var text = String(token).toLowerCase();
    if (text.normalize)
        text = text.normalize("NFKD");
    return text.replace(/[̀-ͯ]/g, "").replace(/\./g, "");
}

function trimmed(token) {
    return String(token).replace(/[,;]+$/, "");
}

function isPrefix(token, previous) {
    var bare = trimmed(token);
    var word = fold(bare);
    if (!word.length)
        return false;
    if (PREFIX_PLAIN.indexOf(word) >= 0)
        return true;
    if (PREFIX_DOTTED.indexOf(word) >= 0 && bare.charAt(bare.length - 1) === ".")
        return true;
    return PREFIX_AFTER[word] !== undefined && PREFIX_AFTER[word].indexOf(previous) >= 0;
}

function isSuffix(token) {
    var bare = trimmed(token);
    var word = fold(bare);
    return SUFFIX_PLAIN.indexOf(word) >= 0 || (SUFFIX_DOTTED.indexOf(word) >= 0 && bare.charAt(bare.length - 1) === ".");
}

// {prefix, core, suffix}: titles in front, the name, post-nominals behind. Nothing is stripped when no word would be left.
function splitHonorifics(text) {
    var clean = squash(text);
    var words = clean.length ? clean.split(" ") : [];
    if (!words.length)
        return {prefix: "", core: "", suffix: ""};
    var start = 0;
    var previous = "";
    while (start < words.length && isPrefix(words[start], previous)) {
        previous = fold(trimmed(words[start]));
        start++;
    }
    var end = words.length;
    while (end - 1 > start && isSuffix(words[end - 1]))
        end--;
    if (start >= end)
        return {prefix: "", core: clean, suffix: ""};
    var core = words.slice(start, end);
    core[core.length - 1] = trimmed(core[core.length - 1]);
    return {prefix: words.slice(0, start).join(" "), core: core.join(" "),
            suffix: words.slice(end).map(trimmed).join(" ")};
}

function stripHonorifics(text) {
    return splitHonorifics(text).core;
}
