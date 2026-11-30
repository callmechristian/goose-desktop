pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import "style"

// A text button of the viewer's toolbar ("1:1", the zoom percentage) with ViewerButton's tooltip:
// the action and its key as chips. `disabledReason` works as on ViewerButton: the button looks disabled, its
// tooltip says why, and the action it raises refuses with the same words.
GooseButton {
    id: button

    property string label: ""
    property string keys: ""
    property string disabledReason: ""
    property bool tipShown: tipLoader.active
    readonly property bool blocked: disabledReason.length > 0

    variant: "ghost"
    size: "md"
    hint: ""
    focusPolicy: Qt.TabFocus
    opacity: blocked || !enabled ? Theme.disabledOpacity : 1
    Accessible.name: label.length > 0 ? (blocked ? label + " (unavailable: " + disabledReason + ")" : (keys.length > 0 ? label + " (" + keys + ")" : label)) : text

    Loader {
        id: tipLoader
        active: button.label.length > 0 && button.hovered && !button.pressed && button.enabled
        sourceComponent: KeyTip {
            parent: button
            text: button.blocked ? button.disabledReason : button.label
            keys: button.blocked ? "" : button.keys
            visible: true
        }
    }
}
