import QtQuick
import QtTest
import "../../home/.local/lib/goose-notify/History.js" as History

// goose-notify's pure rules (History.js): what a notification becomes, which modes keep it off the
// screen, how long a card stays, the row the center reads and the file the dock watches.
// (The server, the cards and the IPC run in tests/test_notify.py.)
TestCase {
    name: "NotifyHistory"

    readonly property double now: 1790000000000

    function raw(extra) {
        const base = {id: 7, appName: "Mail", appIcon: "", desktopEntry: "thunderbird", summary: "Hello", body: "World",
                      urgency: 1, expireTimeout: -1, image: "", hints: {}, actions: []};
        return Object.assign(base, extra || {});
    }
    function row(extra) { return History.describe(raw(extra), now); }

    // ---- Text
    function test_plain_drops_tags_reads_entities_and_breaks_lines() {
        compare(History.plain("The <b>final</b> &amp; <a href=\"x\">link</a><br/>next &lt;3 &#33; &#x41;"), "The final & link\nnext <3 ! A");
        compare(History.plain("<img src=\"file:///etc/passwd\">x<script>y</script>"), "xy");
        compare(History.plain(undefined), "");
        compare(History.plain("a".repeat(50), 10), "a".repeat(10));
        compare(History.plain("&bogus; &#99999999; &#xD800;"), "&bogus; &#99999999; &#xD800;");
    }
    function test_styled_keeps_only_b_i_u_and_br() {
        compare(History.styled("<b>bold</b> <i>it</i> <u>un</u> a<br>b"), "<b>bold</b> <i>it</i> <u>un</u> a<br>b");
        compare(History.styled("<a href=\"http://x\">link</a> <img src=\"a.png\"> <font color=red>red</font>"), "link  red");
        compare(History.styled("1 &lt; 2 & 3 &gt; 2 &amp; &lt;b&gt;"), "1 &lt; 2 &amp; 3 &gt; 2 &amp; &lt;b&gt;",
                "text is escaped, never read as markup (an escaped tag stays text)");
        compare(History.styled("line\nnext"), "line<br>next");
    }

    // ---- Images
    function test_a_lead_image_is_a_file_or_the_servers_own_never_a_url() {
        compare(History.imageSource("file:///home/u/a.png"), "file:///home/u/a.png");
        compare(History.imageSource("/home/u/a.png"), "file:///home/u/a.png");
        compare(History.imageSource("image://qsimage/3/1"), "image://qsimage/3/1");
        compare(History.imageSource("https://evil.example/a.png"), "");
        compare(History.imageSource("dialog-information"), "");
        compare(History.imageSource("image://other/x"), "");
        compare(History.imageSource("image://icon//home/u/cache/notify/person-1.png"), "file:///home/u/cache/notify/person-1.png",
                "a bare image-path, which Quickshell turns into an icon lookup, is the file");
        compare(History.imageSource("image://icon/dialog-information"), "", "an icon name is not an image");
        compare(History.imageSource(""), "");
        compare(History.imageSource(5), "");
        compare(History.leadImage("", {image: "/a.png"}), "file:///a.png", "the image hint when the server has none");
        compare(History.leadImage("", {"image_path": "/b.png"}), "file:///b.png");
        compare(History.leadImage("image://icon/gaggle", {"image-path": "/c.png"}), "file:///c.png", "the raw image-path hint");
        compare(History.leadImage("/first.png", {image: "/a.png"}), "file:///first.png", "the server's own wins");
        compare(History.leadImage("", {}), "");
    }

    // ---- Rows
    function test_a_row_carries_the_fields_the_center_reads() {
        const r = row({appName: "Mail <b>x</b>", summary: "Done &amp; dusted", urgency: 2, desktopEntry: "", appIcon: "mail",
                       actions: [{identifier: "default", text: "Open"}, {identifier: "$(id)", text: "Bad"}, {identifier: "later", text: ""},
                                 {identifier: "reply", text: " Re  ply "}]});
        compare(r.app, "Mail x");
        compare(r.summary, "Done & dusted");
        compare(r.icon, "mail", "the app icon when there is no desktop entry");
        verify(r.critical);
        verify(!r.low);
        compare(r.time, 1790000000);
        compare(r.actions, [{id: "default", label: "Open"}, {id: "reply", label: "Re ply"}]);
        verify(r.active);
        verify(!r.suppressed);
    }
    function test_snapshot_rows_add_only_what_is_there() {
        const plain = History.snapshotRow(row());
        compare(Object.keys(plain).sort(), ["actions", "active", "app", "body", "critical", "icon", "id", "opens", "summary", "time"]);
        const rich = History.snapshotRow(row({image: "/a.png", hints: {"x-goose-conversation": "gaggle:person:12", "x-goose-count": 3}}));
        compare(rich.image, "file:///a.png");
        compare(rich.conversation, "gaggle:person:12");
        compare(rich.count, 3);
        const quiet = row();
        quiet.suppressed = true;
        compare(History.snapshotRow(quiet).suppressed, true);
    }
    function test_hints_keep_their_types_and_are_bounded() {
        const r = row({hints: {category: "im.received", "x-goose-label": "WhatsApp", "x-goose-count": 4,
                               "x-goose-lines": ["a", "b", "c", "d", 5, ""], "x-goose-thumbs": ["/t1.jpg", "https://x/y", "/t2.jpg", "/t3.jpg", "/t4.jpg"],
                               "x-goose-more": 2.9, "x-goose-conversation": "gaggle:chat:5"}});
        compare(r.label, "WhatsApp");
        compare(r.count, 4);
        compare(r.lines, ["a", "b", "c"]);
        compare(r.thumbs, ["file:///t1.jpg", "file:///t2.jpg", "file:///t3.jpg"]);
        compare(r.more, 2);
        verify(r.round, "a message from a person: a circle");
        compare(r.replyKey, "chat:5");
        const odd = row({hints: {"x-goose-count": "3", "x-goose-lines": "text", "x-goose-more": -4, "x-goose-conversation": "has space"}});
        compare(odd.count, 0);
        compare(odd.lines, []);
        compare(odd.more, 0);
        compare(odd.conversation, "");
        verify(!odd.round);
    }
    function test_line_marks_valid_are_kept() {
        const r = row({hints: {"x-goose-lines": ["a", "b", "c"], "x-goose-line-marks": ["", "edited", "deleted"]}});
        compare(r.lineMarks, ["", "edited", "deleted"]);
    }
    function test_line_marks_of_the_wrong_length_are_ignored() {
        compare(row({hints: {"x-goose-lines": ["a", "b"], "x-goose-line-marks": ["deleted"]}}).lineMarks, ["", ""]);
        compare(row({hints: {"x-goose-lines": ["a"], "x-goose-line-marks": ["", "deleted"]}}).lineMarks, [""]);
        compare(row({hints: {"x-goose-lines": ["a"], "x-goose-line-marks": "deleted"}}).lineMarks, [""]);
        compare(row({hints: {"x-goose-lines": ["a"]}}).lineMarks, [""]);
        compare(row().lineMarks, []);
    }
    function test_line_marks_with_unknown_values_are_ignored() {
        compare(row({hints: {"x-goose-lines": ["a", "b"], "x-goose-line-marks": ["deleted", "gone"]}}).lineMarks, ["", ""]);
        compare(row({hints: {"x-goose-lines": ["a", "b"], "x-goose-line-marks": ["deleted", 5]}}).lineMarks, ["", ""]);
    }
    function test_history_rows_keep_the_marks_like_the_lines() {
        const r = row({hints: {"x-goose-lines": ["a", "b"], "x-goose-line-marks": ["edited", "deleted"]}});
        const d = History.cardData(r, 6000);
        compare(d.lines, ["a", "b"]);
        compare(d.lineMarks, ["edited", "deleted"]);
    }
    function test_the_image_is_a_circle_for_messages_and_a_tile_otherwise() {
        verify(row({hints: {category: "im.received"}}).round);
        verify(row({hints: {category: "im"}}).round === false);
        verify(row({hints: {"x-goose-conversation": "other:1"}}).round);
        verify(!row({hints: {category: "email.arrived"}}).round);
    }
    function test_reply_only_for_gaggle_conversations_with_a_valid_key() {
        compare(History.replyKey("gaggle:person:12"), "person:12");
        compare(History.replyKey("gaggle:chat:5"), "chat:5");
        compare(History.replyKey("gaggle:person:"), "");
        compare(History.replyKey("gaggle:other:1"), "");
        compare(History.replyKey("gaggle:person:12 x"), "");
        compare(History.replyKey("matrix:person:12"), "");
        compare(History.replyKey(null), "");
    }

    // ---- Cards
    function test_a_gaggle_card_has_reply_first_then_the_apps_actions_at_most_three() {
        const r = row({appName: "Gaggle", hints: {"x-goose-conversation": "gaggle:person:12"},
                       actions: [{identifier: "default", text: "Open"}, {identifier: "read", text: "Mark read"},
                                 {identifier: "a", text: "A"}, {identifier: "b", text: "B"}]});
        const card = History.cardData(r, 6000);
        compare(card.buttons.map(b => b.label), ["Reply", "Mark read", "A"]);
        verify(card.buttons[0].reply);
        compare(card.replyKey, "person:12");
        verify(card.hasDefault, "the default action is the card's own click, never a button");
        const plain = History.cardData(row({actions: [{identifier: "default", text: "Open"}, {identifier: "x", text: "X"}]}), 6000);
        compare(plain.buttons.map(b => b.label), ["X"]);
        compare(plain.replyKey, "");
    }
    // ---- Reply typed in the notification (the app's `inline-reply`): Mail and any other app
    function inlineRow(extra) {
        return row(Object.assign({appName: "Mailgoose", summary: "Dariana K.", body: "Are you free\nfor lunch?", hasInlineReply: true,
                                  inlineReplyPlaceholder: "Reply to Dariana K.",
                                  actions: [{identifier: "default", text: "Open"}, {identifier: "inline-reply", text: "Reply"},
                                            {identifier: "done", text: "Done"}, {identifier: "later", text: "Later"},
                                            {identifier: "x", text: "X"}]}, extra || {}));
    }
    function test_the_inline_reply_action_is_never_a_plain_action() {
        const r = inlineRow();
        compare(r.actions.map(a => a.id), ["default", "done", "later", "x"], "the app's order, inline-reply gone");
        verify(!History.hasAction(r, "inline-reply"), "invoke(id, 'inline-reply') finds nothing to run");
        compare(row({actions: [{identifier: "inline-reply", text: "Reply"}]}).actions, [], "a plain button list never holds it");
    }
    function test_a_row_takes_a_reply_only_when_the_server_says_so() {
        const r = inlineRow();
        verify(r.inlineReply);
        compare(r.replyPlaceholder, "Reply to Dariana K.");
        verify(!inlineRow({hasInlineReply: false}).inlineReply, "the action listed without the server's flag is no reply");
        verify(!row({actions: [{identifier: "default", text: "Open"}]}).inlineReply);
        compare(row({}).replyPlaceholder, "");
        compare(inlineRow({inlineReplyPlaceholder: "Reply", hints: {"x-kde-reply-placeholder-text": "Reply to Dar"}}).replyPlaceholder, "Reply to Dar",
                "the hint wins over the action's own label");
        compare(inlineRow({inlineReplyPlaceholder: "Reply", hints: {}}).replyPlaceholder, "Reply", "else Quickshell's");
        compare(row({hasInlineReply: true, inlineReplyPlaceholder: "<b>Re</b>ply\u0000"}).replyPlaceholder, "Reply", "plain text");
    }
    function test_the_snapshot_row_says_which_rows_take_a_reply() {
        compare(History.snapshotRow(inlineRow()).inlineReply, true);
        verify(!("inlineReply" in History.snapshotRow(row({}))));
        const gone = inlineRow();
        gone.active = false;
        verify(!("inlineReply" in History.snapshotRow(gone)), "a closed one cannot be answered");
    }
    function test_a_card_for_an_inline_reply_has_reply_first_without_gaggles_key() {
        const card = History.cardData(inlineRow(), 6000);
        compare(card.buttons.map(b => b.label), ["Reply", "Done", "Later"], "Reply first, three buttons at most");
        verify(card.buttons[0].reply);
        verify(!card.buttons[0].hint, "Super+. is Gaggle's: no key hint on this Reply");
        compare(card.replyKey, "n:7", "the card's Reply names the notification");
        compare(History.inlineId(card.replyKey), 7);
        verify(card.hasDefault);
        const plain = History.cardData(row({actions: [{identifier: "default", text: "Open"}, {identifier: "x", text: "X"}]}), 6000);
        compare(plain.buttons.map(b => b.label), ["X"], "no reply without the server's flag");
        compare(plain.replyKey, "");
        const closed = inlineRow();
        closed.active = false;
        compare(History.cardData(closed, 6000).buttons, []);
        compare(History.cardData(closed, 6000).replyKey, "");
    }
    function test_gaggles_reply_keeps_its_key_and_hint() {
        const g = row({appName: "Gaggle", hasInlineReply: true, hints: {"x-goose-conversation": "gaggle:person:12"},
                       actions: [{identifier: "default", text: "Open"}]});
        const card = History.cardData(g, 6000);
        compare(card.replyKey, "person:12");
        compare(card.buttons.map(b => b.label), ["Reply"]);
        verify(card.buttons[0].hint, "Gaggle's Reply shows Super+.");
    }
    function test_an_inline_key_is_n_and_a_number_only() {
        compare(History.inlineId("n:42"), 42);
        compare(History.inlineId("n:0"), 0);
        compare(History.inlineId("n:"), 0);
        compare(History.inlineId("n:4x"), 0);
        compare(History.inlineId("person:12"), 0);
        compare(History.inlineId(null), 0);
        compare(History.inlineId("n:12345678901"), 0);
    }
    function test_the_overlay_shows_the_name_the_source_and_the_cards_lines() {
        const lines = History.replyData(inlineRow({hints: {"x-goose-lines": ["one", "two", "", "three", "four"], "x-goose-label": "Inbox"}}));
        compare(lines.name, "Dariana K.");
        compare(lines.where, "Inbox");
        compare(lines.lines, ["one", "two", "three"], "the card's own lines");
        compare(lines.placeholder, "Reply to Dariana K.");
        const body = History.replyData(inlineRow());
        compare(body.where, "Mailgoose", "the app when there is no label");
        compare(body.lines, ["Are you free", "for lunch?"], "else the body's first lines");
        compare(body.id, 7);
        const bare = History.replyData(row({summary: "", body: "", hasInlineReply: true}));
        compare(bare.name, "Mail");
        compare(bare.placeholder, "Reply");
        compare(bare.lines, []);
    }
    function test_a_card_without_a_notification_behind_it_has_no_buttons() {
        const r = row({hints: {"x-goose-conversation": "gaggle:person:12"}, actions: [{identifier: "default", text: "Open"}, {identifier: "x", text: "X"}]});
        r.active = false;
        const card = History.cardData(r, 6000);
        compare(card.buttons, []);
        verify(!card.hasDefault);
        compare(card.replyKey, "");
    }

    // ---- Timeouts
    function test_the_timeout_is_the_apps_or_the_default_by_urgency() {
        compare(History.timeoutMs(row({expireTimeout: 5000})), 5000);
        compare(History.timeoutMs(row({expireTimeout: 0})), 0, "0 means never");
        compare(History.timeoutMs(row({expireTimeout: -1})), 6000);
        compare(History.timeoutMs(row({expireTimeout: -1, urgency: 0})), 4000);
        compare(History.timeoutMs(row({expireTimeout: -1, urgency: 2})), 0, "critical never times out by default");
        compare(History.timeoutMs(row({expireTimeout: 2000, urgency: 2})), 2000, "the app's own timeout is honoured, as mako did");
        compare(History.timeoutMs(row({expireTimeout: 99999999})), 600000);
    }
    function test_presentings_notices_get_six_seconds_even_when_critical() {
        const notice = {appName: "Presenting", urgency: 2, expireTimeout: -1, hints: {category: "goose.presenting"}};
        compare(History.timeoutMs(row(notice)), 6000);
        const other = {appName: "Other", urgency: 2, expireTimeout: -1, hints: {category: "goose.presenting"}};
        compare(History.timeoutMs(row(other)), 0);
    }

    // ---- Modes
    function test_without_a_mode_nothing_is_hidden() {
        verify(!History.suppressedBy([], row()));
        verify(!History.suppressedBy([], row({urgency: 2})));
    }
    function test_game_and_do_not_disturb_hide_all_but_critical() {
        for (const mode of ["goose-game", "goose-dnd"]) {
            verify(History.suppressedBy([mode], row()), mode);
            verify(History.suppressedBy([mode], row({urgency: 0})), mode);
            verify(!History.suppressedBy([mode], row({urgency: 2})), mode + ": critical still shows");
        }
        verify(History.suppressedBy(["goose-game", "goose-dnd"], row()));
    }
    function test_show_banners_while_gaming_lets_routine_ones_through_under_game_mode_only() {
        verify(History.suppressedBy(["goose-game"], row(), false), "setting off: as before");
        verify(History.suppressedBy(["goose-game"], row()), "no setting given: off");
        verify(!History.suppressedBy(["goose-game"], row(), true), "game + setting: routine ones show");
        verify(!History.suppressedBy(["goose-game"], row({urgency: 0}), true), "low urgency too");
        verify(!History.suppressedBy(["goose-game"], row({urgency: 2}), true), "critical shows either way");
        verify(!History.suppressedBy(["goose-game"], row({urgency: 2}), false));
        verify(History.suppressedBy(["goose-game", "goose-dnd"], row(), true), "Do not disturb wins over the setting");
        verify(!History.suppressedBy(["goose-game", "goose-dnd"], row({urgency: 2}), true), "Do not disturb still lets critical through");
        verify(History.suppressedBy(["goose-dnd"], row(), true), "the setting is about the game only");
        verify(!History.suppressedBy([], row(), true));
        verify(History.suppressedBy(["xhr1s-presentation"], row(), true), "presentation hides everything");
        verify(History.suppressedBy(["xhr1s-presentation", "goose-game"], row({urgency: 2}), true));
        verify(History.suppressedBy(["goose-game"], row(), "yes"), "only a real true turns it on");
    }
    function test_presentation_hides_everything_critical_included() {
        verify(History.suppressedBy(["xhr1s-presentation"], row()));
        verify(History.suppressedBy(["xhr1s-presentation"], row({urgency: 2})));
        verify(History.suppressedBy(["xhr1s-presentation", "goose-dnd"], row({urgency: 2})));
    }
    function test_the_presenting_exception_needs_both_the_app_and_the_category() {
        const hints = {category: "goose.presenting"};
        verify(!History.suppressedBy(["xhr1s-presentation"], row({appName: "Presenting", hints: hints})));
        verify(!History.suppressedBy(["xhr1s-presentation"], row({appName: "Presenting", hints: hints, urgency: 2})));
        verify(History.suppressedBy(["xhr1s-presentation"], row({appName: "Presenting"})), "the name alone is not enough");
        verify(History.suppressedBy(["xhr1s-presentation"], row({appName: "Mail", hints: hints})), "nor is the category");
        verify(History.suppressedBy(["xhr1s-presentation"], row({appName: "presenting", hints: hints})), "exact, case and all");
        verify(History.suppressedBy(["xhr1s-presentation"], row({appName: "Presenting", hints: {category: "goose.presenting.x"}})));
        // Under the other modes it is an ordinary notification.
        verify(History.suppressedBy(["goose-dnd"], row({appName: "Presenting", hints: hints})));
        verify(!History.suppressedBy(["xhr1s-presentation", "goose-game"], row({appName: "Presenting", hints: hints})),
               "presentation's own notices show whatever else is on, as the mako section after the others did");
    }
    function test_mode_names_are_checked_and_cleaned() {
        verify(History.validMode("goose-game"));
        verify(!History.validMode("sleep"));
        verify(!History.validMode(null));
        compare(History.cleanModes(["xhr1s-presentation", "junk", "goose-game", "goose-game", 4]), ["goose-game", "xhr1s-presentation"]);
        compare(History.cleanModes("goose-game"), []);
        compare(History.cleanModes(null), []);
    }

    // ---- The layer and the settings file
    function test_the_cards_draw_above_a_fullscreen_game_only_while_the_game_mode_is_on() {
        compare(History.cardsLayer([]), "top");
        compare(History.cardsLayer(["goose-game"]), "overlay");
        compare(History.cardsLayer(["goose-dnd", "goose-game"]), "overlay");
        compare(History.cardsLayer(["goose-dnd"]), "top");
        compare(History.cardsLayer(["xhr1s-presentation"]), "top");
    }
    function test_the_settings_file_reads_as_defaults_unless_it_says_true() {
        compare(History.cleanSettings({gameBanners: true}), {gameBanners: true});
        compare(History.cleanSettings({gameBanners: false, other: 1}), {gameBanners: false});
        compare(History.cleanSettings({gameBanners: "true"}), {gameBanners: false});
        compare(History.cleanSettings({gameBanners: 1}), {gameBanners: false});
        compare(History.cleanSettings(null), {gameBanners: false});
        compare(History.cleanSettings([true]), {gameBanners: false});
        compare(History.cleanSettings("true"), {gameBanners: false});
        compare(JSON.parse(History.settingsText({gameBanners: true, junk: 5})), {gameBanners: true});
        compare(JSON.parse(History.settingsText(undefined)), {gameBanners: false});
    }

    // ---- The change file and the takeover answer
    function test_the_change_file_has_counters_and_no_text() {
        const text = History.changedText(5, 1234, ["goose-dnd", "bogus"], 2, true);
        compare(JSON.parse(text), {seq: 5, pid: 1234, modes: ["goose-dnd"], unseen: 2, owner: true, gameBanners: false});
        compare(JSON.parse(History.changedText(1, 2, [], 0, "yes")).owner, false);
        compare(JSON.parse(History.changedText(1, 2, ["goose-game"], 0, true, true)).gameBanners, true, "the setting rides along");
        compare(JSON.parse(History.changedText(1, 2, [], 0, true, "yes")).gameBanners, false);
    }
    function test_the_takeover_answer_is_read_strictly() {
        compare(History.parseOwner("owner 4242 /usr/bin/mako killed\n"), {pid: 4242, exe: "/usr/bin/mako", killed: true, peer: false});
        compare(History.parseOwner("owner 7 /usr/bin/python3.14 kept"), {pid: 7, exe: "/usr/bin/python3.14", killed: false, peer: false});
        compare(History.parseOwner("owner 88 /usr/bin/quickshell kept peer\n"), {pid: 88, exe: "/usr/bin/quickshell", killed: false, peer: true});
        compare(History.parseOwner("owner 7 ? kept").exe, "?");
        compare(History.parseOwner("none\n"), {pid: 0, exe: "", killed: false, peer: false});
        compare(History.parseOwner("owner x /bin/y kept").pid, 0);
        compare(History.parseOwner(""), {pid: 0, exe: "", killed: false, peer: false});
    }
}
