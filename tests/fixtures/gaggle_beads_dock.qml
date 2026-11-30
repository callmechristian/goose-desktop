import QtQuick
import Quickshell
import "goose-style"
import "Minimized.js" as Minimized
import "GaggleBeads.js" as Beads

// For tests/test_gaggle_beads_ui.py (the shell's own files are copied beside it): the real DesktopDock with the
// Messenger beads slot and the real input regions, in a FloatingWindow of a real Quickshell (offscreen), the model in test
// mode (no network: the fixture hands it the core's list) on fake windows. There is no Hyprland here.
//
// What it checks: no conversation is no size and no input; the beads are centred in the free space between the
// left and the center island and never touch an island, whatever the width, the workspaces and the running apps
// do (a sweep); up to five beads then "+N" and the room giving up beads for "+N"; the ring, the mark and the
// fading of a bead; the hover card (after a short delay, on the hovered bead only, never on "+N", with an
// empty input mask and no grab; gone with the dock or the pointer); a click (the model is asked to open it, and
// Messenger's window is brought forward at once, or once it appears within five seconds, or not at all); the
// input regions (a plain circle for each drawn place and nothing else, the same hovered or not, and no x anywhere); the
// right-click menu (its rows for a person with and without news, a belled and a quiet group, one bubble and several, the
// request each row makes, closing never opens, the core out of reach, a game while it is open); the game, fullscreen-app and released-mouse
// modes through the same PanelReveal binding shell.qml uses. A sentinel line is in the data: it must not reach
// the log. Logs PASS and FAIL lines, then ALL PASSED or FAILED n.
FloatingWindow {
    id: win
    visible: true
    implicitWidth: 1920
    implicitHeight: 200
    color: "#101214"

    property int failures: 0
    readonly property var two: ({id: 2, name: "2", active: true})
    readonly property string sentinel: "SENTINEL-the-words-of-a-message-9d1c"
    property var focused: []
    property var asks: []
    property var memo: ({})

    component FakeWindow: QtObject {
        property string address: ""
        property string app: ""
        property string title: ""
        property var workspace: win.two
        property var wayland: null
        readonly property var lastIpcObject: ({address: "0x" + address, class: app, initialClass: app, initialTitle: title, mapped: true, hidden: false,
                                               workspace: {id: workspace.id, name: workspace.name}})
    }
    FakeWindow { id: term; address: "a1"; app: "foot" }
    FakeWindow { id: gaggleWindow; address: "g1"; app: "gaggle" }
    FakeWindow { id: popoutWindow; address: "p1"; app: "gaggle"; title: "gaggle-popout:person:1" }
    FakeWindow { id: popoutWindow8; address: "p8"; app: "gaggle"; title: "gaggle-popout:person:8" }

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

    // The core's answer for `n` conversations: a mix of news, a mention, a reaction and quiet fading ones.
    function item(i, over) {
        return Object.assign({key: "person:" + i, type: "person", person_id: i, name: "Person Number " + i, networks: ["whatsapp"],
                              news: true, unread: i, mentions: 0, reactions: 0, last_at: "2026-11-05T12:06:00Z",
                              last: {from_me: false, text: i === 1 ? win.sentinel : "line " + i, at: "2026-11-05T12:06:00Z"}}, over || {});
    }
    function core(n, over) {
        const items = [];
        for (let i = 1; i <= n; ++i)
            items.push(item(i, over ? over(i) : null));
        return {rev: "r" + n + "-" + Math.random().toString(16).slice(2, 6), items: items};
    }
    // A fresh start: the core's list in the core's order (the model keeps its own order across lists, `keep` tests that).
    function feed(n, over) { beads.clear(); beads.receive(core(n, over)); }
    function keep(n, over) { beads.receive(core(n, over)); }
    function workspaces(n) {
        const list = [];
        for (let i = 1; i <= n; ++i)
            list.push({id: i, name: String(i), active: i === 2});
        return list;
    }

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
    BackgroundAppsModel { id: feedApps; testMode: true }
    DesktopUtilitiesModel { id: utilities; watchEnabled: false }
    CalendarAgendaModel { id: agenda }
    GaggleBeadsModel {
        id: beads
        testMode: true
        watchMs: 900
        popoutWatchMs: 900
        watchStepMs: 50
        windows: [term]
        onFocusWindowRequested: window => win.focused = win.focused.concat([window.address])
        onAsked: what => win.asks = win.asks.concat([what])
    }
    // The reveal shell.qml binds for the beads, driven by the mode the test sets.
    PanelReveal {
        id: beadsReveal
        mode: "normal"
        panelHovered: dock.beadsHovered
    }
    DesktopDock {
        id: dock
        y: 60
        width: 1920
        height: implicitHeight
        utilities: utilities
        notifications: notificationStub
        calendar: agenda
        backgroundApps: feedApps
        beads: beads
        beadsVisible: beadsReveal.panelVisible
        workspaces: win.workspaces(4)
        currentWorkspace: win.two
        windows: Minimized.dockWindows([term], win.two)
        focusedAddress: "a1"
        timeText: "12:07"
        dateHint: "Thursday, 5 November 2026"
    }
    // The six input regions shell.qml cuts the panel window's mask from.
    GaggleBeadRegion { id: r0; place: 0; strip: dock.beadsSurface; active: beadsReveal.panelVisible }
    GaggleBeadRegion { id: r1; place: 1; strip: dock.beadsSurface; active: beadsReveal.panelVisible }
    GaggleBeadRegion { id: r2; place: 2; strip: dock.beadsSurface; active: beadsReveal.panelVisible }
    GaggleBeadRegion { id: r3; place: 3; strip: dock.beadsSurface; active: beadsReveal.panelVisible }
    GaggleBeadRegion { id: r4; place: 4; strip: dock.beadsSurface; active: beadsReveal.panelVisible }
    GaggleBeadRegion { id: r5; place: 5; strip: dock.beadsSurface; active: beadsReveal.panelVisible }
    readonly property var regions: [r0, r1, r2, r3, r4, r5]

    readonly property var slot: dock.beadsSurface
    function drawn() {
        return regions.filter(r => r.width > 0);
    }
    function beadItems() {
        return findAll(slot, item => item.hidden !== undefined && item.ringed !== undefined && item.interactive === true)
            .sort((a, b) => a.mapToItem(dock, 0, 0).x - b.mapToItem(dock, 0, 0).x);
    }
    function left() { return dock.workspaceSurface.x + dock.workspaceSurface.width; }
    function right() { return dock.mainSurface.x; }
    // Whether the slot sits between the islands with a window gap to each (when it has any size).
    function clear() {
        if (slot.width <= 0)
            return true;
        return slot.x >= left() + dock.edgeClearance - 0.5 && slot.x + slot.width <= right() - dock.edgeClearance + 0.5;
    }
    function centred() {
        const room = dock.beadsRoom, free = left() + dock.edgeClearance;
        return Math.abs((slot.x + slot.width / 2) - (free + room / 2)) < 1;
    }
    function rowsOf() {
        return findAll(slot.overflowPopup, item => item.objectName === "overflowRow" && item.title !== undefined && item.bead !== undefined && item.bead !== null)
            .sort((a, b) => a.mapToItem(null, 0, 0).y - b.mapToItem(null, 0, 0).y);
    }
    // The rows of the open bubble menu (ids in order), the row with an id, and whether it can act.
    function menuRows() {
        return findAll(slot.menuWindow, item => typeof item.objectName === "string" && item.objectName.indexOf("beadMenu_") === 0)
            .sort((a, b) => a.mapToItem(null, 0, 0).y - b.mapToItem(null, 0, 0).y);
    }
    function menuIds() { return menuRows().map(r => r.objectName.substring(9)); }
    function menuRow(id) { return menuRows().filter(r => r.objectName === "beadMenu_" + id)[0]; }
    function menuNotes() { return findAll(slot.menuWindow, item => item.objectName === "beadMenuNote").map(r => r.text); }
    function previewOf() { return findAll(slot, item => item.words !== undefined && item.grabFocus !== undefined)[0]; }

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
            {name: "nothing is active", run: function () {},
             until: function () { return slot !== null; },
             verify: function () {
                 check("no places, no size, not shown", [slot.places, slot.width, slot.shown, slot.visible], [0, 0, false, false]);
                 check("no input at all", win.regions.map(r => r.width), [0, 0, 0, 0, 0, 0]);
                 check("no hover", [dock.beadsHovered, dock.beadsPlaces], [false, 0]);
                 check("the islands are where they were (the beads take nothing from them)", [dock.workspaceSurface.visible, dock.mainSurface.visible], [true, true]);
             }},
            {name: "three conversations are active", run: function () { win.feed(3); },
             until: function () { return slot.places === 3; },
             verify: function () {
                 check("three beads, 44 wide each with 10 between", [slot.width, slot.height], [3 * 44 + 2 * 10, 44]);
                 check("shown", [slot.shown, slot.visible], [true, true]);
                 check("between the islands, a window gap to each", win.clear(), true);
                 check("centred in the free space", win.centred(), true);
                 check("level with the islands' middle", Math.abs((slot.y + slot.height / 2) - (dock.workspaceSurface.y + dock.workspaceSurface.height / 2)) < 0.5, true);
                 check("the left island does not reach the beads", dock.workspaceSurface.x + dock.workspaceSurface.width < slot.x, true);
                 check("an input circle for each, none for the others", win.regions.map(r => r.width > 0), [true, true, true, false, false, false]);
                 const first = win.regions[0];
                 check("the first circle is the first bead and its ring, round (the region's integers)",
                       [Math.abs(first.x - (slot.x - 4)) <= 1, first.width, first.height, first.radius],
                       [true, 52, 52, 26]);
                 check("every circle lies between the islands", win.drawn().every(r => r.x >= win.left() && r.x + r.width <= win.right()), true);
                 const beadList = win.beadItems();
                 check("three bead items, none the +N", [beadList.length, beadList.filter(b => b.overflow).length], [3, 0]);
                 check("ring and mark follow the data", beadList.map(b => [b.ringed, b.mark ? b.mark.text : ""]), [[true, "1"], [true, "2"], [true, "3"]]);
             }},
            {name: "nine are active: five beads and +4", run: function () { win.feed(9); },
             until: function () { return slot.places === 6; },
             verify: function () {
                 const beadList = win.beadItems();
                 check("six places", [slot.plan.beads, slot.plan.hidden, slot.places, slot.width], [5, 4, 6, 6 * 44 + 5 * 10]);
                 check("the last one is +4", [beadList[5].overflow, beadList[5].hidden], [true, 4]);
                 check("centred and clear", [win.centred(), win.clear()], [true, true]);
                 check("six circles", win.regions.map(r => r.width > 0), [true, true, true, true, true, true]);
                 check("+4 stands for many: no bead of its own", slot.itemAt(5), null);
                 check("the four it hides are the last four, in order", slot.hiddenItems.map(i => i.key), ["person:6", "person:7", "person:8", "person:9"]);
             }},
            {name: "a sweep: widths, workspaces and running apps never make the beads touch an island", run: function () {},
             verify: function () {
                 const bad = [];
                 const seen = {};
                 for (const width of [2560, 1920, 1600, 1280, 1100, 960, 800, 700, 600]) {
                     for (const count of [1, 4, 6, 9]) {
                         dock.width = width;
                         dock.workspaces = win.workspaces(count);
                         for (const total of [0, 1, 2, 3, 5, 6, 9, 14]) {
                             win.feed(total);
                             const name = width + "px, " + count + " workspaces, " + total + " active";
                             seen[slot.places] = true;
                             if (!win.clear()) bad.push(name + ": touches an island (x " + slot.x + ", width " + slot.width + ")");
                             if (slot.width > 0 && slot.width < dock.beadsRoom && !win.centred()) bad.push(name + ": not centred");
                             if (slot.width > dock.beadsRoom + 0.5) bad.push(name + ": wider than its room");
                             if (total === 0 && (slot.width !== 0 || win.drawn().length !== 0)) bad.push(name + ": size or input with nothing active");
                             if (total > 0 && dock.beadsRoom >= 44 && slot.places === 0) bad.push(name + ": room but no bead");
                             if (win.drawn().length !== slot.places) bad.push(name + ": " + win.drawn().length + " circles for " + slot.places + " places");
                         }
                     }
                 }
                 check("no overlap, always centred, no input without a bead", bad, []);
                 check("the sweep saw 0 places, one alone and the full six", [seen[0], seen[1], seen[6]], [true, true, true]);
                 dock.width = 1920;
                 dock.workspaces = win.workspaces(4);
             }},
            {name: "the room shrinks when workspaces come: beads give way to +N, then it recovers", run: function () { win.feed(6); },
             until: function () { return slot.places === 6; },
             verify: function () {
                 const before = slot.width;
                 let width = 1500;
                 for (; width > 700 && (slot.places === 0 || slot.places >= 6); width -= 10)
                     dock.width = width;
                 check("a narrower dock has fewer places, still clear and centred", [slot.places > 0 && slot.places < 6, win.clear(), slot.width < before], [true, true, true]);
                 check("the rest is behind +N", [slot.plan.hidden > 0, slot.plan.beads + slot.plan.hidden], [true, 6]);
                 check("there is a +N bead where the room gave out", win.beadItems().filter(b => b.overflow).length, 1);
                 dock.width = 1920;
                 check("a wide one is back to six places", slot.places, 6);
             }},
            {name: "ring and mark, and no bubble ever fades", run: function () {
                 beads.clear();
                 beads.receive({rev: "m1", items: [
                     item(1, {news: true, unread: 120}), item(2, {news: true, unread: 0, mentions: 1, quiet: true, type: "group", key: "chat:2", person_id: 0, chat_id: 2}),
                     item(3, {news: true, unread: 0, reactions: 2, reaction_emoji: "🔥"}),
                     item(4, {news: false, unread: 0}), item(5, {news: false, unread: 0, last_at: "2026-11-01T12:06:00Z"})]});
             },
             until: function () { return slot.places === 5; },
             verify: function () {
                 const b = win.beadItems();
                 check("rings for news only", b.map(x => x.ringed), [true, true, true, false, false]);
                 check("marks", b.map(x => x.mark ? x.mark.text : ""), ["99+", "@", "🔥", "", ""]);
                 check("every bubble is fully opaque, however old its last message", b.map(x => x.opacity), [1, 1, 1, 1, 1]);
                 check("accessible names", b.map(x => x.label),
                       ["Person Number 1, 120 unread messages", "Person Number 2, mentions you", "Person Number 3, new reaction",
                        "Person Number 4", "Person Number 5"]);
             }},
            {name: "hovering a bead shows the card after a moment", run: function () {
                 win.feed(4);
                 win.memo = {bead: win.beadItems()[0]};
             },
             until: function () { return slot.places === 4; },
             verify: function () {
                 slot.hoveredBead = win.memo.bead;
                 check("the dock knows the pointer is on a bead", [slot.hovered, dock.beadsHovered], [true, true]);
                 check("no card yet", slot.previewBead, null);
             }},
            {name: "the card", run: function () {},
             until: function () { return slot.previewBead !== null; },
             verify: function () {
                 const preview = win.previewOf();
                 check("it is on the hovered bead", slot.previewBead === win.memo.bead, true);
                 check("visible, with the name, the network and the line", [preview.visible, preview.words.name, preview.words.network, preview.words.line],
                       [true, "Person Number 1", "whatsapp", win.sentinel]);
                 check("no grab and an empty input mask: clicks pass through, no keyboard focus", [preview.grabFocus, preview.mask.item === null,
                       preview.mask.width, preview.mask.height, preview.mask.regions.length], [false, true, 0, 0, 0]);
                 slot.hoveredBead = win.beadItems()[2];
             }},
            {name: "moving to another bead moves the card at once", run: function () {},
             until: function () { return slot.previewBead === win.beadItems()[2]; },
             verify: function () {
                 check("the card follows", [win.previewOf().visible, win.previewOf().words.name], [true, "Person Number 3"]);
                 slot.hoveredBead = null;
             }},
            {name: "leaving hides it at once", run: function () {},
             until: function () { return slot.previewBead === null; },
             verify: function () { check("the card is gone", [win.previewOf().visible, slot.hovered, dock.beadsHovered], [false, false, false]); }},
            {name: "the +N bead has no card", run: function () { win.feed(9); },
             until: function () { return slot.places === 6; },
             verify: function () {
                 slot.hoveredBead = win.beadItems()[5];
                 check("hovered, with no card", [slot.hovered, slot.previewBead], [true, null]);
                 slot.hoveredBead = null;
             }},
            {name: "the card goes with the dock", run: function () {
                 win.feed(4);
                 slot.hoveredBead = win.beadItems()[1];
             },
             until: function () { return slot.previewBead !== null && win.previewOf().visible; },
             verify: function () {
                 beadsReveal.mode = "game-fullscreen";
                 check("a game starts: the strip, the card and the hover are gone at once",
                       [slot.visible, win.previewOf().visible, slot.hovered, slot.previewBead], [false, false, false, null]);
                 check("and the input with them", win.regions.map(r => r.width), [0, 0, 0, 0, 0, 0]);
                 check("but the strip keeps its size, so the screen-edge segments stay where they are", slot.width > 0, true);
                 beadsReveal.mode = "normal";
                 check("and it is back when the game ends", [slot.visible, win.drawn().length], [true, 4]);
             }},
            {name: "a fullscreen app or a released game: hidden until the edge is touched", run: function () { beadsReveal.mode = "app-fullscreen"; },
             until: function () { return !slot.visible; },
             verify: function () {
                 check("hidden, no input", [slot.visible, win.drawn().length], [false, 0]);
                 beadsReveal.edgeHovered = true;
             }},
            {name: "the edge reveals them", run: function () {},
             until: function () { return slot.visible; },
             verify: function () {
                 check("shown, with their input", [slot.visible, win.drawn().length], [true, 4]);
                 beadsReveal.edgeHovered = false;
             }},
            {name: "and they hide again", run: function () {},
             until: function () { return !slot.visible; },
             verify: function () { check("hidden", [slot.visible, win.drawn().length], [false, 0]); beadsReveal.mode = "normal"; }},
            {name: "a click on a bead asks for its pop-out and brings that window forward at once", run: function () {
                 win.feed(3);
                 beads.windows = [term, gaggleWindow, popoutWindow];
                 win.focused = [];
                 win.asks = [];
             },
             until: function () { return slot.places === 3; },
             verify: function () {
                 win.beadItems()[0].clicked();
                 check("the model was asked for the pop-out, and the pop-out's window (not the main one) is focused", [win.asks, win.focused], [["popout"], ["p1"]]);
             }},
            {name: "with no pop-out window, the click waits for it (the main window is not brought forward)", run: function () {
                 beads.windows = [term, gaggleWindow];
                 win.focused = [];
                 win.beadItems()[0].clicked();
             },
             verify: function () { check("nothing focused yet (the main window g1 is there and stays unfocused)", win.focused, []); }},
            {name: "and focuses it when it appears", run: function () { beads.windows = [term, gaggleWindow, popoutWindow]; },
             until: function () { return win.focused.length > 0; },
             verify: function () {
                 check("focused once", win.focused, ["p1"]);
             }},
            {name: "a click with no pop-out window ever gives up after the watch", run: function () {
                 beads.windows = [term];
                 win.focused = [];
                 win.beadItems()[0].clicked();
                 win.memo = {t: Date.now()};
             },
             until: function () { return Date.now() - win.memo.t > 1300; },
             verify: function () {
                 beads.windows = [term, gaggleWindow, popoutWindow];
                 win.memo = {t: Date.now()};
             }},
            {name: "a late window is not focused by an old click", run: function () {},
             until: function () { return Date.now() - win.memo.t > 300; },
             verify: function () { check("no focus", win.focused, []); }},
            {name: "no x: a bubble's region is the plain round bubble and ring, and hover changes nothing", run: function () { win.feed(9); },
             until: function () { return slot.places === 6; },
             verify: function () {
                 const beadList = win.beadItems();
                 const geometry = r => JSON.stringify([r.x, r.y, r.width, r.height, r.radius, r.regions.length]);
                 const before = win.regions.map(geometry);
                 slot.hoveredBead = beadList[1];
                 const hovered = win.regions.map(geometry);
                 slot.hoveredBead = null;
                 check("the regions are the same hovered and not hovered", hovered, before);
                 const pad = slot.hitMargin, size = slot.beadSize;
                 check("each is one circle over the bead and its ring, with no child region",
                       win.regions.map(r => [r.regions.length, r.width, r.height, r.radius]),
                       win.regions.map(() => [0, size + 2 * pad, size + 2 * pad, Math.round((size + 2 * pad) / 2)]));
                 check("no x on any bubble, shown or not", beadList.map(b => [b.closeButton, b.closeShown, b.badgeShown].join()), beadList.map(() => ",,"));
                 check("a bead can be closed (middle click, menu), +N cannot", [beadList[0].closable, beadList[5].closable], [true, false]);
                 check("the panel window is its old height", [dock.islandTop, dock.implicitHeight], [8, 8 + 48 + 14]);
             }},
            {name: "the badge stays while the pointer is on the bubble", run: function () { win.feed(3); slot.hoveredBead = null; },
             until: function () { return slot.places === 3; },
             verify: function () {
                 const first = win.beadItems()[0];
                 slot.hoveredBead = first;
                 const badge = win.findAll(first, i => i.objectName === "beadBadge")[0];
                 check("a mark is drawn on a bubble with news, hovered or not", [first.mark !== null, badge.visible], [true, true]);
                 slot.hoveredBead = null;
             }},
            {name: "closing a bubble asks the core and never opens the chat", run: function () {
                 win.feed(3);
                 beads.windows = [term, gaggleWindow];
                 win.focused = [];
                 win.asks = [];
             },
             until: function () { return slot.places === 3; },
             verify: function () {
                 win.beadItems()[1].closeRequested();
                 check("one close for that bubble, nothing opened, nothing focused", [beads.lastClose, win.asks, win.focused], [{key: "person:2"}, ["close"], []]);
                 check("the bubble stays until the core says so (nothing is removed by the click alone)", slot.places, 3);
                 beads.receive({rev: "after", items: [item(1), item(3)]});
                 check("and it goes with the core's answer", [slot.places, slot.items.map(i => i.key)], [2, ["person:1", "person:3"]]);
             }},
            {name: "the order is stable: a cleared ring moves nothing, a new message moves its bubble to the front", run: function () {
                 win.feed(4);
             },
             until: function () { return slot.places === 4; },
             verify: function () {
                 const keys = () => slot.items.map(i => i.key);
                 check("the core's order at first", keys(), ["person:1", "person:2", "person:3", "person:4"]);
                 // The core now says: person:3 read (no news), the others as before; its own order puts the ringed first.
                 beads.receive({rev: "a", items: [item(1), item(2), item(4), item(3, {news: false, unread: 0})]});
                 check("a ring that cleared did not move its bead, nor did the core's reordering", keys(), ["person:1", "person:2", "person:3", "person:4"]);
                 check("but its ring is off", slot.items[2].news, false);
                 beads.receive({rev: "b", items: [item(4, {last_at: "2026-11-05T12:09:00Z"}), item(1), item(2), item(3, {news: false, unread: 0})]});
                 check("a newer message brings its bead to the front", keys(), ["person:4", "person:1", "person:2", "person:3"]);
                 beads.receive({rev: "c", items: [item(9, {last_at: "2026-11-05T12:10:00Z"}), item(4), item(1), item(2), item(3, {news: false, unread: 0})]});
                 check("and a new conversation too", keys(), ["person:9", "person:4", "person:1", "person:2", "person:3"]);
             }},
            {name: "while the pointer is on the strip nothing moves, and the moves happen when it leaves", run: function () {
                 win.feed(4);
                 win.memo = {bead: win.beadItems()[3]};
             },
             until: function () { return slot.places === 4; },
             verify: function () { slot.hoveredBead = win.memo.bead; }},
            {name: "held", run: function () {},
             until: function () { return beads.held; },
             verify: function () {
                 const keys = () => slot.items.map(i => i.key);
                 check("the strip asks the model to hold", [slot.wantHold, beads.held], [true, true]);
                 beads.receive({rev: "h1", items: [item(4, {last_at: "2026-11-05T12:09:00Z", unread: 7}), item(7, {last_at: "2026-11-05T12:09:30Z"}), item(1), item(2), item(3)]});
                 check("held: the bubble under the pointer is where it was; a new one is at the end", keys(), ["person:1", "person:2", "person:3", "person:4", "person:7"]);
                 check("though its count is fresh", slot.items[3].unread, 7);
                 slot.hoveredBead = null;
             }},
            {name: "released", run: function () {},
             until: function () { return !beads.held; },
             verify: function () {
                 check("the pointer left: no hold", beads.held, false);
                 check("and the ones that moved up take their places, in the core's order", slot.items.map(i => i.key), ["person:4", "person:7", "person:1", "person:2", "person:3"]);
             }},
            {name: "the +N list opens above +N on a click", run: function () { win.feed(9); win.focused = []; win.asks = []; },
             until: function () { return slot.places === 6; },
             verify: function () {
                 slot.click(5);
             }},
            {name: "the list", run: function () {},
             until: function () { return slot.popupVisible && win.rowsOf().length === 4; },
             verify: function () {
                 const popup = slot.overflowPopup;
                 check("it grabs the pointer, so a click anywhere else dismisses it, and it holds the order", [popup.grabFocus, slot.wantHold], [true, true]);
                 check("one row for each hidden conversation, in order", win.rowsOf().map(r => r.title), ["Person Number 6", "Person Number 7", "Person Number 8", "Person Number 9"]);
                 check("each row has an avatar (the bubble at row size), a close x", [win.rowsOf().map(r => win.findAll(r, i => i.objectName === "overflowAvatar").length),
                       win.rowsOf().map(r => win.findAll(r, i => i.objectName === "overflowClose").length)], [[1, 1, 1, 1], [1, 1, 1, 1]]);
                 check("the avatar of a row is not a bubble in the strip", win.findAll(slot.overflowPopup, i => i.objectName === "overflowAvatar").every(a => a.interactive === false), true);
                 check("a ring for a bubble that asks for me, as in the strip", win.findAll(slot.overflowPopup, i => i.objectName === "overflowAvatar").map(a => a.ringed), [true, true, true, true]);
                 check("Close all says how many bubbles it closes", win.findAll(slot.overflowPopup, i => i.objectName === "overflowCloseAll")[0].text, "Close all 9");
                 check("input only where the card is (the mask is its rest item)", [popup.mask.item !== null, popup.mask.regions.length], [true, 0]);
                 check("the strip is still only beads: six circles", win.drawn().length, 6);
                 slot.click(5);
             }},
            {name: "a click on +N again closes the list", run: function () {},
             until: function () { return !slot.popupVisible; },
             verify: function () { check("closed, no hold", [slot.popupVisible, beads.held], [false, false]); slot.click(5); }},
            {name: "a click on a row opens that conversation's pop-out and closes the list", run: function () { beads.lastClose = null; },
             until: function () { return slot.popupVisible && win.rowsOf().length === 4; },
             verify: function () {
                 beads.windows = [term, gaggleWindow, popoutWindow8];
                 win.rowsOf()[2].clicked();
                 check("asked for person:8's pop-out, that window focused, the list gone, nothing closed", [win.asks.indexOf("popout") >= 0, beads.lastClose, win.focused, slot.popupVisible],
                       [true, null, ["p8"], false]);
                 win.asks = [];
                 slot.click(5);
             }},
            {name: "the x on a row closes just that bubble", run: function () {},
             until: function () { return slot.popupVisible && win.rowsOf().length === 4; },
             verify: function () {
                 win.findAll(win.rowsOf()[1], i => i.objectName === "overflowClose")[0].clicked();
                 check("one close for person:7; the list stays open", [beads.lastClose, win.asks, slot.popupVisible], [{key: "person:7"}, ["close"], true]);
                 beads.receive({rev: "x7", items: core(9).items.filter(i => i.key !== "person:7")});
             }},
            {name: "the list follows the core's answer", run: function () {},
             until: function () { return win.rowsOf().length === 3; },
             verify: function () {
                 check("three rows", win.rowsOf().map(r => r.title), ["Person Number 6", "Person Number 8", "Person Number 9"]);
                 check("the header counts them", win.findAll(slot.overflowPopup, i => i.text !== undefined && /more conversation/.test(String(i.text)))[0].text, "3 more conversations");
                 win.findAll(slot.overflowPopup, i => i.objectName === "overflowCloseAll")[0].clicked();
                 check("Close all asks the core to close everything, and the list goes", [beads.lastClose, slot.popupVisible], [{all: true}, false]);
             }},
            {name: "a game takes the list with the dock", run: function () { win.feed(9); slot.click(5); },
             until: function () { return slot.popupVisible && win.rowsOf().length === 4; },
             verify: function () { beadsReveal.mode = "game-fullscreen"; }},
            {name: "the list is gone", run: function () { },
             until: function () { return !slot.popupVisible; },
             verify: function () {
                 check("no list, no input, no hold", [slot.popupVisible, win.regions.map(r => r.width), beads.held], [false, [0, 0, 0, 0, 0, 0], false]);
                 beadsReveal.mode = "normal";
             }},
            {name: "the list closes when nothing is hidden any more", run: function () { win.feed(9); slot.click(5); },
             until: function () { return slot.popupVisible && win.rowsOf().length === 4; },
             verify: function () { win.feed(3); }},
            {name: "and it is gone", run: function () {},
             until: function () { return !slot.popupVisible; },
             verify: function () { check("three conversations fit: no +N, no list", [slot.plan.hidden, slot.popupVisible, beads.held], [0, false, false]); }},
            // ---- The right-click menu
            {name: "menu: a person with news among several bubbles", run: function () {
                 win.feed(0);
                 win.memo = {};
                 beads.testReachable = true;
                 beads.sent = [];
                 beads.lastClose = null;
                 beads.windows = [term, gaggleWindow];
                 win.focused = [];
                 win.asks = [];
                 beads.receive({rev: "m1", items: [item(1, {unread_chats: [11, 12]}), item(2, {news: false, unread: 0}),
                     item(5, {key: "chat:5", type: "group", person_id: 0, chat_id: 5, name: "Book club", quiet: false}),
                     item(6, {key: "chat:6", type: "group", person_id: 0, chat_id: 6, name: "Muted club", quiet: true, news: false, unread: 0})]});
             },
             until: function () { return slot.places === 4; },
             verify: function () {
                 const regionsBefore = win.regions.map(r => JSON.stringify([r.x, r.y, r.width, r.height, r.radius, r.regions.length]));
                 win.memo = {regions: regionsBefore};
                 win.beadItems()[0].menuRequested();
             }},
            {name: "its rows", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuIds().length > 0; },
             verify: function () {
                 const popup = slot.menuWindow;
                 check("the rows, in order: Pop out, Open in Gaggle, Mark as read, the two snoozes, a separator's worth, Close bubble, others, all",
                       win.menuIds(), ["popout", "open", "read", "snooze-hour", "snooze-tomorrow", "close", "close-others", "close-all"]);
                 check("plain words", win.menuRows().map(r => r.text), ["Pop out", "Open in Gaggle", "Mark as read", "Snooze for 1 hour", "Snooze until tomorrow morning",
                       "Close bubble", "Close other bubbles", "Close all bubbles"]);
                 check("a group's bell is not here for a person", win.menuIds().indexOf("quiet"), -1);
                 check("it is a popup of its own that grabs, with input only where the card rests",
                       [popup.grabFocus, popup.mask.item !== null, popup.mask.regions.length, popup.objectName], [true, true, 0, "beadMenuPopup"]);
                 check("it holds the order, and the hover card is not up", [slot.wantHold, win.previewOf().visible], [true, false]);
                 check("the dock's input regions did not change", win.regions.map(r => JSON.stringify([r.x, r.y, r.width, r.height, r.radius, r.regions.length])), win.memo.regions);
                 check("every row can act", win.menuRows().map(r => r.enabled), win.menuRows().map(() => true));
                 check("no line about the core", win.menuNotes(), []);
                 const rows = slot.menuCard.rows;
                 rows.move(1); rows.move(1);
                 check("Down moves the light over the rows", rows.current, "open");
                 rows.move(-1); rows.move(-1);
                 check("and Up wraps round", rows.current, "close-all");
                 rows.current = "read";
                 rows.activate();
                 check("Enter acts on the lit row (Mark as read: the unread chats, none opened) and closes the menu",
                       [beads.sent.map(r => r.method + " " + r.path), win.asks, win.focused, slot.menuWindow.visible],
                       [["POST /v1/chats/11/read", "POST /v1/chats/12/read"], ["read", "read"], [], false]);
                 beads.sent = []; win.asks = [];
                 win.beadItems()[0].menuRequested();
             }},
            {name: "Pop out asks the core with popout true and waits for the pop-out's own window", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuRow("popout") !== undefined; },
             verify: function () {
                 win.menuRow("popout").triggered();
                 check("one request, the same as a click plus popout", beads.sent, [{method: "POST", path: "/v1/ui/open", body: {person_id: 1, popout: true}}]);
                 check("the menu is gone", slot.menuWindow.visible, false);
                 win.memo = {t: Date.now()};
             },
             },
            {name: "(no pop-out window yet: the main window is not brought forward in its place)", run: function () {},
             until: function () { return Date.now() - win.memo.t > 400; },
             verify: function () {
                 check("nothing focused", win.focused, []);
                 beads.windows = [term, gaggleWindow, popoutWindow];
             }},
            {name: "the pop-out window appears and comes forward", run: function () {},
             until: function () { return win.focused.length > 0; },
             verify: function () { check("only the pop-out", win.focused, ["p1"]); win.focused = []; beads.sent = []; win.asks = []; win.beadItems()[0].menuRequested(); }},
            {name: "Open in Gaggle is the plain open: the main window", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuRow("open") !== undefined; },
             verify: function () {
                 beads.windows = [term, gaggleWindow];
                 win.menuRow("open").triggered();
                 check("the model opened it and Gaggle came forward", [beads.sent, win.asks.indexOf("open") >= 0, win.focused], [[], true, ["g1"]]);
                 win.focused = []; win.asks = [];
                 win.beadItems()[0].menuRequested();
             }},
            {name: "the snoozes use the snooze route with a time", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuRow("snooze-hour") !== undefined; },
             verify: function () {
                 const now = Date.now();
                 win.menuRow("snooze-hour").triggered();
                 const hour = beads.sent[0];
                 check("an hour", [hour.method, hour.path, hour.body.person_id, Object.keys(hour.body).sort()], ["POST", "/v1/snooze", 1, ["person_id", "until"]]);
                 const ms = Date.parse(hour.body.until) - now;
                 check("between an hour and an hour and five minutes from now", ms >= 3600000 - 2000 && ms <= 3900000 + 2000, true);
                 beads.sent = [];
                 win.beadItems()[0].menuRequested();
             }},
            {name: "tomorrow morning", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuRow("snooze-tomorrow") !== undefined; },
             verify: function () {
                 win.menuRow("snooze-tomorrow").triggered();
                 const at = new Date(beads.sent[0].body.until), tomorrow = new Date();
                 tomorrow.setDate(tomorrow.getDate() + 1);
                 check("the app's preset: 09:00 local tomorrow", [at.getHours(), at.getMinutes(), at.getDate() === tomorrow.getDate(), beads.sent[0].path],
                       [9, 0, true, "/v1/snooze"]);
                 check("a snooze neither opens nor closes the bubble", [win.asks.indexOf("open"), beads.lastClose, win.focused], [-1, null, []]);
                 beads.sent = []; win.asks = [];
                 win.beadItems()[0].menuRequested();
             }},
            {name: "closing: this bubble, the others, all, and none of them opens the chat", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuRow("close") !== undefined; },
             verify: function () {
                 win.menuRow("close").triggered();
                 check("Close bubble", [beads.lastClose, win.asks, win.focused, beads.sent], [{key: "person:1"}, ["close"], [], []]);
                 win.asks = [];
                 win.beadItems()[0].menuRequested();
             }},
            {name: "others", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuRow("close-others") !== undefined; },
             verify: function () {
                 win.menuRow("close-others").triggered();
                 check("Close other bubbles keeps this key", [beads.lastClose, win.asks, win.focused], [{except: "person:1"}, ["close"], []]);
                 win.asks = [];
                 win.beadItems()[0].menuRequested();
             }},
            {name: "all", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuRow("close-all") !== undefined; },
             verify: function () {
                 win.menuRow("close-all").triggered();
                 check("Close all bubbles", [beads.lastClose, win.asks, win.focused], [{all: true}, ["close"], []]);
                 check("no bubble was removed by the clicks alone (only the core's answer does)", slot.places, 4);
                 win.beadItems()[1].menuRequested();
             }},
            {name: "a person without news: no Mark as read", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuIds().length > 0; },
             verify: function () {
                 check("no read row", win.menuIds(), ["popout", "open", "snooze-hour", "snooze-tomorrow", "close", "close-others", "close-all"]);
                 slot.closeMenu(false);
                 win.beadItems()[2].menuRequested();
             }},
            {name: "a group with its bell on", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuRow("quiet") !== undefined; },
             verify: function () {
                 check("rows: a group with news can be read, and its bell turns off", win.menuIds(),
                       ["popout", "open", "read", "snooze-hour", "snooze-tomorrow", "quiet", "close", "close-others", "close-all"]);
                 check("the label says the opposite of the state", win.menuRow("quiet").text, "Turn notifications off");
                 beads.sent = [];
                 win.menuRow("read").triggered();
                 check("a group reads its own chat", beads.sent, [{method: "POST", path: "/v1/chats/5/read", body: null}]);
                 beads.sent = [];
                 win.beadItems()[2].menuRequested();
             }},
            {name: "its bell", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuRow("quiet") !== undefined; },
             verify: function () {
                 win.menuRow("quiet").triggered();
                 check("the bell is the chat's quiet", beads.sent, [{method: "PATCH", path: "/v1/chats/5", body: {quiet: true}}]);
                 beads.sent = [];
                 win.beadItems()[3].menuRequested();
             }},
            {name: "a quiet group", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuRow("quiet") !== undefined; },
             verify: function () {
                 check("it has no ring, so no Mark as read; its bell turns on", [win.menuIds().indexOf("read"), win.menuRow("quiet").text], [-1, "Turn notifications on"]);
                 win.menuRow("quiet").triggered();
                 check("quiet false", beads.sent, [{method: "PATCH", path: "/v1/chats/6", body: {quiet: false}}]);
                 beads.sent = [];
                 win.feed(1);
             }},
            {name: "one bubble: nothing to close besides it", run: function () {},
             until: function () { return slot.places === 1; },
             verify: function () { win.beadItems()[0].menuRequested(); }},
            {name: "the single bubble's rows", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuIds().length > 0; },
             verify: function () {
                 check("no 'other' and no 'all' (they would only repeat Close bubble)", win.menuIds().filter(id => id.indexOf("close") === 0), ["close"]);
                 beads.receive({rev: "gone", items: []});
             }},
            {name: "a bubble that leaves the core's list closes its menu while the core answers", run: function () {},
             until: function () { return !slot.menuWindow.visible; },
             verify: function () { check("closed", [slot.menuWindow.visible, slot.wantHold], [false, false]); win.feed(3); }},
            {name: "the core out of reach: the rows are disabled, with a line", run: function () {},
             until: function () { return slot.places === 3; },
             verify: function () { win.beadItems()[0].menuRequested(); }},
            {name: "unreachable", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuIds().length > 0; },
             verify: function () { beads.testReachable = false; }},
            {name: "unreachable: the rows stay, disabled", run: function () {},
             until: function () { return win.menuNotes().length === 1; },
             verify: function () {
                 check("a plain line says why", win.menuNotes(), ["Gaggle is not reachable right now"]);
                 check("no row can act, none is hidden", [win.menuRows().map(r => r.enabled), win.menuIds().length], [win.menuRows().map(() => false), 7]);
                 beads.sent = [];
                 slot.menuCard.rows.move(1);
                 check("the arrow keys skip disabled rows", slot.menuCard.rows.current, "");
                 // The bubble leaves the list while the core is out of reach: the menu keeps what it knew.
                 beads.receive({rev: "u1", items: [item(2), item(3)]});
             }},
            {name: "the bubble is gone but the core is not reachable: the menu stays on what it knew", run: function () {},
             until: function () { return slot.menuGone; },
             verify: function () {
                 check("still up, still disabled, for the same bubble", [slot.menuWindow.visible, slot.menuItem.key, win.menuNotes().length], [true, "person:1", 1]);
                 beads.testReachable = true;
             }},
            {name: "the core is back and the bubble is not there: the menu goes", run: function () {},
             until: function () { return !slot.menuWindow.visible; },
             verify: function () { check("closed, nothing sent", [slot.menuWindow.visible, beads.sent], [false, []]); win.feed(9, i => ({unread_chats: [100 + i]})); }},
            {name: "a menu on a row of the +N list", run: function () {},
             until: function () { return slot.places === 6; },
             verify: function () { slot.click(5); }},
            {name: "the list, then a right click on a row", run: function () {},
             until: function () { return slot.popupVisible && win.rowsOf().length === 4; },
             verify: function () {
                 slot.overflowCard.showMenu(slot.hiddenItems[1]);
             }},
            {name: "the row's menu replaces the list in the same card", run: function () {},
             until: function () { return slot.overflowCard.menuShown && slot.overflowCard.menuRows.entries.length > 0; },
             verify: function () {
                 const panel = slot.overflowCard;
                 const rows = win.findAll(slot.overflowPopup, i => typeof i.objectName === "string" && i.objectName.indexOf("beadMenu_") === 0);
                 check("the bubble's own rows", rows.sort((a, b) => a.mapToItem(null, 0, 0).y - b.mapToItem(null, 0, 0).y).map(r => r.objectName.substring(9)),
                       ["popout", "open", "read", "snooze-hour", "snooze-tomorrow", "close", "close-others", "close-all"]);
                 check("it is for the second hidden bubble, and the list is not drawn", [panel.menuItem.key, win.rowsOf().filter(r => r.visible).length === 0 || !win.findAll(slot.overflowPopup, i => i.objectName === "overflowList")[0].visible], ["person:7", true]);
                 check("it is the one popup (no second grab)", [slot.menuWindow.visible, slot.overflowPopup.visible], [false, true]);
                 beads.lastClose = null;
                 panel.backToList();
             }},
            {name: "Escape's way back shows the list again", run: function () {},
             until: function () { return !slot.overflowCard.menuShown; },
             verify: function () {
                 check("the list again", [slot.popupVisible, win.findAll(slot.overflowPopup, i => i.objectName === "overflowList")[0].visible], [true, true]);
                 slot.overflowCard.showMenu(slot.hiddenItems[0]);
             }},
            {name: "a row's menu acts and closes the whole list", run: function () {},
             until: function () { return slot.overflowCard.menuShown && slot.overflowCard.menuRows.entries.length > 0; },
             verify: function () {
                 win.findAll(slot.overflowPopup, i => i.objectName === "beadMenu_close")[0].triggered();
                 check("Close bubble for that row: its key, the list gone, nothing opened", [beads.lastClose, slot.popupVisible, win.focused], [{key: "person:6"}, false, []]);
             }},
            {name: "a game takes the menu with the dock, at once", run: function () { win.feed(3); },
             until: function () { return slot.places === 3; },
             verify: function () { win.beadItems()[0].menuRequested(); }},
            {name: "up, then the game starts", run: function () {},
             until: function () { return slot.menuWindow.visible && win.menuIds().length > 0; },
             verify: function () {
                 beadsReveal.mode = "game-fullscreen";
                 check("no menu, no hold, no input", [slot.menuWindow.visible, slot.wantHold, win.regions.map(r => r.width)], [false, false, [0, 0, 0, 0, 0, 0]]);
                 beadsReveal.mode = "normal";
             }},
            {name: "a menu moves to another bubble without leaving a stuck window", run: function () {
                 win.beadItems()[0].menuRequested();
             },
             until: function () { return slot.menuWindow.visible && slot.menuKey === "person:1"; },
             verify: function () { win.beadItems()[2].menuRequested(); }},
            {name: "the second one", run: function () {},
             until: function () { return slot.menuWindow.visible && slot.menuKey === "person:3"; },
             verify: function () { check("now for person:3", slot.menuItem.key, "person:3"); slot.closeMenu(false); }},
            {name: "everything quiets down", run: function () { win.feed(0); },
             until: function () { return slot.places === 0; },
             verify: function () {
                 check("no size, no input, no hover", [slot.width, win.drawn().length, dock.beadsHovered, slot.visible], [0, 0, false, false]);
             }}
        ];
        next();
    }
    Timer { interval: 90000; running: true; onTriggered: { console.log("FAIL the scenario did not finish"); Qt.exit(2); } }
}
