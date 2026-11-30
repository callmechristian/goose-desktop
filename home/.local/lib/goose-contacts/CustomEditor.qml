pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person

// Custom fields (CONTACTS-HUB.md 11.1): the user's own typed fields on one contact (text, date, link, number, choice), and the
// templates that make them reusable on any contact. A template chip adds its field; "New field" defines one (and can keep it
// as a template for every contact). The value of a field is typed in place.
ColumnLayout {
    id: ed
    property var field: ({})
    property var value: null
    property var schema: ({vocab: {}, custom_templates: []})
    property string hint: ""
    signal edited(var next)
    signal templateSaveRequested(var template)
    signal templateDeleteRequested(string name)
    readonly property var list: Person.listOf(value)
    readonly property var templates: schema.custom_templates || []
    readonly property var typeList: Person.vocabList(schema, "custom_types")
    property bool creating: false
    property bool manage: false
    property string newType: "text"
    spacing: GooseMetrics.px(10)
    objectName: "customEditor"

    function has(name) { return list.some(entry => entry.name.toLowerCase() === name.toLowerCase()); }
    function templateOf(name) { return templates.find(item => item.name.toLowerCase() === name.toLowerCase()) || null; }
    function addFrom(template) {
        if (has(template.name)) return;
        edited(list.concat([{name: template.name, type: template.type, value: ""}]));
    }
    function createField() {
        const name = nameField.text.replace(/\s+/g, " ").trim();
        if (!name.length || has(name)) return;
        const options = optionsField.text.split(",").map(text => text.trim()).filter(text => text.length);
        edited(list.concat([{name: name, type: newType, value: ""}]));
        if (saveBox.checked) {
            const template = {name: name, type: newType};
            if (newType === "enum" && options.length) template.options = options;
            templateSaveRequested(template);
        }
        nameField.text = "";
        optionsField.text = "";
        creating = false;
    }
    Component.onCompleted: {
        if (hint.indexOf("template:") === 0) { const found = templateOf(hint.slice(9)); if (found) addFrom(found); }
        else if (hint.indexOf("add") === 0) creating = true;
    }

    Repeater {
        model: ed.list
        delegate: Rectangle {
            id: row
            required property var modelData
            required property int index
            readonly property var template: ed.templateOf(modelData.name)
            readonly property var options: modelData.type === "enum" ? ((template && template.options) || []) : []
            Layout.fillWidth: true
            implicitHeight: rowColumn.implicitHeight + GooseMetrics.px(16)
            radius: GooseMetrics.px(12)
            color: P.control
            border.width: GooseMetrics.border
            border.color: P.line
            objectName: "custom_" + index
            ColumnLayout {
                id: rowColumn
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: GooseMetrics.px(8) }
                spacing: GooseMetrics.px(6)
                RowLayout {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(8)
                    PIcon { name: row.modelData.type === "date" ? "calendar" : row.modelData.type === "url" ? "link" : row.modelData.type === "number" ? "hash" : row.modelData.type === "enum" ? "list" : "pen-line"; size: GooseMetrics.px(14); stroke: 1.9; color: P.accentText }
                    Text { Layout.fillWidth: true; text: row.modelData.name; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(13.5); font.weight: Font.Bold; elide: Text.ElideRight }
                    Text { text: Person.entryOf(ed.schema, "custom_types", row.modelData.type).label; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
                    ContactButton { visible: !row.template; text: "Save as template"; implicitHeight: GooseMetrics.px(26); onClicked: ed.templateSaveRequested({name: row.modelData.name, type: row.modelData.type}) }
                    ContactButton { iconName: "x"; implicitWidth: GooseMetrics.px(30); implicitHeight: GooseMetrics.px(26); Accessible.name: "Remove this field"; onClicked: ed.edited(ed.list.filter((item, at) => at !== row.index)) }
                }
                Flow {
                    visible: row.options.length > 0
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(6)
                    Repeater {
                        model: row.options
                        delegate: Rectangle {
                            id: optionChip
                            required property string modelData
                            readonly property bool on: row.modelData.value === modelData
                            objectName: "option_" + modelData
                            implicitHeight: GooseMetrics.px(28); implicitWidth: optionText.implicitWidth + GooseMetrics.px(22); radius: height / 2
                            color: on ? P.accentSoft : "transparent"
                            border.width: GooseMetrics.border; border.color: on ? P.accent : P.lineStrong
                            Text { id: optionText; anchors.centerIn: parent; text: optionChip.modelData; color: optionChip.on ? P.text : P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); font.weight: Font.DemiBold }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: { const next = ed.list.slice(); next[row.index] = Object.assign({}, row.modelData, {value: optionChip.on ? "" : optionChip.modelData}); ed.edited(next); } }
                        }
                    }
                }
                SunkenField {
                    visible: row.options.length === 0
                    objectName: "customValue_" + row.index
                    Layout.fillWidth: true
                    text: row.modelData.value
                    placeholderText: row.modelData.type === "date" ? "YYYY-MM-DD" : row.modelData.type === "url" ? "https://" : row.modelData.type === "number" ? "0" : "Value"
                    iconName: row.modelData.type === "url" ? "link" : row.modelData.type === "date" ? "calendar" : ""
                    maximumLength: 512
                    invalid: text.length > 0 && ((row.modelData.type === "number" && !isFinite(Number(text))) || (row.modelData.type === "date" && Person.parseDate(text) === null))
                    onTextEdited: ed.list[row.index].value = text
                }
            }
        }
    }
    Text { visible: ed.templates.length > 0; text: "Your templates · tap to add"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 1.1; font.capitalization: Font.AllUppercase }
    Flow {
        Layout.fillWidth: true
        spacing: GooseMetrics.px(6)
        Repeater {
            model: ed.templates
            delegate: Row {
                id: templateRow
                required property var modelData
                spacing: GooseMetrics.px(4)
                AddChip { objectName: "template_" + modelData.name; label: modelData.name; hot: !ed.has(modelData.name); solid: true; onClicked: ed.addFrom(templateRow.modelData) }
                ContactButton { visible: ed.manage; iconName: "trash"; danger: true; implicitWidth: GooseMetrics.px(30); implicitHeight: GooseMetrics.px(32); Accessible.name: "Delete this template"; onClicked: ed.templateDeleteRequested(templateRow.modelData.name) }
            }
        }
        AddChip { objectName: "newField"; label: "New field"; hot: ed.templates.length === 0; solid: true; onClicked: ed.creating = !ed.creating }
        ContactButton { visible: ed.templates.length > 0; text: ed.manage ? "Done" : "Manage"; implicitHeight: GooseMetrics.px(32); onClicked: ed.manage = !ed.manage }
    }
    Rectangle {
        visible: ed.creating
        Layout.fillWidth: true
        implicitHeight: formColumn.implicitHeight + GooseMetrics.px(24)
        radius: GooseMetrics.px(12)
        color: "#0E1012"
        border.width: GooseMetrics.border
        border.color: P.lineStrong
        ColumnLayout {
            id: formColumn
            anchors { left: parent.left; right: parent.right; top: parent.top; margins: GooseMetrics.px(12) }
            spacing: GooseMetrics.px(8)
            Text { text: "New field"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 1.1; font.capitalization: Font.AllUppercase }
            SunkenField { id: nameField; objectName: "customName"; Layout.fillWidth: true; placeholderText: "Name, like Shoe size or Allergic to"; maximumLength: 48; onAccepted: ed.createField() }
            PSeg { Layout.fillWidth: true; model: ed.typeList.map(entry => ({key: entry.key, label: entry.label})); current: ed.newType; onPicked: key => ed.newType = key }
            SunkenField { id: optionsField; visible: ed.newType === "enum"; objectName: "customOptions"; Layout.fillWidth: true; placeholderText: "Choices, separated by commas"; maximumLength: 300 }
            CheckBox {
                id: saveBox
                objectName: "customSaveTemplate"
                text: "Keep as a template for every contact"
                checked: true
                contentItem: Text { leftPadding: saveBox.indicator.width + GooseMetrics.px(8); text: saveBox.text; color: P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); verticalAlignment: Text.AlignVCenter }
            }
            RowLayout {
                Layout.fillWidth: true
                Item { Layout.fillWidth: true }
                ContactButton { text: "Cancel"; onClicked: ed.creating = false }
                ContactButton { objectName: "customCreate"; text: "Add field"; primary: true; enabled: nameField.text.trim().length > 0 && !ed.has(nameField.text.trim()); onClicked: ed.createField() }
            }
        }
    }
}
