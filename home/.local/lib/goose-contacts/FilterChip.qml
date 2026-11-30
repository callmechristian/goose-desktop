import QtQuick
import QtQuick.Controls
import "GooseStyle.js" as Style

// A removable filter chip: "Friends ×". Clicking anywhere on it removes the filter.
AbstractButton {
    id: chip
    property string label: ""
    property color dot: "transparent"       // a small tier-colour dot before the label
    implicitHeight: GooseMetrics.px(28)
    implicitWidth: row.implicitWidth + leftPadding + rightPadding
    leftPadding: GooseMetrics.px(10)
    rightPadding: GooseMetrics.px(10)
    hoverEnabled: true
    Accessible.name: "Remove filter " + label
    background: Rectangle {
        radius: height / 2
        color: chip.down ? Qt.rgba(0.851, 0.545, 0.373, 0.28) : chip.hovered ? Qt.rgba(0.851, 0.545, 0.373, 0.2) : Qt.rgba(0.851, 0.545, 0.373, 0.12)
        border.width: GooseMetrics.border
        border.color: chip.visualFocus ? Style.text : Qt.rgba(0.851, 0.545, 0.373, 0.5)
    }
    contentItem: Row {
        id: row
        spacing: GooseMetrics.px(6)
        Rectangle {
            visible: chip.dot.a > 0
            anchors.verticalCenter: parent.verticalCenter
            width: GooseMetrics.px(8)
            height: width
            radius: width / 2
            color: chip.dot
        }
        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: chip.label
            color: Style.focus
            font.family: Style.font
            font.pixelSize: GooseMetrics.px(12.5)
            font.weight: Font.DemiBold
        }
        GooseIcon {
            anchors.verticalCenter: parent.verticalCenter
            name: "x"
            size: GooseMetrics.px(12)
            stroke: 2.4
            color: Style.focus
        }
    }
}
