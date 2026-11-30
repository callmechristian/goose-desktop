import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "style"
import "GaggleClient.js" as Gaggle

// The focused conversation of quick reply (design C, Focus): a 64 px face, the name and where and
// when they last wrote, the conversation as quiet bubbles in a window of its own (QuickReplyThread.qml: the
// time and status of each line, the days, and the way back through what was said), and the reply field strictly
// below them, inside the same card. The field has the keyboard from the first frame, so the first
// key typed is never lost: Enter sends, Shift+Enter breaks the line, the arrows move to the
// neighbouring conversation (inside a draft of several lines they move the cursor until its first
// or last line), Tab and Shift+Tab change the network of a person who has several, Esc closes (one
// tap, also while a send is out: the field is read-only then, but the key still reaches it). The field also
// answers for the thread, so the keyboard never leaves it: PageUp and PageDown scroll back and forward, Ctrl+End
// goes to the newest line (while the view is away from it), Ctrl+R sends a failed line again.
// With no `item` (the list is still loading) the card shows its placeholders and the field already
// takes text; QuickReply.qml hands that text on to the conversation that arrives.
Item {
    id: card
    objectName: "quickReplyCard"

    property var item: null                 // a GaggleClient item, or null while the list loads
    // The thread's lines, oldest first: QuickReply.qml hands in what it has loaded (older pages included); the card
    // of an app's own notification (NotificationReply.qml) leaves it and shows the item's lines.
    property var lines: item ? (item.lines || item.recent) : []
    property real windowHeight: 100000      // the most the thread is high; QuickReply.qml works it out from the screen
    property bool paging: false             // the core can give older lines
    property bool hasMore: false            // and may have some
    property bool loadingOlder: false
    property bool olderFailed: false
    property string photo: ""               // its photo's URL
    property real nowMs: Date.now()
    property string positionText: ""        // "1 of 5"
    property string network: ""             // the network the reply goes out on
    property bool hidden: false             // presenting: the messages are not shown
    property string errorText: ""           // "Couldn't send: ..." under the field, or ""
    property bool sending: false
    // NotificationReply.qml (an app's own notification) names its source and its field's words itself; Messenger's
    // card leaves both empty (the network and "Reply to <first name>").
    property string whereText: ""
    property string placeholderText: ""
    readonly property alias field: area
    readonly property string text: area.text
    readonly property bool loading: item === null
    readonly property bool photoReady: face.photoShown
    readonly property bool messagesShown: bubbles.visible
    readonly property alias thread: bubbles
    // The height of everything but the thread (the header, the field, the notice, the paddings and gaps), worked out
    // from those parts and never from the card's own height, so the host can size the thread by it.
    readonly property real chromeHeight: 2 * padding + header.implicitHeight + 2 * Theme.s4 + fieldBox.implicitHeight
                                         + (failure.visible ? Theme.s4 + failure.implicitHeight : 0)
    // The same with a one-line field and no notice: what the host decides how many neighbours to show by, so a longer
    // draft or an error under the field does not take the neighbours away.
    readonly property real restingChromeHeight: 2 * padding + header.implicitHeight + 2 * Theme.s4 + fieldBox.minHeight
    // Set while the host puts a draft into the field: that is no edit.
    property bool settingText: false

    signal textEdited(string text)
    signal sendRequested()
    signal moveRequested(int delta)
    signal networkRequested(int delta)
    signal olderRequested()                 // the thread wants the page of lines before its oldest
    signal olderRetryRequested()            // and a failed page asked for again
    signal retryRequested(var line)         // a failed line of words, to send again
    signal escapePressed()
    signal escapeReleased()

    readonly property real padding: Theme.s5
    implicitWidth: GooseMetrics.px(600)
    implicitHeight: column.implicitHeight + 2 * padding
    width: implicitWidth
    height: implicitHeight

    Accessible.role: Accessible.Grouping
    Accessible.name: item ? "Conversation with " + item.name : "Conversation"

    // The keyboard goes to the field as a shortcut would give it, so its focus ring shows.
    function focusField() { area.forceActiveFocus(Qt.ShortcutFocusReason) }
    // The modifiers of a key event without the keypad's: a key of the keypad is the same key (Ctrl+Shift+End is not Ctrl+End).
    function bare(event) { return event.modifiers & ~Qt.KeypadModifier }
    function setText(value) {
        settingText = true
        area.text = value
        area.cursorPosition = area.length
        settingText = false
    }

    GooseShadow {
        anchors.fill: panel
        radius: panel.radius
        level: 2
    }
    Rectangle {
        id: panel
        anchors.fill: parent
        radius: Theme.radiusXl
        color: Theme.overlay
    }
    // The accent hairline, over the fill like every elevated panel's edge.
    Rectangle {
        anchors.fill: panel
        radius: panel.radius
        color: Theme.clear
        border.width: Theme.hairline
        border.color: Theme.accentLine
    }

    // A click on the card's own surface is no click-away; it hands the keyboard back to the field.
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        onClicked: card.focusField()
    }

    ColumnLayout {
        id: column
        x: card.padding
        y: card.padding
        width: card.width - 2 * card.padding
        spacing: Theme.s4

        // ---- Header
        RowLayout {
            id: header
            Layout.fillWidth: true
            spacing: Theme.s4

            QuickReplyAvatar {
                id: face
                objectName: "quickReplyAvatar"
                Layout.alignment: Qt.AlignVCenter
                size: GooseMetrics.px(64)
                visible: !card.loading
                source: card.photo
                name: card.item ? card.item.name : ""
                group: !!card.item && card.item.group
                network: card.network
                backdrop: Theme.overlay
            }
            GooseSkeleton {
                Layout.alignment: Qt.AlignVCenter
                Layout.preferredWidth: GooseMetrics.px(64)
                Layout.preferredHeight: GooseMetrics.px(64)
                visible: card.loading
                circle: true
            }
            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: Theme.space(0.5)
                Text {
                    Layout.fillWidth: true
                    visible: !card.loading
                    text: card.item ? card.item.name : ""
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontTitle
                    font.weight: Theme.weightSemibold
                    font.letterSpacing: Theme.trackingTight
                }
                Text {
                    Layout.fillWidth: true
                    visible: !card.loading
                    text: {
                        if (!card.item)
                            return ""
                        const when = GooseStyle.relativeTime((card.item.lastIncomingMs || card.item.lastAtMs) / 1000, card.nowMs, {midSentence: true})
                        const where = card.whereText.length > 0 ? card.whereText : Gaggle.networkLabel(card.network)
                        return where.length && when.length ? where + " · " + when : where + when
                    }
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    color: Theme.textMuted
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                }
                GooseSkeleton {
                    Layout.preferredWidth: GooseMetrics.px(160)
                    Layout.preferredHeight: Theme.s4
                    visible: card.loading
                }
                GooseSkeleton {
                    Layout.preferredWidth: GooseMetrics.px(110)
                    Layout.preferredHeight: Theme.s3
                    visible: card.loading
                }
            }
            Text {
                Layout.alignment: Qt.AlignTop
                visible: card.positionText.length > 0
                text: card.positionText
                textFormat: Text.PlainText
                color: Theme.textSubtle
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
                font.features: { "tnum": 1 }
            }
        }

        // ---- The conversation, newest last
        QuickReplyThread {
            id: bubbles
            Layout.fillWidth: true
            visible: !card.loading && !card.hidden && bubbles.lines.length > 0
            lines: card.hidden ? [] : card.lines
            conversationKey: card.item ? card.item.key : ""
            group: !!card.item && card.item.group
            hidden: card.hidden
            nowMs: card.nowMs
            windowHeight: card.windowHeight
            paging: card.paging
            hasMore: card.hasMore
            loadingOlder: card.loadingOlder
            olderFailed: card.olderFailed
            onOlderRequested: card.olderRequested()
            onOlderRetryRequested: {
                card.olderRetryRequested()
                card.focusField()
            }
            onRetryRequested: line => {
                card.retryRequested(line)
                card.focusField()
            }
            onJumped: card.focusField()
        }
        // While presenting, the messages of a private conversation stay off a shared screen.
        GooseNotice {
            Layout.fillWidth: true
            visible: card.hidden && !card.loading
            style: "inline"
            iconName: "eye-off"
            text: "Messages are hidden while presenting"
            size: "sm"
        }

        // ---- The reply field, strictly below this card's messages
        Item {
            id: fieldBox
            objectName: "quickReplyFieldBox"
            Layout.fillWidth: true
            readonly property real lineHeight: Math.ceil(metrics.height)
            readonly property real minHeight: GooseMetrics.px(44)
            // One line fills the 44: the leftover goes to the padding, the odd pixel to its bottom.
            readonly property real padTop: Math.max(Theme.s1, Math.floor((minHeight - lineHeight) / 2))
            readonly property real padBottom: Math.max(Theme.s1, minHeight - lineHeight - padTop)
            readonly property real maxHeight: 4 * lineHeight + padTop + padBottom
            implicitHeight: Math.min(maxHeight, Math.max(minHeight, area.contentHeight + padTop + padBottom))

            FontMetrics {
                id: metrics
                font: area.font
            }
            ScrollView {
                id: scroller
                anchors.fill: parent
                ScrollBar.vertical: GooseScrollBar {}

                GooseTextArea {
                    id: area
                    objectName: "quickReplyField"
                    minimumLines: 1
                    topPadding: fieldBox.padTop
                    bottomPadding: fieldBox.padBottom
                    rightPadding: Theme.s3 + (chip.visible ? chip.width + Theme.s2 : 0)
                    placeholder: card.placeholderText.length > 0 ? card.placeholderText : card.item ? "Reply to " + Gaggle.replyName(card.item) : "Reply"
                    readOnly: card.sending
                    focus: true
                    error: card.errorText.length > 0
                    Accessible.name: card.item ? "Reply to " + card.item.name : "Reply"

                    onTextChanged: if (!card.settingText) card.textEdited(text)
                    Keys.onPressed: event => {
                        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                            // Shift+Enter breaks the line (the area's own handling).
                            if (event.modifiers & Qt.ShiftModifier)
                                return
                            card.sendRequested()
                            event.accepted = true
                        } else if (event.key === Qt.Key_Escape) {
                            if (!event.isAutoRepeat)
                                card.escapePressed()
                            event.accepted = true
                        } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
                            // In a draft of several lines the arrows move the cursor until its
                            // first or last line; then they move to the neighbouring conversation.
                            const up = event.key === Qt.Key_Up
                            const edge = up ? positionToRectangle(0).y : positionToRectangle(length).y
                            if (event.modifiers === Qt.NoModifier && Math.abs(cursorRectangle.y - edge) < 1) {
                                card.moveRequested(up ? -1 : 1)
                                event.accepted = true
                            }
                        } else if (event.key === Qt.Key_PageUp || event.key === Qt.Key_PageDown) {
                            // The thread scrolls, also over a draft of several lines (only when it is long enough to); with
                            // Shift (a selection) or Ctrl they stay the text's own. The keypad's keys are the same keys.
                            if (card.bare(event) === Qt.NoModifier && bubbles.scrollPage(event.key === Qt.Key_PageUp ? 1 : -1))
                                event.accepted = true
                        } else if (event.key === Qt.Key_End && card.bare(event) === Qt.ControlModifier) {
                            // Back to the newest line, while the view is away from it; otherwise the text's own (end of the
                            // draft). Ctrl+Shift+End (select to the end) is never taken: the modifier must be Ctrl alone.
                            if (bubbles.jumpToNewest())
                                event.accepted = true
                        } else if (event.key === Qt.Key_R && card.bare(event) === Qt.ControlModifier) {
                            if (bubbles.retryable) {
                                card.retryRequested(bubbles.failedLine)
                                event.accepted = true
                            }
                        } else if (event.key === Qt.Key_Tab) {
                            card.networkRequested(1)
                            event.accepted = true
                        } else if (event.key === Qt.Key_Backtab) {
                            card.networkRequested(-1)
                            event.accepted = true
                        }
                    }
                    // Quick reply closes on Esc's release (see QuickReply.escapePressed).
                    Keys.onReleased: event => {
                        if (event.key === Qt.Key_Escape) {
                            if (!event.isAutoRepeat)
                                card.escapeReleased()
                            event.accepted = true
                        }
                    }
                }
            }
            // The network the reply goes out on: a dot and its name, inside the field's right end.
            // With several networks a click on it changes the network, as Tab does.
            Rectangle {
                id: chip
                objectName: "quickReplyNetworkChip"
                visible: !!card.item && card.network.length > 0
                anchors.right: parent.right
                anchors.rightMargin: Theme.s2
                anchors.verticalCenter: parent.verticalCenter
                width: chipRow.implicitWidth + 2 * Theme.s2
                height: GooseMetrics.px(24)
                radius: Theme.radiusSm
                color: chipPointer.hovered && switchable ? Theme.hoverTint : Theme.clear
                readonly property bool switchable: !!card.item && card.item.networks.length > 1
                Accessible.role: switchable ? Accessible.Button : Accessible.StaticText
                Accessible.name: "Sends on " + Gaggle.networkLabel(card.network)
                Accessible.onPressAction: if (switchable) card.networkRequested(1)

                Row {
                    id: chipRow
                    anchors.centerIn: parent
                    spacing: Theme.space(1.5)
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: GooseMetrics.px(8)
                        height: width
                        radius: width / 2
                        color: Gaggle.networkColor(card.network)
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: Gaggle.networkLabel(card.network)
                        textFormat: Text.PlainText
                        color: Theme.textMuted
                        font.family: Theme.font
                        font.pixelSize: Theme.fontCaption
                    }
                }
                HoverHandler {
                    id: chipPointer
                    enabled: chip.switchable
                    cursorShape: Qt.PointingHandCursor
                }
                TapHandler {
                    enabled: chip.switchable
                    onTapped: {
                        card.networkRequested(1)
                        card.focusField()
                    }
                }
            }
        }
        GooseNotice {
            id: failure
            Layout.fillWidth: true
            visible: card.errorText.length > 0
            style: "inline"
            tone: "danger"
            size: "sm"
            alert: true
            text: card.errorText
            maximumLines: 3
        }
    }
}
