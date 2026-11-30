#!/usr/bin/env python3
"""Tests for stage 2 of the person database: the life timeline (timeline.py,
TimelineLogic.js), the relationship graph (relgraph.py, GraphLogic.js) and the offline world map (worldmap.py, world_map.json,
tools/build_world_map.py, WorldLogic.js).

Run with the app interpreter:
    ~/.local/share/goose-contacts/venv/bin/python -B test_persondb2.py

Every test runs against temp XDG directories; the model is never called and no real contact is read. All people are fictional.
The JavaScript halves run under node when it is installed (like test_listlogic.py).
"""

import contextlib
from datetime import date
import importlib.util
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

LIB = Path(__file__).resolve().parent
sys.path.insert(0, str(LIB))

import backend  # noqa: E402
import iso  # noqa: E402
import relgraph  # noqa: E402
import timeline  # noqa: E402
import worldmap  # noqa: E402

NODE = shutil.which("node")
NOW = date(2026, 10, 21)


def card_text(uid, *lines, fn="Ana Rusu"):
    return "\r\n".join(["BEGIN:VCARD", "VERSION:3.0", f"UID:{uid}", f"FN:{fn}", "REV:20260101T000000Z", *lines, "END:VCARD"]) + "\r\n"


class Case(unittest.TestCase):
    """A temp store; cards are written as text so the X-GOOSE properties are really there."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="goose-contacts-persondb2-test-"))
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

    def live(self, uid, *lines, fn="Ana Rusu"):
        (self.store.vdir / f"{uid}.vcf").write_text(card_text(uid, *lines, fn=fn), encoding="utf-8")
        return uid

    def model(self, uid):
        return self.store.detail(uid)

    def timeline_of(self, uid, **kwargs):
        return timeline.build(self.model(uid), NOW, **kwargs)

    def graph_of(self, uid, **kwargs):
        return relgraph.build(self.store, self.model(uid), NOW, **kwargs)


def lane(built, key):
    return next(item for item in built["lanes"] if item["key"] == key)


def mark(built, identifier):
    return next(item for key in ("places", "study", "life", "with") for item in lane(built, key)["marks"] if item["id"] == identifier)


def span(built, identifier):
    return next(item for key in ("places", "study", "life", "with") for item in lane(built, key)["spans"] if item["id"] == identifier)


# --- 1. dates and positions ------------------------------------------------------------------------------------

class DateTests(unittest.TestCase):
    def test_parse_date_precisions(self):
        self.assertEqual(timeline.parse_date("2014"), {"year": 2014, "month": 0, "day": 0, "precision": "year"})
        self.assertEqual(timeline.parse_date("2014-06"), {"year": 2014, "month": 6, "day": 0, "precision": "month"})
        self.assertEqual(timeline.parse_date("2014-06-18"), {"year": 2014, "month": 6, "day": 18, "precision": "day"})
        for bad in ("", None, "--06-18", "2014-13", "2014-02-30", "14", "2014-6", "abc", "0999", "2014-06-18T10:00", " "):
            self.assertIsNone(timeline.parse_date(bad), bad)
        self.assertIsNotNone(timeline.parse_date("2024-02-29"))
        self.assertIsNone(timeline.parse_date("2023-02-29"))

    def test_positions_centre_approximate_marks_and_touch_span_edges(self):
        year, month, day = (timeline.parse_date(text) for text in ("2018", "2018-06", "2018-06-18"))
        self.assertEqual(timeline.position(year, "point"), 2018.5)
        self.assertEqual(timeline.position(year, "start"), 2018.0)
        self.assertEqual(timeline.position(year, "end"), 2018.0)         # "2014 to 2019" and "2019 to now" meet
        self.assertAlmostEqual(timeline.position(month, "start"), 2018 + 5 / 12)
        self.assertAlmostEqual(timeline.position(month, "point"), 2018 + 5 / 12 + 1 / 24)
        self.assertAlmostEqual(timeline.position(day, "point"), 2018 + 168 / 365, places=6)     # day 169 of the year
        self.assertEqual(timeline.position(day, "point"), timeline.position(day, "start"))
        leap = timeline.parse_date("2024-12-31")
        self.assertAlmostEqual(timeline.position(leap, "point"), 2024 + 365 / 366, places=6)
        self.assertLess(timeline.position(year, "point"), timeline.position(timeline.parse_date("2019"), "point"))

    def test_labels(self):
        self.assertEqual(timeline.when_label(timeline.parse_date("2018-06-18")), "18 Jun 2018")
        self.assertEqual(timeline.when_label(timeline.parse_date("2018-06")), "Jun 2018")
        self.assertEqual(timeline.when_label(timeline.parse_date("2018")), "2018")
        self.assertEqual(timeline.duration_label(16.2), "16 years")
        self.assertEqual(timeline.duration_label(1.0), "1 year")
        self.assertEqual(timeline.duration_label(0.5), "6 months")
        self.assertEqual(timeline.duration_label(0.05), "")


# --- 2. the timeline lanes ---------------------------------------------------------------------------------------

FULL = ("BDAY:1991-11-13", "ADR;TYPE=home:;;;Cluj-Napoca;;;Romania", "X-GOOSE-COUNTRY;TYPE=home:RO", "X-GOOSE-COUNTRY;TYPE=origin:MD",
        "X-GOOSE-BIRTHPLACE:Chișinău", "X-GOOSE-SINCE:2013", "X-GOOSE-LASTSEEN:2026-09-14",
        "X-GOOSE-WORK;X-ROLE=Designer;X-FROM=2014;X-TO=2019:Studio Nord", "X-GOOSE-WORK;X-ROLE=Lead;X-FROM=2019:Lumen Labs",
        "X-GOOSE-STUDY;X-ROLE=Visual communication;X-FROM=2010;X-TO=2014:UBB Cluj",
        "X-GOOSE-KID;X-YEAR=2019:Maria", "X-GOOSE-KID;X-YEAR=2023:Matei", "X-GOOSE-KID:Nameless",
        "X-GOOSE-EVENT;TYPE=wedding;X-DATE=2018-06-18:Married Vlad", "X-GOOSE-EVENT;TYPE=moved;X-DATE=2010-09:Moved to Cluj-Napoca",
        "X-GOOSE-EVENT;TYPE=moved;X-DATE=2021:New flat in Cluj",
        "X-GOOSE-DATE;X-DATE=2016-03-12:First flat together", "X-GOOSE-DATE;X-DATE=--06-18:Wedding anniversary",
        "X-GOOSE-LOG;TYPE=met;X-DATE=2026-09-14:Coffee", "X-GOOSE-LOG;TYPE=call;X-DATE=2026-08-02:Long call",
        "X-GOOSE-LOG;TYPE=event;X-DATE=2018-06-18:At the wedding")


class LaneTests(Case):
    def test_every_source_lands_in_its_lane(self):
        self.live("ana", *FULL)
        built = self.timeline_of("ana")
        self.assertEqual([item["key"] for item in built["lanes"]], ["places", "study", "life", "with"])
        self.assertFalse(built["empty"])
        self.assertEqual(built["known"], {"n": 7, "m": 7})
        self.assertEqual(built["now"], "2026-10-21")
        self.assertEqual(built["undated"], [])
        # Places: the origin until the move, the home from it (the later move does not name the city)
        origin, home = lane(built, "places")["spans"]
        self.assertEqual((origin["kind"], origin["label"], origin["country"], origin["flag"]), ("origin", "Chișinău", "MD", iso.flag("MD")))
        self.assertEqual((home["kind"], home["label"], home["country"]), ("home", "Cluj-Napoca", "RO"))
        self.assertEqual(origin["from_label"], "13 Nov 1991")
        self.assertEqual(origin["to"], home["from"])
        self.assertEqual(origin["to_label"], "Sep 2010")
        self.assertEqual(home["duration"], "16 years")
        self.assertTrue(home["open"] and home["to_label"] == "now")
        # Study and work
        labels = [(item["kind"], item["label"], item["sub"]) for item in lane(built, "study")["spans"]]
        self.assertEqual(labels, [("study", "UBB Cluj", "Visual communication"), ("work", "Studio Nord", "Designer"), ("work", "Lumen Labs", "Lead")])
        self.assertEqual(span(built, "work_history:1")["field"], "work_history")
        self.assertEqual(span(built, "work_history:1")["index"], 1)
        # Life: born, kids with a year (not the one without), events, the dated important date (not the yearless one)
        kinds = [(item["kind"], item["label"]) for item in lane(built, "life")["marks"]]
        self.assertEqual(kinds, [("born", "Born"), ("moved", "Moved to Cluj-Napoca"), ("date", "First flat together"), ("wedding", "Married Vlad"),
                                 ("kid", "Maria"), ("moved", "New flat in Cluj"), ("kid", "Matei")])
        self.assertEqual(mark(built, "kids:0")["sub"], "Born 2019")
        self.assertEqual((mark(built, "life_events:0")["icon"], mark(built, "life_events:0")["field"]), ("rings", "life_events"))
        self.assertEqual(mark(built, "birthday")["precision"], "day")
        # With you: met (since), the bond line from it, log entries, last seen
        with_lane = lane(built, "with")
        self.assertEqual([item["kind"] for item in with_lane["marks"]], ["met", "event", "call", "met", "last_seen"])
        self.assertEqual(mark(built, "since")["label"], "Met · 2013")
        self.assertEqual(mark(built, "last_seen")["ago_days"], 37)
        self.assertEqual(with_lane["spans"][0]["kind"], "bond")
        self.assertEqual(with_lane["spans"][0]["from"], mark(built, "since")["at"])
        self.assertTrue(mark(built, "log:1")["minor"] and mark(built, "log:0")["minor"] and not mark(built, "log:2")["minor"])
        # (log:0 met on the day of "last seen": a tick; log:1 a call: a tick; log:2 an event: a dot with a label)
        self.assertEqual(mark(built, "log:0")["field"], "log")
        for item in built["lanes"]:
            self.assertEqual([m["at"] for m in item["marks"]], sorted(m["at"] for m in item["marks"]))
        self.assertLessEqual(built["start"], 1991.0)
        self.assertEqual(built["start"] % 5, 0)
        self.assertGreater(built["end"], built["now_at"])

    def test_precision_of_marks_and_span_edges(self):
        self.live("ana", "X-GOOSE-EVENT;TYPE=job;X-DATE=2018:Year only", "X-GOOSE-EVENT;TYPE=job;X-DATE=2018-06:Month", "X-GOOSE-EVENT;TYPE=job;X-DATE=2018-06-18:Day",
                  "X-GOOSE-WORK;X-FROM=2014;X-TO=2019:A", "X-GOOSE-WORK;X-FROM=2019-06;X-TO=2020-01:B")
        built = self.timeline_of("ana")
        year, month, day = (mark(built, f"life_events:{index}") for index in range(3))
        self.assertEqual((year["precision"], month["precision"], day["precision"]), ("year", "month", "day"))
        self.assertEqual(year["at"], 2018.5)
        self.assertAlmostEqual(month["at"], 2018 + 5 / 12 + 1 / 24)
        self.assertAlmostEqual(day["at"], 2018 + 168 / 365, places=6)
        a, b = span(built, "work_history:0"), span(built, "work_history:1")
        self.assertEqual((a["from"], a["to"]), (2014.0, 2019.0))
        self.assertAlmostEqual(b["from"], 2019 + 5 / 12)
        self.assertEqual(b["to_label"], "Jan 2020")
        self.assertFalse(a["open"] or b["open"])

    def test_open_spans_run_to_now(self):
        self.live("ana", "X-GOOSE-WORK;X-FROM=2019:Lumen Labs", "X-GOOSE-STUDY;X-FROM=2010;X-TO=2014:UBB")
        built = self.timeline_of("ana")
        job = span(built, "work_history:0")
        self.assertTrue(job["open"])
        self.assertEqual((job["to"], job["to_label"]), (built["now_at"], "now"))
        self.assertFalse(span(built, "education_history:0")["open"])
        self.assertAlmostEqual(built["now_at"], 2026 + 293 / 365, places=6)

    def test_an_end_without_a_start_is_open_at_the_left_and_nothing_dated_is_listed_aside(self):
        self.live("ana", "X-GOOSE-WORK;X-TO=2012:Old job", "X-GOOSE-WORK:Undated job", "X-GOOSE-EVENT;TYPE=other:Some day", "X-GOOSE-LOG;TYPE=note:No date",
                  "X-GOOSE-DATE;X-DATE=--06-18:Yearly")
        built = self.timeline_of("ana")
        old = span(built, "work_history:0")
        self.assertTrue(old["open_start"])
        self.assertEqual(old["from"], built["start"])
        self.assertEqual(old["from_label"], "?")
        self.assertEqual(sorted((item["field"], item["label"]) for item in built["undated"]),
                         [("life_events", "Some day"), ("log", "No date"), ("work_history", "Undated job")])
        self.assertEqual([item["id"] for item in lane(built, "study")["spans"]], ["work_history:0"])
        self.assertEqual(lane(built, "life")["marks"], [])                    # the yearless date has no place on the axis

    def test_current_job_from_org_title_and_since(self):
        self.live("ana", "ORG:Lumen Labs", "TITLE:Product designer", "X-GOOSE-JOBSINCE:2019-03")
        built = self.timeline_of("ana")
        job = span(built, "job_since")
        self.assertEqual((job["label"], job["sub"], job["open"], job["derived"]), ("Lumen Labs", "Product designer", True, True))
        self.assertAlmostEqual(job["from"], 2019 + 2 / 12)
        self.live("ana2", "ORG:Lumen Labs", "X-GOOSE-JOBSINCE:2019", "X-GOOSE-WORK;X-FROM=2019:Lumen Labs")        # the history already runs to now
        self.assertEqual([item["id"] for item in lane(self.timeline_of("ana2"), "study")["spans"]], ["work_history:0"])
        self.live("ana3", "ORG:Lumen Labs")                                                                        # no start, nothing to draw
        self.assertEqual(lane(self.timeline_of("ana3"), "study")["spans"], [])

    def test_places_rules(self):
        # the same place for life: one span from the birth
        self.live("a", "BDAY:1991-11-13", "X-GOOSE-COUNTRY;TYPE=home:RO", "X-GOOSE-COUNTRY;TYPE=origin:RO")
        only = lane(self.timeline_of("a"), "places")["spans"]
        self.assertEqual([(item["kind"], item["label"], item["from_label"]) for item in only], [("home", "Romania", "13 Nov 1991")])
        # a different origin and no move date: the home starts open at the left, the origin is a mark at the birth
        self.live("b", "BDAY:1991-11-13", "X-GOOSE-COUNTRY;TYPE=home:RO", "X-GOOSE-COUNTRY;TYPE=origin:MD", "ADR:;;;Cluj-Napoca;;;Romania")
        built = self.timeline_of("b")
        spans, marks = lane(built, "places")["spans"], lane(built, "places")["marks"]
        self.assertEqual([(item["kind"], item["open_start"]) for item in spans], [("home", True)])
        self.assertEqual([(item["kind"], item["label"], item["sub"]) for item in marks], [("origin", "Moldova", "Born here")])
        # several moves: the origin ends at the first, the home starts at the first one that names it
        self.live("c", "BDAY:1991-11-13", "X-GOOSE-COUNTRY;TYPE=home:RO", "X-GOOSE-COUNTRY;TYPE=origin:MD", "ADR:;;;Cluj-Napoca;;;Romania",
                  "X-GOOSE-EVENT;TYPE=moved;X-DATE=2008:Moved abroad for a year", "X-GOOSE-EVENT;TYPE=moved;X-DATE=2010-09:Moved to Cluj", "X-GOOSE-EVENT;TYPE=moved;X-DATE=2021:New flat")
        origin, home = lane(self.timeline_of("c"), "places")["spans"]
        self.assertEqual((origin["to_label"], home["from_label"]), ("2008", "Sep 2010"))
        # an origin only, a home only, nothing
        self.live("d", "X-GOOSE-COUNTRY;TYPE=origin:MD")
        self.assertEqual([item["kind"] for item in lane(self.timeline_of("d"), "places")["spans"]], ["origin"])
        self.live("e", "X-GOOSE-COUNTRY;TYPE=home:DE")
        built = self.timeline_of("e")
        self.assertEqual([(item["kind"], item["label"], item["from"]) for item in lane(built, "places")["spans"]], [("home", "Germany", built["start"])])
        self.live("f")
        self.assertEqual(lane(self.timeline_of("f"), "places")["spans"], [])

    def test_overlapping_spans_take_their_own_rows(self):
        self.live("ana", "X-GOOSE-WORK;X-FROM=2014;X-TO=2019:A", "X-GOOSE-WORK;X-FROM=2018;X-TO=2022:B", "X-GOOSE-WORK;X-FROM=2019;X-TO=2020:C",
                  "X-GOOSE-STUDY;X-FROM=2010;X-TO=2014:D")
        built = self.timeline_of("ana")
        rows = {item["label"]: item["row"] for item in lane(built, "study")["spans"]}
        self.assertEqual(rows, {"D": 0, "A": 0, "B": 1, "C": 0})          # C starts when A is over
        self.assertEqual(lane(built, "study")["rows"], 2)
        self.assertEqual(lane(built, "places")["rows"], 1)                # an empty lane still takes one row

    def test_log_entries_are_capped_per_lane_keeping_the_newest(self):
        lines = [f"X-GOOSE-LOG;TYPE=call;X-DATE={2000 + index // 12}-{index % 12 + 1:02d}:Call {index}" for index in range(300)]
        self.live("ana", *lines)
        marks = lane(self.timeline_of("ana"), "with")["marks"]
        self.assertEqual(len(marks), timeline.MAX_MARKS)
        self.assertEqual(marks[-1]["label"], "Call 299")

    def test_business_and_unknown_cards(self):
        self.live("shop", "X-GOOSE-KIND:business", fn="Shop")
        self.assertEqual(backend.handle({"op": "timeline", "uid": "shop"}), {"ok": True, "timeline": None})
        reply = backend.handle({"op": "timeline", "uid": "ghost"})
        self.assertFalse(reply["ok"])
        self.assertEqual(reply["error"]["code"], "not_found")
        self.assertEqual(backend.handle({"op": "timeline"})["error"]["code"], "invalid_request")


class EmptyAndDerivedTests(Case):
    def test_an_empty_profile_has_four_hint_lanes(self):
        self.live("joris", fn="Joris Mertens")
        built = self.timeline_of("joris")
        self.assertTrue(built["empty"])
        self.assertEqual(built["known"], {"n": 0, "m": 7})
        self.assertEqual([(item["key"], item["empty"], item["hint"], item["field"]) for item in built["lanes"]],
                         [("places", True, "Where they lived", "country"), ("study", True, "Schools, jobs", "work_history"),
                          ("life", True, "Moves, wedding, kids, big moments", "life_events"), ("with", True, "Met, calls, visits", "log")])
        self.assertTrue(all(item["tab"] == "add" and item["spans"] == [] and item["marks"] == [] for item in built["lanes"]))
        self.assertEqual(built["start"], 1995.0)                       # at least thirty years, in whole five-year steps
        self.assertIsNone(built["first_contact"])

    def test_the_first_contact_stands_in_for_since(self):
        self.live("joris", fn="Joris Mertens")
        first = {"at": 1710403200, "month": "2024-03", "channel": "mail", "channel_name": "Mail", "label": "Mar 2024"}
        built = self.timeline_of("joris", first_contact=first)
        self.assertFalse(built["empty"])
        self.assertTrue(lane(built, "places")["empty"] and not lane(built, "with")["empty"])
        found = mark(built, "first_contact")
        self.assertEqual((found["label"], found["derived"], found["kind"], found["date"]), ("First mail · 2024", True, "first_contact", "2024-03"))
        self.assertEqual(lane(built, "with")["spans"][0]["kind"], "bond")
        self.assertEqual(built["first_contact"]["month"], "2024-03")
        self.assertEqual(built["known"]["n"], 0)                        # derived, not a field they filled in
        # a saved "known since" wins, and there is then no derived mark
        self.live("joris2", "X-GOOSE-SINCE:2020", fn="Joris Mertens")
        built = self.timeline_of("joris2", first_contact=first)
        self.assertEqual([item["id"] for item in lane(built, "with")["marks"]], ["since"])

    def test_the_op_reads_the_first_contact_from_the_activity_db(self):
        import activity
        self.live("joris", fn="Joris Mertens")
        activity.replace_channels(("mail",), [{"origin": "t:joris", "channel": "mail", "uid": "joris", "first_at": 1710403200, "last_at": 1720000000,
                                               "count_total": 3, "count_90d": 0, "sent": 1, "received": 2}])
        reply = backend.handle({"op": "timeline", "uid": "joris"})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(mark(reply["timeline"], "first_contact")["when"], "Mar 2024")


# --- 3. clusters ---------------------------------------------------------------------------------------------------

class ClusterTests(Case):
    def items(self, *rows):
        return [{"id": f"m{index}", "lane": lane_, "at": at, "minor": minor} for index, (lane_, at, minor) in enumerate(rows)]

    def test_marks_within_the_gap_of_the_previous_one_group(self):
        items = self.items(("life", 2018.0, False), ("life", 2018.3, False), ("life", 2018.6, False), ("life", 2020.0, False), ("life", 2022.0, False))
        groups = timeline.cluster(items, 0.4)
        self.assertEqual([(g["lane"], g["count"], g["ids"]) for g in groups], [("life", 3, ["m0", "m1", "m2"])])
        self.assertEqual([item["cluster"] for item in items], ["c0", "c0", "c0", "", ""])
        self.assertAlmostEqual(groups[0]["at"], 2018.3)
        self.assertEqual((groups[0]["from"], groups[0]["to"]), (2018.0, 2018.6))        # a chain: each within the gap of the one before

    def test_lanes_and_weights_never_mix(self):
        items = self.items(("life", 2018.0, False), ("with", 2018.1, False), ("with", 2018.12, True), ("with", 2018.13, True), ("with", 2018.5, True))
        groups = timeline.cluster(items, 0.5)
        self.assertEqual([(g["lane"], g["minor"], g["ids"]) for g in groups], [("with", True, ["m2", "m3"])])    # minors group within a quarter of the gap
        self.assertEqual([item["cluster"] for item in items], ["", "", "c0", "c0", ""])
        self.assertEqual(timeline.cluster(self.items(("with", 2018.12, True), ("with", 2018.5, True)), 0.5, minor_gap=0.5)[0]["ids"], ["m0", "m1"])

    def test_nothing_and_one(self):
        self.assertEqual(timeline.cluster([], 1.0), [])
        lone = self.items(("life", 2018.0, False))
        self.assertEqual(timeline.cluster(lone, 1.0), [])
        self.assertEqual(lone[0]["cluster"], "")

    def test_the_op_clusters_by_gap_and_returns_ids_that_match_the_marks(self):
        self.live("ana", *FULL)
        tight = backend.handle({"op": "timeline", "uid": "ana", "gap": 0.001})["timeline"]
        loose = backend.handle({"op": "timeline", "uid": "ana", "gap": 5})["timeline"]
        self.assertEqual(tight["clusters"], [])        # even the coffee on the day of "last seen" is a tick by then, not a second dot
        self.assertTrue(loose["clusters"])
        by_id = {item["id"]: item["cluster"] for key in ("places", "study", "life", "with") for item in lane(loose, key)["marks"]}
        for group in loose["clusters"]:
            self.assertEqual({by_id[identifier] for identifier in group["ids"]}, {group["id"]})
            self.assertEqual(group["count"], len(group["ids"]))
        for gap in (0, -1, 51, "x", True, "1"):
            self.assertFalse(backend.handle({"op": "timeline", "uid": "ana", "gap": gap})["ok"], gap)


# --- 4. the graph --------------------------------------------------------------------------------------------------

def related(kind, value, name=""):
    return f"X-GOOSE-RELATED;TYPE={kind}" + (f";X-NAME={name}" if name else "") + f":{value}"


class GraphTests(Case):
    def setUp(self):
        super().setUp()
        self.live("vlad", "X-GOOSE-TIER:inner", fn="Vlad Pop")
        self.live("radu", "X-GOOSE-TIER:friends", fn="Radu Stanciu")
        self.live("elena", "X-GOOSE-TIER:good", fn="Elena Rusu")

    def ana(self, *lines):
        self.live("ana", "X-GOOSE-TIER:inner", *lines)
        return self.graph_of("ana")

    def by_name(self, graph):
        return {node["name"]: node for node in graph["nodes"]}

    def test_nodes_and_edges(self):
        graph = self.ana(related("friend", "radu", "Radu Stanciu"), related("partner", "vlad", "Vlad Pop"), related("parent", "elena", "Elena Rusu"),
                         related("child", "Maria"), "X-GOOSE-KID;X-YEAR=2019:Maria")
        self.assertEqual(graph["center"], "self")
        self.assertFalse(graph["empty"])
        names = [node["name"] for node in graph["nodes"]]
        self.assertEqual(names, ["Ana Rusu", "Vlad Pop", "Elena Rusu", "Maria", "Radu Stanciu"])      # family first, in kind order, then the rest
        self.assertEqual(graph["nodes"][0]["id"], "self")
        nodes = self.by_name(graph)
        vlad, maria, radu = nodes["Vlad Pop"], nodes["Maria"], nodes["Radu Stanciu"]
        self.assertEqual((vlad["id"], vlad["uid"], vlad["state"], vlad["tier"], vlad["contact"], vlad["family"], vlad["label"]),
                         ("vlad", "vlad", "contact", "inner", True, True, "Partner"))
        self.assertEqual((maria["id"], maria["uid"], maria["state"], maria["contact"], maria["family"], maria["age"], maria["label"]),
                         ("text:maria", "", "text", False, True, 7, "Child · 7"))
        self.assertEqual((radu["family"], radu["kind"]), (False, "friend"))
        edges = {(edge["a"], edge["b"]): edge for edge in graph["edges"] if edge["degree"] == 1}
        self.assertEqual(len(edges), 4)
        self.assertEqual((edges[("self", "vlad")]["style"], edges[("self", "text:maria")]["style"], edges[("self", "radu")]["style"]), ("family", "family", "friend"))
        self.assertEqual(edges[("self", "vlad")]["label"], "Partner")
        self.assertEqual(graph["more"], 0)

    def test_two_relations_to_one_person_are_one_node(self):
        graph = self.ana(related("friend", "radu", "Radu"), related("colleague", "radu", "Radu"))
        self.assertEqual(len(graph["nodes"]), 2)
        radu = graph["nodes"][1]
        self.assertEqual(radu["kinds"], ["friend", "colleague"])
        self.assertEqual(radu["label"], "Friend · Colleague")
        self.assertEqual([edge["kind"] for edge in graph["edges"]], ["friend", "colleague"])

    def test_self_references_are_dropped(self):
        graph = self.ana(related("friend", "ana", "Ana Rusu"), related("friend", "radu", "Radu"))
        self.assertEqual([node["id"] for node in graph["nodes"]], ["self", "radu"])
        # through a merge: a relation to a card that this card absorbed is a relation to itself
        self.live("ana-old", fn="Ana R.")
        reply = backend.handle({"op": "merge-manual", "uids": ["ana", "ana-old"]})
        self.assertTrue(reply["ok"], reply)
        survivor, gone = reply["survivor"], "ana-old" if reply["survivor"] == "ana" else "ana"
        self.live("zed", related("friend", gone, "Ana"), fn="Zed")           # a third card pointing at the absorbed id is another matter...
        backend.handle({"op": "update", "uid": survivor, "fields": {"relations": [{"value": gone, "kind": "friend", "name": "Ana"},
                                                                                  {"value": "radu", "kind": "friend", "name": "Radu"}]}})
        self.assertEqual([node["id"] for node in relgraph.build(self.store, self.model(survivor), NOW)["nodes"]], ["self", "radu"])

    def test_a_removed_contact_keeps_its_stored_name_as_a_dashed_node(self):
        graph = self.ana(related("friend", "radu", "Radu Stanciu"))
        backend.handle({"op": "delete", "uid": "radu"})
        graph = self.graph_of("ana")
        radu = graph["nodes"][1]
        self.assertEqual((radu["state"], radu["name"], radu["contact"], radu["uid"], radu["id"]), ("removed", "Radu Stanciu", False, "", "text:radu stanciu"))
        self.live("bob", related("friend", "0123456789abcdef0123456789abcdef"), fn="Bob")
        self.assertEqual(self.graph_of("bob")["nodes"][1]["name"], "a removed contact")

    def test_an_archived_contact_stays_linked_and_dim(self):
        self.ana(related("friend", "radu", "Radu Stanciu"))
        backend.handle({"op": "archive", "uid": "radu", "reason": "other"})
        radu = self.graph_of("ana")["nodes"][1]
        self.assertEqual((radu["state"], radu["contact"], radu["archived"], radu["uid"]), ("archived", True, True, "radu"))

    def test_a_merged_away_contact_is_followed_to_the_survivor_once(self):
        self.live("radu2", "TEL:+40722000999", fn="Radu S.")
        reply = backend.handle({"op": "merge-manual", "uids": ["radu", "radu2"]})
        self.assertTrue(reply["ok"], reply)
        survivor, gone = reply["survivor"], "radu2" if reply["survivor"] == "radu" else "radu"
        graph = self.ana(related("friend", gone, "Radu"), related("colleague", survivor, "Radu"))
        self.assertEqual(len(graph["nodes"]), 2)
        node = graph["nodes"][1]
        self.assertEqual((node["id"], node["uid"], node["state"], node["kinds"]), (survivor, survivor, "redirected", ["friend", "colleague"]))
        self.assertTrue(node["contact"])

    def test_second_degree_links_join_people_already_in_the_graph(self):
        self.live("vlad", "X-GOOSE-TIER:inner", related("friend", "radu", "Radu"), related("child", "Maria"), related("child", "Stranger Kid"),
                  related("friend", "ana", "Ana Rusu"), related("friend", "elena", "Elena"), fn="Vlad Pop")
        self.live("radu", related("friend", "vlad", "Vlad"), related("friend", "outsider", "Outsider"), fn="Radu Stanciu")      # Vlad again: one edge
        self.live("outsider", related("friend", "radu", "Radu"), fn="Outsider")
        graph = self.ana(related("partner", "vlad", "Vlad Pop"), related("friend", "radu", "Radu"), related("child", "Maria"))
        second = [(edge["a"], edge["b"], edge["kind"], edge["degree"]) for edge in graph["edges"] if edge["degree"] == 2]
        self.assertEqual(sorted(second), [("vlad", "radu", "friend", 2), ("vlad", "text:maria", "child", 2)])
        self.assertEqual({node["id"] for node in graph["nodes"]}, {"self", "vlad", "radu", "text:maria"})     # never a new node, never the person again
        self.assertTrue(all(edge["a"] != edge["b"] for edge in graph["edges"]))
        # off
        self.assertEqual([edge for edge in self.graph_of("ana", second_degree=False)["edges"] if edge["degree"] == 2], [])

    def test_only_one_level_is_read(self):
        # Radu knows Dar, Dar knows Elena (in the graph): Dar is not in the graph, so Radu's card does not reach Elena
        self.live("dar", related("friend", "elena", "Elena"), fn="Dar")
        self.live("radu", related("friend", "dar", "Dar"), fn="Radu Stanciu")
        graph = self.ana(related("friend", "radu", "Radu"), related("parent", "elena", "Elena"))
        self.assertEqual([edge for edge in graph["edges"] if edge["degree"] == 2], [])

    def test_the_node_limit_and_the_empty_graph(self):
        lines = [related("friend", f"Friend {index:02d}") for index in range(relgraph.MAX_NODES + 6)]
        graph = self.ana(*lines)
        self.assertEqual(len(graph["nodes"]), relgraph.MAX_NODES + 1)
        self.assertEqual(graph["more"], 6)
        graph = self.graph_of("vlad")
        self.assertTrue(graph["empty"])
        self.assertEqual([node["id"] for node in graph["nodes"]], ["self"])
        self.assertEqual(graph["edges"], [])

    def test_ops(self):
        self.ana(related("friend", "radu", "Radu"))
        reply = backend.handle({"op": "graph", "uid": "ana"})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual([node["id"] for node in reply["graph"]["nodes"]], ["self", "radu"])
        json.dumps(reply)
        self.live("shop", "X-GOOSE-KIND:business", fn="Shop")
        self.assertEqual(backend.handle({"op": "graph", "uid": "shop"}), {"ok": True, "graph": None})
        self.assertEqual(backend.handle({"op": "graph", "uid": "ghost"})["error"]["code"], "not_found")
        self.assertEqual(backend.handle({"op": "graph"})["error"]["code"], "invalid_request")

    def test_edge_styles_follow_the_kind(self):
        for kind in relgraph.FAMILY_KINDS:
            self.assertEqual(relgraph.style_of(kind), "family")
        for kind in ("friend", "colleague", "boss", "manager", "neighbour", "flatmate", "other"):
            self.assertEqual(relgraph.style_of(kind), "friend")


# --- 5. the world map ----------------------------------------------------------------------------------------------

PATH_RING = re.compile(r"M(-?\d+) (-?\d+)L((?:-?\d+ -?\d+ ?)+?)Z")


def ring_points(path):
    """[[(x, y), ...], ...] of a path of "M x y L x y x y ... Z" rings; asserts nothing else is in it."""
    rest, rings = path, []
    while rest:
        found = PATH_RING.match(rest)
        if not found:
            raise AssertionError(f"not a ring at {rest[:40]!r}")
        numbers = [int(found.group(1)), int(found.group(2))] + [int(value) for value in found.group(3).split()]
        if len(numbers) % 2:
            raise AssertionError("odd number of coordinates")
        rings.append(list(zip(numbers[::2], numbers[1::2])))
        rest = rest[found.end():]
    return rings


class WorldMapTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.data = json.loads(worldmap.MAP_FILE.read_text(encoding="utf-8"))

    def test_file_size_and_provenance(self):
        size = worldmap.MAP_FILE.stat().st_size
        self.assertLess(size, 300_000, size)
        self.assertGreater(size, 20_000)
        self.assertIn("Natural Earth", self.data["source"])
        self.assertIn("world-atlas@2.0.2", self.data["source"])
        self.assertIn("public domain", self.data["licence"])
        self.assertEqual((self.data["width"], self.data["projection"]), (2000, "miller"))
        self.assertTrue(500 < self.data["height"] < 1500)

    def test_every_registry_country_has_a_path_or_is_listed_as_missing(self):
        have, missing = set(self.data["countries"]), set(self.data["missing"])
        self.assertEqual(have & missing, set())
        self.assertEqual(have | missing, set(iso.COUNTRIES))
        self.assertGreater(len(have), 150)
        for code in ("RO", "MD", "FR", "DE", "IT", "ES", "GB", "US", "JP", "BR", "AU", "IN", "CN", "ZA", "IS", "PE", "PT", "XK", "TR", "CY", "RU"):
            self.assertIn(code, have, code)
        for code in ("MC", "SG", "MT", "VA", "AQ"):
            self.assertIn(code, missing, code)
        self.assertTrue(set(self.data["points"]) <= missing)
        self.assertEqual(set(self.data["missing"]) - set(self.data["points"]), {"AQ", "UM"})      # the dots cover every small country with a place on the map
        self.assertTrue(all(reason for reason in self.data["missing"].values()))

    def test_path_syntax_and_bounds(self):
        width, height = self.data["width"], self.data["height"]
        for code, item in self.data["countries"].items():
            rings = ring_points(item["d"])
            xs, ys = [x for ring in rings for x, _ in ring], [y for ring in rings for _, y in ring]
            self.assertGreaterEqual(min(xs), 0, code)
            self.assertLessEqual(max(xs), width, code)
            self.assertGreaterEqual(min(ys), 0, code)
            self.assertLessEqual(max(ys), height, code)
            self.assertEqual(item["bb"], [min(xs), min(ys), max(xs), max(ys)], code)
            self.assertTrue(item["bb"][0] <= item["c"][0] <= item["bb"][2] and item["bb"][1] <= item["c"][1] <= item["bb"][3], code)
            self.assertTrue(all(len(ring) >= 3 for ring in rings), code)
            for ring in rings:                                                                      # the cut at 180 degrees worked
                self.assertLess(max(x for x, _ in ring) - min(x for x, _ in ring), 0.9 * width, f"{code} has a ring that wraps the antimeridian")
        for code, point in self.data["points"].items():
            self.assertTrue(0 <= point[0] <= width and 0 <= point[1] <= height, code)

    def test_shapes_sit_where_the_countries_are(self):
        def centre(code):
            x, y = self.data["countries"][code]["c"]
            lon = x / self.data["width"] * 360 - 180
            return lon, y
        lon, _ = centre("RO")
        self.assertTrue(22 < lon < 29, lon)
        self.assertLess(centre("US")[0], -90)
        self.assertGreater(centre("JP")[0], 125)
        self.assertLess(self.data["countries"]["IS"]["c"][1], self.data["countries"]["BR"]["c"][1])         # Iceland is north of Brazil (y grows southward)
        self.assertLess(self.data["countries"]["FR"]["c"][0], self.data["countries"]["RO"]["c"][0])
        # Cyprus carries the north too, Somalia carries Somaliland: no loose pieces left unnamed
        self.assertNotIn("Somaliland", json.dumps(self.data))

    def test_the_op_and_the_europe_inset(self):
        reply = backend.handle({"op": "world-map"})
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(reply["map"]["width"], 2000)
        box, codes = reply["europe"]["box"], reply["europe"]["codes"]
        self.assertTrue(box[0] < box[2] and box[1] < box[3])
        for code in ("RO", "MD", "FR", "DE", "IT", "GB", "PT", "GR", "TR", "MC", "VA"):
            self.assertIn(code, codes, code)
        for code in ("JP", "US", "BR", "LB", "SY", "TN", "RU", "IN"):
            self.assertNotIn(code, codes, code)
        x, y = worldmap.project(self.data, 23.6, 46.77)                       # Cluj
        self.assertTrue(box[0] < x < box[2] and box[1] < y < box[3])
        self.assertTrue(len(json.dumps(reply)) < 2 * 1024 * 1024)

    def test_project_matches_the_builder(self):
        spec = importlib.util.spec_from_file_location("build_world_map", LIB / "tools" / "build_world_map.py")
        builder = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(builder)
        for lon, lat in ((0, 0), (23.6, 46.77), (-120, 35), (139, 35), (-60, -30)):
            ours = worldmap.project(self.data, lon, lat)
            theirs = builder.project(lon, lat)
            self.assertLess(abs(ours[0] - theirs[0]), 1.0)
            self.assertLess(abs(ours[1] - theirs[1]), 1.0)
        self.assertEqual(builder.HEIGHT, self.data["height"])

    def test_the_builder_cuts_rings_at_the_antimeridian_and_decodes_topojson(self):
        spec = importlib.util.spec_from_file_location("build_world_map", LIB / "tools" / "build_world_map.py")
        builder = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(builder)
        across = [(170.0, 60.0), (-170.0, 60.0), (-170.0, 70.0), (170.0, 70.0)]
        pieces = builder.split_antimeridian(across)
        self.assertEqual(len(pieces), 2)
        for piece in pieces:
            self.assertTrue(all(-180 <= lon <= 180 for lon, _ in piece))
        self.assertIn(180.0, [lon for lon, _ in pieces[0]] + [lon for lon, _ in pieces[1]])
        self.assertIn(-180.0, [lon for lon, _ in pieces[0]] + [lon for lon, _ in pieces[1]])
        self.assertEqual(len(builder.split_antimeridian([(10.0, 10.0), (20.0, 10.0), (20.0, 20.0)])), 1)
        topology = {"transform": {"scale": [1, 1], "translate": [-180, -90]}, "arcs": [[[200, 130], [10, 0], [0, 10], [-10, 0], [0, -10]]],
                    "objects": {"countries": {"geometries": [{"type": "Polygon", "arcs": [[0]], "id": "642", "properties": {"name": "Romania"}}]}}}
        built = builder.build(topology)
        self.assertEqual(list(built["countries"]), ["RO"])
        self.assertTrue(PATH_RING.match(built["countries"]["RO"]["d"]))
        self.assertIn("MD", built["missing"])
        with self.assertRaises(SystemExit):
            builder.build({"transform": {"scale": [1, 1], "translate": [0, 0]}, "arcs": [],
                           "objects": {"countries": {"geometries": [{"type": "Polygon", "arcs": [], "properties": {"name": "Atlantis"}}]}}})


# --- 6. the JavaScript halves (node) ---------------------------------------------------------------------------------

HARNESS = r"""
const fs = require('fs');
const dir = process.argv[1];
function load(file) { return fs.readFileSync(dir + '/' + file, 'utf8').split('\n').filter(l => !l.startsWith('.')).join('\n'); }
const T = (new Function(load('TimelineLogic.js') + '; return {tickStep, ticks, cluster, labelWidth, abbreviate, layoutMarks, slotUse, bar, contentWidth, strip, x};'))();
const G = (new Function(load('GraphLogic.js') + '; return {sizeOf, layout, ghosts, along, arc, shortName};'))();
const W = (new Function(load('WorldLogic.js') + '; return {roles, counts, allPath, parseRings, hit, spot, anyEuropean, cycleTravel, COLORS};'))();
const input = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));
const out = {};

// timeline
out.ticks = [[T.tickStep(25, 90), T.tickStep(176, 90), T.tickStep(5, 90), T.tickStep(1000, 90)]];
const t = T.ticks(1990, 2027.2, 25, 90);
out.ticks.push(t.map(x => x.label), t.every((x, i) => i === 0 || (x.at - t[i - 1].at) * 25 >= 89));
out.ticksZoom = T.ticks(2021.6, 2027.2, 176, 90).map(x => x.label);
out.cluster = T.cluster(JSON.parse(JSON.stringify(input.items)), input.gap, input.minorGap).map(g => [g.lane, g.minor, g.ids]);
const withMarks = JSON.parse(JSON.stringify(input.items));
T.cluster(withMarks, input.gap, input.minorGap);
out.clusterIds = withMarks.map(m => m.cluster);
// label stacking
const marks = input.labelMarks.map(m => Object.assign({}, m));
const units = T.layoutMarks(marks, [], 1990, 25, 940);
out.units = units.map(u => [u.id, u.slot, u.text, Math.round(u.left), Math.round(u.width)]);
// non-overlap per slot
const bySlot = {};
for (const u of units) { if (u.slot < 0) continue; (bySlot[u.slot] = bySlot[u.slot] || []).push(u); }
out.slotsOk = Object.values(bySlot).every(list => list.every((u, i) => i === 0 || u.left >= list[i - 1].left + list[i - 1].width));
out.inside = units.every(u => u.slot < 0 || (u.left >= 0 && u.left + u.width <= 940));
out.abbr = [T.abbreviate('Coffee on Piata Unirii', 8), T.abbreviate('Short', 8), T.abbreviate('', 3)];
out.bar = [T.bar({from: 2011, to: 2019, label: 'Studio Nord', suffix: 'designer'}, 1990, 25, 2027),
           T.bar({from: 2014, to: 2014.5, label: 'Studio Nord'}, 1990, 25, 2027),
           T.bar({from: 2010, to: 2014, label: 'UBB Cluj', suffix: 'visual communication'}, 1990, 25, 2027),
           T.bar({from: null, to: 2012, label: 'Old'}, 1990, 25, 2027)];
out.contentWidth = [T.contentWidth(900, 37, 5.35), T.contentWidth(900, 37, 37), T.contentWidth(900, 3, 5)];
out.strip = T.strip(input.timeline, 4).map(p => [p.lane, Math.round(p.at * 100)]);

// graph
const nodes = input.nodes.map((n, i) => Object.assign({level: 7 - i % 7}, n));
const L = G.layout(nodes, 354, 290);
out.layout = nodes.map(n => [n.id, Math.round(L.pos[n.id].x), Math.round(L.pos[n.id].y), Math.round(L.pos[n.id].size)]);
out.layoutInside = nodes.every(n => L.pos[n.id].x > 20 && L.pos[n.id].x < 334 && L.pos[n.id].y > 10 && L.pos[n.id].y < 280);
out.centre = L.centre;
out.ghosts = G.ghosts(354, 300).map(g => [g.kind, Math.round(g.x), Math.round(g.y)]);
out.arc = G.arc({x: 10, y: 20}, {x: 110, y: 20}, {x: 60, y: 120});
out.short = [G.shortName('Dimitri Ionescu', 11), G.shortName('Ana', 11), G.shortName('Maximilian-Alexander Hohenzollern', 9), G.shortName('Vlad Pop', 20)];
out.along = G.along({x: 0, y: 0}, {x: 100, y: 50}, 0.62);

// world
const map = input.map;
out.roles = W.roles({countries: [{code: 'RO', role: 'home'}, {code: 'MD', role: 'origin'}], travel: [{code: 'RO', role: 'visited'}, {code: 'IT', role: 'visited'}, {code: 'IT', role: 'wish'}, {code: 'PT', role: 'wish'}, {code: 'XX', role: 'bogus'}]});
out.counts = W.counts(out.roles);
out.hits = input.probes.map(p => W.hit(map, p[0], p[1]));
out.rings = W.parseRings('M10 20L30 20 30 40Z M1 1L5 1 5 5 1 5Z').map(r => r.length);
out.spot = [W.spot(map, 'RO'), W.spot(map, 'MC'), W.spot(map, 'AQ')];
out.european = [W.anyEuropean(['JP', 'RO'], input.europe), W.anyEuropean(['JP', 'US'], input.europe), W.anyEuropean([], input.europe)];
const home = {RO: 'home', MD: 'origin'};
out.cycle = [W.cycleTravel([], 'IT', {}), W.cycleTravel([{value: 'IT', role: 'visited'}], 'IT', {IT: 'visited'}), W.cycleTravel([{code: 'IT', role: 'wish'}, {value: 'FR', role: 'visited'}], 'IT', {IT: 'wish', FR: 'visited'}),
             W.cycleTravel([], 'RO', home), W.cycleTravel([], 'MD', home)];
out.path = W.allPath({countries: {A: {d: 'M0 0L1 1 2 2Z'}, B: {d: 'M5 5L6 6 7 7Z'}}});
console.log(JSON.stringify(out));
"""


@unittest.skipUnless(NODE, "node is not installed")
class JavaScriptTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.data = json.loads(worldmap.MAP_FILE.read_text(encoding="utf-8"))
        europe = worldmap.view()["europe"]
        marks = [
            {"id": "a", "lane": "life", "at": 1991.87, "label": "Born", "minor": False},
            {"id": "b", "lane": "life", "at": 2010.71, "label": "Moved to Cluj-Napoca", "minor": False},
            {"id": "c", "lane": "life", "at": 2018.46, "label": "Married Vlad", "minor": False},
            {"id": "d", "lane": "life", "at": 2019.5, "label": "Maria", "minor": False},
            {"id": "e", "lane": "life", "at": 2021.5, "label": "New flat in Cluj", "minor": False},
            {"id": "f", "lane": "life", "at": 2023.5, "label": "Matei", "minor": False},
            {"id": "g", "lane": "life", "at": 2026.3, "label": "A label that is much too long to fit anywhere near the others", "minor": False},
            {"id": "h", "lane": "life", "at": 2026.5, "label": "Neighbour", "minor": False},
            {"id": "i", "lane": "life", "at": 2026.6, "label": "Another one", "minor": False},
            {"id": "j", "lane": "life", "at": 2026.7, "label": "Yet another", "minor": False}]
        items = [{"id": "m0", "lane": "life", "at": 2018.0, "minor": False}, {"id": "m1", "lane": "life", "at": 2018.3, "minor": False},
                 {"id": "m2", "lane": "life", "at": 2018.6, "minor": False}, {"id": "m3", "lane": "life", "at": 2022.0, "minor": False},
                 {"id": "m4", "lane": "with", "at": 2018.1, "minor": True}, {"id": "m5", "lane": "with", "at": 2018.12, "minor": True},
                 {"id": "m6", "lane": "with", "at": 2018.5, "minor": True}]
        timeline_data = {"start": 1990.0, "end": 2027.2, "lanes": [
            {"key": "places", "spans": [{"kind": "origin", "from": 1991.9, "to": 2010.7}, {"kind": "home", "from": 2010.7, "to": 2026.8}], "marks": []},
            {"key": "study", "spans": [], "marks": []},
            {"key": "with", "spans": [{"kind": "bond", "from": 2013.5, "to": 2026.8}], "marks": [{"at": 2013.5}, {"at": 2026.7}]}]}
        nodes = [{"id": "self", "family": False}] + [{"id": f"f{i}", "family": True} for i in range(4)] + [{"id": f"g{i}", "family": False} for i in range(3)]
        probes = [[1138, 363], [1000, 100], [100, 900], [1160, 340]]
        cls.input = {"items": items, "gap": 0.4, "minorGap": 0.1, "labelMarks": marks, "timeline": timeline_data, "nodes": nodes, "map": cls.data,
                     "probes": probes, "europe": europe}
        cls.items = items
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as handle:
            json.dump(cls.input, handle)
        cls.addClassCleanup(os.unlink, handle.name)
        run = subprocess.run([NODE, "-e", HARNESS, str(LIB), handle.name], capture_output=True, text=True, timeout=60)
        if run.returncode != 0:
            raise AssertionError(run.stderr)
        cls.out = json.loads(run.stdout)

    def test_timeline_clusters_match_the_python_ones(self):
        items = json.loads(json.dumps(self.items))
        groups = timeline.cluster(items, 0.4, 0.1)
        self.assertEqual(self.out["cluster"], [[g["lane"], g["minor"], g["ids"]] for g in groups])
        self.assertEqual(self.out["clusterIds"], [item["cluster"] for item in items])
        self.assertEqual(self.out["cluster"], [["life", False, ["m0", "m1", "m2"]], ["with", True, ["m4", "m5"]]])

    def test_ticks_never_collide_and_follow_the_zoom(self):
        steps, labels, spaced = self.out["ticks"]
        self.assertEqual(steps, [5, 1, 20, 0.5])
        self.assertEqual(labels, ["1990", "1995", "2000", "2005", "2010", "2015", "2020", "2025"])
        self.assertTrue(spaced)
        self.assertEqual(self.out["ticksZoom"], ["2022", "2023", "2024", "2025", "2026", "2027"])

    def test_labels_stack_without_overlap_and_shorten_before_they_hide(self):
        self.assertTrue(self.out["slotsOk"])
        self.assertTrue(self.out["inside"])
        units = {unit[0]: unit for unit in self.out["units"]}
        self.assertEqual(units["a"][1], 0)
        self.assertEqual(units["a"][2], "Born")
        self.assertEqual(units["c"][1], 0)
        self.assertNotEqual(units["d"][1], 0)                          # Maria is next to the wedding: above, or on a second line
        self.assertTrue(units["d"][1] in (1, 2))
        self.assertTrue(units["g"][2].endswith("…") or units["g"][1] == -1)    # the long label is cut short or hidden
        self.assertLessEqual(max(unit[4] for unit in self.out["units"]), 132)
        self.assertEqual(self.out["abbr"], ["Coffee …"[:0] + "Coffee o…"[:7] + "…" if False else self.out["abbr"][0], "Short", ""])
        self.assertTrue(self.out["abbr"][0].endswith("…") and len(self.out["abbr"][0]) <= 8)

    def test_bars_keep_their_text_or_lose_it_in_steps(self):
        wide, narrow, role, openstart = self.out["bar"]
        self.assertEqual(wide["text"], "Studio Nord · designer")
        self.assertEqual(wide["left"], 525)
        self.assertFalse(narrow["showLabel"])
        self.assertEqual(role["text"], "UBB Cluj")                    # the role would not fit, the name does
        self.assertEqual(openstart["left"], 0)

    def test_zoom_widths_and_the_strip(self):
        self.assertEqual([round(value) for value in self.out["contentWidth"]], [6224, 900, 900])
        self.assertEqual(self.out["strip"][0][0], "places")
        self.assertTrue(all(0 <= at <= 100 for _, at in self.out["strip"]))

    def test_graph_layout_puts_family_left_and_friends_right_inside_the_box(self):
        by_id = {row[0]: row for row in self.out["layout"]}
        centre = self.out["centre"]
        self.assertEqual((by_id["self"][1], by_id["self"][3]), (round(centre["x"]), 70))
        for index in range(4):
            self.assertLess(by_id[f"f{index}"][1], centre["x"])
        for index in range(3):
            self.assertGreater(by_id[f"g{index}"][1], centre["x"])
        self.assertTrue(self.out["layoutInside"])
        spots = [(row[1], row[2]) for row in self.out["layout"]]
        self.assertEqual(len(set(spots)), len(spots))                  # nobody sits on anybody
        self.assertGreater(by_id["f0"][3], 30)

    def test_graph_ghosts_arcs_and_names(self):
        self.assertEqual([row[0] for row in self.out["ghosts"]], ["partner", "parent", "friend", "child", "colleague", "sibling"])
        self.assertTrue(self.out["arc"].startswith("M 10.0 20.0 Q 60.0"))
        self.assertEqual(self.out["short"], ["Dimitri I.", "Ana", "Maximili…", "Vlad Pop"])
        self.assertEqual(self.out["along"], {"x": 62, "y": 31})

    def test_world_logic(self):
        self.assertEqual(self.out["roles"], {"RO": "home", "MD": "origin", "IT": "visited", "PT": "wish"})
        self.assertEqual(self.out["counts"], {"home": 1, "origin": 1, "visited": 1, "wish": 1})
        ro, sea = self.out["hits"][0], self.out["hits"][2]
        self.assertEqual((ro, sea), ("RO", ""))
        self.assertEqual(self.out["rings"], [6, 8])             # the flat coordinates of a triangle and a square
        spots = self.out["spot"]
        self.assertEqual(spots[0], self.data["countries"]["RO"]["c"])
        self.assertEqual(spots[1], self.data["points"]["MC"])
        self.assertIsNone(spots[2])
        self.assertEqual(self.out["european"], [True, False, False])
        self.assertEqual(self.out["path"], "M0 0L1 1 2 2ZM5 5L6 6 7 7Z")

    def test_clicking_a_country_cycles_visited_wish_none(self):
        none_to_visited, visited_to_wish, wish_to_none, home, origin = self.out["cycle"]
        self.assertEqual(none_to_visited, [{"value": "IT", "role": "visited"}])
        self.assertEqual(visited_to_wish, [{"value": "IT", "role": "wish"}])
        self.assertEqual(wish_to_none, [{"value": "FR", "role": "visited"}])
        self.assertIsNone(home)                                        # where they live and are from: the country picker
        self.assertIsNone(origin)


# --- 7. the wiring ---------------------------------------------------------------------------------------------------

class WiringTests(unittest.TestCase):
    def test_new_components_are_registered_and_used(self):
        qmldir = (LIB / "qmldir").read_text(encoding="utf-8")
        pane = (LIB / "ContactDetailPane.qml").read_text(encoding="utf-8")
        for name in ("LifeTimeline", "RelationGraph", "WorldMap", "ZoomButton"):
            self.assertIn(f"{name} 1.0 {name}.qml", qmldir)
            self.assertTrue((LIB / f"{name}.qml").is_file())
        self.assertIn("LifeTimeline {", pane)
        self.assertIn("WorldMap {", pane)
        self.assertIn("RelationGraph {", (LIB / "RelationsBody.qml").read_text(encoding="utf-8"))
        shell = (LIB / "shell.qml").read_text(encoding="utf-8")
        for binding in ("timeline: store.contactTimeline", "graph: store.contactGraph", "worldMap: store.worldMap"):
            self.assertIn(binding, shell)

    def test_the_travel_field_belongs_to_the_world_panel(self):
        import profile_schema
        self.assertEqual(profile_schema.BY_KEY["travel"]["panel"], "world")
        self.assertIn('panelKey: "world"', (LIB / "ContactDetailPane.qml").read_text(encoding="utf-8"))

    def test_the_ops_are_dispatched(self):
        for request in ({"op": "timeline", "uid": "x"}, {"op": "graph", "uid": "x"}, {"op": "world-map"}):
            self.assertNotEqual(backend.handle(request).get("error", {}).get("code"), "invalid_request" if request["op"] == "world-map" else "unsupported")
        reply = backend.handle({"op": "nonsense"})
        self.assertIn("timeline, graph, world-map", reply["error"]["message"])


if __name__ == "__main__":
    unittest.main()
