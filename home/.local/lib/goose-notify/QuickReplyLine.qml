import QtQuick
import "style"
import "GaggleClient.js" as Gaggle

// One line of a quick reply thread (design A, Ticks): the day pill when it opens a day, then the bubble. Mine sit
// right, theirs left; consecutive lines of one side within five minutes are one run (2 px apart, 8 px between runs,
// the last bubble of a run has the small tail corner on its sender's side, in a group the sender's name stands on the
// first line of someone else's run). Inside every bubble, at the bottom, is its meta row, the Messenger app's own: the
// time (24 h, local) and, for my lines only, the status (GaggleClient.statusView): the clock, a check, two checks,
// two checks in the accent, "· Played 09:41", or "Failed" with a Retry when it is words. A line with no time (a
// notification's) has no meta row; one with a time but no status (an old core, or someone else's) has the time alone.
//
// The row knows nothing of the list it sits in: QuickReplyThread.qml hands in its fields (the roles of its model)
// and its place among its neighbours. Voice notes are not played here: a voice note of theirs that is not played yet
// has the app's accent dot before its words. Tokens only. Nothing here logs; the core's error text for a failed line
// is only in the bubble's accessible name.
//
// A BottomToTop list does not place a line again when it grows after it was made, so every size here is final when
// the line is made: the widths of the words come from font metrics (a Text hands in its width only once it is laid
// out), the meta row has one height whatever the status, and a status changing never changes the bubble's shape.
Item {
    id: row
    objectName: "quickReplyLine"

    // The line's fields are the roles of the thread's model (a ListView hands them to required properties by name).
    required property string rid
    required property bool fromMe
    required property string sender
    required property string text
    required property real atMs
    required property string kind
    required property string status
    required property string error
    required property real playedAtMs
    required property bool runFirst
    required property bool runLast
    required property bool dayStart
    required property bool oldest
    property bool group: false
    property real nowMs: Date.now()

    signal retryRequested()

    // What the flow checks read from a bubble (the card used to hand each one a `modelData`).
    readonly property var modelData: ({fromMe: row.fromMe, text: row.text})
    readonly property bool own: fromMe

    readonly property bool timed: atMs > 0
    readonly property bool named: !own && group && sender.length > 0 && runFirst
    readonly property bool unplayed: kind === "voice" && !own && playedAtMs <= 0
    readonly property var view: Gaggle.statusView({fromMe: own, kind: kind, status: status, playedAtMs: playedAtMs, atMs: atMs}, nowMs)
    readonly property real room: width * 0.82
    readonly property real inner: Theme.s3
    // A long message is shown whole up to a dozen lines; the lines of a notification keep today's four.
    readonly property int lineLimit: timed ? 12 : 4
    readonly property real gapAbove: dayStart || oldest ? 0 : (timed ? (runFirst ? Theme.s2 : Theme.space(0.5)) : Theme.space(1.5))
    // The app sets its lines at 1.45; a fixed height keeps a line of emoji (the colour font is taller) as high as plain
    // ones, so runs are evenly spaced. (The lines of a notification keep the font's own.)
    readonly property real bodyLine: timed ? Math.ceil(Theme.fontBody * 1.45) : Math.ceil(bodyMetrics.height)
    readonly property real dotSize: GooseMetrics.px(8)
    readonly property real dotRoom: unplayed ? dotSize + Theme.space(1.5) : 0
    readonly property real metaHeight: GooseMetrics.px(16)
    // How much of the line's top its day pill takes (0 without one), and where the pill itself is within that.
    readonly property real dayHeight: dayBox.height
    readonly property real dayPillTop: dayPill.y
    readonly property real dayPillHeight: dayPill.height

    // ---- Widths, from the font (see above)
    readonly property real textWidth: {
        let widest = 0
        const parts = text.split("\n")
        for (let i = 0; i < parts.length; ++i)
            widest = Math.max(widest, bodyMetrics.advanceWidth(parts[i]))
        return Math.ceil(widest) + 2
    }
    readonly property real whoWidth: named ? Math.ceil(whoMetrics.advanceWidth(sender)) + 2 : 0
    readonly property real timeWidth: timed ? Math.ceil(microMetrics.advanceWidth(Gaggle.clockTime(atMs))) + 1 : 0
    readonly property real statusTextWidth: view.text.length > 0 ? Math.ceil(microMediumMetrics.advanceWidth(view.text)) + 1 : 0
    readonly property real retryWidth: view.retry ? GooseMetrics.px(12) + Theme.space(0.75) + Math.ceil(microSemiMetrics.advanceWidth("Retry")) + 1
                                                    + 2 * Theme.space(1.5) + 2 * Theme.hairline : 0
    // The pieces of the status, left to right, and the width they take.
    readonly property real statusWidth: {
        const parts = [view.glyph.length > 0 ? GooseMetrics.px(view.size) : 0, statusTextWidth, retryWidth].filter(w => w > 0)
        return parts.reduce((sum, w) => sum + w, 0) + Math.max(0, parts.length - 1) * Theme.s1
    }
    readonly property real metaWidth: timed ? timeWidth + (statusWidth > 0 ? Theme.space(1.5) + statusWidth : 0) : 0
    // The widest the meta row gets for this line: its own state, and for a voice note of mine the "· Played Wed 09:41" it
    // ends in, so a line that is read and then played keeps its shape.
    readonly property real metaReserve: timed ? Math.max(metaWidth, own && kind === "voice"
        ? timeWidth + Theme.space(1.5) + Math.ceil(microMediumMetrics.advanceWidth("· Played Wed 09:41")) + 1 : 0) : 0

    function toneColor(tone) {
        return tone === "accent" ? Theme.accentText : tone === "danger" ? Theme.danger : Theme.textSubtle
    }

    height: bubble.y + bubble.height

    FontMetrics {
        id: bodyMetrics
        font.family: Theme.font
        font.pixelSize: Theme.fontBody
    }
    FontMetrics {
        id: whoMetrics
        font.family: Theme.font
        font.pixelSize: Theme.fontCaption
        font.weight: Theme.weightSemibold
    }
    FontMetrics {
        id: dayMetrics
        font.family: Theme.font
        font.pixelSize: Theme.fontCaption
        font.weight: Theme.weightMedium
    }
    FontMetrics {
        id: microMetrics
        font.family: Theme.font
        font.pixelSize: Theme.fontMicro
        font.features: { "tnum": 1 }
    }
    FontMetrics {
        id: microMediumMetrics
        font.family: Theme.font
        font.pixelSize: Theme.fontMicro
        font.weight: Theme.weightMedium
        font.features: { "tnum": 1 }
    }
    FontMetrics {
        id: microSemiMetrics
        font.family: Theme.font
        font.pixelSize: Theme.fontMicro
        font.weight: Theme.weightSemibold
    }

    // ---- The day pill (the app's .g-day): 12 above, 4 below.
    Item {
        id: dayBox
        visible: row.dayStart
        width: row.width
        height: row.dayStart ? Theme.s3 + dayPill.height + Theme.s1 : 0

        Rectangle {
            id: dayPill
            objectName: "quickReplyDay"
            readonly property string label: Gaggle.dayLabel(row.atMs, row.nowMs)
            y: Theme.s3
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.ceil(dayMetrics.advanceWidth(label)) + 2 + 2 * Theme.space(2.5)
            height: Math.ceil(dayMetrics.height) + 2 * Theme.space(0.75)
            radius: Theme.radiusPill
            color: Theme.control
            Text {
                anchors.centerIn: parent
                text: dayPill.label
                textFormat: Text.PlainText
                color: Theme.textMuted
                font.family: Theme.font
                font.pixelSize: Theme.fontCaption
                font.weight: Theme.weightMedium
            }
        }
    }

    // ---- The bubble
    Rectangle {
        id: bubble
        objectName: "quickReplyBubble"
        y: dayBox.height + row.gapAbove
        x: row.own ? row.width - width : 0
        width: Math.min(row.room, Math.max(row.textWidth + row.dotRoom, row.whoWidth, row.metaReserve) + 2 * row.inner)
        height: content.implicitHeight + 2 * Theme.s2
        radius: Theme.radiusLg
        // The last bubble of a run has the small corner on its sender's side.
        bottomLeftRadius: !row.own && row.runLast && row.timed ? Theme.radiusXs : Theme.radiusLg
        bottomRightRadius: row.own && row.runLast && row.timed ? Theme.radiusXs : Theme.radiusLg
        color: row.own ? Theme.controlPressed : Theme.raised
        Accessible.role: Accessible.StaticText
        Accessible.name: (row.own ? "You: " : row.named ? row.sender + ": " : "") + row.text
                         + (row.timed ? ", " + Gaggle.clockTime(row.atMs) : "")
                         + (row.view.word.length ? ", " + row.view.word : "")
                         + (row.unplayed ? ", not played yet" : "")
                         + (row.status === "failed" && row.error.length ? ", " + row.error : "")

        Column {
            id: content
            x: row.inner
            y: Theme.s2
            width: bubble.width - 2 * row.inner
            spacing: Theme.space(0.5)

            Text {
                width: parent.width
                height: Math.ceil(whoMetrics.height)
                visible: row.named
                text: row.sender
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                color: Theme.accentText
                font.family: Theme.font
                font.pixelSize: Theme.fontCaption
                font.weight: Theme.weightSemibold
            }
            Item {
                width: parent.width
                height: body.implicitHeight

                // A voice note of theirs not played yet: the app's accent dot before its words.
                Rectangle {
                    visible: row.unplayed
                    y: Math.max(0, Math.floor((row.bodyLine - row.dotSize) / 2))
                    width: row.dotSize
                    height: row.dotSize
                    radius: width / 2
                    color: Theme.accent
                }
                Text {
                    id: body
                    x: row.dotRoom
                    width: parent.width - row.dotRoom
                    text: row.text
                    textFormat: Text.PlainText
                    wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                    maximumLineCount: row.lineLimit
                    elide: Text.ElideRight
                    lineHeightMode: row.timed ? Text.FixedHeight : Text.ProportionalHeight
                    lineHeight: row.timed ? row.bodyLine : 1
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontBody
                }
            }
            // The meta row, right-aligned in my bubbles and left-aligned in theirs; one height whatever the status.
            Item {
                id: metaBox
                width: parent.width
                visible: row.timed
                height: row.timed ? row.metaHeight : 0

                Row {
                    id: meta
                    objectName: "quickReplyMeta"
                    x: row.own ? metaBox.width - width : 0
                    height: parent.height
                    spacing: Theme.space(1.5)

                    Text {
                        objectName: "quickReplyTime"
                        anchors.verticalCenter: parent.verticalCenter
                        width: row.timeWidth
                        text: Gaggle.clockTime(row.atMs)
                        textFormat: Text.PlainText
                        color: Theme.textSubtle
                        font.family: Theme.font
                        font.pixelSize: Theme.fontMicro
                        font.features: { "tnum": 1 }
                    }
                    Row {
                        objectName: "quickReplyStatus"
                        anchors.verticalCenter: parent.verticalCenter
                        visible: row.statusWidth > 0
                        spacing: Theme.s1

                        QuickReplyGlyph {
                            anchors.verticalCenter: parent.verticalCenter
                            visible: row.view.glyph.length > 0
                            name: row.view.glyph
                            size: GooseMetrics.px(row.view.size)
                            color: row.toneColor(row.view.tone)
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            visible: row.view.text.length > 0
                            width: row.statusTextWidth
                            text: row.view.text
                            textFormat: Text.PlainText
                            color: row.toneColor(row.view.tone)
                            font.family: Theme.font
                            font.pixelSize: Theme.fontMicro
                            font.weight: Theme.weightMedium
                            font.features: { "tnum": 1 }
                        }
                        // Retry: a new send of the same words (the card hands it on).
                        Rectangle {
                            id: retry
                            objectName: "quickReplyRetry"
                            anchors.verticalCenter: parent.verticalCenter
                            visible: row.view.retry
                            width: row.retryWidth
                            height: row.metaHeight
                            radius: Theme.radiusPill
                            color: retryHover.hovered ? Theme.dangerSoft : Theme.clear
                            border.width: Theme.hairline
                            border.color: Theme.danger
                            Accessible.role: Accessible.Button
                            Accessible.name: "Retry sending"
                            Accessible.onPressAction: row.retryRequested()

                            Row {
                                anchors.centerIn: parent
                                spacing: Theme.space(0.75)
                                QuickReplyGlyph {
                                    anchors.verticalCenter: parent.verticalCenter
                                    name: "retry"
                                    size: GooseMetrics.px(12)
                                    color: Theme.danger
                                }
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "Retry"
                                    textFormat: Text.PlainText
                                    color: Theme.danger
                                    font.family: Theme.font
                                    font.pixelSize: Theme.fontMicro
                                    font.weight: Theme.weightSemibold
                                }
                            }
                            HoverHandler {
                                id: retryHover
                                cursorShape: Qt.PointingHandCursor
                            }
                            TapHandler {
                                onTapped: row.retryRequested()
                            }
                        }
                    }
                }
            }
        }
    }
}
