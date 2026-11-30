import QtQuick
import QtTest
import "../../home/.config/quickshell/Minimized.js" as Minimized

// Minimized windows in the shell (Minimized.js): addresses in their three spellings, the tag
// window-minimize.lua writes (and tags it didn't), a minimized window's home workspace before and
// after its tag arrives, the dock's windows for a workspace, what a dock button shows and what a click
// on a window does, and an Alt+Tab tile. The QML around it (shell.qml, the dock, the switcher) needs
// Quickshell, which qmltestrunner cannot load, so everything it decides lives in the .js file.
TestCase {
    name: "Minimized"

    readonly property var hidden: ({id: -98, name: "special:goose-minimized"})
    readonly property var scratch: ({id: -97, name: "special:scratch"})

    function space(id, name) { return {id: id, name: name === undefined ? String(id) : name}; }
    // A window as Quickshell has it: its workspace object, and its details as last fetched.
    function window(address, workspace, over) {
        return Object.assign({address: address, title: "Window " + address, workspace: workspace,
                              lastIpcObject: {address: "0x" + address, class: "foot", tags: [],
                                              workspace: workspace ? {id: workspace.id, name: workspace.name} : null}},
                             over || {});
    }
    // A minimized window whose details were fetched after the move: its tags and the hidden workspace.
    function minimized(address, tags, over) {
        return Object.assign(window(address, hidden), {
            lastIpcObject: {address: "0x" + address, class: "foot", tags: tags, workspace: {id: -98, name: "special:goose-minimized"}}
        }, over || {});
    }
    function tag(seq, home) { return "goose-minimized:" + seq + ":" + home + ":HDMI-A-1:-1748:377:924:624:0:0:d:0"; }
    function addresses(list) { return list.map(function (w) { return w.address; }); }

    // ---- Addresses

    function test_an_address_reads_the_same_with_or_without_0x() {
        compare(Minimized.bare("5566e29ecc10"), "5566e29ecc10", "Quickshell's and the events' bare hex");
        compare(Minimized.bare("0x5566e29ecc10"), "5566e29ecc10", "Lua's and hyprctl's 0x form");
        compare(Minimized.bare("0x5566E29ECC10"), "5566e29ecc10", "case does not matter");
        compare(Minimized.hex("5566e29ecc10"), "0x5566e29ecc10");
        compare(Minimized.hex("0x5566e29ecc10"), "0x5566e29ecc10");
        verify(Minimized.sameAddress("5566e29ecc10", "0x5566E29ECC10"));
        verify(!Minimized.sameAddress("5566e29ecc10", "5566e29ecc11"));
    }
    function test_anything_else_is_no_address() {
        var junk = ["", "0x", "xyz", "0x12g4", "12 34", "0x0x12", "1".repeat(17), "address:0x1234", null, undefined, 1234, {}];
        for (var i = 0; i < junk.length; i++) {
            compare(Minimized.bare(junk[i]), "", "junk " + i);
            compare(Minimized.hex(junk[i]), "", "junk " + i);
        }
        verify(!Minimized.sameAddress("", ""), "two missing addresses are not one window");
        verify(!Minimized.sameAddress(null, undefined));
        verify(!Minimized.sameAddress("1234", ""));
    }

    // ---- The tag and the home workspace

    function test_a_window_is_minimized_on_the_hidden_workspace_only() {
        verify(Minimized.isMinimized(minimized("a1", [tag(1, "w2")])));
        verify(!Minimized.isMinimized(window("a1", space(2))));
        verify(!Minimized.isMinimized(window("a1", scratch)), "another special workspace is not minimized");
        verify(!Minimized.isMinimized(window("a1", null)), "a window whose workspace isn't known yet");
        verify(!Minimized.isMinimized(null));
        compare(Minimized.SPECIAL, "special:goose-minimized");
    }
    function test_the_tag_gives_the_order_and_the_home() {
        compare(Minimized.record(minimized("a1", [tag(12, "w2")])), {seq: 12, home: "w2"});
        compare(Minimized.record(minimized("a1", [tag(3, "nmouse-free-HDMI-A-1-1")])), {seq: 3, home: "nmouse-free-HDMI-A-1-1"});
        compare(Minimized.record(minimized("a1", [tag(4, "x")])), {seq: 4, home: "x"}, "an unknown home is still a record");
        compare(Minimized.record(minimized("a1", ["pinned-by-rule", tag(5, "w10")])), {seq: 5, home: "w10"}, "other tags are skipped");
        compare(Minimized.record(minimized("a1", [tag(6, "w3") + "*"])), {seq: 6, home: "w3"}, "a dynamic tag's star is past the home");
        compare(Minimized.record(minimized("a1", [tag(2, "w1"), tag(9, "w4"), tag(7, "w5")])), {seq: 9, home: "w4"},
                "two records (a stale one): the latest minimize wins");
    }
    function test_tags_it_cannot_read_are_no_record() {
        var junk = ["goose-minimized:abc:w2:x", "goose-minimized:3:w2", "goose-minimized:3:q2:x", "goose-minimized:3:w:x",
                    "goose-minimized:3:n:x", "goose-minimized:-3:w2:x", "xgoose-minimized:3:w2:x", " goose-minimized:3:w2:x",
                    "goose-minimized:3:wtwo:x", "goose-minimized:3:nbad name:x", "goose-minimized::w2:x", "", 7, null];
        for (var i = 0; i < junk.length; i++)
            compare(Minimized.record(minimized("a1", [junk[i]])), null, "junk tag " + i + ": " + junk[i]);
        compare(Minimized.record(minimized("a1", [])), null, "no tags");
        compare(Minimized.record(minimized("a1", null)), null, "no tag list");
        compare(Minimized.record(minimized("a1", tag(1, "w2"))), null, "a string is not a tag list");
        compare(Minimized.record({address: "a1", workspace: hidden}), null, "no details yet");
        compare(Minimized.record(null), null);
    }
    function test_tags_read_from_a_sequence_that_is_not_an_array() {
        var sequence = {length: 2, 0: "other", 1: tag(8, "w6")};
        compare(Minimized.record(minimized("a1", sequence)), {seq: 8, home: "w6"});
    }
    function test_the_home_comes_from_the_tag() {
        compare(Minimized.homeOf(minimized("a1", [tag(1, "w3")])), {id: 3, name: ""});
        compare(Minimized.homeId(minimized("a1", [tag(1, "w3")])), 3);
        compare(Minimized.homeOf(minimized("a1", [tag(1, "nmouse-free-HDMI-A-1-1")])), {id: 0, name: "mouse-free-HDMI-A-1-1"});
        compare(Minimized.homeId(minimized("a1", [tag(1, "nmouse-free-HDMI-A-1-1")])), 0);
        compare(Minimized.homeOf(minimized("a1", [tag(1, "x")])), {id: 0, name: ""});
        compare(Minimized.homeOf(minimized("a1", [tag(1, "w0")])), {id: 0, name: ""}, "there is no workspace 0");
    }
    function test_before_its_tag_arrives_a_window_names_the_workspace_it_left() {
        // Just moved: Quickshell has the hidden workspace, the details are still the ones from before.
        var early = window("a1", space(3));
        early.workspace = hidden;
        compare(Minimized.homeId(early), 3);
        var named = window("a2", space(-1337, "mouse-free-HDMI-A-1-1"));
        named.workspace = hidden;
        compare(Minimized.homeOf(named), {id: 0, name: "mouse-free-HDMI-A-1-1"}, "a named workspace has a negative id");
        compare(Minimized.homeOf(minimized("a3", [])), {id: 0, name: ""}, "details from after the move without a tag: unknown");
        compare(Minimized.homeOf(window("a4", space(-97, "special:scratch"))), {id: 0, name: ""}, "a special workspace is no home");
        compare(Minimized.homeOf({address: "a5", workspace: hidden}), {id: 0, name: ""}, "no details at all");
        compare(Minimized.homeOf(null), {id: 0, name: ""});
        var tagged = window("a6", space(5), {lastIpcObject: {tags: [tag(2, "w7")], workspace: {id: 5, name: "5"}}});
        compare(Minimized.homeId(tagged), 7, "the tag wins over the details");
    }

    // ---- The dock's windows

    function test_the_dock_lists_the_workspace_and_what_was_minimized_from_it_in_order() {
        var two = space(2), three = space(3);
        var a = window("a1", two);
        var b = minimized("b2", [tag(4, "w2")]);
        var c = window("c3", three);
        var d = minimized("d4", [tag(5, "w3")]);
        var e = window("e5", two);
        var f = window("f6", scratch);
        var g = minimized("a7", [tag(6, "x")]);
        compare(addresses(Minimized.dockWindows([a, b, c, d, e, f, g], two)), ["a1", "b2", "e5"],
                "one pass: a minimized window keeps its place among the others");
        compare(addresses(Minimized.dockWindows([a, b, c, d, e, f, g], three)), ["c3", "d4"]);
        compare(Minimized.dockWindows([a, b], null), [], "no workspace, no windows");
        compare(addresses(Minimized.dockWindows([null, a, undefined], two)), ["a1"]);
        compare(Minimized.dockWindows(null, two), []);
    }
    function test_a_home_matches_by_id_never_as_an_object() {
        // Workspace 2 was left empty and destroyed; the workspace 2 the dock shows now is a new object.
        var then = space(2), now = space(2);
        var live = window("a1", now);
        var stale = window("b2", then);
        var gone = minimized("c3", [tag(1, "w2")]);
        compare(addresses(Minimized.dockWindows([live, stale, gone], now)), ["a1", "c3"],
                "windows on the workspace are compared as objects, as appsOn() does; a home by its id");
        verify(Minimized.minimizedFrom(gone, now));
        verify(Minimized.minimizedFrom(gone, then));
        verify(!Minimized.minimizedFrom(gone, space(3)));
        verify(!Minimized.minimizedFrom(live, now), "a window that isn't minimized isn't minimized from anywhere");
        verify(!Minimized.minimizedFrom(gone, null));
    }
    function test_named_and_unknown_homes() {
        var free = space(-1337, "mouse-free-HDMI-A-1-1");
        var named = minimized("a1", [tag(1, "nmouse-free-HDMI-A-1-1")]);
        var unknown = minimized("b2", [tag(2, "x")]);
        compare(addresses(Minimized.dockWindows([named, unknown], free)), ["a1"]);
        compare(addresses(Minimized.dockWindows([named, unknown], space(1))), [], "an unknown home is on no dock");
        verify(!Minimized.minimizedFrom(unknown, space(0, "")), "an empty name matches nothing");
    }
    function test_a_window_minimized_a_moment_ago_stays_on_the_dock() {
        var two = space(2);
        var w = window("a1", two);
        w.workspace = hidden;                   // Quickshell moved it; its details are from before
        compare(addresses(Minimized.dockWindows([w], two)), ["a1"]);
        w.lastIpcObject = {tags: [tag(3, "w2")], workspace: {id: -98, name: "special:goose-minimized"}};
        compare(addresses(Minimized.dockWindows([w], two)), ["a1"], "and once its tag arrives");
    }

    // ---- A dock button

    function test_one_window_shows_its_title() {
        var s = Minimized.summary([window("a1", space(2), {title: "~/src"})], "Foot", "");
        compare([s.count, s.minimized, s.active, s.allMinimized, s.hint, s.detail], [1, 0, false, false, "~/src", "~/src"]);
        var m = Minimized.summary([minimized("a1", [tag(1, "w2")], {title: "~/src"})], "Foot", "");
        compare([m.count, m.minimized, m.active, m.allMinimized, m.hint], [1, 1, false, true, "~/src · Minimized"]);
        compare(Minimized.summary([window("a1", space(2), {title: ""})], "Foot", "").hint, "Untitled window");
    }
    function test_several_windows_count_the_minimized_ones() {
        var two = space(2);
        var list = [window("a1", two), minimized("b2", [tag(1, "w2")]), window("c3", two)];
        var s = Minimized.summary(list, "Foot", "a1");
        compare([s.count, s.minimized, s.active, s.allMinimized], [3, 1, true, false]);
        compare(s.hint, "Foot · 3 windows · 1 minimized · Click to choose");
        compare(s.detail, "3 windows · 1 minimized · Click to choose", "a pin puts its own hint first");
        compare(Minimized.summary([window("a1", two), window("c3", two)], "Foot", "").hint, "Foot · 2 windows · Click to choose",
                "none minimized: today's wording");
        var all = Minimized.summary([minimized("a1", [tag(1, "w2")]), minimized("b2", [tag(2, "w2")])], "Foot", "");
        compare([all.minimized, all.allMinimized, all.hint], [2, true, "Foot · 2 windows · 2 minimized · Click to choose"]);
        var none = Minimized.summary([], "Foot", "a1");
        compare([none.count, none.minimized, none.active, none.allMinimized, none.hint], [0, 0, false, false, "Foot"]);
    }
    function test_the_ember_bar_marks_a_focused_window_that_is_not_minimized() {
        var two = space(2);
        verify(Minimized.summary([window("a1", two)], "Foot", "a1").active);
        verify(Minimized.summary([window("a1", two)], "Foot", "0xA1").active, "the focus in any spelling");
        verify(!Minimized.summary([window("a1", two)], "Foot", "").active, "no window has the focus");
        verify(!Minimized.summary([window("a1", two)], "Foot", "b2").active);
        // Hyprland's focus may still name a window that was just minimized.
        verify(!Minimized.summary([minimized("a1", [tag(1, "w2")])], "Foot", "a1").active);
    }

    // ---- A click

    function test_a_click_restores_minimizes_or_focuses() {
        var two = space(2);
        compare(Minimized.dockAction(minimized("a1", [tag(1, "w2")]), ""), "restore");
        compare(Minimized.dockAction(minimized("a1", [tag(1, "w2")]), "a1"), "restore", "a stale focus on a minimized window");
        compare(Minimized.dockAction(window("a1", two), "a1"), "minimize", "the focused window");
        compare(Minimized.dockAction(window("a1", two), "0xa1"), "minimize");
        compare(Minimized.dockAction(window("a1", two), "b2"), "focus");
        compare(Minimized.dockAction(window("a1", two), ""), "focus", "nothing has the focus");
        compare(Minimized.dockAction(window("", two), ""), "focus", "a window without its address yet");
        compare(Minimized.dockAction(null, "a1"), "focus");
        compare(Minimized.dockAction(undefined, ""), "focus");
    }
    function test_the_chooser_says_what_enter_does() {
        compare(Minimized.verb("restore"), "Restore");
        compare(Minimized.verb("minimize"), "Minimize");
        compare(Minimized.verb("focus"), "Focus");
        compare(Minimized.verb(undefined), "Focus");
    }
    function test_the_lua_call_goes_through_the_module_and_always_returns_a_dispatcher() {
        compare(Minimized.luaCall("restore", "5566e29ecc10"),
                '(function() local m = rawget(_G, "desktop_minimize"); '
                + 'if type(m) == "table" and type(m.dsp) == "function" then return m.dsp("restore", "0x5566e29ecc10") end; '
                + 'return hl.dsp.no_op() end)()');
        verify(Minimized.luaCall("minimize", "0x5566E29ECC10").indexOf('m.dsp("minimize", "0x5566e29ecc10")') > 0,
               "the module takes the 0x form, lowercase");
        compare(Minimized.luaCall("focus", "5566e29ecc10"), "", "only minimize and restore");
        compare(Minimized.luaCall("close", "5566e29ecc10"), "");
        compare(Minimized.luaCall("restore", ""), "", "no address yet");
        compare(Minimized.luaCall("restore", '1"); os.exit(1) --'), "", "nothing but hex reaches the Lua");
        compare(Minimized.luaCall(undefined, undefined), "");
    }

    // ---- The minimized slot

    function test_the_slot_lists_this_workspaces_minimized_windows_newest_first() {
        var two = space(2);
        var list = [window("a1", two), minimized("b2", [tag(3, "w2")]), minimized("c3", [tag(9, "w2")]),
                    minimized("d4", [tag(5, "w4")]), minimized("e5", [tag(4, "w2")]), window("f6", space(3))];
        compare(addresses(Minimized.minimizedHere(list, two)), ["c3", "e5", "b2"], "by seq, highest first; other homes and open windows out");
        compare(addresses(Minimized.minimizedHere(list, space(4))), ["d4"], "another workspace's own");
        compare(addresses(Minimized.minimizedHere(list, null)), []);
        compare(addresses(Minimized.minimizedHere(null, two)), []);
        compare(addresses(Minimized.minimizedHere([window("a1", two)], two)), [], "nothing minimized");
    }
    function test_a_window_minimized_a_moment_ago_comes_first_and_ties_keep_their_order() {
        var two = space(2);
        var fresh = window("f6", two);
        fresh.workspace = hidden;               // Quickshell moved it; its tag has not arrived
        var list = [minimized("b2", [tag(8, "w2")]), fresh, minimized("c3", [tag(8, "w2")]), minimized("d4", [tag(7, "w2")])];
        compare(addresses(Minimized.minimizedHere(list, two)), ["f6", "b2", "c3", "d4"]);
    }
    function test_buttons_fit_whole_up_to_the_limit() {
        compare(Minimized.fitSlots(10, 1000, 40, 4), 4, "four at most");
        compare(Minimized.fitSlots(2, 1000, 40, 4), 2, "never more than there are windows");
        compare(Minimized.fitSlots(10, 3 * 40 + 2 * 4, 40, 4), 3, "exactly three");
        compare(Minimized.fitSlots(10, 3 * 40 + 2 * 4 - 1, 40, 4), 2, "a pixel short");
        compare(Minimized.fitSlots(10, 39, 40, 4), 0, "not even one");
        compare(Minimized.fitSlots(10, -5, 40, 4), 0);
        compare(Minimized.fitSlots(0, 1000, 40, 4), 0, "nothing minimized");
        compare(Minimized.fitSlots(10, 1000, 40, 4, 6), 6, "another limit");
    }
    function test_more_windows_than_buttons_make_the_last_button_plus_n() {
        var two = space(2);
        var list = [];
        for (var i = 1; i <= 6; i++)
            list.push(minimized("a" + i, [tag(i, "w2")]));
        var all = Minimized.minimizedSlot(list, two, 4);
        compare([addresses(all.shown), addresses(all.hidden), all.total, all.overflowing, all.buttons],
                [["a6", "a5", "a4"], ["a3", "a2", "a1"], 6, true, 4]);
        var fits = Minimized.minimizedSlot(list.slice(0, 4), two, 4);
        compare([addresses(fits.shown), fits.hidden.length, fits.overflowing, fits.buttons], [["a4", "a3", "a2", "a1"], 0, false, 4],
                "as many windows as buttons: no overflow");
        var one = Minimized.minimizedSlot(list, two, 1);
        compare([one.shown.length, addresses(one.hidden), one.buttons], [0, ["a6", "a5", "a4", "a3", "a2", "a1"], 1],
                "one button: all of them behind +N");
        var single = Minimized.minimizedSlot(list.slice(0, 1), two, 1);
        compare([addresses(single.shown), single.overflowing], [["a1"], false], "one window, one button");
        var none = Minimized.minimizedSlot(list, two, 0);
        compare([none.shown.length, none.hidden.length, none.total, none.buttons], [0, 0, 6, 0], "no room at all");
        compare(Minimized.minimizedSlot([], two, 4).buttons, 0);
        compare(Minimized.minimizedSlot(list, two, undefined).buttons, 4, "the default is the limit");
    }
    function test_the_slot_says_what_a_click_does() {
        compare(Minimized.minimizedHint({title: "Report.odt"}), "Report.odt · Minimized · Click to restore");
        compare(Minimized.minimizedHint({title: ""}), "Untitled window · Minimized · Click to restore");
        compare(Minimized.minimizedHint(null), "Untitled window · Minimized · Click to restore");
        compare(Minimized.overflowHint([{title: "A"}, {title: "B"}]), "2 more minimized · A, B · Click to choose");
        compare(Minimized.overflowHint([{title: "A"}, {title: "B"}, {title: "C"}, {title: "D"}]),
                "4 more minimized · A, B, C, … · Click to choose", "the first three");
        compare(Minimized.overflowHint([{title: ""}]), "1 more minimized · Untitled window · Click to choose");
        compare(Minimized.overflowHint([{title: "A"}, {title: "B"}, {title: "C"}], true), "3 minimized · A, B, C · Click to choose",
                "nothing before +N: no \"more\"");
        compare(Minimized.overflowHint([{title: "A"}, {title: "B"}, {title: "C"}, {title: "D"}], true),
                "4 minimized · A, B, C, … · Click to choose");
        compare(Minimized.overflowHint([{title: "A"}], false), "1 more minimized · A · Click to choose");
    }
    function test_an_equal_split_is_kept() {
        var list = []
        for (var i = 1; i <= 6; i++)
            list.push(minimized("b" + i, [tag(i, "w2")]));
        var first = Minimized.splitSlot(list, 3);
        var again = Minimized.splitSlot(list.slice(), 3);
        verify(Minimized.keepSplit(first, again) === first, "the same windows: the split it had");
        verify(Minimized.keepSplit(first, Minimized.splitSlot(list, 4)) !== first, "another capacity: the new split");
        verify(Minimized.keepSplit(first, Minimized.splitSlot(list.slice(1), 3)) !== first, "a window gone");
        var swapped = list.slice();
        swapped[0] = list[1];
        swapped[1] = list[0];
        verify(Minimized.keepSplit(first, Minimized.splitSlot(swapped, 3)) !== first, "another order");
        var onlyHidden = list.slice(0, 2).concat([list[5]], list.slice(3, 5), [list[2]]);
        verify(Minimized.keepSplit(first, Minimized.splitSlot(onlyHidden, 3)) !== first, "another window behind +N");
        verify(Minimized.keepSplit(null, again) === again, "no split yet");
        verify(Minimized.sameWindows(null, []), "nothing and an empty list");
    }

    // ---- Alt+Tab

    function test_a_minimized_tile_carries_its_home_workspace() {
        compare(Minimized.switcherRow("0xa1", window("a1", space(4), {title: "Notes"})),
                {address: "0xa1", title: "Notes", app: "foot", minimized: false, workspace: 4});
        compare(Minimized.switcherRow("0xb2", minimized("b2", [tag(3, "w2")], {title: "Docs"})),
                {address: "0xb2", title: "Docs", app: "foot", minimized: true, workspace: 2});
        compare(Minimized.switcherRow("0xc3", minimized("c3", [tag(3, "x")])).workspace, 0, "an unknown home has no badge");
        compare(Minimized.switcherRow("0xd4", window("d4", scratch)).workspace, -97, "a special workspace's id, as before (no badge)");
        compare(Minimized.switcherRow("0xe5", null), {address: "0xe5", title: "Window", app: "", minimized: false, workspace: 0},
                "a window the shell doesn't know yet");
    }
}
