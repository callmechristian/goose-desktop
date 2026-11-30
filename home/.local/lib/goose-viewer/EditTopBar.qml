import QtQuick
import QtQuick.Layouts
import "Logic.js" as Logic
import "style"

// The bar across the top while editing (the Edit board), in place of the view's: "Editing <file name>" with the
// reassurance beside it, then Undo, Redo, Cancel, Overwrite and Save copy. While a save runs Undo, Redo and
// Cancel are disabled, the button that was clicked shows a spinner and the other save button waits. It only raises
// `action(name)`; Viewer.qml's act() does the work.
Item {
    id: bar

    property string fileName: ""
    property bool canUndo: false
    property bool canRedo: false
    property string saving: ""              // "" | "copy" | "overwrite": which save is running
    property string overwriteReason: ""     // not empty: Overwrite is not offered for this picture, and why

    signal action(string name)

    implicitHeight: GooseMetrics.px(56)

    Rectangle {
        anchors.fill: parent
        color: Theme.alpha(Theme.overlay, 0.92)
    }
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: Theme.hairline
        color: Theme.line
    }
    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Theme.s4
        anchors.rightMargin: Theme.s3
        spacing: Theme.s2

        Text {
            Layout.maximumWidth: bar.width / 3
            text: "Editing " + bar.fileName
            textFormat: Text.PlainText
            elide: Text.ElideMiddle
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: Theme.fontBody
            font.weight: Theme.weightMedium
        }
        Text {
            Layout.fillWidth: true
            Layout.leftMargin: Theme.s2
            text: "Nothing changes on disk until you save"
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: Theme.textSubtle
            font.family: Theme.font
            font.pixelSize: Theme.fontSmall
        }
        ViewerButton {
            iconName: "undo-2"
            label: "Undo"
            keys: Logic.KEYS.editUndo
            enabled: bar.canUndo && bar.saving === ""
            onClicked: bar.action("editUndo")
        }
        ViewerButton {
            iconName: "redo-2"
            label: "Redo"
            keys: Logic.KEYS.editRedo
            enabled: bar.canRedo && bar.saving === ""
            onClicked: bar.action("editRedo")
        }
        GooseDivider { orientation: Qt.Vertical; Layout.fillHeight: false; Layout.alignment: Qt.AlignVCenter; Layout.preferredHeight: Theme.iconLg; Layout.leftMargin: Theme.s1; Layout.rightMargin: Theme.s1 }
        ViewerTextButton {
            objectName: "editCancelButton"
            variant: "subtle"
            text: "Cancel"
            label: "Cancel"
            keys: Logic.KEYS.editCancel
            enabled: bar.saving === ""
            onClicked: bar.action("editCancel")
        }
        ViewerTextButton {
            objectName: "editOverwriteButton"
            variant: "secondary"
            text: "Overwrite"
            label: "Overwrite the original"
            disabledReason: bar.overwriteReason
            busy: bar.saving === "overwrite"
            enabled: bar.saving === "" || bar.saving === "overwrite"
            onClicked: bar.action("editOverwrite")
        }
        ViewerTextButton {
            objectName: "editSaveButton"
            variant: "primary"
            text: "Save copy"
            label: "Save a copy"
            keys: Logic.KEYS.editSave
            busy: bar.saving === "copy"
            enabled: bar.saving === "" || bar.saving === "copy"
            onClicked: bar.action("editSave")
        }
    }
}
