pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import "style"
import "GaggleClient.js" as Gaggle

// The thread of a quick reply card (design D, Window): the conversation's lines in a window whose height is the
// lines' own, up to `windowHeight` (QuickReply.qml works that out from the screen, so the card never grows while
// you scroll or while older lines load). It opens on the newest line; the wheel, PageUp/PageDown (the reply field
// sends them here, it keeps the keyboard) and the scrollbar go back through what is loaded; the newest line stays
// where it is when a new one arrives while you read further up, and a pill brings you back.
//
// A ListView laid out BottomToTop over a ListModel: row 0 is the newest line, an older page is appended at the end
// and does not move what is on the screen. The model is never reassigned: every look at the list (a poll every
// four seconds, a send, a notification) is a diff by line key (set/insert/remove/move), so a row survives
// its own status changing and the scroll position holds. (A look at a different conversation starts afresh.)
//
// The window is the card's own measure: `visible` is the host's call (no lines, presenting), the lines handed in are
// empty while presenting, so no word, time, status or day of a hidden conversation is held here.
Item {
    id: thread
    objectName: "quickReplyBubbles"

    // ---- In
    property var lines: []                  // the thread's lines, oldest first (GaggleClient normalised lines)
    property string conversationKey: ""     // another key starts the thread afresh, at its newest line
    property bool group: false
    property bool hidden: false
    property real nowMs: Date.now()
    property real windowHeight: 100000      // the most the thread is high (NotificationReply leaves it unbounded)
    property bool paging: false             // the core can give older lines (the footer and the loading are on)
    property bool hasMore: false            // older lines may exist
    property bool loadingOlder: false
    property bool olderFailed: false

    // The host loads a page of older lines on this; the footer's Try again asks again; Retry on a failed line; a click
    // on the jump pill (the card gives the keyboard back to the reply field).
    signal olderRequested()
    signal olderRetryRequested()
    signal retryRequested(var line)
    signal jumped()

    // ---- Out
    readonly property int count: rowCount
    readonly property bool scrollable: list.contentHeight > list.height + 1
    // How far the view is from the newest line, in px (0: the newest line is at the bottom edge).
    readonly property real away: list.originY + list.contentHeight - (list.contentY + list.height)
    readonly property bool atNewest: away <= 2
    readonly property bool jumpShown: !hidden && rowCount > 0 && away > jumpAt
    readonly property var failedLine: Gaggle.newestFailed(hidden ? [] : lines)
    readonly property bool retryable: failedLine !== null
    property int built: 0                   // delegates made so far (checks that a poll does not rebuild a row)
    property int newCount: 0                // lines that came in while the view was away from the newest
    readonly property real jumpAt: GooseMetrics.px(80)

    property int rowCount: 0
    property var have: []                   // the keys of the model's rows, newest first
    property var shadow: []                 // what each row holds, to set only what changed
    property string syncedKey: "\u0000"
    property bool pinned: true              // follows the newest line when content is added or resized
    property bool startFits: true           // every line fits the window: no "Start of conversation"
    property int topIndex: -1               // the row at the top edge of the window
    property string topDay: ""              // the day of the line at the top edge
    readonly property bool startShown: paging && !hasMore && !loadingOlder && !olderFailed && rowCount > 0 && !startFits
    readonly property var roles: ["rid", "lineId", "fromMe", "sender", "text", "atMs", "kind", "network", "status", "error",
                                  "playedAtMs", "runFirst", "runLast", "dayStart", "oldest"]

    implicitHeight: Math.min(list.contentHeight, windowHeight)

    // ---- The diff
    function sync() {
        // Lines are made at the width they will have: a list not laid out yet (no width) would make every bubble a
        // column of single letters and resize it later, which a BottomToTop list does not place again.
        if (list.width <= 0)
            return
        const key = conversationKey
        const next = hidden ? [] : Gaggle.threadRows(lines)
        next.reverse()
        const fresh = key !== syncedKey
        if (fresh) {
            rows.clear()
            have = []
            shadow = []
            syncedKey = key
            pinned = true
            newCount = 0
        }
        const wasPinned = pinned
        const newestBefore = have.length ? have[0] : ""
        const wanted = {}
        for (let i = 0; i < next.length; ++i)
            wanted[next[i].rid] = true
        for (let i = have.length - 1; i >= 0; --i) {
            if (!wanted[have[i]]) {
                rows.remove(i)
                have.splice(i, 1)
                shadow.splice(i, 1)
            }
        }
        for (let i = 0; i < next.length; ++i) {
            const row = next[i]
            if (have[i] === row.rid) {
                update(i, row)
                continue
            }
            const from = have.indexOf(row.rid, i + 1)
            if (from >= 0) {
                rows.move(from, i, 1)
                have.splice(i, 0, have.splice(from, 1)[0])
                shadow.splice(i, 0, shadow.splice(from, 1)[0])
                update(i, row)
            } else {
                rows.insert(i, row)
                have.splice(i, 0, row.rid)
                shadow.splice(i, 0, Object.assign({}, row))
            }
        }
        rowCount = have.length
        if (!fresh && !wasPinned && newestBefore.length) {
            const at = have.indexOf(newestBefore)
            if (at > 0)
                newCount += at
        }
        list.forceLayout()
        if (wasPinned)
            toNewest()
        refreshStart()
        noteTop()
        checkLoad.restart()
    }
    function update(i, row) {
        const old = shadow[i]
        for (let r = 0; r < roles.length; ++r) {
            const role = roles[r]
            if (old[role] !== row[role]) {
                rows.setProperty(i, role, row[role])
                old[role] = row[role]
            }
        }
    }
    function scheduleSync() { Qt.callLater(sync) }
    onLinesChanged: scheduleSync()
    onHiddenChanged: scheduleSync()
    onConversationKeyChanged: scheduleSync()
    Component.onCompleted: scheduleSync()

    // ---- Scrolling
    // The view is pinned to the newest line while it is (nearly) there; coming back to it by hand clears the count.
    function settlePin() {
        pinned = away <= 4
        if (pinned)
            newCount = 0
    }
    function toNewest() {
        list.positionViewAtBeginning()
        pinned = true
        newCount = 0
    }
    // The pill and Ctrl+End: true when the view was away and went back.
    function jumpToNewest() {
        if (atNewest && newCount === 0)
            return false
        toNewest()
        return true
    }
    // PageUp (dir 1) and PageDown (dir -1): one window less one line; true when the thread is long enough to scroll.
    function scrollPage(dir) {
        if (!scrollable)
            return false
        const step = Math.max(list.height / 2, list.height - Math.ceil(Theme.fontBody * 1.45))
        const low = list.originY
        const high = list.originY + list.contentHeight - list.height
        list.contentY = Math.max(low, Math.min(high, list.contentY - dir * step))
        settlePin()
        return true
    }
    // The day of the line at the top edge, for the sticky pill. None while the footer is at the top edge, and none while
    // that line's own day pill is in the window (at least half of it): it says the day itself. The next day's pill, as it
    // comes up under the sticky one, pushes it out of the way (`stickyPush`), so the two never sit on each other.
    function noteTop() {
        const at = list.indexAt(list.width / 2, list.contentY + 2)
        let day = ""
        let push = 0
        if (at >= 0 && at < shadow.length) {
            const line = list.itemAtIndex(at)
            const ownPill = !!line && line.dayStart && line.y + line.dayPillTop >= list.contentY - line.dayPillHeight / 2
            if (!ownPill)
                day = Gaggle.dayLabel(shadow[at].atMs, nowMs)
            for (let j = at - 1; day.length > 0 && j >= 0; --j) {
                const next = list.itemAtIndex(j)
                if (!next || next.y > list.contentY + stickyZone)
                    break
                if (next.dayStart) {
                    push = Math.max(0, stickyZone - (next.y + next.dayPillTop - list.contentY))
                    break
                }
            }
        }
        topIndex = at
        topDay = day
        stickyPush = push
    }
    // How far down from the top edge the sticky pill and its solid backing reach, and how far the next day's pill has
    // pushed it up.
    readonly property real stickyZone: Theme.s1 + stickyDay.height + Theme.s1
    property real stickyPush: 0
    onNowMsChanged: noteTop()
    function refreshStart() {
        const footer = list.footerItem ? list.footerItem.height : 0
        startFits = list.contentHeight - footer <= list.height
    }
    readonly property real footerHeight: GooseMetrics.px(28)

    // ---- Older pages: when the oldest line is within about a window of the top edge
    Timer {
        id: checkLoad
        interval: 60
        onTriggered: thread.maybeLoad()
    }
    function maybeLoad() {
        if (hidden || !paging || !hasMore || loadingOlder || olderFailed || rowCount === 0 || !scrollable)
            return
        if (list.contentY - list.originY <= list.height * 0.75)
            olderRequested()
    }

    // The checks' view of the thread: counts and flags, never a word of it.
    function snapshot() {
        const ticks = {pending: 0, sent: 0, delivered: 0, read: 0, played: 0, failed: 0}
        let days = 0
        for (let i = 0; i < shadow.length; ++i) {
            const row = shadow[i]
            if (row.fromMe && row.kind !== "system" && ticks[row.status] !== undefined)
                ticks[row.status] += 1
            if (row.dayStart)
                days += 1
        }
        return {rows: rowCount, atNewest: atNewest, scrollY: Math.round(away), viewport: Math.round(list.height),
                content: Math.round(list.contentHeight), ticks: ticks, days: days, jump: jumpPill.visible,
                built: built, newCount: newCount, retryable: retryable, scrollable: scrollable, topDay: topDay.length > 0}
    }

    ListModel { id: rows }

    ListView {
        id: list
        anchors.fill: parent
        clip: true
        model: rows
        verticalLayoutDirection: ListView.BottomToTop
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        // The keyboard stays in the reply field: the list never takes it.
        focus: false
        activeFocusOnTab: false
        keyNavigationEnabled: false
        // Every line is made, so the window's height is the lines' own (a ListView otherwise guesses it from the ones in view).
        cacheBuffer: 100000
        ScrollBar.vertical: GooseScrollBar {}

        // Only a person's scrolling (the wheel or a drag is "moving", the scrollbar is pressed) says whether the view is
        // pinned to the newest line; the layout moving the content as lines come and sizes settle never does.
        onContentYChanged: {
            if (list.moving || list.dragging || list.ScrollBar.vertical.pressed)
                thread.settlePin()
            thread.noteTop()
            checkLoad.start()
        }
        onMovingChanged: {
            if (!list.moving)
                thread.settlePin()
        }
        onContentHeightChanged: {
            if (thread.pinned && thread.away > 0.5)
                thread.toNewest()
            thread.refreshStart()
            thread.noteTop()
            checkLoad.start()
        }
        onWidthChanged: if (width > 0) thread.scheduleSync()
        onHeightChanged: {
            if (thread.pinned && thread.away > 0.5)
                thread.toNewest()
            thread.refreshStart()
            thread.noteTop()
        }

        delegate: QuickReplyLine {
            id: line
            width: list.width
            group: thread.group
            nowMs: thread.nowMs
            onRetryRequested: thread.retryRequested(thread.failedFor(line.rid))
            Component.onCompleted: thread.built += 1
        }

        // At the top edge (the end of a BottomToTop list): the state of the older lines.
        footer: Item {
            id: foot
            objectName: "quickReplyFooter"
            readonly property string mode: thread.loadingOlder ? "loading" : thread.olderFailed ? "failed" : thread.startShown ? "start" : ""
            width: list.width
            // One height for as long as the thread pages (and is longer than its window), whatever the footer says: a footer
            // that changes size while the view is at the top edge, as a page lands, moves the lines.
            height: thread.paging && !thread.startFits ? thread.footerHeight : 0
            visible: height > 0

            Row {
                anchors.centerIn: parent
                spacing: Theme.space(1.5)
                GooseSpinner {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: foot.mode === "loading"
                    size: Theme.iconXs
                    color: Theme.textMuted
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: foot.mode === "loading" ? "Loading earlier messages…"
                        : foot.mode === "failed" ? "Couldn't load earlier messages ·" : foot.mode === "start" ? "Start of conversation" : ""
                    textFormat: Text.PlainText
                    color: foot.mode === "start" ? Theme.textSubtle : Theme.textMuted
                    font.family: Theme.font
                    font.pixelSize: Theme.fontCaption
                }
                Text {
                    objectName: "quickReplyTryAgain"
                    anchors.verticalCenter: parent.verticalCenter
                    visible: foot.mode === "failed"
                    text: "Try again"
                    textFormat: Text.PlainText
                    color: Theme.accentText
                    font.family: Theme.font
                    font.pixelSize: Theme.fontCaption
                    font.weight: Theme.weightMedium
                    Accessible.role: Accessible.Button
                    Accessible.name: "Try loading earlier messages again"
                    Accessible.onPressAction: thread.olderRetryRequested()
                    HoverHandler { cursorShape: Qt.PointingHandCursor }
                    TapHandler { onTapped: thread.olderRetryRequested() }
                }
            }
        }
    }

    function failedFor(rid) {
        const at = have.indexOf(rid)
        if (at < 0)
            return null
        const row = shadow[at]
        // The line as the card holds it, so the host sends the same words on the same network.
        return {id: row.lineId, text: row.text, network: row.network, kind: row.kind, status: row.status, atMs: row.atMs}
    }

    // The edge of the lines that go on above and below the window: 16 px, only while the lines are clipped there. Under the
    // sticky day pill the top edge is solid down to just below the pill and fades over 12 px, so no bubble's words show
    // through or beside it.
    Rectangle {
        id: topFade
        objectName: "quickReplyFadeTop"
        visible: !thread.hidden && (list.contentY - list.originY > 1 || stickyDay.visible)
        anchors.top: parent.top
        width: parent.width
        readonly property real solid: stickyDay.visible ? Math.max(0, stickyDay.y + stickyDay.height + Theme.s1) : 0
        height: solid + (stickyDay.visible ? Theme.space(3) : Theme.s4)
        gradient: Gradient {
            GradientStop { position: 0; color: Theme.overlay }
            GradientStop { position: topFade.height > 0 ? topFade.solid / topFade.height : 0; color: Theme.overlay }
            GradientStop { position: 1; color: Theme.alpha(Theme.overlay, 0) }
        }
    }
    Rectangle {
        objectName: "quickReplyFadeBottom"
        visible: !thread.hidden && thread.away > 1
        anchors.bottom: parent.bottom
        width: parent.width
        height: Theme.s4
        gradient: Gradient {
            GradientStop { position: 0; color: Theme.alpha(Theme.overlay, 0) }
            GradientStop { position: 1; color: Theme.overlay }
        }
    }

    // The day of the line at the top edge: noteTop() leaves it empty while that line's own day pill (or the footer) is in
    // the window, so the opening view, pinned at the newest end, says "Today" once today's own pill has scrolled off.
    Rectangle {
        id: stickyDay
        objectName: "quickReplyStickyDay"
        visible: !thread.hidden && thread.topDay.length > 0 && thread.stickyPush < thread.stickyZone - Theme.s1
        z: 1
        anchors.top: parent.top
        anchors.topMargin: Theme.s1 - thread.stickyPush
        anchors.horizontalCenter: parent.horizontalCenter
        width: stickyText.implicitWidth + 2 * Theme.space(2.5)
        height: stickyText.implicitHeight + 2 * Theme.space(0.75)
        radius: Theme.radiusPill
        color: Theme.control
        Text {
            id: stickyText
            anchors.centerIn: parent
            text: thread.topDay
            textFormat: Text.PlainText
            color: Theme.textMuted
            font.family: Theme.font
            font.pixelSize: Theme.fontCaption
            font.weight: Theme.weightMedium
        }
    }

    // Back to the newest line: a pill centred on the bottom edge of the window, half over its faded last 14 px and half in
    // the gap above the field, so it never lands on a line's words or on a day pill. (Only the list clips; the thread
    // does not, so the pill is whole.)
    Rectangle {
        id: jumpPill
        objectName: "quickReplyJump"
        visible: thread.jumpShown
        z: 2
        anchors.verticalCenter: parent.bottom
        anchors.horizontalCenter: parent.horizontalCenter
        width: jumpRow.implicitWidth + 2 * Theme.s3
        height: GooseMetrics.px(28)
        radius: Theme.radiusPill
        color: jumpHover.hovered ? Theme.controlHover : Theme.control
        border.width: Theme.hairline
        border.color: Theme.lineStrong
        Accessible.role: Accessible.Button
        Accessible.name: thread.newCount > 0 ? thread.newCount + " new messages, jump to the newest" : "Jump to the newest message"
        Accessible.onPressAction: { thread.toNewest(); thread.jumped() }

        Row {
            id: jumpRow
            anchors.centerIn: parent
            spacing: Theme.space(1.5)
            QuickReplyGlyph {
                anchors.verticalCenter: parent.verticalCenter
                name: "arrow-down"
                size: Theme.iconSm
                color: Theme.text
            }
            Text {
                objectName: "quickReplyJumpLabel"
                anchors.verticalCenter: parent.verticalCenter
                text: thread.newCount > 0 ? thread.newCount + " new" : "Newest"
                textFormat: Text.PlainText
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontCaption
                font.weight: Theme.weightMedium
                font.features: { "tnum": 1 }
            }
        }
        HoverHandler {
            id: jumpHover
            cursorShape: Qt.PointingHandCursor
        }
        TapHandler {
            onTapped: { thread.toNewest(); thread.jumped() }
        }
    }
}
