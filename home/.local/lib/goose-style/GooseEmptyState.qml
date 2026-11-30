import QtQuick
import QtQuick.Layouts

// Empty, idle, "nothing found" or error state: an icon in a soft circle, a
// title, a short body and an optional action. Centre it in the space it explains.
//     GooseEmptyState {
//         iconName: "message-square-text"; title: "No conversations yet"
//         body: "Ask anything with Super+A."; actionText: "New chat"
//         onActionTriggered: ...
//     }
// tone tints the circle for states that are not simply empty: "danger" for a
// failure (with a retry action), "warning" for something that needs the user.
Item {
    id: empty

    property string iconName: "sparkles"
    property string tone: "neutral"         // neutral | accent | success | warning | danger | info
    property string title
    property string body
    property string actionText
    property string actionIconName
    property string actionVariant: "secondary"
    property bool compact: false
    property real maxTextWidth: GooseMetrics.px(320)
    property alias actions: extraActions.data       // more buttons next to the action
    signal actionTriggered()

    readonly property int disc: compact ? Theme.s10 : Theme.space(14)
    readonly property bool neutral: tone === "neutral"
    // An extra action counts only while it is visible (hidden buttons add no gap).
    readonly property bool hasActions: actionText.length > 0 || extraActions.implicitWidth > 0

    implicitWidth: Math.min(maxTextWidth, column.implicitWidth) + 2 * Theme.s4
    implicitHeight: column.implicitHeight + 2 * (compact ? Theme.s4 : Theme.s6)
    Accessible.role: Accessible.Grouping
    Accessible.name: title
    Accessible.description: body

    ColumnLayout {
        id: column
        anchors.centerIn: parent
        width: Math.min(empty.maxTextWidth, empty.width - 2 * Theme.s4)
        spacing: Theme.s1

        Rectangle {
            visible: empty.iconName.length > 0
            Layout.alignment: Qt.AlignHCenter
            Layout.bottomMargin: empty.compact ? Theme.s2 : Theme.s3
            implicitWidth: empty.disc
            implicitHeight: empty.disc
            radius: width / 2
            color: empty.neutral ? Theme.hoverTint : Theme.toneSoft(empty.tone)
            border.width: empty.neutral ? Theme.hairline : 0
            border.color: Theme.line
            GooseIcon {
                anchors.centerIn: parent
                name: empty.iconName
                size: empty.compact ? Theme.iconLg : Theme.iconXl
                stroke: Theme.iconStroke
                color: empty.neutral ? Theme.textMuted : empty.tone === "accent" ? Theme.accentText : Theme.tone(empty.tone)
            }
        }
        Text {
            Layout.fillWidth: true
            visible: text.length > 0
            text: empty.title
            textFormat: Text.PlainText
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: empty.compact ? Theme.fontBody : Theme.fontHeading
            font.weight: Theme.weightSemibold
        }
        Text {
            Layout.fillWidth: true
            visible: text.length > 0
            text: empty.body
            textFormat: Text.PlainText
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            lineHeight: 1.15
            color: Theme.textMuted
            font.family: Theme.font
            font.pixelSize: empty.compact ? Theme.fontSmall : Theme.fontBody
        }
        // Always present and never stretched, so the actions stay centred and an
        // extra action that shows later finds its place. Gaps are margins: with
        // nothing visible the row adds no height (its margin cancels the spacing).
        RowLayout {
            Layout.alignment: Qt.AlignHCenter
            Layout.fillWidth: false
            Layout.topMargin: empty.hasActions ? Theme.s3 : -column.spacing
            spacing: 0
            GooseButton {
                visible: empty.actionText.length > 0
                text: empty.actionText
                iconName: empty.actionIconName
                variant: empty.actionVariant
                onClicked: empty.actionTriggered()
            }
            RowLayout {
                id: extraActions
                Layout.fillWidth: false
                Layout.leftMargin: empty.actionText.length > 0 && implicitWidth > 0 ? Theme.s2 : 0
                spacing: Theme.s2
            }
        }
    }
}
