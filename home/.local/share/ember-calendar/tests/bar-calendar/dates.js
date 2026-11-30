// Independent local-date and agenda boundary fixtures for the real bar helper.
process.env.TZ = "Europe/Bucharest";
const fs = require("node:fs");
const vm = require("node:vm");
const assert = require("node:assert/strict");
const path = require("node:path");
const source = path.join(process.env.HOME, ".config/quickshell/CalendarAgenda.js");
const helpers = vm.createContext({});
vm.runInContext(fs.readFileSync(source, "utf8").replace(/^\.pragma library\s*/, ""), helpers);
let checks = 0;
function check(label, fn) { fn(); ++checks; console.log("DATE-CHECK PASS " + label); }
function ids(events, day) { return Array.from(helpers.eventsForDay(events, day), event => event.uid); }
function event(uid, start, end, allDay = false) { return {uid, summary: uid, start, end, allDay}; }

check("civil dates reject impossible inputs", () => {
    for (const date of ["2026-02-29", "2026-02-30", "2026-13-01", "2026-09-00", "09/28/2026"])
        assert.equal(helpers.dateFromKey(date), null);
    assert.equal(helpers.dateKey("2024-02-29"), "2024-02-29");
});
check("six-week Monday month crosses year", () => {
    const grid = Array.from(helpers.monthGrid("2027-01-29", 1));
    assert.equal(grid.length, 42);
    assert.equal(grid[0], "2026-12-28");
    assert.equal(grid[41], "2027-02-07");
    assert.equal(new Set(grid).size, 42);
});
check("Sunday preference aligns all six weeks", () => {
    const grid = Array.from(helpers.monthGrid("2026-09-30", 0));
    assert.equal(grid[0], "2026-08-30");
    assert.equal(grid[41], "2026-10-10");
    for (let row = 0; row < 6; ++row) assert.equal(helpers.dateFromKey(grid[row * 7]).getDay(), 0);
});
check("month navigation clamps leap and ordinary February", () => {
    assert.equal(helpers.dateKey(helpers.addMonths("2024-01-31", 1)), "2024-02-29");
    assert.equal(helpers.dateKey(helpers.addMonths("2026-01-31", 1)), "2026-02-28");
    assert.equal(helpers.dateKey(helpers.addMonths("2026-12-31", 1)), "2027-01-31");
});
check("DST dates advance by civil day", () => {
    assert.equal(helpers.dateKey(helpers.addDays("2026-03-29", 1)), "2026-03-30");
    assert.equal(helpers.dateKey(helpers.addDays("2026-10-25", 1)), "2026-10-26");
    const spring = helpers.addDays("2026-03-29", 1).getTime() - helpers.dateFromKey("2026-03-29").getTime();
    const autumn = helpers.addDays("2026-10-25", 1).getTime() - helpers.dateFromKey("2026-10-25").getTime();
    assert.equal(spring / 3600000, 23);
    assert.equal(autumn / 3600000, 25);
});
check("all-day end excludes the following date", () => {
    const events = [event("all-day", "2026-09-27", "2026-09-29", true)];
    assert.deepEqual(ids(events, "2026-09-27"), ["all-day"]);
    assert.deepEqual(ids(events, "2026-09-28"), ["all-day"]);
    assert.deepEqual(ids(events, "2026-09-29"), []);
});
check("overnight overlaps both days but midnight end is exclusive", () => {
    const events = [event("overnight", "2026-09-28T23:00:00+03:00", "2026-09-29T01:00:00+03:00"),
                    event("to-midnight", "2026-09-28T23:00:00+03:00", "2026-09-29T00:00:00+03:00")];
    assert.deepEqual(ids(events, "2026-09-28"), ["overnight", "to-midnight"]);
    assert.deepEqual(ids(events, "2026-09-29"), ["overnight"]);
    assert.deepEqual(ids(events, "2026-09-30"), []);
});
check("UTC timestamps use the local agenda date", () => {
    const events = [event("utc", "2026-09-27T22:30:00+00:00", "2026-09-27T23:00:00+00:00")];
    assert.deepEqual(ids(events, "2026-09-27"), []);
    assert.deepEqual(ids(events, "2026-09-28"), ["utc"]);
});
check("all-day first then real instants in the repeated DST hour", () => {
    const events = [event("later", "2026-10-25T03:15:00+02:00", "2026-10-25T03:30:00+02:00"),
                    event("earlier", "2026-10-25T03:45:00+03:00", "2026-10-25T03:50:00+03:00"),
                    event("all-day", "2026-10-25", "2026-10-26", true)];
    assert.deepEqual(ids(events, "2026-10-25"), ["all-day", "earlier", "later"]);
});
check("invalid timed records are omitted", () => {
    const events = [event("empty", "2026-09-28T10:00:00+03:00", "2026-09-28T10:00:00+03:00"),
                    event("negative", "2026-09-28T11:00:00+03:00", "2026-09-28T10:00:00+03:00"),
                    event("invalid", "not a timestamp", "2026-09-28T12:00:00+03:00")];
    assert.deepEqual(ids(events, "2026-09-28"), []);
});
console.log(`Calendar date/agenda checks: ${checks}/${checks} passed`);
