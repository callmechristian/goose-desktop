import QtQuick
import QtTest
import "../../home/.local/lib/goose-viewer/EditLogic.js" as Edit
import "../../home/.local/lib/goose-viewer/Logic.js" as Logic

// The viewer's Edit screen logic (goose-viewer/EditLogic.js): the picture's geometry, the crop (clamping, ratios,
// what a press grabs, what a drag does), the mark up ops (validation and sizes), the drawing geometry, undo and
// redo, what can be edited and overwritten, and the save spec; plus the keys of edit mode and the cache-busting
// file URL in Logic.js. The Edit screen itself needs Quickshell: tests/test_viewer.py runs it offscreen.
TestCase {
    name: "ViewerEditLogic"

    // A 400 x 300 picture.
    readonly property int pw: 400
    readonly property int ph: 300

    function near(actual, expected, message) {
        verify(Math.abs(actual - expected) < 1e-6, (message || "") + " expected " + expected + " got " + actual);
    }
    function point(x, y) { return {x: x, y: y}; }
    function op(kind, points, extra) {
        return Object.assign({kind: kind, points: points}, extra || {});
    }

    // ---- The picture

    function test_the_oriented_size_swaps_for_odd_quarters() {
        compare(Edit.orientedSize(400, 300, 0), {w: 400, h: 300});
        compare(Edit.orientedSize(400, 300, 1), {w: 300, h: 400});
        compare(Edit.orientedSize(400, 300, 2), {w: 400, h: 300});
        compare(Edit.orientedSize(400, 300, 3), {w: 300, h: 400});
        compare(Edit.orientedSize(400, 300, -1), {w: 300, h: 400}, "a turn the other way");
        compare(Edit.orientedSize(400, 300, 5), {w: 300, h: 400});
    }
    function test_the_picture_is_fitted_and_centred_in_its_area() {
        const fit = Edit.fitRect(400, 300, 800, 300, 16);
        near(fit.k, 1);
        near(fit.x, 200);
        near(fit.y, 0);
        const wide = Edit.fitRect(400, 300, 200, 600, 16);
        near(wide.k, 0.5);
        near(wide.y, 225, "centred");
        near(Edit.fitRect(10, 10, 800, 600, 16).k, 16, "a small picture grows, up to the cap");
        near(Edit.fitRect(0, 0, 800, 600, 16).k, 1, "nothing loaded");
        near(Edit.fitRect(400, 300, 0, 0, 16).k, 1, "no room yet");
    }

    // ---- What can be edited and overwritten

    function test_what_cannot_be_edited_says_why() {
        const base = {path: "/a/b.jpg", failed: false, decoded: true, capped: false, width: 4000, height: 3000};
        compare(Edit.unavailableReason(base), "");
        compare(Edit.unavailableReason(Object.assign({}, base, {path: "/a/b.GIF", frames: 3})), "Animated pictures can't be edited");
        compare(Edit.unavailableReason(Object.assign({}, base, {path: "/a/b.webp", frames: 12})), "Animated pictures can't be edited");
        compare(Edit.unavailableReason(Object.assign({}, base, {path: "/a/b.webp"})), "Animated pictures can't be edited", "frames unknown: animated");
        compare(Edit.unavailableReason(Object.assign({}, base, {path: "/a/b.gif", frames: 1})), "", "a still gif");
        compare(Edit.unavailableReason(Object.assign({}, base, {path: "/a/b.webp", frames: 1})), "", "a still webp");
        compare(Edit.unavailableReason(Object.assign({}, base, {path: "/a/b.gif", frames: 0, decoded: false})), "Wait for the picture to load");
        compare(Edit.unavailableReason(Object.assign({}, base, {path: "/a/b.svg"})), "SVG pictures can't be edited");
        compare(Edit.unavailableReason(Object.assign({}, base, {failed: true})), "This picture couldn't be loaded");
        compare(Edit.unavailableReason(Object.assign({}, base, {decoded: false})), "Wait for the picture to load");
        compare(Edit.unavailableReason(Object.assign({}, base, {capped: true})), "This picture is too large to edit");
        compare(Edit.unavailableReason(Object.assign({}, base, {width: 16385, height: 100})), "This picture is too large to edit");
        compare(Edit.unavailableReason(Object.assign({}, base, {width: 16384, height: 100})), "");
        compare(Edit.unavailableReason(Object.assign({}, base, {width: 12000, height: 12000})), "This picture is too large to edit", "over 120 MP");
        compare(Edit.unavailableReason(Object.assign({}, base, {path: ""})), "There is no picture to edit");
    }
    function test_overwrite_is_for_the_formats_the_helper_writes_back() {
        for (const name of ["a.jpg", "a.JPEG", "a.jpe", "a.png", "a.webp", "a.tif", "a.TIFF"])
            compare(Edit.overwriteReason("/x/" + name), "", name);
        compare(Edit.overwriteReason("/x/a.gif"), "Only a copy can be saved for .gif pictures");
        compare(Edit.overwriteReason("/x/a.bmp"), "Only a copy can be saved for .bmp pictures");
        compare(Edit.overwriteReason("/x/a"), "Only a copy can be saved for this kind of picture");
        compare(Edit.overwriteReason("/x.d/a"), "Only a copy can be saved for this kind of picture");
    }

    // ---- The crop

    function test_a_crop_is_rounded_clamped_and_never_too_small() {
        compare(Edit.fullCrop(400, 300), {x: 0, y: 0, w: 400, h: 300});
        compare(Edit.normalizeCrop({x: 10.4, y: 20.6, w: 100.2, h: 50.5}, pw, ph), {x: 10, y: 21, w: 100, h: 51});
        compare(Edit.normalizeCrop({x: -50, y: -50, w: 100, h: 100}, pw, ph), {x: 0, y: 0, w: 100, h: 100}, "moved inside");
        compare(Edit.normalizeCrop({x: 380, y: 290, w: 100, h: 100}, pw, ph), {x: 300, y: 200, w: 100, h: 100});
        compare(Edit.normalizeCrop({x: 5, y: 5, w: 2, h: 3}, pw, ph), {x: 5, y: 5, w: 16, h: 16}, "at least 16 px");
        compare(Edit.normalizeCrop({x: 5, y: 5, w: 2, h: 3}, pw, ph, 30), {x: 5, y: 5, w: 30, h: 30}, "or the handle size on screen");
        compare(Edit.normalizeCrop({x: 0, y: 0, w: 9999, h: 9999}, pw, ph), {x: 0, y: 0, w: 400, h: 300});
        compare(Edit.normalizeCrop({x: 0, y: 0, w: 5, h: 5}, 8, 8), {x: 0, y: 0, w: 8, h: 8}, "a tiny picture stays whole");
        compare(Edit.normalizeCrop(null, pw, ph), {x: 0, y: 0, w: 400, h: 300}, "junk is the whole picture");
        compare(Edit.normalizeCrop({x: NaN, y: 0, w: 5, h: 5}, pw, ph), {x: 0, y: 0, w: 400, h: 300});
        verify(Edit.isFullCrop({x: 0, y: 0, w: 400, h: 300}, pw, ph));
        verify(!Edit.isFullCrop({x: 1, y: 0, w: 399, h: 300}, pw, ph));
    }
    function test_the_ratios_follow_the_picture_and_turn() {
        near(Edit.ratioValue("free", false, pw, ph), 0);
        near(Edit.ratioValue("nonsense", false, pw, ph), 0);
        near(Edit.ratioValue("1:1", false, pw, ph), 1);
        near(Edit.ratioValue("1:1", true, pw, ph), 1);
        near(Edit.ratioValue("4:3", false, 400, 300), 4 / 3, "landscape picture, landscape crop");
        near(Edit.ratioValue("4:3", false, 300, 400), 3 / 4, "portrait picture, portrait crop");
        near(Edit.ratioValue("4:3", true, 400, 300), 3 / 4, "turned");
        near(Edit.ratioValue("16:9", false, 400, 300), 16 / 9);
        near(Edit.ratioValue("phone", false, 400, 300), 9 / 19.5, "the phone is portrait whatever the picture");
        near(Edit.ratioValue("phone", false, 300, 400), 9 / 19.5);
        near(Edit.ratioValue("phone", true, 400, 300), 19.5 / 9, "turned: landscape");
        compare(Edit.RATIOS.map(r => r.label), ["Free", "1:1", "4:3", "16:9", "Phone"]);
    }
    function test_picking_a_ratio_fits_the_largest_crop_on_the_centre() {
        compare(Edit.fitRatio(Edit.fullCrop(pw, ph), 1, pw, ph), {x: 50, y: 0, w: 300, h: 300});
        compare(Edit.fitRatio(Edit.fullCrop(pw, ph), 4 / 3, pw, ph), {x: 0, y: 0, w: 400, h: 300});
        compare(Edit.fitRatio(Edit.fullCrop(pw, ph), 16 / 9, pw, ph), {x: 0, y: 38, w: 400, h: 225});
        // on the centre of a smaller crop, inside the picture
        compare(Edit.fitRatio({x: 100, y: 100, w: 100, h: 100}, 2, pw, ph), {x: 0, y: 75, w: 300, h: 150},
                "centred on (150, 150): 2:1 reaches the left edge, 300 wide");
        compare(Edit.fitRatio({x: 100, y: 100, w: 100, h: 100}, 0, pw, ph), {x: 100, y: 100, w: 100, h: 100}, "Free changes nothing");
        // a crop in a corner would be tiny: the largest that fits the picture, kept as near as it can
        const corner = Edit.fitRatio({x: 0, y: 0, w: 20, h: 20}, 4 / 3, pw, ph);
        compare(corner.w, 400);
        compare(corner.h, 300);
        // the phone's portrait shape on a landscape picture
        const phone = Edit.fitRatio(Edit.fullCrop(pw, ph), 9 / 19.5, pw, ph);
        compare(phone.h, 300);
        verify(Math.abs(phone.w / phone.h - 9 / 19.5) < 0.01, "9:19.5");
        compare(phone.x, Math.round(200 - phone.w / 2));
    }
    function test_rotating_the_crop_keeps_its_area_inside_the_picture() {
        compare(Edit.turnCrop({x: 100, y: 100, w: 160, h: 120}, pw, ph), {x: 120, y: 80, w: 120, h: 160});
        const wide = Edit.turnCrop({x: 0, y: 0, w: 400, h: 300}, pw, ph);
        compare(wide.h, 300, "the whole picture turned shrinks to fit");
        near(wide.w / wide.h, 0.75);
        compare(wide.x, Math.round(200 - wide.w / 2));
    }
    function test_a_press_grabs_the_corner_edge_inside_or_outside() {
        const rect = {x: 100, y: 100, w: 200, h: 100};
        compare(Edit.hitCrop(100, 100, rect, 12), "nw");
        compare(Edit.hitCrop(305, 98, rect, 12), "ne");
        compare(Edit.hitCrop(98, 205, rect, 12), "sw");
        compare(Edit.hitCrop(300, 200, rect, 12), "se");
        compare(Edit.hitCrop(200, 104, rect, 12), "n");
        compare(Edit.hitCrop(200, 195, rect, 12), "s");
        compare(Edit.hitCrop(104, 150, rect, 12), "w");
        compare(Edit.hitCrop(296, 150, rect, 12), "e");
        compare(Edit.hitCrop(200, 150, rect, 12), "move");
        compare(Edit.hitCrop(5, 5, rect, 12), "new", "the dimmed outside starts a new crop");
        compare(Edit.hitCrop(200, 130, rect, 12), "move");
        // a small crop keeps an inside: the reach shrinks to a third
        compare(Edit.hitCrop(120, 115, {x: 100, y: 100, w: 40, h: 30}, 12), "move");
        compare(Edit.hitCrop(100, 100, {x: 100, y: 100, w: 40, h: 30}, 12), "nw");
    }
    function test_dragging_inside_moves_and_stays_in_the_picture() {
        const start = {x: 100, y: 100, w: 100, h: 100};
        compare(Edit.dragCrop("move", start, 30, -20, 0, pw, ph), {x: 130, y: 80, w: 100, h: 100});
        compare(Edit.dragCrop("move", start, 900, 900, 0, pw, ph), {x: 300, y: 200, w: 100, h: 100});
        compare(Edit.dragCrop("move", start, -900, -900, 0, pw, ph), {x: 0, y: 0, w: 100, h: 100});
    }
    function test_dragging_a_corner_or_an_edge_resizes_freely() {
        const start = {x: 100, y: 100, w: 100, h: 100};
        compare(Edit.dragCrop("se", start, 50, 20, 0, pw, ph), {x: 100, y: 100, w: 150, h: 120});
        compare(Edit.dragCrop("nw", start, -30, -40, 0, pw, ph), {x: 70, y: 60, w: 130, h: 140});
        compare(Edit.dragCrop("ne", start, 20, -10, 0, pw, ph), {x: 100, y: 90, w: 120, h: 110});
        compare(Edit.dragCrop("sw", start, -20, 30, 0, pw, ph), {x: 80, y: 100, w: 120, h: 130});
        compare(Edit.dragCrop("e", start, 40, 99, 0, pw, ph), {x: 100, y: 100, w: 140, h: 100}, "an edge moves only its own side");
        compare(Edit.dragCrop("w", start, -40, 99, 0, pw, ph), {x: 60, y: 100, w: 140, h: 100});
        compare(Edit.dragCrop("n", start, 99, -40, 0, pw, ph), {x: 100, y: 60, w: 100, h: 140});
        compare(Edit.dragCrop("s", start, 99, 40, 0, pw, ph), {x: 100, y: 100, w: 100, h: 140});
        // into the picture's edge and no smaller than the minimum; across the opposite side flips
        compare(Edit.dragCrop("se", start, 900, 900, 0, pw, ph), {x: 100, y: 100, w: 300, h: 200});
        compare(Edit.dragCrop("e", start, -500, 0, 0, pw, ph), {x: 100, y: 100, w: 16, h: 100});
        compare(Edit.dragCrop("se", start, -100, -100, 0, pw, ph), {x: 100, y: 100, w: 16, h: 16}, "onto the anchor: the minimum");
        compare(Edit.dragCrop("se", start, -150, -150, 0, pw, ph), {x: 50, y: 50, w: 50, h: 50}, "past the anchor it flips");
    }
    function test_with_a_ratio_the_crop_keeps_it_while_resizing() {
        const start = {x: 100, y: 100, w: 120, h: 90};      // 4:3
        const r = 4 / 3;
        let c = Edit.dragCrop("se", start, 60, 5, r, pw, ph);
        compare(c.x, 100);
        compare(c.y, 100);
        compare(c.w, 180, "a corner follows the larger move");
        compare(c.h, 135);
        c = Edit.dragCrop("nw", start, -40, -10, r, pw, ph);
        compare(c.x + c.w, 220, "the opposite corner stays");
        compare(c.y + c.h, 190);
        verify(Math.abs(c.w / c.h - r) < 0.02);
        c = Edit.dragCrop("e", start, 40, 0, r, pw, ph);
        compare(c.x, 100);
        compare(c.w, 160);
        compare(c.h, 120);
        compare(c.y, 85, "the other side grows evenly around the centre");
        c = Edit.dragCrop("s", start, 0, 30, r, pw, ph);
        compare(c.y, 100);
        compare(c.h, 120);
        compare(c.w, 160);
        compare(c.x, 80);
        c = Edit.dragCrop("se", start, 900, 900, r, pw, ph);
        verify(c.x + c.w <= pw && c.y + c.h <= ph, "inside the picture");
        verify(Math.abs(c.w / c.h - r) < 0.02);
    }
    function test_a_drag_on_the_outside_starts_a_new_crop() {
        const start = {x: 50, y: 60, w: 0, h: 0};
        compare(Edit.dragCrop("new", start, 100, 80, 0, pw, ph), {x: 50, y: 60, w: 100, h: 80});
        compare(Edit.dragCrop("new", start, -30, -40, 0, pw, ph), {x: 20, y: 20, w: 30, h: 40}, "up and to the left");
        compare(Edit.dragCrop("new", start, 2, 2, 0, pw, ph), {x: 50, y: 60, w: 16, h: 16}, "never smaller than the minimum");
        const square = Edit.dragCrop("new", start, 100, 30, 1, pw, ph);
        compare(square.w, square.h);
        compare(square.w, 100);
        compare(Edit.dragCrop("nonsense", {x: 1, y: 2, w: 30, h: 40}, 9, 9, 0, pw, ph), {x: 1, y: 2, w: 30, h: 40});
    }
    function test_the_crop_hook_text() {
        compare(Edit.parseCrop("10,20,100,50"), {x: 10, y: 20, w: 100, h: 50});
        compare(Edit.parseCrop(" 1, 2 ,3,4 "), {x: 1, y: 2, w: 3, h: 4});
        for (const bad of ["", "1,2,3", "1,2,3,4,5", "a,b,c,d", "1,2,3,", ",,,"])
            compare(Edit.parseCrop(bad), null, bad);
        compare(Edit.cursorName("nw"), "SizeFDiagCursor");
        compare(Edit.cursorName("ne"), "SizeBDiagCursor");
        compare(Edit.cursorName("n"), "SizeVerCursor");
        compare(Edit.cursorName("e"), "SizeHorCursor");
        compare(Edit.cursorName("move"), "SizeAllCursor");
        compare(Edit.cursorName("new"), "CrossCursor");
    }

    // ---- Mark up ops

    function test_stroke_widths_follow_the_picture_size() {
        compare(Edit.strokeWidth(400, 300), 3, "never under 3");
        compare(Edit.strokeWidth(4000, 3000), 16);
        compare(Edit.strokeWidth(3000, 4000), 16, "the longer side");
        compare(Edit.opWidth("arrow", 4000, 3000), 16);
        compare(Edit.opWidth("highlighter", 4000, 3000), 64, "four times");
        compare(Edit.opWidth("highlighter", 400, 300), 12);
        compare(Edit.textSize(400, 300), 14, "never under 14");
        compare(Edit.textSize(4000, 3000), 105, "the shorter side");
        compare(Edit.textSize(3000, 4000), 105);
    }
    function test_an_op_is_clamped_and_given_its_sizes() {
        const r = Edit.validateOp(op("arrow", [point(-5, 10), point(100, 500)], {ink: "red"}), pw, ph, "ember");
        compare(r.reason, "");
        compare(r.op.kind, "arrow");
        compare(r.op.ink, "red");
        compare(r.op.points, [{x: 0, y: 10}, {x: 100, y: 300}], "clamped into the picture");
        compare(r.op.width, 3);
        compare(r.op.text, "");
        compare(Edit.validateOp(op("arrow", [point(1, 1), point(50, 50)]), pw, ph, "yellow").op.ink, "yellow", "the ink in hand when none is given");
        compare(Edit.validateOp(op("highlighter", [point(1, 1)]), pw, ph, "ember").op.width, 12);
        const text = Edit.validateOp(op("text", [point(20, 30), point(99, 99)], {text: "  Look here  "}), pw, ph, "white").op;
        compare(text.text, "Look here");
        compare(text.points, [{x: 20, y: 30}]);
        compare(text.size, 14);
        const long = Edit.validateOp(op("text", [point(1, 1)], {text: "x".repeat(500)}), pw, ph, "white").op;
        compare(long.text.length, Edit.MAX_TEXT);
        // arrows, boxes and blurs keep the first and the last point
        compare(Edit.validateOp(op("box", [point(10, 10), point(20, 25), point(60, 70)]), pw, ph, "red").op.points, [{x: 10, y: 10}, {x: 60, y: 70}]);
    }
    function test_slips_and_junk_are_not_ops() {
        const refused = [
            op("arrow", [point(10, 10), point(12, 11)]), op("arrow", [point(10, 10)]), op("box", [point(10, 10), point(13, 13)]),
            op("box", [point(10, 10)]), op("blur", [point(10, 10), point(14, 80)]), op("blur", [point(10, 10), point(80, 14)]),
            op("text", [point(10, 10)], {text: "  "}), op("text", [point(10, 10)]), op("pen", []), op("pen", [point(NaN, 1)]),
            op("pen", [{x: "1", y: 2}]), op("laser", [point(1, 1)]), op("pen", [point(1, 1)], {ink: "purple"}), op("pen", "no")
        ];
        for (const bad of refused)
            compare(Edit.validateOp(bad, pw, ph, "ember").op, null, JSON.stringify(bad));
        compare(Edit.validateOp(null, pw, ph, "ember").op, null);
        compare(Edit.validateOp(op("pen", [point(1, 1)]), pw, ph, "nope").op, null, "no valid ink");
        // a thin box is still a box: one side is long enough
        verify(Edit.validateOp(op("box", [point(10, 10), point(100, 10)]), pw, ph, "red").op !== null);
        verify(Edit.validateOp(op("blur", [point(10, 10), point(18, 18)]), pw, ph, "red").op !== null, "8 px is the smallest blur");
    }
    function test_a_long_pen_stroke_is_thinned() {
        const points = [];
        for (let i = 0; i < 10000; ++i)
            points.push(point(i % 400, (i / 40) % 300));
        const kept = Edit.validateOp(op("pen", points), pw, ph, "ember").op.points;
        verify(kept.length <= Edit.MAX_POINTS + 1, "thinned to " + kept.length);
        compare(kept[kept.length - 1], {x: 9999 % 400, y: Math.round(((9999 / 40) % 300) * 100) / 100}, "the end stays");
    }
    function test_scaling_an_op_for_the_export() {
        const source = Edit.validateOp(op("arrow", [point(120, 80), point(220, 180)], {ink: "red"}), pw, ph, "ember").op;
        const out = Edit.scaledOp(source, 0.5, 100, 50);
        compare(out.points, [{x: 10, y: 15}, {x: 60, y: 65}], "moved by the crop's corner, then scaled");
        near(out.width, source.width * 0.5);
        compare(out.ink, "red");
        const rect = Edit.opRect(op("blur", [point(80, 60), point(20, 10)]));
        compare(rect, {x: 20, y: 10, w: 60, h: 50});
    }
    function test_drawing_geometry_of_each_kind() {
        const arrow = Edit.validateOp(op("arrow", [point(10, 10), point(110, 10)]), pw, ph, "red").op;
        const geometry = Edit.geometry(arrow, 1);
        compare(geometry.lines.length, 1);
        compare(geometry.head.length, 3, "a filled head");
        verify(geometry.box.w >= 100 && geometry.box.h > 0);
        const box = Edit.geometry(Edit.validateOp(op("box", [point(10, 10), point(110, 60)]), pw, ph, "red").op, 0);
        compare(box.lines.length, 1);
        compare(box.head.length, 0);
        const ring = box.lines[0];
        compare(ring[0], ring[ring.length - 1], "a closed outline");
        verify(ring.length > 8, "with rounded corners: " + ring.length + " points");
        const dot = Edit.geometry(Edit.validateOp(op("pen", [point(50, 50)]), pw, ph, "red").op, 0);
        compare(dot.lines.length, 0);
        compare(dot.head.length, 24, "a click is a dot");
        const line = Edit.geometry(Edit.validateOp(op("highlighter", [point(10, 10), point(50, 20), point(90, 15)]), pw, ph, "yellow").op, 0);
        compare(line.lines[0].length, 3);
        compare(Edit.geometry(Edit.validateOp(op("text", [point(10, 10)], {text: "Hi"}), pw, ph, "red").op, 0).lines.length, 0, "text is no line");
        compare(Edit.geometry(Edit.validateOp(op("blur", [point(10, 10), point(80, 80)]), pw, ph, "red").op, 0).lines.length, 0, "a blur draws nothing here");
        verify(Edit.needsHalo("yellow") && Edit.needsHalo("white") && !Edit.needsHalo("ember") && !Edit.needsHalo("red"));
        near(Edit.HIGHLIGHTER_OPACITY, 0.35);
    }

    // ---- Undo and redo

    function mk(crop, ops, ratio, turned) {
        return {crop: crop, ratio: ratio || "free", turned: !!turned, ops: ops || []};
    }
    function test_history_steps_back_and_forward_and_a_new_action_clears_redo() {
        const full = Edit.fullCrop(pw, ph);
        let history = Edit.newHistory();
        compare(Edit.undo(history, mk(full)), null, "nothing to undo");
        compare(Edit.redo(history, mk(full)), null);
        history = Edit.record(history, mk(full));
        const cropped = mk({x: 10, y: 10, w: 100, h: 100});
        history = Edit.record(history, cropped);
        compare(history.past.length, 2);
        const marked = mk({x: 10, y: 10, w: 100, h: 100}, [{kind: "box"}]);
        const back = Edit.undo(history, marked);
        compare(back.state.crop, {x: 10, y: 10, w: 100, h: 100});
        compare(back.state.ops, [], "the state before the last action");
        compare(back.history.past.length, 1);
        compare(back.history.future.length, 1);
        const again = Edit.undo(back.history, back.state);
        compare(again.state.crop, full);
        const forward = Edit.redo(again.history, again.state);
        compare(forward.state.crop, {x: 10, y: 10, w: 100, h: 100});
        const fresh = Edit.record(back.history, back.state);
        compare(fresh.future.length, 0, "a new action clears redo");
        compare(Edit.snapshot(mk(full, [], "4:3", true)).turned, true);
    }
    function test_history_is_bounded() {
        let history = Edit.newHistory();
        for (let i = 0; i < Edit.HISTORY + 20; ++i)
            history = Edit.record(history, mk({x: i, y: 0, w: 20, h: 20}));
        compare(history.past.length, Edit.HISTORY);
        compare(history.past[0].crop.x, 20, "the oldest went");
    }
    function test_what_there_is_to_lose() {
        const full = Edit.fullCrop(pw, ph);
        verify(!Edit.isDirty(mk(full), pw, ph));
        verify(Edit.isDirty(mk({x: 1, y: 0, w: 100, h: 100}), pw, ph), "a crop");
        verify(Edit.isDirty(mk(full, [{kind: "blur"}]), pw, ph), "a mark");
    }

    // ---- Saving

    function test_the_overlay_size_is_capped() {
        compare(Edit.exportSize({x: 0, y: 0, w: 100, h: 80}), {s: 1, w: 100, h: 80});
        compare(Edit.exportSize({x: 0, y: 0, w: 4000, h: 3000}), {s: 1, w: 4000, h: 3000}, "12 MP is under the caps");
        const big = Edit.exportSize({x: 0, y: 0, w: 8000, h: 6000});     // 48 MP: the pixel count wins
        near(big.s, Math.sqrt(36e6 / 48e6));
        verify(big.w * big.h <= 36e6 + 8000);
        const long = Edit.exportSize({x: 0, y: 0, w: 20000, h: 100});    // the side wins
        near(long.s, 8192 / 20000);
        compare(long.w, 8192);
        compare(Edit.exportSize({x: 0, y: 0, w: 1, h: 1}).w, 1);
    }
    function test_blurs_are_cut_to_the_crop_and_rounded_outwards() {
        const ops = [Edit.validateOp(op("blur", [point(10.4, 10.2), point(100.5, 60)]), pw, ph, "ember").op,
                     Edit.validateOp(op("blur", [point(300, 10), point(390, 60)]), pw, ph, "ember").op,
                     Edit.validateOp(op("arrow", [point(10, 10), point(90, 60)]), pw, ph, "red").op];
        const crop = {x: 50, y: 20, w: 100, h: 100};
        compare(Edit.blurRects(ops, crop), [{x: 0, y: 0, w: 51, h: 40}], "cut at the crop, the far one left out, no arrows");
        compare(Edit.blurRects(ops, {x: 0, y: 0, w: 400, h: 300}).length, 2);
        compare(Edit.blurRects(ops, {x: 0, y: 0, w: 400, h: 300})[0], {x: 10, y: 10, w: 91, h: 50});
        verify(Edit.needsOverlay(ops));
        verify(!Edit.needsOverlay([ops[0], ops[1]]), "blurs alone need no overlay");
        verify(!Edit.needsOverlay([]));
    }
    function test_the_save_spec_is_what_the_helper_takes() {
        const ops = [Edit.validateOp(op("blur", [point(60, 30), point(100, 60)]), pw, ph, "ember").op];
        const spec = Edit.saveSpec({source: "/p/a.jpg", quarter: 1, flip: true, crop: {x: 50, y: 20, w: 100, h: 100}, width: pw, height: ph,
                                    ops: ops, overlay: "/run/user/1000/goose-viewer/edit-1-1.png", mode: "copy"});
        compare(spec, {source: "/p/a.jpg", size: {w: pw, h: ph}, quarter: 1, flip: true, crop: {x: 50, y: 20, w: 100, h: 100},
                       blurs: [{x: 10, y: 10, w: 40, h: 30}], overlay: "/run/user/1000/goose-viewer/edit-1-1.png", mode: "copy"});
        const plain = Edit.saveSpec({source: "/p/a.jpg", quarter: 5, flip: 0, crop: Edit.fullCrop(pw, ph), width: pw, height: ph,
                                     ops: [], overlay: "", mode: "overwrite"});
        compare(plain, {source: "/p/a.jpg", size: {w: pw, h: ph}, quarter: 1, flip: false, crop: null, blurs: [], overlay: null, mode: "overwrite"},
                "the whole picture is null, no overlay is null, the quarter wraps");
        compare(Edit.saveSpec({source: "/p/a.jpg", quarter: 0, flip: false, crop: Edit.fullCrop(pw, ph), width: pw, height: ph,
                               ops: [], overlay: null, mode: "whatever"}).mode, "copy");
        compare(Edit.savedText("copy", "a-edited.jpg"), "Saved a-edited.jpg");
        compare(Edit.savedText("overwrite", "a.jpg"), "Saved over a.jpg");
    }

    // ---- Keys

    function press(key, mods, ctx) {
        const m = mods || {};
        return Logic.route({key: key, ctrl: !!m.ctrl, shift: !!m.shift, alt: !!m.alt}, ctx || {mode: "view"});
    }
    function test_the_key_codes_of_edit_mode_are_qts() {
        for (const name of ["E", "P", "S", "X", "Y"])
            compare(Logic.KEY[name], Qt["Key_" + name], name);
        compare(Logic.KEY.Num2, Qt.Key_2);
        compare(Logic.KEY.Num3, Qt.Key_3);
        compare(Logic.KEY.Num4, Qt.Key_4);
    }
    function test_c_and_e_open_the_edit_screen_from_the_view() {
        compare(press(Qt.Key_C), "crop");
        compare(press(Qt.Key_E), "markup");
        compare(press(Qt.Key_C, {ctrl: true}), "copyImage", "Ctrl+C still copies");
        compare(press(Qt.Key_C, {shift: true}), "");
        compare(press(Qt.Key_C, {}, {mode: "grid"}), "", "not in the grid");
        compare(press(Qt.Key_E, {}, {mode: "grid"}), "");
        compare(Logic.KEYS.crop, "C");
        compare(Logic.KEYS.markup, "E");
    }
    function test_edit_mode_has_its_own_keys() {
        const edit = {mode: "edit"};
        const tools = {A: "arrow", B: "box", P: "pen", H: "highlighter", T: "text", X: "blur", C: "crop"};
        for (const letter of Object.keys(tools))
            compare(press(Qt["Key_" + letter], {}, edit), "editTool:" + tools[letter], letter);
        compare(press(Qt.Key_1, {}, edit), "editInk:ember");
        compare(press(Qt.Key_2, {}, edit), "editInk:red");
        compare(press(Qt.Key_3, {}, edit), "editInk:yellow");
        compare(press(Qt.Key_4, {}, edit), "editInk:white");
        compare(press(Qt.Key_Z, {ctrl: true}, edit), "editUndo");
        compare(press(Qt.Key_Z, {ctrl: true, shift: true}, edit), "editRedo");
        compare(press(Qt.Key_Y, {ctrl: true}, edit), "editRedo");
        compare(press(Qt.Key_S, {ctrl: true}, edit), "editSave");
        compare(press(Qt.Key_Escape, {}, edit), "editEscape");
    }
    function test_nothing_navigates_in_edit_mode() {
        const edit = {mode: "edit"};
        for (const key of [Qt.Key_Left, Qt.Key_Right, Qt.Key_Home, Qt.Key_End, Qt.Key_PageUp, Qt.Key_Space, Qt.Key_Backspace, Qt.Key_Delete,
                           Qt.Key_G, Qt.Key_Q, Qt.Key_R, Qt.Key_F, Qt.Key_F2, Qt.Key_I, Qt.Key_E, Qt.Key_0, Qt.Key_Plus, Qt.Key_Question])
            compare(press(key, {}, edit), "", "key " + key);
        compare(press(Qt.Key_Q, {}, edit), "", "q does nothing while editing");
        compare(press(Qt.Key_C, {ctrl: true}, edit), "", "no copy");
        compare(press(Qt.Key_Delete, {}, edit), "");
        compare(press(Qt.Key_R, {shift: true}, edit), "");
        compare(press(Qt.Key_A, {shift: true}, edit), "", "shift+a is not Arrow");
        compare(press(Qt.Key_Z, {alt: true}, edit), "", "Alt chords are the system's");
    }
    function test_a_text_field_being_typed_in_gets_every_key() {
        for (const key of [Qt.Key_A, Qt.Key_1, Qt.Key_Escape, Qt.Key_Z, Qt.Key_S, Qt.Key_Left])
            compare(press(key, {}, {mode: "edit", editing: true}), "", "key " + key);
        compare(press(Qt.Key_Z, {ctrl: true}, {mode: "edit", editing: true}), "");
        compare(press(Qt.Key_S, {ctrl: true}, {mode: "edit", editing: true}), "");
    }

    // ---- The cache-busting file URL

    function test_a_revision_adds_a_query_to_the_file_url() {
        compare(Logic.fileUrl("/a/b.jpg"), "file:///a/b.jpg");
        compare(Logic.fileUrl("/a/b.jpg", 0), "file:///a/b.jpg");
        compare(Logic.fileUrl("/a/b.jpg", undefined), "file:///a/b.jpg");
        compare(Logic.fileUrl("/a/b.jpg", 3), "file:///a/b.jpg?r=3");
        compare(Logic.fileUrl("/a/b c#1?.jpg", 1), "file:///a/b%20c%231%3F.jpg?r=1", "a ? in the name stays encoded; only ours is a query");
        compare(Logic.fileUrl("", 2), "");
    }
}
