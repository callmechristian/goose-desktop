import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes
import "style"

// One notification card (design A): the app line, a 40 px lead, the text, then the actions. A card
// draws what its `d` says (History.cardData) and keeps no Notification object, so it can outlive
// the notification (a restored one, the "starting" notice). It never takes keyboard focus; the
// stack's window gives it pointer input only.
//
// Pointer: left click activates (the host invokes `default` when the app offers one, else
// dismisses), middle click invokes `default`, right click dismisses; the X shows on hover.
// Timer: a 2 px bar at the bottom edge counts the time down (d.timeout ms, 0 = never); `paused`
// holds it (the stack under the pointer). It ends with expired(), and a replace (a new d.gen)
// starts it over without any entrance animation.
Item {
    id: card

    required property var d
    property bool paused: false
    property bool leaving: false             // fading out: the host removes it on gone()
    property bool animateIn: true            // false: appears at once (a screenshot, a replace)
    property double now: Date.now()          // the stack's clock, for the age
    property string previewState: ""         // "" | "hover" (fixtures)
    readonly property bool hovering: hover.hovered || previewState === "hover"
    readonly property real padV: Theme.s3
    readonly property real padH: GooseMetrics.px(14)
    readonly property real leadSize: GooseMetrics.px(40)
    readonly property bool critical: d.critical === true
    readonly property color ink: critical ? Theme.danger : Theme.textMuted

    signal activated()
    signal middleActivated()
    signal dismissed()
    signal expired()
    signal actionRequested(string action)
    signal replyRequested(string key)
    signal gone()

    objectName: "notificationCard-" + d.id
    width: GooseMetrics.px(380)
    height: panel.height
    Accessible.role: Accessible.AlertMessage
    Accessible.name: (d.message === true ? "Message from " + d.summary : d.app + ": " + d.summary)
    Accessible.description: d.lines && d.lines.length > 0 ? markWord(d.lines.length - 1) + d.lines[d.lines.length - 1] : d.body

    // "Deleted: " / "Edited: " for a marked line, else "".
    function markWord(index) {
        var mark = d.lineMarks && index >= 0 && index < d.lineMarks.length ? d.lineMarks[index] : ""
        return mark === "deleted" ? "Deleted: " : mark === "edited" ? "Edited: " : ""
    }

    // ---- Entrance and exit. `rise` runs 0 -> 1 once, when the card is built.
    property real rise: animateIn && Theme.motion ? 0 : 1
    NumberAnimation on rise {
        id: enter
        running: card.animateIn && Theme.motion
        from: 0
        to: 1
        duration: Theme.durBase
        easing.type: Theme.easeStandard
    }
    property real fade: 1
    NumberAnimation {
        id: exit
        target: card
        property: "fade"
        to: 0
        duration: Theme.durFast
        onFinished: card.gone()
    }
    // Offscreen and under load an animation can stall: the card still leaves.
    Timer {
        id: exitGuard
        interval: Theme.durFast + 300
        onTriggered: card.gone()
    }
    onLeavingChanged: {
        if (!leaving) return;
        countdown.stop();
        exit.start();
        exitGuard.start();
    }

    Item {
        id: inner
        width: parent.width
        height: parent.height
        opacity: Math.min(card.rise, card.fade)
        y: (1 - card.rise) * Theme.space(1.5)
        scale: 0.98 + 0.02 * card.rise
        transformOrigin: Item.Center

        GooseShadow {
            anchors.fill: panel
            radius: panel.radius
            level: 2
        }
        Rectangle {
            id: panel
            width: parent.width
            height: content.implicitHeight + 2 * card.padV
            radius: Theme.radiusLg
            color: Theme.overlay
        }
        // Click targets sit under the buttons: a button takes its own click first.
        MouseArea {
            anchors.fill: panel
            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
            onClicked: mouse => {
                if (mouse.button === Qt.LeftButton) card.activated();
                else if (mouse.button === Qt.MiddleButton) card.middleActivated();
                else card.dismissed();
            }
        }
        HoverHandler { id: hover }

        ColumnLayout {
            id: content
            x: card.padH
            y: card.padV
            width: panel.width - 2 * card.padH
            spacing: Theme.s2

            // App line: icon, app, "· label", age; the X replaces the age on hover.
            RowLayout {
                Layout.fillWidth: true
                Layout.preferredHeight: Theme.s5
                spacing: Theme.s1 + Theme.space(0.5)
                AppIcon {
                    Layout.preferredWidth: Theme.iconXs
                    Layout.preferredHeight: Theme.iconXs
                    size: Theme.iconXs
                    appId: card.d.icon
                    fallback: "bell"
                    fallbackColor: card.ink
                }
                Text {
                    text: card.d.app
                    textFormat: Text.PlainText
                    color: Theme.textSubtle
                    font.family: Theme.font
                    font.pixelSize: Theme.fontCaption
                    elide: Text.ElideRight
                    Layout.maximumWidth: content.width * 0.55
                }
                Text {
                    visible: card.d.label.length > 0
                    text: "· " + card.d.label
                    textFormat: Text.PlainText
                    color: Theme.textSubtle
                    font.family: Theme.font
                    font.pixelSize: Theme.fontCaption
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                }
                Item { Layout.fillWidth: !(card.d.label.length > 0); Layout.preferredWidth: 0 }
                Item {
                    Layout.alignment: Qt.AlignVCenter
                    Layout.preferredWidth: Math.max(age.implicitWidth, Theme.controlSm - Theme.space(1.5))
                    Layout.preferredHeight: Theme.s5
                    Text {
                        id: age
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        visible: !dismiss.visible
                        text: GooseStyle.relativeTime(card.d.timeMs / 1000, card.now)
                        textFormat: Text.PlainText
                        color: Theme.textSubtle
                        font.family: Theme.font
                        font.pixelSize: Theme.fontCaption
                        font.features: { "tnum": 1 }
                    }
                    GooseIconButton {
                        id: dismiss
                        objectName: "notificationDismiss-" + card.d.id
                        anchors.right: parent.right
                        anchors.rightMargin: -Theme.space(1.5)
                        anchors.verticalCenter: parent.verticalCenter
                        visible: card.hovering && !card.leaving
                        size: "sm"
                        iconName: "x"
                        hint: "Dismiss"
                        onClicked: card.dismissed()
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.s3

                // Lead: the image (a circle for a person's message, a radiusMd tile otherwise), or
                // the app's glyph on a tile.
                Item {
                    id: lead
                    Layout.alignment: Qt.AlignTop
                    Layout.preferredWidth: card.leadSize
                    Layout.preferredHeight: card.leadSize
                    readonly property bool pictured: card.d.image.length > 0 && picture.ready
                    Rectangle {
                        anchors.fill: parent
                        visible: !lead.pictured
                        radius: card.d.round ? width / 2 : Theme.radiusMd
                        color: card.critical ? Theme.dangerSoft : Theme.control
                        AppIcon {
                            anchors.centerIn: parent
                            size: Theme.iconLg
                            appId: card.d.icon
                            fallback: "bell"
                            fallbackColor: card.ink
                        }
                    }
                    RoundedPicture {
                        id: picture
                        anchors.fill: parent
                        visible: lead.pictured
                        source: card.d.image
                        corner: card.d.round ? width / 2 : Theme.radiusMd
                        backdrop: Theme.overlay
                    }
                }

                ColumnLayout {
                    id: textColumn
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignTop
                    spacing: Theme.space(0.5)

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.s2
                        Text {
                            Layout.fillWidth: true
                            visible: card.d.summary.length > 0
                            text: card.d.summary
                            textFormat: Text.PlainText
                            color: Theme.text
                            font.family: Theme.font
                            font.pixelSize: Theme.fontBody
                            font.weight: Theme.weightSemibold
                            elide: Text.ElideRight
                            maximumLineCount: 1
                        }
                        Text {
                            visible: card.d.count > 1
                            text: card.d.count + " new"
                            textFormat: Text.PlainText
                            color: Theme.textSubtle
                            font.family: Theme.font
                            font.pixelSize: Theme.fontCaption
                            font.features: { "tnum": 1 }
                        }
                    }

                    // The conversation's last lines (x-goose-lines), oldest first: the newest reads
                    // full strength, the ones before it fade.
                    Repeater {
                        model: card.d.lines
                        RowLayout {
                            required property string modelData
                            required property int index
                            readonly property int fromEnd: card.d.lines.length - 1 - index
                            readonly property string mark: card.d.lineMarks && index < card.d.lineMarks.length ? card.d.lineMarks[index] : ""
                            Layout.fillWidth: true
                            spacing: Theme.s1
                            Text {
                                Layout.fillWidth: true
                                text: modelData
                                textFormat: Text.PlainText
                                color: mark === "deleted" || fromEnd === 1 ? Theme.textMuted : fromEnd === 0 ? Theme.text : Theme.textSubtle
                                font.family: Theme.font
                                font.pixelSize: fromEnd === 0 ? Theme.fontBody : Theme.fontSmall
                                font.strikeout: mark === "deleted"
                                wrapMode: Text.Wrap
                                maximumLineCount: fromEnd === 0 ? 2 : 1
                                elide: Text.ElideRight
                            }
                            GooseBadge {
                                objectName: "deletedPill"
                                visible: mark === "deleted"
                                Layout.alignment: Qt.AlignTop
                                text: "Deleted"
                                tone: "danger"
                                size: "sm"
                            }
                            Text {
                                objectName: "editedTag"
                                visible: mark === "edited"
                                Layout.alignment: Qt.AlignBottom
                                text: "edited"
                                textFormat: Text.PlainText
                                color: Theme.textSubtle
                                font.family: Theme.font
                                font.pixelSize: Theme.fontCaption
                            }
                        }
                    }
                    // Without lines: the body, markup reduced to b, i, u and line breaks.
                    Text {
                        Layout.fillWidth: true
                        visible: card.d.lines.length === 0 && card.d.body.length > 0
                        text: card.d.bodyStyled
                        textFormat: Text.StyledText
                        color: Theme.textMuted
                        font.family: Theme.font
                        font.pixelSize: Theme.fontSmall
                        wrapMode: Text.Wrap
                        maximumLineCount: 4
                        elide: Text.ElideRight
                        lineHeight: 1.1
                    }

                    // Photo thumbnails (x-goose-thumbs) and the "+N" tile (x-goose-more).
                    Row {
                        Layout.topMargin: Theme.s1
                        visible: card.d.thumbs.length > 0
                        spacing: Theme.s1 + Theme.space(0.5)
                        Repeater {
                            model: card.d.thumbs
                            RoundedPicture {
                                required property string modelData
                                width: GooseMetrics.px(56)
                                height: width
                                source: modelData
                                corner: Theme.radiusMd
                                backdrop: Theme.overlay
                                placeholder: Theme.control
                            }
                        }
                        Rectangle {
                            visible: card.d.more > 0
                            width: GooseMetrics.px(56)
                            height: width
                            radius: Theme.radiusMd
                            color: Theme.control
                            Text {
                                anchors.centerIn: parent
                                text: "+" + card.d.more
                                textFormat: Text.PlainText
                                color: Theme.textMuted
                                font.family: Theme.font
                                font.pixelSize: Theme.fontBody
                                font.weight: Theme.weightMedium
                                font.features: { "tnum": 1 }
                            }
                        }
                    }

                    // Actions, on the text column's edge: Reply first (the shell's own, with its key; the kit has no Lucide `reply` glyph, so `undo-2`),
                    // then the app's. `default` is the card's click, never a button.
                    Flow {
                        id: actions
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.s2
                        visible: card.d.buttons.length > 0
                        spacing: Theme.s2
                        Repeater {
                            model: card.d.buttons
                            RowLayout {
                                id: entry
                                required property var modelData
                                required property int index
                                spacing: Theme.s1 + Theme.space(0.5)
                                GooseButton {
                                    objectName: "notificationAction-" + card.d.id + "-" + (entry.modelData.reply ? "reply" : entry.modelData.id)
                                    // Apps name their actions freely: a long label elides, its tooltip has all of it.
                                    Layout.preferredWidth: implicitWidth
                                    Layout.maximumWidth: Math.max(Theme.controlSm, actions.width - (entry.modelData.reply ? kbd.implicitWidth + entry.spacing : 0))
                                    size: "sm"
                                    variant: entry.index === 0 ? "secondary" : "ghost"
                                    text: entry.modelData.label
                                    iconName: entry.modelData.reply ? "undo-2" : ""
                                    hint: implicitWidth > Layout.maximumWidth ? entry.modelData.label : ""
                                    onClicked: {
                                        if (entry.modelData.reply) card.replyRequested(card.d.replyKey);
                                        else card.actionRequested(entry.modelData.id);
                                    }
                                }
                                GooseKbd {
                                    id: kbd
                                    objectName: "notificationReplyKey-" + card.d.id
                                    // Super+. is Messenger's key: a Reply typed into an app's own notification has none.
                                    visible: entry.modelData.reply === true && entry.modelData.hint === true
                                    Layout.alignment: Qt.AlignVCenter
                                    text: "Super+."
                                    size: "sm"
                                }
                            }
                        }
                    }
                }
            }
        }

        // The hairline is drawn over the fill (an opaque panel with a border-only rectangle on top).
        Rectangle {
            anchors.fill: panel
            radius: panel.radius
            color: Theme.clear
            border.width: Theme.hairline
            border.color: card.critical ? Theme.danger : Theme.line
        }
        // The time left, as a 2 px hairline on the bottom edge, inside the corners.
        Rectangle {
            objectName: "notificationProgress-" + card.d.id
            visible: card.d.timeout > 0
            x: panel.radius
            y: panel.height - height - Theme.hairline
            width: (panel.width - 2 * panel.radius) * card.progress
            height: Theme.focusWidth
            radius: height / 2
            color: card.critical ? Theme.danger : Theme.accentLine
        }
    }

    // The countdown: remaining ms, ticked from the clock so a pause (the pointer on the stack)
    // holds it without drift. progress is the bar's width as a share.
    property real remaining: 0
    property double lastTick: 0
    readonly property real progress: d.timeout > 0 ? Math.max(0, Math.min(1, remaining / d.timeout)) : 1
    Timer {
        id: countdown
        interval: 33
        repeat: true
        onTriggered: {
            const at = Date.now();
            if (!card.paused) card.remaining -= at - card.lastTick;
            card.lastTick = at;
            if (card.remaining <= 0) {
                stop();
                card.expired();
            }
        }
    }
    function restartCountdown() {
        countdown.stop();
        remaining = d.timeout;
        lastTick = Date.now();
        if (d.timeout > 0 && !leaving) countdown.start();
    }
    readonly property int generation: d.gen
    onGenerationChanged: restartCountdown()
    Component.onCompleted: restartCountdown()

    // An image with its corners cut by a shape in the card's own fill: no shader, so it draws the
    // same in the software renderer and on the GPU. A file that does not load shows `placeholder`.
    component RoundedPicture: Item {
        id: round
        property url source
        property real corner: Theme.radiusMd
        property color backdrop: Theme.overlay
        property color placeholder: Theme.clear
        readonly property bool ready: image.status === Image.Ready
        readonly property real rx: Math.min(corner, width / 2)
        readonly property real ry: Math.min(corner, height / 2)
        Rectangle {
            anchors.fill: parent
            radius: round.corner
            color: round.placeholder
            visible: !round.ready
        }
        Image {
            id: image
            anchors.fill: parent
            source: round.source
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            cache: false
            smooth: true
            sourceSize.width: Math.round(width * 2)
            sourceSize.height: Math.round(height * 2)
        }
        Shape {
            anchors.fill: parent
            visible: round.ready
            preferredRendererType: Shape.CurveRenderer
            layer.enabled: GraphicsInfo.api === GraphicsInfo.Software
            ShapePath {
                fillColor: round.backdrop
                strokeWidth: -1
                fillRule: ShapePath.OddEvenFill
                startX: 0
                startY: 0
                PathLine { x: round.width; y: 0 }
                PathLine { x: round.width; y: round.height }
                PathLine { x: 0; y: round.height }
                PathLine { x: 0; y: 0 }
                PathMove { x: round.rx; y: 0 }
                PathLine { x: round.width - round.rx; y: 0 }
                PathArc { x: round.width; y: round.ry; radiusX: round.rx; radiusY: round.ry; direction: PathArc.Clockwise }
                PathLine { x: round.width; y: round.height - round.ry }
                PathArc { x: round.width - round.rx; y: round.height; radiusX: round.rx; radiusY: round.ry; direction: PathArc.Clockwise }
                PathLine { x: round.rx; y: round.height }
                PathArc { x: 0; y: round.height - round.ry; radiusX: round.rx; radiusY: round.ry; direction: PathArc.Clockwise }
                PathLine { x: 0; y: round.ry }
                PathArc { x: round.rx; y: 0; radiusX: round.rx; radiusY: round.ry; direction: PathArc.Clockwise }
            }
        }
    }
}
