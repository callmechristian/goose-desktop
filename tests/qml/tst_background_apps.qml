import QtQuick
import QtTest
import "../../home/.config/quickshell/BackgroundApps.js" as Apps

// The background apps slot's logic (BackgroundApps.js): what the helper's lines become, the slot's
// icon cluster, which tray item belongs to which app, the tray menu's own Quit, a quit that was
// sent (Quitting, then Still running and Force quit), what a row shows in each state (a Steam that runs
// games asks first, a service says Stop, a row whose app left says Closed) and how the popover's list
// follows a new snapshot. The QML around it (the model, the slot, the popover) needs
// Quickshell, which qmltestrunner cannot load, so everything it decides lives in the .js file.
TestCase {
    name: "BackgroundApps"

    function steam(over) {
        return Object.assign({key: "scope:steam", name: "Steam", icon: "steam", desktop: "steam.desktop", kind: "app",
                              unit: "app-Hyprland-desktop\\x2dcommands-13863e01.scope", procs: 17, mem: 1073741824,
                              since: 1759700000, subtitle: "No window · 1.0 GB", quit: "steam", open: "desktop",
                              tray_hint: ["steam", "Steam"]}, over || {});
    }
    function docker(over) {
        return Object.assign({key: "unit:docker.service", name: "Docker Engine", icon: "container", desktop: "",
                              kind: "service", unit: "docker.service", procs: 5, mem: 136314880, since: 1759700100,
                              subtitle: "2 containers running · 130 MB", quit: "unit", open: null, tray_hint: []}, over || {});
    }
    function app(over) { return Apps.sanitizeApp(steam(over)); }
    function playing(games) {
        return Apps.sanitizeApp(steam({games: games, subtitle: "Running " + games.join(" and ") + " · 1.0 GB"}));
    }
    function named(name) { return Apps.sanitizeApp(steam({key: "k:" + name, name: name, tray_hint: [name.toLowerCase()]})); }
    function many(n) {
        var out = [];
        for (var i = 0; i < n; ++i)
            out.push(named("App" + i));
        return out;
    }
    function names(list) { return list.map(function (a) { return a.name; }); }

    // ---- What the helper sends

    function test_a_snapshot_becomes_plain_bounded_apps() {
        var snap = Apps.sanitizeSnapshot({type: "apps", seq: 4, apps: [steam(), docker()]});
        compare(snap.seq, 4);
        compare(names(snap.apps), ["Steam", "Docker Engine"]);
        var s = snap.apps[0];
        compare([s.key, s.icon, s.desktop, s.kind, s.quit, s.open, s.procs], ["scope:steam", "steam", "steam.desktop", "app", "steam", "desktop", 17]);
        compare(s.trayHint, ["steam", "Steam"]);
        var d = snap.apps[1];
        compare([d.kind, d.quit, d.open, d.desktop, d.trayHint], ["service", "unit", "", "", []], "a service has no Open");
    }
    function test_text_is_cleaned_and_fields_are_bounded() {
        var a = Apps.sanitizeApp(steam({name: "St‮e\u0007am‏", subtitle: "x".repeat(400), icon: "i".repeat(200),
                                        desktop: "../evil.desktop", kind: "bogus", quit: "rm -rf", open: "desktop",
                                        procs: -3, mem: "abc", tray_hint: ["ok", "", 7, "y".repeat(300)]}));
        compare(a.name, "Steam", "bidi and control characters are removed");
        compare(a.subtitle.length, 160);
        compare(a.icon.length, 80);
        compare(a.desktop, "", "only a plain desktop id is kept");
        compare(a.open, "", "no desktop id: nothing to open by");
        compare(a.kind, "app");
        compare(a.quit, "terminate", "an unknown quit way is the plain one");
        compare([a.procs, a.mem], [0, 0]);
        compare(a.trayHint.length, 2, "empty and non-text hints are dropped");
        compare(a.trayHint[1].length, 80);
    }
    function test_the_games_steam_runs_are_cleaned_and_bounded() {
        compare(app().games, [], "an app without games has an empty list");
        compare(playing(["Warframe", "Hades"]).games, ["Warframe", "Hades"]);
        var a = Apps.sanitizeApp(steam({games: ["Ward\u0007en‮", "", 7, null, "g".repeat(300)]}));
        compare(a.games.length, 2, "empty and non-text names drop out");
        compare(a.games[0], "Warden", "control and bidi characters are removed");
        compare(a.games[1].length, 80);
        compare(Apps.sanitizeApp(steam({games: "Warframe"})).games, [], "not a list: none");
        var many = [];
        for (var i = 0; i < 40; ++i)
            many.push("Game " + i);
        compare(Apps.sanitizeApp(steam({games: many})).games.length, 12);
    }
    function test_a_row_without_a_key_or_a_name_is_handled() {
        compare(Apps.sanitizeApp({name: "No key"}), null);
        compare(Apps.sanitizeApp(null), null);
        compare(Apps.sanitizeApp([]), null);
        compare(Apps.sanitizeApp({key: "scope:x"}).name, "scope:x", "the key stands in for a missing name");
        compare(Apps.sanitizeApp({key: "constructor", name: "x"}), null, "a key an object already has would read as a request");
        compare(Apps.sanitizeApp({key: "__proto__", name: "x"}), null);
        compare(Apps.sanitizeApp({key: "toString", name: "x"}), null);
    }
    function test_other_lines_are_not_snapshots() {
        compare(Apps.sanitizeSnapshot({type: "hello", version: 1}), null);
        compare(Apps.sanitizeSnapshot({type: "apps", apps: "no"}), null);
        compare(Apps.sanitizeSnapshot(null), null);
        compare(Apps.sanitizeSnapshot({type: "apps", apps: [steam(), steam(), {x: 1}, null]}).apps.length, 1, "duplicates and junk drop out");
    }
    function test_a_snapshot_is_capped() {
        var raw = [];
        for (var i = 0; i < 60; ++i)
            raw.push(steam({key: "k" + i}));
        compare(Apps.sanitizeSnapshot({type: "apps", apps: raw}).apps.length, Apps.MAX_APPS);
    }
    function test_a_result_is_read() {
        compare(Apps.sanitizeResult({type: "result", op: "quit", key: "k", ok: false, error: "It's part of the desktop", code: "protected"}),
                {op: "quit", key: "k", ok: false, error: "It's part of the desktop", code: "protected"});
        compare(Apps.sanitizeResult({type: "result", op: "force", key: "k", ok: true}), {op: "force", key: "k", ok: true, error: "", code: ""});
        compare(Apps.sanitizeResult({type: "result", op: "quit", key: "k", ok: false, error: "It already closed", code: "gone"}).code, "gone");
        compare(Apps.sanitizeResult({type: "result", op: "refresh", key: "k"}), null);
        compare(Apps.sanitizeResult({type: "result", op: "quit"}), null);
        compare(Apps.sanitizeResult({type: "apps"}), null);
    }

    // ---- Order and change

    function test_apps_keep_the_place_they_first_showed() {
        var a = named("A"), b = named("B"), c = named("C");
        compare(names(Apps.orderApps([], [b, a])), ["B", "A"], "the first snapshot is as it came");
        compare(names(Apps.orderApps(["k:B", "k:A"], [a, b, c])), ["B", "A", "C"], "the new one joins the end");
        compare(names(Apps.orderApps(["k:B", "k:A", "k:C"], [c, a])), ["A", "C"], "a gone one leaves a gap nowhere");
        compare(names(Apps.orderApps(["k:A"], [c, b, a])), ["A", "C", "B"], "new ones keep the helper's order");
    }
    function test_an_unchanged_list_compares_equal() {
        verify(Apps.sameApps([named("A")], [named("A")]));
        verify(!Apps.sameApps([named("A")], [named("B")]));
        verify(!Apps.sameApps([named("A")], []));
    }

    // ---- The slot

    function test_the_cluster_shows_up_to_three_icons() {
        compare(Apps.cluster([]), {icons: [], more: 0});
        compare(names(Apps.cluster(many(1)).icons), ["App0"]);
        compare(Apps.cluster(many(1)).more, 0);
        compare(names(Apps.cluster(many(2)).icons), ["App0", "App1"]);
        compare(names(Apps.cluster(many(3)).icons), ["App0", "App1", "App2"]);
        compare(Apps.cluster(many(3)).more, 0);
    }
    function test_four_apps_or_more_show_two_icons_and_the_rest_as_a_count() {
        var four = Apps.cluster(many(4));
        compare(names(four.icons), ["App0", "App1"]);
        compare(four.more, 2);
        var five = Apps.cluster(many(5));
        compare(names(five.icons), ["App0", "App1"]);
        compare(five.more, 3);
        compare(Apps.cluster(many(24)).more, 22);
    }
    function test_the_tooltip_names_what_runs() {
        compare(Apps.slotHint([app(), Apps.sanitizeApp(docker())]), "Running in the background · Steam, Docker Engine");
        compare(Apps.slotHint([app()]), "Running in the background · Steam");
        compare(Apps.slotHint(many(6)), "Running in the background · App0, App1, App2, App3 and 2 more");
        compare(Apps.slotHint([]), "Running in the background");
    }
    function test_the_icon_looks_the_app_up_by_its_desktop_id() {
        compare(Apps.appId(app()), "steam");
        compare(Apps.appId(Apps.sanitizeApp(docker())), "");
    }

    // ---- Tray items

    function test_names_compare_as_lowercase_letters_and_digits() {
        compare(Apps.normalize("Steam"), "steam");
        compare(Apps.normalize("nm-applet"), "nmapplet");
        compare(Apps.normalize("  Docker_Engine (rootless) "), "dockerenginerootless");
        compare(Apps.normalize(null), "");
        compare(Apps.normalize(undefined), "");
        compare(Apps.normalize(42), "42");
        compare(Apps.forms("discord1"), ["discord1", "discord"], "a trailing number is not part of the name");
        compare(Apps.forms("7zip"), ["7zip"]);
        compare(Apps.forms("2048"), ["2048"], "a name that is only digits stays");
        compare(Apps.forms("--"), []);
    }
    function test_an_icon_name_comes_out_of_its_url() {
        compare(Apps.iconName("image://icon/steam_tray_mono"), "steam_tray_mono");
        compare(Apps.iconName("image://icon/steam?path=/home/u/.local/share/icons"), "steam");
        compare(Apps.iconName("/usr/share/pixmaps/steam.png"), "steam");
        compare(Apps.iconName("plain-name"), "plain-name");
        compare(Apps.iconName(undefined), "");
    }
    function test_a_tray_item_matches_by_id_title_or_icon() {
        var a = app();
        verify(Apps.matchesTray(a, {id: "steam", title: "", icon: ""}), "by id");
        verify(Apps.matchesTray(a, {id: "chrome_status_icon_1", title: "Steam", icon: ""}), "by title");
        verify(Apps.matchesTray(a, {id: "x", title: "", icon: "image://icon/steam"}), "by icon name");
        verify(Apps.matchesTray(a, {id: "x", title: "", icon: "image://icon/steam_tray_mono?path=/x"}), "by an icon name that starts with it");
        verify(Apps.matchesTray(a, {id: "STEAM", title: "", icon: ""}), "case does not matter");
        verify(Apps.matchesTray(app({tray_hint: ["discord"]}), {id: "discord1", title: "", icon: ""}), "a trailing number is ignored");
        verify(!Apps.matchesTray(a, {id: "nm-applet", title: "Network", icon: "image://icon/nm-signal-100"}), "another app's item");
        verify(!Apps.matchesTray(a, {id: "steamer", title: "Steamer", icon: ""}), "a longer name is not the same name");
        verify(!Apps.matchesTray(app({tray_hint: []}), {id: "steam", title: "Steam", icon: "steam"}), "no hints, no match");
        verify(!Apps.matchesTray(app({tray_hint: ["a"]}), {id: "a", title: "", icon: ""}), "a one-letter hint is too loose");
        verify(!Apps.matchesTray(app({tray_hint: ["zen"]}), {id: "x", title: "", icon: "image://icon/zenity"}), "a short hint never prefixes an icon");
        verify(!Apps.matchesTray(a, null));
        verify(!Apps.matchesTray(a, {}));
    }
    function test_each_tray_item_serves_one_app_and_unmatched_ones_serve_none() {
        var items = [{id: "nm-applet", title: "Network", icon: "nm-signal"}, {id: "steam", title: "Steam", icon: "steam"},
                     {id: "steam", title: "Steam (second)", icon: ""}, {id: "bitwarden", title: "Bitwarden", icon: ""}];
        var apps = [app(), Apps.sanitizeApp(docker()), app({key: "scope:steam2"})];
        var out = Apps.assignTray(apps, items);
        compare(out["scope:steam"], 1);
        compare(out["scope:steam2"], 2, "a second app of that name takes the other item, not the same one");
        verify(out["unit:docker.service"] === undefined, "an app without hints has no tray item");
        compare(Object.keys(out).length, 2);
        compare(Object.keys(Apps.assignTray(apps, [])).length, 0);
        compare(Object.keys(Apps.assignTray([], items)).length, 0, "an item with no listed app is never shown");
    }

    // ---- The tray menu

    function entry(text, over) {
        return Object.assign({text: text, enabled: true, isSeparator: false, hasChildren: false, buttonType: 0, checkState: 0}, over || {});
    }
    function test_the_trays_own_quit_entry_is_found() {
        var quit = entry("Exit Steam");
        compare(Apps.quitEntry([entry("Store"), entry("Library"), quit, entry("Settings")]), quit);
        compare(Apps.quitEntry([entry("Quit Discord")]).text, "Quit Discord");
        compare(Apps.quitEntry([entry("_Quit")]).text, "_Quit", "a mnemonic marker does not hide it");
        compare(Apps.quitEntry([entry("&Exit")]).text, "&Exit");
        compare(Apps.quitEntry([entry("quit")]).text, "quit", "case does not matter");
        compare(Apps.quitEntry([entry("Quit")]).text, "Quit");
    }
    function test_only_a_real_quit_entry_counts() {
        compare(Apps.quitEntry([]), null);
        compare(Apps.quitEntry([entry("Quitter")]), null, "the word has to end");
        compare(Apps.quitEntry([entry("Exiting soon")]), null);
        compare(Apps.quitEntry([entry("Don't quit")]), null, "it has to start with the word");
        compare(Apps.quitEntry([entry("Exit Steam", {enabled: false})]), null, "a disabled entry cannot be used");
        compare(Apps.quitEntry([entry("Exit", {isSeparator: true})]), null);
        compare(Apps.quitEntry([entry("Exit options", {hasChildren: true})]), null, "a submenu is not a way out");
        compare(Apps.quitEntry([null, undefined, entry("Open")]), null);
        compare(Apps.quitEntry([entry("Exit Steam", {enabled: false}), entry("Quit anyway")]).text, "Quit anyway", "the next one is tried");
    }
    function test_the_more_menu_lists_the_rest_of_the_tray_menu() {
        var quit = entry("Exit Steam");
        var items = Apps.menuItems([entry("Store"), entry("Library"), entry("", {isSeparator: true}), entry("Settings", {enabled: false}),
                                    entry("", {isSeparator: true}), quit], quit);
        compare(items.map(function (i) { return i.separator ? "-" : i.text; }), ["Store", "Library", "-", "Settings"],
                "the quit entry is the Quit button's, and a separator never ends the list");
        compare(items[3].enabled, false, "a disabled entry stays, disabled");
        verify(items[0].entry !== undefined, "each item keeps its entry to trigger");
    }
    function test_separators_sit_only_between_entries() {
        var sep = entry("", {isSeparator: true});
        var items = Apps.menuItems([sep, entry("A"), sep, sep, entry("B"), sep], null);
        compare(items.map(function (i) { return i.separator ? "-" : i.text; }), ["A", "-", "B"]);
        compare(Apps.menuItems([], null), []);
        compare(Apps.menuItems([sep, sep], null), []);
    }
    function test_submenus_and_nameless_entries_are_left_out() {
        var items = Apps.menuItems([entry("Friends", {hasChildren: true}), entry(""), entry("   "), null, entry("Settings")], null);
        compare(items.map(function (i) { return i.text; }), ["Settings"]);
    }
    function test_checkable_entries_show_their_state() {
        var items = Apps.menuItems([entry("Online", {buttonType: 2, checkState: 2}), entry("Away", {buttonType: 2, checkState: 0}),
                                    entry("Notifications", {buttonType: 1, checkState: 2}), entry("Plain")], null);
        compare(items.map(function (i) { return [i.checkable, i.checked]; }), [[true, true], [true, false], [true, true], [false, false]]);
    }
    function test_a_long_tray_menu_is_capped() {
        var list = [];
        for (var i = 0; i < 80; ++i)
            list.push(entry("Entry " + i));
        compare(Apps.menuItems(list, null).length, Apps.MAX_MENU_ENTRIES);
    }

    // ---- Requests

    function test_a_request_is_remembered_until_the_app_is_gone() {
        var requests = Apps.begin({}, "scope:steam", "quit", "helper", 1000);
        compare(requests["scope:steam"], {op: "quit", via: "helper", at: 1000});
        var more = Apps.begin(requests, "unit:docker.service", "quit", "helper", 1500);
        compare(Object.keys(more).length, 2);
        compare(Object.keys(requests).length, 1, "the earlier map is not changed");
        var apps = [app()];
        verify(Apps.keep(requests, apps) === requests, "nothing dropped: the very same map");
        var left = Apps.keep(more, apps);
        compare(Object.keys(left), ["scope:steam"], "the docker request goes with the docker row");
        compare(Object.keys(Apps.keep(more, [])).length, 0);
        verify(Apps.without(requests, "other") === requests);
        compare(Object.keys(Apps.without(requests, "scope:steam")).length, 0);
    }
    function test_a_quit_is_stuck_after_ten_seconds() {
        var requests = Apps.begin({}, "k", "quit", "helper", 5000);
        compare(Apps.stuckKeys(requests, 5000), {});
        compare(Apps.stuckKeys(requests, 14999), {}, "9.999 s is not yet");
        compare(Apps.stuckKeys(requests, 15000), {k: true});
        compare(Apps.stuckKeys(requests, 99999), {k: true});
        var again = Apps.begin(requests, "k", "force", "helper", 20000);
        compare(Apps.stuckKeys(again, 21000), {}, "a new request starts the wait again");
        compare(Apps.STUCK_MS, 10000);
    }
    function test_a_refusal_is_worded() {
        compare(Apps.failure({op: "quit", error: "It's part of the desktop"}, app()), "Couldn't quit Steam. It's part of the desktop.");
        compare(Apps.failure({op: "quit", error: "Steam is busy."}, app()), "Couldn't quit Steam. Steam is busy.", "no second full stop");
        compare(Apps.failure({op: "quit", error: ""}, app()), "Couldn't quit Steam.");
        compare(Apps.failure({op: "force", error: ""}, app()), "Couldn't force quit Steam.");
    }
    function test_a_service_is_stopped_where_an_app_is_quit() {
        var d = Apps.sanitizeApp(docker());
        compare(Apps.failure({op: "quit", error: ""}, d), "Couldn't stop Docker Engine.");
        compare(Apps.failure({op: "force", error: "The system refused"}, d), "Couldn't force stop Docker Engine. The system refused.");
        compare(Apps.verbs(d), {quit: "Stop", force: "Force stop", quitting: "Stopping…", forcing: "Force stopping…"});
        compare(Apps.verbs(app()), {quit: "Quit", force: "Force quit", quitting: "Quitting…", forcing: "Force quitting…"});
    }

    // ---- What a row asks and shows

    function test_a_service_with_containers_asks_before_it_stops() {
        var d = Apps.sanitizeApp(docker());
        compare(Apps.containers(d), 2);
        compare(Apps.question(d, "quit"), {text: "Stop Docker Engine? 2 running containers will stop.", accept: "Stop"});
        var one = Apps.sanitizeApp(docker({subtitle: "1 container running · 90 MB"}));
        compare(Apps.question(one, "quit").text, "Stop Docker Engine? 1 running container will stop.");
        var counted = Apps.sanitizeApp(docker({containers: 3, subtitle: "Running · 130 MB"}));
        compare(Apps.question(counted, "quit").text, "Stop Docker Engine? 3 running containers will stop.", "the helper's count wins");
        var idle = Apps.sanitizeApp(docker({subtitle: "No containers · 120 MB"}));
        compare(Apps.containers(idle), 0);
        compare(Apps.question(idle, "quit"), null, "no containers, no question");
        compare(Apps.question(app(), "quit"), null, "an ordinary app quits at once");
    }
    function test_a_force_quit_always_asks() {
        compare(Apps.question(app(), "force"), {text: "Force quit Steam? Anything unsaved is lost.", accept: "Force quit"});
        compare(Apps.question(Apps.sanitizeApp(docker()), "force"), {text: "Force stop Docker Engine? Anything unsaved is lost.", accept: "Force stop"});
    }
    function test_a_steam_that_runs_games_asks_before_it_quits() {
        compare(Apps.question(playing(["Warframe"]), "quit"), {text: "Quit Steam? Warframe is running and may close.", accept: "Quit"});
        compare(Apps.question(playing(["Warframe", "Hades"]), "quit").text, "Quit Steam? 2 games are running and may close.", "more than one: their number");
        compare(Apps.question(playing(["A", "B", "C"]), "quit").text, "Quit Steam? 3 games are running and may close.");
        compare(Apps.question(app(), "quit"), null, "no game, no question");
        compare(Apps.gamesRunning(["Elden Ring"]), "Elden Ring is running");
        var long = "The Witcher 3: Wild Hunt - Game of the Year Edition (Complete)";
        compare(Apps.gamesRunning([long]), "The Witcher 3: Wild Hunt - Game of the\u2026 is running", "a long name is cut: the end of the sentence is what matters");
        compare(Apps.gamesRunning(["x".repeat(Apps.GAME_NAME_CUT)]), "x".repeat(Apps.GAME_NAME_CUT) + " is running", "one that just fits is not");
    }
    function test_quit_picks_its_way() {
        var s = app(), d = Apps.sanitizeApp(docker());
        compare(Apps.quitRoute(s, false, false), "helper", "no tray menu: the helper quits it");
        compare(Apps.quitRoute(s, true, false), "tray", "the app's own menu entry comes first");
        compare(Apps.quitRoute(d, false, false), "ask", "containers: ask first");
        compare(Apps.quitRoute(d, false, true), "helper", "asked and accepted: the helper stops the unit");
        compare(Apps.quitRoute(d, true, true), "tray");
        var g = playing(["Warframe"]);
        compare(Apps.quitRoute(g, false, false), "ask", "a game runs: ask first, tray or not");
        compare(Apps.quitRoute(g, true, false), "ask");
        compare(Apps.quitRoute(g, true, true), "tray", "asked and accepted: the app's own Exit entry");
    }
    function test_an_idle_row_shows_the_app_and_offers_open_and_quit() {
        var v = Apps.rowView(app(), undefined, false, "", "", false);
        compare([v.phase, v.subtitle, v.canOpen, v.openEnabled, v.quit, v.label, v.busy, v.more, v.error, v.accept],
                ["idle", "No window · 1.0 GB", true, true, "quit", "Quit", false, true, "", ""]);
    }
    function test_a_steam_that_runs_a_game_says_so_and_asks_in_its_row() {
        var g = playing(["Warframe"]);
        compare(Apps.rowView(g, undefined, false, "", "", false).subtitle, "Running Warframe · 1.0 GB");
        var v = Apps.rowView(g, undefined, false, "", "quit", false);
        compare([v.phase, v.subtitle, v.accept, v.quit, v.more], ["asking", "Quit Steam? Warframe is running and may close.", "Quit", "", false]);
    }
    function test_a_service_says_stop_in_every_state() {
        var d = Apps.sanitizeApp(docker({subtitle: "No containers running · 120 MB"}));
        var idle = Apps.rowView(d, undefined, false, "", "", false);
        compare([idle.quit, idle.label], ["quit", "Stop"]);
        var waiting = Apps.rowView(d, {op: "quit", via: "helper", at: 0}, false, "", "", false);
        compare([waiting.subtitle, waiting.label, waiting.busy], ["Stopping…", "Stop", true]);
        var stuck = Apps.rowView(d, {op: "quit", via: "helper", at: 0}, true, "", "", false);
        compare([stuck.subtitle, stuck.quit, stuck.label], ["Still running", "force", "Force stop"]);
        var forcing = Apps.rowView(d, {op: "force", via: "helper", at: 0}, false, "", "", false);
        compare([forcing.subtitle, forcing.label], ["Force stopping…", "Force stop"]);
        var asking = Apps.rowView(d, {op: "quit", via: "helper", at: 0}, true, "", "force", false);
        compare([asking.subtitle, asking.accept], ["Force stop Docker Engine? Anything unsaved is lost.", "Force stop"]);
    }
    function test_a_row_whose_app_left_says_closed_and_offers_nothing() {
        // The request ends in the same update that marks the row gone: the row must not look idle in between.
        var v = Apps.rowView(app(), undefined, false, "", "", true, true);
        compare([v.phase, v.subtitle, v.canOpen, v.openEnabled, v.quit, v.busy, v.more, v.error, v.accept],
                ["closed", "Closed", false, false, "", false, false, "", ""]);
        var quitting = Apps.rowView(app(), {op: "quit", via: "helper", at: 0}, false, "", "", false, true);
        compare([quitting.phase, quitting.subtitle], ["closed", "Closed"], "also with the request that ended it");
        var asked = Apps.rowView(app(), undefined, false, "boom", "force", false, true);
        compare([asked.phase, asked.error], ["closed", ""], "an open question and an error go with it");
        compare(Apps.rowView(app(), undefined, false, "", "", false, false).phase, "idle", "a row that is back is itself again");
        compare(Apps.rowView(app(), undefined, false, "", "", false).phase, "idle", "and one that is not told is not gone");
    }
    function test_a_service_has_no_open_unless_the_tray_has_one() {
        var d = Apps.sanitizeApp(docker());
        compare(Apps.rowView(d, undefined, false, "", "", false).canOpen, false);
        compare(Apps.rowView(d, undefined, false, "", "", true).canOpen, true, "a tray item can bring it back");
        compare(Apps.rowView(app({open: null, desktop: ""}), undefined, false, "", "", false).canOpen, false);
    }
    function test_a_quit_in_flight_says_quitting_and_waits() {
        var v = Apps.rowView(app(), {op: "quit", via: "helper", at: 0}, false, "", "", false);
        compare([v.phase, v.subtitle, v.quit, v.label, v.busy, v.openEnabled, v.canOpen], ["quitting", "Quitting…", "quit", "Quit", true, false, true]);
    }
    function test_a_quit_that_hangs_offers_force_quit() {
        var v = Apps.rowView(app(), {op: "quit", via: "tray", at: 0}, true, "", "", false);
        compare([v.phase, v.subtitle, v.quit, v.label, v.busy, v.openEnabled], ["stuck", "Still running", "force", "Force quit", false, true]);
    }
    function test_a_force_quit_in_flight_says_so() {
        var v = Apps.rowView(app(), {op: "force", via: "helper", at: 0}, false, "", "", false);
        compare([v.phase, v.subtitle, v.quit, v.label, v.busy], ["forcing", "Force quitting…", "force", "Force quit", true]);
        var again = Apps.rowView(app(), {op: "force", via: "helper", at: 0}, true, "", "", false);
        compare([again.phase, again.quit, again.busy], ["stuck", "force", false], "a force quit that hangs may be tried again");
    }
    function test_an_open_question_replaces_the_actions() {
        var v = Apps.rowView(Apps.sanitizeApp(docker()), undefined, false, "", "quit", false);
        compare([v.phase, v.subtitle, v.accept, v.quit, v.canOpen], ["asking", "Stop Docker Engine? 2 running containers will stop.", "Stop", "", false]);
        var f = Apps.rowView(app(), {op: "quit", via: "helper", at: 0}, true, "", "force", false);
        compare([f.phase, f.subtitle, f.accept], ["asking", "Force quit Steam? Anything unsaved is lost.", "Force quit"]);
    }
    function test_a_question_that_no_longer_applies_is_not_asked() {
        var gone = Apps.sanitizeApp(docker({subtitle: "No containers \u00b7 120 MB"}));
        var v = Apps.rowView(gone, undefined, false, "", "quit", false);
        compare([v.phase, v.accept, v.quit, v.subtitle], ["idle", "", "quit", "No containers \u00b7 120 MB"], "the containers stopped meanwhile");
    }
    function test_an_error_shows_under_the_row_but_never_over_a_question() {
        var v = Apps.rowView(app(), undefined, false, "Steam is part of your session.", "", false);
        compare([v.phase, v.error, v.quit], ["idle", "Steam is part of your session.", "quit"]);
        compare(Apps.rowView(app(), undefined, false, "boom", "force", false).error, "", "the question is the row's one message");
    }
    function test_a_quit_goes_from_asked_to_gone() {
        // The whole way, as the model drives it: Quit, 10 s of waiting, Force quit asked and accepted, gone.
        var s = app();
        var requests = {}, errors = {};
        compare(Apps.rowView(s, requests[s.key], false, "", "", false).phase, "idle");
        requests = Apps.begin(requests, s.key, "quit", "helper", 0);
        compare(Apps.rowView(s, requests[s.key], Apps.stuckKeys(requests, 3000)[s.key] === true, "", "", false).phase, "quitting");
        compare(Apps.rowView(s, requests[s.key], Apps.stuckKeys(requests, 10000)[s.key] === true, "", "", false).phase, "stuck");
        compare(Apps.rowView(s, requests[s.key], true, "", "force", false).phase, "asking");
        requests = Apps.begin(requests, s.key, "force", "helper", 10500);
        compare(Apps.rowView(s, requests[s.key], Apps.stuckKeys(requests, 11000)[s.key] === true, "", "", false).phase, "forcing");
        requests = Apps.keep(requests, []);
        compare(Object.keys(requests).length, 0, "the app left the snapshot: the request is over");
    }
    function test_a_refused_request_ends_its_wait() {
        var s = app();
        var requests = Apps.begin({}, s.key, "quit", "helper", 0);
        var result = Apps.sanitizeResult({type: "result", op: "quit", key: s.key, ok: false, error: "It's part of the desktop", code: "protected"});
        requests = Apps.without(requests, result.key);
        var errors = {};
        errors[result.key] = Apps.failure(result, s);
        var v = Apps.rowView(s, requests[s.key], false, errors[s.key], "", false);
        compare([v.phase, v.error, v.quit, v.busy], ["idle", "Couldn't quit Steam. It's part of the desktop.", "quit", false]);
    }

    // ---- The popover's list

    function rows(apps) {
        return apps.map(function (a) { return Object.assign({key: a.key, gone: false}, Apps.rowFields(a)); });
    }
    function test_the_list_starts_with_every_app_appended() {
        var apps = [app(), Apps.sanitizeApp(docker())];
        var plan = Apps.syncPlan([], apps);
        compare(plan.append.map(function (r) { return r.key; }), ["scope:steam", "unit:docker.service"]);
        compare(plan.append[0].gone, false);
        compare(plan.append[0].name, "Steam");
        compare([plan.leave, plan.revive, plan.update], [[], [], []]);
    }
    function test_an_unchanged_snapshot_changes_no_row() {
        var apps = [app(), Apps.sanitizeApp(docker())];
        var plan = Apps.syncPlan(rows(apps), apps);
        compare([plan.leave, plan.revive, plan.update, plan.append], [[], [], [], []]);
    }
    function test_a_row_whose_app_left_fades_out_once() {
        var apps = [app(), Apps.sanitizeApp(docker())];
        var plan = Apps.syncPlan(rows(apps), [apps[1]]);
        compare(plan.leave, [0]);
        var leaving = rows(apps);
        leaving[0].gone = true;
        compare(Apps.syncPlan(leaving, [apps[1]]).leave, [], "it is only marked once");
    }
    function test_a_row_whose_app_came_back_is_revived() {
        var apps = [app(), Apps.sanitizeApp(docker())];
        var leaving = rows(apps);
        leaving[0].gone = true;
        compare(Apps.syncPlan(leaving, apps).revive, [0]);
    }
    function test_a_game_that_starts_updates_its_row_and_the_games_are_one_line_each() {
        var apps = [app()];
        compare(Apps.rowFields(app()).games, "", "a row's games are text");
        compare(Apps.rowFields(playing(["Warframe", "Hades"])).games, "Warframe\nHades");
        compare(Apps.gamesOf(Apps.rowFields(playing(["Warframe", "Hades"])).games), ["Warframe", "Hades"]);
        compare(Apps.gamesOf(""), []);
        var plan = Apps.syncPlan(rows(apps), [playing(["Warframe"])]);
        compare(plan.update.length, 1);
        compare(plan.update[0].fields.games, "Warframe");
        compare(Apps.syncPlan(rows([playing(["Warframe"])]), [playing(["Warframe"])]).update, [], "the same games change no row");
    }
    function test_a_changed_subtitle_updates_its_row_and_a_new_app_is_appended() {
        var apps = [app(), Apps.sanitizeApp(docker())];
        var changed = [app({subtitle: "No window · 1.2 GB"}), apps[1], named("Zeta")];
        var plan = Apps.syncPlan(rows(apps), changed);
        compare(plan.update.length, 1);
        compare(plan.update[0].index, 0);
        compare(plan.update[0].fields.subtitle, "No window · 1.2 GB");
        compare(plan.append.map(function (r) { return r.name; }), ["Zeta"]);
    }

    // ---- Commands

    function test_open_starts_the_desktop_entry_the_way_the_launcher_does() {
        compare(Apps.openCommand(app()), ["/home/xhr1s/.local/bin/desktop-commands", "--notify-errors", "open-app", "steam.desktop"]);
        compare(Apps.openCommand(Apps.sanitizeApp(docker())), null, "a service has none");
        compare(Apps.openCommand(app({open: null})), null);
        compare(Apps.TASK_MANAGER, "/home/xhr1s/.local/bin/desktop-taskmanager");
    }
    function test_the_task_manager_opens_on_the_page_of_the_app() {
        compare(Apps.taskManagerCommand(app()), ["/home/xhr1s/.local/bin/desktop-taskmanager", "--page", "apps"]);
        compare(Apps.taskManagerCommand(Apps.sanitizeApp(docker())), ["/home/xhr1s/.local/bin/desktop-taskmanager", "--page", "services"]);
        compare(Apps.taskManagerCommand(null), ["/home/xhr1s/.local/bin/desktop-taskmanager"], "no app: the window as it is");
    }
}
