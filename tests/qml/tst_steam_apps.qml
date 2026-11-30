import QtQuick
import QtTest
import "../../home/.config/quickshell/SteamApps.js" as Steam
import "../../home/.config/quickshell/WindowGroups.js" as WindowGroups

// Steam games' windows have the class steam_app_<N>; the desktop entries Steam writes for them
// (Exec=steam steam://rungameid/<N>, Icon=steam_icon_<N>) name them. SteamApps.js is the shared lookup the
// dock (Taskbar), the Alt+Tab switcher and AppIcon use; WindowGroups.build is the dock's grouping.
TestCase {
    name: "SteamApps"

    // Desktop entries as DesktopEntries.applications.values lists them: Warframe and Counter-Strike 2 as Steam
    // writes them, a plain app, and an entry with only a `command` list.
    function entries() {
        return [
            {name: "Firefox", icon: "firefox", execString: "firefox %u", categories: []},
            {name: "Warframe", icon: "steam_icon_230410", execString: "steam steam://rungameid/230410", categories: ["Game"]},
            {name: "Counter-Strike 2", icon: "steam_icon_730", command: ["steam", "steam://rungameid/730"], categories: ["Game"]},
            {name: "From The Depths", icon: "steam", execString: "steam steam://rungameid/268650", categories: ["Game"]}
        ];
    }
    function window(address, app) {
        return {address: address, title: "t", lastIpcObject: {class: app, initialClass: app}};
    }

    function test_class_detection() {
        compare(Steam.appNumber("steam_app_230410"), "230410");
        verify(Steam.isSteamApp("steam_app_730"));
        verify(!Steam.isSteamApp("steam"));
        verify(!Steam.isSteamApp("steam_app_"));
        verify(!Steam.isSteamApp("steam_app_12x"));
        verify(!Steam.isSteamApp(""));
    }
    function test_name_from_desktop_entry() {
        const list = entries();
        compare(Steam.nameFor(list, "steam_app_230410"), "Warframe");
        compare(Steam.nameFor(list, "steam_app_730"), "Counter-Strike 2");
    }
    function test_entry_gives_the_icon() {
        const entry = Steam.entryFor(entries(), "steam_app_230410");
        compare(entry.icon, "steam_icon_230410");
        compare(entry.categories[0], "Game");
        compare(Steam.entryFor(entries(), "firefox"), null);
    }
    function test_unknown_game_is_generic_not_the_class() {
        compare(Steam.nameFor(entries(), "steam_app_999999"), "Steam game");
        compare(Steam.entryFor(entries(), "steam_app_999999"), null);
        compare(Steam.nameFor([], "steam_app_230410"), "Steam game");
    }
    function test_other_apps_are_not_touched() {
        compare(Steam.nameFor(entries(), "firefox"), "");
    }
    function test_index_follows_the_entry_set() {
        const list = entries();
        compare(Steam.nameFor(list, "steam_app_1"), "Steam game");
        list.push({name: "Game One", icon: "steam_icon_1", execString: "steam steam://rungameid/1", categories: []});
        compare(Steam.nameFor(list, "steam_app_1"), "Game One");
    }
    function test_dock_groups_are_named_by_game() {
        const list = entries();
        const groups = WindowGroups.build([window("a", "steam_app_230410"), window("b", "steam_app_555"), window("c", "steam_app_730")],
            id => Steam.nameFor(list, id) || "");
        compare(groups.map(g => g.name).join("|"), "Warframe|Steam game|Counter-Strike 2");
    }
    function test_fallback_name_never_shows_the_raw_class() {
        compare(WindowGroups.fallbackName("steam_app_230410"), "Steam game");
        compare(WindowGroups.fallbackName("org.foo.bar-baz"), "Bar baz");
        // A native game without a Steam entry: its name, not the executable suffix ("X86 64").
        compare(WindowGroups.fallbackName("From_The_Depths.x86_64"), "From The Depths");
        compare(WindowGroups.fallbackName("Game.x64.exe"), "Game");
    }
    // Native Linux games keep their executable's class; the Steam entry still names them everywhere.
    function test_native_game_class_finds_its_steam_entry() {
        const list = entries();
        compare(Steam.appName(list, "From_The_Depths.x86_64", null), "From The Depths");
        compare(Steam.appEntry(list, "From_The_Depths.x86_64", null).categories[0], "Game");
        compare(Steam.appName(list, "cs2", null), "Counter-Strike 2");  // alias: the class is not the name
        compare(Steam.appName(list, "steam_app_230410", null), "Warframe");
        compare(Steam.appName(list, "steam_app_999999", null), "Steam game");
        compare(Steam.appName(list, "Some.Other.App", null), "");
        compare(Steam.appEntry(list, "", null), null);
    }
    function test_a_game_without_its_own_icon_is_not_the_steam_logo() {
        const list = entries();
        compare(Steam.iconFor(Steam.appEntry(list, "From_The_Depths.x86_64", null)), "steam_icon_268650");
        compare(Steam.iconFor(Steam.appEntry(list, "steam_app_730", null)), "steam_icon_730");
        compare(Steam.iconFor({name: "Steam", icon: "steam", execString: "/usr/bin/steam %U"}), "steam");
        compare(Steam.iconFor(null), "");
    }
    function test_a_real_desktop_entry_wins_over_the_name_match() {
        const own = {name: "FtD (own entry)", icon: "ftd", categories: []};
        const heuristic = id => id === "From_The_Depths.x86_64" ? own : null;
        compare(Steam.appEntry(entries(), "From_The_Depths.x86_64", heuristic), own);
        compare(Steam.appName(entries(), "firefox", id => id === "firefox" ? entries()[0] : null), "Firefox");
    }
    function test_dock_names_a_native_game() {
        const list = entries();
        const groups = WindowGroups.build([window("a", "From_The_Depths.x86_64"), window("b", "cs2")],
            id => Steam.appName(list, id, null));
        compare(groups.map(g => g.name).join("|"), "From The Depths|Counter-Strike 2");
    }
}
