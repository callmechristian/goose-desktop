pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "Tier.js" as Tier

// Sweep: tier hundreds of people in minutes (CONTACTS-HUB.md 9.3). A dense grid of names (people without a tier
// by default); the keyboard marks the focused cell (1-7 a tier, D don't know, B business, 0 or Backspace clears)
// and moves on, a click opens a small picker. Nothing is written until "Finish sweep" (marked people get their
// choice, unmarked people without a tier get the default: Acquaintances when there was ever any contact (config
// sweep_default_rule "ever", or within sweep_recent_days with "days"), else Recognisable) or "Apply marked only". Both are one backend call (bulk-apply, one
// snapshot) that the store can take back with one call (Undo sweep).
Item {
    id: pane
    property var contacts: []
    property var tiers: []
    property int recentDays: 365
    property string defaultRule: "ever"       // "ever" or "days" (config sweep_default_rule)
    property int namesCount: 0
    property bool busy: false
    property string resultLine: ""
    property bool resultFailed: false
    property bool canUndo: false
    property real nowMs: Date.now()
    signal applyRequested(var plan, string summary)
    signal undoRequested()
    signal namesRequested()

    readonly property string dontKnow: "~dont-know"
    readonly property string business: "~business"
    // uid -> a tier slug, dontKnow or business; kept while the app runs, cleared when a sweep is applied.
    property var marks: ({})
    property bool includeTiered: false
    property string sortMode: "name"          // "name" (A-Z) or "recent" (last contact)
    property alias filter: search.text
    property var shown: []
    property string shownSignature: ""
    property bool pickerOpen: false
    property string pickerUid: ""
    property real pickerX: 0
    property real pickerY: 0
    property bool sheetOpen: false
    property string hoverId: ""
    readonly property bool typing: search.activeFocus
    readonly property bool overlayOpen: pickerOpen || sheetOpen
    readonly property alias currentIndex: grid.currentIndex
    readonly property alias gridFocused: grid.activeFocus
    readonly property int columns: Math.max(2, Math.floor(grid.width / GooseMetrics.px(150)))

    function hasTier(entry): bool { return Tier.indexOf(pane.tiers, entry.tier || "") >= 0; }
    // People only: kind person, not archived; without a tier unless the revise toggle is on.
    readonly property var universe: pane.contacts.filter(entry => (entry.kind || "person") === "person" && !entry.archived
                                                                    && (pane.includeTiered || !pane.hasTier(entry)))
    readonly property var defaults: Tier.sweepDefaults(pane.tiers)
    // What the unmarked and the marked amount to: the numbers of the bottom bar and of the confirm sheet.
    readonly property var tally: {
        const found = {tiers: ({}), dontKnow: 0, business: 0, marked: 0, recent: 0, older: 0, keep: 0};
        for (const entry of pane.universe) {
            const mark = pane.marks[entry.uid];
            if (mark === undefined) {
                if (pane.hasTier(entry)) found.keep++;
                else if (Tier.knownContact(entry, pane.defaultRule, pane.recentDays, pane.nowMs)) found.recent++;
                else found.older++;
                continue;
            }
            found.marked++;
            if (mark === pane.dontKnow) found.dontKnow++;
            else if (mark === pane.business) found.business++;
            else found.tiers[mark] = (found.tiers[mark] || 0) + 1;
        }
        return found;
    }
    readonly property int markedCount: tally.marked
    readonly property int unmarkedCount: pane.universe.length - tally.marked
    readonly property var pickerContact: {
        for (const entry of pane.contacts) if (entry.uid === pane.pickerUid) return entry;
        return null;
    }
    readonly property string recentPhrase: pane.recentDays === 365 ? "the last year" : pane.recentDays === 30 ? "the last month"
        : pane.recentDays === 7 ? "the last week" : "the last " + pane.recentDays + " days"

    function currentEntry() { return grid.currentIndex >= 0 && grid.currentIndex < pane.shown.length ? pane.shown[grid.currentIndex] : null; }
    function byName(left, right) {
        const a = String(left.fn).toLowerCase();
        const b = String(right.fn).toLowerCase();
        const order = a.localeCompare(b);
        return order !== 0 ? order : (left.uid < right.uid ? -1 : 1);
    }
    // The grid model changes only when what it shows does: the 60 s refresh must not scroll it back to the top.
    function rebuildShown(): void {
        const needle = pane.filter.trim().toLowerCase();
        const rows = pane.universe.filter(entry => !needle.length
            || String(entry.fn).toLowerCase().indexOf(needle) >= 0
            || String(entry.nickname || "").toLowerCase().indexOf(needle) >= 0
            || String(entry.org || "").toLowerCase().indexOf(needle) >= 0
            || String(entry.email || "").toLowerCase().indexOf(needle) >= 0);
        rows.sort(pane.sortMode === "recent" ? Tier.byLastContact : pane.byName);
        const signature = pane.sortMode + "|" + rows.map(entry => entry.uid + ":" + (entry.tier || "")).join(",");
        if (signature === pane.shownSignature) return;
        const keep = pane.currentEntry();
        pane.shownSignature = signature;
        pane.shown = rows;
        let at = 0;
        if (keep) rows.some((entry, index) => { if (entry.uid === keep.uid) { at = index; return true; } return false; });
        grid.currentIndex = rows.length ? at : -1;
    }
    onUniverseChanged: rebuildShown()
    onFilterChanged: rebuildShown()
    onSortModeChanged: rebuildShown()
    Component.onCompleted: rebuildShown()

    // For the shell's test hooks: the delegate item at an index (scrolled into view first) and a named button.
    function cellItem(index) {
        if (index < 0 || index >= grid.count) return null;
        grid.currentIndex = index;
        grid.positionViewAtIndex(index, GridView.Contain);
        grid.forceLayout();
        return grid.itemAtIndex(index);
    }
    function buttonItem(name) {
        if (name.indexOf("pick_") === 0) {
            const at = pane.choices.findIndex(choice => choice.id === name.slice(5));
            return at >= 0 ? pickerTiles.itemAt(at) : null;
        }
        return {finish: finishButton, marked: markedButton, undo: undoButton, include: includeToggle, search: search}[name] || null;
    }
    function focusGrid(): void {
        search.focus = false;
        grid.forceActiveFocus();
        if (grid.currentIndex < 0 && grid.count > 0) grid.currentIndex = 0;
    }
    function focusSearch(): void { search.forceActiveFocus(); search.selectAll(); }
    function setMark(uid, value): void {
        const next = Object.assign({}, pane.marks);
        if (value === "" || value === undefined || value === null) delete next[uid];
        else next[uid] = value;
        pane.marks = next;
    }
    function clearMarks(): void { pane.marks = ({}); pane.sheetOpen = false; }
    // The mark a key stands for: a tier slug, dontKnow or business; "" clears; null is not a mark key.
    function markFor(event) {
        if (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)) return null;
        if (event.key >= Qt.Key_1 && event.key <= Qt.Key_9) {
            const at = event.key - Qt.Key_1;
            return at < pane.tiers.length ? pane.tiers[at].slug : null;
        }
        if (event.key === Qt.Key_D) return pane.dontKnow;
        if (event.key === Qt.Key_B) return pane.business;
        if (event.key === Qt.Key_0 || event.key === Qt.Key_Backspace || event.key === Qt.Key_Delete) return "";
        return null;
    }
    // A key on the focused cell: mark it and go to the next one (clearing stays put).
    function markCurrent(value): void {
        const entry = pane.currentEntry();
        if (!entry) return;
        pane.setMark(entry.uid, value);
        if (value !== "" && grid.currentIndex < grid.count - 1) grid.currentIndex++;
    }
    function openPicker(item, entry): void {
        pane.pickerUid = entry.uid;
        const at = item.mapToItem(pane, 0, 0);
        const wide = picker.width;
        const high = picker.implicitHeight;
        pane.pickerX = Math.max(GooseMetrics.px(8), Math.min(pane.width - wide - GooseMetrics.px(8), at.x + item.width / 2 - wide / 2));
        const below = at.y + item.height + GooseMetrics.px(4);
        pane.pickerY = below + high + GooseMetrics.px(8) <= pane.height ? below : Math.max(GooseMetrics.px(8), at.y - high - GooseMetrics.px(4));
        pane.hoverId = "";
        pane.pickerOpen = true;
        Qt.callLater(() => picker.forceActiveFocus());
    }
    function closePicker(): void {
        pane.pickerOpen = false;
        pane.hoverId = "";
        pane.focusGrid();
    }
    function pick(value): void {
        pane.setMark(pane.pickerUid, value);
        pane.closePicker();
    }
    function openSheet(): void {
        if (pane.universe.length === 0 || pane.busy) return;
        pane.sheetOpen = true;
        Qt.callLater(() => sheet.forceActiveFocus());
    }
    function closeSheet(): void {
        pane.sheetOpen = false;
        pane.focusGrid();
    }
    // {items} for bulk-apply: the marks, plus (finish) the default tier of everyone unmarked without a tier.
    function buildPlan(finish) {
        const items = [];
        const counts = {tiered: 0, business: 0, dontKnow: 0, byDefault: 0};
        for (const entry of pane.universe) {
            const mark = pane.marks[entry.uid];
            if (mark === pane.dontKnow) { items.push({uid: entry.uid, archive: "dont-know"}); counts.dontKnow++; }
            else if (mark === pane.business) { items.push({uid: entry.uid, kind: "business"}); counts.business++; }
            else if (mark !== undefined) { items.push({uid: entry.uid, tier: mark}); counts.tiered++; }
            else if (finish && !pane.hasTier(entry)) {
                items.push({uid: entry.uid, tier: Tier.knownContact(entry, pane.defaultRule, pane.recentDays, Date.now()) ? pane.defaults.recent : pane.defaults.older});
                counts.byDefault++;
            }
        }
        const parts = [];
        if (counts.tiered) parts.push(counts.tiered + " tiered");
        if (counts.business) parts.push(counts.business + " business");
        if (counts.dontKnow) parts.push(counts.dontKnow + " archived");
        if (counts.byDefault) parts.push(counts.byDefault + " by default");
        return {plan: {items: items}, summary: parts.join(" · ")};
    }
    function apply(finish): void {
        if (pane.busy) return;
        const built = pane.buildPlan(finish);
        pane.sheetOpen = false;
        if (!built.plan.items.length) return;
        pane.applyRequested(built.plan, built.summary);
        pane.focusGrid();
    }
    function describe(id): string {
        if (id === "dk") return "Archive them as someone you don't know. Restore them from the archive any time.";
        if (id === "biz") return "A company or a service, not a person. Businesses get no tier.";
        return id.length ? Tier.describe(pane.tiers, id) : "";
    }
    function labelOf(id): string {
        if (id === "dk") return "Don't know";
        if (id === "biz") return "Business";
        return id.length ? Tier.name(pane.tiers, id) : "";
    }
    Timer { interval: 60000; running: true; repeat: true; onTriggered: pane.nowMs = Date.now() }

    // ---- A cell of the grid
    component Cell: AbstractButton {
        id: cell
        required property var modelData
        required property int index
        readonly property string mark: pane.marks[modelData.uid] || ""
        readonly property bool isDontKnow: mark === pane.dontKnow
        readonly property bool isBusiness: mark === pane.business
        readonly property string markTier: mark.length && !isDontKnow && !isBusiness ? mark : ""
        readonly property string ringTier: isDontKnow || isBusiness ? "" : markTier.length ? markTier : (modelData.tier || "")
        readonly property color tint: isBusiness ? Tier.BUSINESS : markTier.length ? Tier.color(pane.tiers, markTier) : Style.red
        readonly property bool current: GridView.isCurrentItem && grid.activeFocus
        readonly property int days: modelData.last_contact ? Tier.daysSince(modelData.last_contact.at, pane.nowMs) : -1
        readonly property string keyLabel: isDontKnow ? "D" : isBusiness ? "B" : markTier.length ? String(Tier.indexOf(pane.tiers, markTier) + 1) : ""
        width: GridView.view ? GridView.view.cellWidth : 0
        height: GridView.view ? GridView.view.cellHeight : 0
        hoverEnabled: true
        Accessible.name: modelData.fn + (mark.length ? ", " + (isDontKnow ? "don't know" : isBusiness ? "business" : Tier.name(pane.tiers, markTier)) : "")
        onClicked: {
            grid.currentIndex = cell.index;
            pane.openPicker(cell, cell.modelData);
        }
        background: Rectangle {
            anchors { fill: parent; margins: GooseMetrics.px(2) }
            radius: GooseMetrics.controlRadius
            color: cell.down ? Style.pressed
                 : cell.mark.length && !cell.isDontKnow ? Qt.rgba(cell.tint.r, cell.tint.g, cell.tint.b, 0.1)
                 : cell.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.05) : "transparent"
            border.width: cell.current ? 2 : cell.mark.length && !cell.isDontKnow ? GooseMetrics.border : 0
            border.color: cell.current ? Style.focus : Qt.rgba(cell.tint.r, cell.tint.g, cell.tint.b, 0.45)
        }
        contentItem: RowLayout {
            spacing: GooseMetrics.px(9)
            ContactMark {
                Layout.leftMargin: GooseMetrics.px(10)
                size: GooseMetrics.px(36)
                name: cell.modelData.fn
                photo: cell.modelData.photo || ""
                kind: cell.isBusiness ? "business" : "person"
                tier: cell.ringTier
                tiers: pane.tiers
                dim: cell.isDontKnow
                forceDashed: cell.isDontKnow
                fontScale: 0.36
                opacity: cell.isDontKnow ? 0.55 : 1
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(1)
                Text {
                    Layout.fillWidth: true
                    text: cell.modelData.fn
                    color: cell.isDontKnow ? Style.subtle : Style.text
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(13.5)
                    font.weight: Font.DemiBold
                    font.strikeout: cell.isDontKnow
                    elide: Text.ElideRight
                }
                // Marked: the mark in words; otherwise (a tier already there, or none) what is known of the last contact.
                RowLayout {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(5)
                    Text {
                        Layout.fillWidth: cell.mark.length > 0
                        visible: cell.mark.length > 0 || cell.ringTier.length > 0
                        text: cell.isDontKnow ? "Don't know" : cell.isBusiness ? "Business" : Tier.name(pane.tiers, cell.ringTier)
                        color: cell.mark.length ? cell.tint : Style.subtle
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(10)
                        font.weight: Font.Bold
                        font.letterSpacing: 0.4
                        font.capitalization: Font.AllUppercase
                        elide: Text.ElideRight
                        Layout.maximumWidth: cell.mark.length > 0 ? GooseMetrics.px(100) : GooseMetrics.px(56)
                    }
                    GooseIcon {
                        visible: cell.days >= 0 && cell.mark.length === 0
                        name: Tier.channelIcon(cell.modelData.last_contact ? cell.modelData.last_contact.channel : "")
                        size: GooseMetrics.px(11)
                        stroke: 2
                        color: Tier.warmth(cell.days) === "hot" ? Style.focus : Style.subtle
                    }
                    Text {
                        visible: cell.days >= 0 && cell.mark.length === 0
                        text: Tier.short(cell.days)
                        color: Tier.warmth(cell.days) === "hot" ? Style.focus : Style.subtle
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(11)
                        font.weight: Font.DemiBold
                    }
                    Item { Layout.fillWidth: true; visible: cell.mark.length === 0 }
                }
            }
            Text {
                Layout.rightMargin: GooseMetrics.px(10)
                visible: cell.keyLabel.length > 0
                text: cell.keyLabel
                color: cell.tint
                font.family: Style.mono
                font.pixelSize: GooseMetrics.px(12)
                font.weight: Font.Bold
            }
        }
    }

    // ---- A tile of the picker and a chip of the legend share what they mean
    readonly property var choices: {
        const found = pane.tiers.map((tier, index) => ({id: tier.slug, key: String(index + 1), index: index}));
        found.push({id: "dk", key: "D", index: -1});
        found.push({id: "biz", key: "B", index: -1});
        return found;
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0
        // Search, sort and the revise toggle.
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(16)
            Layout.rightMargin: GooseMetrics.px(16)
            Layout.topMargin: GooseMetrics.px(2)
            spacing: GooseMetrics.px(12)
            TextField {
                id: search
                objectName: "sweepSearch"
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(38)
                leftPadding: GooseMetrics.px(36)
                placeholderText: "Search " + pane.universe.length + " people"
                placeholderTextColor: Style.subtle
                color: Style.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontBody
                Accessible.name: "Search people to sweep"
                Keys.onDownPressed: pane.focusGrid()
                Keys.onReturnPressed: pane.focusGrid()
                Keys.onEnterPressed: pane.focusGrid()
                Keys.onEscapePressed: pane.focusGrid()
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
            Rectangle {
                id: sortTrack
                objectName: "sweepSort"
                implicitWidth: sortRow.implicitWidth + 2 * GooseMetrics.px(4)
                implicitHeight: GooseMetrics.px(38)
                radius: GooseMetrics.px(11)
                color: "#0E1012"
                border.width: GooseMetrics.border
                border.color: Qt.rgba(0.933, 0.918, 0.894, 0.13)
                Row {
                    id: sortRow
                    x: GooseMetrics.px(4)
                    y: GooseMetrics.px(4)
                    spacing: GooseMetrics.px(2)
                    Repeater {
                        model: [{mode: "name", label: "A–Z"}, {mode: "recent", label: "Last contact"}]
                        delegate: AbstractButton {
                            id: sortButton
                            required property var modelData
                            readonly property bool on: pane.sortMode === modelData.mode
                            objectName: "sweepSort_" + modelData.mode
                            implicitHeight: GooseMetrics.px(30)
                            implicitWidth: sortLabel.implicitWidth + 2 * GooseMetrics.px(14)
                            hoverEnabled: true
                            Accessible.name: "Sort " + modelData.label
                            onClicked: { pane.sortMode = modelData.mode; pane.focusGrid(); }
                            background: Rectangle {
                                radius: GooseMetrics.px(7)
                                color: sortButton.on ? "#262A2E" : sortButton.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.05) : "transparent"
                                border.width: sortButton.on ? GooseMetrics.border : 0
                                border.color: Qt.rgba(0.933, 0.918, 0.894, 0.13)
                            }
                            contentItem: Text {
                                id: sortLabel
                                text: sortButton.modelData.label
                                color: sortButton.on ? Style.text : Style.muted
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.px(13)
                                font.weight: Font.DemiBold
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }
                        }
                    }
                }
            }
            ContactButton {
                objectName: "sweepNames"
                visible: pane.namesCount > 0
                implicitHeight: GooseMetrics.px(38)
                text: "Fix names (" + pane.namesCount + ")"
                iconName: "spell-check"
                Accessible.name: "Fix names: " + pane.namesCount + " names to review"
                onClicked: pane.namesRequested()
            }
            AbstractButton {
                id: includeToggle
                objectName: "sweepInclude"
                implicitHeight: GooseMetrics.px(38)
                implicitWidth: includeRow.implicitWidth + GooseMetrics.px(8)
                hoverEnabled: true
                onClicked: { pane.includeTiered = !pane.includeTiered; pane.focusGrid(); }
                Accessible.name: "Include people with a tier"
                contentItem: Row {
                    id: includeRow
                    spacing: GooseMetrics.px(9)
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: GooseMetrics.px(34)
                        height: GooseMetrics.px(20)
                        radius: height / 2
                        color: pane.includeTiered ? Style.accent : "#1F2326"
                        border.width: GooseMetrics.border
                        border.color: includeToggle.visualFocus ? Style.text : Qt.rgba(0.933, 0.918, 0.894, 0.13)
                        Rectangle {
                            y: GooseMetrics.px(2)
                            x: pane.includeTiered ? parent.width - width - GooseMetrics.px(2) : GooseMetrics.px(2)
                            width: GooseMetrics.px(16)
                            height: width
                            radius: width / 2
                            color: pane.includeTiered ? "#1A0F08" : Style.muted
                            Behavior on x { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
                        }
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Include people with a tier"
                        color: includeToggle.hovered ? Style.text : Style.muted
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontSmall
                        font.weight: Font.DemiBold
                    }
                }
            }
        }
        // The keys, in the tiers' colours; hovering one says what the tier means.
        Flow {
            id: legend
            objectName: "sweepLegend"
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(16)
            Layout.rightMargin: GooseMetrics.px(16)
            Layout.topMargin: GooseMetrics.px(10)
            spacing: GooseMetrics.px(4)
            Repeater {
                model: pane.choices
                delegate: Item {
                    id: chip
                    required property var modelData
                    readonly property bool isTier: modelData.index >= 0
                    readonly property color tint: isTier ? Tier.colorAt(pane.tiers, modelData.index) : modelData.id === "biz" ? Tier.BUSINESS : Style.red
                    implicitHeight: GooseMetrics.px(26)
                    implicitWidth: chipRow.implicitWidth + 2 * GooseMetrics.px(7)
                    Rectangle {
                        anchors.fill: parent
                        radius: GooseMetrics.px(7)
                        color: chipArea.containsMouse ? Qt.rgba(0.933, 0.918, 0.894, 0.06) : "transparent"
                    }
                    Row {
                        id: chipRow
                        anchors.centerIn: parent
                        spacing: GooseMetrics.px(5)
                        TierRing {
                            visible: chip.isTier
                            anchors.verticalCenter: parent.verticalCenter
                            size: GooseMetrics.px(16)
                            thickness: GooseMetrics.px(2.5)
                            segments: pane.tiers.length
                            level: Tier.level(pane.tiers, chip.modelData.id)
                            color: chip.tint
                        }
                        BuildingIcon {
                            visible: chip.modelData.id === "biz"
                            anchors.verticalCenter: parent.verticalCenter
                            size: GooseMetrics.px(14)
                            color: Tier.BUSINESS
                        }
                        GooseIcon {
                            visible: chip.modelData.id === "dk"
                            anchors.verticalCenter: parent.verticalCenter
                            name: "archive"
                            size: GooseMetrics.px(14)
                            stroke: 1.9
                            color: Style.red
                        }
                        KeyCap {
                            anchors.verticalCenter: parent.verticalCenter
                            label: chip.modelData.key
                            implicitHeight: GooseMetrics.px(17)
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: pane.labelOf(chip.modelData.id)
                            color: chipArea.containsMouse ? Style.text : Style.muted
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.px(11.5)
                            font.weight: Font.DemiBold
                        }
                    }
                    MouseArea {
                        id: chipArea
                        anchors.fill: parent
                        hoverEnabled: true
                        onContainsMouseChanged: {
                            if (containsMouse) pane.hoverId = chip.modelData.id;
                            else if (pane.hoverId === chip.modelData.id) pane.hoverId = "";
                        }
                    }
                }
            }
        }
        Text {
            objectName: "sweepPrinciple"
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(18)
            Layout.rightMargin: GooseMetrics.px(18)
            Layout.topMargin: GooseMetrics.px(2)
            text: Tier.PRINCIPLE
            color: Style.focus
            font.family: Style.font
            font.pixelSize: GooseMetrics.fontSmall
            font.weight: Font.DemiBold
            elide: Text.ElideRight
        }
        Text {
            objectName: "sweepDescription"
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(18)
            Layout.rightMargin: GooseMetrics.px(18)
            Layout.topMargin: GooseMetrics.px(4)
            Layout.preferredHeight: GooseMetrics.px(18)
            textFormat: Text.StyledText
            text: pane.hoverId.length && !pane.pickerOpen
                ? "<b>" + pane.labelOf(pane.hoverId).replace(/&/g, "&amp;").replace(/</g, "&lt;") + "</b> "
                    + pane.describe(pane.hoverId).replace(/&/g, "&amp;").replace(/</g, "&lt;")
                : "Arrow keys move, 1 to " + pane.tiers.length + " set a tier and move on, D don't know, B business, 0 clears, Enter or a click opens the picker."
            color: pane.hoverId.length && !pane.pickerOpen ? Style.muted : Style.subtle
            font.family: Style.font
            font.pixelSize: GooseMetrics.fontSmall
            elide: Text.ElideRight
            verticalAlignment: Text.AlignVCenter
        }
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.topMargin: GooseMetrics.px(4)
            Layout.leftMargin: GooseMetrics.px(10)
            Layout.rightMargin: GooseMetrics.px(10)
            GridView {
                id: grid
                objectName: "sweepGrid"
                anchors.fill: parent
                clip: true
                model: pane.shown
                keyNavigationEnabled: true
                boundsBehavior: Flickable.StopAtBounds
                cellWidth: Math.floor(width / pane.columns)
                cellHeight: GooseMetrics.px(58)
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: GooseMetrics.px(6) }
                Keys.onPressed: event => {
                    const value = pane.markFor(event);
                    if (value !== null) {
                        pane.markCurrent(value);
                        event.accepted = true;
                    } else if (event.key === Qt.Key_Slash) {
                        pane.focusSearch();
                        event.accepted = true;
                    } else if ((event.modifiers & Qt.ControlModifier) && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) {
                        pane.openSheet();
                        event.accepted = true;
                    }
                }
                Keys.onReturnPressed: event => { const item = grid.currentItem; const entry = pane.currentEntry(); if (item && entry) pane.openPicker(item, entry); }
                Keys.onEnterPressed: event => { const item = grid.currentItem; const entry = pane.currentEntry(); if (item && entry) pane.openPicker(item, entry); }
                Keys.onSpacePressed: event => { const item = grid.currentItem; const entry = pane.currentEntry(); if (item && entry) pane.openPicker(item, entry); }
                delegate: Cell {}
            }
            Text {
                anchors.centerIn: parent
                width: parent.width - 2 * GooseMetrics.px(40)
                visible: pane.shown.length === 0
                text: pane.filter.trim().length ? "Nobody matches this search."
                    : pane.universe.length === 0 ? (pane.resultLine.length ? "That's everyone: nobody is left without a tier." : "Everyone has a tier.")
                        + " Turn on \"Include people with a tier\" to revise them."
                    : ""
                color: Style.muted
                font.family: Style.font
                font.pixelSize: GooseMetrics.fontBody
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }
        }
        // The bottom bar: live counts, the last sweep's result with Undo, and the two ways to apply.
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: GooseMetrics.px(62)
            color: "transparent"
            Rectangle { width: parent.width; height: GooseMetrics.border; color: Qt.rgba(0.933, 0.918, 0.894, 0.075) }
            RowLayout {
                anchors { fill: parent; leftMargin: GooseMetrics.px(16); rightMargin: GooseMetrics.px(16) }
                spacing: GooseMetrics.px(12)
                Text {
                    objectName: "sweepCounts"
                    text: pane.markedCount + " marked · " + pane.unmarkedCount + " unmarked"
                    color: Style.text
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontBody
                    font.weight: Font.Bold
                }
                AbstractButton {
                    id: clearLink
                    objectName: "sweepClear"
                    visible: pane.markedCount > 0
                    hoverEnabled: true
                    implicitHeight: GooseMetrics.px(26)
                    implicitWidth: clearText.implicitWidth + GooseMetrics.px(12)
                    onClicked: { pane.clearMarks(); pane.focusGrid(); }
                    contentItem: Text {
                        id: clearText
                        text: "Clear marks"
                        color: clearLink.hovered ? Style.text : Style.muted
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontSmall
                        font.weight: Font.DemiBold
                        verticalAlignment: Text.AlignVCenter
                        horizontalAlignment: Text.AlignHCenter
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(8)
                    visible: pane.resultLine.length > 0
                    Text {
                        objectName: "sweepResult"
                        Layout.fillWidth: true
                        text: pane.resultLine
                        color: pane.resultFailed ? Style.red : Style.green
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.fontSmall
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }
                    ContactButton {
                        id: undoButton
                        objectName: "sweepUndo"
                        visible: pane.canUndo
                        text: "Undo sweep"
                        iconName: "undo-2"
                        enabled: !pane.busy
                        onClicked: { pane.undoRequested(); pane.focusGrid(); }
                    }
                }
                Item { Layout.fillWidth: true; visible: pane.resultLine.length === 0 }
                ContactButton {
                    id: markedButton
                    objectName: "sweepApplyMarked"
                    text: "Apply marked only"
                    enabled: pane.markedCount > 0 && !pane.busy
                    onClicked: pane.apply(false)
                }
                ContactButton {
                    id: finishButton
                    objectName: "sweepFinish"
                    text: pane.busy ? "Applying…" : "Finish sweep"
                    primary: true
                    enabled: pane.universe.length > 0 && !pane.busy
                    onClicked: pane.openSheet()
                }
            }
        }
    }

    // ---- The picker: seven rings with their names, plus D and B; hovering one says what it means.
    Item {
        id: pickerLayer
        objectName: "sweepPickerLayer"
        anchors.fill: parent
        visible: pane.pickerOpen
        z: 20
        MouseArea { anchors.fill: parent; onClicked: pane.closePicker() }
        FocusScope {
            id: picker
            objectName: "sweepPicker"
            x: pane.pickerX
            y: pane.pickerY
            width: GooseMetrics.px(352)
            implicitHeight: pickerColumn.implicitHeight + 2 * GooseMetrics.px(12)
            height: implicitHeight
            Keys.onPressed: event => {
                const value = pane.markFor(event);
                if (value !== null) { pane.pick(value); event.accepted = true; }
                else if (event.key === Qt.Key_Escape) { pane.closePicker(); event.accepted = true; }
            }
            Rectangle {
                anchors.fill: parent
                radius: GooseMetrics.cardRadius
                color: Style.overlay
                border.width: GooseMetrics.border
                border.color: Qt.rgba(0.933, 0.918, 0.894, 0.2)
            }
            MouseArea { anchors.fill: parent }
            ColumnLayout {
                id: pickerColumn
                anchors { fill: parent; margins: GooseMetrics.px(12) }
                spacing: GooseMetrics.px(8)
                RowLayout {
                    Layout.fillWidth: true
                    Text {
                        Layout.fillWidth: true
                        text: pane.pickerContact ? pane.pickerContact.fn : ""
                        color: Style.text
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(15)
                        font.weight: Font.Bold
                        elide: Text.ElideRight
                    }
                    AbstractButton {
                        id: pickerClear
                        objectName: "sweepPickerClear"
                        visible: pane.pickerUid.length > 0 && pane.marks[pane.pickerUid] !== undefined
                        hoverEnabled: true
                        implicitHeight: GooseMetrics.px(24)
                        implicitWidth: clearPickerRow.implicitWidth + GooseMetrics.px(12)
                        onClicked: pane.pick("")
                        contentItem: Row {
                            id: clearPickerRow
                            spacing: GooseMetrics.px(5)
                            anchors.centerIn: parent
                            Text { anchors.verticalCenter: parent.verticalCenter; text: "Clear"; color: pickerClear.hovered ? Style.text : Style.muted; font.family: Style.font; font.pixelSize: GooseMetrics.fontSmall; font.weight: Font.DemiBold }
                            KeyCap { anchors.verticalCenter: parent.verticalCenter; label: "0"; implicitHeight: GooseMetrics.px(17) }
                        }
                    }
                }
                Grid {
                    Layout.alignment: Qt.AlignHCenter
                    columns: 3
                    spacing: GooseMetrics.px(6)
                    Repeater {
                        id: pickerTiles
                        model: pane.choices
                        delegate: AbstractButton {
                            id: tile
                            required property var modelData
                            readonly property bool isTier: modelData.index >= 0
                            readonly property color tint: isTier ? Tier.colorAt(pane.tiers, modelData.index) : modelData.id === "biz" ? Tier.BUSINESS : Style.red
                            readonly property bool on: (pane.marks[pane.pickerUid] === undefined ? "" : pane.marks[pane.pickerUid]) === (isTier ? modelData.id : modelData.id === "dk" ? pane.dontKnow : pane.business)
                            objectName: "sweepPick_" + modelData.id
                            width: GooseMetrics.px(104)
                            height: GooseMetrics.px(78)
                            hoverEnabled: true
                            Accessible.name: pane.labelOf(modelData.id) + ", key " + modelData.key
                            onHoveredChanged: {
                                if (hovered) pane.hoverId = modelData.id;
                                else if (pane.hoverId === modelData.id) pane.hoverId = "";
                            }
                            onClicked: pane.pick(isTier ? modelData.id : modelData.id === "dk" ? pane.dontKnow : pane.business)
                            background: Rectangle {
                                radius: GooseMetrics.controlRadius
                                color: tile.on ? Qt.rgba(tile.tint.r, tile.tint.g, tile.tint.b, 0.12) : tile.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.06) : "transparent"
                                border.width: tile.on ? 1.5 : GooseMetrics.border
                                border.color: tile.on ? tile.tint : Qt.rgba(0.933, 0.918, 0.894, 0.075)
                            }
                            contentItem: ColumnLayout {
                                spacing: GooseMetrics.px(3)
                                Item {
                                    Layout.alignment: Qt.AlignHCenter
                                    Layout.topMargin: GooseMetrics.px(6)
                                    implicitWidth: GooseMetrics.px(30)
                                    implicitHeight: GooseMetrics.px(30)
                                    TierRing {
                                        visible: tile.isTier
                                        anchors.fill: parent
                                        size: GooseMetrics.px(30)
                                        thickness: GooseMetrics.px(4)
                                        segments: pane.tiers.length
                                        level: Tier.level(pane.tiers, tile.modelData.id)
                                        color: tile.tint
                                    }
                                    TierRing {
                                        visible: tile.modelData.id === "dk"
                                        anchors.fill: parent
                                        size: GooseMetrics.px(30)
                                        thickness: GooseMetrics.px(4)
                                        dashed: true
                                        GooseIcon { anchors.centerIn: parent; name: "archive"; size: GooseMetrics.px(11); stroke: 2; color: Style.red }
                                    }
                                    BizTile { visible: tile.modelData.id === "biz"; anchors.fill: parent; size: GooseMetrics.px(30) }
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: pane.labelOf(tile.modelData.id)
                                    color: tile.on ? tile.tint : Style.text
                                    font.family: Style.font
                                    font.pixelSize: GooseMetrics.px(11.5)
                                    font.weight: Font.DemiBold
                                    horizontalAlignment: Text.AlignHCenter
                                    wrapMode: Text.WordWrap
                                    maximumLineCount: 2
                                    elide: Text.ElideRight
                                }
                            }
                            KeyCap {
                                x: parent.width - width - GooseMetrics.px(5)
                                y: GooseMetrics.px(5)
                                label: tile.modelData.key
                                implicitHeight: GooseMetrics.px(17)
                            }
                        }
                    }
                }
                Text {
                    objectName: "sweepPickerDescription"
                    Layout.fillWidth: true
                    Layout.preferredHeight: Math.ceil(font.pixelSize * 1.3) * 2
                    textFormat: Text.StyledText
                    text: pane.hoverId.length
                        ? "<b>" + pane.labelOf(pane.hoverId).replace(/&/g, "&amp;").replace(/</g, "&lt;") + "</b> "
                            + pane.describe(pane.hoverId).replace(/&/g, "&amp;").replace(/</g, "&lt;")
                        : "Hover a ring to see what it means."
                    color: Style.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontSmall
                    wrapMode: Text.WordWrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }
            }
        }
    }

    // ---- The confirm sheet
    Item {
        id: sheetLayer
        objectName: "sweepSheetLayer"
        anchors.fill: parent
        visible: pane.sheetOpen
        z: 30
        Rectangle { anchors.fill: parent; color: Qt.rgba(0.02, 0.02, 0.03, 0.6) }
        MouseArea { anchors.fill: parent; onClicked: pane.closeSheet() }
        FocusScope {
            id: sheet
            objectName: "sweepSheet"
            anchors.centerIn: parent
            width: GooseMetrics.px(520)
            height: sheetColumn.implicitHeight + 2 * GooseMetrics.px(20)
            Keys.onReturnPressed: pane.apply(true)
            Keys.onEnterPressed: pane.apply(true)
            Keys.onEscapePressed: pane.closeSheet()
            Rectangle {
                anchors.fill: parent
                radius: GooseMetrics.px(14)
                color: Style.overlay
                border.width: GooseMetrics.border
                border.color: Qt.rgba(0.933, 0.918, 0.894, 0.2)
            }
            MouseArea { anchors.fill: parent }
            ColumnLayout {
                id: sheetColumn
                anchors { fill: parent; margins: GooseMetrics.px(20) }
                spacing: GooseMetrics.px(12)
                Text {
                    text: "Finish sweep"
                    color: Style.text
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(20)
                    font.weight: Font.Bold
                    font.letterSpacing: -0.4
                }
                Panel {
                    Layout.fillWidth: true
                    implicitHeight: markedBlock.implicitHeight + 2 * GooseMetrics.px(12)
                    ColumnLayout {
                        id: markedBlock
                        anchors { fill: parent; margins: GooseMetrics.px(12) }
                        spacing: GooseMetrics.px(4)
                        RowLayout {
                            Layout.fillWidth: true
                            MonoLabel { text: "Marked"; Layout.fillWidth: true }
                            MonoLabel { text: pane.tally.marked + (pane.tally.marked === 1 ? " person" : " people") }
                        }
                        Text {
                            objectName: "sweepSheetMarked"
                            Layout.fillWidth: true
                            text: "Marked: apply your choices."
                            color: Style.text
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontBody
                            wrapMode: Text.WordWrap
                        }
                        Text {
                            Layout.fillWidth: true
                            visible: pane.tally.marked > 0
                            text: {
                                const parts = [];
                                for (const tier of pane.tiers) if (pane.tally.tiers[tier.slug]) parts.push(pane.tally.tiers[tier.slug] + " " + tier.name);
                                if (pane.tally.business) parts.push(pane.tally.business + " Business");
                                if (pane.tally.dontKnow) parts.push(pane.tally.dontKnow + " Don't know (archived)");
                                return parts.join(" · ");
                            }
                            color: Style.subtle
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontSmall
                            wrapMode: Text.WordWrap
                        }
                    }
                }
                Panel {
                    Layout.fillWidth: true
                    implicitHeight: unmarkedBlock.implicitHeight + 2 * GooseMetrics.px(12)
                    ColumnLayout {
                        id: unmarkedBlock
                        anchors { fill: parent; margins: GooseMetrics.px(12) }
                        spacing: GooseMetrics.px(4)
                        RowLayout {
                            Layout.fillWidth: true
                            MonoLabel { text: "Unmarked"; Layout.fillWidth: true }
                            MonoLabel { text: (pane.tally.recent + pane.tally.older) + ((pane.tally.recent + pane.tally.older) === 1 ? " person" : " people") }
                        }
                        Text {
                            objectName: "sweepSheetUnmarked"
                            Layout.fillWidth: true
                            text: "Unmarked: " + Tier.name(pane.tiers, pane.defaults.recent) + (pane.defaultRule === "days"
                                    ? " if any contact in " + pane.recentPhrase : " if you've ever been in touch")
                                + " (" + pane.tally.recent + (pane.tally.recent === 1 ? " person" : " people") + "), otherwise "
                                + Tier.name(pane.tiers, pane.defaults.older) + " (" + pane.tally.older + (pane.tally.older === 1 ? " person" : " people") + ")."
                            color: Style.text
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontBody
                            wrapMode: Text.WordWrap
                        }
                        Text {
                            objectName: "sweepSheetKeep"
                            Layout.fillWidth: true
                            visible: pane.tally.keep > 0
                            text: pane.tally.keep + (pane.tally.keep === 1 ? " unmarked person already has a tier and keeps it." : " unmarked people already have a tier and keep it.")
                            color: Style.subtle
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.fontSmall
                            wrapMode: Text.WordWrap
                        }
                    }
                }
                Text {
                    Layout.fillWidth: true
                    text: "Everything is written in one go after a snapshot of your contacts, and \"Undo sweep\" takes all of it back."
                    color: Style.subtle
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.fontSmall
                    wrapMode: Text.WordWrap
                }
                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: GooseMetrics.px(4)
                    spacing: GooseMetrics.px(10)
                    Item { Layout.fillWidth: true }
                    ContactButton { objectName: "sweepSheetCancel"; text: "Cancel"; onClicked: pane.closeSheet() }
                    ContactButton { objectName: "sweepSheetConfirm"; text: "Finish sweep"; primary: true; onClicked: pane.apply(true) }
                }
            }
        }
    }
}
