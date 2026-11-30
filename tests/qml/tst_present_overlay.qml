import QtQuick
import QtTest
import "../../home/.local/lib/goose-present-overlay/Ink.js" as Ink
import "../../home/.local/lib/goose-present-overlay/KeyNames.js" as KeyNames

// The presenting overlay's logic (goose-present-overlay/Ink.js and KeyNames.js): its commands and the state they
// leave, the drawing and its undo, stroke geometry and hit-testing, the laser's trail, the screen it draws on,
// the compositor calls, and the shortcut chips. The QML around it needs Quickshell, which qmltestrunner cannot
// load, so everything it decides lives in the .js files (tests/test_present_overlay_ui.py runs the QML).
TestCase {
    name: "PresentOverlay"

    function state(over) { return Object.assign(Ink.initialState(), over || {}); }
    function run(s, name, arg) { return Ink.command(s, name, arg); }
    function pts(list) { return list.map(p => ({x: p[0], y: p[1]})); }
    function stroke(toolId, points, width) {
        return {tool: toolId, color: "red", width: width || 4, points: pts(points)};
    }

    // ---- Commands

    function test_initial_state() {
        compare(Ink.initialState(), {ink: false, tool: "pen", color: "ember", keys: false,
                                     sizes: {line: 1, highlighter: 1, spotlight: 2}, lastTool: "pen", back: ""});
    }

    function test_ink_on_off_toggle() {
        let r = run(state(), "ink", "on");
        verify(r.state.ink); compare(r.effect, ""); compare(r.error, "");
        r = run(r.state, "ink", "toggle");
        verify(!r.state.ink); compare(r.effect, "reset", "ending drawing clears it");
        r = run(r.state, "ink", "off");
        compare(r.effect, "", "already off: nothing to clear");
        r = run(state({ink: true}), "off", "");
        verify(!r.state.ink); compare(r.effect, "reset");
        r = run(state(), "ink", "maybe");
        compare(r.error, "Say on, off or toggle"); verify(!r.state.ink);
    }

    function test_tools_start_drawing() {
        for (const t of ["pen", "highlighter", "arrow", "rect", "laser", "spotlight", "eraser"]) {
            const r = run(state(), "tool", t);
            verify(r.state.ink, t); compare(r.state.tool, t);
        }
        const bad = run(state({ink: true, tool: "arrow"}), "tool", "brush");
        compare(bad.error, "Unknown tool"); compare(bad.state.tool, "arrow");
    }

    function test_colors() {
        let r = run(state(), "color", "red");
        compare(r.state.color, "red"); verify(!r.state.ink, "a colour alone does not start drawing");
        r = run(state({ink: true, tool: "eraser"}), "color", "yellow");
        compare(r.state.tool, "pen", "the eraser makes way for the pen");
        r = run(state({ink: true, tool: "spotlight"}), "color", "white");
        compare(r.state.tool, "pen", "so does the spotlight");
        r = run(state({ink: true, tool: "laser"}), "color", "white");
        compare(r.state.tool, "laser", "the laser takes the colour");
        r = run(state({ink: true, tool: "highlighter"}), "color", "yellow");
        compare(r.state.tool, "highlighter");
        compare(run(state(), "color", "blue").error, "Unknown colour");
    }

    function test_keys() {
        let r = run(state(), "keys", "toggle");
        verify(r.state.keys); compare(r.effect, "");
        r = run(r.state, "keys", "off");
        verify(!r.state.keys);
        r = run(state({ink: true}), "keys", "on");
        verify(r.state.ink && r.state.keys, "keys leave drawing alone");
        compare(run(state(), "keys", "").error, "Say on, off or toggle");
    }

    function test_spotlight() {
        let r = run(state(), "spotlight", "on");
        verify(r.state.ink); compare(r.state.tool, "spotlight");
        r = run(r.state, "spotlight", "toggle");
        verify(!r.state.ink, "turned on by itself, off ends drawing"); compare(r.effect, "reset");
        compare(r.state.tool, "pen", "and it is not what drawing starts with next");
        r = run(state({ink: true, tool: "pen"}), "spotlight", "toggle");
        compare(r.state.tool, "spotlight", "another tool switches to it");
        r = run(state({ink: true, tool: "pen"}), "spotlight", "off");
        verify(r.state.ink, "off leaves another tool drawing"); compare(r.state.tool, "pen"); compare(r.effect, "");
        r = run(state(), "spotlight", "off");
        verify(!r.state.ink); compare(r.effect, "");
    }

    function test_spotlight_while_drawing_goes_back_to_the_tool_in_hand() {
        // The present menu's Spotlight, then Spotlight off, while annotating with the highlighter.
        let r = run(state({ink: true, tool: "highlighter", lastTool: "highlighter"}), "spotlight", "toggle");
        compare([r.state.ink, r.state.tool, r.state.back], [true, "spotlight", "highlighter"]);
        r = run(r.state, "spotlight", "toggle");
        compare([r.state.ink, r.state.tool, r.state.back, r.effect], [true, "highlighter", "", ""],
                "drawing goes on, the strokes kept");
        // Its key (or the toolbar) while drawing, then the menu: the same.
        r = Ink.shortcut(state({ink: true, tool: "eraser"}), "spotlight");
        compare([r.state.tool, r.state.back], ["spotlight", "eraser"]);
        r = Ink.shortcut(r.state, "spotlight");
        compare(r.state.back, "eraser", "its key again keeps it on, and where it goes back to");
        r = run(r.state, "spotlight", "off");
        compare([r.state.ink, r.state.tool, r.effect], [true, "eraser", ""]);
        // Another tool picked while it shows: off no longer has anything to go back to.
        r = Ink.shortcut(Ink.shortcut(state({ink: true, tool: "pen"}), "spotlight").state, "arrow");
        compare([r.state.tool, r.state.back, r.state.lastTool], ["arrow", "", "arrow"]);
        r = run(r.state, "spotlight", "off");
        compare([r.state.ink, r.state.tool], [true, "arrow"], "nothing to switch off");
    }

    function test_drawing_never_starts_with_the_spotlight_or_the_eraser() {
        // Spotlight on and off, then Draw on screen: the pen, not the spotlight.
        let r = run(run(state(), "spotlight", "toggle").state, "spotlight", "toggle");
        r = run(r.state, "ink", "on");
        compare([r.state.ink, r.state.tool], [true, "pen"]);
        // Drawing with the arrow, then S and Esc: the next start is with the arrow.
        r = Ink.shortcut(run(state(), "tool", "arrow").state, "spotlight");
        r = Ink.shortcut(r.state, "off");
        compare([r.state.ink, r.state.tool, r.effect], [false, "arrow", "reset"]);
        compare(run(r.state, "ink", "toggle").state.tool, "arrow");
        // The eraser makes way too (a new drawing is empty); the laser is kept.
        r = run(Ink.shortcut(run(state(), "tool", "highlighter").state, "eraser").state, "ink", "off");
        compare(r.state.tool, "highlighter");
        r = run(run(state(), "tool", "laser").state, "quit", "");
        compare(r.state.tool, "laser");
        // A state that somehow kept the spotlight still starts with a drawing tool.
        compare(run(state({tool: "spotlight", lastTool: "rect"}), "ink", "on").state.tool, "rect");
        verify(Ink.startTool("laser")); verify(!Ink.startTool("eraser")); verify(!Ink.startTool("spotlight"));
        verify(!Ink.startTool("brush"));
    }

    function test_restore() {
        let s = Ink.restore(state(), "highlighter", "yellow");
        compare([s.tool, s.lastTool, s.color, s.ink], ["highlighter", "highlighter", "yellow", false]);
        s = Ink.restore(state(), "spotlight", "white");
        compare([s.tool, s.color], ["pen", "white"], "never the spotlight");
        compare(Ink.restore(state(), "eraser", "blue").tool, "pen", "nor the eraser; junk is ignored");
        compare(Ink.restore(state(), "eraser", "blue").color, "ember");
        compare(Ink.restore(state({ink: true, tool: "arrow"}), "rect", "red").tool, "arrow", "never mid-drawing");
    }

    function test_sizes() {
        let s = state({ink: true, tool: "pen"});
        let r = run(s, "size", "bigger");
        compare(r.state.sizes.line, 2);
        r = run(run(run(r.state, "size", "bigger").state, "size", "bigger").state, "size", "bigger");
        compare(r.state.sizes.line, 3, "clamped at the largest");
        r = run(state({tool: "highlighter"}), "size", "smaller");
        compare(r.state.sizes.highlighter, 0);
        r = run(r.state, "size", "smaller");
        compare(r.state.sizes.highlighter, 0, "clamped at the smallest");
        r = run(state({tool: "spotlight"}), "size", "bigger");
        compare(r.state.sizes.spotlight, 3);
        r = run(state({tool: "laser"}), "size", "bigger");
        compare(r.state.sizes, Ink.defaultSizes(), "the laser has no size");
        compare(run(state(), "size", "huge").error, "Say bigger or smaller");
        compare(Ink.sizeValue(Ink.defaultSizes(), "line"), 5);
        compare(Ink.sizeValue({line: 9}, "line"), 12);
        compare(Ink.sizeValue({}, "spotlight"), 200);
        compare(Ink.sizeValue(null, "eraser"), 0);
        compare(Ink.sizeFamily("arrow"), "line"); compare(Ink.sizeFamily("rect"), "line");
        compare(Ink.sizeFamily("laser"), ""); compare(Ink.sizeFamily("eraser"), "");
    }

    function test_undo_clear_quit_and_unknown() {
        compare(run(state({ink: true}), "undo", "").effect, "undo");
        compare(run(state({ink: true}), "clear", "").effect, "clear");
        const q = run(state({ink: true, keys: true}), "quit", "");
        verify(!q.state.ink && !q.state.keys); compare(q.effect, "reset");
        const u = run(state(), "dance", "");
        compare(u.error, "Unknown command"); compare(u.state, state());
    }

    function test_shortcuts() {
        compare(Ink.shortcut(state(), "laser").state.tool, "laser");
        verify(Ink.shortcut(state(), "laser").state.ink);
        compare(Ink.shortcut(state(), "yellow").state.color, "yellow");
        compare(Ink.shortcut(state({tool: "pen"}), "bigger").state.sizes.line, 2);
        compare(Ink.shortcut(state({ink: true}), "off").effect, "reset");
        compare(Ink.shortcut(state({ink: true}), "undo").effect, "undo");
        compare(Ink.shortcut(state(), "jump").error, "Unknown shortcut");
        // Every shortcut the overlay registers means something.
        for (const name of Ink.SHORTCUTS)
            compare(Ink.shortcut(state({ink: true}), name).error, "", name);
    }

    function test_status_object() {
        const s = Ink.statusObject(state({ink: true, tool: "spotlight", color: "red", keys: true}),
                                   {pid: 4242, screen: "eDP-1", now: 1760000000.7});
        compare(s, {version: 1, running: true, pid: 4242, screen: "eDP-1",
                    ink: {active: true, tool: "spotlight", color: "red"}, keys: {active: true},
                    spotlight: {active: true}, updated_at: 1760000000});
        const idle = Ink.statusObject(state());
        compare(idle.pid, null); compare(idle.screen, null); verify(!idle.spotlight.active);
    }

    // ---- The drawing

    function test_document_add_undo_clear() {
        let doc = Ink.newDocument();
        doc = Ink.addStroke(doc, stroke("pen", [[0, 0], [10, 0]]));
        doc = Ink.addStroke(doc, stroke("rect", [[20, 20], [40, 40]]));
        compare(doc.strokes.map(s => s.id), [1, 2]);
        compare(doc.strokes[1].tool, "rect"); compare(doc.next, 3);
        doc = Ink.clearDocument(doc);
        compare(doc.strokes.length, 0);
        doc = Ink.undo(doc);
        compare(doc.strokes.map(s => s.id), [1, 2], "clearing can be undone");
        doc = Ink.undo(doc);
        compare(doc.strokes.map(s => s.id), [1]);
        doc = Ink.undo(Ink.undo(doc));
        compare(doc.strokes.length, 0);
        compare(Ink.undo(doc), doc, "nothing left to undo");
        compare(Ink.clearDocument(doc), doc, "clearing nothing is no step");
    }

    function test_history_is_bounded() {
        let doc = Ink.newDocument();
        for (let i = 0; i < Ink.HISTORY + 20; ++i)
            doc = Ink.addStroke(doc, stroke("pen", [[i, 0], [i, 5]]));
        compare(doc.history.length, Ink.HISTORY);
        compare(doc.strokes.length, Ink.HISTORY + 20);
    }

    function test_erase_is_one_step_per_drag() {
        let doc = Ink.newDocument();
        doc = Ink.addStroke(doc, stroke("pen", [[0, 0], [100, 0]]));
        doc = Ink.addStroke(doc, stroke("pen", [[0, 50], [100, 50]]));
        doc = Ink.addStroke(doc, stroke("pen", [[0, 100], [100, 100]]));
        let hit = Ink.eraseAt(doc, 50, 300, 10, true);
        compare(hit.removed, 0); compare(hit.document, doc, "a miss changes nothing");
        hit = Ink.eraseAt(doc, 50, 1, 4, true);
        compare(hit.removed, 1);
        const afterFirst = hit.document;
        compare(afterFirst.strokes.map(s => s.id), [2, 3]);
        hit = Ink.eraseAt(afterFirst, 50, 52, 4, false);
        compare(hit.document.strokes.map(s => s.id), [3]);
        compare(hit.document.history.length, afterFirst.history.length, "the same drag joins the first step");
        compare(Ink.undo(hit.document).strokes.map(s => s.id), [1, 2, 3], "one undo brings the drag back");
    }

    function test_strokes_being_drawn() {
        let s = Ink.beginStroke("pen", "ember", 5, 10, 10);
        s = Ink.extendStroke(s, 11, 11);
        compare(s.points.length, 1, "a move under STEP is not kept");
        s = Ink.extendStroke(s, 14, 10);
        compare(s.points.length, 2);
        compare(Ink.finishStroke(Ink.beginStroke("pen", "ember", 5, 1, 1)).points.length, 1, "a click is a dot");
        let a = Ink.beginStroke("arrow", "red", 5, 0, 0);
        a = Ink.extendStroke(Ink.extendStroke(a, 50, 0), 80, 40);
        compare(a.points, pts([[0, 0], [80, 40]]), "an arrow keeps its ends");
        verify(Ink.finishStroke(a) !== null);
        compare(Ink.finishStroke(Ink.extendStroke(Ink.beginStroke("arrow", "red", 5, 0, 0), 3, 3)), null, "a slip");
        compare(Ink.finishStroke(Ink.extendStroke(Ink.beginStroke("rect", "red", 5, 0, 0), 4, 5)), null);
        verify(Ink.finishStroke(Ink.extendStroke(Ink.beginStroke("rect", "red", 5, 0, 0), 2, 40)) !== null,
               "a tall thin rectangle is kept");
        compare(Ink.finishStroke(Ink.beginStroke("rect", "red", 5, 0, 0)), null);
        compare(Ink.finishStroke(null), null);
    }

    // ---- Geometry

    function test_rectangle_and_line_shapes() {
        const r = Ink.shape(stroke("rect", [[40, 10], [10, 30]]));
        compare(r.lines, [pts([[40, 10], [10, 10], [10, 30], [40, 30], [40, 10]])], "drawn in any direction");
        compare(r.head, []);
        const line = Ink.shape(stroke("pen", [[0, 0], [5, 5], [9, 2]]));
        compare(line.lines, [pts([[0, 0], [5, 5], [9, 2]])]);
        const dot = Ink.shape(stroke("pen", [[50, 50]], 10));
        compare(dot.lines, []);
        compare(dot.head.length, 24);
        for (const p of dot.head)
            fuzzyCompare(Math.hypot(p.x - 50, p.y - 50), 10, 1e-9, "a click's dot is twice the line across");
    }

    function test_arrow_shape() {
        const width = 5;
        const s = Ink.shape(stroke("arrow", [[0, 0], [100, 0]], width));
        compare(s.head[0], {x: 100, y: 0}, "the head's tip is where the drag ended");
        verify(s.head[1].x < 100 && s.head[2].x < 100);
        fuzzyCompare(s.head[1].y, -s.head[2].y, 1e-9);
        verify(s.lines[0][1].x < 100 && s.lines[0][1].x > s.head[1].x, "the shaft ends inside the head");
        compare(s.lines[0][0], {x: 0, y: 0});
        const tiny = Ink.arrowParts({x: 0, y: 0}, {x: 10, y: 0}, 5);
        verify(tiny.head[1].x >= 4 - 1e-9, "a short arrow's head fits on it");
    }

    function test_geometry_box() {
        const g = Ink.geometry(stroke("pen", [[100, 200], [140, 260]], 6), 1);
        // pad = 3 + 1 + 2 = 6
        compare(g.box, {x: 94, y: 194, w: 52, h: 72});
        compare(g.lines[0][0], {x: 6, y: 6});
        compare(g.lines[0][1], {x: 46, y: 66});
        const frac = Ink.geometry(stroke("pen", [[10.4, 10.6], [20.2, 20.9]], 4), 0);
        compare(frac.box.x, 6); compare(frac.box.y, 6);
        compare(Ink.geometry(stroke("arrow", [[1, 1]]), 0).box, {x: 0, y: 0, w: 0, h: 0});
    }

    function test_hit_testing() {
        const line = stroke("pen", [[0, 0], [100, 0]], 6);
        verify(Ink.hitStroke(line, 50, 5, 3), "within the radius plus half the width");
        verify(!Ink.hitStroke(line, 50, 7, 3));
        verify(Ink.hitStroke(line, -4, 0, 2), "near an end");
        verify(!Ink.hitStroke(line, 50, 50, 10));
        const rect = stroke("rect", [[0, 0], [100, 100]], 4);
        verify(Ink.hitStroke(rect, 100, 50, 1), "an edge");
        verify(!Ink.hitStroke(rect, 50, 50, 10), "the empty middle is no ink");
        const arrow = stroke("arrow", [[0, 0], [200, 0]], 4);
        verify(Ink.hitStroke(arrow, 190, 1, 0), "inside the head");
        verify(Ink.hitStroke(arrow, 60, 3, 2), "the shaft");
        verify(!Ink.hitStroke(arrow, 60, 30, 2));
        const dot = stroke("pen", [[10, 10]], 8);
        verify(Ink.hitStroke(dot, 18, 10, 1), "the dot's edge"); verify(!Ink.hitStroke(dot, 30, 10, 1));
        fuzzyCompare(Ink.distanceToSegment(5, 5, 0, 0, 0, 0), Math.sqrt(50), 1e-9);
    }

    function test_sync_plan() {
        compare(Ink.syncPlan([1, 2, 3], [2, 3, 4, 5]), {create: [4, 5], destroy: [1]});
        compare(Ink.syncPlan([], [1]), {create: [1], destroy: []});
        compare(Ink.syncPlan([7], []), {create: [], destroy: [7]});
    }

    // ---- The laser's trail

    function test_trail() {
        let t = [];
        t = Ink.trailAdd(t, 0, 0, 1000);
        t = Ink.trailAdd(t, 0, 0, 1010);
        compare(t.length, 1, "a pointer at rest adds nothing");
        t = Ink.trailAdd(t, 30, 40, 1100);
        const seg = Ink.trailSegments(t, 1100);
        compare(seg.length, 1);
        compare(seg[0].x, 15); compare(seg[0].y, 20); compare(seg[0].length, 50);
        fuzzyCompare(seg[0].angle, Math.atan2(40, 30) * 180 / Math.PI, 1e-9);
        compare(seg[0].life, 1);
        fuzzyCompare(Ink.trailSegments(t, 1100 + Ink.TRAIL_MS / 2)[0].life, 0.5, 1e-9);
        compare(Ink.trailSegments(t, 1100 + Ink.TRAIL_MS).length, 0, "faded out");
        compare(Ink.trailPrune(t, 1000 + Ink.TRAIL_MS).length, 1);
        for (let i = 0; i < 50; ++i)
            t = Ink.trailAdd(t, i, i * 2, 2000 + i);
        compare(t.length, Ink.TRAIL_POINTS);
        compare(t[t.length - 1], {x: 49, y: 98, t: 2049});
    }

    // ---- Where it draws

    function test_present_status() {
        const full = JSON.stringify({active: true, mode: "on", present: {active: true, since: 1, mirror: {from: "eDP-1", to: "HDMI-A-1"}, clicker: false}});
        compare(Ink.parsePresent(full), {active: true, mirror: {from: "eDP-1", to: "HDMI-A-1"}});
        compare(Ink.parsePresent(JSON.stringify({present: {active: false, mirror: null}})), {active: false, mirror: null});
        compare(Ink.parsePresent(JSON.stringify({active: true, mode: "auto"})), null, "a status from before present");
        compare(Ink.parsePresent(JSON.stringify({present: {active: "yes"}})), null);
        compare(Ink.parsePresent(JSON.stringify({present: {active: true, mirror: {from: 3, to: "x"}}})).mirror, null);
        compare(Ink.parsePresent("{"), null);
        compare(Ink.parsePresent(""), null);
        compare(Ink.parsePresent(" ".repeat(Ink.PRESENT_MAX + 1)), null);
        compare(Ink.parsePresent(null), null);
    }

    function test_choose_screen() {
        const names = ["eDP-1", "HDMI-A-1"];
        const mirroring = {active: true, mirror: {from: "eDP-1", to: "HDMI-A-1"}};
        compare(Ink.chooseScreen(names, "HDMI-A-1", mirroring), "eDP-1", "the screen being mirrored");
        compare(Ink.chooseScreen(names, "HDMI-A-1", {active: false, mirror: mirroring.mirror}), "HDMI-A-1");
        compare(Ink.chooseScreen(names, "HDMI-A-1", {active: true, mirror: {from: "DP-3", to: "x"}}), "HDMI-A-1");
        compare(Ink.chooseScreen(names, "HDMI-A-1", {active: true, mirror: null}), "HDMI-A-1");
        compare(Ink.chooseScreen(names, "", null), "eDP-1");
        compare(Ink.chooseScreen(names, "DP-9", null), "eDP-1");
        compare(Ink.chooseScreen([], "eDP-1", null), "");
        // A pick with nothing to go on is a guess (Hyprland had not said which monitor has focus yet).
        verify(Ink.screenGuessed(names, "", null));
        verify(Ink.screenGuessed(names, "DP-9", null));
        verify(!Ink.screenGuessed(names, "HDMI-A-1", null));
        verify(!Ink.screenGuessed(names, "", mirroring), "the mirror decides");
        verify(Ink.screenGuessed(names, "", {active: false, mirror: mirroring.mirror}));
    }

    function test_pointer_feed() {
        compare(Ink.parsePointer("goose-ink-pointer:12,-2540"), {x: 12, y: -2540});
        compare(Ink.parsePointer("goose-ink-pointer:-2566,0"), {x: -2566, y: 0});
        compare(Ink.parsePointer("goose-panel-pointer:1,2"), null);
        compare(Ink.parsePointer("goose-ink-pointer:1.5,2"), null);
        compare(Ink.parsePointer("goose-ink-pointer:1,2,3"), null);
        compare(Ink.parsePointer("goose-ink-pointer:12345678,1"), null);
        compare(Ink.parsePointer(42), null);
        const screen = {x: -2566, y: 0, width: 2560, height: 1440};
        compare(Ink.localPoint(-2500, 100, screen), {x: 66, y: 100, inside: true});
        compare(Ink.localPoint(-6, 400, screen), {x: 2560, y: 400, inside: false});
        compare(Ink.localPoint(-2600, 10, screen).inside, false);
    }

    function test_compositor_calls() {
        compare(Ink.inkCall(4242, true, false, ""),
                "(function() if goose_present_ink then goose_present_ink.set(4242, true, false, nil) end; return hl.dsp.no_op() end)()");
        verify(Ink.inkCall(4242, true, true, "eDP-1").indexOf('set(4242, true, true, "eDP-1")') > 0);
        verify(Ink.inkCall(4242, true, true, "HDMI-A-1").indexOf('"HDMI-A-1")') > 0);
        verify(Ink.inkCall(4242, true, true, 'x"); os.exit(').indexOf("true, nil)") > 0, "only a plain connector name");
        verify(Ink.inkCall(4242, true, true, "a b").indexOf("true, nil)") > 0);
        compare(Ink.keysCall(4242, true),
                "(function() if goose_present_keys then goose_present_keys.set(4242, true) end; return hl.dsp.no_op() end)()");
        verify(Ink.inkCall(0, true, true, "").indexOf("set(nil, true, true, nil)") > 0);
        verify(Ink.inkCall(12.5, "yes", 1, null).indexOf("set(nil, false, false, nil)") > 0, "only real booleans and pids");
        verify(Ink.keysCall("1); os.exit(", true).indexOf("set(nil, true)") > 0, "nothing but a number reaches the code");
    }

    function test_halo_only_for_light_ink() {
        verify(Ink.needsHalo("yellow")); verify(Ink.needsHalo("white"));
        verify(!Ink.needsHalo("ember")); verify(!Ink.needsHalo("red"));
    }

    function test_tool_and_color_tables() {
        compare(Ink.TOOLS.map(t => t.key).join(""), "PHARLSE");
        compare(Ink.TOOLS.filter(t => t.pointer).map(t => t.id), ["laser", "spotlight"]);
        compare(Ink.COLORS.map(c => c.id + c.key).join(" "), "ember1 red2 yellow3 white4");
        verify(Ink.pointerTool("laser")); verify(!Ink.pointerTool("pen")); verify(!Ink.pointerTool("brush"));
        verify(Ink.drawTool("eraser")); verify(!Ink.drawTool("spotlight"));
    }

    // ---- Shortcut chips

    function test_key_names() {
        compare(KeyNames.label(38), "A"); compare(KeyNames.label(10), "1"); compare(KeyNames.label(21), "=");
        compare(KeyNames.label(49), "`"); compare(KeyNames.label(61), "/"); compare(KeyNames.label(35), "]");
        compare(KeyNames.label(67), "F1"); compare(KeyNames.label(76), "F10");
        compare(KeyNames.label(95), "F11"); compare(KeyNames.label(96), "F12");
        compare(KeyNames.label(9), "Esc"); compare(KeyNames.label(36), "Enter"); compare(KeyNames.label(104), "Enter");
        compare(KeyNames.label(119), "Del"); compare(KeyNames.label(111), "↑"); compare(KeyNames.label(117), "PgDn");
        compare(KeyNames.label(65), "Space"); compare(KeyNames.label(23), "Tab");
        compare(KeyNames.label(250), ""); compare(KeyNames.label(1.5), ""); compare(KeyNames.label("38"), "");
    }

    function test_parse_events() {
        compare(KeyNames.parse("goose-keys:Super+Ctrl+Shift+28"), {keys: ["Super", "Ctrl", "Shift", "T"], text: "Super+Ctrl+Shift+T"});
        compare(KeyNames.parse("goose-keys:9"), {keys: ["Esc"], text: "Esc"});
        compare(KeyNames.parse("goose-keys:Alt+70"), {keys: ["Alt", "F4"], text: "Alt+F4"});
        compare(KeyNames.parse("goose-keys:Ctrl+Super+28"), null, "modifiers out of order");
        compare(KeyNames.parse("goose-keys:Ctrl+Ctrl+28"), null, "twice");
        compare(KeyNames.parse("goose-keys:Hyper+28"), null);
        compare(KeyNames.parse("goose-keys:Ctrl+250"), null, "a key without a name");
        compare(KeyNames.parse("goose-keys:Ctrl+"), null);
        compare(KeyNames.parse("goose-ink-pointer:1,2"), null);
        compare(KeyNames.parse(null), null);
    }

    function test_chips() {
        const t = KeyNames.parse("goose-keys:Ctrl+28");
        const s = KeyNames.parse("goose-keys:Ctrl+39");
        let chips = KeyNames.press([], t, 1000, 1);
        chips = KeyNames.press(chips, t, 1500, 2);
        compare(chips.length, 1, "pressed again soon: counted");
        compare(chips[0].count, 2); compare(chips[0].id, 1); compare(chips[0].at, 1500);
        chips = KeyNames.press(chips, s, 1600, 3);
        compare(chips.map(c => c.text), ["Ctrl+T", "Ctrl+S"]);
        chips = KeyNames.press(chips, s, 1600 + KeyNames.REPEAT_MS, 4);
        compare(chips.length, 3, "again much later: a chip of its own");
        for (let i = 0; i < 6; ++i)
            chips = KeyNames.press(chips, KeyNames.parse("goose-keys:" + (67 + i)), 5000 + i * 10, 10 + i);
        compare(chips.length, KeyNames.MAX_CHIPS);
        compare(chips[chips.length - 1].text, "F6");
        compare(KeyNames.prune(chips, 5000 + KeyNames.LIFE_MS + 25).map(c => c.text), ["F4", "F5", "F6"]);
        compare(KeyNames.spoken({keys: ["Ctrl", "↑"], count: 3}), "Ctrl+Up, 3 times");
        compare(KeyNames.spoken({keys: ["Esc"], count: 1}), "Escape");
    }
}
