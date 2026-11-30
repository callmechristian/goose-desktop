import QtQuick
import QtTest
import "../../home/.local/lib/goose-notify/GaggleClient.js" as Gaggle

// The pure part of quick reply's Messenger client (GaggleClient.js): reading api.json, the photo's
// URL with its signature, turning the API's rows into what the overlay draws, the network
// cycle, the send body, and the wording of an error. No request is made here.
TestCase {
    name: "QuickReplyClient"

    function item(over) {
        return Object.assign({key: "person:12", type: "person", person_id: 12, name: "Mina Park",
            networks: ["whatsapp", "telegram"], reply_network: "whatsapp", unread: 2,
            last_at: "2026-10-22T14:00:00Z", last_incoming_at: "2026-10-22T13:58:00Z",
            recent: [{from_me: false, text: "one", at: "2026-10-22T13:50:00Z"}]}, over || {})
    }

    function test_api_file_reads_the_core_connection() {
        compare(Gaggle.parseApi('{"addr":"127.0.0.1:47317","token":"abc"}'), {addr: "127.0.0.1:47317", token: "abc"})
        compare(Gaggle.parseApi('{"addr":"localhost:8080","token":"abc"}').addr, "localhost:8080")
        compare(Gaggle.parseApi('{"addr":"[::1]:9000","token":"abc"}').addr, "[::1]:9000")
    }
    function test_api_file_never_sends_the_token_off_this_machine() {
        compare(Gaggle.parseApi('{"addr":"192.168.1.5:47317","token":"abc"}'), null)
        compare(Gaggle.parseApi('{"addr":"example.com:80","token":"abc"}'), null)
        compare(Gaggle.parseApi('{"addr":"127.0.0.1.evil.test:80","token":"abc"}'), null)
        compare(Gaggle.parseApi('{"addr":"127.0.0.1","token":"abc"}'), null, "a port is needed")
    }
    function test_api_file_rejects_what_is_not_the_cores() {
        compare(Gaggle.parseApi(""), null)
        compare(Gaggle.parseApi("not json"), null)
        compare(Gaggle.parseApi("[]"), null)
        compare(Gaggle.parseApi('{"addr":"127.0.0.1:1"}'), null)
        compare(Gaggle.parseApi('{"addr":"127.0.0.1:1","token":""}'), null)
        compare(Gaggle.parseApi('{"addr":5,"token":"abc"}'), null)
    }

    function test_photo_url_carries_the_signature_never_the_token() {
        const api = {addr: "127.0.0.1:47317", token: "t k"}
        const sig = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        compare(Gaggle.photoUrl(api, "/v1/media/7/thumbnail?size=96&sig=" + sig), "http://127.0.0.1:47317/v1/media/7/thumbnail?size=96&sig=" + sig,
                "the core's link is joined to its address as it is")
        compare(Gaggle.photoUrl(api, "/v1/media/7/thumbnail?sig=" + sig), "http://127.0.0.1:47317/v1/media/7/thumbnail?sig=" + sig)
        compare(Gaggle.photoUrl(api, "/v1/media/7/thumbnail?size=96"), "", "no signature, no photo: the token is never the fallback")
        compare(Gaggle.photoUrl(api, "/v1/media/7/thumbnail"), "")
        compare(Gaggle.photoUrl(api, "/v1/media/7/thumbnail?size=96&sig=abc"), "", "a short signature is not one")
        compare(Gaggle.photoUrl(api, "/v1/media/7/thumbnail?size=96&sig=" + sig + "&token=x"), "", "a link that carries a token is refused")
        compare(Gaggle.photoUrl(api, "/v1/media/7/thumbnail?token=x&sig=" + sig), "")
        compare(Gaggle.photoUrl(api, "/v1/media/7?sig=" + sig), "", "only thumbnails")
        compare(Gaggle.photoUrl(api, ""), "")
        compare(Gaggle.photoUrl(api, "http://elsewhere.test/x.png"), "", "only the core's media")
        compare(Gaggle.photoUrl(null, "/v1/media/7/thumbnail?size=96&sig=" + sig), "")
        verify(Gaggle.photoUrl(api, "/v1/media/7/thumbnail?size=96&sig=" + sig).indexOf("t%20k") < 0)
    }

    function test_a_row_becomes_what_the_overlay_draws() {
        const it = Gaggle.normalizeItem(item())
        compare(it.key, "person:12")
        compare(it.group, false)
        compare(it.personId, 12)
        compare(it.name, "Mina Park")
        compare(it.networks, ["whatsapp", "telegram"])
        compare(it.replyNetwork, "whatsapp")
        compare(it.recent.length, 1)
        compare(it.recent[0].fromMe, false)
        verify(it.lastAtMs > it.lastIncomingMs, "times are milliseconds")
        compare(it.lastIncomingMs, Date.parse("2026-10-22T13:58:00Z"))
    }
    function test_a_group_has_a_chat_and_senders() {
        const it = Gaggle.normalizeItem(item({key: "chat:5", type: "group", person_id: undefined, chat_id: 5, name: "Crew",
            networks: ["whatsapp"], recent: [{from_me: false, sender: "Jonas", text: "hi", at: 0}]}))
        compare(it.group, true)
        compare(it.chatId, 5)
        compare(it.recent[0].sender, "Jonas")
    }
    function test_only_the_last_three_lines_and_no_empty_ones_stay() {
        const lines = []
        for (let i = 0; i < 5; ++i) lines.push({from_me: i % 2 === 1, text: "line " + i, at: "2026-10-22T13:5" + i + ":00Z"})
        lines.splice(3, 0, {from_me: false, text: "   ", at: 0}, null)
        const it = Gaggle.normalizeItem(item({recent: lines}))
        compare(it.recent.map(l => l.text), ["line 2", "line 3", "line 4"], "the card keeps the last three")
        compare(it.lines.map(l => l.text), ["line 0", "line 1", "line 2", "line 3", "line 4"], "lines keeps every one, no blank")
        compare(it.recentMore, false)
        compare(Gaggle.normalizeItem(item({recent_more: true})).recentMore, true)
        compare(Gaggle.normalizeItem(item({recent_more: "yes"})).recentMore, false, "only a true is true")
    }
    function test_unusable_rows_are_dropped_and_keys_do_not_repeat() {
        compare(Gaggle.normalizeItem(null), null)
        compare(Gaggle.normalizeItem(item({key: "nonsense"})), null)
        compare(Gaggle.normalizeItem(item({key: "person:12", person_id: 0})), null, "no target")
        const list = Gaggle.normalizeList({items: [item(), null, item(), item({key: "person:13", person_id: 13})]})
        compare(list.map(row => row.key), ["person:12", "person:13"])
        compare(Gaggle.normalizeList(null), [])
        compare(Gaggle.normalizeList({items: "no"}), [])
    }
    function test_the_reply_network_is_always_one_of_the_networks() {
        compare(Gaggle.normalizeItem(item({networks: ["whatsapp"], reply_network: "telegram"})).networks, ["whatsapp", "telegram"])
        compare(Gaggle.normalizeItem(item({reply_network: ""})).replyNetwork, "whatsapp")
        compare(Gaggle.normalizeItem(item({networks: [], reply_network: ""})).replyNetwork, "")
    }
    function test_text_is_text() {
        const it = Gaggle.normalizeItem(item({name: 5, recent: [{from_me: false, text: "<b>hi</b>\r\nthere", at: 0}]}))
        compare(it.name, "Unknown")
        compare(it.recent[0].text, "<b>hi</b>\nthere", "markup is kept as the characters it is, and drawn as plain text")
    }

    function test_names_and_initials() {
        compare(Gaggle.initials("Mina Park"), "MP")
        compare(Gaggle.initials("mina"), "M")
        compare(Gaggle.initials("  Jo   van der Berg "), "JB")
        compare(Gaggle.initials("Élodie Roux"), "ÉR")
        compare(Gaggle.initials("+49 170 1234"), "41")
        compare(Gaggle.initials("\u{1F600}"), "?")
        compare(Gaggle.initials(""), "?")
        const mina = Gaggle.normalizeItem(item())
        compare(Gaggle.replyName(mina), "Mina")
        compare(Gaggle.replyName(Gaggle.normalizeItem(item({key: "chat:5", type: "group", chat_id: 5, name: "Climbing crew"}))), "Climbing crew")
        compare(Gaggle.networkLabel("whatsapp"), "WhatsApp")
        compare(Gaggle.networkLabel("telegram"), "Telegram")
        compare(Gaggle.networkLabel("signal"), "Signal")
        compare(Gaggle.networkLabel(""), "")
        compare(Gaggle.networkColor("whatsapp"), "#25D366")
        compare(Gaggle.networkColor("telegram"), "#26A5E4")
    }

    function test_the_small_card_line() {
        const it = Gaggle.normalizeItem(item({recent: [{from_me: true, text: "ok\nsee you", at: 0}]}))
        compare(Gaggle.preview(it), "You: ok see you")
        const group = Gaggle.normalizeItem(item({key: "chat:5", type: "group", chat_id: 5, recent: [{from_me: false, sender: "Jonas", text: "in", at: 0}]}))
        compare(Gaggle.preview(group), "Jonas: in")
        compare(Gaggle.preview(Gaggle.normalizeItem(item({recent: [{from_me: false, text: "plain", at: 0}]}))), "plain")
        compare(Gaggle.preview(Gaggle.normalizeItem(item({recent: []}))), "")
    }

    function test_tab_cycles_the_networks_of_a_person_who_has_several() {
        const mina = Gaggle.normalizeItem(item())
        compare(Gaggle.cycleNetwork(mina, "whatsapp", 1), "telegram")
        compare(Gaggle.cycleNetwork(mina, "telegram", 1), "whatsapp", "it wraps")
        compare(Gaggle.cycleNetwork(mina, "whatsapp", -1), "telegram", "Shift+Tab goes back")
        const one = Gaggle.normalizeItem(item({networks: ["telegram"], reply_network: "telegram"}))
        compare(Gaggle.cycleNetwork(one, "telegram", 1), "telegram", "one network has nothing to cycle")
        compare(Gaggle.cycleNetwork(null, "x", 1), "x")
    }

    function test_send_body_is_the_contract_s() {
        const mina = Gaggle.normalizeItem(item())
        compare(Gaggle.sendBody(mina, "telegram", "hi", "qr-1"),
                {request_id: "qr-1", network: "telegram", text: "hi", mark_read: true, person_id: 12})
        const crew = Gaggle.normalizeItem(item({key: "chat:5", type: "group", chat_id: 5, person_id: undefined, networks: ["whatsapp"]}))
        const body = Gaggle.sendBody(crew, "whatsapp", "hi", "qr-2")
        compare(body.chat_id, 5)
        compare(body.person_id, undefined, "exactly one of person_id and chat_id")
        compare(body.mark_read, true)
        compare(Gaggle.sendBody(mina, "", "hi", "qr-3").network, undefined, "no network named leaves the core's own default")
        verify(/^qr-[0-9a-z]+-[0-9a-z]+$/.test(Gaggle.newRequestId()))
        verify(Gaggle.newRequestId() !== Gaggle.newRequestId())
        verify(Gaggle.newRequestId().length <= 128)
    }

    function test_a_sent_line_shows_at_the_end_and_the_core_s_copy_replaces_it() {
        const mina = Gaggle.normalizeItem(item({recent: [
            {from_me: false, text: "one", at: 1000}, {from_me: true, text: "two", at: 2000}, {from_me: false, text: "three", at: 3000}]}))
        const now = Date.now()
        const line = Gaggle.ownLine("  hello\r\nthere ", now)
        compare([line.fromMe, line.text, line.atMs], [true, "hello\nthere", now], "my own line, as the stored copy would read")
        compare(Gaggle.ownLine("   ", now), null, "blanks are no line")
        const shown = Gaggle.withOwnLines(mina, [line])
        compare(shown.recent.map(l => l.text), ["two", "three", "hello\nthere"], "at the end, the oldest dropped so three show")
        compare(mina.recent.length, 3, "the item is not changed")

        // The list does not hold it yet: it stays, once, however often the list is read.
        const quiet = Gaggle.applyOwnLines([mina], {"person:12": [line]}, now + 1500)
        compare(quiet.items[0].recent.map(l => l.text), ["two", "three", "hello\nthere"])
        compare(Object.keys(quiet.waiting), ["person:12"], "it keeps waiting for the core's copy")
        // The list holds it: the core's copy replaces it, once.
        const stored = Gaggle.normalizeItem(item({recent: [
            {from_me: true, text: "two", at: 2000}, {from_me: false, text: "three", at: 3000}, {from_me: true, text: "hello\nthere", at: now}]}))
        const done = Gaggle.applyOwnLines([stored], quiet.waiting, now + 3000)
        compare(done.items[0].recent.map(l => l.text), ["two", "three", "hello\nthere"], "no duplicate bubble")
        compare(done.waiting, {}, "nothing left to wait for")
        // A stored line a second earlier than the send (the core stamps whole seconds) is still that line.
        const rounded = Gaggle.normalizeItem(item({recent: [{from_me: true, text: "hello\nthere", at: now - 900}]}))
        compare(Gaggle.applyOwnLines([rounded], {"person:12": [line]}, now + 100).waiting, {})
        // An older line of mine with the same words is not it.
        const old = Gaggle.normalizeItem(item({recent: [{from_me: true, text: "hello\nthere", at: now - 60000}]}))
        compare(Object.keys(Gaggle.applyOwnLines([old], {"person:12": [line]}, now + 100).waiting), ["person:12"])
        // The same words sent twice are two lines: one copy matches one send.
        const again = Gaggle.ownLine("hello there", now + 10)
        const twice = Gaggle.applyOwnLines([Gaggle.normalizeItem(item({recent: [{from_me: true, text: "hello there", at: now + 10}]}))],
                                           {"person:12": [Gaggle.ownLine("hello there", now), again]}, now + 100)
        compare(twice.items[0].recent.length, 2, "the second send still shows")
        compare(twice.waiting["person:12"].length, 1)
        // A line nobody got back to is given up.
        compare(Gaggle.applyOwnLines([mina], {"person:12": [line]}, now + Gaggle.PENDING_MS + 1).waiting, {})
        // A conversation that left the list takes its waiting lines with it; the others are untouched.
        compare(Gaggle.applyOwnLines([mina], {"chat:9": [line]}, now).waiting, {})
        compare(Gaggle.applyOwnLines([mina], {}, now).items[0], mina)
    }

    function test_the_core_s_copy_of_words_with_line_breaks_or_repeated_blanks_is_that_line() {
        // The core keeps a message as one line (every run of blanks and line breaks is one space), so the copy
        // of a draft written with Shift+Enter or a double space reads differently from what was typed.
        const mina = Gaggle.normalizeItem(item({recent: [{from_me: false, text: "one", at: 1000}]}))
        const now = Date.now()
        const waiting = {"person:12": [Gaggle.ownLine("see you\nat  6\t!", now)]}
        const stored = Gaggle.normalizeItem(item({recent: [{from_me: false, text: "one", at: 1000},
            {from_me: true, text: "see you at 6 !", at: now}]}))
        const done = Gaggle.applyOwnLines([stored], waiting, now + 1500)
        compare(done.items[0].recent.map(l => l.text), ["one", "see you at 6 !"], "one bubble, the core's")
        compare(done.waiting, {}, "nothing is left to show a second time")
        compare(Gaggle.words(" a \r\n b\u00a0c  "), "a b c")
        compare(Object.keys(Gaggle.applyOwnLines([mina], waiting, now + 100).waiting), ["person:12"], "until the core has it")
    }

    function test_a_send_is_known_by_the_time_the_core_stored_it() {
        const now = Date.now()
        const t0 = now - 20000      // the core stored the first try 20 s ago; its answer never arrived in time
        const stored = Gaggle.normalizeItem(item({recent: [{from_me: true, text: "ok", at: t0}]}))
        // The retry gets the stored message back, with its first time: that is the copy the list holds.
        const retry = Gaggle.ownLine("ok", now, t0)
        compare(retry.atMs, t0)
        const done = Gaggle.applyOwnLines([stored], {"person:12": [retry]}, now + 100)
        compare(done.items[0].recent.map(l => l.text), ["ok"], "one bubble, not the stored one and a second")
        compare(done.waiting, {})
        // Without the answer's time the line is stamped now and the 20 s old copy is not it (the old behaviour).
        compare(Gaggle.applyOwnLines([stored], {"person:12": [Gaggle.ownLine("ok", now)]}, now + 100).items[0].recent.length, 2)
        // The same short words again, a moment after the first send was stored: the first copy is not the
        // second send, so its bubble stays until the core holds a copy of its own.
        const first = Gaggle.normalizeItem(item({recent: [{from_me: true, text: "ok", at: now - 5000}]}))
        const second = Gaggle.ownLine("ok", now, now)
        const shown = Gaggle.applyOwnLines([first], {"person:12": [second]}, now + 100)
        compare(shown.items[0].recent.map(l => l.text), ["ok", "ok"], "the second send still shows")
        compare(shown.waiting["person:12"].length, 1)
        const both = Gaggle.normalizeItem(item({recent: [{from_me: true, text: "ok", at: now - 5000}, {from_me: true, text: "ok", at: now}]}))
        compare(Gaggle.applyOwnLines([both], {"person:12": [second]}, now + 100).items[0].recent.length, 2, "and is matched once it is stored")
        // A line made long ago from a retry's old time is still waited for from when it was shown.
        compare(Object.keys(Gaggle.applyOwnLines([first], {"person:12": [Gaggle.ownLine("hm", now, t0)]}, now + 100).waiting), ["person:12"])
    }

    function test_an_error_reads_as_a_short_sentence() {
        compare(Gaggle.errorText(null), "Gaggle isn't running")
        compare(Gaggle.errorText({status: 0}), "Gaggle isn't running")
        compare(Gaggle.errorText({status: 0, timedOut: true}), "Gaggle didn't answer")
        compare(Gaggle.errorText({status: 409, json: {error: {code: "not_connected", message: "telegram isn't linked."}}}), "Telegram isn't linked")
        compare(Gaggle.errorText({status: 401, json: {error: {message: "missing or wrong bearer token"}}}), "Gaggle didn't accept the connection")
        compare(Gaggle.errorText({status: 500, json: null}), "Gaggle answered 500")
        compare(Gaggle.errorText({status: 400, json: {error: {message: "   "}}}), "Gaggle answered 400")
    }

    function thread(count, from) {
        const out = []
        for (let i = 0; i < count; ++i)
            out.push({id: (from || 0) + i + 1, from_me: i % 3 === 2, text: "m" + ((from || 0) + i + 1), at: 1000 * (i + 1), status: "read"})
        return out
    }

    function test_a_line_from_an_old_core_reads_as_its_defaults() {
        const old = Gaggle.normalizeLine({from_me: true, text: "hi", at: "2026-10-22T13:50:00Z"})
        compare(old.id, 0)
        compare(old.kind, "text")
        compare(old.network, "")
        compare(old.status, "", "no status from a core that has none")
        compare(old.error, "")
        compare(old.playedAtMs, 0)
        compare(old.edited, false)
        compare(old.unread, false)
        compare(old.fromMe, true)
        compare(old.atMs, Date.parse("2026-10-22T13:50:00Z"))
    }
    function test_a_line_carries_what_the_core_sends() {
        const line = Gaggle.normalizeLine({id: 41, from_me: true, text: "ok", at: "2026-10-22T13:50:00Z", kind: "voice", network: "telegram",
            status: "played", played_at: "2026-10-22T13:51:00Z", edited: true})
        compare([line.id, line.kind, line.network, line.status, line.edited], [41, "voice", "telegram", "played", true])
        compare(line.playedAtMs, Date.parse("2026-10-22T13:51:00Z"))
        const failed = Gaggle.normalizeLine({id: 42, from_me: true, text: "ok", at: 0, status: "failed", error: "not linked"})
        compare([failed.status, failed.error], ["failed", "not linked"])
        const fine = Gaggle.normalizeLine({id: 43, from_me: true, text: "ok", at: 0, status: "sent", error: "stale"})
        compare(fine.error, "", "an error only goes with failed")
        compare(Gaggle.normalizeLine({id: "7", from_me: false, text: "x", at: 0}).id, 7)
        compare(Gaggle.normalizeLine({id: -3, from_me: false, text: "x", at: 0}).id, 0)
        compare(Gaggle.normalizeLine({id: "nope", from_me: false, text: "x", at: 0}).id, 0)
        compare(Gaggle.normalizeLine({id: 4, from_me: false, text: "   ", at: 0}), null, "blank lines are still dropped")
    }
    function test_an_incoming_line_has_no_status_and_may_be_unread() {
        const line = Gaggle.normalizeLine({id: 5, from_me: false, text: "hey", at: 0, status: "read", error: "x", unread: true})
        compare(line.status, "", "a status is only for my own lines")
        compare(line.error, "")
        compare(line.unread, true)
        compare(Gaggle.normalizeLine({id: 6, from_me: true, text: "hey", at: 0, unread: true}).unread, false, "unread is for incoming lines")
        compare(Gaggle.normalizeLine({id: 5, from_me: false, text: "hey", at: 0, unread: "yes"}).unread, false)
    }
    function test_the_status_is_a_whitelist() {
        for (const status of ["pending", "sent", "delivered", "read", "played", "failed"])
            compare(Gaggle.normalizeStatus(status), status)
        for (const bad of ["", "Read", "seen", " sent", null, undefined, 3, {}])
            compare(Gaggle.normalizeStatus(bad), "")
        compare(Gaggle.normalizeLine({from_me: true, text: "x", at: 0, status: "seen"}).status, "")
        compare(Gaggle.statusWord("pending"), "Sending")
        compare(Gaggle.statusWord("sent"), "Sent")
        compare(Gaggle.statusWord("delivered"), "Delivered")
        compare(Gaggle.statusWord("read"), "Read")
        compare(Gaggle.statusWord("played"), "Played")
        compare(Gaggle.statusWord("failed"), "Failed")
        compare(Gaggle.statusWord(""), "")
        compare(Gaggle.statusWord("whatever"), "")
    }

    function test_the_card_keeps_three_lines_and_lines_keeps_all_that_were_fetched() {
        const it = Gaggle.normalizeItem(item({recent: thread(12), recent_more: true}))
        compare(it.recent.map(l => l.id), [10, 11, 12])
        compare(it.lines.length, 12)
        compare(it.lines[0].id, 1)
        compare(it.lines[11].id, 12)
        compare(it.recentMore, true)
        compare(Gaggle.normalizeItem(item({recent: thread(2)})).lines.length, 2)
        compare(Gaggle.normalizeItem(item({recent: undefined})).lines, [])
    }

    function test_threads_merge_by_id_in_time_order() {
        const older = Gaggle.normalizeItem(item({recent: thread(4)})).lines            // ids 1..4 at 1s..4s
        const newer = Gaggle.normalizeItem(item({recent: [
            {id: 4, from_me: true, text: "m4", at: 4000, status: "read"}, {id: 5, from_me: false, text: "m5", at: 5000}]})).lines
        const merged = Gaggle.mergeThread(older, newer)
        compare(merged.map(l => l.id), [1, 2, 3, 4, 5], "the shared line is there once")
        compare(merged[3].status, "read", "the newer copy wins")
        compare(Gaggle.mergeThread(newer, older).map(l => l.id), [1, 2, 3, 4, 5], "whatever the order of the arguments")
        // A page of older lines goes before.
        const page = Gaggle.normalizeItem(item({recent: [{id: 90, from_me: false, text: "early", at: 500}]})).lines
        compare(Gaggle.mergeThread(page, merged).map(l => l.id), [90, 1, 2, 3, 4, 5])
        // A line without an id (mine, not stored yet) is kept from the newer side only.
        const mine = Gaggle.ownLine("pending words", 9000)
        compare(mine.id, 0)
        compare(Gaggle.mergeThread(older, newer.concat([mine])).map(l => l.id), [1, 2, 3, 4, 5, 0])
        compare(Gaggle.mergeThread(older.concat([mine]), newer).map(l => l.id), [1, 2, 3, 4, 5], "an old optimistic line is not kept")
        // Equal times keep the id order, then the given order.
        const tie = Gaggle.mergeThread([{id: 8, atMs: 1000, text: "b"}], [{id: 7, atMs: 1000, text: "a"}, {id: 9, atMs: 1000, text: "c"}])
        compare(tie.map(l => l.id), [7, 8, 9])
        // An optimistic line with the send's id is kept from the newer side only; the core's copy beats it either way.
        const own55 = Gaggle.ownLine("hi", 9000, 9000, 55)
        compare(own55.id, 55)
        compare(Gaggle.mergeThread([own55], []).map(l => l.id), [], "an older optimistic line with an id is dropped")
        compare(Gaggle.mergeThread([], [own55]).map(l => l.id), [55])
        const stored55 = Gaggle.normalizeItem(item({recent: [{id: 55, from_me: true, text: "hi", at: 9000, status: "read"}]})).lines[0]
        compare(Gaggle.mergeThread([stored55], [own55]).map(l => l.status), ["read"], "a stored copy beats a pending one from the newer side")
        compare(Gaggle.mergeThread([own55], [stored55]).map(l => l.status), ["read"], "and from the older side")
        const shown55 = Object.assign({}, stored55, {pending: true})
        compare(Gaggle.mergeThread([stored55], [shown55]).map(l => l.status), ["read"], "a pending flag alone is optimistic too")
        compare(Gaggle.mergeThread(null, null), [])
        compare(Gaggle.mergeThread([], newer).map(l => l.id), [4, 5])
        compare(older.length, 4, "the inputs are not changed")
    }

    function test_clock_and_day_are_local_and_padded() {
        const at = (y, mo, d, h, mi) => new Date(y, mo - 1, d, h, mi).getTime()
        compare(Gaggle.clockTime(at(2026, 10, 21, 7, 5)), "07:05")
        compare(Gaggle.clockTime(at(2026, 10, 21, 0, 0)), "00:00")
        compare(Gaggle.clockTime(at(2026, 10, 21, 23, 59)), "23:59")
        compare(Gaggle.clockTime(0), "", "no time")
        compare(Gaggle.clockTime(NaN), "")
        compare(Gaggle.dayKey(at(2026, 1, 3, 23, 59)), "2026-01-03")
        compare(Gaggle.dayKey(at(2026, 12, 31, 0, 0)), "2026-12-31")
        compare(Gaggle.dayKey(0), "")
    }
    function test_day_labels_follow_the_apps_rules() {
        const at = (y, mo, d, h, mi) => new Date(y, mo - 1, d, h || 0, mi || 0).getTime()
        const now = at(2026, 10, 21, 12, 0)
        compare(Gaggle.dayLabel(at(2026, 10, 21, 0, 0), now), "Today")
        compare(Gaggle.dayLabel(at(2026, 10, 21, 23, 59), now), "Today")
        compare(Gaggle.dayLabel(at(2026, 10, 22), now), "Today", "a clock ahead of this one is not a new day")
        compare(Gaggle.dayLabel(at(2026, 10, 20, 23, 59), now), "Yesterday")
        compare(Gaggle.dayLabel(at(2026, 10, 20, 0, 0), now), "Yesterday")
        compare(Gaggle.dayLabel(at(2026, 10, 19, 23, 59), now), "Mon, 19 Oct", "two days back")
        compare(Gaggle.dayLabel(at(2026, 10, 17), now), "Sat, 17 Oct")
        compare(Gaggle.dayLabel(at(2026, 10, 15, 23, 59), now), "Thu, 15 Oct", "six days back is still a weekday")
        compare(Gaggle.dayLabel(at(2026, 10, 14, 23, 59), now), "14 Oct", "seven days back is the date")
        compare(Gaggle.dayLabel(at(2026, 9, 1), now), "1 Sep")
        compare(Gaggle.dayLabel(at(2026, 1, 1), now), "1 Jan")
        // Midnight is the line between days, not 24 hours.
        const late = at(2026, 10, 21, 0, 10)
        compare(Gaggle.dayLabel(at(2026, 10, 20, 23, 50), late), "Yesterday")
        // The year shows when it is not this year, and the week rule holds across New Year.
        compare(Gaggle.dayLabel(at(2025, 12, 31), at(2026, 1, 2, 9)), "Wed, 31 Dec")
        compare(Gaggle.dayLabel(at(2025, 12, 31), at(2026, 1, 9, 9)), "31 Dec 2025")
        compare(Gaggle.dayLabel(at(2025, 3, 4), now), "4 Mar 2025")
        compare(Gaggle.dayLabel(0, now), "")
        compare(Gaggle.dayLabel(at(2026, 10, 21), 0), "")
    }

    function test_lines_of_one_sender_close_together_are_one_run() {
        const at = (h, mi, d) => new Date(2026, 9, d || 21, h, mi).getTime()
        const line = (over) => Object.assign({id: 1, fromMe: false, sender: "", kind: "text", atMs: at(10, 0)}, over)
        verify(Gaggle.sameRun(line(), line({atMs: at(10, 5)})), "exactly five minutes apart")
        verify(!Gaggle.sameRun(line(), line({atMs: at(10, 5) + 1})), "a moment more is a new run")
        verify(Gaggle.sameRun(line({atMs: at(10, 5)}), line()), "either way round")
        verify(!Gaggle.sameRun(line(), line({fromMe: true})), "the other side")
        verify(!Gaggle.sameRun(line({sender: "Jonas"}), line({sender: "Priya"})), "another sender in a group")
        verify(Gaggle.sameRun(line({sender: "Jonas"}), line({sender: "Jonas", atMs: at(10, 3)})))
        verify(!Gaggle.sameRun(line({atMs: at(23, 59)}), line({atMs: at(0, 1, 22)})), "not across midnight")
        verify(!Gaggle.sameRun(line({kind: "system"}), line()), "a system line is on its own")
        verify(!Gaggle.sameRun(null, line()))
        verify(!Gaggle.sameRun(line({atMs: 0}), line({atMs: 0})), "lines without a time are no run")
        verify(!Gaggle.sameRun(line({atMs: 0}), line()))
    }

    function test_a_page_of_lines_is_asked_for_by_key_and_cursor() {
        compare(Gaggle.quickPath(), "/v1/quick?hours=3&limit=8&lines=12")
        compare(Gaggle.LINES, 12)
        compare(Gaggle.linesPath("person:12", 0, 20), "/v1/quick/lines?key=person%3A12&limit=20")
        compare(Gaggle.linesPath("chat:5", 345, 30), "/v1/quick/lines?key=chat%3A5&limit=30&before=345")
        compare(Gaggle.linesPath("person:12", -4, 20), "/v1/quick/lines?key=person%3A12&limit=20", "no cursor unless it is a positive id")
        // The core's range for limit: 20 for none, 1..50 otherwise.
        compare(Gaggle.linesPath("person:12", 0, undefined), "/v1/quick/lines?key=person%3A12&limit=20")
        compare(Gaggle.linesPath("person:12", 0, 0), "/v1/quick/lines?key=person%3A12&limit=20")
        compare(Gaggle.linesPath("person:12", 0, "x"), "/v1/quick/lines?key=person%3A12&limit=20")
        compare(Gaggle.linesPath("person:12", 0, 1), "/v1/quick/lines?key=person%3A12&limit=1")
        compare(Gaggle.linesPath("person:12", 0, 999), "/v1/quick/lines?key=person%3A12&limit=50")
        compare(Gaggle.linesPath("person:12", 0, 7.9), "/v1/quick/lines?key=person%3A12&limit=7")
    }
    function test_a_page_of_lines_is_read_with_its_paging_and_an_old_core_is_told() {
        const page = Gaggle.readLines({status: 200, json: {key: "person:12", has_more: true, lines: thread(3).concat([{id: 9, text: " ", at: 0}, null])}})
        compare(page.lines.map(l => l.id), [1, 2, 3], "oldest first as given, blank lines dropped")
        compare(page.hasMore, true)
        compare(page.unsupported, false)
        compare(page.json, null, "the raw rows are not kept")
        const last = Gaggle.readLines({status: 200, json: {key: "person:12", has_more: false, lines: []}})
        compare([last.lines.length, last.hasMore, last.unsupported], [0, false, false])
        compare(Gaggle.readLines({status: 200, json: {has_more: "yes", lines: thread(1)}}).hasMore, false)
        const old = Gaggle.readLines({status: 404, json: null, timedOut: false})
        compare([old.unsupported, old.lines.length, old.hasMore], [true, 0, false], "a plain 404 is an old core")
        const hidden = Gaggle.readLines({status: 404, json: {error: {code: "not_found", message: "unknown conversation"}}})
        compare(hidden.unsupported, false, "a JSON 404 is a conversation that is not there")
        compare(hidden.json, null)
        compare(Gaggle.readLines({status: 400, json: {error: {message: "bad key"}}}).unsupported, false)
        compare(Gaggle.readLines({status: 0, json: null}).unsupported, false)
        compare(Gaggle.readLines({status: 500, json: null}).unsupported, false)
    }

    function test_a_sent_line_is_found_by_its_id_before_its_words() {
        const now = Date.now()
        const mina = Gaggle.normalizeItem(item({recent: [{id: 1, from_me: false, text: "one", at: now - 9000}]}))
        const mine = Gaggle.ownLine("hello", now, now, 77)
        compare([mine.id, mine.status, mine.fromMe], [77, "pending", true], "an optimistic line is pending and carries the send's id")
        compare(Gaggle.ownLine("hello", now).id, 0, "id 0 until matched")
        compare(Gaggle.ownLine("hello", now, 0, 0).id, 0)
        compare(Gaggle.ownLine("hello", now, 0, -5).id, 0)
        // The core's copy has other words (a time added, a link rewritten) but the same id: it is that send.
        const stored = Gaggle.normalizeItem(item({recent: [{id: 1, from_me: false, text: "one", at: now - 9000},
            {id: 77, from_me: true, text: "hello (edited by the core)", at: now - 60000, status: "sent"}]}))
        const done = Gaggle.applyOwnLines([stored], {"person:12": [mine]}, now + 100)
        compare(done.waiting, {}, "found by id, whatever the words and time")
        compare(done.items[0].recent.length, 2)
        compare(done.items[0].lines.map(l => l.status), ["", "sent"], "the core's copy, with its status")
        // Without the id the words and the time do it, as before.
        const loose = Gaggle.ownLine("hello", now, now)
        const copy = Gaggle.normalizeItem(item({recent: [{id: 78, from_me: true, text: "hello", at: now, status: "sent"}]}))
        compare(Gaggle.applyOwnLines([copy], {"person:12": [loose]}, now + 100).waiting, {})
        // A copy with another id is another message, even with the same words: the second send still waits.
        const twin = Gaggle.normalizeItem(item({recent: [{id: 76, from_me: true, text: "hello", at: now, status: "sent"}]}))
        const second = Gaggle.applyOwnLines([twin], {"person:12": [mine]}, now + 100)
        compare(Object.keys(second.waiting), ["person:12"])
        compare(second.items[0].recent.map(l => l.id), [76, 77], "both show")
        // The pending line is added to lines as well as to recent, and a later call starts without it.
        compare(second.items[0].lines.map(l => l.id), [76, 77])
        verify(second.items[0].lines[1].pending)
        const again = Gaggle.applyOwnLines(second.items, second.waiting, now + 200)
        compare(again.items[0].lines.map(l => l.id), [76, 77], "once, however often the list is read")
        // With more lines than the card shows, the id finds the copy beyond the last three.
        const many = Gaggle.normalizeItem(item({recent: thread(8).concat([{id: 77, from_me: true, text: "elsewhere", at: 9000, status: "delivered"}])}))
        compare(many.recent.map(l => l.id), [7, 8, 77])
        compare(Gaggle.applyOwnLines([many], {"person:12": [mine]}, now + 100).waiting, {})
    }

    // ---- What the bubbles of the thread show
    function test_a_played_time_is_written_for_the_day_the_message_was_sent() {
        const at = (y, mo, d, h, mi) => new Date(y, mo - 1, d, h || 0, mi || 0).getTime()
        const now = at(2026, 10, 21, 12, 0)
        const sent = at(2026, 10, 12, 18, 2)
        compare(Gaggle.absoluteLabel(at(2026, 10, 12, 18, 11), sent, now), "18:11", "the same day as sent: the clock")
        compare(Gaggle.absoluteLabel(at(2026, 10, 12, 23, 59), sent, now), "23:59")
        compare(Gaggle.absoluteLabel(at(2026, 10, 13, 0, 1), sent, now), "Tue 00:01", "the next day (not 24 hours: the calendar day)")
        compare(Gaggle.absoluteLabel(at(2026, 10, 18, 9, 41), sent, now), "Sun 09:41", "six days after")
        compare(Gaggle.absoluteLabel(at(2026, 10, 19, 9, 41), sent, now), "19 Oct 09:41", "a week after: the date")
        compare(Gaggle.absoluteLabel(at(2026, 10, 12, 18, 11), at(2026, 10, 12, 0, 0), at(2026, 10, 12, 19, 0)), "18:11")
        // The year shows when it is not the year of now, however the day compares with the sent day.
        compare(Gaggle.absoluteLabel(at(2025, 10, 12, 18, 9), at(2025, 10, 12, 8, 0), now), "18:09", "the clock stays a clock")
        compare(Gaggle.absoluteLabel(at(2025, 10, 20, 18, 9), at(2025, 10, 12, 8, 0), now), "20 Oct 2025 18:09")
        compare(Gaggle.absoluteLabel(at(2025, 10, 13, 18, 9), at(2025, 10, 12, 8, 0), now), "Mon 18:09", "a weekday has no year")
        // Across New Year the week rule holds.
        compare(Gaggle.absoluteLabel(at(2026, 1, 1, 0, 30), at(2025, 12, 31, 23, 50), at(2026, 1, 5)), "Thu 00:30")
        // No time, no label; a sent time that is not one, or a played time before the send, reads as a date.
        compare(Gaggle.absoluteLabel(0, sent, now), "")
        compare(Gaggle.absoluteLabel(NaN, sent, now), "")
        compare(Gaggle.absoluteLabel(at(2026, 10, 12, 18, 11), 0, now), "12 Oct 18:11")
        compare(Gaggle.absoluteLabel(at(2026, 10, 11, 18, 11), sent, now), "11 Oct 18:11")
        compare(Gaggle.absoluteLabel(at(2026, 10, 12, 18, 11), sent, 0).length > 0, true, "without a now it reads against today")
    }

    function test_the_status_of_a_line_of_mine_is_the_apps_ticks() {
        const at = (h, mi) => new Date(2026, 9, 21, h, mi).getTime()
        const mine = over => Object.assign({fromMe: true, kind: "text", status: "sent", atMs: at(9, 30), playedAtMs: 0}, over)
        compare(Gaggle.statusView(mine({status: "pending"})), {glyph: "clock", size: 13, tone: "subtle", text: "", word: "Sending", retry: false})
        compare(Gaggle.statusView(mine({status: "sent"})), {glyph: "check", size: 14, tone: "subtle", text: "", word: "Sent", retry: false})
        compare(Gaggle.statusView(mine({status: "delivered"})), {glyph: "check-check", size: 14, tone: "subtle", text: "", word: "Delivered", retry: false})
        compare(Gaggle.statusView(mine({status: "read"})), {glyph: "check-check", size: 14, tone: "accent", text: "", word: "Read", retry: false},
                "read is the double check in the accent; sent and delivered share one grey")
        // Played replaces the ticks: words, no glyph, with the time the app's way.
        const played = Gaggle.statusView(mine({status: "played", kind: "voice", playedAtMs: at(9, 41)}), at(12, 0))
        compare([played.glyph, played.text, played.tone, played.word], ["", "· Played 09:41", "accent", "Played at 09:41"])
        const later = Gaggle.statusView(mine({status: "played", kind: "voice", playedAtMs: at(9, 41) + 86400000 * 2}), at(12, 0))
        compare(later.text, "· Played Fri 09:41", "two days after the send")
        compare(Gaggle.statusView(mine({status: "played", kind: "voice"})).text, "· Played", "no time, no clock")
        // Failed: the alert, the word, and a Retry for words only.
        compare(Gaggle.statusView(mine({status: "failed"})), {glyph: "alert", size: 13, tone: "danger", text: "Failed", word: "Failed", retry: true})
        compare(Gaggle.statusView(mine({status: "failed", kind: "voice"})).retry, false, "only words can be sent again")
        compare(Gaggle.statusView(mine({status: "failed", kind: "image"})).retry, false)
        // Nothing for what is not mine, a system line, or a line that says nothing of itself (an old core): never the clock.
        const none = {glyph: "", size: 0, tone: "", text: "", word: "", retry: false}
        compare(Gaggle.statusView(mine({fromMe: false, status: "read"})), none)
        compare(Gaggle.statusView(mine({kind: "system"})), none)
        compare(Gaggle.statusView(mine({status: ""})), none)
        compare(Gaggle.statusView(mine({status: "bogus"})), none)
        compare(Gaggle.statusView(null), none)
        // Every drawing it asks for exists, and none is a name the kit lacks (which would draw the app-window glyph).
        for (const status of ["pending", "sent", "delivered", "read", "played", "failed"]) {
            const glyph = Gaggle.statusView(mine({status: status})).glyph
            if (glyph.length)
                verify(Gaggle.glyphSvg(glyph, "rgb(1,2,3)").length > 0, glyph)
        }
    }

    function test_the_glyphs_are_the_apps_own_paths() {
        const svg = name => Gaggle.glyphSvg(name, "rgb(232,164,119)", 0)
        verify(svg("check").indexOf('<path d="M5 12.5l4.5 4.5L19 7.5"/>') >= 0)
        verify(svg("check-check").indexOf('<path d="M2.5 12.5L7 17l9-9.5"/><path d="M12 15.5l1.5 1.5L22 8"/>') >= 0)
        verify(svg("clock").indexOf('<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>') >= 0)
        verify(svg("alert").indexOf('<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5v5"/><path d="M12 16.2v.1"/>') >= 0)
        verify(svg("retry").indexOf('<path d="M20 12a8 8 0 1 1-2.7-6"/><path d="M20 4.5v4h-4"/>') >= 0)
        verify(svg("arrow-down").indexOf('<path d="M12 5v14"/><path d="M6 13l6 6 6-6"/>') >= 0, "the jump pill's arrow is the app's ArrowDown")
        const check = svg("check")
        verify(check.indexOf('viewBox="0 0 24 24"') >= 0)
        verify(check.indexOf('stroke-width="1.8"') >= 0, "the app's stroke")
        verify(check.indexOf('stroke-linecap="round"') >= 0 && check.indexOf('stroke-linejoin="round"') >= 0)
        verify(check.indexOf('stroke="rgb(232,164,119)"') >= 0)
        verify(Gaggle.glyphSvg("check", "rgb(0,0,0)", 2.2).indexOf('stroke-width="2.2"') >= 0, "a width can be asked for")
        compare(Gaggle.glyphSvg("send", "rgb(0,0,0)"), "", "an unknown name draws nothing, never another glyph")
        compare(Gaggle.glyphSvg("", "rgb(0,0,0)"), "")
    }

    function test_rows_know_their_key_and_their_place_among_their_neighbours() {
        const at = (d, h, mi) => new Date(2026, 9, d, h, mi).getTime()
        const lines = Gaggle.normalizeItem(item({key: "chat:5", type: "group", person_id: undefined, chat_id: 5, recent: [
            {id: 1, from_me: false, sender: "Jonas", text: "a", at: at(19, 23, 50), kind: "text"},
            {id: 2, from_me: false, sender: "Jonas", text: "b", at: at(20, 0, 2), kind: "text"},
            {id: 3, from_me: false, sender: "Jonas", text: "c", at: at(20, 0, 4), kind: "text"},
            {id: 4, from_me: true, text: "d", at: at(20, 0, 5), kind: "text", status: "read"},
            {id: 5, from_me: false, sender: "Priya", text: "e", at: at(20, 0, 6), kind: "text"},
            {id: 6, from_me: false, sender: "Priya", text: "f", at: at(20, 0, 20), kind: "text"}]})).lines
        const rows = Gaggle.threadRows(lines)
        compare(rows.map(r => r.rid), ["id:1", "id:2", "id:3", "id:4", "id:5", "id:6"])
        compare(rows.map(r => r.dayStart), [true, true, false, false, false, false], "a pill opens each day, the first line loaded too")
        compare(rows.map(r => r.oldest), [true, false, false, false, false, false])
        compare(rows.map(r => r.runFirst), [true, true, false, true, true, true], "across midnight, a side, a sender, five minutes")
        compare(rows.map(r => r.runLast), [true, false, true, true, true, true])
        compare(rows[3].status, "read")
        compare(rows[0].status, "", "no status on theirs")
        compare(rows[0].sender, "Jonas")
        compare(rows[0].lineId, 1)
        compare(Gaggle.threadRows([]), [])
    }
    function test_the_lines_of_a_notification_have_no_time_no_day_no_tick() {
        const rows = Gaggle.threadRows([{fromMe: false, sender: "", text: "one"}, {fromMe: false, sender: "", text: "two"}])
        compare(rows.map(r => [r.atMs, r.dayStart, r.runFirst, r.runLast, r.status, r.kind, r.lineId]),
                [[0, false, true, true, "", "text", 0], [0, false, true, true, "", "text", 0]])
        compare(rows.map(r => r.rid), ["t:0:o:one#0", "t:0:o:two#0"])
    }
    function test_a_line_is_known_by_its_id_else_by_its_time_side_and_words_with_a_count() {
        const lines = [{id: 7, fromMe: true, text: "x", atMs: 1000}, {id: 0, fromMe: true, text: "ok", atMs: 2000},
                       {id: 0, fromMe: true, text: "ok", atMs: 2000}, {id: 0, fromMe: false, text: "ok", atMs: 2000},
                       {id: 0, fromMe: true, text: "see you\nat  6", atMs: 3000}]
        compare(Gaggle.lineKeys(lines), ["id:7", "t:2000:m:ok#0", "t:2000:m:ok#1", "t:2000:o:ok#0", "t:3000:m:see you at 6#0"])
        compare(Gaggle.lineKeys([]), [])
    }

    function test_what_the_list_brings_stands_for_its_span_and_older_lines_stay() {
        const line = (id, at, over) => Object.assign({id: id, fromMe: false, sender: "", text: "m" + id, atMs: at, kind: "text", status: ""}, over || {})
        const held = [line(1, 1000), line(2, 2000), line(3, 3000, {fromMe: true, status: "delivered"}), line(4, 4000), line(5, 5000)]
        // The window (the newest lines) starts at id 3: 3 is read now, 4 is gone (deleted), 6 is new; 1 and 2 stay.
        const next = Gaggle.absorbLines(held, [line(3, 3000, {fromMe: true, status: "read"}), line(5, 5000), line(6, 6000)])
        compare(next.map(l => l.id), [1, 2, 3, 5, 6])
        compare(next[2].status, "read", "the window's copy")
        compare(Gaggle.absorbLines(held, []).map(l => l.id), [1, 2, 3, 4, 5], "no window, nothing is dropped")
        compare(Gaggle.absorbLines([], [line(9, 9000)]).map(l => l.id), [9])
        compare(Gaggle.absorbLines(null, null), [])
        compare(held.length, 5, "the input is not changed")
        // My waiting lines are not the core's: they are left out of what is held.
        const waiting = Gaggle.ownLine("hi", 7000)
        compare(Gaggle.storedLines([line(1, 1000), waiting, Object.assign({}, line(2, 2000), {pending: true})]).map(l => l.id), [1])
        compare(Gaggle.storedLines(null), [])
    }
    function test_the_newest_failed_line_of_words_is_what_retry_sends() {
        const line = (id, status, kind) => ({id: id, fromMe: true, status: status, kind: kind || "text", text: "m" + id})
        compare(Gaggle.newestFailed([line(1, "failed"), line(2, "sent"), line(3, "failed"), line(4, "read")]).id, 3)
        compare(Gaggle.newestFailed([line(1, "failed"), line(2, "failed", "voice")]).id, 1, "a voice note cannot be sent again as words")
        compare(Gaggle.newestFailed([{id: 5, fromMe: false, status: "failed", kind: "text"}]), null, "only mine")
        compare(Gaggle.newestFailed([line(1, "sent")]), null)
        compare(Gaggle.newestFailed([]), null)
        compare(Gaggle.newestFailed(null), null)
        compare(Gaggle.newestFailed([{id: 1, fromMe: true, status: "failed", text: "no kind"}]).id, 1, "no kind is text")
    }
    function test_a_conversation_whose_newest_line_of_mine_failed_shows_the_alert() {
        const line = (id, fromMe, status, kind) => ({id: id, fromMe: fromMe, status: status, kind: kind || "text"})
        compare(Gaggle.ownFailed([line(1, true, "sent"), line(2, true, "failed")]), true)
        compare(Gaggle.ownFailed([line(1, true, "failed"), line(2, true, "sent")]), false, "a later send that went well settles it")
        compare(Gaggle.ownFailed([line(1, true, "failed"), line(2, false, "")]), true, "their later line does not")
        compare(Gaggle.ownFailed([line(1, true, "failed", "voice")]), true, "a voice note too: the alert only says it did not go")
        compare(Gaggle.ownFailed([line(1, false, "")]), false)
        compare(Gaggle.ownFailed([]), false)
        compare(Gaggle.ownFailed(null), false)
    }
    function test_how_much_a_thread_keeps() {
        compare([Gaggle.THREAD_CAP, Gaggle.THREADS_KEPT, Gaggle.PAGE], [300, 5, 30])
    }
}
