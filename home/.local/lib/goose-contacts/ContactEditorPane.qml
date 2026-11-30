pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "Tier.js" as Tier
import "MergeLogic.js" as MergeLogic
import "ProfileLogic.js" as Profile
import "ItemTools.js" as Tools

// Contact editor: the name (a person's given, middle and family name with the full name composed live; a business's one
// name), nickname, structured multi-value emails
// and phones with TYPE vocabulary (spec §10), birthday, org, title, url,
// addresses and note. Draft-only until Save; conflicts offer a reload.
Item {
    id: pane
    property var draft: null
    property var tiers: []
    property bool saving: false
    property string mutationError: ""
    property string mutationErrorCode: ""
    property string conflictFile: ""
    readonly property bool birthdayValid: {
        if (!draft) return true;
        const value = draft.birthday.trim();
        return value.length === 0 || /^\d{4}-\d{2}-\d{2}$/.test(value) || /^--\d{2}-\d{2}$/.test(value);
    }
    // A person's full name is composed from their parts (CONTACTS-HUB.md 9.9), shown as a read-only line.
    readonly property string composedName: draft ? MergeLogic.compose(draft) : ""
    // The profile field registry (store.profileSchema) and the list rows of all contacts (relation picker).
    property var schema: ({sections: [], fields: [], vocab: {}, reference: {countries: [], languages: [], title_suggestions: [], suffix_suggestions: []}})
    property var contacts: []
    property var fieldItems: ({})
    property var pickRequest: null
    // How many dropdown popups (Title/Suffix suggestions, relation kind, network) are open: they bump it through their nearest
    // ancestor that has a popupCount, so the window's Escape shortcut leaves Esc to the overlay that is open.
    property int popupCount: 0
    readonly property bool overlayOpen: picker.visible || popupCount > 0
    readonly property bool namePresent: {
        if (!draft) return false;
        if (draft.kind === "business") return draft.bizName.trim().length > 0;
        return draft.given.trim().length > 0 || draft.middle.trim().length > 0 || draft.family.trim().length > 0;
    }
    readonly property bool valid: birthdayValid && namePresent
    signal saveRequested(var fields, string uid, var expected)
    signal templateSaveRequested(var template)
    signal templateDeleteRequested(string name)
    signal cancelRequested()
    signal reloadRequested()

    readonly property var emailTypes: ["home", "work", "other"]
    readonly property var phoneTypes: ["home", "work", "cell", "other"]

    function pickType(types, vocabulary) {
        for (const candidate of types || []) {
            if (vocabulary.indexOf(candidate) >= 0) return candidate;
        }
        return vocabulary[0];
    }
    function load(contact) {
        // name_parts: N when it composes to the saved full name, else the parts split from that name, so saving
        // changes only what the user edits.
        const parts = contact.name_parts || {};
        const profile = {};
        for (const field of schema.fields) if (!field.core) profile[field.key] = Profile.clone(contact[field.key] === undefined ? Profile.emptyValue(field) : contact[field.key]);
        draft = {
            profile: profile,
            profile0: Profile.clone(profile),
            uid: contact.uid,
            expected: contact.expected || null,
            bizName: contact.kind === "business" ? contact.fn || "" : parts.full || contact.fn || "",
            prefix: parts.prefix || "",
            given: parts.given !== undefined ? parts.given : (contact.n ? contact.n.given || "" : ""),
            middle: parts.middle || "",
            family: parts.family !== undefined ? parts.family : (contact.n ? contact.n.family || "" : ""),
            suffix: parts.suffix || "",
            nickname: (contact.nicknames || []).join(", "),
            birthday: contact.birthday || "",
            org: contact.org || "",
            title: contact.title || "",
            url: contact.url || "",
            note: contact.note || "",
            tier: contact.tier || "", tier0: contact.tier || "",
            kind: contact.kind || "person", kind0: contact.kind || "person",
            addresses: (contact.addresses || []).map(entry => ({
                street: entry.street || "", city: entry.city || "", region: entry.region || "",
                code: entry.code || "", country: entry.country || "",
                type: pickType(entry.types, emailTypes)}))
        };
        emailList.assign((contact.emails || []).map(entry => ({value: entry.value, type: pickType(entry.types, emailTypes)})));
        phoneList.assign((contact.phones || []).map(entry => ({value: entry.value, type: pickType(entry.types, phoneTypes)})));
    }
    function emptyProfile() {
        const profile = {};
        for (const field of schema.fields) if (!field.core) profile[field.key] = Profile.emptyValue(field);
        return profile;
    }
    function loadNew() {
        draft = {profile: emptyProfile(), profile0: emptyProfile(), uid: null, expected: null, bizName: "", prefix: "", given: "", middle: "", family: "", suffix: "", nickname: "",
                 birthday: "", org: "", title: "", url: "", note: "", addresses: [],
                 tier: "", tier0: "", kind: "person", kind0: "person"};
        emailList.assign([]);
        phoneList.assign([]);
    }
    // CONTACTS-HUB.md 13.1: an empty new contact with what the caller knows filled in (fn, email, phone, kind). Nothing is
    // saved; the user reviews it and saves. A person's name is split at its last word (given, family); edit it in the form.
    function loadPrefilled(prefill) {
        loadNew();
        const want = prefill || {};
        const business = want.kind === "business";
        if (business) setValue("kind", "business");
        const name = String(want.fn || "").trim();
        if (name.length) {
            const words = name.split(/\s+/);
            if (business) setValue("fn", name);
            else if (words.length > 1) { setValue("given", words.slice(0, -1).join(" ")); setValue("family", words[words.length - 1]); }
            else setValue("given", name);
        }
        if (String(want.email || "").trim().length) emailList.assign([{value: String(want.email).trim(), type: emailTypes[0]}]);
        if (String(want.phone || "").trim().length) phoneList.assign([{value: String(want.phone).trim(), type: phoneTypes[0]}]);
    }
    property string hoverSlug: ""
    function setValue(key, value) {
        if (!draft) return;
        const next = Object.assign({}, draft);
        next[key === "fn" ? "bizName" : key] = value;
        if (key === "kind" && value === "business") next.tier = "";   // a business has no tier
        draft = next;
    }
    function setProfile(key, value) {
        if (!draft) return;
        const next = Object.assign({}, draft);
        next.profile = Object.assign({}, draft.profile);
        next.profile[key] = Profile.clone(value);   // real JS arrays: a list that came through a signal is not one
        draft = next;
    }
    function editableFields(section) {
        const kind = draft ? draft.kind : "person";
        return schema.fields.filter(field => field.section === section && !field.core && field.editor !== "companion"
            && (!field.kinds || field.kinds.indexOf(kind) >= 0));
    }
    function sectionLabel(key) {
        const found = schema.sections.find(section => section.key === key);
        return found ? found.label : key;
    }
    // The picker overlay serves every field that has a vocabulary (countries, languages, contacts); the request carries
    // what to show and what to do with the answer.
    function openPicker(request) {
        pickRequest = request;
        picker.title = request.title || "";
        picker.hint = request.hint || "";
        picker.placeholder = request.placeholder || "Search";
        picker.rows = request.rows || [];
        picker.multi = !!request.multi;
        picker.allowFree = !!request.allowFree;
        picker.freeLabel = request.freeLabel || "Use as plain text";
        picker.selected = request.selected || [];
        picker.open();
    }
    // Scrolls to a field and puts the keyboard in it: the target of every Unknown row's Add in the profile view. Registry
    // fields have a FieldEditor; the core ones have a named control here.
    function focusField(key) {
        const core = {birthday: birthdayInput, org: orgInput, title: jobTitleInput, url: urlInput, addresses: addAddressButton,
                      note: noteInput, facts: noteInput, tier: tierPickerRow, phones: phoneList, emails: emailList};
        const item = core[key] || fieldItems[key];
        if (!item) return false;
        const flick = scroll.contentItem;
        const at = item.mapToItem(flick.contentItem, 0, 0).y;
        flick.contentY = Math.max(0, Math.min(Math.max(0, flick.contentHeight - flick.height), at - GooseMetrics.px(24)));
        if (item.focusFirst) item.focusFirst();
        else if (item.input) item.input.forceActiveFocus();
        else item.forceActiveFocus();
        return true;
    }
    // Test hooks (IPC editorRect / editorDump / editorScroll / editorPick): parts of the editor in the window, its draft as JSON.
    function partRect(name): string {
        if (name === "picker") return Tools.rect(picker.visible ? picker : null);
        if (name === "pickerSearch") return Tools.rect(picker.visible ? Tools.find(picker, "choiceSearch") : null);
        if (name === "pickerFree") return Tools.rect(picker.visible ? Tools.find(picker, "choiceFree") : null);
        if (name.indexOf("pickerRow") === 0) {
            const list = Tools.find(picker, "choiceList");
            const row = list && picker.visible ? list.itemAtIndex(parseInt(name.slice(9))) : null;
            return Tools.rect(row);
        }
        return Tools.rect(Tools.find(pane, name));
    }
    // The name of the control that has the keyboard: the objectName of the nearest named ancestor of the focused item.
    function focusedName(): string {
        let item = pane.Window.window ? pane.Window.window.activeFocusItem : null;
        while (item && !(item.objectName && item.objectName.length)) item = item.parent;
        return item ? item.objectName : "";
    }
    function dump(): string {
        return JSON.stringify({focus: focusedName(), draft: draft ? {uid: draft.uid, prefix: draft.prefix, given: draft.given, middle: draft.middle, family: draft.family,
            suffix: draft.suffix, title: draft.title, profile: draft.profile} : null, full: composedName, fields: Object.keys(fieldItems).sort(),
            picker: picker.visible, pickerRows: picker.visible ? picker.results.length : 0, pickerTitle: picker.title,
            scroll: scroll.contentItem.contentY, height: scroll.contentItem.contentHeight, changed: draft ? Profile.changedFields(schema, draft.profile, draft.profile0) : {}});
    }
    function scrollTo(y): void { scroll.contentItem.contentY = y; }
    function pickRow(index): bool {
        const list = Tools.find(picker, "choiceList");
        if (!picker.visible || !list || index < 0 || index >= picker.results.length) return false;
        picker.choose(picker.results[index]);
        return true;
    }
    function closePicker(): bool {
        if (!picker.visible) return false;
        picker.close();
        return true;
    }
    function addTypedRow(kind, value, type) {
        if (!draft) return false;
        const list = kind === "email" ? emailList : kind === "phone" ? phoneList : null;
        if (!list || list.vocabulary.indexOf(type) < 0) return false;
        list.assign(list.entries.concat([{value: value, type: type}]));
        return true;
    }
    function typedValues(rows) {
        return rows.filter(row => row.value.trim().length > 0)
                   .map(row => ({value: row.value.trim(), types: [row.type]}));
    }
    // Only what changed: writing a kind on a card that has none would mark it as sorted.
    function classification() {
        const found = {};
        if (draft.kind !== draft.kind0) found.kind = draft.kind;
        const tier = draft.kind === "business" ? "" : draft.tier;
        if (tier !== draft.tier0 || (draft.kind === "business" && draft.tier0 !== "")) found.tier = tier;
        return found;
    }
    function fields() {
        // A person sends their parts and the backend composes the full name; a business sends its one name.
        const name = draft.kind === "business"
            ? {fn: draft.bizName.trim()}
            : {n: {family: draft.family.trim(), given: draft.given.trim(), additional: draft.middle.trim(),
                   prefix: draft.prefix.trim(), suffix: draft.suffix.trim()}};
        return Object.assign(classification(), Profile.changedFields(schema, draft.profile, draft.profile0), name, {
            nicknames: draft.nickname.split(",").map(part => part.trim()).filter(part => part.length > 0),
            emails: typedValues(emailList.entries),
            phones: typedValues(phoneList.entries),
            birthday: draft.birthday.trim(),
            org: draft.org.trim(),
            title: draft.title.trim(),
            url: draft.url.trim(),
            note: draft.note,
            addresses: draft.addresses
                .filter(entry => [entry.street, entry.city, entry.region, entry.code, entry.country]
                    .some(part => part.trim().length > 0))
                .map(entry => ({street: entry.street.trim(), city: entry.city.trim(),
                                region: entry.region.trim(), code: entry.code.trim(),
                                country: entry.country.trim(), types: [entry.type]}))
        });
    }
    function save() {
        if (!valid || saving || !draft) return;
        saveRequested(fields(), draft.uid || "", draft.expected);
    }
    function cancel() { cancelRequested(); }

    component AddressEditor: ColumnLayout {
        id: addressEditor
        property var entry: ({street: "", city: "", region: "", code: "", country: "", type: "home"})
        property int position: 0
        spacing: GooseMetrics.px(6)
        function update(key, value) {
            // In-place mutation keeps the Repeater delegates alive while typing.
            entry[key] = value;
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(6)
            Button {
                id: addressType
                implicitWidth: GooseMetrics.px(58)
                implicitHeight: GooseMetrics.px(38)
                hoverEnabled: true
                Accessible.name: "Address type, currently " + addressEditor.entry.type + ". Activate to change."
                onClicked: {
                    const vocabulary = ["home", "work", "other"];
                    const at = vocabulary.indexOf(addressEditor.entry.type);
                    const type = vocabulary[(at + 1) % vocabulary.length];
                    const next = Object.assign({}, pane.draft);
                    const rows = next.addresses.slice();
                    rows[addressEditor.position] = Object.assign({}, addressEditor.entry, {type: type});
                    next.addresses = rows;
                    pane.draft = next;
                }
                contentItem: Text {
                    text: addressEditor.entry.type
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
                    color: addressType.down ? Qt.rgba(0.851, 0.545, 0.373, 0.28) : addressType.hovered ? Qt.rgba(0.851, 0.545, 0.373, 0.2) : Qt.rgba(0.851, 0.545, 0.373, 0.14)
                    border.width: GooseMetrics.border
                    border.color: addressType.visualFocus ? Style.text : Qt.rgba(0.851, 0.545, 0.373, 0.3)
                }
            }
            TextField {
                id: streetInput
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(38)
                text: addressEditor.entry.street
                placeholderText: "Street"
                placeholderTextColor: Style.subtle
                color: Style.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontBody
                onTextEdited: addressEditor.update("street", text)
                background: Rectangle {
                    color: "#0E1012"
                    radius: GooseMetrics.controlRadius
                    border.width: GooseMetrics.border
                    border.color: streetInput.activeFocus ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
                }
            }
            ContactButton {
                iconName: "x"
                implicitWidth: GooseMetrics.px(38)
                implicitHeight: GooseMetrics.px(38)
                Accessible.name: "Remove this address"
                onClicked: {
                    const next = Object.assign({}, pane.draft);
                    next.addresses = next.addresses.slice(0, addressEditor.position)
                        .concat(next.addresses.slice(addressEditor.position + 1));
                    pane.draft = next;
                }
            }
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(6)
            Repeater {
                model: [["city", "City", 3], ["region", "Region", 2], ["code", "Postcode", 2], ["country", "Country", 2]]
                delegate: TextField {
                    id: partInput
                    required property var modelData
                    Layout.fillWidth: true
                    Layout.preferredWidth: modelData[2]
                    implicitHeight: GooseMetrics.px(38)
                    text: addressEditor.entry[modelData[0]]
                    placeholderText: modelData[1]
                    placeholderTextColor: Style.subtle
                    color: Style.text
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontBody
                    onTextEdited: addressEditor.update(modelData[0], text)
                    background: Rectangle {
                        color: "#0E1012"
                        radius: GooseMetrics.controlRadius
                        border.width: GooseMetrics.border
                        border.color: partInput.activeFocus ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
                    }
                }
            }
        }
    }
    // The editors of a registry section's fields (no per-field code: one editor per field type).
    component ProfileFields: ColumnLayout {
        id: fields
        property string section: ""
        Layout.fillWidth: true
        spacing: GooseMetrics.px(12)
        Repeater {
            model: pane.editableFields(fields.section)
            delegate: FieldEditor {
                id: fieldEditor
                required property var modelData
                field: modelData
                schema: pane.schema
                contacts: pane.contacts
                tiers: pane.tiers
                ownUid: pane.draft && pane.draft.uid ? pane.draft.uid : ""
                value: pane.draft && pane.draft.profile ? pane.draft.profile[modelData.key] : null
                profile: pane.draft && pane.draft.profile ? pane.draft.profile : ({})
                Component.onCompleted: pane.fieldItems[modelData.key] = fieldEditor
                onValueEdited: next => pane.setProfile(modelData.key, next)
                onOtherEdited: (key, next) => pane.setProfile(key, next)
                onPickRequested: request => pane.openPicker(request)
                onTemplateSaveRequested: template => pane.templateSaveRequested(template)
                onTemplateDeleteRequested: name => pane.templateDeleteRequested(name)
            }
        }
    }
    component Group: Panel {
        id: group
        property string title: ""
        default property alias content: groupColumn.data
        Layout.fillWidth: true
        Layout.leftMargin: GooseMetrics.px(12)
        Layout.rightMargin: GooseMetrics.px(12)
        implicitHeight: groupColumn.implicitHeight + 2 * GooseMetrics.px(12)
        ColumnLayout {
            id: groupColumn
            anchors { fill: parent; margins: GooseMetrics.px(12) }
            spacing: GooseMetrics.px(10)
            MonoLabel { text: group.title; visible: group.title.length > 0 }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        visible: pane.draft !== null
        spacing: 0
        ScrollView {
            id: scroll
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: availableWidth
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            ColumnLayout {
                width: scroll.availableWidth
                spacing: GooseMetrics.px(10)
                Rectangle {
                    visible: pane.mutationError.length > 0
                    Layout.fillWidth: true
                    Layout.leftMargin: GooseMetrics.px(12)
                    Layout.rightMargin: GooseMetrics.px(12)
                    implicitHeight: conflictRow.implicitHeight + 2 * GooseMetrics.controlPadding
                    color: Style.surface
                    radius: GooseMetrics.controlRadius
                    border.width: GooseMetrics.border
                    border.color: Style.red
                    RowLayout {
                        id: conflictRow
                        anchors { fill: parent; margins: GooseMetrics.controlPadding }
                        spacing: GooseMetrics.sectionGap
                        Text {
                            Layout.fillWidth: true
                            text: pane.mutationErrorCode === "conflict"
                                ? "This contact changed elsewhere. Your edit was kept as conflict copy "
                                  + pane.conflictFile + ". Reload the contact to see the current version, or keep editing."
                                : pane.mutationError
                            color: Style.red
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontSmall
                            wrapMode: Text.WordWrap
                        }
                        ContactButton {
                            visible: pane.mutationErrorCode === "conflict"
                            text: "Reload"
                            iconName: "refresh-cw"
                            enabled: !pane.saving
                            onClicked: pane.reloadRequested()
                        }
                    }
                }
                Group {
                    objectName: "nameGroup"
                    title: "Name"
                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: !(pane.draft && pane.draft.kind === "business")
                        spacing: GooseMetrics.px(10)
                        // The title (honorific) is a first-class field next to the name: it is N's prefix, so it shows in the
                        // full name everywhere. The job title (what they do) is a different field, under Details.
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: GooseMetrics.px(8)
                            SuggestField {
                                objectName: "titleField"
                                Layout.fillWidth: true
                                Layout.preferredWidth: 1
                                Layout.alignment: Qt.AlignTop
                                label: "Title"
                                placeholderText: "Dr., Prof. Dr."
                                suggestions: pane.schema.reference.title_suggestions || []
                                text: pane.draft ? pane.draft.prefix : ""
                                onTextEdited: pane.setValue("prefix", text)
                            }
                            FormField {
                                objectName: "givenField"
                                Layout.fillWidth: true
                                Layout.preferredWidth: 1.4
                                Layout.alignment: Qt.AlignTop
                                label: "Given name"
                                text: pane.draft ? pane.draft.given : ""
                                onTextEdited: pane.setValue("given", text)
                            }
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: GooseMetrics.px(8)
                            FormField {
                                objectName: "middleField"
                                Layout.fillWidth: true
                                Layout.preferredWidth: 1
                                Layout.alignment: Qt.AlignTop
                                label: "Middle name"
                                text: pane.draft ? pane.draft.middle : ""
                                onTextEdited: pane.setValue("middle", text)
                            }
                            FormField {
                                objectName: "familyField"
                                Layout.fillWidth: true
                                Layout.preferredWidth: 1
                                Layout.alignment: Qt.AlignTop
                                label: "Family name"
                                text: pane.draft ? pane.draft.family : ""
                                onTextEdited: pane.setValue("family", text)
                            }
                            SuggestField {
                                objectName: "suffixField"
                                Layout.fillWidth: true
                                Layout.preferredWidth: 0.8
                                Layout.alignment: Qt.AlignTop
                                label: "Suffix"
                                placeholderText: "PhD, Jr."
                                suggestions: pane.schema.reference.suffix_suggestions || []
                                text: pane.draft ? pane.draft.suffix : ""
                                onTextEdited: pane.setValue("suffix", text)
                            }
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: GooseMetrics.px(3)
                            MonoLabel { text: "Full name" }
                            Text {
                                objectName: "namePreview"
                                Layout.fillWidth: true
                                text: pane.composedName.length ? pane.composedName : "Fill in the name above"
                                color: pane.composedName.length ? Style.text : Style.subtle
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.px(17)
                                font.weight: Font.DemiBold
                                font.letterSpacing: -0.2
                                wrapMode: Text.WordWrap
                            }
                        }
                    }
                    FormField {
                        objectName: "businessNameField"
                        Layout.fillWidth: true
                        visible: pane.draft && pane.draft.kind === "business"
                        label: "Business name"
                        placeholderText: "Fictiv Print SRL"
                        text: pane.draft ? pane.draft.bizName : ""
                        onTextEdited: pane.setValue("bizName", text)
                    }
                    FormField {
                        Layout.fillWidth: true
                        label: "Nickname"
                        placeholderText: "Separate several with commas"
                        text: pane.draft ? pane.draft.nickname : ""
                        onTextEdited: pane.setValue("nickname", text)
                    }
                }
                Group {
                    objectName: "kindGroup"
                    title: "Kind and tier"
                    KindToggle {
                        Layout.alignment: Qt.AlignLeft
                        kind: pane.draft ? pane.draft.kind : "person"
                        onPicked: kind => pane.setValue("kind", kind)
                    }
                    RowLayout {
                        id: tierPickerRow
                        objectName: "tierPicker"
                        Layout.fillWidth: true
                        spacing: GooseMetrics.px(2)
                        visible: !(pane.draft && pane.draft.kind === "business")
                        uniformCellSizes: true
                        Repeater {
                            model: pane.tiers
                            delegate: AbstractButton {
                                id: tierPick
                                required property var modelData
                                required property int index
                                readonly property bool on: pane.draft !== null && pane.draft.tier === modelData.slug
                                objectName: "tierPick" + (index + 1)
                                Layout.fillWidth: true
                                implicitHeight: GooseMetrics.px(52)
                                hoverEnabled: true
                                Accessible.name: modelData.name
                                onClicked: pane.setValue("tier", on ? "" : modelData.slug)
                                onHoveredChanged: {
                                    if (hovered) pane.hoverSlug = modelData.slug;
                                    else if (pane.hoverSlug === modelData.slug) pane.hoverSlug = "";
                                }
                                ToolTip.visible: hovered
                                ToolTip.delay: 400
                                ToolTip.text: modelData.name + (modelData.description ? ": " + modelData.description : "")
                                background: Rectangle {
                                    radius: GooseMetrics.px(10)
                                    color: tierPick.on ? Qt.rgba(1, 1, 1, 0.06) : tierPick.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.05) : "transparent"
                                    border.width: tierPick.on ? 1.5 : tierPick.visualFocus ? 1 : 0
                                    border.color: tierPick.on ? Tier.colorAt(pane.tiers, tierPick.index) : Style.text
                                }
                                contentItem: ColumnLayout {
                                    spacing: GooseMetrics.px(3)
                                    TierRing {
                                        Layout.alignment: Qt.AlignHCenter
                                        Layout.topMargin: GooseMetrics.px(5)
                                        size: GooseMetrics.px(30)
                                        thickness: GooseMetrics.px(4)
                                        segments: pane.tiers.length
                                        level: Tier.level(pane.tiers, tierPick.modelData.slug)
                                        color: Tier.colorAt(pane.tiers, tierPick.index)
                                    }
                                    Text {
                                        Layout.alignment: Qt.AlignHCenter
                                        text: tierPick.index + 1
                                        color: tierPick.on ? Style.text : Style.subtle
                                        font.family: Style.mono
                                        font.pixelSize: GooseMetrics.px(10.5)
                                        font.weight: Font.Bold
                                    }
                                }
                            }
                        }
                    }
                    Text {
                        Layout.fillWidth: true
                        text: pane.draft && pane.draft.kind === "business" ? "Businesses don't get a closeness tier."
                            : pane.draft && pane.draft.tier.length ? Tier.name(pane.tiers, pane.draft.tier) : "No tier yet"
                        color: pane.draft && pane.draft.kind !== "business" && pane.draft.tier.length ? Tier.color(pane.tiers, pane.draft.tier) : Style.subtle
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontSmall
                        font.weight: Font.DemiBold
                    }
                    Text {
                        objectName: "tierDescription"
                        Layout.fillWidth: true
                        Layout.preferredHeight: Math.ceil(font.pixelSize * 1.3) * 2
                        visible: !(pane.draft && pane.draft.kind === "business")
                        text: Tier.describe(pane.tiers, pane.hoverSlug.length ? pane.hoverSlug : (pane.draft ? pane.draft.tier : ""))
                        color: Style.muted
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontCaption
                        wrapMode: Text.WordWrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                    }
                    Text {
                        objectName: "tierPrinciple"
                        Layout.fillWidth: true
                        visible: !(pane.draft && pane.draft.kind === "business")
                        text: Tier.PRINCIPLE
                        color: Style.subtle
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontCaption
                        font.italic: true
                        wrapMode: Text.WordWrap
                    }
                }
                Repeater {
                    model: ["identity", "relationship", "life", "notes"]
                    delegate: Group {
                        id: generated
                        required property string modelData
                        objectName: "group_" + modelData
                        visible: pane.editableFields(modelData).length > 0
                        title: pane.sectionLabel(modelData)
                        ProfileFields { section: generated.modelData }
                    }
                }
                Group {
                    title: "Reach"
                    TypedValueList {
                        id: emailList
                        objectName: "emailList"
                        Layout.fillWidth: true
                        label: "Email"
                        addLabel: "Add email"
                        placeholder: "ada@example.org"
                        vocabulary: pane.emailTypes
                    }
                    TypedValueList {
                        id: phoneList
                        objectName: "phoneList"
                        Layout.fillWidth: true
                        label: "Phone"
                        addLabel: "Add phone"
                        placeholder: "+46 70 123 45 67"
                        vocabulary: pane.phoneTypes
                    }
                    ProfileFields { section: "reach" }
                }
                Group {
                    title: "Details"
                    FormField {
                        id: birthdayInput
                        objectName: "birthdayField"
                        Layout.fillWidth: true
                        label: "Birthday"
                        placeholderText: "YYYY-MM-DD or --MM-DD"
                        text: pane.draft ? pane.draft.birthday : ""
                        invalid: !pane.birthdayValid
                        onTextEdited: pane.setValue("birthday", text)
                    }
                    Text {
                        visible: !pane.birthdayValid
                        text: "Use YYYY-MM-DD, or --MM-DD when the year is unknown."
                        color: Style.red
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontSmall
                    }
                    FormField {
                        id: orgInput
                        objectName: "orgField"
                        Layout.fillWidth: true
                        label: "Organization"
                        text: pane.draft ? pane.draft.org : ""
                        onTextEdited: pane.setValue("org", text)
                    }
                    FormField {
                        id: jobTitleInput
                        objectName: "jobTitleField"
                        Layout.fillWidth: true
                        label: "Job title"
                        placeholderText: "What they do. Dr. and Prof. go in the name's Title."
                        text: pane.draft ? pane.draft.title : ""
                        onTextEdited: pane.setValue("title", text)
                    }
                    ProfileFields { section: "work" }
                    FormField {
                        id: urlInput
                        objectName: "urlField"
                        Layout.fillWidth: true
                        label: "Website"
                        placeholderText: "https://…"
                        text: pane.draft ? pane.draft.url : ""
                        onTextEdited: pane.setValue("url", text)
                    }
                }
                Group {
                    title: "Address"
                    Repeater {
                        id: addressRepeater
                        model: pane.draft ? pane.draft.addresses : []
                        delegate: AddressEditor {
                            required property var modelData
                            required property int index
                            Layout.fillWidth: true
                            entry: modelData
                            position: index
                        }
                    }
                    ContactButton {
                        id: addAddressButton
                        objectName: "addAddress"
                        text: "Add address"
                        iconName: "plus"
                        implicitHeight: GooseMetrics.px(30)
                        onClicked: {
                            const next = Object.assign({}, pane.draft);
                            next.addresses = next.addresses.concat([{street: "", city: "", region: "", code: "", country: "", type: "home"}]);
                            pane.draft = next;
                        }
                    }
                }
                Group {
                    title: "Note"
                    TextArea {
                        id: noteInput
                        Layout.fillWidth: true
                        Layout.preferredHeight: Math.max(GooseMetrics.px(96), implicitHeight)
                        text: pane.draft ? pane.draft.note : ""
                        placeholderText: "Notes about this contact"
                        placeholderTextColor: Style.subtle
                        color: Style.text
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontBody
                        wrapMode: TextEdit.Wrap
                        onTextEdited: pane.setValue("note", text)
                        background: Rectangle {
                            color: "#0E1012"
                            radius: GooseMetrics.controlRadius
                            border.width: GooseMetrics.border
                            border.color: noteInput.activeFocus ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
                        }
                    }
                }
                Item { Layout.preferredHeight: GooseMetrics.px(4) }
            }
        }
        Rectangle { Layout.fillWidth: true; height: GooseMetrics.border; color: Qt.rgba(0.933, 0.918, 0.894, 0.075) }
        RowLayout {
            Layout.fillWidth: true
            Layout.margins: GooseMetrics.px(12)
            spacing: GooseMetrics.px(8)
            ContactButton {
                objectName: "cancelEdit"
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(40)
                text: "Cancel"
                enabled: !pane.saving
                onClicked: pane.cancel()
            }
            ContactButton {
                objectName: "saveContact"
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(40)
                text: pane.saving ? "Saving…" : "Save"
                iconName: "check"
                primary: true
                enabled: pane.valid && !pane.saving
                Accessible.name: "Save contact"
                onClicked: pane.save()
            }
        }
    }
    ChoicePicker {
        id: picker
        anchors.fill: parent
        tiers: pane.tiers
        onChosen: row => {
            if (!pane.pickRequest || !pane.pickRequest.chosen) return;
            const selected = pane.pickRequest.chosen(row);
            if (selected) picker.selected = selected;
        }
        onFreeChosen: text => { if (pane.pickRequest && pane.pickRequest.free) pane.pickRequest.free(text); }
    }
}
