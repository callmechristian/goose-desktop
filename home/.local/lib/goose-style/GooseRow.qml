import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// One row of a settings group or list (usually inside GooseRowGroup):
//   [leading icon]  Title                      value  [trailing control]  [accessory]
//                   Subtitle (wraps to subtitleLines, default 2; 1 for meta lines)
//     GooseRow { iconName: "monitor"; title: "Displays"; value: "2 screens"; clickable: true }
//     GooseRow { title: "Smart hide"; subtitle: "..."; trailing: GooseSwitch { } }
// clickable rows get hover/press tints, a focus ring and a chevron; external
// rows show an external-link icon instead (they open another app).
// current marks the row a master-detail list is showing, or a keyboard cursor:
// the selected nav item's look (a 12% warm-white pill and a slim Ember bar on
// its leading edge), so Ember badges in the row never sit on an Ember fill.
// selected is the picker check; a row can be both.
// muted is a quiet row (a note whose window is closed, an item that is off): its title reads textMuted and
// its subtitle textSubtle, one step down, while the row stays fully clickable.
// Rows draw their own top separator (inset to the text edge) and round their tint
// on the first/last visible row of the group, so hiding rows needs no bookkeeping.
// A hovered or pressed row hides the separators along its edges, so its tint is
// one clean band. In a ListView or a custom column, set `first`/`last` explicitly.
AbstractButton {
    id: row

    property string title
    property string subtitle
    property string value                   // muted value text before the trailing slot
    property string iconName
    property string iconStyle: "tile"       // "tile": icon in a 28px rounded tile; "bare": icon only
    property string iconTone: "neutral"     // tile tint: neutral | accent | success | warning | danger | info
    property bool clickable: false
    property bool external: false           // opens another app: external-link accessory
    property bool chevron: clickable && !external
    property bool selected: false           // picker rows: check accessory, medium title
    property bool current: false            // master-detail / keyboard cursor: nav-item pill + Ember bar
    property bool muted: false              // a quiet row: textMuted title, textSubtle subtitle
    property alias leading: leadingSlot.data
    property alias trailing: trailingSlot.data
    property int subtitleLines: 2           // 1 elides meta lines ("214 files · Opus") instead of wrapping
    property int subtitleElide: Text.ElideRight   // Text.ElideMiddle keeps both ends of a path (one line)
    property string previewState: ""        // "" | "hover" | "pressed" | "focus" (galleries)

    // Group context, provided by GooseRowGroup through the row's parent.
    property bool inset: !!parent && parent.gooseRowInset === true      // list style: rounded tint, no separators
    property real groupRadius: !!parent && parent.gooseGroupRadius !== undefined
                               ? parent.gooseGroupRadius : Theme.radiusLg
    property bool first: edgeRow(true)
    property bool last: edgeRow(false)
    property bool separator: !first && !inset
    readonly property bool isGooseRow: true

    readonly property bool interactive: (clickable || external) && enabled
    readonly property bool showHover: interactive && (hovered || previewState === "hover")
    readonly property bool showPressed: interactive && (down || previewState === "pressed")
    readonly property bool showFocus: interactive && (visualFocus || previewState === "focus")
    readonly property bool tinted: showHover || showPressed || current
    readonly property Item rowAbove: neighbourAbove()
    readonly property string accessory: selected ? "check" : external ? "external-link" : chevron ? "chevron-right" : ""
    readonly property bool hasLeading: iconName.length > 0 || leadingSlot.children.length > 0
    readonly property int padH: inset ? Theme.s3 : Theme.s4
    readonly property int padV: subtitle.length > 0 ? Theme.space(2.5) : Theme.s2
    // x where the text starts; separators begin here (never under the icon).
    readonly property real textStart: padH + (hasLeading ? leadingBox.width + Theme.s3 : 0)

    function edgeRow(wantFirst) {
        const kids = parent ? parent.visibleChildren : []
        let firstRow = null
        let lastRow = null
        for (let i = 0; i < kids.length; ++i) {
            if (kids[i] && kids[i].isGooseRow === true) {
                if (!firstRow)
                    firstRow = kids[i]
                lastRow = kids[i]
            }
        }
        return wantFirst ? (firstRow === null || firstRow === row) : (lastRow === null || lastRow === row)
    }
    // The row whose bottom edge touches this row's top (by geometry, so it also holds in a
    // ListView, whose delegates are not in visual order).
    function neighbourAbove() {
        const kids = parent ? parent.visibleChildren : []
        for (let i = 0; i < kids.length; ++i) {
            const k = kids[i]
            if (k && k !== row && k.isGooseRow === true && Math.abs(k.y + k.height - row.y) < 1)
                return k
        }
        return null
    }

    // Accessory glyphs sit unevenly in their 16px box. [left, right] whitespace
    // (px at 100%) is trimmed so the ink starts s2 after the item before it and
    // ends on the trailing controls' right edge.
    readonly property var accessoryTrims: ({"chevron-right": [5, 5], "check": [2, 2], "external-link": [1, 1]})
    readonly property var accessoryTrim: accessoryTrims[accessory] || [0, 0]

    width: parent ? parent.width : implicitWidth
    Layout.fillWidth: true
    implicitWidth: content.implicitWidth + 2 * padH
    implicitHeight: Math.max(Theme.rowHeight,
                             textColumn.implicitHeight + 2 * padV,
                             trailingSlot.implicitHeight + 2 * Theme.s2,
                             leadingBox.implicitHeight + 2 * Theme.s2)
    padding: 0
    leftPadding: padH
    rightPadding: padH
    hoverEnabled: interactive
    focusPolicy: interactive ? Qt.StrongFocus : Qt.NoFocus

    Accessible.role: interactive ? Accessible.Button : Accessible.ListItem
    Accessible.name: title
    Accessible.description: subtitle.length > 0 ? subtitle : value
    Accessible.selectable: selected || current
    Accessible.selected: selected || current

    Keys.onReturnPressed: event => {
        event.accepted = row.interactive
        if (row.interactive)
            row.clicked()
    }
    Keys.onEnterPressed: event => {
        event.accepted = row.interactive
        if (row.interactive)
            row.clicked()
    }

    background: Item {
        Rectangle {
            id: tint
            x: row.inset ? Theme.s1 : 0
            y: row.inset ? Theme.space(0.25) : 0
            width: parent.width - 2 * x
            height: parent.height - 2 * y
            readonly property real topR: row.inset ? Theme.radiusMd : row.first ? row.groupRadius : 0
            readonly property real bottomR: row.inset ? Theme.radiusMd : row.last ? row.groupRadius : 0
            topLeftRadius: topR
            topRightRadius: topR
            bottomLeftRadius: bottomR
            bottomRightRadius: bottomR
            // Tints of one warm white (as GooseNavItem), so colour animations never dip.
            color: row.current ? Theme.alpha(Theme.text, row.showPressed ? 0.15 : 0.12)
                 : row.showPressed ? Theme.pressTint : row.showHover ? Theme.hoverTint : Theme.clear
            Behavior on color {
                enabled: Theme.motion
                ColorAnimation { duration: Theme.durFast }
            }

            // The current row's mark on the pill's leading edge (the nav item's bar).
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: GooseMetrics.px(3)
                height: Theme.s4
                radius: width / 2
                color: Theme.accent
                opacity: row.current ? 1 : 0
                Behavior on opacity {
                    enabled: Theme.motion
                    NumberAnimation { duration: Theme.durFast }
                }
            }
        }
        Rectangle {
            visible: row.separator && !row.tinted && !(row.rowAbove && row.rowAbove.tinted)
            x: row.textStart
            width: parent.width - x
            height: Theme.hairline
            color: Theme.line
        }
    }

    // Inset ring: an outer one would collide with the neighbouring rows.
    GooseFocusRing {
        target: tintBox
        radius: row.inset ? Theme.radiusMd : row.groupRadius
        offset: -2 * Theme.focusWidth
        shown: row.showFocus
    }
    Item {
        id: tintBox
        x: tint.x
        y: tint.y
        width: tint.width
        height: tint.height
    }

    // Gaps are margins on the item after them (spacing 0), so an empty or hidden
    // trailing control leaves no gap, and one that shows again gets its gap back.
    contentItem: RowLayout {
        id: content
        spacing: 0
        opacity: row.enabled ? 1 : Theme.disabledOpacity

        Item {
            id: leadingBox
            visible: row.hasLeading
            readonly property bool custom: leadingSlot.children.length > 0
            implicitWidth: custom ? leadingSlot.childrenRect.width
                                  : row.iconStyle === "tile" ? Theme.controlSm : Theme.iconLg
            implicitHeight: custom ? leadingSlot.childrenRect.height : implicitWidth
            Layout.preferredWidth: implicitWidth
            Layout.preferredHeight: implicitHeight
            Layout.alignment: Qt.AlignVCenter

            Rectangle {
                anchors.fill: parent
                visible: !leadingBox.custom && row.iconStyle === "tile"
                radius: Theme.radiusMd
                // Neutral tiles lift with the row's tint, so they never sink into it.
                color: row.iconTone !== "neutral" ? Theme.toneSoft(row.iconTone)
                       : row.tinted ? Theme.controlHover : Theme.control
                GooseIcon {
                    anchors.centerIn: parent
                    name: row.iconName
                    size: Theme.iconSm
                    stroke: Theme.iconStroke
                    color: row.iconTone === "neutral" ? Theme.textMuted
                           : row.iconTone === "accent" ? Theme.accentText : Theme.tone(row.iconTone)
                }
            }
            GooseIcon {
                anchors.centerIn: parent
                visible: !leadingBox.custom && row.iconStyle !== "tile"
                name: row.iconName
                size: Theme.iconLg
                stroke: Theme.iconStroke
                color: Theme.textMuted
            }
            Item {
                id: leadingSlot
                anchors.centerIn: parent
                width: childrenRect.width
                height: childrenRect.height
            }
        }

        ColumnLayout {
            id: textColumn
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignVCenter
            Layout.leftMargin: row.hasLeading ? Theme.s3 : 0
            spacing: Theme.space(0.5)

            Text {
                Layout.fillWidth: true
                text: row.title
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: row.muted ? Theme.textMuted : Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontBody
                font.weight: row.selected ? Theme.weightMedium : Theme.weightRegular
            }
            Text {
                // Middle and left elision work on one line only.
                readonly property bool oneLine: row.subtitleElide === Text.ElideMiddle
                                                || row.subtitleElide === Text.ElideLeft
                Layout.fillWidth: true
                visible: text.length > 0
                text: row.subtitle
                textFormat: Text.PlainText
                wrapMode: oneLine ? Text.NoWrap : Text.Wrap
                maximumLineCount: oneLine ? 1 : Math.max(1, row.subtitleLines)
                elide: row.subtitleElide
                color: row.muted ? Theme.textSubtle : Theme.textMuted
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
            }
        }

        Text {
            visible: text.length > 0
            Layout.maximumWidth: Math.round(row.width * 0.45)
            Layout.alignment: Qt.AlignVCenter
            Layout.leftMargin: Theme.s3
            text: row.value
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: Theme.textMuted
            font.family: Theme.font
            font.pixelSize: Theme.fontBody
        }

        // Always present (never hidden): a hidden slot would hide its controls for good.
        RowLayout {
            id: trailingSlot
            Layout.fillWidth: false
            Layout.alignment: Qt.AlignVCenter
            Layout.leftMargin: trailingSlot.implicitWidth > 0 ? Theme.s3 : 0
            spacing: Theme.s2
        }

        GooseIcon {
            visible: row.accessory.length > 0
            Layout.alignment: Qt.AlignVCenter
            Layout.leftMargin: Theme.s2 - GooseMetrics.px(row.accessoryTrim[0])
            Layout.rightMargin: -GooseMetrics.px(row.accessoryTrim[1])
            name: row.accessory
            size: Theme.iconSm
            stroke: Theme.iconStroke
            color: row.selected ? Theme.accentText : Theme.textSubtle
        }
    }
}
