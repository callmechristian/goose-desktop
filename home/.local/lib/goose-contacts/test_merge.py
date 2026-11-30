#!/usr/bin/env python3
"""Tests for the import -> review -> apply merge engine (CONTACTS-HUB.md §3).

Run with the app interpreter:
    ~/.local/share/goose-contacts/venv/bin/python ~/.local/lib/goose-contacts/test_merge.py

Every test runs against temp XDG_DATA_HOME and XDG_STATE_HOME directories; the
real vdir, staging area and snapshots are never touched. All people, numbers
and addresses below are fictional.
"""

import base64
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest

LIB = Path(__file__).resolve().parent
sys.path.insert(0, str(LIB))

import backend  # noqa: E402
import merge  # noqa: E402
import vobject  # noqa: E402

EDS_CARD = """BEGIN:VCARD
VERSION:3.0
UID:7e45b2d88f979148
N:;Thibault;;;
FN:Thibault
REV:2025-07-02T20:49:39Z
TEL;TYPE=CELL,PREF;X-EVOLUTION-E164=612345678,"+33":+33 6 12 34 56 78
X-EVOLUTION-WEBDAV-ETAG:2025-07-02T13:49:39.603-07:00
END:VCARD
"""

SAMSUNG_21 = """BEGIN:VCARD
VERSION:2.1
N;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:Popescu;=C8=98tefan;;;
FN;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:=C8=98tefan
TEL;CELL;PREF:(0712) 345 678
TEL;HOME;VOICE:+40 21 555 0100
EMAIL;HOME:stefan.p@example.ro
ORG;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:Atelier =C8=98tefan;
NOTE;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:Prima linie=0D=0AA doua linie, cu =C8=99 =
si continuare
X-YOMI-FIRST-NAME:Stefan
PHOTO;ENCODING=BASE64;JPEG:/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAPAAAAAAAAAA
 AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA

END:VCARD
"""

SIM_CARD = """BEGIN:VCARD
VERSION:2.1
N:Vasile;;;;
FN:Vasile
TEL;CELL:0733 100 200
END:VCARD
"""


def vcf(uid=None, fn=None, n=None, tels=(), emails=(), extra=()):
    lines = ["BEGIN:VCARD", "VERSION:3.0"]
    if uid:
        lines.append(f"UID:{uid}")
    if fn:
        lines.append(f"FN:{fn}")
    if n:
        lines.append(f"N:{n}")
    lines += [f"TEL;TYPE=CELL:{tel}" for tel in tels]
    lines += [f"EMAIL;TYPE=HOME:{email}" for email in emails]
    lines += list(extra)
    lines.append("END:VCARD")
    return "\n".join(lines) + "\n"


class MergeCase(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="goose-contacts-merge-test-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.saved = {name: os.environ.get(name) for name in ("XDG_DATA_HOME", "XDG_STATE_HOME")}
        os.environ["XDG_DATA_HOME"] = str(self.tmp / "data")
        os.environ["XDG_STATE_HOME"] = str(self.tmp / "state")
        self.addCleanup(self.restore_env)
        self.store = backend.Store()
        self.vdir = self.store.vdir
        self.incoming = self.tmp / "incoming"
        self.incoming.mkdir()

    def restore_env(self):
        for name, value in self.saved.items():
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value

    def live(self, uid, text):
        (self.vdir / f"{uid}.vcf").write_text(text, encoding="utf-8")

    def source_file(self, name, text):
        path = self.incoming / name
        path.write_text(text, encoding="utf-8")
        return str(path)

    def stage(self, text, source="google", name="in.vcf"):
        return merge.stage(self.store, source, [self.source_file(name, text)])

    def groups(self, kind=None):
        found = merge.review(self.store)["groups"]
        return [group for group in found if kind in (None, group["kind"])]

    def card(self, uid):
        return vobject.readOne((self.vdir / f"{uid}.vcf").read_text(encoding="utf-8"))

    def staged_cards(self):
        root = merge.staging_dir(self.store)
        return sorted(root.glob("*/*.vcf")) if root.is_dir() else []

    def prop_values(self, uid, name):
        return [str(prop.value) for prop in self.card(uid).contents.get(name, [])]

    def live_uids(self):
        return sorted(path.stem for path in self.vdir.glob("*.vcf"))


class TestStaging(MergeCase):
    def test_eds_card_is_normalized_and_cleaned(self):
        result = self.stage(EDS_CARD)
        self.assertEqual((result["staged"], result["skipped_already_imported"], result["updates"]),
                         (1, 0, 0))
        files = self.staged_cards()
        self.assertEqual(len(files), 1)
        text = files[0].read_text(encoding="utf-8")
        self.assertNotIn("X-EVOLUTION", text)
        card = vobject.readOne(text)
        self.assertEqual(str(card.tel.value), "+33612345678")
        self.assertEqual(card.tel.params["TYPE"], ["CELL", "PREF"])
        self.assertEqual(card.version.value, "3.0")
        self.assertEqual([str(p.value) for p in card.contents["x-goose-source"]], ["google"])
        self.assertEqual([str(p.value) for p in card.contents["x-goose-origin"]],
                         ["google:7e45b2d88f979148"])
        self.assertNotEqual(str(card.rev.value), "2025-07-02T20:49:39Z")
        meta = json.loads((files[0].parent / "batch.json").read_text(encoding="utf-8"))
        self.assertEqual(meta["batch"], result["batch"])
        self.assertEqual((meta["source"], meta["count"], meta["applied"]), ("google", 1, False))
        self.assertEqual(files[0].parent.name, result["batch"])
        self.assertEqual(self.live_uids(), [])  # nothing enters the vdir

    def test_romanian_numbers_and_unparsable_numbers(self):
        self.stage(vcf("r1", "Mihai", tels=["(0712) 345 678", "112", "0712 345 678"]))
        card = vobject.readOne(self.staged_cards()[0].read_text(encoding="utf-8"))
        self.assertEqual([str(p.value) for p in card.contents["tel"]], ["+40712345678", "112"])

    def test_vcard_21_quoted_printable(self):
        result = self.stage(SAMSUNG_21, source="phone")
        self.assertEqual(result["staged"], 1)
        text = self.staged_cards()[0].read_text(encoding="utf-8")
        self.assertIn("VERSION:3.0", text)
        self.assertNotIn("QUOTED-PRINTABLE", text)
        self.assertNotIn("CHARSET", text)
        card = vobject.readOne(text)
        self.assertEqual(str(card.fn.value), "Ștefan")
        self.assertEqual(card.n.value.given, "Ștefan")
        self.assertEqual(card.n.value.family, "Popescu")
        self.assertEqual([str(p.value) for p in card.contents["tel"]], ["+40712345678", "+40215550100"])
        self.assertEqual(card.contents["tel"][0].params["TYPE"], ["CELL", "PREF"])
        self.assertEqual(card.contents["tel"][1].params["TYPE"], ["HOME", "VOICE"])
        self.assertEqual(str(card.org.value[0]), "Atelier Ștefan")
        self.assertEqual(str(card.note.value), "Prima linie\nA doua linie, cu ș si continuare")
        self.assertEqual(str(card.contents["x-yomi-first-name"][0].value), "Stefan")
        self.assertIsInstance(card.photo.value, bytes)
        self.assertTrue(card.photo.value.startswith(b"\xff\xd8\xff"))
        self.assertEqual(str(card.contents["x-goose-source"][0].value), "phone")

    def test_card_without_fn_gets_one(self):
        batch = "\n".join([
            vcf("a1", n="Ionescu;Maria;;;", tels=["0722 000 001"]),
            vcf("a2", extra=["ORG:Cafenea Mică;"], tels=["0722 000 002"]),
            vcf("a3", emails=["fara.nume@example.ro"]),
            vcf("a4", tels=["0722 000 004"]),
        ])
        result = self.stage(batch, source="sim")
        self.assertEqual(result["staged"], 4)
        names = {}
        for path in self.staged_cards():
            card = vobject.readOne(path.read_text(encoding="utf-8"))
            names[str(card.uid.value)] = str(card.fn.value)
        self.assertEqual(names, {"a1": "Maria Ionescu", "a2": "Cafenea Mică",
                                 "a3": "fara.nume@example.ro", "a4": "+40722000004"})

    def test_empty_card_is_reported_not_staged(self):
        result = self.stage("BEGIN:VCARD\nVERSION:3.0\nEND:VCARD\n" + vcf("ok1", "Radu", tels=["0744 111 222"]))
        self.assertEqual((result["staged"], result["unreadable"]), (1, 1))

    def test_multi_card_file_and_directory(self):
        self.source_file("one.vcf", EDS_CARD + SIM_CARD)
        (self.incoming / "sub").mkdir()
        self.source_file("sub/two.vcf", vcf("d2", "Elena Radu", tels=["0755 123 456"]))
        self.source_file("notes.txt", "not a card")
        result = merge.stage(self.store, "other", [str(self.incoming)])
        self.assertEqual(result["staged"], 3)
        self.assertEqual(len(self.staged_cards()), 3)
        with self.assertRaises(backend.ContactError) as caught:
            merge.stage(self.store, "other", [str(self.incoming / "missing.vcf")])
        self.assertEqual(caught.exception.code, "not_found")
        with self.assertRaises(backend.ContactError) as caught:
            merge.stage(self.store, "dropbox", [str(self.incoming)])
        self.assertEqual(caught.exception.code, "invalid_request")

    def test_same_uid_twice_in_one_file_keeps_both(self):
        text = vcf("dup", "Ana Pop", tels=["0711 111 111"]) + vcf("dup", "Dar Pop", tels=["0722 222 222"])
        self.assertEqual(self.stage(text)["staged"], 2)
        origins = {str(vobject.readOne(p.read_text(encoding="utf-8")).contents["x-goose-origin"][0].value)
                   for p in self.staged_cards()}
        self.assertEqual(len(origins), 2)

    def test_restaging_the_same_source_is_idempotent(self):
        text = EDS_CARD + SIM_CARD
        first = self.stage(text)
        before = self.groups()
        second = self.stage(text)
        self.assertEqual(second["staged"], 2)
        self.assertEqual(len(self.staged_cards()), 2)
        self.assertNotEqual(first["batch"], second["batch"])
        self.assertFalse((merge.staging_dir(self.store) / first["batch"]).exists())
        review = merge.review(self.store)
        self.assertEqual(len(review["batches"]), 1)
        self.assertEqual([g["id"] for g in review["groups"]], [g["id"] for g in before])

    def test_already_imported_cards_are_skipped_at_staging(self):
        self.stage(EDS_CARD)
        merge.apply(self.store, {"import": "all"})
        self.assertEqual(len(self.live_uids()), 1)
        again = self.stage(EDS_CARD)
        self.assertEqual((again["staged"], again["skipped_already_imported"], again["updates"]),
                         (0, 1, 0))
        self.assertIsNone(again["batch"])
        self.assertEqual(self.staged_cards(), [])


class TestReview(MergeCase):
    def test_kinds(self):
        self.live("live-exact", vcf("live-exact", "Ana Pop", "Pop;Ana;;;", tels=["+40711000001"],
                                    emails=["ana@example.ro"]))
        self.live("live-likely", vcf("live-likely", "Bogdan Dima", "Dima;Bogdan;;;", tels=["+40711000002"]))
        self.live("live-check", vcf("live-check", "Familia Enache", tels=["+40211000003"]))
        self.live("live-maybe", vcf("live-maybe", "Cornel Stan", tels=["+40711000004"]))
        batch = "\n".join([
            vcf("s-exact", "Ana Pop", "Pop;Ana;;;", tels=["0711 000 001"], emails=["ANA@example.ro"]),
            vcf("s-likely", "Dima Bogdan Mihai", tels=["0711 000 002"]),
            vcf("s-check", "Gheorghe Radu", tels=["0211 000 003"]),
            vcf("s-maybe", "Cornel Stan", tels=["0711 000 099"]),
            vcf("s-new", "Dorina Tudor", tels=["0711 000 077"]),
        ])
        self.stage(batch)
        kinds = {}
        for group in self.groups():
            kinds[group["members"][0]["fn"] if group["kind"] != "new" else "Dorina Tudor"] = group["kind"]
        self.assertEqual(kinds, {"Ana Pop": "exact", "Bogdan Dima": "likely",
                                 "Familia Enache": "check", "Cornel Stan": "maybe",
                                 "Dorina Tudor": "new"})
        counts = merge.review(self.store)["counts"]
        self.assertEqual(counts, {"exact": 1, "likely": 1, "check": 1, "maybe": 1, "update": 0, "new": 1})

    def test_name_alone_never_joins_a_strong_group(self):
        self.live("p1", vcf("p1", "Ana Pop", tels=["+40711000010"]))
        self.live("p2", vcf("p2", "Ana Pop", tels=["+40711000011"]))
        groups = self.groups()
        self.assertEqual([g["kind"] for g in groups], ["maybe"])
        self.assertEqual(groups[0]["shared"], {"phones": [], "emails": []})

    def test_name_normalization(self):
        self.live("n1", vcf("n1", "Ștefan Ion-Luca", tels=["+40711000020"]))
        self.live("n2", vcf("n2", "ion luca STEFAN", tels=["+40711000021"]))
        self.assertEqual([g["kind"] for g in self.groups()], ["maybe"])

    def test_transitive_groups(self):
        self.live("a", vcf("a", "Ioana Marin", tels=["+40711000030"]))
        self.live("b", vcf("b", "Ioana M.", tels=["0711 000 030"], emails=["ioana@example.ro"]))
        self.stage(vcf("c", "Ioana Marin-Pop", emails=["Ioana@Example.ro"]))
        groups = self.groups()
        self.assertEqual(len(groups), 1)
        self.assertEqual(len(groups[0]["members"]), 3)
        self.assertEqual(groups[0]["kind"], "likely")
        self.assertEqual(groups[0]["shared"], {"phones": ["+40711000030"], "emails": ["ioana@example.ro"]})

    def test_group_ids_are_stable_across_runs_and_batches(self):
        self.live("v1", vcf("v1", "Ana Pop", tels=["+40711000040"]))
        self.stage(vcf("g1", "Ana Pop", tels=["0711 000 040"]))
        first = [g["id"] for g in self.groups()]
        self.assertEqual(first, [g["id"] for g in self.groups()])
        self.stage(vcf("g1", "Ana Pop", tels=["0711 000 040"]), name="again.vcf")
        self.assertEqual(first, [g["id"] for g in self.groups()])
        self.assertEqual(len(first[0]), 12)

    def test_review_is_compact_and_has_a_merged_preview(self):
        self.live("v1", vcf("v1", "Ana Pop", "Pop;Ana;;;", tels=["+40711000050"],
                            extra=["PHOTO;ENCODING=b;TYPE=JPEG:/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAPAAAAAAAAAA"]))
        self.stage(vcf("g1", "Ana Pop", tels=["0711 000 050"], emails=["ana@example.ro"]))
        group = self.groups()[0]
        merged = group["merged"]
        self.assertEqual(merged["uid"], "v1")
        self.assertEqual([p["value"] for p in merged["phones"]], ["+40711000050"])
        self.assertEqual([e["value"] for e in merged["emails"]], ["ana@example.ro"])
        self.assertNotIn("photo", merged)
        self.assertTrue(merged["has_photo"])
        self.assertEqual(group["survivor"], "v1")
        self.assertEqual({m["kind"] for m in group["members"]}, {"live", "staged"})
        self.assertEqual(group["members"][0]["uid"], "v1")
        self.assertNotIn("vcf", json.dumps(group))  # no raw vCards in the review

    def test_thousand_contacts_fit_the_response_limit(self):
        cards = []
        for index in range(1000):
            cards.append(vcf(f"bulk{index}", f"Person Number{index:04d}", f"Number{index:04d};Person;;;",
                             tels=[f"0720 {index:06d}"], emails=[f"p{index}@example.ro"],
                             extra=[f"NOTE:Fictional contact number {index} with a short note",
                                    "ORG:Atelier Fictiv;", "ADR;TYPE=HOME:;;Strada Exemplu 1;Cluj;;400000;Romania"]))
        self.stage("".join(cards))
        for index in range(0, 200):  # some live duplicates with a different spelling of the same number
            self.live(f"l{index}", vcf(f"l{index}", f"Person Number{index:04d}", tels=[f"+4072{index:07d}"[:12]]))
        response = backend.handle({"op": "review"})
        self.assertTrue(response["ok"], response)
        self.assertLess(len(json.dumps(response, ensure_ascii=False).encode("utf-8")), backend.MAX_RESPONSE)
        self.assertGreaterEqual(len(response["groups"]), 1000)


class TestUpdate(MergeCase):
    ORIGIN = ["X-GOOSE-SOURCE:google", "X-GOOSE-ORIGIN:google:u-1"]

    def make_live(self, extra=()):
        self.live("keep", vcf("keep", "Mara Vlad", "Vlad;Mara;;;", tels=["+40711000060"],
                              emails=["mara@example.ro"], extra=[*self.ORIGIN, *extra]))

    def test_nothing_new_is_skipped_and_counted(self):
        self.make_live()
        result = self.stage(vcf("u-1", "Mara Vlad", "Vlad;Mara;;;", tels=["0711 000 060"],
                                emails=["MARA@example.ro"]))
        self.assertEqual((result["staged"], result["skipped_already_imported"], result["updates"]), (0, 1, 0))
        self.assertEqual(self.groups(), [])

    def test_shorter_name_is_not_a_change(self):
        self.make_live()
        result = self.stage(vcf("u-1", "Mara", tels=["0711 000 060"]))
        self.assertEqual(result["skipped_already_imported"], 1)

    def test_something_new_becomes_an_update_proposal(self):
        self.make_live(["NOTE:Old note"])
        result = self.stage(vcf("u-1", "Mara Vlad", tels=["0711 000 060", "0711 000 061"],
                                emails=["mara.vlad@example.com"],
                                extra=["BDAY:1990-04-05", "ORG:Fictiv SRL;", "NOTE:New note"]))
        self.assertEqual((result["staged"], result["updates"]), (1, 1))
        group = self.groups("update")[0]
        self.assertEqual(group["survivor"], "keep")
        self.assertEqual(group["changes"], {"phones": ["+40711000061"], "emails": ["mara.vlad@example.com"],
                                           "birthday": "1990-04-05", "org": "Fictiv SRL", "note": True})
        self.assertEqual({m["kind"] for m in group["members"]}, {"live", "staged"})
        self.assertEqual(merge.review(self.store)["counts"]["update"], 1)

    def test_applying_an_update_unions_and_never_removes(self):
        self.make_live(["NOTE:Old note", "NICKNAME:Mimi", "X-CUSTOM-THING:keep me", "TITLE:Doctor",
                        "BDAY:--04-05"])
        self.stage(vcf("u-1", "Mara Vlad-Nistor", tels=["0711 000 061"], emails=["other@example.ro"],
                       extra=["BDAY:1990-04-05", "TITLE:Professor", "NOTE:New note", "X-YOMI-LAST-NAME:Vlad",
                              "NICKNAME:Mara V"]))
        group = self.groups("update")[0]
        result = merge.apply(self.store, {"update": [group["id"]]})
        self.assertEqual(result["written"], ["keep"])
        self.assertEqual(result["applied"]["update"], 1)
        self.assertEqual(result["deleted"], [])
        card = self.card("keep")
        self.assertEqual(str(card.fn.value), "Mara Vlad")  # the live name stays
        self.assertEqual(sorted(str(p.value) for p in card.contents["tel"]), ["+40711000060", "+40711000061"])
        self.assertEqual(sorted(str(p.value) for p in card.contents["email"]),
                         ["mara@example.ro", "other@example.ro"])
        self.assertEqual(str(card.title.value), "Doctor")
        self.assertEqual(str(card.bday.value), "1990-04-05")  # a full date refines the yearless one
        self.assertEqual(str(card.note.value), "Old note\n\nNew note")
        self.assertEqual(sorted(str(p.value) for p in card.contents["nickname"]), ["Mara V", "Mara Vlad-Nistor", "Mimi"])
        self.assertEqual(str(card.contents["x-custom-thing"][0].value), "keep me")
        self.assertEqual(str(card.contents["x-yomi-last-name"][0].value), "Vlad")
        self.assertEqual(self.staged_cards(), [])
        self.assertEqual(self.groups(), [])
        # converged: staging the same card again brings nothing new
        again = self.stage(vcf("u-1", "Mara Vlad-Nistor", tels=["0711 000 061"], emails=["other@example.ro"],
                               extra=["BDAY:1990-04-05", "TITLE:Professor", "NOTE:New note",
                                      "X-YOMI-LAST-NAME:Vlad", "NICKNAME:Mara V"]))
        self.assertEqual((again["staged"], again["skipped_already_imported"]), (0, 1))


class TestApply(MergeCase):
    def test_merge_with_live_survivor(self):
        self.live("rich", vcf("rich", "Ana Maria Pop", "Pop;Ana;Maria;;", tels=["+40711000070"],
                              emails=["ana@example.ro"],
                              extra=["ORG:Fictiv SRL;", "X-GOOSE-SOURCE:google",
                                     "X-GOOSE-ORIGIN:google:old-1", "X-VENDOR-FLAG;X-PARAM=1:keep\\;me"]))
        self.live("poor", vcf("poor", "Ana Pop", tels=["0711 000 070"],
                              extra=["X-GOOSE-MERGED-UID:long-gone", "URL:https://ana.example.ro/",
                                     "item1.EMAIL:ana.work@example.ro", "item1.X-ABLabel:Work"]))
        self.stage(vcf("s1", "Ana Pop", tels=["0711 000 070", "0711 000 071"], emails=["ana@example.ro"],
                       extra=["BDAY:1991-06-07", "NOTE:From the phone", "X-YOMI-FIRST-NAME:Ana"]), source="phone")
        group = self.groups()[0]
        self.assertIn(group["kind"], ("exact", "likely"))
        result = merge.apply(self.store, {"merge": [group["id"]]})
        self.assertEqual(result["written"], ["rich"])
        self.assertEqual(result["deleted"], ["poor"])
        self.assertTrue(Path(result["snapshot"]).is_file())
        self.assertEqual(self.live_uids(), ["rich"])
        card = self.card("rich")
        self.assertEqual(str(card.uid.value), "rich")
        self.assertEqual(str(card.fn.value), "Ana Maria Pop")
        self.assertEqual(card.n.value.additional, "Maria")
        self.assertEqual(sorted(str(p.value) for p in card.contents["tel"]), ["+40711000070", "+40711000071"])
        self.assertEqual(sorted(str(p.value) for p in card.contents["email"]),
                         ["ana.work@example.ro", "ana@example.ro"])
        labelled = [p for p in card.contents["email"] if p.group]
        self.assertEqual(len(labelled), 1)
        self.assertEqual([str(p.value) for p in card.contents["x-ablabel"] if p.group == labelled[0].group],
                         ["Work"])
        self.assertEqual(str(card.org.value[0]), "Fictiv SRL")
        self.assertEqual(str(card.url.value), "https://ana.example.ro/")
        self.assertEqual(str(card.bday.value), "1991-06-07")
        self.assertEqual(str(card.note.value), "From the phone")
        self.assertEqual(sorted(str(p.value) for p in card.contents["x-goose-merged-uid"]), ["long-gone", "poor"])
        self.assertEqual(sorted(str(p.value) for p in card.contents["x-goose-source"]), ["google", "phone"])
        self.assertEqual(sorted(str(p.value) for p in card.contents["x-goose-origin"]),
                         ["google:old-1", "phone:s1"])
        self.assertEqual(self.staged_cards(), [])
        self.assertEqual(self.groups(), [])
        # unknown properties survive, with their parameters
        self.assertEqual(str(card.contents["x-vendor-flag"][0].value), "keep;me")
        self.assertEqual(card.contents["x-vendor-flag"][0].params["X-PARAM"], ["1"])
        self.assertEqual(str(card.contents["x-yomi-first-name"][0].value), "Ana")
        self.assertTrue(card.contents["rev"])
        # the birthdays calendar was refreshed once
        self.assertIn("Ana Maria Pop", self.store.birthdays_ics.read_text(encoding="utf-8"))

    def test_apply_of_an_all_staged_group_makes_a_new_contact(self):
        self.stage(vcf("g1", "Dar Ilie", "Ilie;Dar;;;", tels=["0711 000 080"]), source="google", name="g.vcf")
        self.stage(vcf("p1", "Dar Ilie", tels=["0711 000 080"], emails=["dar@example.ro"]), source="phone", name="p.vcf")
        group = self.groups()[0]
        self.assertEqual({m["kind"] for m in group["members"]}, {"staged"})
        self.assertIsNone(group["survivor"])
        result = merge.apply(self.store, {"merge": [group["id"]]})
        self.assertEqual(len(result["written"]), 1)
        self.assertEqual(result["deleted"], [])
        uid = result["written"][0]
        self.assertRegex(uid, r"^[0-9a-f]{32}$")
        self.assertEqual(self.live_uids(), [uid])
        card = self.card(uid)
        self.assertEqual(str(card.uid.value), uid)
        self.assertEqual(sorted(str(p.value) for p in card.contents["x-goose-source"]), ["google", "phone"])
        self.assertEqual(sorted(str(p.value) for p in card.contents["x-goose-origin"]),
                         ["google:g1", "phone:p1"])
        self.assertEqual(str(card.contents["email"][0].value), "dar@example.ro")
        self.assertEqual(self.staged_cards(), [])
        for directory, meta in [(d, merge.read_meta(d)) for d in merge.staging_dir(self.store).iterdir()]:
            self.assertTrue(meta["applied"], directory)
        self.assertEqual(merge.review(self.store)["batches"], [])

    def test_import_all_and_selected(self):
        self.stage("".join(vcf(f"n{i}", f"New Person{i}", tels=[f"0730 00{i} 000"]) for i in range(1, 4)))
        review = merge.review(self.store)
        self.assertEqual(review["counts"]["new"], 3)
        one = review["groups"][0]["id"]
        result = merge.apply(self.store, {"import": [one]})
        self.assertEqual((len(result["written"]), result["applied"]["import"]), (1, 1))
        self.assertEqual(merge.review(self.store)["counts"]["new"], 2)
        result = merge.apply(self.store, {"import": "all"})
        self.assertEqual(len(result["written"]), 2)
        self.assertEqual(len(self.live_uids()), 3)
        self.assertEqual(len({str(self.card(u).uid.value) for u in self.live_uids()}), 3)
        card = self.card(self.live_uids()[0])
        self.assertTrue(str(card.contents["x-goose-origin"][0].value).startswith("google:n"))
        self.assertEqual(merge.review(self.store)["batches"], [])
        # a re-export of the same Google contacts is now recognized
        again = self.stage("".join(vcf(f"n{i}", f"New Person{i}", tels=[f"0730 00{i} 000"]) for i in range(1, 4)))
        self.assertEqual((again["staged"], again["skipped_already_imported"]), (0, 3))

    def test_rejected_name_only_pair_becomes_new_and_stays_rejected_after_import(self):
        self.stage(vcf("g1", "Ana Pop", tels=["0711 000 140"]), source="google", name="g.vcf")
        self.stage(vcf("p1", "Ana Pop", tels=["0722 000 141"]), source="phone", name="p.vcf")
        group = self.groups()[0]
        self.assertEqual(group["kind"], "maybe")
        merge.apply(self.store, {"reject": [group["id"]]})
        review = merge.review(self.store)
        self.assertEqual(review["counts"], {"exact": 0, "likely": 0, "check": 0, "maybe": 0, "update": 0, "new": 2})
        self.assertEqual(review["suppressed"], 1)
        result = merge.apply(self.store, {"import": "all"})
        self.assertEqual(len(result["written"]), 2)
        self.assertEqual(self.staged_cards(), [])
        # the same pair now exists as live cards; it hashes like the staged pair and stays rejected
        after = merge.review(self.store)
        self.assertEqual(after["groups"], [])
        self.assertEqual(after["suppressed"], 1)
        self.assertEqual(after["batches"], [])

    def test_rejected_group_with_a_live_member_frees_only_its_staged_cards(self):
        self.live("keep", vcf("keep", "Familia Enache", tels=["+40211000150"]))
        self.stage(vcf("g1", "Gheorghe Radu", tels=["0211 000 150"]))
        group = self.groups()[0]
        self.assertEqual(group["kind"], "check")
        merge.apply(self.store, {"reject": [group["id"]]})
        self.assertEqual([g["kind"] for g in self.groups()], ["new"])
        result = merge.apply(self.store, {"import": "all"})
        self.assertEqual(len(result["written"]), 1)
        self.assertEqual(result["deleted"], [])
        self.assertEqual(len(self.live_uids()), 2)
        self.assertIn("keep", self.live_uids())
        self.assertEqual(self.groups(), [])  # the shared landline is not proposed again

    def test_live_card_identity_is_its_sorted_origins(self):
        # a live card made from two sources is identified by both origins, not by its uid
        self.stage(vcf("g1", "Dar Ilie", tels=["0711 000 170"]), source="google", name="g.vcf")
        self.stage(vcf("p1", "Dar Ilie", tels=["0711 000 170"]), source="phone", name="p.vcf")
        merged_id = self.groups()[0]["id"]
        merge.apply(self.store, {"merge": [merged_id]})
        entry = merge.load_live(self.store)[0]
        self.assertEqual(entry.identity, "google:g1|phone:p1")

    def test_rejection_is_suppressed_and_recorded(self):
        self.live("v1", vcf("v1", "Ana Pop", tels=["+40711000090"]))
        self.live("v2", vcf("v2", "Ana Pop", tels=["+40711000091"]))
        group = self.groups()[0]
        result = merge.apply(self.store, {"reject": [group["id"]]})
        self.assertEqual(result["rejected"], [group["id"]])
        self.assertIsNone(result["snapshot"])  # nothing was written to the vdir
        self.assertEqual(self.groups(), [])
        self.assertEqual(merge.review(self.store)["suppressed"], 1)
        decisions = json.loads((Path(os.environ["XDG_STATE_HOME"]) / "goose-contacts" /
                                "merge-decisions.json").read_text(encoding="utf-8"))
        self.assertIn(group["id"], decisions["rejected"])
        # the decision survives a new run, and a new member makes the group a different one
        self.assertEqual(self.groups(), [])
        self.live("v3", vcf("v3", "Ana Pop", tels=["+40711000092"]))
        self.assertEqual(len(self.groups()), 1)
        self.assertEqual(self.live_uids(), ["v1", "v2", "v3"])

    def test_stale_and_wrong_kind_ids_are_skipped_not_fatal(self):
        self.stage(vcf("n1", "Nou Nou", tels=["0730 000 001"]))
        new_id = self.groups()[0]["id"]
        result = merge.apply(self.store, {"merge": [new_id, "0123456789ab"]})
        self.assertEqual(sorted((s["id"], s["reason"]) for s in result["skipped"]),
                         sorted([("0123456789ab", "unknown_group"), (new_id, "wrong_kind")]))
        self.assertEqual((result["written"], result["snapshot"]), ([], None))
        for bad in ({"merge": "all"}, {"explode": []}, {"import": ["../x"]}, []):
            with self.assertRaises(backend.ContactError) as caught:
                merge.apply(self.store, bad)
            self.assertEqual(caught.exception.code, "invalid_request")

    def test_write_card_diverts_a_changed_file_to_a_conflict_copy(self):
        self.live("v2", vcf("v2", "Ana Pop", tels=["+40711000100"]))
        expected = backend.fingerprint((self.vdir / "v2.vcf").stat())
        (self.vdir / "v2.vcf").write_text(vcf("v2", "Ana Pop", tels=["+40711000100"], extra=["NOTE:edited"]))
        with self.assertRaises(backend.ContactError) as caught:
            self.store.write_card("v2", vobject.readOne(vcf("v2", "Ana Pop")), expected)
        self.assertEqual(caught.exception.code, "conflict")
        self.assertEqual(len(list(self.vdir.glob("v2.vcf.conflict-*"))), 1)
        self.assertIn("edited", (self.vdir / "v2.vcf").read_text(encoding="utf-8"))

    def test_apply_reports_a_conflict_and_keeps_everything(self):
        self.live("v1", vcf("v1", "Ana Pop", tels=["+40711000110"]))
        self.live("v2", vcf("v2", "Ana Pop", tels=["+40711000110", "+40711000111"]))
        group = self.groups()[0]
        survivor = group["survivor"]
        real_build = merge.build_groups

        def build_then_edit(store):
            built = real_build(store)
            (self.vdir / f"{survivor}.vcf").write_text(
                vcf(survivor, "Ana Pop", tels=["+40711000110"], extra=["NOTE:edited elsewhere"]))
            return built

        merge.build_groups = build_then_edit
        try:
            result = merge.apply(self.store, {"merge": [group["id"]]})
        finally:
            merge.build_groups = real_build
        self.assertEqual(result["written"], [])
        self.assertEqual(result["deleted"], [])
        self.assertEqual(result["failed"][0]["code"], "conflict")
        self.assertEqual(self.live_uids(), ["v1", "v2"])
        self.assertEqual(len(list(self.vdir.glob("*.vcf.conflict-*"))), 1)

    def test_snapshot_contains_the_vdir_and_is_capped_at_ten(self):
        self.live("v1", vcf("v1", "Ana Pop", tels=["+40711000120"]))
        names = []
        for index in range(12):
            self.stage(vcf(f"s{index}", f"Solo Person{index}", tels=[f"0731 000 {index:03d}"]), name=f"s{index}.vcf")
            result = merge.apply(self.store, {"import": "all"})
            names.append(Path(result["snapshot"]))
        folder = Path(os.environ["XDG_STATE_HOME"]) / "goose-contacts" / "snapshots"
        kept = sorted(folder.glob("*.tar.gz"))
        self.assertEqual(len(kept), 10)
        self.assertEqual({path.name for path in kept}, {path.name for path in names[2:]})
        with tarfile.open(names[-1]) as archive:
            members = archive.getnames()
        self.assertIn("contacts/v1.vcf", members)
        self.assertEqual(len([m for m in members if m.endswith(".vcf")]), 12)  # v1 + 11 earlier imports
        self.assertEqual(oct(folder.stat().st_mode & 0o777), "0o700")

    def test_name_comes_from_the_most_complete_member_and_photo_is_the_largest(self):
        small = "/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAPAAAAAAAAAA"
        large = small + "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        self.live("short", vcf("short", "Teo", tels=["+40711000130"], extra=[f"PHOTO;ENCODING=b;TYPE=JPEG:{small}"]))
        self.stage(vcf("g9", "Teodor Lungu", "Lungu;Teodor;;;", tels=["0711 000 130"],
                       extra=[f"PHOTO;ENCODING=b;TYPE=JPEG:{large}"]))
        self.stage(vcf("p9", "Teo Lungu", tels=["0711 000 130"]), source="phone", name="p.vcf")
        group = self.groups()[0]
        self.assertTrue(group["merged"]["has_photo"])
        merge.apply(self.store, {"merge": [group["id"]]})
        card = self.card("short")
        self.assertEqual(self.live_uids(), ["short"])
        self.assertEqual(str(card.fn.value), "Teodor Lungu")
        self.assertEqual((card.n.value.family, card.n.value.given), ("Lungu", "Teodor"))
        self.assertEqual(len(card.photo.value), len(base64.b64decode(large)))
        self.assertEqual(len(card.contents["photo"]), 1)
        self.assertEqual(sorted(str(p.value) for p in card.contents["x-goose-origin"]), ["google:g9", "phone:p9"])

    def test_sim_entry_with_one_number_joins_the_fuller_contact(self):
        self.live("full", vcf("full", "Vasile Ionescu", "Ionescu;Vasile;;;", tels=["+40733100200"],
                              emails=["vasile@example.ro"]))
        self.stage(SIM_CARD, source="sim")
        group = self.groups()[0]
        self.assertEqual(group["kind"], "likely")
        merge.apply(self.store, {"merge": [group["id"]]})
        self.assertEqual(str(self.card("full").fn.value), "Vasile Ionescu")
        self.assertEqual(self.prop_values("full", "x-goose-source"), ["sim"])

    def test_cli_round_trip(self):
        env = dict(os.environ)
        script = str(LIB / "backend.py")

        def run(*args, expect=0):
            result = subprocess.run([sys.executable, "-B", script, *args], capture_output=True, text=True, env=env)
            self.assertEqual(result.returncode, expect, result.stderr + result.stdout)
            return json.loads(result.stdout)

        path = self.source_file("cli.vcf", EDS_CARD + SIM_CARD)
        staged = run("stage", "--source", "google", path)
        self.assertEqual((staged["ok"], staged["staged"]), (True, 2))
        review = run("review")
        self.assertEqual(review["counts"]["new"], 2)
        applied = run("apply", "--json", '{"import":"all"}')
        self.assertEqual(len(applied["written"]), 2)
        self.assertEqual(run("stats")["contacts"], 2)
        bad = run("apply", "--json", '{"bogus":1}', expect=1)
        self.assertEqual(bad["error"]["code"], "invalid_request")
        self.assertEqual(run("stage", "--source", "google", str(self.incoming / "nope.vcf"), expect=1)
                         ["error"]["code"], "not_found")

    def test_serve_dispatch_ops(self):
        self.source_file("d.vcf", EDS_CARD)
        staged = backend.handle({"op": "stage", "source": "phone", "paths": [str(self.incoming / "d.vcf")]})
        self.assertTrue(staged["ok"])
        self.assertEqual(backend.handle({"op": "review"})["counts"]["new"], 1)
        applied = backend.handle({"op": "apply", "id": 7, "import": "all"})
        self.assertTrue(applied["ok"])
        self.assertEqual(len(applied["written"]), 1)


if __name__ == "__main__":
    unittest.main()
