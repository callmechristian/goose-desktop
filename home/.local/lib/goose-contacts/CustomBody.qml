pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "PersonLogic.js" as Person

// The custom fields of a contact as label + value rows (a link opens nothing by itself; it is shown as a link), with the
// templates not used here yet as dashed "+ name" ghosts.
ColumnLayout {
    id: body
    property var contact: null
    property var schema: ({vocab: {}, custom_templates: []})
    signal fieldRequested(string key, string tab)
    readonly property var list: contact ? Person.listOf(contact.custom) : []
    readonly property var templates: (schema.custom_templates || []).filter(template => !body.list.some(entry => entry.name.toLowerCase() === template.name.toLowerCase()))
    spacing: GooseMetrics.px(6)
    objectName: "customBody"

    Repeater {
        model: body.list
        delegate: Rectangle {
            id: row
            required property var modelData
            Layout.fillWidth: true
            implicitHeight: GooseMetrics.px(40)
            radius: GooseMetrics.px(10)
            color: rowArea.containsMouse ? P.controlHover : P.control
            border.width: GooseMetrics.border
            border.color: P.line
            RowLayout {
                anchors { fill: parent; leftMargin: GooseMetrics.px(12); rightMargin: GooseMetrics.px(12) }
                spacing: GooseMetrics.px(10)
                Text { Layout.preferredWidth: GooseMetrics.px(120); text: row.modelData.name; color: P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); font.weight: Font.Medium; elide: Text.ElideRight }
                Text {
                    Layout.fillWidth: true
                    text: row.modelData.value.length ? (row.modelData.type === "date" ? Person.entryDate(row.modelData.value) || row.modelData.value : row.modelData.value) : "Unknown"
                    color: row.modelData.value.length ? (row.modelData.type === "url" ? P.accentText : P.text) : P.subtle
                    font.family: Style.font; font.pixelSize: GooseMetrics.px(14); font.italic: row.modelData.value.length === 0
                    elide: Text.ElideRight
                }
            }
            MouseArea { id: rowArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: body.fieldRequested("custom", "") }
        }
    }
    Flow {
        Layout.fillWidth: true
        spacing: GooseMetrics.px(6)
        Repeater {
            model: body.templates
            delegate: AddChip { required property var modelData; objectName: "template_" + modelData.name; label: modelData.name; onClicked: body.fieldRequested("custom", "template:" + modelData.name) }
        }
        AddChip { objectName: "add_custom"; label: body.list.length || body.templates.length ? "New field" : "Add a field of your own"; hot: body.list.length === 0 && body.templates.length === 0; onClicked: body.fieldRequested("custom", "add") }
    }
}
