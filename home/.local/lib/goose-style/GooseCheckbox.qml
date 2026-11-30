import QtQuick
import QtQuick.Controls

// 16px checkbox: a sunken box with a lineControl edge (3:1 on any surface).
// Checked or partially checked fills with the accent and draws a check or a
// dash. Optional text and description sit to the right; the box aligns with
// the first text line.
CheckBox {
    id: control

    property string description: ""
    property string previewState: ""        // "" | "hover" | "pressed" | "focus"

    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool pressActive: enabled && (pressed || previewState === "pressed")
    readonly property bool focusActive: visualFocus || previewState === "focus"
    readonly property bool marked: checkState !== Qt.Unchecked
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
        radius: Theme.radiusXs
        color: control.marked
               ? (control.pressActive ? Theme.accentPressed : control.hoverActive ? Theme.accentHover : Theme.accent)
               : Theme.sunken
        border.width: control.marked ? 0 : Theme.hairline
        border.color: control.hoverActive ? Theme.lineHoverStrong : Theme.lineControl

        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }

        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            visible: !control.marked
            color: control.pressActive ? Theme.pressTint : control.hoverActive ? Theme.hoverTint : Theme.clear
        }

        GooseIcon {
            x: Math.round((parent.width - width) / 2)
            y: Math.round((parent.height - height) / 2)
            visible: control.marked
            name: control.checkState === Qt.PartiallyChecked ? "minus" : "check"
            size: GooseMetrics.px(12)
            stroke: 3.5
            color: Theme.textOnAccent
        }

        GooseFocusRing {
            radius: Theme.radiusXs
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
