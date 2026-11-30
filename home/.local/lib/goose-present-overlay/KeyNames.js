.pragma library

// The presenting overlay's shortcut chips: what presenter-keys.lua sends (goose-keys:<mods>+<keycode>, an
// XKB keycode of the US layout the desktop types with) as key names, spelled as GooseKbd spells them
// (Ctrl, Shift, Alt, Super, Esc, Enter, Del, Tab, Space, the arrows as ↑ ↓ ← →), and the row of chips they make.
// Checked by tests/qml/tst_present_overlay.qml.

var EVENT = "goose-keys:";
var MODIFIERS = ["Super", "Ctrl", "Alt", "Shift"];
var REPEAT_MS = 1800;   // the same shortcut again within this long counts on its chip
var LIFE_MS = 1800;     // a chip fades this long after its last press
var MAX_CHIPS = 4;

var NAMES = {
    9: "Esc", 22: "Backspace", 23: "Tab", 36: "Enter", 51: "\\", 65: "Space", 104: "Enter", 107: "Print",
    110: "Home", 111: "↑", 112: "PgUp", 113: "←", 114: "→", 115: "End", 116: "↓", 117: "PgDn", 118: "Ins",
    119: "Del", 127: "Pause", 135: "Menu", 94: "<",
    // The number pad.
    63: "Num *", 79: "Num 7", 80: "Num 8", 81: "Num 9", 82: "Num −", 83: "Num 4", 84: "Num 5", 85: "Num 6",
    86: "Num +", 87: "Num 1", 88: "Num 2", 89: "Num 3", 90: "Num 0", 91: "Num .", 106: "Num /"
};
// Runs of the main block: the first keycode and the keys from there.
var ROWS = [[10, "1234567890-="], [24, "QWERTYUIOP[]"], [38, "ASDFGHJKL;'`"], [52, "ZXCVBNM,./"]];

// The name of a key, or "" for one this overlay does not name (then it shows nothing).
function label(code) {
    if (typeof code !== "number" || Math.floor(code) !== code)
        return "";
    if (code >= 67 && code <= 76)
        return "F" + (code - 66);
    if (code === 95)
        return "F11";
    if (code === 96)
        return "F12";
    if (NAMES.hasOwnProperty(code))
        return NAMES[code];
    for (var i = 0; i < ROWS.length; ++i) {
        var start = ROWS[i][0], keys = ROWS[i][1];
        if (code >= start && code < start + keys.length)
            return keys.charAt(code - start);
    }
    return "";
}

// A goose-keys event's text as {keys: ["Ctrl", "Shift", "T"], text: "Ctrl+Shift+T"}, or null for anything
// else (another event, an unknown key, modifiers out of order or twice).
function parse(data) {
    if (typeof data !== "string" || data.indexOf(EVENT) !== 0 || data.length > 64)
        return null;
    var parts = data.slice(EVENT.length).split("+");
    var code = parts.pop();
    if (!/^\d{1,3}$/.test(code))
        return null;
    var name = label(Number(code));
    if (name === "")
        return null;
    var last = -1;
    for (var i = 0; i < parts.length; ++i) {
        var at = MODIFIERS.indexOf(parts[i]);
        if (at <= last)
            return null;
        last = at;
    }
    var keys = parts.concat([name]);
    return {keys: keys, text: keys.join("+")};
}

// The chips after a press: the same shortcut pressed again soon counts on its chip (×2, ×3), anything else
// starts a chip on the right; the oldest go past MAX_CHIPS. A chip is {id, keys, text, count, at (ms)}.
function press(chips, combo, now, id) {
    var last = chips.length ? chips[chips.length - 1] : null;
    if (last && last.text === combo.text && now - last.at < REPEAT_MS) {
        var bumped = {id: last.id, keys: last.keys, text: last.text, count: last.count + 1, at: now};
        return chips.slice(0, -1).concat([bumped]);
    }
    var next = chips.concat([{id: id, keys: combo.keys, text: combo.text, count: 1, at: now}]);
    return next.length > MAX_CHIPS ? next.slice(next.length - MAX_CHIPS) : next;
}
// The chips still showing at `now`.
function prune(chips, now) {
    return chips.filter(function (chip) { return now - chip.at < LIFE_MS; });
}
// The accessible text of a chip: "Ctrl+Shift+T, 3 times".
function spoken(chip) {
    var names = {"↑": "Up", "↓": "Down", "←": "Left", "→": "Right", "Del": "Delete", "Esc": "Escape"};
    var text = chip.keys.map(function (key) { return names[key] || key; }).join("+");
    return chip.count > 1 ? text + ", " + chip.count + " times" : text;
}
