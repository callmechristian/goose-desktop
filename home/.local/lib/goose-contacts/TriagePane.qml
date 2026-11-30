pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes
import "GooseStyle.js" as Style
import "Tier.js" as Tier
import "ContactText.js" as Words

// Triage: one contact at a time (CONTACTS-HUB.md 9.3). The hero is a tier ring in the suggested tier's colour
// (Rings); the Why and Also-on-file panels are the Signal look. Keys: 1-7 set the tier and go on, Enter
// accepts, S skips, D archives as "don't know", B toggles business, E edits the name, Backspace/U undoes.
// Decisions go to the store, which writes them to the backend in small batches (one snapshot each).
Item {
    id: pane
    property var store: null
    property bool active: false
    readonly property var tiers: store ? store.tiers : Tier.DEFAULT_TIERS
    property var queue: []
    property int pos: 0
    property bool finished: false
    property bool loading: false
    property bool editing: false
    property var stack: []           // the undo stack: what was decided, newest last
    property var snapshots: ({})     // uid -> the full card, kept to take a name or note change back
    property var tally: ({tiers: ({}), business: 0, archived: 0, skipped: 0})
    property string pickTier: ""
    property string pickKind: ""     // "" (as suggested), person or business
    property string nameOverride: ""
    property string nameDraft: ""
    property string hint: ""
    property real nowMs: Date.now()
    signal closeRequested()
    signal archiveRequested()

    readonly property var current: pos < queue.length ? queue[pos] : null
    readonly property var sug: current ? current.suggestion : null
    readonly property var contact: current ? current.contact : null
    readonly property bool suggestsArchive: !!(sug && sug.archive)
    readonly property bool overridden: pickKind !== "" || pickTier !== ""
    readonly property bool archiveMode: suggestsArchive && !overridden
    readonly property string effectiveKind: pickKind !== "" ? pickKind : (sug && sug.kind === "business" ? "business" : "person")
    readonly property string effectiveTier: effectiveKind === "business" ? ""
        : pickTier !== "" ? pickTier : (sug && sug.tier && !suggestsArchive ? sug.tier : "")
    readonly property bool tierSuggested: pickTier === "" && effectiveTier !== "" && !!sug && sug.tier === effectiveTier
    readonly property var nameFix: sug ? sug.name_fix : null
    readonly property string heading: nameOverride.length ? nameOverride : nameFix ? nameFix.fn : (contact ? contact.fn : "")
    readonly property color tierColor: Tier.color(tiers, effectiveTier)
    // The tier being described under the rings: the hovered ring, else the keyboard-focused one, else the
    // picked or suggested one.
    property string hoverSlug: ""
    property string focusSlug: ""
    readonly property string shownSlug: hoverSlug.length ? hoverSlug : focusSlug.length ? focusSlug : effectiveTier
    function plain(text) { return String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;"); }
    readonly property int total: queue.length
    readonly property bool canAccept: current !== null && (archiveMode || effectiveKind === "business" || effectiveTier !== "")
    readonly property string archiveLabel: sug && sug.archive ? "Archive as " + sug.archive : "Archive"
    readonly property real heroSize: Math.max(GooseMetrics.px(110), Math.min(GooseMetrics.px(178), height - GooseMetrics.px(560)))

    function resetPicks() {
        pickTier = "";
        pickKind = "";
        nameOverride = "";
        nameDraft = "";
        editing = false;
        hint = "";
    }
    function open() {
        loading = true;
        finished = false;
        stack = [];
        snapshots = ({});
        tally = ({tiers: ({}), business: 0, archived: 0, skipped: 0});
        queue = [];
        pos = 0;
        resetPicks();
        if (!store) return;
        store.flushTriage();
        if (!store.triageBusy) store.refreshTriage();
        loadTimer.restart();
    }
    function begin() {
        if (!loading) return;
        loadTimer.stop();
        loading = false;
        queue = store.triageItems.slice();
        pos = 0;
        finished = queue.length === 0;
        resetPicks();
        prefetch();
    }
    // The full card of the contact on screen and the next one, when a decision changes the name or note,
    // so Undo can write the old text back.
    function prefetch() {
        for (let at = pos; at < Math.min(queue.length, pos + 2); at++) {
            const item = queue[at];
            const wanted = item.suggestion.name_fix || item.suggestion.note_add;
            if (!wanted || snapshots[item.uid] !== undefined) continue;
            const next = Object.assign({}, snapshots);
            next[item.uid] = null;
            snapshots = next;
            store.ask("get", {uid: item.uid}, reply => {
                const fill = Object.assign({}, pane.snapshots);
                fill[item.uid] = reply.ok ? reply.contact : null;
                pane.snapshots = fill;
            });
        }
    }
    function nameParts(text) {
        const fix = nameFix;
        if (fix && text === fix.fn) return {fn: fix.fn, given: fix.given || "", family: fix.family || ""};
        return {fn: text, given: "", family: ""};
    }
    function buildAccept() {
        if (!current || !canAccept) return null;
        const item = {uid: current.uid};
        if (archiveMode) {
            item.archive = sug.archive;
            return item;
        }
        item.kind = effectiveKind;
        if (effectiveKind === "person") item.tier = effectiveTier;
        if (nameOverride.length) item.name = nameParts(nameOverride);
        else if (nameFix) item.name = nameParts(nameFix.fn);
        if (sug.note_add) item.note_add = sug.note_add;
        return item;
    }
    function remember(item, label) {
        const entry = {uid: item.uid, pos: pos, item: item, label: label,
                       picks: {tier: pickTier, kind: pickKind, name: nameOverride},
                       before: {tier: contact.tier || "", kind: contact.kind || "person"}};
        stack = stack.concat([entry]);
        const next = {tiers: Object.assign({}, tally.tiers), business: tally.business, archived: tally.archived, skipped: tally.skipped};
        if (label === "skip") next.skipped++;
        else if (item.archive) next.archived++;
        else if (item.kind === "business") next.business++;
        else next.tiers[item.tier] = (next.tiers[item.tier] || 0) + 1;
        tally = next;
    }
    function commit(item, label) {
        remember(item, label);
        store.stageTriage(item);
        pos++;
        resetPicks();
        if (pos >= queue.length) {
            finished = true;
            store.flushTriage();
        } else {
            prefetch();
        }
    }
    function say(text) {
        hint = text;
        hintTimer.restart();
    }
    function accept() {
        const item = buildAccept();
        if (!item) {
            if (current) say("Pick a tier first: keys 1 to " + tiers.length);
            return false;
        }
        commit(item, archiveMode ? "archive" : "accept");
        return true;
    }
    function chooseTier(slug) {
        if (!current) return false;
        pickKind = "person";
        pickTier = slug;
        return accept();
    }
    function skip() {
        if (!current) return false;
        commit({uid: current.uid, skip: true}, "skip");
        return true;
    }
    function dontKnow() {
        if (!current) return false;
        commit({uid: current.uid, archive: "dont-know"}, "archive");
        return true;
    }
    function toggleBusiness() {
        if (!current) return false;
        pickKind = effectiveKind === "business" ? "person" : "business";
        if (pickKind === "business") pickTier = "";
        return true;
    }
    function startEdit() {
        if (!current || editing) return false;
        nameDraft = heading;
        editing = true;
        Qt.callLater(() => { nameField.forceActiveFocus(); nameField.selectAll(); });
        return true;
    }
    function commitEdit() {
        const text = nameDraft.trim();
        const base = nameFix ? nameFix.fn : (contact ? contact.fn : "");
        nameOverride = text.length && text !== base ? text : "";
        editing = false;
        pane.forceActiveFocus();
    }
    function cancelEdit() {
        editing = false;
        pane.forceActiveFocus();
    }
    function fail(reply) {
        if (reply.ok) return;
        store.message = (reply.error && reply.error.message) || "Undo failed";
        store.messageFailed = true;
    }
    // Takes the last decision back: still buffered, it just leaves the buffer; already written, the
    // opposite calls go out (restore, set-kind, set-tier, update).
    function undo() {
        if (!stack.length || !store) return false;
        const entry = stack[stack.length - 1];
        stack = stack.slice(0, -1);
        const next = {tiers: Object.assign({}, tally.tiers), business: tally.business, archived: tally.archived, skipped: tally.skipped};
        if (entry.label === "skip") next.skipped--;
        else if (entry.item.archive) next.archived--;
        else if (entry.item.kind === "business") next.business--;
        else next.tiers[entry.item.tier] = Math.max(0, (next.tiers[entry.item.tier] || 1) - 1);
        tally = next;
        if (!store.unstageTriage(entry.uid)) revert(entry);
        finished = false;
        pos = entry.pos;
        resetPicks();
        pickTier = entry.picks.tier;
        pickKind = entry.picks.kind;
        nameOverride = entry.picks.name;
        prefetch();
        return true;
    }
    function revert(entry) {
        const item = entry.item;
        const uid = entry.uid;
        if (item.skip) return;  // the suggestion stays marked as skipped; the card was never touched
        if (item.archive) {
            store.ask("restore", {uid: uid}, reply => { pane.fail(reply); store.refresh(); store.refreshArchive(); });
            return;
        }
        if (item.kind === "business") store.ask("set-kind", {uid: uid, kind: "person"}, pane.fail);
        if (item.tier !== undefined) store.ask("set-tier", {uid: uid, tier: entry.before.tier || null}, pane.fail);
        const card = snapshots[uid];
        if (card && (item.name || item.note_add)) {
            const fields = {};
            if (item.name) { fields.fn = card.fn; fields.n = card.n; }
            if (item.note_add) fields.note = card.note;
            store.ask("update", {uid: uid, fields: fields}, pane.fail);
        }
        store.refresh();
    }
    function perform(action) {
        if (action === "undo") return undo();
        if (finished || loading) return false;
        if (action === "accept") return accept();
        if (action === "skip") return skip();
        if (action === "dontknow") return dontKnow();
        if (action === "business") return toggleBusiness();
        if (action === "person") { pickKind = "person"; return true; }
        if (action === "edit") return startEdit();
        if (action.indexOf("tier") === 0) {
            const at = parseInt(action.slice(4)) - 1;
            return at >= 0 && at < tiers.length ? chooseTier(tiers[at].slug) : false;
        }
        return false;
    }
    function chipsFor(item) {
        const chips = [];
        // A name like "Mama" or "Tata" hints at family; the tier is still the user's to pick (nothing is applied).
        if (item && item.kinship) chips.push({icon: "users", text: "Saved as “" + item.kinship + "” · family?"});
        const rows = (item ? item.activity : []) || [];
        for (const row of rows.slice(0, 4)) {
            const days = Tier.daysSince(row.last_at, pane.nowMs);
            chips.push({icon: Tier.channelIcon(row.channel), text: Words.channelName(row.channel) + " " + (row.count_total || 0)
                        + (days >= 0 ? " · " + Tier.short(days) : "")});
        }
        return chips;
    }
    function fileLines(item) {
        const lines = [];
        if (!item) return lines;
        const who = item.contact;
        const role = [who.title, who.org].filter(part => part && part.length).join(" · ");
        if (role.length) lines.push({icon: "user-round", text: role});
        if ((who.phones || []).length) lines.push({icon: "phone", text: who.phones.slice(0, 3).join(" · ")});
        if ((who.emails || []).length) lines.push({icon: "mail", text: who.emails.slice(0, 2).join(" · ")});
        if ((who.sources || []).length) lines.push({icon: "link", text: "From " + who.sources.map(name => Words.channelName(name) !== name ? Words.channelName(name) : name.charAt(0).toUpperCase() + name.slice(1)).join(", ")});
        const parts = Words.splitNote(who.note || "");
        const body = parts.body.trim();
        if (body.length) lines.push({icon: "file-text", text: body.split("\n")[0]});
        for (const fact of parts.facts.slice(0, 3)) lines.push({icon: "sparkles", text: fact.text});
        return lines;
    }

    Connections {
        target: pane.store
        function onTriageRefreshed() { if (pane.loading) pane.begin(); }
        function onTriageSettled() { if (pane.loading && pane.active) pane.store.refreshTriage(); }
    }
    Timer { id: loadTimer; interval: 4000; onTriggered: if (pane.loading) pane.begin() }
    Timer { id: hintTimer; interval: 2600; onTriggered: pane.hint = "" }
    Timer { interval: 60000; running: pane.active; repeat: true; onTriggered: pane.nowMs = Date.now() }

    component Chip: Rectangle {
        id: chip
        property string icon: ""
        property string text: ""
        property bool quiet: false
        implicitHeight: GooseMetrics.px(26)
        implicitWidth: chipRow.implicitWidth + 2 * GooseMetrics.px(10)
        radius: GooseMetrics.px(6)
        color: quiet ? "#1F2326" : Qt.rgba(0.851, 0.545, 0.373, 0.14)
        border.width: GooseMetrics.border
        border.color: quiet ? Qt.rgba(0.933, 0.918, 0.894, 0.075) : Qt.rgba(0.851, 0.545, 0.373, 0.5)
        Row {
            id: chipRow
            anchors.centerIn: parent
            spacing: GooseMetrics.px(6)
            GooseIcon {
                visible: chip.icon.length > 0
                anchors.verticalCenter: parent.verticalCenter
                name: chip.icon
                size: GooseMetrics.px(13)
                stroke: 2
                color: chip.quiet ? Style.muted : Style.focus
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: chip.text
                color: chip.quiet ? Style.muted : Style.focus
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(12.5)
                font.weight: Font.DemiBold
            }
        }
    }
    component ActionButton: AbstractButton {
        id: action
        property bool primary: false
        property string keyLabel: ""
        property real weight: 1
        property bool compact: false
        Layout.fillWidth: true
        Layout.preferredWidth: implicitWidth * (compact ? 1 : weight)
        Layout.minimumWidth: GooseMetrics.px(60)
        implicitHeight: GooseMetrics.px(46)
        implicitWidth: actionRow.implicitWidth + 2 * GooseMetrics.px(compact ? 8 : 14)
        hoverEnabled: true
        opacity: enabled ? 1 : 0.45
        background: Rectangle {
            radius: GooseMetrics.cardRadius
            color: action.primary ? (action.down ? "#C57A50" : action.hovered ? "#E49B70" : Style.accent)
                                  : action.down ? "#2C3135" : action.hovered ? "#262A2E" : "#1F2326"
            border.width: GooseMetrics.border
            border.color: action.visualFocus ? Style.text : action.primary ? "transparent" : Qt.rgba(0.933, 0.918, 0.894, 0.13)
        }
        contentItem: Item {
            Row {
                id: actionRow
                anchors.centerIn: parent
                spacing: GooseMetrics.px(7)
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: action.text
                    color: action.primary ? "#1A0F08" : Style.muted
                    font.family: Style.font
                    font.pixelSize: action.compact ? GooseMetrics.px(13.5) : action.primary ? GooseMetrics.px(15) : GooseMetrics.fontBody
                    font.weight: Font.Bold
                }
                KeyCap {
                    visible: action.keyLabel.length > 0
                    anchors.verticalCenter: parent.verticalCenter
                    label: action.keyLabel
                    onAccent: action.primary
                }
            }
        }
    }

    // ---- The end screen
    ColumnLayout {
        id: endScreen
        objectName: "triageEnd"
        visible: pane.finished && !pane.loading
        anchors { fill: parent; leftMargin: GooseMetrics.px(24); rightMargin: GooseMetrics.px(24); bottomMargin: GooseMetrics.px(16) }
        spacing: 0
        Item { Layout.fillHeight: true; Layout.preferredHeight: 1 }
        TierRing {
            Layout.alignment: Qt.AlignHCenter
            size: GooseMetrics.px(120)
            thickness: GooseMetrics.px(9)
            segments: pane.tiers.length
            level: pane.tiers.length
            color: Style.green
            GooseIcon {
                anchors.centerIn: parent
                name: "check"
                size: GooseMetrics.px(44)
                stroke: 2.2
                color: Style.green
            }
        }
        Text {
            Layout.alignment: Qt.AlignHCenter
            Layout.topMargin: GooseMetrics.px(18)
            text: pane.total === 0 ? "Nothing to sort" : "All sorted"
            color: Style.text
            font.family: Style.font
            font.pixelSize: GooseMetrics.px(28)
            font.weight: Font.Bold
            font.letterSpacing: -0.6
        }
        Text {
            Layout.alignment: Qt.AlignHCenter
            Layout.topMargin: GooseMetrics.px(6)
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            text: pane.total === 0
                ? (pane.store && pane.store.triageUnclassified > 0
                   ? pane.store.triageUnclassified + " contacts have no suggestion yet. They are classified after the next enrichment."
                   : "Every contact has a tier or a kind.")
                : pane.total + (pane.total === 1 ? " contact" : " contacts") + " went through."
            color: Style.muted
            font.family: Style.font
            font.pixelSize: GooseMetrics.fontBody
        }
        Panel {
            visible: pane.total > 0
            Layout.fillWidth: true
            Layout.topMargin: GooseMetrics.px(22)
            implicitHeight: summaryColumn.implicitHeight + 2 * GooseMetrics.px(12)
            ColumnLayout {
                id: summaryColumn
                anchors { fill: parent; margins: GooseMetrics.px(12) }
                spacing: GooseMetrics.px(8)
                MonoLabel { text: "This round" }
                Repeater {
                    model: pane.tiers
                    delegate: RowLayout {
                        id: tallyRow
                        required property var modelData
                        required property int index
                        readonly property int count: pane.tally.tiers[modelData.slug] || 0
                        visible: count > 0
                        Layout.fillWidth: true
                        spacing: GooseMetrics.px(10)
                        TierRing {
                            size: GooseMetrics.px(24)
                            thickness: GooseMetrics.px(3)
                            segments: pane.tiers.length
                            level: Tier.level(pane.tiers, tallyRow.modelData.slug)
                            color: Tier.colorAt(pane.tiers, tallyRow.index)
                        }
                        Text { Layout.fillWidth: true; text: tallyRow.modelData.name; color: Style.text; font.family: Style.font; font.pixelSize: GooseMetrics.fontBody }
                        Text { text: tallyRow.count; color: Style.muted; font.family: Style.mono; font.pixelSize: GooseMetrics.fontSmall; font.weight: Font.DemiBold }
                    }
                }
                Repeater {
                    model: [{label: "Businesses", count: pane.tally.business, icon: "building"},
                            {label: "Archived", count: pane.tally.archived, icon: "archive"},
                            {label: "Skipped", count: pane.tally.skipped, icon: "skip-forward"}]
                    delegate: RowLayout {
                        id: extraRow
                        required property var modelData
                        visible: modelData.count > 0
                        Layout.fillWidth: true
                        spacing: GooseMetrics.px(10)
                        Item {
                            Layout.preferredWidth: GooseMetrics.px(24)
                            Layout.preferredHeight: GooseMetrics.px(24)
                            BuildingIcon { visible: extraRow.modelData.icon === "building"; anchors.centerIn: parent; size: GooseMetrics.px(16); color: Tier.BUSINESS }
                            GooseIcon { visible: extraRow.modelData.icon !== "building"; anchors.centerIn: parent; name: extraRow.modelData.icon; size: GooseMetrics.px(16); stroke: 1.75; color: Style.muted }
                        }
                        Text { Layout.fillWidth: true; text: extraRow.modelData.label; color: Style.text; font.family: Style.font; font.pixelSize: GooseMetrics.fontBody }
                        Text { text: extraRow.modelData.count; color: Style.muted; font.family: Style.mono; font.pixelSize: GooseMetrics.fontSmall; font.weight: Font.DemiBold }
                    }
                }
            }
        }
        Text {
            Layout.alignment: Qt.AlignHCenter
            Layout.topMargin: GooseMetrics.px(12)
            visible: pane.store && pane.store.triageBusy
            text: "Saving…"
            color: Style.subtle
            font.family: Style.font
            font.pixelSize: GooseMetrics.fontCaption
        }
        Item { Layout.fillHeight: true; Layout.preferredHeight: 1 }
        RowLayout {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(8)
            ActionButton {
                primary: true
                weight: 1.5
                text: "Back to contacts"
                keyLabel: "Esc"
                onClicked: pane.closeRequested()
            }
            ActionButton {
                visible: pane.stack.length > 0
                text: "Undo last"
                keyLabel: "U"
                onClicked: pane.undo()
            }
        }
    }

    // ---- The triage screen
    ColumnLayout {
        id: screen
        objectName: "triageScreen"
        visible: !pane.finished && !pane.loading && pane.current !== null
        anchors.fill: parent
        spacing: 0
        ColumnLayout {
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(16)
            Layout.rightMargin: GooseMetrics.px(16)
            spacing: GooseMetrics.px(7)
            RowLayout {
                Layout.fillWidth: true
                Text {
                    text: "Tidying up"
                    color: Style.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontCaption
                    font.weight: Font.DemiBold
                }
                Item { Layout.fillWidth: true }
                AbstractButton {
                    id: undoLink
                    objectName: "undoLink"
                    visible: pane.stack.length > 0
                    hoverEnabled: true
                    implicitHeight: GooseMetrics.px(20)
                    implicitWidth: undoRow.implicitWidth + GooseMetrics.px(8)
                    Layout.rightMargin: GooseMetrics.px(10)
                    onClicked: pane.undo()
                    contentItem: Row {
                        id: undoRow
                        spacing: GooseMetrics.px(4)
                        GooseIcon { anchors.verticalCenter: parent.verticalCenter; name: "undo-2"; size: GooseMetrics.px(13); stroke: 2; color: undoLink.hovered ? Style.text : Style.muted }
                        Text { anchors.verticalCenter: parent.verticalCenter; text: "Undo"; color: undoLink.hovered ? Style.text : Style.muted; font.family: Style.font; font.pixelSize: GooseMetrics.fontCaption; font.weight: Font.DemiBold }
                    }
                }
                Text {
                    objectName: "triageProgress"
                    text: (pane.pos + 1) + " of " + pane.total
                    color: Style.text
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontCaption
                    font.weight: Font.Bold
                }
            }
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(5)
                radius: GooseMetrics.px(3)
                color: "#1F2326"
                Rectangle {
                    width: pane.total > 0 ? parent.width * pane.pos / pane.total : 0
                    height: parent.height
                    radius: parent.radius
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop { position: 0; color: "#F2803A" }
                        GradientStop { position: 1; color: "#EBA14F" }
                    }
                    Behavior on width { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
                }
            }
        }
        ScrollView {
            id: body
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: availableWidth
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            ColumnLayout {
                width: body.availableWidth
                spacing: 0
                Item {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: GooseMetrics.px(24)
                    implicitWidth: pane.heroSize
                    implicitHeight: pane.heroSize
                    Shape {
                        anchors.centerIn: parent
                        width: pane.heroSize + GooseMetrics.px(92)
                        height: width
                        ShapePath {
                            strokeColor: "transparent"
                            fillGradient: RadialGradient {
                                centerX: pane.heroSize / 2 + GooseMetrics.px(46); centerY: centerX
                                centerRadius: (pane.heroSize / 2 + GooseMetrics.px(46)) * 1.41
                                focalX: centerX; focalY: centerY
                                GradientStop { position: 0; color: Qt.rgba(pane.tierColor.r, pane.tierColor.g, pane.tierColor.b, pane.archiveMode ? 0 : 0.22) }
                                GradientStop { position: 0.68; color: Qt.rgba(pane.tierColor.r, pane.tierColor.g, pane.tierColor.b, 0) }
                            }
                            PathSvg { path: "M 0 0 L " + (pane.heroSize + GooseMetrics.px(92)) + " 0 L " + (pane.heroSize + GooseMetrics.px(92)) + " " + (pane.heroSize + GooseMetrics.px(92)) + " L 0 " + (pane.heroSize + GooseMetrics.px(92)) + " Z" }
                        }
                    }
                    ContactMark {
                        objectName: "triageHero"
                        anchors.centerIn: parent
                        size: pane.heroSize
                        name: pane.heading
                        photo: pane.contact ? pane.contact.photo || "" : ""
                        kind: pane.effectiveKind
                        tier: pane.effectiveTier
                        tiers: pane.tiers
                        forceDashed: pane.archiveMode
                        fontScale: 0.3
                    }
                }
                Item {
                    Layout.fillWidth: true
                    Layout.topMargin: GooseMetrics.px(14)
                    Layout.leftMargin: GooseMetrics.px(16)
                    Layout.rightMargin: GooseMetrics.px(16)
                    implicitHeight: GooseMetrics.px(40)
                    Text {
                        objectName: "triageName"
                        visible: !pane.editing
                        anchors.fill: parent
                        text: pane.heading
                        color: Style.text
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(31)
                        font.weight: Font.Bold
                        font.letterSpacing: -0.7
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }
                    TextField {
                        id: nameField
                        objectName: "nameField"
                        visible: pane.editing
                        anchors.fill: parent
                        text: pane.nameDraft
                        onTextEdited: pane.nameDraft = text
                        onAccepted: pane.commitEdit()
                        Keys.onEscapePressed: pane.cancelEdit()
                        color: Style.text
                        horizontalAlignment: Text.AlignHCenter
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(24)
                        font.weight: Font.Bold
                        background: Rectangle {
                            radius: GooseMetrics.controlRadius
                            color: "#0E1012"
                            border.width: GooseMetrics.border
                            border.color: Style.accent
                        }
                    }
                }
                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: GooseMetrics.px(4)
                    visible: !!pane.nameFix || pane.nameOverride.length > 0
                    spacing: GooseMetrics.px(8)
                    Text {
                        text: pane.contact ? pane.contact.fn : ""
                        color: Style.subtle
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontSmall
                        font.strikeout: true
                        elide: Text.ElideRight
                        Layout.maximumWidth: GooseMetrics.px(180)
                    }
                    GooseIcon { name: "arrow-right"; size: GooseMetrics.px(13); stroke: 1.75; color: Style.subtle }
                    Text {
                        objectName: "nameDiff"
                        text: pane.nameOverride.length ? "Edited" : "Name tidied"
                        color: Style.green
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontSmall
                        font.weight: Font.DemiBold
                    }
                }
                Text {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: GooseMetrics.px(3)
                    visible: !!pane.sug && !!pane.sug.note_add && !pane.archiveMode
                    text: "Adds to the note: " + (pane.sug ? pane.sug.note_add : "")
                    color: Style.subtle
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontCaption
                }
                KindToggle {
                    id: kindToggle
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: GooseMetrics.px(14)
                    objectPrefix: ""
                    objectSuffix: "Toggle"
                    showKey: true
                    kind: pane.effectiveKind
                    onPicked: kind => { pane.pickKind = kind; if (kind === "business") pane.pickTier = ""; }
                }
                RowLayout {
                    visible: pane.archiveMode || pane.effectiveKind !== "business"
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: GooseMetrics.px(12)
                    spacing: GooseMetrics.px(8)
                    Text {
                        objectName: "tierName"
                        text: pane.archiveMode ? "Looks like " + (pane.sug.archive === "automated" ? "an automated sender" : pane.sug.archive)
                            : pane.effectiveKind === "business" ? "Business"
                            : pane.effectiveTier.length ? Tier.name(pane.tiers, pane.effectiveTier) : "Pick a tier"
                        color: pane.archiveMode ? Style.red : pane.effectiveKind === "business" ? Tier.BUSINESS
                             : pane.effectiveTier.length ? pane.tierColor : Style.muted
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(15)
                        font.weight: Font.Bold
                    }
                    Text {
                        visible: pane.tierSuggested && !pane.archiveMode
                        text: "suggested"
                        color: Style.subtle
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(12.5)
                        font.weight: Font.DemiBold
                    }
                }
                RowLayout {
                    id: tierRow
                    objectName: "tierRow"
                    visible: !pane.archiveMode && pane.effectiveKind !== "business"
                    Layout.fillWidth: true
                    Layout.topMargin: GooseMetrics.px(14)
                    Layout.leftMargin: GooseMetrics.px(16)
                    Layout.rightMargin: GooseMetrics.px(16)
                    spacing: GooseMetrics.px(2)
                    uniformCellSizes: true
                    Repeater {
                        model: pane.tiers
                        delegate: AbstractButton {
                            id: tierCell
                            required property var modelData
                            required property int index
                            readonly property bool on: pane.effectiveTier === modelData.slug
                            readonly property color tint: Tier.colorAt(pane.tiers, index)
                            objectName: "tierCell" + (index + 1)
                            Layout.fillWidth: true
                            implicitHeight: GooseMetrics.px(76)
                            hoverEnabled: true
                            onHoveredChanged: {
                                if (hovered) pane.hoverSlug = modelData.slug;
                                else if (pane.hoverSlug === modelData.slug) pane.hoverSlug = "";
                            }
                            onVisualFocusChanged: {
                                if (visualFocus) pane.focusSlug = modelData.slug;
                                else if (pane.focusSlug === modelData.slug) pane.focusSlug = "";
                            }
                            ToolTip.visible: hovered
                            ToolTip.delay: 400
                            ToolTip.text: modelData.name + (modelData.description ? ": " + modelData.description : "")
                            Accessible.name: modelData.name + ", key " + (index + 1)
                            onClicked: pane.chooseTier(modelData.slug)
                            background: Rectangle {
                                anchors { fill: parent; leftMargin: GooseMetrics.px(1); rightMargin: GooseMetrics.px(1) }
                                radius: GooseMetrics.cardRadius
                                color: tierCell.on ? Qt.rgba(tierCell.tint.r, tierCell.tint.g, tierCell.tint.b, 0.1) : tierCell.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.05) : "transparent"
                                border.width: tierCell.on ? 1.5 : tierCell.visualFocus ? 1 : 0
                                border.color: tierCell.on ? tierCell.tint : Style.text
                            }
                            contentItem: ColumnLayout {
                                spacing: GooseMetrics.px(6)
                                TierRing {
                                    Layout.alignment: Qt.AlignHCenter
                                    Layout.topMargin: GooseMetrics.px(6)
                                    size: GooseMetrics.px(40)
                                    thickness: GooseMetrics.px(5)
                                    segments: pane.tiers.length
                                    level: Tier.level(pane.tiers, tierCell.modelData.slug)
                                    color: tierCell.tint
                                }
                                KeyCap {
                                    Layout.alignment: Qt.AlignHCenter
                                    label: String(tierCell.index + 1)
                                    implicitHeight: GooseMetrics.px(18)
                                    active: tierCell.on
                                }
                            }
                        }
                    }
                }
                Text {
                    objectName: "tierDescription"
                    visible: !pane.archiveMode && pane.effectiveKind !== "business"
                    Layout.fillWidth: true
                    Layout.topMargin: GooseMetrics.px(8)
                    Layout.leftMargin: GooseMetrics.px(24)
                    Layout.rightMargin: GooseMetrics.px(24)
                    Layout.preferredHeight: Math.ceil(font.pixelSize * 1.3) * 2
                    textFormat: Text.StyledText
                    text: pane.shownSlug.length ? "<b>" + pane.plain(Tier.name(pane.tiers, pane.shownSlug)) + "</b> " + pane.plain(Tier.describe(pane.tiers, pane.shownSlug)) : ""
                    color: Style.muted
                    horizontalAlignment: Text.AlignHCenter
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontSmall
                    wrapMode: Text.WordWrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }
                Text {
                    objectName: "tierPrinciple"
                    Layout.fillWidth: true
                    Layout.leftMargin: GooseMetrics.px(24)
                    Layout.rightMargin: GooseMetrics.px(24)
                    horizontalAlignment: Text.AlignHCenter
                    visible: !pane.archiveMode && pane.effectiveKind !== "business"
                    text: Tier.PRINCIPLE
                    color: Style.subtle
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontCaption
                    font.italic: true
                    wrapMode: Text.WordWrap
                }
                Text {
                    objectName: "businessNote"
                    visible: !pane.archiveMode && pane.effectiveKind === "business"
                    Layout.fillWidth: true
                    Layout.topMargin: GooseMetrics.px(14)
                    Layout.leftMargin: GooseMetrics.px(24)
                    Layout.rightMargin: GooseMetrics.px(24)
                    text: "Businesses don't get a closeness tier. Press 1 to " + pane.tiers.length + " to make this a person."
                    color: Style.muted
                    horizontalAlignment: Text.AlignHCenter
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontSmall
                    wrapMode: Text.WordWrap
                }
                // Not a person: the one clear action is to archive it (the primary button says so).
                Panel {
                    visible: pane.archiveMode
                    Layout.fillWidth: true
                    Layout.topMargin: GooseMetrics.px(14)
                    Layout.leftMargin: GooseMetrics.px(12)
                    Layout.rightMargin: GooseMetrics.px(12)
                    implicitHeight: archiveNote.implicitHeight + 2 * GooseMetrics.px(12)
                    Text {
                        id: archiveNote
                        anchors { fill: parent; margins: GooseMetrics.px(12) }
                        wrapMode: Text.WordWrap
                        text: "It goes to the archive, out of your list and triage. Restore it any time. If this is a real person, press 1 to " + pane.tiers.length + " to give them a tier."
                        color: Style.muted
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontSmall
                    }
                }
                Panel {
                    id: whyPanel
                    objectName: "whyPanel"
                    Layout.fillWidth: true
                    Layout.topMargin: GooseMetrics.px(14)
                    Layout.leftMargin: GooseMetrics.px(12)
                    Layout.rightMargin: GooseMetrics.px(12)
                    implicitHeight: whyColumn.implicitHeight + 2 * GooseMetrics.px(11)
                    ColumnLayout {
                        id: whyColumn
                        anchors { fill: parent; margins: GooseMetrics.px(12); topMargin: GooseMetrics.px(10); bottomMargin: GooseMetrics.px(11) }
                        spacing: GooseMetrics.px(7)
                        RowLayout {
                            Layout.fillWidth: true
                            MonoLabel { text: pane.archiveMode ? "Why archive" : pane.effectiveKind === "business" ? "Why business" : "Why this tier"; Layout.fillWidth: true }
                            MonoLabel { text: pane.sug ? (pane.sug.source === "heuristic" ? "rule" : "AI guess") + " · " + Math.round((pane.sug.confidence || 0) * 100) + "%" : "" }
                        }
                        Text {
                            Layout.fillWidth: true
                            text: pane.sug && pane.sug.reason ? pane.sug.reason : "No reason given."
                            color: Style.text
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.px(14.5)
                            wrapMode: Text.WordWrap
                        }
                        Flow {
                            Layout.fillWidth: true
                            spacing: GooseMetrics.px(6)
                            visible: chipRepeater.count > 0
                            Repeater {
                                id: chipRepeater
                                model: pane.chipsFor(pane.current)
                                delegate: Chip {
                                    required property var modelData
                                    icon: modelData.icon
                                    text: modelData.text
                                }
                            }
                        }
                    }
                }
                Panel {
                    id: filePanel
                    objectName: "filePanel"
                    readonly property var lines: pane.fileLines(pane.current)
                    visible: lines.length > 0
                    Layout.fillWidth: true
                    Layout.topMargin: GooseMetrics.px(10)
                    Layout.leftMargin: GooseMetrics.px(12)
                    Layout.rightMargin: GooseMetrics.px(12)
                    Layout.bottomMargin: GooseMetrics.px(10)
                    implicitHeight: fileColumn.implicitHeight + 2 * GooseMetrics.px(10)
                    ColumnLayout {
                        id: fileColumn
                        anchors { fill: parent; margins: GooseMetrics.px(12); topMargin: GooseMetrics.px(10); bottomMargin: GooseMetrics.px(10) }
                        spacing: GooseMetrics.px(6)
                        MonoLabel { text: "Also on file" }
                        Repeater {
                            model: filePanel.lines
                            delegate: RowLayout {
                                id: fileLine
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: GooseMetrics.px(9)
                                GooseIcon { name: fileLine.modelData.icon; size: GooseMetrics.px(14); stroke: 2; color: Style.muted }
                                Text {
                                    Layout.fillWidth: true
                                    text: fileLine.modelData.text
                                    color: Style.muted
                                    font.family: Style.font
                                    font.pixelSize: GooseMetrics.fontSmall
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }
                }
            }
        }
        Text {
            Layout.alignment: Qt.AlignHCenter
            visible: pane.hint.length > 0
            text: pane.hint
            color: Style.focus
            font.family: Style.font
            font.pixelSize: GooseMetrics.fontCaption
            font.weight: Font.DemiBold
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(12)
            Layout.rightMargin: GooseMetrics.px(12)
            Layout.topMargin: GooseMetrics.px(6)
            Layout.bottomMargin: GooseMetrics.px(12)
            spacing: GooseMetrics.px(8)
            ActionButton {
                objectName: "acceptButton"
                primary: true
                weight: 1.5
                enabled: pane.canAccept
                text: pane.archiveMode ? pane.archiveLabel : "Accept"
                keyLabel: pane.archiveMode ? "" : "Enter"
                compact: pane.archiveMode
                onClicked: pane.accept()
            }
            ActionButton {
                objectName: "skipButton"
                text: "Skip"
                keyLabel: "S"
                compact: pane.archiveMode
                onClicked: pane.skip()
            }
            ActionButton {
                objectName: "dontKnowButton"
                text: "Don't know"
                keyLabel: "D"
                compact: pane.archiveMode
                onClicked: pane.dontKnow()
            }
        }
    }
    Text {
        anchors.centerIn: parent
        visible: pane.loading
        text: "Loading suggestions…"
        color: Style.muted
        font.family: Style.font
        font.pixelSize: GooseMetrics.fontBody
    }

    // ---- Keys
    Shortcut { sequence: "Return"; enabled: pane.active && !pane.editing && !pane.finished; onActivated: pane.perform("accept") }
    Shortcut { sequence: "Enter"; enabled: pane.active && !pane.editing && !pane.finished; onActivated: pane.perform("accept") }
    Shortcut { sequence: "S"; enabled: pane.active && !pane.editing && !pane.finished; onActivated: pane.perform("skip") }
    Shortcut { sequence: "D"; enabled: pane.active && !pane.editing && !pane.finished; onActivated: pane.perform("dontknow") }
    Shortcut { sequence: "B"; enabled: pane.active && !pane.editing && !pane.finished; onActivated: pane.perform("business") }
    Shortcut { sequence: "E"; enabled: pane.active && !pane.editing && !pane.finished; onActivated: pane.perform("edit") }
    Shortcut { sequence: "U"; enabled: pane.active && !pane.editing; onActivated: pane.perform("undo") }
    Shortcut { sequence: "Backspace"; enabled: pane.active && !pane.editing; onActivated: pane.perform("undo") }
    Repeater {
        model: 9
        delegate: Item {
            id: digit
            required property int index
            Shortcut {
                sequence: String(digit.index + 1)
                enabled: pane.active && !pane.editing && !pane.finished && digit.index < pane.tiers.length
                onActivated: pane.perform("tier" + (digit.index + 1))
            }
        }
    }
}
