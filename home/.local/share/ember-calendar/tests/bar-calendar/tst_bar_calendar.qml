import QtQuick
import QtTest
import Quickshell
import Quickshell.Io
import "CalendarAgenda.js" as Dates

ShellRoot {
    id: fixture
    property int requestId: 0
    property var replies: ({})
    property bool writerOnline: false
    property string openedDay: ""
    property int openRequests: 0
    property int closeRequests: 0

    QtObject {
        id: notificationStub
        property bool quiet: false
        property string reason: "Verification session"
        property bool presentation: false
        property bool manualQuiet: false
        property bool viewing: false
        property var entries: []
        function refresh() {}
        function toggle() {}
        function dismiss(id) {}
    }
    QtObject {
        id: agentStub
        property bool online: false
        property var tasks: []
        property int queued: 0
        property var runningTask: null
    }
    QtObject {
        id: utilityStub
        property bool recording: false
        property bool dictationBusy: false
        property bool speechBusy: false
        property bool microphoneActive: false
        property bool presentationActive: false
        property bool clipboardPaused: false
        property bool canOpenClipboard: false
        property bool enabled: false
        property string elapsedText: ""
        property string audioLabel: ""
        property string dictationElapsed: ""
        property string dictationLabel: ""
        property string speechLabel: ""
        property var capture: ({available: false})
        property var speech: ({muted: false, phase: "idle"})
        property var clipboard: ({available: false, count: 0, pinned: 0})
        property var presentation: ({available: false, mode: "off", reason: ""})
    }

    CalendarAgendaModel { id: agenda }
    Process {
        id: writer
        command: ["/usr/bin/python3", Quickshell.env("EMBER_CALENDAR_BACKEND"), "--serve"]
        stdinEnabled: true
        running: true
        onStarted: fixture.writerOnline = true
        stdout: SplitParser {
            onRead: line => {
                const reply = JSON.parse(line);
                fixture.replies = Object.assign({}, fixture.replies, {[String(reply.id)]: reply});
            }
        }
        stderr: SplitParser { onRead: line => console.log("WRITER-DIAGNOSTIC " + line) }
    }

    FloatingWindow {
        id: window
        visible: true
        implicitWidth: 1360
        implicitHeight: 760
        color: "#0B0C0D"
        Item {
            id: scene
            anchors.fill: parent
            CalendarAgendaContent {
                id: content
                objectName: "miniCalendar"
                x: 16; y: 16; width: 360; height: 600
                model: agenda
                onOpenCalendar: day => { fixture.openedDay = day; fixture.openRequests += 1; }
                onCloseRequested: fixture.closeRequests += 1
            }
            PanelReveal {
                id: leftReveal
                mode: "app-maximized"
                panelHovered: false
                edgeHovered: false
                popupOpen: dock.workspacePopupOpen
            }
            PanelReveal {
                id: centerReveal
                mode: "app-maximized"
                panelHovered: false
                edgeHovered: false
                popupOpen: dock.mainPopupOpen
            }
            PanelReveal {
                id: rightReveal
                mode: "app-maximized"
                panelHovered: false
                popupOpen: dock.statusPopupOpen
            }
            DesktopDock {
                id: dock
                y: 676
                width: scene.width
                height: implicitHeight
                agentStatus: agentStub
                utilities: utilityStub
                notifications: notificationStub
                calendar: agenda
                statusVisible: rightReveal.panelVisible
                workspaceVisible: leftReveal.panelVisible
                mainVisible: centerReveal.panelVisible
                timeText: "23:42"
                dateHint: "Monday, 28 September 2026"
            }
        }
    }

    TestCase {
        id: checks
        name: "BottomBarCalendar"
        parent: scene
        when: window.visible

        function initTestCase() {
            tryCompare(fixture, "writerOnline", true, 10000);
            const initial = request("init");
            compare(initial.calendar.id, Quickshell.env("EMBER_CALENDAR_SOURCE_ID"));
            agenda.openView();
            tryCompare(agenda, "ready", true, 20000);
            tryCompare(agenda, "loading", false, 10000);
            compare(agenda.events.length, 0);
        }

        function init() {
            const selected = Quickshell.env("EMBER_BAR_CALENDAR_CASE");
            if (selected && selected.split(",").indexOf(qtest_results.functionName) < 0) skip("Another check was selected");
            fixture.openedDay = "";
            fixture.openRequests = 0;
            fixture.closeRequests = 0;
            // Pin the starting day: the checks name September 2026 dates, so they must not depend on the real today.
            agenda.selectDate("2026-09-28");
            tryCompare(agenda, "loading", false, 10000);
        }

        function cleanup() {
            console.log("BAR-CHECK " + (qtest_results.skipped ? "SKIP " : qtest_results.failed ? "FAIL " : "PASS ") + qtest_results.functionName);
            dock.calendarControl.closePopup();
            rightReveal.edgeHovered = false;
        }

        function cleanupTestCase() {
            agenda.closeView();
            compare(agenda.viewers, 0);
            verify(!agenda.refreshTimer.running && !agenda.preferenceTimer.running);
            console.log("BAR-FINAL " + (qtest_results.failed ? "FAIL" : "PASS") + " no hidden polling");
        }

        function request(op, fields) {
            const id = ++fixture.requestId;
            writer.write(JSON.stringify(Object.assign({id: id, op: op}, fields || {})) + "\n");
            tryVerify(() => !!fixture.replies[String(id)], 30000);
            const reply = fixture.replies[String(id)];
            verify(reply.ok === true, JSON.stringify(reply));
            return reply.data;
        }

        function item(root, name) {
            const found = findChild(root, name);
            verify(found !== null, "Missing actual control " + name);
            return found;
        }

        function click(name) {
            const button = item(content, name);
            // A freshly selected month lays its buttons out a beat later: wait for a real size.
            tryVerify(() => button.width > 0 && button.height > 0, 5000);
            verify(button.visible && button.enabled, "Control not available: " + name);
            mouseClick(button, button.width / 2, button.height / 2);
        }

        function findEvent(uid) { return agenda.events.find(event => event.uid === uid); }

        function test_external_offline_edits_refresh_in_bar() {
            agenda.selectDate("2026-09-28");
            tryCompare(agenda, "loading", false, 10000);
            const saved = request("save", {event: {
                calendarId: Quickshell.env("EMBER_CALENDAR_SOURCE_ID"),
                summary: "Independent EDS writer • agenda", description: "Offline edit verification", location: "București",
                start: "2026-09-28T10:00:00+03:00", end: "2026-09-28T11:00:00+03:00", allDay: false
            }});
            agenda.refresh();
            tryVerify(() => !!findEvent(saved.uid), 10000);
            compare(agenda.agendaEvents.length, 1);
            compare(agenda.agendaEvents[0].summary, "Independent EDS writer • agenda");
            verify(agenda.hasEvents("2026-09-28"));

            request("save", {event: Object.assign({}, findEvent(saved.uid), {
                summary: "Changed in the full calendar",
                start: "2026-09-29T12:00:00+03:00", end: "2026-09-29T13:00:00+03:00"
            })});
            agenda.refresh();
            tryVerify(() => findEvent(saved.uid) && findEvent(saved.uid).summary === "Changed in the full calendar", 10000);
            compare(agenda.agendaEvents.length, 0);
            agenda.selectDate("2026-09-29");
            tryVerify(() => agenda.agendaEvents.length === 1, 10000);
            compare(agenda.agendaEvents[0].uid, saved.uid);

            request("delete", {uid: saved.uid, calendarId: Quickshell.env("EMBER_CALENDAR_SOURCE_ID")});
            agenda.refresh();
            tryVerify(() => !findEvent(saved.uid), 10000);
            compare(agenda.agendaEvents.length, 0);
            verify(!agenda.hasEvents("2026-09-29"));
        }

        function test_actual_day_month_today_and_open_controls() {
            agenda.selectDate("2026-09-28");
            tryCompare(agenda, "loading", false, 10000);
            compare(agenda.gridDays.length, 42);
            click("calendarDay-2026-09-30");
            compare(agenda.selectedDate, "2026-09-30");
            click("calendarMonthNext");
            compare(agenda.monthDate, "2026-10-01");
            click("calendarMonthPrevious");
            compare(agenda.monthDate, "2026-09-01");
            click("calendarOpen");
            compare(fixture.openRequests, 1);
            compare(fixture.openedDay, agenda.selectedDate);
            click("calendarToday");
            compare(agenda.selectedDate, agenda.todayDate);
            compare(agenda.monthDate.slice(0, 7), agenda.todayDate.slice(0, 7));
        }

        function test_all_day_boundaries_and_overnight_from_real_eds() {
            const allDay = request("save", {event: {
                calendarId: Quickshell.env("EMBER_CALENDAR_SOURCE_ID"), summary: "Two full local days", allDay: true,
                start: "2026-09-27", end: "2026-09-29"
            }});
            const overnight = request("save", {event: {
                calendarId: Quickshell.env("EMBER_CALENDAR_SOURCE_ID"), summary: "Crosses midnight", allDay: false,
                start: "2026-09-28T23:00:00+03:00", end: "2026-09-29T01:00:00+03:00"
            }});
            agenda.selectDate("2026-09-28");
            agenda.refresh();
            tryVerify(() => !!findEvent(allDay.uid) && !!findEvent(overnight.uid), 10000);
            compare(agenda.agendaEvents.length, 2);
            compare(agenda.agendaEvents[0].uid, allDay.uid);
            agenda.selectDate("2026-09-29");
            tryCompare(agenda, "loading", false, 10000);
            compare(agenda.agendaEvents.length, 1);
            compare(agenda.agendaEvents[0].uid, overnight.uid);
            agenda.selectDate("2026-09-30");
            compare(agenda.agendaEvents.length, 0);
            request("delete", {uid: allDay.uid, calendarId: Quickshell.env("EMBER_CALENDAR_SOURCE_ID")});
            request("delete", {uid: overnight.uid, calendarId: Quickshell.env("EMBER_CALENDAR_SOURCE_ID")});
            agenda.refresh();
            tryVerify(() => !findEvent(allDay.uid) && !findEvent(overnight.uid), 10000);
        }

        function test_dst_occurrences_keep_actual_order() {
            const earlier = request("save", {event: {
                calendarId: Quickshell.env("EMBER_CALENDAR_SOURCE_ID"), summary: "First repeated hour", allDay: false,
                start: "2026-10-25T03:45:00+03:00", end: "2026-10-25T03:50:00+03:00"
            }});
            const later = request("save", {event: {
                calendarId: Quickshell.env("EMBER_CALENDAR_SOURCE_ID"), summary: "Second repeated hour", allDay: false,
                start: "2026-10-25T03:15:00+02:00", end: "2026-10-25T03:30:00+02:00"
            }});
            agenda.selectDate("2026-10-25");
            tryVerify(() => agenda.agendaEvents.some(event => event.uid === earlier.uid)
                && agenda.agendaEvents.some(event => event.uid === later.uid), 10000);
            compare(agenda.agendaEvents.map(event => event.uid).join(","), earlier.uid + "," + later.uid);
            request("delete", {uid: earlier.uid, calendarId: Quickshell.env("EMBER_CALENDAR_SOURCE_ID")});
            request("delete", {uid: later.uid, calendarId: Quickshell.env("EMBER_CALENDAR_SOURCE_ID")});
            agenda.refresh();
            tryVerify(() => !findEvent(earlier.uid) && !findEvent(later.uid), 10000);
        }

        function test_popup_retains_only_right_reveal_and_fits_island() {
            verify(!leftReveal.panelVisible && !centerReveal.panelVisible);
            rightReveal.edgeHovered = true;
            tryCompare(rightReveal, "panelVisible", true, 1000);
            const button = item(dock, "calendarButton");
            const before = agenda.viewers;
            const position = button.mapToItem(dock.statusSurface, 0, 0);
            verify(position.x >= dock.islandPadding);
            verify(position.x + button.width <= dock.statusSurface.width - dock.islandPadding);
            compare(dock.statusSurface.x + dock.statusSurface.width, dock.width - dock.edgeClearance);
            verify(dock.mainSurface.x + dock.mainSurface.width + dock.edgeClearance <= dock.statusSurface.x);
            mouseClick(button, button.width / 2, button.height / 2);
            tryCompare(dock.calendarControl, "popupVisible", true);
            compare(agenda.viewers, before + 1);
            verify(dock.statusPopupOpen && dock.popupOpen);
            verify(!dock.mainPopupOpen);
            rightReveal.edgeHovered = false;
            wait(rightReveal.hideDelay + 80);
            verify(rightReveal.panelVisible);
            verify(!leftReveal.panelVisible && !centerReveal.panelVisible);
            dock.calendarControl.closePopup();
            tryCompare(dock.calendarControl, "popupVisible", false);
            compare(agenda.viewers, before);
            verify(!dock.statusPopupOpen && !dock.popupOpen);
            tryCompare(rightReveal, "panelVisible", false, 1000);
        }

        function test_preference_file_updates_mini_calendar() {
            const original = request("settings").settings;
            const preferences = Object.assign({}, original, {accent: "#99AABB", fontFamily: "DejaVu Sans", weekStart: 0});
            request("settings", {settings: preferences});
            tryVerify(() => agenda.settings.weekStart === 0 && agenda.settings.accent === "#99AABB", 10000);
            compare(content.fontFamily, "DejaVu Sans");
            compare(String(content.accent), "#99aabb");
            agenda.selectDate("2026-09-28");
            compare(agenda.gridDays[0], "2026-08-30");
            const first = item(content, "calendarDay-2026-08-30");
            verify(first.Accessible.name.indexOf("Sunday") >= 0);
            request("settings", {settings: original});
            tryVerify(() => agenda.settings.weekStart === original.weekStart && agenda.settings.accent === original.accent, 10000);
        }

        function test_keyboard_moves_day_across_month_and_close_click() {
            agenda.selectDate("2026-09-30");
            const lastSeptember = item(content, "calendarDay-2026-09-30");
            lastSeptember.forceActiveFocus();
            keyClick(Qt.Key_Right);
            compare(agenda.selectedDate, "2026-10-01");
            compare(agenda.monthDate, "2026-10-01");
            const firstOctober = item(content, "calendarDay-2026-10-01");
            tryCompare(firstOctober, "activeFocus", true);
            keyClick(Qt.Key_Left);
            compare(agenda.selectedDate, "2026-09-30");
            click("calendarClose");
            compare(fixture.closeRequests, 1);
        }
    }
}
