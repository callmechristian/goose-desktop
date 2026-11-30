pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "PersonLogic.js" as Person

// The ledger (CONTACTS-HUB.md 11.2): two columns of cards, what they owe you and what you owe them, each with a status
// (open, late, done). Empty, it says nothing is owed either way and offers the first entry.
Item {
    id: ledger
    property var contact: null
    property var schema: ({vocab: {}})
    property bool compact: false
    signal fieldRequested(string key, string tab)
    readonly property var entries: contact ? Person.listOf(contact.ledger) : []
    readonly property var theyOwe: entries.map((entry, at) => ({entry: entry, at: at})).filter(item => (item.entry.direction || "they_owe") === "they_owe")
    readonly property var iOwe: entries.map((entry, at) => ({entry: entry, at: at})).filter(item => item.entry.direction === "i_owe")
    implicitHeight: entries.length ? twoColumns.implicitHeight : emptyBox.implicitHeight
    objectName: "ledgerBody"

    function statusStyle(key) {
        return key === "late" ? {ink: "#F7B6C2", fill: P.rgba("#F2889B", 0.15)} : key === "done" ? {ink: "#C3D0B7", fill: P.rgba("#A8B99A", 0.15)} : {ink: "#E8A477", fill: P.rgba("#D98B5F", 0.15)};
    }

    Item {
        id: emptyBox
        visible: ledger.entries.length === 0
        anchors { left: parent.left; right: parent.right; top: parent.top }
        implicitHeight: GooseMetrics.px(150)
        DashedRect { anchors.fill: parent; radius: GooseMetrics.px(12); dash: P.ghostLine }
        ColumnLayout {
            anchors.centerIn: parent
            spacing: GooseMetrics.px(10)
            PIcon { Layout.alignment: Qt.AlignHCenter; name: "circle-check"; size: GooseMetrics.px(26); stroke: 1.5; color: P.teal }
            Text { Layout.alignment: Qt.AlignHCenter; text: "Nothing owed either way"; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13) }
            AddChip { Layout.alignment: Qt.AlignHCenter; objectName: "add_ledger"; label: "Lent, borrowed, favour"; hot: true; solid: true; onClicked: ledger.fieldRequested("ledger", "add") }
        }
    }
    GridLayout {
        id: twoColumns
        visible: ledger.entries.length > 0
        anchors { left: parent.left; right: parent.right; top: parent.top }
        columns: ledger.compact ? 1 : 3
        columnSpacing: 0
        rowSpacing: GooseMetrics.px(12)
        Repeater {
            model: [{key: "they_owe", label: "They owe you", icon: "arrow-down", color: "#A8B99A", list: ledger.theyOwe},
                    {key: "mid"},
                    {key: "i_owe", label: "You owe them", icon: "arrow-up", color: "#F2889B", list: ledger.iOwe}]
            delegate: Loader {
                id: slot
                required property var modelData
                Layout.fillWidth: modelData.key !== "mid"
                Layout.preferredWidth: modelData.key === "mid" ? GooseMetrics.px(44) : 1
                Layout.fillHeight: true
                Layout.alignment: Qt.AlignTop
                visible: modelData.key !== "mid" || !ledger.compact
                sourceComponent: modelData.key === "mid" ? middle : listColumn
                Component {
                    id: listColumn
                    ColumnLayout {
                        spacing: GooseMetrics.px(8)
                        objectName: "ledger_" + slot.modelData.key
                        RowLayout {
                            spacing: GooseMetrics.px(8)
                            PIcon { name: slot.modelData.icon; size: GooseMetrics.px(14); stroke: 2.4; color: slot.modelData.color }
                            Text { text: slot.modelData.label; color: slot.modelData.color; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10.5); font.weight: Font.Bold; font.letterSpacing: 1; font.capitalization: Font.AllUppercase }
                            Item { Layout.fillWidth: true }
                            AddChip { small: true; iconOnly: true; onClicked: ledger.fieldRequested("ledger", "add:" + slot.modelData.key) }
                        }
                        Repeater {
                            model: slot.modelData.list
                            delegate: Rectangle {
                                id: card
                                required property var modelData
                                readonly property var look: ledger.statusStyle(modelData.entry.status || "open")
                                Layout.fillWidth: true
                                implicitHeight: GooseMetrics.px(52)
                                radius: GooseMetrics.px(11)
                                color: cardArea.containsMouse ? P.controlHover : P.control
                                border.width: GooseMetrics.border
                                border.color: P.line
                                objectName: "ledgerEntry_" + modelData.at
                                RowLayout {
                                    anchors { fill: parent; leftMargin: GooseMetrics.px(10); rightMargin: GooseMetrics.px(10) }
                                    spacing: GooseMetrics.px(10)
                                    Rectangle {
                                        Layout.preferredWidth: GooseMetrics.px(34); Layout.preferredHeight: GooseMetrics.px(34); radius: GooseMetrics.px(9); color: "#0B0C0D"
                                        Text { anchors.centerIn: parent; text: card.modelData.entry.amount ? "💶" : "📦"; font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(18) }
                                    }
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 0
                                        Text { Layout.fillWidth: true; text: card.modelData.entry.value; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); font.weight: Font.DemiBold; elide: Text.ElideRight }
                                        Text {
                                            Layout.fillWidth: true
                                            text: [card.modelData.entry.amount, Person.entryDate(card.modelData.entry.date || "")].filter(bit => bit && bit.length).join(" · ")
                                            visible: text.length > 0
                                            color: P.subtle
                                            font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 0.5; font.capitalization: Font.AllUppercase
                                        }
                                    }
                                    Rectangle {
                                        implicitWidth: statusText.implicitWidth + GooseMetrics.px(14); implicitHeight: GooseMetrics.px(20); radius: GooseMetrics.px(6); color: card.look.fill
                                        Text { id: statusText; anchors.centerIn: parent; text: card.modelData.entry.status || "open"; color: card.look.ink; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.Bold; font.letterSpacing: 0.6; font.capitalization: Font.AllUppercase }
                                    }
                                }
                                MouseArea { id: cardArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: ledger.fieldRequested("ledger", "edit:" + card.modelData.at) }
                            }
                        }
                    }
                }
                Component {
                    id: middle
                    Item {
                        implicitWidth: GooseMetrics.px(44)
                        implicitHeight: GooseMetrics.px(80)
                        ColumnLayout {
                            anchors.fill: parent
                            spacing: GooseMetrics.px(8)
                            Rectangle { Layout.alignment: Qt.AlignHCenter; Layout.fillHeight: true; width: 1; color: P.lineStrong }
                            PIcon { Layout.alignment: Qt.AlignHCenter; name: "arrow-left-right"; size: GooseMetrics.px(18); stroke: 1.8; color: P.subtle }
                            Rectangle { Layout.alignment: Qt.AlignHCenter; Layout.fillHeight: true; width: 1; color: P.lineStrong }
                        }
                    }
                }
            }
        }
    }
}
