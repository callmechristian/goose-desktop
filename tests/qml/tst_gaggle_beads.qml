import QtQuick
import QtTest
import "../../home/.config/quickshell/GaggleBeads.js" as Beads
import "../../home/.config/quickshell/PanelVisibility.js" as PanelVisibility
import "../../home/.local/lib/goose-notify/Focus.js" as Focus

// The pure half of the dock's Messenger beads (GaggleBeads.js, docs/messenger-beads.md): the wire, the layout in the
// free space between the islands, the marks, the words of the hover card and which window is Messenger's.
// (The model's long poll, the slot on the real dock and the input regions run in tests/test_gaggle_beads_ui.py.)
TestCase {
    name: "GaggleBeads"

    readonly property var api: ({addr: "127.0.0.1:47317", token: "secret-token"})
    readonly property string sig: "0123456789abcdef0123456789abcdef"

    function raw(over) {
        return Object.assign({key: "person:12", type: "person", person_id: 12, name: "Chiara Rossi", networks: ["whatsapp"],
                              news: true, unread: 2, mentions: 0, reactions: 0, last_at: "2026-11-05T12:06:00Z",
                              last: {from_me: false, text: "Perfetto! A stasera", at: "2026-11-05T12:06:00Z"}}, over || {});
    }

    // ---- api.json

    function test_api_json_is_a_loopback_address_and_a_token() {
        compare(Beads.parseApi('{"addr":"127.0.0.1:47317","token":"abc"}').addr, "127.0.0.1:47317");
        compare(Beads.parseApi('{"addr":"localhost:1","token":"abc"}').token, "abc");
        compare(Beads.parseApi('{"addr":"[::1]:80","token":"abc"}').addr, "[::1]:80");
        compare(Beads.parseApi('{"addr":"192.168.1.5:47317","token":"abc"}'), null, "the token never leaves this machine");
        compare(Beads.parseApi('{"addr":"evil.example:80","token":"abc"}'), null);
        compare(Beads.parseApi('{"addr":"127.0.0.1:47317","token":""}'), null);
        compare(Beads.parseApi('{"addr":"127.0.0.1:47317"}'), null);
        compare(Beads.parseApi("not json"), null);
        compare(Beads.parseApi(""), null);
        verify(Beads.sameApi(Beads.parseApi('{"addr":"127.0.0.1:1","token":"a"}'), {addr: "127.0.0.1:1", token: "a"}));
        verify(!Beads.sameApi(Beads.parseApi('{"addr":"127.0.0.1:1","token":"a"}'), {addr: "127.0.0.1:1", token: "b"}), "a restarted core has a new token");
        verify(!Beads.sameApi(null, null));
    }

    function test_the_poll_asks_for_what_is_new_since_a_revision() {
        compare(Beads.pollPath(""), "/v1/beads?wait=25");
        compare(Beads.pollPath("00ff12ab"), "/v1/beads?wait=25&etag=00ff12ab");
        compare(Beads.pollPath("../etc"), "/v1/beads?wait=25", "only a hex revision goes into the address");
        verify(Beads.WAIT_SECONDS < 30, "under the core's cap");
        verify(Beads.DEADMAN_MS > Beads.WAIT_SECONDS * 1000, "the clock outlasts the wait");
    }

    function test_a_photo_is_a_signed_link_and_never_a_token() {
        const ok = "/v1/media/7/thumbnail?size=96&sig=" + sig;
        compare(Beads.photoUrl(api, ok), "http://127.0.0.1:47317" + ok);
        compare(Beads.photoUrl(api, "/v1/media/7/thumbnail?size=96"), "", "no signature, no photo");
        compare(Beads.photoUrl(api, "/v1/media/7/thumbnail?size=96&token=secret-token&sig=" + sig), "", "never a token in a link");
        compare(Beads.photoUrl(api, "http://evil.example/v1/media/7/thumbnail?sig=" + sig), "");
        compare(Beads.photoUrl(api, "/v1/people/1?sig=" + sig), "", "only a thumbnail");
        compare(Beads.photoUrl(null, ok), "");
        compare(Beads.photoUrl(api, undefined), "");
    }

    // ---- The wire

    function test_a_bead_is_read_from_the_core_s_item() {
        const item = Beads.normalizeItem(raw({avatar_thumb: "/v1/media/7/thumbnail?size=96&sig=" + sig}), api);
        compare(item.key, "person:12");
        compare(item.personId, 12);
        compare(item.chatId, 0);
        compare(item.name, "Chiara Rossi");
        compare(item.group, false);
        compare(item.networks, ["whatsapp"]);
        compare(item.news, true);
        compare(item.unread, 2);
        verify(item.photo.indexOf("http://127.0.0.1:47317/v1/media/7/thumbnail") === 0);
        compare(item.last.line, "Perfetto! A stasera");
        compare(item.last.fromMe, false);
        verify(item.last.atMs > 0);
        verify(item.atMs > 0);
    }

    function test_a_line_reads_as_you_or_as_the_sender() {
        const mine = Beads.normalizeItem(raw({last: {from_me: true, text: "ok"}}), api);
        compare(mine.last.line, "You: ok");
        const group = Beads.normalizeItem(raw({key: "chat:5", type: "group", person_id: 0, chat_id: 5, name: "Family",
                                               last: {from_me: false, sender: "Ana", text: "who brings\nthe cake?  "}}), api);
        compare(group.group, true);
        compare(group.chatId, 5);
        compare(group.last.line, "Ana: who brings the cake?", "newlines are spaces");
        const direct = Beads.normalizeItem(raw({last: {from_me: false, sender: "Chiara", text: "hi"}}), api);
        compare(direct.last.line, "hi", "a direct conversation names no sender");
        compare(Beads.normalizeItem(raw({last: {from_me: false, text: "  \n "}}), api).last, null, "only blanks is no line");
        compare(Beads.normalizeItem(raw({last: undefined}), api).last, null);
    }

    function test_an_unusable_row_is_no_bead() {
        compare(Beads.normalizeItem(null, api), null);
        compare(Beads.normalizeItem(raw({key: "nonsense"}), api), null);
        compare(Beads.normalizeItem(raw({key: "person:12", person_id: 0, chat_id: 0}), api), null, "nothing to open");
        const odd = Beads.normalizeItem(raw({unread: -4, mentions: "x", reactions: 2.9, name: "   "}), api);
        compare(odd.unread, 0);
        compare(odd.mentions, 0);
        compare(odd.reactions, 2);
        compare(odd.name, "Unknown");
        compare(Beads.normalizeItem(raw({avatar_thumb: "/v1/media/7/thumbnail?size=96"}), api).photo, "");
    }

    function test_the_list_keeps_the_order_and_drops_repeats_and_junk() {
        const body = {rev: "ab", items: [raw({key: "person:1", person_id: 1}), raw({key: "person:1", person_id: 1}), "junk",
                                         raw({key: "chat:5", type: "group", person_id: 0, chat_id: 5, name: "G"}), null]};
        compare(Beads.normalizeList(body, api).map(i => i.key), ["person:1", "chat:5"]);
        compare(Beads.normalizeList({items: "no"}, api), []);
        compare(Beads.normalizeList(null, api), []);
        const many = {items: []};
        for (let i = 1; i <= 140; ++i) many.items.push(raw({key: "person:" + i, person_id: i}));
        compare(Beads.MAX_ITEMS, 100, "the core's BeadLimit: bubbles no longer go by themselves");
        compare(Beads.normalizeList(many, api).length, Beads.MAX_ITEMS);
    }

    function test_a_bubble_never_fades_and_says_when_it_was_opened() {
        const item = Beads.normalizeItem(raw({fading: true, opened_at: "2026-11-05T11:00:00Z"}), api);
        compare(item.fading, undefined, "no fading: it stays until the user closes it");
        verify(item.openedMs > 0);
    }

    function test_closing_asks_by_key_or_for_all() {
        compare(Beads.CLOSE_PATH, "/v1/beads/close");
        compare(Beads.closeBody({key: "person:12"}), {key: "person:12"});
        compare(Beads.closeBody({key: "chat:5"}), {key: "chat:5"});
        compare(Beads.closeBody({key: "nonsense"}), null);
        compare(Beads.closeBody({key: "person:1; drop"}), null);
        compare(Beads.closeBody(null), null);
        compare(Beads.closeAllBody(), {all: true});
    }

    // ---- The order the dock shows

    function bead(n, over) {
        return Object.assign({key: "person:" + n, atMs: 1000 + n * 0, news: true}, over || {});
    }
    function keys(placed) { return placed.items.map(i => i.key); }
    function place(order, meta, list, hold) { return Beads.reorder(order, meta, list, hold === true); }

    function test_the_first_list_is_the_core_s_order() {
        const placed = place([], {}, [bead(2), bead(1), bead(3)]);
        compare(keys(placed), ["person:2", "person:1", "person:3"]);
        compare(Object.keys(placed.meta).length, 3);
    }

    function test_a_cleared_ring_or_a_changed_count_moves_nothing() {
        const first = place([], {}, [bead(1), bead(2), bead(3)]);
        // The core would now put 3 (news) first and 1 (read) last: the dock keeps its places.
        const next = place(keys(first), first.meta, [bead(3), bead(2), bead(1, {news: false})]);
        compare(keys(next), ["person:1", "person:2", "person:3"]);
    }

    function test_a_new_message_or_a_new_conversation_goes_to_the_front() {
        const first = place([], {}, [bead(1), bead(2), bead(3)]);
        const newer = place(keys(first), first.meta, [bead(3, {atMs: 2000}), bead(1), bead(2)]);
        compare(keys(newer), ["person:3", "person:1", "person:2"]);
        const added = place(keys(newer), newer.meta, [bead(7, {atMs: 3000}), bead(3), bead(1), bead(2)]);
        compare(keys(added), ["person:7", "person:3", "person:1", "person:2"]);
        // Several that moved keep the core's order among themselves.
        const two = place(keys(added), added.meta, [bead(2, {atMs: 5000}), bead(1, {atMs: 4000}), bead(7), bead(3)]);
        compare(keys(two), ["person:2", "person:1", "person:7", "person:3"]);
    }

    function test_news_arriving_without_a_new_message_moves_it_too() {
        const first = place([], {}, [bead(1), bead(2, {news: false}), bead(3, {news: false})]);
        // A reaction: last_at is the same but the bead now has news.
        const next = place(keys(first), first.meta, [bead(3), bead(1), bead(2, {news: false})]);
        compare(keys(next), ["person:3", "person:1", "person:2"]);
    }

    function test_a_closed_bubble_is_gone_and_the_rest_keep_their_places() {
        const first = place([], {}, [bead(1), bead(2), bead(3), bead(4)]);
        const next = place(keys(first), first.meta, [bead(4), bead(3), bead(1)]);
        compare(keys(next), ["person:1", "person:3", "person:4"]);
    }

    function test_while_held_nothing_moves_and_what_moved_waits() {
        const first = place([], {}, [bead(1), bead(2), bead(3)]);
        const held = place(keys(first), first.meta, [bead(9, {atMs: 3000}), bead(3, {atMs: 2000}), bead(1), bead(2)], true);
        compare(keys(held), ["person:1", "person:2", "person:3", "person:9"], "the new one goes to the end; the busy one stays");
        // The hold ends: the two that have news since come to the front, in the core's order.
        const free = place(keys(held), held.meta, [bead(9, {atMs: 3000}), bead(3, {atMs: 2000}), bead(1), bead(2)], false);
        compare(keys(free), ["person:9", "person:3", "person:1", "person:2"]);
        // A hold that lasts through several lists still judges against the last turn taken.
        let step = place(keys(first), first.meta, [bead(2, {atMs: 2000}), bead(1), bead(3)], true);
        step = place(keys(step), step.meta, [bead(2, {atMs: 2500}), bead(1), bead(3)], true);
        compare(keys(step), ["person:1", "person:2", "person:3"]);
        compare(keys(place(keys(step), step.meta, [bead(2, {atMs: 2500}), bead(1), bead(3)], false)), ["person:2", "person:1", "person:3"]);
    }

    function test_a_click_opens_by_person_or_by_chat_never_both() {
        compare(Beads.openBody({personId: 12, chatId: 0}), {person_id: 12});
        compare(Beads.openBody({personId: 0, chatId: 5}), {chat_id: 5});
        compare(Beads.openBody({personId: 0, chatId: 0}), null);
        compare(Beads.openBody(null), null);
    }

    // ---- The right-click menu (phase 20)

    function bubble(over) { return Beads.normalizeItem(raw(over), api); }
    function ids(entries) { return entries.filter(e => e.id !== undefined).map(e => e.id); }

    function test_a_person_s_unread_chats_are_whole_positive_ids() {
        compare(bubble({unread_chats: [11, 12, 12, 0, -3, 1.5, "7"]}).unreadChats, [11, 12]);
        compare(bubble({}).unreadChats, [], "a core from before the menu names none");
        compare(bubble({unread_chats: "11"}).unreadChats, []);
    }

    function test_pop_out_is_an_open_with_popout_true() {
        compare(Beads.popoutBody({personId: 12, chatId: 0}), {person_id: 12, popout: true});
        compare(Beads.popoutBody({personId: 0, chatId: 5}), {chat_id: 5, popout: true});
        compare(Beads.popoutBody({personId: 0, chatId: 0}), null);
        compare(Beads.popoutBody(null), null);
        compare(Beads.openBody({personId: 12, chatId: 0}), {person_id: 12}, "a plain click never carries it");
    }

    function test_mark_as_read_reads_the_chats_with_something_unread() {
        compare(Beads.readTargets(bubble({unread_chats: [11, 12]})), [11, 12]);
        compare(Beads.readTargets(bubble({news: false, unread_chats: [11]})), [], "only when the bubble has news");
        compare(Beads.readTargets(bubble({unread_chats: []})), [], "an older core names no chats: nothing to read from here");
        compare(Beads.readTargets(bubble({key: "chat:5", type: "group", person_id: 0, chat_id: 5})), [5]);
        compare(Beads.readTargets(bubble({key: "chat:5", type: "group", person_id: 0, chat_id: 5, news: false})), []);
        compare(Beads.readTargets(null), []);
    }

    function test_close_other_bubbles_names_the_one_to_keep() {
        compare(Beads.closeOthersBody({key: "person:12"}), {except: "person:12"});
        compare(Beads.closeOthersBody({key: "../x"}), null);
        compare(Beads.closeOthersBody(null), null);
    }

    function test_snooze_times_are_the_apps_presets() {
        // 14:03 local: an hour is 15:05 (rounded up to five minutes, as "In 1 hour" is), tomorrow is 09:00 the next day.
        const now = new Date(2026, 10, 5, 14, 3, 20).getTime();
        const hour = new Date(Beads.snoozeUntil("hour", now));
        compare([hour.getHours(), hour.getMinutes()], [15, 5]);
        const tomorrow = new Date(Beads.snoozeUntil("tomorrow", now));
        compare([tomorrow.getFullYear(), tomorrow.getMonth(), tomorrow.getDate(), tomorrow.getHours(), tomorrow.getMinutes()], [2026, 10, 6, 9, 0]);
        // At 23:50, tomorrow morning is still the next calendar day; across a month end it rolls over.
        const late = new Date(Beads.snoozeUntil("tomorrow", new Date(2026, 11, 31, 23, 50).getTime()));
        compare([late.getFullYear(), late.getMonth(), late.getDate(), late.getHours()], [2027, 0, 1, 9]);
        const body = Beads.snoozeBody({personId: 12, chatId: 0}, "hour", now);
        compare([body.person_id, body.chat_id, typeof body.until], [12, undefined, "string"]);
        compare(Beads.snoozeBody({personId: 0, chatId: 5}, "tomorrow", now).chat_id, 5);
        compare(Beads.snoozeBody(null, "hour", now), null);
    }

    function test_the_bell_is_a_group_s_only() {
        compare(Beads.quietChat(bubble({key: "chat:5", type: "group", person_id: 0, chat_id: 5})), 5);
        compare(Beads.quietChat(bubble({})), 0);
        compare(Beads.quietChat(null), 0);
    }

    function test_the_menu_of_a_person_with_news_among_several() {
        const entries = Beads.menuEntries(bubble({unread_chats: [11]}), true, 3);
        compare(ids(entries), ["popout", "open", "read", "snooze-hour", "snooze-tomorrow", "close", "close-others", "close-all"]);
        compare(entries.filter(e => e.id !== undefined).map(e => e.text), ["Pop out", "Open in Gaggle", "Mark as read", "Snooze for 1 hour",
                "Snooze until tomorrow morning", "Close bubble", "Close other bubbles", "Close all bubbles"]);
        compare(entries.filter(e => e.separator).length, 1, "one hairline, before the closing rows");
        compare(entries.findIndex(e => e.separator), entries.findIndex(e => e.id === "close") - 1);
        verify(entries.filter(e => e.id !== undefined).every(e => e.enabled));
    }

    function test_without_news_there_is_no_mark_as_read_and_a_lone_bubble_has_no_others() {
        compare(ids(Beads.menuEntries(bubble({news: false, unread: 0, unread_chats: []}), true, 1)),
                ["popout", "open", "snooze-hour", "snooze-tomorrow", "close"]);
        compare(ids(Beads.menuEntries(bubble({unread_chats: [11]}), true, 2)).slice(-3), ["close", "close-others", "close-all"]);
    }

    function test_a_group_has_a_bell_that_says_the_opposite_of_its_state() {
        const group = over => bubble(Object.assign({key: "chat:5", type: "group", person_id: 0, chat_id: 5}, over || {}));
        const belled = Beads.menuEntries(group({quiet: false}), true, 2);
        compare(belled.filter(e => e.id === "quiet").map(e => e.text), ["Turn notifications off"]);
        compare(belled.filter(e => e.id === "read").length, 1, "a group with news can be read (its own chat)");
        const quiet = Beads.menuEntries(group({quiet: true, news: false, unread: 0}), true, 2);
        compare(quiet.filter(e => e.id === "quiet").map(e => e.text), ["Turn notifications on"]);
        compare(quiet.filter(e => e.id === "read").length, 0);
        compare(ids(Beads.menuEntries(bubble({}), true, 2)).indexOf("quiet"), -1, "a person has no bell");
    }

    function test_out_of_reach_every_row_stays_but_cannot_act_and_a_line_says_why() {
        const entries = Beads.menuEntries(bubble({unread_chats: [11]}), false, 3);
        compare(entries[0], {note: true, text: "Gaggle is not reachable right now"});
        compare(ids(entries), ids(Beads.menuEntries(bubble({unread_chats: [11]}), true, 3)), "none is hidden");
        verify(entries.filter(e => e.id !== undefined).every(e => e.enabled === false));
        compare(Beads.menuEntries(null, true, 1), []);
    }

    // ---- Layout

    function test_nothing_active_is_no_size_at_all() {
        compare(Beads.layout(0, 600, 44, 10), {beads: 0, hidden: 0, places: 0, width: 0});
        compare(Beads.layout(3, 0, 44, 10), {beads: 0, hidden: 0, places: 0, width: 0}, "no room: nothing, not a clipped bead");
        compare(Beads.layout(3, 43, 44, 10).places, 0, "less than one bead");
        compare(Beads.layout(-1, 600, 44, 10).places, 0);
    }

    function test_as_many_beads_as_fit_then_plus_n() {
        // 44 + 10 gaps: n beads take 44 n + 10 (n - 1)
        compare(Beads.fit(44, 44, 10), 1);
        compare(Beads.fit(97, 44, 10), 1);
        compare(Beads.fit(98, 44, 10), 2);
        compare(Beads.fit(260, 44, 10), 5);
        const three = Beads.layout(3, 600, 44, 10);
        compare([three.beads, three.hidden, three.places, three.width], [3, 0, 3, 3 * 44 + 2 * 10]);
        const five = Beads.layout(5, 600, 44, 10);
        compare([five.beads, five.hidden, five.places], [5, 0, 5], "five fit without a +N");
        const six = Beads.layout(6, 600, 44, 10);
        compare([six.beads, six.hidden, six.places], [5, 1, 6], "up to 5, then +N");
        const nine = Beads.layout(9, 600, 44, 10);
        compare([nine.beads, nine.hidden, nine.places, nine.width], [5, 4, 6, 6 * 44 + 5 * 10]);
    }

    function test_a_narrow_gap_gives_up_beads_for_plus_n() {
        const narrow = Beads.layout(4, 3 * 44 + 2 * 10, 44, 10);   // room for three places
        compare([narrow.beads, narrow.hidden, narrow.places], [2, 2, 3], "two beads and +2");
        const two = Beads.layout(4, 98, 44, 10);
        compare([two.beads, two.hidden, two.places], [1, 3, 2]);
        const one = Beads.layout(4, 60, 44, 10);
        compare([one.beads, one.hidden, one.places], [0, 4, 1], "room for one place: +4 is all of them");
        const alone = Beads.layout(1, 60, 44, 10);
        compare([alone.beads, alone.hidden, alone.places], [1, 0, 1], "a single conversation is a bead, not +1");
        compare(Beads.layout(7, 600, 44, 10, 3).beads, 3, "the cap is a parameter");
    }

    function test_the_strip_never_wider_than_its_room() {
        for (let total = 0; total <= 12; ++total)
            for (let room = 0; room <= 420; room += 7) {
                const plan = Beads.layout(total, room, 44, 10);
                verify(plan.width <= room, "total " + total + " room " + room + " width " + plan.width);
                verify(plan.places <= 6, "at most five and +N");
                compare(plan.places, plan.beads + (plan.hidden > 0 ? 1 : 0));
                if (plan.places > 0) compare(plan.width, plan.places * 44 + (plan.places - 1) * 10);
                if (total > 0 && plan.places > 0) compare(plan.beads + plan.hidden, total, "every conversation is a bead or in +N");
            }
    }

    function test_the_strip_is_centred_in_the_free_space() {
        compare(Beads.centre(300, 700, 200), 400);
        compare(Beads.centre(300, 700, 400), 300);
        compare(Beads.centre(300, 700, 500), 300, "never left of the room");
        compare(Beads.centre(300, 700, 0), 500);
    }

    // ---- Marks

    function item(over) {
        return Beads.normalizeItem(raw(over), api);
    }

    function test_the_mark_is_an_at_a_count_or_a_reaction_in_that_order() {
        compare(Beads.badge(item({unread: 3, mentions: 1})).text, "@");
        compare(Beads.badge(item({unread: 3, mentions: 1})).kind, "mention");
        compare(Beads.badge(item({unread: 3})).text, "3");
        compare(Beads.badge(item({unread: 150})).text, "99+");
        compare(Beads.badge(item({unread: 0, reactions: 2, reaction_emoji: "🔥"})).text, "🔥");
        compare(Beads.badge(item({unread: 0, reactions: 1})).kind, "reaction");
        compare(Beads.badge(item({unread: 4, reactions: 1, reaction_emoji: "x"})).kind, "unread", "an unread count outranks a reaction");
        compare(Beads.badge(item({unread: 40, quiet: true, mentions: 0, reactions: 0})), null, "a quiet group's unread count is not its mark");
        compare(Beads.badge(item({unread: 0, news: false})), null, "a conversation I was just in has no mark");
        compare(Beads.badge(null), null);
    }

    function test_the_accessible_name_says_what_the_mark_says() {
        compare(Beads.describe(item({unread: 1})), "Chiara Rossi, 1 unread message");
        compare(Beads.describe(item({unread: 4})), "Chiara Rossi, 4 unread messages");
        compare(Beads.describe(item({unread: 4, mentions: 1})), "Chiara Rossi, mentions you");
        compare(Beads.describe(item({unread: 0, news: false})), "Chiara Rossi");
    }

    function test_initials_and_tints() {
        compare(Beads.initials("Chiara Rossi"), "CR");
        compare(Beads.initials("chiara"), "C");
        compare(Beads.initials("  Ștefan  Popescu "), "ȘP");
        compare(Beads.initials("+40 721"), "47", "digits count, a plus does not");
        compare(Beads.initials(""), "?");
        compare(Beads.initials("???"), "?");
        compare(Beads.tint("person:12"), Beads.tint("person:12"), "a person keeps their colour");
        verify(Beads.TINTS.indexOf(Beads.tint("chat:5")) >= 0);
        const seen = {};
        for (let i = 0; i < 40; ++i) seen[Beads.tint("person:" + i)] = true;
        verify(Object.keys(seen).length >= 5, "the keys spread over the tints");
    }

    function test_the_hover_card_words() {
        const words = Beads.hover(item({}));
        compare(words.name, "Chiara Rossi");
        compare(words.network, "whatsapp");
        compare(words.line, "Perfetto! A stasera");
        verify(/^[0-2][0-9]:[0-5][0-9]$/.test(words.time), words.time);
        compare(Beads.hover(null).line, "");
        compare(Beads.clock(0), "");
        compare(Beads.networkColor("telegram"), "#2AABEE");
        compare(Beads.networkColor("whatsapp"), "#25D366");
        const quietRow = Beads.hover(item({last: undefined}));
        compare(quietRow.line, "", "a bead without a line shows only its name");
    }

    // ---- The edge segments

    function test_the_beads_are_a_fourth_edge_segment_between_the_left_and_the_center_island() {
        const left = {x: 14, width: 260};
        const main = {x: 700, width: 520};
        const status = {x: 1500, width: 406};
        const three = PanelVisibility.edgeRegions(1920, left, main, status);
        compare(three.map(r => r.name), ["left", "center", "right"], "without beads: as it was");
        const four = PanelVisibility.edgeRegions(1920, left, main, status, {x: 400, width: 200});
        compare(four.map(r => r.name), ["left", "center", "right", "beads"]);
        compare([four[3].x, four[3].width], [400, 200]);
        for (let i = 0; i < 3; ++i) compare([four[i].x, four[i].width], [three[i].x, three[i].width], "the islands' segments are untouched");
        compare(PanelVisibility.edgeRegions(1920, left, main, status, {x: 400, width: 0})[3].width, 0, "no beads: an empty segment");
        const over = PanelVisibility.edgeRegions(1920, left, main, status, {x: 200, width: 700})[3];
        compare([over.x, over.width], [274, 426], "squeezed between the islands' segments, never over them");
        // Every edge pixel belongs to at most one segment.
        for (const beads of [{x: 400, width: 200}, {x: 0, width: 5000}, {x: -50, width: 100}, {x: 690, width: 10}]) {
            const regions = PanelVisibility.edgeRegions(1920, left, main, status, beads);
            for (let x = 0; x < 1920; x += 3) {
                const inside = regions.filter(r => x >= r.x && x < r.x + r.width).length;
                verify(inside <= 1, "pixel " + x + " in " + inside + " segments");
            }
        }
        compare(PanelVisibility.proximitySegment(500, 1070, 1920, 1080, four), "beads");
        compare(PanelVisibility.proximitySegment(150, 1070, 1920, 1080, four), "left");
        compare(PanelVisibility.proximitySegment(800, 1070, 1920, 1080, four), "center");
    }

    // ---- Messenger's window (kept equal to goose-notify's Focus.js)

    function win(address, appId, over) {
        return Object.assign({address: address, wayland: appId === null ? null : {appId: appId}, workspace: {id: 2, name: "2"},
                              activated: false, lastIpcObject: {class: appId || "", initialClass: appId || "", mapped: true,
                                                                  hidden: false, focusHistoryID: 5}}, over || {});
    }

    function test_a_bead_prefers_its_own_pop_out_like_a_card() {
        const target = Focus.target("gaggle", "Gaggle");
        function popout(address, key) {
            return win(address, "gaggle", {lastIpcObject: {class: "gaggle", initialClass: "gaggle", initialTitle: "gaggle-popout:" + key,
                                                          mapped: true, hidden: false}});
        }
        const main = win("0xa", "gaggle");
        const sets = [[main, popout("0xb", "person:12"), popout("0xc", "person:13"), popout("0xd", "chat:7")],
                      [popout("0xb", "person:12"), main], [popout("0xb", "person:12")], [main]];
        const keys = ["person:12", "person:13", "chat:7", "person:99", "chat:99", ""];
        for (let i = 0; i < sets.length; ++i) {
            for (let k = 0; k < keys.length; ++k) {
                const ours = Beads.pickWindow(sets[i], keys[k]);
                const theirs = Focus.pick(sets[i], target, keys[k]);
                compare(ours === null ? null : ours.address, theirs === null ? null : theirs.address, "set " + i + " key " + keys[k]);
            }
        }
        compare(Beads.pickWindow(sets[0], "person:13").address, "0xc");
        compare(Beads.pickWindow(sets[0], "person:99").address, "0xa");
        compare(Beads.pickWindow(sets[2], "person:99"), null);
        // Pop out waits for the window it asked for: strict never answers with the main window.
        compare(Beads.pickWindow(sets[0], "person:13", true).address, "0xc");
        compare(Beads.pickWindow(sets[0], "person:99", true), null);
        compare(Beads.pickWindow(sets[3], "person:12", true), null);
        compare(Beads.pickWindow(sets[1], "person:12", true).address, "0xb");
    }

    function test_gaggle_s_window_is_found_as_goose_notify_finds_it() {
        const target = Focus.target("gaggle", "Gaggle");
        const hidden = win("0x5", "gaggle", {lastIpcObject: {class: "gaggle", initialClass: "gaggle", mapped: true, hidden: true}});
        const cases = [
            [win("0xa", "gaggle")], [win("0xa", "Gaggle")], [win("0xa", "gaggle.desktop")], [win("0xa", "gaggle-helper")],
            [win("0xb", "foot"), win("0xa", "gaggle")], [win("0xb", "foot")], [],
            [win("0xa", "gaggle"), win("0xb", "gaggle")],
            [hidden, win("0xb", "gaggle")], [hidden],
            [win("0xa", null, {lastIpcObject: {class: "gaggle", mapped: true, hidden: false}})],
            [win("0xa", "other", {lastIpcObject: {class: "other", initialClass: "gaggle", mapped: true, hidden: false}})],
            [win("0xa", "gaggle", {lastIpcObject: {class: "gaggle", mapped: false, hidden: false}})]
        ];
        for (let i = 0; i < cases.length; ++i) {
            const ours = Beads.pickWindow(cases[i]);
            const theirs = Focus.pick(cases[i], target);
            compare(ours === null ? null : ours.address, theirs === null ? null : theirs.address, "case " + i);
        }
        compare(Beads.pickWindow([win("0xb", "foot"), win("0xa", "gaggle"), win("0xc", "gaggle")]).address, "0xa", "the main window comes first");
        compare(Beads.pickWindow(null), null);
        compare(Beads.ENTRY, Focus.normalize("Gaggle.desktop"), "the desktop entry the core's notifications name");
    }
}
