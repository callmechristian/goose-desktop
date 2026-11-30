import QtQuick
import QtQuick.Templates as T

// Password input: GooseTextField's sunken well with an echo of its own and none of the text
// editing extras.
// - Echo: the field draws round dots, never font glyphs. Dot i sits at leftPadding + i * dotPitch
//   on whole pixels (10 px dots on a 16 px pitch at "lg" and "md"); at most maxDots show (16 in a
//   320 px "lg" field with a 28 px button docked inside), while the field keeps taking text. The caret
//   (1 px wide, the line's height) stands at leftPadding + shown * dotPitch. A renderer without Qt
//   can draw the same picture from these numbers.
// - No edit menu and no Shortcut object: it is built on the Templates TextField (no style context
//   menu) and has no GooseEditMenu. A password is never copied, cut or pasted, and a login or lock
//   surface must not hold Shortcut objects (Quickshell's teardown can crash in ~QQuickShortcut).
// - The caret cannot move and nothing can be selected: typing appends, Backspace deletes the last
//   character, Escape clears (with nothing to clear it passes on). Clipboard and selection keys,
//   undo and redo, and middle- and right-clicks are swallowed.
//   size: "sm" 28 | "md" 34 | "lg" 40 (as GooseTextField) · placeholder · error (danger edge)
//   busy: the password is being checked: read-only, caret hidden, dots stay
//   canvas: the field sits on the bare canvas (login, lock): edges with 3:1 contrast there,
//             Ember 60% while editing and lineControl at rest. Inside panels keep it false (the
//             GooseTextField edges: accentLine, lineStrong)
//   dotSize, dotPitch, maxDots (read-only shownDots), trailingWidth (room for children at the right,
//   such as a docked submit button), previewState: "" | "hover" | "editing" | "focus"
//     GoosePasswordField { size: "lg"; canvas: true; placeholder: "Password"; onAccepted: submit(text) }
T.TextField {
    id: control

    property string size: "md"
    property alias placeholder: control.placeholderText
    property bool error: false
    property bool busy: false
    property bool canvas: false
    property int trailingWidth: 0
    property string previewState: ""        // "" | "hover" | "editing" | "focus"
    property int dotSize: GooseMetrics.px(size === "sm" ? 8 : 10)
    property int dotPitch: GooseMetrics.px(size === "sm" ? 13 : 16)
    property int maxDots: Math.max(0, Math.floor((width - leftPadding - rightPadding) / dotPitch))

    readonly property int shownDots: Math.min(length, maxDots)
    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool editing: activeFocus || previewState === "editing" || previewState === "focus"
    // Text inputs have no visualFocus; keyboard focus is a Tab/Backtab/Shortcut focus reason.
    readonly property bool focusActive: previewState === "focus" || (activeFocus
        && [Qt.TabFocusReason, Qt.BacktabFocusReason, Qt.ShortcutFocusReason].includes(focusReason))
    readonly property int controlHeight: Theme.controlHeight(size)
    readonly property int cornerRadius: Theme.controlRadius(size)
    readonly property int sidePadding: size === "sm" ? GooseMetrics.px(10) : Theme.s3
    readonly property int caretWidth: Math.max(1, GooseMetrics.px(1))
    readonly property int caretHeight: Math.round(cursorRectangle.height)
    readonly property int caretX: leftPadding + shownDots * dotPitch
    readonly property int caretY: Math.round((controlHeight - caretHeight) / 2)
    readonly property color edgeColor: error ? Theme.danger
        // Keyboard focus is shown by the ring; the edge stays neutral (never two Ember outlines).
        : focusActive ? (canvas ? Theme.lineHoverStrong : Theme.lineHover)
        : editing ? (canvas ? Theme.alpha(Theme.accent, 0.6) : Theme.accentLine)
        : hoverActive ? (canvas ? Theme.lineHoverStrong : Theme.lineHover)
        : canvas ? Theme.lineControl : Theme.lineStrong

    implicitWidth: GooseMetrics.px(240)
    implicitHeight: controlHeight
    leftPadding: sidePadding
    rightPadding: sidePadding + trailingWidth
    topPadding: 0
    bottomPadding: 0
    verticalAlignment: TextInput.AlignVCenter
    hoverEnabled: true
    echoMode: TextInput.NoEcho
    readOnly: busy
    selectByMouse: false
    persistentSelection: false
    inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase | Qt.ImhHiddenText
    opacity: enabled ? 1 : Theme.disabledOpacity

    color: Theme.text
    placeholderTextColor: Theme.textSubtle
    selectionColor: Theme.selection
    selectedTextColor: Theme.text
    font.family: Theme.font
    font.pixelSize: Theme.controlFont(size)

    Accessible.name: placeholderText

    // Qt's own caret is replaced by the one below, which follows the dots.
    cursorDelegate: Item { width: 0; height: 0 }

    // The caret stays at the end, whatever moved it.
    onCursorPositionChanged: if (cursorPosition !== length) cursorPosition = length
    onTextChanged: {
        caret.phase = true
        blink.restart()
    }

    Keys.onPressed: event => {
        const blocked = [Qt.Key_Left, Qt.Key_Right, Qt.Key_Up, Qt.Key_Down, Qt.Key_Home, Qt.Key_End,
                         Qt.Key_PageUp, Qt.Key_PageDown, Qt.Key_Insert]
        if (blocked.includes(event.key) || event.matches(StandardKey.Copy) || event.matches(StandardKey.Cut)
                || event.matches(StandardKey.Paste) || event.matches(StandardKey.SelectAll)
                || event.matches(StandardKey.Undo) || event.matches(StandardKey.Redo)) {
            event.accepted = true
        } else if (event.key === Qt.Key_Escape && length > 0 && !readOnly) {
            clear()
            event.accepted = true
        }
    }

    background: Rectangle {
        implicitWidth: GooseMetrics.px(240)
        implicitHeight: control.controlHeight
        radius: control.cornerRadius
        color: Theme.sunken
        border.width: Theme.hairline
        border.color: control.edgeColor

        Behavior on border.color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }
    }

    Text {
        id: placeholderLabel
        x: control.leftPadding
        y: control.topPadding
        width: control.width - control.leftPadding - control.rightPadding
        height: control.controlHeight
        visible: control.length === 0 && control.preeditText.length === 0
        text: control.placeholderText
        textFormat: Text.PlainText
        font: control.font
        color: control.placeholderTextColor
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
        renderType: control.renderType
        Accessible.ignored: true
    }

    Repeater {
        model: control.shownDots
        delegate: Rectangle {
            required property int index
            x: control.leftPadding + index * control.dotPitch
            y: Math.round((control.controlHeight - control.dotSize) / 2)
            width: control.dotSize
            height: control.dotSize
            radius: control.dotSize / 2
            color: Theme.text
            Accessible.ignored: true
        }
    }

    Rectangle {
        id: caret
        property bool phase: true
        x: control.caretX
        y: control.caretY
        width: control.caretWidth
        height: control.caretHeight
        color: Theme.text
        // Solid with motion off, and for a moment after each key; never while the answer is checked.
        visible: control.editing && !control.readOnly && control.enabled && (phase || !Theme.motion)
        Accessible.ignored: true

        Timer {
            id: blink
            interval: 530
            repeat: true
            running: control.activeFocus && !control.readOnly && Theme.motion
            onRunningChanged: caret.phase = true
            onTriggered: caret.phase = !caret.phase
        }
    }

    // Middle-click (selection paste) and right-click do nothing here.
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.MiddleButton | Qt.RightButton
        cursorShape: Qt.IBeamCursor
    }

    GooseFocusRing {
        target: control.background
        radius: control.cornerRadius
        shown: control.focusActive
    }
}
