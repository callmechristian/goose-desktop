import QtQuick
import QtQuick.Controls
import Quickshell
import "style"
import "Ink.js" as Ink
import "KeyNames.js" as KeyNames

// For tests/test_present_overlay_ui.py: the presenting overlay's scene and shortcut chips over a stand-in slide,
// in test mode (no compositor), with a synthetic drawing. uishot renders it offscreen; MODE picks the state:
//   draw       the pen, the highlighter (crossing itself), an arrow, a rectangle and a dot on a light slide
//   dark       the four inks on a dark slide (the halo keeps light ink readable on light content elsewhere)
//   laser      the laser's dot and its fading trail (the toolbar stays, the strokes stay under it)
//   laserbar   the laser's dot over the toolbar's pen button, moved so that button's centre is at (640, 360)
//   spotlight  the spotlight over the slide, the toolbar on top
//   eraser     the eraser's ring over a stroke
//   blend      one highlighter stroke crossing itself on an empty part of the slide (it must blend once)
//   keys       the shortcut chips, one counted three times
//   toolbar    the toolbar alone, at 125% interface size
// The scene logs PASS and FAIL lines for the checks that need the live objects; the test reads the picture too.
ApplicationWindow {
    id: win

    readonly property string mode: "MODE"
    readonly property bool dark: mode === "dark"
    property int failures: 0

    visible: true
    width: mode === "toolbar" ? 960 : 1280
    height: mode === "toolbar" ? 120 : 720
    color: Theme.bg

    function check(name, ok) {
        if (ok)
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name);
        }
    }
    function findIn(root, name) {
        function walk(item) {
            if (!item)
                return null;
            if (item.objectName === name)
                return item;
            for (let i = 0; i < item.children.length; ++i) {
                const hit = walk(item.children[i]);
                if (hit)
                    return hit;
            }
            return null;
        }
        return walk(root);
    }
    function findTool(name) { return findIn(lone, name); }
    // Where the toolbar's tool and ink buttons and their keys are in the picture, for the test to read the pixels
    // there (the key's ink must stand clear of the glyph or the dot): a GEOM line of JSON, window coordinates.
    function dumpKeys(bar, label) {
        const buttons = [];
        function add(button, caption) {
            const at = button.mapToItem(null, 0, 0);
            const base = caption.mapToItem(null, 0, caption.baselineOffset);
            buttons.push({name: button.objectName, rect: [at.x, at.y, button.width, button.height],
                          key: [base.x, base.y - 0.73 * caption.font.pixelSize, base.x + caption.contentWidth, base.y]});
        }
        for (const t of Ink.TOOLS)
            add(findIn(bar, "inkTool_" + t.id), findIn(bar, "inkKey_" + t.id));
        for (const c of Ink.COLORS) {
            const swatch = findIn(bar, "inkColor_" + c.id);
            add(swatch, findIn(swatch, "inkKey"));
        }
        console.log("GEOM " + JSON.stringify({label: label, buttons: buttons}));
    }
    function pts(list) { return list.map(p => ({x: p[0], y: p[1]})); }
    function add(tool, color, width, points) {
        overlay.doc = Ink.addStroke(overlay.doc, {tool: tool, color: color, width: GooseMetrics.px(width), points: pts(points)});
    }
    // A hand-drawn loop: an ellipse that overshoots where it closes, with a little wobble.
    function loop(cx, cy, rx, ry) {
        const out = [];
        for (let i = 0; i <= 64; ++i) {
            const t = -0.3 + i / 64 * (2 * Math.PI + 0.55);
            const wobble = 1 + 0.035 * Math.sin(5 * t);
            out.push([cx + rx * wobble * Math.cos(t), cy + ry * wobble * Math.sin(t)]);
        }
        return out;
    }
    function swipe(x0, x1, y, passes) {
        const out = [];
        for (let p = 0; p < passes; ++p) {
            for (let i = 0; i <= 24; ++i) {
                const f = i / 24;
                const x = p % 2 === 0 ? x0 + (x1 - x0) * f : x1 - (x1 - x0) * f;
                out.push([x, y + (p % 2 === 0 ? 0 : 7) + 2 * Math.sin(f * 6)]);
            }
        }
        return out;
    }

    // ---- A stand-in slide (test content, not the overlay's).
    Rectangle {
        id: slide
        visible: win.mode !== "toolbar"
        anchors.fill: parent
        color: win.dark ? Qt.rgba(0.09, 0.11, 0.15, 1) : Qt.rgba(0.97, 0.97, 0.96, 1)
        readonly property color ink: win.dark ? Qt.rgba(0.92, 0.93, 0.95, 1) : Qt.rgba(0.13, 0.15, 0.18, 1)
        readonly property color soft: win.dark ? Qt.rgba(0.62, 0.66, 0.72, 1) : Qt.rgba(0.38, 0.41, 0.45, 1)
        Text {
            x: 96; y: 72
            text: "Quarterly results"
            color: slide.ink
            font.family: Theme.font
            font.pixelSize: 44
            font.weight: Font.DemiBold
        }
        Column {
            x: 100; y: 190
            spacing: 22
            Repeater {
                model: ["Revenue grew 18% year over year", "New customers doubled in Europe",
                        "Support tickets down by a third", "Next: the mobile launch in May"]
                Text {
                    required property string modelData
                    text: "•  " + modelData
                    color: slide.soft
                    font.family: Theme.font
                    font.pixelSize: 26
                }
            }
        }
        Row {
            x: 820; y: 300
            spacing: 34
            Repeater {
                model: [120, 170, 150, 260]
                Rectangle {
                    required property int modelData
                    width: 58
                    height: modelData
                    y: 280 - modelData
                    radius: 6
                    color: win.dark ? Qt.rgba(0.36, 0.55, 0.86, 1) : Qt.rgba(0.26, 0.45, 0.78, 1)
                }
            }
        }
    }

    OverlayController {
        id: overlay
        testMode: true
    }

    OverlayScene {
        id: scene
        anchors.fill: parent
        visible: win.mode !== "toolbar" && win.mode !== "keys"
        controller: overlay
    }

    KeyChips {
        id: chips
        visible: win.mode === "keys"
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom; bottomMargin: 72 }
        height: implicitHeight
    }

    InkToolbar {
        id: lone
        visible: win.mode === "toolbar"
        x: Math.round((win.width - width) / 2)
        y: Math.round((win.height - height) / 2)
        tool: "highlighter"
        color: "red"
        canUndo: true
        canClear: true
    }

    Component.onCompleted: {
        if (mode === "toolbar") {
            checks.start();
            return;
        }
        overlay.apply("ink", "on");
        if (mode === "draw" || mode === "laser" || mode === "laserbar" || mode === "spotlight" || mode === "eraser") {
            add("highlighter", "yellow", 18, swipe(132, 548, 251, 2));
            add("pen", "ember", 5, loop(1125, 322, 62, 40));
            add("arrow", "red", 5, [[600, 318], [1040, 330]]);
            add("rect", "ember", 5, [[86, 60], [520, 132]]);
            add("pen", "red", 5, [[96, 360], [128, 372], [180, 366], [236, 380], [300, 370], [372, 378], [452, 368]]);
            add("pen", "ember", 5, [[1180, 620]]);
        }
        if (mode === "dark") {
            add("pen", "white", 5, loop(1006, 180, 76, 50));
            add("highlighter", "yellow", 18, swipe(132, 470, 251, 1));
            add("arrow", "ember", 5, [[610, 470], [790, 380]]);
            add("rect", "red", 5, [[86, 60], [520, 132]]);
            add("pen", "yellow", 5, [[96, 360], [160, 374], [240, 362], [330, 378], [452, 366]]);
        }
        if (mode === "blend")
            add("highlighter", "yellow", 26, [[120, 520], [520, 520], [520, 470], [300, 470], [300, 660]]);
        if (mode === "laser") {
            overlay.apply("tool", "laser");
            overlay.apply("color", "red");
            const laser = scene.laser;
            laser.live = false;
            overlay.hover(990, 200, true);
            // A swoop up to the dot: its newest point is where the pointer is, as the live trail's always is.
            const now = 100000;
            const trail = [];
            for (let i = 0; i <= 20; ++i) {
                const f = i / 20;
                trail.push({x: 760 + 230 * f, y: 380 - 180 * f + 40 * Math.sin(Math.PI * f), t: now - 300 + 15 * i});
            }
            laser.trail = trail;
            laser.now = now;
        }
        if (mode === "laserbar") {
            overlay.apply("tool", "laser");
            overlay.apply("color", "red");
            scene.laser.live = false;
        }
        if (mode === "spotlight") {
            overlay.apply("spotlight", "on");
            overlay.hover(1000, 230, true);
        }
        if (mode === "eraser")
            overlay.apply("tool", "eraser");
        if (mode === "keys") {
            overlay.apply("ink", "off");
            overlay.apply("keys", "on");
            for (const data of ["goose-keys:Super+Shift+40", "goose-keys:Ctrl+28", "goose-keys:Ctrl+28", "goose-keys:Ctrl+28", "goose-keys:117"])
                chips.add(KeyNames.parse(data));
        }
        checks.start();
    }
    Timer {
        id: checks
        interval: 300
        onTriggered: {
            if (win.mode === "toolbar") {
                win.check("the toolbar names its tools with their keys",
                          lone.pillItem.width > 0 && win.findTool("inkTool_pen") !== null);
                // The kit reads the interface size from its file after start-up: set it again now, and say where
                // things are once the layout has followed.
                GooseMetrics.scale = 1.25;
                scaled.start();
                return;
            }
            if (win.mode === "draw")
                win.dumpKeys(scene.toolbarItem, "draw");
            // Offscreen, the pointer sits at the corner and its first hover lands there: move it now.
            if (win.mode === "eraser")
                overlay.hover(310, 372, true);
            if (win.mode === "laserbar") {
                // The toolbar moved so its pen button's centre is at (640, 360), and the pointer there.
                const bar = scene.toolbarItem;
                const pen = win.findIn(bar, "inkTool_pen");
                const at = pen.mapToItem(bar, pen.width / 2, pen.height / 2);
                bar.dragged = true;
                bar.x = 640 - at.x;
                bar.y = 360 - at.y;
                overlay.hover(640, 360, true);
                win.check("the laser's dot is drawn over the toolbar", scene.laser.z > bar.z);
            }
            if (win.mode === "draw") {
                win.check("six strokes drawn", scene.strokeCount === 6);
                win.check("the toolbar shows while drawing", scene.toolbarItem.visible);
                win.check("undo and clear are offered", scene.toolbarItem.canUndo && scene.toolbarItem.canClear);
            }
            if (win.mode === "laser") {
                win.check("the laser is on", overlay.tool === "laser" && overlay.feeding && !overlay.drawing);
                const last = scene.laser.trail[scene.laser.trail.length - 1];
                win.check("the trail's newest point is the dot",
                          Math.abs(last.x - scene.laser.position.x) < 0.5 && Math.abs(last.y - scene.laser.position.y) < 0.5);
            }
            if (win.mode === "spotlight")
                win.check("the spotlight is on", overlay.state.tool === "spotlight" && overlay.feeding);
            if (win.mode === "keys") {
                win.check("two chips, one counted three times", chips.count === 3 && chips.list[1].count === 3);
                const chip = win.findIn(chips, "keyChip");
                const cap = win.findIn(chip, "keyCap");
                const inset = cap.mapToItem(chip, 0, 0);
                win.check("keycaps sit the chip's padding in from its edges",
                          inset.x === chips.chipPadding && Math.abs(inset.y - chips.chipPadding) < 0.5);
                win.check("and their corners are concentric with the chip's", chip.radius - cap.radius === chips.chipPadding);
            }
            console.log(win.failures === 0 ? "ALL PASSED" : "FAILED " + win.failures);
        }
    }
    Timer {
        id: scaled
        interval: 300
        onTriggered: {
            win.dumpKeys(lone, "toolbar");
            console.log(win.failures === 0 ? "ALL PASSED" : "FAILED " + win.failures);
        }
    }

    QtObject { id: noLayers }
    ShotHelper {
        target: win.contentItem.parent ? (win.contentItem.parent.parent || win.contentItem.parent) : win.contentItem
        scanRoot: noLayers
        dest: DEST
        delay: 1200
    }
}
