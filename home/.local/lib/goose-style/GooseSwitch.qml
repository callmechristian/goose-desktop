import QtQuick
import QtQuick.Controls

// On/off switch: a 36x20 pill track (accent when on), a thumb that slides
// over Theme.durBase. Bare, it is just the track (put it in a row's trailing
// slot and give it an Accessible.name). With text (and an optional
// description) it becomes a setting line: label on the left, switch on the
// right edge, the whole line clickable.
Switch {
    id: control

    property string description: ""
    property string previewState: ""        // "" | "hover" | "pressed" | "focus"

    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool pressActive: enabled && (pressed || previewState === "pressed")
    readonly property bool focusActive: visualFocus || previewState === "focus"
    readonly property bool hasLabel: text.length > 0 || description.length > 0
    readonly property int trackWidth: GooseMetrics.px(36)
    readonly property int trackHeight: GooseMetrics.px(20)
    readonly property int thumbInset: GooseMetrics.px(2)

    // Natural label width; long descriptions wrap instead of widening the line.
    readonly property real labelWidth: Math.max(title.implicitWidth, Math.min(detail.implicitWidth, GooseMetrics.px(360)))

    implicitWidth: hasLabel ? Math.ceil(labelWidth) + spacing + trackWidth : trackWidth
    implicitHeight: hasLabel ? Math.max(trackHeight, labels.height) : trackHeight
    padding: 0
    spacing: Theme.s4
    hoverEnabled: true
    opacity: enabled ? 1 : Theme.disabledOpacity
    font.family: Theme.font
    font.pixelSize: Theme.fontBody

    Accessible.description: description

    indicator: Item {
        x: control.hasLabel ? control.width - width : 0
        y: Math.round((control.height - height) / 2)
        implicitWidth: control.trackWidth
        implicitHeight: control.trackHeight

        Rectangle {
            id: track
            anchors.fill: parent
            radius: height / 2
            color: control.checked
                   ? (control.pressActive ? Theme.accentPressed : control.hoverActive ? Theme.accentHover : Theme.accent)
                   : (control.pressActive ? Theme.controlPressed : control.hoverActive ? Theme.controlHover : Theme.control)
            border.width: control.checked ? 0 : Theme.hairline
            border.color: Theme.lineStrong

            Behavior on color {
                enabled: Theme.motion
                ColorAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
        }

        // The thumb stretches a little while pressed, towards the travel side.
        Rectangle {
            id: thumb
            readonly property int rest: control.trackHeight - 2 * control.thumbInset
            width: rest + (control.pressActive ? GooseMetrics.px(4) : 0)
            height: rest
            radius: height / 2
            y: control.thumbInset
            x: control.checked ? parent.width - width - control.thumbInset : control.thumbInset
            color: control.checked ? Theme.text : Theme.textMuted

            Behavior on x {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
            Behavior on width {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durFast; easing.type: Theme.easeStandard }
            }
            Behavior on color {
                enabled: Theme.motion
                ColorAnimation { duration: Theme.durBase }
            }
        }

        GooseFocusRing {
            target: track
            radius: track.radius
            shown: control.focusActive
        }
    }

    contentItem: Item {
        Column {
            id: labels
            visible: control.hasLabel
            width: Math.max(0, control.width - control.trackWidth - control.spacing)
            y: Math.round((parent.height - height) / 2)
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
