pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "icons" as Icons
import "Calendar.js" as Calendar
import "Style.js" as Style

Rectangle {
    id: grid
    required property CalendarStore calendarModel
    property color accentColor: Style.accent
    property string fontFamily: Style.font
    readonly property var days: calendarModel.days
    readonly property real hourHeight: calendarModel.settings.hourHeight
    readonly property real gutterWidth: 55
    readonly property real dayWidth: (width - gutterWidth) / 7
    readonly property int allDayRows: Math.min(3, Math.max(1, ...days.map(day => Calendar.allDayForDay(calendarModel.events, day).length)))
    property date now: new Date()
    property bool positioned: false
    signal createRequested(string date, int minute)
    signal editRequested(var event)
    color: Style.background
    clip: true
    function scrollToHour(hour): void { hours.contentY = Math.max(0, Math.min(hours.contentHeight - hours.height, hour * hourHeight)); }
    function eventColor(event): color { return calendarModel.colorFor(event.calendarId); }
    onHourHeightChanged: if (positioned) scrollToHour(calendarModel.settings.startHour)
    Timer { interval: 30000; running: true; repeat: true; onTriggered: grid.now = new Date() }
    Connections { target: grid.calendarModel; function onReadyChanged() { if (grid.calendarModel.ready && !grid.positioned) { grid.scrollToHour(grid.calendarModel.settings.startHour); grid.positioned = true; } } }
    ColumnLayout {
        anchors.fill: parent
        spacing: 0
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: 76
            Row {
                x: grid.gutterWidth
                Repeater {
                    model: grid.days
                    delegate: Rectangle {
                        id: dayHeader
                        required property string modelData
                        width: grid.dayWidth; height: 76
                        readonly property bool today: modelData === Calendar.dateKey(grid.now)
                        readonly property bool selected: modelData === grid.calendarModel.selectedDate
                        color: selected ? Style.surface : "transparent"
                        Rectangle { anchors.right: parent.right; height: parent.height; width: 1; color: Style.border; opacity: 0.6 }
                        Column {
                            anchors.centerIn: parent; spacing: 6
                            Text { anchors.horizontalCenter: parent.horizontalCenter; text: Qt.formatDate(Calendar.parseDate(dayHeader.modelData), "ddd").toUpperCase(); color: dayHeader.today ? grid.accentColor : Style.muted; font.family: grid.fontFamily; font.pixelSize: 10; font.letterSpacing: 1.4 }
                            Rectangle {
                                anchors.horizontalCenter: parent.horizontalCenter; width: 29; height: 29; radius: 15; color: dayHeader.today ? grid.accentColor : "transparent"
                                Text { anchors.centerIn: parent; text: Calendar.parseDate(dayHeader.modelData).getDate(); color: dayHeader.today ? Style.background : Style.text; font.family: grid.fontFamily; font.pixelSize: 18; font.weight: Font.Medium }
                            }
                        }
                        Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: selected ? 2 : 1; color: selected ? grid.accentColor : Style.border }
                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: grid.calendarModel.selectedDate = dayHeader.modelData }
                    }
                }
            }
            Text { x: 10; anchors.verticalCenter: parent.verticalCenter; text: "W" + Calendar.weekNumber(grid.days[0]); color: Style.quiet; font.family: grid.fontFamily; font.pixelSize: 10 }
        }
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: grid.allDayRows * 23 + 12
            Text { x: 8; y: 12; text: "all-day"; color: Style.quiet; font.family: grid.fontFamily; font.pixelSize: 10 }
            Row {
                x: grid.gutterWidth
                Repeater {
                    model: grid.days
                    delegate: Item {
                        id: dayLane
                        required property string modelData
                        readonly property var dayEvents: Calendar.allDayForDay(grid.calendarModel.events, modelData)
                        width: grid.dayWidth; height: grid.allDayRows * 23 + 12
                        Rectangle { anchors.fill: parent; color: dayLane.modelData === grid.calendarModel.selectedDate ? Style.tint(grid.accentColor, 0.025) : "transparent" }
                        Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: Style.border; opacity: 0.65 }
                        MouseArea { anchors.fill: parent; onDoubleClicked: { grid.calendarModel.selectedDate = dayLane.modelData; grid.createRequested(dayLane.modelData, -1); } }
                        Column {
                            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 4 } spacing: 3
                            Repeater {
                                model: dayLane.dayEvents.slice(0, 3)
                                delegate: Rectangle {
                                    id: allDayCard
                                    required property var modelData
                                    readonly property color eventColor: grid.eventColor(allDayCard.modelData)
                                    width: dayLane.width - 8; height: 20; radius: 4
                                    color: Style.tint(allDayCard.eventColor, 0.17)
                                    Text { anchors.fill: parent; anchors.leftMargin: 6; anchors.rightMargin: 4; text: allDayCard.modelData.summary || "Untitled event"; color: allDayCard.eventColor; verticalAlignment: Text.AlignVCenter; elide: Text.ElideRight; font.family: grid.fontFamily; font.pixelSize: 11; textFormat: Text.PlainText }
                                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: grid.editRequested(allDayCard.modelData) }
                                }
                            }
                        }
                        Rectangle {
                            visible: dayLane.dayEvents.length > 3
                            anchors.right: parent.right; anchors.top: parent.top; anchors.margins: 3; width: 27; height: 20; radius: 4; color: Style.raised
                            Text { anchors.centerIn: parent; text: "+" + (dayLane.dayEvents.length - 3); color: Style.text; font.family: grid.fontFamily; font.pixelSize: 10 }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: grid.calendarModel.selectedDate = dayLane.modelData }
                        }
                    }
                }
            }
            Rectangle { anchors.bottom: parent.bottom; height: 1; width: parent.width; color: Style.border }
        }
        Flickable {
            id: hours
            objectName: "weekHours"
            Layout.fillWidth: true; Layout.fillHeight: true
            contentWidth: width
            contentHeight: grid.hourHeight * 24
            clip: true; boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: 7 }
            Component.onCompleted: Qt.callLater(() => { grid.scrollToHour(grid.calendarModel.settings.startHour); })
            Repeater {
                model: 24
                delegate: Item {
                    required property int index
                    y: index * grid.hourHeight; width: hours.width; height: grid.hourHeight
                    Text { x: 10; y: 5; text: Calendar.pad(index) + ":00"; color: Style.quiet; font.family: grid.fontFamily; font.pixelSize: 10 }
                    Rectangle { x: grid.gutterWidth; width: parent.width - grid.gutterWidth; height: 1; color: Style.border; opacity: 0.75 }
                    Rectangle { x: grid.gutterWidth; y: grid.hourHeight / 2; width: parent.width - grid.gutterWidth; height: 1; color: Style.border; opacity: 0.27 }
                }
            }
            Row {
                x: grid.gutterWidth
                Repeater {
                    model: grid.days
                    delegate: Item {
                        id: dayColumn
                        required property string modelData
                        readonly property var segments: Calendar.segmentsForDay(grid.calendarModel.events, modelData)
                        width: grid.dayWidth; height: hours.contentHeight
                        Rectangle { anchors.fill: parent; color: dayColumn.modelData === grid.calendarModel.selectedDate ? Style.tint(grid.accentColor, 0.025) : "transparent" }
                        Rectangle { anchors.right: parent.right; width: 1; height: parent.height; color: Style.border; opacity: 0.65 }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.CrossCursor
                            onClicked: mouse => { grid.calendarModel.selectedDate = dayColumn.modelData; grid.createRequested(dayColumn.modelData, Math.floor(mouse.y / grid.hourHeight * 60)); }
                        }
                        Repeater {
                            model: dayColumn.segments
                            delegate: Rectangle {
                                id: eventCard
                                required property var modelData
                                readonly property var event: modelData.event
                                readonly property color eventColor: grid.eventColor(event)
                                x: 4 + modelData.column * (dayColumn.width - 8) / modelData.columns
                                y: modelData.startMinute / 60 * grid.hourHeight + 1
                                width: Math.max(15, (dayColumn.width - 8) / modelData.columns - 3)
                                height: Math.max(19, (modelData.endMinute - modelData.startMinute) / 60 * grid.hourHeight - 2)
                                radius: 5
                                clip: true
                                color: cardMouse.containsMouse ? Style.tint(eventColor, 0.26) : Style.tint(eventColor, 0.17)
                                border.color: Style.tint(eventColor, 0.33)
                                Rectangle { width: 3; height: parent.height; color: eventCard.eventColor; radius: 2 }
                                Column {
                                    anchors { left: parent.left; right: parent.right; top: parent.top; margins: 7 } spacing: 4
                                    Text { width: parent.width; text: eventCard.event.summary || "Untitled event"; color: Style.text; font.family: grid.fontFamily; font.pixelSize: 12; font.weight: Font.Medium; elide: Text.ElideRight; wrapMode: eventCard.height > 55 ? Text.Wrap : Text.NoWrap; maximumLineCount: 2; textFormat: Text.PlainText }
                                    RowLayout {
                                        visible: eventCard.height > 43; width: parent.width; spacing: 4
                                        Icons.GooseIcon { visible: eventCard.modelData.startsBefore; name: "corner-down-right"; size: 12; color: eventCard.eventColor }
                                        Text { Layout.fillWidth: true; text: Calendar.clock(eventCard.event.start); color: eventCard.eventColor; font.family: grid.fontFamily; font.pixelSize: 10; elide: Text.ElideRight }
                                        Icons.GooseIcon { visible: eventCard.event.recurring; name: "repeat"; size: 12; color: eventCard.eventColor }
                                    }
                                    Text { visible: eventCard.height > 85 && eventCard.event.location; width: parent.width; text: eventCard.event.location; color: Style.muted; font.family: grid.fontFamily; font.pixelSize: 10; elide: Text.ElideRight; textFormat: Text.PlainText }
                                }
                                MouseArea { id: cardMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: { grid.calendarModel.selectedDate = dayColumn.modelData; grid.editRequested(eventCard.event); } }
                                ToolTip.visible: cardMouse.containsMouse
                                ToolTip.delay: 700
                                ToolTip.text: event.summary + "\n" + Calendar.timeLabel(event)
                            }
                        }
                        Rectangle {
                            visible: dayColumn.modelData === Calendar.dateKey(grid.now)
                            y: Calendar.minutes(grid.now) / 60 * grid.hourHeight
                            width: parent.width; height: 1; color: grid.accentColor
                            Rectangle { x: -3; y: -3; width: 7; height: 7; radius: 4; color: grid.accentColor }
                        }
                    }
                }
            }
        }
    }
}
