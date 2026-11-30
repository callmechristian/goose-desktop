import QtQuick
import QtQuick.Controls
import "Style.js" as Style
TextField {
    id: field
    property color accentColor: Style.accent
    property string fontFamily: Style.font
    implicitHeight: 40
    color: Style.text
    placeholderTextColor: Style.quiet
    selectionColor: accentColor
    selectedTextColor: Style.background
    font.family: fontFamily
    font.pixelSize: 14
    leftPadding: 12; rightPadding: 12
    background: Rectangle { radius: 6; color: Style.background; border.color: field.activeFocus ? field.accentColor : Style.border }
}
