import QtQuick
import QtTest
import "../../home/.local/lib/goose-launcher/Search.js" as Search

// How the launcher lays out a pick (a desktop menu's own rows from goose-pick): the heading is
// the pick's title, Enter's verb is the pick's (a text prompt is done), rows keep their order
// and their source index, a row for the typed text follows the matches only when typed text is
// allowed and the query is no row's title, and icon tiles show on every row or on none.
TestCase {
    name: "LauncherPick"

    function rows(titles, icon) {
        return titles.map(title => icon === undefined ? {title: title} : {title: title, icon: icon});
    }
    function show(rowsIn, query, pick) {
        const info = Search.describeChoices(rowsIn);
        pick.icons = Search.choiceIcons(info);
        return Search.presentPick(Search.filter(rowsIn, query, info), info, query, pick);
    }

    function test_rows_keep_their_order_and_index() {
        const power = ["Lock screen", "Keep awake until logout", "Sleep", "Hibernate", "Restart", "Shut down"];
        const out = show(rows(power, "power"), "", {title: "AC · 100% · full", text: "none"});
        compare(out.map(row => row.title), power);
        compare(out.map(row => row.sourceIndex), [0, 1, 2, 3, 4, 5]);
        verify(out.every(row => !row.typed && !row.sectionStart && row.keys.length === 0));
    }
    function test_a_query_ranks_rows_and_keeps_source_indices() {
        const out = show(rows(["Lock screen", "Sleep", "Shut down"]), "s", {text: "none"});
        compare(out.map(row => row.title), ["Sleep", "Shut down", "Lock screen"]);
        compare(out.map(row => row.sourceIndex), [1, 2, 0]);
        compare(show(rows(["Lock screen", "Sleep", "Shut down"]), "sh", {text: "none"}).map(row => row.sourceIndex), [2]);
    }
    function test_meta_is_the_split_subtitle_and_is_searched() {
        const input = [{title: "Amy", subtitle: "selected"}, {title: "Brian"}];
        const out = show(input, "", {text: "none"});
        compare(out[0].meta, "selected");
        compare(out[1].meta, "");
        compare(show(input, "selected", {text: "none"}).map(row => row.sourceIndex), [0]);
    }
    function test_a_rows_own_search_text_is_what_the_query_matches() {
        // Find files (fuzzel's --match-nth): a name and its folder show, the relative path matches.
        const files = [{title: "2025.pdf", subtitle: "~/Documents/Taxes", icon: "file-text", search: "Documents/Taxes/2025.pdf"},
                       {title: "receipts", subtitle: "~/Documents/Taxes", icon: "folder", search: "Documents/Taxes/receipts/"},
                       {title: "2025.pdf", subtitle: "~/Downloads", icon: "file-text", search: "Downloads/2025.pdf"}];
        compare(show(files, "taxes/2025", {text: "none"}).map(row => row.sourceIndex), [0]);
        compare(show(files, "receipts/", {text: "none"}).map(row => row.sourceIndex), [1]);
        compare(show(files, "documents/", {text: "none"}).map(row => row.sourceIndex), [0, 1]);
        const out = show(files, "", {text: "none"});
        compare([out[0].title, out[0].meta], ["2025.pdf", "~/Documents/Taxes"], "it shows as before");
        compare(show([{title: "Amy", subtitle: "English", search: ""}], "english", {text: "none"}).length, 1,
                "an empty search text: the title and note");
    }
    function test_the_verb_is_the_picks_or_a_default_by_text_mode() {
        compare(Search.pickVerb({verb: "Log out", text: "none"}), "Log out");
        compare(Search.pickVerb({verb: "  ", text: "none"}), "Choose");
        compare(Search.pickVerb({text: "allow"}), "Choose");
        compare(Search.pickVerb({text: "only"}), "Done");
        compare(Search.pickVerb({}), "Choose");
        const out = show(rows(["Cancel", "Log out now"]), "", {title: "Close the session?", text: "none", verb: "Choose"});
        verify(out.every(row => row.verb === "Choose"));
    }
    function test_the_heading_is_the_title_with_a_count_while_filtering() {
        const pick = {title: "  Close the session?  "};
        compare(Search.pickHeading(pick, "", 2), {title: "Close the session?", count: -1});
        compare(Search.pickHeading(pick, "log", 1), {title: "Close the session?", count: 1});
        compare(Search.pickHeading(pick, "zzz", 0), {title: "Close the session?", count: -1});
        compare(Search.pickHeading({}, "log", 3), {title: "", count: -1});
    }
    function test_allow_adds_a_typed_row_after_the_matches() {
        const workspaces = rows(["1", "2", "3", "4", "5", "6", "7", "8", "9", "10"], "layers");
        const pick = {title: "Workspace", text: "allow"};
        let out = show(workspaces, "12", pick);
        compare(out.length, 1, "nothing matches 12: the typed row is the only row");
        verify(out[0].typed);
        compare(out[0].sourceIndex, -1);
        compare(out[0].title, "Use “12”");
        out = show(workspaces, "Main", pick);
        compare(out.length, 1);
        verify(out[0].typed);
        out = show(rows(["Main", "Games", "Mail"]), "ma", pick);
        compare(out.map(row => row.title), ["Main", "Mail", "Use “ma”"]);
        compare(out.map(row => row.typed), [false, false, true]);
        compare(out[2].verb, "Choose");
    }
    function test_no_typed_row_for_a_row_title_a_blank_query_or_rows_only() {
        const named = rows(["Main", "Games"]);
        verify(!show(named, " main ", {text: "allow"}).some(row => row.typed), "the query is a row's title");
        verify(!show(named, "   ", {text: "allow"}).some(row => row.typed), "a blank query");
        verify(!show(named, "zzz", {text: "none"}).some(row => row.typed), "typed text not allowed");
        compare(show(named, "zzz", {text: "none"}).length, 0);
    }
    function test_tiles_on_every_row_or_none() {
        let info = Search.describeChoices(rows(["Lock screen", "Sleep"], "lock-keyhole"));
        verify(Search.choiceIcons(info));
        info = Search.describeChoices([{title: "Lock screen", icon: "lock-keyhole"}, {title: "Sleep"}]);
        verify(!Search.choiceIcons(info), "one row without an icon: no tiles at all");
        verify(!Search.choiceIcons(Search.describeChoices([])));

        let out = show(rows(["Lock screen", "Sleep"], "moon"), "", {text: "allow"});
        verify(out.every(row => row.tile && row.glyph === "moon"));
        out = show(rows(["Speak selected text", "Mute speech"]), "", {text: "none"});
        verify(out.every(row => !row.tile && row.glyph === ""), "a menu without icons keeps the text edge");
        out = show(rows(["Speak selected text"]), "zz", {text: "allow"});
        verify(out[0].typed && !out[0].tile && out[0].glyph === "");
        out = show(rows(["Lock screen"], "lock-keyhole"), "zz", {text: "allow"});
        verify(out[0].typed && out[0].tile && out[0].glyph === "pencil", "the typed row has a tile in an icon menu");
    }
    function test_titles_and_meta_are_trimmed_for_display() {
        const out = show([{title: "  Docs  ", subtitle: "  Notes "}], "", {text: "none"});
        compare(out[0].title, "Docs");
        compare(out[0].meta, "Notes");
    }
    function test_a_row_titled_as_the_query_comes_first() {
        // "1" among "10" and "1": Enter takes the row the query names, and no typed row repeats it.
        let out = show(rows(["10", "1"]), "1", {text: "allow"});
        compare(out.map(row => row.sourceIndex), [1, 0]);
        verify(!out.some(row => row.typed));
        out = show(rows(["10", "1", "2"]), "1", {text: "none"});
        compare(out.map(row => row.sourceIndex), [1, 0]);
        out = show(rows(["Main", "Mail", "main"]), "MAIN", {text: "none"});
        compare(out[0].sourceIndex, 0, "the first of equal titles");
        compare(show(rows(["10", "1"]), "", {text: "none"}).map(row => row.sourceIndex), [0, 1], "no query: their own order");
    }
    function test_a_choosers_current_value_is_selected() {
        const voices = rows(["Amy", "Brian", "Claire"]);
        let out = show(voices, "", {text: "none", selected: 1});
        compare(out.map(row => row.selected), [false, true, false]);
        out = show(voices, "a", {text: "allow", selected: 1});
        compare(out.filter(row => row.selected).map(row => row.title), ["Brian"]);
        out = show(voices, "zz", {text: "allow", selected: 0});
        verify(out[0].typed && !out[0].selected, "the typed row is never the current value");
        verify(show(voices, "", {text: "none"}).every(row => !row.selected), "no selected row");
        verify(show(voices, "", {text: "none", selected: -1}).every(row => !row.selected));
    }
    function test_fuzzels_keys() {
        const ctrl = 0x04000000, shift = 0x02000000, alt = 0x08000000;
        const cases = [[Qt.Key_Tab, 0, false, "acceptOrNext"], [Qt.Key_Backtab, shift, false, "previousWrap"],
                       [Qt.Key_Tab, shift, false, "previousWrap"], [Qt.Key_N, ctrl, false, "next"],
                       [Qt.Key_P, ctrl, false, "previous"], [Qt.Key_Y, ctrl, false, "accept"],
                       [Qt.Key_G, ctrl, false, "cancel"], [Qt.Key_BracketLeft, ctrl, false, "cancel"],
                       [Qt.Key_C, ctrl, false, "cancel"], [Qt.Key_C, ctrl, true, ""],
                       [Qt.Key_Home, ctrl, false, "first"], [Qt.Key_End, ctrl, false, "last"],
                       [Qt.Key_PageDown, 0, false, "pageDown"], [Qt.Key_PageUp, 0, false, "pageUp"],
                       [Qt.Key_Home, 0, false, ""], [Qt.Key_End, 0, false, ""], [Qt.Key_N, 0, false, ""],
                       [Qt.Key_N, ctrl | shift, false, ""], [Qt.Key_Tab, alt, false, ""], [Qt.Key_A, ctrl, false, ""],
                       [Qt.Key_Return, 0, false, ""], [Qt.Key_Escape, 0, false, ""]];
        for (const [key, modifiers, selection, action] of cases)
            compare(Search.keyAction(key, modifiers, selection), action, key + " " + modifiers + " " + selection);
    }
    function test_the_other_modes_keep_their_rows() {
        const entries = [{label: "Close window  ·  Windows  [Super+Q]", icon: "x"}, {label: "Firefox  ·  App", icon: "globe"}];
        const info = Search.describeAll(entries);
        const out = Search.present(Search.filter(entries, "", info), info, "", "menu");
        compare(out.map(row => row.section), ["Actions", "Apps"]);
        compare(out.map(row => row.verb), ["Run", "Open"]);
        verify(out.every(row => row.tile && !row.typed));
        compare(out[0].sectionCount, 1);
    }
}
