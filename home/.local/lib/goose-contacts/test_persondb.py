#!/usr/bin/env python3
"""Tests for stage 1 of the person database: the new registry field types
(enum, icon-enum, level-list, people-list, entry-list, handle-list, rank, heatgrid, custom), custom field templates, photos,
the built-in name-day calendars and their suggestion, merging every new type, the Known meter by section, the API's full
contact, and the section colours.

Run with the app interpreter:
    ~/.local/share/goose-contacts/venv/bin/python -B test_persondb.py

Every test runs against temp XDG directories; the model is never called and no real contact is read. All people, numbers
and addresses are fictional.
"""

import base64
import contextlib
import datetime
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import sys
import tempfile
import unittest
from unittest import mock

LIB = Path(__file__).resolve().parent
sys.path.insert(0, str(LIB))

import api  # noqa: E402
import backend  # noqa: E402
import nameday  # noqa: E402
import profile_schema  # noqa: E402
import profiles  # noqa: E402
import vobject  # noqa: E402

PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")
JPEG = b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x01\x00H\x00H\x00\x00\xff\xd9"
GIF = b"GIF89a\x01\x00\x01\x00\x00\x00\x00;"
WEBP = b"RIFF\x1a\x00\x00\x00WEBPVP8 \x0e\x00\x00\x00" + b"\x00" * 14
BMP = b"BM" + b"\x3a\x00\x00\x00" + b"\x00" * 60
BY = profile_schema.BY_KEY


def card_text(uid, *lines, fn="Ana Popescu"):
    return "\r\n".join(["BEGIN:VCARD", "VERSION:3.0", f"UID:{uid}", f"FN:{fn}", "REV:20260101T000000Z", *lines, "END:VCARD"]) + "\r\n"


def grid(*spans):
    """A 168-cell heat grid from (day, first hour, last hour, level) spans."""
    cells = [0] * 168
    for day, first, last, level in spans:
        for hour in range(first, last + 1):
            cells[day * 24 + hour] = level
    return cells


class Case(unittest.TestCase):
    """A temp store; cards are written as text so unknown properties and params are really there."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="goose-contacts-persondb-test-"))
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

    def text(self, uid):
        return self.store.path(uid).read_text(encoding="utf-8")

    def card(self, uid):
        return vobject.readOne(self.text(uid))

    def props(self, uid, name):
        """[(value, params)] of every property of that name on the saved card."""
        return [(prop.value, {key: list(value) for key, value in prop.params.items()})
                for prop in self.card(uid).contents.get(name.lower(), [])]

    def get(self, uid):
        return backend.handle({"op": "get", "uid": uid})["contact"]

    def update(self, uid, fields):
        reply = backend.handle({"op": "update", "uid": uid, "fields": fields})
        self.assertTrue(reply["ok"], reply)
        return reply["contact"]

    def rejected(self, uid, fields):
        reply = backend.handle({"op": "update", "uid": uid, "fields": fields})
        self.assertFalse(reply["ok"], fields)
        self.assertEqual(reply["error"]["code"], "invalid_request", reply)
        return reply["error"]["message"]


# --- 1. enum and icon-enum ------------------------------------------------------------------------------------------

class EnumTests(Case):
    def test_single_enum_and_icon_enum_round_trip(self):
        self.live("ana", "X-GOOSE-TIER:close")
        saved = self.update("ana", {"trust": "4", "trend": "up", "reply_speed": "hours", "industry": "tech", "status": "married"})
        self.assertEqual((saved["trust"], saved["trend"], saved["reply_speed"], saved["industry"], saved["status"]),
                         ("4", "up", "hours", "tech", "married"))
        text = self.text("ana")
        for line in ("X-GOOSE-TRUST:4", "X-GOOSE-TREND:up", "X-GOOSE-REPLY:hours", "X-GOOSE-INDUSTRY:tech", "X-GOOSE-STATUS:married"):
            self.assertIn(line, text)
        cleared = self.update("ana", {"trend": ""})
        self.assertEqual(cleared["trend"], "")
        self.assertNotIn("X-GOOSE-TREND", self.text("ana"))
        self.assertIn("X-GOOSE-TIER:close", self.text("ana"))

    def test_validation_is_lenient_for_token_shaped_values_only(self):
        self.live("ana")
        self.assertEqual(self.update("ana", {"trend": "Wobbling"})["trend"], "wobbling")    # a foreign token never blocks a save
        self.assertEqual(self.update("ana", {"trust": "5"})["trust"], "5")                  # a vocab key that is not token-shaped
        for fields in ({"trend": "not a token!"}, {"trend": "x" * 40}, {"trust": "7"}, {"industry": ["tech"]}, {"trend": 3}):
            self.rejected("ana", fields)

    def test_read_keeps_whatever_is_stored_lower_cased(self):
        self.live("ana", "X-GOOSE-TREND:UP", "X-GOOSE-REPLY:Never-Heard-Of", "X-GOOSE-DIET:Vegan", "X-GOOSE-DIET:Weird Value")
        model = self.get("ana")
        self.assertEqual((model["trend"], model["reply_speed"]), ("up", "never-heard-of"))
        self.assertEqual(model["diet"], ["vegan", "weird value"])

    def test_repeatable_icon_enum_is_one_property_per_value_and_keeps_foreign_params(self):
        self.live("ana", "X-GOOSE-DIET;X-FOREIGN=keep:vegan", "X-GOOSE-ALLERGY:peanuts")
        saved = self.update("ana", {"diet": ["vegan", "keto", "Vegan"], "allergies": ["peanuts", "shellfish"]})
        self.assertEqual(saved["diet"], ["vegan", "keto"])            # repeated values once
        self.assertEqual(saved["allergies"], ["peanuts", "shellfish"])
        by_value = {value: params for value, params in self.props("ana", "x-goose-diet")}
        self.assertEqual(by_value["vegan"], {"X-FOREIGN": ["keep"]})   # the unchanged line is exactly as it was
        self.assertEqual(by_value["keto"], {})
        self.update("ana", {"diet": ["keto"]})
        self.assertEqual([value for value, _ in self.props("ana", "x-goose-diet")], ["keto"])
        self.rejected("ana", {"diet": ["a"] * 9})                      # at most max_items
        self.rejected("ana", {"diet": "vegan"})
        self.rejected("ana", {"diet": [5]})


# --- 2. dates -------------------------------------------------------------------------------------------------------

class DateTests(Case):
    def test_yearless_dates(self):
        self.live("ana")
        self.assertEqual(self.update("ana", {"nameday": "--11-30"})["nameday"], "--11-30")
        self.assertIn("X-GOOSE-NAMEDAY:--11-30", self.text("ana"))
        self.assertEqual(self.update("ana", {"nameday": "--02-29"})["nameday"], "--02-29")      # Feb 29 is allowed
        for bad in ("--02-30", "--13-01", "--00-10", "--4-4", "2019", "2019-11", "2019-11-30", "11-30"):
            self.rejected("ana", {"nameday": bad})
        self.rejected("ana", {"since": "--11-30"})            # since does not take a yearless date
        self.assertEqual(self.update("ana", {"nameday": ""})["nameday"], "")

    def test_precision_lists(self):
        self.live("ana")
        self.assertEqual(self.update("ana", {"last_seen": "2026-05", "job_since": "2020"})["last_seen"], "2026-05")
        self.assertEqual(self.update("ana", {"last_seen": "2026-05-04"})["last_seen"], "2026-05-04")
        self.rejected("ana", {"last_seen": "2026"})            # month or day only
        self.rejected("ana", {"job_since": "2020-02-03"})      # year or month only
        self.rejected("ana", {"job_since": "2020-02-31"})

    def test_latest_and_earliest_merge_rules(self):
        last, since = BY["last_seen"], BY["since"]
        self.assertEqual(profile_schema.merge_values(last, ["2026-05", "2026-07-02", ""]), "2026-07-02")
        self.assertEqual(profile_schema.merge_values(last, ["2026-05", "2026-05-09"]), "2026-05-09")    # the more precise on a tie
        self.assertEqual(profile_schema.merge_values(last, ["", ""]), "")
        self.assertEqual(profile_schema.merge_values(since, ["2020", "2019-06"]), "2019-06")


# --- 3. countries, languages, people, handles ----------------------------------------------------------------------

class ListTypeTests(Case):
    def test_nationality_has_no_params_and_travel_has_a_role(self):
        self.live("ana", "X-GOOSE-NATIONALITY;X-FOREIGN=keep:ro", "X-GOOSE-TRAVEL;TYPE=visited:de")
        before = self.get("ana")
        self.assertEqual(before["nationality"], [{"value": "RO"}])
        self.assertEqual(before["travel"], [{"value": "DE", "role": "visited"}])
        saved = self.update("ana", {"nationality": [{"value": "ro"}, {"value": "md"}],
                                    "travel": [{"value": "DE", "role": "visited"}, {"value": "JP", "role": "wish"},
                                               {"value": "JP"}]})
        self.assertEqual(saved["nationality"], [{"value": "RO"}, {"value": "MD"}])
        self.assertEqual(saved["travel"], [{"value": "DE", "role": "visited"}, {"value": "JP", "role": "wish"},
                                           {"value": "JP", "role": "visited"}])
        self.assertEqual(dict((v.upper(), p) for v, p in self.props("ana", "x-goose-nationality"))["RO"], {"X-FOREIGN": ["keep"]})
        self.rejected("ana", {"travel": [{"value": "DE", "role": "home"}]})     # the travel roles are visited and wish
        self.rejected("ana", {"nationality": [{"value": "R"}]})
        self.rejected("ana", {"nationality": [{"value": "RO", "role": "home"}]})
        block = self.get("ana")["profile"]
        self.assertEqual(block["nationality"], [{"code": "RO", "name": "Romania", "flag": "\U0001F1F7\U0001F1F4"},
                                                {"code": "MD", "name": "Moldova", "flag": "\U0001F1F2\U0001F1E9"}])
        self.assertEqual([(item["code"], item["role"]) for item in block["travel"]],
                         [("DE", "visited"), ("JP", "wish"), ("JP", "visited")])

    def test_level_list_keeps_the_old_language_shape(self):
        self.assertEqual(BY["languages"]["type"], "level-list")
        self.live("ana", "X-GOOSE-LANG;X-FOREIGN=keep:ro", "X-GOOSE-LANG;X-LEVEL=fluent:EN")
        self.assertEqual(self.get("ana")["languages"], [{"value": "ro", "level": ""}, {"value": "en", "level": "fluent"}])
        saved = self.update("ana", {"languages": [{"value": "ro", "level": ""}, {"value": "en", "level": "native"}, {"value": "DE"}]})
        self.assertEqual(saved["languages"], [{"value": "ro", "level": ""}, {"value": "en", "level": "native"}, {"value": "de", "level": ""}])
        self.assertEqual(self.props("ana", "x-goose-lang")[0], ("ro", {"X-FOREIGN": ["keep"]}))
        self.rejected("ana", {"languages": [{"value": "romanian"}]})
        self.rejected("ana", {"languages": [{"value": "ro", "level": "godlike"}]})

    def test_people_lists_kids_and_pets(self):
        self.live("ana", "X-GOOSE-KID;X-FOREIGN=keep;X-YEAR=2018:Maria", "X-GOOSE-PET;X-SPECIES=dog:Bruno")
        before = self.get("ana")
        self.assertEqual(before["kids"], [{"value": "Maria", "year": "2018"}])
        self.assertEqual(before["pets"], [{"value": "Bruno", "species": "dog"}])
        saved = self.update("ana", {"kids": [{"value": "Maria", "year": "2018"}, {"value": "Tudor", "year": "2021"}],
                                    "pets": [{"value": "Bruno", "species": "dog"}, {"value": "Miau"}]})
        self.assertEqual(saved["kids"][1], {"value": "Tudor", "year": "2021"})
        self.assertEqual(saved["pets"][1], {"value": "Miau", "species": ""})
        self.assertEqual(self.props("ana", "x-goose-kid")[0], ("Maria", {"X-FOREIGN": ["keep"], "X-YEAR": ["2018"]}))
        self.assertEqual(self.props("ana", "x-goose-pet")[1], ("Miau", {}))        # an empty optional param is left off
        year = datetime.date.today().year
        self.update("ana", {"kids": [{"value": "Late", "year": str(year + 1)}, {"value": "Old", "year": "1900"}]})
        for bad in ("1899", str(year + 2), "20x8", "98"):
            self.rejected("ana", {"kids": [{"value": "Kid", "year": bad}]})
        self.rejected("ana", {"pets": [{"value": "Bruno", "species": "dragon"}]})
        self.rejected("ana", {"kids": [{"value": ""}]})
        # kids with the same name are the same person (the year is not part of the identity)
        self.assertEqual(len(self.update("ana", {"kids": [{"value": "Maria", "year": "2018"}, {"value": "maria", "year": "2019"}]})["kids"]), 1)

    def test_handle_lists_socials_and_messengers(self):
        self.assertEqual(BY["socials"]["type"], "handle-list")
        self.assertEqual(BY["messengers"]["type"], "handle-list")
        self.live("ana", "X-SOCIALPROFILE;TYPE=twitter:jack", "X-SOCIALPROFILE;TYPE=mastodon:@ana@example.social",
                  "X-GOOSE-MESSENGER;X-FOREIGN=keep;TYPE=whatsapp:+40722000111", "X-GOOSE-MESSENGER:@ana_p")
        model = self.get("ana")
        self.assertEqual(model["socials"], [{"value": "jack", "network": "x"}, {"value": "@ana@example.social", "network": "mastodon"}])
        self.assertEqual(model["messengers"], [{"value": "+40722000111", "network": "whatsapp"}, {"value": "@ana_p", "network": "other"}])
        saved = self.update("ana", {"messengers": [{"value": "+40722000111", "network": "whatsapp"}, {"value": "ana", "network": "TELEGRAM"}],
                                    "socials": [{"value": "https://linkedin.example/in/ana", "network": "ig"}]})
        self.assertEqual(saved["messengers"][1], {"value": "ana", "network": "telegram"})
        self.assertEqual(saved["socials"], [{"value": "https://linkedin.example/in/ana", "network": "instagram"}])
        self.assertEqual(self.props("ana", "x-goose-messenger")[0][1], {"X-FOREIGN": ["keep"], "TYPE": ["whatsapp"]})
        self.rejected("ana", {"messengers": [{"value": "ana", "network": "carrier-pigeon"}]})
        self.assertEqual(self.get("ana")["messengers"][0]["network"], "whatsapp")


# --- 4. entry lists ------------------------------------------------------------------------------------------------

class EntryListTests(Case):
    def test_a_bare_legacy_value_reads_with_its_defaults(self):
        self.live("ana", "X-GOOSE-GIFT:Climbing shoes", "X-GOOSE-LEDGER:The drill", "X-GOOSE-LOG:Coffee", "X-GOOSE-EVENT:Moved to Cluj",
                  "X-GOOSE-DATE:Anniversary", "X-GOOSE-WORK:Acme", "X-GOOSE-STUDY:UBB")
        model = self.get("ana")
        self.assertEqual(model["gifts"], [{"value": "Climbing shoes", "status": "idea", "date": "", "price": "", "occasion": ""}])
        self.assertEqual(model["ledger"], [{"value": "The drill", "direction": "they_owe", "status": "open", "date": "", "amount": ""}])
        self.assertEqual(model["log"], [{"value": "Coffee", "type": "note", "date": ""}])
        self.assertEqual(model["life_events"], [{"value": "Moved to Cluj", "type": "other", "date": ""}])
        self.assertEqual(model["important_dates"], [{"value": "Anniversary", "date": ""}])
        self.assertEqual(model["work_history"], [{"value": "Acme", "role": "", "from": "", "to": ""}])
        self.assertEqual(model["education_history"], [{"value": "UBB", "role": "", "from": "", "to": ""}])

    def test_a_gift_keeps_one_entry_while_its_status_changes(self):
        self.live("ana", "X-GOOSE-GIFT;X-FOREIGN=keep:Climbing shoes", "X-GOOSE-GIFT;TYPE=given;X-DATE=2025-12-24:Scarf")
        saved = self.update("ana", {"gifts": [{"value": "Climbing shoes", "status": "bought", "date": "2026-03-04", "price": "90 EUR",
                                               "occasion": "Birthday"},
                                              {"value": "Scarf", "status": "given", "date": "2025-12-24", "price": "", "occasion": ""}]})
        self.assertEqual([(g["value"], g["status"]) for g in saved["gifts"]], [("Climbing shoes", "bought"), ("Scarf", "given")])
        shoes, scarf = self.props("ana", "x-goose-gift")
        self.assertEqual(shoes[0], "Climbing shoes")
        self.assertEqual(shoes[1], {"X-FOREIGN": ["keep"], "TYPE": ["bought"], "X-DATE": ["2026-03-04"], "X-PRICE": ["90 EUR"],
                                    "X-OCCASION": ["Birthday"]})   # the same entry, updated in place: a foreign param stays
        self.assertEqual(scarf, ("Scarf", {"TYPE": ["given"], "X-DATE": ["2025-12-24"]}))   # unchanged: exactly as it was
        again = self.update("ana", {"gifts": [{"value": "climbing shoes", "status": "idea"}, {"value": "Climbing Shoes", "status": "given"}]})
        self.assertEqual(len(again["gifts"]), 1)                    # one idea: the status is not part of the identity
        self.assertEqual(again["gifts"][0]["status"], "idea")
        self.rejected("ana", {"gifts": [{"value": "Book", "status": "stolen"}]})
        self.rejected("ana", {"gifts": [{"value": "Book", "date": "2026-13-01"}]})
        self.rejected("ana", {"gifts": [{"value": "Book", "price": 'say "hi"'}]})
        self.rejected("ana", {"gifts": [{"value": "Book", "price": "a\nb"}]})
        self.rejected("ana", {"gifts": [{"value": "Book", "colour": "red"}]})

    def test_the_ledger_direction_is_part_of_the_identity_and_the_status_is_not(self):
        saved = self.update(self.live("ana"), {"ledger": [
            {"value": "The drill", "direction": "they_owe", "status": "open", "date": "2026-01-10", "amount": ""},
            {"value": "The drill", "direction": "i_owe", "status": "late", "date": "2026-02", "amount": "5 EUR"},
            {"value": "THE DRILL", "direction": "they_owe", "status": "done"}]})
        self.assertEqual([(e["direction"], e["status"], e["date"], e["amount"]) for e in saved["ledger"]],
                         [("they_owe", "open", "2026-01-10", ""), ("i_owe", "late", "2026-02", "5 EUR")])
        lines = {tuple(params.get("X-DIR", [])): params for _, params in self.props("ana", "x-goose-ledger")}
        self.assertEqual(lines[("i_owe",)], {"X-DIR": ["i_owe"], "TYPE": ["late"], "X-DATE": ["2026-02"], "X-AMOUNT": ["5 EUR"]})
        self.rejected("ana", {"ledger": [{"value": "x", "direction": "sideways"}]})

    def test_the_log_identity_is_the_text_type_and_date(self):
        saved = self.update(self.live("ana"), {"log": [
            {"value": "Coffee at Origo", "type": "met", "date": "2026-05-01"},
            {"value": "Coffee at Origo", "type": "met", "date": "2026-06-01"},
            {"value": "Coffee at Origo", "type": "call", "date": "2026-05-01"},
            {"value": "coffee at origo", "type": "met", "date": "2026-05-01"},
            {"value": "A note"}]})
        self.assertEqual([(e["type"], e["date"]) for e in saved["log"]],
                         [("met", "2026-05-01"), ("met", "2026-06-01"), ("call", "2026-05-01"), ("note", "")])
        self.assertEqual(self.props("ana", "x-goose-log")[0], ("Coffee at Origo", {"TYPE": ["met"], "X-DATE": ["2026-05-01"]}))
        self.rejected("ana", {"log": [{"value": "x" * 301}]})
        self.update("ana", {"log": [{"value": "x" * 300}]})
        self.rejected("ana", {"log": [{"value": "   "}]})
        self.rejected("ana", {"log": [{"value": "Met", "type": "met", "date": "yesterday"}]})
        many = [{"value": f"Entry {number}"} for number in range(501)]
        self.rejected("ana", {"log": many})

    def test_work_and_education_timelines(self):
        self.live("ana", "X-GOOSE-WORK;X-FOREIGN=keep;X-ROLE=Designer;X-FROM=2019;X-TO=2022-06:Acme")
        saved = self.update("ana", {
            "work_history": [{"value": "Acme", "role": "Lead designer", "from": "2019", "to": "2022-06"},
                             {"value": "Acme", "role": "Contractor", "from": "2023-02", "to": ""}],
            "education_history": [{"value": "UBB Cluj", "role": "BSc", "from": "2010", "to": "2013"}]})
        self.assertEqual(len(saved["work_history"]), 2)             # the same company again from another date is another stint
        self.assertEqual(self.props("ana", "x-goose-work")[0],
                         ("Acme", {"X-FOREIGN": ["keep"], "X-ROLE": ["Lead designer"], "X-FROM": ["2019"], "X-TO": ["2022-06"]}))
        self.assertEqual(saved["education_history"], [{"value": "UBB Cluj", "role": "BSc", "from": "2010", "to": "2013"}])
        same_start = self.update("ana", {"work_history": [{"value": "Acme", "role": "A", "from": "2019"}, {"value": "Acme", "role": "B", "from": "2019"}]})
        self.assertEqual(len(same_start["work_history"]), 1)          # the role and the end date are not identity
        self.rejected("ana", {"work_history": [{"value": "Acme", "from": "2019-03-04"}]})   # year or month precision only
        self.rejected("ana", {"work_history": [{"value": "Acme", "to": "soon"}]})

    def test_important_dates_take_yearless_and_full_dates(self):
        saved = self.update(self.live("ana"), {"important_dates": [
            {"value": "Anniversary", "date": "--06-12"}, {"value": "Anniversary", "date": "2015-06-12"},
            {"value": "Nameday party", "date": "--02-29"}]})
        self.assertEqual([e["date"] for e in saved["important_dates"]], ["--06-12", "2015-06-12", "--02-29"])
        self.assertEqual(self.props("ana", "x-goose-date")[0], ("Anniversary", {"X-DATE": ["--06-12"]}))
        self.rejected("ana", {"important_dates": [{"value": "x", "date": "--02-30"}]})
        self.rejected("ana", {"important_dates": [{"value": "x", "date": "2015-06"}]})    # day or yearless only

    def test_life_events(self):
        saved = self.update(self.live("ana"), {"life_events": [
            {"value": "Moved to Berlin", "type": "moved", "date": "2024-09"}, {"value": "Moved to Berlin", "type": "job", "date": "2024-09"},
            {"value": "Something odd"}]})
        self.assertEqual([(e["type"], e["date"]) for e in saved["life_events"]], [("moved", "2024-09"), ("job", "2024-09"), ("other", "")])
        self.rejected("ana", {"life_events": [{"value": "x", "type": "party"}]})

    def test_the_entry_key_rules(self):
        gifts, work, relations = BY["gifts"], BY["work_history"], BY["relations"]
        self.assertTrue(profile_schema.uses_identity(gifts))
        self.assertFalse(profile_schema.uses_identity(relations))
        self.assertEqual(profile_schema.entry_key(gifts, {"value": "Book", "status": "idea", "date": "2026"}),
                         profile_schema.entry_key(gifts, {"value": " book ", "status": "given", "date": ""}))
        self.assertNotEqual(profile_schema.entry_key(work, {"value": "Acme", "from": "2019"}),
                            profile_schema.entry_key(work, {"value": "Acme", "from": "2020"}))
        # fields without an `identity` flag keep the old rule: the value plus the params that are not free or optional
        self.assertNotEqual(profile_schema.entry_key(relations, {"value": "Ion", "kind": "friend", "name": ""}),
                            profile_schema.entry_key(relations, {"value": "Ion", "kind": "boss", "name": ""}))
        self.assertEqual(profile_schema.entry_key(relations, {"value": "Ion", "kind": "friend", "name": "A"}),
                         profile_schema.entry_key(relations, {"value": "ION", "kind": "friend", "name": "B"}))

    def test_introduced_by_is_a_relation_without_a_kind(self):
        self.live("ion", fn="Ion Rus")
        self.live("ana", "X-GOOSE-INTRODUCED;X-NAME=Ion Rus:ion", "X-GOOSE-INTRODUCED:Some friend of Maria")
        model = self.get("ana")
        self.assertEqual(model["introduced_by"], [{"value": "ion", "name": "Ion Rus"}, {"value": "Some friend of Maria", "name": ""}])
        resolved = model["profile"]["introduced_by"]
        self.assertEqual((resolved[0]["state"], resolved[0]["uid"], resolved[0]["name"], resolved[0]["kind_label"]), ("contact", "ion", "Ion Rus", ""))
        self.assertEqual((resolved[1]["state"], resolved[1]["name"], resolved[1]["kind"]), ("text", "Some friend of Maria", ""))
        saved = self.update("ana", {"introduced_by": [{"value": "ion", "name": "Ion Rus"}]})
        self.assertEqual(saved["introduced_by"], [{"value": "ion", "name": "Ion Rus"}])
        self.rejected("ana", {"introduced_by": [{"value": "x", "kind": "friend"}]})


# --- 5. rank and heatgrid -------------------------------------------------------------------------------------------

class RankTests(Case):
    def test_encoding_and_round_trip(self):
        self.live("ana", "X-GOOSE-TIER:close")
        saved = self.update("ana", {"channel_rank": ["whatsapp", "signal", "email", "!call"]})
        self.assertEqual(saved["channel_rank"], ["whatsapp", "signal", "email", "!call"])
        props = self.props("ana", "x-goose-channels")
        self.assertEqual(props, [("whatsapp,signal,email,!call", {})])       # ONE property (the comma is escaped on the wire)
        self.assertIn("X-GOOSE-CHANNELS:whatsapp\\,signal\\,email\\,!call", self.text("ana"))
        self.assertEqual(self.get("ana")["channel_rank"], ["whatsapp", "signal", "email", "!call"])
        self.assertEqual(self.update("ana", {"channel_rank": []})["channel_rank"], [])
        self.assertNotIn("X-GOOSE-CHANNELS", self.text("ana"))
        self.assertIn("X-GOOSE-TIER:close", self.text("ana"))

    def test_validation(self):
        self.live("ana")
        self.assertEqual(self.update("ana", {"channel_rank": ["WhatsApp", " !Call ", "carrier-pigeon"]})["channel_rank"],
                         ["whatsapp", "!call", "carrier-pigeon"])           # vocab keys, or lenient tokens
        self.assertEqual(self.update("ana", {"channel_rank": ["call", "!call", "email", "email"]})["channel_rank"], ["call", "email"])  # a key once
        for bad in (["not a token"], ["whats,app"], [""], ["!"], "whatsapp", [3], ["a"] * 17):
            self.rejected("ana", {"channel_rank": bad})
        self.assertEqual(self.update("ana", {"channel_rank": None})["channel_rank"], [])

    def test_an_unchanged_line_is_kept_with_its_foreign_params(self):
        self.live("ana", "X-GOOSE-CHANNELS;X-FOREIGN=keep:whatsapp\\,!call")
        self.assertEqual(self.get("ana")["channel_rank"], ["whatsapp", "!call"])
        self.update("ana", {"channel_rank": ["whatsapp", "!call"], "pronouns": "she/her"})
        self.assertEqual(self.props("ana", "x-goose-channels"), [("whatsapp,!call", {"X-FOREIGN": ["keep"]})])
        self.update("ana", {"channel_rank": ["!call", "whatsapp"]})
        self.assertEqual(self.props("ana", "x-goose-channels")[0][0], "!call,whatsapp")

    def test_read_drops_malformed_and_repeated_tokens(self):
        self.live("ana", "X-GOOSE-CHANNELS:WhatsApp\\, \\,not a token\\,!whatsapp\\,signal")
        self.assertEqual(self.get("ana")["channel_rank"], ["whatsapp", "signal"])


class HeatgridTests(Case):
    def test_encoding_is_run_length_over_168_cells(self):
        cells = grid((0, 9, 11, 1), (0, 12, 12, 2), (2, 22, 23, 4), (6, 0, 1, 3))
        text = profile_schema.encode_heatgrid(cells)
        self.assertEqual(text, "u9b3g1u57x2u72o2u22")      # 9+3+1+57+2+72+2+22 = 168 cells
        self.assertEqual(profile_schema.decode_heatgrid(text), cells)
        self.assertEqual(profile_schema.encode_heatgrid([1] * 168), "b168")

    def test_round_trip_and_the_exact_string(self):
        cells = grid((0, 9, 11, 1), (0, 12, 12, 2), (6, 22, 23, 4))
        self.live("ana", "X-GOOSE-TIER:close")
        saved = self.update("ana", {"best_time": cells})
        self.assertEqual(saved["best_time"], cells)
        self.assertEqual(self.props("ana", "x-goose-besttime"), [("u9b3g1u153x2", {})])
        self.assertEqual(profile_schema.decode_heatgrid("u9b3g1u153x2"), cells)
        self.assertEqual(self.get("ana")["best_time"], cells)

    def test_all_zero_is_unknown_and_writes_no_property(self):
        self.live("ana")
        self.assertEqual(self.update("ana", {"best_time": [0] * 168})["best_time"], [])
        self.assertNotIn("X-GOOSE-BESTTIME", self.text("ana"))
        self.update("ana", {"best_time": grid((1, 8, 8, 1))})
        self.assertIn("X-GOOSE-BESTTIME", self.text("ana"))
        self.assertEqual(self.update("ana", {"best_time": []})["best_time"], [])
        self.assertNotIn("X-GOOSE-BESTTIME", self.text("ana"))
        self.assertEqual(profile_schema.encode_heatgrid([0] * 168), "")

    def test_validation(self):
        self.live("ana")
        for bad in ([1] * 167, [1] * 169, [5] + [0] * 167, [-1] + [0] * 167, ["1"] * 168, [True] * 168, "u168", [1.0] * 168, {"0": 1}):
            self.rejected("ana", {"best_time": bad})
        self.assertEqual(self.update("ana", {"best_time": None})["best_time"], [])

    def test_malformed_or_wrong_length_reads_as_empty(self):
        for stored in ("u167", "u169", "", "garbage", "u54b3g8", "u0b168", "z168", "u1x", "168", "u100000b168", "b200"):
            self.assertEqual(profile_schema.decode_heatgrid(stored), [], stored)
        self.live("ana", "X-GOOSE-BESTTIME:u100")
        self.assertEqual(self.get("ana")["best_time"], [])
        self.assertEqual(profile_schema.decode_heatgrid("u168"), [])        # all unset
        self.assertEqual(profile_schema.decode_heatgrid("b168"), [1] * 168)
        self.assertEqual(profile_schema.decode_heatgrid(" U10B158 "), [0] * 10 + [1] * 158)

    def test_an_unchanged_line_is_kept_with_its_foreign_params(self):
        self.live("ana", "X-GOOSE-BESTTIME;X-FOREIGN=keep:u9b3g1u153x2")
        cells = self.get("ana")["best_time"]
        self.assertEqual(len(cells), 168)
        self.update("ana", {"best_time": cells, "pronouns": "he/him"})
        self.assertEqual(self.props("ana", "x-goose-besttime"), [("u9b3g1u153x2", {"X-FOREIGN": ["keep"]})])


# --- 6. custom fields -----------------------------------------------------------------------------------------------

class CustomFieldTests(Case):
    def test_round_trip_and_storage(self):
        self.live("ana", "X-GOOSE-TIER:close")
        fields = [{"name": "Shoe size", "type": "number", "value": "42.5"}, {"name": "Passport expiry", "type": "date", "value": "2031-04"},
                  {"name": "Blog", "type": "url", "value": "https://ana.example/blog?x=1"}, {"name": "Blood type", "type": "enum", "value": "0+"},
                  {"name": "Favourite quote", "type": "text", "value": "To be, or not to be"}]
        saved = self.update("ana", {"custom": fields})
        self.assertEqual(saved["custom"], fields)
        self.assertEqual(self.props("ana", "x-goose-field")[0], ("42.5", {"NAME": ["Shoe size"], "TYPE": ["number"]}))
        self.assertIn("X-GOOSE-FIELD;NAME=Shoe size;TYPE=number:42.5", self.text("ana"))
        self.assertEqual(self.get("ana")["custom"], fields)

    def test_awkward_names_and_values_survive_vobject(self):
        names = ["A,B", "a:b", "a;b", "a, b: c; d", "Ünï cødé", "back\\slash", "it's", "x=y", "semi;colon,comma:colon^caret", "日本語"]
        values = ["v,1;2:3\\4", "Line with : colon", "ok", "", "x" * 512, "a,b,c", "100%", "tab\tinside", "quote ' mark", "é", "end\\"]
        fields = [{"name": name, "type": "text", "value": values[number % len(values)]} for number, name in enumerate(names)]
        self.live("ana")
        self.update("ana", {"custom": fields})
        again = self.get("ana")["custom"]
        self.assertEqual([(f["name"], f["value"].replace("\t", " ")) for f in again],
                         [(f["name"], f["value"].replace("\t", " ")) for f in fields])
        reread = vobject.readOne(self.text("ana"))     # and the serialised text parses back
        self.assertEqual([prop.params["NAME"] for prop in reread.contents["x-goose-field"]], [[name] for name in names])

    def test_an_unchanged_line_keeps_its_foreign_params_and_a_changed_one_is_updated_in_place(self):
        self.live("ana", "X-GOOSE-FIELD;X-FOREIGN=keep;NAME=Shoe size;TYPE=number:42", "X-GOOSE-FIELD;X-FOREIGN=keep2;NAME=Blog;TYPE=url:https://a.example")
        self.update("ana", {"custom": [{"name": "Shoe size", "type": "number", "value": "42"},
                                       {"name": "blog", "type": "url", "value": "https://b.example"}]})
        shoe, blog = self.props("ana", "x-goose-field")
        self.assertEqual(shoe, ("42", {"X-FOREIGN": ["keep"], "NAME": ["Shoe size"], "TYPE": ["number"]}))
        self.assertEqual(blog[0], "https://b.example")
        self.assertEqual(blog[1]["X-FOREIGN"], ["keep2"])

    def test_validation_per_type(self):
        self.live("ana")
        ok = lambda name, kind, value: self.update("ana", {"custom": [{"name": name, "type": kind, "value": value}]})["custom"][0]  # noqa: E731
        self.assertEqual(ok("N", "number", " 12 ")["value"], "12")
        for good in ("-3", "+3.5", ".5", "1e3", "007", "3."):
            self.assertEqual(ok("N", "number", good)["value"], good)
        for bad in ("abc", "nan", "inf", "-inf", "1_000", "1,5", "0x10", "1e999", "--1"):
            self.rejected("ana", {"custom": [{"name": "N", "type": "number", "value": bad}]})
        for good in ("2020", "2020-02", "2020-02-29"):
            self.assertEqual(ok("D", "date", good)["value"], good)
        for bad in ("2020-13", "2021-02-29", "--02-02", "tomorrow", "20-01-2020"):
            self.rejected("ana", {"custom": [{"name": "D", "type": "date", "value": bad}]})
        self.assertEqual(ok("U", "url", "anything at all")["value"], "anything at all")
        self.assertEqual(ok("E", "enum", "x" * 128)["value"], "x" * 128)
        self.rejected("ana", {"custom": [{"name": "E", "type": "enum", "value": "x" * 129}]})
        self.assertEqual(ok("T", "text", "x" * 512)["value"], "x" * 512)
        self.rejected("ana", {"custom": [{"name": "T", "type": "text", "value": "x" * 513}]})
        self.rejected("ana", {"custom": [{"name": "T", "type": "text", "value": "two\nlines"}]})
        self.assertEqual(ok("T", None, "no type given")["type"], "text")
        self.rejected("ana", {"custom": [{"name": "T", "type": "colour", "value": "red"}]})
        self.rejected("ana", {"custom": [{"name": "T", "type": "text", "value": "v", "extra": 1}]})
        self.rejected("ana", {"custom": ["not a dict"]})

    def test_validation_of_names(self):
        self.live("ana")
        self.update("ana", {"custom": [{"name": "n" * 48, "type": "text", "value": ""}]})
        for bad in ("", "   ", "n" * 49, 'has "quote"', "two\nlines", None, 5):
            self.rejected("ana", {"custom": [{"name": bad, "type": "text", "value": ""}]})
        self.rejected("ana", {"custom": [{"name": f"F{number}", "type": "text", "value": ""} for number in range(33)]})

    def test_names_are_unique_case_insensitively_and_the_first_wins(self):
        self.live("ana")
        saved = self.update("ana", {"custom": [{"name": "Shoe size", "type": "number", "value": "42"},
                                               {"name": "SHOE  SIZE", "type": "text", "value": "other"},
                                               {"name": "Blog", "type": "text", "value": ""}]})
        self.assertEqual([(f["name"], f["value"]) for f in saved["custom"]], [("Shoe size", "42"), ("Blog", "")])
        self.live("dup", "X-GOOSE-FIELD;NAME=A;TYPE=text:one", "X-GOOSE-FIELD;NAME=a;TYPE=text:two")
        self.assertEqual([f["value"] for f in self.get("dup")["custom"]], ["one"])

    def test_an_empty_value_is_stored_and_does_not_count_as_filled(self):
        self.live("ana")
        saved = self.update("ana", {"custom": [{"name": "Shoe size", "type": "number", "value": ""}]})
        self.assertEqual(saved["custom"], [{"name": "Shoe size", "type": "number", "value": ""}])
        self.assertIn("NAME=Shoe size", self.text("ana"))
        field = BY["custom"]
        self.assertFalse(profile_schema.is_filled(field, saved))
        self.assertTrue(profile_schema.is_filled(field, {"custom": [{"name": "a", "type": "text", "value": "x"}]}))
        self.assertFalse(field["known"])
        self.assertNotIn("custom", self.get("ana")["profile"]["known"]["keys"])

    def test_a_card_with_a_nameless_field_ignores_it(self):
        self.live("ana", "X-GOOSE-FIELD;TYPE=text:orphan", "X-GOOSE-FIELD;NAME=Real;TYPE=weird:value")
        self.assertEqual(self.get("ana")["custom"], [{"name": "Real", "type": "text", "value": "value"}])


class TemplateTests(Case):
    def op(self, operation, **fields):
        return backend.handle({"op": operation, **fields})

    def test_the_ops(self):
        self.assertEqual(self.op("custom-templates"), {"ok": True, "templates": []})
        saved = self.op("custom-template-save", template={"name": "Shoe size", "type": "number", "placeholder": "EU size"})
        self.assertTrue(saved["ok"], saved)
        self.assertEqual(saved["templates"], [{"name": "Shoe size", "type": "number", "placeholder": "EU size"}])
        self.op("custom-template-save", template={"name": "Blood type", "type": "enum", "options": ["A", "B", "AB", "0", "A"]})
        listed = self.op("custom-templates")["templates"]
        self.assertEqual([item["name"] for item in listed], ["Shoe size", "Blood type"])
        self.assertEqual(listed[1], {"name": "Blood type", "type": "enum", "options": ["A", "B", "AB", "0"]})
        replaced = self.op("custom-template-save", template={"name": "shoe SIZE", "type": "text"})
        self.assertEqual([item["name"] for item in replaced["templates"]], ["shoe SIZE", "Blood type"])   # replaced in place by name
        self.assertEqual(profile_schema.public_schema()["custom_templates"], replaced["templates"])
        self.assertEqual(self.op("custom-templates")["templates"], replaced["templates"])
        deleted = self.op("custom-template-delete", name="BLOOD TYPE")
        self.assertEqual((deleted["ok"], deleted["deleted"], [item["name"] for item in deleted["templates"]]), (True, True, ["shoe SIZE"]))
        again = self.op("custom-template-delete", name="Blood type")
        self.assertEqual((again["ok"], again["deleted"]), (True, False))
        self.assertFalse(self.op("custom-template-delete", name="")["ok"])

    def test_validation(self):
        bad = [{"name": "", "type": "text"}, {"name": "n" * 49, "type": "text"}, {"name": 'q"', "type": "text"}, {"name": "A", "type": "colour"},
               {"name": "A", "type": "text", "options": ["x"]}, {"name": "A", "type": "enum", "options": "x"},
               {"name": "A", "type": "enum", "options": [str(n) for n in range(25)]}, {"name": "A", "type": "enum", "options": [""]},
               {"name": "A", "type": "enum", "options": ["a\nb"]}, {"name": "A", "type": "text", "placeholder": "x" * 129},
               {"name": "A", "type": "text", "extra": 1}, "text", None, []]
        for template in bad:
            reply = self.op("custom-template-save", template=template)
            self.assertFalse(reply["ok"], template)
            self.assertEqual(reply["error"]["code"], "invalid_request")
        self.assertEqual(self.op("custom-templates")["templates"], [])
        self.assertTrue(self.op("custom-template-save", template={"name": "A", "type": "enum", "options": [str(n) for n in range(24)]})["ok"])

    def test_at_most_64_templates(self):
        for number in range(64):
            self.assertTrue(self.op("custom-template-save", template={"name": f"T{number}", "type": "text"})["ok"])
        reply = self.op("custom-template-save", template={"name": "One too many", "type": "text"})
        self.assertFalse(reply["ok"])
        self.assertTrue(self.op("custom-template-save", template={"name": "t5", "type": "number"})["ok"])    # replacing is fine
        self.assertEqual(len(self.op("custom-templates")["templates"]), 64)

    def test_the_write_is_atomic_and_keeps_every_other_config_key(self):
        path = backend.config_path()
        path.parent.mkdir(parents=True)
        original = {"tiers": [{"slug": "x", "name": "X"}], "unsaved_window_days": 9, "something_else": {"deep": [1, 2, {"a": None}]}}
        path.write_text(json.dumps(original), encoding="utf-8")
        self.op("custom-template-save", template={"name": "Blog", "type": "url"})
        stored = json.loads(path.read_text(encoding="utf-8"))
        self.assertEqual({key: stored[key] for key in original}, original)
        self.assertEqual(stored["custom_field_templates"], [{"name": "Blog", "type": "url"}])
        self.assertEqual([item.name for item in path.parent.iterdir()], ["config.json"])      # no temp file left behind
        self.assertEqual(backend.tiers()[0]["slug"], "x")
        self.op("custom-template-delete", name="Blog")
        stored = json.loads(path.read_text(encoding="utf-8"))
        self.assertEqual({key: stored[key] for key in original}, original)
        self.assertEqual(stored["custom_field_templates"], [])

    def test_a_config_that_cannot_be_parsed_is_never_overwritten(self):
        path = backend.config_path()
        path.parent.mkdir(parents=True)
        path.write_text("{not json", encoding="utf-8")
        reply = self.op("custom-template-save", template={"name": "Blog", "type": "url"})
        self.assertFalse(reply["ok"])
        self.assertEqual(path.read_text(encoding="utf-8"), "{not json")
        path.write_text("[1, 2]", encoding="utf-8")
        self.assertFalse(self.op("custom-template-save", template={"name": "Blog", "type": "url"})["ok"])
        self.assertEqual(path.read_text(encoding="utf-8"), "[1, 2]")

    def test_invalid_stored_templates_are_skipped(self):
        path = backend.config_path()
        path.parent.mkdir(parents=True)
        path.write_text(json.dumps({"custom_field_templates": [{"name": "Good", "type": "text"}, {"name": "", "type": "text"}, "junk",
                                                                {"name": "good", "type": "number"}, {"name": "Bad", "type": "nope"}]}),
                        encoding="utf-8")
        self.assertEqual(backend.custom_templates(), [{"name": "Good", "type": "text"}])

    def test_the_cli(self):
        def run(*argv):
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                code = backend.main(list(argv))
            return code, json.loads(out.getvalue())
        self.assertEqual(run("custom-templates"), (0, {"ok": True, "templates": []}))
        code, reply = run("custom-template-save", "--json", '{"template": {"name": "Blog", "type": "url"}}')
        self.assertEqual((code, reply["templates"]), (0, [{"name": "Blog", "type": "url"}]))
        code, reply = run("custom-template-delete", "Blog")
        self.assertEqual((code, reply["deleted"]), (0, True))
        self.assertEqual(run("custom-template-save", "--json", '{"template": {"name": "", "type": "url"}}')[0], 1)


# --- 7. the registry ------------------------------------------------------------------------------------------------

class RegistryTests(Case):
    def test_the_stored_fields_cover_every_non_core_field(self):
        self.assertEqual(profile_schema.STORED_KEYS, [f["key"] for f in profile_schema.FIELDS if not f.get("core")])
        for key in profile_schema.STORED_KEYS:
            self.assertIn(key, backend.EDITABLE_FIELDS)
        self.assertEqual(set(profile_schema.STORED_PROPS), {f["storage"]["prop"].lower() for f in profile_schema.STORED})
        for core in ("nicknames", "photos", "tier", "facts", "birthday"):
            self.assertNotIn(core, profile_schema.STORED_KEYS)
        self.assertEqual(BY["photos"]["model"], "photos")
        self.assertEqual(BY["nicknames"]["model"], "nicknames")

    def test_the_blank_model_has_the_empty_value_of_every_type(self):
        self.live("blank", fn="Blank Person")
        model = self.get("blank")
        for key in profile_schema.STORED_KEYS:
            self.assertEqual(model[key], profile_schema.empty_value(BY[key]), key)
        self.assertEqual(model["photos"], [])
        for key in ("channel_rank", "best_time"):
            self.assertEqual(profile_schema.kind_of(BY[key]), "single-list")
            self.assertTrue(profile_schema.has_list_model(BY[key]))
            self.assertFalse(profile_schema.is_list(BY[key]))
            self.assertEqual(model[key], [])
        self.assertEqual(profile_schema.kind_of(BY["kids"]), "list")
        self.assertEqual(profile_schema.kind_of(BY["trend"]), "single")

    def test_every_vocab_a_field_names_exists(self):
        for field in profile_schema.FIELDS:
            if field.get("vocab"):
                self.assertIn(field["vocab"], profile_schema.VOCAB, field["key"])
            for param in field.get("params", []):
                if isinstance(param.get("options"), str):
                    self.assertIn(param["options"], profile_schema.VOCAB, field["key"])

    def test_all_the_new_fields_round_trip_together_and_leave_foreign_properties_alone(self):
        self.live("ana", "TEL:+40722000111", "X-CUSTOM-FIELD:keep me", "X-ANDROID-CUSTOM:vnd.android.cursor.item/nickname;Anita;1;;;;;;;;;;;;;")
        fields = {"nameday": "--11-30", "birthplace": "Chisinau", "looks": "Tall, round glasses", "nationality": [{"value": "MD"}],
                  "last_seen": "2026-08", "trust": "3", "trend": "steady", "job_since": "2020-02", "industry": "design",
                  "status": "partnered", "living": "alone", "kids": [{"value": "Maria", "year": "2018"}], "pets": [{"value": "Bruno", "species": "dog"}],
                  "diet": ["vegetarian"], "allergies": ["peanuts"], "coffee": "Flat white", "travel": [{"value": "JP", "role": "wish"}],
                  "channel_rank": ["signal", "!call"], "best_time": grid((0, 18, 20, 1)), "peeves": ["hates-calls"], "reply_speed": "day",
                  "circles": ["School"], "memories": ["The Sibiu train"], "skills": ["Figma"], "help": ["Legal"], "ask_about": ["Her trip"],
                  "avoid": ["Her father"], "going_through": ["A move"], "food_likes": ["Ramen"], "sports": ["Climbing"], "books": ["Dune"]}
        saved = self.update("ana", fields)
        for key, value in fields.items():
            self.assertEqual(saved[key], value, key)
        text = self.text("ana")
        self.assertIn("X-CUSTOM-FIELD:keep me", text)
        self.assertIn("vnd.android.cursor.item/nickname", text)
        before = self.text("ana")
        self.update("ana", {key: saved[key] for key in fields})       # saving what was read changes no property line
        self.assertEqual(re.sub(r"REV:\S+", "", self.text("ana")), re.sub(r"REV:\S+", "", before))

    def test_old_data_reads_the_same(self):
        self.live("ana", "X-GOOSE-LANG;X-LEVEL=native:ro", "X-SOCIALPROFILE;TYPE=instagram:ana.p", "X-GOOSE-COUNTRY;TYPE=origin:MD",
                  "X-GOOSE-EDUCATION:BSc", "X-GOOSE-INTEREST:jazz", "X-GOOSE-RELATED;TYPE=sibling;X-NAME=Ion:abc")
        model = self.get("ana")
        self.assertEqual(model["languages"], [{"value": "ro", "level": "native"}])
        self.assertEqual(model["socials"], [{"value": "ana.p", "network": "instagram"}])
        self.assertEqual(model["country"], [{"value": "MD", "role": "origin"}])
        self.assertEqual((model["education"], model["interests"]), (["BSc"], ["jazz"]))
        self.assertEqual(model["relations"], [{"value": "abc", "kind": "sibling", "name": "Ion"}])

    def test_the_public_schema_carries_the_new_pieces(self):
        reply = backend.handle({"op": "profile-schema"})
        self.assertEqual(reply["version"], 2)
        self.assertIn("custom_templates", reply)
        self.assertEqual(reply["known_total"], 64)
        self.assertEqual(profile_schema.known_total(), 64)
        types = {field["type"] for field in reply["fields"]}
        self.assertTrue({"enum", "icon-enum", "level-list", "people-list", "entry-list", "handle-list", "rank", "heatgrid", "custom"} <= types)
        self.assertFalse({"language", "handle"} & types)


class SectionColourTests(unittest.TestCase):
    @staticmethod
    def rgb(colour):
        return tuple(int(colour[position:position + 2], 16) for position in (1, 3, 5))

    def test_no_section_colour_is_a_tier_colour_and_the_sections_are_apart(self):
        source = (LIB / "Tier.js").read_text(encoding="utf-8")
        palette = re.search(r"PALETTE\s*=\s*\[([^\]]+)\]", source).group(1)
        tier_colours = re.findall(r"#[0-9A-Fa-f]{6}", palette)
        self.assertGreaterEqual(len(tier_colours), 5)
        sections = {section["key"]: section["color"] for section in profile_schema.SECTIONS}
        for key, colour in sections.items():
            self.assertRegex(colour, r"^#[0-9A-Fa-f]{6}$", key)
            self.assertNotIn(colour.upper(), [item.upper() for item in tier_colours], key)
        keys = list(sections)
        for first in range(len(keys)):
            for second in range(first + 1, len(keys)):
                a, b = self.rgb(sections[keys[first]]), self.rgb(sections[keys[second]])
                distance = sum((x - y) ** 2 for x, y in zip(a, b)) ** 0.5
                self.assertGreaterEqual(distance, 60, (keys[first], keys[second]))


# --- 8. the Known meter by section ----------------------------------------------------------------------------------

class KnownSectionTests(Case):
    def test_a_blank_profile_is_zero_of_m_and_the_sections_add_up(self):
        self.live("blank", fn="Blank Person")
        known = self.get("blank")["profile"]["known"]
        self.assertEqual((known["n"], known["m"]), (0, profile_schema.known_total()))
        self.assertEqual(set(known["sections"]), {section["key"] for section in profile_schema.SECTIONS})
        self.assertEqual(sum(item["m"] for item in known["sections"].values()), known["m"])
        self.assertEqual(sum(item["n"] for item in known["sections"].values()), 0)
        counted = [field for field in profile_schema.FIELDS if field.get("known")]
        for key, item in known["sections"].items():
            self.assertEqual(item["m"], sum(1 for field in counted if field["section"] == key), key)

    def test_filled_fields_count_in_their_section(self):
        self.live("p", "TEL:+40722000111", "BDAY:1990-01-01", "X-GOOSE-TRUST:4", "X-GOOSE-DIET:vegan", "X-GOOSE-CHANNELS:signal",
                  "X-GOOSE-BESTTIME:u9b3u156", "X-GOOSE-GIFT:Book", "X-GOOSE-KID;X-YEAR=2018:Maria", "X-GOOSE-NAMEDAY:--11-30",
                  "X-GOOSE-FIELD;NAME=Shoe size;TYPE=number:42", "NICKNAME:Pati",
                  "PHOTO;ENCODING=b;TYPE=PNG:" + base64.b64encode(PNG).decode(), fn="Pat Pop")
        known = self.get("p")["profile"]["known"]
        self.assertEqual(set(known["keys"]), {"phones", "birthday", "trust", "diet", "channel_rank", "best_time", "gifts", "kids",
                                              "nameday", "nicknames", "photos"})     # custom is not counted
        self.assertEqual(known["n"], 11)
        sections = known["sections"]
        self.assertEqual({key: sections[key]["n"] for key in sections},
                         {"identity": 4, "relationship": 1, "work": 0, "life": 2, "reach": 3, "notes": 1})
        self.assertEqual(sum(item["n"] for item in sections.values()), known["n"])

    def test_is_filled_for_every_new_type(self):
        filled = profile_schema.is_filled
        self.assertFalse(filled(BY["trend"], {"trend": ""}))
        self.assertTrue(filled(BY["trend"], {"trend": "up"}))
        self.assertFalse(filled(BY["best_time"], {"best_time": []}))
        self.assertFalse(filled(BY["best_time"], {"best_time": [0] * 168}))
        self.assertTrue(filled(BY["best_time"], {"best_time": grid((0, 0, 0, 3))}))
        self.assertTrue(filled(BY["channel_rank"], {"channel_rank": ["!call"]}))
        self.assertFalse(filled(BY["channel_rank"], {"channel_rank": []}))
        self.assertTrue(filled(BY["gifts"], {"gifts": [{"value": "x"}]}))
        self.assertFalse(filled(BY["kids"], {"kids": []}))
        self.assertTrue(filled(BY["diet"], {"diet": ["vegan"]}))
        self.assertTrue(filled(BY["nicknames"], {"nicknames": ["Pati"]}))
        self.assertFalse(filled(BY["nicknames"], {"nicknames": [" "]}))
        self.assertTrue(filled(BY["photos"], {"photos": ["/x/y.jpg"]}))
        self.assertFalse(filled(BY["photos"], {"photos": []}))

    def test_a_business_has_zero_sections(self):
        self.live("biz", "X-GOOSE-KIND:business", "TEL:+40722000111", fn="Acme SRL")
        known = self.get("biz")["profile"]["known"]
        self.assertEqual((known["n"], known["m"]), (0, 0))
        self.assertTrue(all(item == {"n": 0, "m": 0} for item in known["sections"].values()))


# --- 9. merging -----------------------------------------------------------------------------------------------------

class MergeRuleTests(Case):
    def merge(self, *uids):
        reply = backend.handle({"op": "merge-manual", "uids": list(uids)})
        self.assertTrue(reply["ok"], reply)
        return self.get(reply["survivor"]), reply["survivor"]

    def test_lists_union_by_entry_identity_and_the_survivor_wins_the_other_params(self):
        self.live("a", "TEL:+40722000001", "X-GOOSE-KID;X-YEAR=2018:Maria", "X-GOOSE-PET;X-SPECIES=dog:Bruno", "X-GOOSE-TRAVEL;TYPE=visited:DE",
                  "X-GOOSE-NATIONALITY:RO", "X-GOOSE-DIET:vegan", "X-GOOSE-GIFT;TYPE=idea:Book", "X-GOOSE-LEDGER;X-DIR=they_owe:Drill",
                  "X-GOOSE-LOG;TYPE=met;X-DATE=2026-01-01:Coffee", "X-GOOSE-DATE;X-DATE=--06-12:Anniversary",
                  "X-GOOSE-EVENT;TYPE=moved;X-DATE=2024-09:Moved", "X-GOOSE-WORK;X-FROM=2019;X-ROLE=Dev:Acme", "X-GOOSE-MESSENGER;TYPE=signal:ana")
        self.live("b", "TEL:+40722000001", "X-GOOSE-KID;X-YEAR=2019:maria", "X-GOOSE-KID:Tudor", "X-GOOSE-PET;X-SPECIES=cat:Bruno",
                  "X-GOOSE-TRAVEL;TYPE=visited:DE", "X-GOOSE-TRAVEL;TYPE=wish:JP", "X-GOOSE-NATIONALITY:MD", "X-GOOSE-DIET:keto",
                  "X-GOOSE-GIFT;TYPE=bought:Book", "X-GOOSE-GIFT;TYPE=idea:Scarf", "X-GOOSE-LEDGER;X-DIR=i_owe:Drill",
                  "X-GOOSE-LOG;TYPE=met;X-DATE=2026-01-01:Coffee", "X-GOOSE-LOG;TYPE=met;X-DATE=2026-02-01:Coffee",
                  "X-GOOSE-DATE;X-DATE=--06-12:Anniversary", "X-GOOSE-DATE;X-DATE=2020-05-05:Anniversary",
                  "X-GOOSE-EVENT;TYPE=moved;X-DATE=2024-09:Moved", "X-GOOSE-WORK;X-FROM=2019;X-ROLE=Lead:Acme", "X-GOOSE-WORK;X-FROM=2023:Acme",
                  "X-GOOSE-MESSENGER;TYPE=signal:ana", "X-GOOSE-MESSENGER;TYPE=whatsapp:ana")
        merged, survivor = self.merge("a", "b")
        mine = {"a": {"year": "2018", "species": "dog", "status": "idea", "role": "Dev"},
                "b": {"year": "2019", "species": "cat", "status": "bought", "role": "Lead"}}[survivor]
        self.assertEqual([(k["value"].casefold(), k["year"]) for k in merged["kids"]][0], ("maria", mine["year"]))
        self.assertEqual(sorted(k["value"].casefold() for k in merged["kids"]), ["maria", "tudor"])
        self.assertEqual([(p["value"], p["species"]) for p in merged["pets"]], [("Bruno", mine["species"])])
        self.assertEqual({(t["value"], t["role"]) for t in merged["travel"]}, {("DE", "visited"), ("JP", "wish")})
        self.assertEqual({n["value"] for n in merged["nationality"]}, {"RO", "MD"})
        self.assertEqual(set(merged["diet"]), {"vegan", "keto"})
        gifts = {g["value"]: g["status"] for g in merged["gifts"]}
        self.assertEqual(gifts, {"Book": mine["status"], "Scarf": "idea"})          # the status is not identity: one Book, the survivor's
        self.assertEqual(sorted(e["direction"] for e in merged["ledger"]), ["i_owe", "they_owe"])   # the direction is identity
        self.assertEqual(sorted(e["date"] for e in merged["log"]), ["2026-01-01", "2026-02-01"])
        self.assertEqual(sorted(e["date"] for e in merged["important_dates"]), ["--06-12", "2020-05-05"])
        self.assertEqual(len(merged["life_events"]), 1)
        work = {(w["from"], w["role"]) for w in merged["work_history"]}
        self.assertEqual({start for start, _ in work}, {"2019", "2023"})
        self.assertIn(("2019", mine["role"]), work)
        self.assertEqual({(m["network"], m["value"]) for m in merged["messengers"]}, {("signal", "ana"), ("whatsapp", "ana")})

    def test_single_values_fill_when_empty_and_the_survivor_wins_otherwise(self):
        self.live("a", "TEL:+40722000001", "X-GOOSE-TRUST:2", "X-GOOSE-NAMEDAY:--11-30", "X-GOOSE-SINCE:2021-05", "X-GOOSE-LASTSEEN:2026-01",
                  "X-GOOSE-INDUSTRY:tech")
        self.live("b", "TEL:+40722000001", "X-GOOSE-TRUST:5", "X-GOOSE-TREND:up", "X-GOOSE-NAMEDAY:--01-07", "X-GOOSE-SINCE:2019",
                  "X-GOOSE-LASTSEEN:2026-07-02", "X-GOOSE-COFFEE:Flat white", "X-GOOSE-LOOKS:Tall")
        merged, survivor = self.merge("a", "b")
        self.assertEqual(merged["trust"], {"a": "2", "b": "5"}[survivor])
        self.assertEqual(merged["nameday"], {"a": "--11-30", "b": "--01-07"}[survivor])
        self.assertEqual(merged["industry"], "tech")        # b had none: filled from a
        self.assertEqual((merged["trend"], merged["coffee"], merged["looks"]), ("up", "Flat white", "Tall"))   # a had none
        self.assertEqual(merged["since"], "2019")           # earliest
        self.assertEqual(merged["last_seen"], "2026-07-02")  # latest

    def test_rank_and_heatgrid_are_single_and_fill_when_empty(self):
        mine, theirs = grid((0, 9, 10, 1)), grid((3, 18, 20, 2))
        self.live("a", "TEL:+40722000001", "X-GOOSE-CHANNELS:signal\\,!call", "X-GOOSE-BESTTIME:" + profile_schema.encode_heatgrid(mine))
        self.live("b", "TEL:+40722000001", "X-GOOSE-CHANNELS:email\\,whatsapp", "X-GOOSE-BESTTIME:" + profile_schema.encode_heatgrid(theirs))
        merged, survivor = self.merge("a", "b")
        self.assertEqual(merged["channel_rank"], {"a": ["signal", "!call"], "b": ["email", "whatsapp"]}[survivor])
        self.assertEqual(merged["best_time"], {"a": mine, "b": theirs}[survivor])
        self.assertEqual(len(self.props(survivor, "x-goose-channels")), 1)
        self.assertEqual(len(self.props(survivor, "x-goose-besttime")), 1)
        self.live("c", "TEL:+40722000002")
        self.live("d", "TEL:+40722000002", "X-GOOSE-CHANNELS:email", "X-GOOSE-BESTTIME:" + profile_schema.encode_heatgrid(theirs))
        merged, _ = self.merge("c", "d")
        self.assertEqual((merged["channel_rank"], merged["best_time"]), (["email"], theirs))

    def test_custom_fields_union_by_name_and_the_survivor_value_wins(self):
        self.live("a", "TEL:+40722000001", "X-GOOSE-FIELD;NAME=Shoe size;TYPE=number:42", "X-GOOSE-FIELD;NAME=Blog;TYPE=url:")
        self.live("b", "TEL:+40722000001", "X-GOOSE-FIELD;NAME=shoe SIZE;TYPE=number:44", "X-GOOSE-FIELD;NAME=blog;TYPE=url:https://x.example",
                  "X-GOOSE-FIELD;NAME=Blood type;TYPE=enum:0+")
        merged, survivor = self.merge("a", "b")
        values = {field["name"].casefold(): field["value"] for field in merged["custom"]}
        self.assertEqual(values["shoe size"], {"a": "42", "b": "44"}[survivor])
        self.assertEqual(values["blog"], "https://x.example")      # the survivor's value is empty here: filled
        self.assertEqual(values["blood type"], "0+")
        self.assertEqual(len(merged["custom"]), 3)

    def test_relations_to_the_merged_cards_are_dropped_for_introduced_by_too(self):
        self.live("ion", "TEL:+40722000003", fn="Ion Rus")
        self.live("ion2", "TEL:+40722000003", fn="Ion Rus")
        self.live("ana", "X-GOOSE-INTRODUCED;X-NAME=Ion Rus:ion", "X-GOOSE-INTRODUCED:Maria", "X-GOOSE-RELATED;TYPE=friend:ion2", fn="Ana Pop")
        merged, survivor = self.merge("ion", "ion2")
        self.assertEqual(survivor in ("ion", "ion2"), True)
        # a relation from ANOTHER card to a merged contact keeps pointing (it follows X-GOOSE-MERGED-UID)
        self.assertEqual(self.get("ana")["introduced_by"][0]["value"], "ion")
        self.live("x", "TEL:+40722000009", "X-GOOSE-INTRODUCED:y", "X-GOOSE-RELATED;TYPE=friend:y", fn="Xia Wu")
        self.live("y", "TEL:+40722000009", fn="Xia Wu")
        merged, survivor = self.merge("x", "y")
        self.assertEqual(merged["introduced_by"], [])
        self.assertEqual(merged["relations"], [])

    def test_merge_values_directly(self):
        merge_values = profile_schema.merge_values
        self.assertEqual(merge_values(BY["trend"], ["", "up", "down"]), "up")
        self.assertEqual(merge_values(BY["channel_rank"], [[], ["a"], ["b"]]), ["a"])
        self.assertEqual(merge_values(BY["best_time"], [[], [], []]), [])
        self.assertEqual(merge_values(BY["diet"], [["vegan"], ["keto", "vegan"]]), ["vegan", "keto"])
        entries = [[{"name": "A", "type": "text", "value": ""}], [{"name": "a", "type": "number", "value": "3"}, {"name": "B", "type": "text", "value": "x"}]]
        self.assertEqual(merge_values(BY["custom"], entries), [{"name": "A", "type": "number", "value": "3"}, {"name": "B", "type": "text", "value": "x"}])


# --- 10. name days --------------------------------------------------------------------------------------------------

class NameDayTableTests(unittest.TestCase):
    def test_every_table_name_resolves_and_every_date_is_real(self):
        self.assertGreaterEqual(len(nameday.INDEX), 150)
        for canonical, (orthodox, catholic, variants) in nameday.TABLE.items():
            found = nameday.suggest(canonical)
            self.assertTrue(found, canonical)
            self.assertEqual({entry["name"] for entry in found}, {canonical}, canonical)
            for word in variants.split():
                self.assertEqual(nameday.canonical_names(word), [canonical], (canonical, word))
                self.assertEqual(nameday.suggest(word), found, word)
            for entry in found:
                self.assertRegex(entry["date"], r"^--\d\d-\d\d$")
                datetime.date(2000, int(entry["date"][2:4]), int(entry["date"][5:7]))
                self.assertIn(entry["calendar"], ("orthodox", "catholic"))
            self.assertEqual(len({(e["date"], e["calendar"]) for e in found}), len(found), canonical)    # deduped
        for day in re.findall(r"\d\d-\d\d", " ".join(f"{o} {c}" for o, c, _ in nameday.TABLE.values())):
            datetime.date(2000, int(day[:2]), int(day[3:]))

    def test_variants_belong_to_one_name_only(self):
        self.assertTrue(all(len(names) == 1 for names in nameday.INDEX.values()), {k: v for k, v in nameday.INDEX.items() if len(v) > 1})

    def test_known_dates(self):
        def days(name, calendar=None):
            return sorted(e["date"][2:] for e in nameday.suggest(name) if calendar in (None, e["calendar"]))
        self.assertEqual(days("Andrei"), ["11-30", "11-30"])
        self.assertEqual(days("Ion", "orthodox"), ["01-07", "06-24"])
        self.assertEqual(days("Ioan", "orthodox"), ["01-07", "06-24"])
        self.assertEqual(days("Vasile", "orthodox"), ["01-01"])
        self.assertEqual(days("Vasile", "catholic"), ["01-02"])
        self.assertEqual(days("Gheorghe"), ["04-23", "04-23"])
        self.assertEqual(days("Maria", "orthodox"), ["08-15", "09-08"])
        self.assertEqual(days("Mihai", "orthodox"), ["11-08"])
        self.assertEqual(days("Mihai", "catholic"), ["09-29"])
        self.assertEqual(days("Constantin"), ["05-21"])
        self.assertEqual(days("Elena", "orthodox"), ["05-21"])
        self.assertEqual(days("Elena", "catholic"), ["08-18"])
        self.assertEqual(days("Nicolae"), ["12-06", "12-06"])
        self.assertEqual(days("Stefan", "orthodox"), ["12-27"])
        self.assertEqual(days("Ștefan", "catholic"), ["12-26"])
        self.assertEqual(days("Ana", "orthodox"), ["07-25", "12-09"])
        self.assertEqual(days("Ana", "catholic"), ["07-26"])
        self.assertEqual(days("Dumitru"), ["10-26"])
        self.assertEqual(nameday.suggest("Andrei")[0], {"date": "--11-30", "calendar": "orthodox", "name": "Andrei"})

    def test_variants_from_other_languages(self):
        for names, canonical in ((("Ionuț", "John", "Johannes", "Jan", "Ioan", "Ionel"), "Ion"), (("Mary", "Marie", "Mara", "Mariana", "Marian"), "Maria"),
                                 (("Michael", "Michel", "Miguel", "Mihail"), "Mihai"), (("Helen", "Helena", "Ileana"), "Elena"),
                                 (("Stefan", "Stephen", "Steve", "Ștefan"), "Ștefan"), (("Alexander", "Alex", "Sandu"), "Alexandru"),
                                 (("Andrew", "Andreas", "Andreea"), "Andrei"), (("Gabriela", "Gabi"), "Gabriel"),
                                 (("George", "Georgeta", "Gigel"), "Gheorghe"), (("Basil", "Vasilică"), "Vasile")):
            for name in names:
                self.assertEqual({e["name"] for e in nameday.suggest(name)}, {canonical}, name)

    def test_case_diacritics_and_hyphens_are_folded(self):
        self.assertEqual(nameday.suggest("ȘTEFAN"), nameday.suggest("stefan"))
        self.assertEqual(nameday.suggest("Ștefan"), nameday.suggest("Ştefan"))      # comma below and cedilla
        self.assertEqual(nameday.suggest("MIHĂIȚĂ"), nameday.suggest("mihaita"))
        self.assertEqual(nameday.suggest("Ionuț"), nameday.suggest("IONUT"))
        self.assertEqual(nameday.suggest("  andrei  "), nameday.suggest("Andrei"))
        self.assertEqual(nameday.suggest("Ana-Maria"), nameday.suggest("ana maria"))
        self.assertEqual(nameday.fold("Î-nălțarea  Ă"), "i nalțarea a".replace("ț", "t"))

    def test_compound_and_first_word_matching(self):
        both = nameday.suggest("Ana-Maria")
        self.assertEqual({e["name"] for e in both}, {"Ana", "Maria"})
        self.assertEqual({e["name"] for e in nameday.suggest("Andrei Cătălin")}, {"Andrei"})      # the first word
        self.assertEqual({e["name"] for e in nameday.suggest("Ion-Marian")}, {"Ion"})
        self.assertEqual(nameday.suggest("Andrei", "Popescu"), nameday.suggest("Andrei"))        # the family name plays no part
        self.assertEqual(nameday.suggest("Popescu Andrei"), [])                                    # only the first word counts

    def test_unknown_and_left_out_names_give_nothing(self):
        for name in ("", "   ", "Xyzzy", "Dora", "Zorg", "Cristian", "Christian", "Radu", "Bogdan", "Sorin", None):
            self.assertEqual(nameday.suggest(name), [], name)
        for name in nameday.UNCERTAIN:
            self.assertEqual(nameday.suggest(name), [], name)

    def test_labels(self):
        first = nameday.suggest("Andrei")[0]
        self.assertEqual(nameday.label(first), "30 Nov · St Andrei (Orthodox)")
        self.assertEqual(nameday.label({"date": "--06-24", "calendar": "orthodox+catholic", "name": "Ion"}), "24 Jun · St Ion (Orthodox and Catholic)")
        self.assertEqual(nameday.label({"date": "--01-02", "calendar": "catholic", "name": "Vasile"}), "2 Jan · St Vasile (Catholic)")


class NameDaySuggestionTests(Case):
    def scan(self):
        return profiles.scan(self.store)

    def rows(self, **where):
        with sqlite3.connect(profiles.triage.db_path()) as db:
            db.row_factory = sqlite3.Row
            found = [dict(row) for row in db.execute("SELECT * FROM profile_suggestions ORDER BY id")]
        return [row for row in found if all(row[key] == value for key, value in where.items())]

    def listed(self, uid):
        return backend.handle({"op": "profile-suggestions", "uid": uid})["suggestions"]

    def apply(self, *items):
        return backend.handle({"op": "profile-apply", "items": list(items)})

    def test_a_name_day_is_suggested_from_the_given_name_with_a_readable_source(self):
        self.live("andrei", "N:Rus;Andrei;;;", fn="Andrei Rus")
        self.live("ion", "N:Pop;Ion;;;", fn="Ion Pop")
        self.live("none", fn="Dora Pop")
        items = self.listed("andrei")
        self.assertEqual(len(items), 1)
        item = items[0]
        self.assertEqual((item["field"], item["value"], item["source"], item["confidence"], item["confident"]),
                         ("nameday", "--11-30", "name:orthodox+catholic", 0.6, False))      # the same day in both calendars: one suggestion
        self.assertEqual((item["field_label"], item["label"]), ("Name day", "30 Nov"))
        self.assertIn("Romanian Orthodox calendar", item["source_label"])
        self.assertIn("Catholic calendar", item["source_label"])
        self.assertIn("Andrei", item["source_label"])
        self.assertEqual(item["origin"], "profile")
        by_value = {i["value"]: i for i in self.listed("ion")}
        self.assertEqual(set(by_value), {"--01-07", "--06-24"})
        self.assertEqual(by_value["--01-07"]["source"], "name:orthodox")
        self.assertEqual(by_value["--06-24"]["source"], "name:orthodox+catholic")
        self.assertEqual(by_value["--01-07"]["source_label"], "Romanian Orthodox calendar, Ion")
        self.assertEqual(self.listed("none"), [])

    def test_the_profile_block_carries_it_and_nothing_is_ever_saved_on_its_own(self):
        self.live("andrei", "N:Rus;Andrei;;;", fn="Andrei Rus")
        model = self.get("andrei")
        self.assertEqual([i["field"] for i in model["profile"]["suggestions"]], ["nameday"])
        self.assertEqual(model["nameday"], "")
        self.scan()
        backend.handle({"op": "profile-suggestions"})
        self.assertNotIn("X-GOOSE-NAMEDAY", self.text("andrei"))
        self.assertEqual(self.get("andrei")["nameday"], "")

    def test_name_days_do_not_flood_the_cross_contact_list_or_the_counters(self):
        for number, name in enumerate(("Andrei", "Ion", "Maria", "Elena", "Mihai")):
            self.live(f"p{number}", f"N:Test;{name};;;", fn=f"{name} Test")
        self.live("ro", "TEL;TYPE=CELL:+40 722 000 111", "N:Person;Dora;;;", fn="Dora Person")
        total = self.scan()
        self.assertEqual((total["people"], total["added"], total["pending"]), (6, 1, 1))     # only the country counts
        self.assertGreater(len(self.rows(field="nameday", status="pending")), 5)              # the rows exist (the profile view shows them)
        everyone = backend.handle({"op": "profile-suggestions"})
        self.assertEqual((everyone["count"], everyone["confident"]), (1, 0))
        self.assertEqual([group["uid"] for group in everyone["groups"]], ["ro"])
        self.assertEqual(self.scan()["added"], 0)

    def test_it_is_below_confident_so_accept_all_confident_never_picks_it(self):
        self.assertLess(profiles.NAMEDAY_CONFIDENCE, profiles.CONFIDENT)
        self.live("andrei", "N:Rus;Andrei;;;", fn="Andrei Rus")
        self.scan()
        self.assertEqual(self.rows(field="nameday")[0]["confidence"], 0.6)
        self.assertFalse(any(i["confident"] for i in self.listed("andrei")))

    def test_accepting_writes_the_name_day_and_settles_the_row(self):
        self.live("ion", "N:Pop;Ion;;;", "X-GOOSE-TIER:close", fn="Ion Pop")
        by_value = {i["value"]: i["id"] for i in self.listed("ion")}
        reply = self.apply({"id": by_value["--01-07"], "accept": True})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual((reply["accepted"], reply["written"], reply["skipped"], reply["failed"]), ([by_value["--01-07"]], ["ion"], [], []))
        self.assertEqual([item["into"] for item in reply["applied"]], ["NAMEDAY"])
        self.assertIn("X-GOOSE-NAMEDAY:--01-07", self.text("ion"))
        self.assertIn("X-GOOSE-TIER:close", self.text("ion"))
        self.assertEqual(self.get("ion")["nameday"], "--01-07")
        self.assertEqual(self.listed("ion"), [])               # the other day is no longer offered once one is set
        self.assertEqual([row["status"] for row in self.rows(field="nameday", status="accepted")], ["accepted"])

    def test_a_second_accepted_day_is_unchanged_when_one_is_already_set(self):
        self.live("ion", "N:Pop;Ion;;;", fn="Ion Pop")
        by_value = {i["value"]: i["id"] for i in self.listed("ion")}
        reply = self.apply({"id": by_value["--01-07"], "accept": True}, {"id": by_value["--06-24"], "accept": True})
        self.assertEqual(sorted(item["into"] for item in reply["applied"]), ["NAMEDAY", "unchanged"])
        self.assertEqual(self.get("ion")["nameday"], "--01-07")           # the first accepted wins
        self.assertEqual(len(self.props("ion", "x-goose-nameday")), 1)

    def test_dismissed_stays_dismissed(self):
        self.live("andrei", "N:Rus;Andrei;;;", fn="Andrei Rus")
        identifier = self.listed("andrei")[0]["id"]
        reply = self.apply({"id": identifier, "dismiss": True})
        self.assertEqual((reply["dismissed"], reply["written"], reply["snapshot"]), ([identifier], [], None))
        self.assertEqual(self.listed("andrei"), [])
        self.scan()
        self.assertEqual(self.listed("andrei"), [])
        self.assertEqual([row["status"] for row in self.rows(field="nameday")], ["dismissed"])

    def test_a_saved_name_day_removes_the_pending_suggestion_and_a_new_given_name_replaces_it(self):
        self.live("ion", "N:Pop;Ion;;;", fn="Ion Pop")
        self.assertEqual(len(self.listed("ion")), 2)
        self.update("ion", {"nameday": "--03-03"})
        self.assertEqual(self.listed("ion"), [])
        self.assertEqual(self.rows(field="nameday", status="pending"), [])
        self.live("v", "N:Rus;Vasile;;;", fn="Vasile Rus")
        self.assertEqual({i["value"] for i in self.listed("v")}, {"--01-01", "--01-02"})
        self.update("v", {"n": {"given": "Andrei", "family": "Rus", "additional": "", "prefix": "", "suffix": ""}})
        self.assertEqual({i["value"] for i in self.listed("v")}, {"--11-30"})

    def test_a_suggestion_is_stale_when_the_card_changed_under_it(self):
        self.live("andrei", "N:Rus;Andrei;;;", fn="Andrei Rus")
        identifier = self.listed("andrei")[0]["id"]
        (self.store.vdir / "andrei.vcf").write_text(card_text("andrei", "N:Rus;Andrei;;;", "NOTE:changed", fn="Andrei Rus").replace("20260101", "20260202"),
                                                    encoding="utf-8")
        reply = self.apply({"id": identifier, "accept": True})
        self.assertEqual(reply["skipped"], [{"id": identifier, "reason": "stale"}])
        self.assertNotIn("X-GOOSE-NAMEDAY", self.text("andrei"))
        self.assertEqual([i["value"] for i in self.listed("andrei")], ["--11-30"])    # recomputed against the new revision

    def test_businesses_and_titled_names(self):
        self.live("biz", "X-GOOSE-KIND:business", "N:;Andrei;;;", fn="Andrei SRL")
        self.assertEqual(self.get("biz")["profile"]["suggestions"], [])
        self.live("dr", "N:Rus;Andrei;;Dr.;", fn="Dr. Andrei Rus")
        self.assertEqual([i["value"] for i in self.listed("dr")], ["--11-30"])
        self.live("fn", fn="Prof. Dr. Gheorghe Ionescu")        # no N: the given name is split from FN without the titles
        self.assertEqual([i["value"] for i in self.listed("fn")], ["--04-23"])


# --- 11. photos -----------------------------------------------------------------------------------------------------

class PhotoTests(Case):
    def picture(self, name, data):
        path = self.tmp / name
        path.write_bytes(data)
        return str(path)

    def add(self, uid, path, **extra):
        return backend.handle({"op": "photo-add", "uid": uid, "path": path, **extra})

    def remove(self, uid, index, **extra):
        return backend.handle({"op": "photo-remove", "uid": uid, "index": index, **extra})

    def cached(self, uid):
        return sorted(path.name for path in (backend.state_dir() / "photos").glob(f"{uid}.*"))

    def test_add_appends_an_embedded_photo_through_the_conflict_aware_edit(self):
        self.live("ana", "X-GOOSE-TIER:close")
        before = self.get("ana")
        reply = self.add("ana", self.picture("one.png", PNG), expected=before["expected"])
        self.assertTrue(reply["ok"], reply)
        contact = reply["contact"]
        self.assertEqual(len(contact["photos"]), 1)
        self.assertEqual(contact["photo"], contact["photos"][0])
        self.assertEqual(Path(contact["photo"]).read_bytes(), PNG)
        self.assertEqual(Path(contact["photo"]).name, "ana.png")
        self.assertNotEqual(contact["rev"], before["rev"])                         # REV bumped
        props = self.props("ana", "photo")
        self.assertEqual(props[0][1], {"ENCODING": ["b"], "TYPE": ["PNG"]})
        self.assertEqual(props[0][0], PNG)
        self.assertIn("PHOTO;ENCODING=b;TYPE=PNG:", self.text("ana"))
        self.assertIn("X-GOOSE-TIER:close", self.text("ana"))
        self.assertEqual(self.get("ana")["photos"], contact["photos"])
        second = self.add("ana", self.picture("two.jpg", JPEG))["contact"]
        self.assertEqual([Path(p).name for p in second["photos"]], ["ana.png", "ana.1.jpg"])
        self.assertEqual(second["photo"], second["photos"][0])                    # `photo` stays the first
        for kind, data, extension in (("gif", GIF, "gif"), ("webp", WEBP, "webp"), ("bmp", BMP, "bmp")):
            result = self.add("ana", self.picture(f"x.{kind}", data))
            self.assertTrue(result["ok"], (kind, result))
            self.assertEqual(Path(result["contact"]["photos"][-1]).suffix, "." + extension)
        self.assertEqual(len(self.get("ana")["photos"]), 5)
        self.assertEqual([hashlib.sha256(Path(p).read_bytes()).hexdigest() for p in self.get("ana")["photos"]][:2],
                         [hashlib.sha256(PNG).hexdigest(), hashlib.sha256(JPEG).hexdigest()])

    def test_only_images_by_magic_bytes_and_within_the_size_limit(self):
        self.live("ana")
        for name, data in (("fake.jpg", b"<html>not an image</html>"), ("empty.png", b""), ("text.gif", b"GIF"), ("riff.webp", b"RIFF0000WAVEdata")):
            reply = self.add("ana", self.picture(name, data))
            self.assertFalse(reply["ok"], name)
            self.assertEqual(reply["error"]["code"], "invalid_request")
        with mock.patch.object(backend, "MAX_PHOTO_BYTES", len(PNG) - 1):
            self.assertFalse(self.add("ana", self.picture("big.png", PNG))["ok"])
        with mock.patch.object(backend, "MAX_PHOTO_BYTES", len(PNG)):
            self.assertTrue(self.add("ana", self.picture("fits.png", PNG))["ok"])
        for bad in (str(self.tmp), str(self.tmp / "missing.png"), "", None, 5, "bad\0path"):
            self.assertFalse(self.add("ana", bad)["ok"], bad)
        self.assertFalse(self.add("nobody", self.picture("p.png", PNG))["ok"])
        self.assertEqual(self.add("nobody", self.picture("p.png", PNG))["error"]["code"], "not_found")
        self.assertEqual(len(self.props("ana", "photo")), 1)

    def test_a_stale_expected_becomes_a_conflict_copy(self):
        self.live("ana")
        before = self.get("ana")
        self.update("ana", {"pronouns": "she/her"})
        reply = self.add("ana", self.picture("one.png", PNG), expected=before["expected"])
        self.assertFalse(reply["ok"])
        self.assertEqual(reply["error"]["code"], "conflict")
        self.assertEqual(self.props("ana", "photo"), [])
        self.assertTrue(list(self.store.vdir.glob("ana.vcf.conflict-*")))

    def test_remove_by_index_cleans_the_cache(self):
        self.live("ana")
        for name, data in (("a.png", PNG), ("b.jpg", JPEG), ("c.gif", GIF)):
            self.add("ana", self.picture(name, data))
        self.assertEqual(self.cached("ana"), ["ana.1.jpg", "ana.2.gif", "ana.png"])
        reply = self.remove("ana", 1)
        self.assertTrue(reply["ok"], reply)
        self.assertEqual([Path(p).name for p in reply["contact"]["photos"]], ["ana.png", "ana.1.gif"])
        self.assertEqual(self.cached("ana"), ["ana.1.gif", "ana.png"])           # the stale cache file is gone
        self.assertEqual(self.get("ana")["photos"], reply["contact"]["photos"])
        reply = self.remove("ana", 0)
        self.assertEqual([Path(p).name for p in reply["contact"]["photos"]], ["ana.gif"])
        self.assertEqual(reply["contact"]["photo"], reply["contact"]["photos"][0])
        self.assertEqual(Path(reply["contact"]["photo"]).read_bytes(), GIF)
        self.assertEqual(self.cached("ana"), ["ana.gif"])
        reply = self.remove("ana", 0)
        self.assertEqual((reply["contact"]["photos"], reply["contact"]["photo"]), ([], ""))
        self.assertEqual(self.cached("ana"), [])
        self.assertNotIn("PHOTO", self.text("ana"))

    def test_remove_validates_the_index_and_honours_expected(self):
        self.live("ana")
        self.add("ana", self.picture("a.png", PNG))
        for bad in (1, -1, "0", None, 0.0, True):
            reply = self.remove("ana", bad)
            self.assertFalse(reply["ok"], bad)
            self.assertEqual(reply["error"]["code"], "invalid_request")
        before = self.get("ana")["expected"]
        self.update("ana", {"pronouns": "x"})
        self.assertEqual(self.remove("ana", 0, expected=before)["error"]["code"], "conflict")
        self.assertEqual(len(self.get("ana")["photos"]), 1)
        self.assertFalse(self.remove("nobody", 0)["ok"])

    def test_remote_and_broken_photos_are_ignored_and_the_index_counts_the_usable_ones(self):
        encoded = base64.b64encode(PNG).decode()
        self.live("ana", "PHOTO;VALUE=uri:https://example.invalid/a.png", f"PHOTO;ENCODING=b;TYPE=PNG:{encoded}",
                  "PHOTO;ENCODING=b;TYPE=JPEG:", f"PHOTO;ENCODING=b;TYPE=GIF:{base64.b64encode(GIF).decode()}")
        model = self.get("ana")
        self.assertEqual(model["photo"], "")                                      # the first PHOTO is remote: no `photo`, as before
        self.assertEqual([Path(p).name for p in model["photos"]], ["ana.1.png", "ana.3.gif"])
        reply = self.remove("ana", 0)
        self.assertEqual([Path(p).name for p in reply["contact"]["photos"]], ["ana.2.gif"])
        self.assertEqual(len(self.props("ana", "photo")), 3)                      # the remote and the broken one were not touched
        self.assertEqual(len(reply["contact"]["photos"]), 1)

    def test_a_photo_over_the_limit_is_not_listed(self):
        encoded = base64.b64encode(PNG).decode()
        self.live("ana", f"PHOTO;ENCODING=b;TYPE=PNG:{encoded}")
        with mock.patch.object(backend, "MAX_PHOTO_BYTES", len(PNG) - 1):
            model = self.get("ana")
        self.assertEqual((model["photo"], model["photos"]), ("", []))

    def test_extra_photos_of_a_card_are_cached_and_stale_files_cleaned(self):
        encoded = base64.b64encode(PNG).decode()
        self.live("ana", f"PHOTO;ENCODING=b;TYPE=PNG:{encoded}", f"PHOTO;ENCODING=b;TYPE=PNG:{encoded}")
        self.assertEqual(len(self.get("ana")["photos"]), 2)
        self.assertEqual(self.cached("ana"), ["ana.1.png", "ana.png"])
        stale = backend.state_dir() / "photos" / "ana.7.jpg"
        stale.write_bytes(b"old")
        other = backend.state_dir() / "photos" / "bob.7.jpg"
        other.write_bytes(b"other")
        self.get("ana")
        self.assertFalse(stale.exists())
        self.assertTrue(other.exists())                                           # only this card's cache files
        self.assertEqual(self.cached("ana"), ["ana.1.png", "ana.png"])

    def test_the_list_row_is_unchanged(self):
        self.live("ana")
        self.add("ana", self.picture("a.png", PNG))
        row = next(item for item in backend.handle({"op": "list"})["contacts"] if item["uid"] == "ana")
        self.assertTrue(row["has_photo"])
        self.assertNotIn("photos", row)

    def test_the_cli(self):
        self.live("ana")
        picture = self.picture("a.png", PNG)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = backend.main(["photo-add", "ana", picture])
        self.assertEqual(code, 0)
        self.assertEqual(len(json.loads(out.getvalue())["contact"]["photos"]), 1)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = backend.main(["photo-remove", "ana", "0"])
        self.assertEqual((code, json.loads(out.getvalue())["contact"]["photos"]), (0, []))


# --- 12. the API's full contact -------------------------------------------------------------------------------------

class EntryTests(Case):
    FIELDS = {"nameday": "--11-30", "trust": "4", "kids": [{"value": "Maria", "year": "2018"}], "channel_rank": ["signal", "!call"],
              "best_time": grid((0, 9, 11, 1)), "custom": [{"name": "Shoe size", "type": "number", "value": "42"}],
              "gifts": [{"value": "Book", "status": "bought", "date": "", "price": "", "occasion": ""}], "diet": ["vegan"],
              "nationality": [{"value": "RO"}], "introduced_by": [{"value": "Ion", "name": ""}]}

    def test_build_entry_carries_every_stored_key_and_the_photo_hashes(self):
        self.live("ana", "TEL:+40722000111", f"PHOTO;ENCODING=b;TYPE=PNG:{base64.b64encode(PNG).decode()}",
                  f"PHOTO;ENCODING=b;TYPE=JPEG:{base64.b64encode(JPEG).decode()}")
        self.update("ana", self.FIELDS)
        entry = api.build_entry(self.store.read_card(self.store.path("ana")), "ana")
        full = entry["full"]
        for key in profile_schema.STORED_KEYS:
            self.assertIn(key, full, key)
        for key, value in self.FIELDS.items():
            self.assertEqual(full[key], value, key)
        self.assertEqual(full["photo_hashes"], [hashlib.sha256(PNG).hexdigest(), hashlib.sha256(JPEG).hexdigest()])
        self.assertEqual(entry["summary"]["photo_hash"], hashlib.sha256(PNG).hexdigest())
        for key in ("nicknames", "name_parts", "phone_entries", "rev", "kind", "tier"):
            self.assertIn(key, full)
        self.assertNotIn("photos", full)             # cache paths of this machine are not part of the entry


class QmlCoverageTests(unittest.TestCase):
    """The views are generated from the registry: every field type has an editor, every vocabulary icon resolves, and the
    profile panels the registry names exist (static checks on the QML text; the renders are checked by hand)."""

    LIB = Path(__file__).resolve().parent

    def test_every_registry_type_has_an_editor(self):
        editor = (self.LIB / "FieldEditor.qml").read_text(encoding="utf-8")
        cased = set(re.findall(r'case "([a-z-]+)"', editor))
        core = {"tier", "address", "typedlist", "facts", "photos"}
        for field in profile_schema.FIELDS:
            if field.get("core") and field["type"] in core:
                continue
            if field["type"] in ("text", "multiline"):
                continue
            self.assertIn(field["type"], cased, field["key"])

    def test_every_panel_a_field_names_is_drawn(self):
        pane = (self.LIB / "ContactDetailPane.qml").read_text(encoding="utf-8")
        hero = {"hero", "vitals", "facts", "note"}
        for panel in {field.get("panel") for field in profile_schema.FIELDS if field.get("panel")} - hero:
            self.assertIn(f'panelKey: "{panel}"', pane, panel)

    def test_vocabulary_icons_exist(self):
        icons = (self.LIB / "PersonIcons.js").read_text(encoding="utf-8")
        mine = set(re.findall(r'^\s{4}"([a-z0-9-]+)": "', icons, re.M))
        lucide = set(re.findall(r'"([a-z0-9-]+)":"<svg', (self.LIB / "GooseIconData.js").read_text(encoding="utf-8")))
        lucide_names = (self.LIB / "LucideIcons.js").read_text(encoding="utf-8")
        for name, entries in profile_schema.VOCAB.items():
            for entry in entries:
                icon = entry.get("icon")
                if icon:
                    self.assertTrue(icon in mine or icon in lucide or f'"{icon}"' in lucide_names, f"{name}.{entry['key']} icon {icon}")


if __name__ == "__main__":
    unittest.main()
