import QtQuick
import QtQuick.Layouts

// The settings/list pattern: an optional title + description above a card of
// GooseRows separated by hairlines that start at the text edge.
//     GooseRowGroup {
//         title: "Dock"; description: "Choose when the bottom bar takes space."
//         GooseRow { title: "Smart hide"; trailing: GooseSwitch { checked: true } }
//         GooseRow { iconName: "layers"; title: "Workspaces"; clickable: true }
//     }
// level 0 is a card on the window background, level 1 on a surface. inset turns
// it into a quiet list (rounded hover rows, no separators), e.g. inside popups.
// `notice` holds a GooseNotice (or a few, 8 apart) between the header and the
// card, 12 from each: what is wrong with this group, or a state it is in. Show
// and hide the notice itself; the slot takes no room while nothing in it shows.
// A group without rows draws no card: a header and its notice over content of
// your own (a ListView that follows the group).
//     GooseRowGroup {
//         title: "Sound"
//         notice: GooseNotice { visible: error.length > 0; tone: "danger"; heading: "That change didn't apply"
//                               text: error; actionText: "Try again"; onActionTriggered: retry() }
//         GooseRow { ... }
//     }
Item {
    id: group

    property string title
    property string description
    property alias headerTrailing: headerTrailingRow.data
    property alias notice: noticeColumn.data
    property int level: 0
    property color fill: level > 0 ? Theme.raised : Theme.surface
    property bool hairline: true
    property real radius: Theme.radiusLg
    property bool inset: false
    default property alias rows: rowColumn.data

    readonly property bool hasHeader: title.length > 0 || description.length > 0
                                      || headerTrailingRow.children.length > 0
    // True while a notice in the slot is shown (a laid-out child; a hidden one takes no room).
    readonly property bool hasNotice: noticeColumn.implicitHeight > 0
    // Declared rows (or Repeaters), shown or not: without any, the group draws no card.
    readonly property bool hasRows: rowColumn.children.length > 0
    readonly property real rowsImplicitWidth: {
        let w = 0
        for (let i = 0; i < rowColumn.children.length; ++i)
            w = Math.max(w, rowColumn.children[i].implicitWidth || 0)
        return w
    }

    // Notices wrap to the group's width, so they never widen it.
    implicitWidth: Math.max(headerLayout.implicitWidth, rowsImplicitWidth)
    implicitHeight: hasRows ? card.y + card.height
                  : hasNotice ? noticeColumn.y + noticeColumn.height
                  : hasHeader ? headerLayout.height : 0
    Accessible.role: Accessible.Grouping
    Accessible.name: title
    Accessible.description: description

    ColumnLayout {
        id: headerLayout
        visible: group.hasHeader
        width: parent.width
        spacing: Theme.space(0.5)

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s2
            Text {
                Layout.fillWidth: true
                visible: text.length > 0
                text: group.title
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontHeading      // = card and section titles
                font.weight: Theme.weightSemibold
            }
            RowLayout {
                id: headerTrailingRow
                visible: children.length > 0
                spacing: Theme.s2
            }
        }
        Text {
            Layout.fillWidth: true
            visible: text.length > 0
            text: group.description
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            color: Theme.textMuted
            font.family: Theme.font
            font.pixelSize: Theme.fontSmall
        }
    }

    // Always present (never hidden by its children's visibility), so a notice that
    // starts hidden can show later; it lays out only its visible children.
    ColumnLayout {
        id: noticeColumn
        y: group.hasHeader ? headerLayout.height + Theme.s3 : 0
        width: parent.width
        spacing: Theme.s2
    }

    Rectangle {
        id: card
        visible: group.hasRows
        y: noticeColumn.y + (group.hasNotice ? noticeColumn.height + Theme.s3 : 0)
        width: parent.width
        height: rowColumn.height + (group.inset ? 2 * Theme.s1 : 0)
        radius: group.radius
        color: group.fill

        Column {
            id: rowColumn
            // Read by GooseRow through its parent.
            readonly property real gooseGroupRadius: group.radius
            readonly property bool gooseRowInset: group.inset
            y: group.inset ? Theme.s1 : 0
            width: parent.width
        }

        // Drawn over the rows so hover tints never cover the edge.
        Rectangle {
            anchors.fill: parent
            visible: group.hairline
            radius: group.radius
            color: "transparent"
            border.width: Theme.hairline
            border.color: Theme.line
        }
    }
}
