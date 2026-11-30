pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person
import "HoursLogic.js" as Hours

// The editor block of one profile field, generated from its registry entry (profile_schema.json): one editor per field TYPE
// (CONTACTS-HUB.md 10.4) -- text, date with precision, country with home/origin, spoken languages, chip lists, social profiles
// (network + handle), relations (contact + kind). No per-field code: a new field in the registry gets its type's editor.
// The block does not own the draft: `value` comes in, every change goes out as valueEdited(next value).
ColumnLayout {
    id: block
    property var field: ({})
    property var value: null
    property var schema: ({sections: [], fields: [], vocab: {}, reference: {countries: [], languages: []}})
    property var contacts: []          // list rows of all contacts (relation picker)
    property var tiers: []
    property string ownUid: ""
    property var profile: ({})         // the draft values of every field (a companion field, like travel beside country)
    property string hint: ""           // what the profile's "+ Add" asked for: a tab, "add", "add:<option>", "edit:<n>"
    property bool showHeader: true
    property var clock: null           // their local time (the heat grid's "now")
    signal valueEdited(var next)
    signal otherEdited(string key, var next)
    signal pickRequested(var request)
    signal templateSaveRequested(var template)
    signal templateDeleteRequested(string name)

    readonly property string type: field.type || "text"
    // In the editor the picker-heavy types are a summary with an Edit button (a calendar, a country list or a heat grid on
    // every field would make a very long page); in a sheet the picker is the whole content.
    property bool expanded: false
    readonly property bool pickerType: ["date", "country", "level-list", "icon-enum", "enum", "people-list", "entry-list", "rank", "heatgrid", "hours", "custom", "handle-list"].indexOf(type) >= 0
        || (type === "chips" && !!field.catalog)
    readonly property bool collapsed: showHeader && pickerType && !expanded
    readonly property var summaryChips: Person.chipItems(schema, field, value, Date.now())
    readonly property string summaryText: {
        const list = Person.listOf(value);
        if (type === "rank") return Person.rankOrder(list).map(key => Person.entryOf(schema, field.vocab, key).label).join("  >  ") + (Person.rankNever(list).length ? "  ·  never " + Person.rankNever(list).map(key => Person.entryOf(schema, field.vocab, key).label).join(", ") : "");
        if (type === "heatgrid") return Person.gridFilled(Person.gridOf(value)) ? "Painted" : "";
        if (type === "hours") return Hours.filled(Hours.weekOf(value)) ? Hours.summary(Hours.weekOf(value)) : "";
        if (type === "date") return Profile.squash(value).length ? Profile.dateLabel(value) : "";
        if (type === "custom") return list.filter(entry => entry.value).map(entry => entry.name + ": " + entry.value).join(" · ");
        if (type === "handle-list") return list.map(entry => entry.value).join(" · ");
        if (type === "entry-list") return list.length ? list.length + (list.length === 1 ? " entry" : " entries") : "";
        return "";
    }
    // Array.isArray is false for a list that came through a signal (a QML sequence wrapper), so test for a length instead.
    readonly property var list: Array.isArray(value) ? value : (value && typeof value === "object" && value.length !== undefined ? Array.from(value) : [])
    objectName: "field_" + (field.key || "")
    Layout.fillWidth: true
    spacing: GooseMetrics.px(5)

    function focusFirst(): void {
        if (collapsed) { expanded = true; Qt.callLater(() => focusFirst()); return; }
        const item = body.item;
        if (item && item.focusFirst) item.focusFirst();
        else if (item) item.forceActiveFocus();
    }
    function emit(next): void { valueEdited(next); }
    function withoutAt(index) { return list.slice(0, index).concat(list.slice(index + 1)); }
    function replaceAt(index, patch) {
        const next = list.slice();
        next[index] = Object.assign({}, list[index], patch);
        return next;
    }
    function countryRows() {
        return (schema.reference.countries || []).map(entry => ({key: entry.code, label: entry.name, flag: entry.flag, sub: entry.code}));
    }
    function countryOf(code) {
        const found = (schema.reference.countries || []).find(entry => entry.code === code);
        return found || {code: code, name: code, flag: ""};
    }
    function languageName(code) {
        const found = (schema.reference.languages || []).find(entry => entry.code === code);
        return found ? found.name : code;
    }
    function contactOf(uid) { return contacts.find(entry => entry.uid === uid) || null; }
    function optionsFor(key) { return Profile.optionsOf(schema, Profile.paramOf(field, key)); }
    readonly property bool hasKind: Profile.paramOf(field, "kind") !== null
    function kindFor() { return hint.indexOf("add:") === 0 ? hint.slice(4) : (defaultOf("kind") || "friend"); }
    function newRelation(uid, name) { return hasKind ? {value: uid, kind: kindFor(), name: name} : {value: uid, name: name}; }
    function defaultOf(key) { const param = Profile.paramOf(field, key); return param ? param.default || "" : ""; }

    RowLayout {
        visible: block.showHeader
        Layout.fillWidth: true
        spacing: GooseMetrics.px(6)
        MonoLabel { text: block.field.label || ""; Layout.fillWidth: true; Layout.preferredWidth: 1 }
        Text {
            Layout.fillWidth: true
            Layout.preferredWidth: 3
            horizontalAlignment: Text.AlignRight
            visible: !!block.field.help
            text: block.field.help || ""
            color: Style.subtle
            font.family: Style.font
            font.pixelSize: GooseMetrics.fontCaption
            elide: Text.ElideRight
        }
    }
    RowLayout {
        visible: block.showHeader && block.pickerType
        Layout.fillWidth: true
        spacing: GooseMetrics.px(8)
        objectName: "summary_" + (block.field.key || "")
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(6)
            Repeater {
                model: block.collapsed && block.summaryText.length === 0 ? block.summaryChips : []
                delegate: EmojiChip {
                    required property var modelData
                    small: true
                    emoji: modelData.emoji || ""
                    iconName: modelData.iconName || ""
                    label: modelData.label || ""
                    sub: modelData.sub || ""
                    dots: modelData.dots || 0
                    tone: modelData.tone || "normal"
                }
            }
            Text {
                visible: block.collapsed && (block.summaryText.length > 0 || block.summaryChips.length === 0)
                text: block.summaryText.length ? block.summaryText : "Not set"
                color: block.summaryText.length ? Style.text : Style.subtle
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontSmall
                font.italic: block.summaryText.length === 0
                elide: Text.ElideRight
                width: Math.min(implicitWidth, parent.width)
            }
        }
        ContactButton {
            objectName: "expand_" + (block.field.key || "")
            text: block.expanded ? "Done" : block.summaryChips.length || block.summaryText.length ? "Edit" : "Add"
            iconName: block.expanded ? "check" : "pencil"
            implicitHeight: GooseMetrics.px(30)
            onClicked: block.expanded = !block.expanded
        }
    }
    Loader {
        id: body
        Layout.fillWidth: true
        Layout.preferredHeight: item ? item.implicitHeight : 0
        active: !block.collapsed
        sourceComponent: {
            switch (block.type) {
            case "date": return dateEditor;
            case "country": return countryEditor;
            case "level-list": return languageEditor;
            case "chips": return block.field.catalog ? interestEditor : chipsEditor;
            case "handle-list": return handleEditor;
            case "relation": return relationEditor;
            case "icon-enum": return gridEditor;
            case "enum": return block.field.display === "bars" || block.field.vocab === "trends" ? scaleEditor : gridEditor;
            case "people-list": return peopleEditor;
            case "entry-list": return entryEditor;
            case "rank": return rankEditor;
            case "heatgrid": return heatEditor;
            case "hours": return hoursEditor;
            case "custom": return customEditor;
            default: return textEditor;
            }
        }
    }

    component Remove: ContactButton {
        iconName: "x"
        implicitWidth: GooseMetrics.px(38)
        implicitHeight: GooseMetrics.px(38)
    }
    component Sunken: TextField {
        implicitHeight: GooseMetrics.px(38)
        placeholderTextColor: Style.subtle
        color: Style.text
        font.family: Style.font
        font.pixelSize: GooseMetrics.fontBody
        background: Rectangle {
            color: "#0E1012"
            radius: GooseMetrics.controlRadius
            border.width: GooseMetrics.border
            border.color: parent && parent.activeFocus ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
        }
    }

    Component {
        id: textEditor
        Sunken {
            width: body.width
            text: String(block.value === null || block.value === undefined ? "" : block.value)
            placeholderText: block.field.placeholder || ""
            maximumLength: block.field.max || 256
            onTextEdited: block.emit(text)
        }
    }
    Component {
        id: chipsEditor
        ColumnLayout {
            width: body.width
            spacing: GooseMetrics.px(6)
            function focusFirst() { input.forceActiveFocus(); }
            function commit() {
                const text = input.text.replace(/\s+/g, " ").trim();
                if (!text.length) return;
                if (!block.list.some(item => item.toLowerCase() === text.toLowerCase())) block.emit(block.list.concat([text]));
                input.text = "";
            }
            Flow {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(6)
                visible: block.list.length > 0
                Repeater {
                    model: block.list
                    delegate: ChipPill {
                        id: chip
                        required property string modelData
                        required property int index
                        label: modelData
                        removable: true
                        onRemoved: block.emit(block.withoutAt(chip.index))
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(6)
                Sunken {
                    id: input
                    objectName: "chipInput"
                    Layout.fillWidth: true
                    placeholderText: (block.field.placeholder || "Add") + "  ·  Enter adds"
                    maximumLength: block.field.max || 80
                    onAccepted: commit()
                }
                ContactButton {
                    text: "Add"
                    iconName: "plus"
                    implicitHeight: GooseMetrics.px(38)
                    enabled: input.text.trim().length > 0
                    onClicked: commit()
                }
            }
        }
    }
    Component {
        id: dateEditor
        DatePicker {
            width: body.width
            field: block.field
            value: block.value
            onEdited: next => block.emit(next)
        }
    }
    Component {
        id: countryEditor
        CountryPicker {
            width: body.width
            field: block.field
            value: block.value
            schema: block.schema
            profile: block.profile
            startTab: block.hint.length && block.hint.indexOf("add") !== 0 && block.hint.indexOf("edit") !== 0 ? block.hint : ""
            onEdited: next => block.emit(next)
            onOtherEdited: (key, next) => block.otherEdited(key, next)
        }
    }
    Component {
        id: languageEditor
        LanguagePicker {
            width: body.width
            field: block.field
            value: block.value
            schema: block.schema
            onEdited: next => block.emit(next)
        }
    }
    Component {
        id: interestEditor
        InterestPicker {
            width: body.width
            field: block.field
            value: block.value
            schema: block.schema
            onEdited: next => block.emit(next)
        }
    }
    Component {
        id: handleEditor
        HandlePicker {
            width: body.width
            field: block.field
            value: block.value
            schema: block.schema
            startNetwork: block.hint.indexOf("add:") === 0 ? block.hint.slice(4) : ""
            onEdited: next => block.emit(next)
        }
    }
    Component {
        id: gridEditor
        EmojiGridPicker {
            width: body.width
            field: block.field
            value: block.value
            schema: block.schema
            columns: block.width > GooseMetrics.px(520) ? 6 : 4
            onEdited: next => block.emit(next)
        }
    }
    Component {
        id: scaleEditor
        ScalePicker {
            width: body.width
            field: block.field
            value: block.value
            schema: block.schema
            onEdited: next => block.emit(next)
        }
    }
    Component {
        id: peopleEditor
        PeoplePicker {
            width: body.width
            field: block.field
            value: block.value
            schema: block.schema
            onEdited: next => block.emit(next)
        }
    }
    Component {
        id: entryEditor
        EntryListEditor {
            width: body.width
            field: block.field
            value: block.value
            schema: block.schema
            hint: block.hint
            onEdited: next => block.emit(next)
        }
    }
    Component {
        id: rankEditor
        RankPicker {
            width: body.width
            field: block.field
            value: block.value
            schema: block.schema
            onEdited: next => block.emit(next)
        }
    }
    Component {
        id: heatEditor
        HeatPicker {
            width: body.width
            field: block.field
            value: block.value
            schema: block.schema
            clock: block.clock
            onEdited: next => block.emit(next)
        }
    }
    Component {
        id: hoursEditor
        HoursPicker {
            width: body.width
            field: block.field
            value: block.value
            schema: block.schema
            onEdited: next => block.emit(next)
        }
    }
    Component {
        id: customEditor
        CustomEditor {
            width: body.width
            field: block.field
            value: block.value
            schema: block.schema
            hint: block.hint
            onEdited: next => block.emit(next)
            onTemplateSaveRequested: template => block.templateSaveRequested(template)
            onTemplateDeleteRequested: name => block.templateDeleteRequested(name)
        }
    }
    Component {
        id: relationEditor
        ColumnLayout {
            width: body.width
            spacing: GooseMetrics.px(6)
            function focusFirst() { add.forceActiveFocus(); }
            Component.onCompleted: if (block.hint.indexOf("add") === 0) Qt.callLater(() => add.clicked())
            Repeater {
                model: block.list
                delegate: RowLayout {
                    id: entry
                    required property var modelData
                    required property int index
                    readonly property var contact: block.contactOf(modelData.value)
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(6)
                    DropdownField {
                        visible: block.hasKind
                        objectName: "relationKind"
                        implicitWidth: GooseMetrics.px(112)
                        popupWidth: GooseMetrics.px(170)
                        options: block.optionsFor("kind")
                        current: entry.modelData.kind || "friend"
                        onPicked: key => block.emit(block.replaceAt(entry.index, {kind: key}))
                    }
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: GooseMetrics.px(42)
                        radius: GooseMetrics.controlRadius
                        color: "#0E1012"
                        border.width: GooseMetrics.border
                        border.color: Qt.rgba(0.933, 0.918, 0.894, 0.13)
                        RowLayout {
                            anchors { fill: parent; leftMargin: GooseMetrics.px(6); rightMargin: GooseMetrics.px(8) }
                            spacing: GooseMetrics.px(8)
                            ContactMark {
                                name: entry.contact ? entry.contact.fn : entry.modelData.name || entry.modelData.value
                                kind: entry.contact ? entry.contact.kind || "person" : "person"
                                tier: entry.contact ? entry.contact.tier || "" : ""
                                tiers: block.tiers
                                forceDashed: !entry.contact
                                size: GooseMetrics.px(30)
                            }
                            Text {
                                Layout.fillWidth: true
                                text: entry.contact ? entry.contact.fn : entry.modelData.name || entry.modelData.value
                                color: entry.contact ? Style.text : Style.muted
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontBody
                                elide: Text.ElideRight
                            }
                            Text {
                                visible: !entry.contact
                                text: "plain text"
                                color: Style.subtle
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontCaption
                            }
                        }
                    }
                    Remove { Accessible.name: "Remove this relation"; onClicked: block.emit(block.withoutAt(entry.index)) }
                }
            }
            ContactButton {
                id: add
                objectName: "addRelation"
                text: "Add relation"
                iconName: "plus"
                implicitHeight: GooseMetrics.px(30)
                onClicked: block.pickRequested({
                    title: "Relation", hint: "Pick a contact, or type a name for someone who is not one.", placeholder: "Search contacts",
                    rows: block.contacts.filter(entry => entry.uid !== block.ownUid).map(entry => ({
                        key: entry.uid, uid: entry.uid, label: entry.fn, sub: entry.email || entry.org || "", tier: entry.tier || "", kind: entry.kind || "person"})),
                    multi: false, allowFree: true, freeLabel: "Use as plain text", selected: block.list.map(item => item.value),
                    chosen: row => block.emit(block.list.concat([block.newRelation(row.key, row.label)])),
                    free: text => block.emit(block.list.concat([block.newRelation(text, "")]))})
            }
        }
    }
}
