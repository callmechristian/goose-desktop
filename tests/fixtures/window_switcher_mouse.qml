import QtQuick
import QtTest
import Quickshell
import "goose-style"

// For tests/test_window_switcher_ui.py (the shell's files are copied beside it, WindowSwitcher.qml in a
// FloatingWindow as UnderTest.qml): the Alt+Tab picker driven by a pointer, offscreen. Every command it
// would give hyprctl is recorded instead of run (controlCommand is `true`, or a slow `sleep` for the
// queue). Tiles are clicked and the pointer moved as the window system would deliver them. Logs PASS and
// FAIL lines, then ALL PASSED or FAILED n.
Scope {
    id: top
    property int failures: 0
    property var commands: []
    readonly property var addresses: ["0x1a", "0x2b", "0x3c"]

    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }
    function tiles(item, found) {
        found = found || [];
        if (!item) return found;
        if (item.objectName === "switcherTile") found.push(item);
        const kids = item.data || item.children || [];
        for (let i = 0; i < kids.length; ++i) tiles(kids[i], found);
        return found;
    }
    function tile(index) { return tiles(picker.contentItem)[index]; }
    function after(from) { return commands.slice(from); }
    // The pointer, as the window system delivers it.
    TestEvent { id: events }
    function moveTo(index, dx, dy) {
        const area = tile(index);
        events.mouseMove(area, area.width / 2 + (dx || 0), area.height / 2 + (dy || 0), -1, Qt.NoButton, Qt.NoModifier);
    }
    function clickOn(index) {
        const area = tile(index);
        events.mouseClick(area, area.width / 2, area.height / 2, Qt.LeftButton, Qt.NoModifier, -1);
    }

    UnderTest {
        id: picker
        visible: false
        addresses: top.addresses
        selectedAddress: "0x2b"
        controlCommand: ["true"]
        onControl: code => top.commands.push(code)
    }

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
        waitFor(s.until || function () { return true; }, 6000, s.name, s.verify);
    }
    function waitFor(condition, ms, name, verify) {
        poll.condition = condition;
        poll.verify = verify;
        poll.name = name;
        poll.left = ms;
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
                if (!ok) { top.failures++; console.log("FAIL " + name + ": timed out waiting"); }
                else if (verify) verify();
                top.next();
            }
        }
    }

    property int mark: 0
    Component.onCompleted: {
        steps = [
            {name: "the picker comes up", run: function () { picker.visible = true; },
             until: function () { return top.tiles(picker.contentItem).length === 3 && top.commands.length > 0; },
             verify: function () {
                 top.check("one tile a window", top.tiles(picker.contentItem).length, 3);
                 const panel = picker.contentItem.children[0].panelItem;
                 const text = top.commands[0];
                 top.check("it tells the compositor where its card is, in its own surface",
                           text, "desktop_switcher:card(" + [panel.x, panel.y, panel.width, panel.height].map(Math.round).join(", ") + ")");
                 top.check("the card is smaller than the surface (the shadow's room)",
                           panel.width < picker.width && panel.height < picker.height, true);
             }},
            {name: "a pointer that only arrives records where it is", run: function () { top.mark = top.commands.length; top.moveTo(2, 0, 0); },
             verify: function () { top.check("no hover from the first movement", top.after(top.mark), []); }},
            {name: "a pointer that has not moved picks nothing", run: function () {
                 top.moveTo(2, 0, 0); top.moveTo(2, 0.2, 0.2);
                 picker.selectedAddress = "0x1a";   // the keyboard moves the selection under the resting pointer
                 top.moveTo(2, 0, 0);
             },
             verify: function () { top.check("no hover without movement", top.after(top.mark), []); }},
            {name: "a pointer that moves over another window selects it", run: function () { top.moveTo(2, 6, 3); },
             until: function () { return top.after(top.mark).length === 1; },
             verify: function () { top.check("hover of the tile under the pointer", top.after(top.mark), ['desktop_switcher:hover("0x3c")']); }},
            {name: "moving over the selected window says nothing", run: function () {
                 picker.selectedAddress = "0x3c"; top.mark = top.commands.length; top.moveTo(2, 12, 6);
             },
             verify: function () { top.check("the selected tile is left alone", top.after(top.mark), []); }},
            {name: "a click takes the window", run: function () { top.mark = top.commands.length; top.clickOn(0); },
             until: function () { return top.after(top.mark).length >= 1; },
             verify: function () {
                 top.check("select with commit", top.after(top.mark), ['desktop_switcher:select("0x1a", true)']);
             }},
            {name: "nothing follows a click", run: function () { top.mark = top.commands.length; top.moveTo(1, 0, 0); top.moveTo(1, 9, 4); },
             verify: function () { top.check("no hover after the choice", top.after(top.mark), []); }},
            {name: "the next time up starts afresh", run: function () { top.mark = top.commands.length; picker.visible = false; picker.visible = true; },
             until: function () { return top.after(top.mark).length >= 1; },
             verify: function () {
                 top.check("the card is reported again", top.after(top.mark)[0].indexOf("desktop_switcher:card(") === 0, true);
                 top.mark = top.commands.length;
                 picker.selectedAddress = "0x2b";
                 top.moveTo(0, 0, 0);    // the first movement of a session only records
                 top.moveTo(0, 7, 2);
             }},
            {name: "hovering works again", run: function () {}, until: function () { return top.after(top.mark).length === 1; },
             verify: function () { top.check("the first window under the pointer", top.after(top.mark), ['desktop_switcher:hover("0x1a")']); }},
            {name: "only the newest hover waits behind a running command", run: function () {
                 picker.controlCommand = ["sleep", "0.4"];
                 picker.selectedAddress = "0x1a";
                 top.mark = top.commands.length;
                 top.moveTo(1, 0, 0); top.moveTo(1, 5, 0);      // 0x2b: runs at once
                 top.moveTo(2, 0, 0); top.moveTo(2, 5, 0);      // 0x3c: waits
                 picker.selectedAddress = "0x2b";
                 top.moveTo(0, 0, 0); top.moveTo(0, 5, 0);      // 0x1a: replaces it
             },
             until: function () { return top.after(top.mark).length === 2 && !picker.queue.length; },
             verify: function () {
                 top.check("the first runs, the middle one is dropped, the newest follows",
                           top.after(top.mark), ['desktop_switcher:hover("0x2b")', 'desktop_switcher:hover("0x1a")']);
             }},
            {name: "a click goes before the hovers that wait", run: function () {
                 picker.selectedAddress = "0x1a";
                 top.mark = top.commands.length;
                 top.moveTo(2, 0, 0); top.moveTo(2, 6, 0);      // runs at once
                 top.moveTo(1, 0, 0); top.moveTo(1, 6, 0);      // waits
                 top.clickOn(0);                                 // clears the wait
             },
             until: function () { return top.after(top.mark).length === 2 && !picker.queue.length; },
             verify: function () {
                 top.check("the waiting hover never runs",
                           top.after(top.mark), ['desktop_switcher:hover("0x3c")', 'desktop_switcher:select("0x1a", true)']);
             }},
            {name: "an address that is not one is never sent", run: function () {
                 picker.visible = false; picker.visible = true; top.mark = top.commands.length;
                 picker.controlCommand = ["true"];
                 picker.choose('0x1"); os.exit() --');
                 picker.hoverOver("");
             },
             verify: function () {
                 top.check("nothing reaches the compositor", top.after(top.mark).filter(code => code.indexOf("card(") < 0), []);
             }},
        ];
        next();
    }
}
