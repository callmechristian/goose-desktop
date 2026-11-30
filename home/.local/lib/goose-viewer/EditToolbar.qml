pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "EditLogic.js" as Edit
import "style"

// The Edit screen's floating toolbar at the bottom centre (the Edit board): Crop with its ratio pills and Rotate the
// crop while Crop is the tool, then Arrow, Box, Pen, Highlighter, Text and Blur to hide, then the four inks. It
// only raises `action(name)` ("editTool:arrow", "editInk:red", "editRatio:4:3", "editTurnRatio"); Viewer.qml's
// act() does the work. Keys show in the tooltips only.
Item {
    id: bar

    property string tool: "crop"
    property string ink: "ember"
    property string ratio: "free"
    property string turnReason: ""          // not empty: Rotate the crop has nothing to turn, and why

    signal action(string name)

    implicitWidth: panel.implicitWidth
    implicitHeight: panel.implicitHeight

    GooseShadow {
        anchors.fill: panel
        radius: panel.radius
        level: 2
    }
    Rectangle {
        id: panel
        anchors.fill: parent
        implicitWidth: row.implicitWidth + 2 * Theme.s2 - Theme.s1
        implicitHeight: row.implicitHeight + 2 * Theme.s2 - Theme.s1
        radius: Theme.radiusLg
        color: Theme.overlay
    }
    Rectangle {
        anchors.fill: panel
        radius: panel.radius
        color: Theme.clear
        border.width: Theme.hairline
        border.color: Theme.line
    }
    RowLayout {
        id: row
        anchors.centerIn: parent
        spacing: Theme.hairline * 2

        ViewerButton {
            id: cropButton
            iconName: "square-dashed"
            label: "Crop"
            keys: "C"
            selected: bar.tool === "crop"
            onClicked: bar.action("editTool:crop")
        }

        // The ratios of the crop, only while Crop is the tool.
        RowLayout {
            visible: bar.tool === "crop"
            spacing: Theme.hairline * 2

            GooseDivider { orientation: Qt.Vertical; Layout.fillHeight: false; Layout.alignment: Qt.AlignVCenter; Layout.preferredHeight: Theme.iconLg; Layout.leftMargin: Theme.s1; Layout.rightMargin: Theme.s1 }

            Repeater {
                model: Edit.RATIOS
                delegate: ViewerTextButton {
                    required property var modelData
                    size: "sm"
                    text: modelData.label
                    label: modelData.id === "free" ? "Free crop" : "Crop to " + modelData.label
                    selected: bar.ratio === modelData.id
                    onClicked: bar.action("editRatio:" + modelData.id)
                }
            }
            ViewerButton {
                id: turnButton
                iconName: "rotate-cw"
                label: "Rotate the crop"
                disabledReason: bar.turnReason
                onClicked: bar.action("editTurnRatio")
            }
        }

        GooseDivider { orientation: Qt.Vertical; Layout.fillHeight: false; Layout.alignment: Qt.AlignVCenter; Layout.preferredHeight: Theme.iconLg; Layout.leftMargin: Theme.s1; Layout.rightMargin: Theme.s1 }

        Repeater {
            model: Edit.TOOLS.filter(entry => entry.id !== "crop")
            delegate: ViewerButton {
                required property var modelData
                iconName: modelData.icon
                label: modelData.label
                keys: modelData.key
                selected: bar.tool === modelData.id
                onClicked: bar.action("editTool:" + modelData.id)
            }
        }

        GooseDivider { orientation: Qt.Vertical; Layout.fillHeight: false; Layout.alignment: Qt.AlignVCenter; Layout.preferredHeight: Theme.iconLg; Layout.leftMargin: Theme.s1; Layout.rightMargin: Theme.s1 }

        Repeater {
            model: Edit.INKS
            delegate: InkSwatch {
                required property var modelData
                ink: modelData.id
                label: modelData.label
                keys: modelData.key
                selected: bar.ink === modelData.id
                onClicked: bar.action("editInk:" + modelData.id)
            }
        }
    }
}
