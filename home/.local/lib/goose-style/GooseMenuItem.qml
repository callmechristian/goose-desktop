import QtQuick
import QtQuick.Controls

// A 32px menu row: icon (16, muted until highlighted), label, and a right-aligned
// shortcut in textSubtle. destructive tints the row danger; disabled rows fade
// to 40%. Checkable rows show a check; submenu rows a chevron.
// note: true makes an information row: why an action below is unavailable ("Part of the system").
// It is not interactive (disabled, so the highlight and the arrow keys skip it) yet stays readable:
// fontSmall textMuted text and icon at full strength, wrapping to two lines. Put it first, then a
// GooseMenuSeparator, then the actions it explains.
// A menu has one highlight: in a Menu the row is lit while it is the menu's current
// item, which the pointer and the arrow keys both move, so the row under a resting
// pointer goes dark once the keys move on and Enter acts on the lit row.
MenuItem {
    id: item

    property string shortcutText: ""
    property string iconName: "app-window"
    readonly property bool hasIcon: iconName.length > 0
    property bool destructive: false
    property bool note: false               // an information row: not interactive, readable
    property string previewState: ""        // "" | "hover" | "pressed" (galleries)
    readonly property bool active: enabled && ((menu ? highlighted : highlighted || hovered) || previewState.length > 0)
    readonly property color foreground: destructive ? Theme.danger : Theme.text
    readonly property string trailingIcon: subMenu ? "chevron-right" : checkable && checked ? "check" : ""

    enabled: !note
    implicitHeight: note ? Math.max(GooseMetrics.compactRow, contentItem.implicitHeight + 2 * Theme.s2)
                         : GooseMetrics.compactRow
    height: visible ? implicitHeight : 0
    leftPadding: Theme.s2
    rightPadding: Theme.s2 + Theme.space(0.5)
    spacing: Theme.s2 + Theme.space(0.5)
    font.family: Theme.font
    font.pixelSize: Theme.fontBody
    Accessible.name: text

    indicator: Item {}
    arrow: Item {}

    contentItem: Item {
        implicitWidth: (item.hasIcon ? Theme.iconSm + item.spacing : 0) + label.implicitWidth
                       + (shortcut.text.length > 0 ? Theme.s6 + shortcut.implicitWidth : 0)
                       + (item.trailingIcon.length > 0 ? Theme.s3 + Theme.iconSm : 0)
        implicitHeight: Math.max(label.implicitHeight, Theme.iconSm)
        opacity: item.enabled || item.note ? 1 : Theme.disabledOpacity

        GooseIcon {
            id: actionIcon
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            visible: item.hasIcon
            name: item.iconName
            size: Theme.iconSm
            stroke: Theme.iconStroke
            color: item.destructive ? Theme.danger : item.active && !item.note ? Theme.text : Theme.textMuted
        }
        Text {
            id: label
            anchors.left: parent.left
            anchors.leftMargin: item.hasIcon ? Theme.iconSm + item.spacing : 0
            anchors.right: trailing.left
            anchors.rightMargin: trailing.width > 0 ? Theme.s3 : 0
            anchors.verticalCenter: parent.verticalCenter
            text: item.text
            textFormat: Text.PlainText
            font.family: item.font.family
            font.pixelSize: item.note ? Theme.fontSmall : item.font.pixelSize
            font.weight: item.font.weight
            wrapMode: item.note ? Text.Wrap : Text.NoWrap
            maximumLineCount: item.note ? 2 : 1
            elide: Text.ElideRight
            color: item.note ? Theme.textMuted : item.foreground
        }
        Row {
            id: trailing
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.s2
            Text {
                id: shortcut
                visible: text.length > 0
                anchors.verticalCenter: parent.verticalCenter
                text: item.shortcutText
                textFormat: Text.PlainText
                font.family: Theme.font
                font.pixelSize: Theme.fontCaption
                color: Theme.textSubtle
            }
            GooseIcon {
                visible: item.trailingIcon.length > 0
                anchors.verticalCenter: parent.verticalCenter
                name: item.trailingIcon
                size: Theme.iconSm
                stroke: Theme.iconStroke
                color: item.checked && !item.subMenu ? Theme.accentText : Theme.textSubtle
            }
        }
    }

    background: Rectangle {
        implicitWidth: GooseMetrics.px(200)
        implicitHeight: GooseMetrics.compactRow
        radius: Theme.radiusSm
        color: !item.enabled ? Theme.clear
             : item.down || item.previewState === "pressed" ? Theme.pressTint
             : item.active ? Theme.hoverTint : Theme.clear
        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }
    }
}
