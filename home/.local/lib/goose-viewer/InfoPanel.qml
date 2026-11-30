pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "Logic.js" as Logic
import "style"

// The info panel (C-rail.dc.html's right-hand panel): the file name with a rename pencil, then
// rows of Taken, Camera, Settings, Size, File, Folder and Place, only for what the helper found.
// Hover a row to copy its value; Folder shows the folder and Place opens a map (links).
Rectangle {
    id: panel

    property string fileName: ""
    property var rows: []                   // Logic.infoRows(...)
    property bool loading: false            // the helper has not answered yet

    signal copyRequested(string value, string label)
    signal linkActivated(string kind)
    signal renameRequested()

    implicitWidth: GooseMetrics.px(300)
    color: Theme.surface
    Accessible.role: Accessible.Pane
    Accessible.name: "Info"

    Rectangle {
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: Theme.hairline
        color: Theme.line
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: Theme.s4
        anchors.leftMargin: Theme.s2 + Theme.hairline
        anchors.rightMargin: Theme.s2
        spacing: Theme.hairline * 2

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.s2
            Layout.bottomMargin: Theme.s3
            spacing: Theme.s2
            Text {
                Layout.fillWidth: true
                text: panel.fileName
                textFormat: Text.PlainText
                elide: Text.ElideMiddle
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontHeading
                font.weight: Theme.weightSemibold
            }
            GooseIconButton {
                iconName: "pencil"
                size: "sm"
                hint: "Rename (F2)"
                onClicked: panel.renameRequested()
            }
        }

        Repeater {
            model: panel.rows
            delegate: Item {
                id: row
                required property var modelData
                readonly property bool isLink: modelData.link.length > 0
                Layout.fillWidth: true
                Layout.preferredHeight: Math.max(Theme.rowHeight, valueText.implicitHeight + 2 * Theme.s3)
                Accessible.role: Accessible.StaticText
                Accessible.name: modelData.label + ": " + modelData.value

                Rectangle {
                    anchors.fill: parent
                    radius: Theme.radiusSm
                    color: rowHover.hovered ? Theme.hoverTint : Theme.clear
                    Behavior on color {
                        enabled: Theme.motion
                        ColorAnimation { duration: Theme.durFast }
                    }
                }
                HoverHandler {
                    id: rowHover
                }
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.s2
                    anchors.rightMargin: Theme.s1
                    spacing: Theme.s3
                    Text {
                        Layout.preferredWidth: GooseMetrics.px(76)
                        Layout.alignment: Qt.AlignVCenter
                        text: row.modelData.label
                        textFormat: Text.PlainText
                        color: Theme.textSubtle
                        font.family: Theme.font
                        font.pixelSize: Theme.fontSmall
                    }
                    Text {
                        id: valueText
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        text: row.modelData.value
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        color: row.isLink ? (linkArea.containsMouse ? Theme.accentHover : Theme.accentText) : Theme.text
                        font.family: Theme.font
                        font.pixelSize: Theme.fontBody
                        font.underline: row.isLink && linkArea.containsMouse
                        MouseArea {
                            id: linkArea
                            anchors.fill: parent
                            enabled: row.isLink
                            hoverEnabled: true
                            cursorShape: row.isLink ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: panel.linkActivated(row.modelData.link)
                        }
                    }
                    GooseIconButton {
                        Layout.alignment: Qt.AlignVCenter
                        iconName: "copy"
                        size: "sm"
                        hint: "Copy " + row.modelData.label.toLowerCase()
                        opacity: rowHover.hovered ? 1 : 0
                        enabled: rowHover.hovered
                        onClicked: panel.copyRequested(row.modelData.value, row.modelData.label)
                    }
                }
            }
        }

        // Rows still on their way.
        Repeater {
            model: panel.loading ? 3 : 0
            delegate: GooseSkeleton {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.s2
                Layout.rightMargin: Theme.s2
                Layout.preferredHeight: Theme.s4
                Layout.topMargin: Theme.s3
            }
        }

        GooseDivider {
            Layout.topMargin: Theme.s2
            Layout.leftMargin: Theme.s2
            Layout.rightMargin: Theme.s2
        }
        Text {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.s2
            Layout.rightMargin: Theme.s2
            Layout.topMargin: Theme.s2
            text: "Hover a value to copy it. Location opens in your map app."
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            color: Theme.textSubtle
            font.family: Theme.font
            font.pixelSize: Theme.fontCaption
        }
        Item {
            Layout.fillHeight: true
        }
    }
}
