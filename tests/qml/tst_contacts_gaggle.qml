import QtQuick
import QtTest
import "../../home/.local/lib/goose-contacts/GaggleLink.js" as GaggleLink
import "../../home/.local/lib/goose-contacts/GaggleFocus.js" as GaggleFocus

// Contacts' Message button (phase 11): the link built from a card's gaggle origins, and the focuser's decisions with stand-in windows
// and a clock the test moves. (The button in the real detail pane, the store, the click and the timer run on a private Quickshell
// in tests/test_contacts_gaggle_ui.py: the pane imports Quickshell, which qmltestrunner does not have.)
TestCase {
    name: "ContactsGaggle"
    // ---- the link
    function test_origins_give_the_gaggle_people_in_order_without_repeats() {
        compare(GaggleLink.personIds(["gaggle:12"]), ["12"]);
        compare(GaggleLink.personIds(["mail:a@b.test", "gaggle:7", "gaggle:9", "gaggle:7"]), ["7", "9"]);
        compare(GaggleLink.personIds(["gaggle:", "gaggle:abc", "gaggle:-1", "gaggle: 5", "gaggle:5 ", "Gaggle:5", "gaggle:5:6", "xgaggle:5",
                                      "gaggle:1234567890123456789", "gaggle:1.5", "gaggle:0x10", "", null, 5, {}]), []);
        compare(GaggleLink.personIds(["gaggle:123456789012345678"]), ["123456789012345678"], "18 digits is the most");
        compare(GaggleLink.personIds(undefined), []);
        compare(GaggleLink.personIds("gaggle:5"), [], "a string is not a list");
        verify(GaggleLink.hasPerson(["x", "gaggle:1"]));
        verify(!GaggleLink.hasPerson(["x"]));
    }
    function test_the_url_is_built_from_the_uid_and_the_digits() {
        compare(GaggleLink.url("ana", ["12"]), "gaggle://contact/ana?person=12");
        compare(GaggleLink.url("dar", ["7", "9"]), "gaggle://contact/dar?person=7&person=9");
        compare(GaggleLink.url("a.b_c-d", ["1", "1", "22"]), "gaggle://contact/a.b_c-d?person=1&person=22");
        compare(GaggleLink.url("ana@home+1=x", ["5"]), "gaggle://contact/ana%40home%2B1%3Dx?person=5", "encodeURIComponent on the uid");
    }
    function test_nothing_is_built_that_gaggle_would_refuse() {
        compare(GaggleLink.url("", ["5"]), "");
        compare(GaggleLink.url("ana", []), "");
        compare(GaggleLink.url("ana", undefined), "");
        compare(GaggleLink.url("ana", ["x", "-1", "1.5", " 5", "5\n", "1234567890123456789", "5&person=6", "0x1"]), "");
        compare(GaggleLink.url("../ana", ["5"]), "");
        compare(GaggleLink.url("a/b", ["5"]), "");
        compare(GaggleLink.url("a%2Fb", ["5"]), "");
        compare(GaggleLink.url("a b", ["5"]), "");
        compare(GaggleLink.url("-ana", ["5"]), "", "a uid starts with a letter or a digit");
        compare(GaggleLink.url("a".repeat(201), ["5"]), "");
        compare(GaggleLink.url("a".repeat(200), ["5"]).indexOf("gaggle://contact/"), 0);
        compare(GaggleLink.url(undefined, ["5"]), "");
        compare(GaggleLink.url("ana", ["x", "5"]), "gaggle://contact/ana?person=5", "a bad id is dropped, a good one stays");
    }

    // ---- the focuser, with a clock and a timer the test moves
    function win(address, appId, workspace) {
        return {address: address, wayland: {appId: appId}, workspace: {name: workspace || "1"}, activated: false,
                lastIpcObject: {class: appId, initialClass: appId, mapped: true, hidden: false}};
    }
    function rig(watchMs) {
        const world = {windows: [], now: 1000000, acted: [], refreshed: 0, intervals: [], running: false, watchMs: watchMs || 5000};
        world.focuser = GaggleFocus.create({
            windows: () => world.windows,
            refresh: () => { world.refreshed++; },
            act: (window, kind) => { world.acted.push({address: window.address, kind: kind}); },
            now: () => world.now,
            schedule: ms => { world.intervals.push(ms); world.running = true; },
            cancel: () => { world.running = false; },
            get watchMs() { return world.watchMs; }
        });
        // The timer: fires every `interval` ms for as long as it runs.
        world.advance = ms => {
            let left = ms;
            let results = [];
            while (left > 0 && world.running) {
                const step = Math.min(left, world.intervals.length ? world.intervals[world.intervals.length - 1] : 250);
                world.now += step;
                left -= step;
                results.push(world.focuser.tick());
            }
            if (!world.running) world.now += left;
            return results;
        };
        return world;
    }

    function test_the_window_is_found_at_once() {
        const w = rig();
        w.windows = [win("0xa", "foot"), win("0xb", "gaggle")];
        compare(w.focuser.start(), "focused");
        compare(w.acted, [{address: "0xb", kind: "focus"}]);
        verify(w.refreshed >= 1, "the window details are asked for first");
        verify(!w.running && !w.focuser.pending(), "nothing is left to watch");
    }
    function test_the_window_is_found_after_a_delay() {
        const w = rig();
        w.windows = [win("0xa", "foot")];
        compare(w.focuser.start(), "watching");
        compare(w.acted, []);
        verify(w.focuser.pending() && w.running);
        compare(w.intervals[0], 100, "the first look comes after the refresh has landed");
        compare(w.advance(100), ["waiting"]);
        compare(w.advance(250), ["waiting"]);
        compare(w.intervals[1], 250, "then every 250 ms");
        w.windows = [win("0xa", "foot"), win("0xc", "Gaggle")];
        compare(w.advance(250), ["focused"]);
        compare(w.acted, [{address: "0xc", kind: "focus"}]);
        verify(!w.running && !w.focuser.pending());
        compare(w.advance(2000), [], "and it does not look again");
        compare(w.acted.length, 1);
        verify(w.refreshed >= 3, "the details were fetched again while it waited");
    }
    function test_a_minimized_window_is_restored_not_focused() {
        const w = rig();
        w.windows = [win("0xd", "gaggle", "special:goose-minimized")];
        compare(w.focuser.start(), "focused");
        compare(w.acted, [{address: "0xd", kind: "restore"}]);
        const later = rig();
        later.windows = [];
        later.focuser.start();
        later.windows = [win("0xe", "gaggle", "special:goose-minimized")];
        later.advance(400);
        compare(later.acted, [{address: "0xe", kind: "restore"}], "also when it shows up while watching");
    }
    function test_no_window_within_the_watch_gives_up() {
        const w = rig(5000);
        w.windows = [win("0xa", "foot")];
        w.focuser.start();
        const results = w.advance(6000);
        compare(results[results.length - 1], "gave up");
        verify(results.indexOf("focused") < 0);
        compare(w.acted, []);
        verify(!w.running && !w.focuser.pending());
        w.windows = [win("0xf", "gaggle")];
        compare(w.advance(1000), [], "a window that maps afterwards is left alone");
        compare(w.acted, []);
        compare(w.focuser.tick(), "idle", "a stray tick does nothing");
        // Within the limit it is still looking.
        const early = rig(5000);
        early.windows = [];
        early.focuser.start();
        verify(early.advance(4500).indexOf("gave up") < 0);
        verify(early.focuser.pending());
    }
    function test_a_newer_click_replaces_the_watch() {
        const w = rig(5000);
        w.windows = [];
        w.focuser.start();
        w.advance(3000);
        verify(w.focuser.pending());
        compare(w.focuser.start(), "watching", "the second click starts its own watch");
        const starts = w.intervals.length;
        compare(w.intervals[starts - 1], 100, "from the first look again");
        // The first click would have given up at 5000 ms; the second keeps looking until 3000 + 5000.
        verify(w.advance(3000).indexOf("gave up") < 0, "6 s after the first click and 3 s after the second");
        verify(w.focuser.pending());
        w.windows = [win("0xb", "gaggle")];
        compare(w.advance(250).pop(), "focused");
        compare(w.acted, [{address: "0xb", kind: "focus"}], "one focus for two clicks");
        // A click that finds the window at once also ends an older watch.
        const x = rig();
        x.windows = [];
        x.focuser.start();
        x.windows = [win("0xb", "gaggle")];
        compare(x.focuser.start(), "focused");
        verify(!x.running && !x.focuser.pending());
        compare(x.advance(1000), []);
        compare(x.acted.length, 1);
    }
    function test_only_gaggles_main_window_counts() {
        const w = rig();
        w.windows = [win("0xa", "gaggle-helper"), win("0xb", "gaggle2"), win("0xc", "foot")];
        compare(w.focuser.start(), "watching");
        w.windows = [win("0xa", "gaggle"), win("0xb", "gaggle")];
        compare(w.advance(300).pop(), "focused");
        compare(w.acted, [{address: "0xa", kind: "focus"}], "the first listed is the main window");
    }
}
