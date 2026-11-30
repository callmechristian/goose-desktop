import QtQuick
import QtQuick.Layouts
import "style"
import "GaggleClient.js" as Gaggle

// One of the smaller cards above and below the focused conversation: a 30 px face, the name, the
// last message on one line (the alert before it when my last line to them failed) and the time. A click focuses it.
// The row dims by `fade` (72% for the neighbour, 42% for the next), which lifts a little under the pointer so a card
// never feels dead.
// The card is composed first and then faded (the layer): Qt Quick fades each child on its own, and
// the corners of a photo are cut by an opaque mask, which would show the square photo through it.
Item {
    id: card
    objectName: "quickReplySmall"

    property var item: null                 // a GaggleClient item
    property string photo: ""               // its photo's URL
    property real nowMs: Date.now()
    property real fade: 0.72
    property bool hidden: false             // presenting: the line is not shown
    signal clicked()

    readonly property bool hovered: pointer.containsMouse
    // My newest line to them failed: the app's list shows the alert on such a preview (the word is the app's: "Failed").
    readonly property bool failed: !hidden && !!item && Gaggle.ownFailed(item.lines || item.recent)
    implicitWidth: GooseMetrics.px(520)
    implicitHeight: GooseMetrics.px(52)
    width: implicitWidth
    height: implicitHeight
    opacity: hovered ? Math.min(1, fade + 0.2) : fade
    layer.enabled: true
    Behavior on opacity {
        enabled: Theme.motion
        NumberAnimation { duration: Theme.durFast; easing.type: Theme.easeStandard }
    }

    Accessible.role: Accessible.Button
    Accessible.name: (card.item ? card.item.name : "") + (card.failed ? ", failed" : "")
    Accessible.description: "Reply to this conversation"
    Accessible.onPressAction: card.clicked()

    Rectangle {
        id: fill
        anchors.fill: parent
        radius: Theme.radiusLg
        color: Theme.raised
    }
    Rectangle {
        anchors.fill: fill
        radius: fill.radius
        color: card.hovered ? Theme.hoverTint : Theme.clear
        border.width: Theme.hairline
        border.color: Theme.line
        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }
    }
    QuickReplyAvatar {
        id: face
        objectName: "quickReplySmallAvatar"
        x: Theme.s3
        anchors.verticalCenter: parent.verticalCenter
        size: GooseMetrics.px(30)
        source: card.photo
        name: card.item ? card.item.name : ""
        group: !!card.item && card.item.group
        backdrop: Theme.raised
    }
    Text {
        id: stamp
        anchors.right: parent.right
        anchors.rightMargin: Theme.s4
        anchors.verticalCenter: parent.verticalCenter
        text: card.item ? GooseStyle.relativeTime(card.item.lastAtMs / 1000, card.nowMs) : ""
        textFormat: Text.PlainText
        color: Theme.textSubtle
        font.family: Theme.font
        font.pixelSize: Theme.fontCaption
        font.features: { "tnum": 1 }
    }
    RowLayout {
        id: line
        anchors.left: face.right
        anchors.leftMargin: Theme.s3
        anchors.right: stamp.left
        anchors.rightMargin: Theme.s3
        anchors.verticalCenter: parent.verticalCenter
        spacing: Theme.s2
        Text {
            id: nameLabel
            Layout.alignment: Qt.AlignBaseline
            Layout.maximumWidth: Math.round(line.width * 0.55)
            text: card.item ? card.item.name : ""
            textFormat: Text.PlainText
            elide: Text.ElideRight
            maximumLineCount: 1
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: Theme.fontBody
            font.weight: Theme.weightMedium
        }
        QuickReplyGlyph {
            Layout.alignment: Qt.AlignVCenter
            Layout.rightMargin: -Theme.s1
            visible: card.failed
            name: "alert"
            size: GooseMetrics.px(13)
            color: Theme.danger
        }
        Text {
            Layout.alignment: Qt.AlignBaseline
            Layout.fillWidth: true
            visible: !card.hidden
            text: card.item ? Gaggle.preview(card.item) : ""
            textFormat: Text.PlainText
            elide: Text.ElideRight
            maximumLineCount: 1
            color: Theme.textMuted
            font.family: Theme.font
            font.pixelSize: Theme.fontSmall
        }
    }
    MouseArea {
        id: pointer
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton
        cursorShape: Qt.PointingHandCursor
        onClicked: card.clicked()
    }
}
