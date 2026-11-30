pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import "goose-style"
import "GaggleBeads.js" as Beads

// The card above a bead while the pointer is on it: the conversation's name, its network and the time of
// the last message, and that message's line (docs/design/p17/M-Beads.dc.html). It takes no input at all
// (an empty mask, no grab, no keyboard focus): clicks pass through it to the windows below, and the
// pointer is never "on" it. Its words are the item's; they are not logged.
PopupWindow {
    id: popup
    property var item: null                     // GaggleBeads.normalizeItem
    readonly property var words: Beads.hover(item)
    readonly property real room: Theme.s3 + Theme.s2
    implicitWidth: card.width + 2 * room
    implicitHeight: card.height + room + Theme.s2
    color: "transparent"
    grabFocus: false
    mask: Region {}
    // The card with the room its shadow paints in (a render grabs this).
    readonly property Item stage: frame

    Item {
        id: frame
        anchors.fill: parent
        GooseShadow {
            x: popup.room; y: popup.room
            width: card.width; height: card.height
            radius: card.radius
            level: 2
        }
        Rectangle {
            id: card
            x: popup.room; y: popup.room
            width: GooseMetrics.px(270)
            height: body.implicitHeight + 2 * Theme.s2 + Theme.s1 / 2 * 2
            radius: Theme.radiusLg
            color: Theme.overlay
            border.width: Theme.hairline
            border.color: Theme.lineStrong
            Column {
                id: body
                x: Theme.s3
                y: Theme.s2 + Theme.s1 / 2
                width: parent.width - 2 * Theme.s3
                spacing: Theme.s1 / 2
                Item {
                    width: parent.width
                    height: Math.max(nameText.implicitHeight, timeText.implicitHeight)
                    Text {
                        id: nameText
                        anchors.left: parent.left
                        anchors.right: dot.left
                        anchors.rightMargin: Theme.s1 + Theme.s1 / 2
                        anchors.verticalCenter: parent.verticalCenter
                        text: popup.words.name
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: Theme.text
                        font.family: Theme.font
                        font.pixelSize: Theme.fontSmall
                        font.weight: Theme.weightSemibold
                    }
                    Rectangle {
                        id: dot
                        visible: popup.words.network.length > 0
                        anchors.right: timeText.left
                        anchors.rightMargin: Theme.s2
                        anchors.verticalCenter: parent.verticalCenter
                        width: GooseMetrics.px(12)
                        height: width
                        radius: width / 2
                        color: Beads.networkColor(popup.words.network)
                    }
                    Text {
                        id: timeText
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        text: popup.words.time
                        textFormat: Text.PlainText
                        color: Theme.textSubtle
                        font.family: Theme.font
                        font.pixelSize: Theme.fontCaption
                    }
                }
                Text {
                    visible: popup.words.line.length > 0
                    width: parent.width
                    text: popup.words.line
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    color: Theme.textMuted
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                }
            }
        }
    }
}
