import QtQuick
import "GooseStyle.js" as Style
import "PStyle.js" as P

// A small header toggle of a panel ("5 y", "All" on the life timeline): same size and look as the panel's action button, lit in
// the Ember accent while it is the active choice.
Rectangle {
    id: button
    property string label: ""
    property string icon: ""
    property bool active: false
    signal clicked()
    implicitHeight: GooseMetrics.px(24)
    implicitWidth: row.implicitWidth + GooseMetrics.px(18)
    radius: GooseMetrics.px(7)
    color: area.containsMouse ? P.controlHover : active ? P.accentSoft : P.control
    border.width: GooseMetrics.border
    border.color: active ? P.accentLine : P.line
    Row {
        id: row
        anchors.centerIn: parent
        spacing: GooseMetrics.px(5)
        PIcon { visible: button.icon.length > 0; anchors.verticalCenter: parent.verticalCenter; name: button.icon; size: GooseMetrics.px(12); stroke: 2.2; color: button.active ? P.accentText : P.muted }
        Text { anchors.verticalCenter: parent.verticalCenter; text: button.label; color: button.active ? P.accentText : P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(11); font.weight: Font.DemiBold }
    }
    MouseArea { id: area; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: button.clicked() }
}
