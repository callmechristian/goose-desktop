import QtQuick
import Quickshell
import "goose-style"
import "Minimized.js" as Minimized

// For tests/test_dock_minimized_ui.py (the shell's own files are copied beside it): the dock's running apps (Taskbar,
// with its real chooser PopupWindow), PanelButton's window marks and Alt+Tab's panel (the Card of WindowSwitcherItem.qml,
// a copy of WindowSwitcher.qml whose window is an Item), in a FloatingWindow of a real Quickshell (offscreen), on fake
// windows: there is no Hyprland here. A click's window and focus go to `activated`, the way shell.qml's focusWindow()
// gets them, and each minimize or restore it would dispatch is logged as a LUA line for the test to run under Lua.
// Logs PASS and FAIL lines, then ALL PASSED or FAILED n.
FloatingWindow {
    id: win
    visible: true
    implicitWidth: 900
    implicitHeight: 600
    color: "#101214"

    property int failures: 0
    readonly property var two: ({id: 2, name: "2"})
    readonly property var hidden: ({id: -98, name: "special:goose-minimized"})
    function tag(seq, home) { return "goose-minimized:" + seq + ":" + home + ":HDMI-A-1:-1748:377:924:624:0:0:d:0"; }
    // A window as Quickshell has it, an object (lists and delegates hand it on by reference, as they do a
    // HyprlandToplevel), with no Wayland handle: the app id comes from its class.
    component FakeWindow: QtObject {
        property string address: ""
        property string title: ""
        property string app: ""
        property var tags: []
        property var workspace: null
        property var wayland: null
        readonly property var lastIpcObject: ({address: "0x" + address, class: app, initialClass: app, tags: tags,
                                               workspace: workspace ? {id: workspace.id, name: workspace.name} : null})
    }
    // Alpha has two windows, one minimized; Beta one, focused; Gamma one, minimized.
    FakeWindow { id: alphaOne; address: "a1"; app: "fixture.alpha"; title: "Alpha one"; workspace: win.two }
    FakeWindow { id: alphaTwo; address: "b2"; app: "fixture.alpha"; title: "Alpha two"; workspace: win.hidden; tags: [win.tag(4, "w2")] }
    FakeWindow { id: beta; address: "c3"; app: "fixture.beta"; title: "Beta"; workspace: win.two }
    FakeWindow { id: gamma; address: "d4"; app: "fixture.gamma"; title: "Gamma"; workspace: win.hidden; tags: [win.tag(5, "w2")] }
    property var activated: []

    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }
    function same(a, b) { return Qt.colorEqual(a, b); }
    // Every object under `root` (items, a popup's content, a list's delegates) that `match` accepts.
    function findAll(root, match) {
        const out = [], seen = [], stack = [root];
        while (stack.length > 0) {
            const item = stack.pop();
            if (!item || seen.indexOf(item) !== -1)
                continue;
            seen.push(item);
            if (match(item))
                out.push(item);
            for (const key of ["contentItem", "data", "children"]) {
                const kids = item[key];
                if (kids && typeof kids === "object" && typeof kids.length === "number") {
                    for (let i = 0; i < kids.length; ++i)
                        stack.push(kids[i]);
                } else if (kids && typeof kids === "object")
                    stack.push(kids);
            }
        }
        return out;
    }
    function button(app) { return findAll(taskbar, item => item.applicationIcon === true && item.appId === app)[0]; }
    function marks(control) { return findAll(control, item => item.rings !== undefined && item.dots !== undefined)[0]; }
    function rows() {
        return findAll(taskbar, item => item.focusedWindow !== undefined && item.minimized !== undefined && item.visible)
            .sort((a, b) => a.index - b.index);
    }
    function glyph(row) {
        const icons = findAll(row, item => item.name === "check" || item.name === "minimize-2");
        return icons.length === 1 && icons[0].visible ? icons[0].name : "";
    }
    function chooserList() { return findAll(taskbar, item => item.keyNavigationEnabled === true)[0]; }
    function enterVerb() { return findAll(taskbar, item => item.keys === "Enter" && item.label !== undefined)[0].label; }
    function subtitle() { return findAll(taskbar, item => typeof item.text === "string" && /^\d+ windows/.test(item.text))[0].text; }
    function last() { return activated.length > 0 ? activated[activated.length - 1] : ""; }

    Taskbar {
        id: taskbar
        x: 100
        y: 480
        width: implicitWidth
        height: implicitHeight
        windows: [alphaOne, alphaTwo, beta, gamma]
        workspace: win.two
        focusedAddress: "c3"
        // As shell.qml's focusWindow(): the click's decision, and the Lua a minimize or restore dispatches.
        onActivateWindow: (window, focused) => {
            const action = Minimized.dockAction(window, focused);
            win.activated = win.activated.concat([window.address + " " + (focused || "-") + " " + action]);
            const call = Minimized.luaCall(action, window.address);
            if (call !== "")
                console.log("LUA " + action + " " + call);
        }
    }

    // PanelButton's marks on their own: the bar, then dots, then rings, three at most.
    Column {
        id: samples
        x: 20
        y: 20
        spacing: 4
        PanelButton { objectName: "none"; iconName: "terminal"; running: true; count: 0 }
        PanelButton { objectName: "oneOfThree"; iconName: "terminal"; running: true; count: 3; minimizedCount: 1; active: true }
        PanelButton { objectName: "fourOfFive"; iconName: "terminal"; running: true; count: 5; minimizedCount: 4 }
        PanelButton { objectName: "twoOfFive"; iconName: "terminal"; running: true; count: 5; minimizedCount: 2; active: true }
        PanelButton { objectName: "allFour"; iconName: "terminal"; running: true; count: 4; minimizedCount: 4 }
        PanelButton { objectName: "popupOnly"; iconName: "calendar"; active: true }
    }
    function sample(name) { return findAll(samples, item => item.objectName === name)[0]; }
    function markCounts(name) {
        const control = sample(name), row = marks(control);
        const bar = findAll(row, item => item !== row && item.visible && item.height > 0 && item.width > item.height).length;
        const pill = findAll(control, item => item.cut !== undefined)[0];
        return {bar: bar, dots: row.dots, rings: row.rings, pill: pill.visible};
    }

    // Alt+Tab's panel, its rows as WindowSwitcher builds them (Minimized.switcherRow): two minimized windows, one of
    // them from another workspace, and one open window elsewhere.
    WindowSwitcherItem.Card {
        id: card
        x: 300
        y: 20
        width: implicitWidth
        height: implicitHeight
        rows: [
            {address: "0xa1", title: "Alpha one", app: "fixture.alpha", minimized: false, workspace: 2},
            {address: "0xc3", title: "Beta", app: "fixture.beta", minimized: false, workspace: 4},
            {address: "0xd4", title: "Gamma", app: "fixture.gamma", minimized: true, workspace: 3},
            {address: "0xb2", title: "Alpha two", app: "fixture.alpha", minimized: true, workspace: 2}
        ]
        selectedAddress: "0xd4"
        currentWorkspace: 2
        maxWidth: 580
        maxHeight: 400
    }
    function tiles() {
        return findAll(card, item => item.modelData !== undefined && item.selected !== undefined && item.radius !== undefined)
            .sort((a, b) => card.rows.findIndex(row => row.address === a.modelData.address)
                            - card.rows.findIndex(row => row.address === b.modelData.address));
    }
    function badges(tile, icon) { return findAll(tile, item => item.iconName === icon && item.size === "sm" && item.visible).length; }
    function tileIcon(tile) { return findAll(tile, item => item.fallbackColor !== undefined)[0].fallbackColor; }
    function caption() {
        return findAll(card, item => typeof item.text === "string" && item.text.startsWith(" · ") && item.visible).map(item => item.text);
    }

    // Steps run one after the other; each waits for its condition (at most 6 s) before the next.
    property var steps: []
    property int at: 0
    function next() {
        if (at >= steps.length) {
            console.log(failures === 0 ? "ALL PASSED" : "FAILED " + failures);
            Qt.exit(failures === 0 ? 0 : 1);
            return;
        }
        const s = steps[at++];
        s.run();
        poll.condition = s.until || function () { return true; };
        poll.verify = s.verify;
        poll.name = s.name;
        poll.left = 6000;
        poll.start();
    }
    Timer {
        id: poll
        interval: 25
        repeat: true
        property var condition: null
        property var verify: null
        property string name: ""
        property int left: 0
        onTriggered: {
            left -= interval;
            let ok = false;
            try { ok = condition(); } catch (e) { ok = false; }
            if (ok || left <= 0) {
                stop();
                if (!ok) { win.failures++; console.log("FAIL " + name + ": timed out waiting"); }
                else if (verify) {
                    try { verify(); } catch (e) { win.failures++; console.log("FAIL " + name + ": " + e); }
                }
                win.next();
            }
        }
    }

    Component.onCompleted: {
        steps = [
            {name: "the buttons", run: function () {},
             until: function () { return button("fixture.alpha") && button("fixture.beta") && button("fixture.gamma"); },
             verify: function () {
                 const alpha = button("fixture.alpha"), beta = button("fixture.beta"), gamma = button("fixture.gamma");
                 check("one button per app, the minimized ones keep theirs", taskbar.shownGroups.map(group => group.name), ["Alpha", "Beta", "Gamma"]);
                 check("an app with a minimized window", [alpha.count, alpha.minimizedCount, alpha.active, alpha.hint],
                       [2, 1, false, "Alpha · 2 windows · 1 minimized · Click to choose"]);
                 check("the focused app", [beta.count, beta.minimizedCount, beta.active, beta.hint], [1, 0, true, "Beta"]);
                 check("an app whose only window is minimized", [gamma.count, gamma.minimizedCount, gamma.active, gamma.hint],
                       [1, 1, false, "Gamma · Minimized"]);
                 check("its icon is textSubtle, the others' as before", [same(gamma.foreground, Theme.textSubtle),
                       same(alpha.foreground, Theme.textMuted), same(beta.foreground, Theme.text)], [true, true, true]);
                 check("a dot and a ring for Alpha", [marks(alpha).dots, marks(alpha).rings], [1, 1]);
                 check("the bar alone for Beta", [marks(beta).dots, marks(beta).rings], [0, 0]);
                 check("a ring alone for Gamma", [marks(gamma).dots, marks(gamma).rings], [0, 1]);
                 const ring = findAll(marks(gamma), item => item.border !== undefined && item.border.width > 0 && item.visible)[0];
                 check("the ring is hollow textSubtle", [ring.color.a, same(ring.border.color, Theme.textSubtle), ring.width],
                       [0, true, GooseMetrics.px(3)]);
             }},
            {name: "hover lifts a minimized app's icon", run: function () { button("fixture.gamma").previewState = "hover"; },
             verify: function () {
                 check("hovered: text ink", same(button("fixture.gamma").foreground, Theme.text), true);
                 button("fixture.gamma").previewState = "";
             }},
            {name: "focus that still names a minimized window", run: function () { taskbar.focusedAddress = "d4"; },
             verify: function () {
                 check("no Ember bar on a minimized window", [button("fixture.gamma").active, button("fixture.beta").active], [false, false]);
                 taskbar.focusedAddress = "c3";
             }},
            {name: "a click on a minimized app restores it", run: function () { button("fixture.gamma").clicked(); },
             verify: function () { check("restore", win.last(), "d4 c3 restore"); }},
            {name: "a click on the focused app minimizes it", run: function () { button("fixture.beta").clicked(); },
             verify: function () { check("minimize", win.last(), "c3 c3 minimize"); }},
            {name: "the focus at the press decides, not the focus at the click", run: function () {
                 taskbar.notePress();
                 taskbar.focusedAddress = "";
                 button("fixture.beta").clicked();
             },
             verify: function () {
                 check("still minimize", win.last(), "c3 c3 minimize");
                 check("the snapshot is used once", taskbar.pressFocus, null);
             }},
            {name: "a press that ended off the button leaves nothing behind", run: function () {
                 taskbar.notePress();
                 taskbar.forgetPress();
                 taskbar.focusedAddress = "a1";
                 button("fixture.beta").clicked();
             },
             verify: function () { check("focus, with the focus as it is now", win.last(), "c3 a1 focus"); }},
            {name: "the chooser opens on the focused window", run: function () { button("fixture.alpha").clicked(); },
             until: function () { return taskbar.chooserVisible && rows().length === 2; },
             verify: function () {
                 const list = rows();
                 check("its snapshot of the focus", taskbar.chooserFocus, "a1");
                 check("the focused row is lit first", chooserList().currentIndex, 0);
                 check("the focused row has the check", [list[0].focusedWindow, list[0].minimized, glyph(list[0])], [true, false, "check"]);
                 check("the minimized row has the minimize glyph", [list[1].focusedWindow, list[1].minimized, glyph(list[1])],
                       [false, true, "minimize-2"]);
                 check("a minimized title is textMuted", same(findAll(list[1], item => item.text === "Alpha two" && item.font !== undefined
                       && item.elide !== undefined)[0].color, Theme.textMuted), true);
                 check("the header counts it", subtitle(), "2 windows · 1 minimized");
                 check("Enter on the focused window minimizes it", enterVerb(), "Minimize");
             }},
            {name: "the chooser keeps the focus it opened with", run: function () { taskbar.focusedAddress = ""; },
             verify: function () {
                 check("the bar stays while the chooser holds the keyboard", button("fixture.alpha").active, true);
                 check("and the check", rows()[0].focusedWindow, true);
             }},
            {name: "the minimized row", run: function () { chooserList().currentIndex = 1; },
             verify: function () { check("Enter restores it", enterVerb(), "Restore"); }},
            {name: "choosing it", run: function () { rows()[1].clicked(); },
             until: function () { return !taskbar.chooserVisible; },
             verify: function () {
                 check("restore, decided with the chooser's focus", win.last(), "b2 a1 restore");
                 check("the bar goes with the chooser: nothing has the focus now", button("fixture.alpha").active, false);
             }},
            {name: "a stale focus on a minimized window is never preselected", run: function () {
                 taskbar.focusedAddress = "b2";
                 button("fixture.alpha").clicked();
             },
             until: function () { return taskbar.chooserVisible && rows().length === 2; },
             verify: function () {
                 check("the first row", chooserList().currentIndex, 0);
                 check("no check anywhere", rows().map(row => row.focusedWindow), [false, false]);
                 check("Enter focuses", enterVerb(), "Focus");
             }},
            {name: "choosing the other row", run: function () { rows()[0].clicked(); },
             until: function () { return !taskbar.chooserVisible; },
             verify: function () { check("focus", win.last(), "a1 b2 focus"); }},
            {name: "a pin opens its app's chooser with the focus it was pressed with", run: function () {
                 taskbar.focusedAddress = "c3";
                 check("a pin whose app doesn't run has no group (the dock launches it)", taskbar.openPinned("^fixture\\.none$", button("fixture.beta"), "c3"), false);
                 check("one that runs", taskbar.openPinned("^fixture\\.alpha$", button("fixture.beta"), "a1"), true);
             },
             until: function () { return taskbar.chooserVisible && rows().length === 2; },
             verify: function () {
                 check("the press's focus", [taskbar.chooserFocus, chooserList().currentIndex, enterVerb()], ["a1", 0, "Minimize"]);
                 taskbar.openPinned("^fixture\\.alpha$", button("fixture.beta"), "a1");
             }},
            {name: "and a second click closes it", run: function () {},
             until: function () { return !taskbar.chooserVisible; },
             verify: function () {
                 taskbar.openPinned("^fixture\\.gamma$", button("fixture.gamma"), "c3");
                 check("a pin of one minimized window restores it", win.last(), "d4 c3 restore");
             }},
            {name: "marks", run: function () {},
             verify: function () {
                 check("running with no count: one dot, as before", markCounts("none"), {bar: 0, dots: 1, rings: 0, pill: false});
                 check("bar, dot, ring", markCounts("oneOfThree"), {bar: 1, dots: 1, rings: 1, pill: false});
                 check("dots before rings", markCounts("fourOfFive"), {bar: 0, dots: 1, rings: 2, pill: true});
                 check("open windows fill the marks first", markCounts("twoOfFive"), {bar: 1, dots: 2, rings: 0, pill: true});
                 check("all minimized: rings", markCounts("allFour"), {bar: 0, dots: 0, rings: 3, pill: true});
                 check("a popup's button: the bar only", markCounts("popupOnly"), {bar: 1, dots: 0, rings: 0, pill: false});
                 check("all minimized: textSubtle", same(sample("allFour").foreground, Theme.textSubtle), true);
                 check("some minimized: textMuted", same(sample("fourOfFive").foreground, Theme.textMuted), true);
             }},
            {name: "Alt+Tab", run: function () {},
             until: function () { return tiles().length === 4; },
             verify: function () {
                 const t = tiles();
                 check("the minimize badge on the minimized tiles only", t.map(tile => badges(tile, "minimize-2")), [0, 0, 1, 1]);
                 check("the workspace badge where the window goes back to, when that is another one",
                       t.map(tile => badges(tile, "layers")), [0, 1, 1, 0]);
                 check("a minimized icon is textSubtle until it is selected", [same(tileIcon(t[3]), Theme.textSubtle),
                       same(tileIcon(t[2]), Theme.text), same(tileIcon(t[0]), Theme.textMuted)], [true, true, true]);
                 check("screen readers hear it", [t[2].Accessible.name, t[0].Accessible.name], ["Gamma, minimized", "Alpha one"]);
                 check("the caption", caption(), [" · Workspace 3 · Minimized"]);
                 check("what each caption adds", card.rows.map(row => card.placeText(row)),
                       ["", " · Workspace 4", " · Workspace 3 · Minimized", " · Minimized"]);
             }},
            {name: "Alt+Tab on a window minimized from this workspace", run: function () { card.selectedAddress = "0xb2"; },
             verify: function () { check("the caption", caption(), [" · Minimized"]); }},
            {name: "Alt+Tab on an open window here", run: function () { card.selectedAddress = "0xa1"; },
             verify: function () { check("no caption", caption(), []); }}
        ];
        next();
    }
    Timer { interval: 60000; running: true; onTriggered: { console.log("FAIL the scenario did not finish"); Qt.exit(2); } }
}
