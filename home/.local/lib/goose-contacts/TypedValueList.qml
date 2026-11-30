import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style

// Structured multi-value editor: rows of {type, value} with a fixed TYPE
// vocabulary. Clicking the type tag cycles the vocabulary (spec §10).
ColumnLayout {
    id: list
    property string label: ""
    property string addLabel: "Add"
    property string placeholder: ""
    property var vocabulary: ["home", "work", "other"]
    property var entries: []
    spacing: GooseMetrics.px(5)

    function assign(next) { entries = next; }
    function addRow() { assign(entries.concat([{value: "", type: vocabulary[0]}])); }
    function removeRow(index) { assign(entries.slice(0, index).concat(entries.slice(index + 1))); }
    function updateValue(index, value) {
        // In-place mutation: reassigning the array here would rebuild the
        // Repeater delegates and steal focus on every keystroke.
        entries[index].value = value;
    }
    function cycleType(index) {
        const at = vocabulary.indexOf(entries[index].type);
        const type = vocabulary[(at + 1) % vocabulary.length];
        const next = entries.slice();
        next[index] = {value: entries[index].value, type: type};
        assign(next);
    }

    MonoLabel { text: list.label; visible: list.label.length > 0 }
    Repeater {
        model: list.entries
        delegate: RowLayout {
            id: row
            required property var modelData
            required property int index
            Layout.fillWidth: true
            spacing: GooseMetrics.px(6)
            Button {
                id: typeButton
                implicitWidth: GooseMetrics.px(58)
                implicitHeight: GooseMetrics.px(38)
                hoverEnabled: true
                Accessible.name: list.label + " type, currently " + row.modelData.type + ". Activate to change."
                onClicked: list.cycleType(row.index)
                contentItem: Text {
                    id: typeLabel
                    text: row.modelData.type
                    color: Style.focus
                    font.family: Style.mono
                    font.pixelSize: GooseMetrics.px(10.5)
                    font.weight: Font.DemiBold
                    font.capitalization: Font.AllUppercase
                    font.letterSpacing: 0.6
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                }
                background: Rectangle {
                    radius: GooseMetrics.controlRadius
                    color: typeButton.down ? Qt.rgba(0.851, 0.545, 0.373, 0.28) : typeButton.hovered ? Qt.rgba(0.851, 0.545, 0.373, 0.2) : Qt.rgba(0.851, 0.545, 0.373, 0.14)
                    border.width: GooseMetrics.border
                    border.color: typeButton.visualFocus ? Style.text : Qt.rgba(0.851, 0.545, 0.373, 0.3)
                }
            }
            TextField {
                id: valueInput
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(38)
                text: row.modelData.value
                placeholderText: list.placeholder
                placeholderTextColor: Style.subtle
                color: Style.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontBody
                onTextEdited: list.updateValue(row.index, text)
                background: Rectangle {
                    color: "#0E1012"
                    radius: GooseMetrics.controlRadius
                    border.width: GooseMetrics.border
                    border.color: valueInput.activeFocus ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
                }
            }
            ContactButton {
                iconName: "x"
                implicitWidth: GooseMetrics.px(38)
                implicitHeight: GooseMetrics.px(38)
                Accessible.name: "Remove this " + list.label.toLowerCase() + " row"
                onClicked: list.removeRow(row.index)
            }
        }
    }
    ContactButton {
        text: list.addLabel
        iconName: "plus"
        implicitHeight: GooseMetrics.px(30)
        onClicked: list.addRow()
    }
}
