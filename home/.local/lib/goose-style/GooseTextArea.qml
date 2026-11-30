import QtQuick
import QtQuick.Controls

// Multi-line input with the GooseTextField look: sunken well, lineStrong
// hairline, accentLine edge while editing, focus ring for keyboard focus.
// minimumLines sets the resting height (a one-line area matches a md field).
// error / errorText / mono / editMenu behave as in GooseTextField. For long
// text, put it in a ScrollView; the well then becomes the view's background
// and the focus ring draws just inside it (the view clips).
TextArea {
    id: control

    property alias placeholder: control.placeholderText
    property bool error: false
    property string errorText: ""
    property bool mono: false
    property bool editMenu: true
    property int minimumLines: 3
    property string previewState: ""        // "" | "hover" | "focus"

    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool editing: activeFocus || previewState === "focus"
    // Text inputs have no visualFocus; keyboard focus is a Tab/Backtab/Shortcut focus reason.
    readonly property bool focusActive: previewState === "focus" || (activeFocus
        && [Qt.TabFocusReason, Qt.BacktabFocusReason, Qt.ShortcutFocusReason].includes(focusReason))
    readonly property bool showErrorText: error && errorText.length > 0
    readonly property int errorBlock: showErrorText ? errorRow.height + GooseMetrics.px(6) : 0
    readonly property int lineHeight: Math.ceil(metrics.height)
    readonly property int verticalPadding: Math.max(Theme.s1, Math.round((Theme.controlMd - lineHeight) / 2))

    implicitWidth: GooseMetrics.px(320)
    leftPadding: Theme.s3
    rightPadding: Theme.s3
    topPadding: verticalPadding
    bottomPadding: verticalPadding + errorBlock
    bottomInset: errorBlock
    hoverEnabled: true
    selectByMouse: true
    wrapMode: TextEdit.Wrap
    opacity: enabled ? 1 : Theme.disabledOpacity

    color: Theme.text
    placeholderTextColor: "transparent"     // drawn below, wrapped instead of elided
    selectionColor: Theme.selection
    selectedTextColor: Theme.text
    font.family: mono ? Theme.mono : Theme.font
    font.pixelSize: Theme.fontBody

    Accessible.description: showErrorText ? errorText : ""

    FontMetrics {
        id: metrics
        font: control.font
    }

    background: Rectangle {
        implicitWidth: GooseMetrics.px(320)
        implicitHeight: Math.max(1, control.minimumLines) * control.lineHeight + 2 * control.verticalPadding
        radius: Theme.radiusMd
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

    Text {
        x: control.leftPadding
        y: control.topPadding
        width: control.width - control.leftPadding - control.rightPadding
        height: control.height - control.topPadding - control.bottomPadding
        visible: control.length === 0 && control.preeditText.length === 0
        text: control.placeholderText
        textFormat: Text.PlainText
        color: Theme.textSubtle
        font: control.font
        wrapMode: Text.Wrap
        elide: Text.ElideRight
    }

    Row {
        id: errorRow
        visible: control.showErrorText
        y: control.height - control.errorBlock + GooseMetrics.px(6)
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

    // Inside a ScrollView the well moves into the view's clipping Flickable.
    // The ring stays the well's sibling (so its anchors stay valid) and draws
    // inset there, above the text, because the view clips anything outside.
    readonly property bool hostedInView: !!background && !!background.parent && background.parent !== control
    GooseFocusRing {
        parent: control.background && control.background.parent ? control.background.parent : control
        target: control.background
        radius: Theme.radiusMd
        offset: control.hostedInView ? -thickness : 2
        shown: control.focusActive
    }
}
