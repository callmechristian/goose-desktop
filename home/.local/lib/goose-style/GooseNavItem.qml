import QtQuick
import QtQuick.Controls

// Sidebar navigation item (Settings pages, agent sections, launcher groups):
// icon + label, with an optional count or attention dot on the right.
//     Column {
//         spacing: Theme.space(0.5)
//         GooseNavItem { iconName: "monitor"; text: "Displays"; selected: page === 2; onClicked: page = 2 }
//     }
// selected marks the current page: a 12% warm-white pill, a slim Ember bar
// on its leading edge (the one accent mark; never an Ember fill) and a full
// white medium label. Hover is quieter on purpose, so it never reads as a second
// selection: a hoverTint wash and a label only halfway from muted to white.
// compact turns the item into a square icon for a narrow rail (resting icons
// in textSubtle, the selected one white); the label becomes its tooltip and
// accessible name.
// Same family as GooseMenuItem: 16px icon, 10px gap, controlMd tall, radiusMd.
// subtitle adds a second line in fontCaption textSubtle (a live reading: "12% · 2.1 GHz"), and the
// item then stands rowHeight tall. trailing is a slot at the right edge, vertically centred, for a
// small live mark such as a GooseSparkline (it sits before the badge and dot):
//     GooseNavItem { iconName: "cpu"; text: "CPU"; subtitle: "12% · 2.1 GHz"; selected: page === "cpu"
//                    trailing: GooseSparkline { values: cpuHistory; tone: page === "cpu" ? "accent" : "neutral" } }
// In the rail (compact) the subtitle joins the tooltip and the accessible description, and the
// trailing slot is hidden.
AbstractButton {
    id: item

    property string iconName: ""
    property bool selected: false
    property string badge: ""               // trailing count, e.g. "3"
    property string subtitle: ""            // second line (not in the rail): a live reading
    property alias trailing: slot.data      // a small item at the right edge (a sparkline)
    property bool dot: false                // trailing Ember dot: activity or attention
    property bool compact: false            // icon rail: square, label as tooltip
    property string previewState: ""        // "" | "hover" | "pressed" | "focus" (galleries)

    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool pressActive: enabled && (down || previewState === "pressed")
    readonly property bool focusActive: visualFocus || previewState === "focus"
    readonly property bool twoLine: subtitle.length > 0 && !compact
    readonly property string tooltipText: subtitle.length > 0 ? text + " · " + subtitle : text
    readonly property color restInk: compact ? Theme.textSubtle : Theme.textMuted
    readonly property color ink: selected ? Theme.text
                               : hoverActive || pressActive ? Theme.mix(restInk, Theme.text, 0.5) : restInk
    // Icons carry ~2px of built-in whitespace; trim it so the glyph sits on the padding line.
    readonly property int opticalTrim: GooseMetrics.px(2)

    implicitHeight: twoLine ? Theme.rowHeight : Theme.controlMd
    implicitWidth: compact ? Theme.controlMd
                           : leftPadding + rightPadding + contentItem.implicitWidth
    leftPadding: compact ? 0 : Theme.s3 - opticalTrim
    rightPadding: compact ? 0 : Theme.s3
    spacing: Theme.s2 + Theme.space(0.5)
    hoverEnabled: true
    focusPolicy: Qt.StrongFocus
    opacity: enabled ? 1 : Theme.disabledOpacity
    font.family: Theme.font
    font.pixelSize: Theme.fontBody
    font.weight: selected ? Theme.weightMedium : Theme.weightRegular

    Accessible.role: Accessible.PageTab
    Accessible.name: text
    Accessible.description: subtitle.length > 0 && badge.length > 0 ? subtitle + ", " + badge
                            : subtitle.length > 0 ? subtitle : badge
    Accessible.selectable: true
    Accessible.selected: selected

    Keys.onReturnPressed: item.clicked()
    Keys.onEnterPressed: item.clicked()

    background: Rectangle {
        radius: Theme.radiusMd
        // Tints of one warm white, so colour animations never flash or dip.
        color: item.selected ? Theme.alpha(Theme.text, item.pressActive ? 0.15 : 0.12)
             : item.pressActive ? Theme.pressTint : item.hoverActive ? Theme.hoverTint : Theme.clear
        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }

        Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            width: GooseMetrics.px(3)
            height: Theme.s4
            radius: width / 2
            color: Theme.accent
            opacity: item.selected ? 1 : 0
            Behavior on opacity {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durFast }
            }
        }
    }

    contentItem: Item {
        // Everything after the label: the slot, then the badge and dot, with a gap before each part.
        readonly property real tail: slot.width + (slot.width > 0 && badges.width > 0 ? Theme.s2 : 0) + badges.width
        readonly property real labelWidth: Math.max(0, width - label.x - (tail > 0 ? Theme.s2 + tail : 0))

        implicitWidth: item.compact ? Theme.iconSm
                                    : icon.width + item.spacing + label.implicitWidth
                                      + (tail > 0 ? Theme.s2 + tail : 0)
        implicitHeight: item.twoLine ? label.implicitHeight + sub.implicitHeight
                                     : Math.max(label.implicitHeight, Theme.iconSm)

        GooseIcon {
            id: icon
            x: item.compact ? Math.round((parent.width - width) / 2) : 0
            y: Math.round((parent.height - height) / 2)
            name: item.iconName
            size: Theme.iconSm
            stroke: Theme.iconStroke
            color: item.ink
        }
        Text {
            id: label
            visible: !item.compact
            x: icon.width + item.spacing
            y: item.twoLine ? Math.round((parent.height - implicitHeight - sub.implicitHeight) / 2) : 0
            width: parent.labelWidth
            height: item.twoLine ? implicitHeight : parent.height
            text: item.text
            textFormat: Text.PlainText
            font: item.font
            color: item.ink
            elide: Text.ElideRight
            verticalAlignment: Text.AlignVCenter
            Behavior on color {
                enabled: Theme.motion
                ColorAnimation { duration: Theme.durFast }
            }
        }
        Text {
            id: sub
            visible: item.twoLine
            x: label.x
            y: label.y + label.height
            width: parent.labelWidth
            text: item.subtitle
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: item.selected ? Theme.textMuted : Theme.textSubtle
            font.family: Theme.font
            font.pixelSize: Theme.fontCaption
            font.features: { "tnum": 1 }
            Behavior on color {
                enabled: Theme.motion
                ColorAnimation { duration: Theme.durFast }
            }
        }
        // The caller's slot: a small live mark, centred on the item's height.
        Row {
            id: slot
            visible: !item.compact
            x: parent.width - badges.width - (badges.width > 0 ? Theme.s2 : 0) - width
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.s2
        }
        Row {
            id: badges
            visible: !item.compact
            x: parent.width - width
            height: parent.height
            spacing: Theme.s2
            Text {
                visible: item.badge.length > 0
                anchors.verticalCenter: parent.verticalCenter
                text: item.badge
                textFormat: Text.PlainText
                color: item.selected ? Theme.textMuted : Theme.textSubtle
                font.family: Theme.font
                font.pixelSize: Theme.fontCaption
                font.features: { "tnum": 1 }
            }
            Rectangle {
                visible: item.dot
                anchors.verticalCenter: parent.verticalCenter
                width: Theme.space(1.5)
                height: width
                radius: width / 2
                color: Theme.accent
            }
        }
        // Rail: the dot sits on the icon's top-right corner.
        Rectangle {
            visible: item.compact && item.dot
            x: icon.x + icon.width - width / 2
            y: icon.y - height / 3
            width: Theme.space(1.5)
            height: width
            radius: width / 2
            color: Theme.accent
        }
    }

    // Inside the component, `item` would resolve to Loader.item (the Loader is the
    // created object's context object), so the tooltip reaches the nav item
    // through the Loader's parent.
    Loader {
        id: tipLoader
        active: item.compact && item.text.length > 0 && item.hovered && !item.pressed
        sourceComponent: GooseToolTip {
            parent: tipLoader.parent
            text: tipLoader.parent ? tipLoader.parent.tooltipText : ""
            visible: true
        }
    }

    // Inset ring: sidebar items sit 2px apart, so an outer ring would cover a neighbour.
    GooseFocusRing {
        target: item
        radius: Theme.radiusMd
        offset: -Theme.focusWidth
        shown: item.focusActive
    }
}
