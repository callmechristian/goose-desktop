#!/usr/bin/env python3
"""Tests for forgotten people and automated relay addresses.

Run with the app interpreter:
    ~/.local/share/goose-contacts/venv/bin/python -B test_forget.py

Every test runs against temp XDG dirs; the real forgotten.json is never opened. All people, numbers and
addresses are fictional. The model is mocked (test_enrich's stand-in).
"""

from contextlib import closing
import hashlib
import json
import os
from pathlib import Path
import shutil
import sqlite3
import sys
import tempfile
import unittest
from unittest import mock

LIB = Path(__file__).resolve().parent
sys.path.insert(0, str(LIB))

import activity  # noqa: E402
import backend  # noqa: E402
import dupes  # noqa: E402
import enrichers  # noqa: E402
import facts  # noqa: E402
import forget  # noqa: E402
import merge  # noqa: E402
import names  # noqa: E402
import test_enrich as te  # noqa: E402
import triage  # noqa: E402
import vobject  # noqa: E402

RELAY = "1f171208-1194-4e79-bcf7-41dedf6148ed@notifications.chat"


def sha(salt, kind, value):
    return hashlib.sha256(f"{salt}:{kind}:{value}".encode()).hexdigest()


class AutomatedAddressTests(unittest.TestCase):
    def test_flagged(self):
        for addr in (RELAY, "1F171208-1194-4E79-BCF7-41DEDF6148ED@example.com", "a1b2c3d4e5f6a7b8c9d0e1f2@example.com",
                     "user8f3k29dk4j2l9sk3m4n5@example.com", "noreply@shop.ro", "no-reply@shop.ro",
                     "donotreply@shop.ro", "ana@notifications.example.com", "x@reply.github.com",
                     "octocat@users.noreply.github.com", "a@bounce.example.com", "a@bounces.example.com",
                     "a@mailer.example.com", "a@messaging.example.com", "a@relay.example.com",
                     "abc@guest.booking.com", "abc@m.facebookmail.com", "abc@notifications.chat"):
            self.assertTrue(triage.automated_address(addr), addr)

    def test_people_and_roles_pass(self):
        for addr in ("ana.popescu@example.com", "info@shop.ro", "contact@atelier.ro", "support@shop.ro",
                     "alexandrumihaipopescu@example.com", "ana+news@example.com", "bob@booking.com",
                     "bob@facebook.com", "", "nonsense", None):
            self.assertIsNone(triage.automated_address(addr), addr)

    def test_reasons_are_text(self):
        self.assertIn("relay", triage.automated_address(RELAY))


class Base(te.EnrichCase):
    def setUp(self):
        super().setUp()
        forget.clear_cache()
        self.addCleanup(forget.clear_cache)
        self.store.archive_dir.mkdir(parents=True, exist_ok=True)

    def forgotten_text(self):
        return forget.path().read_text(encoding="utf-8")

    def forget_values(self, **kinds):
        """Add a card made of the given raw values (phones, emails, origins)."""
        return forget.add({"phones": kinds.get("phones", []), "emails": kinds.get("emails", []),
                           "origins": kinds.get("origins", [])})


class FingerprintTests(Base):
    def test_each_kind_matches_and_hashes_with_the_salt(self):
        self.forget_values(phones=["0722 123 456"], emails=["  Ana@Example.COM "], origins=["gaggle:123"])
        data = json.loads(self.forgotten_text())
        salt = data["salt"]
        self.assertEqual(set(data["keys"]), {sha(salt, "tel", "+40722123456"), sha(salt, "tel", "0722 123 456"),
                                            sha(salt, "email", "ana@example.com"), sha(salt, "origin", "gaggle:123")})
        self.assertTrue(forget.is_forgotten({"phones": ["+40 722 123 456"]}))
        self.assertTrue(forget.is_forgotten({"emails": ["ana@example.com"]}))
        self.assertTrue(forget.is_forgotten({"origin": "gaggle:123"}))
        self.assertFalse(forget.is_forgotten({"origin": "gaggle:124", "phones": ["+40700000009"]}))

    def test_any_part_of_a_card_matches(self):
        self.forget_values(emails=["ana@example.com"])
        card = vobject.readOne(te.vcf("u", "Someone", "TEL:+40733000111", "EMAIL:ANA@example.com"))
        self.assertTrue(forget.is_forgotten(card))
        self.assertTrue(forget.is_forgotten(merge.Entry("staged", "google:u", card, source="google")))

    def test_raw_values_never_appear(self):
        self.forget_values(phones=["0722 123 456", "+40722123456"], emails=["ana@example.com"], origins=["mail:ana@example.com"])
        text = self.forgotten_text()
        for raw in ("0722", "+40", "ana@", "example", "gaggle", "mail:"):
            self.assertNotIn(raw, text)

    def test_missing_and_corrupt_files_are_harmless(self):
        self.assertFalse(forget.is_forgotten({"emails": ["a@b.c"]}))
        forget.path().parent.mkdir(parents=True, exist_ok=True)
        for junk in ("{not json", "[]", '{"salt": "", "keys": ["x"]}', '{"salt": "s", "keys": "no"}', ""):
            forget.path().write_text(junk, encoding="utf-8")
            forget.clear_cache()
            self.assertFalse(forget.is_forgotten({"emails": ["a@b.c"]}), junk)
        forget.path().write_text("{broken", encoding="utf-8")
        forget.clear_cache()
        self.assertEqual(self.forget_values(emails=["a@b.c"]), 1)  # recovers with a fresh file
        self.assertTrue(forget.is_forgotten({"emails": ["a@b.c"]}))
        self.assertTrue(forget.path().with_name("forgotten.json.bad").exists())

    def test_cache_follows_the_file(self):
        self.forget_values(emails=["a@b.c"])
        self.assertTrue(forget.is_forgotten({"emails": ["a@b.c"]}))
        forget.path().unlink()
        self.assertFalse(forget.is_forgotten({"emails": ["a@b.c"]}))

    def test_add_is_idempotent_and_keeps_the_salt(self):
        self.forget_values(emails=["a@b.c"])
        salt = json.loads(self.forgotten_text())["salt"]
        self.assertEqual(self.forget_values(emails=["A@B.C"]), 0)
        self.assertEqual(json.loads(self.forgotten_text())["salt"], salt)
        self.forget_values(emails=["d@e.f"])
        self.assertEqual(json.loads(self.forgotten_text())["salt"], salt)


class StagingTests(Base):
    def setUp(self):
        super().setUp()
        self.forget_values(phones=["+40722000111"], emails=["gone@example.com"], origins=["gaggle:7"])
        (self.tmp / "in").mkdir()

    def stage(self, source, text):
        path = self.tmp / "in" / f"{source}.vcf"
        path.write_text(text, encoding="utf-8")
        return merge.stage(self.store, source, [str(path)])

    def test_every_source_drops_forgotten_cards_and_counts_them(self):
        for source in ("google", "phone", "sim", "gaggle", "mail", "phonelog"):
            text = (te.vcf("a", "By Phone", "TEL:0722 000 111", "X-GOOSE-RELEVANT:1")
                    + te.vcf("b", "By Mail", "EMAIL:Gone@Example.com", "X-GOOSE-RELEVANT:1")
                    + te.vcf("c", "Fine Person", "TEL:+40733222333", "EMAIL:fine@example.com", "X-GOOSE-RELEVANT:1"))
            result = self.stage(source, text)
            self.assertEqual(result["forgotten"], 2, source)
            self.assertEqual(result["staged"], 1, source)
        names_ = {str(vobject.readOne(path.read_text()).fn.value) for path in
                  merge.staging_dir(self.store).glob("*/*.vcf")}
        self.assertEqual(names_, {"Fine Person"})

    def test_origin_match_and_all_forgotten(self):
        result = self.stage("gaggle", te.vcf("7", "Seven", "TEL:+40799999999", "X-GOOSE-RELEVANT:1"))
        self.assertEqual((result["forgotten"], result["staged"], result["batch"]), (1, 0, None))

    def test_unforgotten_pass_through_with_zero(self):
        self.assertEqual(self.stage("google", te.vcf("c", "Fine", "TEL:+40733222333"))["forgotten"], 0)


class EnrichmentTests(Base):
    def test_no_activity_rows_for_forgotten_origins_or_keys(self):
        self.build_gaggle()
        self.build_mail()
        self.forget_values(phones=["+40733111222"])            # gaggle person 3 (Cora)
        self.forget_values(origins=["mail:finn@example.org"])
        self.forget_values(emails=["erin@example.org"])
        gaggle = enrichers.run(self.store, "gaggle")["sources"]["gaggle"]
        mail = enrichers.run(self.store, "mail")["sources"]["mail"]
        self.assertEqual(gaggle["forgotten"], 1)
        self.assertEqual(mail["forgotten"], 2)
        origins = {row[0] for row in self.activity_rows()}
        self.assertNotIn("gaggle:3", origins)
        self.assertNotIn("mail:finn@example.org", origins)
        self.assertNotIn("mail:erin@example.org", origins)
        self.assertIn("gaggle:1", origins)
        self.assertNotIn("Cora", json.dumps(merge.review(self.store)))

    def test_phonelog_forgotten_number(self):
        self.forget_values(phones=["+40755000001"])
        enrichers.run(self.store, "phonelog", self.xml("sms.xml", te.SMS_XML))
        self.assertFalse([row for row in self.activity_rows() if "40755000001" in row[0]])
        self.assertTrue([row for row in self.activity_rows() if "40755000003" in row[0]])

    def test_automated_mail_senders_are_never_staged(self):
        self.build_mail()
        path = self.tmp / "data/mailgoose/mailgoose.db"
        with closing(sqlite3.connect(path)) as db:
            db.executemany(
                "INSERT INTO senders (account, addr, domain, display_name, class, reason, decided_by,"
                " sent_to_count, received_count, first_seen, last_seen)"
                " VALUES ('a', ?, ?, ?, 'person', 'test', 'user', 2, 3, ?, ?)",
                [(RELAY, "notifications.chat", "Startco", te.sec(30), te.sec(1)),
                 ("info@shop.ro", "shop.ro", "Shop", te.sec(30), te.sec(1))])
            db.commit()
        result = enrichers.run(self.store, "mail")["sources"]["mail"]
        self.assertEqual(result["scanned"], 4)  # dora, erin, info@shop.ro (finn only wrote to the user) + shop
        review = json.dumps(merge.review(self.store))
        self.assertNotIn("notifications.chat", review)
        self.assertIsNone(triage.automated_address("info@shop.ro"))  # role addresses stay allowed
        self.assertFalse([row for row in self.activity_rows() if "notifications.chat" in row[0]])


class MergeEmailTests(Base):
    def test_staged_automated_address_is_not_an_update(self):
        self.live("startco", te.vcf("startco", "Startco", "EMAIL:hello@startco.example"))
        (self.tmp / "in").mkdir()
        path = self.tmp / "in/m.vcf"
        path.write_text(te.vcf("hello@startco.example", "Startco", "EMAIL:hello@startco.example",
                               f"EMAIL:{RELAY}", "X-GOOSE-RELEVANT:1"), encoding="utf-8")
        result = merge.stage(self.store, "mail", [str(path)])
        self.assertEqual(result["staged"], 0)

    def test_union_does_not_carry_automated_addresses(self):
        self.live("one", te.vcf("one", "Ana Popescu", "TEL:+40722123456", "EMAIL:ana@example.com",
                                "ORG:Atelier", "TITLE:Boss", "NOTE:hello", "URL:http://a.example"))
        self.live("two", te.vcf("two", "Ana Popescu", "TEL:+40722123456", "EMAIL:ana.p@example.com", f"EMAIL:{RELAY}",
                                "EMAIL:noreply@x.example"))
        members = [e for e in merge.load_live(self.store) if e.id in ("one", "two")]
        card = merge.merge_members(members, "merge")[0]
        emails = sorted(str(prop.value) for prop in card.contents["email"])
        self.assertEqual(emails, ["ana.p@example.com", "ana@example.com"])

    def test_survivors_own_automated_address_is_left_alone(self):
        self.live("one", te.vcf("one", "Ana Popescu", "TEL:+40722123456", f"EMAIL:{RELAY}", "EMAIL:a@example.com"))
        self.live("two", te.vcf("two", "Ana", "TEL:+40722123456"))
        members = [e for e in merge.load_live(self.store)]
        base = sorted(members, key=lambda m: (-m.score, m.id))[0]
        self.assertEqual(base.id, "one")
        card = merge.merge_members(members, "merge")[0]
        self.assertIn(RELAY, [str(prop.value) for prop in card.contents["email"]])

    def test_entry_ignores_automated_keys(self):
        entry = merge.load_live  # keep the import used
        self.live("x", te.vcf("x", "X", f"EMAIL:{RELAY}", "EMAIL:real@example.com"))
        self.assertEqual(merge.load_live(self.store)[0].emails, {"real@example.com"})


class EvidenceTests(Base):
    def test_names_evidence_ignores_forgotten_and_automated_keys(self):
        self.forget_values(emails=["erin@example.org"])
        keys = {"phones": ["+40722123456"], "emails": ["erin@example.org", "ana@example.com"], "telegram": []}
        self.assertEqual(list(names.lookup_keys(keys)), [("phone", "+40722123456"), ("email", "ana@example.com")])
        model = {"phones": [], "emails": [{"value": RELAY}, {"value": "ana.popescu@example.com"}]}
        self.assertEqual(names.keys_of(model, vobject.readOne(te.vcf("u", "U")))["emails"], ["ana.popescu@example.com"])

    def test_dupes_strong_keys_skip_forgotten(self):
        self.forget_values(phones=["+40722123456"])
        self.live("a", te.vcf("a", "A", "TEL:+40722123456", "EMAIL:a@example.com", f"EMAIL:{RELAY}"))
        entry = merge.load_live(self.store)[0]
        self.assertEqual(dupes.strong_keys(entry), {"ea@example.com"})


class ForgetOpTests(Base):
    def setUp(self):
        super().setUp()
        self.live("ana", te.vcf("ana", "Ana Popescu", "TEL:0722 123 456", "EMAIL:ana@example.com",
                                "X-GOOSE-ORIGIN:gaggle:1"))
        self.live("bob", te.vcf("bob", "Bob Maes", "TEL:+32470123456"))
        (self.store.archive_dir / "cid.vcf").write_text(
            te.vcf("cid", "Cid Archived", "EMAIL:cid@example.com", "X-GOOSE-ARCHIVED:2026-10-01;reason=spam"), encoding="utf-8")
        with closing(triage.open_db()) as db:
            db.execute("INSERT INTO suggestions (uid, rev, kind, confidence, source, created_at) VALUES"
                       " ('ana', 'r', 'person', 0.5, 'test', 't'), ('bob', 'r', 'person', 0.5, 'test', 't')")
            db.executescript(names.NAMES_SCHEMA + dupes.DUPES_SCHEMA)
            db.execute("INSERT INTO names (uid, rev, status, prompt_version, created_at) VALUES ('ana', 'r', 'none', 1, 't')")
            for key, uids in (("k1", ["ana", "bob"]), ("k2", ["bob", "zed"])):
                db.execute("INSERT INTO dupes (key, kind, uids, revs, verdict, prompt_version, created_at)"
                           " VALUES (?, 'group', ?, '{}', '{}', 1, 't')", (key, json.dumps(uids)))
            db.commit()
        with closing(facts.open_facts()) as db:
            db.execute("INSERT INTO facts (source, network, origin, scope, kind, text, norm, confidence, msg_ref, contact_uid, created_at)"
                       " VALUES ('t', 'n', 'o', 's', 'other', 'x', 'x', 0.9, 'm', 'ana', 't')")
            db.execute("INSERT INTO facts (source, network, origin, scope, kind, text, norm, confidence, msg_ref, contact_uid, created_at)"
                       " VALUES ('t', 'n', 'o', 's', 'other', 'y', 'y', 0.9, 'm', 'bob', 't')")
            db.commit()

    def count(self, opener, sql):
        with closing(opener()) as db:
            return db.execute(sql).fetchone()[0]

    def test_forget_deletes_cleans_and_remembers(self):
        result = backend.handle({"op": "forget", "uids": ["ana", "cid"]})
        self.assertTrue(result["ok"], result)
        self.assertEqual(result["forgotten"], ["ana", "cid"])
        self.assertGreaterEqual(result["keys_added"], 5)
        self.assertEqual(result["rows_removed"], 1 + 1 + 1 + 1)  # suggestion, name, dupes k1, fact
        self.assertFalse((self.vdir / "ana.vcf").exists())
        self.assertFalse((self.store.archive_dir / "cid.vcf").exists())
        self.assertTrue((self.vdir / "bob.vcf").exists())
        self.assertEqual(self.count(triage.open_db, "SELECT COUNT(*) FROM suggestions"), 1)
        self.assertEqual(self.count(triage.open_db, "SELECT COUNT(*) FROM dupes"), 1)
        self.assertEqual(self.count(facts.open_facts, "SELECT COUNT(*) FROM facts WHERE contact_uid = 'bob'"), 1)
        self.assertEqual(self.count(facts.open_facts, "SELECT COUNT(*) FROM facts WHERE contact_uid = 'ana'"), 0)
        self.assertTrue(forget.is_forgotten({"phones": ["+40722123456"]}))
        self.assertTrue(forget.is_forgotten({"emails": ["CID@example.com"]}))
        self.assertTrue(forget.is_forgotten({"origin": "gaggle:1"}))
        self.assertFalse(forget.is_forgotten({"phones": ["+32470123456"]}))
        text = self.forgotten_text()
        for raw in ("0722", "+40", "ana@", "cid@", "gaggle", "example"):
            self.assertNotIn(raw, text)
        self.assertTrue(list((backend.state_dir() / "snapshots").glob("*.tar.gz")))

    def test_snapshot_holds_the_old_cards(self):
        backend.handle({"op": "forget", "uids": ["ana"]})
        import tarfile
        snap = next((backend.state_dir() / "snapshots").glob("*.tar.gz"))
        with tarfile.open(snap) as archive:
            self.assertIn("contacts/ana.vcf", archive.getnames())

    def test_errors(self):
        self.assertEqual(backend.handle({"op": "forget", "uids": []})["error"]["code"], "invalid_request")
        self.assertEqual(backend.handle({"op": "forget"})["error"]["code"], "invalid_request")
        reply = backend.handle({"op": "forget", "uids": ["ana", "nope"]})
        self.assertEqual(reply["error"]["code"], "not_found")
        self.assertTrue((self.vdir / "ana.vcf").exists())  # nothing half-done
        self.assertFalse(forget.path().exists())

    def test_nothing_comes_back_from_staging(self):
        backend.handle({"op": "forget", "uids": ["ana"]})
        path = self.tmp / "g.vcf"
        path.write_text(te.vcf("w", "Ana Again", "TEL:+40722123456"), encoding="utf-8")
        self.assertEqual(merge.stage(self.store, "google", [str(path)])["forgotten"], 1)


if __name__ == "__main__":
    unittest.main()
