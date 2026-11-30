import QtQuick
import QtTest
import "../../home/.local/lib/goose-notify/Focus.js" as Focus
import "../../home/.config/quickshell/Minimized.js" as Minimized

// Which window a notification click brings forward (Focus.js): the desktop entry and the app name as
// they are compared, the match order, the most recently focused window, a minimized window that is
// restored instead of focused, and the Lua the dock also sends. (The server, the cards and the focus
// hook run in tests/test_notify.py.)
TestCase {
    name: "NotifyFocus"

    // A window as Quickshell has it: the compositor's app id, and the details as last fetched.
    function win(address, appId, over) {
        return Object.assign({address: address, wayland: appId === null ? null : {appId: appId}, workspace: {id: 2, name: "2"},
                              activated: false, lastIpcObject: {class: appId || "", initialClass: appId || "", mapped: true,
                                                                  hidden: false, focusHistoryID: 5}}, over || {});
    }
    function ipc(over) { return Object.assign({class: "", initialClass: "", mapped: true, hidden: false, focusHistoryID: 5}, over); }

    function test_ids_compare_trimmed_lower_case_without_dot_desktop() {
        compare(Focus.normalize(" Gaggle.DESKTOP "), "gaggle");
        compare(Focus.normalize("org.mozilla.firefox.desktop"), "org.mozilla.firefox");
        compare(Focus.normalize(".desktop"), ".desktop", "nothing left of it is not an id; it stays as it is");
        compare(Focus.normalize(undefined), "");
        compare(Focus.normalize(5), "");
        compare(Focus.target("Gaggle.desktop", " Gaggle ").entry, "gaggle");
        compare(Focus.target("", "Gaggle").name, "gaggle");
    }

    function test_a_window_matches_by_the_desktop_entry_against_its_app_id_or_class() {
        const t = Focus.target("gaggle", "Gaggle");
        verify(Focus.pick([win("0xa", "gaggle")], t) !== null);
        verify(Focus.pick([win("0xa", "Gaggle")], t) !== null, "case does not matter");
        verify(Focus.pick([win("0xa", "gaggle.desktop")], t) !== null, "a .desktop suffix is dropped");
        verify(Focus.pick([win("0xa", null, {lastIpcObject: ipc({class: "gaggle"})})], t) !== null, "the class when there is no handle");
        verify(Focus.pick([win("0xa", "other", {lastIpcObject: ipc({class: "other", initialClass: "gaggle"})})], t) !== null,
               "the class the window started with");
        compare(Focus.pick([win("0xa", "gaggle-helper"), win("0xb", "foot"), win("0xc", "")], t), null, "no loose match");
        compare(Focus.pick([win("0xa", "gaggle2")], Focus.target("gaggle", "")), null);
    }

    function test_the_app_name_is_the_fallback_and_only_on_an_exact_match() {
        const t = Focus.target("", "Thunder Bird");
        compare(Focus.pick([win("0xa", "thunder bird")], t).address, "0xa", "exact, ignoring case");
        compare(Focus.pick([win("0xa", "thunderbird")], t), null);
        compare(Focus.pick([win("0xa", "thunder bird extra")], t), null);
        // A window that matches the desktop entry wins over one that matches only by name.
        const both = Focus.target("gaggle", "Notes");
        compare(Focus.pick([win("0xa", "notes"), win("0xb", "gaggle")], both).address, "0xb");
        compare(Focus.pick([win("0xa", "notes")], both).address, "0xa", "the name when no window has the entry");
        compare(Focus.pick([win("0xa", "gaggle")], Focus.target("", "")), null, "a notification that names nothing finds nothing");
        compare(Focus.pick(undefined, both), null);
        compare(Focus.pick([win("0xa", "gaggle")], null), null);
    }

    // A Messenger pop-out: same app id, mapped with the marker title (Messenger's popout.rs), friendly title later.
    function popout(address, key, over) {
        return win(address, "gaggle", Object.assign({lastIpcObject: ipc({class: "gaggle", initialClass: "gaggle",
                                                                        initialTitle: "gaggle-popout:" + key, title: "Chiara \u2014 Gaggle"})}, over || {}));
    }

    function test_a_conversation_key_comes_from_the_notification_only() {
        compare(Focus.conversationKey("gaggle:person:12"), "person:12");
        compare(Focus.conversationKey("gaggle:chat:7"), "chat:7");
        for (const bad of ["person:12", "gaggle:person:012", "gaggle:person:", "gaggle:other:1", "gaggle:person:1 ", "", null, undefined, 5])
            compare(Focus.conversationKey(bad), "", String(bad));
    }

    function test_a_click_prefers_its_conversations_own_pop_out() {
        const t = Focus.target("gaggle", "Gaggle");
        const main = win("0xa", "gaggle");
        const a = popout("0xb", "person:12");
        const b = popout("0xc", "person:13");   // the same display name, another person
        const g = popout("0xd", "chat:7");
        compare(Focus.pick([main, a, b, g], t, "person:13").address, "0xc", "exact, not by name");
        compare(Focus.pick([main, a, b, g], t, "chat:7").address, "0xd");
        compare(Focus.pick([a, b, main], t, "person:12").address, "0xb", "whatever the listing order");
        compare(Focus.popoutKey(a), "person:12");
        compare(Focus.popoutKey(main), "");
        compare(Focus.popoutKey(win("0xe", "gaggle", {lastIpcObject: ipc({initialTitle: "gaggle-popout:person:012"})})), "");
        compare(Focus.popoutKey(win("0xe", "gaggle", {lastIpcObject: ipc({initialTitle: "Chiara \u2014 Gaggle"})})), "", "a friendly title is no marker");
    }

    function test_without_its_pop_out_a_click_behaves_as_before() {
        const t = Focus.target("gaggle", "Gaggle");
        const main = win("0xa", "gaggle");
        const a = popout("0xb", "person:12");
        compare(Focus.pick([main, a], t, "person:99").address, "0xa", "another conversation's pop-out is not the answer");
        compare(Focus.pick([main, a], t, "").address, "0xa");
        compare(Focus.pick([main, a], t).address, "0xa");
        compare(Focus.pick([a, main], t).address, "0xa", "a pop-out listed first is still not the main window");
        compare(Focus.pick([a], t, "person:99"), null, "main in the tray: wait for it, do not take a pop-out");
        const gone = popout("0xb", "person:12", {lastIpcObject: ipc({class: "gaggle", initialTitle: "gaggle-popout:person:12", hidden: true})});
        compare(Focus.pick([main, gone], t, "person:12").address, "0xa", "a pop-out that is on its way out is skipped");
    }

    function test_a_minimized_pop_out_is_restored() {
        const t = Focus.target("gaggle", "Gaggle");
        const away = popout("0xb", "person:12", {workspace: {id: -98, name: "special:goose-minimized"}});
        const picked = Focus.pick([win("0xa", "gaggle"), away], t, "person:12");
        compare(picked.address, "0xb");
        compare(Focus.action(picked), "restore");
    }

    function test_the_first_listed_match_wins_not_the_most_recently_focused() {
        const t = Focus.target("gaggle", "Gaggle");
        const main = win("0xa", "gaggle", {lastIpcObject: ipc({class: "gaggle", focusHistoryID: 4})});
        const player = win("0xb", "gaggle", {activated: true, lastIpcObject: ipc({class: "gaggle", focusHistoryID: 0})});
        compare(Focus.pick([main, player], t).address, "0xa", "the main window, not the player that has the focus");
        compare(Focus.pick([player, main], t).address, "0xb", "equals are the first listed");
        const away = win("0xc", "gaggle", {workspace: {id: -98, name: "special:goose-minimized"}});
        const picked = Focus.pick([away, player], t);
        compare(picked.address, "0xc", "a minimized main window beats a focused player");
        compare(Focus.action(picked), "restore");
        const named = win("0xd", "gaggle-x", {});
        compare(Focus.pick([win("0xe", "Gaggle", {}), named, main], Focus.target("gaggle", "Gaggle")).address, "0xe");
    }

    function test_a_window_that_is_not_there_is_not_picked() {
        const t = Focus.target("gaggle", "Gaggle");
        compare(Focus.pick([win("0xa", "gaggle", {lastIpcObject: ipc({class: "gaggle", mapped: false})})], t), null);
        compare(Focus.pick([win("0xa", "gaggle", {lastIpcObject: ipc({class: "gaggle", hidden: true})})], t), null);
        compare(Focus.pick([null, undefined, win("0xb", "gaggle")], t).address, "0xb");
        // Details that have not arrived yet: the window is there, its handle names it.
        compare(Focus.pick([win("0xa", "gaggle", {lastIpcObject: null})], t).address, "0xa");
    }

    function test_a_minimized_window_is_restored_not_focused() {
        const away = win("0xa", "gaggle", {workspace: {id: -98, name: "special:goose-minimized"}});
        compare(Focus.action(away), "restore");
        compare(Focus.action(win("0xa", "gaggle")), "focus");
        compare(Focus.action(win("0xa", "gaggle", {workspace: {id: -97, name: "special:scratch"}})), "focus");
        compare(Focus.action(null), "focus");
        const t = Focus.target("gaggle", "Gaggle");
        compare(Focus.pick([away], t), away, "a minimized window is still the app's window");
    }

    function test_the_restore_call_is_the_one_the_dock_sends() {
        for (const address of ["5566e29ecc10", "0x5566E29ECC10", " 0xAB "])
            compare(Focus.restoreCall(address), Minimized.luaCall("restore", address), address);
        compare(Focus.restoreCall(""), "");
        compare(Focus.restoreCall("0x5566; os.exit()"), "", "an address is hex and nothing else");
        compare(Focus.restoreCall(undefined), "");
        verify(Focus.restoreCall("0x5566e29ecc10").indexOf('m.dsp("restore", "0x5566e29ecc10")') > 0);
    }

    function test_the_focus_dispatch_names_the_window_by_address() {
        compare(Focus.focusCall("5566E29ECC10", true), 'hl.dsp.focus({window="address:0x5566e29ecc10"})');
        compare(Focus.focusCall("0x5566e29ecc10", false), "focuswindow address:0x5566e29ecc10");
        compare(Focus.focusCall("nope", true), "");
        compare(Focus.focusCall("", false), "");
    }

    function test_the_wait_for_a_window_is_a_few_seconds() {
        verify(Focus.WATCH_MS >= 3000 && Focus.WATCH_MS <= 10000);
        verify(Focus.WATCH_STEP_MS > 0 && Focus.WATCH_STEP_MS <= 500);
    }
}
