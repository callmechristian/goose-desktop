import QtQuick
import Quickshell
import "goose-style"
import "Minimized.js" as Minimized

// For tests/test_dock_minimized_ui.py (the shell's own files are copied beside it): the real DesktopDock, with its
// real models in test mode, in a FloatingWindow of a real Quickshell (offscreen), on fake windows: there is no Hyprland
// here. The background apps slot sits in the left island, after the workspaces; the minimized windows' slot is at the
// end of the center island, newest first, with "+N" and its chooser when they do not all fit; and on a narrow screen
// the running apps give up their slots before the minimized windows do. A click's window and focus go to
// `activated`, the way shell.qml's focusWindow() gets them, and each minimize or restore it would dispatch is logged
// as a LUA line for the test to run under Lua. An open popover or chooser is moved with its island and slot (the
// popup's anchor is told: its `anchoring` signal is counted), a switch of workspace closes the chooser and changes the
// slot's windows, Enter and Escape in the chooser, and the left island's smart-hide wiring (a PanelReveal bound as
// shell.qml binds it) keeps that island up while the background popover is open. Logs PASS and FAIL lines, then ALL PASSED or FAILED n.
FloatingWindow {
    id: win
    visible: true
    implicitWidth: 1500
    implicitHeight: 300
    color: "#101214"

    property int failures: 0
    readonly property var two: ({id: 2, name: "2", active: true})
    readonly property var other: ({id: 3, name: "3", active: false})
    readonly property var hidden: ({id: -98, name: "special:goose-minimized"})
    function tag(seq, home) { return "goose-minimized:" + seq + ":" + home + ":HDMI-A-1:-1748:377:924:624:0:0:d:0"; }
    // A window as Quickshell has it (see dock_minimized.qml): an object with a class, a workspace and tags.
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
    FakeWindow { id: term; address: "a1"; app: "foot"; title: "Terminal"; workspace: win.two }
    FakeWindow { id: alpha; address: "a2"; app: "fixture.alpha"; title: "Alpha"; workspace: win.two }
    FakeWindow { id: beta; address: "a3"; app: "fixture.beta"; title: "Beta"; workspace: win.two }
    FakeWindow { id: gamma; address: "a4"; app: "fixture.gamma"; title: "Gamma"; workspace: win.two }
    FakeWindow { id: delta; address: "a5"; app: "fixture.delta"; title: "Delta"; workspace: win.two }
    FakeWindow { id: m1; address: "b1"; app: "fixture.alpha"; title: "First minimized"; workspace: win.hidden; tags: [win.tag(11, "w2")] }
    FakeWindow { id: m2; address: "b2"; app: "fixture.beta"; title: "Second minimized"; workspace: win.hidden; tags: [win.tag(14, "w2")] }
    FakeWindow { id: m3; address: "b3"; app: "fixture.gamma"; title: "Third minimized"; workspace: win.hidden; tags: [win.tag(12, "w2")] }
    FakeWindow { id: m4; address: "b4"; app: "fixture.delta"; title: "Fourth minimized"; workspace: win.hidden; tags: [win.tag(15, "w2")] }
    FakeWindow { id: m5; address: "b5"; app: "fixture.alpha"; title: "Fifth minimized"; workspace: win.hidden; tags: [win.tag(13, "w2")] }
    FakeWindow { id: m6; address: "b6"; app: "fixture.beta"; title: "Sixth minimized"; workspace: win.hidden; tags: [win.tag(16, "w2")] }
    FakeWindow { id: away; address: "c1"; app: "fixture.away"; title: "Minimized from workspace 3"; workspace: win.hidden; tags: [win.tag(17, "w3")] }
    property var activated: []
    property var opened: []
    // How many times each popup's anchor was recomputed (Quickshell's PopupAnchor.anchoring), and a note kept between steps.
    property int backgroundAnchorings: 0
    property int chooserAnchorings: 0
    property var memo: ({})
    readonly property var everyone: [term, alpha, beta, gamma, delta, m1, m2, m3, m4, m5, m6, away]

    readonly property var steam: ({key: "scope:steam", name: "Steam", icon: "steam", desktop: "steam.desktop", kind: "app",
        unit: "x.scope", procs: 17, mem: 1073741824, since: 1759700000, subtitle: "No window · 1.0 GB", quit: "steam", open: "desktop",
        tray_hint: ["steam", "Steam"]})

    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }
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
    function last() { return activated.length > 0 ? activated[activated.length - 1] : ""; }
    function snapshot(apps) { feed.receive(JSON.stringify({type: "apps", seq: 1, apps: apps})); }
    // The slot's buttons, left to right.
    function slotButtons() {
        return findAll(slot, item => (item.badgeIcon === "minimize-2" || item.objectName === "minimizedOverflow") && item.visible)
            .sort((a, b) => a.mapToItem(slot, 0, 0).x - b.mapToItem(slot, 0, 0).x);
    }
    function chooserRows() {
        return findAll(slot, item => item.focusedWindow !== undefined && item.minimized !== undefined && item.visible)
            .sort((a, b) => a.index - b.index);
    }
    function popupOf(root) { return findAll(root, item => item.anchor !== undefined && item.grabFocus !== undefined)[0]; }
    // The popup card's left edge and its centre, in the dock's coordinates: the anchor's item plus the rect, less the
    // card's half width (the background card; the chooser is measured by its centre).
    function anchorCentre(popup) { return popup.anchor.item.mapToItem(dock, 0, 0).x + popup.anchor.rect.x; }
    function chooserList() { return findAll(slot, item => item.keyNavigationEnabled === true)[0]; }
    function enterVerb() { return findAll(slot, item => item.keys === "Enter" && item.label !== undefined)[0].label; }
    function heading() { return findAll(slot, item => item.text === "Minimized windows" && item.font !== undefined)[0]; }
    // Whether `item` sits inside `island` (its geometry in the dock's).
    function inside(item, island) {
        const at = item.mapToItem(dock, 0, 0);
        return at.x >= island.x && at.x + item.width <= island.x + island.width + 0.5
            && at.y >= island.y && at.y + item.height <= island.y + island.height + 0.5;
    }
    function dividersIn(island) {
        return findAll(island, item => item.implicitWidth === Theme.hairline && item.visible && item.color !== undefined
            && Qt.colorEqual(item.color, Theme.line)).length;
    }
    function runningButtons() { return findAll(dock.mainSurface, item => item.applicationIcon === true && item.running === true
                                              && item.badgeIcon === "" && item.appId.indexOf("fixture.") === 0 && item.visible); }

    QtObject {
        id: notificationStub
        property bool quiet: false
        property string reason: ""
        property bool presentation: false
        property bool manualQuiet: false
        property bool viewing: false
        property var entries: []
        signal invokeFinished(int id, string action, string result)
        function refresh() {}
        function toggle() {}
        function dismiss(id) {}
    }
    BackgroundAppsModel {
        id: feed
        testMode: true
    }
    DesktopUtilitiesModel {
        id: utilities
        watchEnabled: false
    }
    CalendarAgendaModel { id: agenda }

    // The reveals shell.qml binds to the dock's popup flags (smart-hide: the island stays up while a popup is open).
    PanelReveal {
        id: leftReveal
        mode: "app-maximized"
        popupOpen: dock.workspacePopupOpen
        panelHovered: dock.workspaceHovered
    }
    PanelReveal {
        id: centerReveal
        mode: "app-maximized"
        popupOpen: dock.mainPopupOpen
        panelHovered: dock.mainHovered
    }
    DesktopDock {
        id: dock
        y: 120
        width: 1500
        height: implicitHeight
        utilities: utilities
        notifications: notificationStub
        calendar: agenda
        backgroundApps: feed
        workspaces: [win.two, win.other]
        currentWorkspace: win.two
        windows: Minimized.dockWindows([term, alpha, beta, gamma, delta], win.two)
        focusedAddress: "a2"
        timeText: "23:42"
        dateHint: "Monday, 28 September 2026"
        onActivateWindow: (window, focused) => {
            const action = Minimized.dockAction(window, focused);
            win.activated = win.activated.concat([window.address + " " + (focused || "-") + " " + action]);
            const call = Minimized.luaCall(action, window.address);
            if (call !== "")
                console.log("LUA " + action + " " + call);
        }
    }
    // Found once the dock is up (not a binding: the search reads every child, which nothing may depend on).
    property Item slot: null
    property Item background: null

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

    // The dock's windows as shell.qml gives them: this workspace's and the ones minimized from it.
    function windowsWith(minimized, apps) { return Minimized.dockWindows((apps || [term, alpha, beta, gamma, delta]).concat(minimized), win.two); }

    Component.onCompleted: {
        slot = findAll(dock, item => item.objectName === "minimizedWindows")[0];
        background = findAll(dock, item => item.objectName === "backgroundApps")[0];
        popupOf(background).anchor.anchoring.connect(function () { win.backgroundAnchorings++; });
        popupOf(slot).anchor.anchoring.connect(function () { win.chooserAnchorings++; });
        steps = [
            {name: "nothing is minimized and nothing runs in the background", run: function () {},
             until: function () { return win.slot !== null && win.background !== null; },
             verify: function () {
                 check("no minimized slot", [slot.shown, slot.visible, dock.mainSurface.visible], [false, false, true]);
                 check("no background slot", [background.shown, background.visible], [false, false]);
                 check("one divider in the center island (pins | running apps), none in the left beyond the workspaces",
                       [dividersIn(dock.mainSurface), dividersIn(dock.workspaceSurface)], [1, 1]);
                 check("no popup open", [dock.workspacePopupOpen, dock.mainPopupOpen, dock.popupOpen], [false, false, false]);
             }},
            {name: "Steam runs without a window", run: function () { snapshot([win.steam]); },
             until: function () { return background.shown; },
             verify: function () {
                 check("the slot is in the left island, after the workspaces", [background.visible, inside(background, dock.workspaceSurface),
                       inside(background, dock.mainSurface)], [true, true, false]);
                 const workspaces = findAll(dock.workspaceSurface, item => item.toggles === true && item.label === "3")[0];
                 check("to the right of the last workspace button", background.mapToItem(dock, 0, 0).x
                       > workspaces.mapToItem(dock, 0, 0).x + workspaces.width, true);
                 check("with a divider before it (goose | workspaces | background)", dividersIn(dock.workspaceSurface), 2);
                 check("level with the other buttons", [background.mapToItem(dock, 0, 0).y, background.height],
                       [dock.mainSurface.y + dock.islandPadding, dock.controlSize]);
             }},
            {name: "its popover keeps the left island up, not the center", run: function () {
                 leftReveal.revealed = true;
                 win.memo = {t: Date.now()};
                 background.openPopover();
             },
             until: function () { return background.popupVisible && Date.now() - win.memo.t > 450; },
             verify: function () {
                 check("the left island's popup flag", [dock.workspacePopupOpen, dock.mainPopupOpen, dock.statusPopupOpen, dock.popupOpen],
                       [true, false, false, true]);
                 check("so its smart-hide reveal is interacting, and stays up past the hide delay, the center one is not",
                       [leftReveal.interacting, leftReveal.revealed, centerReveal.interacting], [true, true, false]);
                 background.closePopover(false);
             }},
            {name: "and it hides again once the popover is closed", run: function () {},
             until: function () { return !leftReveal.revealed; },
             verify: function () { check("the reveal hides", [leftReveal.interacting, leftReveal.revealed], [false, false]); }},
            {name: "its card does not hang past the island's left edge", run: function () { background.openPopover(); },
             until: function () { return background.popupVisible; },
             verify: function () {
                 const panel = findAll(background, item => item.menuOpen !== undefined)[0];
                 const left = anchorCentre(popupOf(background)) - panel.width / 2 + (background.mapToItem(dock, 0, 0).x
                     - popupOf(background).anchor.item.mapToItem(dock, 0, 0).x);
                 check("the card is wider than twice the slot's distance from the island's edge", panel.width / 2
                       > background.mapToItem(dock, 0, 0).x - dock.workspaceSurface.x, true);
                 check("its left edge is the island's", Math.abs(left - dock.workspaceSurface.x) < 1, true);
                 win.memo = {slotX: background.mapToItem(dock, 0, 0).x, anchorings: win.backgroundAnchorings};
             }},
            {name: "and it follows a workspace appearing", run: function () {
                 dock.workspaces = [win.two, win.other, {id: 4, name: "4", active: false}];
             },
             until: function () { return win.backgroundAnchorings > win.memo.anchorings; },
             verify: function () {
                 const panel = findAll(background, item => item.menuOpen !== undefined)[0];
                 const left = anchorCentre(popupOf(background)) - panel.width / 2 + (background.mapToItem(dock, 0, 0).x
                     - popupOf(background).anchor.item.mapToItem(dock, 0, 0).x);
                 check("the slot moved right", background.mapToItem(dock, 0, 0).x > win.memo.slotX + 1, true);
                 check("the popup's anchor was recomputed, still in the left island", [background.popupVisible, inside(background, dock.workspaceSurface)],
                       [true, true]);
                 check("and the card is no further left than the island (it is centred again: the slot is far enough in now)",
                       [left >= dock.workspaceSurface.x - 0.5, background.cardShift], [true, 0]);
                 background.closePopover(false);
                 dock.workspaces = [win.two, win.other];
             }},
            {name: "one window is minimized", run: function () { dock.windows = win.windowsWith([m1, away]); },
             until: function () { return slot.shown; },
             verify: function () {
                 const buttons = slotButtons();
                 check("one button for this workspace's window, the other workspace's is not here", buttons.map(b => b.hint),
                       ["First minimized · Minimized · Click to restore"]);
                 check("in the center island, at its end, after the running apps", [inside(slot, dock.mainSurface), inside(slot, dock.workspaceSurface),
                       slot.mapToItem(dock, 0, 0).x > runningButtons()[runningButtons().length - 1].mapToItem(dock, 0, 0).x], [true, false, true]);
                 check("behind a divider", dividersIn(dock.mainSurface), 2);
                 check("40px like the other buttons", [buttons[0].width, buttons[0].height, slot.height], [Theme.controlLg, Theme.controlLg, Theme.controlLg]);
                 check("a ring, the glyph and a fainter icon", [buttons[0].minimizedCount, buttons[0].allMinimized, buttons[0].badgeIcon,
                       buttons[0].contentOpacity < 1], [1, true, "minimize-2", true]);
                 buttons[0].previewState = "hover";
                 check("hovered, its icon is at full strength: it will restore", buttons[0].contentOpacity, 1);
                 buttons[0].previewState = "";
                 check("no \"+N\"", findAll(slot, item => item.objectName === "minimizedOverflow" && item.visible).length, 0);
                 check("the running apps keep their buttons (and their marks)", runningButtons().length, 4);
             }},
            {name: "a click restores it", run: function () { slotButtons()[0].clicked(); },
             verify: function () { check("restore, with the focus the dock has", win.last(), "b1 a2 restore"); }},
            {name: "three are minimized: newest first", run: function () { dock.windows = win.windowsWith([m1, m2, m3]); },
             until: function () { return slotButtons().length === 3; },
             verify: function () {
                 check("by the order they were minimized", slotButtons().map(b => b.hint), [
                     "Second minimized · Minimized · Click to restore", "Third minimized · Minimized · Click to restore",
                     "First minimized · Minimized · Click to restore"]);
             }},
            {name: "six are minimized: the last button is +N", run: function () { dock.windows = win.windowsWith([m1, m2, m3, m4, m5, m6]); },
             until: function () { return slotButtons().length === 4; },
             verify: function () {
                 const buttons = slotButtons();
                 check("three windows, newest first", buttons.slice(0, 3).map(b => b.hint), [
                     "Sixth minimized · Minimized · Click to restore", "Fourth minimized · Minimized · Click to restore",
                     "Second minimized · Minimized · Click to restore"]);
                 check("then the rest behind +3", [buttons[3].objectName, buttons[3].label, buttons[3].hint], ["minimizedOverflow", "+3",
                       "3 more minimized · Fifth minimized, Third minimized, First minimized · Click to choose"]);
                 check("+N carries the minimize glyph too", [buttons[3].badgeIcon, buttons[3].running], ["minimize-2", false]);
                 // The corner pill must not cover the digit: the digits (0.72 em tall, centred in the label) start below its ring.
                 const label = findAll(buttons[3], item => item.text === "+3" && item.contentHeight !== undefined)[0];
                 const pill = findAll(buttons[3], item => item.cut !== undefined)[0];
                 check("the +3 stays whole under the badge", [!!label && !!pill && label.visible && pill.visible,
                       !!label && !!pill && label.mapToItem(null, 0, label.height / 2).y - 0.36 * label.font.pixelSize >= pill.mapToItem(null, 0, pill.height).y],
                       [true, true]);
                 check("it fits the island", inside(slot, dock.mainSurface), true);
                 check("the running apps lose nothing yet", runningButtons().length, 4);
             }},
            {name: "+N opens the chooser", run: function () { slotButtons()[3].clicked(); },
             until: function () { return slot.chooserVisible && chooserRows().length === 3; },
             verify: function () {
                 check("the center island's popup flag", [dock.mainPopupOpen, dock.workspacePopupOpen, dock.popupOpen], [true, false, true]);
                 check("the three that did not fit, newest first", chooserRows().map(r => r.text),
                       ["Fifth minimized", "Third minimized", "First minimized"]);
                 check("all minimized: the glyph", chooserRows().map(r => r.minimized), [true, true, true]);
                 check("Enter restores", enterVerb(), "Restore");
                 check("its heading", heading() !== undefined, true);
                 check("the button is held", slotButtons()[3].held, true);
             }},
            {name: "the open chooser follows the center island when it moves", run: function () {
                 win.memo = {slotX: slot.mapToItem(dock, 0, 0).x, anchorings: win.chooserAnchorings};
                 dock.width = 1400;
             },
             until: function () { return win.chooserAnchorings > win.memo.anchorings; },
             verify: function () {
                 const button = slotButtons()[3];
                 check("the dock is narrower: the center island and the slot moved left", slot.mapToItem(dock, 0, 0).x < win.memo.slotX - 1, true);
                 check("the chooser is still open", slot.chooserVisible, true);
                 check("and centred over +N where it is now", Math.abs(anchorCentre(popupOf(slot))
                       - (button.mapToItem(dock, 0, 0).x + button.width / 2)) < 1, true);
                 dock.width = 1500;
             }},
            {name: "choosing a row restores that window", run: function () { chooserRows()[1].clicked(); },
             until: function () { return !slot.chooserVisible; },
             verify: function () {
                 check("restore", win.last(), "b3 a2 restore");
                 check("the flag drops", dock.mainPopupOpen, false);
             }},
            {name: "Enter restores the lit row", run: function () { slotButtons()[3].clicked(); },
             until: function () { return slot.chooserVisible && chooserRows().length === 3; },
             verify: function () {
                 chooserList().currentIndex = 2;
                 popupOf(slot).chooseCurrent();
             }},
            {name: "the chooser is closed by it", run: function () {},
             until: function () { return !slot.chooserVisible; },
             verify: function () { check("restore, the lit row's window", win.last(), "b1 a2 restore"); }},
            {name: "Escape closes the chooser", run: function () { slotButtons()[3].clicked(); },
             until: function () { return slot.chooserVisible; },
             verify: function () { popupOf(slot).dismiss(); }},
            {name: "closed by Escape", run: function () {},
             until: function () { return !slot.chooserVisible; },
             verify: function () { check("nothing restored, nothing open", [win.last(), dock.mainPopupOpen], ["b1 a2 restore", false]); }},
            {name: "a switch of workspace closes the chooser and changes the slot", run: function () { slotButtons()[3].clicked(); },
             until: function () { return slot.chooserVisible; },
             verify: function () {
                 dock.currentWorkspace = win.other;
                 dock.windows = Minimized.dockWindows(win.everyone, win.other);
             }},
            {name: "on workspace 3", run: function () {},
             until: function () { return !slot.chooserVisible && slotButtons().length === 1; },
             verify: function () {
                 check("only the window minimized from workspace 3", slotButtons().map(b => b.hint),
                       ["Minimized from workspace 3 · Minimized · Click to restore"]);
                 check("the flag dropped, no +N", [dock.mainPopupOpen, findAll(slot, item => item.objectName === "minimizedOverflow" && item.visible).length],
                       [false, 0]);
                 dock.currentWorkspace = win.two;
                 dock.windows = win.windowsWith([m1, m2, m3, m4, m5, m6]);
             }},
            {name: "back on workspace 2", run: function () {},
             until: function () { return slotButtons().length === 4; },
             verify: function () { check("its six windows again", slotButtons().length, 4); }},
            {name: "a second click on +N closes the chooser", run: function () { slotButtons()[3].clicked(); },
             until: function () { return slot.chooserVisible; },
             verify: function () { slotButtons()[3].clicked(); }},
            {name: "closed again", run: function () {},
             until: function () { return !slot.chooserVisible; },
             verify: function () { check("closed", dock.mainPopupOpen, false); }},
            {name: "the chooser closes when its windows go", run: function () { slotButtons()[3].clicked(); },
             until: function () { return slot.chooserVisible; },
             verify: function () { dock.windows = win.windowsWith([m1, m2]); }},
            {name: "two left", run: function () {},
             until: function () { return !slot.chooserVisible && slotButtons().length === 2; },
             verify: function () { check("both as buttons, no +N", slotButtons().map(b => b.label), ["", ""]); }},
            {name: "wide first", run: function () {
                 dock.windows = win.windowsWith([m1, m2, m3, m4, m5, m6]);
                 dock.width = 1500;
             },
             until: function () { return slotButtons().length === 4; },
             verify: function () {
                 const wide = [runningButtons().length, slotButtons().length];
                 check("wide: all four apps and four minimized buttons", wide, [4, 4]);
             }},
            {name: "narrowing", run: function () {
                 // Room for the pins, one divider, the slot (4 buttons) and a little of the rest.
                 const status = dock.statusSurface.width;
                 dock.width = Math.round(2 * dock.edgeClearance + dock.workspaceSurface.width + status
                     + 2 * dock.edgeClearance + 2 * dock.islandPadding + 5 * dock.controlSize + 4 * dock.itemGap
                     + dock.dividerSpan + 4 * dock.controlSize + 3 * dock.itemGap + 20);
             },
             until: function () { return runningButtons().length < 4; },
             verify: function () {
                 check("the minimized slot keeps its four buttons", slotButtons().length, 4);
                 check("the running apps are fewer", runningButtons().length < 4, true);
                 check("no overlap: the center island is between its neighbours", [dock.mainSurface.x >= dock.workspaceSurface.x + dock.workspaceSurface.width,
                       dock.mainSurface.x + dock.mainSurface.width <= dock.statusSurface.x], [true, true]);
                 check("and holds the slot", inside(slot, dock.mainSurface), true);
             }},
            {name: "even narrower: the slot shrinks last", run: function () {
                 dock.width = Math.round(2 * dock.edgeClearance + dock.workspaceSurface.width + dock.statusSurface.width
                     + 2 * dock.edgeClearance + 2 * dock.islandPadding + 5 * dock.controlSize + 4 * dock.itemGap
                     + dock.dividerSpan + 2 * dock.controlSize + dock.itemGap + 4);
             },
             until: function () { return slotButtons().length === 2; },
             verify: function () {
                 check("the running apps are gone, the minimized windows are two buttons, the last of them +N",
                       [runningButtons().length, slotButtons().map(b => b.label)], [0, ["", "+5"]]);
                 check("inside the island", inside(slot, dock.mainSurface), true);
             }},
            {name: "room for one button", run: function () {
                 dock.width = Math.round(2 * dock.edgeClearance + dock.workspaceSurface.width + dock.statusSurface.width
                     + 2 * dock.edgeClearance + 2 * dock.islandPadding + 5 * dock.controlSize + 4 * dock.itemGap
                     + dock.dividerSpan + dock.controlSize + 4);
             },
             until: function () { return slotButtons().length === 1 && slotButtons()[0].objectName === "minimizedOverflow"; },
             verify: function () {
                 const only = slotButtons()[0];
                 check("the slot is +6 alone, still marked as minimized, and says there is nothing before it",
                       [only.label, only.badgeIcon, only.hint],
                       ["+6", "minimize-2", "6 minimized · Sixth minimized, Fourth minimized, Second minimized, … · Click to choose"]);
             }},
            {name: "no room at all", run: function () {
                 dock.width = Math.round(2 * dock.edgeClearance + dock.workspaceSurface.width + dock.statusSurface.width
                     + 2 * dock.edgeClearance + 2 * dock.islandPadding + 5 * dock.controlSize + 4 * dock.itemGap);
             },
             until: function () { return !slot.visible; },
             verify: function () {
                 check("only the pins show", [slot.visible, runningButtons().length], [false, 0]);
                 dock.width = 1500;
             }}
        ];
        next();
    }
    Timer { interval: 90000; running: true; onTriggered: { console.log("FAIL the scenario did not finish"); Qt.exit(2); } }
}
