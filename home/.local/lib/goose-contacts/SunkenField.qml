import QtQuick
import QtQuick.Controls
import "GooseStyle.js" as Style

// The editors' text field: a sunken well with a hairline, Ember on focus (the same field FieldEditor always used).
TextField {
    id: field
    property bool invalid: false
    property string iconName: ""
    implicitHeight: GooseMetrics.px(38)
    leftPadding: iconName.length ? GooseMetrics.px(36) : GooseMetrics.px(10)
    placeholderTextColor: Style.subtle
    color: Style.text
    font.family: Style.font
    font.pixelSize: GooseMetrics.fontBody
    selectByMouse: true
    background: Rectangle {
        color: "#0E1012"
        radius: GooseMetrics.controlRadius
        border.width: GooseMetrics.border
        border.color: field.invalid ? Style.red : field.activeFocus ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
    }
    PIcon {
        visible: field.iconName.length > 0
        name: field.iconName
        size: GooseMetrics.px(16)
        stroke: 1.75
        color: Style.subtle
        anchors { left: parent.left; leftMargin: GooseMetrics.px(12); verticalCenter: parent.verticalCenter }
    }
}
