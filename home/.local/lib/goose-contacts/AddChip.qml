import QtQuick
import "PStyle.js" as P

// A dashed "+ label" pill: an unknown thing the user can add. `hot` tints it in the Ember accent (the main call to action
// of a panel); the label and icon come from the field it stands for.
Item {
    id: chip
    property string label: "Add"
    property string iconName: "plus"
    property bool hot: false
    property bool small: false
    property bool solid: false
    property bool iconOnly: false
    signal clicked()
    implicitHeight: small ? GooseMetrics.px(26) : GooseMetrics.px(32)
    implicitWidth: iconOnly ? implicitHeight : row.implicitWidth + 2 * GooseMetrics.px(small ? 9 : 11)
    objectName: "addChip"
    Accessible.role: Accessible.Button
    Accessible.name: label
    Rectangle {
        anchors.fill: parent
        radius: height / 2
        visible: chip.solid
        color: area.containsMouse ? P.accentSoft : "transparent"
        border.width: GooseMetrics.border
        border.color: chip.hot ? P.accentLine : P.lineStrong
    }
    DashedRect {
        anchors.fill: parent
        visible: !chip.solid
        radius: height / 2
        dash: chip.hot ? P.accentLine : P.dashed
        fill: area.containsMouse ? (chip.hot ? P.accentSoft : P.rgba("#EEEAE4", 0.05)) : "transparent"
    }
    Row {
        id: row
        anchors.centerIn: parent
        spacing: GooseMetrics.px(5)
        PIcon { anchors.verticalCenter: parent.verticalCenter; name: chip.iconName; size: GooseMetrics.px(chip.small ? 11 : 12); stroke: 2.4; color: chip.hot ? P.accentText : P.subtle }
        Text {
            visible: !chip.iconOnly
            anchors.verticalCenter: parent.verticalCenter
            text: chip.label
            color: chip.hot ? P.accentText : P.subtle
            font.family: "Adwaita Sans"
            font.pixelSize: GooseMetrics.px(chip.small ? 11.5 : 12.5)
            font.weight: Font.DemiBold
        }
    }
    MouseArea {
        id: area
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: chip.clicked()
    }
}
