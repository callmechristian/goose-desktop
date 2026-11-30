pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "PersonLogic.js" as Person

// Best time to reach (CONTACTS-HUB.md 11.1, 11.3): pick a brush (Best, Good, Ok, Avoid, eraser), drag over the week to
// paint it, or fill a whole pattern at once (Evenings, Weekends, Lunch, Clear). The grid is in THEIR local time. The value
// is the flat list of 168 levels (day * 24 + hour, Monday first).
ColumnLayout {
    id: picker
    property var field: ({})
    property var value: null
    property var schema: ({vocab: {}})
    property var clock: null
    signal edited(var next)
    property int brush: 1
    property string range: ""
    readonly property var grid: Person.gridOf(value)
    spacing: GooseMetrics.px(10)
    objectName: "heatPicker"

    function fill(days, from, to) {
        let next = grid.slice();
        for (const day of days) for (let hour = from; hour <= to; hour++) next[day * 24 + hour] = brush;
        edited(next);
    }
    readonly property var brushes: [
        {level: 1, label: "Best", color: "#F2803A"}, {level: 2, label: "Good", color: "#C9692F"}, {level: 3, label: "Ok", color: "#8C4A25"},
        {level: 4, label: "Avoid", color: "#B3677A"}]

    RowLayout {
        Layout.fillWidth: true
        spacing: GooseMetrics.px(6)
        Repeater {
            model: picker.brushes
            delegate: Rectangle {
                id: chip
                required property var modelData
                readonly property bool on: picker.brush === modelData.level
                implicitHeight: GooseMetrics.px(32)
                implicitWidth: chipRow.implicitWidth + GooseMetrics.px(20)
                radius: height / 2
                color: on ? P.control : "transparent"
                border.width: on ? 1.5 : GooseMetrics.border
                border.color: on ? "#FFFFFF" : P.lineStrong
                objectName: "brush_" + modelData.level
                Row {
                    id: chipRow
                    anchors.centerIn: parent
                    spacing: GooseMetrics.px(7)
                    Rectangle { anchors.verticalCenter: parent.verticalCenter; width: GooseMetrics.px(12); height: width; radius: 3; color: chip.modelData.color }
                    Text { anchors.verticalCenter: parent.verticalCenter; text: chip.modelData.label; color: chip.on ? P.text : P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); font.weight: Font.DemiBold }
                }
                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: picker.brush = chip.modelData.level }
            }
        }
        Rectangle {
            id: eraser
            readonly property bool on: picker.brush === 0
            implicitHeight: GooseMetrics.px(32); implicitWidth: GooseMetrics.px(36); radius: height / 2
            color: on ? P.control : "transparent"
            border.width: on ? 1.5 : GooseMetrics.border
            border.color: on ? "#FFFFFF" : P.lineStrong
            objectName: "brush_0"
            PIcon { anchors.centerIn: parent; name: "eraser"; size: GooseMetrics.px(15); stroke: 1.9; color: eraser.on ? P.text : P.muted }
            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: picker.brush = 0 }
        }
        Item { Layout.fillWidth: true }
    }
    Flow {
        Layout.fillWidth: true
        spacing: GooseMetrics.px(6)
        Repeater {
            model: [{key: "evenings", label: "Evenings"}, {key: "weekends", label: "Weekends"}, {key: "lunch", label: "Lunch"}, {key: "clear", label: "Clear"}]
            delegate: Rectangle {
                id: quick
                required property var modelData
                implicitHeight: GooseMetrics.px(28)
                implicitWidth: quickText.implicitWidth + GooseMetrics.px(22)
                radius: height / 2
                color: quickArea.containsMouse ? P.controlHover : P.control
                border.width: GooseMetrics.border
                border.color: P.lineStrong
                objectName: "quick_" + modelData.key
                Text { id: quickText; anchors.centerIn: parent; text: quick.modelData.label; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); font.weight: Font.DemiBold }
                MouseArea {
                    id: quickArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (quick.modelData.key === "clear") picker.edited([]);
                        else if (quick.modelData.key === "evenings") picker.fill([0, 1, 2, 3, 4, 5, 6], 18, 21);
                        else if (quick.modelData.key === "weekends") picker.fill([5, 6], 9, 20);
                        else picker.fill([0, 1, 2, 3, 4], 12, 13);
                    }
                }
            }
        }
    }
    HeatGrid {
        id: heat
        Layout.fillWidth: true
        Layout.preferredHeight: implicitHeight
        grid: picker.grid
        paintable: true
        brush: picker.brush
        nowDay: picker.clock ? picker.clock.weekday : -1
        nowHour: picker.clock ? picker.clock.hour : -1
        onPainted: (next, range) => { picker.range = range; picker.edited(next); }
    }
    RowLayout {
        Layout.fillWidth: true
        Rectangle {
            visible: picker.range.length > 0
            implicitHeight: GooseMetrics.px(28)
            implicitWidth: rangeText.implicitWidth + GooseMetrics.px(24)
            radius: GooseMetrics.px(8)
            color: P.control
            border.width: GooseMetrics.border
            border.color: P.lineStrong
            Text { id: rangeText; objectName: "heatRange"; anchors.centerIn: parent; text: picker.range; color: P.text; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10.5); font.weight: Font.Bold; font.letterSpacing: 0.8 }
        }
        Item { Layout.fillWidth: true }
        Text { text: "Drag to paint"; color: P.accentText; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.Bold; font.letterSpacing: 1; font.capitalization: Font.AllUppercase }
    }
}
