import QtQuick
import QtQuick.Controls
import QtTest
import ".." as Ember
import "../Calendar.js" as Calendar

ApplicationWindow {
    id: fixture
    width: 1280
    height: 820
    visible: true

    Ember.CalendarModel { id: model }
    Ember.EventEditor { id: editor; calendarModel: model }

    TestCase {
        name: "OfflineEventEditor"
        when: fixture.visible

        function initTestCase() {
            tryCompare(model, "ready", true, 20000);
            model.selectedDate = "2026-09-28";
            tryCompare(model, "loading", false, 10000);
            compare(model.events.length, 0);
        }

        function init() {
            editor.close();
            model.selectedDate = "2026-09-28";
            model.mutationError = "";
        }

        function cleanup() {
            console.log("UI-CHECK " + (qtest_results.failed ? "FAIL " : "PASS ") + qtest_results.functionName);
            editor.close();
        }

        function control(name) {
            const item = findChild(editor, name);
            verify(item !== null, "Missing editor control: " + name);
            return item;
        }

        function replaceText(item, text) {
            editor.contentItem.contentY = 0;
            mouseClick(item, item.width / 2, item.height / 2);
            item.forceActiveFocus();
            keyClick(Qt.Key_A, Qt.ControlModifier);
            keyClick(Qt.Key_Backspace);
            for (let i = 0; i < text.length; ++i) keyClick(text[i]);
            compare(item.text, text);
        }

        function clickAction(name) {
            editor.contentItem.contentY = Math.max(0, editor.contentItem.contentHeight - editor.contentItem.height);
            wait(30);
            const item = control(name);
            verify(item.visible && item.enabled, name + " must be available");
            mouseClick(item, item.width / 2, item.height / 2);
        }

        function openDraft(event) {
            editor.openEvent(event || Calendar.newDraft("2026-09-28", 600, model.calendar.id));
            tryCompare(editor, "opened", true);
        }

        function waitForEvent(title) {
            tryVerify(() => model.events.some(event => event.summary === title), 10000);
            return model.events.find(event => event.summary === title);
        }

        function test_create_edit_delete_from_controls() {
            openDraft();
            replaceText(control("eventTitle"), "Planning session");
            replaceText(control("eventLocation"), "Home office");
            clickAction("saveEvent");
            tryCompare(editor, "opened", false, 10000);
            const saved = waitForEvent("Planning session");
            compare(saved.location, "Home office");
            verify(!saved.allDay);

            openDraft(saved);
            replaceText(control("eventTitle"), "Updated planning");
            clickAction("saveEvent");
            tryCompare(editor, "opened", false, 10000);
            const edited = waitForEvent("Updated planning");
            compare(edited.uid, saved.uid);

            openDraft(edited);
            clickAction("deleteEvent");
            verify(editor.confirmDelete);
            verify(model.events.some(event => event.uid === edited.uid));
            clickAction("confirmDeleteEvent");
            tryCompare(editor, "opened", false, 10000);
            tryVerify(() => !model.events.some(event => event.uid === edited.uid), 10000);
        }

        function test_all_day_editor_uses_one_inclusive_day() {
            openDraft();
            replaceText(control("eventTitle"), "A day off");
            const checkbox = control("eventAllDay");
            mouseClick(checkbox, checkbox.width / 2, checkbox.height / 2);
            verify(editor.draft.allDay);
            compare(editor.draft.startDate, editor.draft.endDate);
            clickAction("saveEvent");
            tryCompare(editor, "opened", false, 10000);
            const saved = waitForEvent("A day off");
            verify(saved.allDay);
            compare(saved.start, "2026-09-28");
            compare(saved.end, "2026-09-29");
            model.remove(saved);
            tryVerify(() => !model.events.some(event => event.uid === saved.uid), 10000);
        }

        function test_invalid_title_keeps_editor_open() {
            openDraft();
            clickAction("saveEvent");
            verify(editor.opened);
            verify(editor.validationError.length > 0);
            compare(model.events.length, 0);
        }

        function test_backend_rejection_keeps_draft() {
            const missing = Calendar.newDraft("2026-09-28", 600, model.calendar.id);
            missing.uid = "missing-event-in-disposable-calendar";
            openDraft(missing);
            replaceText(control("eventTitle"), "Keep this draft");
            clickAction("saveEvent");
            tryVerify(() => model.mutationError.length > 0, 10000);
            verify(editor.opened);
            compare(editor.draft.summary, "Keep this draft");
            compare(control("eventTitle").text, "Keep this draft");
            compare(model.events.length, 0);
        }

        function test_recurring_details_are_readonly() {
            const recurring = Calendar.newDraft("2026-09-28", 600, model.calendar.id);
            recurring.uid = "read-only-fixture";
            recurring.summary = "Recurring appointment";
            recurring.recurring = true;
            recurring.editable = false;
            openDraft(recurring);
            verify(editor.readOnly);
            verify(control("eventTitle").readOnly);
            verify(!control("saveEvent").visible);
            verify(!control("deleteEvent").visible);
        }
    }
}
