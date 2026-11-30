pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "PersonLogic.js" as Person

// The log (CONTACTS-HUB.md 11.1): dated entries as an icon list, newest first (met, call, event, note, gift, favour), joined by a
// quiet rail. Empty, it invites the first entry. Shows the latest few; "Show all" opens the rest.
Item {
    id: log
    property var contact: null
    property var schema: ({vocab: {}})
    property real nowMs: Date.now()
    property int limit: 6
    property bool showAll: false
    signal fieldRequested(string key, string tab)
    readonly property var entries: {
        const raw = contact ? Person.listOf(contact.log) : [];
        const tagged = raw.map((entry, at) => Object.assign({}, entry, {at: at}));
        return Person.sortByDateDesc(tagged);
    }
    readonly property var shown: showAll ? entries : entries.slice(0, limit)
    readonly property var colors: ({met: "#F2803A", call: "#9AADB8", event: "#E9C75F", note: "#A6ACA9", gift: "#F2889B", favour: "#A8B99A"})
    implicitHeight: list.implicitHeight
    objectName: "logBody"

    function dateText(text) {
        const parsed = Person.parseDate(text);
        if (!parsed) return "";
        const year = new Date(nowMs).getFullYear();
        if (parsed.precision === "day" && parsed.year === year) return Person.entryDate(text).replace(" " + parsed.year, "");
        return Person.entryDate(text);
    }
    function typeOf(key) { return Person.entryOf(schema, "log_types", key || "note"); }

    ColumnLayout {
        id: list
        anchors { left: parent.left; right: parent.right; top: parent.top }
        spacing: 0
        Repeater {
            model: log.shown
            delegate: Item {
                id: entry
                required property var modelData
                required property int index
                readonly property string kind: modelData.type || "note"
                readonly property color ink: log.colors[kind] || "#A6ACA9"
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(50)
                objectName: "logEntry_" + modelData.at
                Rectangle { visible: entry.index > 0; x: GooseMetrics.px(78 + 12 + 17) - 1; y: 0; width: 1.5; height: parent.height / 2; color: P.lineStrong }
                Rectangle { visible: entry.index < log.shown.length - 1; x: GooseMetrics.px(78 + 12 + 17) - 1; y: parent.height / 2; width: 1.5; height: parent.height / 2; color: P.lineStrong }
                RowLayout {
                    anchors.fill: parent
                    spacing: GooseMetrics.px(12)
                    Text { Layout.preferredWidth: GooseMetrics.px(78); horizontalAlignment: Text.AlignRight; text: log.dateText(entry.modelData.date || ""); color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(11); font.weight: Font.DemiBold; font.letterSpacing: 0.6; font.capitalization: Font.AllUppercase }
                    Rectangle {
                        Layout.preferredWidth: GooseMetrics.px(34); Layout.preferredHeight: GooseMetrics.px(34); radius: width / 2
                        color: "#121517"; border.width: 1.5; border.color: entry.ink
                        PIcon { anchors.centerIn: parent; name: log.typeOf(entry.kind).icon || "notebook-pen"; size: GooseMetrics.px(15); stroke: 1.9; color: entry.ink }
                    }
                    Text { Layout.fillWidth: true; text: entry.modelData.value; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(14.5); font.weight: Font.Medium; elide: Text.ElideRight }
                    Rectangle {
                        implicitWidth: kindText.implicitWidth + GooseMetrics.px(16); implicitHeight: GooseMetrics.px(20); radius: GooseMetrics.px(6); color: P.control
                        Text { id: kindText; anchors.centerIn: parent; text: log.typeOf(entry.kind).label; color: entry.ink; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.DemiBold; font.letterSpacing: 1; font.capitalization: Font.AllUppercase }
                    }
                }
                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: log.fieldRequested("log", "edit:" + entry.modelData.at) }
            }
        }
        Item {
            Layout.fillWidth: true
            implicitHeight: GooseMetrics.px(50)
            visible: log.entries.length === 0
            Rectangle { x: GooseMetrics.px(78 + 12 + 17) - 1; y: 0; width: 1.5; height: 0; color: P.lineStrong }
            RowLayout {
                anchors.fill: parent
                spacing: GooseMetrics.px(12)
                Text { Layout.preferredWidth: GooseMetrics.px(78); horizontalAlignment: Text.AlignRight; text: "Today"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(11); font.weight: Font.DemiBold; font.letterSpacing: 0.6; font.capitalization: Font.AllUppercase }
                Item {
                    Layout.preferredWidth: GooseMetrics.px(34); Layout.preferredHeight: GooseMetrics.px(34)
                    DashedRect { anchors.fill: parent; radius: width / 2; strokeWidth: 1.5 }
                    PIcon { anchors.centerIn: parent; name: "plus"; size: GooseMetrics.px(15); stroke: 2; color: P.disabled }
                }
                Text { Layout.fillWidth: true; text: "Met, called, helped, gifted? Log it"; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(14.5); elide: Text.ElideRight }
                AddChip { objectName: "add_log"; label: "Entry"; hot: true; solid: true; onClicked: log.fieldRequested("log", "add") }
            }
        }
        Item {
            Layout.fillWidth: true
            visible: log.entries.length > log.limit
            implicitHeight: GooseMetrics.px(34)
            AddChip { anchors.centerIn: parent; small: true; solid: true; label: log.showAll ? "Show fewer" : "Show all " + log.entries.length; iconName: log.showAll ? "chevron-up" : "chevron-down"; onClicked: log.showAll = !log.showAll }
        }
    }
}
