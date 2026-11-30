import QtQuick
import QtQuick.Controls

// Horizontal slider: a 4px track with an accent fill and a 16px thumb. The
// thumb gets a soft halo under the pointer and while dragging, and the focus
// ring for keyboard focus. Everything else is the Slider API (from, to,
// value, stepSize, live, pressed, moved()).
//   iconName / trailingIconName: icons at the ends (e.g. volume-1 / volume-2)
//   showValue + valueText: a right-aligned tabular label (default: rounded
//   value); valueWidth reserves its room so the track never jumps.
//   fillColor (Theme.accent): the filled part of the track and the drag halo.
//   muted: the fill turns textSubtle at full opacity, for a level that is kept
//   but not heard (a muted volume); the slider stays fully usable.
Slider {
    id: control

    property string iconName: ""
    property string trailingIconName: ""
    property bool showValue: false
    property string valueText: String(Math.round(value))
    property int valueWidth: GooseMetrics.px(36)
    property color fillColor: Theme.accent
    property bool muted: false
    property string previewState: ""        // "" | "hover" | "pressed" | "focus"

    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool pressActive: enabled && (pressed || previewState === "pressed")
    readonly property bool focusActive: visualFocus || previewState === "focus"
    readonly property int thumbSize: GooseMetrics.px(16)
    readonly property int trackHeight: GooseMetrics.px(4)
    readonly property int iconSize: Theme.iconSm
    readonly property int gap: Theme.s3
    readonly property color shownFill: muted ? Theme.textSubtle : fillColor

    implicitWidth: GooseMetrics.px(240)
    implicitHeight: Theme.controlSm
    leftPadding: iconName.length ? iconSize + gap : 0
    rightPadding: (trailingIconName.length ? gap + iconSize : 0) + (showValue ? gap + valueWidth : 0)
    topPadding: 0
    bottomPadding: 0
    hoverEnabled: true
    opacity: enabled ? 1 : Theme.disabledOpacity
    Accessible.description: showValue ? valueText : ""

    background: Item {
        x: control.leftPadding
        y: control.topPadding
        width: control.availableWidth
        height: control.availableHeight

        Rectangle {
            id: track
            y: Math.round((parent.height - height) / 2)
            width: parent.width
            height: control.trackHeight
            radius: height / 2
            color: Theme.lineStrong
        }
        Rectangle {
            y: track.y
            height: track.height
            radius: track.radius
            width: Math.max(height, control.handle.x - control.leftPadding + control.thumbSize / 2)
            visible: control.visualPosition > 0
            color: control.shownFill
        }
    }

    handle: Rectangle {
        x: control.leftPadding + Math.round(control.visualPosition * (control.availableWidth - width))
        y: control.topPadding + Math.round((control.availableHeight - height) / 2)
        implicitWidth: control.thumbSize
        implicitHeight: control.thumbSize
        radius: width / 2
        color: Theme.text
        border.width: Theme.hairline
        border.color: Theme.lineInverse

        // Halo: neutral under the pointer, the fill colour while dragging.
        Rectangle {
            readonly property int reach: control.pressActive ? GooseMetrics.px(5) : GooseMetrics.px(4)
            z: -1
            x: -reach
            y: -reach
            width: parent.width + 2 * reach
            height: width
            radius: width / 2
            visible: control.hoverActive || control.pressActive
            color: control.pressActive ? Theme.alpha(control.shownFill, 0.24) : Theme.alpha(Theme.text, 0.1)
        }

        GooseFocusRing {
            radius: width / 2
            shown: control.focusActive
        }
    }

    // The end icons swallow presses so a click on them does not jump the value.
    GooseIcon {
        visible: control.iconName.length > 0
        x: 0
        y: Math.round((control.height - height) / 2)
        name: control.iconName
        size: control.iconSize
        stroke: Theme.iconStroke
        color: Theme.textMuted

        MouseArea { anchors.fill: parent }
    }
    GooseIcon {
        visible: control.trailingIconName.length > 0
        x: control.leftPadding + control.availableWidth + control.gap
        y: Math.round((control.height - height) / 2)
        name: control.trailingIconName
        size: control.iconSize
        stroke: Theme.iconStroke
        color: Theme.textMuted

        MouseArea { anchors.fill: parent }
    }
    Text {
        visible: control.showValue
        x: control.width - width
        width: control.valueWidth
        height: control.height
        text: control.valueText
        textFormat: Text.PlainText
        color: Theme.textMuted
        font.family: Theme.font
        font.pixelSize: Theme.fontSmall
        font.features: { "tnum": 1 }
        horizontalAlignment: Text.AlignRight
        verticalAlignment: Text.AlignVCenter

        MouseArea { anchors.fill: parent }
    }
}
