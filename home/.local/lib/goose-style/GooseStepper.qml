import QtQuick
import QtQuick.Controls

// Number stepper: [ −  value  + ] in a sunken well, for small whole numbers
// (a display offset, a count, a port).
//   size: "sm" 28 | "md" 34 (default) | "lg" 40, like every control
//   Everything else is SpinBox: value, from, to, stepSize, editable (type a
//   number; default false), wrap, textFromValue / valueFromText, increase(),
//   decrease(), valueModified() (user changes only). Values are shown as plain
//   integers ("-1080", no group separators).
// The − and + ends are ghost buttons (hover and press tints; press and hold
// repeats) that dim at the limits. The value uses tabular figures, and the
// natural width fits the wider of from and to, so it never jitters.
// One Tab stop. Up/Down step, Page Up/Down step ten; Left/Right step too
// unless the value is editable. Typing commits on Return or when focus leaves,
// clamped to from..to; the text then shows the committed value. Keyboard focus
// shows the ring; editing after a click shows the accentLine edge. The user's
// changes keep a `value:` binding (SpinBox semantics): write them back in
// onValueModified. Set Accessible.name.
//     GooseStepper { size: "sm"; from: -16384; to: 16384; editable: true; value: display.y
//                    Accessible.name: "Vertical position"; onValueModified: setY(value) }
SpinBox {
    id: control

    property string size: "md"
    property string previewState: ""        // "" | "hover" | "pressed" (on +) | "focus"

    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool focusActive: visualFocus || previewState === "focus"
    readonly property bool editing: editable && !!contentItem && contentItem.activeFocus
    readonly property int controlHeight: Theme.controlHeight(size)
    readonly property int cornerRadius: Theme.controlRadius(size)
    readonly property int inset: GooseMetrics.px(2)
    readonly property int buttonSize: controlHeight - 2 * inset
    readonly property int iconSize: Theme.controlIcon(size)
    // Room for the wider of the two limits, plus a little air on each side.
    readonly property real valueWidth: {
        metrics.font                        // re-measure when the font changes
        const widest = Math.max(metrics.advanceWidth(textFromValue(from, locale)),
                                metrics.advanceWidth(textFromValue(to, locale)))
        return Math.ceil(widest) + 2 * GooseMetrics.px(6)
    }

    // Steps through SpinBox's own increase()/decrease(), so a `value:` binding survives.
    function stepBy(steps) {
        const before = value
        for (let i = 0; i < Math.abs(steps); i++) {
            if (steps > 0)
                increase()
            else
                decrease()
        }
        if (value !== before)
            valueModified()
    }
    // Show the committed value again (typed "007" or an out-of-range number
    // that did not change the value would otherwise stay in the field).
    function resyncText() {
        if (contentItem)
            contentItem.text = Qt.binding(() => control.displayText)
    }
    // Page Up/Down step ten; Left/Right step when there is no caret to move.
    // Shared by the control and its value field, whichever holds the focus.
    function stepKey(event) {
        if (event.key === Qt.Key_PageUp || event.key === Qt.Key_PageDown) {
            stepBy(event.key === Qt.Key_PageUp ? 10 : -10)
            event.accepted = true
        } else if (!editable && (event.key === Qt.Key_Left || event.key === Qt.Key_Right)) {
            stepBy((event.key === Qt.Key_Right) !== mirrored ? 1 : -1)
            event.accepted = true
        }
    }

    implicitWidth: 2 * (inset + buttonSize) + valueWidth
    implicitHeight: controlHeight
    leftPadding: inset + buttonSize
    rightPadding: inset + buttonSize
    topPadding: 0
    bottomPadding: 0
    spacing: 0
    hoverEnabled: true
    opacity: enabled ? 1 : Theme.disabledOpacity
    font.family: Theme.font
    font.pixelSize: Theme.controlFont(size)
    font.features: { "tnum": 1 }

    validator: IntValidator {
        bottom: Math.min(control.from, control.to)
        top: Math.max(control.from, control.to)
    }
    textFromValue: function(value, locale) {
        return String(Math.round(value))
    }
    valueFromText: function(text, locale) {
        const typed = String(text).trim().replace(/−/g, "-")
        const number = typed.length > 0 ? Number(typed) : NaN
        return isFinite(number) ? Math.round(number) : control.value
    }

    // SpinBox commits typed text when Return is released; resync after it.
    Keys.onReleased: event => {
        if (control.editable && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter))
            Qt.callLater(control.resyncText)
    }
    Keys.onPressed: event => control.stepKey(event)

    FontMetrics {
        id: metrics
        font: control.font
    }

    contentItem: TextInput {
        text: control.displayText
        color: Theme.text
        selectionColor: Theme.selection
        selectedTextColor: Theme.text
        font: control.font
        horizontalAlignment: Qt.AlignHCenter
        verticalAlignment: Qt.AlignVCenter
        readOnly: !control.editable
        selectByMouse: control.editable
        activeFocusOnPress: control.editable
        validator: control.validator
        inputMethodHints: Qt.ImhFormattedNumbersOnly
        clip: true

        // SpinBox commits when focus leaves; resync after it has.
        onActiveFocusChanged: if (!activeFocus) Qt.callLater(control.resyncText)
        Keys.onPressed: event => control.stepKey(event)
    }

    background: Rectangle {
        implicitWidth: control.implicitWidth
        implicitHeight: control.controlHeight
        radius: control.cornerRadius
        color: Theme.sunken
        border.width: Theme.hairline
        // Keyboard focus is shown by the ring alone (no second Ember outline).
        border.color: control.focusActive ? Theme.lineHover
                    : control.editing ? Theme.accentLine
                    : control.hoverActive ? Theme.lineHover
                    : Theme.lineStrong

        Behavior on border.color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }
    }

    // SpinBox enables each end only while it can step (wrap aside), and the
    // whole control's enabled state flows into both.
    component StepButton: Rectangle {
        id: button
        required property var spin          // control.up or control.down
        required property string iconName
        property bool previewed: false
        readonly property bool atLimit: control.enabled && !enabled
        readonly property bool hoverActive: enabled && (spin.hovered || previewed && control.previewState === "hover")
        readonly property bool pressActive: enabled && (spin.pressed || previewed && control.previewState === "pressed")

        y: control.inset
        implicitWidth: control.buttonSize
        implicitHeight: control.buttonSize
        width: control.buttonSize
        height: control.buttonSize
        radius: control.cornerRadius - control.inset
        color: pressActive ? Theme.pressTint : hoverActive ? Theme.hoverTint : Theme.clear

        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }

        GooseIcon {
            anchors.centerIn: parent
            name: button.iconName
            size: control.iconSize
            stroke: Theme.iconStroke
            color: button.hoverActive || button.pressActive ? Theme.text : Theme.textMuted
            opacity: button.atLimit ? Theme.disabledOpacity : 1
        }
    }

    down.indicator: StepButton {
        x: control.mirrored ? control.width - width - control.inset : control.inset
        spin: control.down
        iconName: "minus"
    }
    up.indicator: StepButton {
        x: control.mirrored ? control.inset : control.width - width - control.inset
        spin: control.up
        iconName: "plus"
        previewed: true
    }

    GooseFocusRing {
        target: control
        radius: control.cornerRadius
        shown: control.focusActive
    }
}
