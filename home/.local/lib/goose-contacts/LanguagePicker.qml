pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person

// Spoken languages with a level (CONTACTS-HUB.md 11.3): a row per language with its flag and a Basic | Fluent | Native
// control (one to three dots), a search to add more.
ColumnLayout {
    id: picker
    property var field: ({})
    property var value: null
    property var schema: ({vocab: {}, reference: {languages: []}})
    signal edited(var next)
    readonly property var list: Person.listOf(value)
    readonly property var allRows: (schema.reference.languages || []).map(entry => ({key: entry.code, label: entry.name, sub: entry.code, flag: Person.langFlag(entry.code)}))
    readonly property var rows: Profile.filterRows(allRows.filter(row => !picker.list.some(item => item.value === row.key)), search.text).slice(0, 6)
    spacing: GooseMetrics.px(8)
    objectName: "languagePicker"

    function setLevel(index, level) {
        const next = list.slice();
        next[index] = Object.assign({}, list[index], {level: level});
        edited(next);
    }
    function add(code) {
        edited(list.concat([{value: code, level: ""}]));
        search.text = "";
    }

    Repeater {
        model: picker.list
        delegate: Rectangle {
            id: row
            required property var modelData
            required property int index
            Layout.fillWidth: true
            implicitHeight: GooseMetrics.px(52)
            radius: GooseMetrics.px(11)
            color: "transparent"
            border.width: GooseMetrics.border
            border.color: P.line
            objectName: "language_" + modelData.value
            RowLayout {
                anchors { fill: parent; leftMargin: GooseMetrics.px(10); rightMargin: GooseMetrics.px(8) }
                spacing: GooseMetrics.px(10)
                Text { text: Person.langFlag(row.modelData.value) || "🌐"; font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(24) }
                Text { Layout.fillWidth: true; text: Person.languageName(picker.schema, row.modelData.value); color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(15); font.weight: Font.DemiBold; elide: Text.ElideRight }
                PSeg {
                    Layout.preferredWidth: GooseMetrics.px(236)
                    segHeight: GooseMetrics.px(30)
                    dots: true
                    allowClear: true
                    model: [{key: "basic", label: "Basic"}, {key: "fluent", label: "Fluent"}, {key: "native", label: "Native"}]
                    current: row.modelData.level || ""
                    onPicked: key => picker.setLevel(row.index, key)
                }
                ContactButton { iconName: "x"; implicitWidth: GooseMetrics.px(30); implicitHeight: GooseMetrics.px(30); Accessible.name: "Remove this language"; onClicked: picker.edited(picker.list.filter((item, at) => at !== row.index)) }
            }
        }
    }
    SunkenField {
        id: search
        objectName: "languageSearch"
        Layout.fillWidth: true
        iconName: "search"
        placeholderText: "Add a language"
        onAccepted: if (picker.rows.length) picker.add(picker.rows[0].key)
    }
    Repeater {
        model: search.text.length ? picker.rows : []
        delegate: Rectangle {
            id: hit
            required property var modelData
            Layout.fillWidth: true
            implicitHeight: GooseMetrics.px(38)
            radius: GooseMetrics.px(9)
            color: hitArea.containsMouse ? P.controlHover : P.control
            objectName: "languageHit_" + modelData.key
            RowLayout {
                anchors { fill: parent; leftMargin: GooseMetrics.px(10) }
                spacing: GooseMetrics.px(10)
                Text { text: hit.modelData.flag || "🌐"; font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(18) }
                Text { Layout.fillWidth: true; text: hit.modelData.label; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(14); font.weight: Font.DemiBold }
                Text { text: hit.modelData.sub; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10.5); Layout.rightMargin: GooseMetrics.px(10) }
            }
            MouseArea { id: hitArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: picker.add(hit.modelData.key) }
        }
    }
}
