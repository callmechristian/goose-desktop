import QtQuick

// Small status pill: a soft tone fill with toned text, plus an optional dot or icon.
//     GooseBadge { text: "Connected"; tone: "success"; dot: true }
//   tone: neutral | accent | success | warning | danger | info
//   size: "md" (20px) | "sm" (18px, micro text)
// maximumWidth caps the natural width; when the badge gets less room than its
// text needs (maximumWidth, a layout or an explicit width), the text elides.
// The accessible name keeps the whole text. The natural width follows the
// text, icon and dot, never the children's visibility, so a hidden badge
// measures like a shown one.
Rectangle {
    id: badge

    property string text
    property string tone: "neutral"
    property bool dot: false
    property string iconName
    property string size: "md"
    property real maximumWidth: Infinity

    readonly property bool small: size === "sm"
    readonly property color ink: tone === "accent" ? Theme.accentText
                                : tone === "neutral" ? Theme.textMuted : Theme.tone(tone)
    readonly property bool showIcon: iconName.length > 0
    readonly property bool showDot: dot && !showIcon
    readonly property bool showText: text.length > 0
    readonly property int sidePadding: small ? Theme.space(1.5) : Theme.s2
    readonly property int gap: small ? Theme.space(1) : Theme.space(1.5)
    readonly property int dotSize: Theme.space(1.5)
    readonly property int iconSize: small ? Theme.s3 : Theme.iconXs
    readonly property int leadWidth: showIcon ? iconSize : showDot ? dotSize : 0
    readonly property real naturalWidth: leadWidth + (leadWidth > 0 && showText ? gap : 0)
                                         + (showText ? Math.ceil(label.implicitWidth) : 0)

    implicitHeight: small ? Theme.space(4.5) : Theme.space(5)
    implicitWidth: Math.min(maximumWidth, Math.max(implicitHeight, naturalWidth + 2 * sidePadding))
    radius: height / 2
    color: tone === "neutral" ? Theme.pressTint : Theme.toneSoft(tone)

    Accessible.role: Accessible.StaticText
    Accessible.name: text

    // Centred while everything fits; otherwise it starts at the padding and the text elides.
    Item {
        id: content
        width: Math.max(0, Math.min(badge.naturalWidth, badge.width - 2 * badge.sidePadding))
        height: badge.height
        x: Math.round((badge.width - width) / 2)

        Rectangle {
            visible: badge.showDot
            y: Math.round((parent.height - height) / 2)
            width: badge.dotSize
            height: width
            radius: width / 2
            color: badge.ink
        }
        GooseIcon {
            visible: badge.showIcon
            y: Math.round((parent.height - height) / 2)
            name: badge.iconName
            size: badge.iconSize
            stroke: Theme.iconStroke
            color: badge.ink
        }
        Text {
            id: label
            visible: badge.showText
            x: badge.leadWidth > 0 ? badge.leadWidth + badge.gap : 0
            width: Math.max(0, parent.width - x)
            height: parent.height
            text: badge.text
            textFormat: Text.PlainText
            color: badge.ink
            font.family: Theme.font
            font.pixelSize: badge.small ? Theme.fontMicro : Theme.fontCaption
            font.weight: Theme.weightMedium
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }
    }
}
