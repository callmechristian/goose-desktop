#!/usr/bin/env python3
"""Integration hooks of GoOSe Contacts: the open / new-ui CLI and their IPC
handlers, and the "People dates" layer written to birthdays.ics for Ember Calendar.

Run with the app interpreter:
    ~/.local/share/goose-contacts/venv/bin/python -B test_hooks.py

Temp XDG directories; no app is started (quickshell is faked); people are fictional.
"""

import io
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
import unittest
from unittest import mock

LIB = Path(__file__).resolve().parent
sys.path.insert(0, str(LIB))

import backend  # noqa: E402
import peopledates  # noqa: E402


class FakeQuickshell:
    """Stands for subprocess.run: records every call; the IPC call succeeds or fails as told."""

    def __init__(self, ipc_ok=True):
        self.calls = []
        self.ipc_ok = ipc_ok

    def __call__(self, command, **kwargs):
        self.calls.append((command, kwargs))
        code = 0 if (command[1] != "ipc" or self.ipc_ok) else 1
        return mock.Mock(returncode=code, stdout=b"", stderr=b"")


class Env(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="goose-contacts-hooks-test-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        saved = {name: os.environ.get(name) for name in ("XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CONFIG_HOME")}
        os.environ.update(XDG_DATA_HOME=str(self.tmp / "data"), XDG_STATE_HOME=str(self.tmp / "state"),
                          XDG_CONFIG_HOME=str(self.tmp / "config"))
        self.addCleanup(self.restore, saved)
        self.store = backend.Store()

    @staticmethod
    def restore(saved):
        for name, value in saved.items():
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value

    def card(self, uid, fn, *lines):
        given, _, family = fn.partition(" ")
        text = "\r\n".join(["BEGIN:VCARD", "VERSION:3.0", f"UID:{uid}", f"FN:{fn}", f"N:{family};{given};;;", *lines,
                            "END:VCARD"]) + "\r\n"
        (self.store.vdir / f"{uid}.vcf").write_text(text, encoding="utf-8")


class CliTests(Env):
    def run_cli(self, *argv, ipc_ok=True):
        fake = FakeQuickshell(ipc_ok)
        out = io.StringIO()
        with mock.patch.object(backend.shutil, "which", return_value="/usr/bin/quickshell"), \
                mock.patch.object(backend.subprocess, "run", fake), mock.patch("sys.stdout", out):
            code = backend.main(list(argv))
        return code, json.loads(out.getvalue()), fake

    def test_open_focuses_the_running_app_on_that_profile(self):
        self.card("ana", "Ana Popescu")
        code, result, fake = self.run_cli("open", "ana")
        self.assertEqual((code, result["ok"], result["gui"], result["action"], result["uid"]), (0, True, "focused", "openContact", "ana"))
        self.assertEqual(len(fake.calls), 1)
        command = fake.calls[0][0]
        self.assertEqual(command[1:3], ["ipc", "--path"])
        self.assertEqual(command[4:], ["call", "contacts", "openContact", "ana"])

    def test_open_launches_with_the_uid_when_nothing_runs(self):
        self.card("ana", "Ana Popescu")
        code, result, fake = self.run_cli("open", "ana", ipc_ok=False)
        self.assertEqual((code, result["gui"]), (0, "launched"))
        self.assertEqual(len(fake.calls), 2)
        launch, kwargs = fake.calls[1]
        self.assertIn("--no-duplicate", launch)
        self.assertEqual(kwargs["env"]["GOOSE_CONTACTS_OPEN"], "ana")
        self.assertNotIn("GOOSE_CONTACTS_PREFILL", kwargs["env"])

    def test_open_follows_a_merge_redirect(self):
        self.card("ana", "Ana Popescu", "X-GOOSE-MERGED-UID:ana-old")
        code, result, fake = self.run_cli("open", "ana-old")
        self.assertEqual((code, result["uid"], result["redirected_from"]), (0, "ana", "ana-old"))
        self.assertEqual(fake.calls[0][0][-1], "ana")

    def test_open_unknown_uid_still_opens_the_app(self):
        code, result, fake = self.run_cli("open", "nobody")
        self.assertEqual((code, result["ok"], result["uid"]), (0, True, "nobody"))
        self.assertEqual(fake.calls[0][0][-2:], ["openContact", "nobody"])

    def test_open_rejects_a_malformed_uid(self):
        code, result, fake = self.run_cli("open", "../etc")
        self.assertEqual((code, result["ok"], result["error"]["code"], fake.calls), (1, False, "invalid_request", []))

    def test_new_ui_sends_the_prefill_as_one_json_argument(self):
        code, result, fake = self.run_cli("new-ui", "--fn", "Mara Ionescu", "--email", "mara@example.com",
                                          "--phone", "+40 722 000 111", "--kind", "person")
        self.assertEqual((code, result["action"]), (0, "newContactPrefilled"))
        argument = fake.calls[0][0][-1]
        self.assertEqual(json.loads(argument), {"fn": "Mara Ionescu", "email": "mara@example.com",
                                                "phone": "+40 722 000 111", "kind": "person"})
        self.assertEqual(fake.calls[0][0][-2], "newContactPrefilled")

    def test_new_ui_omits_what_was_not_given_and_launches_with_env(self):
        code, result, fake = self.run_cli("new-ui", "--email", " a@example.com ", "--fn", "  ", ipc_ok=False)
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(fake.calls[0][0][-1]), {"email": "a@example.com"})
        self.assertEqual(json.loads(fake.calls[1][1]["env"]["GOOSE_CONTACTS_PREFILL"]), {"email": "a@example.com"})
        _, _, bare = self.run_cli("new-ui")
        self.assertEqual(json.loads(bare.calls[0][0][-1]), {})

    def test_new_ui_never_saves(self):
        self.run_cli("new-ui", "--fn", "Mara Ionescu", "--email", "mara@example.com")
        self.assertEqual(list(self.store.vdir.glob("*.vcf")), [])

    def test_new_ui_kind_is_person_or_business(self):
        with mock.patch("sys.stderr", io.StringIO()), self.assertRaises(SystemExit):
            backend.main(["new-ui", "--kind", "robot"])
        code, _, fake = self.run_cli("new-ui", "--kind", "business", "--fn", "Acme")
        self.assertEqual(json.loads(fake.calls[0][0][-1]), {"fn": "Acme", "kind": "business"})

    def test_existing_gui_calls_are_unchanged(self):
        _, result, fake = self.run_cli("gui", "--new")
        self.assertEqual((result["action"], fake.calls[0][0][-1]), ("newContact", "newContact"))
        _, result, fake = self.run_cli("gui")
        self.assertEqual((result["action"], fake.calls[0][0][-1]), ("show", "show"))


class IpcContractTests(unittest.TestCase):
    """Static: the handlers other apps and the CLI call exist in shell.qml's IpcHandler with these names."""

    shell = (LIB / "shell.qml").read_text(encoding="utf-8")

    def handler(self, name):
        found = re.search(r"IpcHandler\s*\{.*?target:\s*\"contacts\"(.*?)\n    \}\n", self.shell, re.S)
        self.assertIsNotNone(found, "IpcHandler for target contacts")
        match = re.search(r"function %s\(([^)]*)\):\s*(\w+)" % name, found.group(1))
        self.assertIsNotNone(match, f"IPC function {name}")
        return match.group(1).strip(), match.group(2)

    def test_open_contact(self):
        self.assertEqual(self.handler("openContact"), ("uid: string", "bool"))

    def test_new_contact_prefilled(self):
        self.assertEqual(self.handler("newContactPrefilled"), ("json: string", "bool"))

    def test_existing_handlers_stay(self):
        self.assertEqual(self.handler("show")[0], "")
        self.assertEqual(self.handler("newContact")[0], "")

    def test_environment_the_launch_path_sets_is_read(self):
        self.assertIn("GOOSE_CONTACTS_OPEN", self.shell)
        self.assertIn("GOOSE_CONTACTS_PREFILL", self.shell)
        self.assertIn("GOOSE_CONTACTS_OPEN", (LIB / "backend.py").read_text(encoding="utf-8"))
        self.assertIn("GOOSE_CONTACTS_PREFILL", (LIB / "backend.py").read_text(encoding="utf-8"))

    def test_the_editor_and_store_have_the_functions_the_shell_calls(self):
        self.assertIn("function loadPrefilled(", (LIB / "ContactEditorPane.qml").read_text(encoding="utf-8"))
        self.assertIn("function openFollowing(", (LIB / "ContactsStore.qml").read_text(encoding="utf-8"))
        self.assertIn("editor.loadPrefilled(", self.shell)
        self.assertIn("store.openFollowing(", self.shell)


def parse_events(text):
    """[{PROP: value}] for the VEVENTs of an .ics text (unfolded, unescaped enough for these tests)."""
    unfolded = re.sub(r"\r\n[ \t]", "", text)
    events = []
    for block in re.findall(r"BEGIN:VEVENT\r\n(.*?)\r\nEND:VEVENT", unfolded, re.S):
        event = {}
        for line in block.split("\r\n"):
            key, _, value = line.partition(":")
            event[key.split(";")[0]] = value.replace("\\,", ",").replace("\\;", ";").replace("\\n", "\n")
            if ";" in key:
                event[key] = value
        events.append(event)
    return events


class PeopleDatesTests(Env):
    def setUp(self):
        super().setUp()
        self.card("ana", "Ana Popescu", "BDAY:1990-04-02", "X-GOOSE-NAMEDAY:--11-30",
                  "X-GOOSE-DATE;X-DATE=2015-06-01:First trip", "X-GOOSE-DATE;X-DATE=--03-08:Mum's day",
                  "X-GOOSE-EVENT;TYPE=wedding;X-DATE=2018-09-15:Wedding",
                  "X-GOOSE-EVENT;TYPE=job;X-DATE=2020-01-02:New job",
                  "X-GOOSE-EVENT;TYPE=wedding:Undated wedding",
                  "X-GOOSE-KID;X-YEAR=2015:Mia", "X-GOOSE-KID;X-YEAR=2016-05-04:Tom")
        self.card("bob", "Bob Maes", "BDAY:--02-29")
        self.card("cora", "Cora Vlad", "X-GOOSE-LANG:ro")  # no dates at all
        self.store.refresh_birthdays()

    def events(self):
        return parse_events(self.store.birthdays_ics.read_bytes().decode("utf-8"))

    def by_uid(self):
        return {event["UID"]: event for event in self.events()}

    def test_calendar_shell_stays_what_ember_reads(self):
        text = self.store.birthdays_ics.read_bytes().decode("utf-8")
        self.assertTrue(text.startswith("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"))
        self.assertTrue(text.endswith("END:VCALENDAR\r\n"))
        self.assertEqual(self.store.birthdays_ics, self.tmp / "data/goose-contacts/birthdays.ics")
        self.assertIn("X-WR-CALNAME:People dates", text)
        for event in self.events():
            self.assertEqual(event["RRULE"], "FREQ=YEARLY")
            self.assertRegex(event["DTSTART;VALUE=DATE"], r"^\d{8}$")
            self.assertTrue(event["UID"].endswith("@goose-contacts.local"))

    def test_birthday_is_unchanged(self):
        ana = self.by_uid()["bday-ana@goose-contacts.local"]
        self.assertEqual((ana["SUMMARY"], ana["DTSTART;VALUE=DATE"]), ("🎂 Ana Popescu", "19900402"))
        self.assertEqual(self.by_uid()["bday-bob@goose-contacts.local"]["DTSTART;VALUE=DATE"], "20000229")

    def test_stored_name_day(self):
        found = self.by_uid()["nameday-ana@goose-contacts.local"]
        self.assertEqual((found["SUMMARY"], found["DTSTART;VALUE=DATE"]), ("😇 Ana Popescu: name day", "20001130"))

    def test_no_unstored_name_days(self):
        # Ana's and Cora's given names have name-day suggestions (nameday.suggest); only a stored one is a calendar event.
        self.card("dar", "Andrei Pop")
        self.card("eva", "Maria Rus", "X-GOOSE-NAMEDAY:")
        self.store.refresh_birthdays()
        self.assertEqual([uid for uid in self.by_uid() if uid.startswith("nameday-")],
                         ["nameday-ana@goose-contacts.local"])

    def test_important_dates_carry_their_label(self):
        events = self.by_uid()
        trip = events["date-ana-0@goose-contacts.local"]
        self.assertEqual((trip["SUMMARY"], trip["DTSTART;VALUE=DATE"]), ("📅 Ana Popescu: First trip", "20150601"))
        mum = events["date-ana-1@goose-contacts.local"]
        self.assertEqual((mum["SUMMARY"], mum["DTSTART;VALUE=DATE"]), ("📅 Ana Popescu: Mum's day", "20000308"))

    def test_anniversary_is_a_dated_wedding_only(self):
        events = self.by_uid()
        found = events["anniv-ana-0@goose-contacts.local"]
        self.assertEqual((found["SUMMARY"], found["DTSTART;VALUE=DATE"]), ("💍 Ana Popescu: anniversary", "20180915"))
        self.assertEqual([uid for uid in events if uid.startswith("anniv-")], ["anniv-ana-0@goose-contacts.local"])

    def test_kids_birthday_only_with_a_full_date(self):
        events = self.by_uid()
        kids = [uid for uid in events if uid.startswith("kid-")]
        self.assertEqual(kids, ["kid-ana-1@goose-contacts.local"])
        self.assertEqual((events[kids[0]]["SUMMARY"], events[kids[0]]["DTSTART;VALUE=DATE"]),
                         ("🎂 Tom (Ana Popescu's child)", "20160504"))

    def test_every_event_links_back_to_the_contact(self):
        for uid, event in self.by_uid().items():
            owner = re.search(r"-(ana|bob|cora)(?:-\d+)?@", uid).group(1)
            self.assertEqual(event["URL"], f"goose-contacts://contact/{owner}")
            self.assertIn(f"desktop-contacts open {owner}", event["DESCRIPTION"])

    def test_uids_are_stable_and_unique(self):
        first = [event["UID"] for event in self.events()]
        self.assertEqual(len(first), len(set(first)))
        self.store.refresh_birthdays()
        self.assertEqual([event["UID"] for event in self.events()], first)
        # a later entry does not move the UIDs of the earlier ones
        self.card("ana", "Ana Popescu", "BDAY:1990-04-02", "X-GOOSE-DATE;X-DATE=2015-06-01:First trip",
                  "X-GOOSE-DATE;X-DATE=2019-01-01:Another")
        self.store.refresh_birthdays()
        events = self.by_uid()
        self.assertEqual(events["date-ana-0@goose-contacts.local"]["SUMMARY"], "📅 Ana Popescu: First trip")
        self.assertIn("date-ana-1@goose-contacts.local", events)

    def test_no_duplicates_for_the_same_thing_twice(self):
        self.card("fay", "Fay Stan", "X-GOOSE-DATE;X-DATE=2015-06-01:Trip", "X-GOOSE-DATE;X-DATE=2016-06-01:Trip",
                  "X-GOOSE-EVENT;TYPE=wedding;X-DATE=2018-09-15:Wedding",
                  "X-GOOSE-EVENT;TYPE=wedding;X-DATE=2018-09-15:Wedding again")
        self.store.refresh_birthdays()
        mine = [event for uid, event in self.by_uid().items() if "-fay" in uid or uid.endswith("fay@goose-contacts.local")]
        self.assertEqual(len(mine), 2)

    def test_a_contact_without_dates_adds_nothing_and_invalid_dates_are_skipped(self):
        self.card("gus", "Gus Neagu", "BDAY:1990-02-30", "X-GOOSE-NAMEDAY:--13-01", "X-GOOSE-DATE;X-DATE=2015-13-01:Bad")
        self.store.refresh_birthdays()
        self.assertFalse([uid for uid in self.by_uid() if "gus" in uid])
        self.assertEqual(peopledates.parse_day("--02-29"), (2000, 2, 29))
        self.assertIsNone(peopledates.parse_day("2015-02-29"))
        self.assertIsNone(peopledates.parse_day(""))

    def test_refresh_triggers_are_unchanged(self):
        before = self.store.birthdays_ics.read_bytes().decode("utf-8")
        self.store.update("cora", {"birthday": "1985-03-03"}, None)
        after = self.store.birthdays_ics.read_bytes().decode("utf-8")
        self.assertNotEqual(before, after)
        self.assertIn("bday-cora@goose-contacts.local", after)
        self.assertEqual(backend.handle({"op": "birthdays"})["ok"], True)

    def test_long_summaries_fold_and_unfold(self):
        self.card("hal", "H" + "é" * 80, "BDAY:1990-01-01")
        self.store.refresh_birthdays()
        text = self.store.birthdays_ics.read_bytes().decode("utf-8")
        self.assertTrue(all(len(line.encode("utf-8")) <= 75 for line in text.split("\r\n")))
        stored = next(model["fn"] for model in self.store.models()[0] if model["uid"] == "hal")
        self.assertGreater(len(stored.encode("utf-8")), 60)
        self.assertEqual(self.by_uid()["bday-hal@goose-contacts.local"]["SUMMARY"], "🎂 " + stored)


if __name__ == "__main__":
    unittest.main()
