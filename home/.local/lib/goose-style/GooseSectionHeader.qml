import QtQuick
import QtQuick.Layouts

// Heading for a page, a section or a group of list rows, with optional description,
// leading and trailing items.
//   style "page":     page title (Theme.fontTitle) + body-size description
//   style "heading":  section title (Theme.fontHeading) + small description
//   style "label":    a group label above list rows ("Today", "Actions  122"): fontCaption
//                     medium textMuted, starting on the rows' content edge (indent, an
//                     inset row's padding), with an optional count in textSubtle tabular
//                     figures on their trailing edge. It carries the list rhythm: s4 above
//                     (s1 for a list's first label: first: true) and 6 below.
//   style "overline": micro uppercase label for dense lists (use sparingly)
// countInline: true puts the count right after the title ("Agents  3", textSubtle, tabular figures,
//   the label's type) instead of on the trailing edge: for a table's section labels, where a
//   figure far to the right would be read as a column.
// clickable makes the header a disclosure button (a section that opens and closes): a chevron
//   after the title (expanded: chevron-down, else chevron-right), hover and press tints, and a
//   clicked() signal. current draws the table's keyboard cursor on it (the 12% warm-white pill and
//   the 3x16 Ember bar, as GooseTableRow). The chevron follows the title, so every label keeps one
//   left edge. A clickable header is a Button for screen readers, described "Expanded" or "Collapsed".
// Defaults keep today's look: not clickable, the count on the trailing edge.
Item {
    id: header

    property string title
    property string description
    property string style: "heading"
    property alias trailing: trailingRow.data
    property alias leading: leadingRow.data
    property int count: -1                  // a trailing count ("122"); negative hides it
    property string countLabel: ""          // its accessible text ("3 notifications"); default the number
    property bool first: false              // label: the list's first label sits closer to the top
    property bool countInline: false        // the count follows the title instead of trailing
    property bool clickable: false          // a disclosure button: chevron, hover, press, clicked()
    property bool expanded: false           // clickable: the chevron points down
    property bool current: false            // clickable: the table's keyboard cursor
    property string previewState: ""        // "" | "hover" | "pressed" (galleries)
    signal clicked()
    property real indent: label ? Theme.s3 : 0
    property real topPadding: label ? (first ? Theme.s1 : Theme.s4) : 0
    property real bottomPadding: label ? Theme.space(1.5) : 0

    readonly property bool page: style === "page"
    readonly property bool overline: style === "overline"
    readonly property bool label: style === "label"
    readonly property bool hasCount: count >= 0
    readonly property bool showHover: clickable && (area.containsMouse || previewState === "hover")
    readonly property bool showPressed: clickable && (area.pressed || previewState === "pressed")
    // The title keeps its natural width (and elides when short of room) when something follows it.
    readonly property bool titleHugged: (hasCount && countInline) || clickable
    readonly property int titleSize: page ? Theme.fontTitle : overline ? Theme.fontMicro
                                   : label ? Theme.fontCaption : Theme.fontHeading

    implicitWidth: layout.implicitWidth + 2 * indent
    implicitHeight: topPadding + layout.implicitHeight + bottomPadding
    Accessible.role: clickable ? Accessible.Button : Accessible.Heading
    Accessible.name: title
    Accessible.description: [clickable ? (expanded ? "Expanded" : "Collapsed") : "",
                             description.length > 0 ? description
                             : hasCount ? (countLabel.length > 0 ? countLabel : String(count)) : ""]
                            .filter(part => part.length > 0).join(", ")
    Accessible.onPressAction: if (clickable) header.clicked()

    // The pill (as GooseTableRow's), centred on the label's line.
    Rectangle {
        visible: header.clickable
        x: Theme.s1
        width: header.width - 2 * Theme.s1
        height: Theme.controlSm
        y: Math.max(0, Math.round(header.topPadding + layout.implicitHeight / 2 - height / 2))
        radius: Theme.radiusSm
        color: header.current ? Theme.alpha(Theme.text, header.showPressed ? 0.15 : 0.12)
             : header.showPressed ? Theme.pressTint : header.showHover ? Theme.hoverTint : Theme.clear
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
            opacity: header.current ? 1 : 0
            Behavior on opacity {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durFast }
            }
        }
    }
    MouseArea {
        id: area
        anchors.fill: parent
        enabled: header.clickable
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton
        onClicked: header.clicked()
    }

    RowLayout {
        id: layout
        x: header.indent
        y: header.topPadding
        width: Math.max(0, parent.width - 2 * header.indent)
        spacing: header.label ? Theme.s2 : Theme.s3

        RowLayout {
            id: leadingRow
            visible: children.length > 0
            Layout.alignment: header.page ? Qt.AlignTop : Qt.AlignVCenter
            spacing: Theme.s2
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: header.page ? Theme.s1 : Theme.space(0.5)

            RowLayout {
                id: titleRow
                Layout.fillWidth: true
                spacing: Theme.s2

                Text {
                    id: titleText
                    Layout.fillWidth: !header.titleHugged
                    text: header.title
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: header.overline ? Theme.textSubtle : header.label ? Theme.textMuted : Theme.text
                    font.family: Theme.font
                    font.pixelSize: header.titleSize
                    font.weight: header.label ? Theme.weightMedium : Theme.weightSemibold
                    font.letterSpacing: header.overline ? Theme.trackingWide : header.page ? Theme.trackingTight : 0
                    font.capitalization: header.overline ? Font.AllUppercase : Font.MixedCase
                }
                Text {
                    visible: header.hasCount && header.countInline
                    text: visible ? String(header.count) : ""
                    textFormat: Text.PlainText
                    color: Theme.textSubtle
                    font.family: Theme.font
                    font.pixelSize: header.titleSize
                    font.features: { "tnum": 1 }
                }
                GooseIcon {
                    visible: header.clickable
                    name: header.expanded ? "chevron-down" : "chevron-right"
                    size: Theme.iconXs
                    stroke: Theme.iconStroke
                    color: Theme.textSubtle
                }
                Item {
                    visible: header.titleHugged
                    Layout.fillWidth: true
                    Layout.preferredHeight: 1
                }
            }
            Text {
                Layout.fillWidth: true
                visible: text.length > 0
                text: header.description
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                color: header.label ? Theme.textSubtle : Theme.textMuted
                font.family: Theme.font
                font.pixelSize: header.page ? Theme.fontBody : header.label ? Theme.fontCaption : Theme.fontSmall
            }
        }
        RowLayout {
            id: trailingRow
            visible: children.length > 0
            Layout.alignment: header.page ? Qt.AlignBottom : Qt.AlignVCenter
            spacing: Theme.s2
        }
        Text {
            visible: header.hasCount && !header.countInline
            Layout.alignment: header.page ? Qt.AlignBottom : Qt.AlignVCenter
            text: header.hasCount ? String(header.count) : ""
            textFormat: Text.PlainText
            color: Theme.textSubtle
            font.family: Theme.font
            font.pixelSize: header.label || header.overline ? header.titleSize : Theme.fontSmall
            font.features: { "tnum": 1 }
        }
    }
}
