import QtQuick
import Quickshell
import "style"
import "History.js" as History

// For tests/test_notify.py (a scratch copy of goose-notify sits beside it, its kit linked from this repo): one
// NotificationCard in a FloatingWindow of a real Quickshell (offscreen). Buttons are clicked in code (offscreen has
// no pointer): which exist, in which order, what each says; the X on hover; the countdown and its pause.
// Logs PASS and FAIL lines, then ALL PASSED or FAILED n.
FloatingWindow {
    id: win
    visible: true
    implicitWidth: 500
    implicitHeight: 400
    color: "#101214"

    property int failures: 0
    property var heard: []
    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }
    function find(item, name) {
        if (!item) return null;
        if (item.objectName === name) return item;
        const kids = item.data || item.children || [];
        for (let i = 0; i < kids.length; ++i) {
            const hit = find(kids[i], name);
            if (hit) return hit;
        }
        return null;
    }
    function row(extra) {
        const base = {id: 5, appName: "Gaggle", appIcon: "", desktopEntry: "gaggle", summary: "Mina Park", body: "Hello", urgency: 1,
                      expireTimeout: -1, image: "", actions: [{identifier: "default", text: "Open"}, {identifier: "read", text: "Mark read"}],
                      hints: {category: "im.received", "x-goose-conversation": "gaggle:person:12", "x-goose-label": "WhatsApp",
                              "x-goose-count": 3, "x-goose-lines": ["a", "b", "c"]}};
        return History.describe(Object.assign(base, extra || {}), Date.now());
    }
    property var payload: History.cardData(row(), 0)

    NotificationCard {
        id: card
        x: 40
        y: 40
        d: win.payload
        animateIn: false
        onActivated: win.heard.push("activated")
        onMiddleActivated: win.heard.push("middle")
        onDismissed: win.heard.push("dismissed")
        onExpired: win.heard.push("expired")
        onActionRequested: action => win.heard.push("action " + action)
        onReplyRequested: key => win.heard.push("reply " + key)
    }

    property int at: 0
    readonly property var steps: [
        () => {
            check("Reply first, then the app's actions; default is the card's own click", win.payload.buttons.map(b => b.label), ["Reply", "Mark read"]);
            check("a Reply button and a Mark read button exist, no default button",
                  [!!find(card, "notificationAction-5-reply"), !!find(card, "notificationAction-5-read"), !!find(card, "notificationAction-5-default")],
                  [true, true, false]);
            check("the dismiss X is hidden until the pointer is on the card", find(card, "notificationDismiss-5").visible, false);
            check("a message card has the app line, a lead and text (a height)", card.height > 100, true);
        },
        () => { find(card, "notificationAction-5-reply").clicked(); find(card, "notificationAction-5-read").clicked(); },
        () => check("Reply names the conversation; the other button asks for its action", win.heard, ["reply person:12", "action read"]),
        () => { win.heard = []; card.previewState = "hover"; },
        () => check("on hover the X shows", find(card, "notificationDismiss-5").visible, true),
        () => find(card, "notificationDismiss-5").clicked(),
        () => check("the X dismisses", win.heard, ["dismissed"]),
        () => { win.heard = []; card.previewState = ""; card.paused = true; card.d = Object.assign(History.cardData(row(), 300), {gen: 1}); },
        () => {},
        () => {},
        () => check("a paused card does not expire", win.heard, []),
        () => { card.paused = false; },
        () => {},
        () => {},
        () => check("and expires once released", win.heard, ["expired"]),
        () => { win.heard = []; card.d = Object.assign(History.cardData(row({urgency: 2, expireTimeout: 0}), 0), {gen: 2}); },
        () => {},
        () => check("a critical card with no timeout never expires, and shows no countdown bar",
                    [win.heard, card.critical, find(card, "notificationProgress-5").visible], [[], true, false]),
        () => { card.d = Object.assign(History.cardData(row({hints: {}, actions: [{identifier: "default", text: "Open"}, {identifier: "a", text: "A"}, {identifier: "b", text: "B"},
                                                                    {identifier: "c", text: "C"}, {identifier: "d", text: "D"}]}), 0), {gen: 3}); },
        () => check("at most three buttons, none of them Reply for a card that is not a conversation",
                    card.d.buttons.map(b => b.label), ["A", "B", "C"]),
        // An app's own notification that takes a reply (Mail): Reply first, no plain inline-reply button, no Messenger key.
        () => {
            win.heard = [];
            card.d = Object.assign(History.cardData(History.describe({id: 5, appName: "Mailgoose", appIcon: "", desktopEntry: "mailgoose", summary: "Dariana K.",
                body: "Hi", urgency: 1, expireTimeout: -1, image: "", hints: {}, hasInlineReply: true, inlineReplyPlaceholder: "Reply to Dariana K.",
                actions: [{identifier: "default", text: "Open"}, {identifier: "inline-reply", text: "Reply"}, {identifier: "done", text: "Done"}]}, Date.now()), 0), {gen: 4});
        },
        () => check("an inline-reply card: Reply, then Done; the inline-reply action is no button",
                    [card.d.buttons.length, card.d.buttons.map(b => b.label), !!find(card, "notificationAction-5-reply"), !!find(card, "notificationAction-5-done"),
                     !!find(card, "notificationAction-5-inline-reply")],
                    [2, ["Reply", "Done"], true, true, false]),
        () => check("it carries no Super+. hint (that is Gaggle's key)", find(card, "notificationReplyKey-5").visible, false),
        () => find(card, "notificationAction-5-reply").clicked(),
        () => check("its Reply names the notification, not a conversation", win.heard, ["reply n:5"]),
        () => { card.d = Object.assign(History.cardData(row(), 0), {gen: 5}); },
        () => check("Gaggle's Reply still carries Super+.", [find(card, "notificationReplyKey-5").visible, card.d.replyKey], [true, "person:12"])
    ]
    Timer {
        interval: 250
        running: true
        repeat: true
        onTriggered: {
            if (win.at >= win.steps.length) {
                stop();
                console.log(win.failures === 0 ? "ALL PASSED" : "FAILED " + win.failures);
                Qt.exit(win.failures === 0 ? 0 : 1);
                return;
            }
            win.steps[win.at++]();
        }
    }
}
