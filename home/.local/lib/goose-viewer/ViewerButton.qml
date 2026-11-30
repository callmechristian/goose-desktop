pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import "style"

// An icon button of the viewer: GooseIconButton with a tooltip that shows the key as chips. `label` is the action
// ("Copy image"), `keys` its key ("Ctrl+C", GooseKbd's spelling). The accessible name is the label with the key
// in words, so a screen reader hears "Copy image (Ctrl+C)".
// `disabledReason` (when not empty) makes the button look disabled and says why in its tooltip; it stays a live
// control (a disabled one gets no hover, so no tooltip), and the action it raises refuses with the same words.
GooseIconButton {
    id: button

    property string label: ""
    property string keys: ""
    property string disabledReason: ""
    property bool tipShown: tipLoader.active
    readonly property bool blocked: disabledReason.length > 0

    hint: ""
    focusPolicy: Qt.TabFocus
    opacity: blocked || !enabled ? Theme.disabledOpacity : 1
    Accessible.name: blocked ? label + " (unavailable: " + disabledReason + ")" : (keys.length > 0 ? label + " (" + keys + ")" : label)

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
