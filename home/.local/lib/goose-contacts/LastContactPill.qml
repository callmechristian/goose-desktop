import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "Tier.js" as Tier

// The last-contact pill: channel icon and "6 d". Ember-tinted within a week, quiet when it is long ago.
Rectangle {
    id: pill
    property string channel: ""
    property int days: -1
    property real nowMs: Date.now()
    property bool large: false
    readonly property string warmth: Tier.warmth(days)
    visible: days >= 0
    implicitHeight: large ? GooseMetrics.px(30) : GooseMetrics.px(26)
    implicitWidth: pillRow.implicitWidth + 2 * GooseMetrics.px(10)
    radius: height / 2
    color: warmth === "hot" ? Qt.rgba(0.851, 0.545, 0.373, 0.14) : warmth === "warm" ? "#1F2326" : "transparent"
    border.width: warmth === "warm" ? 0 : GooseMetrics.border
    border.color: warmth === "hot" ? Qt.rgba(0.851, 0.545, 0.373, 0.5) : Qt.rgba(0.933, 0.918, 0.894, 0.13)
    RowLayout {
        id: pillRow
        anchors.centerIn: parent
        spacing: GooseMetrics.px(5)
        GooseIcon {
            name: Tier.channelIcon(pill.channel)
            size: pill.large ? GooseMetrics.px(14) : GooseMetrics.px(13)
            stroke: 2
            color: pill.warmth === "hot" ? Style.focus : pill.warmth === "warm" ? Style.muted : Style.subtle
        }
        Text {
            text: Tier.short(pill.days)
            color: pill.warmth === "hot" ? Style.focus : pill.warmth === "warm" ? Style.muted : Style.subtle
            font.family: Style.font
            font.pixelSize: pill.large ? GooseMetrics.px(13) : GooseMetrics.px(12.5)
            font.weight: Font.DemiBold
        }
    }
}
