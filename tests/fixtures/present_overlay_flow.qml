import QtQuick
import Quickshell
import "style"
import "Ink.js" as Ink
import "KeyNames.js" as KeyNames

// For tests/test_present_overlay_ui.py (the overlay's own files are copied beside it): the controller, the scene and
// the chips in test mode (no compositor), driven as the helper, the goose-ink keys and the pointer would: what it
// draws and keeps, the compositor calls it makes (presenter-ink.lua, presenter-keys.lua), the pointer feed, the
// shortcut chips and the screen it picks (the test gives it two offscreen screens). Logs PASS and FAIL lines, then
// ALL PASSED or FAILED n, and quits.
ShellRoot {
    id: root

    property int failures: 0
    property var calls: []
    property var sizes: []

    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }
    function lastCalls(n) { return calls.slice(calls.length - n); }

    OverlayController {
        id: overlay
        testMode: true
        onCompositorCalled: code => root.calls = root.calls.concat([code])
        onSizeStepped: width => root.sizes = root.sizes.concat([width])
        onKeyPressed: combo => chips.add(combo)
    }

    FloatingWindow {
        implicitWidth: 1280
        implicitHeight: 800
        visible: true
        color: Theme.bg
        OverlayScene {
            id: scene
            anchors.fill: parent
            controller: overlay
        }
        KeyChips {
            id: chips
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
            height: implicitHeight
        }
    }

    Timer {
        running: true
        interval: 200
        onTriggered: root.run()
    }

    function run() {
        const pid = Quickshell.processId;
        check("nothing shows at start", [overlay.shown, overlay.screen === null, root.calls.length], [false, true, 0]);

        // The helper turns drawing on: the compositor is told (submap, no feed), a screen is chosen.
        let answer = JSON.parse(overlay.apply("ink", "on"));
        check("ink on answers with the state", [answer.running, answer.pid, answer.ink], [true, pid, {active: true, tool: "pen", color: "ember"}]);
        check("the compositor hears it", root.lastCalls(1), [Ink.inkCall(pid, true, false, "")]);
        check("a screen is chosen", overlay.screen !== null, true);
        check("the toolbar shows", scene.toolbarItem.visible, true);
        check("the pen takes the pointer", [overlay.drawing, overlay.feeding], [true, false]);

        // A pen stroke.
        overlay.strokeBegin(100, 100);
        overlay.strokeMove(101, 100);      // under the step: not kept
        overlay.strokeMove(110, 105);
        overlay.strokeMove(130, 120);
        check("the stroke being drawn", overlay.live.points.length, 3);
        overlay.strokeEnd(150, 130);
        check("the stroke joins the drawing", [overlay.doc.strokes.length, overlay.live], [1, null]);
        check("in the pen's ink and width", [overlay.doc.strokes[0].tool, overlay.doc.strokes[0].color, overlay.doc.strokes[0].width],
              ["pen", "ember", GooseMetrics.px(5)]);
        check("the scene draws it", scene.strokeCount, 1);

        // A toolbar dragged off an edge comes back on the screen.
        const bar = scene.toolbarItem;
        bar.dragged = true;
        bar.x = 5000;
        bar.y = -300;
        bar.clamp();
        check("a dragged toolbar stays on the screen",
              [bar.x + bar.sideRoom + bar.pillItem.width <= scene.width + 1, bar.y + bar.topRoom >= 0], [true, true]);

        // A slip with the arrow adds nothing; a key changes the tool without a compositor call.
        const before = root.calls.length;
        overlay.shortcut("arrow");
        overlay.strokeBegin(10, 10);
        overlay.strokeMove(12, 13);
        overlay.strokeEnd(12, 13);
        check("a slip is dropped", overlay.doc.strokes.length, 1);
        check("a key that changes nothing the compositor knows calls nothing", root.calls.length, before);

        // The eraser: one drag, one undo step.
        overlay.shortcut("eraser");
        const history = overlay.doc.history.length;
        overlay.strokeBegin(500, 500);     // misses
        overlay.strokeMove(120, 112);      // on the stroke
        overlay.strokeMove(121, 113);
        overlay.strokeEnd(121, 113);
        check("the eraser took the stroke", overlay.doc.strokes.length, 0);
        check("as one undo step", overlay.doc.history.length, history + 1);
        overlay.shortcut("undo");
        check("undo brings it back", overlay.doc.strokes.length, 1);
        check("the scene follows", scene.strokeCount, 1);

        // A colour with the eraser in hand switches to the pen; the wheel steps the size and shows it.
        overlay.shortcut("red");
        check("a colour picks the pen", [overlay.tool, overlay.color], ["pen", "red"]);
        overlay.wheel(1);
        check("the wheel steps the size", [overlay.state.sizes.line, root.sizes], [2, [GooseMetrics.px(8)]]);
        overlay.wheel(-1);
        overlay.wheel(-1);
        check("down to the thinnest", overlay.state.sizes.line, 0);

        // The laser lets clicks through: the compositor feeds the pointer.
        overlay.shortcut("laser");
        check("the laser asks for the pointer feed, on its screen", root.lastCalls(1),
              [Ink.inkCall(pid, true, true, overlay.screen.name)]);
        check("and lets the pointer through", [overlay.drawing, overlay.feeding], [false, true]);
        const s = overlay.screen;
        overlay.feedPointer("goose-ink-pointer:" + (s.x + 400) + "," + (s.y + 300));
        check("the feed moves the pointer, in screen coordinates", [overlay.pointer.x, overlay.pointer.y, overlay.pointerInside], [400, 300, true]);
        overlay.feedPointer("goose-ink-pointer:" + (s.x - 50) + "," + (s.y + 300));
        check("a pointer on another screen", [overlay.pointer.x, overlay.pointerInside], [400, false]);
        overlay.feedPointer("goose-keys:9");
        overlay.feedPointer("goose-ink-pointer:junk");
        check("junk is ignored", overlay.pointer.x, 400);

        // Shortcut keys: the compositor's feed on, keys become chips.
        answer = JSON.parse(overlay.apply("keys", "on"));
        check("keys on", [answer.keys.active, root.lastCalls(1)], [true, [Ink.keysCall(pid, true)]]);
        overlay.feedKey("goose-keys:Ctrl+28");
        overlay.feedKey("goose-keys:Ctrl+28");
        overlay.feedKey("goose-keys:Super+Shift+40");
        overlay.feedKey("goose-keys:Ctrl+250");          // no name: nothing
        check("chips", [chips.count, chips.list[0].count, chips.list[1].text], [2, 2, "Super+Shift+D"]);

        // After a config reload the compositor starts afresh: both are said again.
        const n = root.calls.length;
        overlay.resync();
        check("a reload switches both back on", root.calls.slice(n), [Ink.inkCall(pid, true, true, overlay.screen.name), Ink.keysCall(pid, true)]);

        // A command from the helper always says it again (the submap may have been left behind).
        overlay.apply("ink", "on");
        check("the helper's command repeats the call", root.lastCalls(1), [Ink.inkCall(pid, true, true, overlay.screen.name)]);
        answer = JSON.parse(overlay.apply("tool", "brush"));
        check("a refused command says why and changes nothing", [answer.error, overlay.tool], ["Unknown tool", "laser"]);

        // The spotlight is a tool (the arrow shows again). Turned on while drawing, off goes back to the tool in hand
        // with the drawing kept.
        const strokes = overlay.doc.strokes.length;
        overlay.apply("spotlight", "on");
        check("the spotlight keeps the arrow", root.lastCalls(1), [Ink.inkCall(pid, true, true, "")]);
        check("spotlight", [overlay.tool, overlay.statusObject().spotlight.active], ["spotlight", true]);
        answer = JSON.parse(overlay.apply("spotlight", "off"));
        check("spotlight off goes back to the laser, the drawing kept",
              [answer.ink.active, answer.ink.tool, answer.spotlight.active, overlay.doc.strokes.length], [true, "laser", false, strokes]);
        check("and the laser hides the arrow again", root.lastCalls(1), [Ink.inkCall(pid, true, true, overlay.screen.name)]);
        // Drawing off takes the drawing with it; what it starts with next is the laser, never the spotlight.
        overlay.apply("spotlight", "on");
        answer = JSON.parse(overlay.apply("ink", "off"));
        check("drawing off ends it all", [answer.ink.active, answer.ink.tool, overlay.doc.strokes.length, overlay.doc.history.length],
              [false, "laser", 0, 0]);
        check("the compositor hears drawing end", root.lastCalls(1), [Ink.inkCall(pid, false, false, "")]);
        check("keys keep their screen", overlay.screen !== null, true);
        // Turned on by itself, off ends drawing.
        overlay.apply("spotlight", "on");
        answer = JSON.parse(overlay.apply("spotlight", "off"));
        check("a spotlight on its own ends drawing when it goes off", [answer.ink.active, answer.ink.tool], [false, "laser"]);

        // Keys off: nothing shows, no screen.
        overlay.apply("keys", "off");
        check("keys off", [overlay.shown, overlay.screen === null, root.lastCalls(1)], [false, true, [Ink.keysCall(pid, false)]]);
        overlay.feedKey("goose-keys:Ctrl+28");
        check("no chips while keys are off", chips.count, 2);

        // A start before Hyprland said which monitor has focus (a new overlay's first moments) takes a screen as a
        // guess, which moves to the focused one once that is known while nothing is drawn (the laser's screen is
        // told again); with a drawing on it, it stays.
        check("two screens", Quickshell.screens.length, 2);
        overlay.focusedOverride = "";
        overlay.apply("tool", "laser");
        const guess = overlay.screen.name;
        const focused = guess === Quickshell.screens[0].name ? Quickshell.screens[1].name : Quickshell.screens[0].name;
        check("a start before the focus is known is a guess", [overlay.screenGuessed, guess], [true, Quickshell.screens[0].name]);
        overlay.focusedOverride = focused;
        overlay.focusKnown();
        check("which moves to the focused screen", [overlay.screen.name, overlay.screenGuessed, root.lastCalls(1)],
              [focused, false, [Ink.inkCall(pid, true, true, focused)]]);
        overlay.apply("ink", "off");
        overlay.focusedOverride = "";
        overlay.apply("tool", "pen");
        overlay.strokeBegin(100, 100);
        overlay.strokeMove(140, 120);
        overlay.strokeEnd(160, 130);
        overlay.focusedOverride = focused;
        overlay.focusKnown();
        check("a drawing keeps its screen", [overlay.screen.name, overlay.doc.strokes.length], [guess, 1]);
        overlay.apply("ink", "off");
        overlay.focusedOverride = "";

        // The remembered tool and colour for a new instance; nothing turns on.
        answer = JSON.parse(overlay.restore("highlighter", "yellow"));
        check("prefs", [answer.ink, overlay.shown], [{active: false, tool: "highlighter", color: "yellow"}, false]);
        answer = JSON.parse(overlay.restore("brush", "blue"));
        check("junk prefs change nothing", answer.ink, {active: false, tool: "highlighter", color: "yellow"});

        // Quit: everything off.
        overlay.apply("keys", "on");
        overlay.apply("ink", "on");
        answer = JSON.parse(overlay.apply("quit", ""));
        check("quit", [answer.ink.active, answer.keys.active, root.lastCalls(2)], [false, false, [Ink.inkCall(pid, false, false, ""), Ink.keysCall(pid, false)]]);

        finish.start();
    }

    Timer {
        id: finish
        interval: 300       // the status file is written 40 ms after a change
        onTriggered: {
            console.log(root.failures === 0 ? "ALL PASSED" : "FAILED " + root.failures);
            Qt.quit();
        }
    }
}
