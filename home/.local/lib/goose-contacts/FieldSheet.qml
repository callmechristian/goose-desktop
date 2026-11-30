pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person
import "ItemTools.js" as Tools

// The sheet an inline "+ Add" opens on the profile (CONTACTS-HUB.md 11.3): the picker of one field (country with its tabs,
// languages with levels, a date with precision, the emoji grids, the rank list, the heat grid...) on its own, without going
// through the whole editor. It works on a draft of the field (and its companion field, travel beside country); Save sends
// only what changed through the Store's normal update, then the sheet closes.
Item {
    id: sheet
    property var contact: null
    property var schema: ({sections: [], fields: [], vocab: {}, reference: {countries: [], languages: []}, custom_templates: []})
    property var contacts: []
    property var tiers: []
    property bool saving: false
    property string errorText: ""
    property var clock: null
    property var field: null
    property string hint: ""
    property var draft: ({})
    property var loaded: ({})
    property bool waiting: false
    signal saveRequested(var fields)
    signal templateSaveRequested(var template)
    signal templateDeleteRequested(string name)
    visible: false
    z: 60
    objectName: "fieldSheet"

    function ownerOf(field) {
        if (field.editor !== "companion") return field;
        const owner = schema.fields.find(item => item.companion === field.key);
        return owner || field;
    }
    function openFor(target, tab) {
        if (!target || !contact) return;
        let field = ownerOf(target);
        let hint = tab || "";
        if (field !== target && !hint.length) {
            const role = Profile.paramOf(target, "role");
            hint = role ? (Profile.optionsOf(schema, role)[0] || {key: ""}).key : "";
        }
        const values = {};
        values[field.key] = Profile.clone(Profile.valueOf(contact, field));
        if (field.companion) values[field.companion] = Profile.clone(contact[field.companion] === undefined ? [] : contact[field.companion]);
        sheet.hint = hint;
        sheet.field = field;
        loaded = Profile.clone(values);
        draft = values;
        waiting = false;
        visible = true;
    }
    function close(): void { picker.visible = false; visible = false; waiting = false; }
    function setValue(key, next) {
        const copy = Object.assign({}, draft);
        copy[key] = Profile.clone(next);   // real JS arrays: a list that came through a signal is not one
        draft = copy;
    }
    function changes() {
        const found = {};
        for (const key of Object.keys(draft)) {
            const spec = Person.fieldOf(schema, key);
            if (!spec) continue;
            const now = Profile.cleanForSave(spec, draft[key]);
            const before = Profile.cleanForSave(spec, loaded[key]);
            if (!Profile.same(now, before)) found[key] = now;
        }
        return found;
    }
    function save(): void {
        const fields = changes();
        if (!Object.keys(fields).length) { close(); return; }
        waiting = true;
        saveRequested(fields);
    }
    onSavingChanged: {
        if (!saving && waiting) {
            waiting = false;
            if (!errorText.length) close();
        }
    }
    function openPicker(request) {
        picker.title = request.title || "";
        picker.hint = request.hint || "";
        picker.placeholder = request.placeholder || "Search";
        picker.rows = request.rows || [];
        picker.multi = !!request.multi;
        picker.allowFree = !!request.allowFree;
        picker.freeLabel = request.freeLabel || "Use as plain text";
        picker.selected = request.selected || [];
        sheet.pickRequest = request;
        picker.open();
        // The sheet puts the keyboard in its own field once it is loaded; the picker takes it back after that.
        Qt.callLater(() => Qt.callLater(() => picker.focusSearch()));
    }
    property var pickRequest: null

    function dump(): string {
        return JSON.stringify({open: sheet.visible, key: sheet.field ? sheet.field.key : "", hint: sheet.hint, draft: sheet.draft, changes: sheet.changes(),
                               saving: sheet.saving, error: sheet.errorText});
    }
    function partRect(name): string {
        if (name === "sheet") return Tools.rect(sheet.visible ? card : null);
        return Tools.rect(sheet.visible ? Tools.find(card, name) : null);
    }

    Shortcut { sequence: "Escape"; enabled: sheet.visible && !picker.visible; onActivated: sheet.close() }
    Shortcut { sequence: "Ctrl+Return"; enabled: sheet.visible && !picker.visible; onActivated: sheet.save() }

    Rectangle { anchors.fill: parent; color: Qt.rgba(0.04, 0.05, 0.055, 0.72) }
    MouseArea { anchors.fill: parent; onClicked: sheet.close() }

    Rectangle {
        id: card
        objectName: "sheetCard"
        anchors.centerIn: parent
        width: Math.min(GooseMetrics.px(600), parent.width - 2 * GooseMetrics.px(16))
        height: Math.min(parent.height - 2 * GooseMetrics.px(24), GooseMetrics.px(58) + Math.max(GooseMetrics.px(80), editorBox.implicitHeight + 2 * GooseMetrics.px(16)) + GooseMetrics.px(62) + GooseMetrics.px(2))
        radius: GooseMetrics.px(16)
        color: "#1A1E21"
        border.width: GooseMetrics.border
        border.color: Qt.rgba(0.933, 0.918, 0.894, 0.2)
        MouseArea { anchors.fill: parent }
        ColumnLayout {
            anchors.fill: parent
            spacing: 0
            Item {
                id: head
                Layout.fillWidth: true
                Layout.preferredHeight: GooseMetrics.px(58)
                RowLayout {
                    anchors { fill: parent; leftMargin: GooseMetrics.px(18); rightMargin: GooseMetrics.px(12) }
                    spacing: GooseMetrics.px(10)
                    Rectangle {
                        Layout.preferredWidth: GooseMetrics.px(30); Layout.preferredHeight: GooseMetrics.px(24); radius: GooseMetrics.px(6); color: P.ember
                        PIcon { anchors.centerIn: parent; name: sheet.field ? sheet.sectionIcon() : "plus"; size: GooseMetrics.px(14); stroke: 2.2; color: P.onAccent }
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        Text { objectName: "sheetTitle"; Layout.fillWidth: true; text: sheet.field ? sheet.field.label : ""; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(17); font.weight: Font.Bold; font.letterSpacing: -0.3; elide: Text.ElideRight }
                        Text { Layout.fillWidth: true; visible: text.length > 0; text: sheet.field && sheet.field.help ? sheet.field.help : ""; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(12); elide: Text.ElideRight }
                    }
                    ContactButton { objectName: "sheetClose"; iconName: "x"; implicitWidth: GooseMetrics.px(34); Accessible.name: "Close"; onClicked: sheet.close() }
                }
                Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: GooseMetrics.border; color: P.line }
            }
            Flickable {
                id: flick
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentWidth: width
                contentHeight: editorBox.implicitHeight + 2 * GooseMetrics.px(16)
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: GooseMetrics.px(6) }
                ColumnLayout {
                    id: editorBox
                    x: GooseMetrics.px(18)
                    y: GooseMetrics.px(16)
                    width: flick.width - 2 * GooseMetrics.px(18)
                    Loader {
                        id: editorLoader
                        Layout.fillWidth: true
                        active: sheet.visible && sheet.field !== null
                        sourceComponent: editorComponent
                        onLoaded: Qt.callLater(() => { if (item) item.focusFirst(); })
                    }
                }
            }
            Item {
                id: foot
                Layout.fillWidth: true
                Layout.preferredHeight: GooseMetrics.px(62)
                Rectangle { anchors { left: parent.left; right: parent.right; top: parent.top } height: GooseMetrics.border; color: P.line }
                RowLayout {
                    anchors { fill: parent; leftMargin: GooseMetrics.px(18); rightMargin: GooseMetrics.px(18) }
                    spacing: GooseMetrics.px(8)
                    Text { objectName: "sheetError"; Layout.fillWidth: true; text: sheet.errorText; color: Style.red; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); wrapMode: Text.WordWrap; maximumLineCount: 2; elide: Text.ElideRight }
                    ContactButton { objectName: "sheetCancel"; text: "Cancel"; onClicked: sheet.close() }
                    ContactButton { objectName: "sheetSave"; text: "Save"; iconName: "check"; primary: true; enabled: !sheet.saving; onClicked: sheet.save() }
                }
            }
        }
    }
    Component {
        id: editorComponent
        FieldEditor {
            id: editor
            Layout.fillWidth: true
            field: sheet.field || ({})
            value: sheet.field ? sheet.draft[sheet.field.key] : null
            schema: sheet.schema
            contacts: sheet.contacts
            tiers: sheet.tiers
            ownUid: sheet.contact ? sheet.contact.uid : ""
            profile: sheet.draft
            hint: sheet.hint
            clock: sheet.clock
            showHeader: false
            onValueEdited: next => sheet.setValue(sheet.field.key, next)
            onOtherEdited: (key, next) => sheet.setValue(key, next)
            onPickRequested: request => sheet.openPicker(request)
            onTemplateSaveRequested: template => sheet.templateSaveRequested(template)
            onTemplateDeleteRequested: name => sheet.templateDeleteRequested(name)
        }
    }
    function sectionIcon() {
        const section = sheet.schema.sections.find(item => item.key === sheet.field.section);
        return section ? section.icon : "plus";
    }
    ChoicePicker {
        id: picker
        anchors.fill: parent
        tiers: sheet.tiers
        onChosen: row => { if (sheet.pickRequest && sheet.pickRequest.chosen) { const selected = sheet.pickRequest.chosen(row); if (selected) picker.selected = selected; } }
        onFreeChosen: text => { if (sheet.pickRequest && sheet.pickRequest.free) sheet.pickRequest.free(text); }
    }
}
