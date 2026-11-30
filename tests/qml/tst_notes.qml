import QtQuick
import QtTest
import "../../home/.config/quickshell/Notes.js" as Notes

// The dock's Notes browser (Notes.js): which windows are notes, the listing `desktop-notes browse` prints,
// every note with the state of its window (on screen, on another workspace, minimized, closed), the search, and
// what a click on a note does. The QML around it (the button, the popover, the model) needs Quickshell, which
// qmltestrunner cannot load, so everything it decides lives in the .js file.
TestCase {
    name: "Notes"

    readonly property var hidden: ({id: -98, name: "special:goose-minimized"})
    readonly property var now: 1760000000

    function space(id) { return {id: id, name: String(id)}; }
    // A window as Quickshell has it: its title, workspace object and the details Hyprland last gave.
    function window(address, title, workspace, app, tags) {
        return {address: address, title: title, workspace: workspace,
                lastIpcObject: {address: "0x" + address, class: app || "goose-notes", initialClass: app || "goose-notes",
                                tags: tags || [], workspace: workspace ? {id: workspace.id, name: workspace.name} : null}};
    }
    function note(name, over) {
        return Object.assign({name: name, key: Notes.nameKey(name), title: "Title of " + name, preview: "", edited: now,
                              open: false, workspace: 0}, over || {});
    }
    function names(list) { return list.map(function (entry) { return entry.name; }); }
    function states(list) { return list.map(function (entry) { return entry.state; }); }

    // ---- Which windows are notes

    function test_a_window_of_class_goose_notes_is_a_note() {
        verify(Notes.isNoteWindow(window("a1", "Shopping · 574233", space(2))));
        verify(Notes.isNoteWindow(window("a1", "x · 574233", space(2), "Goose-Notes")), "case does not matter");
        verify(!Notes.isNoteWindow(window("a1", "x · 574233", space(2), "foot")));
        verify(!Notes.isNoteWindow(window("a1", "x · 574233", space(2), "goose-notes-helper")), "the whole class");
        verify(!Notes.isNoteWindow(null));
        verify(!Notes.isNoteWindow({address: "a1", title: "x · 574233"}), "a window with no details is not one");
    }
    function test_the_library_and_the_apps_dialogs_are_not_note_windows() {
        verify(!Notes.isNoteWindow(window("l1", "GoOSe Notes", space(2))), "the All notes library has no note's suffix");
        verify(!Notes.isNoteWindow(window("d1", "Could not move note to Trash", space(2))));
        verify(!Notes.isNoteWindow(window("d2", "", space(2))), "a window with no title yet");
        verify(!Notes.isNoteWindow(window("d3", "Shopping · ", space(2))), "an empty suffix");
        verify(!Notes.isNoteWindow(window("d4", null, space(2))));
        var list = [window("l1", "GoOSe Notes", space(2)), window("n1", "Shopping · 574233", space(2))];
        compare(Notes.withoutNotes(list).length, 1, "the library stays among the dock's windows");
        compare(Notes.withoutNotes(list)[0], list[0]);
        compare(Notes.noteWindows(list).length, 1);
    }
    function test_a_wayland_app_id_decides_like_the_dock_does() {
        var w = window("a1", "x · 574233", space(2), "foot");
        w.wayland = {appId: "goose-notes"};
        verify(Notes.isNoteWindow(w), "WindowGroups.identity: the app id first");
    }
    function test_the_dock_has_no_note_windows_and_keeps_the_order_of_the_rest() {
        var one = window("a1", "Shell", space(2), "foot");
        var two = window("b2", "Shopping · 574233", space(2));
        var three = window("c3", "Files", space(2), "thunar");
        var four = window("d4", "Plan · aaaaaa", hidden);
        var out = Notes.withoutNotes([one, two, three, four]);
        compare(out.length, 2);
        compare(out[0], one); compare(out[1], three);
        compare(Notes.withoutNotes([]).length, 0);
        compare(Notes.withoutNotes(null).length, 0);
        compare(Notes.withoutNotes([null, one, undefined]).length, 1, "holes in the list");
    }
    function test_a_window_list_that_is_not_an_array_works_too() {
        var list = {length: 2, 0: window("a1", "x · 574233", space(2)), 1: window("b2", "y · 111111", space(2), "foot")};
        compare(Notes.withoutNotes(list).length, 1);
        compare(Notes.noteWindows(list).length, 1);
    }

    // ---- Keys: a note's window is found by the suffix of its title

    function test_the_suffix_of_a_title_and_of_a_file_name_agree() {
        compare(Notes.titleKey("OS Bugs · 574233"), "574233");
        compare(Notes.nameKey("2026-10-16-123456-574233.md"), "574233");
        compare(Notes.titleKey("A · B · 574233"), "574233", "a dot in the note's own title");
        compare(Notes.nameKey("plain.md"), "plain", "a name with no dash is its own suffix");
        compare(Notes.nameKey("trailing-.md"), "trailing-", "an empty tail falls back to the whole name");
        compare(Notes.titleKey("GoOSe Notes"), "", "any other window has none");
        compare(Notes.titleKey(null), "");
        compare(Notes.titleKey(undefined), "");
        compare(Notes.nameKey(7), "");
    }

    // ---- The Notes button

    function test_the_button_counts_open_and_minimized_note_windows() {
        var c = Notes.counts([window("a1", "A · 111111", space(2)), window("b2", "B · 222222", hidden),
                              window("c3", "Shell", space(2), "foot"), window("d4", "C · 333333", space(4))]);
        compare(c.open, 3); compare(c.minimized, 1);
        var library = Notes.counts([window("l1", "GoOSe Notes", space(2)), window("l2", "GoOSe Notes", hidden)]);
        compare(library.open, 0, "the library is not a note: no dot, no ring"); compare(library.minimized, 0);
        compare(Notes.counts([]).open, 0);
        compare(Notes.counts(null).minimized, 0);
    }
    function test_the_button_hint_names_its_shortcut_and_says_what_is_open() {
        // Super+N opens this browser (the All notes window has no shortcut).
        compare(Notes.buttonHint({open: 0, minimized: 0}), "Notes · Super+N");
        compare(Notes.buttonHint({open: 2, minimized: 0}), "Notes · Super+N · 2 open");
        compare(Notes.buttonHint({open: 2, minimized: 1}), "Notes · Super+N · 2 open · 1 minimized");
        compare(Notes.buttonHint(null), "Notes · Super+N");
    }

    function test_the_window_key_changes_with_the_note_windows_only() {
        var a = window("a1", "A · 111111", space(2));
        var key = Notes.windowKey([a, window("t1", "Terminal", space(2), "foot")]);
        compare(Notes.windowKey([a, window("t1", "Terminal: other title", space(3), "foot")]), key, "another app's windows are not in it");
        compare(Notes.windowKey([a, window("l1", "GoOSe Notes", space(2))]), key, "nor is the library");
        verify(Notes.windowKey([window("a1", "A2 · 111111", space(2))]) !== key, "a renamed note");
        verify(Notes.windowKey([window("a1", "A · 111111", space(5))]) !== key, "a note moved to another workspace");
        verify(Notes.windowKey([a, window("b2", "B · 222222", space(2))]) !== key, "a note opened");
        compare(Notes.windowKey([]), ""); compare(Notes.windowKey(null), "");
        var away = window("a1", "A · 111111", hidden);
        var tagged = window("a1", "A · 111111", hidden, "goose-notes", ["goose-minimized:4:w5:HDMI-A-1:-1748:377:924:624:0:0:d:0"]);
        verify(Notes.windowKey([tagged]) !== Notes.windowKey([away]), "the home workspace a minimized note gets a moment later");
    }

    // ---- The listing

    function test_the_listing_is_parsed_and_every_field_checked() {
        var text = JSON.stringify({version: 1, notes: [
            {name: "2026-10-16-123456-574233.md", key: "574233", title: "OS Bugs", preview: "a · b", edited: 1760000000, open: true, workspace: 3},
            {name: "plain.md", title: "  ", preview: 5, edited: "soon", open: "yes", workspace: -2}
        ]});
        var out = Notes.parse(text);
        compare(out.length, 2);
        compare(out[0].name, "2026-10-16-123456-574233.md");
        compare(out[0].key, "574233"); compare(out[0].title, "OS Bugs"); compare(out[0].preview, "a · b");
        compare(out[0].edited, 1760000000); compare(out[0].open, true); compare(out[0].workspace, 3);
        compare(out[1].key, "plain", "a missing key comes from the name");
        compare(out[1].title, "Empty note"); compare(out[1].preview, ""); compare(out[1].edited, 0);
        compare(out[1].open, false, "only true counts"); compare(out[1].workspace, 0);
        compare(out[0].readable, true, "a listing without the field is readable"); compare(out[1].readable, true);
        var bad = Notes.parse(JSON.stringify({version: 1, notes: [{name: "a.md", title: "Unreadable note", readable: false},
                                                                  {name: "b.md", title: "t", readable: true}]}));
        compare(bad[0].readable, false, "only false is unreadable"); compare(bad[1].readable, true);
    }
    function test_a_note_that_is_not_a_plain_markdown_file_name_never_gets_through() {
        var bad = ["../x.md", "a/b.md", "/etc/passwd", "x.txt", ".md", "", "x.md\u0000", null, 7];
        var notes = bad.map(function (name) { return {name: name, title: "t"}; });
        notes.push({name: "good.md", title: "t"});
        var out = Notes.parse(JSON.stringify({version: 1, notes: notes}));
        compare(names(out).join(","), "good.md");
    }
    function test_anything_but_a_listing_is_null() {
        compare(Notes.parse(""), null);
        compare(Notes.parse("not json"), null);
        compare(Notes.parse("[]"), null);
        compare(Notes.parse("null"), null);
        compare(Notes.parse('{"notes": 3}'), null);
        compare(Notes.parse('{"version": 1}'), null);
        compare(Notes.parse('{"version": 1, "notes": []}').length, 0, "no notes is a listing");
    }

    // ---- Every note with the state of its window

    function test_the_state_of_each_note_follows_its_window() {
        var here = space(2);
        var list = [note("n-aaaaaa.md", {edited: now}), note("n-bbbbbb.md", {edited: now - 10}),
                    note("n-cccccc.md", {edited: now - 20}), note("n-dddddd.md", {edited: now - 30})];
        var windows = [window("a1", "One · aaaaaa", space(2)),
                       window("b2", "Two · bbbbbb", space(5)),
                       window("c3", "Three · cccccc", hidden, "goose-notes",
                              ["goose-minimized:4:w5:HDMI-A-1:-1748:377:924:624:0:0:d:0"])];
        var out = Notes.entries(list, windows, here);
        compare(states(out).join(","), "here,elsewhere,minimized,closed");
        compare(out[0].badge, 0, "on this workspace: no badge");
        compare(out[0].place, "");
        compare(out[1].badge, 5, "another workspace: its number");
        compare(out[1].place, "Workspace 5", "and in words, for the badge");
        compare(out[2].place, "", "a minimized note says where it goes back to by the number only");
        compare(out[2].badge, 5, "minimized: where it goes back to, when that is another one");
        compare(out[3].badge, 0);
        compare(out[0].window, windows[0]); compare(out[3].window, null);
    }
    function test_a_minimized_note_from_this_workspace_has_no_badge() {
        var windows = [window("c3", "Three · cccccc", hidden, "goose-notes",
                              ["goose-minimized:4:w2:HDMI-A-1:-1748:377:924:624:0:0:d:0"])];
        var out = Notes.entries([note("n-cccccc.md")], windows, space(2));
        compare(out[0].state, "minimized"); compare(out[0].badge, 0);
    }
    function test_other_windows_are_not_notes_and_a_title_with_no_suffix_matches_nothing() {
        var windows = [window("a1", "Plain · aaaaaa", space(2), "foot"), window("b2", "GoOSe Notes", space(2))];
        compare(states(Notes.entries([note("n-aaaaaa.md")], windows, space(2))).join(","), "closed");
    }
    function test_each_window_belongs_to_one_note() {
        // Two notes with one suffix (hand-named files) cannot both claim the same window.
        var windows = [window("a1", "Same · todo", space(2))];
        var out = Notes.entries([note("a-todo.md", {edited: now}), note("b-todo.md", {edited: now - 5})], windows, space(2));
        compare(states(out).join(","), "here,closed");
        compare(out[0].name, "a-todo.md");
    }
    function test_a_window_on_a_special_workspace_is_elsewhere_with_the_workspace_name() {
        var windows = [window("a1", "One · aaaaaa", {id: -97, name: "special:scratch"})];
        var out = Notes.entries([note("n-aaaaaa.md")], windows, space(2));
        compare(out[0].state, "elsewhere"); compare(out[0].badge, 0);
        compare(out[0].place, "Scratch", "a badge with a name, not a missing number");
        compare(Notes.stateText(out[0]), "On scratch");
        var unnamed = Notes.entries([note("n-aaaaaa.md")], [window("a1", "One · aaaaaa", {id: -5, name: "special:"})], space(2));
        compare(unnamed[0].place, "Another workspace");
        compare(Notes.stateText(unnamed[0]), "On another workspace");
    }
    function test_on_a_named_dock_workspace_a_window_is_here_when_it_is_on_that_workspace() {
        // Show Desktop's workspace has a negative id: the numbers cannot tell two such workspaces apart, the names do.
        var desktop = {id: -99, name: "special:desktop"};
        var list = [note("n-aaaaaa.md", {edited: now}), note("n-bbbbbb.md", {edited: now - 10}), note("n-cccccc.md", {edited: now - 20}),
                    note("n-dddddd.md", {edited: now - 30})];
        var windows = [window("a1", "One · aaaaaa", {id: -99, name: "special:desktop"}),
                       window("b2", "Two · bbbbbb", space(2)),
                       window("c3", "Three · cccccc", {id: -97, name: "special:scratch"}),
                       window("d4", "Four · dddddd", null)];
        var out = Notes.entries(list, windows, desktop);
        compare(states(out).join(","), "here,elsewhere,elsewhere,elsewhere");
        compare(out[1].badge, 2, "a numbered workspace says its number"); compare(out[1].place, "Workspace 2");
        compare(out[2].place, "Scratch", "another named workspace says its name");
        compare(Notes.stateText(out[1]), "On workspace 2");
    }
    function test_on_a_numbered_dock_workspace_a_note_on_a_named_one_is_elsewhere_and_numbers_still_match() {
        var windows = [window("a1", "One · aaaaaa", {id: -99, name: "special:desktop"}), window("b2", "Two · bbbbbb", space(2)),
                       window("c3", "Three · cccccc", space(3))];
        var list = [note("n-aaaaaa.md", {edited: now}), note("n-bbbbbb.md", {edited: now - 10}), note("n-cccccc.md", {edited: now - 20})];
        compare(states(Notes.entries(list, windows, space(2))).join(","), "elsewhere,here,elsewhere");
    }
    function test_with_no_current_workspace_a_window_counts_as_on_screen() {
        var windows = [window("a1", "One · aaaaaa", space(7))];
        compare(Notes.entries([note("n-aaaaaa.md")], windows, null)[0].state, "here");
        compare(Notes.entries([note("n-aaaaaa.md")], windows, {id: 0, name: ""})[0].state, "here");
    }
    function test_an_unreadable_note_has_no_action_unless_it_has_a_window() {
        var unreadable = Notes.entries([note("n-aaaaaa.md", {title: "Unreadable note", readable: false})], [], space(2))[0];
        compare(unreadable.readable, false);
        compare(Notes.activate(unreadable), null, "nothing to open");
        var readable = Notes.entries([note("n-aaaaaa.md")], [], space(2))[0];
        compare(readable.readable, true);
        compare(Notes.activate(readable).kind, "open");
        var windowed = Notes.entries([note("n-aaaaaa.md", {readable: false})], [window("a1", "One · aaaaaa", space(2))], space(2))[0];
        compare(Notes.activate(windowed).kind, "window", "a window that is open can still be shown");
    }
    function test_notes_come_most_recently_edited_first_then_by_name_descending() {
        var list = [note("a.md", {edited: 100}), note("c.md", {edited: 300}), note("b.md", {edited: 300}), note("d.md", {edited: 0})];
        compare(names(Notes.entries(list, [], space(1))).join(","), "c.md,b.md,a.md,d.md");
        compare(Notes.entries(null, null, null).length, 0);
    }

    // ---- Search

    function test_search_matches_title_and_preview_not_the_file_name() {
        var list = [note("2026-10-16-111111-aaaaaa.md", {title: "Shopping list", preview: "milk · eggs · bread"}),
                    note("2026-10-16-111111-bbbbbb.md", {title: "Plan", preview: "call the shop on Monday"}),
                    note("2026-10-16-111111-cccccc.md", {title: "Ideas", preview: ""})];
        compare(names(Notes.search(list, "shop")).join(","), "2026-10-16-111111-aaaaaa.md,2026-10-16-111111-bbbbbb.md");
        compare(names(Notes.search(list, "EGGS")).join(","), "2026-10-16-111111-aaaaaa.md", "case does not matter");
        compare(Notes.search(list, "111111").length, 0, "the file name is not searched");
        compare(Notes.search(list, "zzz").length, 0);
    }
    function test_every_word_must_match_in_any_order() {
        var list = [note("a.md", {title: "Shopping list", preview: "milk eggs"}), note("b.md", {title: "Plan", preview: "milk"})];
        compare(names(Notes.search(list, "milk shopping")).join(","), "a.md");
        compare(names(Notes.search(list, "  milk   ")).join(","), "a.md,b.md", "extra spaces are nothing");
    }
    function test_a_blank_search_is_every_note_in_order() {
        var list = [note("a.md"), note("b.md")];
        compare(Notes.search(list, "").length, 2);
        compare(Notes.search(list, "   ").length, 2);
        compare(Notes.search(list, null).length, 2);
        compare(Notes.search(null, "x").length, 0);
        compare(Notes.search(null, "").length, 0);
    }
    function test_accents_and_case_are_folded() {
        var list = [note("a.md", {title: "Café Țara", preview: "Ștefan întreabă"})];
        compare(Notes.search(list, "cafe tara").length, 1);
        compare(Notes.search(list, "STEFAN intreaba").length, 1);
        compare(Notes.search(list, "café").length, 1);
    }

    // ---- Words

    function test_the_header_counts_the_notes_and_what_is_open() {
        compare(Notes.summary(12, 12, 2, false), "12 notes · 2 open");
        compare(Notes.summary(1, 1, 0, false), "1 note");
        compare(Notes.summary(12, 3, 2, true), "3 of 12 notes");
        compare(Notes.summary(1, 0, 0, true), "0 of 1 note");
        compare(Notes.summary(0, 0, 0, false), "", "no notes: the empty state speaks");
    }
    function test_a_state_reads_in_words() {
        compare(Notes.stateText({state: "here", badge: 0}), "On screen");
        compare(Notes.stateText({state: "elsewhere", badge: 4}), "On workspace 4");
        compare(Notes.stateText({state: "elsewhere", badge: 0}), "On another workspace");
        compare(Notes.stateText({state: "elsewhere", badge: 0, place: "Scratchpad"}), "On scratchpad");
        compare(Notes.stateText({state: "minimized", badge: 0}), "Minimized");
        compare(Notes.stateText({state: "minimized", badge: 3}), "Minimized on workspace 3");
        compare(Notes.stateText({state: "closed", badge: 0}), "Closed");
    }

    // ---- Acting

    function test_an_open_note_shows_its_window_and_a_closed_one_is_opened_by_the_app() {
        var w = window("a1", "One · aaaaaa", space(5));
        var open = Notes.entries([note("n-aaaaaa.md")], [w], space(2))[0];
        var action = Notes.activate(open);
        compare(action.kind, "window"); compare(action.window, w);
        var closed = Notes.entries([note("n-bbbbbb.md")], [w], space(2))[0];
        action = Notes.activate(closed);
        compare(action.kind, "open"); compare(action.name, "n-bbbbbb.md");
        compare(action.command.join(" "), "/home/xhr1s/.local/bin/desktop-notes open n-bbbbbb.md");
    }
    function test_a_minimized_note_shows_its_window_too() {
        var w = window("c3", "Three · cccccc", hidden);
        var entry = Notes.entries([note("n-cccccc.md")], [w], space(2))[0];
        compare(entry.state, "minimized");
        compare(Notes.activate(entry).kind, "window");
    }
    function test_nothing_to_activate_and_no_command_for_a_bad_name() {
        compare(Notes.activate(null), null);
        compare(Notes.activate({name: "../x.md", window: null}), null);
        compare(Notes.openCommand("../x.md").length, 0);
        compare(Notes.openCommand("a/b.md").length, 0);
        compare(Notes.openCommand("x.txt").length, 0);
        compare(Notes.openCommand(null).length, 0);
        compare(Notes.openCommand("good.md").join(" "), "/home/xhr1s/.local/bin/desktop-notes open good.md");
    }
    function test_the_buttons_launch_the_notes_command() {
        compare(Notes.newCommand().join(" "), "/home/xhr1s/.local/bin/desktop-notes new");
        compare(Notes.listCommand().join(" "), "/home/xhr1s/.local/bin/desktop-notes list");
        compare(Notes.browseCommand().join(" "), "/home/xhr1s/.local/bin/desktop-notes browse");
    }
}
