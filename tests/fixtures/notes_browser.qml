import QtQuick
import QtTest
import Quickshell
import "goose-style"
import "Notes.js" as Notes

// For tests/test_notes_ui.py (the shell's own files are copied beside it): the dock's Notes button with its real
// PopupWindow and card, and the card on its own, in a FloatingWindow of a real Quickshell (offscreen), on the real
// NotesModel in test mode (the fixture hands it what `desktop-notes browse` would print) and fake windows: there is
// no Hyprland here. Keys are sent as the window system delivers them. Everything a click would ask of the shell
// (a window shown, a command run) is recorded. Logs PASS and FAIL lines, then ALL PASSED or FAILED n.
FloatingWindow {
    id: win
    visible: true
    implicitWidth: 960
    implicitHeight: 760
    color: "#101214"

    property int failures: 0
    property var shownWindows: []           // windows the slot asked the shell to show
    property var launched: []               // commands it asked the shell to run
    property var closes: []                 // the key panel's close requests (animated or not)
    property bool auto: false               // answer each read with the five notes, as the helper would a moment later
    property int mark: 0                    // feed.runs at the start of a step
    property real scrolled: 0               // the list's contentY when it was scrolled to the end
    property var delegates: ({})            // the rows built then, by object name
    readonly property var two: ({id: 2, name: "2"})
    readonly property var five: ({id: 5, name: "5"})
    readonly property var hidden: ({id: -98, name: "special:goose-minimized"})
    readonly property string helper: "/home/xhr1s/.local/bin/desktop-notes"
    readonly property double stamp: Math.floor(Date.now() / 1000)

    function tag(seq, home) { return "goose-minimized:" + seq + ":" + home + ":HDMI-A-1:-1748:377:924:624:0:0:d:0"; }
    // A window as Quickshell has it: an object with its title, workspace and details; no Wayland handle.
    component FakeWindow: QtObject {
        property string address: ""
        property string title: ""
        property string app: "goose-notes"
        property var tags: []
        property var workspace: null
        property var wayland: null
        readonly property var lastIpcObject: ({address: "0x" + address, class: app, initialClass: app, tags: tags,
                                               workspace: workspace ? {id: workspace.id, name: workspace.name} : null})
    }
    FakeWindow { id: shopping; address: "a1"; title: "Shopping list · aaaaaa"; workspace: win.two }
    FakeWindow { id: plan; address: "b2"; title: "Plan for Monday · bbbbbb"; workspace: win.five }
    FakeWindow { id: recipe; address: "c3"; title: "Recipe: lemon cake · cccccc"; workspace: win.hidden; tags: [win.tag(4, "w3")] }
    FakeWindow { id: terminal; address: "d4"; title: "Terminal"; app: "foot"; workspace: win.two }
    // The app's All notes library: a goose-notes window, but not a note's.
    FakeWindow { id: library; address: "e5"; title: "GoOSe Notes"; workspace: win.two }

    function file(key) { return "2026-10-22-100000-" + key + ".md"; }
    function listing(notes) { return JSON.stringify({version: 1, notes: notes}); }
    function note(key, title, preview, ago, over) {
        return Object.assign({name: win.file(key), key: key, title: title, preview: preview, edited: win.stamp - ago,
                              open: false, workspace: 0}, over || {});
    }
    // Nine notes, so the list scrolls (five rows show).
    readonly property var nine_notes: five_notes.concat([
        note("ffffff", "Tax receipts", "folder on the desk", 30 * 86400),
        note("gggggg", "Gift ideas", "book · scarf", 31 * 86400),
        note("hhhhhh", "Trip", "train at 9", 32 * 86400),
        note("iiiiii", "Old list", "nothing", 33 * 86400)
    ])
    readonly property var five_notes: [
        note("aaaaaa", "Shopping list", "milk · eggs · bread", 120),
        note("bbbbbb", "Plan for Monday", "call the shop · book the room", 3 * 3600),
        note("cccccc", "Recipe: lemon cake", "3 eggs · 200 g sugar", 26 * 3600),
        note("dddddd", "Ideas", "", 3 * 86400),
        note("eeeeee", "Café Țara", "Ștefan întreabă ceva", 20 * 86400)
    ]

    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }
    function same(a, b) { return Qt.colorEqual(a, b); }
    // Every object under `root` (items, a popup's content, a list's delegates) that `match` accepts.
    function findAll(root, match) {
        const out = [], seen = [], stack = [root];
        while (stack.length > 0) {
            const item = stack.pop();
            if (!item || seen.indexOf(item) !== -1)
                continue;
            seen.push(item);
            if (match(item))
                out.push(item);
            for (const key of ["contentItem", "data", "children"]) {
                const kids = item[key];
                if (kids && typeof kids === "object" && typeof kids.length === "number") {
                    for (let i = 0; i < kids.length; ++i)
                        stack.push(kids[i]);
                } else if (kids && typeof kids === "object")
                    stack.push(kids);
            }
        }
        return out;
    }
    function named(root, name) { return findAll(root, item => item.objectName === name)[0] || null; }
    function rows(root) {
        return findAll(root, item => typeof item.objectName === "string" && item.objectName.startsWith("notesRow-"))
            .sort((a, b) => a.index - b.index);
    }
    function rowNames(root) { return rows(root).map(row => row.title); }
    // Which of the state badges a row shows.
    function badges(row) {
        return ["notesWorkspace", "notesMinimized", "notesOnScreen"].filter(name => {
            const badge = named(row, name);
            return badge !== null && badge.visible;
        });
    }
    function workspaceBadge(row) { const b = named(row, "notesWorkspace"); return b && b.visible ? b.text : ""; }
    function ages(root) { return rows(root).map(row => row.edited); }
    // A key as the window system delivers it to the window (TestEvent wants all three arguments).
    function key(code) { events.keyClick(code, Qt.NoModifier, -1); }
    function lastLaunch() { return launched.length > 0 ? launched[launched.length - 1] : ""; }

    NotesModel {
        id: feed
        testMode: true
        windows: [shopping, plan, recipe, terminal, library]
    }

    // The button and its popover, as the dock has them.
    Row {
        x: 560
        y: 700
        spacing: 10
        Rectangle { width: 30; height: 40; color: "#335" }
        NotesSlot {
            id: slot
            objectName: "notesSlot"
            model: feed
            workspace: win.two
            onWindowRequested: window => win.shownWindows = win.shownWindows.concat([window.address])
            onLaunchRequested: command => win.launched = win.launched.concat([command.join(" ")])
        }
    }
    function button() { return named(slot, "notesButton"); }

    // The card on its own in the window, for the keys: the window system's key events reach this window.
    NotesPanel {
        id: card
        x: 20
        y: 20
        feed: feed
        workspace: win.two
        shown: true
        onCloseRequested: animated => win.closes = win.closes.concat([animated])
        onWindowRequested: window => win.shownWindows = win.shownWindows.concat(["key:" + window.address])
        onLaunchRequested: command => win.launched = win.launched.concat(["key:" + command.join(" ")])
    }
    TestEvent { id: events }
    Timer {
        interval: 10
        repeat: true
        running: win.auto
        onTriggered: if (feed.busy) feed.receive(win.listing(win.five_notes))
    }

    // Steps run one after the other; each waits for its condition (at most 6 s) before the next.
    property var steps: []
    property int at: 0
    function next() {
        if (at >= steps.length) {
            console.log(failures === 0 ? "ALL PASSED" : "FAILED " + failures);
            Qt.exit(failures === 0 ? 0 : 1);
            return;
        }
        const s = steps[at++];
        s.run();
        poll.condition = s.until || function () { return true; };
        poll.verify = s.verify;
        poll.name = s.name;
        poll.left = 6000;
        poll.start();
    }
    Timer {
        id: poll
        interval: 25
        repeat: true
        property var condition: null
        property var verify: null
        property string name: ""
        property int left: 0
        onTriggered: {
            left -= interval;
            let ok = false;
            try { ok = condition(); } catch (e) { ok = false; }
            if (ok || left <= 0) {
                stop();
                if (!ok) { win.failures++; console.log("FAIL " + name + ": timed out waiting"); }
                else if (verify) {
                    try { verify(); } catch (e) { win.failures++; console.log("FAIL " + name + ": " + e); }
                }
                win.next();
            }
        }
    }

    Component.onCompleted: {
        steps = [
            {name: "the button before anything is open", run: function () {},
             until: function () { return button() !== null; },
             verify: function () {
                 const b = button();
                 check("a notebook with its shortcut and what is open (Super+N opens this browser)", [b.iconName, b.hint],
                       ["notebook-pen", "Notes · Super+N · 3 open · 1 minimized"]);
                 check("a mark for each note window, a ring for the minimized one", [b.running, b.count, b.minimizedCount, b.marked], [true, 3, 1, true]);
                 check("no popover, no read", [slot.popupVisible, feed.viewers, feed.runs, feed.loaded], [false, 0, 0, false]);
             }},
            {name: "a click opens the popover and asks for the notes", run: function () { button().clicked(); },
             until: function () { return slot.popupVisible && feed.runs === 1; },
             verify: function () {
                 check("one browser is open and the read is out", [feed.viewers, feed.loading], [1, true]);
                 check("held while open", button().held, true);
             }},
            {name: "the notes arrive", run: function () { feed.receive(win.listing(win.five_notes)); win.auto = true; },
             until: function () { return rows(slot).length === 5; },
             verify: function () {
                 check("every note, the most recently edited first", win.rowNames(slot),
                       ["Shopping list", "Plan for Monday", "Recipe: lemon cake", "Ideas", "Café Țara"]);
                 const r = rows(slot);
                 check("on screen here", [badges(r[0]), workspaceBadge(r[0])], [["notesOnScreen"], ""]);
                 check("on another workspace: where, and not \"on screen\"", [badges(r[1]), workspaceBadge(r[1])], [["notesWorkspace"], "Workspace 5"]);
                 check("minimized, to go back to workspace 3", [badges(r[2]), workspaceBadge(r[2])], [["notesWorkspace", "notesMinimized"], "3"]);
                 check("closed: no badge", [badges(r[3]), badges(r[4])], [[], []]);
                 check("\"On screen\" is a state: neutral, with its dot, not Ember", [named(r[0], "notesOnScreen").tone, named(r[0], "notesOnScreen").dot], ["neutral", true]);
                 check("closed rows read muted, the others do not", r.map(row => row.muted), [false, false, false, true, true]);
                 check("the first row is the keyboard cursor", r.map(row => row.current), [true, false, false, false, false]);
                 check("title and preview", [r[0].title, r[0].subtitle], ["Shopping list", "milk · eggs · bread"]);
                 check("a note with no preview has none to show", r[3].subtitle, "");
                 check("the header counts the notes and what is open", named(slot, "notesSummary").text, "5 notes · 3 open");
                 check("ages in the Notes app's words", ages(slot), ["Edited 2 min ago", "Edited 3 h ago", "Edited 1 d ago", "Edited 3 d ago", "Edited " + GooseStyle.shortDate(win.stamp - 20 * 86400, Date.now())]);
                 check("screen readers hear the state", r[1].Accessible.description, "On workspace 5. Edited 3 h ago. call the shop · book the room.");
                 check("the keyboard is in the search", named(slot, "notesSearch").activeFocus, true);
             }},
            {name: "typing narrows the list; the cursor goes to the first match", run: function () { named(slot, "notesSearch").text = "eggs"; },
             until: function () { return rows(slot).length === 2; },
             verify: function () {
                 check("title or preview holds the word", win.rowNames(slot), ["Shopping list", "Recipe: lemon cake"]);
                 check("the header says how many", named(slot, "notesSummary").text, "2 of 5 notes");
                 check("the cursor is on the first", rows(slot).map(row => row.current), [true, false]);
                 check("the list keeps its height", named(slot, "notesList").height > 0, true);
             }},
            {name: "accents and case are folded", run: function () { named(slot, "notesSearch").text = "CAFE tara"; },
             until: function () { return rows(slot).length === 1; },
             verify: function () { check("found", win.rowNames(slot), ["Café Țara"]); }},
            {name: "nothing matches", run: function () { named(slot, "notesSearch").text = "zzz"; },
             until: function () { return named(slot, "notesEmpty").visible; },
             verify: function () {
                 const empty = named(slot, "notesEmpty");
                 check("a state of its own", [empty.title, empty.body, empty.iconName], ["No matching notes", "Try another word.", "search"]);
                 check("no rows", rows(slot).length, 0);
             }},
            {name: "clearing brings the list back", run: function () { named(slot, "notesSearch").text = ""; },
             until: function () { return rows(slot).length === 5; },
             verify: function () { check("all five", named(slot, "notesEmpty").visible, false); }},
            {name: "a click on an open note asks the shell to show its window", run: function () { rows(slot)[1].clicked(); },
             until: function () { return !slot.popupVisible; },
             verify: function () {
                 check("the window, not a command", [win.shownWindows, win.launched], [["b2"], []]);
                 check("the browser is closed", [feed.viewers, slot.viewing], [0, false]);
             }},
            {name: "a minimized note shows its window too", run: function () { slot.openPopover(); },
             until: function () { return slot.popupVisible && rows(slot).length === 5; },
             verify: function () { rows(slot)[2].clicked(); },
            },
            {name: "(it closes)", run: function () {},
             until: function () { return !slot.popupVisible; },
             verify: function () { check("the minimized window", win.shownWindows, ["b2", "c3"]); }},
            {name: "a click on a closed note has the Notes app open it", run: function () { slot.openPopover(); },
             until: function () { return slot.popupVisible && rows(slot).length === 5; },
             verify: function () { rows(slot)[3].clicked(); }},
            {name: "(it closes again)", run: function () {},
             until: function () { return !slot.popupVisible; },
             verify: function () { check("desktop-notes open NAME", win.lastLaunch(), win.helper + " open " + win.file("dddddd")); }},
            {name: "New note and All notes", run: function () { slot.openPopover(); },
             until: function () { return slot.popupVisible && named(slot, "notesNew") !== null; },
             verify: function () {
                 check("labels and tips", [named(slot, "notesNew").text, named(slot, "notesNew").hint, named(slot, "notesAll").text, named(slot, "notesAll").hint],
                       ["New note", "Start a note · Super+Shift+N", "All notes", "Browse every note in a window"]);
                 named(slot, "notesNew").clicked();
             }},
            {name: "(it closes a third time)", run: function () {},
             until: function () { return !slot.popupVisible; },
             verify: function () { check("desktop-notes new", win.lastLaunch(), win.helper + " new"); }},
            {name: "All notes", run: function () { slot.openPopover(); },
             until: function () { return slot.popupVisible && named(slot, "notesAll") !== null; },
             verify: function () { named(slot, "notesAll").clicked(); }},
            {name: "(and a fourth)", run: function () {},
             until: function () { return !slot.popupVisible; },
             verify: function () { check("desktop-notes list", win.lastLaunch(), win.helper + " list"); }},
            {name: "the legend and the close X", run: function () { slot.openPopover(); },
             until: function () { return slot.popupVisible && named(slot, "notesLegend") !== null; },
             verify: function () {
                 const hints = findAll(named(slot, "notesLegend"), item => item.keys !== undefined && item.label !== undefined)
                     .sort((a, b) => a.x - b.x);
                 check("the keys", hints.map(h => h.keys + " " + h.label), ["Up+Down Navigate", "Enter Open", "Esc Close"]);
                 check("all shown while there are notes", hints.map(h => h.visible), [true, true, true]);
                 named(slot, "notesClose").clicked();
             }},
            {name: "(the X closes)", run: function () {},
             until: function () { return !slot.popupVisible; },
             verify: function () { check("nothing asked of the shell", [win.shownWindows.length, win.launched.length], [2, 3]); }},
            {name: "window events while the popover is open read the notes again", run: function () {
                 win.mark = feed.runs;
                 slot.openPopover();
             },
             until: function () { return slot.popupVisible && feed.runs === win.mark + 1; },
             verify: function () { plan.title = "Plan for Tuesday \u00b7 bbbbbb"; }},
            {name: "(a rename)", run: function () {},
             until: function () { return feed.runs === win.mark + 2; },
             verify: function () {
                 check("one more read for the rename", feed.runs, win.mark + 2);
                 slot.closePopover(false);
             }},
            {name: "(closed)", run: function () {},
             until: function () { return !slot.popupVisible; },
             verify: function () { plan.title = "Plan once more \u00b7 bbbbbb"; }},
            {name: "window events while nothing is open read nothing", run: function () {},
             verify: function () { check("no read", [feed.runs, feed.viewers], [win.mark + 2, 0]); }},
            {name: "a request during a read starts one more when it ends", run: function () {
                 win.auto = false;
                 win.mark = feed.runs;
                 feed.openView();
                 feed.refresh();
             },
             verify: function () {
                 check("one is out, one waits", [feed.runs, feed.again, feed.loading], [win.mark + 1, true, true]);
                 feed.receive(win.listing(win.five_notes));
             }},
            {name: "(the second read)", run: function () {},
             until: function () { return feed.runs === win.mark + 2; },
             verify: function () {
                 check("it runs", [feed.again, feed.loading], [false, true]);
                 feed.receive(win.listing(win.five_notes));
                 feed.closeView();
                 feed.closeView();
                 check("viewers never go below zero", feed.viewers, 0);
             }},

            // The card on its own: keys.
            {name: "the keys: the card opens on its first note with the keyboard in the search", run: function () { card.reset(); },
             until: function () { return card.searchField.activeFocus; },
             verify: function () {
                 check("the cursor", [card.currentIndex, card.shownEntries.length], [0, 5]);
             }},
            {name: "Down and Up move the one cursor", run: function () { win.key(Qt.Key_Down); win.key(Qt.Key_Down); },
             until: function () { return card.currentIndex === 2; },
             verify: function () {
                 check("the cursor is a row's `current`", rows(card).map(row => row.current), [false, false, true, false, false]);
                 win.key(Qt.Key_Up);
                 check("up", card.currentIndex, 1);
                 for (let i = 0; i < 9; ++i) win.key(Qt.Key_Down);
                 check("it stops at the last", card.currentIndex, 4);
                 for (let i = 0; i < 9; ++i) win.key(Qt.Key_Up);
                 check("and at the first", card.currentIndex, 0);
             }},
            {name: "Enter opens the cursor's note", run: function () { win.key(Qt.Key_Down); win.key(Qt.Key_Return); },
             until: function () { return win.shownWindows.length === 3; },
             verify: function () { check("its window", win.shownWindows[2], "key:b2"); }},
            {name: "Enter on a closed note asks the app to open it", run: function () {
                 for (let i = 0; i < 2; ++i) win.key(Qt.Key_Down);
                 win.key(Qt.Key_Enter);
             },
             until: function () { return win.launched.length === 4; },
             verify: function () { check("open", win.lastLaunch(), "key:" + win.helper + " open " + win.file("dddddd")); }},
            {name: "typing filters, and the cursor goes back to the first match", run: function () {
                 card.currentName = win.file("eeeeee");
                 win.key(Qt.Key_E); win.key(Qt.Key_G); win.key(Qt.Key_G); win.key(Qt.Key_S);
             },
             until: function () { return card.shownEntries.length === 2; },
             verify: function () {
                 check("the field has it", card.searchField.text, "eggs");
                 check("the first match is the cursor", [card.currentIndex, card.shownEntries[0].title], [0, "Shopping list"]);
                 win.key(Qt.Key_Return);
             }},
            {name: "(Enter on the match)", run: function () {},
             until: function () { return win.shownWindows.length === 4; },
             verify: function () { check("the first match", win.shownWindows[3], "key:a1"); }},
            {name: "Esc clears the search first and closes the card second", run: function () { win.key(Qt.Key_Escape); },
             until: function () { return card.searchField.text === ""; },
             verify: function () {
                 check("cleared, not closed", [card.searchField.text, win.closes.length], ["", 0]);
                 win.key(Qt.Key_Escape);
             }},
            {name: "(Esc again)", run: function () {},
             until: function () { return win.closes.length === 1; },
             verify: function () { check("closes, animated", win.closes, [true]); }},
            {name: "Enter with nothing listed does nothing", run: function () { card.searchField.text = "zzz"; },
             until: function () { return card.shownEntries.length === 0; },
             verify: function () {
                 const before = win.shownWindows.length + win.launched.length;
                 win.key(Qt.Key_Return);
                 win.key(Qt.Key_Down);
                 check("nothing asked, no cursor", [win.shownWindows.length + win.launched.length, card.currentIndex], [before, -1]);
                 card.searchField.text = "";
             }},

            // The list keeps still while other things change.
            {name: "a longer list scrolls", run: function () { feed.receive(win.listing(win.nine_notes)); },
             until: function () { return card.shownEntries.length === 9 && card.listView.contentHeight > card.listView.height; },
             verify: function () {
                 check("nine rows, five tall", [card.rows.count, card.listView.height <= 5 * card.rowHeight + 1], [9, true]);
                 card.listView.positionViewAtEnd();
             }},
            {name: "(scrolled to the end)", run: function () { card.currentName = win.file("hhhhhh"); },
             until: function () { return card.listView.contentY > 0; },
             verify: function () {
                 win.scrolled = card.listView.contentY;
                 win.delegates = {};
                 rows(card).forEach(row => win.delegates[row.objectName] = row);
                 check("some rows are built", Object.keys(win.delegates).length >= 5, true);
             }},
            {name: "a title changing in another app and a fresh window list leave the list alone", run: function () {
                 terminal.title = "Terminal: vim";
                 feed.windows = [shopping, plan, recipe, terminal, library].slice();
                 feed.windows = [library, terminal, recipe, plan, shopping];
             },
             verify: function () {
                 check("the scroll position", card.listView.contentY, win.scrolled);
                 check("the cursor", card.currentIndex, 7);
                 check("the same rows, not rebuilt", rows(card).every(row => win.delegates[row.objectName] === row), true);
             }},
            {name: "a note saved while the list is open changes its own row only", run: function () {
                 const saved = win.nine_notes.map(n => Object.assign({}, n));
                 saved[8].preview = "buy milk";
                 saved[8].edited = win.stamp - 34 * 86400;
                 feed.receive(win.listing(saved));
             },
             until: function () { return rows(card).some(row => row.subtitle === "buy milk"); },
             verify: function () {
                 check("the scroll position", card.listView.contentY, win.scrolled);
                 check("the cursor", card.currentIndex, 7);
                 check("the other rows were not rebuilt", rows(card).filter(row => row.subtitle !== "buy milk")
                       .every(row => win.delegates[row.objectName] === row), true);
                 card.listView.positionViewAtBeginning();
             }},
            {name: "a note edited most recently moves to the top", run: function () {
                 const saved = win.nine_notes.map(n => Object.assign({}, n));
                 saved[7].edited = win.stamp;
                 saved[7].title = "Trip (booked)";
                 feed.receive(win.listing(saved));
             },
             until: function () { return card.rows.get(0).noteName === win.file("hhhhhh"); },
             verify: function () {
                 check("the order follows the edit time", card.shownEntries.slice(0, 3).map(entry => entry.title), ["Trip (booked)", "Shopping list", "Plan for Monday"]);
                 check("one row per note", card.rows.count, 9);
                 feed.receive(win.listing(win.five_notes));
             }},
            {name: "fewer notes drop their rows", run: function () {},
             until: function () { return card.rows.count === 5; },
             verify: function () { check("five rows", rows(card).length, 5); }},

            // States of the list.
            {name: "no notes at all", run: function () { feed.receive(win.listing([])); },
             until: function () { return card.allEntries.length === 0; },
             verify: function () {
                 const empty = named(card, "notesEmpty");
                 check("the empty state", [empty.visible, empty.title, empty.body, empty.iconName],
                       [true, "No notes yet", "Start one with New note or Super+Shift+N.", "notebook-pen"]);
                 check("no summary", named(card, "notesSummary").visible, false);
                 const hints = findAll(named(card, "notesLegend"), item => item.keys !== undefined && item.label !== undefined)
                     .sort((a, b) => a.x - b.x);
                 check("only Esc does anything in the legend", hints.map(h => [h.label, h.visible]).sort(),
                       [["Close", true], ["Navigate", false], ["Open", false]]);
             }},
            {name: "the notes cannot be read", run: function () { feed.receive("not json"); },
             until: function () { return named(card, "notesError").visible; },
             verify: function () {
                 const notice = named(card, "notesError");
                 check("a notice with Try again", [notice.heading, notice.actionText], ["Can't read your notes", "Try again"]);
                 const runs = feed.runs;
                 notice.actionTriggered();
                 check("Try again reads again", feed.runs, runs + 1);
                 feed.receive(win.listing(win.five_notes));
             }},
            {name: "a good listing clears the notice", run: function () {},
             until: function () { return !named(card, "notesError").visible; },
             verify: function () { check("the list is back", card.shownEntries.length, 5); }},
            {name: "a note the app cannot read is listed, muted, with the reason", run: function () {
                 feed.windows = [shopping, terminal];
                 feed.receive(win.listing([win.five_notes[0], win.note("zzzzzz", "Unreadable note", "", 40 * 86400, {readable: false}), win.five_notes[3]]));
             },
             until: function () { return card.rows.count === 3; },
             verify: function () {
                 const r = rows(card);
                 check("the three rows", win.rowNames(card), ["Shopping list", "Ideas", "Unreadable note"]);
                 check("muted, and only the unreadable and the closed one are", r.map(row => row.muted), [false, true, true]);
                 check("the reason stands in for a preview", [r[2].subtitle, r[1].subtitle], [Notes.UNREADABLE, ""]);
                 check("nothing to click, unless there is something to open", r.map(row => row.clickable), [true, true, false]);
                 check("screen readers hear it", r[2].Accessible.description, "Closed. Edited " + GooseStyle.shortDate(win.stamp - 40 * 86400, Date.now()) + ". " + Notes.UNREADABLE + ".");
                 check("no badge", badges(r[2]), []);
             }},
            {name: "clicking it or pressing Enter on it does nothing", run: function () {
                 card.searchField.forceActiveFocus();
                 card.currentName = win.file("zzzzzz");
                 win.mark = win.shownWindows.length + win.launched.length;
                 rows(card)[2].clicked();
                 win.key(Qt.Key_Return);
                 win.key(Qt.Key_Enter);
             },
             verify: function () {
                 check("the cursor is on it", card.currentIndex, 2);
                 check("nothing shown, nothing run", win.shownWindows.length + win.launched.length, win.mark);
                 feed.receive(win.listing(win.five_notes));
                 feed.windows = [shopping, plan, recipe, terminal, library];
             }},
            {name: "(the list is back)", run: function () {},
             until: function () { return card.rows.count === 5; },
             verify: function () { check("five rows", card.rows.count, 5); }},
            {name: "a window with no note in the list changes nothing", run: function () {
                 feed.windows = [shopping, terminal];
             },
             until: function () { return card.allEntries.filter(entry => entry.state === "closed").length === 4; },
             verify: function () {
                 check("states follow the windows", card.allEntries.map(entry => entry.state), ["here", "closed", "closed", "closed", "closed"]);
                 check("the button follows too", [button().count, button().minimizedCount, button().hint], [1, 0, "Notes · Super+N · 1 open"]);
             }},
            {name: "no note window at all", run: function () { feed.windows = [terminal]; },
             until: function () { return !button().running; },
             verify: function () {
                 check("no marks, the plain tooltip", [button().running, button().hint], [false, "Notes · Super+N"]);
             }}
        ];
        next();
    }
    Timer { interval: 60000; running: true; onTriggered: { console.log("FAIL the scenario did not finish"); Qt.exit(2); } }
}
