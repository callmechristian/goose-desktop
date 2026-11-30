import QtQuick
import "GooseStyle.js" as Style

// A key cap: "1", "Enter", "B". `onAccent` for a cap on an Ember button.
Rectangle {
    id: cap
    property string label: ""
    property bool onAccent: false
    property bool active: false
    implicitWidth: Math.max(implicitHeight, capText.implicitWidth + GooseMetrics.px(10))
    implicitHeight: GooseMetrics.px(20)
    radius: GooseMetrics.px(4)
    color: onAccent ? Qt.rgba(0.102, 0.059, 0.031, 0.18) : active ? Style.accent : "#1F2326"
    border.width: GooseMetrics.border
    border.color: onAccent ? Qt.rgba(0.102, 0.059, 0.031, 0.3) : active ? "transparent" : Qt.rgba(0.933, 0.918, 0.894, 0.13)
    Text {
        id: capText
        anchors.centerIn: parent
        text: cap.label
        color: cap.onAccent ? "#1A0F08" : cap.active ? "#1A0F08" : Style.muted
        font.family: Style.mono
        font.pixelSize: GooseMetrics.px(11)
        font.weight: Font.DemiBold
    }
}
