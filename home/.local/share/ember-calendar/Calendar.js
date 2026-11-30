.pragma library

// Calendar arithmetic uses local civil dates, never a fixed 24-hour day.
function pad(value) { return String(value).padStart(2, "0"); }
function dateKey(value) {
    var date = value instanceof Date ? value : new Date(value);
    return date.getFullYear() + "-" + pad(date.getMonth() + 1) + "-" + pad(date.getDate());
}
function parseDate(value) {
    var match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value || "");
    if (!match) return null;
    var date = new Date(Number(match[1]), Number(match[2]) - 1, Number(match[3]), 0, 0, 0, 0);
    return dateKey(date) === value ? date : null;
}
function addDays(value, count) {
    var date = typeof value === "string" ? parseDate(value) : new Date(value.getTime());
    if (!date) return null;
    date.setDate(date.getDate() + count);
    return date;
}
function weekStart(value, firstDay) {
    var date = typeof value === "string" ? parseDate(value) : new Date(value.getTime());
    date.setHours(0, 0, 0, 0);
    return addDays(date, -((date.getDay() - firstDay + 7) % 7));
}
function weekDays(value, firstDay) {
    var start = weekStart(value, firstDay);
    var result = [];
    for (var i = 0; i < 7; ++i) result.push(dateKey(addDays(start, i)));
    return result;
}
function offsetIso(value) {
    var offset = -value.getTimezoneOffset();
    return dateKey(value) + "T" + pad(value.getHours()) + ":" + pad(value.getMinutes()) + ":00"
        + (offset >= 0 ? "+" : "-") + pad(Math.floor(Math.abs(offset) / 60)) + ":" + pad(Math.abs(offset) % 60);
}
function localDateTime(day, time) {
    var date = parseDate(day);
    var match = /^(\d{2}):(\d{2})$/.exec(time || "");
    if (!date || !match || Number(match[1]) > 23 || Number(match[2]) > 59) return null;
    date.setHours(Number(match[1]), Number(match[2]), 0, 0);
    // Reject nonexistent local clock times at the spring DST transition.
    return dateKey(date) === day && clock(date) === time ? date : null;
}
function clock(value) {
    var date = value instanceof Date ? value : new Date(value);
    return pad(date.getHours()) + ":" + pad(date.getMinutes());
}
function minutes(value) { return value.getHours() * 60 + value.getMinutes() + value.getSeconds() / 60; }
function timeLabel(event) {
    if (event.allDay) return "All day";
    var start = new Date(event.start), end = new Date(event.end);
    return clock(start) + " – " + clock(end) + (start.getTimezoneOffset() !== end.getTimezoneOffset() ? " · clock change" : "");
}
function shortDate(value) { return Qt.formatDate(parseDate(value), "ddd, d MMM"); }
function longDate(value) { return Qt.formatDate(parseDate(value), "dddd, d MMMM"); }
function weekNumber(value) {
    var local = typeof value === "string" ? parseDate(value) : value;
    var date = new Date(Date.UTC(local.getFullYear(), local.getMonth(), local.getDate()));
    date.setUTCDate(date.getUTCDate() + 4 - (date.getUTCDay() || 7));
    return Math.ceil((((date.getTime() - Date.UTC(date.getUTCFullYear(), 0, 1)) / 86400000) + 1) / 7);
}
function rangeLabel(days) {
    var first = parseDate(days[0]), last = parseDate(days[6]);
    if (first.getFullYear() !== last.getFullYear()) return Qt.formatDate(first, "d MMM yyyy") + " – " + Qt.formatDate(last, "d MMM yyyy");
    if (first.getMonth() !== last.getMonth()) return Qt.formatDate(first, "d MMM") + " – " + Qt.formatDate(last, "d MMM yyyy");
    return Qt.formatDate(first, "d") + " – " + Qt.formatDate(last, "d MMMM yyyy");
}
function allDayForDay(events, day) {
    return events.filter(function(event) { return event.allDay && event.start <= day && event.end > day; });
}
function agendaForDay(events, day) {
    var start = parseDate(day).getTime(), end = addDays(day, 1).getTime();
    return events.filter(function(event) {
        if (event.allDay) return event.start <= day && event.end > day;
        return new Date(event.start).getTime() < end && new Date(event.end).getTime() > start;
    }).sort(function(a, b) {
        if (a.allDay !== b.allDay) return a.allDay ? -1 : 1;
        var order = a.allDay ? a.start.localeCompare(b.start) : new Date(a.start).getTime() - new Date(b.start).getTime();
        return order || (a.summary || "").localeCompare(b.summary || "");
    });
}
// Each day is clipped independently. Overlapping connected groups share columns.
function segmentsForDay(events, day) {
    var date = parseDate(day), next = addDays(date, 1);
    var start = date.getTime(), end = next.getTime();
    var result = [];
    events.forEach(function(event) {
        if (event.allDay) return;
        var es = new Date(event.start), ee = new Date(event.end);
        if (!isFinite(es.getTime()) || !isFinite(ee.getTime()) || ee <= es || es.getTime() >= end || ee.getTime() <= start) return;
        var visualStart = es.getTime() <= start ? 0 : minutes(es);
        var visualEnd = ee.getTime() >= end ? 1440 : minutes(ee);
        // A repeated autumn hour can end earlier on the wall clock. Keep it visible
        // with its real duration; the card's time label identifies the clock change.
        if (visualEnd <= visualStart) visualEnd = Math.min(1440, visualStart + Math.max(1, (Math.min(end, ee.getTime()) - Math.max(start, es.getTime())) / 60000));
        result.push({event: event, startMinute: visualStart,
            endMinute: visualEnd,
            startsBefore: es.getTime() < start, endsAfter: ee.getTime() > end, column: 0, columns: 1});
    });
    result.sort(function(a, b) { return a.startMinute - b.startMinute || b.endMinute - a.endMinute || a.event.uid.localeCompare(b.event.uid); });
    var group = [], occupied = [], groupEnd = -1;
    function finishGroup() { var count = occupied.length; group.forEach(function(segment) { segment.columns = count; }); group = []; occupied = []; }
    result.forEach(function(segment) {
        if (group.length && segment.startMinute >= groupEnd) finishGroup();
        if (!group.length) groupEnd = -1;
        var column = 0;
        while (column < occupied.length && occupied[column] > segment.startMinute) ++column;
        segment.column = column;
        occupied[column] = segment.endMinute;
        group.push(segment);
        groupEnd = Math.max(groupEnd, segment.endMinute);
    });
    finishGroup();
    return result;
}
function newDraft(day, minute, calendarId) {
    var date = parseDate(day);
    var snapped = Math.max(0, Math.min(1410, Math.floor(minute / 30) * 30));
    date.setHours(Math.floor(snapped / 60), snapped % 60, 0, 0);
    var end = new Date(date.getTime()); end.setMinutes(end.getMinutes() + 60);
    return {uid: "", calendarId: calendarId || "", rid: "", summary: "", description: "", location: "",
        allDay: false, start: offsetIso(date), end: offsetIso(end), recurring: false, editable: true};
}
function validateDraft(draft) {
    if (!draft.summary.trim()) return "Give this event a title.";
    if (draft.summary.length > 500) return "Keep the title under 500 characters.";
    var start, end;
    if (draft.allDay) {
        start = parseDate(draft.startDate); end = parseDate(draft.endDate);
        if (!start || !end) return "Use dates in YYYY-MM-DD format.";
        if (end < start) return "The end date must be on or after the start date.";
    } else {
        start = preservedInstant(draft, "start"); end = preservedInstant(draft, "end");
        if (!start || !end) return "Use valid local dates and 24-hour times (HH:MM).";
        if (end <= start) return "The event must end after it starts.";
    }
    return "";
}
function draftFromEvent(event) {
    return {uid: event.uid || "", calendarId: event.calendarId || "", rid: event.rid || "",
        summary: event.summary || "", description: event.description || "", location: event.location || "",
        allDay: !!event.allDay, recurring: !!event.recurring, editable: event.editable !== false,
        originalAllDay: !!event.allDay, originalStart: event.start, originalEnd: event.end,
        startDate: event.allDay ? event.start : dateKey(new Date(event.start)),
        endDate: event.allDay ? dateKey(addDays(event.end, -1)) : dateKey(new Date(event.end)),
        startTime: event.allDay ? "09:00" : clock(event.start), endTime: event.allDay ? "10:00" : clock(event.end)};
}
function preservedInstant(draft, field) {
    var original = draft[field === "start" ? "originalStart" : "originalEnd"];
    if (!draft.originalAllDay && original) {
        var instant = new Date(original);
        if (isFinite(instant.getTime()) && dateKey(instant) === draft[field + "Date"] && clock(instant) === draft[field + "Time"]) return instant;
    }
    return localDateTime(draft[field + "Date"], draft[field + "Time"]);
}
function serializedInstant(draft, field) {
    var original = draft[field === "start" ? "originalStart" : "originalEnd"];
    var instant = preservedInstant(draft, field);
    if (!draft.originalAllDay && original && new Date(original).getTime() === instant.getTime()) return original;
    return offsetIso(instant);
}
function eventFromDraft(draft) {
    return {uid: draft.uid, calendarId: draft.calendarId, rid: draft.rid,
        summary: draft.summary.trim(), description: draft.description, location: draft.location.trim(), allDay: draft.allDay,
        start: draft.allDay ? draft.startDate : serializedInstant(draft, "start"),
        end: draft.allDay ? dateKey(addDays(draft.endDate, 1)) : serializedInstant(draft, "end")};
}
