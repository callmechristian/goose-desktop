pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person

// The Relationships panel's body: the relationship graph (RelationGraph.qml: the people they are related to around them, a click
// opens that profile), then who introduced them, circles, trust and the closeness trend.
ColumnLayout {
    id: rel
    property var contact: null
    property var schema: ({vocab: {}})
    property var tiers: []
    property bool compact: false
    property var graph: null            // op graph (relgraph.py): the nodes and edges the graph draws
    property var contacts: []           // the list rows (photos of the people in the graph)
    signal fieldRequested(string key, string tab)
    signal contactRequested(string uid)
    spacing: GooseMetrics.px(12)
    objectName: "relationsBody"

    readonly property var profile: contact && contact.profile ? contact.profile : ({})
    readonly property var relations: profile.relations || []
    readonly property var introduced: profile.introduced_by || []
    readonly property var circles: contact ? Person.listOf(contact.circles) : []
    readonly property string trust: contact ? contact.trust || "" : ""
    readonly property string trend: contact ? contact.trend || "" : ""
    readonly property var trustVocab: Person.vocabList(schema, "trust_levels")
    readonly property var trendVocab: Person.vocabList(schema, "trends")

    component SmallLabel: Text {
        color: P.subtle
        font.family: Style.mono
        font.pixelSize: GooseMetrics.px(9.5)
        font.weight: Font.DemiBold
        font.letterSpacing: 1.2
        font.capitalization: Font.AllUppercase
    }

    // The graph: the person in the middle, their relations around them (a click opens that profile; a person who is not a contact
    // opens the picker); with nobody yet, the usual kinds as ghosts. Replaces the list of rows the first stage had here.
    RelationGraph {
        Layout.fillWidth: true
        Layout.preferredHeight: implicitHeight
        graph: rel.graph
        tiers: rel.tiers
        contacts: rel.contacts
        schema: rel.schema
        compact: rel.compact
        onContactRequested: uid => rel.contactRequested(uid)
        onFieldRequested: (key, tab) => rel.fieldRequested(key, tab)
    }

    // introduced by, circles
    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: GooseMetrics.px(2)
        spacing: GooseMetrics.px(10)
        SmallLabel { Layout.preferredWidth: GooseMetrics.px(86); Layout.alignment: Qt.AlignTop; Layout.topMargin: GooseMetrics.px(8); text: "Introduced by" }
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(6)
            Repeater {
                model: rel.introduced
                delegate: EmojiChip { required property var modelData; iconName: "user-plus"; label: modelData.name; clickable: true; onClicked: rel.fieldRequested("introduced_by", "") }
            }
            AddChip { visible: rel.introduced.length === 0; small: true; label: "Introduced by"; onClicked: rel.fieldRequested("introduced_by", "add") }
        }
    }
    RowLayout {
        Layout.fillWidth: true
        spacing: GooseMetrics.px(10)
        SmallLabel { Layout.preferredWidth: GooseMetrics.px(86); Layout.alignment: Qt.AlignTop; Layout.topMargin: GooseMetrics.px(8); text: "Circles" }
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(6)
            Repeater {
                model: rel.circles
                delegate: EmojiChip { required property string modelData; emoji: "👥"; label: modelData; clickable: true; onClicked: rel.fieldRequested("circles", "") }
            }
            AddChip { small: true; label: "Circles"; iconOnly: rel.circles.length > 0; onClicked: rel.fieldRequested("circles", "add") }
        }
    }
    // trust and trend
    RowLayout {
        Layout.fillWidth: true
        spacing: GooseMetrics.px(10)
        SmallLabel { Layout.preferredWidth: GooseMetrics.px(86); text: "Trust" }
        Item {
            implicitWidth: trustBars.implicitWidth
            implicitHeight: trustBars.implicitHeight
            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: rel.fieldRequested("trust", "") }
            Row {
                id: trustBars
                objectName: "trustBars"
                readonly property int level: parseInt(rel.trust, 10) || 0
                spacing: GooseMetrics.px(3)
                Repeater {
                    model: 5
                    delegate: Rectangle {
                        required property int index
                        width: GooseMetrics.px(22); height: GooseMetrics.px(8); radius: 3
                        color: index < trustBars.level ? P.accent : Qt.rgba(0.933, 0.918, 0.894, 0.10)
                    }
                }
            }
        }
        Text { visible: trustBars.level > 0; text: Person.entryOf(rel.schema, "trust_levels", rel.trust).label; color: P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5) }
        AddChip { visible: trustBars.level === 0; small: true; label: "Trust"; onClicked: rel.fieldRequested("trust", "") }
        Item { Layout.fillWidth: true }
    }
    RowLayout {
        Layout.fillWidth: true
        spacing: GooseMetrics.px(10)
        SmallLabel { Layout.preferredWidth: GooseMetrics.px(86); text: "Closeness" }
        EmojiChip {
            visible: rel.trend.length > 0
            readonly property var entry: Person.entryOf(rel.schema, "trends", rel.trend)
            small: true
            iconName: entry.icon || ""
            label: entry.label
            tone: rel.trend === "up" ? "ok" : rel.trend === "down" ? "warn" : "normal"
            clickable: true
            onClicked: rel.fieldRequested("trend", "")
        }
        AddChip { visible: rel.trend.length === 0; small: true; label: "Trend"; iconName: "trending-up"; onClicked: rel.fieldRequested("trend", "") }
        Item { Layout.fillWidth: true }
    }
}
