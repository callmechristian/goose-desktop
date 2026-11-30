import QtQuick
import QtQuick.Controls
import "GooseStyle.js" as Style

// House button, Rings sizing: 34 px high, 8 px corners, semibold 13 px; Ember fill for the primary action.
Button {
    id: b
    property bool primary: false
    property bool danger: false
    property string iconName: ""
    property real iconStroke: b.primary ? 2.2 : 1.75
    implicitHeight: GooseMetrics.px(34)
    implicitWidth: content.implicitWidth + (b.iconName.length && !b.text.length ? 0 : b.iconName.length ? GooseMetrics.px(22) : 2 * GooseMetrics.px(14))
    hoverEnabled: true
    font.family: Style.font
    font.pixelSize: GooseMetrics.fontSmall
    font.weight: Font.DemiBold
    contentItem: Item {
        implicitWidth: content.implicitWidth
        implicitHeight: content.implicitHeight
        Row {
            id: content
            anchors.centerIn: parent
            spacing: b.iconName.length && b.text.length ? GooseMetrics.px(6) : 0
            PIcon {
                visible: b.iconName.length > 0
                name: b.iconName
                size: GooseMetrics.iconSmall
                stroke: b.iconStroke
                color: b.primary ? "#1A0F08" : b.danger ? Style.red : Style.text
                opacity: b.enabled ? 1 : 0.4
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                visible: b.text.length > 0
                text: b.text
                color: b.primary ? "#1A0F08" : b.danger ? Style.red : Style.text
                font.family: b.font.family
                font.pixelSize: b.font.pixelSize
                font.weight: b.primary ? Font.Bold : Font.DemiBold
                opacity: b.enabled ? 1 : 0.4
                verticalAlignment: Text.AlignVCenter
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }
    background: Rectangle {
        radius: GooseMetrics.controlRadius
        color: b.primary ? (b.down ? "#C57A50" : b.hovered ? "#E49B70" : Style.accent)
                         : b.danger ? (b.down ? "#3A2026" : b.hovered ? "#2B1B1F" : "#1F2326")
                         : b.down ? "#2C3135" : b.hovered ? "#262A2E" : "#1F2326"
        opacity: b.enabled ? 1 : 0.45
        border.width: GooseMetrics.border
        border.color: b.visualFocus ? Style.text : b.primary ? "transparent" : Qt.rgba(0.933, 0.918, 0.894, 0.075)
    }
}
