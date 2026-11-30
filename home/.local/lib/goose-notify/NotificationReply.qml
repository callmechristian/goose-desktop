pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import "style"

// Reply to an app's own notification (an app that offers `inline-reply`: Mail, and any other that does):
// the Quick Reply overlay in its design C look (QuickReplyCard.qml, the same card, the same dim, the same
// keys), for that one notification. The name, the card's lines and a field; no network picker, no position
// text, no Messenger calls. Enter hands the words to the host (notify.qml), which sends them through
// `Notification.sendInlineReply`; the overlay then closes. The app updates its own card.
//
// A sibling of QuickReply.qml, not a mode of it: that file is Messenger's list, polling and sends, and stays as
// it was. This one is opened with open(History.replyData(row)) by notify.qml, which also
//   - keeps the notification alive while this is open on it (an expiry or a dismiss of its card waits),
//   - calls sent(id) once it has sent the words, and lose(id, why) when the notification is gone or can
//     no longer be answered: the words stay in the field, a plain line says why, and nothing is sent.
//
// Rules it keeps from quick reply: exclusive keyboard only while open (handed back at once when closing),
// Esc closes on its RELEASE (a key still held would reach the window below, a game included), a click
// outside the card closes it (on another monitor: the dismiss shortcut, which QuickReply.qml owns and
// notify.qml forwards to clickedAway()), the messages stay hidden while presenting, and nothing here logs
// a name, a line, a draft or a placeholder. Drafts live in memory by notification id until they are sent.
Scope {
    id: root

    // The active modes (names), bound by notify.qml.
    property var modes: []
    readonly property bool presenting: modes.indexOf("xhr1s-presentation") >= 0
    // The overlay is up (it also counts while it fades out; the keyboard is given back at once).
    readonly property bool shown: ready
    // The overlay's root item, for checks that measure the layout.
    readonly property Item surface: stage

    property bool ready: false
    property bool closing: false
    property bool escapeDown: false
    property real veil: 0
    property real lift: 0
    property var targetScreen: Quickshell.screens[0] ?? null
    property real nowMs: Date.now()

    // The notification this is open on (0 while closed) and what is shown of it (History.replyData).
    property int openId: 0
    property var data: null
    property var drafts: ({})               // by notification id; kept until sent
    property string lostWhy: ""             // why nothing can be sent now ("" while it can), without what happens to the words
    // What the card says: the reason, then where the words are. Mail never received them, so once the notification
    // is gone they are put on the clipboard at once (copyWords) and the line says so, never "kept" for a field that goes away.
    readonly property string lost: lostWhy.length === 0 ? "" : lostWhy + (card.text.trim().length === 0 ? ""
        : copyState === "ok" ? " Your words are on the clipboard."
        : copyState === "failed" ? " Copy your words before you close this." : "")
    property string copyState: ""           // "" (nothing to copy), "pending", "ok" or "failed"
    property string copyText: ""            // the words on their way to wl-copy; memory only
    property string copyQueued: ""          // newer words that arrived while wl-copy was still running (memory only)
    property bool copyBusy: false
    property bool copyDone: false
    property bool sentOnce: false           // the words of this opening were handed over

    signal sendRequested(int id, string text)   // the host answers at once with sent(id) or lose(id, why)
    signal finished(int id, bool sent)          // the overlay is gone (after its fade)

    // The card wants a Messenger-shaped item: a person (never a group, no networks) and their lines.
    readonly property var item: data ? {
        key: "n:" + data.id, name: data.name, group: false, networks: [],
        recent: data.lines.map(line => ({fromMe: false, sender: "", text: line})),
        lastIncomingMs: data.timeMs, lastAtMs: data.timeMs
    } : null

    // ---- Public

    // Shows the overlay on one notification. Called again while it is up it moves to that notification (or only
    // takes the keyboard back for the same one, with its lines updated); the field's words stay.
    function open(shownData) {
        if (!shownData || !Number.isInteger(shownData.id))
            return
        if (closing)
            settle()
        if (ready) {
            if (shownData.id === openId) {
                data = shownData
            } else {
                data = shownData
                openId = shownData.id
                lostWhy = ""
                copyState = ""
                sentOnce = false
                card.setText(drafts[openId] || "")
            }
            focusSoon()
            return
        }
        begin(shownData)
    }
    function close() {
        if (!ready || closing)
            return
        closing = true
        entrance.stop()
        departure.start()
    }
    // The notification was replaced in place (new lines): the card follows; the field is left alone.
    function update(shownData) {
        if (ready && shownData && shownData.id === openId)
            data = shownData
    }
    // The host sent the words: the draft is spent and the overlay closes.
    function sent(id) {
        if (!ready || closing || id !== openId)
            return
        sentOnce = true
        delete drafts[id]
        card.setText("")
        close()
    }
    // Nothing can be sent to this notification any more (the app withdrew it, or no longer takes a reply):
    // the words stay in the field and go to the clipboard at once, and a plain line says so. (Also while the overlay
    // fades out after Esc: those words would be lost with the draft otherwise.)
    function lose(id, why) {
        if (!ready || id !== openId || sentOnce)
            return
        lostWhy = why
        copyWords()
    }
    // The notification is gone and the overlay is not on it: its draft has nothing to come back to.
    function forget(id) {
        if (id !== openId)
            delete drafts[id]
    }
    // A click on another monitor (popup-dismiss.lua dispatches the dismiss shortcut, which notify.qml forwards).
    function clickedAway() {
        if (!ready)
            return
        if (closing)
            settle()
        else
            close()
    }

    // ---- State for checks (never a name, a line, a draft or a placeholder)
    function status() {
        return JSON.stringify({
            shown: ready, closing: closing, id: openId, keyboard: ready && !closing, field: card.field.activeFocus,
            length: card.text.length, hidden: presenting, messages: card.messagesShown, lines: data ? data.lines.length : 0,
            lost: lostWhy.length > 0, error: lostWhy.length > 0, copy: copyState, drafts: Object.keys(drafts), veil: veil, escapeDown: escapeDown,
            sentOnce: sentOnce
        })
    }
    function capture(path, done) {
        stage.grabToImage(result => { result.saveToFile(path); if (done) done() })
    }

    // ---- Opening and closing
    function begin(shownData) {
        entrance.stop()
        departure.stop()
        targetScreen = Quickshell.screens.find(s => s.name === Hyprland.focusedMonitor?.name) ?? Quickshell.screens[0]
        veil = 0
        lift = 0
        data = shownData
        openId = shownData.id
        lostWhy = ""
        copyState = ""
        sentOnce = false
        nowMs = Date.now()
        card.setText(drafts[openId] || "")
        ready = true
        // The field takes the keyboard before the window shows, so the first key is never lost.
        focusSoon()
        Qt.callLater(() => entrance.start())
    }
    function settle() {
        departure.stop()
        finish()
    }
    // Esc closes on its release, not its press: closing hands the keyboard back to the window below at once, and
    // a key still held then reaches that window. A release that never comes closes after a while.
    function escapePressed() {
        if (!ready || closing)
            return
        escapeDown = true
        escapeHold.restart()
    }
    function escapeReleased() {
        if (!escapeDown)
            return
        escapeDown = false
        escapeHold.stop()
        close()
    }
    // After the fade: the lines are dropped; the drafts stay (those of a notification that is gone do not).
    function finish() {
        const id = openId
        const spent = sentOnce
        if (lostWhy.length > 0) {
            copyWords()                       // the last words, even those typed since the last copy
            delete drafts[id]
        }
        ready = false
        closing = false
        escapeDown = false
        escapeHold.stop()
        veil = 0
        openId = 0
        data = null
        lostWhy = ""
        copyState = ""
        sentOnce = false
        card.setText("")
        finished(id, spent)
    }
    function focusSoon() {
        refocus()
        Qt.callLater(refocus)
    }
    function refocus() {
        if (ready && !closing)
            card.focusField()
    }
    function edited(text) {
        if (!openId)
            return
        if (text.length)
            drafts[openId] = text
        else
            delete drafts[openId]
        if (lostWhy.length > 0)
            copyTimer.restart()               // words typed after the notification went are copied too
    }
    // The words go to the clipboard with wl-copy: the text on its stdin (never in argv, a log or a file), a holder that
    // outlives this process, and no focus needed (Hyprland offers wlr-data-control). If wl-copy cannot run, Qt's own
    // clipboard (Quickshell.clipboardText: this overlay holds the keyboard, so it may set the selection) is the fallback.
    function copyWords() {
        copyTimer.stop()
        const text = card.text
        if (text.trim().length === 0) {
            copyState = ""
            return
        }
        // (our own flag, not copier.running: that is still true inside onExited)
        if (copyBusy)
            copyQueued = text
        else
            startCopy(text)
    }
    function startCopy(text) {
        copyBusy = true
        copyText = text
        copyState = "pending"
        copier.stdinEnabled = true            // (closed again after the write: wl-copy reads to its end)
        copier.running = true
    }
    // wl-copy exited (or could not start): where the words are now.
    function copyResult(code) {
        const text = copyText
        copyText = ""
        copyDone = true
        if (code === 0) {
            copyState = "ok"
        } else {
            Quickshell.clipboardText = text
            copyState = Quickshell.clipboardText === text ? "ok" : "failed"
        }
    }
    // The process object is idle again (`running` goes false after `exited`, so a new run cannot start before this).
    function copyFinished() {
        if (!copyDone)
            copyResult(-1)
        copyDone = false
        copyBusy = false
        // Newer words arrived meanwhile (the overlay may be gone by now, so they were kept here, not read from the field).
        if (copyQueued.length > 0) {
            const next = copyQueued
            copyQueued = ""
            Qt.callLater(() => root.startCopy(next))
        }
    }
    function send() {
        if (!ready || closing || !data)
            return
        const text = card.text.trim()
        if (!text.length)
            return
        if (lostWhy.length > 0) {
            copyWords()
            return
        }
        sendRequested(openId, text)
    }

    // ---- Geometry: the card sits where quick reply's focused card does (near the top third)
    readonly property real legendHeight: Theme.s10
    readonly property real cardY: {
        const room = stage.height
        const lowest = Theme.s6
        const highest = room - card.height - legendHeight - Theme.s6
        return Math.round(Math.max(lowest, Math.min(room * 0.28, highest)))
    }

    Timer {
        id: copyTimer
        interval: 250
        onTriggered: root.copyWords()
    }
    Process {
        id: copier
        command: ["wl-copy", "--type", "text/plain;charset=utf-8"]
        stdinEnabled: true
        onStarted: {
            write(root.copyText)
            stdinEnabled = false
        }
        onExited: code => root.copyResult(code)
        // A command that could not start never exits: it only stops running.
        onRunningChanged: if (!running && root.copyBusy) root.copyFinished()
    }
    Timer {
        id: escapeHold
        interval: 1500
        onTriggered: root.escapeReleased()
    }
    Timer {
        id: clock
        interval: 30000
        repeat: true
        running: root.ready
        onTriggered: root.nowMs = Date.now()
    }

    ParallelAnimation {
        id: entrance
        NumberAnimation { target: root; property: "veil"; to: 1; duration: Theme.durBase; easing.type: Theme.easeStandard }
        NumberAnimation {
            target: root; property: "lift"; to: 1; duration: Theme.durBase
            easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.easeEmphasized
        }
    }
    SequentialAnimation {
        id: departure
        NumberAnimation { target: root; property: "veil"; to: 0; duration: Theme.durFast; easing.type: Theme.easeStandard }
        ScriptAction { script: root.finish() }
    }
    // The input region of a closing overlay: none, so clicks reach whatever is under the fade.
    Region { id: passThrough }

    PanelWindow {
        id: window
        visible: root.ready
        screen: root.targetScreen
        anchors { top: true; bottom: true; left: true; right: true }
        color: Theme.clear
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "goose-quick-reply"
        WlrLayershell.layer: WlrLayer.Overlay
        // Closing gives the keyboard back at once: keys typed during the fade reach the window
        // below, not a field that no longer takes them.
        WlrLayershell.keyboardFocus: root.closing ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive
        mask: root.closing ? passThrough : null

        FocusScope {
            id: stage
            anchors.fill: parent
            focus: true
            Accessible.role: Accessible.Dialog
            Accessible.name: "Reply"
            Keys.onPressed: event => {
                if (event.key === Qt.Key_Escape) {
                    if (!event.isAutoRepeat)
                        root.escapePressed()
                    event.accepted = true
                }
            }
            Keys.onReleased: event => {
                if (event.key === Qt.Key_Escape) {
                    if (!event.isAutoRepeat)
                        root.escapeReleased()
                    event.accepted = true
                }
            }

            // The screen dims behind the cards.
            Rectangle {
                anchors.fill: parent
                color: Theme.scrim
                opacity: root.veil
            }
            // A click anywhere outside the card closes it.
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.AllButtons
                onClicked: root.close()
            }

            // The card and its shadow enter together: fade, 6px rise, 0.98 -> 1.
            Item {
                id: column
                anchors.horizontalCenter: parent.horizontalCenter
                width: card.width
                height: parent.height
                opacity: root.veil
                layer.enabled: root.veil > 0 && root.veil < 1
                scale: 0.98 + 0.02 * root.lift
                transformOrigin: Item.Top
                transform: Translate { y: Math.round((1 - root.lift) * Theme.space(1.5)) }

                QuickReplyCard {
                    id: card
                    x: Math.round((column.width - width) / 2)
                    y: root.cardY
                    item: root.item
                    photo: root.data ? root.data.image : ""
                    nowMs: root.nowMs
                    whereText: root.data ? root.data.where : ""
                    placeholderText: root.data ? root.data.placeholder : ""
                    hidden: root.presenting
                    errorText: root.lost
                    onTextEdited: text => root.edited(text)
                    onSendRequested: root.send()
                    onEscapePressed: root.escapePressed()
                    onEscapeReleased: root.escapeReleased()
                }

                // The keys.
                Row {
                    id: legend
                    objectName: "notificationReplyLegend"
                    x: Math.round((column.width - width) / 2)
                    y: root.cardY + card.height + Theme.s4
                    spacing: Theme.s4
                    GooseKeyHint {
                        keys: "Enter"
                        label: "Send"
                    }
                    GooseKeyHint {
                        keys: "Esc"
                        label: "Close"
                    }
                }
            }
        }
    }
}
