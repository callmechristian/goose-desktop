//@ pragma AppId ember-calendar
pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import Quickshell.Io
import "Calendar.js" as Calendar
import "Style.js" as Style

ShellRoot {
    id: app
    property alias mainWindow: window
    property alias mainContent: mainSurface
    property alias calendarModel: calendarStore
    property alias eventEditor: editor
    property alias weekGrid: grid
    property alias settingsPopup: settings
    readonly property color accentColor: calendarStore.settings.accent
    readonly property string fontFamily: calendarStore.settings.fontFamily
    readonly property bool dialogOpen: editor.opened || settings.opened
    property bool closePending: false
    property bool closePendingSettings: false
    Component.onCompleted: { Qt.application.name = "ember-calendar"; Qt.application.displayName = "Ember Calendar"; }
    function newEvent(day, minute): void {
        let event = Calendar.newDraft(day || calendarStore.selectedDate, minute === undefined ? new Date().getHours() * 60 : Math.max(0, minute), calendarStore.calendar.id);
        if (minute === -1) { event.allDay = true; event.start = day; event.end = Calendar.dateKey(Calendar.addDays(day, 1)); }
        editor.openEvent(event);
    }
    function finishPendingClose(): void {
        if (!closePending || calendarStore.saving || calendarStore.settingsSaving) return;
        Qt.callLater(() => {
            if (calendarStore.saving || calendarStore.settingsSaving) return;
            if (calendarStore.mutationError || calendarStore.settingsError) {
                app.closePending = false; window.visible = true;
                if (app.closePendingSettings) settings.reopenSavedDraft(); else editor.open();
            } else Qt.quit();
        });
    }
    CalendarStore { id: calendarStore }
    IpcHandler {
        id: calendarIpc
        target: "calendar"
        function show(): void {
            window.visible = true; window.minimized = false;
            const nativeWindow = window.contentItem.Window.window;
            if (nativeWindow) { nativeWindow.raise(); nativeWindow.requestActivate(); }
        }
        function openDay(day: string): bool {
            if (!Calendar.parseDate(day)) return false;
            calendarStore.selectedDate = day;
            calendarStore.refresh();
            grid.scrollToHour(calendarStore.settings.startHour);
            calendarIpc.show();
            return true;
        }
        function state(): string {
            return JSON.stringify({ready: calendarStore.ready, online: calendarStore.online, error: calendarStore.error, events: calendarStore.events.length,
                selectedDate: calendarStore.selectedDate, week: calendarStore.days, settings: calendarStore.settings,
                editorOpen: editor.opened, settingsOpen: settings.opened, timezone: calendarStore.timezone});
        }
    }
    FloatingWindow {
        id: window
        objectName: "calendarWindow"
        title: "Ember Calendar"
        color: Style.background
        implicitWidth: 1280; implicitHeight: 820
        minimumSize: Qt.size(880, 580)
        visible: true
        onVisibleChanged: if (!visible) {
            if (calendarStore.saving || calendarStore.settingsSaving) { app.closePending = true; app.closePendingSettings = settings.opened || settings.applying; }
            else Qt.quit();
        }
        Item {
            id: mainSurface
            anchors.fill: parent
            ColumnLayout {
                id: mainContentLayout
                anchors.fill: parent
                spacing: 0
                Rectangle {
                    Layout.fillWidth: true; implicitHeight: 97; color: Style.background
                    MouseArea {
                        objectName: "windowDragArea"
                        anchors.fill: parent
                        acceptedButtons: Qt.LeftButton
                        enabled: !app.dialogOpen
                        cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                        onPressed: window.startSystemMove()
                    }
                    Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: Style.border }
                    RowLayout {
                        anchors { fill: parent; leftMargin: 27; rightMargin: 24; topMargin: 16; bottomMargin: 17 } spacing: 13
                        ColumnLayout {
                            spacing: 7; Layout.fillWidth: true
                            RowLayout {
                                spacing: 8
                                Rectangle { width: 7; height: 7; radius: 4; color: app.accentColor }
                                Text { text: "EMBER"; color: Style.quiet; font.family: app.fontFamily; font.pixelSize: 10; font.letterSpacing: 2.2 }
                                Text { text: "/"; color: Style.border; font.family: app.fontFamily; font.pixelSize: 12 }
                                Text { text: calendarStore.calendar.name || "Personal"; color: Style.muted; font.family: app.fontFamily; font.pixelSize: 11 }
                            }
                            Text { text: Calendar.rangeLabel(calendarStore.days); color: Style.text; font.family: app.fontFamily; font.pixelSize: window.width < 1050 ? 22 : 26; font.weight: Font.Medium; font.letterSpacing: -0.8; elide: Text.ElideRight; Layout.fillWidth: true }
                        }
                        CalButton { objectName: "previousWeek"; iconName: "chevron-left"; quiet: true; accentColor: app.accentColor; fontFamily: app.fontFamily; tip: "Previous week · Left arrow"; onClicked: calendarStore.navigate(-1) }
                        CalButton { objectName: "todayButton"; text: "Today"; accentColor: app.accentColor; fontFamily: app.fontFamily; tip: "Go to today · T"; onClicked: { calendarStore.today(); grid.scrollToHour(calendarStore.settings.startHour); } }
                        CalButton { objectName: "nextWeek"; iconName: "chevron-right"; quiet: true; accentColor: app.accentColor; fontFamily: app.fontFamily; tip: "Next week · Right arrow"; onClicked: calendarStore.navigate(1) }
                        Rectangle { Layout.leftMargin: 2; Layout.rightMargin: 3; width: 1; height: 24; color: Style.border }
                        CalButton { objectName: "newEventButton"; text: "New event"; iconName: "plus"; primary: true; accentColor: app.accentColor; fontFamily: app.fontFamily; enabled: calendarStore.ready; tip: "Create an event · N"; onClicked: app.newEvent() }
                        CalButton { objectName: "settingsButton"; iconName: "ellipsis"; quiet: true; accentColor: app.accentColor; fontFamily: app.fontFamily; tip: "Appearance and layout"; enabled: calendarStore.ready; onClicked: settings.open() }
                    }
                }
                Rectangle {
                    visible: calendarStore.error.length > 0
                    Layout.fillWidth: true; implicitHeight: errorText.implicitHeight + 23; color: "#231A17"
                    RowLayout {
                        anchors { fill: parent; leftMargin: 24; rightMargin: 24; topMargin: 8; bottomMargin: 8 }
                        Text { id: errorText; Layout.fillWidth: true; text: calendarStore.error; color: Style.danger; font.family: app.fontFamily; font.pixelSize: 12; wrapMode: Text.Wrap; textFormat: Text.PlainText }
                        CalButton { objectName: "retryBackend"; text: "Retry"; quiet: true; accentColor: app.accentColor; fontFamily: app.fontFamily; onClicked: calendarStore.retry() }
                    }
                }
                SplitView {
                    id: split
                    Layout.fillWidth: true; Layout.fillHeight: true
                    orientation: Qt.Horizontal
                    handle: Rectangle {
                        implicitWidth: 5; color: SplitHandle.hovered || SplitHandle.pressed ? Style.tint(app.accentColor, 0.35) : Style.border
                        Rectangle { anchors.centerIn: parent; width: 1; height: 32; radius: 1; color: SplitHandle.hovered ? app.accentColor : Style.quiet; opacity: 0.4 }
                    }
                    onResizingChanged: if (!resizing && calendarStore.ready) dividerSave.restart()
                    WeekGrid {
                        id: grid; objectName: "weekGrid"
                        SplitView.fillWidth: true; SplitView.minimumWidth: 580
                        calendarModel: calendarStore; accentColor: app.accentColor; fontFamily: app.fontFamily
                        onCreateRequested: (day, minute) => { if (calendarStore.ready) app.newEvent(day, minute); }
                        onEditRequested: event => editor.openEvent(event)
                    }
                    AgendaPanel {
                        id: agenda; objectName: "agendaPanel"
                        SplitView.preferredWidth: calendarStore.settings.agendaWidth; SplitView.minimumWidth: 240; SplitView.maximumWidth: 480
                        calendarModel: calendarStore; accentColor: app.accentColor; fontFamily: app.fontFamily
                        onCreateRequested: app.newEvent()
                        onEditRequested: event => editor.openEvent(event)
                    }
                }
                Rectangle {
                    Layout.fillWidth: true; height: 28; color: Style.background
                    Rectangle { width: parent.width; height: 1; color: Style.border }
                    RowLayout {
                        anchors { fill: parent; leftMargin: 24; rightMargin: 24 } spacing: 8
                        Rectangle { width: 5; height: 5; radius: 3; color: calendarStore.ready ? "#96A78C" : app.accentColor }
                        Text { text: calendarStore.ready ? (calendarStore.calendar.local === false ? "Synced with Google Calendar" : "Saved on this computer") : calendarStore.online ? "Opening your calendar…" : "Connecting…"; color: Style.quiet; font.family: app.fontFamily; font.pixelSize: 10 }
                        Item { Layout.fillWidth: true }
                        Text { visible: calendarStore.loading; text: "Refreshing…"; color: Style.quiet; font.family: app.fontFamily; font.pixelSize: 10 }
                        Text { text: calendarStore.timezone || "Local calendar"; color: Style.quiet; font.family: app.fontFamily; font.pixelSize: 10 }
                    }
                }
            }
        }
        EventEditor { id: editor; calendarModel: calendarStore; accentColor: app.accentColor; fontFamily: app.fontFamily }
        SettingsSheet { id: settings; calendarModel: calendarStore; accentColor: app.accentColor; fontFamily: app.fontFamily }
        Shortcut { sequence: "N"; enabled: !app.dialogOpen && calendarStore.ready; onActivated: app.newEvent() }
        Shortcut { sequence: "Ctrl+N"; enabled: !app.dialogOpen && calendarStore.ready; onActivated: app.newEvent() }
        Shortcut { sequence: "T"; enabled: !app.dialogOpen; onActivated: { calendarStore.today(); grid.scrollToHour(calendarStore.settings.startHour); } }
        Shortcut { sequence: "Left"; enabled: !app.dialogOpen; onActivated: calendarStore.navigate(-1) }
        Shortcut { sequence: "Right"; enabled: !app.dialogOpen; onActivated: calendarStore.navigate(1) }
    }
    Timer {
        id: dividerSave; interval: 600
        onTriggered: {
            const width = Math.round(agenda.width);
            if (Math.abs(calendarStore.settings.agendaWidth - width) > 1) calendarStore.saveSettings(Object.assign({}, calendarStore.settings, {agendaWidth: width}));
        }
    }
    Connections {
        target: calendarStore
        function onSettingsChanged() {
            agenda.SplitView.preferredWidth = calendarStore.settings.agendaWidth;
        }
        function onSavingChanged() {
            app.finishPendingClose();
        }
        function onSettingsSavingChanged() { app.finishPendingClose(); }
    }
}
