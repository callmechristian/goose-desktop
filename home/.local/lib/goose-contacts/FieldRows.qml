pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person

// The registry's fields of one panel as label + value rows (work and studies, "about": birthplace, nationality, looks, how we
// met...), for the types that have no panel of their own. A filled field draws its chips or its dated timeline rows; an
// unknown one is a dashed "+ label". `fields` is what to show, in order.
ColumnLayout {
    id: rows
    property var contact: null
    property var schema: ({vocab: {}})
    property var fields: []
    property real nowMs: Date.now()
    signal fieldRequested(string key, string tab)
    spacing: 0
    objectName: "fieldRows"

    // Work and education history lines: "2019 - now", the organisation, the role.
    function spanText(entry) {
        const from = Person.entryDate(entry.from || "");
        const to = Person.entryDate(entry.to || "");
        if (!from && !to) return "";
        return (from || "?") + " – " + (to || "now");
    }

    Repeater {
        model: rows.fields
        delegate: Item {
            id: row
            required property var modelData
            required property int index
            readonly property var field: modelData
            readonly property bool filled: Profile.isFilled(rows.contact, field)
            readonly property var value: Profile.valueOf(rows.contact, field)
            readonly property bool timeline: field.type === "entry-list" && (field.key === "work_history" || field.key === "education_history")
            Layout.fillWidth: true
            implicitHeight: body.implicitHeight + 2 * GooseMetrics.px(9)
            objectName: "fieldRow_" + field.key
            Rectangle { visible: row.index > 0; anchors { left: parent.left; right: parent.right; top: parent.top } height: GooseMetrics.border; color: P.line }
            RowLayout {
                id: body
                anchors { left: parent.left; right: parent.right; top: parent.top; topMargin: GooseMetrics.px(9) }
                spacing: GooseMetrics.px(12)
                Text {
                    Layout.preferredWidth: GooseMetrics.px(104)
                    Layout.alignment: Qt.AlignTop
                    Layout.topMargin: GooseMetrics.px(6)
                    text: row.field.label
                    color: P.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(12.5)
                    font.weight: Font.Medium
                    wrapMode: Text.WordWrap
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(6)
                    // chips
                    FieldChips {
                        Layout.fillWidth: true
                        visible: row.filled && !row.timeline && row.field.type !== "multiline" && row.field.type !== "relation"
                        addable: true
                        onAddClicked: rows.fieldRequested(row.field.key, "add")
                        field: row.field
                        contact: rows.contact
                        schema: rows.schema
                        nowMs: rows.nowMs
                        onClicked: rows.fieldRequested(row.field.key, "")
                    }
                    // dated timeline rows
                    Repeater {
                        model: row.filled && row.timeline ? row.value : []
                        delegate: Rectangle {
                            id: line
                            required property var modelData
                            required property int index
                            Layout.fillWidth: true
                            implicitHeight: GooseMetrics.px(40)
                            radius: GooseMetrics.px(10)
                            color: lineArea.containsMouse ? P.controlHover : P.control
                            border.width: GooseMetrics.border
                            border.color: P.line
                            RowLayout {
                                anchors { fill: parent; leftMargin: GooseMetrics.px(10); rightMargin: GooseMetrics.px(10) }
                                spacing: GooseMetrics.px(10)
                                PIcon { name: row.field.key === "work_history" ? "briefcase" : "graduation-cap"; size: GooseMetrics.px(15); stroke: 1.9; color: P.teal }
                                Text { Layout.fillWidth: true; text: line.modelData.value + (line.modelData.role ? " · " + line.modelData.role : ""); color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(13.5); font.weight: Font.DemiBold; elide: Text.ElideRight }
                                Text { visible: text.length > 0; text: rows.spanText(line.modelData); color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10.5); font.letterSpacing: 0.5 }
                            }
                            MouseArea { id: lineArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: rows.fieldRequested(row.field.key, "edit:" + line.index) }
                        }
                    }
                    Text {
                        visible: row.filled && row.field.type === "multiline"
                        Layout.fillWidth: true
                        text: String(row.value)
                        color: P.text
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(14)
                        wrapMode: Text.WordWrap
                    }
                    // a relation list (introduced by) reads as names
                    Flow {
                        visible: row.filled && row.field.type === "relation"
                        Layout.fillWidth: true
                        spacing: GooseMetrics.px(6)
                        Repeater {
                            model: row.filled && row.field.type === "relation" ? Person.listOf(row.value) : []
                            delegate: EmojiChip { required property var modelData; iconName: "user-plus"; label: modelData.name || modelData.value; clickable: true; onClicked: rows.fieldRequested(row.field.key, "") }
                        }
                    }
                    Flow {
                        visible: !row.filled || row.timeline || row.field.type === "relation"
                        Layout.fillWidth: true
                        spacing: GooseMetrics.px(6)
                        AddChip {
                            objectName: "add_" + row.field.key
                            label: row.field.label
                            iconOnly: row.filled
                            small: true
                            onClicked: rows.fieldRequested(row.field.key, row.filled || row.timeline ? "add" : "")
                        }
                    }
                }
            }
        }
    }
}
