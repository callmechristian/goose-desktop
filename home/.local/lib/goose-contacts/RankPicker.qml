pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "PersonLogic.js" as Person

// The preferred-channel ranking (CONTACTS-HUB.md 11.1): the channels they like best, in order; drag a row by its grip to
// reorder; the ban button marks a channel as "never" (a rose dashed row at the end); the tiles under "Not used" add a
// channel at the bottom. The value is the ordered list; a leading "!" marks never ("whatsapp", "signal", "!call").
Item {
    id: rank
    property var field: ({})
    property var value: null
    property var schema: ({vocab: {}})
    signal edited(var next)
    readonly property var list: Person.listOf(value)
    readonly property var order: Person.rankOrder(list)
    readonly property var never: Person.rankNever(list)
    readonly property var vocab: Person.vocabList(schema, field.vocab)
    readonly property var unused: vocab.filter(entry => order.indexOf(entry.key) < 0 && never.indexOf(entry.key) < 0)
    readonly property real rowHeight: GooseMetrics.px(50)
    readonly property real gap: GooseMetrics.px(7)
    readonly property int rows: order.length + never.length
    implicitHeight: rowsArea.height + unusedColumn.implicitHeight + GooseMetrics.px(18)
    implicitWidth: GooseMetrics.px(320)
    objectName: "rankPicker"

    function entry(key) { return Person.entryOf(schema, field.vocab, key); }
    function emit(order, never) { edited(Person.rankCompose(order, never)); }
    function move(from, to) {
        const next = order.slice();
        const item = next.splice(from, 1)[0];
        next.splice(Math.max(0, Math.min(next.length, to)), 0, item);
        emit(next, never);
    }

    Item {
        id: rowsArea
        width: parent.width
        height: Math.max(rank.rowHeight, rank.rows * (rank.rowHeight + rank.gap) - rank.gap)
        Repeater {
            model: rank.order
            delegate: Item {
                id: row
                required property string modelData
                required property int index
                property bool dragging: false
                width: rowsArea.width
                height: rank.rowHeight
                y: index * (rank.rowHeight + rank.gap)
                z: dragging ? 5 : 1
                objectName: "rankRow_" + index
                Behavior on y { enabled: !row.dragging; NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                Rectangle {
                    anchors.fill: parent
                    radius: GooseMetrics.px(12)
                    border.width: GooseMetrics.border
                    border.color: row.index === 0 || row.dragging ? P.accentLine : P.lineStrong
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop { position: 0; color: row.index === 0 || row.dragging ? Qt.rgba(0.949, 0.502, 0.227, 0.18) : P.control }
                        GradientStop { position: 1; color: row.index === 0 || row.dragging ? Qt.rgba(0.949, 0.502, 0.227, 0.05) : P.control }
                    }
                }
                RowLayout {
                    anchors { fill: parent; leftMargin: GooseMetrics.px(8); rightMargin: GooseMetrics.px(8) }
                    spacing: GooseMetrics.px(10)
                    Rectangle {
                        Layout.preferredWidth: GooseMetrics.px(28); Layout.preferredHeight: GooseMetrics.px(28); radius: GooseMetrics.px(8)
                        color: row.index === 0 ? P.ember : "#0B0C0D"
                        Text { anchors.centerIn: parent; text: row.index + 1; color: row.index === 0 ? P.onAccent : P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(13); font.weight: Font.Bold }
                    }
                    PIcon { name: rank.entry(row.modelData).icon || row.modelData; size: GooseMetrics.px(20); stroke: 1.8; color: row.index === 0 ? P.accentText : P.muted }
                    Text { Layout.fillWidth: true; text: rank.entry(row.modelData).label; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(14.5); font.weight: Font.Bold }
                    ContactButton { objectName: "neverButton_" + row.index; iconName: "ban"; implicitWidth: GooseMetrics.px(30); implicitHeight: GooseMetrics.px(30); Accessible.name: "Never use this channel"; onClicked: rank.emit(rank.order.filter((key, at) => at !== row.index), rank.never.concat([row.modelData])) }
                    ContactButton { iconName: "x"; implicitWidth: GooseMetrics.px(30); implicitHeight: GooseMetrics.px(30); Accessible.name: "Remove from the ranking"; onClicked: rank.emit(rank.order.filter((key, at) => at !== row.index), rank.never) }
                    Item {
                        Layout.preferredWidth: GooseMetrics.px(26); Layout.preferredHeight: GooseMetrics.px(34)
                        PIcon { anchors.centerIn: parent; name: "grip-dots"; size: GooseMetrics.px(18); stroke: 1.6; color: P.muted }
                        MouseArea {
                            id: grip
                            objectName: "grip_" + row.index
                            anchors.fill: parent
                            cursorShape: Qt.SizeVerCursor
                            drag.target: row
                            drag.axis: Drag.YAxis
                            drag.minimumY: -rank.rowHeight / 2
                            drag.maximumY: (rank.order.length - 0.5) * (rank.rowHeight + rank.gap)
                            onPressed: row.dragging = true
                            onReleased: {
                                const target = Math.round(row.y / (rank.rowHeight + rank.gap));
                                row.dragging = false;
                                row.y = Qt.binding(() => row.index * (rank.rowHeight + rank.gap));
                                if (target !== row.index) rank.move(row.index, target);
                            }
                        }
                    }
                }
            }
        }
        Repeater {
            model: rank.never
            delegate: Item {
                id: neverRow
                required property string modelData
                required property int index
                width: rowsArea.width
                height: rank.rowHeight
                y: (rank.order.length + index) * (rank.rowHeight + rank.gap)
                objectName: "neverRow_" + index
                DashedRect { anchors.fill: parent; radius: GooseMetrics.px(12); dash: P.rgba("#F2889B", 0.45) }
                RowLayout {
                    anchors { fill: parent; leftMargin: GooseMetrics.px(8); rightMargin: GooseMetrics.px(8) }
                    spacing: GooseMetrics.px(10)
                    Rectangle { Layout.preferredWidth: GooseMetrics.px(28); Layout.preferredHeight: GooseMetrics.px(28); radius: GooseMetrics.px(8); color: P.rgba("#F2889B", 0.15); PIcon { anchors.centerIn: parent; name: "x"; size: GooseMetrics.px(14); stroke: 2.6; color: P.danger } }
                    PIcon { name: rank.entry(neverRow.modelData).icon || neverRow.modelData; size: GooseMetrics.px(20); stroke: 1.8; color: "#C98A96" }
                    Text { Layout.fillWidth: true; text: rank.entry(neverRow.modelData).label + " · never"; color: "#C98A96"; font.family: Style.font; font.pixelSize: GooseMetrics.px(14.5); font.weight: Font.Bold }
                    ContactButton { iconName: "undo-2"; implicitWidth: GooseMetrics.px(30); implicitHeight: GooseMetrics.px(30); Accessible.name: "Allow this channel again"; onClicked: rank.emit(rank.order, rank.never.filter((key, at) => at !== neverRow.index)) }
                }
            }
        }
        Item {
            visible: rank.rows === 0
            anchors.fill: parent
            DashedRect { anchors.fill: parent; radius: GooseMetrics.px(12); dash: P.ghostLine }
            Text { anchors.centerIn: parent; text: "Tap a channel below to start the ranking"; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13) }
        }
    }
    Column {
        id: unusedColumn
        anchors { left: parent.left; right: parent.right; top: rowsArea.bottom; topMargin: GooseMetrics.px(16) }
        spacing: GooseMetrics.px(8)
        visible: rank.unused.length > 0
        Text { text: "Not used · tap to add"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 1.1; font.capitalization: Font.AllUppercase }
        Flow {
            width: parent.width
            spacing: GooseMetrics.px(8)
            Repeater {
                model: rank.unused
                delegate: Rectangle {
                    id: tile
                    required property var modelData
                    width: GooseMetrics.px(56); height: GooseMetrics.px(44); radius: GooseMetrics.px(11)
                    color: tileArea.containsMouse ? P.controlHover : P.control
                    border.width: GooseMetrics.border
                    border.color: P.line
                    objectName: "unused_" + modelData.key
                    PIcon { anchors.centerIn: parent; name: tile.modelData.icon || tile.modelData.key; size: GooseMetrics.px(20); stroke: 1.7; color: P.muted }
                    MouseArea { id: tileArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: rank.emit(rank.order.concat([tile.modelData.key]), rank.never) }
                }
            }
        }
    }
}
