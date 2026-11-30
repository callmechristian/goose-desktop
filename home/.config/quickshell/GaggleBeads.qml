pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import "goose-style"
import "GaggleBeads.js" as Beads

// The dock's Messenger beads: the open conversations as round bubbles straight on the wallpaper, centred in
// the free space between the left and the center island (docs/design/p17/M-Beads.dc.html; the whole
// picture is in docs/messenger-beads.md). Not an island: no surface behind them, and no input anywhere but on a
// bead (the panel window's mask is cut from beadRect()). The dock gives it the width it may use
// (`available`); it shows as many whole beads as fit, at most five, and "+N" for the rest, and it is
// zero wide with no beads at all.
//
// A hover shows the last line in a card above the bead (GaggleBeadPreview: it takes no input). A click on a
// bead asks the model to open that conversation in a window of its own (the main Messenger window is the menu's "Open in Messenger"). A bubble stays until the user closes it: from its right-click menu
// (GaggleBeadMenu, a popup of its own above the bubble), or with a middle click (closing never opens the chat). Nothing on a bubble
// changes under the pointer. A click on "+N" opens a list above it (GaggleBeadsOverflow) of the conversations that did not fit,
// each with its own x, and "Close all"; a right click on a row shows the same menu in the list's card.
//
// While the pointer is on the strip, or the list is open, the model holds the order of the beads: nothing moves under
// the pointer (GaggleBeads.reorder). A popup that grabs is closed by a click outside it, and by the dock going away
// (a game, or a fullscreen app's reveal ending: the strip's `panelVisible`).
Item {
    id: slot
    property var model: null                    // GaggleBeadsModel
    property real available: 0                  // the room between the islands, in pixels
    property real beadSize: Theme.controlLg + Theme.s1
    property real gap: GooseMetrics.px(10)
    // The dock shows this island (the reveal in game and fullscreen modes): the card goes with it at once.
    property bool panelVisible: true
    property int hoverDelay: 160
    readonly property var items: model !== null ? model.items : []
    readonly property var plan: Beads.layout(items.length, available, beadSize, gap)
    readonly property int places: plan.places
    readonly property bool shown: places > 0
    readonly property bool hovered: hoveredBead !== null
    // The beads the strip does not draw (they are in the "+N" list).
    readonly property var hiddenItems: plan.hidden > 0 ? items.slice(plan.beads) : []
    readonly property bool popupVisible: overflow.visible || menuPopup.visible
    readonly property var overflowPopup: overflow
    // The list's card with the room its shadow paints in (a render grabs this).
    readonly property Item overflowStage: overflowFrame
    readonly property Item overflowCard: overflowPanel
    // The model keeps the order while the pointer is here (a count: every screen's dock has a strip).
    property bool holding: false
    readonly property bool wantHold: hoveredBead !== null || overflow.visible || menuPopup.visible
    // The bead under the pointer, and the one the card is on.
    property Item hoveredBead: null
    property Item previewBead: null
    readonly property int hitMargin: Math.ceil(Theme.s1)
    readonly property var previewPopup: preview
    // The right-click menu: its popup, its card (a render grabs the stage) and whether the core answers.
    readonly property var menuWindow: menuPopup
    readonly property Item menuStage: menuFrame
    readonly property Item menuCard: menuPanel
    readonly property bool reachable: model !== null && model.reachable
    signal opened(var item)
    signal closed(var item)

    implicitWidth: plan.width
    implicitHeight: beadSize
    width: plan.width
    height: beadSize
    visible: shown && panelVisible

    // The input rectangle of place `i`, in this item's coordinates: the bead and its ring. Empty for a place
    // that is not drawn.
    function beadRect(i): var {
        if (i < 0 || i >= places)
            return {x: 0, y: 0, width: 0, height: 0};
        const pad = hitMargin;
        return {x: i * (beadSize + gap) - pad, y: -pad, width: beadSize + 2 * pad, height: beadSize + 2 * pad};
    }
    function beadAt(i): Item {
        for (let r = 0; r < row.children.length; ++r) {
            const p = row.children[r];
            if (p.bead !== undefined && !p.leaving && p.place === i)
                return p.bead;
        }
        return null;
    }

    // The bead place `i` stands for, null for "+N" (it stands for many).
    function itemAt(i): var { return i < plan.beads ? items[i] : null; }
    function openItem(item): void {
        if (item && model !== null)
            model.popOut(item);
        if (item)
            opened(item);
    }
    // A click on a bead opens its conversation in a window of its own (Pop out); on "+N" it opens or closes the list.
    function click(i): void {
        if (i < plan.beads) {
            openItem(itemAt(i));
            return;
        }
        if (overflow.visible && !overflowFrame.leaving)
            closeList(true);
        else
            openList();
    }
    function closeItem(item): void {
        if (item && model !== null)
            model.close(item);
        if (item)
            closed(item);
    }
    function closeAll(): void {
        if (model !== null)
            model.closeAll();
    }
    // ---- The right-click menu (phase 20)
    // The bubble the menu is for, by key: the live one while the core lists it, else what it was when the menu opened (the core went out
    // of reach: the rows are disabled, with a line that says why).
    property string menuKey: ""
    property var menuSnapshot: null
    // Where the menu points, in the row's coordinates: the middle of the bubble's top. The popup is anchored on the row (which never goes
    // away), not on the bubble: a bubble that is removed under an open popup would move its anchor and leave Quickshell's window stuck open.
    property real menuX: 0
    readonly property var menuItem: {
        for (let i = 0; i < items.length; ++i)
            if (items[i].key === menuKey)
                return items[i];
        return menuSnapshot;
    }
    readonly property bool menuGone: menuPopup.visible && menuKey !== "" && !items.some(item => item.key === menuKey)
    // A real click on a bubble's right button, or a row of the list.
    function openMenu(item: var, anchor: Item): void {
        if (!item || !anchor)
            return;
        hoveredBead = null;
        previewBead = null;
        hoverTimer.stop();
        closeList(false);
        if (menuPopup.visible) {
            // (a popup's anchor must not move while it is open: close it, and open it again on the next turn)
            menuPopup.visible = false;
            Qt.callLater(() => slot.openMenu(item, anchor));
            return;
        }
        menuKey = item.key;
        menuSnapshot = item;
        menuX = anchor.mapToItem(row, anchor.width / 2, 0).x;
        menuPopup.visible = true;
    }
    function closeMenu(animated: bool): void {
        if (menuPopup.visible) {
            if (animated) menuFrame.leave();
            else menuPopup.visible = false;
        }
    }
    // What a row of a menu does (the model sends the request). Closing never opens the chat; only Pop out and Open in Messenger show it.
    function menuAction(id: string, item: var): void {
        if (!item || model === null)
            return;
        if (id === "popout") openItem(item);
        else if (id === "open") { model.open(item); opened(item); }
        else if (id === "read") model.markRead(item);
        else if (id === "snooze-hour") model.snooze(item, "hour");
        else if (id === "snooze-tomorrow") model.snooze(item, "tomorrow");
        else if (id === "quiet") model.setQuiet(item, !item.quiet);
        else if (id === "close") closeItem(item);
        else if (id === "close-others") model.closeOthers(item);
        else if (id === "close-all") closeAll();
    }
    // The bubble left the core's list while the core still answers (snoozed, closed elsewhere): nothing to act on.
    onMenuGoneChanged: if (menuGone && reachable) closeMenu(false)
    onReachableChanged: if (menuGone && reachable) closeMenu(false)

    // The "+N" bead, which the list opens above (the Repeater makes it; it is looked for when the plan changes).
    property Item overflowItem: null
    function findOverflow(): void {
        let found = null;
        for (let i = 0; i < row.children.length; ++i)
            if (row.children[i].overflow === true)
                found = row.children[i].bead;
        overflowItem = found;
    }
    function openList(): void {
        if (plan.hidden <= 0)
            return;
        // The popup is anchored on the "+N" bead, which must be known before it shows: moving a popup's anchor while it is
        // open leaves Quickshell's window stuck open.
        findOverflow();
        hoveredBead = null;
        previewBead = null;
        hoverTimer.stop();
        closeMenu(false);
        if (overflow.visible) overflowFrame.enter();
        else overflow.visible = true;
    }
    // Animated closes fade out; hiding with the dock is immediate.
    function closeList(animated): void {
        if (!overflow.visible)
            return;
        if (animated) overflowFrame.leave();
        else overflow.visible = false;
    }

    // Told to the model a moment later: a hold that ends re-arranges the model's items, which this strip's own bindings
    // (the plan, the list) may be in the middle of evaluating.
    function syncHold(): void {
        if (!model || wantHold === holding)
            return;
        holding = wantHold;
        model.holds += holding ? 1 : -1;
    }
    onWantHoldChanged: Qt.callLater(syncHold)
    Component.onDestruction: if (model && holding) model.holds -= 1
    // Nothing left to list (the last hidden one was closed, or the room grew), or no dock: the list goes.
    onPlanChanged: {
        syncBeads();
        if (plan.hidden <= 0) closeList(false);
        Qt.callLater(findOverflow);
    }
    Component.onCompleted: { syncBeads(); Qt.callLater(findOverflow); }

    onPanelVisibleChanged: if (!panelVisible) { hoveredBead = null; previewBead = null; hoverTimer.stop(); closeList(false); closeMenu(false); }
    onShownChanged: if (!shown) { hoveredBead = null; previewBead = null; hoverTimer.stop(); closeList(false); closeMenu(false); }
    // A popup's anchor does not follow its item: the card is told when it moves to another bead.
    onPreviewBeadChanged: {
        // Quickshell's qmltypes do not expose PopupAnchor's type, so qmllint cannot see updateAnchor().
        // qmllint disable unresolved-type
        if (preview.visible) Qt.callLater(() => preview.anchor.updateAnchor());
        // qmllint enable unresolved-type
    }
    onHoveredBeadChanged: {
        if (hoveredBead === null || hoveredBead.overflow) {
            previewBead = null;
            hoverTimer.stop();
        } else if (previewBead !== null) {
            previewBead = hoveredBead;
        } else {
            hoverTimer.restart();
        }
    }
    Timer {
        id: hoverTimer
        interval: slot.hoverDelay
        onTriggered: slot.previewBead = slot.hoveredBead
    }

    // ---- Motion (OS Todo Messenger "dock bubbles missing animations")
    // The beads are kept by conversation, not by place, so each one can animate: a new bubble grows in, a closed one shrinks
    // away (it takes no input while it goes: the input regions are cut from the places at once), the others slide to their
    // new places, and the strip glides when its width changes instead of jumping half a step. `beads` holds one row per
    // drawn bubble: {key, place, leaving}; "+N" is the key MORE_KEY. Theme.motion off makes every animation instant.
    readonly property string moreKey: "\u0000more"
    ListModel { id: beads }
    function itemFor(key: string): var {
        for (let i = 0; i < items.length; ++i)
            if (items[i].key === key)
                return items[i];
        return null;
    }
    function syncBeads(): void {
        // (the plan is not there yet while the strip is built, or any more while it is torn down)
        if (!plan || !items)
            return;
        const want = [];
        for (let i = 0; i < plan.beads && i < items.length; ++i)
            want.push(items[i].key);
        if (plan.hidden > 0)
            want.push(moreKey);
        const seen = {};
        for (let r = 0; r < beads.count; ++r) {
            const row = beads.get(r);
            const place = want.indexOf(row.key);
            if (place === -1 || seen[row.key]) {
                if (!row.leaving)
                    beads.setProperty(r, "leaving", true);
                continue;
            }
            seen[row.key] = true;
            if (row.place !== place)
                beads.setProperty(r, "place", place);
            if (row.leaving)
                beads.setProperty(r, "leaving", false);
        }
        for (let p = 0; p < want.length; ++p)
            if (!seen[want[p]])
                beads.append({key: want[p], place: p, leaving: false});
    }
    function dropBead(key: string): void {
        for (let r = beads.count - 1; r >= 0; --r)
            if (beads.get(r).key === key && beads.get(r).leaving)
                beads.remove(r);
    }
    onItemsChanged: syncBeads()
    // The strip is centred, so a width change moves it by half the change: the row starts where it was drawn and glides home.
    property real drawnWidth: 0
    onWidthChanged: {
        if (drawnWidth > 0 && width > 0 && Theme.motion) {
            glide.stop();
            row.x += (drawnWidth - width) / 2;
            glide.start();
        }
        drawnWidth = width;
    }
    NumberAnimation { id: glide; target: row; property: "x"; to: 0; duration: Theme.durSlow; easing.type: Theme.easeStandard }

    Item {
        id: row
        width: slot.width
        height: slot.beadSize
        Repeater {
            model: beads
            Item {
                id: cell
                required property string key
                required property int place
                required property bool leaving
                readonly property bool more: key === slot.moreKey
                readonly property var live: more ? null : slot.itemFor(key)
                // What it showed last: a leaving bubble keeps its face while it shrinks.
                property var last: null
                onLiveChanged: if (live !== null) last = live
                readonly property alias bead: bead
                readonly property bool overflow: !leaving && more
                property real grow: 0
                property real bump: 1
                x: cell.place * (slot.beadSize + slot.gap)
                width: slot.beadSize
                height: slot.beadSize
                opacity: grow
                scale: (0.55 + 0.45 * grow) * bump
                Behavior on x { enabled: Theme.motion; NumberAnimation { duration: Theme.durSlow; easing.type: Easing.OutCubic } }
                NumberAnimation on grow { id: growIn; running: false; to: 1; duration: Theme.durBase; easing.type: Easing.OutBack; easing.overshoot: 1.6 }
                NumberAnimation {
                    id: shrinkOut
                    target: cell; property: "grow"; to: 0
                    duration: Theme.durBase; easing.type: Easing.InCubic
                    onFinished: { const k = cell.key; Qt.callLater(() => slot.dropBead(k)); }
                }
                Component.onCompleted: { last = live; lastStamp = stamp; if (Theme.motion) growIn.start(); else grow = 1; }
                onLeavingChanged: {
                    if (leaving) {
                        growIn.stop();
                        if (Theme.motion) shrinkOut.start();
                        else { grow = 0; const k = key; Qt.callLater(() => slot.dropBead(k)); }
                    } else {
                        shrinkOut.stop();
                        if (Theme.motion) growIn.start(); else grow = 1;
                    }
                }
                // Something new in the conversation (a message, a reaction, a mention): a short bump.
                readonly property string stamp: live !== null ? [live.last_at, live.unread, live.mentions, live.reactions].join("|") : ""
                property string lastStamp: ""
                onStampChanged: {
                    if (stamp !== "" && lastStamp !== "" && stamp !== lastStamp && Theme.motion && !leaving)
                        bumpAnim.restart();
                    if (stamp !== "") lastStamp = stamp;
                }
                Component.onDestruction: bumpAnim.stop()
                SequentialAnimation {
                    id: bumpAnim
                    NumberAnimation { target: cell; property: "bump"; to: 1.14; duration: Theme.durFast; easing.type: Easing.OutCubic }
                    NumberAnimation { target: cell; property: "bump"; to: 1; duration: Theme.durSlow; easing.type: Easing.OutBack; easing.overshoot: 2.2 }
                }
                GaggleBead {
                    id: bead
                    anchors.fill: parent
                    size: slot.beadSize
                    interactive: !cell.leaving
                    item: cell.more ? null : (cell.live !== null ? cell.live : cell.last)
                    hidden: cell.more ? Math.max(1, slot.plan.hidden) : 0
                    onClicked: slot.click(cell.place)
                    onCloseRequested: slot.closeItem(bead.item)
                    onMenuRequested: slot.openMenu(bead.item, bead)
                    onHoveredChanged: {
                        if (hovered)
                            slot.hoveredBead = bead;
                        else if (slot.hoveredBead === bead)
                            slot.hoveredBead = null;
                    }
                }
            }
        }
    }

    GaggleBeadPreview {
        id: preview
        item: slot.previewBead !== null ? slot.previewBead.item : null
        visible: slot.previewBead !== null && slot.panelVisible && slot.previewBead.item !== null && !menuPopup.visible
        anchor.item: slot.previewBead !== null ? slot.previewBead : row
        anchor.rect.x: (slot.previewBead !== null ? slot.previewBead.width : 0) / 2
        anchor.rect.y: -slot.hitMargin - Theme.s2
        anchor.rect.width: 1
        anchor.rect.height: 1
        // qmllint disable missing-type
        anchor.edges: Edges.Top
        anchor.gravity: Edges.Top
        anchor.adjustment: PopupAdjustment.SlideX
        // qmllint enable missing-type
    }

    // The "+N" list: a popup that grabs, so a click anywhere else closes it, as the dock's other popovers do. Input only
    // where the card rests.
    PopupWindow {
        id: overflow
        objectName: "overflowPopup"
        visible: false
        grabFocus: true
        anchor.item: slot.overflowItem || row
        anchor.rect.x: (slot.overflowItem !== null ? slot.beadSize : 0) / 2
        anchor.rect.y: overflowFrame.bottomRoom - slot.hitMargin - Theme.s2
        anchor.rect.width: 1
        anchor.rect.height: 1
        // qmllint disable missing-type
        anchor.edges: Edges.Top | Edges.Left
        anchor.gravity: Edges.Top
        anchor.adjustment: PopupAdjustment.SlideX | PopupAdjustment.FlipY
        // qmllint enable missing-type
        implicitWidth: overflowFrame.implicitWidth
        implicitHeight: Math.max(1, overflowPanel.height + overflowFrame.topRoom + overflowFrame.bottomRoom)
        color: "transparent"
        mask: Region { item: overflowFrame.restItem }
        onVisibleChanged: {
            if (visible) {
                overflowFrame.enter();
                Qt.callLater(() => overflowPanel.forceActiveFocus());
            }
        }
        GoosePopoverFrame {
            id: overflowFrame
            anchors.fill: parent
            onLeaveFinished: overflow.visible = false
            GaggleBeadsOverflow {
                id: overflowPanel
                x: overflowFrame.sideRoom
                y: overflow.implicitHeight - overflowFrame.bottomRoom - height
                strip: slot
                shown: overflow.visible
                screenWidth: overflow.screen ? overflow.screen.width : GooseMetrics.px(1280)
                onCloseRequested: animated => slot.closeList(animated)
            }
        }
    }

    // The right-click menu: a popup of its own above the bubble (never a change to the dock's input region), grabbing like the "+N"
    // list, so a click anywhere else dismisses it. Input only where the card rests.
    PopupWindow {
        id: menuPopup
        objectName: "beadMenuPopup"
        visible: false
        grabFocus: true
        anchor.item: row
        anchor.rect.x: slot.menuX
        anchor.rect.y: menuFrame.bottomRoom - slot.hitMargin - Theme.s2
        anchor.rect.width: 1
        anchor.rect.height: 1
        // qmllint disable missing-type
        anchor.edges: Edges.Top | Edges.Left
        anchor.gravity: Edges.Top
        anchor.adjustment: PopupAdjustment.SlideX | PopupAdjustment.FlipY
        // qmllint enable missing-type
        implicitWidth: menuFrame.implicitWidth
        implicitHeight: Math.max(1, menuPanel.height + menuFrame.topRoom + menuFrame.bottomRoom)
        color: "transparent"
        mask: Region { item: menuFrame.restItem }
        onVisibleChanged: {
            if (visible) {
                menuFrame.enter();
                Qt.callLater(() => menuPanel.forceActiveFocus());
            } else {
                slot.menuKey = "";
                slot.menuSnapshot = null;
            }
        }
        GoosePopoverFrame {
            id: menuFrame
            anchors.fill: parent
            menu: true
            onLeaveFinished: menuPopup.visible = false
            GaggleBeadMenu {
                id: menuPanel
                x: menuFrame.sideRoom
                y: menuPopup.implicitHeight - menuFrame.bottomRoom - height
                strip: slot
                item: slot.menuItem
                reachable: slot.reachable
                count: slot.items.length
                screenWidth: menuPopup.screen ? menuPopup.screen.width : GooseMetrics.px(1280)
                onCloseRequested: animated => slot.closeMenu(animated)
            }
        }
    }
}
