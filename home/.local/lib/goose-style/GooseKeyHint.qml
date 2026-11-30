import QtQuick

// A key legend entry: the key chips, then what the key does.
//     GooseKeyHint { keys: "Up+Down"; label: "Navigate" }     // [↑] [↓] Navigate
//     GooseKeyHint { keys: "Enter"; label: "Open" }            // [Enter] Open
// An sm GooseKbd (key names normalised by GooseKbd), then the verb in fontCaption
// textSubtle. `essential` is for keys that are the surface's only controls (the
// click-through live talk card): the verb then reads textMuted, which keeps 7:1 on
// overlay. Several hints in a row sit Theme.s4 apart (Theme.s3 in a tight popover).
// The natural width follows keys and label, never the children's visibility; with
// less room the label elides. Display only: one static-text node for screen readers.
Item {
    id: hint

    property string keys: ""
    property string label: ""
    property string size: "sm"              // sm: 18px chips + caption | md: 20px chips + small
    property bool essential: false

    readonly property real gap: Theme.space(1.5)
    readonly property bool hasLabel: label.length > 0

    implicitWidth: Math.ceil(chip.implicitWidth) + (hasLabel ? gap + Math.ceil(caption.implicitWidth) : 0)
    implicitHeight: Math.max(chip.implicitHeight, caption.implicitHeight)
    Accessible.role: Accessible.StaticText
    Accessible.name: hasLabel ? label + ", " + chip.spokenText : chip.spokenText

    GooseKbd {
        id: chip
        anchors.verticalCenter: parent.verticalCenter
        text: hint.keys
        size: hint.size
        Accessible.ignored: true
    }
    Text {
        id: caption
        x: Math.ceil(chip.implicitWidth) + hint.gap
        anchors.verticalCenter: parent.verticalCenter
        width: Math.max(0, hint.width - x)
        visible: hint.hasLabel
        text: hint.label
        textFormat: Text.PlainText
        elide: Text.ElideRight
        maximumLineCount: 1
        color: hint.essential ? Theme.textMuted : Theme.textSubtle
        font.family: Theme.font
        font.pixelSize: hint.size === "md" ? Theme.fontSmall : Theme.fontCaption
        Accessible.ignored: true
    }
}
