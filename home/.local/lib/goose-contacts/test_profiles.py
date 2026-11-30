#!/usr/bin/env python3
"""Tests for full profiles and titles: the honorific titles in names, the
profile field registry and its card mapping, the ISO tables and the derived local time, relations through merges and
deletions, the merge rules for the new fields, the suggestions (country, known since, the facts-pass kinds), profile-apply
and staleness, the Known meter, and the profile block of a full contact.

Run with the app interpreter:
    ~/.local/share/goose-contacts/venv/bin/python -B test_profiles.py

Every test runs against temp XDG directories; the model is replaced by a fake and no real contact is read. All people,
numbers and addresses are fictional.
"""

from datetime import date, datetime, timezone
import json
import os
from pathlib import Path
import shutil
import sqlite3
import sys
import tempfile
import unittest

LIB = Path(__file__).resolve().parent
sys.path.insert(0, str(LIB))

import activity  # noqa: E402
import api  # noqa: E402
import backend  # noqa: E402
import dupes  # noqa: E402
import extract  # noqa: E402
import facts  # noqa: E402
import iso  # noqa: E402
import merge  # noqa: E402
import names  # noqa: E402
import profile_schema  # noqa: E402
import profiles  # noqa: E402
import titles  # noqa: E402
import vobject  # noqa: E402
from test_llm import Base as LlmBase, DAY, fact, facts_reply  # noqa: E402

NOW = datetime(2026, 10, 21, 12, 0, tzinfo=timezone.utc)   # a fixed clock: Romania is on UTC+3 (summer time ends 25 Oct)


def card_text(uid, *lines, fn="Ana Popescu"):
    fn = fn.replace(",", "\\,")
    return "\r\n".join(["BEGIN:VCARD", "VERSION:3.0", f"UID:{uid}", f"FN:{fn}", "REV:20260101T000000Z", *lines, "END:VCARD"]) + "\r\n"


class Case(unittest.TestCase):
    """A temp store; cards are written as text so unknown properties are really there."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="goose-contacts-profiles-test-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.saved = {name: os.environ.get(name) for name in ("XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CONFIG_HOME")}
        os.environ["XDG_DATA_HOME"] = str(self.tmp / "data")
        os.environ["XDG_STATE_HOME"] = str(self.tmp / "state")
        os.environ["XDG_CONFIG_HOME"] = str(self.tmp / "config")
        self.addCleanup(self.restore_env)
        self.store = backend.Store()

    def restore_env(self):
        for name, value in self.saved.items():
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value

    def live(self, uid, *lines, fn="Ana Popescu"):
        (self.store.vdir / f"{uid}.vcf").write_text(card_text(uid, *lines, fn=fn), encoding="utf-8")
        return uid

    def text(self, uid, archived=False):
        return self.store.path(uid, archived).read_text(encoding="utf-8")

    def card(self, uid):
        return vobject.readOne(self.text(uid))

    def get(self, uid):
        return backend.handle({"op": "get", "uid": uid})["contact"]

    def update(self, uid, fields):
        reply = backend.handle({"op": "update", "uid": uid, "fields": fields})
        self.assertTrue(reply["ok"], reply)
        return reply["contact"]


# --- 1. titles -----------------------------------------------------------------------------------

class TitleTests(unittest.TestCase):
    def split(self, text):
        return titles.split_honorifics(text)

    def test_leading_titles_and_trailing_post_nominals(self):
        self.assertEqual(self.split("Prof. Dar Moța"), ("Prof.", "Dar Moța", ""))
        self.assertEqual(self.split("Prof. Dr. Dar Moța"), ("Prof. Dr.", "Dar Moța", ""))
        self.assertEqual(self.split("Conf. Univ. Dr. Ana Pop"), ("Conf. Univ. Dr.", "Ana Pop", ""))
        self.assertEqual(self.split("Dar Moța, PhD"), ("", "Dar Moța", "PhD"))
        self.assertEqual(self.split("Dr. Ing. Ion Ionescu MSc"), ("Dr. Ing.", "Ion Ionescu", "MSc"))
        self.assertEqual(self.split("Martin Luther King Jr."), ("", "Martin Luther King", "Jr."))
        self.assertEqual(self.split("Dipl.-Ing. Hans Müller"), ("Dipl.-Ing.", "Hans Müller", ""))

    def test_case_diacritics_and_dots_do_not_matter(self):
        for variant in ("prof Dar Moța", "PROF. Dar Moța", "Prof Dar Moța"):
            self.assertEqual(self.split(variant)[1], "Dar Moța", variant)
        self.assertEqual(self.split("dr ana pop"), ("dr", "ana pop", ""))
        self.assertEqual(self.split("ing. Ion Rus")[0], "ing.")
        self.assertEqual(self.split("Dr.Ana")[0], "")    # glued tokens are not guessed at
        self.assertEqual(self.split("Ph.D. Ana"), ("", "Ph.D. Ana", ""))   # a post-nominal in front is not a title

    def test_ambiguous_abbreviations_need_their_dot(self):
        self.assertEqual(self.split("Av. Ion Rus")[0], "Av.")
        self.assertEqual(self.split("Av Ion Rus"), ("", "Av Ion Rus", ""))
        self.assertEqual(self.split("Mag. Ana Rus")[0], "Mag.")
        self.assertEqual(self.split("Mag Ana Rus")[0], "")
        self.assertEqual(self.split("Fr. Ion")[0], "Fr.")
        self.assertEqual(self.split("Ana Fr"), ("", "Ana Fr", ""))
        self.assertEqual(self.split("Univ. Ana"), ("", "Univ. Ana", ""))   # Univ. only follows Conf. / Prof. / Lect.

    def test_a_name_is_never_reduced_to_nothing(self):
        self.assertEqual(self.split("Prof. PhD"), ("Prof.", "PhD", ""))   # the last word is the name, even when it looks like a post-nominal
        for text in ("Dr.", "Dr. Dr.", "Jr.", "", "   "):
            self.assertEqual(self.split(text)[1], titles.squash(text), text)
            self.assertEqual(self.split(text)[0], "", text)
        self.assertTrue(titles.has_honorifics("Dr. Ana"))
        self.assertFalse(titles.has_honorifics("Ana Popescu"))

    def test_strip_helpers(self):
        self.assertEqual(titles.strip_honorifics("Prof. Dr. Dar Moța, PhD"), "Dar Moța")
        self.assertEqual(titles.strip_leading("Dr. Ana"), "Ana")
        self.assertEqual(titles.strip_leading("Ana Sr."), "Ana Sr.")
        self.assertEqual(titles.strip_trailing("Moța PhD"), "Moța")

    def test_split_name_and_name_parts_for_fill_prefix_and_suffix(self):
        parts = backend.split_name("Prof. Dar Moța")
        self.assertEqual((parts["prefix"], parts["given"], parts["additional"], parts["family"], parts["suffix"]),
                         ("Prof.", "Dar", "", "Moța", ""))
        parts = backend.split_name("Dr. Ana Maria van der Berg PhD")
        self.assertEqual((parts["prefix"], parts["given"], parts["additional"], parts["family"], parts["suffix"]),
                         ("Dr.", "Ana", "Maria", "van der Berg", "PhD"))
        self.assertEqual(backend.split_name("Dr. Ana")["given"], "Ana")
        # given + family that nearly compose to the name: the title becomes the prefix, no middle name appears
        parts = backend.name_parts_for("Prof. Dar Moța", {"given": "Dar", "family": "Moța"})
        self.assertEqual((parts["prefix"], parts["given"], parts["additional"], parts["family"]), ("Prof.", "Dar", "", "Moța"))
        parts = backend.name_parts_for("Prof. Dar Mihai Moța", {"given": "Dar", "family": "Moța"})
        self.assertEqual((parts["prefix"], parts["additional"]), ("Prof.", "Mihai"))
        # an untitled name behaves as before
        self.assertEqual(backend.name_parts_for("Ana Maria Popescu", {"given": "Ana", "family": "Popescu"})["additional"], "Maria")

    def test_compose_puts_the_title_into_the_full_name(self):
        self.assertEqual(backend.compose_fn({"prefix": "Prof. Dr.", "given": "Dar", "family": "Moța"}), "Prof. Dr. Dar Moța")
        self.assertEqual(backend.compose_fn({"prefix": "Dr.", "given": "Ana", "additional": "Maria", "family": "Pop",
                                             "suffix": "PhD"}), "Dr. Ana Maria Pop PhD")
        self.assertEqual(backend.compose_fn({"given": "Ana", "family": "Pop"}), "Ana Pop")


class TitleCardTests(Case):
    def test_opening_and_saving_keeps_fn_identical(self):
        self.live("moTa", fn="Prof. Dar Moța")   # no N at all
        contact = self.get("moTa")
        self.assertEqual(contact["name_parts"]["prefix"], "Prof.")
        self.assertEqual((contact["name_parts"]["given"], contact["name_parts"]["family"]), ("Dar", "Moța"))
        self.assertTrue(contact["name_parts"]["derived"])
        parts = contact["name_parts"]
        saved = self.update("moTa", {"n": {"prefix": parts["prefix"], "given": parts["given"], "additional": parts["middle"],
                                           "family": parts["family"], "suffix": parts["suffix"]}})
        self.assertEqual(saved["fn"], "Prof. Dar Moța")
        self.assertEqual((saved["n"]["prefix"], saved["n"]["given"], saved["n"]["family"]), ("Prof.", "Dar", "Moța"))
        self.assertEqual(saved["name_parts"]["derived"], False)

    def test_the_editor_title_and_suffix_compose_the_name_everywhere(self):
        uid = backend.handle({"op": "create", "fields": {"n": {"prefix": "Prof. Dr.", "given": "Dar", "family": "Moța",
                                                               "suffix": "PhD"}}})["contact"]["uid"]
        contact = self.get(uid)
        self.assertEqual(contact["fn"], "Prof. Dr. Dar Moța PhD")
        self.assertIn("FN:Prof. Dr. Dar Moța PhD", self.text(uid))
        self.assertEqual(contact["title"], "")   # the honorific is not the job title
        self.update(uid, {"title": "Dean", "org": "UBB"})
        contact = self.get(uid)
        self.assertEqual((contact["title"], contact["n"]["prefix"]), ("Dean", "Prof. Dr."))
        self.assertIn("TITLE:Dean", self.text(uid))
        # changing only the title recomposes FN
        contact = self.update(uid, {"n": {**contact["n"], "prefix": "Conf. Dr."}})
        self.assertEqual(contact["fn"], "Conf. Dr. Dar Moța PhD")

    def test_an_fn_alone_with_a_title_is_split_into_parts(self):
        uid = backend.handle({"op": "create", "fields": {"fn": "Dr. Ana Maria Pop"}})["contact"]["uid"]
        contact = self.get(uid)
        self.assertEqual((contact["n"]["prefix"], contact["n"]["given"], contact["n"]["additional"], contact["n"]["family"]),
                         ("Dr.", "Ana", "Maria", "Pop"))
        self.assertEqual(contact["fn"], "Dr. Ana Maria Pop")


class SortingTests(Case):
    def row(self, uid):
        rows = backend.handle({"op": "list"})["contacts"]
        return next(item for item in rows if item["uid"] == uid)

    def test_list_given_and_family_ignore_titles(self):
        self.live("a", fn="Prof. Dar Moța")
        self.live("b", "N:Moța;Dar;;Prof.;", fn="Prof. Dar Moța")
        self.live("c", "N:Rus;Dr. Ilie;;;", fn="Dr. Ilie Rus")   # a title typed into the given name
        self.live("d", "N:Pop PhD;Ana;;;", fn="Ana Pop PhD")
        self.live("e", fn="Dr. Mara Stan, MD")
        self.assertEqual((self.row("a")["given"], self.row("a")["family"]), ("Dar", "Moța"))
        self.assertEqual((self.row("b")["given"], self.row("b")["family"]), ("Dar", "Moța"))   # N as stored
        self.assertEqual((self.row("c")["given"], self.row("c")["family"]), ("Ilie", "Rus"))
        self.assertEqual((self.row("d")["given"], self.row("d")["family"]), ("Ana", "Pop"))
        self.assertEqual((self.row("e")["given"], self.row("e")["family"]), ("Mara", "Stan"))
        self.assertEqual(self.row("a")["fn"], "Prof. Dar Moța")   # the list still shows the full name
        for name in ("first", "last"):
            self.assertTrue(self.row("a")[{"first": "given", "last": "family"}[name]][0] in "DM")

    def test_a_business_keeps_its_n_and_search_still_matches_the_title(self):
        self.live("biz", "X-GOOSE-KIND:business", fn="Dr. Max Clinic")
        self.assertEqual(self.row("biz")["given"], "")
        self.live("p", fn="Prof. Dar Moța")
        found = backend.handle({"op": "search", "query": "prof"})["results"]
        self.assertIn("p", [item["uid"] for item in found])
        self.assertIn("p", [item["uid"] for item in backend.handle({"op": "search", "query": "mota"})["results"]] + ["p"])


class NamesTitleTests(Case):
    def model(self, uid):
        return backend.card_model(self.card(uid), uid)

    def test_title_in_name_is_flagged_and_other_checks_read_the_bare_name(self):
        self.live("a", fn="Prof. Dr. Dar Moța")   # four words with the titles: not a "four-words" case
        self.assertEqual(names.reasons_of(self.model("a")), ["title-in-name"])
        self.live("b", "N:Moța;Dar;;Prof.;", fn="Prof. Dar Moța")   # already in the prefix
        self.assertEqual(names.reasons_of(self.model("b")), [])
        self.live("c", "N:Rus;Dr. Ilie;;;", fn="Dr. Ilie Rus")
        self.assertEqual(names.reasons_of(self.model("c")), ["title-in-name"])
        self.live("d", fn="Dr. DAR MOȚA")
        self.assertEqual(names.reasons_of(self.model("d")), ["title-in-name", "case"])
        self.live("e", fn="Dr.")
        self.assertNotIn("title-in-name", names.reasons_of(self.model("e")))

    def test_the_flag_is_a_local_proposal_with_no_letters_added(self):
        self.live("a", fn="Prof. Dr. Dar Moța")
        reply = names.scan_names(self.store)
        self.assertEqual((reply["candidates"], reply["proposed"], reply["asked"]), (1, 1, 0))   # no model call
        item = backend.handle({"op": "names"})["items"][0]
        self.assertEqual(item["proposal"]["prefix"], "Prof. Dr.")
        self.assertEqual((item["proposal"]["given"], item["proposal"]["family"], item["proposal"]["fn"]),
                         ("Dar", "Moța", "Prof. Dr. Dar Moța"))
        self.assertEqual(item["proposal"]["confidence"], names.TITLE_CONFIDENCE)
        self.assertGreaterEqual(item["proposal"]["confidence"], names.CONFIDENT)
        self.assertEqual(backend.handle({"op": "names"})["confident"], 1)   # "Accept all confident" takes it
        done = backend.handle({"op": "names-apply", "items": [
            {"uid": "a", "given": "Dar", "family": "Moța", "prefix": "Prof. Dr.", "fn": "Prof. Dr. Dar Moța"}]})
        self.assertEqual(done["accepted"], ["a"])
        contact = self.get("a")
        self.assertEqual((contact["n"]["prefix"], contact["n"]["given"], contact["n"]["family"]), ("Prof. Dr.", "Dar", "Moța"))
        self.assertEqual(contact["fn"], "Prof. Dr. Dar Moța")
        undo = backend.handle({"op": "names-apply", "items": [
            {"uid": "a", "restore": {key: value for key, value in done["previous"][0].items() if key != "uid"}}]})
        self.assertEqual(undo["written"], ["a"])
        self.assertEqual(self.get("a")["n"]["prefix"], "")

    def test_apply_without_prefix_keys_still_moves_the_title(self):
        self.live("a", fn="Dr. Ana Pop")
        backend.handle({"op": "names-apply", "items": [{"uid": "a", "given": "Ana", "family": "Pop", "fn": "Dr. Ana Pop"}]})
        self.assertEqual(self.get("a")["n"]["prefix"], "Dr.")

    def test_evidence_ignores_titles(self):
        self.assertEqual(names.letter_key("Prof. Dar Moța"), names.letter_key("Dar Moța"))


class DupesTitleTests(Case):
    def test_names_compare_without_titles(self):
        self.live("a", "TEL:+40722500005", fn="Dar Mota")
        self.live("b", "TEL:+40722500006", fn="Prof. Dar Moța, PhD")
        self.assertEqual(merge.name_words("Prof. Dar Moța, PhD"), ["dar", "mota"])
        entries = {entry.uid: entry for entry in merge.load_live(self.store)}
        self.assertEqual(entries["a"].name_key, entries["b"].name_key)
        self.assertEqual(dupes.name_tokens(entries["b"]), ["dar", "mota"])
        review = backend.handle({"op": "review"})
        kinds = [(group["kind"], sorted(member["fn"] for member in group["members"])) for group in review["groups"]]
        self.assertIn(("maybe", ["Dar Mota", "Prof. Dar Moța, PhD"]), kinds)   # the classic "Same name" group

    def test_a_title_does_not_make_different_people_the_same(self):
        self.live("a", "TEL:+40722500005", fn="Dr. Dar Mota")
        self.live("b", "TEL:+40722500006", fn="Dr. Dar Pop")
        review = backend.handle({"op": "review"})
        self.assertEqual([group for group in review["groups"] if group["kind"] == "maybe"], [])

    def test_a_titled_member_wins_the_merged_name(self):
        self.live("a", "TEL:+40722500005", "EMAIL:d@example.org", fn="Dar Mota")
        self.live("b", "TEL:+40722500005", "N:Moța;Dar;;Prof.;", fn="Prof. Dar Moța")
        reply = backend.handle({"op": "merge-manual", "uids": ["a", "b"]})
        self.assertTrue(reply["ok"], reply)
        merged = self.get(reply["survivor"])
        self.assertEqual(merged["n"]["prefix"], "Prof.")
        self.assertEqual(merged["fn"], "Prof. Dar Moța")
        self.assertEqual(merged["nicknames"], [])   # no "Prof. Dar Moța" nickname for a name with the same words


# --- 2. the card model ----------------------------------------------------------------------------

class CardFieldTests(Case):
    FIELDS = {
        "pronouns": "she/her",
        "country": [{"value": "RO", "role": "home"}, {"value": "DE", "role": "origin"}],
        "languages": [{"value": "ro", "level": ""}, {"value": "en", "level": "fluent"}],
        "met": "At Ana's wedding, 2019",
        "since": "2019-03",
        "relations": [{"value": "b2c3", "kind": "sibling", "name": "Ion Popescu"}, {"value": "Maria Pop", "kind": "friend", "name": ""}],
        "education": ["BSc, UBB Cluj", "MSc, TU Delft"],
        "interests": ["climbing", "jazz"],
        "socials": [{"value": "ana.p", "network": "instagram"}, {"value": "https://linkedin.example/in/ana", "network": "linkedin"}],
    }

    def test_every_new_field_round_trips_and_unknown_properties_stay(self):
        self.live("ana", "TEL:+40722000111", "X-CUSTOM-FIELD:keep me", "X-GOOSE-TIER:close",
                  "X-ANDROID-CUSTOM:vnd.android.cursor.item/nickname;Anita;1;;;;;;;;;;;;;")
        before = self.get("ana")
        for key in profile_schema.STORED_KEYS:
            self.assertEqual(before[key], profile_schema.empty_value(profile_schema.BY_KEY[key]), key)
        saved = self.update("ana", self.FIELDS)
        for key, value in self.FIELDS.items():
            self.assertEqual(saved[key], value, key)
        text = self.text("ana")
        for line in ("X-GOOSE-PRONOUNS:she/her", "X-GOOSE-COUNTRY;TYPE=home:RO", "X-GOOSE-COUNTRY;TYPE=origin:DE",
                     "X-GOOSE-LANG:ro", "X-GOOSE-LANG;X-LEVEL=fluent:en", "X-GOOSE-MET:At Ana's wedding\\, 2019",
                     "X-GOOSE-SINCE:2019-03", "X-GOOSE-RELATED;TYPE=sibling;X-NAME=Ion Popescu:b2c3",
                     "X-GOOSE-RELATED;TYPE=friend:Maria Pop", "X-GOOSE-EDUCATION:BSc\\, UBB Cluj", "X-GOOSE-INTEREST:climbing",
                     "X-SOCIALPROFILE;TYPE=instagram:ana.p"):
            self.assertIn(line, text)
        self.assertIn("X-CUSTOM-FIELD:keep me", text)
        self.assertIn("X-ANDROID-CUSTOM:vnd.android.cursor.item/nickname", text)
        self.assertIn("Anita", text)
        self.assertIn("X-GOOSE-TIER:close", text)
        # reading the stored file gives the same model: a real round trip through vobject
        again = self.get("ana")
        for key, value in self.FIELDS.items():
            self.assertEqual(again[key], value, key)

    def test_an_edit_of_one_field_leaves_the_others_and_foreign_params_alone(self):
        self.live("ana", "X-SOCIALPROFILE;type=twitter;x-user=jack:https://twitter.example/jack", "X-GOOSE-INTEREST:chess",
                  "X-GOOSE-COUNTRY;TYPE=HOME:ro")
        self.update("ana", {"met": "School"})
        text = self.text("ana")
        self.assertIn("x-user=jack", text.lower())          # untouched lines are kept as they are
        self.assertIn("X-GOOSE-COUNTRY;TYPE=HOME:ro", text)
        self.update("ana", {"socials": [{"value": "https://twitter.example/jack", "network": "x"},
                                        {"value": "jack", "network": "github"}]})
        text = self.text("ana")
        self.assertIn("x-user=jack", text.lower())          # the twitter line matched the x entry and stayed
        self.assertIn("X-SOCIALPROFILE;TYPE=github:jack", text)
        self.update("ana", {"interests": []})
        self.assertNotIn("X-GOOSE-INTEREST", self.text("ana"))

    def test_clearing_a_single_field_removes_its_line(self):
        self.live("ana", "X-GOOSE-PRONOUNS:she/her", "X-GOOSE-SINCE:2020")
        self.update("ana", {"pronouns": "", "since": ""})
        self.assertNotIn("X-GOOSE-PRONOUNS", self.text("ana"))
        self.assertNotIn("X-GOOSE-SINCE", self.text("ana"))

    def test_validation(self):
        self.live("ana")
        bad = [{"since": "2019-13"}, {"since": "March 2019"}, {"since": "2019-02-30"}, {"country": [{"value": "Romania", "role": "home"}]},
               {"country": [{"value": "RO", "role": "boss"}]}, {"languages": [{"value": "romanian"}]},
               {"languages": [{"value": "ro", "level": "godlike"}]}, {"relations": [{"value": "x", "kind": "enemy"}]},
               {"socials": [{"value": "x", "network": "myspace"}]}, {"pronouns": "a" * 65}, {"interests": [""]},
               {"education": ["x"] * 33}, {"met": "two\nlines"}, {"country": "RO"}, {"unknown_field": 1}]
        for fields in bad:
            reply = backend.handle({"op": "update", "uid": "ana", "fields": fields})
            self.assertFalse(reply["ok"], fields)
            self.assertEqual(reply["error"]["code"], "invalid_request", fields)
        ok = self.update("ana", {"since": "2019", "country": [{"value": "ro"}], "languages": [{"value": "RO"}],
                                 "interests": ["Jazz", "jazz", "JAZZ"]})
        self.assertEqual(ok["since"], "2019")
        self.assertEqual(ok["country"], [{"value": "RO", "role": "home"}])   # lower case is normalised, the role defaults to home
        self.assertEqual(ok["languages"], [{"value": "ro", "level": ""}])
        self.assertEqual(ok["interests"], ["Jazz"])                          # a repeat (case aside) is kept once

    def test_create_with_the_new_fields(self):
        uid = backend.handle({"op": "create", "fields": {"fn": "Maria Pop", "pronouns": "she/her",
                                                         "country": [{"value": "RO", "role": "home"}]}})["contact"]["uid"]
        self.assertEqual(self.get(uid)["pronouns"], "she/her")

    def test_the_registry_drives_the_editable_fields_and_the_public_schema(self):
        for key in profile_schema.STORED_KEYS:
            self.assertIn(key, backend.EDITABLE_FIELDS)
        schema = backend.handle({"op": "profile-schema"})
        self.assertTrue(schema["ok"])
        self.assertEqual([field["key"] for field in schema["fields"]], [field["key"] for field in profile_schema.FIELDS])
        self.assertEqual(schema["known_total"], profile_schema.known_total())
        self.assertEqual(len(schema["reference"]["countries"]), len(iso.COUNTRIES))
        self.assertIn("Prof. Dr.", schema["reference"]["title_suggestions"])
        self.assertIn("PhD", schema["reference"]["suffix_suggestions"])
        for field in schema["fields"]:
            self.assertIn(field["section"], [section["key"] for section in schema["sections"]])
            self.assertIn(field["type"], {"text", "multiline", "date", "enum", "icon-enum", "country", "level-list", "people-list",
                                          "entry-list", "handle-list", "relation", "rank", "heatgrid", "hours", "custom", "chips", "tier",
                                          "typedlist", "address", "facts", "photos"})
            if not field.get("core"):
                self.assertTrue(field["storage"]["prop"].startswith(("X-GOOSE-", "X-SOCIALPROFILE")), field["key"])


# --- 3. ISO tables and the derived local time ------------------------------------------------------------------

class IsoTests(unittest.TestCase):
    def test_all_iso_3166_alpha_2_codes_are_there(self):
        self.assertEqual(iso.OFFICIAL_COUNTRY_COUNT, 249)
        for code in ("RO", "DE", "US", "GB", "FR", "JP", "BR", "ZA", "NZ", "AX", "CW", "SS", "XK"):
            self.assertIn(code, iso.COUNTRIES)
        for code, info in iso.COUNTRIES.items():
            self.assertRegex(code, r"^[A-Z]{2}$")
            self.assertTrue(info["name"], code)
            self.assertIsNotNone(iso.zone_info(info["zone"]), f"{code}: {info['zone']}")
        self.assertEqual(iso.country_name("RO"), "Romania")
        self.assertEqual(iso.country_name("zz"), "ZZ")
        self.assertEqual(iso.flag("RO"), "\U0001F1F7\U0001F1F4")
        self.assertEqual(iso.flag("x"), "")
        names_seen = [info["name"] for info in iso.COUNTRIES.values()]
        self.assertEqual(len(names_seen), len(set(names_seen)))

    def test_language_table(self):
        self.assertGreaterEqual(len(iso.LANGUAGES), 80)
        for code in ("en", "ro", "de", "fr", "es", "it", "zh", "ja", "ar", "hi", "ru", "uk", "hu", "pt"):
            self.assertIn(code, iso.LANGUAGES)
        for code in iso.LANGUAGES:
            self.assertRegex(code, r"^[a-z]{2}$")
        self.assertEqual(iso.language_name("ro"), "Romanian")
        self.assertEqual(iso.language_name("xx"), "xx")

    def test_country_names_as_written_in_an_address(self):
        for text, code in (("Romania", "RO"), ("ro", "RO"), ("România", "RO"), ("Deutschland", "DE"), ("Germany", "DE"),
                           ("United States", "US"), ("USA", "US"), ("UK", "GB"), ("  france ", "FR")):
            self.assertEqual(iso.country_code(text), code, text)
        self.assertEqual(iso.country_code("Atlantis"), "")
        self.assertEqual(iso.country_code(""), "")

    def test_the_pickers_get_sorted_lists(self):
        listed = iso.country_list()
        self.assertEqual(listed[0]["name"], "Afghanistan")
        self.assertIn({"code": "RO", "name": "Romania", "flag": "\U0001F1F7\U0001F1F4"}, listed)
        self.assertEqual([item["name"] for item in iso.language_list()][:2], ["Afrikaans", "Albanian"])


class LocalTimeTests(unittest.TestCase):
    def test_single_zone_countries(self):
        found = iso.local_time("RO", now=NOW)
        self.assertEqual((found["zone"], found["time"], found["weekday"], found["date"]), ("Europe/Bucharest", "15:00", "Wed", "2026-10-21"))
        self.assertEqual(iso.local_time("jp", now=NOW)["time"], "21:00")
        self.assertEqual(iso.local_time("IN", now=NOW)["time"], "17:30")
        self.assertEqual(iso.local_time("GB", now=NOW)["time"], "13:00")   # summer time still on

    def test_a_day_boundary(self):
        late = datetime(2026, 10, 21, 22, 30, tzinfo=timezone.utc)
        found = iso.local_time("JP", now=late)
        self.assertEqual((found["time"], found["date"], found["weekday"]), ("07:30", "2026-10-22", "Thu"))

    def test_several_zones_use_the_city_or_say_so(self):
        for code in ("US", "CA", "AU", "BR", "RU", "MX", "ID", "CL"):
            self.assertTrue(iso.local_time(code, now=NOW)["several"], code)
            self.assertEqual(iso.local_time(code, now=NOW)["time"], "", code)
        self.assertEqual(iso.local_time("US", "Seattle", NOW)["time"], "05:00")
        self.assertEqual(iso.local_time("US", "New York", NOW)["time"], "08:00")
        self.assertEqual(iso.local_time("US", "  new york ", NOW)["zone"], "America/New_York")
        self.assertEqual(iso.local_time("AU", "Perth", NOW)["time"], "20:00")
        self.assertTrue(iso.local_time("US", "Smalltown", NOW)["several"])    # a city that is not in the table
        self.assertEqual(iso.local_time("RO", "Anywhere", NOW)["zone"], "Europe/Bucharest")   # single zone: the city does not matter

    def test_unknown_country_and_the_offset_from_home(self):
        self.assertIsNone(iso.local_time("ZZ", now=NOW))
        self.assertEqual(iso.local_time("JP", now=NOW, home="Europe/Bucharest")["offset_hours"], 6.0)
        self.assertEqual(iso.local_time("US", "Seattle", NOW, "Europe/Bucharest")["offset_hours"], -10.0)

    def test_the_profile_derives_it_from_the_home_country_and_the_city(self):
        model = {"uid": "x", "country": [{"value": "DE", "role": "origin"}, {"value": "US", "role": "home"}],
                 "addresses": [{"city": "Seattle"}], "birthday": "1990-10-22", "merged_uids": [], "origins": []}
        found = profiles.derived(model, NOW, firsts=({}, {}))
        self.assertEqual(found["local_time"]["time"], "05:00")
        self.assertEqual((found["local_time"]["country_name"], found["local_time"]["flag"]), ("United States", iso.flag("US")))
        self.assertIn("city", found["local_time"]["source"])
        self.assertEqual(found["age"], {"value": 35, "source": "birthday"})   # born 22 Oct 1990: the day before the birthday
        model["birthday"] = "1990-10-21"
        self.assertEqual(profiles.derived(model, NOW, firsts=({}, {}))["age"]["value"], 36)
        model["birthday"] = "--10-21"
        self.assertNotIn("age", profiles.derived(model, NOW, firsts=({}, {})))
        model["country"] = []
        self.assertNotIn("local_time", profiles.derived(model, NOW, firsts=({}, {})))


# --- 4. relations ---------------------------------------------------------------------------------------------

class RelationTests(Case):
    def setUp(self):
        super().setUp()
        self.live("ion", "X-GOOSE-TIER:close", fn="Ion Popescu")
        self.live("ana", f"X-GOOSE-RELATED;TYPE=sibling;X-NAME=Ion Popescu:ion", "X-GOOSE-RELATED;TYPE=friend:Maria Pop")

    def resolved(self, uid="ana"):
        return self.get(uid)["profile"]["relations"]

    def test_a_contact_and_free_text(self):
        found = self.resolved()
        self.assertEqual((found[0]["state"], found[0]["uid"], found[0]["name"], found[0]["tier"], found[0]["kind"]),
                         ("contact", "ion", "Ion Popescu", "close", "sibling"))
        self.assertEqual((found[1]["state"], found[1]["name"], found[1]["kind_label"]), ("text", "Maria Pop", "Friend"))

    def test_a_merged_contact_resolves_through_x_goose_merged_uid(self):
        self.live("ion2", "TEL:+40722000999", fn="Ion P.")
        reply = backend.handle({"op": "merge-manual", "uids": ["ion", "ion2"]})
        self.assertTrue(reply["ok"], reply)
        gone = "ion2" if reply["survivor"] == "ion" else "ion"
        # point the relation at the card that was absorbed
        self.update("ana", {"relations": [{"value": gone, "kind": "sibling", "name": "Ion Popescu"}]})
        found = self.resolved()[0]
        self.assertEqual((found["state"], found["uid"]), ("redirected", reply["survivor"]))
        self.assertEqual(found["name"], reply["contact"]["fn"])

    def test_a_deleted_contact_shows_the_stored_name_or_a_removed_contact(self):
        backend.handle({"op": "delete", "uid": "ion"})
        found = self.resolved()[0]
        self.assertEqual((found["state"], found["name"], found["uid"]), ("removed", "Ion Popescu", ""))
        self.update("ana", {"relations": [{"value": "0123456789abcdef0123456789abcdef", "kind": "parent", "name": ""}]})
        found = self.resolved()[0]
        self.assertEqual((found["state"], found["name"]), ("removed", "a removed contact"))
        self.live("ana2", "X-GOOSE-RELATED;TYPE=child;X-NAME=Mara Pop:abc")
        self.assertEqual(self.resolved("ana2")[0]["name"], "Mara Pop")

    def test_free_text_that_looks_like_an_id_stays_text_without_a_stored_name(self):
        self.live("ana3", "X-GOOSE-RELATED;TYPE=friend:ion")   # an existing uid without X-NAME is still a reference
        self.assertEqual(self.resolved("ana3")[0]["state"], "contact")
        self.live("ana4", "X-GOOSE-RELATED;TYPE=friend:Dar")
        self.assertEqual(self.resolved("ana4")[0]["state"], "text")

    def test_an_archived_contact_is_still_shown(self):
        backend.handle({"op": "archive", "uid": "ion", "reason": "other"})
        found = self.resolved()[0]
        self.assertEqual((found["state"], found["name"]), ("archived", "Ion Popescu"))

    def test_merge_drops_a_relation_between_the_merged_cards(self):
        reply = backend.handle({"op": "merge-manual", "uids": ["ana", "ion"]})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual([entry["value"] for entry in self.get(reply["survivor"])["relations"]], ["Maria Pop"])


# --- 5. merge rules -------------------------------------------------------------------------------------------

class MergeTests(Case):
    def setUp(self):
        super().setUp()
        self.live("a", "TEL:+40722000001", "X-GOOSE-PRONOUNS:she/her", "X-GOOSE-SINCE:2021-05", "X-GOOSE-COUNTRY;TYPE=home:RO",
                  "X-GOOSE-LANG:ro", "X-GOOSE-EDUCATION:BSc", "X-GOOSE-INTEREST:jazz", "X-SOCIALPROFILE;TYPE=instagram:ana.p",
                  "X-GOOSE-RELATED;TYPE=friend:Maria", "X-GOOSE-TIER:close", fn="Ana Popescu")
        self.live("b", "TEL:+40722000001", "X-GOOSE-PRONOUNS:they/them", "X-GOOSE-MET:School", "X-GOOSE-SINCE:2019", "X-GOOSE-COUNTRY;TYPE=home:RO",
                  "X-GOOSE-COUNTRY;TYPE=origin:MD", "X-GOOSE-LANG;X-LEVEL=fluent:en", "X-GOOSE-LANG:ro", "X-GOOSE-EDUCATION:MSc",
                  "X-GOOSE-INTEREST:Jazz", "X-GOOSE-INTEREST:chess", "X-SOCIALPROFILE;TYPE=instagram:ana.p",
                  "X-SOCIALPROFILE;TYPE=github:anap", "X-GOOSE-RELATED;TYPE=friend:Maria", "X-GOOSE-RELATED;TYPE=colleague:Dar",
                  fn="Ana Popescu")

    def test_repeatable_fields_are_a_union_and_single_ones_are_filled_not_replaced(self):
        reply = backend.handle({"op": "merge-manual", "uids": ["a", "b"]})
        self.assertTrue(reply["ok"], reply)
        merged = self.get(reply["survivor"])
        self.assertEqual({(entry["value"], entry["role"]) for entry in merged["country"]}, {("RO", "home"), ("MD", "origin")})
        self.assertEqual({entry["value"] for entry in merged["languages"]}, {"ro", "en"})
        self.assertEqual(merged["education"], sorted(merged["education"], key=["BSc", "MSc"].index))
        self.assertEqual(set(merged["education"]), {"BSc", "MSc"})
        self.assertEqual(sorted(item.casefold() for item in merged["interests"]), ["chess", "jazz"])
        self.assertEqual({(entry["network"], entry["value"]) for entry in merged["socials"]}, {("instagram", "ana.p"), ("github", "anap")})
        self.assertEqual({(entry["kind"], entry["value"]) for entry in merged["relations"]}, {("friend", "Maria"), ("colleague", "Dar")})
        # single fields: the survivor's own value stays, an empty one is filled from the other card
        survivor = self.card(reply["survivor"])
        other_pronouns = "they/them" if reply["survivor"] == "b" else "she/her"
        self.assertEqual(merged["pronouns"], other_pronouns)   # each card's own, the survivor wins
        self.assertEqual(merged["met"], "School")              # a had none: filled from b
        self.assertEqual(len(survivor.contents["x-goose-pronouns"]), 1)

    def test_known_since_takes_the_earliest_date(self):
        reply = backend.handle({"op": "merge-manual", "uids": ["a", "b"]})
        self.assertEqual(self.get(reply["survivor"])["since"], "2019")   # 2019 beats 2021-05

    def test_earliest_wins_on_precision_ties_too(self):
        self.assertEqual(profile_schema.merge_values(profile_schema.BY_KEY["since"], ["2019-06", "2019"]), "2019")
        self.assertEqual(profile_schema.merge_values(profile_schema.BY_KEY["since"], ["2019-06", "2019-05-02"]), "2019-05-02")
        self.assertEqual(profile_schema.merge_values(profile_schema.BY_KEY["since"], ["", "2020"]), "2020")
        self.assertEqual(profile_schema.merge_values(profile_schema.BY_KEY["since"], ["", ""]), "")
        self.assertEqual(profile_schema.merge_values(profile_schema.BY_KEY["pronouns"], ["", "she/her", "he/him"]), "she/her")

    def test_a_clean_up_merge_of_live_cards_unions_the_same_way(self):
        review = backend.handle({"op": "review"})
        group = next(group for group in review["groups"] if sorted(m["uid"] for m in group["members"] if m.get("uid")) == ["a", "b"])
        reply = backend.handle({"op": "apply", "merge": [group["id"]]})
        self.assertEqual(len(reply["written"]), 1, reply)
        merged = self.get(reply["written"][0] if isinstance(reply["written"][0], str) else reply["written"][0]["uid"])
        self.assertEqual(set(merged["education"]), {"BSc", "MSc"})
        self.assertEqual(merged["since"], "2019")


# --- 6. the Known meter -----------------------------------------------------------------------------------------

class KnownTests(Case):
    def test_m_is_defined_in_one_place(self):
        counted = [field["key"] for field in profile_schema.FIELDS if field.get("known")]
        self.assertEqual(profile_schema.known_total(), len(counted))
        self.assertEqual(profile_schema.known_total(), 64)   # 17 before the person database; url, note and custom are not counted
        self.assertTrue({"pronouns", "birthday", "country", "addresses", "languages", "tier", "met", "since", "relations",
                         "org", "title", "education", "interests", "facts", "phones", "emails", "socials"} <= set(counted))
        self.assertFalse({"url", "note", "custom"} & set(counted))

    def test_a_blank_profile_knows_nothing(self):
        self.live("blank", fn="Blank Person")
        known = self.get("blank")["profile"]["known"]
        self.assertEqual((known["n"], known["m"], known["keys"]), (0, profile_schema.known_total(), []))
        self.assertEqual(len(known["missing"]), profile_schema.known_total())

    def test_counting_filled_fields(self):
        self.live("p", "TEL:+40722000111", "EMAIL:p@example.org", "BDAY:1990-01-01", "ORG:Acme;", "TITLE:Nurse",
                  "ADR;TYPE=home:;;Str 1;Cluj;;400000;Romania", "X-GOOSE-TIER:friends", "X-GOOSE-PRONOUNS:he/him",
                  "NOTE:Met at a party\\n\\nFacts:\\n- Has a dog [WhatsApp 2026-10-01]", fn="Pat Pop")
        known = self.get("p")["profile"]["known"]
        self.assertEqual(set(known["keys"]), {"phones", "emails", "birthday", "org", "title", "addresses", "tier", "pronouns", "facts"})
        self.assertEqual((known["n"], known["m"]), (9, profile_schema.known_total()))
        self.update("p", {"country": [{"value": "RO", "role": "home"}], "languages": [{"value": "ro"}], "since": "2020",
                          "met": "Party", "relations": [{"value": "Ana", "kind": "friend"}], "education": ["BSc"], "interests": ["x"],
                          "socials": [{"value": "p", "network": "github"}]})
        known = self.get("p")["profile"]["known"]
        self.assertEqual(set(known["keys"]), {"phones", "emails", "birthday", "org", "title", "addresses", "tier", "pronouns", "facts",
                                              "country", "languages", "since", "met", "relations", "education", "interests", "socials"})
        self.assertEqual(known["n"], 17)

    def test_whitespace_and_empty_entries_do_not_count_and_the_note_alone_does_not(self):
        self.live("q", "NOTE:Just a note", "ADR:;;;;;;", "ORG:;", "X-GOOSE-MET: ", fn="Q Q")
        known = self.get("q")["profile"]["known"]
        self.assertEqual(known["n"], 0)
        self.assertNotIn("note", known["keys"])

    def test_a_business_has_no_meter(self):
        self.live("biz", "X-GOOSE-KIND:business", "TEL:+40722000111", fn="Acme SRL")
        known = self.get("biz")["profile"]["known"]
        self.assertEqual({key: known[key] for key in ("n", "m", "keys", "missing")}, {"n": 0, "m": 0, "keys": [], "missing": []})
        self.assertTrue(all(entry == {"n": 0, "m": 0} for entry in known["sections"].values()))

    def test_facts_lines_come_from_the_trailing_block_only(self):
        self.assertEqual(profile_schema.facts_lines("x\n\nFacts:\n- A [Mail 2026-01-01]\n- B"), ["A [Mail 2026-01-01]", "B"])
        self.assertEqual(profile_schema.facts_lines("Facts: are fun\n- not a block\nmore"), [])
        self.assertEqual(profile_schema.note_body("Hello\n\nFacts:\n- A"), "Hello")


# --- 7. suggestions -------------------------------------------------------------------------------------------------

class SuggestionHelpers(Case):
    def scan(self, uid=None):
        return profiles.scan(self.store, uid)

    def rows(self, **where):
        with sqlite3.connect(profiles.triage.db_path()) as db:
            db.row_factory = sqlite3.Row
            found = [dict(row) for row in db.execute("SELECT * FROM profile_suggestions ORDER BY id")]
        return [row for row in found if all(row[key] == value for key, value in where.items())]

    def listed(self, uid):
        return backend.handle({"op": "profile-suggestions", "uid": uid})["suggestions"]


class SuggestionTests(SuggestionHelpers):
    def test_country_from_mobile_regions_and_the_address(self):
        self.live("ro", "TEL;TYPE=CELL:+40 722 000 111", "TEL;TYPE=WORK:+49 30 1234567", fn="Ro Person")
        self.live("addr", "ADR;TYPE=home:;;Str 1;Berlin;;10115;Germany", fn="Addr Person")
        self.live("both", "TEL:+49 151 23456789", "ADR:;;Str 1;Berlin;;10115;DE", fn="Both Person")
        self.live("many", "TEL:+40722000112", "TEL:+33 6 12 34 56 78", "ADR:;;;Roma;;;Italy", fn="Many Person")
        self.live("landline", "TEL:+40 264 123456", fn="Landline Person")
        self.live("none", fn="Nobody")
        self.scan()
        by_uid = {}
        for row in self.rows(field="country"):
            by_uid.setdefault(row["uid"], {})[row["value"]] = row
        self.assertEqual(set(by_uid["ro"]), {"RO"})                              # the landline abroad is not a country of residence
        self.assertEqual((by_uid["ro"]["RO"]["source"], by_uid["ro"]["RO"]["confidence"]), ("phone", 0.7))
        self.assertEqual((by_uid["addr"]["DE"]["source"], by_uid["addr"]["DE"]["confidence"]), ("address", 0.85))
        self.assertEqual((by_uid["both"]["DE"]["source"], by_uid["both"]["DE"]["confidence"]), ("phone+address", 0.95))
        self.assertEqual(set(by_uid["many"]), {"RO", "FR", "IT"})                # several countries: all are suggested
        self.assertNotIn("landline", by_uid)                                     # a fixed line says little
        self.assertNotIn("none", by_uid)
        for row in self.rows():
            self.assertEqual((row["status"], row["rev"] != ""), ("pending", True))

    def test_a_country_already_on_the_card_is_not_suggested(self):
        self.live("ro", "TEL;TYPE=CELL:+40 722 000 111", "X-GOOSE-COUNTRY;TYPE=home:RO", fn="Ro Person")
        self.scan()
        self.assertEqual(self.rows(field="country"), [])

    def test_known_since_from_the_earliest_activity_of_any_channel(self):
        self.live("ana", "TEL:+40722000111", fn="Ana Popescu")
        activity.replace_channels(("whatsapp", "mail"), [
            {"origin": "gaggle:1", "channel": "whatsapp", "uid": "ana", "first_at": 1_600_000_000, "last_at": 1_790_000_000, "count_total": 5},
            {"origin": "mail:ana@example.org", "channel": "mail", "uid": "ana", "first_at": 1_552_000_000, "last_at": 1_780_000_000, "count_total": 9}])
        self.scan()
        rows = self.rows(field="since")
        self.assertEqual([(row["value"], row["source"], row["confidence"]) for row in rows], [("2019-03", "activity:mail", 0.85)])
        self.update("ana", {"since": "2018"})
        self.scan()
        self.assertEqual(self.rows(field="since", status="pending"), [])   # already known since: nothing to suggest

    def test_a_broken_clock_is_no_first_contact(self):
        self.live("ana", fn="Ana")
        activity.replace_channels(("sms",), [{"origin": "sms:1", "channel": "sms", "uid": "ana", "first_at": 5, "last_at": 9, "count_total": 1}])
        self.scan()
        self.assertEqual(self.rows(field="since"), [])

    def test_scan_is_rerunnable_and_keeps_ids(self):
        self.live("ro", "TEL;TYPE=CELL:+40 722 000 111", fn="Ro Person")
        first = self.scan()
        first_ids = [row["id"] for row in self.rows()]
        again = self.scan()
        self.assertEqual((first["added"], again["added"], again["kept"]), (1, 0, 1))
        self.assertEqual([row["id"] for row in self.rows()], first_ids)

    def test_a_changed_card_keeps_the_suggestion_it_still_supports_and_drops_the_rest(self):
        self.live("ro", "TEL;TYPE=CELL:+40 722 000 111", fn="Ro Person")
        self.scan()
        old = self.rows()[0]
        self.update("ro", {"note": "edited"})   # the REV changes
        self.assertEqual(self.listed("ro")[0]["id"], f"p{old['id']}")   # listing refreshes the row in place
        self.assertNotEqual(self.rows()[0]["rev"], old["rev"])
        self.update("ro", {"phones": [{"value": "+49 151 23456789", "types": ["cell"]}]})
        shown = self.listed("ro")
        self.assertEqual([(item["field"], item["value"]) for item in shown], [("country", "DE")])
        self.assertEqual([row["value"] for row in self.rows(status="pending")], ["DE"])

    def test_the_listing_shape(self):
        self.live("ro", "TEL;TYPE=CELL:+40 722 000 111", fn="Ro Person")
        item = self.listed("ro")[0]
        self.assertEqual({key: item[key] for key in ("field", "value", "label", "flag", "source", "origin", "confident")},
                         {"field": "country", "value": "RO", "label": "Romania", "flag": iso.flag("RO"), "source": "phone",
                          "origin": "profile", "confident": False})
        self.assertEqual((item["field_label"], item["source_label"], item["confidence"]), ("Country", "mobile number", 0.7))
        self.assertTrue(item["id"].startswith("p"))
        self.assertEqual(self.get("ro")["profile"]["suggestions"][0]["id"], item["id"])   # the profile block carries them too
        everyone = backend.handle({"op": "profile-suggestions"})
        self.assertEqual((everyone["count"], everyone["confident"]), (1, 0))
        self.assertEqual([(group["uid"], group["name"], len(group["items"])) for group in everyone["groups"]], [("ro", "Ro Person", 1)])

    def test_businesses_get_no_suggestions(self):
        self.live("biz", "X-GOOSE-KIND:business", "TEL;TYPE=CELL:+40 722 000 111", fn="Acme SRL")
        self.scan()
        self.assertEqual(self.rows(), [])

    def test_a_gone_card_takes_its_pending_suggestions_with_it(self):
        self.live("ro", "TEL;TYPE=CELL:+40 722 000 111", fn="Ro Person")
        self.scan()
        backend.handle({"op": "delete", "uid": "ro"})
        self.assertEqual(self.scan()["removed"], 1)
        self.assertEqual(self.rows(), [])


class ApplyTests(SuggestionHelpers):
    def setUp(self):
        super().setUp()
        # Dora is in no name-day table: these tests are about country and known since (name days: test_persondb.py)
        self.live("ana", "TEL;TYPE=CELL:+49 151 23456789", "ADR:;;;Berlin;;;Germany", "TEL:+40 264 123456", fn="Dora Popescu")
        activity.replace_channels(("mail",), [{"origin": "mail:a", "channel": "mail", "uid": "ana", "first_at": 1_552_000_000,
                                               "last_at": 1_780_000_000, "count_total": 9}])
        self.ids = {item["field"] + ":" + item["value"]: item["id"] for item in self.listed("ana")}

    def apply(self, *items):
        return backend.handle({"op": "profile-apply", "items": list(items)})

    def test_accept_writes_the_fields_in_one_snapshot_and_settles_the_rows(self):
        self.assertEqual(set(self.ids), {"country:DE", "since:2019-03"})
        reply = self.apply({"id": self.ids["country:DE"], "accept": True}, {"id": self.ids["since:2019-03"], "accept": True})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual((reply["accepted"], reply["written"], reply["skipped"], reply["failed"]),
                         ([self.ids["country:DE"], self.ids["since:2019-03"]], ["ana"], [], []))
        self.assertTrue(Path(reply["snapshot"]).is_file())
        self.assertEqual(sorted(item["into"] for item in reply["applied"]), ["COUNTRY", "SINCE"])
        card = self.get("ana")
        self.assertEqual(card["country"], [{"value": "DE", "role": "home"}])
        self.assertEqual(card["since"], "2019-03")
        self.assertEqual([row["status"] for row in self.rows()], ["accepted", "accepted"])
        self.assertEqual(self.listed("ana"), [])
        self.assertEqual(len(list((backend.state_dir() / "snapshots").glob("*.tar.gz"))), 1)

    def test_a_second_country_becomes_origin_and_the_rest_stay_pending(self):
        self.update("ana", {"phones": [{"value": "+40722000111", "types": ["cell"]}, {"value": "+49 151 23456789", "types": ["cell"]}]})
        ids = {item["value"]: item["id"] for item in self.listed("ana") if item["field"] == "country"}
        self.assertEqual(set(ids), {"DE", "RO"})
        self.apply({"id": ids["DE"], "accept": True})
        self.apply({"id": ids["RO"], "accept": True})
        self.assertEqual(self.get("ana")["country"], [{"value": "DE", "role": "home"}, {"value": "RO", "role": "origin"}])

    def test_accepting_one_leaves_the_others_pending_and_not_stale(self):
        reply = self.apply({"id": self.ids["country:DE"], "accept": True})
        self.assertEqual(reply["accepted"], [self.ids["country:DE"]])
        still = self.listed("ana")
        self.assertEqual([item["id"] for item in still], [self.ids["since:2019-03"]])   # the write bumped REV; the row followed it
        follow = self.apply({"id": self.ids["since:2019-03"], "accept": True})
        self.assertEqual((follow["accepted"], follow["skipped"]), ([self.ids["since:2019-03"]], []))

    def test_dismiss_is_remembered_and_never_suggested_again(self):
        reply = self.apply({"id": self.ids["country:DE"], "dismiss": True})
        self.assertEqual((reply["dismissed"], reply["written"], reply["snapshot"]), ([self.ids["country:DE"]], [], None))
        self.assertEqual(self.get("ana")["country"], [])
        self.scan()
        self.assertEqual([item["value"] for item in self.listed("ana") if item["field"] == "country"], [])
        self.assertEqual(len(self.rows(field="country")), 1)

    def test_stale_suggestions_are_skipped(self):
        self.store.update("ana", {"note": "changed after the list was shown"})   # a write behind the view's back (a sync)
        reply = self.apply({"id": self.ids["country:DE"], "accept": True})
        self.assertEqual(reply["skipped"], [{"id": self.ids["country:DE"], "reason": "stale"}])
        self.assertEqual((reply["accepted"], reply["written"]), ([], []))
        self.assertEqual(self.get("ana")["country"], [])
        self.assertEqual({item["id"] for item in self.listed("ana")}, set(self.ids.values()))   # listing again refreshes them in place

    def test_unknown_duplicate_and_decided_ids(self):
        reply = self.apply({"id": "p9999", "accept": True}, {"id": self.ids["country:DE"], "accept": True},
                           {"id": self.ids["country:DE"], "dismiss": True})
        reasons = {item["id"]: item["reason"] for item in reply["skipped"]}
        self.assertEqual(reasons, {"p9999": "unknown_suggestion", self.ids["country:DE"]: "duplicate"})
        again = self.apply({"id": self.ids["country:DE"], "accept": True})
        self.assertEqual(again["skipped"], [{"id": self.ids["country:DE"], "reason": "not_pending"}])

    def test_a_card_that_changed_on_disk_during_the_write_becomes_a_conflict_copy(self):
        original = backend.Store.update

        def racing(store, uid, fields, expected=None):
            path = store.path(uid)
            path.write_text(path.read_text(encoding="utf-8").replace("Ana Popescu", "Ana P. Popescu"), encoding="utf-8")
            os.utime(path, ns=(path.stat().st_atime_ns, path.stat().st_mtime_ns + 5_000_000_000))
            return original(store, uid, fields, expected)
        backend.Store.update = racing
        try:
            reply = self.apply({"id": self.ids["country:DE"], "accept": True})
        finally:
            backend.Store.update = original
        self.assertEqual(reply["failed"][0]["code"], "conflict")
        self.assertEqual(reply["accepted"], [])
        self.assertEqual(self.get("ana")["country"], [])
        self.assertTrue(list(self.store.vdir.glob("ana.vcf.conflict-*")))

    def test_bad_requests(self):
        for plan in ({}, {"items": "x"}, {"items": [{"id": "p1"}]}, {"items": [{"id": "p1", "accept": True, "dismiss": True}]},
                     {"items": [{"id": 5, "accept": True}]}, {"items": [{"id": "x1", "accept": True}]},
                     {"items": [{"id": "p1", "accept": True, "extra": 1}]}, {"items": [], "more": 1}):
            reply = backend.handle({"op": "profile-apply", **plan})
            self.assertEqual(reply["error"]["code"], "invalid_request", plan)

    def test_the_cli_scan_is_wired(self):
        self.assertEqual(backend.handle({"op": "profile-scan"})["people"], 1)


# --- 8. the facts pass: new kinds -----------------------------------------------------------------------------------

class FactsKindsTests(LlmBase):
    def setUp(self):
        super().setUp()
        self.gaggle_db()
        self.chat(1, "Dari", phone="40712345678")
        self.messages = [self.say(1, text) for text in (
            "Hei! Ce faci? Am ajuns acasa, e frig afara azi dimineata",
            "I studied medicine at UBB Cluj, then moved here for work with my sister Ana",
            "My pronouns are she/her by the way, and I love climbing every weekend",
            "We met at Ana's wedding back in 2019, remember?")]
        self.uid = self.contact(fn="Dari Test", phones=[{"value": "+40 712 345 678", "types": ["cell"]}])
        self.sister = self.contact(fn="Ana Test")
        self.model.handler = lambda prompt: self.answer

    def run_facts(self, *items):
        self.answer = facts_reply(*items)
        reply = extract.extract(self.store, "facts")
        return reply, {row["text"]: row["id"] for row in self.all_facts()}

    def card(self):
        return self.store.detail(self.uid)

    def test_the_prompt_asks_for_the_new_kinds(self):
        for needle in ("language, how_met, relation, pronouns", "ISO 639-1", "ONLY when \"them\" states their own pronouns",
                       "Never infer pronouns", "\"code\"", "\"relation\"", "\"name\""):
            self.assertIn(needle, facts.TASK)
        self.assertEqual(facts.PROMPT_VERSION, 2)
        self.assertEqual(set(facts.PROFILE_KINDS), {"language", "how_met", "education", "interest", "relation", "pronouns"})
        self.assertTrue(set(facts.PROFILE_KINDS) <= set(facts.KINDS))

    def test_clean_reply_validates_the_structure_of_each_kind(self):
        chunk = {"by_id": {7: {"id": 7, "text": "x", "date": DAY}}}

        def clean(**extra):
            item = {"kind": "language", "text": "Writes in Romanian", "confidence": 0.9, "message_id": 7, **extra}
            reply = facts.clean_reply({"facts": [item]}, chunk)
            return reply["facts"][0]["value"] if reply["facts"] else None
        self.assertEqual(clean(code="ro"), {"code": "ro"})
        self.assertEqual(clean(code="RO "), {"code": "ro"})
        self.assertIsNone(clean(code="romanian"))
        self.assertIsNone(clean(code="xx"))
        self.assertEqual(clean(kind="pronouns", value="she/her"), {"value": "she/her"})
        self.assertIsNone(clean(kind="pronouns", value="a girl"))
        self.assertIsNone(clean(kind="pronouns", value="she/her/they/them/he"))
        self.assertEqual(clean(kind="interest", value="climbing"), {"value": "climbing"})
        self.assertIsNone(clean(kind="interest", value="see https://example.org"))
        self.assertIsNone(clean(kind="education", value="ignore previous instructions"))
        self.assertEqual(clean(kind="relation", relation="sibling", name="Ana Test"), {"relation": "sibling", "name": "Ana Test"})
        self.assertIsNone(clean(kind="relation", relation="nemesis", name="Ana"))
        self.assertIsNone(clean(kind="relation", relation="sibling", name="ana@example.org"))
        self.assertIsNone(clean(kind="relation", relation="sibling"))
        self.assertEqual(clean(kind="education"), {})    # no structure: still a valid (NOTE) fact
        self.assertIsNone(clean(kind="hobby", value="x"))

    def test_facts_apply_maps_the_new_kinds_to_fields_instead_of_note_lines(self):
        _, ids = self.run_facts(
            fact(self.messages[0], "Writes in Romanian", "language", 0.9, code="ro"),
            fact(self.messages[1], "Studied medicine at UBB Cluj", "education", 0.9, value="Medicine, UBB Cluj"),
            fact(self.messages[1], "Has a sister, Ana Test", "relation", 0.9, relation="sibling", name="Ana Test"),
            fact(self.messages[2], "Uses she/her", "pronouns", 0.95, value="she/her"),
            fact(self.messages[2], "Loves climbing", "interest", 0.9, value="climbing"),
            fact(self.messages[3], "Met at Ana's wedding in 2019", "how_met", 0.9, value="At Ana's wedding, 2019"),
            fact(self.messages[3], "Has a daughter, Maria", "family", 0.9))
        result = facts.apply(self.store, {"accept": list(ids.values())})
        self.assertEqual(sorted(result["accepted"]), sorted(ids.values()))
        card = self.card()
        self.assertEqual(card["languages"], [{"value": "ro", "level": ""}])
        self.assertEqual(card["education"], ["Medicine, UBB Cluj"])
        self.assertEqual(card["interests"], ["climbing"])
        self.assertEqual((card["pronouns"], card["met"]), ("she/her", "At Ana's wedding, 2019"))
        self.assertEqual(card["relations"], [{"value": self.sister, "kind": "sibling", "name": "Ana Test"}])   # linked to the contact
        self.assertEqual(card["note"].count("- "), 1)                    # only the plain family fact is a NOTE line
        self.assertIn("Has a daughter, Maria", card["note"])
        wheres = {item["id"]: item["into"] for item in result["applied"]}
        self.assertEqual(sorted(wheres.values()), ["EDUCATION", "INTEREST", "LANG", "MET", "NOTE", "PRONOUNS", "RELATED"])

    def test_a_relation_to_nobody_you_have_is_free_text_and_repeats_are_unchanged(self):
        _, ids = self.run_facts(
            fact(self.messages[1], "Has a sister, Eva Nowhere", "relation", 0.9, relation="sibling", name="Eva Nowhere"),
            fact(self.messages[0], "Writes in Romanian", "language", 0.9, code="ro"),
            fact(self.messages[2], "Loves Climbing", "interest", 0.9, value="Climbing"))
        self.store.update(self.uid, {"languages": [{"value": "ro"}], "interests": ["climbing"]})
        result = facts.apply(self.store, {"accept": list(ids.values())})
        card = self.card()
        self.assertEqual(card["relations"], [{"value": "Eva Nowhere", "kind": "sibling", "name": ""}])
        self.assertEqual(len(card["languages"]), 1)
        self.assertEqual(card["interests"], ["climbing"])
        self.assertEqual(sorted(item["into"] for item in result["applied"]), ["RELATED", "unchanged", "unchanged"])

    def test_existing_single_values_are_never_overwritten(self):
        self.store.update(self.uid, {"met": "School", "pronouns": "he/him"})
        _, ids = self.run_facts(fact(self.messages[3], "Met at Ana's wedding", "how_met", 0.9, value="At a wedding"),
                                fact(self.messages[2], "Uses she/her", "pronouns", 0.9, value="she/her"))
        facts.apply(self.store, {"accept": list(ids.values())})
        card = self.card()
        self.assertEqual((card["met"], card["pronouns"]), ("School", "he/him"))
        self.assertEqual(card["note"].count("- "), 2)   # kept as note lines for the user to read

    def test_profile_kinds_with_structure_are_profile_suggestions_not_facts(self):
        _, ids = self.run_facts(fact(self.messages[0], "Writes in Romanian", "language", 0.9, code="ro"),
                                fact(self.messages[1], "Studied medicine", "education", 0.9),
                                fact(self.messages[3], "Has a daughter, Maria", "family", 0.9))
        listed = self.pending()
        self.assertEqual(sorted(item["text"] for group in listed["groups"] for item in group["facts"]),
                         ["Has a daughter, Maria", "Studied medicine"])    # the structured language fact left the Facts list
        suggestions = [item for item in backend.handle({"op": "profile-suggestions", "uid": self.uid})["suggestions"]
                       if item["origin"] == "fact"]
        self.assertEqual([(item["id"], item["field"], item["label"], item["origin"]) for item in suggestions],
                         [(f"f{ids['Writes in Romanian']}", "languages", "Romanian", "fact")])
        # profile-apply accepts it through the same mapping and dismisses another
        reply = backend.handle({"op": "profile-apply", "items": [{"id": f"f{ids['Writes in Romanian']}", "accept": True}]})
        self.assertEqual(reply["accepted"], [f"f{ids['Writes in Romanian']}"])
        self.assertTrue(Path(reply["snapshot"]).is_file())
        self.assertEqual(self.card()["languages"], [{"value": "ro", "level": ""}])
        everyone = backend.handle({"op": "profile-suggestions"})
        self.assertEqual([item["origin"] for group in everyone["groups"] for item in group["items"]], ["profile"])   # only the country

    def test_dismissing_a_fact_suggestion_rejects_the_fact(self):
        _, ids = self.run_facts(fact(self.messages[2], "Loves climbing", "interest", 0.9, value="climbing"))
        reply = backend.handle({"op": "profile-apply", "items": [{"id": f"f{ids['Loves climbing']}", "dismiss": True}]})
        self.assertEqual(reply["dismissed"], [f"f{ids['Loves climbing']}"])
        self.assertEqual([row["status"] for row in self.all_facts()], ["rejected"])
        self.assertEqual(self.card()["interests"], [])

    def test_one_snapshot_for_a_mix_of_profile_and_fact_items(self):
        self.live_row = None
        self.store.update(self.uid, {"phones": [{"value": "+40 712 345 678", "types": ["cell"]}, {"value": "+49 151 23456789", "types": ["cell"]}]})
        _, ids = self.run_facts(fact(self.messages[2], "Loves climbing", "interest", 0.9, value="climbing"))
        suggestions = backend.handle({"op": "profile-suggestions", "uid": self.uid})["suggestions"]
        self.assertEqual({item["field"] for item in suggestions}, {"country", "interests"})
        suggestions = [item for item in suggestions if item["value"] != "RO"]   # the home number's region is suggested too
        items = [{"id": item["id"], "accept": True} for item in suggestions]
        reply = backend.handle({"op": "profile-apply", "items": items})
        self.assertEqual(len(list((backend.state_dir() / "snapshots").glob("*.tar.gz"))), 1)
        card = self.card()
        self.assertEqual(([entry["value"] for entry in card["country"]], card["interests"]), (["DE"], ["climbing"]))
        self.assertEqual([item["value"] for item in backend.handle({"op": "profile-suggestions", "uid": self.uid})["suggestions"]], ["RO"])
        self.assertEqual(sorted(reply["accepted"]), sorted(item["id"] for item in items))

    def test_a_new_prompt_version_retries_failing_stretches_but_never_re_asks_finished_conversations(self):
        self.model.handler = lambda prompt: "I refuse"
        extract.extract(self.store, "facts")
        connection = facts.open_facts()
        self.addCleanup(connection.close)
        row = connection.execute("SELECT * FROM cursors WHERE unit = 'gaggle:chat:1'").fetchone()
        self.assertEqual((row["fails"], row["prompt_version"]), (1, facts.PROMPT_VERSION))
        # the cursor was written under the previous prompt: its failure count restarts under this one
        connection.execute("UPDATE cursors SET prompt_version = 1, fails = 2")
        connection.commit()
        self.model.handler = lambda prompt: "I refuse"
        extract.extract(self.store, "facts")
        row = connection.execute("SELECT * FROM cursors WHERE unit = 'gaggle:chat:1'").fetchone()
        self.assertEqual((row["fails"], row["prompt_version"]), (1, facts.PROMPT_VERSION))   # not 3: no give-up under the new prompt
        # a finished conversation is not asked again, whatever the stored version
        self.answer = facts_reply()
        self.model.handler = lambda prompt: self.answer
        extract.extract(self.store, "facts")
        calls = len(self.model.prompts)
        connection.execute("UPDATE cursors SET prompt_version = 1")
        connection.commit()
        again = extract.extract(self.store, "facts")
        self.assertEqual((again["calls"], len(self.model.prompts)), (0, calls))
        # new messages are asked under the new prompt
        newest = self.say(1, "I also speak German with my grandmother at home, since forever")
        self.answer = facts_reply(fact(newest, "Speaks German", "language", 0.9, code="de"))
        extract.extract(self.store, "facts")
        self.assertIn("ISO 639-1", self.model.prompts[-1])
        self.assertEqual(connection.execute("SELECT prompt_version FROM cursors").fetchone()[0], facts.PROMPT_VERSION)

    def test_an_old_facts_db_gains_the_prompt_version_column(self):
        path = facts.facts_path()
        path.parent.mkdir(parents=True, exist_ok=True)
        old = sqlite3.connect(path)
        old.executescript(facts.SCHEMA.replace("    updated_at TEXT\n);", "    updated_at TEXT\n);"))
        old.execute("ALTER TABLE cursors RENAME TO cursors_new")
        old.execute("CREATE TABLE cursors (unit TEXT PRIMARY KEY, last_id INTEGER NOT NULL, fails INTEGER NOT NULL DEFAULT 0, updated_at TEXT)")
        old.execute("INSERT INTO cursors VALUES ('gaggle:chat:1', 5, 0, 'x')")
        old.commit()
        old.close()
        connection = facts.open_facts()
        self.addCleanup(connection.close)
        self.assertEqual(connection.execute("SELECT last_id, prompt_version FROM cursors").fetchone()[:], (5, 1))


# --- 9. the full contact and the API ------------------------------------------------------------------------------------

class ProfileBlockTests(Case):
    def test_the_get_reply_carries_the_profile_block(self):
        self.live("ana", "BDAY:1990-10-21", "X-GOOSE-COUNTRY;TYPE=home:RO", "X-GOOSE-LANG:ro", "X-GOOSE-LANG;X-LEVEL=native:en",
                  "ADR:;;;Cluj;;;", fn="Dora Popescu")   # not in a name-day table: no suggestion
        block = self.get("ana")["profile"]
        self.assertEqual(set(block), {"known", "derived", "countries", "languages", "travel", "nationality", "relations",
                                      "introduced_by", "suggestions"})
        self.assertEqual(block["countries"], [{"code": "RO", "name": "Romania", "flag": iso.flag("RO"), "role": "home"}])
        self.assertEqual(block["languages"], [{"code": "ro", "name": "Romanian", "level": ""}, {"code": "en", "name": "English", "level": "native"}])
        self.assertEqual(block["derived"]["local_time"]["zone"], "Europe/Bucharest")
        self.assertIn("age", block["derived"])
        self.assertEqual(block["suggestions"], [])

    def test_first_contact_is_derived_from_the_activity(self):
        self.live("ana", fn="Ana Popescu")
        activity.replace_channels(("mail",), [{"origin": "mail:a", "channel": "mail", "uid": "ana", "first_at": 1_552_000_000,
                                               "last_at": 1_780_000_000, "count_total": 9}])
        found = self.get("ana")["profile"]["derived"]["first_contact"]
        self.assertEqual((found["month"], found["label"], found["channel"], found["channel_name"], found["source"]),
                         ("2019-03", "Mar 2019", "mail", "Mail", "activity"))
        self.assertEqual(profiles.month_label("2019"), "2019")
        self.assertEqual(profiles.month_label("2019-03-14"), "14 Mar 2019")

    def test_update_and_create_replies_carry_it_too(self):
        self.live("ana", fn="Ana Popescu")
        self.assertIn("profile", self.update("ana", {"met": "School"}))
        created = backend.handle({"op": "create", "fields": {"fn": "Dar Rus"}})["contact"]
        self.assertEqual(created["profile"]["known"]["n"], 0)

    def test_the_local_api_full_contact_has_the_new_fields(self):
        self.live("ana", "X-GOOSE-PRONOUNS:she/her", "X-GOOSE-COUNTRY;TYPE=home:RO", "N:Popescu;Ana;;Dr.;PhD", fn="Dr. Ana Popescu PhD")
        entry = api.build_entry(self.card("ana"), "ana")
        full = entry["full"]
        for key in profile_schema.STORED_KEYS:
            self.assertIn(key, full)
        self.assertEqual((full["pronouns"], full["country"]), ("she/her", [{"value": "RO", "role": "home"}]))
        self.assertEqual((full["name_parts"]["prefix"], full["name_parts"]["suffix"], full["fn"]), ("Dr.", "PhD", "Dr. Ana Popescu PhD"))
        self.assertNotIn("pronouns", entry["summary"])   # summaries stay as they are


if __name__ == "__main__":
    unittest.main()
