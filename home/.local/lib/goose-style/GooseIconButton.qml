import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// Square icon-only button.
//   variant: "ghost" (default) | "secondary" | "primary" | "outline" | "danger"
//   size:    "sm" 28 | "md" 34 | "lg" 40
// hint is the tooltip and the accessible name (set it: the icon alone is not
// a name). selected (or checked when checkable) shows accentSoft + accentText.
// badge shows a small count ("3", "9+"); badgeDot a plain dot. flushStart (in a
// layout) puts the icon box on the content edge, as on GooseButton. round
// makes it a circle (fill, hover and press tints and the focus ring), for
// floating or terminal actions: the composer's send and stop, jump to latest.
// Space, Return and Enter activate.
//     GooseIconButton { iconName: "arrow-up"; hint: "Send"; variant: "primary"; round: true }
Button {
    id: control

    property string iconName: ""
    property string hint: ""
    property string variant: "ghost"
    property string size: "md"
    property bool selected: checkable && checked
    property bool busy: false
    property string badge: ""
    property bool badgeDot: false
    property string badgeTone: "accent"     // Theme.tone() name
    property int iconSize: size === "sm" ? Theme.iconSm : size === "lg" ? Theme.iconLg : Theme.iconMd
    property bool flushStart: false
    property bool round: false              // circular fill, tints and focus ring
    property string previewState: ""        // "" | "hover" | "pressed" | "focus"

    readonly property bool interactive: enabled && !busy
    readonly property bool hoverActive: interactive && (hovered || previewState === "hover")
    readonly property bool pressActive: interactive && (down || previewState === "pressed")
    readonly property bool focusActive: visualFocus || previewState === "focus"
    readonly property int controlHeight: Theme.controlHeight(size)
    // A round button is a circle when square (a pill otherwise).
    readonly property real cornerRadius: round ? Math.min(width, height) / 2 : Theme.controlRadius(size)
    readonly property real leadInset: Math.round((controlHeight - iconSize) / 2)   // edge to the icon box

    readonly property color fillColor: {
        if (variant === "primary")
            return pressActive ? Theme.accentPressed : hoverActive ? Theme.accentHover : Theme.accent
        if (variant === "danger")
            return pressActive ? Theme.dangerPressed : hoverActive ? Theme.danger : Theme.dangerSoft
        if (selected)
            return Theme.accentSoft
        if (variant === "secondary")
            return pressActive ? Theme.controlPressed : hoverActive ? Theme.controlHover : Theme.control
        return pressActive ? Theme.pressTint : hoverActive ? Theme.hoverTint : Theme.clear
    }
    // Ghost icons rest muted and brighten under the pointer.
    readonly property color inkColor: {
        if (variant === "primary")
            return Theme.textOnAccent
        if (variant === "danger")
            return hoverActive || pressActive ? Theme.textOnAccent : Theme.danger
        if (selected)
            return Theme.accentText
        if (variant === "ghost")
            return hoverActive || pressActive ? Theme.text : Theme.textMuted
        return Theme.text
    }

    implicitWidth: controlHeight
    implicitHeight: controlHeight
    padding: 0
    hoverEnabled: true
    opacity: enabled ? 1 : Theme.disabledOpacity
    display: AbstractButton.IconOnly
    Layout.leftMargin: flushStart ? -leadInset : 0

    Accessible.name: hint.length ? hint : text.length ? text : iconName
    Accessible.description: busy ? "Working" : badge.length > 0 ? badge : badgeDot ? "New activity" : ""
    Accessible.selected: selected

    // Return and Enter click and are consumed (see GooseButton).
    Keys.onReturnPressed: event => {
        event.accepted = true
        if (control.interactive)
            control.click()
    }
    Keys.onEnterPressed: event => {
        event.accepted = true
        if (control.interactive)
            control.click()
    }
    Keys.onPressed: event => {
        if (busy && [Qt.Key_Space, Qt.Key_Return, Qt.Key_Enter, Qt.Key_Select].includes(event.key))
            event.accepted = true
    }
    Keys.onReleased: event => {
        if (busy && [Qt.Key_Space, Qt.Key_Return, Qt.Key_Enter, Qt.Key_Select].includes(event.key))
            event.accepted = true
    }

    contentItem: Item {
        GooseIcon {
            x: Math.round((parent.width - width) / 2)
            y: Math.round((parent.height - height) / 2)
            visible: !control.busy
            name: control.iconName
            size: control.iconSize
            stroke: Theme.iconStroke
            color: control.inkColor
        }
        Loader {
            x: Math.round((parent.width - width) / 2)
            y: Math.round((parent.height - height) / 2)
            active: control.busy
            sourceComponent: GooseSpinner {
                size: Math.min(control.iconSize, Theme.iconLg)
                color: control.inkColor
            }
        }
    }

    background: Rectangle {
        implicitWidth: control.controlHeight
        implicitHeight: control.controlHeight
        radius: control.cornerRadius
        color: control.fillColor
        border.width: control.variant === "outline" ? Theme.hairline : 0
        border.color: control.selected ? Theme.accentLine : Theme.lineStrong

        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }

        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            visible: control.selected && control.variant !== "primary" && control.variant !== "danger"
            color: control.pressActive ? Theme.pressTint : control.hoverActive ? Theme.hoverTint : Theme.clear
        }
    }

    // Count badge or dot, tucked into the top-right corner (on a round button,
    // centred on the rim at 45 degrees, where the corner would be).
    Rectangle {
        id: badgeShape
        readonly property bool dot: control.badgeDot && control.badge.length === 0
        readonly property real rimX: control.width / 2 + control.cornerRadius * Math.SQRT1_2
        readonly property real rimY: control.height / 2 - control.cornerRadius * Math.SQRT1_2
        visible: control.badge.length > 0 || control.badgeDot
        height: dot ? GooseMetrics.px(8) : GooseMetrics.px(16)
        width: dot ? height : Math.max(height, badgeLabel.implicitWidth + GooseMetrics.px(8))
        radius: height / 2
        // A count grows to the left from a fixed right edge, as in the square case.
        x: control.round ? (dot ? Math.round(rimX - width / 2 - GooseMetrics.px(1)) : Math.round(rimX + height / 2 - width))
           : dot ? control.width - width - GooseMetrics.px(5) : control.width - width + GooseMetrics.px(3)
        y: control.round ? Math.round(rimY - height / 2 + (dot ? GooseMetrics.px(1) : 0))
           : dot ? GooseMetrics.px(5) : -GooseMetrics.px(3)
        z: 2
        color: Theme.tone(control.badgeTone)

        Text {
            id: badgeLabel
            visible: !badgeShape.dot
            x: Math.round((parent.width - implicitWidth) / 2)
            y: Math.round((parent.height - implicitHeight) / 2)
            text: control.badge
            textFormat: Text.PlainText
            color: Theme.textOnAccent
            font.family: Theme.font
            font.pixelSize: Theme.fontMicro
            font.weight: Theme.weightSemibold
            font.features: { "tnum": 1 }
        }
    }

    MouseArea {
        anchors.fill: parent
        enabled: control.busy
        acceptedButtons: Qt.AllButtons
    }

    Loader {
        active: control.hint.length > 0 && control.hovered && !control.pressed
        sourceComponent: GooseToolTip {
            parent: control
            text: control.hint
            visible: true
        }
    }

    GooseFocusRing {
        target: control
        radius: control.cornerRadius
        shown: control.focusActive
    }
}
