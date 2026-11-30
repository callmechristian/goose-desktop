.pragma library
.import "Minimized.js" as Minimized
.import "WindowGroups.js" as WindowGroups

// GoOSe Notes in the shell, with no Quickshell in it, so tests/qml/tst_notes.qml runs it as it is. Note windows
// (Hyprland class goose-notes, titled "<note title> · <suffix>") are not running apps: the dock's center island and Alt+Tab leave them out, and the
// Notes button in the status island opens a browser of every note instead.
//
//   windows   which windows are notes: withoutNotes() is what the dock's apps are made of; windowKey() says when they changed
//   parse     what `desktop-notes browse` prints, checked
//   entries   every note with the state of its window: on screen, on another workspace, minimized or closed
//   search    the notes whose title or preview hold what was typed
//   activate  what a click on a note does: show its window, or have the Notes app open it
//   commands  what the browser's buttons launch
//
// A note's window is named "<note title> · <suffix>", the suffix being the random tail of the note's file name
// (notes_core.py window_title); the browser matches a window to its note by that suffix, as the app does, so a
// title that is briefly stale after an edit still finds its note.

var CLASS = "goose-notes";
var HELPER = "/home/xhr1s/.local/bin/desktop-notes";
var SEPARATOR = " · ";
var NOTE_FILE = /^[^\/\u0000]+\.md$/;
var LIMIT = 5000;
// What an unreadable note's row says in place of a preview.
var UNREADABLE = "Too large, not plain text, or no access";

// ---- Note windows

// A note's window: class goose-notes and the title of a note, which ends with the note's suffix. The app's other
// windows (the All notes library, titled "GoOSe Notes", and its dialogs) are ordinary windows: they stay in
// Alt+Tab and the dock, as nothing else in the shell can bring them back.
function isNoteWindow(window) {
    return !!window && WindowGroups.identity(window).toLowerCase() === CLASS && titleKey(window.title) !== "";
}

// `windows` (a QML list or an Array) without the note windows.
function withoutNotes(windows) {
    const list = windows || [];
    const out = [];
    for (let i = 0; i < list.length; i++) {
        if (list[i] && !isNoteWindow(list[i]))
            out.push(list[i]);
    }
    return out;
}

function noteWindows(windows) {
    const list = windows || [];
    const out = [];
    for (let i = 0; i < list.length; i++) {
        if (isNoteWindow(list[i]))
            out.push(list[i]);
    }
    return out;
}

// One line that says when a note window opened, closed, moved, was renamed, minimized or got its home workspace
// (the tag the minimize module adds a moment after the move): NotesModel keeps its list of note windows until it
// changes, so a title that changes in any other window never reaches the browser.
function windowKey(windows) {
    return noteWindows(windows).map(function (window) {
        return window.address + "|" + window.title + "|" + (window.workspace ? window.workspace.id + ":" + window.workspace.name : "")
            + "|" + Minimized.homeId(window);
    }).join(";");
}

// The suffix a note window's title ends with (notes_core.title_key), "" for any other title.
function titleKey(title) {
    const text = typeof title === "string" ? title : "";
    const at = text.lastIndexOf(SEPARATOR);
    return at < 0 ? "" : text.slice(at + SEPARATOR.length);
}

// The suffix of a note's file name, its random tail (notes_core.name_suffix).
function nameKey(name) {
    const text = typeof name === "string" ? name : "";
    const stem = text.endsWith(".md") ? text.slice(0, -3) : text;
    return stem.slice(stem.lastIndexOf("-") + 1) || stem;
}

// How many note windows are open, and how many of those are minimized: the Notes button's marks.
function counts(windows) {
    const list = noteWindows(windows);
    let minimized = 0;
    for (let i = 0; i < list.length; i++) {
        if (Minimized.isMinimized(list[i]))
            minimized++;
    }
    return {open: list.length, minimized: minimized};
}

// The Notes button's tooltip: "Notes", its shortcut (Super+N opens this browser), then what is open.
function buttonHint(c) {
    const open = c ? c.open : 0;
    if (open <= 0)
        return "Notes · Super+N";
    return "Notes · Super+N · " + open + " open" + (c.minimized > 0 ? " · " + c.minimized + " minimized" : "");
}

// ---- The listing

// `desktop-notes browse`'s output as a list of notes, or null when it is not that. Every field is checked,
// so a note with a bad name (a path, not Markdown) or no times never reaches a command or a row.
function parse(text) {
    let doc;
    try {
        doc = JSON.parse(text);
    } catch (e) {
        return null;
    }
    if (!doc || typeof doc !== "object" || !Array.isArray(doc.notes))
        return null;
    const out = [];
    for (let i = 0; i < doc.notes.length && out.length < LIMIT; i++) {
        const note = doc.notes[i];
        if (!note || typeof note.name !== "string" || !NOTE_FILE.test(note.name))
            continue;
        const edited = Number(note.edited);
        const workspace = Number(note.workspace);
        const title = typeof note.title === "string" ? note.title.trim() : "";
        out.push({
            name: note.name,
            key: typeof note.key === "string" && note.key !== "" ? note.key : nameKey(note.name),
            title: title || "Empty note",
            preview: typeof note.preview === "string" ? note.preview.trim() : "",
            readable: note.readable !== false,
            edited: isFinite(edited) && edited > 0 ? edited : 0,
            open: note.open === true,
            workspace: Number.isSafeInteger(workspace) && workspace > 0 ? workspace : 0
        });
    }
    return out;
}

// ---- The browser's rows

// Every note, the most recently edited first, with the state of its window:
//   here        a window on `workspace` (the dock's), "on screen"
//   elsewhere   a window on another workspace (`badge` is its number, `place` says where in words: "Workspace 5",
//               or a special workspace's name when it is on one)
//   minimized   a window on the minimize workspace (`badge`: the workspace it goes back to, when that is another one)
//   closed      no window
// `readable` is false for a note the Notes app cannot open (over 1 MiB, not text): it has no preview and nothing to
// open. `windows` are the shell's windows; the notes' are found among them by suffix, one window to a note.
function entries(notes, windows, workspace) {
    const live = noteWindows(windows);
    const claimed = {};
    const here = workspace && Number(workspace.id) > 0 ? Number(workspace.id) : 0;
    const hereName = workspace && Number(workspace.id) <= 0 ? String(workspace.name || "") : "";
    const out = [];
    const list = notes || [];
    for (let i = 0; i < list.length; i++) {
        const note = list[i];
        let at = -1;
        for (let j = 0; j < live.length && at < 0; j++) {
            if (!claimed[j] && titleKey(live[j].title) === note.key)
                at = j;
        }
        let window = null;
        let state = "closed";
        let shown = 0;
        let place = "";
        if (at >= 0) {
            claimed[at] = true;
            window = live[at];
            if (Minimized.isMinimized(window)) {
                state = "minimized";
                shown = Minimized.homeId(window);
                if (here > 0 && shown === here)
                    shown = 0;
            } else {
                const id = window.workspace ? Number(window.workspace.id) : 0;
                state = onWorkspace(window.workspace, here, hereName) ? "here" : "elsewhere";
                shown = state === "elsewhere" && id > 0 ? id : 0;
                if (state === "elsewhere")
                    place = id > 0 ? "Workspace " + id : specialName(window.workspace);
            }
        }
        out.push({name: note.name, key: note.key, title: note.title, preview: note.preview, readable: note.readable !== false,
                  edited: note.edited, state: state, badge: shown, place: place, window: window});
    }
    return out.sort(function (a, b) {
        return a.edited !== b.edited ? b.edited - a.edited : a.name < b.name ? 1 : a.name > b.name ? -1 : 0;
    });
}

// Is a window's workspace the dock's? A numbered workspace is compared by its number. A named one (a negative id,
// Show Desktop's workspace or a scratchpad) has no number to compare: it is the same workspace when its name is.
// With no workspace known for the dock (`here` 0, no name), a window on any numbered workspace counts.
function onWorkspace(windowSpace, here, hereName) {
    const id = windowSpace ? Number(windowSpace.id) : 0;
    if (here > 0)
        return id === here;
    if (hereName !== "")
        return id <= 0 && !!windowSpace && String(windowSpace.name || "") === hereName;
    return id > 0;
}

// Where a window on a special workspace (a scratchpad) is, in words: "Scratchpad" for "special:scratchpad".
function specialName(workspace) {
    const name = String(workspace && workspace.name || "").replace(/^special:/, "").trim();
    return name === "" ? "Another workspace" : name.charAt(0).toUpperCase() + name.slice(1);
}

// Letters as typed in a search: lower case, accents and case folded ("cafe" finds "Café").
function fold(text) {
    const plain = String(text || "");
    const base = typeof plain.normalize === "function" ? plain.normalize("NFD").replace(/[̀-ͯ]/g, "") : plain;
    return base.toLowerCase();
}

// The entries whose title or preview hold every word of `query`; all of them for a blank query. The order is kept.
function search(list, query) {
    const words = fold(query).split(/\s+/).filter(function (word) { return word.length > 0; });
    if (words.length === 0)
        return list || [];
    return (list || []).filter(function (entry) {
        const text = fold(entry.title + " " + entry.preview);
        return words.every(function (word) { return text.indexOf(word) >= 0; });
    });
}

// The header's second line: "12 notes · 2 open", "3 of 12 notes" while a search narrows the list, "" with no notes.
function summary(total, shown, open, searching) {
    if (total <= 0)
        return "";
    if (searching)
        return shown + " of " + total + (total === 1 ? " note" : " notes");
    return total + (total === 1 ? " note" : " notes") + (open > 0 ? " · " + open + " open" : "");
}

// What a state reads as: the row's words for screen readers, and the badge text.
function stateText(entry) {
    if (entry.state === "here")
        return "On screen";
    if (entry.state === "elsewhere") {
        if (entry.badge > 0)
            return "On workspace " + entry.badge;
        return entry.place ? "On " + entry.place.charAt(0).toLowerCase() + entry.place.slice(1) : "On another workspace";
    }
    if (entry.state === "minimized")
        return entry.badge > 0 ? "Minimized on workspace " + entry.badge : "Minimized";
    return "Closed";
}

// ---- Acting

// A click or Enter on a note: show its window (the shell restores a minimized one and focuses any other,
// switching workspace if it must), or have the Notes app open the note where the focus is. A note the app
// cannot read has no window to show and nothing to open: no action.
function activate(entry) {
    if (!entry)
        return null;
    if (entry.window)
        return {kind: "window", window: entry.window};
    if (entry.readable === false)
        return null;
    const command = openCommand(entry.name);
    return command.length > 0 ? {kind: "open", name: entry.name, command: command} : null;
}

// What the Notes buttons launch; "" and no command for a name that is not a plain note file name.
function openCommand(name) {
    return typeof name === "string" && NOTE_FILE.test(name) ? [HELPER, "open", name] : [];
}
function newCommand() {
    return [HELPER, "new"];
}
function listCommand() {
    return [HELPER, "list"];
}
function browseCommand() {
    return [HELPER, "browse"];
}
