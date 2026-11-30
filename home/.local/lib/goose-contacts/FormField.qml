import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style

// Labeled single-line editor field, tool look: mono micro-label over a sunken field.
ColumnLayout {
    id: field
    property string label: ""
    property alias text: input.text
    property alias placeholderText: input.placeholderText
    property alias input: input
    property bool invalid: false
    signal textEdited()
    spacing: GooseMetrics.px(5)
    MonoLabel { text: field.label; visible: field.label.length > 0 }
    TextField {
        id: input
        Layout.fillWidth: true
        implicitHeight: GooseMetrics.px(38)
        color: Style.text
        font.family: Style.font
        font.pixelSize: GooseMetrics.fontBody
        placeholderTextColor: Style.subtle
        onTextEdited: field.textEdited()
        background: Rectangle {
            color: "#0E1012"
            radius: GooseMetrics.controlRadius
            border.width: GooseMetrics.border
            border.color: field.invalid ? Style.red : input.activeFocus ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
        }
    }
}
