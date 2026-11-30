#!/usr/bin/env python3
"""Phase-1 acceptance tests for GoOSe Contacts.

Run with the app interpreter:
    ~/.local/share/goose-contacts/venv/bin/python ~/.local/lib/goose-contacts/test_contacts.py

Every test runs against isolated XDG_DATA_HOME and XDG_STATE_HOME temp directories; the real
vdir is never touched. khard round-trip tests are skipped when khard is absent.
"""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

LIB = Path(__file__).resolve().parent
sys.path.insert(0, str(LIB))
VENV = Path.home() / ".local/share/goose-contacts/venv"
KHARD = VENV / "bin/khard"
WRAPPER = Path.home() / ".local/bin/desktop-contacts"

import backend  # noqa: E402
import vobject  # noqa: E402


GNARLY_FIXTURE = """BEGIN:VCARD
VERSION:3.0
PRODID:-//Apple Inc.//iPhone OS 17.0//EN
N:Müller-Schmidt;François;José;Dr.;III
FN:Dr. François José Müller-Schmidt III
NICKNAME:Fränz
EMAIL;type=INTERNET;type=WORK;type=pref:francois@müller.example
EMAIL;type=INTERNET;type=HOME:f.mueller@example.net
TEL;type=CELL;type=VOICE;type=pref:+49 170 1234567
TEL;type=HOME;type=VOICE:+49 30 9876543
ADR;type=HOME;type=pref:;;Müllerstraße 5\\, Apt 3;München;Bayern;80331;Deutschland
ORG:Müller \\& Söhne GmbH;Forschung & Entwicklung
TITLE:Leitender Wissenschaftler
BDAY:1979-11-23
URL:https://francois.example.de/
NOTE:Knows \\"everyone\\".\\nSecond line of note.
item1.X-ABADR:de
item2.EMAIL;type=INTERNET:grouped@example.com
item2.X-ABLabel:_$!<Other>!$_
X-SOCIALPROFILE;type=twitter;x-user=franzmueller:https://twitter.com/franzmueller
X-ABDATE;type=pref:2001-05-06
X-CUSTOM-WEIRD;X-UNKNOWN-PARAM=somevalue:weird\\,value\\;with\\;escapes
X-ANDROID-CUSTOM:vnd.android.cursor.item/nickname;Sir François;1;;;;;;;;;;;;
PHOTO;ENCODING=b;TYPE=JPEG:/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAPAAAAAAAAAA
 AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
REV:20240101T000000Z
UID:gnarly-fixture-001
END:VCARD
"""

MULTI_IMPORT = """BEGIN:VCARD
VERSION:3.0
FN:Eero Saarinen
N:Saarinen;Eero;;;
EMAIL;TYPE=HOME:eero@example.fi
UID:import-fixed-uid-1
END:VCARD
BEGIN:VCARD
VERSION:3.0
FN:Aino Mäkinen
N:Mäkinen;Aino;;;
TEL;TYPE=CELL:+358 40 7654321
BDAY:1988-06-30
END:VCARD
BEGIN:VCARD
VERSION:3.0
FN:László Kovács
EMAIL:l.kovacs@example.hu
UID:import-fixed-uid-1
END:VCARD
"""


class ContactsCase(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="goose-contacts-test-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.old_env = {name: os.environ.get(name) for name in ("XDG_DATA_HOME", "XDG_STATE_HOME")}
        os.environ["XDG_DATA_HOME"] = str(self.tmp)
        os.environ["XDG_STATE_HOME"] = str(self.tmp / "state")  # photo cache, ui.json: never the real dir
        self.addCleanup(self.restore_env)
        self.store = backend.Store()
        self.vdir = self.store.vdir

    def restore_env(self):
        for name, value in self.old_env.items():
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value

    def write_raw(self, uid: str, text: str) -> Path:
        path = self.vdir / f"{uid}.vcf"
        path.write_text(text, encoding="utf-8")
        return path

    def run_cli(self, *args, expect=0):
        env = dict(os.environ)
        result = subprocess.run([str(WRAPPER), *args], capture_output=True, text=True, env=env)
        self.assertEqual(result.returncode, expect,
                         f"desktop-contacts {' '.join(args)} -> {result.returncode}: {result.stderr}")
        line = result.stdout.strip()
        self.assertTrue(line, "CLI must print one JSON value")
        return json.loads(line)


class TestCrud(ContactsCase):
    def test_create_get_round_trip(self):
        contact = self.store.create({
            "fn": "Zoë Åström", "n": {"given": "Zoë", "family": "Åström"},
            "nicknames": ["Zozo"],
            "emails": [{"value": "zoe@example.se", "types": ["home", "pref"]},
                       {"value": "z.astrom@work.example", "types": ["work"]}],
            "phones": [{"value": "+46 70 123 45 67", "types": ["cell"]}],
            "birthday": "1985-04-12", "org": "Björk & Co", "title": "Engineer",
            "url": "https://zoe.example.se", "note": "First line\nSecond line",
            "addresses": [{"street": "Storgatan 1", "city": "Göteborg",
                           "region": "Västra Götaland", "code": "411 01",
                           "country": "Sweden", "types": ["home"]}],
        })
        uid = contact["uid"]
        self.assertTrue((self.vdir / f"{uid}.vcf").is_file())
        again = self.store.detail(uid)
        self.assertEqual(again["fn"], "Zoë Åström")
        self.assertEqual(again["n"], {"family": "Åström", "given": "Zoë",
                                      "additional": "", "prefix": "", "suffix": ""})
        self.assertEqual(again["emails"],
                         [{"value": "zoe@example.se", "types": ["home", "pref"]},
                          {"value": "z.astrom@work.example", "types": ["work"]}])
        self.assertEqual(again["phones"], [{"value": "+46 70 123 45 67", "types": ["cell"]}])
        self.assertEqual(again["birthday"], "1985-04-12")
        self.assertEqual(again["org"], "Björk & Co")
        self.assertEqual(again["addresses"][0]["city"], "Göteborg")
        self.assertTrue(again["rev"])
        raw = (self.vdir / f"{uid}.vcf").read_text(encoding="utf-8")
        self.assertIn("VERSION:3.0", raw)
        self.assertIn(f"UID:{uid}", raw)

    def test_create_requires_a_name(self):
        with self.assertRaises(backend.ContactError) as caught:
            self.store.create({"emails": [{"value": "nobody@example.com"}]})
        self.assertEqual(caught.exception.code, "invalid_request")
        derived = self.store.create({"n": {"given": "Aino", "family": "Mäkinen"}})
        self.assertEqual(derived["fn"], "Aino Mäkinen")

    def test_update_is_surgical_and_bumps_rev(self):
        contact = self.store.create({"fn": "Karin Lund", "note": "keep me",
                                     "emails": [{"value": "karin@example.se"}]})
        uid = contact["uid"]
        before = self.store.detail(uid)
        updated = self.store.update(uid, {"title": "Architect"})
        self.assertEqual(updated["title"], "Architect")
        self.assertEqual(updated["note"], "keep me")
        self.assertEqual(updated["emails"], [{"value": "karin@example.se", "types": []}])
        self.assertGreaterEqual(updated["rev"], before["rev"])
        cleared = self.store.update(uid, {"note": "", "emails": []})
        self.assertEqual(cleared["note"], "")
        self.assertEqual(cleared["emails"], [])

    def test_update_rejects_unknown_fields(self):
        contact = self.store.create({"fn": "Test Person"})
        with self.assertRaises(backend.ContactError) as caught:
            self.store.update(contact["uid"], {"email": "not-a-list@example.com"})
        self.assertEqual(caught.exception.code, "invalid_request")

    def test_delete(self):
        contact = self.store.create({"fn": "Gone Soon", "birthday": "1990-01-01"})
        uid = contact["uid"]
        self.assertEqual(self.store.delete(uid), {"deleted": True, "uid": uid})
        self.assertFalse((self.vdir / f"{uid}.vcf").exists())
        with self.assertRaises(backend.ContactError) as caught:
            self.store.detail(uid)
        self.assertEqual(caught.exception.code, "not_found")
        with self.assertRaises(backend.ContactError) as caught:
            self.store.delete(uid)
        self.assertEqual(caught.exception.code, "not_found")

    def test_uid_validation(self):
        for bad in ("../etc", "a/b", "", "x" * 200, "a b", None):
            with self.assertRaises(backend.ContactError):
                self.store.detail(bad)


class TestSearch(ContactsCase):
    def setUp(self):
        super().setUp()
        self.store.create({"fn": "Anna Andersson",
                           "emails": [{"value": "aa@example.se"}]})
        self.store.create({"fn": "Anna-Lena Berg"})
        self.store.create({"fn": "Björn Annasson"})
        self.store.create({"fn": "Karin Ek", "org": "Annaskog AB",
                           "emails": [{"value": "anna.k@example.com"}]})
        self.store.create({"fn": "Nils Holger", "nicknames": ["Annabella"]})

    def results(self, query):
        return [item["fn"] for item in self.store.search(query)["results"]]

    def test_ranking_prefix_over_substring_name_over_email(self):
        found = self.results("anna")
        # Name prefix matches first, then name substring, then nickname/org/email.
        self.assertEqual(found[:2], ["Anna Andersson", "Anna-Lena Berg"])
        self.assertLess(found.index("Björn Annasson"), found.index("Karin Ek"))
        self.assertIn("Nils Holger", found)  # nickname prefix match outranks email
        self.assertLess(found.index("Nils Holger"), found.index("Karin Ek"))

    def test_substring_and_casefold(self):
        self.assertEqual(self.results("ANNASSON"), ["Björn Annasson"])
        self.assertEqual(self.results("holm"), [])
        self.assertEqual(self.results("holger"), ["Nils Holger"])

    def test_email_search(self):
        self.assertEqual(self.results("anna.k"), ["Karin Ek"])

    def test_org_search(self):
        self.assertEqual(self.results("annaskog"), ["Karin Ek"])

    def test_empty_query_returns_everything(self):
        self.assertEqual(len(self.results("")), 5)
        self.assertEqual(len(self.store.list_contacts()["contacts"]), 5)


class TestAtomicWrites(ContactsCase):
    def test_crash_before_replace_keeps_old_content(self):
        contact = self.store.create({"fn": "Stable Name"})
        uid = contact["uid"]
        path = self.vdir / f"{uid}.vcf"
        original = path.read_bytes()
        with mock.patch.object(backend.os, "replace", side_effect=OSError("simulated crash")):
            with self.assertRaises(OSError):
                self.store.update(uid, {"fn": "Torn Write"})
        self.assertEqual(path.read_bytes(), original)
        vobject.readOne(original.decode("utf-8"))  # old content still parses
        leftovers = [p.name for p in self.vdir.iterdir() if p.name.startswith(".")]
        self.assertEqual(leftovers, [], "failed writes must not leave temp files")

    def test_crash_during_write_keeps_old_content(self):
        contact = self.store.create({"fn": "Another Stable"})
        uid = contact["uid"]
        path = self.vdir / f"{uid}.vcf"
        original = path.read_bytes()

        real_fdopen = os.fdopen

        class TornStream:
            def __init__(self, descriptor, mode="wb"):
                self.stream = real_fdopen(descriptor, mode)

            def __enter__(self):
                return self

            def write(self, data):
                self.stream.write(data[: len(data) // 2])  # die halfway
                raise OSError("simulated power loss")

            def flush(self):
                self.stream.flush()

            def __exit__(self, *exc):
                self.stream.close()

        with mock.patch.object(backend.os, "fdopen", side_effect=TornStream):
            with self.assertRaises(OSError):
                backend.atomic_write(path, b"x" * 4096)
        self.assertEqual(path.read_bytes(), original)

    def test_successful_write_is_complete(self):
        contact = self.store.create({"fn": "Complete Write", "note": "z" * 60000})
        path = self.vdir / f"{contact['uid']}.vcf"
        text = path.read_text(encoding="utf-8")
        self.assertTrue(text.startswith("BEGIN:VCARD"))
        self.assertTrue(text.rstrip().endswith("END:VCARD"))
        parsed = vobject.readOne(text)
        self.assertEqual(parsed.fn.value, "Complete Write")


class TestConflictCopies(ContactsCase):
    def test_concurrent_modification_writes_conflict_copy(self):
        contact = self.store.create({"fn": "Original Name", "title": "Old title"})
        uid = contact["uid"]
        expected = self.store.detail(uid)["expected"]
        # An external editor (khard, vdirsyncer) changes the file on disk.
        path = self.vdir / f"{uid}.vcf"
        text = path.read_text(encoding="utf-8").replace(
            "FN:Original Name", "FN:Externally Renamed\nX-EXTERNAL-MARK:kept")
        path.write_text(text, encoding="utf-8")
        with self.assertRaises(backend.ContactError) as caught:
            self.store.update(uid, {"title": "My edit"}, expected)
        exc = caught.exception
        self.assertEqual(exc.code, "conflict")
        conflict_name = exc.details["conflict_file"]
        self.assertRegex(conflict_name, r"\A" + uid + r"\.vcf\.conflict-\d{14}\Z")
        # The on-disk contact keeps the external version.
        disk = path.read_text(encoding="utf-8")
        self.assertIn("FN:Externally Renamed", disk)
        self.assertNotIn("TITLE:My edit", disk)
        # The conflict copy holds the user's edit applied to the current content.
        saved = (self.vdir / conflict_name).read_text(encoding="utf-8")
        self.assertIn("TITLE:My edit", saved)
        self.assertIn("FN:Externally Renamed", saved)
        self.assertIn("X-EXTERNAL-MARK:kept", saved)

    def test_matching_fingerprint_writes_normally(self):
        contact = self.store.create({"fn": "Fresh Read"})
        uid = contact["uid"]
        expected = self.store.detail(uid)["expected"]
        updated = self.store.update(uid, {"title": "Fine"}, expected)
        self.assertEqual(updated["title"], "Fine")
        self.assertEqual(list(self.vdir.glob("*.conflict-*")), [])

    def test_conflict_files_are_not_listed_as_contacts(self):
        self.write_raw("aaa111", GNARLY_FIXTURE.replace("UID:gnarly-fixture-001", "UID:aaa111"))
        (self.vdir / "aaa111.vcf.conflict-20260101000000").write_text(
            "BEGIN:VCARD\nVERSION:3.0\nFN:Ghost\nEND:VCARD\n", encoding="utf-8")
        listing = self.store.list_contacts()
        self.assertEqual(listing["count"], 1)


class TestUnknownPropertyPreservation(ContactsCase):
    def setUp(self):
        super().setUp()
        self.path = self.write_raw("gnarly-fixture-001", GNARLY_FIXTURE)

    def test_gnarly_contact_is_listed_and_searchable(self):
        listing = self.store.list_contacts()
        self.assertEqual(listing["count"], 1)
        self.assertEqual(listing["skipped_unparsable"], 0)
        model = self.store.detail("gnarly-fixture-001")
        self.assertEqual(model["fn"], "Dr. François José Müller-Schmidt III")
        self.assertEqual(len(model["emails"]), 3)  # two plain + one grouped
        self.assertEqual(self.store.search("müller")["count"], 1)
        self.assertEqual(self.store.search("fränz")["count"], 1)  # nickname

    def test_edit_preserves_everything_unknown(self):
        self.store.update("gnarly-fixture-001", {"note": "edited by goose-contacts"})
        text = self.path.read_text(encoding="utf-8")
        upper = text.upper()
        for marker in ("PRODID:-//APPLE INC.//IPHONE OS 17.0//EN",
                       "ITEM1.X-ABADR", "ITEM2.EMAIL", "ITEM2.X-ABLABEL", "_$!<OTHER>!$_",
                       "X-SOCIALPROFILE", "TYPE=TWITTER", "X-USER=FRANZMUELLER",
                       "X-ABDATE", "X-CUSTOM-WEIRD", "X-UNKNOWN-PARAM=SOMEVALUE",
                       "X-ANDROID-CUSTOM", "VND.ANDROID.CURSOR.ITEM/NICKNAME",
                       "PHOTO", "/9J/4AAQSKZJRGABAQEASABIAAD",
                       "TYPE=INTERNET", "TYPE=PREF", "FRANCOIS@MÜLLER.EXAMPLE",
                       "GROUPED@EXAMPLE.COM", "FORSCHUNG & ENTWICKLUNG",
                       "LEITENDER WISSENSCHAFTLER", "BAYERN", "FRÄNZ"):
            self.assertIn(marker, upper, f"lost property containing {marker}")
        self.assertIn("NOTE:edited by goose-contacts", text)
        parsed = vobject.readOne(text)
        self.assertEqual(str(parsed.note.value), "edited by goose-contacts")
        self.assertEqual(len(parsed.contents.get("email", [])), 3)
        self.assertEqual(len(parsed.contents.get("tel", [])), 2)
        self.assertEqual(parsed.uid.value, "gnarly-fixture-001")
        self.assertNotEqual(text_of_rev(parsed), "20240101T000000Z", "REV must be bumped")

    def test_edit_multi_value_fields_keeps_unknown_props(self):
        self.store.update("gnarly-fixture-001", {
            "emails": [{"value": "new@example.com", "types": ["home"]}]})
        text = self.path.read_text(encoding="utf-8")
        upper = text.upper()
        self.assertIn("NEW@EXAMPLE.COM", upper)
        self.assertNotIn("F.MUELLER@EXAMPLE.NET", upper)  # emails were edited
        self.assertIn("X-SOCIALPROFILE", upper)  # unknown props survive
        self.assertIn("ITEM2.X-ABLABEL", upper)
        self.assertIn("X-ANDROID-CUSTOM", upper)


def text_of_rev(card):
    return str(card.contents["rev"][0].value)


class TestImportExport(ContactsCase):
    def test_multi_contact_import_splits_and_assigns_uids(self):
        source = self.tmp / "phone-export.vcf"
        source.write_text(MULTI_IMPORT, encoding="utf-8")
        # A pre-existing contact holds import-fixed-uid-1 to force a reassignment.
        self.write_raw("import-fixed-uid-1", MULTI_IMPORT.split("END:VCARD")[0] + "END:VCARD\n")
        result = self.store.import_vcf(str(source))
        self.assertEqual(result["imported"], 3)
        self.assertEqual(len(set(result["uids"])), 3)
        listing = self.store.list_contacts()
        self.assertEqual(listing["count"], 4)
        names = {item["fn"] for item in listing["contacts"]}
        self.assertEqual(names, {"Eero Saarinen", "Aino Mäkinen", "László Kovács"})
        for uid in result["uids"]:
            vobject.readOne((self.vdir / f"{uid}.vcf").read_text(encoding="utf-8"))

    def test_import_rejects_non_vcard(self):
        source = self.tmp / "junk.vcf"
        source.write_text("not a vcard at all", encoding="utf-8")
        with self.assertRaises(backend.ContactError) as caught:
            self.store.import_vcf(str(source))
        self.assertIn(caught.exception.code, ("parse_error",))
        with self.assertRaises(backend.ContactError) as caught:
            self.store.import_vcf(str(self.tmp / "missing.vcf"))
        self.assertEqual(caught.exception.code, "not_found")

    def test_export_single_and_all(self):
        first = self.store.create({"fn": "Export One"})
        self.store.create({"fn": "Export Two"})
        single = self.store.export_vcf(first["uid"])
        self.assertIn("FN:Export One", single["vcf"])
        everything = self.store.export_vcf(None)
        target = Path(everything["path"])
        self.assertTrue(target.is_file())
        cards = list(vobject.readComponents(target.read_text(encoding="utf-8")))
        self.assertEqual(len(cards), 2)
        self.assertEqual(everything["count"], 2)


class TestBirthdays(ContactsCase):
    def test_birthdays_ics_generated_on_save_and_removed_on_delete(self):
        contact = self.store.create({"fn": "Bday Person", "birthday": "1985-04-12"})
        uid = contact["uid"]
        ics = self.store.birthdays_ics
        self.assertTrue(ics.is_file())
        text = ics.read_text(encoding="utf-8")
        self.assertIn("BEGIN:VCALENDAR", text)
        self.assertIn(f"UID:bday-{uid}@goose-contacts.local", text)
        self.assertIn("DTSTART;VALUE=DATE:19850412", text)
        self.assertIn("RRULE:FREQ=YEARLY", text)
        self.assertIn("SUMMARY:🎂 Bday Person", text)
        parsed = list(vobject.readComponents(text))
        events = [c for c in parsed if c.name == "VCALENDAR"]
        self.assertEqual(len(events), 1)
        entries = self.store.birthdays()["birthdays"]
        self.assertEqual(entries, [{"uid": uid, "fn": "Bday Person",
                                    "month": 4, "day": 12, "year": 1985}])
        self.store.delete(uid)
        self.assertNotIn(uid, ics.read_text(encoding="utf-8"))

    def test_yearless_birthday(self):
        contact = self.store.create({"fn": "No Year", "birthday": "--07-04"})
        text = self.store.birthdays_ics.read_text(encoding="utf-8")
        self.assertIn("DTSTART;VALUE=DATE:20000704", text)
        entry = self.store.birthdays()["birthdays"][0]
        self.assertEqual(entry["year"], None)
        self.assertEqual((entry["month"], entry["day"]), (7, 4))


class TestCli(ContactsCase):
    def test_full_crud_cycle_via_wrapper(self):
        created = self.run_cli("new", "--json",
                               '{"fn":"CLI Person","emails":[{"value":"cli@example.com","types":["work"]}],'
                               '"birthday":"1999-12-31"}')
        self.assertTrue(created["ok"])
        uid = created["contact"]["uid"]
        listing = self.run_cli("list")
        self.assertEqual([c["uid"] for c in listing["contacts"]], [uid])
        found = self.run_cli("search", "cli person")
        self.assertEqual(found["results"][0]["uid"], uid)
        fetched = self.run_cli("get", uid)
        self.assertEqual(fetched["contact"]["fn"], "CLI Person")
        self.assertIn("expected", fetched["contact"])
        edited = self.run_cli("edit", uid, "--json", '{"title":"CLI Title"}')
        self.assertTrue(edited["ok"])
        self.assertEqual(edited["contact"]["title"], "CLI Title")
        self.assertEqual(edited["contact"]["emails"],
                         [{"value": "cli@example.com", "types": ["work"]}])
        stats = self.run_cli("stats")
        self.assertEqual(stats["contacts"], 1)
        birthdays = self.run_cli("birthdays")
        self.assertEqual(birthdays["count"], 1)
        exported = self.run_cli("export", uid)
        self.assertIn("FN:CLI Person", exported["vcf"])
        deleted = self.run_cli("delete", uid)
        self.assertTrue(deleted["deleted"])
        self.assertEqual(self.run_cli("list")["count"], 0)

    def test_cli_errors_and_exit_codes(self):
        missing = self.run_cli("get", "deadbeef" * 4, expect=1)
        self.assertEqual(missing["error"]["code"], "not_found")
        bad_json = self.run_cli("new", "--json", "{not json", expect=1)
        self.assertEqual(bad_json["error"]["code"], "invalid_request")
        bad_uid = self.run_cli("get", "../escape", expect=1)
        self.assertEqual(bad_uid["error"]["code"], "invalid_request")
        gui = subprocess.run([str(WRAPPER), "gui"], capture_output=True, text=True,
                             env=dict(os.environ, PATH=""))
        self.assertEqual(gui.returncode, 1)
        self.assertEqual(json.loads(gui.stdout)["error"]["code"], "ui_unavailable")
        no_args = subprocess.run([str(WRAPPER)], capture_output=True, text=True,
                                 env=dict(os.environ, PATH=""))
        self.assertEqual(no_args.returncode, 1)
        self.assertEqual(json.loads(no_args.stdout)["error"]["code"], "ui_unavailable")

    def test_cli_gui_dispatches_to_launcher(self):
        with mock.patch.object(backend, "launch_gui",
                               return_value={"ok": True, "gui": "launched"}) as launch:
            self.assertEqual(backend.main(["gui"]), 0)
            launch.assert_called_once_with(new_contact=False)
        with mock.patch.object(backend, "launch_gui",
                               return_value={"ok": True, "gui": "launched"}) as launch:
            self.assertEqual(backend.main(["gui", "--new"]), 0)
            launch.assert_called_once_with(new_contact=True)
        with mock.patch.object(backend, "launch_gui",
                               return_value={"ok": True, "gui": "focused"}) as launch:
            self.assertEqual(backend.main([]), 0)
            launch.assert_called_once_with(new_contact=False)

    def test_cli_conflict_over_wrapper(self):
        created = self.run_cli("new", "--json", '{"fn":"Conflict CLI"}')
        uid = created["contact"]["uid"]
        expected = created["contact"]["expected"]
        (self.vdir / f"{uid}.vcf").write_text(
            (self.vdir / f"{uid}.vcf").read_text(encoding="utf-8") + "\n", encoding="utf-8")
        failed = self.run_cli("edit", uid, "--json",
                              json.dumps({"title": "late edit", "expected": expected}), expect=1)
        self.assertEqual(failed["error"]["code"], "conflict")
        self.assertTrue(list(self.vdir.glob(f"{uid}.vcf.conflict-*")))


@unittest.skipUnless(KHARD.exists(), "khard is not installed")
class TestKhardInterop(ContactsCase):
    def setUp(self):
        super().setUp()
        self.config = self.tmp / "khard.conf"
        self.config.write_text(
            "[addressbooks]\n[[testbook]]\n"
            f"path = {self.vdir}\n"
            "[general]\neditor = true\nmerge_editor = true\n"
            "[contact table]\nlocalize_dates = False\n"
            "[vcard]\npreferred_version = 3.0\n"
            "private_objects = Jabber, Skype\n",
            encoding="utf-8")

    def khard(self, *args, stdin=None, expect=0):
        result = subprocess.run([str(KHARD), "-c", str(self.config), *args],
                                capture_output=True, text=True, input=stdin)
        self.assertEqual(result.returncode, expect,
                         f"khard {' '.join(args)} -> {result.returncode}: {result.stderr}")
        return result.stdout

    def test_khard_reads_goose_contacts(self):
        self.store.create({"fn": "Zoë Åström", "nicknames": ["Zozo"],
                           "emails": [{"value": "zoe@example.se", "types": ["home", "pref"]},
                                      {"value": "z.astrom@work.example", "types": ["work"]}],
                           "phones": [{"value": "+46 70 123 45 67", "types": ["cell"]}],
                           "birthday": "1985-04-12", "org": "Björk & Co"})
        rows = self.khard("list", "--parsable")
        self.assertIn("Zoë Åström", rows)
        details = self.khard("details", "Zoë")
        for marker in ("zoe@example.se", "z.astrom@work.example",
                       "+46 70 123 45 67", "1985-04-12", "Björk & Co"):
            self.assertIn(marker, details)

    def test_goose_reads_khard_created_contact(self):
        template = (
            "Formatted name : Jürgén Ñuño\n"
            "First name : Jürgén\n"
            "Last name : Ñuño\n"
            "Nickname : Jürgi\n"
            "Birthday : 1990-02-28\n"
            "Organisation : Ñuño Industries\n"
            "Email :\n"
            "    home : juergen@example.de\n"
            "    work, pref : j.nuno@work.example\n"
            "Phone :\n"
            "    cell : +49 151 2345678\n")
        self.khard("new", "-a", "testbook", stdin=template)
        listing = self.store.list_contacts()
        self.assertEqual(listing["count"], 1)
        self.assertEqual(listing["skipped_unparsable"], 0)
        contact = listing["contacts"][0]
        self.assertEqual(contact["fn"], "Jürgén Ñuño")
        model = self.store.detail(contact["uid"])
        self.assertEqual(len(model["emails"]), 2)
        self.assertEqual(model["birthday"], "1990-02-28")
        self.assertEqual(model["org"], "Ñuño Industries")
        self.assertEqual(self.store.search("jürg")["count"], 1)
        self.assertEqual(self.store.search("j.nuno")["count"], 1)

    def test_khard_still_reads_after_goose_edit(self):
        self.write_raw("gnarly-fixture-001", GNARLY_FIXTURE)
        self.khard("list", "--parsable")  # khard accepts the original fixture
        self.store.update("gnarly-fixture-001", {"title": "Edited Title"})
        rows = self.khard("list", "--parsable")
        self.assertIn("Müller-Schmidt", rows)
        details = self.khard("details", "Müller")
        self.assertIn("Edited Title", details)

    def test_khard_created_contact_survives_goose_edit(self):
        template = ("Formatted name : Edit Survivor\n"
                    "First name : Edit\n"
                    "Last name : Survivor\n"
                    "Email :\n    home : survivor@example.com\n")
        self.khard("new", "-a", "testbook", stdin=template)
        uid = self.store.list_contacts()["contacts"][0]["uid"]
        raw_before = (self.vdir / f"{uid}.vcf").read_text(encoding="utf-8")
        khard_marker = [line for line in raw_before.splitlines() if line.startswith("PRODID")]
        updated = self.store.update(uid, {"note": "goose was here"})
        self.assertEqual(updated["fn"], "Edit Survivor")
        raw_after = (self.vdir / f"{uid}.vcf").read_text(encoding="utf-8")
        for line in khard_marker:
            self.assertIn(line, raw_after)
        self.khard("list", "--parsable")  # still parses for khard


if __name__ == "__main__":
    unittest.main(verbosity=2)
