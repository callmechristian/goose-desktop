#!/usr/bin/env python3
"""The review/apply contract the Clean up view (CleanupPane.qml, ContactsStore.qml) reads.

Run with the app interpreter:
    ~/.local/share/goose-contacts/venv/bin/python ~/.local/lib/goose-contacts/test_cleanup_contract.py

Every test runs against temp XDG_DATA_HOME and XDG_STATE_HOME directories; the
real vdir is never touched. All people and numbers are fictional.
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

import activity  # noqa: E402
import backend  # noqa: E402
import dupes  # noqa: E402
import facts  # noqa: E402
import llm  # noqa: E402
import merge  # noqa: E402
import names  # noqa: E402
import profile_schema  # noqa: E402
import triage  # noqa: E402

MEMBER_KEYS = {"id", "kind", "uid", "origin", "batch", "source", "sources", "fn", "phones", "emails",
               "nicknames", "org", "title", "birthday", "addresses", "note", "has_photo"}
GROUP_KEYS = {"id", "kind", "survivor", "members", "merged", "shared", "changes"}
# What the "Probably the same person", "Maybe the same person" and "Probably unwanted" sections read (CONTACTS-HUB.md 9.8):
# the classic keys, a confidence and a reason, and for a similar group its evidence chips and the nicknames the merge keeps.
SIMILAR_GROUP_KEYS = GROUP_KEYS | {"confidence", "reason", "evidence", "keeps"}
UNWANTED_GROUP_KEYS = GROUP_KEYS | {"confidence", "reason", "heuristic"}
EXTRA_MEMBER_KEYS = MEMBER_KEYS | {"tier", "kind_of", "photo", "last_contact"}
DUPES_SCAN_KEYS = {"people", "groups", "cards", "current", "asked", "yes", "unsure", "no", "unwanted", "invalid",
                   "bad_keep_name", "missing", "left", "sources", "capped", "llm"}
CARD_KEYS = {"id", "fn", "title", "initials", "kind", "tier", "photo_hash", "last_contact", "birthday_in_days",
             "nameday_in_days", "countries", "languages", "facts", "next_time", "ledger", "known"}
ACTIVITY_KEYS = {"channel", "first_at", "last_at", "count_total", "count_90d", "sent", "received"}
RECENT_KEYS = {"at", "channel", "direction", "duration"}
# What the list rows (ContactListPane.qml, ContactsStore.qml) read: the original keys plus CONTACTS-HUB.md 9.3's.
SUMMARY_KEYS = {"uid", "fn", "nickname", "org", "email", "birthday", "photo"}
SUMMARY_NEW_KEYS = {"tier", "kind", "last_contact", "archived", "city"}  # city: the Rings list's "CLOSE FRIENDS · Antwerp"
# What the list's sort, letter rail and filter menu read (ContactListPane.qml, ListLogic.js).
SUMMARY_FILTER_KEYS = {"given", "family", "sources", "has_photo", "has_note", "phone_count", "email_count"}
# What the triage view (TriagePane.qml, ContactsStore.qml) reads: ops tiers, triage, triage-apply, archive-list.
TRIAGE_ITEM_KEYS = {"uid", "contact", "suggestion", "activity", "kinship"}
TRIAGE_CONTACT_KEYS = SUMMARY_KEYS | SUMMARY_NEW_KEYS | SUMMARY_FILTER_KEYS | {"phones", "emails", "title", "sources", "note"}
SUGGESTION_KEYS = {"kind", "tier", "confidence", "name_fix", "note_add", "reason", "source", "archive", "at"}
APPLY_KEYS = {"snapshot", "written", "archived", "accepted", "skipped", "ignored", "failed"}
# What the Sweep view (SweepPane.qml, ContactsStore.qml) reads: op tiers' sweep_recent_days and bulk-apply.
BULK_KEYS = APPLY_KEYS | {"restored", "previous"}
# What the Names view (NamesPane.qml, ContactsStore.qml) reads: ops names and names-apply (CONTACTS-HUB.md 9.7).
NAMES_ITEM_KEYS = {"uid", "contact", "current", "proposal", "evidence", "reasons", "keeps", "kinship", "at"}
NAMES_PROPOSAL_KEYS = {"given", "middle", "family", "prefix", "suffix", "fn", "note_add", "confidence"}
NAMES_APPLY_KEYS = {"snapshot", "written", "accepted", "skipped", "ignored", "failed", "previous"}
NAMES_PREVIOUS_KEYS = {"uid", "fn", "given", "middle", "family", "prefix", "suffix", "note", "nicknames"}
# What the merge sheet and the detail view read (CONTACTS-HUB.md 9.9): ops merge-manual, merge-journal, merge-undo, and the
# name_parts the editor starts from (get).
MERGE_MANUAL_KEYS = {"merge_id", "survivor", "absorbed", "kept", "snapshot", "contact"}
MERGE_JOURNAL_KEYS = {"entries", "count"}
MERGE_ENTRY_KEYS = {"id", "at", "source", "survivor", "fn", "absorbed"}
MERGE_UNDO_KEYS = {"undone", "survivor", "restored", "survivor_restored", "conflict_file", "snapshot"}
NAME_PARTS_KEYS = {"prefix", "given", "middle", "family", "suffix", "full", "derived"}
MONTHLY_KEYS = {"channel", "month", "count"}
# What the profile view, the editor and Clean up's Profile details read (CONTACTS-HUB.md 10, ProfileRow.qml, FieldEditor.qml,
# CleanupPane.qml): the registry fields of a full contact (generated from profile_schema.json), its `profile` block, the ops
# profile-schema, profile-suggestions and profile-apply.
PROFILE_FIELD_KEYS = {"pronouns", "country", "languages", "met", "since", "relations", "education", "interests", "socials"}
PROFILE_BLOCK_KEYS = {"known", "derived", "countries", "languages", "travel", "nationality", "relations", "introduced_by", "suggestions"}
KNOWN_KEYS = {"n", "m", "keys", "missing", "sections"}
RELATION_KEYS = {"kind", "kind_label", "value", "state", "uid", "name", "tier", "contact_kind", "self_reference"}
SCHEMA_KEYS = {"ok", "version", "sections", "vocab", "fields", "known_total", "reference", "custom_templates"}
SUGGESTION_ITEM_KEYS = {"id", "uid", "field", "value", "source", "confidence", "confident", "origin", "field_label", "label", "flag",
                        "source_label"}
PROFILE_APPLY_KEYS = {"snapshot", "accepted", "dismissed", "written", "applied", "skipped", "failed"}
# What the quick capture box reads (QuickCapture.qml, CaptureChips.qml; CONTACTS-HUB.md 11.3): ops capture, capture-edit,
# capture-undo and dictation.
CAPTURE_KEYS = {"capture_id", "uid", "text", "suggestions", "ids", "known", "dropped", "took_ms", "usage"}
CAPTURE_KNOWN_KEYS = {"before", "after", "total", "new_keys", "keys_before", "keys_after"}
CAPTURE_DROPPED_KEYS = {"invalid", "known", "low_confidence"}
CAPTURE_CHIP_KEYS = {"id", "uid", "capture_id", "field", "field_label", "section", "section_label", "op", "status", "confidence",
                     "confident", "value", "kind", "span", "span16", "label", "sub", "emoji", "icon", "previous", "gain", "gain_keys",
                     "resolved", "link", "candidates"}
CAPTURE_RESOLVED_KEYS = {"city", "country", "country_name", "flag"}
CAPTURE_UNDO_KEYS = {"capture_id", "uid", "snapshot", "reverted", "skipped"}
DICTATION_KEYS = {"phase", "request_id", "level"}
FACT_KEYS = {"id", "kind", "text", "confidence", "source", "network", "date", "quote", "msg_ref"}


def card(uid, fn, tels=(), emails=(), org=""):
    lines = ["BEGIN:VCARD", "VERSION:3.0", f"UID:{uid}", f"FN:{fn}"]
    lines += [f"TEL;TYPE=CELL:{tel}" for tel in tels]
    lines += [f"EMAIL;TYPE=HOME:{email}" for email in emails]
    if org:
        lines.append(f"ORG:{org}")
    lines.append("END:VCARD")
    return "\n".join(lines) + "\n"


class CleanupContract(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="goose-contacts-cleanup-test-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.saved = {name: os.environ.get(name) for name in ("XDG_DATA_HOME", "XDG_STATE_HOME")}
        os.environ["XDG_DATA_HOME"] = str(self.tmp / "data")
        os.environ["XDG_STATE_HOME"] = str(self.tmp / "state")
        self.addCleanup(self.restore_env)
        self.store = backend.Store()
        self.incoming = self.tmp / "incoming"
        self.incoming.mkdir()

    def restore_env(self):
        for name, value in self.saved.items():
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value

    def live(self, uid, text):
        (self.store.vdir / f"{uid}.vcf").write_text(text, encoding="utf-8")

    def stage(self, *cards, source="google", folder="a"):
        directory = self.incoming / folder
        directory.mkdir(exist_ok=True)
        for text in cards:
            uid = text.split("UID:")[1].split("\n")[0]
            (directory / f"{uid}.vcf").write_text(text, encoding="utf-8")
        return backend.handle({"op": "stage", "source": source, "paths": [str(directory)]})

    def review(self):
        reply = backend.handle({"op": "review"})
        self.assertTrue(reply["ok"], reply)
        return reply

    def enrichment(self):
        """Live Ana and Bob, a mail card with new details for each, and a phone-log number with no name."""
        self.live("live-ana", card("live-ana", "Ana Marin", ["+40722000111"], ["ana@example.com"]))
        self.live("live-bob", card("live-bob", "Robert Maes", ["+32470123456"]))
        mail = ["BEGIN:VCARD", "VERSION:3.0", "UID:ana@example.com", "FN:Ana M.", "EMAIL:ana@example.com",
                "TEL:+40722000111", "TEL:+40722999000", "ORG:Brasov Print", "X-GOOSE-RELEVANT:1", "END:VCARD"]
        gaggle = ["BEGIN:VCARD", "VERSION:3.0", "UID:7", "FN:Bob (work)", "TEL:+32470123456",
                  "IMPP;X-SERVICE-TYPE=telegram:https://t.me/bob_maes", "X-GOOSE-RELEVANT:1", "END:VCARD"]
        number = ["BEGIN:VCARD", "VERSION:3.0", "UID:+40771100200", "TEL:+40771100200",
                  "X-GOOSE-RELEVANT:1", "END:VCARD"]
        for source, lines in (("mail", mail), ("gaggle", gaggle), ("phonelog", number)):
            folder = self.incoming / source
            folder.mkdir()
            (folder / "card.vcf").write_text("\n".join(lines) + "\n", encoding="utf-8")
            self.assertTrue(backend.handle({"op": "stage", "source": source, "paths": [str(folder)]})["ok"])
        activity.replace_channels(("whatsapp", "telegram", "mail", "call", "sms"), [
            {"origin": "gaggle:7", "channel": "whatsapp", "uid": "", "first_at": 1760000000, "last_at": 1790000000,
             "count_total": 30, "count_90d": 8, "sent": 12, "received": 18},
            {"origin": "phonelog:+40771100200", "channel": "call", "uid": "", "first_at": 1780000000,
             "last_at": 1791000000, "count_total": 12, "count_90d": 3, "sent": 5, "received": 7},
            {"origin": "phonelog:+40771100200", "channel": "sms", "uid": "", "first_at": 1780000000,
             "last_at": 1790500000, "count_total": 4, "count_90d": 1, "sent": 1, "received": 3}],
            events=[{"origin": "phonelog:+40771100200", "channel": "call", "at": 1791000000, "direction": "missed",
                     "duration": 0},
                    {"origin": "phonelog:+40771100200", "channel": "sms", "at": 1790500000, "direction": "in",
                     "duration": 0}])

    def test_every_kind_has_the_shape_the_view_reads(self):
        self.live("live-ana", card("live-ana", "Ana Marin", ["+40722000111"], ["ana@example.com"]))
        self.live("live-mihai", card("live-mihai", "Mihai Ionescu", ["+40733111222"], org="Print"))
        self.live("live-office", card("live-office", "Office Landline", ["+40212345678"]))
        self.live("live-elena", card("live-elena", "Elena Dumitru", ["+40744555666"]))
        self.live("live-tudor", card("live-tudor", "Tudor Barbu", ["+40771200300"]))
        first = self.stage(
            card("g-ana", "Ana Marin", ["+40722000111"], ["ana@example.com"]),
            card("g-mihai", "Mihai Ion Ionescu", ["+40733111222"], ["mihai.i@example.com"]),
            card("g-radu", "Radu Pop", ["+40212345678"]),
            card("g-elena", "Elena Dumitru", ["+40799888777"]),
            card("g-new", "Lena Vasile", ["+40770100200"]))
        self.assertTrue(first["ok"], first)
        reply = self.review()
        for key in ("groups", "counts", "batches", "suppressed", "unmergeable", "live", "staged"):
            self.assertIn(key, reply)
        self.assertEqual({kind: reply["counts"][kind] for kind in ("exact", "likely", "check", "maybe", "new")},
                         {"exact": 1, "likely": 1, "check": 1, "maybe": 1, "new": 1})
        for group in reply["groups"]:
            self.assertEqual(set(group), GROUP_KEYS)
            self.assertRegex(group["id"], r"^[0-9a-f]{12}$")
            for member in group["members"]:
                self.assertEqual(set(member), MEMBER_KEYS)
                self.assertIn(member["kind"], ("live", "staged"))
            self.assertIn("fn", group["merged"])
            self.assertIsInstance(group["merged"]["phones"], list)
            self.assertEqual(set(group["shared"]), {"phones", "emails"})
        by_kind = {group["kind"]: group for group in reply["groups"]}
        self.assertEqual(by_kind["exact"]["shared"]["phones"], ["+40722000111"])
        self.assertEqual(by_kind["check"]["shared"]["phones"], ["+40212345678"])
        self.assertEqual(by_kind["maybe"]["shared"], {"phones": [], "emails": []})
        self.assertEqual(len(by_kind["new"]["members"]), 1)
        self.assertIsNone(by_kind["new"]["survivor"])
        self.assertTrue(all(member["source"] == "google" for member in by_kind["new"]["members"]))

    def test_enrich_and_unsaved_groups_have_the_shape_the_view_reads(self):
        self.enrichment()
        reply = self.review()
        self.assertEqual({kind: reply["counts"][kind] for kind in ("enrich", "unsaved")}, {"enrich": 2, "unsaved": 1})
        by_name = {group["merged"]["fn"]: group for group in reply["groups"]}
        for group in reply["groups"]:
            self.assertEqual(set(group) - {"activity", "recent"}, GROUP_KEYS)
            self.assertEqual("recent" in group, group["kind"] == "unsaved")  # CONTACTS-HUB.md 9.4
            for member in group["members"]:
                self.assertEqual(set(member), MEMBER_KEYS)
            for row in group.get("activity", []):
                self.assertEqual(set(row), ACTIVITY_KEYS)
        ana = by_name["Ana Marin"]
        self.assertEqual((ana["kind"], ana["survivor"]), ("enrich", "live-ana"))
        self.assertEqual([member["kind"] for member in ana["members"]], ["live", "staged"])
        self.assertEqual(ana["members"][0]["fn"], "Ana Marin")  # the card shows the live name
        self.assertEqual((ana["members"][1]["source"], ana["members"][1]["sources"]), ("mail", ["mail"]))
        self.assertEqual(ana["changes"], {"phones": ["+40722999000"], "org": "Brasov Print", "name": "Ana M."})
        bob = by_name["Robert Maes"]
        self.assertEqual(bob["changes"], {"telegram": ["bob_maes"], "name": "Bob (work)"})
        self.assertEqual(bob["members"][1]["source"], "gaggle")
        self.assertEqual([row["channel"] for row in bob["activity"]], ["whatsapp"])  # tells the network
        unsaved = next(group for group in reply["groups"] if group["kind"] == "unsaved")
        self.assertIsNone(unsaved["survivor"])
        self.assertEqual(unsaved["changes"], {})
        self.assertEqual(len(unsaved["members"]), 1)
        self.assertEqual(unsaved["members"][0]["phones"], ["+40771100200"])
        self.assertEqual(unsaved["members"][0]["emails"], [])
        self.assertEqual(sorted(row["channel"] for row in unsaved["activity"]), ["call", "sms"])
        self.assertEqual(sum(row["count_total"] for row in unsaved["activity"]), 16)
        self.assertEqual([event["direction"] for event in unsaved["recent"]], ["missed", "in"])  # newest first
        self.assertTrue(all(set(event) == RECENT_KEYS for event in unsaved["recent"]))

    def test_list_and_search_rows_keep_their_keys_and_gain_the_triage_ones(self):
        self.live("live-ana", card("live-ana", "Ana Marin", ["+40722000111"], ["ana@example.com"]))
        for rows in (backend.handle({"op": "list"})["contacts"], backend.handle({"op": "search", "query": "ana"})["results"]):
            self.assertEqual(len(rows), 1)
            self.assertEqual(set(rows[0]), SUMMARY_KEYS | SUMMARY_NEW_KEYS | SUMMARY_FILTER_KEYS)
            self.assertEqual((rows[0]["tier"], rows[0]["kind"], rows[0]["last_contact"], rows[0]["archived"]),
                             ("", "person", None, False))

    def test_list_rows_carry_what_the_filters_need(self):
        photo = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        self.live("full", "\n".join(["BEGIN:VCARD", "VERSION:3.0", "UID:full", "FN:Ștefan Țurcanu", "N:Țurcanu;Ștefan;;;",
                                     "TEL:+40722000111", "TEL:+40722000222", "EMAIL:s@example.com", "NOTE:met at the fair",
                                     "X-GOOSE-SOURCE:google", "X-GOOSE-SOURCE:gaggle", f"PHOTO;ENCODING=b;TYPE=PNG:{photo}",
                                     "END:VCARD"]) + "\n")
        self.live("bare", "\n".join(["BEGIN:VCARD", "VERSION:3.0", "UID:bare", "FN:Bare", "NOTE:  ", "END:VCARD"]) + "\n")
        for rows in (backend.handle({"op": "list"})["contacts"], backend.handle({"op": "search", "query": ""})["results"]):
            by_uid = {row["uid"]: row for row in rows}
            full, bare = by_uid["full"], by_uid["bare"]
            self.assertEqual((full["given"], full["family"]), ("Ștefan", "Țurcanu"))
            self.assertEqual(full["sources"], ["google", "gaggle"])
            self.assertEqual((full["has_photo"], full["has_note"], full["phone_count"], full["email_count"]), (True, True, 2, 1))
            self.assertEqual((bare["given"], bare["family"], bare["sources"]), ("Bare", "", []))   # no N: the words of FN, titles left out
            self.assertEqual((bare["has_photo"], bare["has_note"], bare["phone_count"], bare["email_count"]), (False, False, 0, 0))

    def test_counts_omit_enrich_and_unsaved_when_empty(self):
        self.live("live-ana", card("live-ana", "Ana Marin", ["+40722000111"]))
        counts = self.review()["counts"]
        self.assertNotIn("enrich", counts)
        self.assertNotIn("unsaved", counts)

    def test_apply_plans_the_view_sends_for_enrich_and_unsaved(self):
        self.enrichment()
        groups = {group["kind"] + ":" + group["merged"]["fn"]: group["id"] for group in self.review()["groups"]}
        ana, bob = groups["enrich:Ana Marin"], groups["enrich:Robert Maes"]
        number = next(value for key, value in groups.items() if key.startswith("unsaved:"))
        # "Add details" sends a plain id when there is no name suggestion, {id, names} when there is one.
        reply = backend.handle({"op": "apply", "enrich": [{"id": ana, "names": False}, bob],
                                "unsaved": [{"id": number, "fn": "Ion Plumber"}]})
        self.assertEqual(reply["applied"], {"merge": 0, "import": 0, "update": 0, "enrich": 2, "unsaved": 1})
        self.assertEqual((reply["skipped"], reply["failed"]), ([], []))
        self.assertNotIn("Ana M.", (self.store.vdir / "live-ana.vcf").read_text(encoding="utf-8"))
        self.assertIn("Brasov Print", (self.store.vdir / "live-ana.vcf").read_text(encoding="utf-8"))
        self.assertIn("Bob (work)", (self.store.vdir / "live-bob.vcf").read_text(encoding="utf-8"))
        self.assertEqual(self.review()["groups"], [])

    def test_dismissing_enrich_and_unsaved_is_a_reject(self):
        self.enrichment()
        ids = [group["id"] for group in self.review()["groups"]]
        reply = backend.handle({"op": "apply", "reject": ids})
        self.assertEqual(sorted(reply["rejected"]), sorted(ids))
        self.assertEqual(self.review()["groups"], [])

    def test_facts_shape_and_apply_reply(self):
        self.live("live-ana", card("live-ana", "Ana Marin", ["+40722000111"]))
        connection = facts.open_facts()
        rows = [("gaggle", "WhatsApp", "gaggle:1", "Ana", '{"phones": ["+40722000111"]}', "live-ana", "family",
                 "Has a daughter, Ana (born 2019)", "has a daughter ana born 2019", 0.9, "m1", "2026-10-20",
                 "my daughter Ana turns 7"),
                ("mail", "Mail", "mail:zed@example.org", "Zed", "{}", None, "work", "Works at Print Co",
                 "works at print co", 0.8, "m2", "2026-10-19", "I started at Print Co")]
        for number, row in enumerate(rows):
            connection.execute(
                "INSERT INTO facts (source, network, origin, label, keys, contact_uid, scope, kind, text, norm,"
                " value, confidence, msg_ref, msg_date, quote, status, created_at) VALUES"
                " (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '{}', ?, ?, ?, ?, 'pending', '2026-10-21T00:00:00Z')",
                (*row[:6], f"scope{number}", *row[6:9], *row[9:]))
        connection.commit()
        connection.close()
        reply = backend.handle({"op": "facts"})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual((reply["count"], reply["unattached_count"]), (1, 1))
        group = reply["groups"][0]
        self.assertEqual((group["uid"], group["name"]), ("live-ana", "Ana Marin"))
        self.assertEqual(set(group["facts"][0]), FACT_KEYS)
        self.assertEqual((group["facts"][0]["network"], group["facts"][0]["date"]), ("WhatsApp", "2026-10-20"))
        self.assertEqual(set(reply["unattached"][0]), {"origin", "name", "network", "count"})
        applied = backend.handle({"op": "facts-apply", "accept": [group["facts"][0]["id"]], "reject": []})
        for key in ("accepted", "rejected", "written", "applied", "skipped", "failed", "snapshot"):
            self.assertIn(key, applied)
        self.assertEqual(applied["accepted"], [group["facts"][0]["id"]])
        self.assertEqual(backend.handle({"op": "facts"})["count"], 0)
        # The accepted fact is now a line of the NOTE's Facts: block, which the detail pane lists.
        note = backend.handle({"op": "get", "uid": "live-ana"})["contact"]["note"]
        self.assertIn("Facts:\n- Has a daughter, Ana (born 2019) [WhatsApp 2026-10-20]", note)

    def test_activity_op_shape(self):
        self.enrichment()
        reply = backend.handle({"op": "activity", "uid": "live-ana"})
        self.assertEqual(reply, {"ok": True, "uid": "live-ana", "activity": []})
        merge.apply(self.store, {"unsaved": [{"id": next(g["id"] for g in self.review()["groups"]
                                                         if g["kind"] == "unsaved"), "fn": "Ion Plumber"}]})
        uid = next(path.stem for path in self.store.vdir.glob("*.vcf") if "+40771100200" in path.read_text(encoding="utf-8"))
        rows = backend.handle({"op": "activity", "uid": uid})["activity"]
        self.assertEqual([row["channel"] for row in rows], ["call", "sms"])  # newest first
        self.assertEqual(set(rows[0]), ACTIVITY_KEYS)

    def test_card_op_shape(self):
        """CONTACTS-HUB.md 13.1: the card op other apps embed (the same card as GET /v1/contacts/{id}/card)."""
        self.enrichment()
        reply = backend.handle({"op": "card", "uid": "live-ana"})
        self.assertTrue(reply["ok"])
        self.assertEqual(set(reply), {"ok", "card"})
        self.assertEqual(set(reply["card"]), CARD_KEYS)
        self.assertEqual(reply["card"]["id"], "live-ana")
        self.assertEqual(set(reply["card"]["next_time"]), {"ask", "avoid"})
        self.assertEqual(set(reply["card"]["ledger"]), {"they_owe", "i_owe"})
        self.assertEqual(backend.handle({"op": "card", "uid": "nobody"})["error"]["code"], "not_found")

    def triage_fixture(self):
        self.live("live-sofie", card("live-sofie", "sofie PEETERS", ["+32470001234"], ["sofie@example.com"]))
        self.live("live-spam", card("live-spam", "Prize Team", [], ["win@example.net"]))
        revision = lambda uid: backend.first_text(self.store.read_card(self.store.path(uid)), "rev")
        with triage.open_db() as db:
            triage.save_suggestion(db, "live-sofie", revision("live-sofie"), {
                "kind": "person", "tier": "close", "confidence": 0.9, "reason": "Weekly WhatsApp",
                "name_fix": {"fn": "Sofie Peeters", "given": "Sofie", "family": "Peeters"}, "note_add": "Sofie's mom"})
            triage.save_suggestion(db, "live-spam", revision("live-spam"), {
                "kind": "spam", "tier": None, "confidence": 0.96, "reason": "Prize mail", "source": "heuristic"})

    def test_tiers_op_shape(self):
        reply = backend.handle({"op": "tiers"})
        self.assertEqual(set(reply), {"ok", "tiers", "unsaved_window_days", "sweep_recent_days", "sweep_default_rule"})
        self.assertEqual((reply["unsaved_window_days"], reply["sweep_recent_days"], reply["sweep_default_rule"]),
                         (3, 365, "ever"))
        self.assertTrue(all(set(tier) == {"slug", "name", "description"} for tier in reply["tiers"]))
        self.assertEqual([tier["slug"] for tier in reply["tiers"]][:2], ["family", "inner"])

    def names_fixture(self):
        self.live("live-mama", card("live-mama", "Mama", ["+40722123456"]))
        self.live("live-ok", card("live-ok", "Ana Popescu"))
        revision = backend.first_text(self.store.read_card(self.store.path("live-mama")), "rev")
        with names.open_db() as db:
            names.save(db, {"uid": "live-mama", "model": {"rev": revision}, "reasons": ["single-word", "context"],
                            "evidence": [{"source": "WhatsApp", "name": "Ana Popescu"}]},
                       {"given": "Ana", "family": "Popescu", "fn": "Ana Popescu", "note_add": None, "confidence": 0.9,
                        "evidence": [{"source": "WhatsApp", "name": "Ana Popescu"}]})

    def test_names_op_shape(self):
        self.names_fixture()
        reply = backend.handle({"op": "names"})
        self.assertEqual(set(reply), {"ok", "items", "count", "stale", "confident", "to_check"})
        self.assertEqual((reply["count"], reply["confident"], reply["to_check"]), (1, 0, 1))   # a replacement: not for bulk
        item = reply["items"][0]
        self.assertEqual(set(item), NAMES_ITEM_KEYS)
        self.assertEqual(set(item["contact"]), SUMMARY_KEYS | SUMMARY_NEW_KEYS | SUMMARY_FILTER_KEYS)
        self.assertEqual(set(item["proposal"]), NAMES_PROPOSAL_KEYS)
        self.assertEqual(item["current"], {"fn": "Mama", "given": "", "middle": "", "family": "", "prefix": "", "suffix": ""})
        self.assertEqual(item["evidence"], [{"source": "WhatsApp", "name": "Ana Popescu"}])
        self.assertEqual(item["reasons"], ["single-word", "context"])
        self.assertEqual((item["keeps"], item["kinship"]), ("Mama", "Mama"))   # replaced, and a kinship word

    def test_names_apply_reply_shape_and_the_undo_the_view_sends(self):
        self.names_fixture()
        reply = backend.handle({"op": "names-apply", "items": [
            {"uid": "live-mama", "given": "Ana", "family": "Popescu", "fn": "Ana Popescu", "note_add": "Mama"}]})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(set(reply) - {"ok"}, NAMES_APPLY_KEYS)
        self.assertEqual((reply["written"], reply["accepted"], reply["failed"]), (["live-mama"], ["live-mama"], []))
        self.assertEqual([set(entry) for entry in reply["previous"]], [NAMES_PREVIOUS_KEYS])
        self.assertEqual(backend.handle({"op": "get", "uid": "live-mama"})["contact"]["fn"], "Ana Popescu")
        undo = backend.handle({"op": "names-apply", "items": [
            {"uid": entry["uid"], "restore": {key: entry[key] for key in ("fn", "given", "family", "note")}}
            for entry in reply["previous"]]})
        self.assertTrue(undo["ok"], undo)
        after = backend.handle({"op": "get", "uid": "live-mama"})["contact"]
        self.assertEqual((after["fn"], after["note"]), ("Mama", ""))
        self.assertEqual(backend.handle({"op": "names"})["count"], 1)   # the proposal is back in the list
        # names-scan answers with its counts even when there is nothing to ask
        scan = backend.handle({"op": "names-scan", "limit": 0})
        self.assertTrue({"candidates", "asked", "proposed", "pending", "capped", "llm"} <= set(scan), scan)

    def test_triage_op_shape(self):
        self.triage_fixture()
        reply = backend.handle({"op": "triage"})
        self.assertEqual({"items", "count", "stale", "unclassified", "tiers"} <= set(reply), True)
        by_uid = {item["uid"]: item for item in reply["items"]}
        for item in reply["items"]:
            self.assertEqual(set(item), TRIAGE_ITEM_KEYS)
            self.assertEqual(set(item["contact"]), TRIAGE_CONTACT_KEYS)
            self.assertEqual(set(item["suggestion"]), SUGGESTION_KEYS)
        self.assertEqual(by_uid["live-spam"]["suggestion"]["archive"], "spam")
        self.assertIsNone(by_uid["live-sofie"]["suggestion"]["archive"])
        self.assertEqual(by_uid["live-sofie"]["suggestion"]["name_fix"]["fn"], "Sofie Peeters")
        self.assertEqual(reply["items"][0]["uid"], "live-spam")  # clearest first

    def test_triage_apply_reply_shape_and_what_undo_calls(self):
        self.triage_fixture()
        reply = backend.handle({"op": "triage-apply", "items": [
            {"uid": "live-sofie", "kind": "person", "tier": "close", "name": {"fn": "Sofie Peeters", "given": "Sofie", "family": "Peeters"},
             "note_add": "Sofie's mom"},
            {"uid": "live-spam", "archive": "spam"}]})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(set(reply) - {"ok"}, APPLY_KEYS)
        self.assertEqual((reply["written"], reply["archived"], reply["accepted"]), (["live-sofie"], ["live-spam"], ["live-sofie", "live-spam"]))
        # The view's Undo is made of existing ops: restore, set-kind, set-tier and update (fn, n, note).
        before = backend.handle({"op": "get", "uid": "live-sofie"})["contact"]
        self.assertEqual((before["tier"], before["fn"]), ("close", "Sofie Peeters"))
        restored = backend.handle({"op": "restore", "uid": "live-spam"})
        self.assertEqual((restored["ok"], restored["restored"], restored["contact"]["archive"]), (True, True, None))
        self.assertTrue(backend.handle({"op": "set-tier", "uid": "live-sofie", "tier": None})["ok"])
        self.assertTrue(backend.handle({"op": "update", "uid": "live-sofie", "fields": {
            "fn": "sofie PEETERS", "n": {"family": "", "given": "sofie PEETERS", "additional": "", "prefix": "", "suffix": ""},
            "note": ""}})["ok"])
        after = backend.handle({"op": "get", "uid": "live-sofie"})["contact"]
        self.assertEqual((after["tier"], after["fn"], after["note"]), ("", "sofie PEETERS", ""))

    def test_bulk_apply_reply_shape_and_the_undo_the_sweep_view_sends(self):
        # Sweep: one call for everything it marked (no suggestion needed), and one call to take it all back.
        self.live("live-ana", card("live-ana", "Ana Marin", ["+40722000111"]))
        self.live("live-gone", card("live-gone", "Gerrit Vos", ["+32478550122"]))
        self.live("live-shop", card("live-shop", "Acme Print", [], ["orders@acme.example"]))
        self.live("live-old", card("live-old", "Olga Neagu", ["+40744000111"]))
        self.assertTrue(backend.handle({"op": "set-tier", "uid": "live-old", "tier": "good"})["ok"])
        reply = backend.handle({"op": "bulk-apply", "items": [
            {"uid": "live-ana", "tier": "acquaintances"}, {"uid": "live-gone", "archive": "dont-know"},
            {"uid": "live-shop", "kind": "business"}, {"uid": "live-old", "tier": "recognisable"}]})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(set(reply) - {"ok"}, BULK_KEYS)
        self.assertEqual((sorted(reply["written"]), reply["archived"], reply["failed"], reply["restored"]),
                         (["live-ana", "live-old", "live-shop"], ["live-gone"], [], []))
        self.assertTrue(Path(reply["snapshot"]).is_file())
        self.assertEqual(sorted(reply["previous"], key=lambda entry: entry["uid"]), [
            {"uid": "live-ana", "tier": "", "kind": "person"}, {"uid": "live-gone", "tier": "", "kind": "person"},
            {"uid": "live-old", "tier": "good", "kind": "person"}, {"uid": "live-shop", "tier": "", "kind": "person"}])
        undo = backend.handle({"op": "bulk-apply", "restore": reply["archived"], "items": [
            {"uid": entry["uid"], "tier": entry["tier"] or None, "kind": entry["kind"]} for entry in reply["previous"]]})
        self.assertTrue(undo["ok"], undo)
        self.assertEqual(set(undo) - {"ok"}, BULK_KEYS)
        self.assertEqual((undo["restored"], undo["failed"]), (["live-gone"], []))
        rows = {row["uid"]: row for row in backend.handle({"op": "list"})["contacts"]}
        self.assertEqual({uid: (row["tier"], row["kind"]) for uid, row in rows.items()},
                         {"live-ana": ("", "person"), "live-gone": ("", "person"), "live-old": ("good", "person"),
                          "live-shop": ("", "person")})
        self.assertEqual(backend.handle({"op": "archive-list"})["count"], 0)

    def test_archive_list_rows_carry_reason_and_date(self):
        self.live("live-gone", card("live-gone", "Gerrit Vos", ["+32478550122"]))
        self.assertTrue(backend.handle({"op": "archive", "uid": "live-gone", "reason": "dont-know"})["ok"])
        reply = backend.handle({"op": "archive-list"})
        self.assertEqual(reply["count"], 1)
        row = reply["contacts"][0]
        self.assertEqual(set(row), SUMMARY_KEYS | SUMMARY_NEW_KEYS | SUMMARY_FILTER_KEYS | {"archived_at", "archive_reason"})
        self.assertEqual((row["archived"], row["archive_reason"]), (True, "dont-know"))
        self.assertRegex(row["archived_at"], r"^\d{4}-\d{2}-\d{2}$")
        self.assertEqual(backend.handle({"op": "list"})["contacts"], [])

    def test_activity_op_carries_monthly_counts_for_the_chart(self):
        self.live("live-ana", card("live-ana", "Ana Marin", ["+40722000111"]))
        activity.replace_channels(("whatsapp",), [
            {"origin": "gaggle:1", "channel": "whatsapp", "uid": "live-ana", "first_at": 1, "last_at": 2, "count_total": 9}], [],
            [{"origin": "gaggle:1", "channel": "whatsapp", "month": activity.month_ago(1), "count": 4},
             {"origin": "gaggle:1", "channel": "whatsapp", "month": activity.month_ago(0), "count": 5}])
        reply = backend.handle({"op": "activity", "uid": "live-ana"})
        self.assertEqual(set(reply), {"ok", "uid", "activity", "monthly"})
        self.assertEqual([set(row) for row in reply["monthly"]], [MONTHLY_KEYS, MONTHLY_KEYS])
        self.assertEqual([row["count"] for row in reply["monthly"]], [4, 5])  # oldest month first

    def test_serve_replies_keep_the_request_id(self):
        # The store matches replies to requests by `id`, so no op may put its own `id` in the reply.
        self.live("live-ana", card("live-ana", "Ana Marin", ["+40722000111"]))
        lines = [json.dumps({"id": 7, "op": "activity", "uid": "live-ana"}), json.dumps({"id": 8, "op": "facts"})]
        out = subprocess.run([sys.executable, "-B", str(LIB / "backend.py"), "--serve"], input="\n".join(lines) + "\n",
                             capture_output=True, text=True, env=dict(os.environ), timeout=30).stdout.splitlines()
        replies = [json.loads(line) for line in out]
        self.assertEqual([(reply["id"], reply["ok"]) for reply in replies], [(7, True), (8, True)])
        self.assertEqual(replies[0]["uid"], "live-ana")

    def test_update_group_lists_what_is_new(self):
        self.stage(card("g-tudor", "Tudor Barbu", ["+40771200300"], org="Barbu Tools"))
        group = self.review()["groups"][0]
        applied = backend.handle({"op": "apply", "import": [group["id"]]})
        self.assertEqual(applied["applied"]["import"], 1)
        self.stage(card("g-tudor", "Tudor Barbu", ["+40771200300", "+40771200301"], ["t@example.com"],
                        org="Barbu Tools SRL"), folder="b")
        updates = [item for item in self.review()["groups"] if item["kind"] == "update"]
        self.assertEqual(len(updates), 1)
        changes = updates[0]["changes"]
        self.assertEqual(changes["phones"], ["+40771200301"])
        self.assertEqual(changes["emails"], ["t@example.com"])

    def test_apply_reply_shape_and_batches(self):
        self.live("live-ana", card("live-ana", "Ana Marin", ["+40722000111"]))
        self.stage(card("g-ana", "Ana Marin", ["+40722000111"]), card("g-x", "Xenia Lupu", ["+40788000111"]),
                   card("g-y", "Yann Costa", ["+40788000222"]))
        groups = {group["kind"]: group["id"] for group in self.review()["groups"]}
        reply = backend.handle({"op": "apply", "merge": [groups["exact"]], "reject": [], "import": [],
                                "update": []})
        for key in ("written", "deleted", "rejected", "snapshot", "applied", "skipped", "failed"):
            self.assertIn(key, reply)
        self.assertEqual(reply["applied"], {"merge": 1, "import": 0, "update": 0})
        news = [group["id"] for group in self.review()["groups"] if group["kind"] == "new"]
        reply = backend.handle({"op": "apply", "reject": news[:1], "import": news[1:]})
        self.assertEqual((len(reply["rejected"]), reply["applied"]["import"]), (1, 1))
        self.assertEqual(self.review()["groups"], [])
        # A stale id (the view applying a group the engine no longer has) is reported, not raised.
        reply = backend.handle({"op": "apply", "merge": ["0123456789ab"]})
        self.assertEqual(reply["skipped"], [{"id": "0123456789ab", "reason": "unknown_group"}])

    def test_serve_protocol_round_trip(self):
        self.live("live-ana", card("live-ana", "Ana Marin", ["+40722000111"]))
        self.stage(card("g-ana", "Ana Marin", ["+40722000111"]))
        env = dict(os.environ)
        lines = [json.dumps({"id": 1, "op": "review"})]
        out = subprocess.run([sys.executable, "-B", str(LIB / "backend.py"), "--serve"], input="\n".join(lines) + "\n",
                             capture_output=True, text=True, env=env, timeout=30).stdout.splitlines()
        reply = json.loads(out[0])
        self.assertEqual((reply["id"], reply["ok"]), (1, True))
        self.assertEqual(reply["counts"]["exact"], 1)

    def dupes_fixture(self):
        self.live("dari", card("dari", "Dari", ["+40722000001"]))
        self.live("darianak", card("darianak", "Dariana K", ["+40722000002"], ["d.b@example.org"]))
        self.live("darianakess", card("darianakess", "Dariana Kessler", ["+40722000003"]))
        self.live("junk", card("junk", "x", ["+40722000009"]))

        def answer(prompt, timeout=0):
            results = [{"id": json.loads(line)["id"], "clusters": [{"members": None, "same": "yes", "confidence": 0.9,
                                                                     "keep_name": None, "reason": "Same chat person"}]}
                       for line in prompt.splitlines() if line.startswith('{"id":"g')]
            return {"result": json.dumps({"results": results}), "usage": {}, "total_cost_usd": 0}

        patcher = mock.patch.object(llm, "run_model", side_effect=answer)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_dupes_scan_reply_shape(self):
        self.dupes_fixture()
        reply = backend.handle({"op": "dupes-scan"})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(set(reply), {"ok"} | DUPES_SCAN_KEYS)
        self.assertEqual((reply["groups"], reply["yes"], reply["asked"]), (1, 1, 1))
        again = backend.handle({"op": "dupes-scan", "limit": 5})
        self.assertEqual((again["asked"], again["current"], again["llm"]["calls"]), (0, 1, 0))   # nothing changed: no call

    def test_similar_and_unwanted_groups_have_the_shape_the_view_reads(self):
        self.dupes_fixture()
        backend.handle({"op": "dupes-scan"})
        reply = self.review()
        self.assertEqual({kind: reply["counts"][kind] for kind in ("exact", "likely", "check", "maybe", "update", "new")},
                         {"exact": 0, "likely": 0, "check": 0, "maybe": 0, "update": 0, "new": 0})   # the six keep their shape
        self.assertEqual((reply["counts"]["similar"], reply["counts"]["unwanted"]), (1, 1))
        self.assertNotIn("similar-unsure", reply["counts"])   # absent when empty, like enrich and unsaved
        by_kind = {group["kind"]: group for group in reply["groups"]}
        similar, unwanted = by_kind["similar"], by_kind["unwanted"]
        self.assertEqual(set(similar), SIMILAR_GROUP_KEYS)
        self.assertEqual(set(unwanted), UNWANTED_GROUP_KEYS)
        for group in (similar, unwanted):
            self.assertRegex(group["id"], r"^[0-9a-f]{12}$")
            self.assertEqual(group["survivor"], group["members"][0]["uid"] if group is unwanted else "darianak")
            self.assertEqual(set(group["shared"]), {"phones", "emails"})
            for member in group["members"]:
                self.assertEqual(set(member), EXTRA_MEMBER_KEYS)
                self.assertEqual(member["kind"], "live")
        self.assertEqual(similar["merged"]["fn"], "Dariana Kessler")
        self.assertEqual(sorted(similar["keeps"]), ["Dari", "Dariana K"])
        self.assertEqual((unwanted["reason"], unwanted["heuristic"], unwanted["confidence"]),
                         ("The name is a single character", True, 1.0))
        self.assertEqual(len(unwanted["members"]), 1)

    def test_apply_plans_the_view_sends_for_similar_and_unwanted(self):
        self.dupes_fixture()
        backend.handle({"op": "dupes-scan"})
        by_kind = {group["kind"]: group["id"] for group in self.review()["groups"]}
        # "Merge all confident" sends {merge: [...]}, "Archive all" {archive: [...]}, "Keep" and "Not the same" {reject: [...]}
        reply = backend.handle({"op": "apply", "merge": [by_kind["similar"]], "archive": [by_kind["unwanted"]]})
        self.assertEqual(reply["applied"], {"merge": 1, "import": 0, "update": 0, "archive": 1})
        self.assertEqual((reply["archived"], len(reply["written"]), sorted(reply["deleted"])),
                         (["junk"], 1, ["dari", "darianakess"]))
        self.assertEqual(reply["failed"], [])
        self.assertEqual(self.review()["groups"], [])

    def test_manual_merge_journal_and_undo_have_the_shape_the_view_reads(self):
        self.live("dari", card("dari", "Dari", ["+40722000001"]))
        self.live("darianak", card("darianak", "Dariana K", ["+40722000002"], ["d.b@example.org"]))
        reply = backend.handle({"op": "merge-manual", "uids": ["dari", "darianak"],
                                "name": {"given": "Dariana", "middle": "", "family": "K", "fn": "Dariana K"}, "tier": "close"})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(set(reply) - {"ok"}, MERGE_MANUAL_KEYS)
        self.assertEqual((reply["survivor"], reply["absorbed"], reply["kept"]), ("darianak", ["dari"], []))
        self.assertEqual(set(reply["contact"]), SUMMARY_KEYS | SUMMARY_NEW_KEYS | SUMMARY_FILTER_KEYS)
        self.assertEqual((reply["contact"]["fn"], reply["contact"]["tier"]), ("Dariana K", "close"))
        listed = backend.handle({"op": "merge-journal", "uid": "darianak"})
        self.assertEqual(set(listed) - {"ok"}, MERGE_JOURNAL_KEYS)
        self.assertEqual(set(listed["entries"][0]), MERGE_ENTRY_KEYS)
        self.assertEqual(listed["entries"][0]["absorbed"], [{"uid": "dari", "fn": "Dari"}])
        self.assertEqual(backend.handle({"op": "merge-journal", "uid": "dari"})["entries"], [])
        undo = backend.handle({"op": "merge-undo", "id": reply["merge_id"]})
        self.assertEqual(set(undo) - {"ok"}, MERGE_UNDO_KEYS)
        self.assertEqual((undo["restored"], undo["survivor_restored"]), (["dari"], True))
        self.assertEqual(backend.handle({"op": "merge-journal"})["entries"], [])
        self.assertEqual(sorted(row["uid"] for row in backend.handle({"op": "list"})["contacts"]), ["dari", "darianak"])

    def test_get_carries_the_name_parts_the_editor_starts_from(self):
        self.live("ana", card("ana", "Ana Maria Popescu"))
        parts = backend.handle({"op": "get", "uid": "ana"})["contact"]["name_parts"]
        self.assertEqual(set(parts), NAME_PARTS_KEYS)
        self.assertEqual((parts["given"], parts["middle"], parts["family"], parts["derived"]), ("Ana", "Maria", "Popescu", True))

    def test_get_carries_the_registry_fields_and_the_profile_block(self):
        self.live("ana", card("ana", "Prof. Dr. Ana Popescu", ["+40722000111"]).replace(
            "END:VCARD", "X-GOOSE-COUNTRY;TYPE=home:RO\nX-GOOSE-RELATED;TYPE=sibling;X-NAME=Ion Rus:ion\nEND:VCARD"))
        contact = backend.handle({"op": "get", "uid": "ana"})["contact"]
        self.assertTrue(PROFILE_FIELD_KEYS <= set(contact))
        self.assertEqual(set(contact["profile"]), PROFILE_BLOCK_KEYS)
        self.assertEqual(set(contact["profile"]["known"]), KNOWN_KEYS)
        self.assertEqual(set(contact["profile"]["relations"][0]), RELATION_KEYS)
        self.assertEqual(contact["name_parts"]["prefix"], "Prof. Dr.")   # the title the editor's Title field starts from
        self.assertEqual(set(contact["profile"]["derived"]["local_time"]) >= {"zone", "time", "weekday", "several", "source", "flag"}, True)
        self.assertEqual(set(contact["profile"]["countries"][0]), {"code", "name", "flag", "role"})
        # the list rows are unchanged by the profile fields
        row = next(item for item in backend.handle({"op": "list"})["contacts"] if item["uid"] == "ana")
        self.assertFalse(PROFILE_FIELD_KEYS & set(row))
        self.assertEqual((row["given"], row["family"]), ("Ana", "Popescu"))   # sorted under A and P, not under the title

    def test_profile_schema_op_shape(self):
        reply = backend.handle({"op": "profile-schema"})
        self.assertEqual(set(reply), SCHEMA_KEYS)
        self.assertEqual(set(reply["reference"]), {"countries", "languages", "title_suggestions", "suffix_suggestions"})
        self.assertEqual(set(reply["reference"]["countries"][0]), {"code", "name", "flag"})
        self.assertEqual(set(reply["reference"]["languages"][0]), {"code", "name"})
        self.assertEqual(set(reply["vocab"]), set(profile_schema.VOCAB))   # the registry grew: every vocab list is served
        self.assertTrue({"relation_kinds", "networks", "country_roles", "messengers", "channels"} <= set(reply["vocab"]))
        self.assertEqual(reply["custom_templates"], [])
        for field in reply["fields"]:
            self.assertTrue({"key", "section", "label", "type"} <= set(field), field)
        self.assertEqual(reply["known_total"], sum(1 for field in reply["fields"] if field.get("known")))

    def test_profile_suggestions_and_apply_shapes(self):
        self.live("ana", card("ana", "Dora Popescu", ["+49 151 23456789"]))   # Dora: in no name-day table
        reply = backend.handle({"op": "profile-suggestions"})
        self.assertEqual(set(reply), {"ok", "groups", "count", "confident"})
        group = reply["groups"][0]
        self.assertEqual((set(group), group["uid"], group["name"]), ({"uid", "name", "items"}, "ana", "Dora Popescu"))
        item = group["items"][0]
        self.assertEqual(set(item), SUGGESTION_ITEM_KEYS)
        self.assertEqual((item["field"], item["value"], item["flag"], item["origin"]), ("country", "DE", "\U0001F1E9\U0001F1EA", "profile"))
        one = backend.handle({"op": "profile-suggestions", "uid": "ana"})
        self.assertEqual((set(one), [entry["id"] for entry in one["suggestions"]]), ({"ok", "uid", "suggestions"}, [item["id"]]))
        applied = backend.handle({"op": "profile-apply", "items": [{"id": item["id"], "accept": True}]})
        self.assertEqual(set(applied) - {"ok"}, PROFILE_APPLY_KEYS)
        self.assertEqual((applied["accepted"], applied["written"]), ([item["id"]], ["ana"]))
        self.assertEqual(set(applied["applied"][0]), {"id", "uid", "into"})
        self.assertEqual(backend.handle({"op": "profile-suggestions"})["count"], 0)
        self.assertEqual(backend.handle({"op": "get", "uid": "ana"})["contact"]["country"], [{"value": "DE", "role": "home"}])

    def test_capture_ops_have_the_shape_the_capture_box_reads(self):
        self.live("ana", card("ana", "Ana Rusu"))
        os.environ["XDG_CONFIG_HOME"] = str(self.tmp / "config")
        self.addCleanup(os.environ.pop, "XDG_CONFIG_HOME", None)
        text = "Ana's daughter Maria started school in Cluj"
        answer = {"suggestions": [
            {"field": "kids", "value": "Maria", "params": {}, "op": "add", "confidence": 0.9, "quote": "daughter Maria", "span": [6, 20]},
            {"field": "country", "value": "RO", "params": {"role": "home"}, "city": "Cluj", "op": "set", "confidence": 0.9, "quote": "Cluj",
             "span": [38, 42]}], "log": {"type": "note", "date": "2026-10-21", "text": "Maria started school in Cluj"}}
        envelope = {"is_error": False, "result": json.dumps(answer), "usage": {}, "total_cost_usd": 0, "duration_ms": 1}
        with mock.patch.object(llm, "run_model", return_value=envelope):
            reply = backend.handle({"op": "capture", "uid": "ana", "text": text})
        self.assertEqual(set(reply) - {"ok"}, CAPTURE_KEYS)
        self.assertEqual((set(reply["known"]), set(reply["dropped"])), (CAPTURE_KNOWN_KEYS, CAPTURE_DROPPED_KEYS))
        kids, place, log = reply["suggestions"]
        self.assertEqual(set(kids), CAPTURE_CHIP_KEYS)
        self.assertEqual(set(place["resolved"]), CAPTURE_RESOLVED_KEYS)
        self.assertEqual(set(log), CAPTURE_CHIP_KEYS | {"entry_type", "entry_date", "entry_date_label"})
        self.assertTrue(all(isinstance(chip["span16"], list) and len(chip["span16"]) == 2 for chip in (kids, place)))
        self.assertEqual(reply["ids"], [chip["id"] for chip in reply["suggestions"]])
        edited = backend.handle({"op": "capture-edit", "suggestion_id": place["id"], "city": "Gent", "country": "BE"})
        self.assertEqual((set(edited), set(edited["suggestion"])), ({"ok", "suggestion"}, CAPTURE_CHIP_KEYS))
        applied = backend.handle({"op": "profile-apply", "items": [{"id": chip_id, "accept": True} for chip_id in reply["ids"]]})
        self.assertEqual((set(applied) - {"ok"}, applied["accepted"]), (PROFILE_APPLY_KEYS, reply["ids"]))
        undone = backend.handle({"op": "capture-undo", "capture_id": reply["capture_id"]})
        self.assertEqual(set(undone) - {"ok"}, CAPTURE_UNDO_KEYS)
        self.assertEqual(backend.handle({"op": "capture-undo", "capture_id": reply["capture_id"]})["error"]["code"], "already_undone")
        with mock.patch("capture.run_dictation", return_value=(0, json.dumps({"phase": "recording", "request_id": "a" * 32, "level": 0.1}), "")):
            self.assertEqual(set(backend.handle({"op": "dictation", "action": "toggle"})) - {"ok"}, DICTATION_KEYS)

    def test_facts_op_leaves_profile_kinds_with_structure_to_profile_suggestions(self):
        self.live("ana", card("ana", "Ana Marin", ["+40722000111"]))
        connection = facts.open_facts()
        for number, (kind, value) in enumerate((("language", '{"code": "ro"}'), ("interest", "{}"))):
            connection.execute(
                "INSERT INTO facts (source, network, origin, label, keys, contact_uid, scope, kind, text, norm, value, confidence,"
                " msg_ref, msg_date, quote, status, created_at) VALUES ('gaggle', 'WhatsApp', 'gaggle:1', 'Ana', '{}', 'ana', ?, ?, ?, ?, ?,"
                " 0.9, 'm', '2026-10-20', 'q', 'pending', '2026-10-21T00:00:00Z')", (f"s{number}", kind, f"Fact {number}", f"fact {number}", value))
        connection.commit()
        connection.close()
        self.assertEqual([fact["kind"] for fact in backend.handle({"op": "facts"})["groups"][0]["facts"]], ["interest"])
        self.assertEqual([item["origin"] for item in backend.handle({"op": "profile-suggestions", "uid": "ana"})["suggestions"]
                          if item["origin"] == "fact"], ["fact"])

    def test_qmldir_lists_every_component(self):
        listed = {line.split()[-1] for line in (LIB / "qmldir").read_text().splitlines() if line.strip()}
        for path in sorted(LIB.glob("*.qml")):
            if path.name == "shell.qml":
                continue
            self.assertIn(path.name, listed, f"{path.name} is missing from qmldir")


if __name__ == "__main__":
    unittest.main()
