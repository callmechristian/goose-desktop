import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// Text button.
//   variant: "primary" (Ember fill; one per view) | "secondary" (default) |
//            "ghost" | "subtle" (ghost with textMuted ink that brightens
//            under the pointer, for quiet actions) | "outline" | "danger"
//   size:    "sm" 28 | "md" 34 | "lg" 40 (Theme.controlSm/Md/Lg)
// iconName / trailingIconName add Lucide icons around the label. busy swaps
// the content for a spinner, keeps the width and ignores activation.
// selected is the toggle look (accentSoft fill, accentText ink); it follows
// `checked` when the button is checkable. hint adds a hover tooltip and the
// accessible description (disabled controls get no hover, so no tooltip).
// display: AbstractButton.TextOnly hides the icons; IconOnly collapses to a
// square GooseIconButton look (its icon one step larger, ghost ink muted) with
// the label as the tooltip ("label · hint") and still the accessible name,
// so a toolbar can collapse its buttons without swapping components.
// The natural width follows what the button would show (text, icon names,
// display), never its children's visibility: a hidden button measures like a
// shown one, so `visible: row.width >= button.implicitWidth` cannot loop.
// flushStart pulls the button out by its leading padding (in a layout), so its
// icon or label sits on the content edge: for ghost actions that start a footer
// or toolbar. Space, Return and Enter activate.
Button {
    id: control

    property string variant: "secondary"
    property string size: "md"
    property string iconName: ""
    property string trailingIconName: ""
    property bool busy: false
    property bool selected: checkable && checked
    property string hint: ""
    property bool flushStart: false
    property string previewState: ""        // "" | "hover" | "pressed" | "focus" (static galleries)

    readonly property bool interactive: enabled && !busy
    readonly property bool hoverActive: interactive && (hovered || previewState === "hover")
    readonly property bool pressActive: interactive && (down || previewState === "pressed")
    readonly property bool focusActive: visualFocus || previewState === "focus"

    // What the button shows, from intent alone (see the header).
    readonly property bool iconOnly: display === AbstractButton.IconOnly
                                     && (iconName.length > 0 || trailingIconName.length > 0)
    readonly property bool textOnly: display === AbstractButton.TextOnly && text.length > 0
    readonly property bool hasLabel: text.length > 0 && !iconOnly
    readonly property bool hasLeadingIcon: iconName.length > 0 && !textOnly
    readonly property bool hasTrailingIcon: trailingIconName.length > 0 && !textOnly
                                            && !(iconOnly && iconName.length > 0)
    readonly property string tooltipText: iconOnly && text.length > 0
                                          ? (hint.length > 0 ? text + " · " + hint : text) : hint

    readonly property int controlHeight: Theme.controlHeight(size)
    readonly property int cornerRadius: Theme.controlRadius(size)
    // Icon-only buttons use one icon step larger, like GooseIconButton.
    readonly property int iconSize: iconOnly ? (size === "sm" ? Theme.iconSm : size === "lg" ? Theme.iconLg : Theme.iconMd)
                                             : Theme.controlIcon(size)
    readonly property int sidePadding: size === "sm" ? GooseMetrics.px(10) : size === "lg" ? Theme.s4 : GooseMetrics.px(14)
    // Icons carry ~2px of built-in whitespace, so the icon side gets a little less padding.
    readonly property int opticalTrim: GooseMetrics.px(2)
    readonly property int squarePadding: Math.round((controlHeight - iconSize) / 2)   // icon-only
    readonly property real leadInset: leftPadding           // button edge to its first icon or letter
    // Icons + label + the gaps between the parts that show. (`label` is null
    // when a surface replaces contentItem; its own implicitWidth applies then.)
    readonly property real naturalContentWidth: {
        const parts = (hasLeadingIcon ? 1 : 0) + (hasLabel ? 1 : 0) + (hasTrailingIcon ? 1 : 0)
        return (hasLeadingIcon ? iconSize : 0) + (hasLabel && label ? Math.ceil(label.implicitWidth) : 0)
               + (hasTrailingIcon ? iconSize : 0) + Math.max(0, parts - 1) * spacing
    }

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
    readonly property color inkColor: {
        if (variant === "primary")
            return Theme.textOnAccent
        if (variant === "danger")
            return hoverActive || pressActive ? Theme.textOnAccent : Theme.danger
        if (selected)
            return Theme.accentText
        // Quiet ink: subtle buttons and icon-only ghosts rest muted and brighten on hover.
        if (variant === "subtle" || (variant === "ghost" && iconOnly))
            return hoverActive || pressActive ? Theme.text : Theme.textMuted
        return Theme.text
    }

    implicitWidth: Math.max(controlHeight, implicitContentWidth + leftPadding + rightPadding)
    implicitHeight: controlHeight
    leftPadding: hasLabel ? sidePadding - (hasLeadingIcon ? opticalTrim : 0) : squarePadding
    rightPadding: hasLabel ? sidePadding - (hasTrailingIcon ? opticalTrim : 0) : squarePadding
    topPadding: 0
    bottomPadding: 0
    spacing: size === "sm" ? GooseMetrics.px(6) : Theme.s2
    hoverEnabled: true
    opacity: enabled ? 1 : Theme.disabledOpacity
    Layout.leftMargin: flushStart ? -leadInset : 0

    font.family: Theme.font
    font.pixelSize: Theme.controlFont(size)
    font.weight: Theme.weightMedium

    Accessible.name: text.length ? text : iconName
    Accessible.description: busy ? "Working" : hint
    Accessible.selected: selected

    // Qt maps only Space to buttons on Linux. Return and Enter click too, and are
    // consumed so they never reach an enclosing popup's submitted() (a focused
    // Cancel must not accept a dialog). While busy, keyboard activation is
    // swallowed and pointer input is caught by the MouseArea below.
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
        implicitWidth: control.naturalContentWidth
        implicitHeight: Math.max(label.implicitHeight, control.iconSize)

        // Children show by intent (explicit visibility), so the Row lays them out
        // the same whether or not the button is visible.
        Row {
            id: row
            x: Math.round((parent.width - width) / 2)
            height: parent.height
            width: Math.min(control.naturalContentWidth, parent.width)
            spacing: control.spacing
            opacity: control.busy ? 0 : 1

            GooseIcon {
                id: lead
                visible: control.hasLeadingIcon
                anchors.verticalCenter: parent.verticalCenter
                name: control.iconName
                size: control.iconSize
                stroke: Theme.iconStroke
                color: control.inkColor
            }
            Text {
                id: label
                visible: control.hasLabel
                width: Math.max(0, row.width - (control.hasLeadingIcon ? control.iconSize + row.spacing : 0)
                                - (control.hasTrailingIcon ? control.iconSize + row.spacing : 0))
                height: row.height
                text: control.text
                textFormat: Text.PlainText
                font: control.font
                color: control.inkColor
                elide: Text.ElideRight
                verticalAlignment: Text.AlignVCenter
                horizontalAlignment: Text.AlignHCenter
            }
            GooseIcon {
                id: trail
                visible: control.hasTrailingIcon
                anchors.verticalCenter: parent.verticalCenter
                name: control.trailingIconName
                size: control.iconSize
                stroke: Theme.iconStroke
                color: control.inkColor
            }
        }

        Loader {
            x: Math.round((parent.width - width) / 2)
            y: Math.round((parent.height - height) / 2)
            active: control.busy
            sourceComponent: GooseSpinner {
                size: control.iconSize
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

        // Hover/press over the translucent selected fill.
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            visible: control.selected && control.variant !== "primary" && control.variant !== "danger"
            color: control.pressActive ? Theme.pressTint : control.hoverActive ? Theme.hoverTint : Theme.clear
        }
    }

    MouseArea {
        anchors.fill: parent
        enabled: control.busy
        acceptedButtons: Qt.AllButtons
    }

    Loader {
        active: control.tooltipText.length > 0 && control.hovered && !control.pressed
        sourceComponent: GooseToolTip {
            parent: control
            text: control.tooltipText
            visible: true
        }
    }

    GooseFocusRing {
        target: control
        radius: control.cornerRadius
        shown: control.focusActive
    }
}
