pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "icons" as Icons
import "Calendar.js" as Calendar
import "Style.js" as Style

Popup {
    id: editor
    objectName: "eventEditor"
    required property CalendarStore calendarModel
    property color accentColor: Style.accent
    property string fontFamily: Style.font
    property var draft: ({})
    property var originalEvent: null
    property string validationError: ""
    property bool confirmDelete: false
    readonly property bool readOnly: draft.editable === false
    readonly property bool working: calendarModel.saving
    parent: Overlay.overlay
    modal: true; focus: true
    closePolicy: working ? Popup.NoAutoClose : Popup.CloseOnEscape
    width: Math.min(580, parent ? parent.width - 40 : 580)
    height: Math.min(contentColumn.implicitHeight + 48, parent ? parent.height - 40 : 740)
    x: parent ? Math.round((parent.width - width) / 2) : 0
    y: parent ? Math.round((parent.height - height) / 2) : 0
    padding: 24
    background: Rectangle { radius: 10; color: Style.surface; border.color: "#343B3D" }
    Overlay.modal: Rectangle { color: "#AA050708" }

    function change(key, value): void { const copy = Object.assign({}, draft); copy[key] = value; draft = copy; validationError = ""; }
    function openEvent(event): void {
        originalEvent = event; draft = Calendar.draftFromEvent(event); validationError = ""; confirmDelete = false;
        calendarModel.mutationError = ""; open(); Qt.callLater(() => { titleField.forceActiveFocus(); });
    }
    function submit(): void {
        if (working || readOnly) return;
        validationError = Calendar.validateDraft(draft);
        if (!validationError) calendarModel.save(Calendar.eventFromDraft(draft));
    }
    Connections { target: editor.calendarModel; function onMutationSucceeded() { if (editor.opened) editor.close(); } }
    contentItem: Flickable {
        contentWidth: width; contentHeight: contentColumn.implicitHeight
        clip: true; boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar { width: 5 }
        ColumnLayout {
            id: contentColumn
            width: parent.width
            spacing: 17
            RowLayout {
                Layout.fillWidth: true
                ColumnLayout {
                    Layout.fillWidth: true; spacing: 4
                    Text { text: editor.draft.uid ? (editor.readOnly ? "Event details" : "Edit event") : "New event"; color: Style.text; font.family: editor.fontFamily; font.pixelSize: 24; font.weight: Font.Medium; font.letterSpacing: -0.5 }
                    Text { text: editor.draft.calendarId === "goose-contacts-birthdays" ? "Birthdays · from Contacts" : editor.calendarModel.calendarName(editor.draft.calendarId); color: Style.quiet; font.family: editor.fontFamily; font.pixelSize: 11 }
                }
                Item { Layout.fillWidth: true }
                CalButton { iconName: "x"; quiet: true; fontFamily: editor.fontFamily; enabled: !editor.working; tip: "Close · Escape"; onClicked: editor.close() }
            }
            Rectangle {
                visible: editor.readOnly; Layout.fillWidth: true; implicitHeight: recurringExplanation.implicitHeight + 24; radius: 6
                color: Style.tint(editor.accentColor, 0.08); border.color: Style.tint(editor.accentColor, 0.25)
                Text { id: recurringExplanation; anchors.fill: parent; anchors.margins: 12; text: editor.draft.calendarId === "goose-contacts-birthdays" ? "This birthday comes from your contacts. Edit or remove it in the Contacts app." : !editor.draft.recurring ? "This calendar is read-only, so its events can be viewed but not changed." : "This is part of a recurring event. Editing recurring series is coming later; you can view its details here."; color: Style.muted; font.family: editor.fontFamily; font.pixelSize: 12; wrapMode: Text.Wrap }
            }
            ColumnLayout {
                Layout.fillWidth: true; spacing: 7
                Text { text: "Title"; color: Style.muted; font.family: editor.fontFamily; font.pixelSize: 12 }
                CalField { id: titleField; objectName: "eventTitle"; Layout.fillWidth: true; text: editor.draft.summary || ""; placeholderText: "What are you planning?"; accentColor: editor.accentColor; fontFamily: editor.fontFamily; readOnly: editor.readOnly || editor.working; maximumLength: 500; onTextEdited: editor.change("summary", text) }
            }
            CheckBox {
                id: allDayBox; objectName: "eventAllDay"
                text: "All day"; checked: !!editor.draft.allDay; enabled: !editor.readOnly && !editor.working
                font.family: editor.fontFamily; font.pixelSize: 13
                palette.windowText: Style.text; palette.text: Style.text; palette.buttonText: Style.text; palette.highlight: editor.accentColor
                indicator: Rectangle {
                    implicitWidth: 16; implicitHeight: 16
                    x: allDayBox.leftPadding; y: (allDayBox.height - height) / 2; radius: 4
                    color: allDayBox.checked ? editor.accentColor : Style.background
                    border.color: allDayBox.checked ? editor.accentColor : Style.quiet
                    Icons.GooseIcon { anchors.centerIn: parent; visible: allDayBox.checked; name: "check"; size: 12; color: Style.background }
                }
                onToggled: editor.change("allDay", checked)
            }
            RowLayout {
                Layout.fillWidth: true; spacing: 14
                ColumnLayout {
                    Layout.fillWidth: true; spacing: 7
                    Text { text: "Starts"; color: Style.muted; font.family: editor.fontFamily; font.pixelSize: 12 }
                    CalField { objectName: "eventStartDate"; Layout.fillWidth: true; text: editor.draft.startDate || ""; placeholderText: "YYYY-MM-DD"; accentColor: editor.accentColor; fontFamily: editor.fontFamily; readOnly: editor.readOnly || editor.working; maximumLength: 10; onTextEdited: editor.change("startDate", text) }
                    CalField { objectName: "eventStartTime"; visible: !editor.draft.allDay; Layout.fillWidth: true; text: editor.draft.startTime || ""; placeholderText: "HH:MM"; accentColor: editor.accentColor; fontFamily: editor.fontFamily; readOnly: editor.readOnly || editor.working; maximumLength: 5; onTextEdited: editor.change("startTime", text) }
                }
                ColumnLayout {
                    Layout.fillWidth: true; spacing: 7
                    Text { text: editor.draft.allDay ? "Last day" : "Ends"; color: Style.muted; font.family: editor.fontFamily; font.pixelSize: 12 }
                    CalField { objectName: "eventEndDate"; Layout.fillWidth: true; text: editor.draft.endDate || ""; placeholderText: "YYYY-MM-DD"; accentColor: editor.accentColor; fontFamily: editor.fontFamily; readOnly: editor.readOnly || editor.working; maximumLength: 10; onTextEdited: editor.change("endDate", text) }
                    CalField { objectName: "eventEndTime"; visible: !editor.draft.allDay; Layout.fillWidth: true; text: editor.draft.endTime || ""; placeholderText: "HH:MM"; accentColor: editor.accentColor; fontFamily: editor.fontFamily; readOnly: editor.readOnly || editor.working; maximumLength: 5; onTextEdited: editor.change("endTime", text) }
                }
            }
            Text { visible: !editor.draft.allDay; text: "Local time · " + (editor.calendarModel.timezone || "this computer"); color: Style.quiet; font.family: editor.fontFamily; font.pixelSize: 10 }
            ColumnLayout {
                Layout.fillWidth: true; spacing: 7
                Text { text: "Location"; color: Style.muted; font.family: editor.fontFamily; font.pixelSize: 12 }
                CalField { objectName: "eventLocation"; Layout.fillWidth: true; text: editor.draft.location || ""; placeholderText: "Optional"; accentColor: editor.accentColor; fontFamily: editor.fontFamily; readOnly: editor.readOnly || editor.working; onTextEdited: editor.change("location", text) }
            }
            ColumnLayout {
                Layout.fillWidth: true; spacing: 7
                Text { text: "Notes"; color: Style.muted; font.family: editor.fontFamily; font.pixelSize: 12 }
                ScrollView {
                    Layout.fillWidth: true; Layout.preferredHeight: 100
                    background: Rectangle { radius: 6; color: Style.background; border.color: notesArea.activeFocus ? editor.accentColor : Style.border }
                    TextArea {
                        id: notesArea; objectName: "eventNotes"
                        text: editor.draft.description || ""; placeholderText: "Anything you want to remember"
                        color: Style.text; placeholderTextColor: Style.quiet; selectionColor: editor.accentColor; selectedTextColor: Style.background
                        font.family: editor.fontFamily; font.pixelSize: 13; wrapMode: TextEdit.Wrap; padding: 12
                        background: null
                        readOnly: editor.readOnly || editor.working
                        onTextChanged: if (activeFocus && text !== editor.draft.description) editor.change("description", text)
                    }
                }
            }
            Rectangle {
                visible: errorLabel.text.length > 0; Layout.fillWidth: true; implicitHeight: errorLabel.implicitHeight + 22; radius: 6
                color: "#281B1B"; border.color: "#5A3734"
                Text { id: errorLabel; anchors { left: parent.left; right: parent.right; top: parent.top; margins: 11 } text: editor.validationError || editor.calendarModel.mutationError; color: Style.danger; font.family: editor.fontFamily; font.pixelSize: 12; wrapMode: Text.Wrap; textFormat: Text.PlainText }
            }
            Rectangle {
                visible: editor.confirmDelete; Layout.fillWidth: true; implicitHeight: deleteColumn.implicitHeight + 24; radius: 6; color: "#241A19"; border.color: "#5A3734"
                ColumnLayout {
                    id: deleteColumn; anchors { left: parent.left; right: parent.right; top: parent.top; margins: 12 } spacing: 12
                    Text { Layout.fillWidth: true; text: "Delete this event? This removes it from " + editor.calendarModel.calendarName(editor.draft.calendarId) + "."; color: Style.text; font.family: editor.fontFamily; font.pixelSize: 12; wrapMode: Text.Wrap }
                    RowLayout {
                        Item { Layout.fillWidth: true }
                        CalButton { text: "Keep event"; enabled: !editor.working; quiet: true; fontFamily: editor.fontFamily; onClicked: editor.confirmDelete = false }
                        CalButton { objectName: "confirmDeleteEvent"; text: editor.working ? "Deleting…" : "Delete event"; enabled: !editor.working; danger: true; fontFamily: editor.fontFamily; onClicked: editor.calendarModel.remove(editor.originalEvent) }
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true; spacing: 8
                CalButton { objectName: "deleteEvent"; text: "Delete"; visible: !!editor.draft.uid && !editor.readOnly && !editor.confirmDelete; danger: true; quiet: true; fontFamily: editor.fontFamily; enabled: !editor.working; onClicked: editor.confirmDelete = true }
                Item { Layout.fillWidth: true }
                CalButton { text: editor.readOnly ? "Close" : "Cancel"; quiet: true; fontFamily: editor.fontFamily; enabled: !editor.working; onClicked: editor.close() }
                CalButton { objectName: "saveEvent"; text: editor.working ? "Saving…" : "Save event"; visible: !editor.readOnly && !editor.confirmDelete; primary: true; accentColor: editor.accentColor; fontFamily: editor.fontFamily; enabled: !editor.working; onClicked: editor.submit() }
            }
        }
    }
    Shortcut { sequence: "Ctrl+Return"; enabled: editor.opened && !editor.working; onActivated: editor.submit() }
}
