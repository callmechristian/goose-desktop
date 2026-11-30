pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Qt.labs.qmlmodels
import "GooseStyle.js" as Style
import "ContactText.js" as Words
import "Tier.js" as Tier

// Clean up: duplicate suggestions, source updates and new contacts from the
// merge engine (backend ops review/apply, CONTACTS-HUB.md §3, §4), plus what the
// own channels brought: new details for known people, unsaved numbers and facts
// (ops review/apply and facts/facts-apply, §8.5), and the people saved several times under different names
// ("Probably the same person" / "Maybe the same person") and the entries nobody wants ("Probably unwanted", §9.8).
// One ListView over flat rows (section header, group card, compact new row, ...)
// kept in step with the review by key, so applying a group removes only its
// own row and the scroll position stays. Delegates are created on demand, so
// 300+ new contacts stay cheap.
Item {
    id: pane
    property var groups: []
    property var skipped: ({})
    property bool loaded: false
    property bool loading: false
    property bool busy: false
    property string error: ""
    property string resultLine: ""
    property var issues: []
    property var tiers: []
    property var factGroups: []
    property int factsUnattached: 0
    property var profileGroups: []      // Profile details (op profile-suggestions): [{uid, name, items: [{id, field_label, label, flag, ...}]}]
    signal applyRequested(var plan)
    signal factsRequested(var plan)
    signal profilesRequested(var plan)  // {items: [{id, accept: true} | {id, dismiss: true}]}
    signal skipRequested(string id)
    signal unskipRequested()
    signal refreshRequested()
    signal dismissRequested()

    readonly property var sections: [
        {kind: "exact", title: "Exact duplicates", hint: "Same name, numbers and e-mails.", all: "Merge all"},
        {kind: "likely", title: "Likely the same", hint: "They share a number or e-mail and the names are alike."},
        {kind: "check", title: "Check", hint: "They share a number or e-mail, but the names differ."},
        {kind: "maybe", title: "Same name", hint: "Same name, nothing else in common."},
        {kind: "similar", title: "Probably the same person", hint: "Saved under different names, and your chats and mail agree.", all: "Merge all confident"},
        {kind: "similar-unsure", title: "Maybe the same person", hint: "Alike, but nothing settles it. Look at each."},
        {kind: "update", title: "Changed at the source", hint: "Already in your contacts, but the source has newer details."},
        {kind: "new", title: "New contacts", hint: "Not in your contacts yet.", all: "Add all"},
        {kind: "enrich", title: "New details", hint: "People you already have, with details from your chats, mail and phone.", all: "Add all details"},
        {kind: "unsaved", title: "Unsaved numbers", hint: "You talk to these, but they have no name yet."},
        {kind: "unwanted", title: "Probably unwanted", hint: "Bare numbers, test names, one-off and service entries. Archiving keeps them in the Archive.", all: "Archive all"},
        {kind: "profiles", title: "Profile details", hint: "Countries, known-since dates and more for profiles. Nothing is saved until you accept it.", all: "Accept all confident"},
        {kind: "facts", title: "Facts", hint: "Things people told you. Nothing is saved until you accept it."}
    ]
    readonly property var sourceLabels: ({google: "Google", phone: "Phone", sim: "SIM", other: "Other", gaggle: "Gaggle",
                                          mail: "Mail", phonelog: "Phone"})
    // What you typed for an unsaved number, and the "Also called" switch of an enrich card, by group id.
    property var typedNames: ({})
    property var nameChoices: ({})
    // The name field that has the keyboard (the single-key shortcuts stay out of its way).
    property Item activeField: null
    readonly property bool typing: activeField !== null
    signal focusName(string id)
    // key -> {type: "header"|"group"|"new", ...}; rows come from it by key.
    property var rowData: ({})
    readonly property alias currentIndex: list.currentIndex
    readonly property bool listFocused: list.activeFocus
    property var visibleCounts: ({})
    property int visibleTotal: 0
    readonly property int skippedCount: groups.filter(group => skipped[group.id]).length

    // Test hook (IPC cleanupDump): the rows the list holds, in order, as {key, type}.
    function dump(): string {
        const found = [];
        for (let at = 0; at < rows.count; at++) found.push({key: rows.get(at).key, type: rows.get(at).type});
        return JSON.stringify({rows: found, counts: visibleCounts, total: visibleTotal, index: list.currentIndex});
    }
    // The list is a focus scope: forceActiveFocus on it hands focus to the name field when that was the last
    // thing focused, so the field has to let go first.
    function takeFocus(): void {
        if (activeField) activeField.focus = false;
        list.forceActiveFocus();
    }
    function focusList(): void {
        takeFocus();
        if (list.currentIndex < 0 && list.count > 0) list.currentIndex = 0;
    }
    function sourceLabel(source): string { return sourceLabels[source] || String(source || ""); }
    // Labels for where a staged card came from. A Messenger card names its network (WhatsApp, Telegram) when the
    // activity of its chats says so, else it is just "Messenger".
    function memberLabels(member, activity): var {
        if (member.source !== "gaggle") return [sourceLabel(member.source)];
        const networks = {whatsapp: "WhatsApp", telegram: "Telegram"};
        const found = (activity || []).filter(row => networks[row.channel]).map(row => networks[row.channel]);
        return found.length ? found : [sourceLabel("gaggle")];
    }
    function memberLabel(member, activity): string { return memberLabels(member, activity).join(" · "); }
    function sourceChips(group): var {
        const labels = [];
        for (const member of group.members) {
            if (member.kind !== "staged") continue;
            for (const label of memberLabels(member, group.activity)) if (labels.indexOf(label) < 0) labels.push(label);
        }
        return labels;
    }
    function primaryLabel(kind): string {
        return kind === "update" ? "Update" : kind === "new" || kind === "unsaved" ? "Add" : kind === "enrich" ? "Add details" : kind === "unwanted" ? "Archive" : "Merge";
    }
    function rejectLabel(kind): string {
        return kind === "new" ? "Don't import" : kind === "enrich" ? "Not this person" : kind === "unsaved" ? "Dismiss" : kind === "unwanted" ? "Keep" : "Not the same";
    }
    function enrichEntry(group): var {
        return (group.changes || {}).name ? {id: group.id, names: nameChoices[group.id] === true} : group.id;
    }
    function typedName(id): string { return String(typedNames[id] || "").trim(); }
    function primaryPlan(group): var {
        if (group.kind === "enrich") return {enrich: [enrichEntry(group)]};
        if (group.kind === "unsaved") return {unsaved: [{id: group.id, fn: typedName(group.id)}]};
        if (group.kind === "unwanted") return {archive: [group.id]};
        return group.kind === "update" ? {update: [group.id]} : group.kind === "new" ? {"import": [group.id]} : {merge: [group.id]};
    }
    function ids(kind): var { return groups.filter(group => group.kind === kind && !skipped[group.id]).map(group => group.id); }
    function sectionPlan(kind): var {
        if (kind === "enrich") return {enrich: groups.filter(group => group.kind === "enrich" && !skipped[group.id]).map(group => enrichEntry(group))};
        const chosen = ids(kind);
        return kind === "new" ? {"import": chosen} : kind === "unwanted" ? {archive: chosen} : {merge: chosen};
    }
    function toggleNames(id): void {
        const next = Object.assign({}, nameChoices);
        next[id] = next[id] !== true;
        nameChoices = next;
    }
    function factIds(entry): var { return entry.facts.map(fact => fact.id); }
    function profileItems(entry): var { return entry.items.map(item => ({id: item.id, accept: true})); }
    function confidentProfileItems(): var {
        const found = [];
        for (const group of profileGroups) for (const item of group.items) if (item.confident) found.push({id: item.id, accept: true});
        return found;
    }
    function rebuild(): void {
        const data = {};
        const keys = [];
        const counts = {};
        let total = 0;
        const rowTypes = {"new": "new", enrich: "enrich", unsaved: "unsaved", similar: "similar", "similar-unsure": "similar", unwanted: "unwanted"};
        for (const section of sections) {
            if (section.kind === "profiles") {
                const found = profileGroups.reduce((sum, entry) => sum + entry.items.length, 0);
                counts.profiles = found;
                total += found;
                if (!found) continue;
                const sure = profileGroups.reduce((sum, entry) => sum + entry.items.filter(item => item.confident).length, 0);
                data["h:profiles"] = {type: "header", section: section, count: found, confident: sure};
                keys.push("h:profiles");
                for (const entry of profileGroups) {
                    if (!entry.items.length) continue;
                    data["pc:" + entry.uid] = {type: "profilecontact", entry: entry};
                    keys.push("pc:" + entry.uid);
                    for (const item of entry.items) {
                        data["pi:" + item.id] = {type: "profileitem", item: item, entry: entry};
                        keys.push("pi:" + item.id);
                    }
                }
                continue;
            }
            if (section.kind === "facts") {
                const found = factGroups.reduce((sum, entry) => sum + entry.facts.length, 0);
                counts.facts = found;
                total += found;
                if (!found) continue;
                data["h:facts"] = {type: "header", section: section, count: found};
                keys.push("h:facts");
                for (const entry of factGroups) {
                    if (!entry.facts.length) continue;
                    data["fc:" + entry.uid] = {type: "factcontact", entry: entry};
                    keys.push("fc:" + entry.uid);
                    for (const fact of entry.facts) {
                        data["f:" + fact.id] = {type: "fact", fact: fact, entry: entry};
                        keys.push("f:" + fact.id);
                    }
                }
                continue;
            }
            const members = groups.filter(group => group.kind === section.kind && !skipped[group.id]);
            counts[section.kind] = members.length;
            total += members.length;
            if (!members.length) continue;
            const headerKey = "h:" + section.kind;
            data[headerKey] = {type: "header", section: section, count: members.length};
            keys.push(headerKey);
            for (const group of members) {
                data[group.id] = {type: rowTypes[section.kind] || "group", group: group};
                keys.push(group.id);
            }
        }
        if (factsUnattached > 0) {
            data["note:facts"] = {type: "note", count: factsUnattached};
            keys.push("note:facts");
        }
        visibleCounts = counts;
        visibleTotal = total;
        rowData = data;
        let at = 0;
        for (; at < keys.length; at++) {
            if (at < rows.count && rows.get(at).key === keys[at]) continue;
            let found = -1;
            for (let probe = at + 1; probe < rows.count; probe++) {
                if (rows.get(probe).key === keys[at]) { found = probe; break; }
            }
            if (found >= 0) rows.remove(at, found - at);
            else rows.insert(at, {key: keys[at], type: data[keys[at]].type});
        }
        if (rows.count > keys.length) rows.remove(keys.length, rows.count - keys.length);
    }
    onGroupsChanged: rebuild()
    onSkippedChanged: rebuild()
    onFactGroupsChanged: rebuild()
    onProfileGroupsChanged: rebuild()
    onFactsUnattachedChanged: rebuild()
    Component.onCompleted: rebuild()

    function summary(): string {
        if (!loaded) return loading ? "Looking for duplicates…" : "";
        if (visibleTotal === 0) return "";
        const parts = [];
        for (const section of sections) {
            const count = visibleCounts[section.kind] || 0;
            if (!count) continue;
            parts.push(count + " " + (section.kind === "new" ? "new" : section.kind === "update" ? (count === 1 ? "update" : "updates")
                : section.kind === "exact" ? "exact" : section.kind === "likely" ? "likely" : section.kind === "check" ? "to check"
                : section.kind === "enrich" ? "with new details" : section.kind === "unsaved" ? (count === 1 ? "unsaved number" : "unsaved numbers")
                : section.kind === "facts" ? (count === 1 ? "fact" : "facts") : section.kind === "profiles" ? "profile details" : section.kind === "similar" ? "probably the same"
                : section.kind === "similar-unsure" ? "maybe the same" : section.kind === "unwanted" ? "probably unwanted" : "same name"));
        }
        return visibleTotal + " to review · " + parts.join(" · ");
    }
    function reasonText(group): string {
        if (group.kind === "exact") return "Identical name, numbers and e-mails.";
        if (group.kind === "maybe") return "Same name, nothing else in common.";
        if (group.kind === "update") {
            const staged = group.members.filter(member => member.kind === "staged");
            return "Changed in " + (staged.length ? memberLabel(staged[0], group.activity) : "the source") + " since you imported it.";
        }
        const parts = [];
        for (const phone of (group.shared.phones || [])) parts.push("Same number " + phone);
        for (const email of (group.shared.emails || [])) parts.push("Same e-mail " + email);
        return parts.join(" · ");
    }
    // What to mark in the members: the shared keys, and for an update what is new.
    function highlights(group): var {
        const shared = group.shared || {};
        const changes = group.changes || {};
        return {phones: (shared.phones || []).concat(changes.phones || []),
                emails: (shared.emails || []).concat(changes.emails || [])};
    }
    // enrich: the proposal of an own channel; the suggested name is a separate switch, and Org is short.
    function changeLabels(changes, enrich): var {
        const labels = [];
        for (const phone of (changes.phones || [])) labels.push("Phone " + phone);
        for (const email of (changes.emails || [])) labels.push("E-mail " + email);
        for (const handle of (changes.telegram || [])) labels.push("Telegram @" + handle);
        for (const nick of (changes.nicknames || [])) labels.push("Nickname " + nick);
        const fields = [["name", "Name"], ["birthday", "Birthday"], ["org", enrich ? "Org" : "Organization"], ["title", "Title"], ["url", "Website"]];
        for (const field of fields) if (changes[field[0]] && !(enrich && field[0] === "name")) labels.push(field[1] + " " + changes[field[0]]);
        if (changes.note) labels.push("Note");
        if (changes.addresses) labels.push(changes.addresses + (changes.addresses === 1 ? " address" : " addresses"));
        if (changes.photo) labels.push("Photo");
        for (const other of (changes.other || [])) labels.push(String(other));
        return labels;
    }
    function activityText(group): string { return Words.summary(group.activity || []); }
    // The number, address or handle of a card that has no real name.
    function unsavedLabel(member): string {
        return (member.phones && member.phones.length ? member.phones[0] : "") || (member.emails && member.emails.length ? member.emails[0] : "") || member.fn || "";
    }
    function memberDetails(member): string {
        const parts = [];
        if ((member.nicknames || []).length) parts.push("Nickname " + member.nicknames.join(", "));
        if (member.birthday) parts.push("Birthday " + member.birthday);
        if (member.addresses) parts.push(member.addresses + (member.addresses === 1 ? " address" : " addresses"));
        if (member.has_photo) parts.push("Photo");
        return parts.join(" · ");
    }
    function rowDetail(member): string {
        return [member.phones && member.phones.length ? member.phones[0] : "", member.emails && member.emails.length ? member.emails[0] : "",
                member.org || ""].filter(part => part.length).join("  ·  ");
    }
    // Select a section's header (IPC/test hook, also handy for the keyboard).
    function goToSection(kind): bool {
        for (let at = 0; at < rows.count; at++) {
            if (rows.get(at).key === "h:" + kind) {
                list.currentIndex = at;
                list.positionViewAtIndex(at, ListView.Beginning);
                return true;
            }
        }
        return false;
    }
    function move(delta): void {
        if (!list.count) return;
        const target = Math.max(0, Math.min(list.count - 1, (list.currentIndex < 0 ? 0 : list.currentIndex) + delta));
        list.currentIndex = target;
        list.positionViewAtIndex(target, ListView.Contain);
    }
    function currentRow(): var {
        if (list.currentIndex < 0 || list.currentIndex >= rows.count) return null;
        return rowData[rows.get(list.currentIndex).key] || null;
    }
    function runPrimary(): void {
        const row = currentRow();
        if (!row || busy) return;
        if (row.type === "header") {
            if (row.section.kind === "profiles") { const items = confidentProfileItems(); if (items.length) pane.profilesRequested({items: items}); }
            else if (row.section.all) pane.applyRequested(sectionPlan(row.section.kind));
        }
        else if (row.type === "profilecontact") pane.profilesRequested({items: profileItems(row.entry)})
        else if (row.type === "profileitem") pane.profilesRequested({items: [{id: row.item.id, accept: true}]})
        else if (row.type === "factcontact") pane.factsRequested({accept: factIds(row.entry)});
        else if (row.type === "fact") pane.factsRequested({accept: [row.fact.id]});
        else if (row.type === "note") return;
        else if (row.type === "unsaved" && !typedName(row.group.id).length) pane.focusName(row.group.id);
        else pane.applyRequested(primaryPlan(row.group));
    }
    function runReject(): void {
        const row = currentRow();
        if (!row || busy || row.type === "header" || row.type === "factcontact" || row.type === "profilecontact" || row.type === "note") return;
        if (row.type === "profileitem") pane.profilesRequested({items: [{id: row.item.id, dismiss: true}]});
        else if (row.type === "fact") pane.factsRequested({reject: [row.fact.id]});
        else pane.applyRequested({reject: [row.group.id]});
    }
    function runSkip(): void {
        const row = currentRow();
        if (!row || !row.group) return;
        pane.skipRequested(row.group.id);
    }
    // A toggles "Also called" on a New details card.
    function runToggleNames(): void {
        const row = currentRow();
        if (row && row.type === "enrich" && (row.group.changes || {}).name) toggleNames(row.group.id);
    }
    function hintText(): string {
        const row = currentRow();
        const type = row ? row.type : "";
        const move = "↑ ↓ or Tab move · ";
        const close = " · Esc closes";
        if (type === "header") return move + (row.section.all ? "Enter applies the section" : "Home and End jump to the ends") + close;
        if (type === "enrich") return move + "Enter adds the details · A switches \"Also called\" · S skips · Delete says no" + close;
        if (type === "similar") return move + "Enter merges · S skips · Delete says they are not the same" + close;
        if (type === "unwanted") return move + "Enter archives · S skips · Delete keeps it" + close;
        if (type === "unsaved") return move + "Enter " + (typedName(row.group.id).length ? "adds the contact" : "types a name") + " · S skips · Delete dismisses" + close;
        if (type === "profilecontact") return move + "Enter accepts all of this person's details" + close;
        if (type === "profileitem") return move + "Enter accepts · Delete dismisses" + close;
        if (type === "factcontact") return move + "Enter accepts all of this person's facts" + close;
        if (type === "fact") return move + "Enter accepts · Delete rejects" + close;
        return move + "Enter applies · S skips · Delete says no" + close;
    }

    ListModel { id: rows }

    component Chip: Rectangle {
        id: chip
        property string label: ""
        property bool quiet: false
        implicitWidth: chipText.implicitWidth + 2 * GooseMetrics.px(8)
        implicitHeight: chipText.implicitHeight + 2 * GooseMetrics.px(3)
        radius: GooseMetrics.px(5)
        color: chip.quiet ? "#1F2326" : Qt.rgba(0.851, 0.545, 0.373, 0.14)
        border.width: GooseMetrics.border
        border.color: chip.quiet ? Qt.rgba(0.933, 0.918, 0.894, 0.075) : Qt.rgba(0.851, 0.545, 0.373, 0.3)
        Text {
            id: chipText
            anchors.centerIn: parent
            text: chip.label
            color: chip.quiet ? Style.muted : Style.focus
            font.family: Style.mono
            font.pixelSize: GooseMetrics.px(10.5)
            font.weight: Font.DemiBold
        }
    }
    // A phone number or e-mail; highlighted when the group is joined by it.
    component ValueLine: Item {
        id: line
        property string value: ""
        property bool shared: false
        Layout.fillWidth: true
        Layout.leftMargin: -GooseMetrics.px(6)   // the text lines up with the name
        implicitHeight: valueText.implicitHeight + 2 * GooseMetrics.itemGap
        Rectangle {
            visible: line.shared
            width: Math.min(line.width, valueText.implicitWidth + 2 * GooseMetrics.px(6))
            height: parent.height
            radius: GooseMetrics.itemGap
            color: "#2ED98B5F"
        }
        Text {
            id: valueText
            anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter; leftMargin: GooseMetrics.px(6) }
            text: line.value
            color: line.shared ? Style.focus : Style.text
            font.family: Style.font
            font.pixelSize: GooseMetrics.fontSmall
            elide: Text.ElideRight
        }
    }
    component SmallText: Text {
        Layout.fillWidth: true
        visible: text.length > 0
        color: Style.muted
        font.family: Style.font
        font.pixelSize: GooseMetrics.fontSmall
        elide: Text.ElideRight
    }
    component MemberBox: Rectangle {
        id: box
        property var member: ({})
        property var shared: ({phones: [], emails: []})
        property var activity: []
        Layout.fillWidth: true
        Layout.preferredWidth: 1
        Layout.alignment: Qt.AlignTop
        implicitHeight: boxColumn.implicitHeight + 2 * GooseMetrics.controlPadding
        radius: GooseMetrics.px(8)
        color: "#0E1012"
        border.width: GooseMetrics.border
        border.color: Qt.rgba(0.933, 0.918, 0.894, 0.075)
        ColumnLayout {
            id: boxColumn
            anchors { left: parent.left; right: parent.right; top: parent.top; margins: GooseMetrics.controlPadding }
            spacing: GooseMetrics.itemGap
            Chip {
                label: box.member.kind === "live" ? "In contacts" : pane.memberLabel(box.member, box.activity)
                quiet: box.member.kind === "live"
            }
            Text {
                Layout.fillWidth: true
                Layout.topMargin: GooseMetrics.itemGap
                text: box.member.fn || ""
                color: Style.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontBody
                font.weight: Font.Medium
                elide: Text.ElideRight
            }
            SmallText { text: [box.member.title || "", box.member.org || ""].filter(part => part.length).join(" · ") }
            Repeater {
                model: box.member.phones || []
                delegate: ValueLine {
                    required property string modelData
                    value: modelData
                    shared: (box.shared.phones || []).indexOf(modelData) >= 0
                }
            }
            Repeater {
                model: box.member.emails || []
                delegate: ValueLine {
                    required property string modelData
                    value: modelData
                    shared: (box.shared.emails || []).map(email => email.toLowerCase()).indexOf(modelData.toLowerCase()) >= 0
                }
            }
            SmallText { text: pane.memberDetails(box.member) }
            SmallText { text: box.member.note || ""; maximumLineCount: 1 }
        }
    }

    component SectionHeader: Item {
        id: header
        required property int index
        required property string key
        readonly property var row: pane.rowData[key] || null
        readonly property bool focused: ListView.isCurrentItem && list.activeFocus
        width: ListView.view ? ListView.view.width : 0
        height: headerRow.implicitHeight + 2 * GooseMetrics.controlPadding + (index > 0 ? GooseMetrics.windowPadding : 0)
        Rectangle {
            anchors { fill: parent; topMargin: header.index > 0 ? GooseMetrics.windowPadding : 0 }
            radius: GooseMetrics.controlRadius
            color: "transparent"
            border.width: header.focused ? GooseMetrics.border : 0
            border.color: Style.accent
            RowLayout {
                id: headerRow
                anchors { fill: parent; leftMargin: GooseMetrics.itemGap; rightMargin: GooseMetrics.itemGap }
                spacing: GooseMetrics.sectionGap
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.itemGap
                    RowLayout {
                        spacing: GooseMetrics.sectionGap
                        Text {
                            text: header.row ? header.row.section.title : ""
                            color: Style.text
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.px(17)
                            font.weight: Font.Bold
                            font.letterSpacing: -0.25
                        }
                        Chip { label: header.row ? String(header.row.count) : ""; quiet: true }
                    }
                    MonoLabel {
                        Layout.fillWidth: true
                        text: header.row ? header.row.section.hint : ""
                        font.capitalization: Font.MixedCase
                        font.letterSpacing: 0.2
                        font.pixelSize: GooseMetrics.px(11)
                        elide: Text.ElideRight
                    }
                }
                ContactButton {
                    visible: header.row !== null && !!header.row.section.all
                    objectName: header.row ? "all-" + header.row.section.kind : ""
                    text: header.row && header.row.section.all ? header.row.section.all + " (" + (header.row.section.kind === "profiles" ? header.row.confident : header.row.count) + ")" : ""
                    iconName: header.row && header.row.section.kind === "new" ? "plus" : header.row && header.row.section.kind === "unwanted" ? "archive" : "list-checks"
                    primary: true
                    enabled: !pane.busy && (!header.row || header.row.section.kind !== "profiles" || header.row.confident > 0)
                    focusPolicy: Qt.NoFocus
                    onClicked: {
                        list.currentIndex = header.index;
                        if (!header.row) return;
                        if (header.row.section.kind === "profiles") pane.profilesRequested({items: pane.confidentProfileItems()});
                        else pane.applyRequested(pane.sectionPlan(header.row.section.kind));
                    }
                }
            }
        }
    }

    component GroupCard: Item {
        id: card
        required property int index
        required property string key
        readonly property var g: pane.rowData[key] ? pane.rowData[key].group : null
        readonly property bool focused: ListView.isCurrentItem && list.activeFocus
        readonly property bool showResult: g !== null && (g.kind === "exact" || g.kind === "likely" || g.kind === "check" || g.kind === "maybe")
        readonly property var changeList: g !== null && g.kind === "update" ? pane.changeLabels(g.changes || {}) : []
        width: ListView.view ? ListView.view.width : 0
        height: frame.height + GooseMetrics.sectionGap
        Panel {
            id: frame
            width: parent.width
            height: body.implicitHeight + 2 * GooseMetrics.windowPadding
            radius: GooseMetrics.px(10)
            border.width: card.focused ? 1.5 : GooseMetrics.border
            border.color: card.focused ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
            TapHandler { onTapped: { list.currentIndex = card.index; pane.takeFocus(); } }
            ColumnLayout {
                id: body
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: GooseMetrics.windowPadding }
                spacing: GooseMetrics.sectionGap
                Text {
                    Layout.fillWidth: true
                    text: card.g ? pane.reasonText(card.g) : ""
                    color: Style.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontSmall
                    elide: Text.ElideRight
                }
                GridLayout {
                    Layout.fillWidth: true
                    columns: card.g ? Math.max(1, Math.min(card.g.members.length, 3)) : 1
                    columnSpacing: GooseMetrics.sectionGap
                    rowSpacing: GooseMetrics.sectionGap
                    Repeater {
                        model: card.g ? card.g.members : []
                        delegate: MemberBox {
                            required property var modelData
                            member: modelData
                            activity: card.g ? card.g.activity || [] : []
                            shared: card.g ? pane.highlights(card.g) : ({phones: [], emails: []})
                        }
                    }
                }
                Rectangle {
                    visible: card.showResult
                    Layout.fillWidth: true
                    implicitHeight: resultColumn.implicitHeight + 2 * GooseMetrics.controlPadding
                    radius: GooseMetrics.controlRadius
                    color: Style.raised
                    ColumnLayout {
                        id: resultColumn
                        anchors { left: parent.left; right: parent.right; top: parent.top; margins: GooseMetrics.controlPadding }
                        spacing: GooseMetrics.itemGap
                        Text {
                            text: "After merging"
                            color: Style.quiet
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontCaption
                        }
                        Text {
                            Layout.fillWidth: true
                            text: card.g ? card.g.merged.fn : ""
                            color: Style.text
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontBody
                            font.weight: Font.Medium
                            elide: Text.ElideRight
                        }
                        SmallText {
                            text: card.g ? [card.g.merged.title, card.g.merged.org].filter(part => part.length).join(" · ") : ""
                        }
                        SmallText {
                            text: card.g ? card.g.merged.phones.map(item => item.value).concat(card.g.merged.emails.map(item => item.value)).join("  ·  ") : ""
                            color: Style.text
                        }
                    }
                }
                ColumnLayout {
                    visible: card.changeList.length > 0
                    Layout.fillWidth: true
                    spacing: GooseMetrics.itemGap
                    Text {
                        text: "Will be added or changed"
                        color: Style.quiet
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontCaption
                    }
                    Flow {
                        Layout.fillWidth: true
                        spacing: GooseMetrics.itemGap
                        Repeater {
                            model: card.changeList
                            delegate: Chip { required property string modelData; label: "+ " + modelData }
                        }
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.sectionGap
                    Item { Layout.fillWidth: true }
                    ContactButton {
                        text: "Skip"
                        focusPolicy: Qt.NoFocus
                        Accessible.name: "Skip for now"
                        onClicked: { list.currentIndex = card.index; if (card.g) pane.skipRequested(card.g.id); }
                    }
                    ContactButton {
                        text: card.g ? pane.rejectLabel(card.g.kind) : ""
                        enabled: !pane.busy
                        focusPolicy: Qt.NoFocus
                        onClicked: { list.currentIndex = card.index; if (card.g) pane.applyRequested({reject: [card.g.id]}); }
                    }
                    ContactButton {
                        objectName: "primary"
                        text: card.g ? pane.primaryLabel(card.g.kind) : ""
                        primary: true
                        enabled: !pane.busy
                        focusPolicy: Qt.NoFocus
                        onClicked: { list.currentIndex = card.index; if (card.g) pane.applyRequested(pane.primaryPlan(card.g)); }
                    }
                }
            }
        }
    }

    component NewRow: Item {
        id: entry
        required property int index
        required property string key
        readonly property var g: pane.rowData[key] ? pane.rowData[key].group : null
        readonly property var member: g ? g.members[0] : null
        readonly property bool focused: ListView.isCurrentItem && list.activeFocus
        width: ListView.view ? ListView.view.width : 0
        height: GooseMetrics.compactRow + 2 * GooseMetrics.itemGap + GooseMetrics.itemGap
        Rectangle {
            id: rowBackground
            width: parent.width
            height: GooseMetrics.compactRow + 2 * GooseMetrics.itemGap
            radius: GooseMetrics.controlRadius
            color: hover.hovered || entry.focused ? Style.surface : "transparent"
            border.width: entry.focused ? GooseMetrics.border : 0
            border.color: Style.accent
            HoverHandler { id: hover }
            TapHandler { onTapped: { list.currentIndex = entry.index; pane.takeFocus(); } }
            RowLayout {
                anchors { fill: parent; leftMargin: GooseMetrics.itemGap; rightMargin: GooseMetrics.itemGap }
                spacing: GooseMetrics.sectionGap
                Avatar {
                    name: entry.member ? entry.member.fn : ""
                    size: GooseMetrics.px(28)
                    Layout.leftMargin: GooseMetrics.itemGap
                }
                Text {
                    Layout.preferredWidth: parent.width * 0.3
                    text: entry.member ? entry.member.fn : ""
                    color: Style.text
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontBody
                    elide: Text.ElideRight
                }
                Text {
                    Layout.fillWidth: true
                    text: entry.member ? pane.rowDetail(entry.member) : ""
                    color: Style.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontSmall
                    elide: Text.ElideRight
                }
                Chip { label: entry.member ? pane.memberLabel(entry.member, entry.g ? entry.g.activity : []) : "" }
                ContactButton {
                    text: "Skip"
                    implicitHeight: GooseMetrics.compactRow
                    focusPolicy: Qt.NoFocus
                    onClicked: { list.currentIndex = entry.index; if (entry.g) pane.skipRequested(entry.g.id); }
                }
                ContactButton {
                    text: "Don't import"
                    implicitHeight: GooseMetrics.compactRow
                    enabled: !pane.busy
                    focusPolicy: Qt.NoFocus
                    onClicked: { list.currentIndex = entry.index; if (entry.g) pane.applyRequested({reject: [entry.g.id]}); }
                }
                ContactButton {
                    objectName: "primary"
                    text: "Add"
                    iconName: "plus"
                    primary: true
                    implicitHeight: GooseMetrics.compactRow
                    enabled: !pane.busy
                    focusPolicy: Qt.NoFocus
                    onClicked: { list.currentIndex = entry.index; if (entry.g) pane.applyRequested(pane.primaryPlan(entry.g)); }
                }
            }
        }
    }

    function lastContactDays(member): int {
        return member.last_contact ? Tier.daysSince(member.last_contact.at) : -1;
    }
    function sourceChipLabels(member): var {
        const labels = [];
        for (const source of (member.sources || [])) {
            const label = sourceLabel(source);
            if (label.length && labels.indexOf(label) < 0) labels.push(label);
        }
        return labels;
    }

    // One card of a "same person" group: the tier ring around the portrait, the name, the numbers and addresses,
    // where the card came from and when you last spoke.
    component SimilarMember: Rectangle {
        id: box
        property var member: ({})
        property bool kept: false
        Layout.fillWidth: true
        Layout.preferredWidth: 1
        Layout.alignment: Qt.AlignTop
        implicitHeight: boxColumn.implicitHeight + 2 * GooseMetrics.controlPadding
        radius: GooseMetrics.px(8)
        color: "#0E1012"
        border.width: GooseMetrics.border
        border.color: box.kept ? Qt.rgba(0.851, 0.545, 0.373, 0.45) : Qt.rgba(0.933, 0.918, 0.894, 0.075)
        ColumnLayout {
            id: boxColumn
            anchors { left: parent.left; right: parent.right; top: parent.top; margins: GooseMetrics.controlPadding }
            spacing: GooseMetrics.itemGap
            RowLayout {
                Layout.fillWidth: true
                spacing: GooseMetrics.sectionGap
                ContactMark {
                    Layout.alignment: Qt.AlignTop
                    name: box.member.fn || ""
                    photo: box.member.photo || ""
                    kind: box.member.kind_of || "person"
                    tier: box.member.tier || ""
                    tiers: pane.tiers
                    size: GooseMetrics.px(44)
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(1)
                    Text {
                        objectName: "memberName"
                        Layout.fillWidth: true
                        text: box.member.fn || ""
                        color: Style.text
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(15)
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }
                    Text {
                        Layout.fillWidth: true
                        text: box.member.kind_of === "business" ? "Business" : (Tier.name(pane.tiers, box.member.tier) || "No tier yet")
                        color: box.member.kind_of === "business" || !box.member.tier ? Style.subtle : Tier.color(pane.tiers, box.member.tier)
                        font.family: Style.mono
                        font.pixelSize: GooseMetrics.px(10.5)
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }
                }
                LastContactPill {
                    Layout.alignment: Qt.AlignTop
                    channel: box.member.last_contact ? box.member.last_contact.channel : ""
                    days: pane.lastContactDays(box.member)
                }
            }
            SmallText { text: [box.member.title || "", box.member.org || ""].filter(part => part.length).join(" · ") }
            Repeater {
                model: box.member.phones || []
                delegate: ValueLine { required property string modelData; value: modelData }
            }
            Repeater {
                model: box.member.emails || []
                delegate: ValueLine { required property string modelData; value: modelData }
            }
            SmallText { text: pane.memberDetails(box.member) }
            Flow {
                Layout.fillWidth: true
                Layout.topMargin: GooseMetrics.itemGap
                spacing: GooseMetrics.itemGap
                Repeater {
                    model: pane.sourceChipLabels(box.member)
                    delegate: Chip { required property string modelData; label: modelData; quiet: true }
                }
                Chip { visible: box.kept; label: "Card kept"; quiet: true }
            }
        }
    }

    // "Probably the same person" / "Maybe the same person": the members side by side, the evidence for it as chips,
    // the reason, and what the merged card will be (name, tier, the names it keeps as nicknames).
    component SimilarCard: Item {
        id: card
        required property int index
        required property string key
        readonly property var g: pane.rowData[key] ? pane.rowData[key].group : null
        readonly property bool focused: ListView.isCurrentItem && list.activeFocus
        readonly property var merged: g ? g.merged : null
        readonly property string mergedTier: merged && merged.kind !== "business" ? merged.tier || "" : ""
        // The merged card takes the closest tier; say so when the cards had different ones.
        readonly property var memberTiers: g ? g.members.filter(member => member.tier && member.kind_of !== "business").map(member => member.tier) : []
        readonly property int tieredCount: memberTiers.length
        readonly property bool tiersDiffer: memberTiers.filter((slug, at) => memberTiers.indexOf(slug) === at).length > 1
        width: ListView.view ? ListView.view.width : 0
        height: frame.height + GooseMetrics.sectionGap
        Panel {
            id: frame
            width: parent.width
            height: body.implicitHeight + 2 * GooseMetrics.windowPadding
            radius: GooseMetrics.px(10)
            border.width: card.focused ? 1.5 : GooseMetrics.border
            border.color: card.focused ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
            TapHandler { onTapped: { list.currentIndex = card.index; pane.takeFocus(); } }
            ColumnLayout {
                id: body
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: GooseMetrics.windowPadding }
                spacing: GooseMetrics.sectionGap
                RowLayout {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.sectionGap
                    Text {
                        objectName: "similarReason"
                        Layout.fillWidth: true
                        text: card.g && card.g.reason ? card.g.reason : "Their names fit, and nothing says otherwise."
                        color: Style.muted
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontSmall
                        elide: Text.ElideRight
                    }
                    Text {
                        objectName: "similarConfidence"
                        text: card.g ? Math.round(card.g.confidence * 100) + "%" : ""
                        color: card.g && card.g.kind === "similar" ? Style.green : Style.subtle
                        font.family: Style.mono
                        font.pixelSize: GooseMetrics.px(11)
                        font.weight: Font.DemiBold
                    }
                }
                Flow {
                    objectName: "similarEvidence"
                    visible: card.g !== null && (card.g.evidence || []).length > 0
                    Layout.fillWidth: true
                    spacing: GooseMetrics.itemGap
                    Repeater {
                        model: card.g ? card.g.evidence || [] : []
                        delegate: Chip { required property string modelData; label: modelData }
                    }
                }
                GridLayout {
                    Layout.fillWidth: true
                    columns: card.g ? Math.max(1, Math.min(card.g.members.length, 3)) : 1
                    columnSpacing: GooseMetrics.sectionGap
                    rowSpacing: GooseMetrics.sectionGap
                    Repeater {
                        model: card.g ? card.g.members : []
                        delegate: SimilarMember {
                            required property var modelData
                            member: modelData
                            kept: card.g !== null && modelData.uid === card.g.survivor
                        }
                    }
                }
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: resultRow.implicitHeight + 2 * GooseMetrics.controlPadding
                    radius: GooseMetrics.controlRadius
                    color: Style.raised
                    RowLayout {
                        id: resultRow
                        anchors { left: parent.left; right: parent.right; top: parent.top; margins: GooseMetrics.controlPadding }
                        spacing: GooseMetrics.sectionGap
                        ContactMark {
                            Layout.alignment: Qt.AlignTop
                            name: card.merged ? card.merged.fn : ""
                            photo: card.g && card.g.members.length ? card.g.members.reduce((best, member) => best || member.photo, "") : ""
                            kind: card.merged ? card.merged.kind : "person"
                            tier: card.mergedTier
                            tiers: pane.tiers
                            size: GooseMetrics.px(44)
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: GooseMetrics.itemGap
                            Text {
                                text: "After merging"
                                color: Style.quiet
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontCaption
                            }
                            Text {
                                objectName: "mergedName"
                                Layout.fillWidth: true
                                text: card.merged ? card.merged.fn : ""
                                color: Style.text
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.px(17)
                                font.weight: Font.Bold
                                font.letterSpacing: -0.25
                                elide: Text.ElideRight
                            }
                            Flow {
                                Layout.fillWidth: true
                                spacing: GooseMetrics.itemGap
                                Chip {
                                    objectName: "mergedTier"
                                    label: card.merged && card.merged.kind === "business" ? "Business"
                                        : (Tier.name(pane.tiers, card.mergedTier) || "No tier") + (card.tiersDiffer ? " · the closest of " + card.tieredCount : "")
                                    quiet: true
                                }
                                Repeater {
                                    model: card.g ? card.g.keeps || [] : []
                                    delegate: Chip { required property string modelData; label: "keeps “" + modelData + "” as nickname" }
                                }
                            }
                            SmallText {
                                text: card.merged ? card.merged.phones.map(item => item.value).concat(card.merged.emails.map(item => item.value)).join("  ·  ") : ""
                                color: Style.text
                            }
                        }
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.sectionGap
                    Item { Layout.fillWidth: true }
                    ContactButton {
                        text: "Skip"
                        focusPolicy: Qt.NoFocus
                        Accessible.name: "Skip for now"
                        onClicked: { list.currentIndex = card.index; if (card.g) pane.skipRequested(card.g.id); }
                    }
                    ContactButton {
                        objectName: "reject"
                        text: "Not the same"
                        enabled: !pane.busy
                        focusPolicy: Qt.NoFocus
                        onClicked: { list.currentIndex = card.index; if (card.g) pane.applyRequested({reject: [card.g.id]}); }
                    }
                    ContactButton {
                        objectName: "primary"
                        text: "Merge"
                        primary: true
                        enabled: !pane.busy
                        focusPolicy: Qt.NoFocus
                        onClicked: { list.currentIndex = card.index; if (card.g) pane.applyRequested(pane.primaryPlan(card.g)); }
                    }
                }
            }
        }
    }

    // "Probably unwanted": one card, why it looks unwanted, Keep or Archive.
    component UnwantedRow: Item {
        id: entry
        required property int index
        required property string key
        readonly property var g: pane.rowData[key] ? pane.rowData[key].group : null
        readonly property var member: g ? g.members[0] : null
        readonly property bool focused: ListView.isCurrentItem && list.activeFocus
        readonly property real rowHeight: Math.max(GooseMetrics.compactRow, infoColumn.implicitHeight) + 2 * GooseMetrics.px(7)
        width: ListView.view ? ListView.view.width : 0
        height: rowHeight + GooseMetrics.itemGap
        Rectangle {
            width: parent.width
            height: entry.rowHeight
            radius: GooseMetrics.px(8)
            color: hover.hovered || entry.focused ? "#121517" : "transparent"
            border.width: entry.focused ? GooseMetrics.border : 0
            border.color: Style.accent
            HoverHandler { id: hover }
            TapHandler { onTapped: { list.currentIndex = entry.index; pane.takeFocus(); } }
            RowLayout {
                anchors { fill: parent; leftMargin: GooseMetrics.itemGap; rightMargin: GooseMetrics.itemGap }
                spacing: GooseMetrics.sectionGap
                ContactMark {
                    Layout.leftMargin: GooseMetrics.sectionGap
                    Layout.alignment: Qt.AlignVCenter
                    name: entry.member ? entry.member.fn : ""
                    photo: entry.member ? entry.member.photo || "" : ""
                    kind: entry.member ? entry.member.kind_of || "person" : "person"
                    tier: entry.member ? entry.member.tier || "" : ""
                    tiers: pane.tiers
                    size: GooseMetrics.px(34)
                }
                ColumnLayout {
                    id: infoColumn
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    spacing: GooseMetrics.px(2)
                    Text {
                        objectName: "unwantedName"
                        Layout.fillWidth: true
                        text: entry.member ? (entry.member.fn || pane.unsavedLabel(entry.member)) : ""
                        color: Style.text
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(14.5)
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: text.length > 0
                        text: entry.member ? pane.rowDetail(entry.member) : ""
                        color: Style.muted
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontSmall
                        elide: Text.ElideRight
                    }
                }
                Chip {
                    objectName: "unwantedReason"
                    Layout.alignment: Qt.AlignVCenter
                    label: entry.g ? entry.g.reason : ""
                }
                ContactButton {
                    text: "Skip"
                    implicitHeight: GooseMetrics.compactRow
                    focusPolicy: Qt.NoFocus
                    onClicked: { list.currentIndex = entry.index; if (entry.g) pane.skipRequested(entry.g.id); }
                }
                ContactButton {
                    objectName: "reject"
                    text: "Keep"
                    implicitHeight: GooseMetrics.compactRow
                    enabled: !pane.busy
                    focusPolicy: Qt.NoFocus
                    onClicked: { list.currentIndex = entry.index; if (entry.g) pane.applyRequested({reject: [entry.g.id]}); }
                }
                ContactButton {
                    objectName: "primary"
                    text: "Archive"
                    iconName: "archive"
                    primary: true
                    implicitHeight: GooseMetrics.compactRow
                    enabled: !pane.busy
                    focusPolicy: Qt.NoFocus
                    onClicked: { list.currentIndex = entry.index; if (entry.g) pane.applyRequested(pane.primaryPlan(entry.g)); }
                }
            }
        }
    }

    // "Also called …": a switch, off by default (WhatsApp and mail display names are noisy).
    component NameToggle: AbstractButton {
        id: toggle
        property string name: ""
        property bool on: false
        implicitHeight: GooseMetrics.compactRow
        implicitWidth: toggleRow.implicitWidth + 2 * GooseMetrics.controlPadding
        hoverEnabled: true
        focusPolicy: Qt.NoFocus
        Accessible.role: Accessible.CheckBox
        Accessible.name: "Also called " + name
        Accessible.checkable: true
        Accessible.checked: on
        background: Rectangle {
            radius: GooseMetrics.controlRadius
            color: toggle.down ? Style.pressed : toggle.hovered ? Style.raised : Style.surface
            border.width: GooseMetrics.border
            border.color: toggle.on ? Style.accent : Style.border
        }
        contentItem: RowLayout {
            id: toggleRow
            spacing: GooseMetrics.sectionGap
            Rectangle {
                Layout.leftMargin: GooseMetrics.controlPadding
                Layout.preferredWidth: GooseMetrics.iconSmall
                Layout.preferredHeight: GooseMetrics.iconSmall
                radius: GooseMetrics.itemGap
                color: toggle.on ? Style.accent : "transparent"
                border.width: GooseMetrics.border
                border.color: toggle.on ? Style.accent : Style.lineStrong
                GooseIcon {
                    anchors.centerIn: parent
                    visible: toggle.on
                    name: "check"
                    size: GooseMetrics.iconSmall - 4
                    color: Style.background
                }
            }
            Text {
                Layout.rightMargin: GooseMetrics.controlPadding
                text: "Also called “" + toggle.name + "”"
                color: toggle.on ? Style.text : Style.muted
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontSmall
            }
        }
    }

    // New details for a person you already have: their name, each new item as a chip, where it came from.
    component EnrichCard: Item {
        id: card
        required property int index
        required property string key
        readonly property var g: pane.rowData[key] ? pane.rowData[key].group : null
        readonly property var live: g ? g.members.find(member => member.kind === "live") : null
        readonly property bool focused: ListView.isCurrentItem && list.activeFocus
        readonly property var labels: g ? pane.changeLabels(g.changes || {}, true) : []
        readonly property string suggestion: g && g.changes ? g.changes.name || "" : ""
        readonly property string activityLine: g ? pane.activityText(g) : ""
        width: ListView.view ? ListView.view.width : 0
        height: frame.height + GooseMetrics.sectionGap
        Panel {
            id: frame
            width: parent.width
            height: body.implicitHeight + 2 * GooseMetrics.windowPadding
            radius: GooseMetrics.px(10)
            border.width: card.focused ? 1.5 : GooseMetrics.border
            border.color: card.focused ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
            TapHandler { onTapped: { list.currentIndex = card.index; pane.takeFocus(); } }
            ColumnLayout {
                id: body
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: GooseMetrics.windowPadding }
                spacing: GooseMetrics.sectionGap
                RowLayout {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.sectionGap
                    Avatar {
                        name: card.live ? card.live.fn : ""
                        size: GooseMetrics.px(36)
                        Layout.alignment: Qt.AlignTop
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: GooseMetrics.itemGap
                        Text {
                            Layout.fillWidth: true
                            text: card.live ? card.live.fn : ""
                            color: Style.text
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontBody
                            font.weight: Font.Medium
                            elide: Text.ElideRight
                        }
                        SmallText { text: card.live ? pane.rowDetail(card.live) : "" }
                        SmallText { text: card.activityLine; color: Style.quiet }
                    }
                    Row {
                        Layout.alignment: Qt.AlignTop
                        spacing: GooseMetrics.itemGap
                        Repeater {
                            model: card.g ? pane.sourceChips(card.g) : []
                            delegate: Chip { required property string modelData; label: modelData }
                        }
                    }
                }
                ColumnLayout {
                    visible: card.labels.length > 0 || card.suggestion.length > 0
                    Layout.fillWidth: true
                    spacing: GooseMetrics.itemGap
                    Text {
                        text: "Will be added"
                        color: Style.quiet
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontCaption
                    }
                    Flow {
                        Layout.fillWidth: true
                        spacing: GooseMetrics.itemGap
                        Repeater {
                            model: card.labels
                            delegate: Chip { required property string modelData; label: "+ " + modelData }
                        }
                    }
                }
                NameToggle {
                    objectName: "namesToggle"
                    visible: card.suggestion.length > 0
                    name: card.suggestion
                    on: card.g ? pane.nameChoices[card.g.id] === true : false
                    onClicked: { list.currentIndex = card.index; if (card.g) pane.toggleNames(card.g.id); }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.sectionGap
                    Item { Layout.fillWidth: true }
                    ContactButton {
                        text: "Skip"
                        focusPolicy: Qt.NoFocus
                        Accessible.name: "Skip for now"
                        onClicked: { list.currentIndex = card.index; if (card.g) pane.skipRequested(card.g.id); }
                    }
                    ContactButton {
                        text: "Not this person"
                        enabled: !pane.busy
                        focusPolicy: Qt.NoFocus
                        onClicked: { list.currentIndex = card.index; if (card.g) pane.applyRequested({reject: [card.g.id]}); }
                    }
                    ContactButton {
                        objectName: "primary"
                        text: "Add details"
                        primary: true
                        enabled: !pane.busy
                        focusPolicy: Qt.NoFocus
                        onClicked: { list.currentIndex = card.index; if (card.g) pane.applyRequested(pane.primaryPlan(card.g)); }
                    }
                }
            }
        }
    }

    // A number or address with no name: type one to keep it, or dismiss it.
    component UnsavedRow: Item {
        id: entry
        required property int index
        required property string key
        readonly property var g: pane.rowData[key] ? pane.rowData[key].group : null
        readonly property var member: g ? g.members[0] : null
        readonly property var events: g && g.recent ? g.recent : []
        readonly property bool focused: ListView.isCurrentItem && list.activeFocus
        readonly property bool named: nameField.text.trim().length > 0
        readonly property real rowHeight: Math.max(GooseMetrics.compactRow, infoColumn.implicitHeight) + 2 * GooseMetrics.px(7)
        width: ListView.view ? ListView.view.width : 0
        height: rowHeight + GooseMetrics.itemGap
        Connections {
            target: pane
            function onFocusName(id: string): void { if (entry.g && id === entry.g.id) nameField.forceActiveFocus(); }
        }
        Rectangle {
            width: parent.width
            height: entry.rowHeight
            radius: GooseMetrics.px(8)
            color: hover.hovered || entry.focused || nameField.activeFocus ? "#121517" : "transparent"
            border.width: entry.focused ? GooseMetrics.border : 0
            border.color: Style.accent
            HoverHandler { id: hover }
            TapHandler { onTapped: { list.currentIndex = entry.index; if (!nameField.activeFocus) pane.takeFocus(); } }
            RowLayout {
                anchors { fill: parent; leftMargin: GooseMetrics.itemGap; rightMargin: GooseMetrics.itemGap }
                spacing: GooseMetrics.sectionGap
                Rectangle {
                    Layout.leftMargin: GooseMetrics.sectionGap
                    Layout.alignment: Qt.AlignVCenter
                    implicitWidth: GooseMetrics.px(30)
                    implicitHeight: GooseMetrics.px(30)
                    radius: width / 2
                    color: "transparent"
                    border.width: 1.5
                    border.color: Tier.UNTIERED
                    GooseIcon {
                        anchors.centerIn: parent
                        name: entry.member && entry.member.emails.length && !entry.member.phones.length ? "mail" : "phone"
                        size: GooseMetrics.px(14)
                        stroke: 1.75
                        color: Style.subtle
                    }
                }
                ColumnLayout {
                    id: infoColumn
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    spacing: GooseMetrics.px(2)
                    Text {
                        Layout.fillWidth: true
                        text: entry.member ? pane.unsavedLabel(entry.member) : ""
                        color: Style.text
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(14.5)
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }
                    Repeater {
                        model: entry.events
                        delegate: RowLayout {
                            id: eventLine
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: GooseMetrics.px(6)
                            GooseIcon {
                                name: eventLine.modelData.channel === "sms" ? "message-square" : eventLine.modelData.direction === "missed" ? "phone-missed"
                                    : eventLine.modelData.direction === "out" ? "phone-outgoing" : "phone-incoming"
                                size: GooseMetrics.px(12)
                                stroke: 2
                                color: eventLine.modelData.direction === "missed" ? Style.red : Style.subtle
                            }
                            Text {
                                Layout.fillWidth: true
                                text: Words.recentLine(eventLine.modelData)
                                color: eventLine.modelData.direction === "missed" ? Style.red : Style.muted
                                font.family: Style.mono
                                font.pixelSize: GooseMetrics.px(11)
                                elide: Text.ElideRight
                            }
                        }
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: entry.events.length === 0 && text.length > 0
                        text: entry.g ? pane.activityText(entry.g) : ""
                        color: Style.muted
                        font.family: Style.mono
                        font.pixelSize: GooseMetrics.px(11)
                        elide: Text.ElideRight
                    }
                }
                TextField {
                    id: nameField
                    objectName: "nameField"
                    Layout.preferredWidth: GooseMetrics.px(210)
                    Layout.preferredHeight: GooseMetrics.compactRow
                    placeholderText: "Name"
                    color: Style.text
                    placeholderTextColor: Style.quiet
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontBody
                    verticalAlignment: TextInput.AlignVCenter
                    topPadding: 0
                    bottomPadding: 0
                    selectByMouse: true
                    maximumLength: 256
                    Accessible.name: "Name for this number"
                    Component.onCompleted: text = entry.g ? pane.typedNames[entry.g.id] || "" : ""
                    onTextEdited: {
                        if (!entry.g) return;
                        const next = Object.assign({}, pane.typedNames);
                        next[entry.g.id] = text;
                        pane.typedNames = next;
                    }
                    onActiveFocusChanged: {
                        if (activeFocus) { pane.activeField = nameField; list.currentIndex = entry.index; }
                        else if (pane.activeField === nameField) pane.activeField = null;
                    }
                    Component.onDestruction: if (pane.activeField === nameField) pane.activeField = null
                    function submit(): void {
                        if (!entry.named || pane.busy || !entry.g) return;
                        pane.takeFocus();
                        pane.applyRequested(pane.primaryPlan(entry.g));
                    }
                    // Enter is handled here, so it does not travel on to the list's own Enter.
                    Keys.onReturnPressed: event => { submit(); event.accepted = true; }
                    Keys.onEnterPressed: event => { submit(); event.accepted = true; }
                    // Leaving the field hands the keyboard back to the list.
                    Keys.onEscapePressed: event => { pane.takeFocus(); event.accepted = true; }
                    Keys.onUpPressed: event => { pane.takeFocus(); pane.move(-1); event.accepted = true; }
                    Keys.onDownPressed: event => { pane.takeFocus(); pane.move(1); event.accepted = true; }
                    Keys.onTabPressed: event => { pane.takeFocus(); pane.move(1); event.accepted = true; }
                    Keys.onBacktabPressed: event => { pane.takeFocus(); pane.move(-1); event.accepted = true; }
                    background: Rectangle {
                        color: "#0E1012"
                        radius: GooseMetrics.controlRadius
                        border.width: GooseMetrics.border
                        border.color: nameField.activeFocus ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
                    }
                }
                ContactButton {
                    objectName: "primary"
                    text: "Add"
                    iconName: "plus"
                    primary: true
                    implicitHeight: GooseMetrics.compactRow
                    enabled: entry.named && !pane.busy
                    focusPolicy: Qt.NoFocus
                    onClicked: { list.currentIndex = entry.index; if (entry.g) pane.applyRequested(pane.primaryPlan(entry.g)); }
                }
                ContactButton {
                    text: "Dismiss"
                    implicitHeight: GooseMetrics.compactRow
                    enabled: !pane.busy
                    focusPolicy: Qt.NoFocus
                    onClicked: { list.currentIndex = entry.index; if (entry.g) pane.applyRequested({reject: [entry.g.id]}); }
                }
            }
        }
    }

    // The contact a run of facts is about, with Accept all.
    component FactContactRow: Item {
        id: head
        required property int index
        required property string key
        readonly property var row: pane.rowData[key] || null
        readonly property bool focused: ListView.isCurrentItem && list.activeFocus
        width: ListView.view ? ListView.view.width : 0
        height: GooseMetrics.compactRow + 2 * GooseMetrics.itemGap + GooseMetrics.itemGap + (index > 0 ? GooseMetrics.sectionGap : 0)
        Rectangle {
            anchors { fill: parent; topMargin: head.index > 0 ? GooseMetrics.sectionGap : 0; bottomMargin: GooseMetrics.itemGap }
            radius: GooseMetrics.controlRadius
            color: "transparent"
            border.width: head.focused ? GooseMetrics.border : 0
            border.color: Style.accent
            TapHandler { onTapped: { list.currentIndex = head.index; pane.takeFocus(); } }
            RowLayout {
                anchors { fill: parent; leftMargin: GooseMetrics.itemGap; rightMargin: GooseMetrics.itemGap }
                spacing: GooseMetrics.sectionGap
                Avatar {
                    name: head.row ? head.row.entry.name : ""
                    size: GooseMetrics.px(28)
                    Layout.leftMargin: GooseMetrics.itemGap
                }
                Text {
                    Layout.fillWidth: true
                    text: head.row ? head.row.entry.name : ""
                    color: Style.text
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontBody
                    font.weight: Font.Medium
                    elide: Text.ElideRight
                }
                Chip { label: head.row ? String(head.row.entry.facts.length) : ""; quiet: true }
                ContactButton {
                    objectName: "acceptAll"
                    text: "Accept all"
                    iconName: "check"
                    implicitHeight: GooseMetrics.compactRow
                    enabled: !pane.busy
                    focusPolicy: Qt.NoFocus
                    Accessible.name: head.row ? "Accept all facts about " + head.row.entry.name : "Accept all"
                    onClicked: { list.currentIndex = head.index; if (head.row) pane.factsRequested({accept: pane.factIds(head.row.entry)}); }
                }
            }
        }
    }

    // One fact: its kind, the sentence, the words it came from, where and when.
    component FactRow: Item {
        id: fact
        required property int index
        required property string key
        readonly property var f: pane.rowData[key] ? pane.rowData[key].fact : null
        readonly property bool focused: ListView.isCurrentItem && list.activeFocus
        readonly property string kindLabel: f ? f.kind.charAt(0).toUpperCase() + f.kind.slice(1) : ""
        width: ListView.view ? ListView.view.width : 0
        height: frame.height + GooseMetrics.itemGap
        Panel {
            id: frame
            x: GooseMetrics.px(40)
            width: parent.width - x
            height: factBody.implicitHeight + 2 * GooseMetrics.controlPadding
            radius: GooseMetrics.px(8)
            border.width: fact.focused ? 1.5 : GooseMetrics.border
            border.color: fact.focused ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
            TapHandler { onTapped: { list.currentIndex = fact.index; pane.takeFocus(); } }
            RowLayout {
                id: factBody
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: GooseMetrics.controlPadding }
                spacing: GooseMetrics.sectionGap
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignTop
                    spacing: GooseMetrics.itemGap
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: GooseMetrics.sectionGap
                        Chip { label: fact.kindLabel; Layout.alignment: Qt.AlignTop }
                        Text {
                            Layout.fillWidth: true
                            text: fact.f ? fact.f.text : ""
                            color: Style.text
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontBody
                            wrapMode: Text.WordWrap
                        }
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: text.length > 0
                        text: fact.f && fact.f.quote ? "“" + fact.f.quote + "”" : ""
                        color: Style.muted
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontSmall
                        font.italic: true
                        wrapMode: Text.WordWrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                    }
                    Text {
                        Layout.fillWidth: true
                        text: fact.f ? Words.factSource(fact.f) : ""
                        color: Style.quiet
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontCaption
                    }
                }
                ContactButton {
                    text: "Reject"
                    implicitHeight: GooseMetrics.compactRow
                    Layout.alignment: Qt.AlignVCenter
                    enabled: !pane.busy
                    focusPolicy: Qt.NoFocus
                    onClicked: { list.currentIndex = fact.index; if (fact.f) pane.factsRequested({reject: [fact.f.id]}); }
                }
                ContactButton {
                    objectName: "primary"
                    text: "Accept"
                    iconName: "check"
                    primary: true
                    implicitHeight: GooseMetrics.compactRow
                    Layout.alignment: Qt.AlignVCenter
                    enabled: !pane.busy
                    focusPolicy: Qt.NoFocus
                    onClicked: { list.currentIndex = fact.index; if (fact.f) pane.factsRequested({accept: [fact.f.id]}); }
                }
            }
        }
    }

    // The contact a run of profile details is about, with Accept all.
    component ProfileContactRow: Item {
        id: head
        required property int index
        required property string key
        readonly property var row: pane.rowData[key] || null
        readonly property bool focused: ListView.isCurrentItem && list.activeFocus
        width: ListView.view ? ListView.view.width : 0
        height: GooseMetrics.compactRow + 2 * GooseMetrics.itemGap + GooseMetrics.itemGap + (index > 0 ? GooseMetrics.sectionGap : 0)
        Rectangle {
            anchors { fill: parent; topMargin: head.index > 0 ? GooseMetrics.sectionGap : 0; bottomMargin: GooseMetrics.itemGap }
            radius: GooseMetrics.controlRadius
            color: "transparent"
            border.width: head.focused ? GooseMetrics.border : 0
            border.color: Style.accent
            TapHandler { onTapped: { list.currentIndex = head.index; pane.takeFocus(); } }
            RowLayout {
                anchors { fill: parent; leftMargin: GooseMetrics.itemGap; rightMargin: GooseMetrics.itemGap }
                spacing: GooseMetrics.sectionGap
                Avatar {
                    name: head.row ? head.row.entry.name : ""
                    size: GooseMetrics.px(28)
                    Layout.leftMargin: GooseMetrics.itemGap
                }
                Text {
                    objectName: "profileContactName"
                    Layout.fillWidth: true
                    text: head.row ? head.row.entry.name : ""
                    color: Style.text
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontBody
                    font.weight: Font.Medium
                    elide: Text.ElideRight
                }
                Chip { label: head.row ? String(head.row.entry.items.length) : ""; quiet: true }
                ContactButton {
                    objectName: "acceptAll"
                    text: "Accept all"
                    iconName: "check"
                    implicitHeight: GooseMetrics.compactRow
                    enabled: !pane.busy
                    focusPolicy: Qt.NoFocus
                    Accessible.name: head.row ? "Accept all details of " + head.row.entry.name : "Accept all"
                    onClicked: { list.currentIndex = head.index; if (head.row) pane.profilesRequested({items: pane.profileItems(head.row.entry)}); }
                }
            }
        }
    }

    // One profile detail: the field, the value (with its flag), where it came from and how sure, Dismiss and Accept.
    component ProfileItemRow: Item {
        id: detail
        required property int index
        required property string key
        readonly property var d: pane.rowData[key] ? pane.rowData[key].item : null
        readonly property bool focused: ListView.isCurrentItem && list.activeFocus
        width: ListView.view ? ListView.view.width : 0
        height: frame.height + GooseMetrics.itemGap
        Panel {
            id: frame
            x: GooseMetrics.px(40)
            width: parent.width - x
            height: detailBody.implicitHeight + 2 * GooseMetrics.controlPadding
            radius: GooseMetrics.px(8)
            border.width: detail.focused ? 1.5 : GooseMetrics.border
            border.color: detail.focused ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
            TapHandler { onTapped: { list.currentIndex = detail.index; pane.takeFocus(); } }
            RowLayout {
                id: detailBody
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: GooseMetrics.controlPadding }
                spacing: GooseMetrics.sectionGap
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignTop
                    spacing: GooseMetrics.itemGap
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: GooseMetrics.sectionGap
                        Chip { label: detail.d ? detail.d.field_label : ""; Layout.alignment: Qt.AlignVCenter }
                        Text {
                            visible: !!detail.d && detail.d.flag.length > 0
                            text: detail.d ? detail.d.flag : ""
                            font.pixelSize: GooseMetrics.px(18)
                            font.family: "Noto Color Emoji"
                        }
                        Text {
                            objectName: "profileItemValue"
                            Layout.fillWidth: true
                            text: detail.d ? detail.d.label : ""
                            color: Style.text
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontBody
                            font.weight: Font.DemiBold
                            wrapMode: Text.WordWrap
                        }
                        Chip { visible: !!detail.d && detail.d.confident; label: detail.d ? Math.round(detail.d.confidence * 100) + "%" : ""; quiet: false }
                        Chip { visible: !!detail.d && !detail.d.confident; label: detail.d ? Math.round(detail.d.confidence * 100) + "%" : ""; quiet: true }
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: text.length > 0
                        text: detail.d && detail.d.quote ? "“" + detail.d.quote + "”" : ""
                        color: Style.muted
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontSmall
                        font.italic: true
                        wrapMode: Text.WordWrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                    }
                    Text {
                        Layout.fillWidth: true
                        text: detail.d ? detail.d.source_label : ""
                        color: Style.quiet
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontCaption
                    }
                }
                ContactButton {
                    text: "Dismiss"
                    implicitHeight: GooseMetrics.compactRow
                    Layout.alignment: Qt.AlignVCenter
                    enabled: !pane.busy
                    focusPolicy: Qt.NoFocus
                    onClicked: { list.currentIndex = detail.index; if (detail.d) pane.profilesRequested({items: [{id: detail.d.id, dismiss: true}]}); }
                }
                ContactButton {
                    objectName: "primary"
                    text: "Accept"
                    iconName: "check"
                    primary: true
                    implicitHeight: GooseMetrics.compactRow
                    Layout.alignment: Qt.AlignVCenter
                    enabled: !pane.busy
                    focusPolicy: Qt.NoFocus
                    onClicked: { list.currentIndex = detail.index; if (detail.d) pane.profilesRequested({items: [{id: detail.d.id, accept: true}]}); }
                }
            }
        }
    }

    // Facts about people who are not in the contacts yet wait quietly until they are.
    component FactsNote: Item {
        id: note
        required property int index
        required property string key
        readonly property int count: pane.rowData[key] ? pane.rowData[key].count : 0
        width: ListView.view ? ListView.view.width : 0
        height: noteText.implicitHeight + 2 * GooseMetrics.controlPadding + (index > 0 ? GooseMetrics.windowPadding : 0)
        Text {
            id: noteText
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom; leftMargin: GooseMetrics.itemGap; bottomMargin: GooseMetrics.controlPadding }
            text: note.count + (note.count === 1 ? " fact" : " facts") + " about people not in your contacts yet"
            color: Style.quiet
            font.family: Style.font
            font.pixelSize: GooseMetrics.fontSmall
            wrapMode: Text.WordWrap
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: GooseMetrics.windowPadding
        spacing: GooseMetrics.sectionGap
        RowLayout {
            Layout.fillWidth: true
            spacing: GooseMetrics.sectionGap
            Text {
                Layout.fillWidth: true
                text: pane.summary()
                color: Style.muted
                font.family: Style.mono
                font.pixelSize: GooseMetrics.px(12)
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
            Text {
                visible: pane.loading && pane.loaded
                text: "Refreshing…"
                color: Style.quiet
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontCaption
            }
            ContactButton {
                objectName: "showSkipped"
                visible: pane.skippedCount > 0
                text: "Show " + pane.skippedCount + " skipped"
                onClicked: pane.unskipRequested()
            }
            ContactButton {
                objectName: "refreshReview"
                iconName: "refresh-cw"
                implicitWidth: GooseMetrics.controlSize
                enabled: !pane.loading && !pane.busy
                Accessible.name: "Check again"
                onClicked: pane.refreshRequested()
            }
        }
        Rectangle {
            id: notice
            objectName: "resultNotice"
            visible: pane.resultLine.length > 0 || pane.error.length > 0
            Layout.fillWidth: true
            implicitHeight: noticeColumn.implicitHeight + 2 * GooseMetrics.controlPadding
            radius: GooseMetrics.controlRadius
            color: pane.error.length ? "#231A17" : "#121517"
            border.width: GooseMetrics.border
            border.color: Qt.rgba(0.933, 0.918, 0.894, 0.13)
            ColumnLayout {
                id: noticeColumn
                anchors { fill: parent; margins: GooseMetrics.controlPadding }
                spacing: GooseMetrics.itemGap
                RowLayout {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.sectionGap
                    Rectangle { width: 6; height: 6; radius: 3; color: pane.error.length ? Style.red : Style.green }
                    Text {
                        Layout.fillWidth: true
                        text: pane.error.length ? pane.error : pane.resultLine
                        color: pane.error.length ? Style.red : Style.text
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontBody
                        wrapMode: Text.WordWrap
                    }
                    ContactButton {
                        visible: pane.error.length > 0
                        text: "Retry"
                        implicitHeight: GooseMetrics.compactRow
                        onClicked: pane.refreshRequested()
                    }
                    ContactButton {
                        visible: pane.error.length === 0
                        iconName: "x"
                        implicitHeight: GooseMetrics.compactRow
                        implicitWidth: GooseMetrics.compactRow
                        Accessible.name: "Dismiss"
                        onClicked: pane.dismissRequested()
                    }
                }
                Repeater {
                    model: pane.issues.slice(0, 6)
                    delegate: Text {
                        required property var modelData
                        Layout.fillWidth: true
                        Layout.leftMargin: GooseMetrics.windowPadding
                        text: modelData.name + ": " + modelData.text
                        color: modelData.failed ? Style.red : Style.muted
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontSmall
                        wrapMode: Text.WordWrap
                    }
                }
                Text {
                    visible: pane.issues.length > 6
                    Layout.leftMargin: GooseMetrics.windowPadding
                    text: "and " + (pane.issues.length - 6) + " more"
                    color: Style.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontSmall
                }
            }
        }
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            ListView {
                id: list
                objectName: "cleanupList"
                anchors.fill: parent
                clip: true
                model: rows
                reuseItems: false
                boundsBehavior: Flickable.StopAtBounds
                cacheBuffer: GooseMetrics.px(600)
                Keys.onUpPressed: event => { pane.move(-1); event.accepted = true; }
                Keys.onDownPressed: event => { pane.move(1); event.accepted = true; }
                Keys.onTabPressed: event => { pane.move(1); event.accepted = true; }
                Keys.onBacktabPressed: event => { pane.move(-1); event.accepted = true; }
                Keys.onPressed: event => {
                    if (pane.typing) return;   // typing a name: letters, Delete and Enter belong to the field
                    if (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)) return;
                    if (event.key === Qt.Key_PageDown) pane.move(8);
                    else if (event.key === Qt.Key_PageUp) pane.move(-8);
                    else if (event.key === Qt.Key_Home) pane.move(-list.count);
                    else if (event.key === Qt.Key_End) pane.move(list.count);
                    else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) pane.runPrimary();
                    else if (event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) pane.runReject();
                    else if (event.key === Qt.Key_S) pane.runSkip();
                    else if (event.key === Qt.Key_A) pane.runToggleNames();
                    else return;
                    event.accepted = true;
                }
                ScrollBar.vertical: ScrollBar {
                    id: bar
                    policy: ScrollBar.AsNeeded
                    implicitWidth: GooseMetrics.px(8)
                    contentItem: Rectangle {
                        implicitWidth: GooseMetrics.px(6)
                        radius: width / 2
                        color: Style.lineStrong
                        opacity: bar.active || bar.hovered ? 1 : 0.4
                    }
                    background: Item {}
                }
                delegate: DelegateChooser {
                    role: "type"
                    DelegateChoice { roleValue: "header"; SectionHeader {} }
                    DelegateChoice { roleValue: "group"; GroupCard {} }
                    DelegateChoice { roleValue: "new"; NewRow {} }
                    DelegateChoice { roleValue: "enrich"; EnrichCard {} }
                    DelegateChoice { roleValue: "unsaved"; UnsavedRow {} }
                    DelegateChoice { roleValue: "similar"; SimilarCard {} }
                    DelegateChoice { roleValue: "unwanted"; UnwantedRow {} }
                    DelegateChoice { roleValue: "profilecontact"; ProfileContactRow {} }
                    DelegateChoice { roleValue: "profileitem"; ProfileItemRow {} }
                    DelegateChoice { roleValue: "factcontact"; FactContactRow {} }
                    DelegateChoice { roleValue: "fact"; FactRow {} }
                    DelegateChoice { roleValue: "note"; FactsNote {} }
                }
            }
            Text {
                anchors.centerIn: parent
                visible: pane.loaded && !pane.loading && rows.count === 0
                text: pane.skippedCount > 0 ? "Everything left is skipped for now."
                                            : "Nothing to review. Duplicates, new contacts and details from your phone, chats and mail show up here."
                color: Style.muted
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontBody
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                width: parent.width - 2 * GooseMetrics.windowPadding
            }
        }
        Text {
            Layout.fillWidth: true
            text: pane.hintText()
            color: Style.quiet
            font.family: Style.font
            font.pixelSize: GooseMetrics.fontCaption
            elide: Text.ElideRight
        }
    }
}
