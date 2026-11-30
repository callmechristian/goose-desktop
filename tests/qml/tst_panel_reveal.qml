import QtQuick
import QtTest
import "../../home/.config/quickshell"
import "../../home/.config/quickshell/PanelVisibility.js" as PanelVisibility

// The dock over fullscreen windows: a game whose mouse Super+Escape released gets the edge reveal of a
// fullscreen app (PanelVisibility.mode), and an island a shortcut summons (Super+N) shows in any mode until
// its popover closes (PanelReveal).
TestCase {
    name: "PanelReveal"

    readonly property var screen: ({x: 0, y: 0, width: 1920, height: 1080})
    // A window as Quickshell has it: its own bare address and the details Hyprland last gave.
    function window(address, app, fullscreen) {
        return {address: address, activated: false,
                lastIpcObject: {address: "0x" + address, class: app, mapped: true, hidden: false, fullscreen: fullscreen,
                                at: [0, 0], size: [1920, 1080], focusHistoryID: 0}};
    }

    function test_a_released_game_reveals_like_a_fullscreen_app() {
        const game = window("123", "steam_app_230410", 2);
        compare(PanelVisibility.mode([game], game, screen, 84, true), "game-fullscreen");
        compare(PanelVisibility.mode([game], game, screen, 84, true, ""), "game-fullscreen");
        compare(PanelVisibility.mode([game], game, screen, 84, true, "0x123"), "app-fullscreen", "as Lua writes it");
        compare(PanelVisibility.mode([game], game, screen, 84, true, "123"), "app-fullscreen", "as Quickshell writes it");
        compare(PanelVisibility.mode([game], game, screen, 84, true, "0x456"), "game-fullscreen", "another window's release");
        // A borderless game (no fullscreen flag, covering the screen) too: never "normal", which would reserve space.
        const borderless = window("123", "steam_app_230410", 0);
        compare(PanelVisibility.mode([borderless], borderless, screen, 84, true, "0x123"), "app-fullscreen");
        // An app focused over the game keeps the normal dock, released or not.
        const browser = window("789", "zen", 0);
        compare(PanelVisibility.mode([game, browser], browser, screen, 84, true, "0x123"), "normal");
    }

    function test_a_tagged_native_game_is_a_game_whatever_its_class() {
        // games.lua tags games `game`; Hyprland lists the dynamic tag as "game*".
        for (const tag of ["game*", "game"]) {
            const cs2 = window("123", "cs2", 2);
            cs2.lastIpcObject.tags = ["floating*", tag];
            verify(PanelVisibility.isSteamGame(cs2), tag);
            compare(PanelVisibility.mode([cs2], cs2, screen, 84, true), "game-fullscreen");
            compare(PanelVisibility.mode([cs2], cs2, screen, 84, true, "0x123"), "app-fullscreen", "released");
        }
        // Untagged, a native app is an ordinary fullscreen app; look-alike tags are no game.
        const plain = window("124", "cs2", 2);
        verify(!PanelVisibility.isSteamGame(plain));
        compare(PanelVisibility.mode([plain], plain, screen, 84, true), "app-fullscreen");
        const gamer = window("125", "zen", 2);
        gamer.lastIpcObject.tags = ["gamer*", "games"];
        verify(!PanelVisibility.isSteamGame(gamer));
        // The Proton class still counts when the tag did not get applied.
        verify(PanelVisibility.isSteamGame(window("126", "steam_app_730", 2)));
    }

    Component {
        id: revealComponent
        PanelReveal {}
    }

    function test_a_summoned_island_shows_in_any_mode_until_its_popover_closes() {
        for (const mode of ["game-fullscreen", "app-fullscreen", "normal"]) {
            const reveal = createTemporaryObject(revealComponent, this, {mode: mode});
            compare(reveal.panelVisible, mode === "normal", mode + ": hidden until summoned");
            reveal.summoned = true;
            verify(reveal.panelVisible, mode + ": summoned");
            reveal.popupOpen = true;
            verify(reveal.panelVisible, mode + ": its popover is open");
            reveal.popupOpen = false;
            verify(!reveal.summoned, mode + ": closing the popover ends it");
            compare(reveal.panelVisible, mode === "normal", mode + ": and the island goes with it");
        }
    }

    function test_an_island_under_the_pointer_stays_when_its_summoned_popover_closes() {
        const reveal = createTemporaryObject(revealComponent, this, {mode: "app-fullscreen"});
        reveal.summoned = true;
        reveal.popupOpen = true;
        reveal.panelHovered = true;
        reveal.popupOpen = false;
        verify(reveal.revealed && reveal.panelVisible, "it is a revealed island now");
        reveal.panelHovered = false;
        tryVerify(() => !reveal.panelVisible, 2000, "and hides as one when the pointer leaves");
    }

    function test_a_summoned_popover_that_never_opens_lets_the_island_go() {
        const reveal = createTemporaryObject(revealComponent, this, {mode: "game-fullscreen"});
        reveal.summoned = true;
        tryVerify(() => !reveal.summoned && !reveal.panelVisible, 3000);
    }

    // The Messenger beads have a PanelReveal of their own (shell.qml): they follow the dock's modes exactly.
    function test_the_gaggle_beads_follow_the_docks_modes() {
        const game = createTemporaryObject(revealComponent, this, {mode: "game-fullscreen"});
        verify(!game.panelVisible && !game.edgeVisible, "a game: nothing at all, no edge to hover");
        game.edgeHovered = true;
        verify(!game.panelVisible, "and the edge does nothing");
        const normal = createTemporaryObject(revealComponent, this, {mode: "normal"});
        verify(normal.panelVisible && !normal.edgeVisible, "the ordinary desktop: always there, no edge segment");
        const app = createTemporaryObject(revealComponent, this, {mode: "app-fullscreen"});
        verify(!app.panelVisible && app.edgeVisible, "a fullscreen app (or a released game): hidden, with an edge");
        app.edgeHovered = true;
        verify(app.panelVisible, "the edge shows them");
        app.edgeHovered = false;
        app.panelHovered = true;
        wait(350);
        verify(app.panelVisible, "while the pointer is on a bead they stay");
        app.panelHovered = false;
        tryVerify(() => !app.panelVisible, 2000, "and they hide when it leaves");
        // Mode changes are immediate.
        const shown = createTemporaryObject(revealComponent, this, {mode: "normal"});
        shown.mode = "game-fullscreen";
        verify(!shown.panelVisible, "a game starts: hidden at once");
    }
}
