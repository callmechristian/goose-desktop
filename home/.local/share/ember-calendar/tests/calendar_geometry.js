/* Date and layout fixtures. Run: TZ=Europe/Bucharest node tests/calendar_geometry.js */
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

process.env.TZ = "Europe/Bucharest";
const sourcePath = path.join(__dirname, "..", "Calendar.js");
vm.runInThisContext(fs.readFileSync(sourcePath, "utf8").replace(/^\.pragma library\s*/, ""), {filename: sourcePath});
let passed = 0;
let failed = 0;
function check(name, run) {
    try { run(); ++passed; console.log("PASS " + name); }
    catch (error) { ++failed; console.error("FAIL " + name + "\n" + error.stack); }
}
function timed(uid, start, end) { return {uid, summary: uid, allDay: false, start, end, editable: true}; }
function sameInstant(actual, expected) { assert.equal(new Date(actual).getTime(), new Date(expected).getTime()); }

check("civil dates reject invalid days and accept leap dates", () => {
    assert.equal(parseDate("2026-02-29"), null);
    assert.equal(parseDate("2026-04-31"), null);
    assert.equal(dateKey(parseDate("2028-02-29")), "2028-02-29");
});
check("week navigation crosses years and honors first weekday", () => {
    assert.deepEqual(weekDays("2027-01-01", 1), ["2026-12-28", "2026-12-29", "2026-12-30", "2026-12-31", "2027-01-01", "2027-01-02", "2027-01-03"]);
    assert.equal(dateKey(weekStart("2026-09-28", 0)), "2026-09-27");
});
check("day arithmetic crosses DST without skipping civil dates", () => {
    assert.equal(dateKey(addDays("2026-03-29", 1)), "2026-03-30");
    assert.equal((addDays("2026-03-29", 1) - parseDate("2026-03-29")) / 3600000, 23);
    assert.equal((addDays("2026-10-25", 1) - parseDate("2026-10-25")) / 3600000, 25);
});
check("nonexistent spring clock times cannot be saved", () => {
    assert.equal(localDateTime("2026-03-29", "03:30"), null);
    assert.equal(clock(localDateTime("2026-03-29", "04:30")), "04:30");
});
check("ISO output includes the offset in effect on that date", () => {
    assert.equal(offsetIso(localDateTime("2026-01-10", "09:15")), "2026-01-10T09:15:00+02:00");
    assert.equal(offsetIso(localDateTime("2026-07-10", "09:15")), "2026-07-10T09:15:00+03:00");
});
check("touching appointments use one column", () => {
    const segments = segmentsForDay([
        timed("a", "2026-09-28T09:00:00+03:00", "2026-09-28T10:00:00+03:00"),
        timed("b", "2026-09-28T10:00:00+03:00", "2026-09-28T11:00:00+03:00")
    ], "2026-09-28");
    assert.equal(segments.length, 2);
    assert(segments.every(s => s.column === 0 && s.columns === 1));
});
check("overlap groups use independent widths and reuse free columns", () => {
    const segments = segmentsForDay([
        timed("a", "2026-09-28T09:00:00+03:00", "2026-09-28T12:00:00+03:00"),
        timed("b", "2026-09-28T09:30:00+03:00", "2026-09-28T10:00:00+03:00"),
        timed("c", "2026-09-28T09:45:00+03:00", "2026-09-28T10:15:00+03:00"),
        timed("d", "2026-09-28T11:00:00+03:00", "2026-09-28T11:30:00+03:00"),
        timed("e", "2026-09-28T12:00:00+03:00", "2026-09-28T13:00:00+03:00")
    ], "2026-09-28");
    assert(segments.slice(0, 4).every(s => s.columns === 3));
    assert.equal(segments[3].column, 1);
    assert.equal(segments[4].columns, 1);
    for (let i = 0; i < segments.length; ++i) for (let j = i + 1; j < segments.length; ++j) {
        const a = segments[i], b = segments[j];
        if (a.startMinute < b.endMinute && b.startMinute < a.endMinute) assert.notEqual(a.column, b.column);
    }
});
check("overnight appointments split at local midnight", () => {
    const event = timed("overnight", "2026-09-28T23:30:00+03:00", "2026-09-29T01:15:00+03:00");
    const first = segmentsForDay([event], "2026-09-28")[0];
    const second = segmentsForDay([event], "2026-09-29")[0];
    assert.equal(first.startMinute, 1410); assert.equal(first.endMinute, 1440); assert(first.endsAfter);
    assert.equal(second.startMinute, 0); assert.equal(second.endMinute, 75); assert(second.startsBefore);
});
check("events ending at midnight are absent from the next day", () => {
    const event = timed("boundary", "2026-09-28T23:00:00+03:00", "2026-09-29T00:00:00+03:00");
    assert.equal(segmentsForDay([event], "2026-09-29").length, 0);
    assert.equal(agendaForDay([event], "2026-09-29").length, 0);
});
check("all-day events use an exclusive end and never enter timed grid", () => {
    const event = {uid: "all-day", summary: "Trip", allDay: true, start: "2026-09-28", end: "2026-09-30"};
    assert.equal(allDayForDay([event], "2026-09-29").length, 1);
    assert.equal(allDayForDay([event], "2026-09-30").length, 0);
    assert.equal(segmentsForDay([event], "2026-09-28").length, 0);
});
check("agenda sorts timed events by instant across repeated DST hours", () => {
    const early = timed("early", "2026-10-25T03:30:00+03:00", "2026-10-25T03:45:00+03:00");
    const late = timed("late", "2026-10-25T03:00:00+02:00", "2026-10-25T03:15:00+02:00");
    const allDay = {uid: "all-day", summary: "Day", allDay: true, start: "2026-10-25", end: "2026-10-26"};
    assert.deepEqual(agendaForDay([late, allDay, early], "2026-10-25").map(e => e.uid), ["all-day", "early", "late"]);
});
check("repeated-hour appointments retain a visible positive segment", () => {
    for (const event of [
        timed("same-wall", "2026-10-25T03:30:00+03:00", "2026-10-25T03:30:00+02:00"),
        timed("reverse-wall", "2026-10-25T03:45:00+03:00", "2026-10-25T03:15:00+02:00")
    ]) {
        const segment = segmentsForDay([event], "2026-10-25")[0];
        assert(segment.endMinute > segment.startMinute);
        assert(segment.startMinute >= 0 && segment.endMinute <= 1440);
    }
});
check("single-day all-day draft roundtrips its inclusive editor date", () => {
    const event = {uid: "all-day", summary: "Holiday", allDay: true, start: "2026-09-28", end: "2026-09-29"};
    const draft = draftFromEvent(event);
    assert.equal(draft.endDate, "2026-09-28");
    assert.equal(validateDraft(draft), "");
    assert.equal(eventFromDraft(draft).end, "2026-09-29");
});
check("summary-only edits preserve seconds and repeated-hour offsets", () => {
    const event = timed("precise", "2026-10-25T03:30:15+03:00", "2026-10-25T03:30:45+02:00");
    const draft = draftFromEvent(event); draft.summary = "Renamed";
    assert.equal(validateDraft(draft), "");
    const changed = eventFromDraft(draft);
    sameInstant(changed.start, event.start); sameInstant(changed.end, event.end);
});
check("new late-night appointment extends into the next civil date", () => {
    const draft = newDraft("2026-09-28", 1439, "local");
    assert.equal(dateKey(new Date(draft.start)), "2026-09-28");
    assert.equal(clock(draft.start), "23:30");
    assert.equal(dateKey(new Date(draft.end)), "2026-09-29");
    assert.equal(clock(draft.end), "00:30");
});

console.log(`${passed} passed, ${failed} failed`);
process.exitCode = failed ? 1 : 0;
