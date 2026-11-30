pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import "Calendar.js" as Calendar

QtObject {
    id: calendarStore
    property string appDir: Quickshell.env("EMBER_CALENDAR_APP_DIR") || decodeURIComponent(String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "").replace(/\/$/, ""))
    property string backendPath: Quickshell.env("EMBER_CALENDAR_BACKEND") || appDir + "/backend.py"
    property var settings: ({accent: "#D98B5F", fontFamily: "Adwaita Sans", weekStart: 1, hourHeight: 64, agendaWidth: 300, startHour: 8})
    property var calendar: ({id: "", name: "Personal", color: "#D98B5F"})
    property var calendars: []
    property string timezone: ""
    property var events: []
    property string selectedDate: Calendar.parseDate(Quickshell.env("EMBER_CALENDAR_DATE"))
        ? Quickshell.env("EMBER_CALENDAR_DATE") : Calendar.dateKey(new Date())
    readonly property var days: Calendar.weekDays(selectedDate, settings.weekStart)
    property bool ready: false
    property bool online: false
    property bool loading: false
    property bool saving: false
    property bool settingsSaving: false
    property string error: ""
    property string mutationError: ""
    property string settingsError: ""
    property string settingsErrorTag: ""
    property string lastStderr: ""
    property int nextId: 1
    property var queue: []
    property var current: null
    signal mutationSucceeded()
    signal settingsSaved(string tag)

    onDaysChanged: if (ready) refresh()
    Component.onCompleted: transport.running = true
    function enqueue(op, params, tag): void {
        if (op === "list" && (queue.some(q => q.op === "list" && q.start === params.start && q.end === params.end)
            || (current && current.op === "list" && current.start === params.start && current.end === params.end))) return;
        const request = Object.assign({id: nextId++, op: op, tag: tag || ""}, params || {});
        queue = queue.concat([request]);
        sendNext();
    }
    function sendNext(): void {
        if (!online || current || !queue.length) return;
        current = queue[0]; queue = queue.slice(1);
        let wire = Object.assign({}, current); delete wire.tag;
        transport.write(JSON.stringify(wire) + "\n");
        requestTimeout.restart();
    }
    function receive(line): void {
        let reply;
        try { reply = JSON.parse(line); } catch (_) { error = "The calendar returned an unreadable response."; return; }
        if (!current || String(reply.id) !== String(current.id)) return;
        requestTimeout.stop();
        const request = current; current = null;
        if (!reply.ok) {
            const message = typeof reply.error === "string" ? reply.error : (reply.error && reply.error.message) || "The calendar operation failed.";
            if (request.op === "save" || request.op === "delete") { mutationError = message; saving = false; }
            else if (request.op === "settings") { settingsErrorTag = request.tag; settingsError = message; settingsSaving = queue.some(item => item.op === "settings"); }
            else { error = message; loading = false; }
            sendNext(); return;
        }
        const data = reply.data || {};
        if (request.op === "init") {
            calendar = data.calendar || calendar; timezone = data.timezone || "";
            settings = Object.assign({}, settings, data.settings || {});
            ready = true; error = ""; refresh();
        } else if (request.op === "list") {
            // A delayed old week must never overwrite a newer navigation request.
            if (request.start === days[0]) { events = data.events || []; timezone = data.timezone || timezone; calendars = data.calendars || calendars; }
            loading = false; error = "";
        } else if (request.op === "save" || request.op === "delete") {
            saving = false; mutationError = ""; mutationSucceeded(); refresh();
        } else if (request.op === "settings") {
            settings = Object.assign({}, settings, data.settings || {}); settingsError = ""; settingsSaving = queue.some(item => item.op === "settings"); settingsSaved(request.tag);
        }
        sendNext();
    }
    function refresh(): void {
        if (!ready || !online) return;
        loading = true;
        enqueue("list", {start: days[0], end: Calendar.dateKey(Calendar.addDays(days[6], 1))}, "week");
    }
    function retry(): void {
        if (online) { if (!ready) enqueue("init", {}); else refresh(); }
        else { error = ""; lastStderr = ""; transport.running = true; }
    }
    function navigate(count): void { selectedDate = Calendar.dateKey(Calendar.addDays(selectedDate, count * 7)); }
    function today(): void { selectedDate = Calendar.dateKey(new Date()); }
    function colorFor(calendarId): color {
        for (const entry of calendars) if (entry.id === calendarId && entry.color) return entry.color;
        return settings.accent;
    }
    function calendarName(calendarId): string {
        for (const entry of calendars) if (entry.id === calendarId) return entry.name;
        return calendar.name || "Personal calendar";
    }
    function save(event): void {
        if (saving) return;
        if (!online || !ready) { mutationError = "The local calendar service is unavailable. Your draft is kept here."; return; }
        saving = true; mutationError = ""; enqueue("save", {event: event});
    }
    function remove(event): void {
        if (saving || event.editable === false) return;
        if (!online || !ready) { mutationError = "The local calendar service is unavailable. Your event has not been deleted."; return; }
        saving = true; mutationError = ""; enqueue("delete", {uid: event.uid, calendarId: event.calendarId, rid: event.rid || ""});
    }
    function saveSettings(value, tag): void {
        if (!online || !ready) { settingsErrorTag = tag || ""; settingsError = "The local calendar service is unavailable. Retry to reconnect before saving settings."; return; }
        settingsError = ""; settingsSaving = true; enqueue("settings", {settings: value}, tag || "");
    }
    property Process transport: Process {
        command: ["/usr/bin/python3", calendarStore.backendPath, "--serve"]
        stdinEnabled: true
        stdout: SplitParser { onRead: line => calendarStore.receive(line) }
        stderr: SplitParser { onRead: line => { calendarStore.lastStderr = line.slice(0, 600); } }
        onStarted: {
            calendarStore.online = true; calendarStore.ready = false; calendarStore.current = null; calendarStore.queue = [];
            calendarStore.enqueue("init", {});
        }
        onExited: (code, status) => {
            const interruptedSettings = calendarStore.settingsSaving || (calendarStore.current && calendarStore.current.op === "settings") || calendarStore.queue.some(request => request.op === "settings");
            calendarStore.online = false; calendarStore.ready = false; calendarStore.loading = false;
            calendarStore.current = null; calendarStore.queue = []; requestTimeout.stop();
            if (calendarStore.saving) { calendarStore.mutationError = "The local calendar service stopped. Check the calendar before retrying; your draft is kept here."; calendarStore.saving = false; }
            if (interruptedSettings) { calendarStore.settingsErrorTag = "dialog"; calendarStore.settingsError = "The local calendar service stopped before confirming these settings. Your choices are kept here; reconnect before retrying."; calendarStore.settingsSaving = false; }
            calendarStore.error = calendarStore.lastStderr || "The local calendar service stopped. Retry to reconnect.";
        }
    }
    property Timer requestTimeout: Timer {
        interval: 30000
        onTriggered: {
            calendarStore.error = "The local calendar service is taking too long. Retry to reconnect.";
            calendarStore.transport.running = false;
        }
    }
    property Timer refreshTimer: Timer { interval: 60000; running: calendarStore.ready && calendarStore.online; repeat: true; onTriggered: calendarStore.refresh() }
    // goose-contacts regenerates birthdays.ics on every contact save; the
    // backend re-reads it, so a changed file just needs a fresh list.
    property FileView birthdaysFile: FileView {
        path: (Quickshell.env("XDG_DATA_HOME") || Quickshell.env("HOME") + "/.local/share") + "/goose-contacts/birthdays.ics"
        watchChanges: true
        printErrors: false
        onFileChanged: calendarStore.refresh()
    }
}
