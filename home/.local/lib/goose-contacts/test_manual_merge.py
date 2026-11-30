#!/usr/bin/env python3
"""Tests for manual merge and its journal: ops merge-manual,
merge-undo and merge-journal, the name model they share with the editor (compose_fn, split_name), and the journal that
Clean up's own merges write.

Run with the app interpreter:
    ~/.local/share/goose-contacts/venv/bin/python -B test_manual_merge.py

Every test runs against temp XDG_DATA_HOME, XDG_STATE_HOME and XDG_CONFIG_HOME directories; nothing here touches
the real contacts or starts a model. All people, numbers and addresses are fictional.
"""

import json
import os
from pathlib import Path
import shutil
import stat
import sys
import tempfile
import unittest
from unittest import mock

LIB = Path(__file__).resolve().parent
sys.path.insert(0, str(LIB))

import backend  # noqa: E402
import merge  # noqa: E402
import vobject  # noqa: E402
from test_merge import vcf  # noqa: E402

SHEET_KEYS = {"merge_id", "survivor", "absorbed", "kept", "snapshot", "contact"}
JOURNAL_ENTRY_KEYS = {"id", "at", "source", "survivor", "fn", "absorbed"}


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="goose-contacts-manual-merge-test-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.saved = {name: os.environ.get(name) for name in ("XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CONFIG_HOME")}
        os.environ["XDG_DATA_HOME"] = str(self.tmp / "data")
        os.environ["XDG_STATE_HOME"] = str(self.tmp / "state")
        os.environ["XDG_CONFIG_HOME"] = str(self.tmp / "config")
        self.addCleanup(self.restore_env)
        self.store = backend.Store()
        self.vdir = self.store.vdir

    def restore_env(self):
        for name, value in self.saved.items():
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value

    def live(self, uid, text):
        (self.vdir / f"{uid}.vcf").write_bytes(text.encode("utf-8"))

    def card(self, uid):
        return vobject.readOne((self.vdir / f"{uid}.vcf").read_text(encoding="utf-8"))

    def values(self, uid, name):
        return [str(prop.value) if not isinstance(prop.value, list) else ",".join(prop.value)
                for prop in self.card(uid).contents.get(name, [])]

    def uids(self):
        return sorted(path.stem for path in self.vdir.glob("*.vcf"))

    def merge(self, uids, **extra):
        return backend.handle({"op": "merge-manual", "uids": uids, **extra})

    def journal_files(self):
        return sorted((backend.state_dir() / "merge-journal").glob("*.json"))

    def config(self, **values):
        path = self.tmp / "config/goose-contacts/config.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(values), encoding="utf-8")

    def dariana(self):
        """Three cards for one person, saved three ways."""
        self.live("dari", vcf("dari", "Dari", "Dari;;;;", tels=["+40722000001"],
                              extra=["X-GOOSE-TIER:friends", "CATEGORIES:Friends,Work"]))
        self.live("darianak", vcf("darianak", "Dariana K", "K;Dariana;;;", tels=["+40722000002"],
                                  emails=["d.b@example.org"], extra=["X-GOOSE-TIER:good", "CATEGORIES:Good acquaintances"]))
        self.live("darianakess", vcf("darianakess", "Dariana Kessler", "Kessler;Dariana;;;",
                                     tels=["+40722000003"], emails=["dariana@example.org"], extra=["ORG:Fictiv SRL;"]))


class NameModel(unittest.TestCase):
    def test_compose_fn_joins_the_parts_with_single_spaces(self):
        compose = backend.compose_fn
        self.assertEqual(compose({"given": "Ana", "additional": "Maria", "family": "Popescu"}), "Ana Maria Popescu")
        self.assertEqual(compose({"prefix": "Dr.", "given": "Ana", "family": "Popescu", "suffix": "Jr."}),
                         "Dr. Ana Popescu Jr.")
        self.assertEqual(compose({"given": "Ana"}), "Ana")
        self.assertEqual(compose({"family": "Popescu"}), "Popescu")
        self.assertEqual(compose({"given": " Ana ", "additional": "", "family": "  Popescu  "}), "Ana Popescu")
        self.assertEqual(compose({"given": "Ana", "middle": "Maria", "family": "Popescu"}), "Ana Maria Popescu")
        self.assertEqual(compose({}), "")
        self.assertEqual(compose({"given": "Ștefan", "family": "Țurcanu", "additional": "Ioan"}), "Ștefan Ioan Țurcanu")
        self.assertEqual(compose({"given": "Zoë", "family": "Müller-Ávila"}), "Zoë Müller-Ávila")

    def test_split_name_keeps_particles_with_the_family_name(self):
        split = backend.split_name
        self.assertEqual(split("Ana Popescu"), {"prefix": "", "given": "Ana", "additional": "", "family": "Popescu", "suffix": ""})
        self.assertEqual({key: value for key, value in split("Ana Maria Popescu").items() if value},
                         {"given": "Ana", "additional": "Maria", "family": "Popescu"})
        self.assertEqual({key: value for key, value in split("Jan van der Berg").items() if value},
                         {"given": "Jan", "family": "van der Berg"})
        self.assertEqual({key: value for key, value in split("Jan Pieter de Vries").items() if value},
                         {"given": "Jan", "additional": "Pieter", "family": "de Vries"})
        self.assertEqual({key: value for key, value in split("Ana").items() if value}, {"given": "Ana"})
        self.assertEqual({key: value for key, value in split("de Vries").items() if value}, {"given": "de", "family": "Vries"})
        self.assertEqual({key: value for key, value in split("Dari 🙂 Popa").items() if value},
                         {"given": "Dari", "additional": "🙂", "family": "Popa"})   # emoji is left for the user to clean
        self.assertEqual(backend.compose_fn(split("  Ștefan   Țurcanu ")), "Ștefan Țurcanu")

    def test_name_parts_for_puts_the_words_between_given_and_family_in_the_middle(self):
        parts = backend.name_parts_for("Ana Maria Popescu", {"given": "Ana", "family": "Popescu"})
        self.assertEqual((parts["given"], parts["additional"], parts["family"]), ("Ana", "Maria", "Popescu"))
        parts = backend.name_parts_for("Ana Popescu", {"given": "Ana", "family": "Popescu"})
        self.assertEqual((parts["given"], parts["additional"], parts["family"]), ("Ana", "", "Popescu"))
        parts = backend.name_parts_for("Ana Popescu", {})   # nothing usable: split from the name
        self.assertEqual((parts["given"], parts["family"]), ("Ana", "Popescu"))


class WritePaths(Case):
    def test_create_composes_fn_from_the_parts_and_ignores_a_given_fn(self):
        reply = backend.handle({"op": "create", "fields": {
            "fn": "Something Else", "n": {"given": "Ana", "middle": "Maria", "family": "Popescu", "prefix": "Dr."}}})
        self.assertTrue(reply["ok"], reply)
        contact = reply["contact"]
        self.assertEqual((contact["fn"], contact["n"]["additional"], contact["n"]["prefix"]), ("Dr. Ana Maria Popescu", "Maria", "Dr."))

    def test_update_recomposes_when_a_part_changes(self):
        uid = backend.handle({"op": "create", "fields": {"n": {"given": "Ana", "family": "Popescu"}}})["contact"]["uid"]
        reply = backend.handle({"op": "update", "uid": uid, "fields": {"n": {"given": "Ana", "additional": "Maria", "family": "Popescu",
                                                                              "prefix": "", "suffix": ""}}})
        self.assertEqual(reply["contact"]["fn"], "Ana Maria Popescu")

    def test_an_fn_alone_is_split_into_parts_for_a_person(self):
        uid = backend.handle({"op": "create", "fields": {"fn": "Jan van der Berg"}})["contact"]["uid"]
        model = backend.handle({"op": "get", "uid": uid})["contact"]
        self.assertEqual((model["fn"], model["n"]["given"], model["n"]["family"]), ("Jan van der Berg", "Jan", "van der Berg"))

    def test_a_business_keeps_its_one_name_and_its_n(self):
        uid = backend.handle({"op": "create", "fields": {"kind": "business", "fn": "Fictiv Print SRL"}})["contact"]["uid"]
        model = backend.handle({"op": "get", "uid": uid})["contact"]
        self.assertEqual((model["fn"], model["kind"], any(model["n"].values())), ("Fictiv Print SRL", "business", False))
        reply = backend.handle({"op": "update", "uid": uid, "fields": {"fn": "Fictiv Print Group"}})
        self.assertEqual((reply["contact"]["fn"], any(reply["contact"]["n"].values())), ("Fictiv Print Group", False))

    def test_the_editor_starts_from_n_when_it_composes_to_fn_and_from_fn_when_it_does_not(self):
        self.live("fine", vcf("fine", "Ana Maria Popescu", "Popescu;Ana;Maria;;"))
        self.live("given-only", vcf("given-only", "Ana Popescu", "Popescu;Ana;;;") .replace("Popescu;Ana;;;", ";Ana;;;"))
        self.live("emoji", vcf("emoji", "Dari 🙂 Popa", ";Dari;;;"))
        self.live("none", vcf("none", "Jan van der Berg"))
        parts = {uid: backend.handle({"op": "get", "uid": uid})["contact"]["name_parts"] for uid in ("fine", "given-only", "emoji", "none")}
        self.assertEqual(parts["fine"], {"prefix": "", "given": "Ana", "middle": "Maria", "family": "Popescu", "suffix": "",
                                         "full": "Ana Maria Popescu", "derived": False})
        self.assertEqual((parts["given-only"]["given"], parts["given-only"]["family"], parts["given-only"]["derived"]),
                         ("Ana", "Popescu", True))
        self.assertEqual((parts["emoji"]["given"], parts["emoji"]["middle"], parts["emoji"]["family"], parts["emoji"]["full"]),
                         ("Dari", "🙂", "Popa", "Dari 🙂 Popa"))
        self.assertEqual((parts["none"]["given"], parts["none"]["family"], parts["none"]["derived"]), ("Jan", "van der Berg", True))
        # opening and saving is lossless: the derived parts compose back to the same full name
        for uid, found in parts.items():
            self.assertEqual(backend.compose_fn({**found, "additional": found["middle"]}), found["full"], uid)

    def test_triage_name_fix_composes(self):
        import triage
        self.live("tri", vcf("tri", "ANA MARIA POPESCU", ";ANA;;;"))
        card = self.card("tri")
        triage.edit_for({"name": {"fn": "Ana Maria Popescu", "given": "Ana", "family": "Popescu"}}, backend.tiers())(card)
        self.assertEqual(str(card.fn.value), "Ana Maria Popescu")
        self.assertEqual((card.n.value.given, card.n.value.additional, card.n.value.family), ("Ana", "Maria", "Popescu"))

    def test_names_apply_composes_with_a_middle_name(self):
        import names
        self.live("mid", vcf("mid", "ana m popescu", ";ana;;;"))
        reply = backend.handle({"op": "names-apply", "items": [{"uid": "mid", "given": "Ana", "middle": "Maria", "family": "Popescu"}]})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(self.values("mid", "fn"), ["Ana Maria Popescu"])
        self.assertEqual(reply["previous"][0]["middle"], "")
        undo = backend.handle({"op": "names-apply", "items": [{"uid": "mid", "restore": {k: v for k, v in reply["previous"][0].items() if k != "uid"}}]})
        self.assertTrue(undo["ok"], undo)
        self.assertEqual(self.values("mid", "fn"), ["ana m popescu"])   # a restore keeps the old text
        self.assertEqual(names.ITEM_KEYS & {"middle"}, {"middle"})


class Validation(Case):
    def test_uids_must_be_two_or_more_distinct_live_cards(self):
        self.dariana()
        for request, code in (({"uids": "dari"}, "invalid_request"), ({"uids": ["dari"]}, "invalid_request"),
                              ({"uids": []}, "invalid_request"), ({"uids": ["dari", "dari"]}, "invalid_request"),
                              ({"uids": ["dari", 7]}, "invalid_request"), ({"uids": ["dari", "../x"]}, "invalid_request"),
                              ({"uids": ["dari", "nobody"]}, "not_found")):
            reply = backend.handle({"op": "merge-manual", **request})
            self.assertEqual((reply["ok"], reply["error"]["code"]), (False, code), request)
        self.assertEqual(self.uids(), ["dari", "darianak", "darianakess"])
        self.assertEqual(self.journal_files(), [])

    def test_an_archived_card_is_refused(self):
        self.dariana()
        self.assertTrue(backend.handle({"op": "archive", "uid": "darianak", "reason": "dont-know"})["ok"])
        reply = self.merge(["dari", "darianak"])
        self.assertEqual((reply["ok"], reply["error"]["code"], reply["error"]["uid"]), (False, "archived", "darianak"))
        self.assertEqual(self.uids(), ["dari", "darianakess"])

    def test_name_tier_and_kind_are_validated(self):
        self.dariana()
        for extra in ({"name": "Ana"}, {"name": {}}, {"name": {"given": 3}}, {"name": {"nope": "x"}},
                      {"tier": "vip"}, {"tier": 4}, {"kind": "company"}):
            reply = self.merge(["dari", "darianak"], **extra)
            self.assertEqual((reply["ok"], reply["error"]["code"]), (False, "invalid_request"), extra)
        self.assertEqual(self.uids(), ["dari", "darianak", "darianakess"])

    def test_too_many_members(self):
        for number in range(backend_limit := merge.MAX_MANUAL_MEMBERS + 1):
            self.live(f"p{number}", vcf(f"p{number}", f"Person {number}"))
        reply = self.merge([f"p{number}" for number in range(backend_limit)])
        self.assertEqual(reply["error"]["code"], "invalid_request")


class Merging(Case):
    def test_default_merge_shape_survivor_nicknames_and_redirects(self):
        self.dariana()
        reply = self.merge(["dari", "darianak", "darianakess"])
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(set(reply) - {"ok"}, SHEET_KEYS)
        self.assertEqual(reply["survivor"], "darianakess")   # the most complete card
        self.assertEqual(sorted(reply["absorbed"]), ["dari", "darianak"])
        self.assertEqual(self.uids(), ["darianakess"])
        self.assertTrue(Path(reply["snapshot"]).is_file())
        self.assertEqual((reply["contact"]["uid"], reply["contact"]["fn"]), ("darianakess", "Dariana Kessler"))
        self.assertEqual(sorted(self.values("darianakess", "x-goose-merged-uid")), ["dari", "darianak"])
        self.assertEqual(sorted(self.values("darianakess", "nickname")), ["Dari", "Dariana K"])   # nicknames kept
        self.assertEqual(sorted(self.values("darianakess", "tel")), ["+40722000001", "+40722000002", "+40722000003"])
        self.assertEqual(sorted(self.values("darianakess", "email")), ["d.b@example.org", "dariana@example.org"])

    def test_the_chosen_name_wins_and_the_others_become_nicknames(self):
        self.dariana()
        reply = self.merge(["dari", "darianak", "darianakess"], name={"given": "Dari", "family": "", "fn": "Dari"})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(self.values(reply["survivor"], "fn"), ["Dari"])
        self.assertEqual(sorted(self.values(reply["survivor"], "nickname")), ["Dariana K", "Dariana Kessler"])

    def test_a_custom_name_is_composed_with_the_middle_name(self):
        self.dariana()
        reply = self.merge(["dari", "darianak"], name={"given": "Dariana", "middle": "Rose", "family": "Kessler",
                                                       "fn": "Whatever I typed"})
        self.assertTrue(reply["ok"], reply)
        uid = reply["survivor"]
        self.assertEqual(self.values(uid, "fn"), ["Dariana Rose Kessler"])   # a person's FN is always composed
        name = self.card(uid).n.value
        self.assertEqual((name.given, name.additional, name.family), ("Dariana", "Rose", "Kessler"))
        self.assertEqual(sorted(self.values(uid, "nickname")), ["Dari", "Dariana K"])

    def test_a_name_contained_in_the_new_name_is_not_kept_as_a_nickname(self):
        self.dariana()
        reply = self.merge(["dari", "darianak", "darianakess"],
                           name={"given": "Dariana", "middle": "Rose", "family": "Kessler"})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(self.values(reply["survivor"], "fn"), ["Dariana Rose Kessler"])
        self.assertEqual(sorted(self.values(reply["survivor"], "nickname")), ["Dari", "Dariana K"])

    def test_fn_defaults_to_given_family_without_a_custom_fn(self):
        self.dariana()
        reply = self.merge(["dari", "darianak"], name={"given": "Dariana", "family": "Kessler"})
        self.assertEqual(self.values(reply["survivor"], "fn"), ["Dariana Kessler"])
        reply = backend.handle({"op": "get", "uid": reply["survivor"]})["contact"]
        self.assertEqual((reply["n"]["given"], reply["n"]["family"]), ("Dariana", "Kessler"))

    def test_the_tier_defaults_to_the_closest_member_tier(self):
        self.dariana()
        reply = self.merge(["dari", "darianak", "darianakess"])
        card = self.card(reply["survivor"])
        self.assertEqual(self.values(reply["survivor"], "x-goose-tier"), ["friends"])
        self.assertEqual(sorted(backend.category_values(card)), ["Friends", "Work"])   # the other categories stay
        self.assertNotIn("Good acquaintances", backend.category_values(card))   # one tier category only

    def test_a_chosen_tier_overrides_and_none_clears(self):
        self.dariana()
        reply = self.merge(["dari", "darianak"], tier="family")
        uid = reply["survivor"]
        self.assertEqual(self.values(uid, "x-goose-tier"), ["family"])
        self.assertEqual([name for name in backend.category_values(self.card(uid)) if name in ("Family", "Friends", "Good acquaintances")],
                         ["Family"])
        self.dariana()
        cleared = self.merge(["dari", "darianak"], tier=None)
        self.assertEqual(self.values(cleared["survivor"], "x-goose-tier"), [])
        self.assertEqual([name for name in backend.category_values(self.card(cleared["survivor"]))
                          if name in ("Family", "Friends", "Good acquaintances")], [])
        self.assertEqual(backend.handle({"op": "get", "uid": cleared["survivor"]})["contact"]["tier"], "")

    def test_kind_defaults_to_person_unless_every_member_is_a_business(self):
        self.live("shop-a", vcf("shop-a", "Acme Print", extra=["X-GOOSE-KIND:business"], tels=["+40212000001"]))
        self.live("shop-b", vcf("shop-b", "Acme Print SRL", extra=["X-GOOSE-KIND:business"], tels=["+40212000002"]))
        self.live("ana", vcf("ana", "Ana Pop", "Pop;Ana;;;", extra=["X-GOOSE-TIER:close"], tels=["+40711000001"]))
        reply = self.merge(["shop-a", "shop-b"])
        self.assertEqual(self.values(reply["survivor"], "x-goose-kind"), ["business"])
        mixed = self.merge([reply["survivor"], "ana"])
        self.assertEqual(backend.handle({"op": "get", "uid": mixed["survivor"]})["contact"]["kind"], "person")
        self.assertEqual(self.values(mixed["survivor"], "x-goose-tier"), ["close"])

    def test_an_explicit_kind_and_a_business_ignores_the_tier(self):
        self.dariana()
        reply = self.merge(["dari", "darianak"], kind="business", tier="family",
                           name={"fn": "Dari and Co", "given": "", "family": ""})
        self.assertTrue(reply["ok"], reply)
        uid = reply["survivor"]
        self.assertEqual((self.values(uid, "x-goose-kind"), self.values(uid, "x-goose-tier")), (["business"], []))
        self.assertEqual(self.values(uid, "fn"), ["Dari and Co"])   # a business keeps one name
        self.assertNotIn("Family", backend.category_values(self.card(uid)))
        self.assertNotIn("Friends", backend.category_values(self.card(uid)))

    def test_a_business_result_keeps_n_untouched(self):
        self.live("b1", vcf("b1", "Acme", "Acme;;;;", extra=["X-GOOSE-KIND:business"], tels=["+40212000001"], emails=["a@acme.example"]))
        self.live("b2", vcf("b2", "Acme SRL", extra=["X-GOOSE-KIND:business"], tels=["+40212000002"]))
        reply = self.merge(["b1", "b2"], name={"fn": "Acme Print"})
        self.assertEqual(self.values(reply["survivor"], "fn"), ["Acme Print"])
        self.assertEqual(self.card(reply["survivor"]).n.value.family, "Acme")

    def test_a_person_default_fn_with_no_n_is_derived_with_a_middle_name(self):
        self.live("a", vcf("a", "Ana Maria Popescu", tels=["+40711000001"]))
        self.live("b", vcf("b", "Ana P", tels=["+40711000002"]))
        reply = self.merge(["a", "b"])
        name = self.card(reply["survivor"]).n.value
        self.assertEqual((name.given, name.additional, name.family), ("Ana", "Maria", "Popescu"))

    def test_a_changed_survivor_is_a_conflict_and_nothing_is_lost(self):
        self.dariana()
        real_write = backend.Store.write_card

        def racy(store, uid, card, expected=None):
            os.utime(self.vdir / f"{uid}.vcf", (1, 1))
            return real_write(store, uid, card, expected)

        with mock.patch.object(backend.Store, "write_card", racy):
            reply = self.merge(["dari", "darianak", "darianakess"])
        self.assertEqual((reply["ok"], reply["error"]["code"]), (False, "conflict"))
        self.assertEqual(self.uids(), ["dari", "darianak", "darianakess"])
        self.assertEqual(self.journal_files(), [])   # nothing happened, so there is nothing to undo


class Journal(Case):
    def test_the_entry_is_written_before_anything_is_deleted(self):
        self.dariana()
        seen = {}
        real = merge.remove_absorbed

        def spy(members, survivor):
            seen["files"] = [json.loads(path.read_text()) for path in self.journal_files()]
            seen["uids"] = self.uids()
            return real(members, survivor)

        with mock.patch.object(merge, "remove_absorbed", spy):
            reply = self.merge(["dari", "darianak", "darianakess"])
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(len(seen["files"]), 1)
        self.assertEqual(sorted(item["uid"] for item in seen["files"][0]["absorbed"]), ["dari", "darianak"])
        self.assertEqual(seen["uids"], ["dari", "darianak", "darianakess"])   # the absorbed cards still existed

    def test_the_entry_holds_the_texts_and_is_private(self):
        self.dariana()
        before = {uid: (self.vdir / f"{uid}.vcf").read_bytes().decode() for uid in self.uids()}
        reply = self.merge(["dari", "darianak", "darianakess"])
        (path,) = self.journal_files()
        self.assertEqual(path.stem, reply["merge_id"])
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(path.parent.stat().st_mode), 0o700)
        record = json.loads(path.read_text(encoding="utf-8"))
        self.assertEqual((record["id"], record["source"], record["survivor_uid"]), (reply["merge_id"], "manual", "darianakess"))
        self.assertRegex(record["at"], r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
        self.assertEqual(record["survivor_previous"], before["darianakess"])
        self.assertEqual({item["uid"]: item["vcf"] for item in record["absorbed"]},
                         {"dari": before["dari"], "darianak": before["darianak"]})
        self.assertEqual(record["survivor_after"]["sha256"],
                         __import__("hashlib").sha256((self.vdir / "darianakess.vcf").read_bytes()).hexdigest())

    def test_only_the_newest_fifty_are_kept(self):
        for number in range(55):
            self.live(f"a{number:02d}", vcf(f"a{number:02d}", f"Ana {number:02d}", tels=[f"+4071100{number:04d}"]))
            self.live(f"b{number:02d}", vcf(f"b{number:02d}", f"Ana B{number:02d}", tels=[f"+4072200{number:04d}"]))
        ids = [self.merge([f"a{number:02d}", f"b{number:02d}"])["merge_id"] for number in range(55)]
        self.assertEqual([path.stem for path in self.journal_files()], sorted(ids)[-50:])
        self.assertEqual(ids, sorted(ids))   # ids sort by time
        listed = backend.handle({"op": "merge-journal"})
        self.assertEqual((listed["count"], listed["entries"][0]["id"]), (50, ids[-1]))   # newest first

    def test_merge_journal_lists_entries_and_filters_by_survivor(self):
        self.dariana()
        self.live("ana", vcf("ana", "Ana Pop", "Pop;Ana;;;", tels=["+40711000001"]))
        self.live("ana2", vcf("ana2", "Ana P", tels=["+40711000009"]))
        first = self.merge(["dari", "darianak", "darianakess"])
        second = self.merge(["ana", "ana2"])
        everything = backend.handle({"op": "merge-journal"})
        self.assertEqual([entry["id"] for entry in everything["entries"]], [second["merge_id"], first["merge_id"]])
        entry = everything["entries"][1]
        self.assertEqual(set(entry), JOURNAL_ENTRY_KEYS)
        self.assertEqual((entry["survivor"], entry["source"], entry["fn"]), ("darianakess", "manual", "Dariana Kessler"))
        self.assertEqual(sorted(item["fn"] for item in entry["absorbed"]), ["Dari", "Dariana K"])
        only = backend.handle({"op": "merge-journal", "uid": "darianakess"})
        self.assertEqual([item["id"] for item in only["entries"]], [first["merge_id"]])
        self.assertEqual(backend.handle({"op": "merge-journal", "uid": "nobody"})["entries"], [])
        self.assertEqual(backend.handle({"op": "merge-journal", "uid": "../x"})["error"]["code"], "invalid_request")

    def test_a_broken_journal_file_is_skipped(self):
        self.dariana()
        self.merge(["dari", "darianak"])
        (backend.state_dir() / "merge-journal" / "garbage.json").write_text("{not json", encoding="utf-8")
        self.assertEqual(backend.handle({"op": "merge-journal"})["count"], 1)

    def test_cleanup_merges_are_journaled_and_can_be_undone(self):
        self.live("rich", vcf("rich", "Ana Maria Pop", "Pop;Ana;Maria;;", tels=["+40711000070"], emails=["ana@example.ro"]))
        self.live("poor", vcf("poor", "Ana Pop", tels=["0711 000 070"]))
        texts = {uid: (self.vdir / f"{uid}.vcf").read_bytes() for uid in ("rich", "poor")}
        (group,) = [g for g in merge.review(self.store)["groups"] if g["kind"] in ("exact", "likely")]
        result = merge.apply(self.store, {"merge": [group["id"]]})
        self.assertEqual((result["written"], result["deleted"]), (["rich"], ["poor"]))
        entries = backend.handle({"op": "merge-journal"})["entries"]
        self.assertEqual(len(entries), 1)
        self.assertEqual((entries[0]["source"], entries[0]["survivor"], [item["uid"] for item in entries[0]["absorbed"]]),
                         ("cleanup", "rich", ["poor"]))
        undo = backend.handle({"op": "merge-undo", "id": entries[0]["id"]})
        self.assertTrue(undo["ok"], undo)
        self.assertEqual({uid: (self.vdir / f"{uid}.vcf").read_bytes() for uid in self.uids()}, texts)

    def test_a_failed_cleanup_write_leaves_no_journal(self):
        self.live("rich", vcf("rich", "Ana Maria Pop", "Pop;Ana;Maria;;", tels=["+40711000070"]))
        self.live("poor", vcf("poor", "Ana Pop", tels=["0711 000 070"]))
        (group,) = [g for g in merge.review(self.store)["groups"] if g["kind"] in ("exact", "likely")]
        with mock.patch.object(backend.Store, "write_card",
                               side_effect=backend.ContactError("conflict", "changed", uid="rich")):
            result = merge.apply(self.store, {"merge": [group["id"]]})
        self.assertEqual(len(result["failed"]), 1)
        self.assertEqual(self.journal_files(), [])


class Undo(Case):
    def test_undo_restores_every_card_byte_for_byte(self):
        self.dariana()
        # CRLF line endings, a BOM and non-ASCII text survive the round trip
        crlf = "\r\n".join(["BEGIN:VCARD", "VERSION:3.0", "UID:crlf", "FN:Ștefan Țurcanu", "N:Țurcanu;Ștefan;;;",
                            "TEL;TYPE=CELL:+40722000044", "X-VENDOR;X-PARAM=1:keep\\;me", "END:VCARD"]) + "\r\n"
        self.live("crlf", "﻿" + crlf)
        before = {uid: (self.vdir / f"{uid}.vcf").read_bytes() for uid in self.uids()}
        reply = self.merge(["dari", "darianak", "darianakess", "crlf"])
        self.assertEqual(len(self.uids()), 1)
        undo = backend.handle({"op": "merge-undo", "id": reply["merge_id"]})
        self.assertTrue(undo["ok"], undo)
        self.assertEqual(set(undo) - {"ok"}, {"undone", "survivor", "restored", "survivor_restored", "conflict_file", "snapshot"})
        self.assertEqual((undo["survivor_restored"], undo["conflict_file"], undo["undone"]), (True, None, reply["merge_id"]))
        self.assertEqual({uid: (self.vdir / f"{uid}.vcf").read_bytes() for uid in self.uids()}, before)
        self.assertEqual(self.values("darianakess", "x-goose-merged-uid"), [])
        self.assertEqual(self.journal_files(), [])
        self.assertEqual(backend.handle({"op": "merge-undo", "id": reply["merge_id"]})["error"]["code"], "not_found")

    def test_a_survivor_that_changed_since_gets_a_conflict_copy(self):
        self.dariana()
        before = (self.vdir / "darianakess.vcf").read_bytes()
        reply = self.merge(["dari", "darianak", "darianakess"])
        backend.handle({"op": "update", "uid": "darianakess", "fields": {"note": "edited after the merge"}})
        edited = (self.vdir / "darianakess.vcf").read_bytes()
        undo = backend.handle({"op": "merge-undo", "id": reply["merge_id"]})
        self.assertTrue(undo["ok"], undo)
        self.assertEqual(undo["survivor_restored"], False)
        self.assertRegex(undo["conflict_file"], r"^darianakess\.vcf\.conflict-\d{14}")
        self.assertEqual((self.vdir / "darianakess.vcf").read_bytes(), edited)   # the user's edit stays
        self.assertEqual((self.vdir / undo["conflict_file"]).read_bytes(), before)   # the old text is beside it
        self.assertEqual(self.uids(), ["dari", "darianak", "darianakess"])   # the absorbed cards are back
        self.assertIn("edited after the merge", self.values("darianakess", "note")[0])

    def test_undo_is_refused_while_an_absorbed_uid_exists_again(self):
        self.dariana()
        reply = self.merge(["dari", "darianak", "darianakess"])
        self.live("dari", vcf("dari", "Dari again"))
        after = {uid: (self.vdir / f"{uid}.vcf").read_bytes() for uid in self.uids()}
        undo = backend.handle({"op": "merge-undo", "id": reply["merge_id"]})
        self.assertEqual((undo["ok"], undo["error"]["code"], undo["error"]["uids"]), (False, "uid_exists", ["dari"]))
        self.assertEqual({uid: (self.vdir / f"{uid}.vcf").read_bytes() for uid in self.uids()}, after)
        self.assertEqual(len(self.journal_files()), 1)   # still undoable once the card is gone

    def test_undo_validates_the_id(self):
        for value in (None, "", "../../etc/passwd", "20260101000000000000-zzzz", 5):
            self.assertEqual(backend.handle({"op": "merge-undo", "id": value})["error"]["code"], "invalid_request", value)
        self.assertEqual(backend.handle({"op": "merge-undo", "id": "20260101000000000000-abcd"})["error"]["code"], "not_found")

    def test_a_deleted_survivor_comes_back_with_its_old_text(self):
        self.dariana()
        before = (self.vdir / "darianakess.vcf").read_bytes()
        reply = self.merge(["dari", "darianak", "darianakess"])
        self.assertTrue(backend.handle({"op": "delete", "uid": "darianakess"})["ok"])
        undo = backend.handle({"op": "merge-undo", "id": reply["merge_id"]})
        self.assertTrue(undo["ok"], undo)
        self.assertEqual((self.vdir / "darianakess.vcf").read_bytes(), before)

    def test_the_serve_reply_keeps_the_request_id(self):
        # backend --serve answers {"id": request id, ...reply}: a reply key named id would take the request's place
        self.dariana()
        import io
        from contextlib import redirect_stdout
        lines = [json.dumps({"id": 7, "op": "merge-manual", "uids": ["dari", "darianak"]})]
        out = io.StringIO()
        with mock.patch("sys.stdin", io.StringIO("\n".join(lines) + "\n")), redirect_stdout(out):
            backend.serve()
        reply = json.loads(out.getvalue())
        self.assertEqual((reply["id"], reply["ok"]), (7, True))
        out = io.StringIO()
        with mock.patch("sys.stdin", io.StringIO(json.dumps({"id": 8, "op": "merge-journal"}) + "\n")), redirect_stdout(out):
            backend.serve()
        self.assertEqual(json.loads(out.getvalue())["id"], 8)

    def test_the_cli_commands(self):
        self.dariana()
        import io
        from contextlib import redirect_stdout
        out = io.StringIO()
        with redirect_stdout(out):
            code = backend.main(["merge-manual", "--json", json.dumps({"uids": ["dari", "darianak"]})])
        reply = json.loads(out.getvalue())
        self.assertEqual((code, reply["ok"]), (0, True))
        out = io.StringIO()
        with redirect_stdout(out):
            backend.main(["merge-journal"])
        self.assertEqual(json.loads(out.getvalue())["count"], 1)
        out = io.StringIO()
        with redirect_stdout(out):
            code = backend.main(["merge-undo", reply["merge_id"]])
        self.assertEqual((code, json.loads(out.getvalue())["ok"]), (0, True))


class NamesPassWithMiddle(Case):
    def test_parts_mismatch_is_a_flag_and_a_lone_mismatch_is_proposed_without_a_model(self):
        import names
        from unittest import mock as _mock
        import llm
        model = lambda fn, n: backend.card_model(vobject.readOne(vcf("x", fn, n)), "x", with_photo=False)
        self.assertIn("parts-mismatch", names.reasons_of(model("Ana Maria Popescu", "Popescu;Ana;;;")))
        self.assertNotIn("parts-mismatch", names.reasons_of(model("Ana Maria Popescu", "Popescu;Ana;Maria;;")))
        self.assertNotIn("parts-mismatch", names.reasons_of(model("Ana Popescu", None)))   # no N at all: the editor derives it
        self.live("pm", vcf("pm", "Ana Maria Popescu", "Popescu;Ana;;;"))
        self.live("pm2", vcf("pm2", "Jan van Berg", "Berg;Jan;;;"))
        with _mock.patch.object(llm, "run_model", side_effect=AssertionError("no model call expected")):
            reply = backend.handle({"op": "names-scan"})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(reply["asked"], 0)
        listed = backend.handle({"op": "names"})["items"]
        by_uid = {item["uid"]: item for item in listed}
        self.assertEqual(by_uid["pm"]["proposal"]["fn"], "Ana Maria Popescu")   # the name itself does not change
        self.assertEqual((by_uid["pm"]["proposal"]["given"], by_uid["pm"]["proposal"]["middle"], by_uid["pm"]["proposal"]["family"]),
                         ("Ana", "Maria", "Popescu"))
        done = backend.handle({"op": "names-apply", "items": [{"uid": "pm", **{k: by_uid["pm"]["proposal"][k] for k in ("given", "middle", "family")}}]})
        self.assertEqual(done["accepted"], ["pm"])
        self.assertEqual(self.values("pm", "fn"), ["Ana Maria Popescu"])
        self.assertEqual(self.card("pm").n.value.additional, "Maria")
        self.assertEqual((by_uid["pm2"]["proposal"]["given"], by_uid["pm2"]["proposal"]["family"]), ("Jan", "van Berg"))
        self.assertEqual(self.values("pm", "nickname"), [])   # the name did not change, so nothing is kept as a nickname

    def test_the_model_may_propose_a_middle_name_and_letters_must_have_provenance(self):
        import names
        item = {"model": backend.card_model(vobject.readOne(vcf("x", "ana popescu", ";ana;;;")), "x", with_photo=False),
                "evidence": [{"source": "Gaggle", "name": "Ana Maria Popescu"}]}
        good = {"id": "n1", "given": "Ana", "middle": "Maria", "family": "Popescu", "fn": "Ana Maria Popescu",
                "note_add": None, "confidence": 0.9, "evidence": ["Gaggle"]}
        result, reason = names.clean_result(good, item)
        self.assertEqual((reason, result["middle"], result["fn"]), ("", "Maria", "Ana Maria Popescu"))
        # the middle name's letters must come from the saved name or cited evidence
        invented = {**good, "middle": "Zoe", "fn": "Ana Zoe Popescu", "evidence": ["Gaggle"]}
        self.assertEqual(names.clean_result(invented, item), (None, "provenance"))
        uncited = {**good, "evidence": []}
        self.assertEqual(names.clean_result(uncited, item), (None, "provenance"))
        # fn must be the composed parts
        self.assertEqual(names.clean_result({**good, "fn": "Ana Popescu"}, item), (None, "fn"))
        # a compound given name may stay given
        stay = {**good, "given": "Ana Maria", "middle": "", "fn": "Ana Maria Popescu"}
        self.assertEqual(names.clean_result(stay, item)[0]["given"], "Ana Maria")
        self.assertEqual(names.PROMPT_VERSION, 2)


class Qml(unittest.TestCase):
    def test_the_manual_merge_components_are_in_qmldir(self):
        listed = {line.split()[-1] for line in (LIB / "qmldir").read_text().splitlines() if line.strip()}
        for name in ("MergeSheet.qml", "MergePicker.qml"):
            if (LIB / name).exists():
                self.assertIn(name, listed)


if __name__ == "__main__":
    unittest.main()
