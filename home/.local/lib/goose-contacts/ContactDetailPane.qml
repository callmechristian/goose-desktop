pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "ContactText.js" as Words
import "Tier.js" as Tier
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person
import "PStyle.js" as P
import "ItemTools.js" as Tools
import "WorldLogic.js" as World
import "TimelineLogic.js" as TimelineLogic
import "GaggleLink.js" as GaggleLink

// The profile of one contact (CONTACTS-HUB.md 10, 11): the hero (Rings avatar, name, flags, languages, photos, the knowledge
// sunburst), the vitals strip, then one panel per area of life -- relationships, life chips, reach, work, about, gift board,
// ledger, next time, log, custom fields -- and under them the tier selector and the activity of your own channels. Every
// unknown is a dashed ghost whose "+ Add" opens the matching picker as a sheet, without going through the whole editor.
// Narrow (phone-width) windows show the panels as one-line rows with a preview and a chevron; a tap expands one.
// The life timeline (LifeTimeline.qml), the relationship graph (RelationGraph.qml, inside the Relationships panel) and the world
// map (WorldMap.qml) are the visual panels; their data comes from the backend's timeline, graph and world-map ops.
Item {
    id: pane
    property var contact: null
    property var activity: []
    property var monthly: []
    property var summary: null          // the list row of this contact (tier, kind, last_contact)
    property var tiers: []
    property var contacts: []           // the list rows of all contacts (the relation picker)
    property var store: null            // the contacts store: quick capture asks it for profile-apply, capture-undo and dictation
    property var schema: ({sections: [], fields: [], vocab: {}, known_total: 0, reference: {countries: [], languages: []}, custom_templates: []})
    property var timeline: null         // op timeline: lanes of spans and marks
    property var graph: null            // op graph: nodes and edges of the relations
    property var worldMap: null         // op world-map: country shapes (read once)
    property string timelineZoom: "all" // "all" | "5y"
    readonly property var knownKeys: contact && contact.profile ? contact.profile.known.keys : []
    readonly property int knownCount: contact && contact.profile ? contact.profile.known.n : 0
    readonly property int knownTotal: contact && contact.profile ? contact.profile.known.m : 0
    property bool busy: false
    property string mutationError: ""
    property real nowMs: Date.now()
    property real loadedMs: Date.now()
    signal editRequested()
    signal deleteRequested()
    signal messageRequested(var personIds)     // the Message button: the Gaggle people the card's origins name
    signal tierRequested(string slug)
    signal addRequested(string key)            // a core field's Add (name, job, website, note): the editor, at that field
    signal contactRequested(string uid)        // a relation: that contact's profile
    signal profileDecided(var items)           // suggestion chips: [{id, accept: true} | {id, dismiss: true}]
    signal fieldSaveRequested(var fields)      // a sheet's Save: {fieldKey: value, ...} for the open contact
    signal photoAddRequested()
    signal photoRemoveRequested(int index)
    signal templateSaveRequested(var template)
    signal templateDeleteRequested(string name)

    readonly property bool compact: width < GooseMetrics.px(700)
    readonly property string kind: contact ? contact.kind || "person" : "person"
    readonly property string tier: contact ? contact.tier || "" : ""
    readonly property int tierCount: Tier.segments(tiers)
    readonly property int tierIndex: Tier.indexOf(tiers, tier)
    readonly property color tierColor: Tier.color(tiers, tier)
    property string hoverSlug: ""       // the tier button under the pointer ("" for none)
    readonly property string describedSlug: hoverSlug.length ? hoverSlug : tier
    readonly property string tierDescription: Tier.describe(tiers, describedSlug)
    readonly property string businessLine: contact ? [contact.title, contact.org].filter(part => part && part.length).join(" · ") : ""
    readonly property var lastContact: {
        let best = null;
        for (const row of activity) {
            if (row.last_at && (best === null || row.last_at > best.at)) best = {channel: row.channel, at: row.last_at};
        }
        if (best === null && summary && summary.last_contact) best = summary.last_contact;
        return best;
    }
    readonly property int lastDays: lastContact ? Tier.daysSince(lastContact.at, nowMs) : -1
    readonly property var bars: Tier.monthBars(monthly, nowMs)
    readonly property int barMax: Math.max(1, ...bars.map(bar => bar.total))
    readonly property bool hasMonths: bars.some(bar => bar.total > 0)
    readonly property var profile: contact && contact.profile ? contact.profile : ({})
    readonly property var clock: Person.localClock(profile.derived ? profile.derived.local_time : null, nowMs - loadedMs)
    readonly property bool person: kind !== "business"
    // The Messenger people of this contact (its gaggle:<digits> origins): the Message button shows only when there is one.
    readonly property var gaggleIds: GaggleLink.personIds(contact ? contact.origins : [])

    onContactChanged: {
        nowMs = Date.now();
        loadedMs = nowMs;
    }
    // "Paste what you found": the quick capture box takes the text, tagged with where it came from.
    function captureFrom(source, text): void {
        capture.startFrom(source, text);
        const item = Tools.find(pane, "quickCapture");
        if (item && item.visible) {
            const target = Math.max(0, item.mapToItem(scroll.contentItem.contentItem, 0, 0).y - GooseMetrics.px(12));
            scrollAnim.to = Math.min(target, Math.max(0, scroll.contentItem.contentHeight - scroll.height));
            scrollAnim.restart();
        }
    }
    Timer { interval: 30000; running: pane.contact !== null; repeat: true; onTriggered: pane.nowMs = Date.now() }

    function pipsOf(panel) { return Person.pips(Person.fieldsOfPanel(schema, panel), knownKeys); }
    function fieldOf(key) { return Person.fieldOf(schema, key); }
    // A ghost's "+ Add", a chip, a card: that field's picker as a sheet (core fields go to the editor).
    function openField(key, hint): void {
        const field = fieldOf(key);
        if (!field || !contact) return;
        if ((field.core && key !== "birthday") || field.editor === "editor") { addRequested(key); return; }
        sheet.openFor(field, hint || "");
    }
    // The panel a slice of the sunburst leads to.
    readonly property var sectionPanel: ({identity: "about", relationship: "relations", work: "work", life: "life", reach: "reach", notes: "gifts"})
    function jumpTo(panelKey): void {
        const item = Tools.find(pane, "panel_" + panelKey);
        if (!item || !item.visible) return;
        const target = Math.max(0, item.mapToItem(scroll.contentItem.contentItem, 0, 0).y - GooseMetrics.px(12));
        scrollAnim.to = Math.min(target, Math.max(0, scroll.contentItem.contentHeight - scroll.height));
        scrollAnim.restart();
        item.flash();
    }
    function sliceClicked(slice): void {
        if (slice.kind === "section") { jumpTo(sectionPanel[slice.section] || "about"); return; }
        const panelKey = slice.panel;
        if (panelKey === "hero" || panelKey === "vitals") { scrollAnim.to = 0; scrollAnim.restart(); if (!slice.known) openField(slice.key, ""); return; }
        jumpTo(panelKey === "facts" || panelKey === "note" ? "notes" : panelKey);
    }
    NumberAnimation { id: scrollAnim; target: scroll.contentItem; property: "contentY"; duration: 320; easing.type: Easing.OutCubic }

    // Test hooks (IPC profileRect / profileDump / profileScroll): where a named part is in the window, the view as JSON, scrolling.
    // Parts: name, meter (the sunburst), sunburst, add_<key>, panel_<key>, vital_<name>, accept_<id>, dismiss_<id>, relation_<kind>,
    // gift_<n>, ledgerEntry_<n>, logEntry_<n>, sheet, sheet_<part>.
    function partRect(name): string {
        let item = Tools.find(pane, name);
        if (!item && name === "name") item = Tools.find(pane, "detailName");
        if (!item && name === "meter") item = Tools.find(pane, "sunburst");
        if (!item) return capture.partRect(name);          // the place picker of quick capture lives in a popup
        return Tools.rect(item);
    }
    function dump(): string {
        const panels = Tools.findAll(pane, "panel_").map(item => ({key: item.panelKey, visible: item.visible, open: item.open, known: item.known, total: item.total,
            y: Math.round(item.mapToItem(scroll.contentItem.contentItem, 0, 0).y), h: Math.round(item.height)}));
        const center = Tools.find(pane, "sunburstCenter");
        const vitals = {};
        for (const key of ["clockText", "birthdayDays", "namedayDays", "sinceYears", "lastSeenValue"]) {
            const item = Tools.find(pane, key);
            vitals[key] = item ? item.text || item.value : null;
        }
        return JSON.stringify({name: pane.contact ? pane.contact.fn : "", known: pane.knownCount + " of " + pane.knownTotal, compact: pane.compact,
            sunburst: center ? center.text : "", capture: JSON.parse(capture.dump()),
            business: businessBody.visible ? businessBody.dump() : null, vitals: vitals, panels: panels, timeline: tlView.dump(), graph: graphDump(), world: worldView.dump(), sheet: sheet.visible ? {key: sheet.field ? sheet.field.key : "", hint: sheet.hint} : null,
            scroll: scroll.contentItem.contentY, height: scroll.contentItem.contentHeight});
    }
    function scrollTo(y): void { scroll.contentItem.contentY = y; }
    // Test hooks (IPC messageButton / messageClick): the Message button's state as JSON, and a click on it as a user would make it.
    function messageState(): string {
        return JSON.stringify({visible: messageButton.visible, enabled: messageButton.enabled, text: messageButton.text, icon: messageButton.iconName,
            primary: messageButton.primary, editPrimary: editButton.primary, name: messageButton.Accessible.name, ids: pane.gaggleIds});
    }
    function messageClick(): bool {
        if (!messageButton.visible || !messageButton.enabled) return false;
        messageButton.clicked();
        return true;
    }
    function openSheet(key, hint): bool { openField(key, hint); return sheet.visible; }
    function sheetDump(): string { return sheet.dump(); }
    function sheetPart(name): string { return sheet.partRect(name); }
    function closeSheet(): void { sheet.close(); }
    // The world map: a click on a country cycles visited / wish list / none, or opens the picker for where they live and are from.
    function worldClicked(code): void {
        const next = World.cycleTravel(contact && contact.travel ? contact.travel : [], code, World.roles(profile));
        if (next === null) { openField("country", ""); return; }
        fieldSaveRequested({travel: next});
    }
    // The three layers of the map: where they live, where they have been, where they want to go.
    function worldKnown(): int {
        const lives = (profile.countries || []).some(item => item.role === "home");
        const been = (profile.travel || []).some(item => item.role === "visited");
        const wish = (profile.travel || []).some(item => item.role === "wish");
        return (lives ? 1 : 0) + (been ? 1 : 0) + (wish ? 1 : 0);
    }
    function worldFlags(): var {
        const codes = [];
        for (const item of (profile.countries || [])) if (codes.indexOf(item.code) < 0) codes.push(item.code);
        for (const item of (profile.travel || [])) if (item.role === "visited" && codes.indexOf(item.code) < 0) codes.push(item.code);
        return codes.slice(0, 6).map(code => Person.flagOf(code)).filter(flag => flag.length);
    }
    function graphDump(): var { const item = Tools.find(pane, "relationGraph"); return item ? item.dump() : null; }
    function hoverSlice(key): bool { const burst = Tools.find(pane, "sunburst"); return burst ? burst.hoverKey(key) : false; }

    component Dot: Rectangle {
        id: dot
        property int days: -1
        property real size: GooseMetrics.px(9)
        width: size
        height: size
        radius: size / 2
        color: Style.green
        opacity: Math.max(0.1, Tier.recency(days))
    }

    Text {
        anchors.centerIn: parent
        visible: pane.contact === null
        text: "Select a contact, or press N for a new one."
        color: Style.muted
        font.family: Style.font
        font.pixelSize: GooseMetrics.fontBody
    }
    ColumnLayout {
        anchors.fill: parent
        visible: pane.contact !== null
        spacing: 0
        ScrollView {
            id: scroll
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentWidth: availableWidth
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            ColumnLayout {
                id: page
                width: scroll.availableWidth
                spacing: GooseMetrics.px(pane.compact ? 8 : 16)
                // the page padding is a spacer pair so the panels keep their own widths
                Item { Layout.preferredHeight: GooseMetrics.px(2) }
                ColumnLayout {
                    id: content
                    Layout.fillWidth: true
                    Layout.leftMargin: GooseMetrics.px(pane.compact ? 14 : 24)
                    Layout.rightMargin: GooseMetrics.px(pane.compact ? 14 : 24)
                    spacing: GooseMetrics.px(pane.compact ? 8 : 16)

                    ProfileHero {
                        Layout.fillWidth: true
                        contact: pane.contact
                        schema: pane.schema
                        tiers: pane.tiers
                        compact: pane.compact
                        nowMs: pane.nowMs
                        onFieldRequested: (key, tab) => pane.openField(key, tab)
                        onSliceClicked: slice => pane.sliceClicked(slice)
                        onDecided: items => pane.profileDecided(items)
                        onPhotoAddRequested: pane.photoAddRequested()
                    }
                    SectionPanel {
                        panelKey: "business"; compactLabel: "Company"; label: "Company"; iconName: "building"
                        visible: !pane.person
                        actionText: "Edit"; actionIcon: "pencil"
                        compact: pane.compact
                        known: 0; total: 0
                        onActionClicked: pane.openField("legal_name", "")
                        preview: Component { Text { text: pane.companyLine(); color: pane.companyLine().length ? P.muted : P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); elide: Text.ElideRight; width: parent ? parent.width : implicitWidth } }
                        BusinessBody {
                            id: businessBody
                            Layout.fillWidth: true
                            contact: pane.contact; schema: pane.schema; nowMs: pane.nowMs; compact: pane.compact
                            onFieldRequested: (key, tab) => pane.openField(key, tab)
                        }
                    }
                    VitalsStrip {
                        Layout.fillWidth: true
                        visible: pane.person
                        contact: pane.contact
                        compact: pane.compact
                        nowMs: pane.nowMs
                        elapsedMs: pane.nowMs - pane.loadedMs
                        onFieldRequested: (key, tab) => pane.openField(key, tab)
                        onDecided: items => pane.profileDecided(items)
                    }
                    QuickCapture {
                        id: capture
                        contact: pane.contact
                        schema: pane.schema
                        store: pane.store
                        compact: pane.compact
                    }
                    // The life timeline sits below the capture box: between it and the panels.
                    SectionPanel {
                        id: timelinePanel
                        panelKey: "timeline"; compactLabel: "Timeline"; label: "Life timeline"; iconName: "rotate-ccw-clock"
                        visible: pane.person
                        compact: pane.compact
                        known: pane.timeline ? pane.timeline.known.n : 0; total: pane.timeline ? pane.timeline.known.m : 7
                        headerContent: [
                            ZoomButton { objectName: "tlZoom5"; label: "5 y"; icon: "zoom-in"; active: pane.timelineZoom === "5y"; onClicked: pane.timelineZoom = "5y" },
                            ZoomButton { objectName: "tlZoomAll"; label: "All"; icon: "zoom-out"; active: pane.timelineZoom === "all"; onClicked: pane.timelineZoom = "all" }
                        ]
                        preview: Component {
                            Item {
                                width: GooseMetrics.px(150); height: GooseMetrics.px(18)
                                Rectangle { anchors.verticalCenter: parent.verticalCenter; x: 4; width: parent.width - 8; height: 2; radius: 1; color: P.accent; opacity: 0.55 }
                                Repeater {
                                    model: TimelineLogic.strip(pane.timeline, 6)
                                    delegate: Rectangle {
                                        required property var modelData
                                        x: 4 + modelData.at * (parent.width - 8) - width / 2; anchors.verticalCenter: parent.verticalCenter
                                        width: GooseMetrics.px(9); height: width; radius: width / 2
                                        color: "#121517"; border.width: 2; border.color: modelData.lane === "with" ? P.accent : modelData.lane === "places" ? "#F2803A" : modelData.lane === "study" ? "#86B5AE" : "#E9C75F"
                                    }
                                }
                            }
                        }
                        Row {
                            visible: pane.compact
                            spacing: GooseMetrics.px(6)
                            ZoomButton { label: "5 y"; icon: "zoom-in"; active: pane.timelineZoom === "5y"; onClicked: pane.timelineZoom = "5y" }
                            ZoomButton { label: "All"; icon: "zoom-out"; active: pane.timelineZoom === "all"; onClicked: pane.timelineZoom = "all" }
                        }
                        LifeTimeline {
                            id: tlView
                            Layout.fillWidth: true
                            Layout.preferredHeight: implicitHeight
                            timeline: pane.timeline
                            compact: pane.compact
                            zoom: pane.timelineZoom
                            nowMs: pane.nowMs
                            onFieldRequested: (key, tab) => pane.openField(key, tab)
                        }
                    }

                    GridLayout {
                        Layout.fillWidth: true
                        visible: pane.person
                        columns: pane.compact ? 1 : 2
                        columnSpacing: GooseMetrics.px(16)
                        rowSpacing: GooseMetrics.px(pane.compact ? 8 : 16)
                        SectionPanel {
                            id: relationsPanel
                            panelKey: "relations"; compactLabel: "Relations"; label: "Relationships"; iconName: "network"
                            actionText: "Relation"
                            compact: pane.compact
                            known: pane.pipsOf("relations").n; total: pane.pipsOf("relations").m
                            Layout.preferredWidth: 1; Layout.alignment: Qt.AlignTop; Layout.fillHeight: true
                            onActionClicked: pane.openField("relations", "add")
                            preview: Component {
                                Row {
                                    spacing: -GooseMetrics.px(5)
                                    Repeater {
                                        model: (pane.profile.relations || []).slice(0, 6)
                                        delegate: ContactMark {
                                            required property var modelData
                                            name: modelData.state === "text" ? "" : modelData.name
                                            tier: modelData.tier || ""
                                            tiers: pane.tiers
                                            size: GooseMetrics.px(28)
                                            forceDashed: modelData.state !== "contact" && modelData.state !== "redirected"
                                        }
                                    }
                                    Text { visible: (pane.profile.relations || []).length === 0; text: "Nobody yet"; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13) }
                                }
                            }
                            RelationsBody {
                                Layout.fillWidth: true
                                contact: pane.contact; schema: pane.schema; tiers: pane.tiers; compact: pane.compact
                                graph: pane.graph; contacts: pane.contacts
                                onFieldRequested: (key, tab) => pane.openField(key, tab)
                                onContactRequested: uid => pane.contactRequested(uid)
                            }
                        }
                        SectionPanel {
                            id: lifePanel
                            panelKey: "life"; compactLabel: "Life"; label: "Life"; iconName: "leaf"
                            actionText: "Chip"
                            compact: pane.compact
                            known: pane.pipsOf("life").n; total: pane.pipsOf("life").m
                            Layout.preferredWidth: 1.4; Layout.alignment: Qt.AlignTop; Layout.fillHeight: true
                            onActionClicked: lifeMenu.popup()
                            preview: Component {
                                Row {
                                    spacing: GooseMetrics.px(5)
                                    Repeater {
                                        model: pane.lifeEmojis()
                                        delegate: Text { required property string modelData; text: modelData; font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(17) }
                                    }
                                    Text { visible: pane.lifeEmojis().length === 0; text: "Nothing yet"; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13) }
                                }
                            }
                            LifeBody {
                                Layout.fillWidth: true
                                contact: pane.contact; schema: pane.schema; nowMs: pane.nowMs
                                onFieldRequested: (key, tab) => pane.openField(key, tab)
                            }
                            FieldMenu {
                                id: lifeMenu
                                contact: pane.contact
                                members: Person.fieldsOfPanel(pane.schema, "life").filter(field => !field.core)
                                onPicked: key => pane.openField(key, "")
                            }
                        }
                    }
                    SectionPanel {
                        panelKey: "reach"; compactLabel: "Reach"; label: "Reach"; iconName: "signal"
                        visible: pane.person
                        actionText: "Edit"; actionIcon: "pencil"
                        compact: pane.compact
                        known: pane.pipsOf("reach").n; total: pane.pipsOf("reach").m
                        onActionClicked: pane.openField("messengers", "")
                        preview: Component {
                            Row {
                                spacing: GooseMetrics.px(9)
                                Repeater {
                                    model: pane.reachIcons()
                                    delegate: PIcon { required property string modelData; name: modelData; size: GooseMetrics.px(17); stroke: 1.7; color: P.muted }
                                }
                                Text { visible: pane.reachIcons().length === 0; text: "No handles yet"; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13) }
                            }
                        }
                        ReachBody {
                            Layout.fillWidth: true
                            contact: pane.contact; schema: pane.schema; compact: pane.compact; clock: pane.clock
                            onFieldRequested: (key, tab) => pane.openField(key, tab)
                        }
                    }
                    SectionPanel {
                        id: worldPanel
                        panelKey: "world"; compactLabel: "World"; label: "World"; iconName: "globe"
                        visible: pane.person
                        actionText: "Country"
                        compact: pane.compact
                        known: pane.worldKnown()
                        total: 3
                        onActionClicked: pane.openField("travel", "")
                        preview: Component {
                            Row {
                                spacing: GooseMetrics.px(7)
                                Repeater {
                                    model: pane.worldFlags()
                                    delegate: Text { required property string modelData; text: modelData; font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(17) }
                                }
                                Text { visible: pane.worldFlags().length === 0; text: "No country yet"; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13) }
                            }
                        }
                        WorldMap {
                            id: worldView
                            Layout.fillWidth: true
                            Layout.preferredHeight: implicitHeight
                            mapData: pane.worldMap
                            profile: pane.profile
                            contact: pane.contact
                            schema: pane.schema
                            compact: pane.compact
                            onFieldRequested: (key, tab) => pane.openField(key, tab)
                            onCountryClicked: code => pane.worldClicked(code)
                        }
                    }
                    GridLayout {
                        Layout.fillWidth: true
                        visible: pane.person
                        columns: pane.compact ? 1 : 2
                        columnSpacing: GooseMetrics.px(16)
                        rowSpacing: GooseMetrics.px(pane.compact ? 8 : 16)
                        SectionPanel {
                            panelKey: "work"; compactLabel: "Work"; label: "Work & studies"; iconName: "briefcase"
                            compact: pane.compact
                            known: pane.pipsOf("work").n; total: pane.pipsOf("work").m
                            Layout.preferredWidth: 1; Layout.alignment: Qt.AlignTop; Layout.fillHeight: true
                            preview: Component { Text { text: pane.workLine(); color: pane.workLine().length ? P.muted : P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); elide: Text.ElideRight; width: parent ? parent.width : implicitWidth } }
                            FieldRows {
                                Layout.fillWidth: true
                                contact: pane.contact; schema: pane.schema; nowMs: pane.nowMs
                                fields: Person.fieldsOfPanel(pane.schema, "work")
                                onFieldRequested: (key, tab) => pane.openField(key, tab)
                            }
                        }
                        SectionPanel {
                            panelKey: "about"; compactLabel: "About"; label: "About"; iconName: "user-round"
                            compact: pane.compact
                            known: pane.pipsOf("about").n; total: pane.pipsOf("about").m
                            Layout.preferredWidth: 1; Layout.alignment: Qt.AlignTop; Layout.fillHeight: true
                            preview: Component { Text { text: pane.aboutLine(); color: pane.aboutLine().length ? P.muted : P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); elide: Text.ElideRight; width: parent ? parent.width : implicitWidth } }
                            FieldRows {
                                Layout.fillWidth: true
                                contact: pane.contact; schema: pane.schema; nowMs: pane.nowMs
                                fields: Person.fieldsOfPanel(pane.schema, "about")
                                onFieldRequested: (key, tab) => pane.openField(key, tab)
                            }
                        }
                    }
                    SectionPanel {
                        panelKey: "gifts"; compactLabel: "Gifts"; label: "Gift board"; iconName: "gift"
                        visible: pane.person
                        actionText: "Idea"
                        compact: pane.compact
                        known: pane.pipsOf("gifts").n; total: pane.pipsOf("gifts").m
                        onActionClicked: pane.openField("gifts", "add:idea")
                        preview: Component {
                            Row {
                                spacing: GooseMetrics.px(6)
                                Repeater {
                                    model: (pane.contact ? Person.listOf(pane.contact.gifts) : []).slice(0, 2)
                                    delegate: EmojiChip { required property var modelData; small: true; tone: modelData.status === "bought" ? "acc" : "normal"; emoji: "🎁"; label: modelData.value }
                                }
                                Text { visible: !pane.contact || Person.listOf(pane.contact.gifts).length === 0; text: "No ideas yet"; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13) }
                            }
                        }
                        GiftBoard {
                            Layout.fillWidth: true
                            contact: pane.contact; schema: pane.schema; compact: pane.compact
                            onFieldRequested: (key, tab) => pane.openField(key, tab)
                        }
                    }
                    SectionPanel {
                        panelKey: "ledger"; compactLabel: "Ledger"; label: "Ledger"; iconName: "arrow-left-right"
                        visible: pane.person
                        actionText: "Entry"
                        compact: pane.compact
                        known: pane.pipsOf("ledger").n; total: pane.pipsOf("ledger").m
                        onActionClicked: pane.openField("ledger", "add")
                        preview: Component {
                            Row {
                                spacing: GooseMetrics.px(6)
                                Repeater {
                                    model: (pane.contact ? Person.listOf(pane.contact.ledger) : []).slice(0, 2)
                                    delegate: EmojiChip { required property var modelData; small: true; tone: modelData.status === "late" ? "warn" : modelData.direction === "i_owe" ? "acc" : "ok"; emoji: modelData.amount ? "💶" : "📦"; label: modelData.value }
                                }
                                Text { visible: !pane.contact || Person.listOf(pane.contact.ledger).length === 0; text: "Nothing owed"; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13) }
                            }
                        }
                        LedgerBody {
                            Layout.fillWidth: true
                            contact: pane.contact; schema: pane.schema; compact: pane.compact
                            onFieldRequested: (key, tab) => pane.openField(key, tab)
                        }
                    }
                    GridLayout {
                        Layout.fillWidth: true
                        visible: pane.person
                        columns: pane.compact ? 1 : 2
                        columnSpacing: GooseMetrics.px(16)
                        rowSpacing: GooseMetrics.px(pane.compact ? 8 : 16)
                        SectionPanel {
                            panelKey: "next"; compactLabel: "Next time"; label: "Next time"; iconName: "message-square-text"
                            compact: pane.compact
                            known: pane.pipsOf("next").n; total: pane.pipsOf("next").m
                            Layout.preferredWidth: 0.82; Layout.alignment: Qt.AlignTop; Layout.fillHeight: true
                            preview: Component {
                                Row {
                                    spacing: GooseMetrics.px(6)
                                    Repeater {
                                        model: (pane.contact ? Person.listOf(pane.contact.ask_about) : []).slice(0, 1)
                                        delegate: EmojiChip { required property string modelData; small: true; tone: "ok"; emoji: "💬"; label: modelData }
                                    }
                                    Text { visible: !pane.contact || Person.listOf(pane.contact.ask_about).length === 0; text: "Nothing to ask yet"; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13) }
                                }
                            }
                            NextBody {
                                Layout.fillWidth: true
                                contact: pane.contact; schema: pane.schema
                                onFieldRequested: (key, tab) => pane.openField(key, tab)
                            }
                        }
                        SectionPanel {
                            panelKey: "log"; compactLabel: "Log"; label: "Log"; iconName: "notebook-pen"
                            actionText: "Entry"
                            compact: pane.compact
                            known: pane.pipsOf("log").n; total: pane.pipsOf("log").m
                            Layout.preferredWidth: 1.18; Layout.alignment: Qt.AlignTop; Layout.fillHeight: true
                            onActionClicked: pane.openField("log", "add")
                            preview: Component { Text { text: pane.logLine(); color: pane.logLine().length ? P.muted : P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); elide: Text.ElideRight; width: parent ? parent.width : implicitWidth } }
                            LogBody {
                                Layout.fillWidth: true
                                contact: pane.contact; schema: pane.schema; nowMs: pane.nowMs
                                onFieldRequested: (key, tab) => pane.openField(key, tab)
                            }
                        }
                    }
                    SectionPanel {
                        panelKey: "custom"; compactLabel: "Custom"; label: "Custom fields"; iconName: "sliders-horizontal"
                        visible: pane.person
                        actionText: "Field"
                        compact: pane.compact
                        known: 0; total: 0
                        onActionClicked: pane.openField("custom", "add")
                        preview: Component { Text { text: pane.customLine(); color: pane.customLine().length ? P.muted : P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); elide: Text.ElideRight; width: parent ? parent.width : implicitWidth } }
                        CustomBody {
                            Layout.fillWidth: true
                            contact: pane.contact; schema: pane.schema
                            onFieldRequested: (key, tab) => pane.openField(key, tab)
                        }
                    }
                    SectionPanel {
                        panelKey: "notes"; compactLabel: "Notes"; label: "Notes"; iconName: "file-text"
                        compact: pane.compact
                        known: pane.pipsOf("facts").n; total: pane.pipsOf("facts").m
                        preview: Component { Text { text: pane.noteLine(); color: pane.noteLine().length ? P.muted : P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); elide: Text.ElideRight; width: parent ? parent.width : implicitWidth } }
                        Repeater {
                            model: pane.schema.fields.filter(field => field.panel === "note" || field.panel === "facts")
                            delegate: ProfileRow {
                                required property var modelData
                                Layout.fillWidth: true
                                field: modelData
                                contact: pane.contact
                                schema: pane.schema
                                tiers: pane.tiers
                                showUnknown: pane.person
                                onAddRequested: key => pane.addRequested(key)
                            }
                        }
                    }
                    SectionPanel {
                        panelKey: "activity"; compactLabel: "Activity"; label: "Tier & activity"; iconName: "activity"
                        compact: pane.compact
                        preview: Component { Text { text: pane.kind === "business" ? "Business" : pane.tierIndex >= 0 ? Tier.name(pane.tiers, pane.tier) : "No tier yet"; color: pane.tierIndex >= 0 ? pane.tierColor : P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); font.weight: Font.Bold } }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: GooseMetrics.px(8)
                            // ---- Twin panels
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: GooseMetrics.px(8)
                                uniformCellSizes: true
                                Panel {
                                    id: tierPanel
                                    objectName: "tierPanel"
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    implicitHeight: tierColumn.implicitHeight + 2 * GooseMetrics.px(11)
                                    ColumnLayout {
                                        id: tierColumn
                                        anchors { fill: parent; margins: GooseMetrics.px(12); topMargin: GooseMetrics.px(10) }
                                        spacing: GooseMetrics.px(8)
                                        RowLayout {
                                            Layout.fillWidth: true
                                            MonoLabel { text: pane.kind === "business" ? "Business" : "Tier"; Layout.fillWidth: true }
                                            MonoLabel { text: "keys 1-" + pane.tierCount; visible: pane.kind !== "business" }
                                        }
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: GooseMetrics.px(10)
                                            Item {
                                                implicitWidth: GooseMetrics.px(52)
                                                implicitHeight: GooseMetrics.px(52)
                                                TierRing {
                                                    visible: pane.kind !== "business"
                                                    anchors.fill: parent
                                                    size: GooseMetrics.px(52)
                                                    thickness: GooseMetrics.px(6)
                                                    segments: pane.tierCount
                                                    level: Tier.level(pane.tiers, pane.tier)
                                                    color: pane.tierColor
                                                    dashed: pane.tierIndex < 0
                                                }
                                                BizTile { visible: pane.kind === "business"; anchors.fill: parent; size: GooseMetrics.px(52) }
                                            }
                                            ColumnLayout {
                                                Layout.fillWidth: true
                                                spacing: 0
                                                Text {
                                                    text: pane.kind === "business" ? "Business" : pane.tierIndex >= 0 ? (pane.tierIndex + 1) + " / " + pane.tierCount : "-"
                                                    color: pane.kind === "business" ? Tier.BUSINESS : pane.tierIndex >= 0 ? pane.tierColor : Style.subtle
                                                    font.family: Style.mono
                                                    font.pixelSize: GooseMetrics.px(20)
                                                    font.weight: Font.Bold
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: pane.kind === "business" ? (pane.businessLine.length ? pane.businessLine : "Company or organisation") : pane.tierIndex >= 0 ? Tier.name(pane.tiers, pane.tier) : "no tier yet"
                                                    color: Style.muted
                                                    font.family: Style.font
                                                    font.pixelSize: GooseMetrics.fontCaption
                                                    font.weight: Font.DemiBold
                                                    elide: Text.ElideRight
                                                }
                                            }
                                        }
                                        RowLayout {
                                            objectName: "tierSelector"
                                            visible: pane.kind !== "business"
                                            Layout.fillWidth: true
                                            spacing: GooseMetrics.px(2)
                                            Repeater {
                                                model: pane.tiers
                                                delegate: AbstractButton {
                                                    id: pick
                                                    required property var modelData
                                                    required property int index
                                                    readonly property bool on: pane.tier === modelData.slug
                                                    objectName: "pick" + (index + 1)
                                                    Layout.fillWidth: true
                                                    implicitHeight: GooseMetrics.px(36)
                                                    hoverEnabled: true
                                                    enabled: !pane.busy
                                                    Accessible.name: modelData.name + ", key " + (index + 1)
                                                    onClicked: pane.tierRequested(on ? "" : modelData.slug)
                                                    onHoveredChanged: {
                                                        if (hovered) pane.hoverSlug = modelData.slug;
                                                        else if (pane.hoverSlug === modelData.slug) pane.hoverSlug = "";
                                                    }
                                                    ToolTip.visible: hovered
                                                    ToolTip.delay: 400
                                                    ToolTip.text: modelData.name + (modelData.description ? ": " + modelData.description : "")
                                                    background: Rectangle {
                                                        radius: GooseMetrics.px(6)
                                                        color: pick.on ? Qt.rgba(1, 1, 1, 0.07) : pick.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.05) : "transparent"
                                                        border.width: pick.on ? 1.5 : pick.visualFocus ? 1 : 0
                                                        border.color: pick.on ? Tier.colorAt(pane.tiers, pick.index) : Style.text
                                                    }
                                                    contentItem: ColumnLayout {
                                                        spacing: GooseMetrics.px(2)
                                                        Rectangle {
                                                            Layout.alignment: Qt.AlignHCenter
                                                            Layout.topMargin: GooseMetrics.px(5)
                                                            implicitWidth: GooseMetrics.px(10)
                                                            implicitHeight: GooseMetrics.px(10)
                                                            radius: width / 2
                                                            color: Tier.colorAt(pane.tiers, pick.index)
                                                            opacity: pick.on ? 1 : 0.55
                                                        }
                                                        Text {
                                                            Layout.alignment: Qt.AlignHCenter
                                                            text: pick.index + 1
                                                            color: pick.on ? Style.text : Style.subtle
                                                            font.family: Style.mono
                                                            font.pixelSize: GooseMetrics.px(10.5)
                                                            font.weight: Font.Bold
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        Text {
                                            objectName: "tierDescription"
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: Math.ceil(font.pixelSize * 1.3) * 3
                                            visible: pane.kind !== "business"
                                            text: pane.tierDescription
                                            color: Style.muted
                                            font.family: Style.font
                                            font.pixelSize: GooseMetrics.fontCaption
                                            wrapMode: Text.WordWrap
                                            maximumLineCount: 3
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            objectName: "tierPrinciple"
                                            Layout.fillWidth: true
                                            visible: pane.kind !== "business"
                                            text: Tier.PRINCIPLE
                                            color: Style.subtle
                                            font.family: Style.font
                                            font.pixelSize: GooseMetrics.fontCaption
                                            font.italic: true
                                            wrapMode: Text.WordWrap
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            visible: pane.kind === "business"
                                            text: "Businesses don't get a closeness tier."
                                            color: Style.muted
                                            font.family: Style.font
                                            font.pixelSize: GooseMetrics.fontCaption
                                            wrapMode: Text.WordWrap
                                        }
                                    }
                                }
                                Panel {
                                    id: lastPanel
                                    objectName: "lastPanel"
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    implicitHeight: lastColumn.implicitHeight + 2 * GooseMetrics.px(11)
                                    ColumnLayout {
                                        id: lastColumn
                                        anchors { fill: parent; margins: GooseMetrics.px(12); topMargin: GooseMetrics.px(10) }
                                        spacing: GooseMetrics.px(6)
                                        MonoLabel { text: "Last contact" }
                                        RowLayout {
                                            spacing: GooseMetrics.px(6)
                                            Text {
                                                objectName: "lastBig"
                                                readonly property var parts: Tier.shortParts(pane.lastDays)
                                                text: pane.lastDays >= 0 ? parts.n : "-"
                                                color: pane.lastDays >= 0 && pane.lastDays <= 7 ? Style.text : Style.muted
                                                font.family: Style.mono
                                                font.pixelSize: GooseMetrics.px(34)
                                                font.weight: Font.Bold
                                                font.letterSpacing: -1
                                            }
                                            Text {
                                                visible: pane.lastDays >= 0 && text.length > 0
                                                Layout.alignment: Qt.AlignBottom
                                                Layout.bottomMargin: GooseMetrics.px(5)
                                                text: Tier.shortParts(pane.lastDays).unit
                                                color: Style.muted
                                                font.family: Style.font
                                                font.pixelSize: GooseMetrics.fontBody
                                                font.weight: Font.DemiBold
                                            }
                                            Dot {
                                                visible: pane.lastDays >= 0
                                                Layout.alignment: Qt.AlignVCenter
                                                size: GooseMetrics.px(12)
                                                days: pane.lastDays
                                            }
                                        }
                                        Row {
                                            spacing: GooseMetrics.px(5)
                                            visible: pane.lastDays >= 0
                                            Repeater {
                                                model: [0, 7, 30, 90, 200, 400]
                                                delegate: Dot {
                                                    required property int modelData
                                                    size: GooseMetrics.px(7)
                                                    days: modelData
                                                    opacity: pane.lastDays <= modelData ? Tier.recency(modelData) : 0.1
                                                }
                                            }
                                        }
                                        RowLayout {
                                            spacing: GooseMetrics.px(6)
                                            GooseIcon {
                                                visible: pane.lastContact !== null
                                                name: pane.lastContact ? Tier.channelIcon(pane.lastContact.channel) : "message-circle"
                                                size: GooseMetrics.px(14)
                                                stroke: 2
                                                color: Style.muted
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                text: pane.lastContact ? Words.channelName(pane.lastContact.channel) : "No contact yet"
                                                color: Style.text
                                                font.family: Style.font
                                                font.pixelSize: GooseMetrics.px(13.5)
                                                font.weight: Font.Bold
                                                elide: Text.ElideRight
                                            }
                                        }
                                    }
                                }
                            }
                            // ---- Per-channel recency
                            Panel {
                                id: channelPanel
                                objectName: "channelPanel"
                                visible: pane.activity.length > 0
                                Layout.fillWidth: true
                                implicitHeight: channelColumn.implicitHeight + GooseMetrics.px(6)
                                ColumnLayout {
                                    id: channelColumn
                                    anchors { left: parent.left; right: parent.right; top: parent.top; topMargin: GooseMetrics.px(3) }
                                    spacing: 0
                                    RowLayout {
                                        Layout.fillWidth: true
                                                        Layout.topMargin: GooseMetrics.px(7)
                                        Layout.bottomMargin: GooseMetrics.px(2)
                                        MonoLabel { text: "Channel"; Layout.fillWidth: true; Layout.preferredWidth: 1 }
                                        MonoLabel { text: "Total"; Layout.minimumWidth: GooseMetrics.px(54); Layout.preferredWidth: GooseMetrics.px(54); Layout.maximumWidth: GooseMetrics.px(54); horizontalAlignment: Text.AlignRight }
                                        MonoLabel { text: "Last"; Layout.minimumWidth: GooseMetrics.px(64); Layout.preferredWidth: GooseMetrics.px(64); Layout.maximumWidth: GooseMetrics.px(64); horizontalAlignment: Text.AlignRight }
                                    }
                                    Repeater {
                                        model: pane.activity
                                        delegate: Item {
                                            id: channelRow
                                            required property var modelData
                                            required property int index
                                            readonly property int days: Tier.daysSince(modelData.last_at, pane.nowMs)
                                            Layout.fillWidth: true
                                            implicitHeight: GooseMetrics.px(34)
                                            Rectangle { visible: channelRow.index > 0; anchors { left: parent.left; right: parent.right; top: parent.top } height: GooseMetrics.border; color: Qt.rgba(0.933, 0.918, 0.894, 0.075) }
                                            RowLayout {
                                                anchors { fill: parent; leftMargin: GooseMetrics.px(12); rightMargin: GooseMetrics.px(12) }
                                                spacing: GooseMetrics.px(10)
                                                GooseIcon { name: Tier.channelIcon(channelRow.modelData.channel); size: GooseMetrics.px(15); stroke: 2; color: Style.muted }
                                                Text {
                                                    Layout.fillWidth: true
                                                    Layout.preferredWidth: 1
                                                    text: Words.channelName(channelRow.modelData.channel)
                                                    color: Style.text
                                                    font.family: Style.font
                                                    font.pixelSize: GooseMetrics.px(13.5)
                                                }
                                                Text {
                                                    Layout.minimumWidth: GooseMetrics.px(54)
                                                    Layout.preferredWidth: GooseMetrics.px(54)
                                                    Layout.maximumWidth: GooseMetrics.px(54)
                                                    horizontalAlignment: Text.AlignRight
                                                    text: channelRow.modelData.count_total || 0
                                                    color: Style.subtle
                                                    font.family: Style.mono
                                                    font.pixelSize: GooseMetrics.px(12)
                                                    font.weight: Font.DemiBold
                                                }
                                                RowLayout {
                                                    Layout.minimumWidth: GooseMetrics.px(64)
                                                    Layout.preferredWidth: GooseMetrics.px(64)
                                                    Layout.maximumWidth: GooseMetrics.px(64)
                                                    spacing: GooseMetrics.px(8)
                                                    Item { Layout.fillWidth: true }
                                                    Dot { days: channelRow.days; Layout.alignment: Qt.AlignVCenter }
                                                    Text {
                                                        Layout.minimumWidth: GooseMetrics.px(38)
                                                        Layout.preferredWidth: GooseMetrics.px(38)
                                                        Layout.maximumWidth: GooseMetrics.px(38)
                                                        horizontalAlignment: Text.AlignRight
                                                        text: Tier.short(channelRow.days)
                                                        color: channelRow.days >= 0 && channelRow.days <= 7 ? Style.text : Style.muted
                                                        font.family: Style.mono
                                                        font.pixelSize: GooseMetrics.px(12)
                                                        font.weight: Font.DemiBold
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            // ---- 12 months (only with data)
                            Panel {
                                id: chartPanel
                                objectName: "chartPanel"
                                visible: pane.hasMonths
                                Layout.fillWidth: true
                                implicitHeight: chartColumn.implicitHeight + 2 * GooseMetrics.px(10)
                                ColumnLayout {
                                    id: chartColumn
                                    anchors { fill: parent; margins: GooseMetrics.px(12); topMargin: GooseMetrics.px(10); bottomMargin: GooseMetrics.px(10) }
                                    spacing: GooseMetrics.px(8)
                                    RowLayout {
                                        Layout.fillWidth: true
                                        MonoLabel { text: "Activity · 12 months"; Layout.fillWidth: true }
                                        MonoLabel { text: "per month" }
                                    }
                                    Row {
                                        id: chartRow
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: GooseMetrics.px(54)
                                        spacing: GooseMetrics.px(4)
                                        Repeater {
                                            model: pane.bars
                                            delegate: Item {
                                                id: bar
                                                required property var modelData
                                                required property int index
                                                width: chartRow ? (chartRow.width - 11 * chartRow.spacing) / 12 : 0
                                                height: chartRow.height
                                                readonly property real full: modelData.total / pane.barMax * (height - GooseMetrics.px(2))
                                                Column {
                                                    anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                                                    spacing: 0
                                                    Repeater {
                                                        // the busiest channel at the bottom, in Ember; the others stack above it in blue
                                                        model: Object.keys(bar.modelData.counts).sort((a, b) => bar.modelData.counts[a] - bar.modelData.counts[b])
                                                        delegate: Rectangle {
                                                            id: segment
                                                            required property string modelData
                                                            required property int index
                                                            width: bar.width
                                                            height: Math.max(1, bar.modelData.counts[modelData] / bar.modelData.total * bar.full)
                                                            color: index === Object.keys(bar.modelData.counts).length - 1 ? Style.accent : Style.blue
                                                            opacity: 0.9
                                                            topLeftRadius: index === 0 ? GooseMetrics.px(2) : 0
                                                            topRightRadius: index === 0 ? GooseMetrics.px(2) : 0
                                                        }
                                                    }
                                                    Rectangle {
                                                        visible: bar.modelData.total === 0
                                                        width: bar.width
                                                        height: GooseMetrics.px(2)
                                                        color: Qt.rgba(0.933, 0.918, 0.894, 0.13)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    RowLayout {
                                        Layout.fillWidth: true
                                        MonoLabel { text: pane.bars[0].label; Layout.fillWidth: true }
                                        MonoLabel { text: pane.bars[11].label }
                                    }
                                }
                            }
                        }
                    }
                    Item { Layout.preferredHeight: GooseMetrics.px(10) }
                }
            }
        }
        Rectangle { Layout.fillWidth: true; height: GooseMetrics.border; color: Qt.rgba(0.933, 0.918, 0.894, 0.075) }
        RowLayout {
            Layout.fillWidth: true
            Layout.margins: GooseMetrics.px(12)
            spacing: GooseMetrics.px(8)
            ContactButton {
                id: messageButton
                objectName: "messageButton"
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(40)
                visible: pane.gaggleIds.length > 0
                text: "Message"
                iconName: "message-square"
                enabled: !pane.busy
                Accessible.name: "Message " + (pane.contact ? pane.contact.fn || "" : "") + " in Gaggle"
                onClicked: pane.messageRequested(pane.gaggleIds)
            }
            ContactButton {
                id: editButton
                objectName: "editButton"
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(40)
                text: "Edit"
                iconName: "pencil"
                primary: true
                enabled: !pane.busy
                Accessible.name: "Edit contact"
                onClicked: pane.editRequested()
            }
            ContactButton {
                objectName: "deleteButton"
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(40)
                text: "Delete"
                iconName: "trash"
                danger: true
                enabled: !pane.busy
                Accessible.name: "Delete contact"
                onClicked: pane.deleteRequested()
            }
        }
    }
    FieldSheet {
        id: sheet
        anchors.fill: parent
        contact: pane.contact
        schema: pane.schema
        contacts: pane.contacts
        tiers: pane.tiers
        saving: pane.busy
        clock: pane.clock
        errorText: pane.mutationError
        onSaveRequested: fields => pane.fieldSaveRequested(fields)
        onTemplateSaveRequested: template => pane.templateSaveRequested(template)
        onTemplateDeleteRequested: name => pane.templateDeleteRequested(name)
    }

    // ---- one-line previews for the narrow layout
    function lifeEmojis() {
        const found = [];
        for (const field of Person.fieldsOfPanel(schema, "life")) {
            if (field.core || !contact) continue;
            for (const chip of Person.chipItems(schema, field, Profile.valueOf(contact, field), nowMs)) {
                if (chip.emoji && found.length < 7) found.push(chip.emoji);
            }
        }
        return found;
    }
    function reachIcons() {
        const found = [];
        if (!contact) return found;
        for (const entry of Person.listOf(contact.messengers)) found.push(Person.entryOf(schema, "messengers", entry.network).icon || entry.network);
        for (const entry of Person.listOf(contact.socials)) found.push(Person.entryOf(schema, "networks", entry.network).icon || entry.network);
        return found.slice(0, 7);
    }
    function workLine() {
        if (!contact) return "";
        return [contact.title, contact.org].filter(part => part && part.length).join(" · ") || (Person.listOf(contact.education)[0] || "");
    }
    function aboutLine() {
        if (!contact) return "";
        return [contact.birthplace, contact.looks, contact.met].filter(part => part && part.length).join(" · ");
    }
    function companyLine() {
        if (!contact) return "";
        const ids = Person.listOf(contact.company_id).map(entry => (entry.scheme || "").toUpperCase() + " " + entry.value);
        return [contact.legal_name, ids[0], contact.activity].filter(part => part && part.length).join(" \u00b7 ");
    }
    function logLine() {
        if (!contact) return "";
        const entries = Person.sortByDateDesc(Person.listOf(contact.log));
        if (!entries.length) return "";
        const first = entries[0];
        return first.value + (first.date ? " · " + Person.entryDate(first.date) : "");
    }
    function customLine() {
        if (!contact) return "";
        return Person.listOf(contact.custom).filter(entry => entry.value).map(entry => entry.name).slice(0, 3).join(" · ");
    }
    function noteLine() {
        if (!contact) return "";
        return Words.splitNote(contact.note || "").body.split("\n")[0] || "";
    }

    Repeater {
        model: 9
        delegate: Item {
            id: digit
            required property int index
            Shortcut {
                sequence: String(digit.index + 1)
                enabled: pane.contact !== null && !pane.busy && pane.kind !== "business" && digit.index < pane.tiers.length && !sheet.visible
                onActivated: pane.tierRequested(pane.tier === pane.tiers[digit.index].slug ? "" : pane.tiers[digit.index].slug)
            }
        }
    }
}
