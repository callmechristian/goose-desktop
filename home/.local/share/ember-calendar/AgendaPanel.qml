pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "icons" as Icons
import "Style.js" as Style
import "Calendar.js" as Calendar

Rectangle {
    id: panel
    required property CalendarStore calendarModel
    property color accentColor: Style.accent
    property string fontFamily: Style.font
    readonly property var dayEvents: Calendar.agendaForDay(calendarModel.events, calendarModel.selectedDate)
    signal createRequested()
    signal editRequested(var event)
    color: Style.surface
    ColumnLayout {
        anchors.fill: parent; anchors.margins: 22; spacing: 18
        RowLayout {
            Layout.fillWidth: true
            ColumnLayout {
                Layout.fillWidth: true; spacing: 6
                Text { text: "AGENDA"; color: Style.quiet; font.family: panel.fontFamily; font.pixelSize: 10; font.letterSpacing: 1.7 }
                Text { text: Qt.formatDate(Calendar.parseDate(panel.calendarModel.selectedDate), "dddd"); color: Style.text; font.family: panel.fontFamily; font.pixelSize: 23; font.weight: Font.Medium; font.letterSpacing: -0.5 }
                Text { text: Qt.formatDate(Calendar.parseDate(panel.calendarModel.selectedDate), "d MMMM yyyy"); color: Style.muted; font.family: panel.fontFamily; font.pixelSize: 12 }
            }
            CalButton { iconName: "plus"; quiet: true; accentColor: panel.accentColor; fontFamily: panel.fontFamily; tip: "Add an event on this day"; enabled: panel.calendarModel.ready; onClicked: panel.createRequested() }
        }
        Rectangle { Layout.fillWidth: true; height: 1; color: Style.border }
        RowLayout {
            Layout.fillWidth: true; spacing: 7
            Rectangle { width: 6; height: 6; radius: 3; color: panel.accentColor }
            Text { text: panel.dayEvents.length === 1 ? "1 event" : panel.dayEvents.length + " events"; color: Style.muted; font.family: panel.fontFamily; font.pixelSize: 11 }
            Item { Layout.fillWidth: true }
            Text { text: panel.calendarModel.calendar.local === false ? "SYNCED" : "LOCAL"; color: Style.quiet; font.family: panel.fontFamily; font.pixelSize: 9; font.letterSpacing: 1 }
        }
        Item {
            Layout.fillWidth: true; Layout.fillHeight: true
            Column {
                visible: panel.dayEvents.length === 0 && panel.calendarModel.ready
                anchors { left: parent.left; right: parent.right; top: parent.top; topMargin: 56 } spacing: 13
                Rectangle {
                    width: 36; height: 36; radius: 10; color: Style.raised
                    Icons.GooseIcon { anchors.centerIn: parent; name: "calendar"; size: 23; color: panel.accentColor }
                }
                Text { text: "Room for what matters."; color: Style.text; font.family: panel.fontFamily; font.pixelSize: 15 }
                Text { width: parent.width; text: "Nothing planned for this day.\nClick the week grid or add an event."; color: Style.quiet; font.family: panel.fontFamily; font.pixelSize: 12; lineHeight: 1.5; wrapMode: Text.Wrap }
                CalButton { text: "Add an event"; iconName: "plus"; quiet: true; accentColor: panel.accentColor; fontFamily: panel.fontFamily; onClicked: panel.createRequested() }
            }
            ListView {
                anchors.fill: parent; clip: true; spacing: 10
                model: panel.dayEvents
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { width: 5 }
                delegate: Rectangle {
                    id: entry
                    required property var modelData
                    width: ListView.view.width
                    implicitHeight: cardContent.implicitHeight + 28
                    radius: 7
                    color: hover.containsMouse ? Style.raised : Style.background
                    border.color: hover.containsMouse ? Style.tint(panel.accentColor, 0.35) : Style.border
                    ColumnLayout {
                        id: cardContent
                        anchors { left: parent.left; right: parent.right; top: parent.top; margins: 14 } spacing: 9
                        RowLayout {
                            Layout.fillWidth: true
                            Text { text: Calendar.timeLabel(entry.modelData); color: panel.calendarModel.colorFor(entry.modelData.calendarId); font.family: panel.fontFamily; font.pixelSize: 11; font.weight: Font.Medium }
                            Item { Layout.fillWidth: true }
                            Icons.GooseIcon { visible: entry.modelData.recurring; name: "repeat"; size: 12; color: Style.quiet }
                        }
                        Text { Layout.fillWidth: true; text: entry.modelData.summary || "Untitled event"; color: Style.text; font.family: panel.fontFamily; font.pixelSize: 15; font.weight: Font.Medium; wrapMode: Text.Wrap; textFormat: Text.PlainText }
                        Text { visible: !!entry.modelData.location; Layout.fillWidth: true; text: entry.modelData.location || ""; color: Style.muted; font.family: panel.fontFamily; font.pixelSize: 12; wrapMode: Text.Wrap; textFormat: Text.PlainText }
                        Text { visible: !!entry.modelData.description; Layout.fillWidth: true; text: entry.modelData.description || ""; color: Style.quiet; font.family: panel.fontFamily; font.pixelSize: 11; maximumLineCount: 3; elide: Text.ElideRight; wrapMode: Text.Wrap; lineHeight: 1.3; textFormat: Text.PlainText }
                    }
                    MouseArea { id: hover; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: panel.editRequested(entry.modelData) }
                }
            }
        }
        ColumnLayout {
            Layout.fillWidth: true; spacing: 7
            Rectangle { Layout.fillWidth: true; height: 1; color: Style.border }
            Text { text: panel.calendarModel.calendar.local === false ? "Synced with Google Calendar." : "Your calendar, on this computer."; color: Style.quiet; font.family: panel.fontFamily; font.pixelSize: 10 }
        }
    }
}
