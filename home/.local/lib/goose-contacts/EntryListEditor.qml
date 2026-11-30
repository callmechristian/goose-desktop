pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person
import "ItemTools.js" as Tools

// Dated entries with a status or type (CONTACTS-HUB.md 11.1): gifts (idea, bought, given; price, occasion, date), the ledger
// (they owe / you owe, open, late, done), the log (met, call, event, note, gift, favour), work and education history (from,
// to, role), important dates and life events. Entries are summary rows; one opens at a time into its fields. Every field of an
// entry comes from the registry's `params`: an options list is a segmented control, a date a field with a calendar, free
// text a text field. `hint` "add" / "add:<option>" starts a new entry, "edit:<n>" opens entry n.
ColumnLayout {
    id: ed
    property var field: ({})
    property var value: null
    property var schema: ({vocab: {}})
    property string hint: ""
    signal edited(var next)
    readonly property var list: Person.listOf(value)
    readonly property var params: field.params || []
    property int open: -1
    spacing: GooseMetrics.px(8)
    objectName: "entryList"

    function humanLabel(param) { return param.label || Person.humanise(param.key); }
    function optionsOf(param) { return Profile.optionsOf(schema, param); }
    function blank(preset) {
        const entry = {value: ""};
        for (const param of params) {
            const options = optionsOf(param);
            let chosen = param.default || "";
            if (preset && options.some(option => option.key === preset)) chosen = preset;
            entry[param.key] = chosen;
        }
        return entry;
    }
    function addEntry(preset) {
        const at = list.length;
        edited(list.concat([blank(preset)]));
        open = at;
        Qt.callLater(() => focusOpen());
    }
    function focusFirst() { if (open >= 0) focusOpen(); }
    function focusOpen() {
        const item = Tools.find(ed, "entryValue_" + open);
        if (item) item.forceActiveFocus();
    }
    function setParam(index, key, text) {
        const next = list.slice();
        next[index] = Object.assign({}, list[index], {[key]: text});
        edited(next);
    }
    function summary(entry) {
        const bits = [];
        for (const param of params) {
            const text = entry[param.key] || "";
            if (!text.length) continue;
            const options = optionsOf(param);
            if (options.length) { bits.push((options.find(option => option.key === text) || {label: text}).label); continue; }
            bits.push(param.kind === "date" ? Person.entryDate(text) : text);
        }
        return bits.join(" · ");
    }
    Component.onCompleted: {
        if (hint.indexOf("add") === 0) addEntry(hint.indexOf(":") > 0 ? hint.slice(hint.indexOf(":") + 1) : "");
        else if (hint.indexOf("edit:") === 0) open = parseInt(hint.slice(5), 10);
    }

    Repeater {
        model: ed.list
        delegate: Rectangle {
            id: card
            required property var modelData
            required property int index
            readonly property bool on: ed.open === index
            Layout.fillWidth: true
            implicitHeight: cardColumn.implicitHeight + 2 * GooseMetrics.px(2)
            radius: GooseMetrics.px(12)
            color: on ? "#14181A" : P.control
            border.width: GooseMetrics.border
            border.color: on ? P.accentLine : P.line
            objectName: "entry_" + index
            ColumnLayout {
                id: cardColumn
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: GooseMetrics.px(2) }
                spacing: 0
                Item {
                    Layout.fillWidth: true
                    implicitHeight: GooseMetrics.px(44)
                    RowLayout {
                        anchors { fill: parent; leftMargin: GooseMetrics.px(12); rightMargin: GooseMetrics.px(8) }
                        spacing: GooseMetrics.px(8)
                        Text { Layout.fillWidth: true; text: card.modelData.value.length ? card.modelData.value : "New entry"; color: card.modelData.value.length ? P.text : P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(14); font.weight: Font.DemiBold; elide: Text.ElideRight }
                        Text { visible: !card.on; text: ed.summary(card.modelData); color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10); font.letterSpacing: 0.4; elide: Text.ElideRight; Layout.maximumWidth: GooseMetrics.px(180) }
                        PIcon { name: card.on ? "chevron-up" : "chevron-down"; size: GooseMetrics.px(15); stroke: 2; color: P.subtle }
                        ContactButton { objectName: "entryRemove_" + card.index; iconName: "x"; implicitWidth: GooseMetrics.px(30); implicitHeight: GooseMetrics.px(30); Accessible.name: "Remove this entry"; onClicked: { ed.open = -1; ed.edited(ed.list.filter((item, at) => at !== card.index)); } }
                    }
                    MouseArea { anchors { fill: parent; rightMargin: GooseMetrics.px(44) } cursorShape: Qt.PointingHandCursor; onClicked: ed.open = card.on ? -1 : card.index }
                }
                ColumnLayout {
                    visible: card.on
                    Layout.fillWidth: true
                    Layout.margins: GooseMetrics.px(10)
                    spacing: GooseMetrics.px(10)
                    SunkenField {
                        objectName: "entryValue_" + card.index
                        Layout.fillWidth: true
                        text: card.modelData.value
                        placeholderText: ed.field.placeholder || ed.field.label
                        maximumLength: 300
                        // In place (like the other editors): re-emitting would rebuild the rows and steal the focus on every key.
                        onTextEdited: ed.list[card.index].value = text
                    }
                    Repeater {
                        model: ed.params
                        delegate: ColumnLayout {
                            id: paramRow
                            required property var modelData
                            readonly property var options: ed.optionsOf(modelData)
                            readonly property string current: card.modelData[modelData.key] || ""
                            property bool picking: false
                            Layout.fillWidth: true
                            spacing: GooseMetrics.px(5)
                            Text { text: ed.humanLabel(paramRow.modelData); color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 1.1; font.capitalization: Font.AllUppercase }
                            PSeg {
                                visible: paramRow.options.length > 0 && paramRow.options.length <= 6
                                Layout.fillWidth: true
                                model: paramRow.options.map(option => ({key: option.key, label: option.label, iconName: option.icon || ""}))
                                current: paramRow.current
                                onPicked: key => ed.setParam(card.index, paramRow.modelData.key, key)
                            }
                            Flow {
                                visible: paramRow.options.length > 6
                                Layout.fillWidth: true
                                spacing: GooseMetrics.px(6)
                                Repeater {
                                    model: paramRow.options.length > 6 ? paramRow.options : []
                                    delegate: Rectangle {
                                        id: optionChip
                                        required property var modelData
                                        readonly property bool on: paramRow.current === modelData.key
                                        implicitHeight: GooseMetrics.px(28); implicitWidth: optionText.implicitWidth + GooseMetrics.px(22); radius: height / 2
                                        color: on ? P.accentSoft : P.control
                                        border.width: GooseMetrics.border; border.color: on ? P.accent : P.line
                                        Text { id: optionText; anchors.centerIn: parent; text: optionChip.modelData.label; color: optionChip.on ? P.text : P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); font.weight: Font.DemiBold }
                                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: ed.setParam(card.index, paramRow.modelData.key, optionChip.on ? "" : optionChip.modelData.key) }
                                    }
                                }
                            }
                            RowLayout {
                                visible: paramRow.options.length === 0 && paramRow.modelData.kind === "date"
                                Layout.fillWidth: true
                                spacing: GooseMetrics.px(6)
                                SunkenField {
                                    objectName: "entryDate_" + card.index + "_" + paramRow.modelData.key
                                    Layout.fillWidth: true
                                    iconName: "calendar"
                                    text: paramRow.current
                                    placeholderText: "YYYY-MM-DD"
                                    maximumLength: 10
                                    invalid: text.length > 0 && Person.parseDate(text) === null
                                    onTextEdited: ed.list[card.index][paramRow.modelData.key] = text
                                    onEditingFinished: ed.setParam(card.index, paramRow.modelData.key, text)
                                }
                                ContactButton { text: "Today"; implicitHeight: GooseMetrics.px(38); onClicked: { const now = new Date(); ed.setParam(card.index, paramRow.modelData.key, now.getFullYear() + "-" + String(now.getMonth() + 1).padStart(2, "0") + "-" + String(now.getDate()).padStart(2, "0")); } }
                                ContactButton { iconName: paramRow.picking ? "chevron-up" : "calendar-days"; implicitHeight: GooseMetrics.px(38); implicitWidth: GooseMetrics.px(40); Accessible.name: "Pick a date"; onClicked: paramRow.picking = !paramRow.picking }
                            }
                            Loader {
                                visible: paramRow.picking
                                Layout.fillWidth: true
                                active: paramRow.picking
                                sourceComponent: DatePicker {
                                    compact: true
                                    field: ({precision: paramRow.modelData.precision || ["year", "month", "day"], derived: ""})
                                    value: paramRow.current
                                    onEdited: next => ed.setParam(card.index, paramRow.modelData.key, next)
                                }
                            }
                            SunkenField {
                                visible: paramRow.options.length === 0 && paramRow.modelData.kind !== "date"
                                Layout.fillWidth: true
                                text: paramRow.current
                                placeholderText: paramRow.modelData.kind === "year" ? "2018" : ed.humanLabel(paramRow.modelData)
                                maximumLength: paramRow.modelData.kind === "year" ? 4 : 256
                                invalid: paramRow.modelData.kind === "year" && text.length > 0 && !/^(19|20)\d{2}$/.test(text)
                                onTextEdited: ed.list[card.index][paramRow.modelData.key] = text
                            }
                        }
                    }
                }
            }
        }
    }
    AddChip {
        objectName: "addEntry"
        label: "Add " + (ed.field.label || "entry").toLowerCase()
        hot: ed.list.length === 0
        solid: true
        onClicked: ed.addEntry("")
    }
}
