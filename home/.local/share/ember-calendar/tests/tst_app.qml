import QtQuick
import QtTest
import Quickshell
import "Calendar.js" as Calendar

ShellRoot {
    id: fixture
    property QtObject application: null
    Component.onCompleted: {
        const component = Qt.createComponent("shell.qml");
        if (component.status !== Component.Ready) {
            console.error("APP-CHECK LOAD-ERROR " + component.errorString());
            Qt.quit();
        } else application = component.createObject(fixture);
    }

    TestCase {
        id: checks
        name: "CalendarApplication"
        parent: fixture.application ? fixture.application.mainContent : null
        when: fixture.application !== null
        readonly property var app: fixture.application
        readonly property var model: app ? app.calendarModel : null
        property var defaults: null
        property bool dividerAckKeptDialog: false
        property bool dividerAckSeen: false

        function initTestCase() {
            tryCompare(model, "ready", true, 20000);
            tryCompare(model, "loading", false, 10000);
            defaults = Object.assign({}, model.settings);
            compare(model.events.length, 0);
        }

        function init() {
            const selected = Quickshell.env("EMBER_CALENDAR_UI_CASE");
            if (selected && selected !== qtest_results.functionName) skip("Another check was selected");
            app.eventEditor.close();
            app.settingsPopup.close();
            model.today();
        }

        function cleanup() {
            console.log("APP-CHECK " + (qtest_results.skipped ? "SKIP " : qtest_results.failed ? "FAIL " : "PASS ") + qtest_results.functionName);
            app.eventEditor.close();
            app.settingsPopup.close();
        }

        function cleanupTestCase() {
            model.saveSettings(defaults);
            tryCompare(model, "settingsSaving", false, 10000);
        }

        function item(parent, name) {
            const found = findChild(parent, name);
            verify(found !== null, "Missing control " + name);
            return found;
        }

        function click(parent, name) {
            const found = item(parent, name);
            mouseClick(found, found.width / 2, found.height / 2);
        }

        function replaceText(field, text) {
            field.forceActiveFocus();
            keyClick(Qt.Key_A, Qt.ControlModifier);
            keyClick(Qt.Key_Backspace);
            for (let i = 0; i < text.length; ++i) keyClick(text[i]);
            compare(field.text, text);
        }

        function test_new_event_button_and_grid_open_editor() {
            click(app.mainContent, "newEventButton");
            tryCompare(app.eventEditor, "opened", true);
            compare(app.eventEditor.draft.uid, "");
            app.eventEditor.close();
            tryCompare(app.eventEditor, "opened", false);

            const hours = item(app.weekGrid, "weekHours");
            const dayWidth = (app.weekGrid.width - app.weekGrid.gutterWidth) / 7;
            mouseClick(hours, app.weekGrid.gutterWidth + dayWidth * 1.5, 80);
            tryCompare(app.eventEditor, "opened", true);
            compare(app.eventEditor.draft.startDate, model.days[1]);
        }

        function test_week_navigation_and_today_buttons() {
            const beginning = model.days[0];
            click(app.mainContent, "nextWeek");
            compare(model.days[0], Calendar.dateKey(Calendar.addDays(beginning, 7)));
            click(app.mainContent, "previousWeek");
            compare(model.days[0], beginning);
            click(app.mainContent, "previousWeek");
            click(app.mainContent, "todayButton");
            compare(model.selectedDate, Calendar.dateKey(new Date()));
        }

        function test_settings_widget_save_changes_layout() {
            click(app.mainContent, "settingsButton");
            const sheet = app.settingsPopup;
            tryCompare(sheet, "opened", true);
            replaceText(item(sheet, "settingsAccent"), "#9AADB8");
            const spacing = item(sheet, "settingsHourHeight");
            spacing.forceActiveFocus();
            keyClick(Qt.Key_Up);
            const chosenHeight = spacing.value;
            verify(chosenHeight > defaults.hourHeight);
            sheet.contentItem.contentY = Math.max(0, sheet.contentItem.contentHeight - sheet.contentItem.height);
            wait(30);
            click(sheet, "saveSettings");
            tryCompare(sheet, "opened", false, 10000);
            compare(model.settings.accent, "#9AADB8");
            compare(model.settings.hourHeight, chosenHeight);
            compare(app.weekGrid.hourHeight, chosenHeight);
        }

        function test_dragging_agenda_divider_persists_width() {
            const before = model.settings.agendaWidth;
            mouseDrag(app.mainContent, app.weekGrid.width + 2, 320, -40, 0);
            tryVerify(() => model.settings.agendaWidth >= before + 30, 5000);
            const agenda = item(app.mainContent, "agendaPanel");
            compare(Math.round(agenda.width), model.settings.agendaWidth);
        }

        function test_offline_settings_error_releases_editor() {
            click(app.mainContent, "settingsButton");
            const sheet = app.settingsPopup;
            tryCompare(sheet, "opened", true);
            replaceText(item(sheet, "settingsAccent"), "#A8B99A");
            model.online = false;
            sheet.contentItem.contentY = Math.max(0, sheet.contentItem.contentHeight - sheet.contentItem.height);
            wait(30);
            click(sheet, "saveSettings");
            verify(sheet.opened);
            verify(!sheet.applying);
            verify(model.settingsError.length > 0);
            compare(item(sheet, "settingsAccent").text, "#A8B99A");
            model.online = true;
        }

        function test_divider_ack_keeps_pending_dialog_open() {
            click(app.mainContent, "settingsButton");
            const sheet = app.settingsPopup;
            tryCompare(sheet, "opened", true);
            replaceText(item(sheet, "settingsAccent"), "#A8B99A");
            dividerAckSeen = false;
            dividerAckKeptDialog = false;
            model.saveSettings(Object.assign({}, model.settings, {agendaWidth: 340}), "divider-verification");
            sheet.apply();
            tryCompare(sheet, "opened", false, 10000);
            verify(dividerAckSeen);
            verify(dividerAckKeptDialog);
            compare(model.settings.accent, "#A8B99A");
        }

        Connections {
            target: checks.model
            function onSettingsSaved(tag) {
                if (tag === "divider-verification") {
                    checks.dividerAckSeen = true;
                    checks.dividerAckKeptDialog = checks.app.settingsPopup.opened && checks.app.settingsPopup.applying;
                }
            }
        }
    }
}
