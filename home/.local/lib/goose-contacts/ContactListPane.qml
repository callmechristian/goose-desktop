pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "Tier.js" as Tier
import "ListLogic.js" as ListLogic

// Contacts screen (Rings): search + filter button, People/Businesses and sort, filter chips, the "N to review" banner,
// the tier-count strip (people only; it drives the tier filter), then rows of tier ring + big name + tier label +
// last-contact pill under letter sections with an A-Z rail, or a grid of ring cards. People by default; businesses
// only through the Businesses switch (or the strip's business tile). Sort and filters live in ListLogic.js.
// Root stays an Item: a nested Layout child ignores preferred width inside a
// RowLayout on this Qt build (verified 2026-10-01).
Item {
    id: pane
    property var allContacts: []
    property var tiers: []
    property string currentUid: ""
    property bool storeReady: false
    property var store: null                // the contacts store
    property string viewMode: "list"
    property alias filter: search.text
    readonly property bool searching: search.activeFocus
    readonly property bool listFocused: list.activeFocus || grid.activeFocus
    // The list's own state (persisted through uiEdited, minus the letter): people or businesses, the sort, the filters.
    property string kind: "person"          // person | business
    property string sortKey: "first"        // first | last | recent | tier
    property string letter: ""              // "" or A-Z or "#": filters to that first/last-name letter
    property var tierSel: []                // tier slugs and "~none"
    property var sourceSel: []
    property var hasSel: []
    property string lastSel: ""             // "" | week | month | year | never
    // Compat for the test hooks: the tier filter when exactly one tier is picked, "~business" in the businesses list.
    readonly property string bucketFilter: kind === "business" ? "~business" : tierSel.length === 1 ? tierSel[0] : ""
    property int reviewCount: 0
    property int triageCount: 0
    property int namesCount: 0
    property string reviewText: ""
    property real nowMs: Date.now()
    signal uiEdited()
    signal activated(string uid)
    signal triageRequested()
    signal sweepRequested()
    signal cleanupRequested()
    signal namesRequested()
    signal mergeRequested(var uids)

    // Multi-select for a manual merge (CONTACTS-HUB.md 9.9): Ctrl+click or Space toggles a row, Shift+click selects the range
    // from the last toggled row, Esc clears. A plain click still opens the contact.
    property var selection: ({})
    property string anchorUid: ""
    readonly property int selectionCount: Object.keys(selection).length
    onAllContactsChanged: {   // a merged-away or deleted contact leaves the selection
        const have = {};
        for (const entry of allContacts) have[entry.uid] = true;
        const kept = {};
        let changed = false;
        for (const uid of Object.keys(selection)) {
            if (have[uid]) kept[uid] = true;
            else changed = true;
        }
        if (changed) selection = kept;
    }
    function isMarked(uid): bool { return selection[uid] === true; }
    function selectedUids(): var {
        return allContacts.filter(entry => selection[entry.uid] === true).map(entry => entry.uid);
    }
    function toggleMark(uid): void {
        const next = Object.assign({}, selection);
        if (next[uid]) delete next[uid];
        else next[uid] = true;
        selection = next;
        anchorUid = uid;
    }
    function markRange(uid): void {
        const order = contacts.map(entry => entry.uid);
        const from = order.indexOf(anchorUid);
        const to = order.indexOf(uid);
        if (from < 0 || to < 0) { toggleMark(uid); return; }
        const next = Object.assign({}, selection);
        for (let at = Math.min(from, to); at <= Math.max(from, to); at++) next[order[at]] = true;
        selection = next;
    }
    function clearSelection(): void { selection = ({}); anchorUid = ""; }
    function requestMerge(): void {
        if (selectionCount >= 2) mergeRequested(selectedUids());
    }
    // mode: "open" (a plain click), "toggle" (Ctrl+click) or "range" (Shift+click).
    function rowClicked(index, uid, mode): void {
        const view = viewMode === "grid" ? grid : list;
        view.forceActiveFocus();
        view.currentIndex = index;
        if (mode === "toggle") toggleMark(uid);
        else if (mode === "range") markRange(uid);
        else pane.activated(uid);
    }
    function toggleCurrent(): void {
        const view = viewMode === "grid" ? grid : list;
        if (view.currentIndex >= 0 && view.currentIndex < contacts.length) toggleMark(contacts[view.currentIndex].uid);
    }
    // Shift+Up / Shift+Down: mark the row you leave and the row you arrive on.
    function extendMark(step): void {
        const view = viewMode === "grid" ? grid : list;
        const at = Math.max(0, view.currentIndex);
        const to = Math.max(0, Math.min(contacts.length - 1, at + step));
        if (!contacts.length) return;
        const next = Object.assign({}, selection);
        next[contacts[at].uid] = true;
        next[contacts[to].uid] = true;
        selection = next;
        anchorUid = contacts[to].uid;
        view.currentIndex = to;
    }
    function rowRect(uid): string {
        const view = viewMode === "grid" ? grid : list;
        const at = contacts.findIndex(entry => entry.uid === uid);
        if (at < 0) return "";
        view.positionViewAtIndex(at, ListView.Contain);
        const item = view.itemAtIndex(at);
        if (!item) return "";
        const row = item.rowItem || item;
        const spot = row.mapToItem(null, 0, 0);
        return Math.round(spot.x) + "," + Math.round(spot.y) + "," + Math.round(row.width) + "," + Math.round(row.height);
    }
    // "x,y,w,h" in the window of a named part of the list screen (test hook): rail_D, filterButton, sortButton, chip_tier_family,
    // businessHint, kind_person, kind_business, ft_source_google (filter menu), sort_first (sort menu) ...
    function partRect(name): string {
        function find(item) {
            if (item.objectName === name) return item;
            for (const child of item.children || []) {
                const found = find(child);
                if (found) return found;
            }
            return null;
        }
        let item = find(pane);
        if (!item && filterMenu.visible) item = find(filterMenu.contentItem);
        if (!item && sortMenu.visible) {
            for (let at = 0; at < sortMenu.count; at++)
                if (sortMenu.itemAt(at).objectName === name) item = sortMenu.itemAt(at);
        }
        if (!item || !item.visible) return "";
        const spot = item.mapToItem(null, 0, 0);
        return Math.round(spot.x) + "," + Math.round(spot.y) + "," + Math.round(item.width) + "," + Math.round(item.height);
    }
    // What the list shows, for the test hooks: the names in order, the letter of each row, the sort and the filters.
    function dump(): string {
        return JSON.stringify({kind: kind, sort: sortKey, effectiveSort: effectiveSort, letter: letter, lettered: lettered,
            tiers: tierSel, sources: sourceSel, has: hasSel, last: lastSel, shown: contacts.length, total: kindTotal,
            footer: footerText, hint: otherMatches, stripVisible: strip.visible, railVisible: rail.visible, menu: filterMenu.visible,
            chips: chips.map(chip => chip.group + ":" + chip.value),
            available: Object.keys(letterAvailable).sort().join(""),
            search: filter, names: contacts.map(entry => entry.fn), days: contacts.map(entry => entry.last_contact ? Tier.daysSince(entry.last_contact.at, nowMs) : -1),
            tierOf: contacts.map(entry => entry.tier || ""), letters: rowLetters, uids: contacts.map(entry => entry.uid),
            listFocused: listFocused, searching: searching, scroll: scrollInfo()});
    }
    // Where the active view is scrolled to (test hook): contentY, the cursor row, and the uid of the first row in view.
    function scrollInfo(): var {
        const view = viewMode === "grid" ? grid : list;
        const top = view.itemAt(view.contentX + 1, view.contentY + 1);
        const spot = top ? top.mapToItem(view, 0, 0).y : 0;
        return {contentY: Math.round(view.contentY), currentIndex: view.currentIndex, count: view.count,
                currentUid: view.currentIndex >= 0 && view.currentIndex < contacts.length ? contacts[view.currentIndex].uid : "",
                topUid: top && top.modelData ? top.modelData.uid : "", topOffset: Math.round(spot), height: Math.round(view.height)};
    }
    function scrollTo(y): void {
        const view = viewMode === "grid" ? grid : list;
        view.contentY = y;
    }
    function barRect(): string {
        if (!selectionBar.visible) return "";
        const spot = selectionBar.mapToItem(null, 0, 0);
        return Math.round(spot.x) + "," + Math.round(spot.y) + "," + Math.round(selectionBar.width) + "," + Math.round(selectionBar.height);
    }

    readonly property var counts: Tier.counts(tiers, allContacts)
    // Businesses sort by name or last contact only; the other sorts mean nothing for them.
    readonly property string effectiveSort: kind === "business" ? (sortKey === "recent" ? "recent" : "first") : sortKey
    readonly property bool lettered: ListLogic.lettered(effectiveSort)
    function searchOptions(wantedKind): var {
        return {kind: wantedKind, needle: ListLogic.fold(filter.trim()), tiers: tierSel, sources: sourceSel, has: hasSel,
                last: lastSel, tierList: tiers, nowMs: nowMs};
    }
    // Everything the filters let through for the current kind, before the letter filter.
    readonly property var pool: ListLogic.select(allContacts, searchOptions(kind))
    readonly property var letterAvailable: lettered ? ListLogic.letterCounts(pool, effectiveSort) : ({})
    readonly property var contacts: ListLogic.arrange(pool, effectiveSort, tiers, lettered ? letter : "")
    readonly property var rowLetters: ListLogic.rowLetters(contacts, effectiveSort)
    readonly property int kindTotal: {
        let total = 0;
        for (const entry of allContacts) if ((entry.kind === "business") === (kind === "business")) total++;
        return total;
    }
    // Businesses that match the search while the list shows people: the "Show" hint.
    readonly property int otherMatches: {
        if (kind !== "person" || !filter.trim().length) return 0;
        const options = searchOptions("business");
        options.tiers = [];
        return ListLogic.select(allContacts, options).length;
    }
    readonly property int activeFilterCount: (kind === "person" ? tierSel.length : 0) + sourceSel.length + hasSel.length + (lastSel.length ? 1 : 0)
    readonly property bool anyActive: activeFilterCount > 0 || (lettered && letter.length > 0)
    readonly property string footerText: contacts.length + " of " + kindTotal + (kind === "business"
        ? (kindTotal === 1 ? " business" : " businesses") : (kindTotal === 1 ? " person" : " people"))
    // The removable chips under the search, in the order of the menu.
    readonly property var chips: {
        const out = [];
        if (lettered && letter.length) out.push({group: "letter", value: letter, label: letter, dot: "transparent"});
        if (kind === "person") {
            for (const slug of tierSel)
                out.push({group: "tier", value: slug, label: slug === "~none" ? "No tier" : Tier.name(tiers, slug),
                          dot: slug === "~none" ? "transparent" : Tier.color(tiers, slug)});
        }
        for (const key of sourceSel) out.push({group: "source", value: key, label: ListLogic.labelFor(ListLogic.SOURCES, key), dot: "transparent"});
        for (const key of hasSel) out.push({group: "has", value: key, label: "Has " + ListLogic.labelFor(ListLogic.HAS, key).toLowerCase(), dot: "transparent"});
        if (lastSel.length) out.push({group: "last", value: lastSel, label: "Last contact " + ListLogic.labelFor(ListLogic.LAST, lastSel).toLowerCase(), dot: "transparent"});
        return out;
    }
    readonly property string emptyText: {
        if (filter.trim().length || anyActive) return kind === "business" ? "No businesses match." : "No people match.";
        if (kindTotal > 0) return "";
        if (allContacts.length === 0) return "No contacts yet. Press Ctrl+N for a new contact.";
        return kind === "business" ? "No businesses yet." : "No people yet. Switch to Businesses to see yours.";
    }
    readonly property string sortLabel: {
        for (const sort of ListLogic.SORTS) if (sort.key === effectiveSort) return kind === "business" ? sort.businessLabel : sort.label;
        return "";
    }

    // ---- What the views display. `contacts` is recomputed whenever anything upstream changes (a refresh brings a new
    // array even when nothing in it changed), and a new model throws the scroll position away. So the views get `shown`,
    // which is only replaced when the rows really differ; then the scroll is put back on the same row (the open contact,
    // else the cursor row, else the first row in view), or on its nearest surviving neighbour when that row is gone.
    // A change of kind, sort, letter, filters or search goes to the top, which is what you expect there.
    property var shown: []
    property string shownSignature: ""
    property string shownViewKey: ""
    readonly property string viewKey: JSON.stringify([kind, effectiveSort, letter, tierSel, sourceSel, hasSel, lastSel, filter])
    onContactsChanged: syncShown()
    onViewKeyChanged: syncShown()
    Component.onCompleted: syncShown()
    readonly property var activeView: viewMode === "grid" ? grid : list
    function indexMap(rows): var {
        const map = {};
        for (let at = 0; at < rows.length; at++) map[rows[at].uid] = at;
        return map;
    }
    // Where to hold the scroll: {uid, offset} of the row that keeps its place on screen, and the cursor row's uid.
    function captureAnchor(view, rows): var {
        const cursor = view.currentIndex >= 0 && view.currentIndex < rows.length ? rows[view.currentIndex].uid : "";
        const mapping = indexMap(rows);
        function visible(uid) {
            const at = mapping[uid];
            const item = at === undefined ? null : view.itemAtIndex(at);
            if (!item || item.y + item.height <= view.contentY || item.y >= view.contentY + view.height) return null;
            return {uid: uid, offset: item.y - view.contentY};
        }
        let found = (currentUid.length && visible(currentUid)) || (cursor.length && visible(cursor));
        if (!found) {
            const top = view.itemAt(view.contentX + 1, view.contentY + 1);
            if (top && top.modelData) found = {uid: top.modelData.uid, offset: top.y - view.contentY};
        }
        return {anchor: found || null, cursor: cursor, rows: rows};
    }
    // The row to land on for a uid that may be gone: itself, else the next row that survived, else the one before.
    function survivor(uid, before, mapping): int {
        const from = before.findIndex(entry => entry.uid === uid);
        if (from < 0) return -1;
        for (let at = from; at < before.length; at++)
            if (mapping[before[at].uid] !== undefined) return mapping[before[at].uid];
        for (let at = from - 1; at >= 0; at--)
            if (mapping[before[at].uid] !== undefined) return mapping[before[at].uid];
        return -1;
    }
    property var settling: null
    function restoreAnchor(view, saved): void {
        const mapping = indexMap(shown);
        if (saved.cursor.length) {
            const at = survivor(saved.cursor, saved.rows, mapping);
            if (at >= 0) view.currentIndex = at;
        }
        if (!saved.anchor || !shown.length) return;
        const to = survivor(saved.anchor.uid, saved.rows, mapping);
        if (to < 0) return;
        settling = {view: view, index: to, offset: saved.anchor.offset, tries: 0};
        view.positionViewAtIndex(to, ListView.Beginning);
        settleTimer.restart();
    }
    // Delegates further down are only estimated until they exist, so nudge until the row sits where it was.
    Timer {
        id: settleTimer
        interval: 16
        repeat: true
        onTriggered: {
            const job = pane.settling;
            if (!job) { stop(); return; }
            const item = job.view.itemAtIndex(job.index);
            if (item) {
                const delta = item.y - job.view.contentY - job.offset;
                const most = Math.max(job.view.originY, job.view.contentHeight - job.view.height + job.view.originY);
                if (Math.abs(delta) > 1) job.view.contentY = Math.max(job.view.originY, Math.min(most, job.view.contentY + delta));
                else job.tries = 99;
            } else {
                job.view.positionViewAtIndex(job.index, ListView.Beginning);
            }
            job.tries++;
            if (job.tries >= 8) { pane.settling = null; stop(); }
        }
    }
    function syncShown(): void {
        const key = viewKey;
        const rows = contacts;
        const signature = JSON.stringify(rows);
        if (key !== shownViewKey) {
            shownViewKey = key;
            shownSignature = signature;
            settling = null;
            shown = rows;
            activeView.positionViewAtBeginning();
            return;
        }
        if (signature === shownSignature) return;
        shownSignature = signature;
        const view = activeView;
        const saved = captureAnchor(view, shown);
        shown = rows;
        restoreAnchor(view, saved);
    }

    // ---- State changes. Everything but the letter goes to the saved UI state through uiEdited.
    property bool restoring: false
    function edited(): void { if (!restoring) uiEdited(); }
    function setKind(value): void {
        if ((value !== "person" && value !== "business") || kind === value) return;
        kind = value;
        letter = "";
        edited();
    }
    function setSort(key): void {
        sortKey = key;
        if (!lettered) letter = "";
        edited();
    }
    function pickLetter(value): void {
        if (!lettered) return;
        if (letter === value) { letter = ""; return; }
        if ((letterAvailable[value] || 0) > 0) letter = value;
    }
    function toggleTier(slug): void { tierSel = ListLogic.toggled(tierSel, slug); edited(); }
    function toggleSource(key): void { sourceSel = ListLogic.toggled(sourceSel, key); edited(); }
    function toggleHas(key): void { hasSel = ListLogic.toggled(hasSel, key); edited(); }
    function pickLast(key): void { lastSel = lastSel === key ? "" : key; edited(); }
    function removeChip(group, value): void {
        if (group === "letter") letter = "";
        else if (group === "tier") toggleTier(value);
        else if (group === "source") toggleSource(value);
        else if (group === "has") toggleHas(value);
        else if (group === "last") pickLast(value);
    }
    function clearAll(): void {
        letter = "";
        tierSel = [];
        sourceSel = [];
        hasSel = [];
        lastSel = "";
        edited();
    }
    // The tier strip: a click shows just that tier, a second click on it clears; the business tile opens Businesses.
    function stripClicked(value): void {
        if (value === "~business") { setKind("business"); return; }
        setBucket(tierSel.length === 1 && tierSel[0] === value ? "" : value);
    }
    // Test hook and strip: "" clears the tier filter, a slug or "~none" shows only that, "~business" opens Businesses.
    function setBucket(value): void {
        if (value === "~business") { setKind("business"); return; }
        if (kind !== "person") { kind = "person"; letter = ""; }
        tierSel = value.length ? [value] : [];
        edited();
    }
    function uiSnapshot(): var {
        return {kind: kind, sort: sortKey, tiers: tierSel, sources: sourceSel, has: hasSel, last: lastSel};
    }
    // Restore the saved state; unknown keys and stale tiers are dropped, and nothing is written back.
    function applyUi(state): void {
        if (!state || typeof state !== "object") return;
        restoring = true;
        kind = state.kind === "business" ? "business" : "person";
        sortKey = ["first", "last", "recent", "tier"].indexOf(state.sort) >= 0 ? state.sort : "first";
        tierSel = ListLogic.cleanTiers(state.tiers, tiers);
        sourceSel = ListLogic.cleanSelection(state.sources, ListLogic.SOURCES);
        hasSel = ListLogic.cleanSelection(state.has, ListLogic.HAS);
        lastSel = ListLogic.cleanSelection([state.last], ListLogic.LAST)[0] || "";
        letter = "";
        restoring = false;
    }
    // A letter typed in the focused list picks that letter (a digit picks "#"). False when the key is not for this.
    function typedLetter(event): bool {
        if (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)) return false;
        if (event.key === Qt.Key_Backspace && letter.length) { letter = ""; return true; }
        if (!lettered || !event.text || event.text.length !== 1) return false;
        const folded = ListLogic.fold(event.text);
        const wanted = folded >= "a" && folded <= "z" ? folded.toUpperCase() : folded >= "0" && folded <= "9" ? "#" : "";
        if (!wanted.length) return false;
        if (wanted === "M" && selectionCount >= 2) return false;   // M merges the marked rows
        if ((letterAvailable[wanted] || 0) > 0) letter = wanted;
        return true;
    }

    function focusSearch() { search.forceActiveFocus(); search.selectAll(); }
    function focusList() {
        const view = viewMode === "grid" ? grid : list;
        view.forceActiveFocus();
        if (view.currentIndex < 0 && view.count > 0) view.currentIndex = 0;
    }
    function labelFor(entry) {
        if (entry.kind === "business") return "Business";
        const name = Tier.name(pane.tiers, entry.tier || "");
        return name.length ? name : "No tier yet";
    }
    function labelColor(entry) {
        if (entry.kind === "business") return Tier.BUSINESS;
        return Tier.indexOf(pane.tiers, entry.tier || "") < 0 ? Style.subtle : Tier.color(pane.tiers, entry.tier);
    }
    function placeFor(entry) {
        return entry.kind === "business" ? (entry.org || entry.city || "") : (entry.city || entry.org || "");
    }

    component RowDelegate: AbstractButton {
        id: entry
        required property var modelData
        required property int index
        required property bool selected
        required property bool keyCurrent
        readonly property bool marked: pane.isMarked(modelData.uid)
        readonly property int days: modelData.last_contact ? Tier.daysSince(modelData.last_contact.at, pane.nowMs) : -1
        width: ListView.view ? ListView.view.width : 0
        height: GooseMetrics.px(58)
        hoverEnabled: true
        focusPolicy: Qt.NoFocus   // keys stay with the list: Space marks the current row instead of clicking it
        Accessible.name: entry.marked ? modelData.fn + ", selected" : modelData.fn
        // The modifiers decide what a click means, so each reading has its own tap handler.
        TapHandler { acceptedModifiers: Qt.ControlModifier; onTapped: pane.rowClicked(entry.index, entry.modelData.uid, "toggle") }
        TapHandler { acceptedModifiers: Qt.ShiftModifier; onTapped: pane.rowClicked(entry.index, entry.modelData.uid, "range") }
        TapHandler { acceptedModifiers: Qt.NoModifier; onTapped: pane.rowClicked(entry.index, entry.modelData.uid, "open") }
        background: Rectangle {
            anchors { fill: parent; leftMargin: GooseMetrics.px(6); rightMargin: GooseMetrics.px(6) }
            radius: GooseMetrics.controlRadius
            color: entry.marked ? Qt.rgba(0.851, 0.545, 0.373, entry.hovered ? 0.2 : 0.14)
                 : entry.down ? Style.pressed
                 : entry.selected ? Style.raised
                 : entry.hovered || entry.keyCurrent ? Qt.rgba(0.933, 0.918, 0.894, 0.05)
                 : "transparent"
            border.width: entry.marked || entry.visualFocus || entry.keyCurrent ? GooseMetrics.border : 0
            border.color: Qt.rgba(0.851, 0.545, 0.373, entry.marked ? 0.7 : 0.5)
        }
        contentItem: RowLayout {
            spacing: GooseMetrics.px(13)
            ContactMark {
                name: entry.modelData.fn
                photo: entry.modelData.photo || ""
                kind: entry.modelData.kind || "person"
                tier: entry.modelData.tier || ""
                tiers: pane.tiers
                size: GooseMetrics.px(46)
                Layout.leftMargin: GooseMetrics.px(10)
                Rectangle {
                    visible: entry.marked
                    width: GooseMetrics.px(20)
                    height: width
                    radius: width / 2
                    anchors { right: parent.right; bottom: parent.bottom; rightMargin: -GooseMetrics.px(3); bottomMargin: -GooseMetrics.px(3) }
                    color: Style.accent
                    border.width: GooseMetrics.px(2)
                    border.color: Style.background
                    GooseIcon { anchors.centerIn: parent; name: "check"; size: GooseMetrics.px(12); stroke: 3; color: "#1A0F08" }
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(2)
                Text {
                    Layout.fillWidth: true
                    text: entry.modelData.fn
                    color: entry.days >= 0 && entry.days <= 7 ? "#FFFFFF" : Style.text
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(17)
                    font.weight: Font.DemiBold
                    font.letterSpacing: -0.25
                    elide: Text.ElideRight
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(6)
                    Text {
                        text: pane.labelFor(entry.modelData)
                        color: pane.labelColor(entry.modelData)
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(10.5)
                        font.weight: Font.Bold
                        font.letterSpacing: 0.5
                        font.capitalization: Font.AllUppercase
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: text.length > 0
                        text: pane.placeFor(entry.modelData).length ? "· " + pane.placeFor(entry.modelData) : ""
                        color: Style.subtle
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontSmall
                        elide: Text.ElideRight
                    }
                    Item { Layout.fillWidth: true; visible: pane.placeFor(entry.modelData).length === 0 }
                }
            }
            LastContactPill {
                channel: entry.modelData.last_contact ? entry.modelData.last_contact.channel : ""
                days: entry.days
                Layout.rightMargin: GooseMetrics.px(14)
            }
        }
    }
    component CardDelegate: AbstractButton {
        id: card
        required property var modelData
        required property int index
        required property bool selected
        required property bool keyCurrent
        readonly property bool marked: pane.isMarked(modelData.uid)
        readonly property int days: modelData.last_contact ? Tier.daysSince(modelData.last_contact.at, pane.nowMs) : -1
        width: GridView.view ? GridView.view.cellWidth - GooseMetrics.sectionGap : 0
        implicitHeight: cardColumn.implicitHeight + 2 * GooseMetrics.controlPadding
        hoverEnabled: true
        focusPolicy: Qt.NoFocus
        Accessible.name: card.marked ? modelData.fn + ", selected" : modelData.fn
        // The modifiers decide what a click means, so each reading has its own tap handler.
        TapHandler { acceptedModifiers: Qt.ControlModifier; onTapped: pane.rowClicked(card.index, card.modelData.uid, "toggle") }
        TapHandler { acceptedModifiers: Qt.ShiftModifier; onTapped: pane.rowClicked(card.index, card.modelData.uid, "range") }
        TapHandler { acceptedModifiers: Qt.NoModifier; onTapped: pane.rowClicked(card.index, card.modelData.uid, "open") }
        background: Rectangle {
            radius: GooseMetrics.controlRadius
            color: card.marked ? Qt.rgba(0.851, 0.545, 0.373, card.hovered ? 0.2 : 0.14)
                 : card.down ? Style.pressed
                 : card.selected ? Style.raised
                 : card.hovered || card.keyCurrent ? Qt.rgba(0.933, 0.918, 0.894, 0.05)
                 : "transparent"
            border.width: card.marked || card.visualFocus || card.keyCurrent ? GooseMetrics.border : 0
            border.color: Qt.rgba(0.851, 0.545, 0.373, card.marked ? 0.7 : 0.5)
        }
        contentItem: ColumnLayout {
            id: cardColumn
            spacing: GooseMetrics.px(6)
            ContactMark {
                name: card.modelData.fn
                photo: card.modelData.photo || ""
                kind: card.modelData.kind || "person"
                tier: card.modelData.tier || ""
                tiers: pane.tiers
                size: GooseMetrics.px(64)
                Layout.alignment: Qt.AlignHCenter
                Rectangle {
                    visible: card.marked
                    width: GooseMetrics.px(22)
                    height: width
                    radius: width / 2
                    anchors { right: parent.right; bottom: parent.bottom }
                    color: Style.accent
                    border.width: GooseMetrics.px(2)
                    border.color: Style.background
                    GooseIcon { anchors.centerIn: parent; name: "check"; size: GooseMetrics.px(13); stroke: 3; color: "#1A0F08" }
                }
            }
            Text {
                Layout.fillWidth: true
                text: card.modelData.fn
                color: Style.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontSmall
                font.weight: Font.DemiBold
                elide: Text.ElideRight
                maximumLineCount: 2
                wrapMode: Text.WordWrap
                horizontalAlignment: Text.AlignHCenter
            }
        }
    }
    component StripCell: AbstractButton {
        id: cell
        property string value: ""
        property int count: 0
        readonly property bool on: pane.tierSel.indexOf(value) >= 0
        readonly property bool dimmed: pane.tierSel.length > 0 && !on
        Layout.fillWidth: true
        implicitHeight: GooseMetrics.px(60)
        hoverEnabled: true
        opacity: dimmed ? 0.45 : 1
        background: Rectangle {
            anchors { fill: parent; leftMargin: GooseMetrics.px(2); rightMargin: GooseMetrics.px(2) }
            radius: GooseMetrics.px(10)
            color: cell.on ? Qt.rgba(0.851, 0.545, 0.373, 0.12) : cell.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.05) : "transparent"
            border.width: cell.on || cell.visualFocus ? GooseMetrics.border : 0
            border.color: cell.on ? Qt.rgba(0.851, 0.545, 0.373, 0.5) : Style.text
        }
        onClicked: pane.stripClicked(value)
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(12)
            Layout.rightMargin: GooseMetrics.px(12)
            spacing: GooseMetrics.px(8)
        TextField {
            id: search
            objectName: "contactsSearch"
            Layout.fillWidth: true
            implicitHeight: GooseMetrics.px(38)
            leftPadding: GooseMetrics.px(36)
            placeholderText: "Search " + pane.kindTotal + (pane.kind === "business" ? " businesses" : " people")
            placeholderTextColor: Style.subtle
            color: Style.text
            font.family: Style.font
            font.pixelSize: GooseMetrics.fontBody
            Accessible.name: "Search contacts"
            Keys.onDownPressed: pane.focusList()
            Keys.onReturnPressed: pane.openCurrent()
            Keys.onEnterPressed: pane.openCurrent()
            background: Rectangle {
                color: "#0E1012"
                radius: GooseMetrics.controlRadius
                border.width: GooseMetrics.border
                border.color: search.activeFocus ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
            }
            GooseIcon {
                name: "search"
                size: GooseMetrics.iconSmall
                stroke: 1.75
                color: Style.subtle
                anchors { left: parent.left; leftMargin: GooseMetrics.px(12); verticalCenter: parent.verticalCenter }
            }
        }
        AbstractButton {
            id: filterButton
            objectName: "filterButton"
            implicitWidth: GooseMetrics.px(38)
            implicitHeight: GooseMetrics.px(38)
            hoverEnabled: true
            Accessible.name: pane.activeFilterCount > 0 ? "Filters, " + pane.activeFilterCount + " active" : "Filters"
            onClicked: pane.openFilterMenu()
            background: Rectangle {
                radius: GooseMetrics.controlRadius
                color: filterMenu.visible || filterButton.hovered ? "#262A2E" : "#1F2326"
                border.width: GooseMetrics.border
                border.color: filterButton.visualFocus ? Style.text : pane.activeFilterCount > 0 || filterMenu.visible ? Qt.rgba(0.851, 0.545, 0.373, 0.6) : Qt.rgba(0.933, 0.918, 0.894, 0.13)
            }
            contentItem: Item {
                GooseIcon {
                    anchors.centerIn: parent
                    name: "list-filter"
                    size: GooseMetrics.px(18)
                    stroke: 1.9
                    color: pane.activeFilterCount > 0 ? Style.focus : Style.text
                }
                Rectangle {
                    visible: pane.activeFilterCount > 0
                    anchors { right: parent.right; top: parent.top; rightMargin: -GooseMetrics.px(3); topMargin: -GooseMetrics.px(3) }
                    width: Math.max(height, badgeText.implicitWidth + GooseMetrics.px(8))
                    height: GooseMetrics.px(16)
                    radius: height / 2
                    color: Style.accent
                    Text {
                        id: badgeText
                        anchors.centerIn: parent
                        text: pane.activeFilterCount
                        color: "#1A0F08"
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(10.5)
                        font.weight: Font.Bold
                    }
                }
            }
        }
        }
        // People or Businesses, and how the list is sorted.
        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: GooseMetrics.px(8)
            Layout.leftMargin: GooseMetrics.px(12)
            Layout.rightMargin: GooseMetrics.px(12)
            spacing: GooseMetrics.px(8)
            KindToggle {
                id: kindToggle
                kind: pane.kind
                personLabel: "People"
                businessLabel: "Businesses"
                objectPrefix: "kind_"
                onPicked: value => pane.setKind(value)
            }
            Item { Layout.fillWidth: true }
            AbstractButton {
                id: sortButton
                objectName: "sortButton"
                implicitHeight: GooseMetrics.px(40)
                implicitWidth: sortRow.implicitWidth + 2 * GooseMetrics.px(12)
                hoverEnabled: true
                Accessible.name: "Sort by " + pane.sortLabel
                onClicked: sortMenu.popup(sortButton, sortButton.width - sortMenu.implicitWidth, sortButton.height + GooseMetrics.itemGap)
                background: Rectangle {
                    radius: GooseMetrics.px(11)
                    color: sortMenu.visible || sortButton.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.06) : "transparent"
                    border.width: sortButton.visualFocus ? GooseMetrics.border : 0
                    border.color: Style.text
                }
                contentItem: Row {
                    id: sortRow
                    spacing: GooseMetrics.px(6)
                    GooseIcon { anchors.verticalCenter: parent.verticalCenter; name: "arrow-down-wide-narrow"; size: GooseMetrics.px(15); stroke: 1.9; color: Style.muted }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: pane.sortLabel
                        color: Style.text
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(13)
                        font.weight: Font.DemiBold
                    }
                    GooseIcon { anchors.verticalCenter: parent.verticalCenter; name: "chevron-down"; size: GooseMetrics.px(13); stroke: 2; color: Style.subtle }
                }
            }
        }
        // The active filters as removable chips, with Clear all.
        Flow {
            id: chipRow
            objectName: "chipRow"
            visible: pane.chips.length > 0
            Layout.fillWidth: true
            Layout.topMargin: GooseMetrics.px(2)
            Layout.leftMargin: GooseMetrics.px(12)
            Layout.rightMargin: GooseMetrics.px(12)
            spacing: GooseMetrics.px(6)
            Repeater {
                model: pane.chips
                delegate: FilterChip {
                    required property var modelData
                    objectName: "chip_" + modelData.group + "_" + modelData.value
                    label: modelData.label
                    dot: modelData.dot
                    onClicked: pane.removeChip(modelData.group, modelData.value)
                }
            }
            AbstractButton {
                id: clearAllButton
                objectName: "clearAll"
                implicitHeight: GooseMetrics.px(28)
                implicitWidth: clearAllText.implicitWidth + 2 * GooseMetrics.px(8)
                hoverEnabled: true
                Accessible.name: "Clear all filters"
                onClicked: pane.clearAll()
                background: Rectangle {
                    radius: height / 2
                    color: clearAllButton.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.06) : "transparent"
                    border.width: clearAllButton.visualFocus ? GooseMetrics.border : 0
                    border.color: Style.text
                }
                contentItem: Text {
                    id: clearAllText
                    verticalAlignment: Text.AlignVCenter
                    text: "Clear all"
                    color: Style.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(12.5)
                    font.weight: Font.DemiBold
                }
            }
        }
        // The search also matches businesses while the list shows people.
        AbstractButton {
            id: businessHint
            objectName: "businessHint"
            visible: pane.otherMatches > 0
            Layout.fillWidth: true
            Layout.topMargin: GooseMetrics.px(8)
            Layout.leftMargin: GooseMetrics.px(12)
            Layout.rightMargin: GooseMetrics.px(12)
            implicitHeight: GooseMetrics.px(34)
            hoverEnabled: true
            Accessible.name: pane.otherMatches + (pane.otherMatches === 1 ? " business matches. Show" : " businesses match. Show")
            onClicked: pane.setKind("business")
            background: Rectangle {
                radius: GooseMetrics.controlRadius
                color: businessHint.hovered ? Qt.rgba(0.604, 0.678, 0.722, 0.2) : Qt.rgba(0.604, 0.678, 0.722, 0.12)
                border.width: GooseMetrics.border
                border.color: businessHint.visualFocus ? Style.text : Qt.rgba(0.604, 0.678, 0.722, 0.35)
            }
            contentItem: Row {
                spacing: GooseMetrics.px(8)
                leftPadding: GooseMetrics.px(12)
                BuildingIcon { anchors.verticalCenter: parent.verticalCenter; size: GooseMetrics.px(15); stroke: 1.9; color: Tier.BUSINESS }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: pane.otherMatches + (pane.otherMatches === 1 ? " business matches" : " businesses match") + " \u00b7 "
                    color: Style.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontSmall
                }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Show"
                    color: Tier.BUSINESS
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontSmall
                    font.weight: Font.Bold
                    x: 0
                }
            }
        }
        AbstractButton {
            id: banner
            objectName: "reviewBanner"
            visible: pane.reviewCount > 0 || pane.triageCount > 0
            Layout.fillWidth: true
            Layout.topMargin: GooseMetrics.px(10)
            Layout.leftMargin: GooseMetrics.px(12)
            Layout.rightMargin: GooseMetrics.px(12)
            implicitHeight: GooseMetrics.px(48)
            hoverEnabled: true
            Accessible.name: (pane.reviewCount + pane.triageCount) + " to review"
            onClicked: if (pane.reviewCount > 0) pane.cleanupRequested(); else pane.triageRequested()
            background: Rectangle {
                radius: GooseMetrics.cardRadius
                border.width: GooseMetrics.border
                border.color: banner.visualFocus ? Style.text : Qt.rgba(0.851, 0.545, 0.373, 0.5)
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0; color: Qt.rgba(0.949, 0.502, 0.227, banner.hovered ? 0.26 : 0.2) }
                    GradientStop { position: 1; color: Qt.rgba(0.949, 0.502, 0.227, banner.hovered ? 0.1 : 0.06) }
                }
            }
            contentItem: RowLayout {
                spacing: GooseMetrics.px(10)
                GooseIcon {
                    name: "wand-sparkles"
                    size: GooseMetrics.px(20)
                    stroke: 1.75
                    color: Style.focus
                    Layout.leftMargin: GooseMetrics.px(12)
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    Text {
                        text: (pane.reviewCount + pane.triageCount) + " to review"
                        color: Style.text
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(15)
                        font.weight: Font.Bold
                        font.letterSpacing: -0.2
                    }
                    Text {
                        Layout.fillWidth: true
                        text: pane.reviewText
                        visible: text.length > 0
                        color: Style.muted
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontCaption
                        elide: Text.ElideRight
                    }
                }
                Rectangle {
                    id: sweepButton
                    objectName: "sweepButton"
                    Layout.rightMargin: GooseMetrics.px(-2)
                    implicitWidth: sweepRow.implicitWidth + 2 * GooseMetrics.px(11)
                    implicitHeight: GooseMetrics.px(32)
                    radius: GooseMetrics.controlRadius
                    color: sweepArea.containsMouse ? "#262A2E" : "#1F2326"
                    border.width: GooseMetrics.border
                    border.color: Qt.rgba(0.851, 0.545, 0.373, 0.5)
                    Row {
                        id: sweepRow
                        anchors.centerIn: parent
                        spacing: GooseMetrics.px(6)
                        GooseIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            name: "list-checks"
                            size: GooseMetrics.px(15)
                            stroke: 2
                            color: Style.focus
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "Sweep"
                            color: Style.text
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontSmall
                            font.weight: Font.Bold
                        }
                    }
                    MouseArea {
                        id: sweepArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        Accessible.name: "Sweep many people at once"
                        onClicked: pane.sweepRequested()
                    }
                }
                Rectangle {
                    id: triageButton
                    objectName: "triageButton"
                    Layout.rightMargin: GooseMetrics.px(8)
                    implicitWidth: triageRow.implicitWidth + 2 * GooseMetrics.px(12)
                    implicitHeight: GooseMetrics.px(32)
                    radius: GooseMetrics.controlRadius
                    color: triageArea.containsMouse ? "#E49B70" : Style.accent
                    Row {
                        id: triageRow
                        anchors.centerIn: parent
                        spacing: GooseMetrics.px(6)
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: pane.triageCount > 0 ? "Triage" : "Review"
                            color: "#1A0F08"
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontSmall
                            font.weight: Font.Bold
                        }
                        GooseIcon {
                            anchors.verticalCenter: parent.verticalCenter
                            name: "arrow-right"
                            size: GooseMetrics.px(15)
                            stroke: 2.2
                            color: "#1A0F08"
                        }
                    }
                    MouseArea {
                        id: triageArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: if (pane.triageCount > 0) pane.triageRequested(); else pane.cleanupRequested()
                    }
                }
            }
        }
        // Names that break "Given Family", with a fix ready (CONTACTS-HUB.md 9.7).
        AbstractButton {
            id: namesChip
            objectName: "namesChip"
            visible: pane.namesCount > 0
            Layout.topMargin: GooseMetrics.px(8)
            Layout.leftMargin: GooseMetrics.px(12)
            implicitHeight: GooseMetrics.px(28)
            implicitWidth: namesChipRow.implicitWidth + 2 * GooseMetrics.px(12)
            hoverEnabled: true
            Accessible.name: "Fix names, " + pane.namesCount
            onClicked: pane.namesRequested()
            background: Rectangle {
                radius: height / 2
                color: namesChip.down ? Qt.rgba(0.851, 0.545, 0.373, 0.28) : namesChip.hovered ? Qt.rgba(0.851, 0.545, 0.373, 0.2) : Qt.rgba(0.851, 0.545, 0.373, 0.12)
                border.width: GooseMetrics.border
                border.color: namesChip.visualFocus ? Style.text : Qt.rgba(0.851, 0.545, 0.373, 0.5)
            }
            contentItem: Row {
                id: namesChipRow
                spacing: GooseMetrics.px(6)
                GooseIcon { anchors.verticalCenter: parent.verticalCenter; name: "spell-check"; size: GooseMetrics.px(14); stroke: 2; color: Style.focus }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Fix names (" + pane.namesCount + ")"
                    color: Style.focus
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(12.5)
                    font.weight: Font.DemiBold
                }
            }
        }
        RowLayout {
            id: strip
            objectName: "tierStrip"
            visible: pane.kind === "person"
            Layout.fillWidth: true
            Layout.topMargin: GooseMetrics.px(10)
            Layout.leftMargin: GooseMetrics.px(12)
            Layout.rightMargin: GooseMetrics.px(12)
            spacing: 0
            uniformCellSizes: true
            Repeater {
                model: pane.tiers
                delegate: StripCell {
                    id: tierCell
                    required property var modelData
                    required property int index
                    value: modelData.slug
                    count: pane.counts[modelData.slug] || 0
                    Accessible.name: modelData.name + ", " + count
                    contentItem: ColumnLayout {
                        spacing: GooseMetrics.px(3)
                        TierRing {
                            Layout.alignment: Qt.AlignHCenter
                            Layout.topMargin: GooseMetrics.px(4)
                            size: GooseMetrics.px(32)
                            thickness: GooseMetrics.px(4)
                            segments: pane.tiers.length
                            level: Tier.level(pane.tiers, tierCell.modelData.slug)
                            color: Tier.colorAt(pane.tiers, tierCell.index)
                        }
                        Text {
                            Layout.alignment: Qt.AlignHCenter
                            text: tierCell.count
                            color: Style.muted
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontCaption
                            font.weight: Font.DemiBold
                        }
                    }
                }
            }
            StripCell {
                id: noneCell
                value: "~none"
                count: pane.counts[""] || 0
                Accessible.name: "No tier yet, " + count
                contentItem: ColumnLayout {
                    spacing: GooseMetrics.px(3)
                    TierRing {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.topMargin: GooseMetrics.px(5)
                        size: GooseMetrics.px(30)
                        thickness: GooseMetrics.px(2)
                        dashed: true
                        Text {
                            anchors.centerIn: parent
                            text: "?"
                            color: Style.subtle
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontCaption
                            font.weight: Font.Bold
                        }
                    }
                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        text: noneCell.count
                        color: Style.muted
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontCaption
                        font.weight: Font.DemiBold
                    }
                }
            }
            StripCell {
                id: bizCell
                value: "~business"
                count: pane.counts.business || 0
                Accessible.name: "Businesses, " + count
                contentItem: ColumnLayout {
                    spacing: GooseMetrics.px(3)
                    BizTile {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.topMargin: GooseMetrics.px(5)
                        size: GooseMetrics.px(30)
                    }
                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        text: bizCell.count
                        color: Style.muted
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontCaption
                        font.weight: Font.DemiBold
                    }
                }
            }
        }
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.topMargin: GooseMetrics.px(2)
            ListView {
                id: list
                objectName: "contactsList"
                anchors.fill: parent
                anchors.rightMargin: rail.visible ? rail.width + GooseMetrics.px(4) : 0
                visible: pane.viewMode !== "grid"
                clip: true
                model: pane.shown
                keyNavigationEnabled: true
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: GooseMetrics.px(6) }
                Keys.onReturnPressed: pane.openCurrent()
                Keys.onEnterPressed: pane.openCurrent()
                Keys.onPressed: event => {
                    if ((event.modifiers & Qt.ShiftModifier) && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
                        pane.extendMark(event.key === Qt.Key_Up ? -1 : 1);
                        event.accepted = true;
                    } else if (pane.typedLetter(event)) {
                        event.accepted = true;
                    } else {
                        event.accepted = false;   // a Keys handler accepts by default; let the other keys through
                    }
                }
                delegate: Item {
                    id: slot
                    required property var modelData
                    required property int index
                    readonly property alias rowItem: row
                    readonly property string sectionLetter: pane.lettered ? (pane.rowLetters[index] || "") : ""
                    readonly property bool headed: sectionLetter.length > 0 && (index === 0 || pane.rowLetters[index - 1] !== sectionLetter)
                    width: ListView.view ? ListView.view.width : 0
                    height: sectionHeader.height + row.height
                    Item {
                        id: sectionHeader
                        objectName: "section_" + slot.sectionLetter
                        visible: slot.headed
                        width: parent.width
                        height: slot.headed ? GooseMetrics.px(30) : 0
                        Text {
                            id: sectionText
                            anchors { left: parent.left; leftMargin: GooseMetrics.px(18); bottom: parent.bottom; bottomMargin: GooseMetrics.px(3) }
                            text: slot.sectionLetter
                            color: Style.focus
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.px(13)
                            font.weight: Font.Bold
                            font.letterSpacing: 0.6
                        }
                        Rectangle {
                            anchors { left: sectionText.right; leftMargin: GooseMetrics.px(10); right: parent.right; rightMargin: GooseMetrics.px(14); verticalCenter: sectionText.verticalCenter }
                            height: GooseMetrics.border
                            color: Qt.rgba(0.933, 0.918, 0.894, 0.075)
                        }
                    }
                    RowDelegate {
                        id: row
                        y: sectionHeader.height
                        width: parent.width
                        modelData: slot.modelData
                        index: slot.index
                        selected: pane.currentUid === slot.modelData.uid
                        keyCurrent: list.currentIndex === slot.index && list.activeFocus
                    }
                }
            }
            GridView {
                id: grid
                objectName: "contactsGrid"
                anchors.fill: parent
                anchors.leftMargin: GooseMetrics.px(12)
                anchors.rightMargin: rail.visible ? rail.width + GooseMetrics.px(4) : 0
                visible: pane.viewMode === "grid"
                clip: true
                model: pane.shown
                keyNavigationEnabled: true
                cellWidth: Math.floor((width - GooseMetrics.px(4)) / 3)
                cellHeight: GooseMetrics.px(116)
                Keys.onReturnPressed: pane.openCurrent()
                Keys.onEnterPressed: pane.openCurrent()
                Keys.onPressed: event => { event.accepted = pane.typedLetter(event); }
                delegate: CardDelegate {
                    selected: pane.currentUid === modelData.uid
                    keyCurrent: grid.currentIndex === index && grid.activeFocus
                }
            }
            LetterRail {
                id: rail
                objectName: "letterRail"
                visible: pane.lettered
                anchors { right: parent.right; rightMargin: GooseMetrics.px(4); top: parent.top; topMargin: GooseMetrics.px(4); bottom: parent.bottom; bottomMargin: GooseMetrics.px(4) }
                available: pane.letterAvailable
                current: pane.letter
                onPicked: value => { pane.pickLetter(value); pane.focusList(); }
            }
            Text {
                anchors.centerIn: parent
                visible: pane.storeReady && (pane.viewMode === "grid" ? grid.count : list.count) === 0
                text: pane.emptyText
                color: Style.muted
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontBody
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                width: parent.width - 2 * GooseMetrics.windowPadding
            }
        }
        // The selection bar: "3 selected · Merge (M) · Clear (Esc)".
        Rectangle {
            id: selectionBar
            objectName: "selectionBar"
            visible: pane.selectionCount > 0
            Layout.fillWidth: true
            Layout.preferredHeight: GooseMetrics.px(54)
            color: "#14181A"
            Rectangle { width: parent.width; height: GooseMetrics.border; color: Qt.rgba(0.851, 0.545, 0.373, 0.45) }
            RowLayout {
                anchors { fill: parent; leftMargin: GooseMetrics.px(16); rightMargin: GooseMetrics.px(12) }
                spacing: GooseMetrics.px(10)
                Text {
                    objectName: "selectionCount"
                    text: pane.selectionCount + " selected"
                    color: Style.text
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(15)
                    font.weight: Font.Bold
                }
                Text {
                    Layout.fillWidth: true
                    visible: pane.selectionCount < 2
                    text: "Pick one more to merge"
                    color: Style.subtle
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontSmall
                    elide: Text.ElideRight
                }
                Item { Layout.fillWidth: true; visible: pane.selectionCount >= 2 }
                ContactButton {
                    objectName: "selectionMerge"
                    text: "Merge (M)"
                    iconName: "users"
                    primary: true
                    enabled: pane.selectionCount >= 2
                    Accessible.name: "Merge the selected contacts"
                    onClicked: pane.requestMerge()
                }
                ContactButton {
                    objectName: "selectionClear"
                    text: "Clear (Esc)"
                    Accessible.name: "Clear the selection"
                    onClicked: pane.clearSelection()
                }
            }
        }
    }
    function openFilterMenu(): void {
        const spot = filterButton.mapToItem(pane, 0, filterButton.height);
        filterMenu.x = Math.max(GooseMetrics.px(12), pane.width - filterMenu.width - GooseMetrics.px(12));
        filterMenu.y = spot.y + GooseMetrics.itemGap;
        filterMenu.open();
    }
    FilterMenu {
        id: filterMenu
        parent: pane
        tiers: pane.tiers
        kind: pane.kind
        tierSel: pane.tierSel
        sourceSel: pane.sourceSel
        hasSel: pane.hasSel
        lastSel: pane.lastSel
        activeCount: pane.activeFilterCount
        onTierToggled: slug => pane.toggleTier(slug)
        onSourceToggled: key => pane.toggleSource(key)
        onHasToggled: key => pane.toggleHas(key)
        onLastPicked: key => pane.pickLast(key)
        onClearRequested: pane.clearAll()
    }
    GooseMenu {
        id: sortMenu
        implicitWidth: GooseMetrics.px(212)
        Repeater {
            model: ListLogic.SORTS
            delegate: GooseMenuItem {
                id: sortItem
                required property var modelData
                objectName: "sort_" + modelData.key
                text: pane.kind === "business" ? modelData.businessLabel : modelData.label
                iconName: ""
                visible: text.length > 0
                checkable: true
                checked: pane.effectiveSort === modelData.key
                onTriggered: {
                    pane.setSort(modelData.key);
                    sortItem.checked = Qt.binding(() => pane.effectiveSort === sortItem.modelData.key);
                }
            }
        }
    }
    function openCurrent(): void {
        const view = viewMode === "grid" ? grid : list;
        if (view.count > 0) pane.activated(pane.contacts[Math.max(0, view.currentIndex)].uid);
    }
}
