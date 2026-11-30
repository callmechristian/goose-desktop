pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "style"

// ? : every key of the viewer, in the kit's popup. The data is below, one list for the whole app
// (the menus and tooltips get their keys from Logic.KEYS).
GoosePopup {
    id: guide

    title: "Keyboard shortcuts"
    placement: "center"
    preferredWidth: GooseMetrics.px(620)
    maxWidth: GooseMetrics.px(680)

    readonly property var sections: [
        {title: "Browse", items: [
            {keys: "Left", text: "Previous photo"}, {keys: "Right", text: "Next photo"},
            {keys: "Home", text: "First photo"}, {keys: "End", text: "Last photo"},
            {keys: "G", text: "Grid of the folder"}, {keys: "Space", text: "Pause an animation, else next"},
            {keys: "Esc", text: "Close the top thing, then the window"}, {keys: "Q", text: "Close the window"}]},
        {title: "Zoom and view", items: [
            {keys: "+", text: "Zoom in"}, {keys: "-", text: "Zoom out"},
            {keys: "1", text: "Real size"}, {keys: "0", text: "Fit or real size"},
            {keys: "Ctrl+0", text: "Fit to window"}, {keys: "F", text: "Full screen"},
            {keys: "R", text: "Rotate view right"}, {keys: "Shift+R", text: "Rotate view left"},
            {keys: "H", text: "Flip view"}, {keys: "B", text: "Background: dark, light, checkerboard"},
            {keys: "T", text: "Hide or show the controls"},
            {keys: "Click", text: "Click the photo: hide or show the controls"}]},
        {title: "This photo", items: [
            {keys: "I", text: "Info"}, {keys: "F2", text: "Rename"},
            {keys: "Ctrl+C", text: "Copy image"}, {keys: "Ctrl+Shift+C", text: "Copy path"},
            {keys: "C", text: "Crop"}, {keys: "E", text: "Mark up"},
            {keys: "Del", text: "Move to Trash"}, {keys: "Ctrl+Z", text: "Undo the last Trash or save"}]},
        {title: "While editing", items: [
            {keys: "C", text: "Crop"}, {keys: "A", text: "Arrow"}, {keys: "B", text: "Box"}, {keys: "P", text: "Pen"},
            {keys: "H", text: "Highlighter"}, {keys: "T", text: "Text"}, {keys: "X", text: "Blur to hide"},
            {keys: "1", text: "Ember, 2 red, 3 yellow, 4 white"}, {keys: "Ctrl+Z", text: "Undo"},
            {keys: "Ctrl+Shift+Z", text: "Redo"}, {keys: "Ctrl+S", text: "Save copy"}, {keys: "Esc", text: "Cancel"}]},
        {title: "In the grid", items: [
            {keys: "Enter", text: "Open the photo"}, {keys: "Space", text: "Select or deselect"},
            {keys: "Ctrl+A", text: "Select all"}, {keys: "Shift+Left", text: "Extend the selection"},
            {keys: "+", text: "Bigger tiles"}, {keys: "-", text: "Smaller tiles"},
            {keys: "Ctrl+C", text: "Copy the selection as files"}, {keys: "Del", text: "Trash the selection"}]}
    ]

    GridLayout {
        Layout.fillWidth: true
        columns: guide.width > GooseMetrics.px(560) ? 2 : 1
        columnSpacing: Theme.s6
        rowSpacing: Theme.s4

        Repeater {
            model: guide.sections
            delegate: ColumnLayout {
                id: section
                required property var modelData
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignTop
                spacing: Theme.s1

                Text {
                    text: section.modelData.title
                    textFormat: Text.PlainText
                    color: Theme.textMuted
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                    font.weight: Theme.weightSemibold
                    Layout.bottomMargin: Theme.s1
                }
                Repeater {
                    model: section.modelData.items
                    delegate: RowLayout {
                        id: line
                        required property var modelData
                        Layout.fillWidth: true
                        spacing: Theme.s3
                        Text {
                            Layout.fillWidth: true
                            text: line.modelData.text
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: Theme.text
                            font.family: Theme.font
                            font.pixelSize: Theme.fontBody
                        }
                        GooseKbd {
                            text: line.modelData.keys
                            size: "sm"
                        }
                    }
                }
            }
        }
    }
}
