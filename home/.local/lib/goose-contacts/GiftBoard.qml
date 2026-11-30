pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "PersonLogic.js" as Person

// The gift board (CONTACTS-HUB.md 11.2): idea, bought and given as three columns of small cards (an emoji tile, the gift,
// price, occasion and date). Empty columns offer a dashed "+" ghost; a card opens the gift's editor.
GridLayout {
    id: board
    property var contact: null
    property var schema: ({vocab: {}})
    property bool compact: false
    signal fieldRequested(string key, string tab)
    readonly property var gifts: contact ? Person.listOf(contact.gifts) : []
    readonly property var lanes: [
        {key: "idea", label: "Idea", icon: "lightbulb", color: "#E9C75F", ghost: "Gift idea"},
        {key: "bought", label: "Bought", icon: "package", color: "#F2803A", ghost: "Bought something"},
        {key: "given", label: "Given", icon: "check", color: "#A8B99A", ghost: "Given"}]
    columns: compact ? 1 : 3
    columnSpacing: GooseMetrics.px(12)
    rowSpacing: GooseMetrics.px(10)
    objectName: "giftBoard"

    function metaOf(entry) {
        const bits = [];
        if (entry.price) bits.push(entry.price);
        if (entry.occasion) bits.push(entry.occasion);
        if (entry.date) bits.push(Person.entryDate(entry.date));
        return bits.join(" · ");
    }
    function emojiOf(entry) {
        return Person.giftEmoji(schema, entry.value);
    }

    Repeater {
        model: board.lanes
        delegate: Rectangle {
            id: column
            required property var modelData
            readonly property var cards: {
                const found = [];
                for (let at = 0; at < board.gifts.length; at++)
                    if ((board.gifts[at].status || "idea") === modelData.key) found.push({entry: board.gifts[at], at: at});
                return found;
            }
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            Layout.fillHeight: true
            implicitHeight: colLayout.implicitHeight + 2 * GooseMetrics.px(10)
            radius: GooseMetrics.px(13)
            color: "#0E1012"
            border.width: GooseMetrics.border
            border.color: P.line
            objectName: "giftColumn_" + modelData.key
            ColumnLayout {
                id: colLayout
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: GooseMetrics.px(10) }
                spacing: GooseMetrics.px(8)
                RowLayout {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(8)
                    PIcon { name: column.modelData.icon; size: GooseMetrics.px(14); stroke: 2; color: column.cards.length ? column.modelData.color : P.disabled }
                    Text { text: column.modelData.label; color: column.cards.length ? column.modelData.color : P.disabled; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10.5); font.weight: Font.Bold; font.letterSpacing: 1.1; font.capitalization: Font.AllUppercase }
                    Item { Layout.fillWidth: true }
                    Text { text: column.cards.length; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10.5); font.weight: Font.DemiBold }
                }
                Repeater {
                    model: column.cards
                    delegate: Rectangle {
                        id: card
                        required property var modelData
                        Layout.fillWidth: true
                        implicitHeight: GooseMetrics.px(58)
                        radius: GooseMetrics.px(11)
                        color: cardArea.containsMouse ? P.controlHover : P.control
                        border.width: GooseMetrics.border
                        border.color: column.modelData.key === "bought" ? P.accentLine : P.line
                        objectName: "gift_" + modelData.at
                        RowLayout {
                            anchors { fill: parent; margins: GooseMetrics.px(9) }
                            spacing: GooseMetrics.px(10)
                            Rectangle {
                                Layout.preferredWidth: GooseMetrics.px(40); Layout.preferredHeight: GooseMetrics.px(40)
                                radius: GooseMetrics.px(10); color: "#0B0C0D"
                                Text { anchors.centerIn: parent; text: board.emojiOf(card.modelData.entry); font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(21) }
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: GooseMetrics.px(2)
                                Text { Layout.fillWidth: true; text: card.modelData.entry.value; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(13.5); font.weight: Font.DemiBold; elide: Text.ElideRight }
                                Text { Layout.fillWidth: true; visible: text.length > 0; text: board.metaOf(card.modelData.entry); color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10); font.letterSpacing: 0.5; font.capitalization: Font.AllUppercase; elide: Text.ElideRight }
                            }
                        }
                        MouseArea { id: cardArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: board.fieldRequested("gifts", "edit:" + card.modelData.at) }
                    }
                }
                Item {
                    Layout.fillWidth: true
                    visible: column.modelData.key !== "given" || column.cards.length === 0
                    implicitHeight: GooseMetrics.px(column.cards.length ? 44 : 58)
                    objectName: "add_gift_" + column.modelData.key
                    DashedRect { anchors.fill: parent; radius: GooseMetrics.px(11); dash: P.ghostLine; fill: ghostArea.containsMouse ? P.accentSoft : "transparent" }
                    Row {
                        anchors.centerIn: parent
                        spacing: GooseMetrics.px(6)
                        PIcon { anchors.verticalCenter: parent.verticalCenter; name: "plus"; size: GooseMetrics.px(14); stroke: 2.2; color: P.subtle }
                        Text { anchors.verticalCenter: parent.verticalCenter; text: column.modelData.ghost; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); font.weight: Font.DemiBold }
                    }
                    MouseArea { id: ghostArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: board.fieldRequested("gifts", "add:" + column.modelData.key) }
                }
            }
        }
    }
}
