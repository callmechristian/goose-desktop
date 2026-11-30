#!/usr/bin/env python3
"""Exercise the real EDS-backed protocol inside a disposable D-Bus session.

Run with: python tests/integration.py
The outer process creates isolated XDG directories; the inner process cannot run
without the explicit isolation marker. No calendar in the desktop session is
opened, imported, or modified.
"""

from __future__ import annotations

import datetime as dt
import json
import os
from pathlib import Path
import selectors
import subprocess
import sys
import tempfile
import unittest
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent))
from private_bus import run_in_private_bus  # noqa: E402


APP = Path(__file__).resolve().parents[1]
SOURCE = "ember-calendar-verification-" + uuid.uuid4().hex


class Backend:
    def __init__(self):
        self.sequence = 0
        self.stderr = tempfile.TemporaryFile(mode="w+t")
        self.proc = subprocess.Popen(
            [sys.executable, str(APP / "backend.py"), "--serve"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=self.stderr,
            text=True,
            bufsize=1,
        )
        self.reader = selectors.DefaultSelector()
        self.reader.register(self.proc.stdout, selectors.EVENT_READ)

    def request(self, op, *, accept_error=False, **fields):
        self.sequence += 1
        request = {"id": self.sequence, "op": op, **fields}
        self.proc.stdin.write(json.dumps(request, ensure_ascii=False) + "\n")
        self.proc.stdin.flush()
        if not self.reader.select(timeout=30):
            raise AssertionError(f"Backend timed out for {op}: {self.diagnostics()}")
        line = self.proc.stdout.readline()
        if not line:
            raise AssertionError(f"Backend exited for {op}: {self.diagnostics()}")
        response = json.loads(line)
        if response.get("id") != self.sequence:
            raise AssertionError(f"Unmatched protocol response: {response!r}")
        if accept_error:
            return response
        if response.get("ok") is not True:
            raise AssertionError(f"Backend rejected {op}: {response!r}")
        return response["data"]

    def diagnostics(self):
        self.stderr.flush()
        self.stderr.seek(0)
        return self.stderr.read()[-4000:]

    def close(self):
        if self.proc.poll() is None:
            self.proc.stdin.close()
            try:
                self.proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.proc.terminate()
                self.proc.wait(timeout=5)
        self.reader.close()
        self.proc.stdout.close()
        self.stderr.close()


class CalendarIntegration(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if os.environ.get("EMBER_CALENDAR_TEST_ISOLATED") != "1":
            raise RuntimeError("Integration tests require their isolated wrapper")
        cls.backend = Backend()
        cls.initial = cls.backend.request("init")
        cls.calendar_id = cls.initial["calendar"]["id"]
        if cls.calendar_id != os.environ["EMBER_CALENDAR_SOURCE_ID"]:
            raise AssertionError("Backend ignored isolated source override")

    @classmethod
    def tearDownClass(cls):
        cls.backend.close()

    def setUp(self):
        self.created = []

    def tearDown(self):
        for uid in self.created:
            self.backend.request("delete", uid=uid, calendarId=self.calendar_id)

    def save(self, **changes):
        event = {
            "summary": "Verification event",
            "description": "",
            "location": "",
            "start": "2026-09-28T10:00:00+03:00",
            "end": "2026-09-28T11:00:00+03:00",
            "allDay": False,
            "calendarId": self.calendar_id,
            **changes,
        }
        saved = self.backend.request("save", event=event)
        uid = saved["uid"]
        if "uid" not in changes:
            self.created.append(uid)
        return saved

    def events(self, start="2026-09-01", end="2026-11-01"):
        return self.backend.request("list", start=start, end=end)["events"]

    def find(self, uid, start="2026-09-01", end="2026-11-01"):
        return next(event for event in self.events(start, end) if event["uid"] == uid)

    def assert_instant(self, actual, expected):
        self.assertEqual(dt.datetime.fromisoformat(actual).timestamp(),
                         dt.datetime.fromisoformat(expected).timestamp())

    def external_client(self):
        import gi
        gi.require_version("EDataServer", "1.2")
        gi.require_version("ECal", "2.0")
        for version in ("4.0", "3.0"):
            try:
                gi.require_version("ICalGLib", version)
                break
            except ValueError:
                continue
        from gi.repository import ECal, EDataServer, ICalGLib
        registry = EDataServer.SourceRegistry.new_sync(None)
        source = registry.ref_source(self.calendar_id)
        client = ECal.Client.connect_sync(source, ECal.ClientSourceType.EVENTS, 10, None)
        return client, ECal, ICalGLib

    def test_create_edit_restart_delete_preserves_text_and_identity(self):
        summary = 'Ședință • "planning" \\ notes'
        description = 'First line\nSecond line; comma, café 😀\nLiteral \\n stays literal'
        uid = self.save(summary=summary, description=description,
                        location="București; Studio, 2")["uid"]
        event = self.find(uid)
        self.assertEqual(event["summary"], summary)
        self.assertEqual(event["description"], description)
        self.assertEqual(event["location"], "București; Studio, 2")
        self.assertTrue(event["editable"])
        self.assertFalse(event["recurring"])
        self.assertEqual(event["calendarId"], self.calendar_id)
        updated = self.save(uid=uid, summary="Changed", description=description,
                            start="2026-09-29T12:15:00+03:00",
                            end="2026-09-29T13:45:00+03:00")
        self.assertEqual(updated["uid"], uid)
        self.assertNotIn(uid, {item["uid"] for item in self.events("2026-09-28", "2026-09-29")})
        self.backend.close()
        type(self).backend = Backend()
        self.backend.request("init")
        event = self.find(uid)
        self.assertEqual(event["summary"], "Changed")
        self.assertEqual(event["description"], description)
        self.assert_instant(event["start"], "2026-09-29T12:15:00+03:00")
        self.backend.request("delete", uid=uid, calendarId=self.calendar_id)
        self.created.remove(uid)
        self.assertNotIn(uid, {item["uid"] for item in self.events()})

    def test_all_day_end_is_exclusive(self):
        uid = self.save(summary="Two full days", allDay=True,
                        start="2026-10-03", end="2026-10-05")["uid"]
        event = self.find(uid)
        self.assertTrue(event["allDay"])
        self.assertEqual((event["start"], event["end"]), ("2026-10-03", "2026-10-05"))
        self.assertIn(uid, {item["uid"] for item in self.events("2026-10-04", "2026-10-05")})
        self.assertNotIn(uid, {item["uid"] for item in self.events("2026-10-05", "2026-10-06")})
        self.assertNotIn(uid, {item["uid"] for item in self.events("2026-10-02", "2026-10-03")})

    def test_overnight_and_multiday_events_overlap_requested_days(self):
        uid = self.save(start="2026-09-29T23:00:00+03:00",
                        end="2026-10-01T01:00:00+03:00")["uid"]
        self.assertIn(uid, {item["uid"] for item in self.events("2026-09-30", "2026-10-01")})
        self.assertIn(uid, {item["uid"] for item in self.events("2026-10-01", "2026-10-02")})
        self.assertNotIn(uid, {item["uid"] for item in self.events("2026-10-02", "2026-10-03")})

    def test_offset_timestamps_are_filtered_using_local_calendar_days(self):
        uid = self.save(start="2026-09-27T22:30:00+00:00",
                        end="2026-09-27T23:15:00+00:00")["uid"]
        self.assertNotIn(uid, {item["uid"] for item in self.events("2026-09-27", "2026-09-28")})
        self.assertIn(uid, {item["uid"] for item in self.events("2026-09-28", "2026-09-29")})
        self.assert_instant(self.find(uid)["start"], "2026-09-27T22:30:00+00:00")

    def test_dst_changes_preserve_actual_instants(self):
        for start, end in [
            ("2026-03-29T01:30:00+02:00", "2026-03-29T04:30:00+03:00"),
            ("2026-10-25T03:30:00+03:00", "2026-10-25T03:30:00+02:00"),
        ]:
            with self.subTest(start=start):
                uid = self.save(start=start, end=end)["uid"]
                event = self.find(uid, "2026-03-01", "2026-11-01")
                self.assert_instant(event["start"], start)
                self.assert_instant(event["end"], end)

    def test_invalid_events_never_create_records(self):
        baseline = {item["uid"] for item in self.events("2026-01-01", "2027-01-01")}
        valid = {"summary": "Invalid fixture", "start": "2026-09-28T10:00:00+03:00",
                 "end": "2026-09-28T11:00:00+03:00", "allDay": False,
                 "calendarId": self.calendar_id}
        invalid = [
            {"summary": "   "},
            {"end": valid["start"]},
            {"end": "2026-09-28T09:00:00+03:00"},
            {"start": "2026-09-28T10:00:00"},
            {"start": "2026-02-30T10:00:00+03:00"},
            {"allDay": True, "start": "2026-09-28", "end": "2026-09-28"},
            {"calendarId": "another-user-calendar"},
        ]
        for changes in invalid:
            with self.subTest(changes=changes):
                reply = self.backend.request("save", event={**valid, **changes}, accept_error=True)
                self.assertFalse(reply["ok"], reply)
        self.assertEqual(baseline, {item["uid"] for item in self.events("2026-01-01", "2027-01-01")})

    def test_invalid_update_does_not_damage_existing_record(self):
        uid = self.save(summary="Keep me")["uid"]
        event = self.find(uid)
        reply = self.backend.request("save", event={**event, "end": event["start"]}, accept_error=True)
        self.assertFalse(reply["ok"])
        preserved = self.find(uid)
        self.assertEqual(preserved["summary"], "Keep me")
        self.assert_instant(preserved["end"], "2026-09-28T11:00:00+03:00")

    def test_settings_validated_and_persistent(self):
        original = self.backend.request("settings")["settings"]
        changes = {"accent": "#AABBCC", "fontFamily": "Adwaita Sans", "weekStart": 0,
                   "hourHeight": 64, "agendaWidth": 320, "startHour": 7,
                   "reminderMinutes": 15, "visibleCalendars": None}
        self.assertEqual(self.backend.request("settings", settings=changes)["settings"], changes)
        for bad in [{"hourHeight": 0}, {"weekStart": 7}, {"agendaWidth": "300"},
                    {"accent": "red"}, {"fontFamily": "x\n"}, {"unexpected": 1}]:
            with self.subTest(bad=bad):
                reply = self.backend.request("settings", settings=bad, accept_error=True)
                self.assertFalse(reply["ok"])
                self.assertEqual(self.backend.request("settings")["settings"], changes)
        self.backend.close()
        type(self).backend = Backend()
        self.assertEqual(self.backend.request("init")["settings"], changes)
        self.backend.request("settings", settings=original)

    def test_edits_preserve_unexposed_properties_and_alarms(self):
        client, ECal, ICal = self.external_client()
        uid = "verification-properties-" + uuid.uuid4().hex
        ical = ("BEGIN:VEVENT\r\nUID:" + uid + "\r\n"
                "DTSTAMP:20260901T000000Z\r\nDTSTART:20260928T080000Z\r\n"
                "DTEND:20260928T090000Z\r\nSUMMARY:External event\r\n"
                "X-EMBER-UNKNOWN:preserve me\r\nCATEGORIES:Focus\r\n"
                "URL:https://example.com/private-event\r\n"
                "BEGIN:VALARM\r\nACTION:DISPLAY\r\nTRIGGER:-PT10M\r\n"
                "DESCRIPTION:Reminder\r\nEND:VALARM\r\nEND:VEVENT\r\n")
        client.create_object_sync(ICal.Component.new_from_string(ical), ECal.OperationFlags.NONE, None)
        self.created.append(uid)
        event = self.find(uid)
        self.backend.request("save", event={**event, "summary": "Renamed external event"})
        success, updated = client.get_object_sync(uid, None, None)
        self.assertTrue(success)
        text = updated.as_ical_string()
        for preserved in ["X-EMBER-UNKNOWN:preserve me", "CATEGORIES:Focus",
                          "URL:https://example.com/private-event", "BEGIN:VALARM", "TRIGGER:-PT10M"]:
            self.assertIn(preserved, text)
        self.assertIn("SUMMARY:Renamed external event", text)

    def test_snapshots_contain_state_before_create_edit_and_delete(self):
        backup_dir = Path(os.environ["XDG_STATE_HOME"]) / "ember-calendar" / "backups"
        client, ECal, ICal = self.external_client()

        def files():
            return set(backup_dir.glob(f"{self.calendar_id}-*.ics"))

        def new_snapshot(previous):
            new_files = files() - previous
            self.assertEqual(len(new_files), 1)
            calendar = ICal.Component.new_from_string(new_files.pop().read_text())
            self.assertIsNotNone(calendar)
            states = {}
            component = calendar.get_first_component(ICal.ComponentKind.VEVENT_COMPONENT)
            while component is not None:
                states[component.get_uid()] = component.get_summary()
                component = calendar.get_next_component(ICal.ComponentKind.VEVENT_COMPONENT)
            return states

        first_uid = self.save(summary="Existing before creation")["uid"]
        previous = files()
        uid = self.save(summary="Before edit")["uid"]
        created_snapshot = new_snapshot(previous)
        self.assertEqual(created_snapshot[first_uid], "Existing before creation")
        self.assertNotIn(uid, created_snapshot)
        previous = files()
        self.save(uid=uid, summary="After edit")
        self.assertEqual(new_snapshot(previous)[uid], "Before edit")
        previous = files()
        self.backend.request("delete", uid=uid, calendarId=self.calendar_id)
        self.created.remove(uid)
        self.assertEqual(new_snapshot(previous)[uid], "After edit")
        self.assertNotIn(uid, {item["uid"] for item in self.events()})

    def test_external_recurring_series_is_visible_but_protected(self):
        client, ECal, ICalGLib = self.external_client()
        uid = "verification-recurring-" + uuid.uuid4().hex
        ical = ("BEGIN:VEVENT\r\nUID:" + uid + "\r\n"
                "DTSTAMP:20260901T000000Z\r\nDTSTART:20260928T080000Z\r\n"
                "DTEND:20260928T090000Z\r\nRRULE:FREQ=DAILY;COUNT=3\r\n"
                "SUMMARY:Protected recurrence\r\nEND:VEVENT\r\n")
        client.create_object_sync(ICalGLib.Component.new_from_string(ical), ECal.OperationFlags.NONE, None)
        try:
            occurrences = [event for event in self.events("2026-09-28", "2026-10-01") if event["uid"] == uid]
            self.assertEqual(len(occurrences), 3)
            self.assertTrue(all(event["recurring"] and not event["editable"] for event in occurrences))
            event = occurrences[0]
            self.assertFalse(self.backend.request("save", event={**event, "summary": "Unsafe update"}, accept_error=True)["ok"])
            self.assertFalse(self.backend.request("delete", uid=uid, calendarId=self.calendar_id,
                                                  rid=event.get("rid"), accept_error=True)["ok"])
            self.assertEqual(len([e for e in self.events("2026-09-28", "2026-10-01") if e["uid"] == uid]), 3)
        finally:
            client.remove_object_sync(uid, None, ECal.ObjModType.ALL, ECal.OperationFlags.NONE, None)

    def birthdays_path(self):
        return Path(os.environ["XDG_DATA_HOME"]) / "goose-contacts" / "birthdays.ics"

    def write_birthdays(self, text):
        path = self.birthdays_path()
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        return path

    def test_birthdays_layer_is_read_only_and_follows_the_file(self):
        path = self.birthdays_path()
        try:
            # Absent file: the layer is simply not there and listing still works.
            listing = self.backend.request("list", start="2026-10-01", end="2026-11-01")
            self.assertEqual([calendar["id"] for calendar in listing["calendars"]], [self.calendar_id])
            self.write_birthdays(
                "BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"
                "PRODID:-//GoOSe Contacts//Birthdays//EN\r\n"
                "BEGIN:VEVENT\r\nUID:bday-ada@goose-contacts.local\r\n"
                "DTSTAMP:20261001T000000Z\r\nDTSTART;VALUE=DATE:19901015\r\n"
                "RRULE:FREQ=YEARLY\r\nSUMMARY:🎂 Ada Lovelace\r\n"
                "TRANSP:TRANSPARENT\r\nEND:VEVENT\r\n"
                "BEGIN:VEVENT\r\nUID:bday-leap@goose-contacts.local\r\n"
                "DTSTAMP:20261001T000000Z\r\nDTSTART;VALUE=DATE:20000229\r\n"
                "RRULE:FREQ=YEARLY\r\nSUMMARY:🎂 Leap Day\r\nEND:VEVENT\r\n"
                "END:VCALENDAR\r\n")
            listing = self.backend.request("list", start="2026-10-01", end="2026-11-01")
            layer = [calendar for calendar in listing["calendars"] if calendar["id"] == "goose-contacts-birthdays"]
            self.assertEqual(len(layer), 1)
            self.assertEqual(layer[0]["name"], "Birthdays")
            birthdays = [event for event in listing["events"] if event["calendarId"] == "goose-contacts-birthdays"]
            self.assertEqual(len(birthdays), 1)
            ada = birthdays[0]
            self.assertEqual(ada["uid"], "bday-ada@goose-contacts.local")
            self.assertEqual(ada["summary"], "🎂 Ada Lovelace")
            self.assertEqual((ada["start"], ada["end"]), ("2026-10-15", "2026-10-16"))
            self.assertTrue(ada["allDay"] and ada["recurring"])
            self.assertFalse(ada["editable"])
            # The yearly rule repeats in other years; February 29 skips common years.
            uids_2027 = {event["uid"] for event in self.backend.request(
                "list", start="2027-01-01", end="2028-01-01")["events"]}
            self.assertIn("bday-ada@goose-contacts.local", uids_2027)
            self.assertNotIn("bday-leap@goose-contacts.local", uids_2027)
            uids_2028 = {event["uid"] for event in self.backend.request(
                "list", start="2028-01-01", end="2029-01-01")["events"]}
            self.assertIn("bday-leap@goose-contacts.local", uids_2028)
            # The layer never accepts writes.
            reply = self.backend.request("save", event={**ada, "summary": "Hacked"}, accept_error=True)
            self.assertFalse(reply["ok"])
            reply = self.backend.request("delete", uid=ada["uid"], calendarId=ada["calendarId"],
                                         accept_error=True)
            self.assertFalse(reply["ok"])
            self.assertIn("bday-ada@goose-contacts.local",
                          {event["uid"] for event in self.backend.request(
                              "list", start="2026-10-01", end="2026-11-01")["events"]})
            # A regenerated file moves the event without any restart.
            self.write_birthdays(
                "BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"
                "PRODID:-//GoOSe Contacts//Birthdays//EN\r\n"
                "BEGIN:VEVENT\r\nUID:bday-ada@goose-contacts.local\r\n"
                "DTSTAMP:20261001T000000Z\r\nDTSTART;VALUE=DATE:19901020\r\n"
                "RRULE:FREQ=YEARLY\r\nSUMMARY:🎂 Ada Lovelace\r\n"
                "TRANSP:TRANSPARENT\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n")
            moved = [event for event in self.backend.request(
                "list", start="2026-10-01", end="2026-11-01")["events"]
                if event["uid"] == "bday-ada@goose-contacts.local"]
            self.assertEqual([event["start"] for event in moved], ["2026-10-20"])
            # An unreadable file is ignored; the personal calendar still lists.
            self.write_birthdays("this is not an ics file at all")
            listing = self.backend.request("list", start="2026-10-01", end="2026-11-01")
            self.assertNotIn("goose-contacts-birthdays",
                             {event["calendarId"] for event in listing["events"]})
            # Deleting the file removes the layer.
            path.unlink()
            listing = self.backend.request("list", start="2026-10-01", end="2026-11-01")
            self.assertEqual([calendar["id"] for calendar in listing["calendars"]], [self.calendar_id])
        finally:
            path.unlink(missing_ok=True)

    def test_snapshot_preserves_custom_timezone_definitions(self):
        client, ECal, ICal = self.external_client()
        timezone_id = "Ember/VerificationFixed"
        definition = ("BEGIN:VTIMEZONE\r\nTZID:" + timezone_id + "\r\n"
                      "BEGIN:STANDARD\r\nDTSTART:19700101T000000\r\n"
                      "TZOFFSETFROM:+0100\r\nTZOFFSETTO:+0100\r\n"
                      "TZNAME:Verification\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\n")
        timezone = ICal.Timezone.new()
        self.assertTrue(timezone.set_component(ICal.Component.new_from_string(definition)))
        self.assertTrue(client.add_timezone_sync(timezone, None))
        uid = "verification-timezone-" + uuid.uuid4().hex
        ical = ("BEGIN:VEVENT\r\nUID:" + uid + "\r\n"
                "DTSTAMP:20260901T000000Z\r\nDTSTART;TZID=" + timezone_id + ":20260928T100000\r\n"
                "DTEND;TZID=" + timezone_id + ":20260928T110000\r\n"
                "SUMMARY:Custom timezone\r\nEND:VEVENT\r\n")
        client.create_object_sync(ICal.Component.new_from_string(ical), ECal.OperationFlags.NONE, None)
        self.created.append(uid)
        event = self.find(uid)
        self.assert_instant(event["start"], "2026-09-28T12:00:00+03:00")
        backup_dir = Path(os.environ["XDG_STATE_HOME"]) / "ember-calendar" / "backups"
        before = set(backup_dir.glob(f"{self.calendar_id}-*.ics"))
        self.backend.request("save", event={**event, "summary": "Edited custom timezone"})
        added = set(backup_dir.glob(f"{self.calendar_id}-*.ics")) - before
        self.assertEqual(len(added), 1)
        text = added.pop().read_text()
        self.assertIn("BEGIN:VTIMEZONE", text)
        self.assertIn("TZID:" + timezone_id, text)
        self.assertIn("DTSTART;TZID=" + timezone_id + ":20260928T100000", text)
        self.assertIn("SUMMARY:Custom timezone", text)


def main():
    if "--inside" in sys.argv:
        sys.argv.remove("--inside")
        unittest.main(verbosity=2)
        return
    with tempfile.TemporaryDirectory(prefix="ember-calendar-verification-") as temporary:
        env = os.environ.copy()
        for key, folder in [("XDG_CONFIG_HOME", "config"), ("XDG_DATA_HOME", "data"),
                            ("XDG_CACHE_HOME", "cache"), ("XDG_STATE_HOME", "state"),
                            ("XDG_RUNTIME_DIR", "runtime")]:
            path = Path(temporary) / folder
            path.mkdir(mode=0o700)
            env[key] = str(path)
        env["EMBER_CALENDAR_SOURCE_ID"] = SOURCE
        env["EMBER_CALENDAR_TEST_ISOLATED"] = "1"
        env["GIO_USE_VFS"] = "local"
        env["TZ"] = "Europe/Bucharest"
        result = run_in_private_bus([sys.executable, str(Path(__file__).resolve()), "--inside", *sys.argv[1:]], env,
                                    timeout=180)
        raise SystemExit(result.returncode)


if __name__ == "__main__":
    main()
