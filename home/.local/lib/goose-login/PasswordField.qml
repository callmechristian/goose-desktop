import QtQuick
import "goose-style"
import "MonumentLayout.js" as L

// The password field of the login and lock screens (MonumentLayout "field"): the kit's
// GoosePasswordField at "lg" on the bare canvas (Ember 60% edge while editing, lineControl at rest,
// danger after a wrong password and during a lockout; integer-pitch dots; no edit menu, no Shortcut)
// with a round "sm" submit button docked inside its right end (28 px at 286, 6).
// - The text is the shared AuthModel's: this field shows it and edits it, so every screen's field is
//   the same field and the one that holds keyboard focus types into it.
// - Submit: ghost and 40% while the field is empty, Ember once there is something to send, the Ember
//   disc with a 16 px textOnAccent spinner while checking (the dots stay, the caret hides). It takes
//   no focus; Enter submits. Its accessible name is submitName ("Sign in" or "Unlock"); it has no
//   tooltip (a tooltip is a popup window, which a lock surface cannot have).
// - A wrong answer shakes the field with its contents once (Shake, MonumentLayout's frames).
Item {
    id: root

    required property AuthModel auth
    property string submitName: "Sign in"
    property bool interactive: true             // false without the card or while it leaves: no clicks, no shake
    property string motionMode: Theme.motion ? Theme.motionMode : "off"
    property alias input: field
    property alias submitButton: submit
    property alias shaker: shake

    readonly property int inset: GooseMetrics.px(L.layout.submitTop)

    implicitWidth: GooseMetrics.px(L.fieldWidth)
    implicitHeight: GooseMetrics.px(L.fieldHeight)

    function focusField() {
        if (field.enabled)
            field.forceActiveFocus()
    }

    Shake {
        id: shake
        mode: root.motionMode
        scale: GooseMetrics.scale
    }

    Connections {
        target: root.auth
        function onTextChanged() {
            if (field.text !== root.auth.text)
                field.text = root.auth.text
        }
        function onShakeRequested() {
            if (root.interactive)
                shake.start()
        }
        function onLockoutCleared() {
            if (root.interactive)
                Qt.callLater(root.focusField)
        }
    }

    GoosePasswordField {
        id: field
        x: shake.offset
        width: root.width
        size: "lg"
        canvas: true
        placeholder: "Password"
        error: root.auth.fieldError
        busy: root.auth.busy
        enabled: root.auth.fieldEnabled
        trailingWidth: submit.width + root.inset
        Accessible.name: "Password"
        Component.onCompleted: text = root.auth.text
        onTextChanged: if (text !== root.auth.text) root.auth.edit(text)
        onAccepted: root.auth.submit()

        GooseIconButton {
            id: submit
            x: field.width - width - root.inset
            y: root.inset
            size: "sm"
            round: true
            iconName: "arrow-right"
            text: root.submitName
            variant: field.length > 0 || root.auth.busy ? "primary" : "ghost"
            // Its look follows the field only; a click counts on the card's screen (interactive).
            enabled: field.length > 0 || root.auth.busy
            busy: root.auth.busy
            focusPolicy: Qt.NoFocus
            onClicked: if (root.interactive) root.auth.submit()
        }
    }
}
