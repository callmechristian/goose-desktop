import QtQuick
import QtQuick.Controls

// Single-line input: a sunken well with a lineStrong hairline.
//   size: "sm" 28 | "md" 34 | "lg" 40 (matches buttons and selects)
// leadingIconName (alias iconName, as on buttons and selects) adds an icon
// inside the left edge. error turns the edge danger; errorText adds a caption
// below (the control grows, the field keeps its height). Editing shows an
// accentLine edge; keyboard focus adds the focus ring. mono uses Theme.mono.
// The right-click edit menu (GooseEditMenu) is built in; set editMenu: false
// to supply your own. trailingWidth reserves room at the right for children
// you add (see GooseSearchField).
TextField {
    id: control

    property string size: "md"
    property string leadingIconName: ""
    property alias iconName: control.leadingIconName
    property alias placeholder: control.placeholderText
    property bool error: false
    property string errorText: ""
    property bool mono: false
    property bool editMenu: true
    property int trailingWidth: 0
    property string previewState: ""        // "" | "hover" | "focus"

    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool editing: activeFocus || previewState === "focus"
    // Text inputs have no visualFocus; keyboard focus is a Tab/Backtab/Shortcut focus reason.
    readonly property bool focusActive: previewState === "focus" || (activeFocus
        && [Qt.TabFocusReason, Qt.BacktabFocusReason, Qt.ShortcutFocusReason].includes(focusReason))
    readonly property int controlHeight: Theme.controlHeight(size)
    readonly property int cornerRadius: Theme.controlRadius(size)
    readonly property int sidePadding: size === "sm" ? GooseMetrics.px(10) : Theme.s3
    readonly property int iconSize: Theme.controlIcon(size)
    readonly property bool showErrorText: error && errorText.length > 0
    readonly property int errorBlock: showErrorText ? errorRow.height + GooseMetrics.px(6) : 0

    implicitWidth: GooseMetrics.px(240)
    implicitHeight: controlHeight + errorBlock
    leftPadding: leadingIconName.length ? sidePadding - GooseMetrics.px(2) + iconSize + Theme.s2 : sidePadding
    rightPadding: sidePadding + trailingWidth
    topPadding: 0
    bottomPadding: errorBlock
    bottomInset: errorBlock
    verticalAlignment: TextInput.AlignVCenter
    hoverEnabled: true
    selectByMouse: true
    opacity: enabled ? 1 : Theme.disabledOpacity

    color: Theme.text
    placeholderTextColor: Theme.textSubtle
    selectionColor: Theme.selection
    selectedTextColor: Theme.text
    font.family: mono ? Theme.mono : Theme.font
    font.pixelSize: Theme.controlFont(size)

    Accessible.description: showErrorText ? errorText : ""

    // setText() parks the cursor at the end; an unfocused field shows the start.
    onTextChanged: if (!activeFocus) cursorPosition = 0
    Component.onCompleted: if (!activeFocus) cursorPosition = 0

    background: Rectangle {
        implicitWidth: GooseMetrics.px(240)
        implicitHeight: control.controlHeight
        radius: control.cornerRadius
        color: Theme.sunken
        border.width: Theme.hairline
        // Keyboard focus is shown by the ring alone (no second Ember outline).
        border.color: control.error ? Theme.danger
                    : control.focusActive ? Theme.lineHover
                    : control.editing ? Theme.accentLine
                    : control.hoverActive ? Theme.lineHover
                    : Theme.lineStrong

        Behavior on border.color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }
    }

    GooseIcon {
        visible: control.leadingIconName.length > 0
        x: control.sidePadding - GooseMetrics.px(2)
        y: Math.round((control.controlHeight - height) / 2)
        name: control.leadingIconName
        size: control.iconSize
        stroke: Theme.iconStroke
        color: control.editing ? Theme.textMuted : Theme.textSubtle
    }

    Row {
        id: errorRow
        visible: control.showErrorText
        y: control.controlHeight + GooseMetrics.px(6)
        x: GooseMetrics.px(2)
        width: control.width - x
        spacing: GooseMetrics.px(6)

        GooseIcon {
            id: errorIcon
            y: Math.round((errorLabel.implicitHeight - height) / 2)
            name: "circle-alert"
            size: Theme.iconXs - GooseMetrics.px(1)
            stroke: Theme.iconStroke
            color: Theme.danger
        }
        Text {
            id: errorLabel
            width: errorRow.width - errorIcon.width - errorRow.spacing
            text: control.errorText
            textFormat: Text.PlainText
            color: Theme.danger
            font.family: Theme.font
            font.pixelSize: Theme.fontCaption
            wrapMode: Text.Wrap
        }
    }

    // The built-in edit menu steps aside for editMenu: false or for a surface's own
    // GooseEditMenu on this editor (a leftover nested one keeps working).
    readonly property bool hasOwnEditMenu: {
        const kids = control.children
        for (let i = 0; i < kids.length; ++i) {
            if (kids[i] !== builtinEditMenu && kids[i].isGooseEditMenu === true && kids[i].editor === control)
                return true
        }
        return false
    }
    GooseEditMenu {
        id: builtinEditMenu
        editor: control
        visible: enabled
        enabled: control.editMenu && !control.hasOwnEditMenu
    }

    GooseFocusRing {
        target: control.background
        radius: control.cornerRadius
        shown: control.focusActive
    }
}
