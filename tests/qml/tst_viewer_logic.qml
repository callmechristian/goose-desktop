import QtQuick
import QtTest
import "../../home/.local/lib/goose-viewer/Logic.js" as Logic

// The image viewer's logic (goose-viewer/Logic.js): zoom at the pointer, fit and real size, the
// step ladder, navigation and what trashing and undoing do to the list, when the controls hide,
// how keys become actions, and the wording of the info panel. The window itself needs Quickshell,
// which qmltestrunner cannot load: tests/test_viewer.py runs the resident offscreen.
TestCase {
    name: "ViewerLogic"

    // A 4000 x 3000 photo in a 1000 x 800 viewport.
    readonly property int natW: 4000
    readonly property int natH: 3000
    readonly property int vw: 1000
    readonly property int vh: 800

    function near(actual, expected, message) {
        verify(Math.abs(actual - expected) < 1e-6, (message || "") + " expected " + expected + " got " + actual);
    }
    // The photo point (in photo pixels) under a viewport point, for a scale and a pan.
    function photoPoint(px, py, scale, pan) {
        return {x: (px - vw / 2 - pan.x) / scale, y: (py - vh / 2 - pan.y) / scale};
    }

    // ---- Fit and real size

    function test_fit_shrinks_to_the_window_and_never_blows_a_small_photo_up() {
        near(Logic.fitScale(natW, natH, vw, vh, 0), 0.25);
        near(Logic.fitScale(100, 80, vw, vh, 0), 1, "a small photo stays at real size");
        near(Logic.fitScale(natW, natH, vw, vh, 1), Math.min(vw / natH, vh / natW), "a quarter turn swaps the sides");
        near(Logic.fitScale(natW, natH, vw, vh, 2), 0.25);
        near(Logic.fitScale(0, 0, vw, vh, 0), 1, "nothing loaded yet");
    }
    function test_each_mode_has_its_scale() {
        near(Logic.effectiveScale("fit", 3, natW, natH, vw, vh, 0), 0.25);
        near(Logic.effectiveScale("actual", 3, natW, natH, vw, vh, 0), 1);
        near(Logic.effectiveScale("zoom", 3, natW, natH, vw, vh, 0), 3);
        near(Logic.effectiveScale("zoom", 1000, natW, natH, vw, vh, 0), Logic.ZOOM_MAX, "capped");
        near(Logic.effectiveScale("zoom", 0, natW, natH, vw, vh, 0), 1, "junk is real size");
    }
    function test_zero_and_a_double_click_flip_between_fit_and_real_size() {
        compare(Logic.toggleMode("fit"), "actual");
        compare(Logic.toggleMode("actual"), "fit");
        compare(Logic.toggleMode("zoom"), "fit", "a custom zoom goes back to fit first");
    }

    // ---- Zoom at the pointer

    function test_the_photo_point_under_the_pointer_stays_put() {
        const pan = {x: 0, y: 0};
        const px = 700;
        const py = 300;
        const start = 0.25;
        const before = photoPoint(px, py, start, pan);
        const result = Logic.zoomAt(start, pan, 1, px, py, natW, natH, vw, vh, 0);
        near(result.scale, 1);
        const after = photoPoint(px, py, result.scale, result.pan);
        near(after.x, before.x, "x");
        near(after.y, before.y, "y");
    }
    function test_zooming_in_at_the_centre_does_not_move_the_photo() {
        const result = Logic.zoomAt(0.25, {x: 0, y: 0}, 2, vw / 2, vh / 2, natW, natH, vw, vh, 0);
        near(result.pan.x, 0);
        near(result.pan.y, 0);
    }
    function test_zooming_in_twice_in_a_row_keeps_the_same_point_under_the_pointer() {
        const px = 120;
        const py = 640;
        let scale = 0.25;
        let pan = {x: 0, y: 0};
        const first = photoPoint(px, py, scale, pan);
        for (const target of [0.5, 1, 2]) {
            const result = Logic.zoomAt(scale, pan, target, px, py, natW, natH, vw, vh, 0);
            scale = result.scale;
            pan = result.pan;
        }
        const last = photoPoint(px, py, scale, pan);
        near(last.x, first.x);
        near(last.y, first.y);
    }
    function test_zooming_out_recentres_what_no_longer_fills_the_window() {
        const zoomed = Logic.zoomAt(0.25, {x: 0, y: 0}, 2, 900, 100, natW, natH, vw, vh, 0);
        verify(Math.abs(zoomed.pan.x) > 0 || Math.abs(zoomed.pan.y) > 0);
        const out = Logic.zoomAt(2, zoomed.pan, 0.1, 900, 100, natW, natH, vw, vh, 0);
        near(out.pan.x, 0, "a photo smaller than the window is centred");
        near(out.pan.y, 0);
    }
    function test_the_pan_never_leaves_the_photo_edge_inside_the_window() {
        const far = Logic.clampPan({x: 99999, y: -99999}, 1, natW, natH, vw, vh, 0);
        near(far.x, (natW - vw) / 2);
        near(far.y, -(natH - vh) / 2);
        const small = Logic.clampPan({x: 50, y: 50}, 0.1, natW, natH, vw, vh, 0);
        near(small.x, 0);
        near(small.y, 0);
        const turned = Logic.clampPan({x: 99999, y: 0}, 1, natW, natH, vw, vh, 1);
        near(turned.x, Math.max(0, (natH - vw) / 2), "a quarter turn pans by the turned width");
    }
    function test_the_wheel_zooms_by_the_notch_and_the_ladder_steps() {
        near(Logic.wheelFactor(120), 1.2);
        near(Logic.wheelFactor(-120), 1 / 1.2);
        near(Logic.wheelFactor(0), 1);
        near(Logic.wheelFactor(100000), Math.pow(1.2, 4), "a runaway delta is capped");
        near(Logic.stepScale(1, 1), 1.5);
        near(Logic.stepScale(1, -1), 0.67);
        near(Logic.stepScale(0.25, 1), 0.33);
        near(Logic.stepScale(Logic.ZOOM_MAX, 1), Logic.ZOOM_MAX);
        near(Logic.stepScale(Logic.ZOOM_MIN, -1), Logic.ZOOM_MIN);
        near(Logic.stepScale(0.4, 1), 0.5, "between stops it goes to the next one");
    }
    function test_a_typed_zoom_value() {
        near(Logic.parsePercent("150"), 1.5);
        near(Logic.parsePercent("150%"), 1.5);
        near(Logic.parsePercent(" 37,5 % "), 0.375);
        near(Logic.parsePercent("100000"), Logic.ZOOM_MAX, "clamped");
        verify(isNaN(Logic.parsePercent("")));
        verify(isNaN(Logic.parsePercent("abc")));
        verify(isNaN(Logic.parsePercent("0")));
        verify(isNaN(Logic.parsePercent("-5")));
        compare(Logic.percentLabel(0.25), "25%");
        compare(Logic.percentLabel(1), "100%");
        compare(Logic.percentLabel(0.034), "3.4%");
    }
    function test_rotation_and_backgrounds_cycle() {
        compare(Logic.rotateQuarter(0, 1), 1);
        compare(Logic.rotateQuarter(3, 1), 0);
        compare(Logic.rotateQuarter(0, -1), 3);
        verify(Logic.turned(1) && Logic.turned(3) && !Logic.turned(0) && !Logic.turned(2) && Logic.turned(-1));
        compare(Logic.nextBackground("dark"), "light");
        compare(Logic.nextBackground("light"), "checker");
        compare(Logic.nextBackground("checker"), "dark");
        compare(Logic.nextBackground("nonsense"), "dark", "junk starts the cycle over");
    }

    // ---- Navigation, trash and undo

    function test_stepping_stops_at_the_ends() {
        compare(Logic.stepIndex(0, 5, -1), 0);
        compare(Logic.stepIndex(4, 5, 1), 4);
        compare(Logic.stepIndex(2, 5, 1), 3);
        compare(Logic.clampIndex(9, 5), 4);
        compare(Logic.clampIndex(-3, 5), 0);
        compare(Logic.clampIndex(3, 0), 0, "an empty list");
        compare(Logic.counter(2, 48), "3 / 48");
        compare(Logic.counter(0, 0), "");
    }
    function test_the_neighbours_to_decode_ahead() {
        compare(Logic.preloadIndices(2, 5), [3, 1]);
        compare(Logic.preloadIndices(0, 5), [1]);
        compare(Logic.preloadIndices(4, 5), [3]);
        compare(Logic.preloadIndices(0, 1), []);
    }
    function test_trashing_lands_on_the_next_photo_or_the_last_before() {
        compare(Logic.indexAfterRemoval(2, 5, [2]), 2, "the next photo slides into the same place");
        compare(Logic.indexAfterRemoval(4, 5, [4]), 3, "the last one goes back one");
        compare(Logic.indexAfterRemoval(0, 3, [0, 1, 2]), 0, "nothing left");
        compare(Logic.indexAfterRemoval(1, 6, [1, 2, 3]), 1, "a run is skipped");
        compare(Logic.indexAfterRemoval(3, 6, [0, 1]), 1, "removed ones before the photo shift it");
        compare(Logic.without(["a", "b", "c", "d"], [1, 3]), ["a", "c"]);
    }
    function test_undo_puts_photos_back_in_their_places() {
        compare(Logic.restoreInto(["a", "c"], [{path: "b", index: 1}]), ["a", "b", "c"]);
        compare(Logic.restoreInto(["b", "d"], [{path: "c", index: 2}, {path: "a", index: 0}]), ["a", "b", "c", "d"], "several, whatever the order given");
        compare(Logic.restoreInto([], [{path: "a", index: 5}]), ["a"], "past the end it appends");
    }

    // ---- The controls

    function test_the_controls_are_what_the_owner_chose_unless_forced() {
        verify(Logic.controlsShown(true, false), "chosen on");
        verify(!Logic.controlsShown(false, false), "chosen off: no pointer, no timer changes that");
        verify(Logic.controlsShown(false, true), "a field being edited or the grid forces them on");
        verify(Logic.controlsShown(true, true));
    }

    // ---- Keys

    function press(key, mods, ctx) {
        const m = mods || {};
        return Logic.route({key: key, ctrl: !!m.ctrl, shift: !!m.shift, alt: !!m.alt}, ctx || {mode: "view"});
    }
    function test_the_key_codes_are_qts() {
        const names = ["Escape", "Backspace", "Return", "Enter", "Delete", "Home", "End", "Left", "Up", "Right", "Down",
                       "PageUp", "PageDown", "F2", "F11", "Space", "Plus", "Minus", "Slash", "Equal", "Question", "Underscore",
                       "A", "B", "C", "F", "G", "H", "I", "Q", "R", "T", "Z"];
        for (const name of names)
            compare(Logic.KEY[name], Qt["Key_" + name], name);
        compare(Logic.KEY.Num0, Qt.Key_0);
        compare(Logic.KEY.Num1, Qt.Key_1);
    }
    function test_browsing_keys() {
        compare(press(Qt.Key_Left), "prev");
        compare(press(Qt.Key_Right), "next");
        compare(press(Qt.Key_PageUp), "prev");
        compare(press(Qt.Key_PageDown), "next");
        compare(press(Qt.Key_Home), "first");
        compare(press(Qt.Key_End), "last");
        compare(press(Qt.Key_G), "grid");
        compare(press(Qt.Key_Q), "hide");
        compare(press(Qt.Key_Escape), "escape");
    }
    function test_space_pauses_an_animation_and_otherwise_goes_on() {
        compare(press(Qt.Key_Space, {}, {mode: "view", animated: true}), "pause");
        compare(press(Qt.Key_Space, {}, {mode: "view", animated: false}), "next");
    }
    function test_zoom_and_view_keys() {
        compare(press(Qt.Key_Plus), "zoomIn");
        compare(press(Qt.Key_Equal), "zoomIn");
        compare(press(Qt.Key_Minus), "zoomOut");
        compare(press(Qt.Key_1), "actual");
        compare(press(Qt.Key_0), "toggleFit");
        compare(press(Qt.Key_0, {ctrl: true}), "fit");
        compare(press(Qt.Key_F), "fullscreen");
        compare(press(Qt.Key_F11), "fullscreen");
        compare(press(Qt.Key_R), "rotateRight");
        compare(press(Qt.Key_R, {shift: true}), "rotateLeft");
        compare(press(Qt.Key_H), "flip");
        compare(press(Qt.Key_B), "background");
        compare(press(Qt.Key_I), "info");
        compare(press(Qt.Key_T), "toggleControls");
        compare(press(Qt.Key_Plus, {ctrl: true}), "zoomIn", "Ctrl+plus zooms too");
    }
    function test_file_keys() {
        compare(press(Qt.Key_F2), "rename");
        compare(press(Qt.Key_Delete), "trash");
        compare(press(Qt.Key_Z, {ctrl: true}), "undo");
        compare(press(Qt.Key_C, {ctrl: true}), "copyImage");
        compare(press(Qt.Key_C, {ctrl: true, shift: true}), "copyPath");
        compare(press(Qt.Key_Question, {shift: true}), "help");
        compare(press(Qt.Key_Slash, {shift: true}), "help");
    }
    function test_a_field_being_edited_gets_every_key() {
        for (const key of [Qt.Key_Left, Qt.Key_Delete, Qt.Key_Q, Qt.Key_G, Qt.Key_Escape, Qt.Key_1, Qt.Key_Z])
            compare(press(key, {}, {mode: "view", editing: true}), "", "key " + key);
        compare(press(Qt.Key_Z, {ctrl: true}, {mode: "view", editing: true}), "");
    }
    function test_keys_with_alt_or_unknown_ctrl_chords_are_left_to_the_system() {
        compare(press(Qt.Key_Left, {alt: true}), "");
        compare(press(Qt.Key_Q, {ctrl: true}), "");
        compare(press(Qt.Key_R, {ctrl: true}), "");
        compare(press(Qt.Key_Delete, {ctrl: true}), "");
        compare(press(Qt.Key_X), "");
    }
    function test_the_grid_has_its_own_keys() {
        const grid = {mode: "grid"};
        compare(press(Qt.Key_Left, {}, grid), "gridLeft");
        compare(press(Qt.Key_Down, {}, grid), "gridDown");
        compare(press(Qt.Key_Right, {shift: true}, grid), "gridExtendRight");
        compare(press(Qt.Key_Return, {}, grid), "gridOpen");
        compare(press(Qt.Key_Enter, {}, grid), "gridOpen");
        compare(press(Qt.Key_Space, {}, grid), "gridToggle");
        compare(press(Qt.Key_A, {ctrl: true}, grid), "gridSelectAll");
        compare(press(Qt.Key_C, {ctrl: true}, grid), "gridCopy");
        compare(press(Qt.Key_Delete, {}, grid), "gridTrash");
        compare(press(Qt.Key_Plus, {}, grid), "tileBigger");
        compare(press(Qt.Key_Minus, {}, grid), "tileSmaller");
        compare(press(Qt.Key_Home, {}, grid), "gridFirst");
        compare(press(Qt.Key_G, {}, grid), "grid", "g leaves the grid");
        compare(press(Qt.Key_Escape, {}, grid), "escape");
        compare(press(Qt.Key_R, {}, grid), "", "photo keys do nothing in the grid");
        compare(press(Qt.Key_F2, {}, grid), "", "rename is for the photo on screen");
    }
    function test_every_action_in_the_key_table_is_a_real_key() {
        // KEYS feeds the menus and tooltips; each entry that names a plain key must route to its action.
        const sample = {prev: Qt.Key_Left, next: Qt.Key_Right, first: Qt.Key_Home, last: Qt.Key_End, trash: Qt.Key_Delete,
                        rename: Qt.Key_F2, info: Qt.Key_I, grid: Qt.Key_G, toggleControls: Qt.Key_T, flip: Qt.Key_H, background: Qt.Key_B,
                        fullscreen: Qt.Key_F, actual: Qt.Key_1, toggleFit: Qt.Key_0, hide: Qt.Key_Q};
        for (const action of Object.keys(sample)) {
            verify(Logic.KEYS[action] !== undefined, action + " has a key text");
            compare(press(sample[action]), action);
        }
    }

    // ---- Opening, names and the info panel

    function test_the_open_payload() {
        compare(Logic.parseOpen('{"paths": ["/a/1.jpg", "/a/2.jpg"], "index": 1}'), {paths: ["/a/1.jpg", "/a/2.jpg"], index: 1});
        compare(Logic.parseOpen('{"paths": ["/a/1.jpg"]}'), {paths: ["/a/1.jpg"], index: 0}, "the index defaults to 0");
        for (const bad of ['', 'nope', '[]', '{}', '{"paths": []}', '{"paths": ["rel.jpg"]}', '{"paths": [3]}',
                           '{"paths": ["/a"], "index": 1}', '{"paths": ["/a"], "index": -1}', '{"paths": ["/a"], "index": 0.5}',
                           '{"paths": ["/a"], "index": "0"}'])
            compare(Logic.parseOpen(bad), null, bad);
    }
    function test_urls_keep_odd_names_whole() {
        compare(Logic.fileUrl("/home/u/Pictures/a b#1?.jpg"), "file:///home/u/Pictures/a%20b%231%3F.jpg");
        compare(Logic.fileUrl(""), "");
        compare(Logic.baseName("/a/b/c.jpg"), "c.jpg");
        compare(Logic.dirPath("/a/b/c.jpg"), "/a/b");
        compare(Logic.folderName("/a/Weekend/c.jpg"), "Weekend");
        compare(Logic.folderName("/c.jpg"), "/");
        verify(Logic.isAnimatedKind("/x/y.GIF") && Logic.isAnimatedKind("/x/y.webp") && !Logic.isAnimatedKind("/x/y.jpg"));
    }
    function test_rename_names() {
        compare(Logic.nameProblem("", "a.jpg"), "Type a name");
        compare(Logic.nameProblem("  ", "a.jpg"), "Type a name");
        compare(Logic.nameProblem("x/y.jpg", "a.jpg"), "A name can't contain /");
        compare(Logic.nameProblem("..", "a.jpg"), "Pick another name");
        compare(Logic.nameProblem("a.jpg", "a.jpg"), "same");
        compare(Logic.nameProblem("b.jpg", "a.jpg"), "");
        compare(Logic.nameProblem("x".repeat(256), "a.jpg"), "That name is too long");
        compare(Logic.stemLength("IMG_2041.jpg"), 8);
        compare(Logic.stemLength("a.tar.gz"), 5);
        compare(Logic.stemLength(".hidden"), 7);
        compare(Logic.stemLength("noext"), 5);
    }
    function test_the_info_panel_shows_only_what_is_there() {
        const full = Logic.infoRows({taken: "2026:11:08 17:42:10", camera: "Pixel 8", fnumber: 1.7, exposure: 1 / 120, iso: 64,
                                     width: 4032, height: 3024, bytes: 2202009, mime: "image/jpeg", profile: "sRGB",
                                     lat: 46.36, lon: 14.09}, "/p/2026-11 Weekend/IMG_2041.jpg");
        compare(full.map(r => r.label), ["Taken", "Camera", "Settings", "Size", "File", "Folder", "Place"]);
        compare(full[0].value, "Sun 8 Nov 2026, 17:42");
        compare(full[2].value, "f/1.7 · 1/120 s · ISO 64");
        compare(full[3].value, "4032 × 3024 · 12 MP");
        compare(full[4].value, "2.1 MB · JPEG · sRGB");
        compare(full[5].value, "2026-11 Weekend");
        compare(full[5].link, "folder");
        compare(full[6].value, "46.36° N, 14.09° E");
        compare(full[6].link, "place");
        const bare = Logic.infoRows({width: 800, height: 600}, "/p/a.png");
        compare(bare.map(r => r.label), ["Size", "Folder"], "no camera, no date, no place");
        compare(Logic.infoRows({}, "").length, 0);
        compare(Logic.infoRows(null, "/p/a.png").map(r => r.label), ["Folder"]);
        compare(Logic.placeText(-33.9, -70.5), "33.90° S, 70.50° W");
        verify(Logic.placeUrl(46.36, 14.09).indexOf("openstreetmap.org") > 0);
    }
    function test_the_top_bar_line_leaves_out_what_is_unknown() {
        const now = new Date(2026, 10, 12);
        compare(Logic.metaLine(2, 48, {width: 4032, height: 3024, bytes: 2202009, taken: "2026-11-08T17:42:10"}, 0, 0, now),
                "3 of 48 · 4032 × 3024 · 2.1 MB · Sun 8 Nov, 17:42");
        compare(Logic.metaLine(0, 1, null, 640, 480, now), "640 × 480", "one photo: no count; size from the picture itself");
        compare(Logic.metaLine(0, 3, null, 0, 0, now), "1 of 3");
        compare(Logic.takenShort("2025-01-02T03:04:05", now), "Thu 2 Jan 2025, 03:04", "another year shows the year");
        compare(Logic.takenShort("not a date", now), "");
    }

    // ---- The grid

    function test_grid_selection() {
        let s = Logic.selectClick([], -1, 3, false, false);
        compare(s.selected, [3]);
        compare(s.anchor, 3);
        s = Logic.selectClick(s.selected, s.anchor, 6, true, false);
        compare(s.selected, [3, 6], "Ctrl adds");
        s = Logic.selectClick(s.selected, s.anchor, 3, true, false);
        compare(s.selected, [6], "Ctrl on a selected one removes it");
        s = Logic.selectClick([2], 2, 5, false, true);
        compare(s.selected, [2, 3, 4, 5], "Shift selects the range from the anchor");
        compare(s.anchor, 2);
        s = Logic.selectClick([0], 0, 4, true, true);
        compare(s.selected, [0, 1, 2, 3, 4], "Ctrl+Shift adds the range");
        s = Logic.selectClick([1, 2], 1, 8, false, false);
        compare(s.selected, [8], "a plain click starts over");
    }
    function test_grid_cursor_moves_inside_the_list() {
        compare(Logic.gridMove(5, "left", 4, 10), 4);
        compare(Logic.gridMove(5, "right", 4, 10), 6);
        compare(Logic.gridMove(5, "up", 4, 10), 1);
        compare(Logic.gridMove(5, "down", 4, 10), 9);
        compare(Logic.gridMove(1, "up", 4, 10), 1, "no row above");
        compare(Logic.gridMove(9, "down", 4, 10), 9, "no row below");
        compare(Logic.gridMove(0, "left", 4, 10), 0);
        compare(Logic.gridMove(9, "right", 4, 10), 9);
        compare(Logic.gridColumns(1232, 160, 12), 7);
        compare(Logic.gridColumns(100, 160, 12), 1);
        compare(Logic.stepTile(160, 1), 200);
        compare(Logic.stepTile(96, -1), 96);
        compare(Logic.stepTile(256, 1), 256);
        compare(Logic.selectionLabel(2), "2 selected");
        compare(Logic.selectionLabel(0), "");
        compare(Logic.photosLabel(1), "1 photo");
        compare(Logic.photosLabel(48), "48 photos");
    }

    // ---- Send to

    function test_send_rows_block_only_what_the_targets_say_cannot_work() {
        compare(Logic.sendRows(null).map(r => r.reason), ["", "", ""], "nothing is blocked before the helper has answered");
        const ok = {phone: {name: "Galaxy S22"}, gaggle: true, email: true};
        compare(Logic.sendRows(ok).map(r => r.reason), ["", "", ""]);
        compare(Logic.sendRows(ok).map(r => r.note), ["", "Galaxy S22", ""], "a connected phone shows its name");
        compare(Logic.sendRows(ok).map(r => r.icon), ["message-circle", "smartphone", "mail"]);
        compare(Logic.sendRows(ok).map(r => r.text), ["Gaggle conversation\u2026", "Your phone", "New email"]);
        const none = {phone: null, gaggle: false, email: false};
        compare(Logic.sendReason("gaggle", none), "Gaggle isn't running");
        compare(Logic.sendReason("phone", none), "Your phone isn't connected. Open KDE Connect on it.");
        compare(Logic.sendReason("email", none), "Mailgoose isn't installed");
        compare(Logic.sendRows(none).map(r => r.note), ["Not running", "Not connected", "Not installed"]);
        compare(Logic.sendReason("nothing", none), "");
    }
    function test_send_acts_are_named_for_the_photo_or_the_selection() {
        compare(Logic.sendAct("gaggle", false), "sendGaggle");
        compare(Logic.sendAct("phone", false), "sendPhone");
        compare(Logic.sendAct("email", true), "gridSendEmail");
    }
    function test_the_search_ignores_case_and_accents_and_wants_every_word() {
        const chats = [{id: "p3", name: "Ana Mar\u00eda"}, {id: "c7", name: "Book club"}, {id: "p9", name: "Jos\u00e9 Luis"}];
        compare(Logic.filterChats(chats, "").map(c => c.id), ["p3", "c7", "p9"]);
        compare(Logic.filterChats(chats, "  ").map(c => c.id), ["p3", "c7", "p9"]);
        compare(Logic.filterChats(chats, "JOSE").map(c => c.id), ["p9"]);
        compare(Logic.filterChats(chats, "maria ana").map(c => c.id), ["p3"]);
        compare(Logic.filterChats(chats, "u").map(c => c.id), ["c7", "p9"]);
        compare(Logic.filterChats(chats, "zzz"), []);
        compare(Logic.filterChats(null, "a"), []);
        compare(Logic.foldText("\u00c0\u00e9\u00ee\u00d5\u00fc"), "aeiou");
    }
    function test_the_pick_moves_one_row_and_stops_at_the_ends() {
        const chats = [{id: "a"}, {id: "b"}, {id: "c"}];
        compare(Logic.moveChat(chats, "", 1), "a", "nothing picked: Down takes the first");
        compare(Logic.moveChat(chats, "", -1), "c", "Up takes the last");
        compare(Logic.moveChat(chats, "a", 1), "b");
        compare(Logic.moveChat(chats, "c", 1), "c");
        compare(Logic.moveChat(chats, "a", -1), "a");
        compare(Logic.moveChat(chats, "gone", 1), "a");
        compare(Logic.moveChat([], "a", 1), "");
    }
    function test_initials_networks_and_times_of_a_conversation() {
        compare(Logic.initials("Ana Mar\u00eda"), "AM");
        compare(Logic.initials("mum"), "M");
        compare(Logic.initials("Book club \ud83d\udcda"), "BC");
        compare(Logic.initials("  "), "?");
        compare(Logic.initials("\ud83d\udcda"), "?");
        compare(Logic.networksLabel(["whatsapp"]), "WhatsApp");
        compare(Logic.networksLabel(["whatsapp", "telegram"]), "WhatsApp \u00b7 Telegram");
        compare(Logic.networksLabel(["signal"]), "Signal");
        compare(Logic.networksLabel([]), "");
        const now = new Date(2026, 10, 20, 12, 0, 0);
        const ago = ms => new Date(now.getTime() - ms).toISOString();
        compare(Logic.relativeTime(ago(20000), now), "now");
        compare(Logic.relativeTime(ago(5 * 60000), now), "5 min");
        compare(Logic.relativeTime(ago(3 * 3600000), now), "3 h");
        compare(Logic.relativeTime(ago(30 * 3600000), now), "Yesterday");
        compare(Logic.relativeTime(ago(3 * 86400000), now), Logic.DAYS[new Date(now.getTime() - 3 * 86400000).getDay()]);
        compare(Logic.relativeTime("2026-10-01T10:00:00Z", now), "1 Oct");
        compare(Logic.relativeTime("2025-03-04T10:00:00Z", now), "4 Mar 2025");
        compare(Logic.relativeTime("2026-11-20T09:14:05.123456789Z", new Date(Date.UTC(2026, 10, 20, 9, 19, 5))), "5 min", "the core's nanoseconds");
        compare(Logic.relativeTime("", now), "");
        compare(Logic.relativeTime("junk", now), "");
        compare(Logic.relativeTime("2026-11-20T09:14:05+02:00", new Date(Date.UTC(2026, 10, 20, 7, 19, 5))), "5 min", "an offset");
        compare(Logic.sentText(1, "Ana"), "Sent to Ana");
        compare(Logic.sentText(3, "your phone"), "Sent 3 photos to your phone");
    }

    function test_send_outcomes_never_call_a_message_that_may_have_gone_a_failure() {
        const ok = (text, tone) => ({text: text, tone: tone});
        compare(Logic.gaggleOutcome({code: 0, data: {sent: 3, total: 3}, error: ""}, "Ana"), ok("Sent 3 photos to Ana", "success"));
        compare(Logic.gaggleOutcome({code: 0, data: {sent: 0, queued: 1, total: 1}, error: ""}, "Ana"), ok("Gaggle is still sending it to Ana", "neutral"));
        compare(Logic.gaggleOutcome({code: 0, data: {sent: 0, queued: 3, total: 3}, error: ""}, "Ana"), ok("Gaggle is still sending them to Ana", "neutral"));
        compare(Logic.gaggleOutcome({code: 0, data: {sent: 2, queued: 1, total: 3}, error: ""}, "Ana"), ok("Sent 2 of 3 to Ana, the rest is still on its way", "neutral"));
        compare(Logic.gaggleOutcome({code: 1, data: null, error: "That took too long."}, "Ana"),
                ok("Gaggle may have sent some of them. Check the chat before sending again.", "neutral"));
        compare(Logic.gaggleOutcome({code: 2, data: null, error: "Gaggle didn't confirm the send. Check the chat before sending again."}, "Ana"),
                ok("Gaggle didn't confirm the send. Check the chat before sending again.", "neutral"));
        compare(Logic.gaggleOutcome({code: 2, data: null, error: "Sent 1 of 3. WhatsApp is down. 1 is still on its way."}, "Ana"),
                ok("Sent 1 of 3 to Ana: WhatsApp is down. 1 is still on its way.", "danger"));
        compare(Logic.gaggleOutcome({code: 2, data: null, error: "The chat is blocked"}, "Ana"), ok("Couldn't send to Ana: The chat is blocked", "danger"));
        compare(Logic.gaggleOutcome({code: 0, data: {sent: 1, total: 3}, error: ""}, "Ana"), ok("Couldn't send to Ana", "danger"), "a count that does not add up is not a success");
        compare(Logic.phoneOutcome({code: 0, data: {sent: 2}, error: ""}, 2, "Galaxy S22"), ok("Sent 2 photos to Galaxy S22", "success"));
        compare(Logic.phoneOutcome({code: 1, data: null, error: "That took too long."}, 2, "Galaxy S22"),
                ok("Your phone didn't confirm in time. The files may still arrive.", "neutral"));
        compare(Logic.phoneOutcome({code: 1, data: null, error: "Your phone didn't confirm in time. The files may still arrive."}, 1, "x").tone, "neutral");
        compare(Logic.phoneOutcome({code: 2, data: null, error: "Your phone isn't connected."}, 1, "x"), ok("Couldn't send to your phone: Your phone isn't connected.", "danger"));
        compare(Logic.emailTooMany(50), "");
        compare(Logic.emailTooMany(51), "A new email can take at most 50 files.");
    }

    // ---- Settings

    function test_settings_are_cleaned() {
        compare(Logic.cleanSettings({width: 1200.4, height: 700, background: "checker", sort: "name", tile: 128}),
                {width: 1200, height: 700, background: "checker", sort: "name", tile: 128, controls: true});
        compare(Logic.cleanSettings(null), {width: 0, height: 0, background: "dark", sort: "date", tile: 160, controls: true});
        compare(Logic.cleanSettings({controls: false}).controls, false);
        compare(Logic.cleanSettings({controls: "no"}).controls, true, "only false hides");
        compare(Logic.cleanSettings({width: 99999, height: -4, background: "red", sort: "size", tile: 99}),
                {width: 0, height: 0, background: "dark", sort: "date", tile: 160, controls: true});
    }
}
