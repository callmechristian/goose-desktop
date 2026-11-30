pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import "CalendarAgenda.js" as CalendarAgenda

// One instance is shared by every monitor's calendar button. The EDS reader is
// started on first use and never sends event or preference mutations.
QtObject {
    id: model
    property string appDir: Quickshell.env("EMBER_CALENDAR_APP_DIR")
        || (Quickshell.env("XDG_DATA_HOME") || Quickshell.env("HOME") + "/.local/share") + "/ember-calendar"
    property string backendPath: Quickshell.env("EMBER_CALENDAR_BACKEND") || appDir + "/backend.py"
    property string settingsPath: (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config")
        + "/ember-calendar/settings.json"
    property var settings: ({accent: "#D98B5F", fontFamily: "Adwaita Sans", weekStart: 1})
    readonly property string todayDate: CalendarAgenda.dateKey(dayClock.date)
    property string selectedDate: CalendarAgenda.dateKey(new Date())
    property string monthDate: CalendarAgenda.monthStart(selectedDate)
    readonly property var gridDays: CalendarAgenda.monthGrid(monthDate, settings.weekStart)
    property var events: []
    readonly property var agendaEvents: CalendarAgenda.eventsForDay(events, selectedDate)
    property string timezone: ""
    property string calendarName: "Personal"
    property bool ready: false
    property bool loading: false
    property string error: ""
    property int viewers: 0

    property bool online: false
    property bool startedOnce: false
    property string lastStderr: ""
    property string failureMessage: ""
    property string previousToday: CalendarAgenda.dateKey(new Date())
    property bool restartRequested: false
    property int nextId: 1
    property int rangeRevision: 0
    property var current: null
    property var queue: []
    readonly property string rangeStart: gridDays.length ? gridDays[0] : ""
    readonly property string rangeEnd: gridDays.length ? CalendarAgenda.dateKey(CalendarAgenda.addDays(gridDays[41], 1)) : ""
    readonly property string rangeKey: rangeStart + "/" + rangeEnd

    onTodayDateChanged: {
        if (selectedDate === previousToday) {
            selectedDate = todayDate;
            monthDate = CalendarAgenda.monthStart(todayDate);
        }
        previousToday = todayDate;
        if (viewers > 0) refresh();
    }
    onRangeKeyChanged: {
        ++rangeRevision;
        events = [];
        // Drop requests for ranges the user has already left. An in-flight
        // reply is accepted only if its range and revision still match.
        queue = queue.filter(function(request) { return request.op !== "list"; });
        if (ready && viewers > 0) rangeRefresh.restart();
    }
    function applySettings(value): void {
        if (!value || typeof value !== "object") return;
        let updated = Object.assign({}, settings);
        if (typeof value.accent === "string" && /^#[0-9a-fA-F]{6}$/.test(value.accent)) updated.accent = value.accent;
        if (typeof value.fontFamily === "string" && value.fontFamily.trim()
            && value.fontFamily.length <= 128 && !/[\x00-\x1f]/.test(value.fontFamily)) updated.fontFamily = value.fontFamily.trim();
        if (typeof value.weekStart === "number" && value.weekStart === Math.floor(value.weekStart)
            && value.weekStart >= 0 && value.weekStart <= 6) updated.weekStart = value.weekStart;
        if (JSON.stringify(updated) !== JSON.stringify(settings)) settings = updated;
    }
    function startReader(): void {
        startedOnce = true;
        failureMessage = "";
        lastStderr = "";
        error = "";
        loading = true;
        transport.running = true;
    }
    function openView(): void {
        ++viewers;
        showToday();
        if (!transport.running) startReader();
        else if (ready) refresh();
        settingsFile.reload();
    }
    function closeView(): void {
        viewers = Math.max(0, viewers - 1);
        if (!viewers) {
            rangeRefresh.stop();
            queue = queue.filter(function(request) { return request.op !== "list"; });
            if (!current) loading = false;
        }
    }
    function showToday(): void {
        selectedDate = todayDate;
        monthDate = CalendarAgenda.monthStart(todayDate);
        if (ready && viewers > 0) refresh();
    }
    function navigateMonth(count): void {
        if (!isFinite(count) || !count) return;
        const destination = CalendarAgenda.addMonths(selectedDate, Math.trunc(count));
        if (!destination) return;
        selectedDate = CalendarAgenda.dateKey(destination);
        monthDate = CalendarAgenda.monthStart(destination);
    }
    function selectDate(key): void {
        if (!CalendarAgenda.dateFromKey(key)) return;
        selectedDate = key;
        monthDate = CalendarAgenda.monthStart(key);
    }
    function eventsForDay(key) { return CalendarAgenda.eventsForDay(events, key); }
    function hasEvents(key) { return eventsForDay(key).length > 0; }
    function eventTimeLabel(event) { return CalendarAgenda.eventTimeLabel(event); }
    function enqueue(op, params): void {
        if (op !== "init" && op !== "list") return;
        if (op === "init" && ((current && current.op === "init") || queue.some(request => request.op === "init"))) return;
        const request = Object.assign({id: nextId++, op: op, revision: rangeRevision}, params || {});
        if (op === "list") {
            queue = queue.filter(item => item.op !== "list");
            if (current && current.op === "list" && current.start === request.start
                && current.end === request.end && current.revision === request.revision) return;
        }
        queue = queue.concat([request]);
        sendNext();
    }
    function sendNext(): void {
        if (!online || current || !queue.length) return;
        current = queue[0];
        queue = queue.slice(1);
        const wire = Object.assign({}, current);
        delete wire.revision;
        transport.write(JSON.stringify(wire) + "\n");
        requestTimeout.restart();
    }
    function refresh(): void {
        if (startedOnce) settingsFile.reload();
        if (!ready || !online || viewers <= 0 || !rangeStart || !rangeEnd) return;
        loading = true;
        enqueue("list", {start: rangeStart, end: rangeEnd});
    }
    function retry(): void {
        error = "";
        failureMessage = "";
        lastStderr = "";
        if (online && transport.running) {
            if (ready) refresh();
            else enqueue("init", {});
        } else if (transport.running) {
            restartRequested = true;
            transport.running = false;
        } else if (online) {
            // A timeout can stop running before onExited arrives. Let the exit
            // acknowledgment start the replacement instead of racing it.
            restartRequested = true;
        } else startReader();
    }
    function failReader(message): void {
        failureMessage = message;
        error = message;
        transport.running = false;
    }
    function receive(line): void {
        if (!line.trim()) return;
        let reply;
        try { reply = JSON.parse(line); }
        catch (_) { failReader("The local calendar returned an unreadable response. Try again to reconnect."); return; }
        if (!current || String(reply.id) !== String(current.id)) return;
        requestTimeout.stop();
        const request = current;
        current = null;
        const relevant = request.op === "init" || (request.start === rangeStart
            && request.end === rangeEnd && request.revision === rangeRevision);
        if (!reply.ok) {
            if (relevant) error = typeof reply.error === "string" ? reply.error
                : (reply.error && reply.error.message) || "The local calendar could not be read.";
        } else {
            const data = reply.data || {};
            if (request.op === "init") {
                calendarName = (data.calendar && data.calendar.name) || calendarName;
                timezone = data.timezone || timezone;
                applySettings(data.settings);
                ready = true;
                error = "";
                // The server caches preferences at startup; reading the file
                // keeps subsequent full-app preference changes visible here.
                settingsFile.reload();
                refresh();
            } else if (relevant) {
                events = Array.isArray(data.events) ? data.events : [];
                timezone = data.timezone || timezone;
                error = "";
            }
        }
        sendNext();
        loading = !!current || queue.length > 0;
    }

    property SystemClock dayClock: SystemClock { precision: SystemClock.Minutes }
    property Process transport: Process {
        command: ["/usr/bin/python3", model.backendPath, "--serve"]
        stdinEnabled: true
        stdout: SplitParser { onRead: line => model.receive(line) }
        stderr: SplitParser { onRead: line => { model.lastStderr = line.slice(0, 600); } }
        onStarted: {
            model.online = true;
            model.ready = false;
            model.current = null;
            model.queue = [];
            model.enqueue("init", {});
        }
        onExited: (code, status) => {
            model.online = false;
            model.ready = false;
            model.loading = false;
            model.current = null;
            model.queue = [];
            requestTimeout.stop();
            model.error = model.failureMessage || model.lastStderr || "The local calendar stopped. Try again to reconnect.";
            if (model.restartRequested) {
                model.restartRequested = false;
                restartTimer.restart();
            }
        }
    }
    property FileView settingsFile: FileView {
        path: model.startedOnce ? model.settingsPath : ""
        watchChanges: model.startedOnce && model.viewers > 0
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            try { model.applySettings(JSON.parse(text())); }
            catch (_) { /* Keep the last valid preferences during atomic writes. */ }
        }
    }
    property Timer requestTimeout: Timer {
        interval: 30000
        onTriggered: model.failReader("The local calendar is taking too long. Try again to reconnect.")
    }
    property Timer rangeRefresh: Timer { interval: 0; onTriggered: model.refresh() }
    property Timer restartTimer: Timer { interval: 0; onTriggered: model.startReader() }
    property Timer refreshTimer: Timer {
        interval: 25000
        repeat: true
        running: model.viewers > 0 && model.ready && model.online
        onTriggered: model.refresh()
    }
    // A watcher cannot observe first creation when neither the preference file
    // nor its parent existed when the popover opened. A tiny local-file reload
    // covers that transition without fetching events or polling while hidden.
    property Timer preferenceTimer: Timer {
        interval: 2000
        repeat: true
        running: model.startedOnce && model.viewers > 0
        onTriggered: settingsFile.reload()
    }
}
