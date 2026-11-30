import QtQuick

// Keyboard shortcut chips. "Ctrl+Shift+K" renders one chip per key (split:
// false keeps a single chip). Mono caption type on a raised fill with a
// hairline; purely presentational. size: sm (18px, micro type) | md (20px).
// Key names are normalised, so every surface spells a key the same way,
// data-driven labels included: Return, Enter, KP_Enter and ↵ read "Enter",
// Escape reads "Esc", Delete reads "Del", Up/Down/Left/Right read ↑ ↓ ← →, modifiers have one
// spelling (Ctrl, Shift, Alt, Super) and single letters are capitals.
Row {
    id: kbd

    property string text: ""
    property bool split: true
    property string size: "md"
    readonly property var keys: split ? splitKeys(text)
                                      : (text.trim().length ? [splitKeys(text).join("+")] : [])
    // The shortcut in words, for screen readers: "Super+Enter", "Up+Down".
    readonly property string spokenText: splitKeys(text).map(spokenKey).join("+")

    // "Ctrl++" -> ["Ctrl", "+"]: a "+" right after a separator is the plus key.
    // Each key comes back normalised (keyLabel).
    function splitKeys(value) {
        const out = []
        let current = ""
        for (const ch of String(value)) {
            if (ch === "+" && current.trim().length) {
                out.push(keyLabel(current))
                current = ""
            } else {
                current += ch
            }
        }
        if (current.trim().length)
            out.push(keyLabel(current))
        return out
    }

    // One spelling per key: "Return" -> "Enter", "Escape" -> "Esc", "Delete" -> "Del", "Up" -> "↑".
    // Names it doesn't know ("Print", "Volume up") are kept as written.
    function keyLabel(name) {
        const key = String(name).trim()
        switch (key.toLowerCase()) {
        case "return": case "enter": case "kp_enter": case "↵": case "⏎": case "⌤":
            return "Enter"
        case "escape": case "esc":
            return "Esc"
        case "delete": case "del":
            return "Del"
        case "up": case "↑":
            return "↑"
        case "down": case "↓":
            return "↓"
        case "left": case "←":
            return "←"
        case "right": case "→":
            return "→"
        case "ctrl": case "control":
            return "Ctrl"
        case "shift":
            return "Shift"
        case "alt":
            return "Alt"
        case "super": case "meta": case "mod4":
            return "Super"
        case "space":
            return "Space"
        case "tab":
            return "Tab"
        }
        return /^[a-z]$/.test(key) ? key.toUpperCase() : key
    }

    function spokenKey(key) {
        return ({"↑": "Up", "↓": "Down", "←": "Left", "→": "Right", "+": "Plus", "Del": "Delete"})[key] || key
    }

    spacing: GooseMetrics.px(3)
    Accessible.role: Accessible.StaticText
    Accessible.name: spokenText

    Repeater {
        model: kbd.keys

        Rectangle {
            required property string modelData

            height: kbd.size === "sm" ? GooseMetrics.px(18) : GooseMetrics.px(20)
            // Whole pixels, so chip edges stay crisp wherever the row places them.
            width: Math.max(height, Math.ceil(label.implicitWidth + 2 * GooseMetrics.px(kbd.size === "sm" ? 4 : 5)))
            radius: Theme.radiusXs
            color: Theme.raised
            border.width: Theme.hairline
            border.color: Theme.lineStrong

            Text {
                id: label
                x: Math.round((parent.width - implicitWidth) / 2)
                y: Math.round((parent.height - implicitHeight) / 2)
                text: parent.modelData
                textFormat: Text.PlainText
                color: Theme.textMuted
                font.family: Theme.mono
                font.pixelSize: kbd.size === "sm" ? Theme.fontMicro : Theme.fontCaption
            }
        }
    }
}
