import QtQuick
import QtQuick.Controls

// 16px radio: a sunken circle with a lineControl edge (3:1 on any surface).
// Checked fills with the accent around a dark centre dot. Text and
// description as in GooseCheckbox.
// Radios in the same parent are exclusive (ButtonGroup for anything else).
RadioButton {
    id: control

    property string description: ""
    property string previewState: ""        // "" | "hover" | "pressed" | "focus"

    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool pressActive: enabled && (pressed || previewState === "pressed")
    readonly property bool focusActive: visualFocus || previewState === "focus"
    readonly property bool hasLabel: text.length > 0 || description.length > 0
    readonly property int box: GooseMetrics.px(16)
    readonly property real labelWidth: Math.max(title.implicitWidth, Math.min(detail.implicitWidth, GooseMetrics.px(360)))

    implicitWidth: hasLabel ? box + spacing + Math.ceil(labelWidth) : box
    implicitHeight: hasLabel ? Math.max(box, labels.height) : box
    padding: 0
    spacing: Theme.s2 + GooseMetrics.px(2)
    hoverEnabled: true
    opacity: enabled ? 1 : Theme.disabledOpacity
    font.family: Theme.font
    font.pixelSize: Theme.fontBody

    Accessible.description: description

    indicator: Rectangle {
        x: 0
        y: control.hasLabel ? Math.round((title.implicitHeight - height) / 2)
                            : Math.round((control.height - height) / 2)
        implicitWidth: control.box
        implicitHeight: control.box
        radius: width / 2
        color: control.checked
               ? (control.pressActive ? Theme.accentPressed : control.hoverActive ? Theme.accentHover : Theme.accent)
               : Theme.sunken
        border.width: control.checked ? 0 : Theme.hairline
        border.color: control.hoverActive ? Theme.lineHoverStrong : Theme.lineControl

        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }

        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            visible: !control.checked
            color: control.pressActive ? Theme.pressTint : control.hoverActive ? Theme.hoverTint : Theme.clear
        }

        Rectangle {
            readonly property int dot: GooseMetrics.px(6)
            x: (parent.width - dot) / 2
            y: (parent.height - dot) / 2
            width: dot
            height: dot
            radius: dot / 2
            visible: control.checked
            color: Theme.textOnAccent
        }

        GooseFocusRing {
            radius: width / 2
            shown: control.focusActive
        }
    }

    contentItem: Item {
        Column {
            id: labels
            visible: control.hasLabel
            x: control.box + control.spacing - control.leftPadding
            width: Math.max(0, control.width - control.box - control.spacing)
            spacing: GooseMetrics.px(2)

            Text {
                id: title
                width: parent.width
                visible: control.text.length > 0
                text: control.text
                textFormat: Text.PlainText
                color: Theme.text
                font: control.font
                elide: Text.ElideRight
            }
            Text {
                id: detail
                width: parent.width
                visible: control.description.length > 0
                text: control.description
                textFormat: Text.PlainText
                color: Theme.textMuted
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
                wrapMode: Text.Wrap
                lineHeight: 1.1
            }
        }
    }
}
