.pragma library

// Local civil dates are advanced with setDate, so daylight-saving days keep
// their actual midnight boundaries rather than assuming every day is 24 hours.
function pad(value) { return String(value).padStart(2, "0"); }
function dateKey(value) {
    var date = value instanceof Date ? value : dateFromKey(value);
    if (!date || !isFinite(date.getTime())) return "";
    return date.getFullYear() + "-" + pad(date.getMonth() + 1) + "-" + pad(date.getDate());
}
function dateFromKey(value) {
    var match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value || "");
    if (!match) return null;
    var date = new Date(0);
    date.setFullYear(Number(match[1]), Number(match[2]) - 1, Number(match[3]));
    date.setHours(0, 0, 0, 0);
    return date.getFullYear() === Number(match[1])
        && date.getMonth() === Number(match[2]) - 1
        && date.getDate() === Number(match[3]) ? date : null;
}
function addDays(value, count) {
    var date = typeof value === "string" ? dateFromKey(value) : new Date(value.getTime());
    if (!date || !isFinite(date.getTime())) return null;
    date.setDate(date.getDate() + count);
    return date;
}
function monthStart(value) {
    var date = typeof value === "string" ? dateFromKey(value) : new Date(value.getTime());
    if (!date || !isFinite(date.getTime())) return "";
    date.setDate(1);
    return dateKey(date);
}
function addMonths(value, count) {
    var date = typeof value === "string" ? dateFromKey(value) : new Date(value.getTime());
    if (!date || !isFinite(date.getTime())) return null;
    var day = date.getDate();
    date.setDate(1);
    date.setMonth(date.getMonth() + count);
    var last = new Date(date.getTime());
    last.setMonth(last.getMonth() + 1);
    last.setDate(0);
    date.setDate(Math.min(day, last.getDate()));
    return date;
}
function monthGrid(value, firstDay) {
    var date = dateFromKey(monthStart(value));
    if (!date) return [];
    var start = ((Math.floor(Number(firstDay)) || 0) % 7 + 7) % 7;
    date = addDays(date, -((date.getDay() - start + 7) % 7));
    var result = [];
    for (var i = 0; i < 42; ++i) result.push(dateKey(addDays(date, i)));
    return result;
}
function monthLabel(value) {
    var date = dateFromKey(value);
    return date ? Qt.formatDate(date, "MMMM yyyy") : "";
}
function dayLabel(value) {
    var date = dateFromKey(value);
    return date ? Qt.formatDate(date, "dddd, d MMMM") : "";
}
function weekDayLabels(firstDay) {
    var days = monthGrid("2026-02-01", firstDay);
    return days.slice(0, 7).map(function(day) { return Qt.formatDate(dateFromKey(day), "ddd"); });
}
function isToday(value, today) { return value === (today || dateKey(new Date())); }
function clock(value) {
    var date = value instanceof Date ? value : new Date(value);
    return isFinite(date.getTime()) ? pad(date.getHours()) + ":" + pad(date.getMinutes()) : "";
}
function eventsForDay(events, key) {
    var date = dateFromKey(key);
    if (!date) return [];
    var start = date.getTime(), end = addDays(date, 1).getTime();
    return (events || []).filter(function(event) {
        if (event.allDay) return event.start <= key && event.end > key;
        var from = new Date(event.start).getTime(), to = new Date(event.end).getTime();
        return isFinite(from) && isFinite(to) && to > from && from < end && to > start;
    }).sort(function(a, b) {
        if (!!a.allDay !== !!b.allDay) return a.allDay ? -1 : 1;
        var order = a.allDay ? String(a.start).localeCompare(String(b.start))
                            : new Date(a.start).getTime() - new Date(b.start).getTime();
        return order || String(a.summary || "").localeCompare(String(b.summary || ""));
    });
}
function eventTimeLabel(event) {
    if (event.allDay) return "All day";
    var start = new Date(event.start), end = new Date(event.end);
    if (!isFinite(start.getTime()) || !isFinite(end.getTime())) return "";
    var multiDay = dateKey(start) !== dateKey(end);
    var label = clock(start) + " – ";
    if (multiDay) label += Qt.formatDate(end, "d MMM") + " ";
    label += clock(end);
    if (start.getTimezoneOffset() !== end.getTimezoneOffset()) label += " · clock change";
    return label;
}
