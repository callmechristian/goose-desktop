import QtQuick
import QtQuick.Controls
import "icons" as Icons
import "Style.js" as Style

Button {
    id: button
    property color accentColor: Style.accent
    property string fontFamily: Style.font
    property bool primary: false
    property bool quiet: false
    property bool danger: false
    property string tip: ""
    property string iconName: ""
    property real iconSize: 18
    property color iconColor: foreground
    readonly property bool hasIcon: iconName.length > 0
    readonly property color foreground: primary ? Style.background : danger ? Style.danger : Style.text
    implicitHeight: 36
    implicitWidth: Math.max(36, contentItem.implicitWidth + (text.length > 1 ? 24 : 18))
    hoverEnabled: true
    opacity: enabled ? 1 : 0.4
    padding: 9
    Accessible.name: text || tip
    contentItem: Item {
        id: content
        implicitWidth: (button.text.length ? caption.implicitWidth : 0) + (button.hasIcon ? button.iconSize : 0) + (button.hasIcon && button.text.length ? 8 : 0)
        implicitHeight: Math.max(caption.implicitHeight, button.hasIcon ? button.iconSize : 0)
        Row {
            anchors.centerIn: parent
            spacing: button.hasIcon && button.text.length ? 8 : 0
            Icons.GooseIcon { name: button.iconName; size: button.iconSize; color: button.iconColor; visible: button.hasIcon; anchors.verticalCenter: parent.verticalCenter }
            Text {
                id: caption
                text: button.text; color: button.foreground; visible: button.text.length > 0
                font.family: button.fontFamily; font.pixelSize: 13; font.weight: button.primary ? Font.DemiBold : Font.Normal
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }
    background: Rectangle {
        radius: 6; color: button.primary ? (button.down ? Qt.darker(button.accentColor, 1.1) : button.accentColor)
            : button.down ? "#2B3033" : button.hovered ? Style.raised : button.quiet ? "transparent" : Style.surface
        border.width: button.primary || button.quiet ? 0 : 1
        border.color: button.activeFocus ? button.accentColor : Style.border
    }
    ToolTip.visible: hovered && tip.length > 0
    ToolTip.text: tip
    ToolTip.delay: 600
}
