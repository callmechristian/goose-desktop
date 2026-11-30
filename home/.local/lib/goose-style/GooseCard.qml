import QtQuick
import QtQuick.Layouts

// A rounded surface with an optional header and a vertical content column.
//     GooseCard {
//         title: "Storage"; subtitle: "212 GB free"
//         trailing: GooseButton { text: "Manage"; size: "sm" }
//         GooseProgress { Layout.fillWidth: true; value: 0.62 }
//     }
// level 0 sits on the window background (Theme.surface); level 1 sits on a
// surface (Theme.raised). Children are laid out by a ColumnLayout, so they can
// use Layout.fillWidth.
Item {
    id: card

    property string title
    property string subtitle
    property int level: 0
    property color fill: level > 0 ? Theme.raised : Theme.surface
    property bool hairline: true
    property int elevation: 0           // GooseShadow level; 0 = flat
    property int padding: Theme.s4
    property int spacing: Theme.s3
    property real radius: Theme.radiusLg
    property alias trailing: trailingRow.data
    default property alias content: body.data

    readonly property bool hasHeader: title.length > 0 || subtitle.length > 0 || trailingRow.children.length > 0

    implicitWidth: layout.implicitWidth + 2 * padding
    implicitHeight: layout.implicitHeight + 2 * padding
    Accessible.role: Accessible.Grouping
    Accessible.name: title

    GooseShadow {
        anchors.fill: parent
        radius: card.radius
        level: card.elevation
        visible: card.elevation > 0
    }

    Rectangle {
        anchors.fill: parent
        radius: card.radius
        color: card.fill
        // The hairline is drawn over the fill (as GooseRowGroup does), so an
        // elevated card reads the same over any window behind it.
        Rectangle {
            anchors.fill: parent
            visible: card.hairline
            radius: parent.radius
            color: "transparent"
            border.width: Theme.hairline
            border.color: Theme.line
        }
    }

    ColumnLayout {
        id: layout
        anchors.fill: parent
        anchors.margins: card.padding
        spacing: card.spacing

        RowLayout {
            visible: card.hasHeader
            Layout.fillWidth: true
            spacing: Theme.s3

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Theme.space(0.5)
                Text {
                    Layout.fillWidth: true
                    visible: text.length > 0
                    text: card.title
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontHeading
                    font.weight: Theme.weightSemibold
                }
                Text {
                    Layout.fillWidth: true
                    visible: text.length > 0
                    text: card.subtitle
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    color: Theme.textMuted
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                }
            }
            RowLayout {
                id: trailingRow
                visible: children.length > 0
                Layout.alignment: Qt.AlignVCenter
                spacing: Theme.s2
            }
        }

        ColumnLayout {
            id: body
            visible: children.length > 0
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: card.spacing
        }
    }
}
