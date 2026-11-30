import QtQuick
import QtQuick.Layouts

// A labelled form field: the label (and optional trailing note) above the
// control, a helper line below. The control is the child; give it
// Layout.fillWidth: true. A control without an accessible name gets the label.
//     GooseField {
//         label: "Endpoint"; helper: "Ollama listens on port 11434."
//         GooseTextField { Layout.fillWidth: true; text: "http://192.168.1.20:11434" }
//     }
// Errors belong to the control (GooseTextField.error / errorText); the helper
// hides while the control shows an error, so only one line sits below it.
ColumnLayout {
    id: field

    property string label
    property string helper
    property string note                    // right of the label: "Optional", "12 / 280"
    default property alias content: slot.data

    readonly property Item control: slot.children.length > 0 ? slot.children[0] : null
    readonly property bool controlShowsError: !!control && control.showErrorText === true

    spacing: Theme.space(1.5)

    function nameControl() {
        if (control && label.length > 0 && !control.Accessible.name)
            control.Accessible.name = label
    }
    Component.onCompleted: nameControl()
    onControlChanged: nameControl()

    RowLayout {
        visible: field.label.length > 0 || field.note.length > 0
        Layout.fillWidth: true
        spacing: Theme.s2
        // Label and note sit on one baseline (13 and 12px type).
        Text {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignBaseline
            text: field.label
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: Theme.textMuted
            font.family: Theme.font
            font.pixelSize: Theme.fontSmall
            font.weight: Theme.weightMedium
        }
        Text {
            visible: text.length > 0
            Layout.alignment: Qt.AlignBaseline
            text: field.note
            textFormat: Text.PlainText
            color: Theme.textSubtle
            font.family: Theme.font
            font.pixelSize: Theme.fontCaption
            font.features: { "tnum": 1 }
        }
    }

    ColumnLayout {
        id: slot
        Layout.fillWidth: true
        spacing: 0
    }

    Text {
        Layout.fillWidth: true
        visible: text.length > 0 && !field.controlShowsError
        text: field.helper
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        color: Theme.textSubtle
        font.family: Theme.font
        font.pixelSize: Theme.fontCaption
    }
}
