import QtQuick
import "goose-style"
import "MonumentLayout.js" as L

// The line under the mark (MonumentLayout "line", 24 px high): the account name in fontTitle 20
// Medium, Theme.text, tracking tight, with the lock screen's cue before it (lock-keyhole 16 px in
// textMuted, an 8 px gap, the pair centred); or what the machine is doing (variant "status":
// "Shutting down" in fontLarge 15, textMuted). Its width is whole pixels (the text rounded up), so it
// centres the same way in any renderer that follows MonumentLayout.js.
Item {
    id: line

    property string text: ""
    property string iconName: ""                // "lock-keyhole" on the lock screen
    property string variant: "name"             // "name" | "status"
    readonly property int iconSize: GooseMetrics.px(L.layout.cueIcon)
    readonly property int iconBlock: iconName.length > 0 ? iconSize + GooseMetrics.px(L.layout.cueGap) : 0
    readonly property bool status: variant === "status"

    implicitWidth: iconBlock + Math.ceil(label.implicitWidth)
    implicitHeight: GooseMetrics.px(L.lineHeight)
    width: implicitWidth
    height: implicitHeight

    GooseIcon {
        visible: line.iconName.length > 0
        y: Math.round((line.height - height) / 2)
        name: line.iconName.length > 0 ? line.iconName : "lock-keyhole"
        size: line.iconSize
        stroke: Theme.iconStroke
        color: Theme.textMuted
        Accessible.ignored: true
    }

    Text {
        id: label
        x: line.iconBlock
        height: line.height
        verticalAlignment: Text.AlignVCenter
        text: line.text
        textFormat: Text.PlainText
        color: line.status ? Theme.textMuted : Theme.text
        font.family: Theme.font
        font.pixelSize: line.status ? Theme.fontLarge : Theme.fontTitle
        font.weight: line.status ? Theme.weightRegular : Theme.weightMedium
        font.letterSpacing: line.status ? 0 : Theme.trackingTight
        Accessible.ignored: true
    }

    Accessible.role: Accessible.StaticText
    Accessible.name: iconName.length > 0 ? "Locked, " + text : text
}
