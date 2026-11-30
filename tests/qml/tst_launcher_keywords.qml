import QtQuick
import QtTest
import "../../home/.local/lib/goose-launcher/Search.js" as Search

// The launcher finds a row by its name first, then by its generic keywords (what desktop-commands
// sends as "keywords": GoOSe's overlay words, GenericName, Keywords, Comment). A keyword-only
// match ranks below every name match and says which word matched in the row's meta.
TestCase {
    name: "LauncherKeywords"

    readonly property var entries: [
        {label: "Rnote  ·  App", kind: "app", title: "Rnote", id: "com.github.flxzt.rnote.desktop",
         keywords: ["whiteboard", "draw", "drawing", "sketch", "canvas", "brainstorm", "handwriting", "pen",
                    "sketch and take handwritten notes"]},
        {label: "Draw on screen  ·  Presentation", kind: "action", title: "Draw on screen", category: "Presentation",
         id: "presentation.draw", keywords: ["annotate", "whiteboard"]},
        {label: "Foot  ·  App", kind: "app", title: "Foot", id: "foot.desktop", keywords: ["terminal", "console"]},
        {label: "Thunar File Manager  ·  App", kind: "app", title: "Thunar File Manager", id: "thunar.desktop",
         keywords: ["files", "folders"]}
    ]

    function run(query) {
        const info = Search.describeAll(entries);
        return Search.present(Search.filter(entries, query, info), info, query, "menu");
    }

    function test_whiteboard_and_draw_find_rnote() {
        verify(run("whiteboard").map(row => row.title).indexOf("Rnote") >= 0);
        verify(run("draw").map(row => row.title).indexOf("Rnote") >= 0);
        compare(run("brainstorm").map(row => row.title), ["Rnote"]);
        compare(run("handwritten").map(row => row.title), ["Rnote"]);
    }
    function test_a_name_match_outranks_a_keyword_match() {
        const out = run("draw");
        compare(out.map(row => row.title), ["Draw on screen", "Rnote"],
                "the action named Draw comes before Rnote, found by keyword");
        const white = run("whiteboard");
        compare(white.map(row => row.title), ["Rnote", "Draw on screen"], "both by keyword: the earlier keyword wins");
    }
    function test_name_queries_rank_as_before() {
        compare(run("rnote").map(row => row.title), ["Rnote"]);
        compare(run("foot").map(row => row.title), ["Foot"]);
        // the abbreviation search still works on names
        compare(run("tfm").map(row => row.title), ["Thunar File Manager"]);
    }
    function test_a_keyword_only_match_shows_the_word() {
        compare(run("whiteboard").filter(row => row.title === "Rnote")[0].meta, "App · whiteboard");
        compare(run("handwritten")[0].meta, "App · handwritten", "a sentence shows just the matching word");
        compare(run("rnote")[0].meta, "App", "a name match shows no hint");
    }
    function test_no_hint_without_a_query() {
        verify(run("").every(row => row.meta.indexOf("whiteboard") < 0));
    }
    function test_rows_without_keywords_are_unchanged() {
        const plain = [{label: "Close window  ·  Windows  [Super+Q]"}, {label: "Firefox  ·  App"}];
        const info = Search.describeAll(plain);
        compare(Search.filter(plain, "fire", info).map(m => m.sourceIndex), [1]);
        compare(Search.filter(plain, "nothing", info).length, 0);
    }
    function test_words_may_mix_a_name_and_a_keyword() {
        compare(run("rnote draw").map(row => row.title), ["Rnote"]);
    }
}
