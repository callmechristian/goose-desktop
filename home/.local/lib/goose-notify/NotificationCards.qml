import QtQuick
import Quickshell
import Quickshell.Wayland
import "style"

// The popup stack: up to three cards at the top right of one screen, newest on top, 12 px from
// the top and 18 px from the right (what mako had). It is a layer-shell window above the windows
// and below the drawing overlay (WlrLayer.Top), takes no keyboard focus, and its input mask
// covers only the stack. While a game is fullscreen (`overlay`) it moves to WlrLayer.Overlay:
// Hyprland draws the Top layer under a fullscreen window, so a card that shows then (a critical one,
// or any with "Show banners while gaming" on) would otherwise land behind the game. Cards come and go through present() and leave(); the host (notify.qml)
// owns the queue, the timers' meaning and every Notification object, and answers the signals.
Scope {
    id: cards

    property var screen: null                 // the ShellScreen to draw on
    property bool overlay: false              // draw on the Overlay layer (a fullscreen game is running)
    readonly property string layerName: overlay ? "overlay" : "top"
    property bool paused: false               // a test hold, besides the pointer on the stack
    readonly property bool hovered: stackHover.hovered
    property int more: 0                      // waiting beyond three: "N more in the center"
    readonly property int count: list.count
    property bool backdrop: false             // screenshots: the Graphite canvas behind the cards
    property double now: Date.now()

    signal activated(int id)
    signal middleActivated(int id)
    signal dismissed(int id)
    signal expired(int id)
    signal actionRequested(int id, string action)
    signal replyRequested(string key)
    signal removed(int id)                    // a card has left and been taken off

    // ---- What is on screen: ids in a ListModel (delegates stay put as data changes) and each
    // card's data in `store`, replaced on a replace (rev bumps so the delegate reads it again).
    property var store: ({})
    ListModel { id: list }
    function indexOf(id) {
        for (let i = 0; i < list.count; ++i)
            if (list.get(i).nid === id) return i;
        return -1;
    }
    function has(id) { return indexOf(id) >= 0; }
    function ids() {
        const out = [];
        for (let i = 0; i < list.count; ++i)
            if (!list.get(i).exiting) out.push(list.get(i).nid);
        return out;
    }
    // Adds a card: at the top (a new arrival) or the bottom (an older one a free place brought up).
    function present(data, atTop, animate) {
        if (indexOf(data.id) >= 0) { refresh(data); return; }
        cards.now = Date.now();               // the clock only ticks while cards show: read it fresh for this one
        store[data.id] = data;
        const row = {nid: data.id, rev: 0, exiting: false, animate: animate !== false};
        if (atTop) list.insert(0, row);
        else list.append(row);
    }
    // A replace: the same card, new data, its timer started over, no entrance animation.
    function refresh(data) {
        const i = indexOf(data.id);
        if (i < 0) return;
        cards.now = Date.now();
        store[data.id] = data;
        list.setProperty(i, "rev", list.get(i).rev + 1);
    }
    // The card fades out over durFast and is taken off (then removed() tells the host).
    function leave(id) {
        const i = indexOf(id);
        if (i >= 0 && !list.get(i).exiting) {
            list.setProperty(i, "exiting", true);
            sliding = true;
        }
    }
    function clear() {
        for (let i = list.count - 1; i >= 0; --i) {
            const id = list.get(i).nid;
            list.remove(i);
            delete store[id];
        }
    }
    // The others slide up over durBase only when a card leaves, never when one arrives.
    property bool sliding: false
    function taken(id) {
        const i = indexOf(id);
        if (i < 0) return;
        list.remove(i);
        delete store[id];
        removed(id);
        slideEnd.restart();
    }
    Timer { id: slideEnd; interval: Theme.durBase + 50; onTriggered: cards.sliding = false }

    function capture(path) {
        cards.backdrop = true;
        Qt.callLater(() => shot.grabToImage(result => {
            result.saveToFile(path);
            cards.backdrop = false;
        }));
    }

    // Ticks only while a card shows; present() and refresh() read the clock themselves, so the first
    // card after a quiet stretch never measures its age against a clock that stopped with the last card.
    readonly property bool clockRunning: clock.running
    Timer {
        id: clock
        interval: 30000
        repeat: true
        running: list.count > 0
        onTriggered: cards.now = Date.now()
    }

    PanelWindow {
        id: window
        screen: cards.screen
        visible: list.count > 0
        anchors { top: true; right: true }
        margins { top: 0; right: 0 }
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "goose-notifications"
        WlrLayershell.layer: cards.overlay ? WlrLayer.Overlay : WlrLayer.Top
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        mask: Region { item: stack }
        // Room for the shadow around the stack; the stack itself sits where mako's did.
        readonly property real room: GooseMetrics.px(28)
        implicitWidth: stack.width + GooseMetrics.px(18) + room
        implicitHeight: GooseMetrics.px(12) + stack.height + room

        // The window's whole drawing, so a check can photograph it (with a canvas behind it).
        Item {
            id: shot
            x: 0
            y: 0
            width: window.implicitWidth
            height: window.implicitHeight
            Rectangle {
                anchors.fill: parent
                visible: cards.backdrop
                color: Theme.bg
            }
        }

        Column {
            id: stack
            parent: shot
            anchors.right: parent.right
            anchors.rightMargin: GooseMetrics.px(18)
            anchors.top: parent.top
            anchors.topMargin: GooseMetrics.px(12)
            width: GooseMetrics.px(380)
            spacing: GooseMetrics.px(10)
            HoverHandler { id: stackHover }
            move: Transition {
                enabled: Theme.motion && cards.sliding
                NumberAnimation { properties: "y"; duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
            Repeater {
                model: list
                NotificationCard {
                    id: shown
                    required property int nid
                    required property int rev
                    required property bool exiting
                    required property bool animate
                    d: (rev, cards.store[nid])
                    leaving: exiting
                    now: cards.now
                    paused: cards.paused || stackHover.hovered
                    animateIn: animate
                    onActivated: cards.activated(nid)
                    onMiddleActivated: cards.middleActivated(nid)
                    onDismissed: cards.dismissed(nid)
                    onExpired: cards.expired(nid)
                    onActionRequested: action => cards.actionRequested(nid, action)
                    onReplyRequested: key => cards.replyRequested(key)
                    onGone: cards.taken(nid)
                }
            }
            // More than three waiting: a quiet line under the stack (text only; the center opens from the bell).
            Item {
                width: stack.width
                height: more.visible ? more.height : 0
                visible: cards.more > 0
                Rectangle {
                    id: more
                    objectName: "notificationMore"
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: moreText.implicitWidth + 2 * Theme.s3
                    height: moreText.implicitHeight + Theme.s2
                    radius: height / 2
                    color: Theme.raised
                    border.width: Theme.hairline
                    border.color: Theme.line
                    Accessible.role: Accessible.StaticText
                    Accessible.name: moreText.text
                    Text {
                        id: moreText
                        anchors.centerIn: parent
                        text: cards.more + " more in the center"
                        textFormat: Text.PlainText
                        color: Theme.textMuted
                        font.family: Theme.font
                        font.pixelSize: Theme.fontCaption
                    }
                }
            }
        }
    }
}
