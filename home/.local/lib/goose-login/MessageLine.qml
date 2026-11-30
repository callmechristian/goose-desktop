import QtQuick
import "goose-style"
import "MonumentLayout.js" as L

// The message slot under the field (MonumentLayout "message"): one line, 20 px high, a 16 px icon,
// an 8 px gap and fontBody text. It fades over durFast and never changes any other geometry; while
// it fades out it keeps showing what it said. `message` is LoginLogic.message() (or {kind, icon,
// text, tone, alert}). Tones: "danger" (icon and text danger),
// "caps" (icon warning, text Theme.text), "muted" (text textMuted). Its width is whole pixels, so it
// centres the same way in any renderer that follows MonumentLayout.js.
Item {
    id: line

    property var message: ({kind: "", icon: "", text: "", tone: "", alert: false})
    property int maxWidth: GooseMetrics.px(L.layout.messageMaxWidth)
    property var shown: message
    readonly property bool active: !!message && !!message.kind
    readonly property bool hasIcon: !!shown && !!shown.icon
    readonly property int iconSize: GooseMetrics.px(L.layout.messageIcon)
    readonly property int iconBlock: hasIcon ? iconSize + GooseMetrics.px(L.layout.messageGap) : 0
    readonly property color inkColor: !shown ? Theme.text
        : shown.tone === "danger" ? Theme.danger
        : shown.tone === "muted" ? Theme.textMuted : Theme.text
    readonly property color iconColor: !shown ? Theme.text
        : shown.tone === "caps" ? Theme.warning : inkColor

    onMessageChanged: if (active) shown = message

    implicitWidth: Math.min(maxWidth, iconBlock + Math.ceil(label.implicitWidth))
    implicitHeight: GooseMetrics.px(L.messageHeight)
    width: implicitWidth
    height: implicitHeight
    opacity: active ? 1 : 0
    visible: opacity > 0

    Behavior on opacity {
        enabled: Theme.motion
        NumberAnimation { duration: Theme.durFast; easing.type: Theme.easeStandard }
    }

    GooseIcon {
        visible: line.hasIcon
        y: Math.round((line.height - height) / 2)
        name: line.hasIcon ? line.shown.icon : "circle-alert"
        size: line.iconSize
        stroke: Theme.iconStroke
        color: line.iconColor
        Accessible.ignored: true
    }

    Text {
        id: label
        x: line.iconBlock
        width: Math.min(implicitWidth, line.maxWidth - line.iconBlock)
        height: line.height
        verticalAlignment: Text.AlignVCenter
        text: line.shown ? line.shown.text : ""
        textFormat: Text.PlainText
        elide: Text.ElideRight
        maximumLineCount: 1
        color: line.inkColor
        font.family: Theme.font
        font.pixelSize: Theme.fontBody
        Accessible.ignored: true
    }

    Accessible.role: shown && shown.alert ? Accessible.AlertMessage : Accessible.StaticText
    Accessible.name: shown ? shown.text : ""
}
