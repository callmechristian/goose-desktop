pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import "style"
import "GaggleClient.js" as Gaggle

// Quick reply (design C, Focus): Super+. shows the conversations of the last few hours, the most
// recent incoming one as a big card with its last messages and the reply field inside it, two
// smaller cards above and below. Typing starts at once in the field of the focused card, Enter
// sends (and marks that chat read, as replying on a phone does), the arrows move through the
// conversations, Tab changes the network of a person who has several, Esc closes.
//
// It is a toggleable chat overlay: a send does not close it. The words leave the field and show at
// once as the last bubble of that conversation, which stays focused (replying moves it to the top
// of the core's list; the focus follows its key), and the list is read again now and 1.5 s later so
// the core's stored line takes the place of the one shown. Super+. again, Esc (one tap, from
// anywhere in the overlay, a send in flight or a draft of several lines included) or a click outside
// the cards closes it. While it is up it looks at the list every 4 s; new lines of the focused
// conversation join it without touching the field. notify.qml reads `focusedConversation` to keep
// that conversation's own notification cards off the screen meanwhile.
//
// Hosted by notify.qml (`Loader { source: "QuickReply.qml" }`), which binds `modes` and calls
// open(), close() and notificationArrived(). The one NotificationServer lives in notify.qml; this
// file declares none. It declares its own GlobalShortcuts (appid goose-notify: quick-reply, which
// Hyprland's Super+. dispatches, and dismiss, which popup-dismiss.lua sends for a click on another
// monitor), its overlay window (namespace goose-quick-reply) and the toast for a send that ends
// after the overlay was closed.
//
// The focused card shows the conversation as a thread (QuickReplyThread.qml): the time of every line, the status of
// mine (clock, check, two checks, two in the accent once read, "Played", "Failed" with a Retry), the days, and
// further back through what was said (the wheel, PageUp/PageDown from the reply field; older pages are asked of the core
// when the oldest line comes near, GET /v1/quick/lines). The thread's window is as high as the screen allows
// (windowHeight), so the card never grows while you scroll. What is loaded older lives here, by conversation.
//
// Data: Messenger's local API (GaggleClient.js). api.json (GOOSE_GAGGLE_API_FILE, else
// ~/.local/share/gaggle/api.json) is watched and read again after any 401. The list is fetched
// when the overlay opens, when a Messenger notification arrives in this process (notificationArrived),
// after a send and every 4 s while it is open; /v1/events is never opened (an event-stream client counts as
// the app being in use). Showing messages reads nothing on the networks: the overlay marks a chat
// read only when it sends.
//
// Privacy: nothing here logs a name, a message, a draft or the token. Drafts and the list live in
// memory only (the list, the older lines loaded and the lines shown for a send are dropped when the overlay
// closes, drafts stay until sent). Scrolling reads nothing on the networks. While the presentation mode is on,
// the messages, times, statuses and days stay hidden and no older page is asked for (names and the field still work).
Scope {
    id: root

    // The active modes (names), bound by notify.qml.
    property var modes: []
    readonly property bool presenting: modes.indexOf("xhr1s-presentation") >= 0
    // The overlay is up (it also counts while it fades out; the keyboard is given back at once).
    readonly property bool shown: ready
    // The overlay's root item, for checks that measure the layout.
    readonly property Item surface: stage
    // How often the open overlay looks at the list again (a test makes it short).
    property int pollInterval: 4000
    // The dismiss shortcut was pressed: notify.qml closes the Reply overlay of an app's own notification on it too.
    signal dismissShortcut()
    // The conversation key ("person:12", "chat:5") the open overlay has focused; "" while it is closed,
    // closing or has no list yet. notify.qml keeps that conversation's cards off the screen.
    readonly property string focusedConversation: ready && !closing ? focusKey : ""

    // ---- Connection
    // GOOSE_GAGGLE_API_FILE points tests at a fake core's api.json.
    readonly property string apiPath: Quickshell.env("GOOSE_GAGGLE_API_FILE")
        || (Quickshell.env("HOME") ? Quickshell.env("HOME") + "/.local/share/gaggle/api.json" : "")
    property var api: null                  // {addr, token} or null (no Gaggle)
    property bool apiChecked: false         // api.json has been read (or found missing) once
    property var afterReload: null          // what to run once api.json was read again (after a 401)
    property bool authRetried: false        // a 401 already made api.json be read again: a second one is an answer

    // ---- The overlay
    property bool ready: false
    property bool closing: false
    property bool escapeDown: false        // Esc pressed in the overlay, not yet released
    property real veil: 0                   // opacity
    property real lift: 0                   // entrance: 6px rise and 0.98 -> 1
    property var targetScreen: Quickshell.screens[0] ?? null
    property real nowMs: Date.now()

    // ---- The conversations
    // loading | ready | empty | down (Messenger isn't running) | failed (it answered with an error)
    property string phase: "loading"
    property string failure: ""
    property var items: []
    property int index: 0
    property string focusKey: ""
    property string targetKey: ""           // open(key) names a conversation: the list focuses it
    property bool loadedOnce: false
    property bool fetching: false
    property bool refetchQueued: false
    property var request: null
    property var sendRequest: null
    // How long the core may take to answer (QML's XMLHttpRequest has no timeout of its own, so
    // fetchWatch and sendWatch below keep the clock). Checks shorten it.
    property int requestTimeout: Gaggle.REQUEST_TIMEOUT
    property int generation: 0              // a fetch that finishes after the overlay closed (or reopened) is ignored
    property string pendingText: ""         // typed before the list arrived
    property var drafts: ({})               // by key; kept until sent
    property var networkPicks: ({})         // by key: a network chosen with Tab
    property var attempts: ({})             // by key (or "retry:<key>:<line>"): {id, text, network} of the last send, so a retry repeats its request id
    property var ownLines: ({})             // by key: lines sent from this overlay that the list does not hold yet
    // What was loaded of each conversation's thread, by key: {lines (the core's, oldest first), hasMore (null: not asked
    // yet), loading, failed, unsupported, reloaded (the last page was asked before a message the core had lost)}.
    // Not on `items`: the list is replaced at every look. At most THREADS_KEPT
    // conversations and THREAD_CAP lines each; dropped with the overlay.
    property var threads: ({})
    property var threadOrder: []            // the keys of `threads`, the least recently used first
    property int threadsRev: 0              // counts changes to `threads`, for the bindings that read it
    property var olderRequest: null
    property var retryRequest: null
    property int olderFetches: 0            // pages asked for since the overlay opened (checks)
    property int session: 0                 // counts the openings: a send that ends in a later one is not its
    property int fetches: 0                 // lists asked for since the overlay opened (checks)
    property string sendError: ""
    property bool sending: false

    readonly property var focused: index >= 0 && index < items.length ? items[index] : null
    readonly property string network: focused ? (networkPicks[focused.key] || focused.replyNetwork) : ""
    readonly property string positionText: focused && items.length > 1 ? (index + 1) + " of " + items.length : ""
    readonly property real smallHeight: GooseMetrics.px(52)
    readonly property real gap: Theme.s2
    // The focused conversation's thread: the lines loaded older than the poll's, and the poll's own.
    readonly property var record: { threadsRev; return focusKey.length ? (threads[focusKey] || null) : null }
    readonly property var threadLines: {
        threadsRev
        return focused && !presenting ? Gaggle.mergeThread(record ? record.lines : [], focused.lines) : []
    }
    // (the record is changed in place, so these read the counter too: a binding is not told of a change inside an object)
    readonly property bool paging: { threadsRev; return !!focused && !(record && record.unsupported) && threadLines.length > 0 && threadLines[0].id > 0 }
    readonly property bool moreOlder: { threadsRev; return record && record.hasMore !== null ? record.hasMore : (!!focused && focused.recentMore) }
    readonly property bool loadingOlder: { threadsRev; return !!record && record.loading }
    readonly property bool olderFailed: { threadsRev; return !!record && record.failed }

    // ---- Public

    // Shows quick reply on `key` ("person:12", "chat:5"); "" means the newest. Called again while
    // it is up it moves to that conversation (an empty key just takes the keyboard back).
    function open(key) {
        const wanted = typeof key === "string" ? key.replace(/^gaggle:/, "") : ""
        const valid = /^(person|chat):[0-9]+$/.test(wanted) ? wanted : ""
        if (closing)
            settle()
        if (ready) {
            if (valid) {
                const at = Gaggle.indexOfKey(items, valid)
                if (at >= 0) {
                    setIndex(at)
                } else {
                    targetKey = valid
                    refresh()
                }
            } else if (phase !== "ready") {
                refresh()               // the hotkey again: another try for an empty, failed or not-running list
            }
            focusSoon()
            return
        }
        targetKey = valid
        begin()
        refresh()
    }
    function close() {
        if (!ready || closing)
            return
        closing = true
        entrance.stop()
        departure.start()
    }
    // A Messenger notification arrived or was replaced in this process: look at the list again.
    function notificationArrived(conversation) {
        if (ready && !closing)
            refetchSoon.restart()
    }

    // ---- State for checks (never a name, a message, a draft or the token)
    function status() {
        const thread = card.thread.snapshot()
        return JSON.stringify({
            shown: ready, closing: closing, phase: phase, count: items.length, index: index, key: focusKey,
            port: api ? api.addr.split(":")[1] : "", network: network, networks: focused ? focused.networks.length : 0, loading: !focused,
            hidden: presenting, sending: sending, error: sendError.length > 0, keyboard: ready && !closing,
            field: card.field.activeFocus, length: card.text.length, photo: card.photoReady, messages: card.messagesShown, veil: veil, pending: pendingText.length,
            drafts: Object.keys(drafts), toast: sentToast.wanted, api: !!api, fetching: fetching,
            height: Math.round(stage.height), cardY: Math.round(cardY), failure: failure.length > 0,
            position: positionText, focusedConversation: focusedConversation, polling: refreshTimer.running,
            pollMs: refreshTimer.interval, fetches: fetches, waiting: Object.keys(ownLines).length,
            // the thread: counts and flags
            rows: thread.rows, olderRows: Math.max(0, thread.rows - (focused && !presenting ? focused.lines.length : 0)),
            hasMore: moreOlder && !presenting, loadingOlder: loadingOlder, olderFailed: olderFailed, olderFetches: olderFetches,
            atNewest: thread.atNewest, scrollY: thread.scrollY, viewport: thread.viewport, content: thread.content,
            windowHeight: Math.round(windowHeight), ticks: thread.ticks, days: thread.days, jump: thread.jump,
            retryable: thread.retryable, unsupported: !!record && record.unsupported, built: thread.built,
            newCount: thread.newCount, scrollable: thread.scrollable, paging: paging
        })
    }
    // The overlay's picture and the confirmation's, for the screenshots.
    function capture(path, done) {
        stage.grabToImage(result => { result.saveToFile(path); if (done) done() })
    }
    function captureToast(path, done) {
        toastHost.grabToImage(result => { result.saveToFile(path); if (done) done() })
    }
    function toastText() {
        return sentToast.text
    }

    // ---- Opening and closing
    function begin() {
        entrance.stop()
        departure.stop()
        targetScreen = Quickshell.screens.find(s => s.name === Hyprland.focusedMonitor?.name) ?? Quickshell.screens[0]
        veil = 0
        lift = 0
        items = []
        index = 0
        focusKey = ""
        loadedOnce = false
        pendingText = ""
        sendError = ""
        sending = false
        failure = ""
        authRetried = false
        ownLines = ({})
        dropThreads()
        olderFetches = 0
        fetches = 0
        ++session
        phase = "loading"
        nowMs = Date.now()
        card.setText("")
        ready = true
        // The field takes the keyboard before the window shows, so the first key is never lost.
        focusSoon()
        Qt.callLater(() => entrance.start())
        // api.json is read at start-up; if nothing came of it (no path, no signal), the overlay does not wait for ever.
        if (!apiChecked)
            apiWait.restart()
    }
    function settle() {
        departure.stop()
        finish()
    }
    // Esc closes on its release, not its press. Closing hands the keyboard back to the window
    // below at once, and a key still held then reaches that window: its release, and for some apps
    // the key itself. A release that never comes (the keyboard went elsewhere) closes after a while.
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
    // After the fade: nothing of the conversations is kept in memory (the drafts stay).
    function finish() {
        ready = false
        closing = false
        escapeDown = false
        escapeHold.stop()
        veil = 0
        ++generation
        fetchWatch.stop()
        afterSend.stop()
        refetchSoon.stop()
        if (retryRequest)
            retryRequest.abort()
        retryRequest = null
        retryWatch.stop()
        if (request)
            request.abort()
        request = null
        fetching = false
        refetchQueued = false
        items = []
        focusKey = ""
        pendingText = ""
        networkPicks = ({})
        ownLines = ({})
        dropThreads()
        sendError = ""
        sending = false
        card.setText("")
    }
    function focusSoon() {
        refocus()
        Qt.callLater(refocus)
    }
    function refocus() {
        if (!ready || closing)
            return
        if (focused || phase === "loading")
            card.focusField()
        else
            stage.forceActiveFocus()
    }
    // A click on another monitor (popup-dismiss.lua dispatches the dismiss shortcut).
    function clickedAway() {
        if (!ready)
            return
        if (closing) {
            settle()
        } else {
            close()
        }
    }
    // Super+. toggles: up (and not on its way out) it closes, otherwise it opens on the newest.
    function shortcut() {
        if (ready && !closing)
            close()
        else
            open("")
    }

    // ---- The list
    function refresh() {
        if (!ready || closing)
            return
        if (!apiChecked)
            return                      // api.json is still being read: apiSettled() comes back
        if (!api) {
            // No connection yet: read api.json again before saying Messenger isn't running. The watch
            // alone is not enough: a file whose folder did not exist when goose-notify started (it
            // starts at login, before gaggled) is never seen to appear.
            if (apiPath.length && !afterReload) {
                afterReload = () => { if (api) refresh(); else down() }
                apiFile.reload()
            } else if (!apiPath.length) {
                down()
            }
            return
        }
        if (fetching) {
            refetchQueued = true
            return
        }
        fetching = true
        ++fetches
        const asked = api
        const mine = ++generation
        fetchWatch.restart()
        request = Gaggle.fetchQuick(asked, result => {
            if (mine !== generation)
                return
            fetchWatch.stop()
            request = null
            fetching = false
            if (!ready)
                return
            if (result.status === 401 && !authRetried && !afterReload) {
                // The token changed (the core restarted): read api.json again, once.
                authRetried = true
                afterReload = () => refresh()
                apiFile.reload()
                return
            }
            if (result.status === 200 && result.items) {
                authRetried = false
                applyList(result.items)
            } else if (result.status === 0) {
                // One slow poll of a list already on screen is not "Messenger isn't running": keep it.
                if (!(result.timedOut && phase === "ready"))
                    down()
            } else {
                phase = "failed"
                failure = Gaggle.errorText(result)
                items = []
                focusKey = ""
            }
            if (refetchQueued) {
                refetchQueued = false
                refresh()
            }
        })
    }
    function down() {
        phase = "down"
        failure = ""
        items = []
        focusKey = ""
        loadedOnce = false
        Qt.callLater(refocus)
    }
    function apiSettled() {
        apiChecked = true
        const again = afterReload
        afterReload = null
        if (again) {
            again()
        } else if (ready && !closing && (phase === "loading" || phase === "down")) {
            refresh()
        }
    }
    function applyList(fetched) {
        const before = focusKey
        // My own sends the core has not stored yet stay at the end of their conversation; one it holds
        // replaces the line shown, so it appears once.
        const own = Gaggle.applyOwnLines(fetched, ownLines, Date.now())
        const list = own.items
        ownLines = own.waiting
        // The core lists a conversation only while it is recent (a message in the last hours, an unread one
        // in the last day, the top few): one that falls out of the list while it is being written to stays
        // as it was until the person moves away from it, so a background look never moves the focus.
        if (loadedOnce && !targetKey.length && before.length && Gaggle.indexOfKey(list, before) < 0) {
            const kept = Gaggle.indexOfKey(items, before)
            if (kept >= 0)
                list.splice(Math.min(kept, list.length), 0, items[kept])
        }
        items = list
        if (!list.length) {
            phase = "empty"
            focusKey = ""
            index = 0
            loadedOnce = true
            Qt.callLater(refocus)
            return
        }
        phase = "ready"
        let at = -1
        if (targetKey.length) {
            at = Gaggle.indexOfKey(list, targetKey)
            targetKey = ""
        }
        if (at < 0)
            at = loadedOnce ? Gaggle.indexOfKey(list, before) : 0
        if (at < 0)
            at = Math.min(Math.max(index, 0), list.length - 1)
        const first = !loadedOnce || list[at].key !== before
        loadedOnce = true
        index = at
        focusKey = list[at].key
        if (first)
            cancelOlder()
        absorb()
        if (first) {
            // Text typed while the list loaded joins the draft of the conversation that came up.
            const typed = pendingText
            pendingText = ""
            if (typed.length)
                drafts[focusKey] = (drafts[focusKey] || "") + typed
            card.setText(drafts[focusKey] || "")
            sendError = ""
        }
        focusSoon()
    }

    // ---- The thread: what was loaded of each conversation, and the pages of older lines
    function touchThreads() { ++threadsRev }
    // The record of a conversation's loaded lines (made when asked for); the least recently used beyond THREADS_KEPT go.
    function recordOf(key) {
        let rec = threads[key]
        if (!rec) {
            rec = {lines: [], hasMore: null, loading: false, failed: false, unsupported: false, reloaded: false}
            threads[key] = rec
        }
        const at = threadOrder.indexOf(key)
        if (at >= 0)
            threadOrder.splice(at, 1)
        threadOrder.push(key)
        while (threadOrder.length > Gaggle.THREADS_KEPT) {
            const gone = threadOrder.shift()
            if (gone === focusKey) {
                threadOrder.push(gone)
                break
            }
            delete threads[gone]
        }
        return rec
    }
    // What the list brought of the focused conversation joins what is loaded (its window slides on as lines arrive;
    // the core's own copies only, not my lines still waiting for it).
    function absorb() {
        const item = focused
        if (!item)
            return
        const rec = recordOf(item.key)
        const merged = Gaggle.absorbLines(rec.lines, Gaggle.storedLines(item.lines))
        if (merged.length > Gaggle.THREAD_CAP) {
            merged.splice(0, merged.length - Gaggle.THREAD_CAP)
            rec.hasMore = true
        }
        rec.lines = merged
        touchThreads()
    }
    function dropThreads() {
        cancelOlder()
        threads = ({})
        threadOrder = []
        ++threadsRev
    }
    // A page in flight belongs to the conversation that asked: moving, closing and reopening drop it.
    function cancelOlder() {
        if (olderRequest)
            olderRequest.abort()
        olderRequest = null
        olderWatch.stop()
        for (const key of Object.keys(threads))
            threads[key].loading = false
        touchThreads()
    }
    // The page of lines before the oldest one loaded (the thread asks when it comes near; `again` is a click on Try
    // again). Not while presenting; not for a core without the route or lines without ids; one page at a time.
    function loadOlder(again) {
        const item = focused
        if (!ready || closing || presenting || !item || !api || olderRequest)
            return
        const rec = recordOf(item.key)
        const oldest = threadLines.length > 0 ? threadLines[0] : null
        const more = rec.hasMore !== null ? rec.hasMore : item.recentMore
        if (!oldest || oldest.id <= 0 || rec.unsupported || !more || rec.loading || (rec.failed && !again))
            return
        if (rec.lines.length >= Gaggle.THREAD_CAP)
            return
        rec.loading = true
        rec.failed = false
        ++olderFetches
        touchThreads()
        const key = item.key
        const mine = session
        const limit = Math.min(Gaggle.PAGE, Gaggle.THREAD_CAP - rec.lines.length)
        olderWatch.restart()
        let handle = null
        handle = Gaggle.fetchLines(api, key, oldest.id, limit, result => {
            if (olderRequest === handle) {
                olderWatch.stop()
                olderRequest = null
            }
            const held = threads[key]
            // A page of an earlier opening, or of a conversation that is no longer the one in front, is not for this one.
            if (mine !== session || !held)
                return
            held.loading = false
            if (result.status === 401 && !authRetried && !afterReload) {
                authRetried = true
                afterReload = () => loadOlder(true)
                apiFile.reload()
            } else if (key !== focusKey) {
                // (dropped)
            } else if (result.status === 200) {
                authRetried = false
                held.reloaded = false
                held.lines = Gaggle.mergeThread(result.lines, held.lines)
                held.hasMore = result.hasMore
            } else if (result.status === 404 && !result.unsupported && !held.reloaded) {
                // The core does not know the message the page was asked before (merged away or deleted): not a failure to
                // try again with the same id, which would answer the same for ever. Start again from the newest lines the
                // list gives; the next page is asked before the oldest of those. (A second answer like it, with no page
                // between, is a failure: the footer offers Try again.)
                held.reloaded = true
                held.lines = focused ? Gaggle.storedLines(focused.lines) : []
                held.hasMore = null
            } else if (result.unsupported) {
                held.unsupported = true
                held.hasMore = false
            } else {
                held.failed = true
            }
            touchThreads()
        })
        olderRequest = handle
    }
    // A new send of a failed line's words, on the network it was sent on: a new request, so the failed line stays failed
    // and the new one is shown as it goes. It touches neither the field nor the draft.
    function retryLine(line) {
        const item = focused
        if (!ready || closing || !item || !line || line.status !== "failed" || (line.kind || "text") !== "text" || retryRequest)
            return
        if (!api) {
            sendError = "Couldn't send: " + Gaggle.errorText(null)
            return
        }
        card.thread.toNewest()
        const via = line.network && line.network.length ? line.network : network
        const text = line.text
        const mine = session
        // A retry that went unanswered (it timed out: the core may have taken it) is asked again under its request id, as
        // post() does, so the core never sends the words twice; one the core answered is over, and the next Ctrl+R is a
        // deliberate new send with a new id.
        const mark = "retry:" + item.key + ":" + (line.id > 0 ? line.id : Gaggle.words(text))
        let attempt = attempts[mark]
        if (!attempt || attempt.text !== text || attempt.network !== via)
            attempt = {id: Gaggle.newRequestId(), text: text, network: via}
        attempts[mark] = attempt
        retryWatch.restart()
        let handle = null
        handle = Gaggle.send(api, Gaggle.sendBody(item, via, text, attempt.id), result => {
            if (retryRequest === handle) {
                retryWatch.stop()
                retryRequest = null
            }
            if (result.status === 401 && !authRetried && !afterReload) {
                authRetried = true
                afterReload = () => retryLine(line)
                apiFile.reload()
                return
            }
            if (result.ok || (result.status >= 400 && result.status < 500))
                delete attempts[mark]
            const here = ready && !closing && mine === session
            if (result.ok) {
                authRetried = false
                if (here) {
                    showOwnLine(item.key, text, result.sentAtMs, result.id)
                    refresh()
                    afterSend.restart()
                } else {
                    const label = Gaggle.networkLabel(via)
                    sentToast.show("Sent again to " + Gaggle.replyName(item) + (label.length ? " · " + label : ""), "success")
                }
            } else if (here && focusKey === item.key) {
                sendError = "Couldn't send: " + Gaggle.errorText(result)
            } else {
                sentToast.show("Couldn't send to " + Gaggle.replyName(item), "danger")
            }
        })
        retryRequest = handle
    }

    // ---- Moving
    function setIndex(at) {
        if (at < 0 || at >= items.length || (at === index && focusKey === items[at].key))
            return
        cancelOlder()
        index = at
        focusKey = items[at].key
        absorb()
        card.setText(drafts[focusKey] || "")
        sendError = ""
        focusSoon()
    }
    function move(delta) {
        if (sending || !items.length)
            return
        setIndex(Math.max(0, Math.min(items.length - 1, index + delta)))
    }
    function cycleNetwork(delta) {
        const item = focused
        if (!item || item.networks.length < 2 || sending)
            return
        const next = Gaggle.cycleNetwork(item, network, delta)
        const picks = Object.assign({}, networkPicks)
        picks[item.key] = next
        networkPicks = picks
        sendError = ""
    }
    function edited(text) {
        sendError = ""
        if (!focusKey.length) {
            pendingText = text
            return
        }
        if (text.length)
            drafts[focusKey] = text
        else
            delete drafts[focusKey]
    }

    // ---- Sending
    function send() {
        const item = focused
        if (!ready || closing || sending || !item)
            return
        const text = card.text.trim()
        if (!text.length)
            return
        card.thread.toNewest()          // sending brings the view back to the newest line
        post(item, text, false)
    }
    // `owner` is the opening the send was made in (a retry after a 401 passes it on): a send of an opening
    // that is over is not this overlay's, so it touches none of its state and ends as a toast.
    function post(item, text, retried, owner) {
        const mine = owner === undefined ? session : owner
        const stale = mine !== session
        if (!api) {
            if (stale)
                sentToast.show("Couldn't send to " + Gaggle.replyName(item), "danger")
            else
                sendError = "Couldn't send: " + Gaggle.errorText(null)
            return
        }
        // A retry goes out on the network of the try it repeats, wherever the focus is by now.
        const via = retried && attempts[item.key] ? attempts[item.key].network : network
        let attempt = attempts[item.key]
        // A repeat of the same words on the same network keeps its request id: the core never sends
        // one request twice, so a send that did land but was not heard is not doubled.
        if (!attempt || attempt.text !== text || attempt.network !== via)
            attempt = {id: Gaggle.newRequestId(), text: text, network: via}
        attempts[item.key] = attempt
        if (!stale) {
            sending = true
            sendError = ""
            sendWatch.restart()
        }
        let handle = null
        handle = Gaggle.send(api, Gaggle.sendBody(item, via, text, attempt.id), result => {
            // The watch and the request belong to the newest send of this opening: the late answer of an
            // earlier one (from before a close) must not stop the clock of the one that is out now.
            if (sendRequest === handle) {
                sendWatch.stop()
                sendRequest = null
            }
            if (result.status === 401 && !retried && !afterReload) {
                afterReload = () => { if (mine === session) sending = false; post(item, text, true, mine) }
                apiFile.reload()
                return
            }
            // The overlay may have been closed (and opened again) while the request was out: then this
            // send is not its to show.
            const here = ready && !closing && mine === session
            if (mine === session)
                sending = false
            if (result.ok) {
                sent(item, via, text, here, result.sentAtMs, result.id)
                return
            }
            const reason = "Couldn't send: " + Gaggle.errorText(result)
            if (here && focusKey === item.key)
                sendError = reason
            else
                sentToast.show("Couldn't send to " + Gaggle.replyName(item), "danger")
        })
        if (!stale)
            sendRequest = handle
    }
    // The overlay stays: the field is emptied, the words show at once as the last bubble of that
    // conversation (focus stays on it), and the list is read now and again shortly, when the core has
    // stored the line and moved the conversation to the top. The bubble is the confirmation; the toast
    // is for a send that ends after the overlay was closed.
    function sent(item, via, text, here, sentAtMs, messageId) {
        // (a send of an earlier opening that ends now must not take away what is being written since)
        if ((drafts[item.key] || "").trim() === text)
            delete drafts[item.key]
        if (attempts[item.key] && attempts[item.key].text === text)
            delete attempts[item.key]
        if (!here) {
            const label = Gaggle.networkLabel(via)
            sentToast.show("Sent to " + Gaggle.replyName(item) + (label.length ? " · " + label : ""), "success")
            return
        }
        if (focusKey === item.key)
            card.setText("")
        showOwnLine(item.key, text, sentAtMs, messageId)
        refresh()
        afterSend.restart()
    }
    function showOwnLine(key, text, sentAtMs, messageId) {
        const at = Gaggle.indexOfKey(items, key)
        const line = Gaggle.ownLine(text, Date.now(), sentAtMs, messageId)
        if (at < 0 || !line)
            return
        // Put through the same match as a fetched list: a core that already holds the line (a retry of a
        // send it had stored) shows it once.
        const waiting = {}
        waiting[key] = (ownLines[key] || []).concat([line])
        const applied = Gaggle.applyOwnLines([items[at]], waiting, Date.now())
        const rest = Object.assign({}, ownLines)
        delete rest[key]
        ownLines = Object.assign(rest, applied.waiting)
        const next = items.slice()
        next[at] = applied.items[0]
        items = next
    }

    // ---- Geometry of the column
    // How many neighbours stay on each side of the focused card: two, or one on a screen so low that the thread's window
    // would fall under about four lines with two (the window is worked out below for the resting card, a one-line
    // field, so typing a longer draft never changes the neighbours).
    readonly property real windowRoom: Math.floor(stage.height * 0.72) - 4 * step - legendHeight
    readonly property int keep: windowRoom - card.restingChromeHeight < GooseMetrics.px(160) ? 1 : 2
    readonly property int above: Math.min(keep, index)
    readonly property int below: Math.max(0, Math.min(keep, items.length - 1 - index))
    readonly property real step: smallHeight + gap
    readonly property real legendHeight: Theme.s10
    // The focused card keeps one place whoever is focused, near the top third: the cards above it
    // grow upwards, the ones below downwards.
    readonly property real cardY: {
        const room = stage.height
        const lowest = above * step + Theme.s6
        const highest = room - cardHeight - below * step - legendHeight - Theme.s6
        return Math.round(Math.max(lowest, Math.min(room * 0.28, highest)))
    }
    readonly property real cardHeight: phase === "ready" || phase === "loading" ? card.height : stateCard.height
    // How high the thread's window may be: what 72% of the screen leaves once the neighbours, the keys and the card's
    // other parts (its header, field and paddings, worked out from those parts, never from the card's height) are taken,
    // from about three lines to 300 px. It is worked out for the most neighbours (keep on each side, whoever is focused),
    // so the card keeps its height going up and down the list, and with one neighbour on a low screen it gets the room
    // of the two that went (the overlay keeps the footprint it has with two). It follows the screen, not the scrolling,
    // so the card never grows while the thread is read or older lines load.
    readonly property real windowHeight: Math.max(GooseMetrics.px(110), Math.min(GooseMetrics.px(300),
        Math.max(windowRoom - card.chromeHeight, GooseMetrics.px(110)) + (2 - keep) * 2 * step))

    Timer {
        id: refreshTimer
        interval: root.pollInterval
        repeat: true
        running: root.ready && !root.closing
        onTriggered: root.refresh()
    }
    // A core that accepted the connection and never answers (stopped, deadlocked, busy with a
    // migration): the list falls to "Messenger isn't running", a send says why it did not go.
    Timer {
        id: fetchWatch
        interval: root.requestTimeout
        onTriggered: if (root.request) root.request.fail()
    }
    // A page of older lines the core does not answer: the footer says so and offers to try again.
    Timer {
        id: olderWatch
        interval: root.requestTimeout
        onTriggered: if (root.olderRequest) root.olderRequest.fail()
    }
    Timer {
        id: retryWatch
        interval: root.requestTimeout
        onTriggered: if (root.retryRequest) root.retryRequest.fail()
    }
    Timer {
        id: sendWatch
        interval: root.requestTimeout
        onTriggered: if (root.sendRequest) root.sendRequest.fail()
    }
    // The second look at the list after a send, for a core that had not stored the line yet.
    Timer {
        id: escapeHold
        interval: 1500
        onTriggered: root.escapeReleased()
    }
    Timer {
        id: afterSend
        interval: 1500
        onTriggered: root.refresh()
    }
    Timer {
        id: refetchSoon
        interval: 250
        onTriggered: root.refresh()
    }
    Timer {
        id: apiWait
        interval: 1500
        onTriggered: {
            if (!root.apiChecked) {
                root.apiChecked = true
                root.refresh()
            }
        }
    }
    Timer {
        id: clock
        interval: 30000
        repeat: true
        running: root.ready
        onTriggered: root.nowMs = Date.now()
    }

    FileView {
        id: apiFile
        path: root.apiPath
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            root.api = Gaggle.parseApi(text())
            root.apiSettled()
        }
        onLoadFailed: {
            root.api = null
            root.apiSettled()
        }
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

    GlobalShortcut {
        appid: "goose-notify"
        name: "quick-reply"
        description: "Quick reply"
        onPressed: root.shortcut()
    }
    // Not a mode: popup-dismiss.lua sends it for a click on another monitor while quick reply is up.
    GlobalShortcut {
        appid: "goose-notify"
        name: "dismiss"
        description: "Close quick reply"
        onPressed: { root.dismissShortcut(); root.clickedAway(); }
    }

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
            Accessible.name: "Quick reply"
            Keys.onPressed: event => {
                if (event.key === Qt.Key_Escape) {
                    if (!event.isAutoRepeat)
                        root.escapePressed()
                    event.accepted = true
                } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
                    root.move(event.key === Qt.Key_Up ? -1 : 1)
                    event.accepted = true
                } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                    root.cycleNetwork(event.key === Qt.Key_Tab ? 1 : -1)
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
            // A click anywhere outside the cards closes it (on another monitor: popup-dismiss.lua).
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.AllButtons
                onClicked: root.close()
            }

            // The column and its shadow enter together: fade, 6px rise, 0.98 -> 1.
            Item {
                id: column
                anchors.horizontalCenter: parent.horizontalCenter
                width: card.width
                height: parent.height
                opacity: root.veil
                // Composed first while it fades in (see QuickReplySmall: a photo's corner mask is a
                // child, and a child fades on its own).
                layer.enabled: root.veil > 0 && root.veil < 1
                scale: 0.98 + 0.02 * root.lift
                transformOrigin: Item.Top
                transform: Translate { y: Math.round((1 - root.lift) * Theme.space(1.5)) }

                // Two smaller cards above (the nearer at 72%, the other at 42%) ...
                Repeater {
                    model: root.above
                    QuickReplySmall {
                        id: upper
                        required property int index
                        // index 0 is the nearest card above the focused one
                        readonly property int at: root.index - 1 - index
                        x: Math.round((column.width - width) / 2)
                        y: root.cardY - (index + 1) * root.step
                        item: root.items[at] ?? null
                        photo: item ? Gaggle.photoUrl(root.api, item.avatarThumb) : ""
                        nowMs: root.nowMs
                        fade: index === 0 ? 0.72 : 0.42
                        hidden: root.presenting
                        onClicked: { root.setIndex(at); }
                    }
                }

                // ... the focused one ...
                QuickReplyCard {
                    id: card
                    visible: root.phase === "ready" || root.phase === "loading"
                    x: Math.round((column.width - width) / 2)
                    y: root.cardY
                    item: root.focused
                    photo: root.focused ? Gaggle.photoUrl(root.api, root.focused.avatarThumb) : ""
                    nowMs: root.nowMs
                    positionText: root.positionText
                    network: root.network
                    hidden: root.presenting
                    errorText: root.sendError
                    sending: root.sending
                    lines: root.threadLines
                    windowHeight: root.windowHeight
                    paging: root.paging
                    hasMore: root.moreOlder
                    loadingOlder: root.loadingOlder
                    olderFailed: root.olderFailed
                    onOlderRequested: root.loadOlder(false)
                    onOlderRetryRequested: root.loadOlder(true)
                    onRetryRequested: line => root.retryLine(line)
                    onTextEdited: text => root.edited(text)
                    onSendRequested: root.send()
                    onMoveRequested: delta => root.move(delta)
                    onNetworkRequested: delta => root.cycleNetwork(delta)
                    onEscapePressed: root.escapePressed()
                    onEscapeReleased: root.escapeReleased()
                }

                // ... or what to say when there is none.
                Item {
                    id: stateCard
                    visible: !card.visible
                    x: Math.round((column.width - width) / 2)
                    y: root.cardY
                    width: card.width
                    height: stateBody.implicitHeight + 2 * Theme.s2
                    Accessible.role: Accessible.Grouping
                    Accessible.name: stateBody.title

                    GooseShadow {
                        anchors.fill: stateFill
                        radius: stateFill.radius
                        level: 2
                    }
                    Rectangle {
                        id: stateFill
                        anchors.fill: parent
                        radius: Theme.radiusXl
                        color: Theme.overlay
                    }
                    Rectangle {
                        anchors.fill: stateFill
                        radius: stateFill.radius
                        color: Theme.clear
                        border.width: Theme.hairline
                        border.color: Theme.line
                    }
                    MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons }
                    GooseEmptyState {
                        id: stateBody
                        anchors.fill: parent
                        iconName: root.phase === "down" ? "plug" : root.phase === "failed" ? "circle-alert" : "message-circle"
                        tone: root.phase === "failed" ? "danger" : "neutral"
                        title: root.phase === "down" ? "Gaggle isn't running"
                             : root.phase === "failed" ? "Couldn't load conversations"
                             : "Nothing in the last 3 hours"
                        body: root.phase === "down" ? "Open Gaggle to reply from here."
                            : root.phase === "failed" ? root.failure
                            : ""
                    }
                }

                // ... and two below.
                Repeater {
                    model: root.below
                    QuickReplySmall {
                        id: lower
                        required property int index
                        readonly property int at: root.index + 1 + index
                        x: Math.round((column.width - width) / 2)
                        y: root.cardY + root.cardHeight + root.gap + index * root.step
                        item: root.items[at] ?? null
                        photo: item ? Gaggle.photoUrl(root.api, item.avatarThumb) : ""
                        nowMs: root.nowMs
                        fade: index === 0 ? 0.72 : 0.42
                        hidden: root.presenting
                        onClicked: { root.setIndex(at); }
                    }
                }

                // The keys.
                Row {
                    id: legend
                    objectName: "quickReplyLegend"
                    x: Math.round((column.width - width) / 2)
                    y: root.cardY + root.cardHeight + root.below * root.step + Theme.s4
                    // Six hints (every one on) are as wide as the card with the usual gap: they come a little closer.
                    spacing: root.phase === "ready" && root.items.length > 1 && card.thread.scrollable && card.thread.retryable ? Theme.s3 : Theme.s4
                    GooseKeyHint {
                        visible: root.phase === "ready" && root.items.length > 1
                        keys: "Up+Down"
                        label: "Choose"
                    }
                    GooseKeyHint {
                        visible: root.phase === "ready" && card.thread.scrollable
                        keys: "PgUp+PgDn"
                        label: "Scroll"
                    }
                    GooseKeyHint {
                        visible: root.phase === "ready" || root.phase === "loading"
                        keys: "Tab"
                        label: "Network"
                        opacity: root.focused && root.focused.networks.length > 1 ? 1 : Theme.disabledOpacity
                    }
                    GooseKeyHint {
                        visible: root.phase === "ready" || root.phase === "loading"
                        keys: "Enter"
                        label: "Send"
                    }
                    GooseKeyHint {
                        visible: root.phase === "ready" && card.thread.retryable
                        keys: "Ctrl+R"
                        label: "Retry"
                    }
                    GooseKeyHint {
                        keys: "Esc"
                        label: "Close"
                    }
                }
            }
        }
    }

    // The quiet confirmation: a toast at the top centre of the same monitor. It takes no keys and
    // no pointer, so it never covers or steals anything.
    PanelWindow {
        id: sentWindow
        visible: sentToast.wanted || sentToast.opacity > 0
        screen: root.targetScreen
        anchors { top: true }
        implicitWidth: GooseMetrics.px(520)
        implicitHeight: sentToast.height + 2 * Theme.s5
        color: Theme.clear
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "goose-quick-reply-sent"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        mask: Region {}

        Item {
            id: toastHost
            anchors.fill: parent

            GooseToast {
                id: sentToast
                duration: 1600
            }
        }
    }
}
