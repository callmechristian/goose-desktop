#!/usr/bin/env python3
"""Tests for the enrichment engine.

Run with the app interpreter:
    ~/.local/share/goose-contacts/venv/bin/python -B test_enrich.py

Every test runs against temp XDG_DATA_HOME and XDG_STATE_HOME directories. The Gaggle and Mailgoose
fixtures use the real CREATE statements (copied with `sqlite3 -readonly <db> .schema <table>`, no rows);
people, numbers and messages are fictional. No phone, no network.
"""

from contextlib import closing
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

LIB = Path(__file__).resolve().parent
sys.path.insert(0, str(LIB))

import activity  # noqa: E402
import backend  # noqa: E402
import enrichers  # noqa: E402
import llm  # noqa: E402
import merge  # noqa: E402
import vobject  # noqa: E402

GAGGLE_SCHEMA = """CREATE TABLE people (
	id           INTEGER PRIMARY KEY,
	display_name TEXT NOT NULL DEFAULT '',
	pinned       INTEGER NOT NULL DEFAULT 0,
	created_at   INTEGER NOT NULL
);
CREATE TABLE identities (
	id           INTEGER PRIMARY KEY,
	person_id    INTEGER REFERENCES people(id),
	account_id   INTEGER NOT NULL REFERENCES accounts(id),
	network      TEXT NOT NULL,
	external_id  TEXT NOT NULL,
	phone        TEXT NOT NULL DEFAULT '',
	username     TEXT NOT NULL DEFAULT '',
	display_name TEXT NOT NULL DEFAULT '',
	is_self      INTEGER NOT NULL DEFAULT 0,
	UNIQUE (account_id, external_id)
);
CREATE INDEX identities_phone ON identities(phone) WHERE phone <> '';
CREATE INDEX identities_person ON identities(person_id);
CREATE TABLE chats (
	id                   INTEGER PRIMARY KEY,
	account_id           INTEGER NOT NULL REFERENCES accounts(id),
	network              TEXT NOT NULL,
	external_id          TEXT NOT NULL,
	kind                 TEXT NOT NULL,
	title                TEXT NOT NULL DEFAULT '',
	person_id            INTEGER REFERENCES people(id),
	peer_identity_id     INTEGER REFERENCES identities(id),
	quiet                INTEGER NOT NULL DEFAULT 0,
	ghost                TEXT NOT NULL DEFAULT 'inherit',
	last_message_at      INTEGER,
	last_read_message_id INTEGER NOT NULL DEFAULT 0,
	UNIQUE (account_id, external_id)
);
CREATE INDEX chats_person ON chats(person_id);
CREATE INDEX chats_peer ON chats(peer_identity_id);
CREATE TABLE messages (
	id                  INTEGER PRIMARY KEY,
	chat_id             INTEGER NOT NULL REFERENCES chats(id),
	external_id         TEXT,
	sender_identity_id  INTEGER REFERENCES identities(id),
	from_me             INTEGER NOT NULL,
	sent_at             INTEGER NOT NULL,
	received_at         INTEGER NOT NULL,
	kind                TEXT NOT NULL,
	text                TEXT NOT NULL DEFAULT '',
	reply_to_message_id INTEGER REFERENCES messages(id),
	forwarded           INTEGER NOT NULL DEFAULT 0,
	edited_at           INTEGER,
	deleted_at          INTEGER,
	status              TEXT NOT NULL,
	error               TEXT NOT NULL DEFAULT '',
	request_id          TEXT,
	raw                 BLOB
);
CREATE UNIQUE INDEX messages_chat_external ON messages(chat_id, external_id);
CREATE UNIQUE INDEX messages_request ON messages(request_id) WHERE request_id IS NOT NULL;
CREATE INDEX messages_chat_sent ON messages(chat_id, sent_at, id);
CREATE INDEX messages_external ON messages(external_id);
CREATE TABLE accounts (
	id            INTEGER PRIMARY KEY,
	network       TEXT NOT NULL,
	external_id   TEXT NOT NULL DEFAULT '',
	display_name  TEXT NOT NULL DEFAULT '',
	self_phone    TEXT NOT NULL DEFAULT '',
	self_username TEXT NOT NULL DEFAULT '',
	state         TEXT NOT NULL DEFAULT 'logged_out',
	detail        TEXT NOT NULL DEFAULT '',
	linked_at     INTEGER
);
"""
MAIL_SCHEMA = """CREATE TABLE senders (
    account TEXT NOT NULL REFERENCES accounts (name) ON DELETE CASCADE,
    addr TEXT NOT NULL,
    domain TEXT NOT NULL,
    display_name TEXT,
    class TEXT NOT NULL
        CHECK (class IN ('person', 'stream', 'receipt', 'alert', 'blocked', 'unknown')),
    stream TEXT,
    reason TEXT NOT NULL,
    decided_by TEXT NOT NULL CHECK (decided_by IN ('bootstrap', 'rules', 'user', 'agent')),
    sent_to_count INTEGER NOT NULL DEFAULT 0,
    received_count INTEGER NOT NULL DEFAULT 0,
    opened_local INTEGER NOT NULL DEFAULT 0,
    unsub_kind TEXT NOT NULL DEFAULT 'none'
        CHECK (unsub_kind IN ('none', 'one_click', 'https', 'mailto')),
    first_seen INTEGER,
    last_seen INTEGER,
    PRIMARY KEY (account, addr)
);
CREATE INDEX senders_by_domain ON senders (account, domain);
CREATE TABLE gm_messages (
    id INTEGER PRIMARY KEY,
    account TEXT NOT NULL REFERENCES accounts (name) ON DELETE CASCADE,
    gm_msgid INTEGER NOT NULL,
    gm_thrid INTEGER,
    conv_id INTEGER,
    message_id TEXT,
    subject TEXT,
    from_addr TEXT NOT NULL DEFAULT '',
    to_addr TEXT NOT NULL DEFAULT '',
    cc_addr TEXT NOT NULL DEFAULT '',
    bcc_addr TEXT NOT NULL DEFAULT '',
    date INTEGER,
    internaldate INTEGER NOT NULL,
    size INTEGER NOT NULL DEFAULT 0,
    flags TEXT NOT NULL DEFAULT '',
    modseq INTEGER NOT NULL DEFAULT 0,
    is_mine INTEGER NOT NULL DEFAULT 0,
    has_attachments INTEGER NOT NULL DEFAULT 0,
    bodystructure TEXT,
    snippet TEXT NOT NULL DEFAULT '',
    body_state TEXT NOT NULL DEFAULT 'none'
        CHECK (body_state IN ('none', 'queued', 'cached', 'too_large', 'failed')),
    first_seen_at INTEGER NOT NULL DEFAULT (unixepoch()),
    initial_sync INTEGER NOT NULL DEFAULT 0,
    -- 1B: lowercase bare address of the first From entry (sender ledger key)
    sender TEXT NOT NULL DEFAULT '',
    -- 1B: when (ms) the last UID mapping went away; NULL while mapped. Set by
    -- remove_uids / reset_mailbox, cleared by an upsert; purge_unmapped only
    -- deletes rows unmapped before the verified pass began.
    unmapped_at INTEGER,
    UNIQUE (account, gm_msgid)
);
CREATE INDEX gm_messages_by_date ON gm_messages (account, internaldate DESC);
CREATE INDEX gm_messages_by_thrid ON gm_messages (account, gm_thrid);
CREATE INDEX gm_messages_by_conv ON gm_messages (account, conv_id, internaldate);
CREATE INDEX gm_messages_by_message_id ON gm_messages (account, message_id);
CREATE INDEX gm_messages_body_queue ON gm_messages (account, body_state, internaldate DESC);
CREATE INDEX gm_messages_by_sender ON gm_messages (account, sender);
CREATE INDEX gm_messages_mine ON gm_messages (account) WHERE is_mine = 1;
"""


NOW = time.time()
CALLS_XML = """<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<calls count="4">
  <call number="+40755000001" duration="12" date="{d1}" type="2" contact_name="Gigi Test" />
  <call number="0755 000 002" duration="75" date="{d2}" type="1" contact_name="(Unknown)" />
  <call number="+40755000003" duration="5" date="{d3}" type="3" contact_name="" />
  <call number="7878" duration="30" date="{d3}" type="1" contact_name="" />
</calls>
"""
SMS_XML = """<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<smses count="3">
  <sms address="+40755000001" date="{d1}" type="1" body="SECRET BODY" contact_name="Gigi Test" />
  <sms address="+40755000001" date="{d2}" type="2" body="SECRET REPLY" contact_name="Gigi Test" />
  <sms address="+40755000003" date="{d3}" type="1" body="hello" contact_name="" />
</smses>
"""


def ms(days):
    return int((NOW - days * 86400) * 1000)


def sec(days):
    return int(NOW - days * 86400)


def vcf(uid, fn, *lines):
    return "\r\n".join(["BEGIN:VCARD", "VERSION:3.0", f"UID:{uid}", f"FN:{fn}", *lines, "END:VCARD"]) + "\r\n"


def every_one_a_person(prompt, timeout=0):
    """Stands in for the model: the mail gate (CONTACTS-HUB.md 9.2) calls llm.run_model, never the real thing."""
    ids = re.findall(r'"id":"(c\d+)"', prompt)
    results = [{"id": key, "kind": "person", "tier": None, "confidence": 0.9, "name_fix": None,
                "note_add": None, "reason": "test"} for key in ids]
    return {"result": json.dumps({"results": results}), "usage": {"input_tokens": 1, "output_tokens": 1}}


class EnrichCase(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="goose-contacts-enrich-test-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.saved = {name: os.environ.get(name) for name in ("XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CONFIG_HOME")}
        os.environ["XDG_DATA_HOME"] = str(self.tmp / "data")
        os.environ["XDG_STATE_HOME"] = str(self.tmp / "state")
        os.environ["XDG_CONFIG_HOME"] = str(self.tmp / "config")
        self.addCleanup(self.restore_env)
        patcher = mock.patch.object(llm, "run_model", side_effect=every_one_a_person)
        self.model = patcher.start()
        self.addCleanup(patcher.stop)
        self.store = backend.Store()
        self.vdir = self.store.vdir

    def restore_env(self):
        for name, value in self.saved.items():
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value

    def live(self, uid, text):
        (self.vdir / f"{uid}.vcf").write_text(text, encoding="utf-8")

    def card(self, uid):
        return vobject.readOne((self.vdir / f"{uid}.vcf").read_text(encoding="utf-8"))

    def values(self, uid, name):
        return [str(prop.value) for prop in self.card(uid).contents.get(name, [])]

    def review(self, kind=None):
        found = merge.review(self.store)
        return [group for group in found["groups"] if kind in (None, group["kind"])]

    def group_for(self, kind, fn=None):
        found = [g for g in self.review(kind) if fn in (None, g["merged"]["fn"], g["members"][-1]["fn"])]
        self.assertEqual(len(found), 1, (kind, fn, [g["members"][-1]["fn"] for g in self.review()]))
        return found[0]

    # --- fixtures -------------------------------------------------------------------

    def build_gaggle(self, mutate=None):
        path = self.tmp / "data/gaggle/gaggle.db"
        path.parent.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(path)
        db.executescript(GAGGLE_SCHEMA)
        db.executemany("INSERT INTO accounts (id, network, external_id) VALUES (?, ?, '')",
                       [(1, "whatsapp"), (2, "telegram")])
        db.executemany("INSERT INTO people (id, display_name, created_at) VALUES (?, ?, 0)",
                       [(1, "Ana Popescu"), (2, "Bob Maes"), (3, "Cora New"), (4, ""), (5, "Group Only")])
        db.executemany(
            "INSERT INTO identities (id, person_id, account_id, network, external_id, phone, username,"
            " display_name, is_self) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
            [(1, 1, 1, "whatsapp", "w1", "+40722123456", "", "Ana", 0),
             (2, 1, 2, "telegram", "t1", "", "ana_p", "Ana P", 0),
             (3, 2, 1, "whatsapp", "w3", "+32470123456", "", "Bob", 0),
             (4, 3, 1, "whatsapp", "w4", "+40733111222", "", "Cora", 0),
             (5, 4, 1, "whatsapp", "w5", "+40744000111", "", "", 0),
             (6, 5, 1, "whatsapp", "w6", "+40755999000", "", "Group Only", 0),
             (7, 1, 1, "whatsapp", "w7", "+40700000000", "", "Me", 1)])
        db.executemany(
            "INSERT INTO chats (id, account_id, network, external_id, kind, person_id, peer_identity_id)"
            " VALUES (?, ?, ?, ?, ?, ?, ?)",
            [(1, 1, "whatsapp", "c1", "direct", 1, 1), (2, 2, "telegram", "c2", "direct", 1, 2),
             (3, 1, "whatsapp", "c3", "direct", None, 3), (4, 1, "whatsapp", "c4", "direct", 3, 4),
             (5, 1, "whatsapp", "c5", "direct", 4, 5), (6, 1, "whatsapp", "c6", "group", None, None)])
        messages = [(1, 0, 1), (1, 0, 3), (1, 0, 200), (1, 1, 2), (1, 1, 4),
                    (2, 0, 5), (2, 1, 6),
                    (3, 0, 1), (3, 0, 2),
                    (4, 0, 10), (4, 1, 11),
                    (5, 0, 20), (5, 1, 21),
                    (6, 0, 1), (6, 1, 1)]
        for number, (chat, from_me, days) in enumerate(messages, 1):
            db.execute("INSERT INTO messages (id, chat_id, from_me, sent_at, received_at, kind, text, status)"
                       " VALUES (?, ?, ?, ?, 0, 'text', 'PRIVATE TEXT', 'sent')", (number, chat, from_me, ms(days)))
        db.execute("INSERT INTO messages (id, chat_id, from_me, sent_at, received_at, kind, status, deleted_at)"
                   " VALUES (99, 3, 1, ?, 0, 'text', 'sent', 5)", (ms(1),))  # deleted: not a reply
        if mutate:
            mutate(db)
        db.commit()
        db.close()

    def build_mail(self, version=6):
        path = self.tmp / "data/mailgoose/mailgoose.db"
        path.parent.mkdir(parents=True, exist_ok=True)
        db = sqlite3.connect(path)
        db.executescript(MAIL_SCHEMA)
        rows = [("a", "dora@example.com", "example.com", "Dorothea T.", "person", 2, 3, sec(300), sec(2)),
                ("a", "erin@example.org", "example.org", "Erin Fox", "person", 1, 1, sec(100), sec(3)),
                ("a", "finn@example.org", "example.org", "Finn", "person", 0, 4, sec(50), sec(1)),
                ("a", "news@example.net", "example.net", "News", "stream", 0, 30, sec(50), sec(1)),
                ("b", "erin@example.org", "example.org", "", "person", 1, 0, None, None)]
        db.executemany("INSERT INTO senders (account, addr, domain, display_name, class, reason, decided_by,"
                       " sent_to_count, received_count, first_seen, last_seen)"
                       " VALUES (?, ?, ?, ?, ?, 'test', 'user', ?, ?, ?, ?)", rows)

        def address(name, addr):
            return f"{name}\x1f{addr}"
        mail = [("a", 1, "", address("Erin Fox", "erin@example.org"), "", 1, sec(40), ""),
                ("a", 2, "", address("Erin Fox", "ERIN@example.org") + "\x1e" + address("", "x@y.z"), "", 1, sec(5), ""),
                ("a", 3, "", address("Erin Fox", "erin@example.org"), "", 1, sec(1), "\\Draft"),
                ("a", 4, "erin@example.org", "", "", 0, sec(3), ""),
                ("a", 5, "dora@example.com", "", "", 0, sec(2), "")]
        for account, number, sender, to_addr, cc, mine, date, flags in mail:
            db.execute("INSERT INTO gm_messages (account, gm_msgid, sender, from_addr, to_addr, cc_addr,"
                       " is_mine, internaldate, flags) VALUES (?, ?, ?, '', ?, ?, ?, ?, ?)",
                       (account, number, sender, to_addr, cc, mine, date, flags))
        db.execute(f"PRAGMA user_version = {version}")
        db.commit()
        db.close()

    def xml(self, name, text):
        path = self.tmp / name
        path.write_text(text.format(d1=ms(1), d2=ms(2), d3=ms(3)), encoding="utf-8")
        return str(path)

    def activity_rows(self):
        with closing(sqlite3.connect(activity.db_path())) as db:
            return db.execute("SELECT origin, channel, uid, first_at, last_at, count_total, count_90d, sent,"
                              " received FROM activity ORDER BY origin, channel").fetchall()


class GaggleTests(EnrichCase):
    def setUp(self):
        super().setUp()
        self.live("ana", vcf("ana", "Ana Popescu", "TEL;TYPE=CELL:0722 123 456", "ORG:Atelier"))
        self.live("bob", vcf("bob", "Robert Maes", "TEL;TYPE=CELL:+32 470 12 34 56"))
        self.build_gaggle()

    def run_gaggle(self):
        return enrichers.run(self.store, "gaggle")["sources"]["gaggle"]

    def test_counts_and_kinds(self):
        result = self.run_gaggle()
        self.assertEqual({key: result[key] for key in ("ok", "scanned", "staged", "relevant", "matched", "errors")},
                         {"ok": True, "scanned": 4, "staged": 4, "relevant": 3, "matched": 2, "errors": 0})
        review = merge.review(self.store)
        self.assertEqual(review["counts"]["enrich"], 2)
        self.assertEqual(review["counts"]["new"], 1)
        self.assertEqual(review["counts"]["unsaved"], 1)
        self.assertEqual(self.group_for("new")["members"][-1]["fn"], "Cora New")
        unsaved = self.group_for("unsaved")
        self.assertEqual(unsaved["members"][0]["phones"], ["+40744000111"])
        self.assertNotIn("Group Only", json.dumps(review))  # group chats never make cards
        self.assertNotIn("+40700000000", json.dumps(review))  # nor does the user's own number

    def test_enrich_keeps_name_and_only_adds(self):
        self.run_gaggle()
        ana = self.group_for("enrich", "Ana Popescu")
        self.assertEqual(ana["survivor"], "ana")
        self.assertEqual(ana["changes"], {"telegram": ["ana_p"]})
        self.assertEqual(ana["merged"]["fn"], "Ana Popescu")
        bob = self.group_for("enrich", "Robert Maes")
        self.assertEqual(bob["changes"], {"name": "Bob Maes"})
        self.assertEqual(bob["merged"]["fn"], "Robert Maes")
        self.assertEqual(bob["merged"]["nicknames"], ["Bob Maes"])
        result = merge.apply(self.store, {"enrich": [ana["id"], bob["id"]]})
        self.assertEqual((sorted(result["written"]), result["applied"]["enrich"]), (["ana", "bob"], 2))
        self.assertEqual(self.values("ana", "fn"), ["Ana Popescu"])
        self.assertEqual(self.card("ana").org.value, ["Atelier"])
        self.assertEqual(self.values("ana", "tel"), ["+40722123456"])
        self.assertEqual(self.values("ana", "impp"), ["https://t.me/ana_p"])
        self.assertIn("gaggle:1", self.values("ana", "x-goose-origin"))
        self.assertEqual(self.values("bob", "fn"), ["Robert Maes"])
        self.assertEqual(self.values("bob", "nickname"), ["Bob Maes"])
        self.assertEqual(self.values("bob", "x-goose-relevant"), [])

    def test_enrich_without_names(self):
        self.run_gaggle()
        ana = self.group_for("enrich", "Ana Popescu")
        bob = self.group_for("enrich", "Robert Maes")
        result = merge.apply(self.store, {"enrich": [{"id": ana["id"], "names": True},
                                                      {"id": bob["id"], "names": False}]})
        self.assertEqual((sorted(result["written"]), result["applied"]["enrich"], result["skipped"]), (["ana", "bob"], 2, []))
        self.assertEqual(self.values("ana", "impp"), ["https://t.me/ana_p"])  # the other details still go in
        self.assertEqual(self.values("bob", "nickname"), [])  # the noisy name was not offered
        self.assertEqual(self.values("bob", "fn"), ["Robert Maes"])
        self.assertIn("gaggle:2", self.values("bob", "x-goose-origin"))  # the source card is absorbed anyway
        self.assertEqual(self.review("enrich"), [])
        self.run_gaggle()
        self.assertEqual(self.review("enrich"), [])  # and it does not come back

    def test_enrich_entries_may_mix_ids_and_objects(self):
        self.run_gaggle()
        ana = self.group_for("enrich", "Ana Popescu")
        bob = self.group_for("enrich", "Robert Maes")
        result = merge.apply(self.store, {"enrich": [ana["id"], {"id": bob["id"]}]})
        self.assertEqual(result["applied"]["enrich"], 2)
        self.assertEqual(self.values("bob", "nickname"), ["Bob Maes"])  # names default to on
        for bad in ([{"id": bob["id"], "names": "no"}], [{"id": bob["id"], "fn": "x"}], [{"names": False}],
                    [{"id": "zz", "names": False}], "all", [7]):
            with self.assertRaises(backend.ContactError):
                merge.apply(self.store, {"enrich": bad})

    def test_idempotent_before_and_after_apply(self):
        self.run_gaggle()
        before = sorted(group["id"] for group in self.review())
        again = self.run_gaggle()
        self.assertEqual((again["staged"], again["skipped"]), (0, 4))
        self.assertEqual(sorted(group["id"] for group in self.review()), before)
        enrich = [g["id"] for g in self.review("enrich")]
        merge.apply(self.store, {"enrich": enrich})
        later = self.run_gaggle()
        self.assertEqual(later["staged"], 0)
        self.assertEqual(len(self.review("enrich")), 0)

    def test_unsaved_apply_takes_the_typed_name(self):
        self.run_gaggle()
        unsaved = self.group_for("unsaved")
        self.assertEqual(merge.apply(self.store, {"unsaved": [{"id": unsaved["id"], "fn": "  Dar   Vlad "}]})
                         ["applied"]["unsaved"], 1)
        uid = next(card.stem for card in self.vdir.glob("*.vcf") if card.stem not in ("ana", "bob")
                   and "+40744000111" in card.read_text())
        self.assertEqual(self.values(uid, "fn"), ["Dar Vlad"])
        self.assertEqual(self.card(uid).n.value.family, "Vlad")
        self.assertEqual(self.values(uid, "x-goose-origin"), ["gaggle:4"])
        self.assertEqual(self.values(uid, "x-goose-relevant"), [])
        self.assertEqual(self.run_gaggle()["staged"], 0)  # the origin is live now
        for bad in ([{"id": unsaved["id"]}], [{"id": unsaved["id"], "fn": "  "}], [{"id": "zz", "fn": "x"}]):
            with self.assertRaises(backend.ContactError):
                merge.apply(self.store, {"unsaved": bad})

    def test_new_and_unsaved_do_not_cross_kinds(self):
        self.run_gaggle()
        new = self.group_for("new")
        unsaved = self.group_for("unsaved")
        skipped = merge.apply(self.store, {"import": [unsaved["id"]], "unsaved": [{"id": new["id"], "fn": "X"}]})
        self.assertEqual(sorted(item["reason"] for item in skipped["skipped"]), ["wrong_kind", "wrong_kind"])
        self.assertEqual(merge.apply(self.store, {"import": "all"})["applied"]["import"], 1)

    def test_rejections_stick(self):
        self.run_gaggle()
        enrich = self.group_for("enrich", "Robert Maes")
        unsaved = self.group_for("unsaved")
        result = merge.apply(self.store, {"reject": [enrich["id"], unsaved["id"]]})
        self.assertEqual(len(result["rejected"]), 2)
        again = self.run_gaggle()
        self.assertEqual(again["staged"], 0)
        review = merge.review(self.store)
        self.assertEqual((review["counts"].get("enrich"), review["counts"].get("unsaved")), (1, None))
        self.assertEqual(review["counts"]["new"], 1)

    def test_changed_card_resurfaces_after_rejection(self):
        self.run_gaggle()
        merge.apply(self.store, {"reject": [self.group_for("enrich", "Robert Maes")["id"]]})
        self.assertEqual(self.run_gaggle()["staged"], 0)
        with closing(sqlite3.connect(self.tmp / "data/gaggle/gaggle.db")) as db, db:
            db.execute("INSERT INTO identities (id, person_id, account_id, network, external_id, phone)"
                       " VALUES (50, 2, 1, 'whatsapp', 'w50', '+32470999888')")
        self.assertEqual(self.run_gaggle()["staged"], 1)
        self.assertEqual(self.group_for("enrich", "Robert Maes")["changes"]["phones"], ["+32470999888"])

    def test_activity_rows(self):
        self.run_gaggle()
        rows = {(row[0], row[1]): row for row in self.activity_rows()}
        self.assertEqual(set(rows), {("gaggle:1", "whatsapp"), ("gaggle:1", "telegram"), ("gaggle:2", "whatsapp"),
                                     ("gaggle:3", "whatsapp"), ("gaggle:4", "whatsapp")})
        _, _, uid, first, last, total, recent, sent, received = rows[("gaggle:1", "whatsapp")]
        self.assertEqual((uid, total, sent, received, recent), ("ana", 5, 2, 3, 4))
        self.assertAlmostEqual(first, sec(200), delta=2)
        self.assertAlmostEqual(last, sec(1), delta=2)
        bob = rows[("gaggle:2", "whatsapp")]
        self.assertEqual((bob[2], bob[5], bob[7], bob[8]), ("bob", 2, 0, 2))  # the deleted reply does not count
        self.assertEqual(rows[("gaggle:3", "whatsapp")][2], "")  # unmatched: keyed by origin until added
        self.assertEqual(rows[("gaggle:1", "telegram")][5:], (2, 2, 1, 1))

    def test_activity_is_rebuilt_not_appended(self):
        self.run_gaggle()
        self.run_gaggle()
        self.assertEqual(len(self.activity_rows()), 5)
        self.assertEqual(sum(1 for row in self.activity_rows() if row[1] == "mail"), 0)

    def test_never_writes_gaggle_or_stores_text(self):
        path = self.tmp / "data/gaggle/gaggle.db"
        before = path.read_bytes()
        self.run_gaggle()
        self.assertEqual(path.read_bytes(), before)
        everything = b"".join(file.read_bytes() for file in (self.tmp / "state").rglob("*") if file.is_file())
        everything += b"".join(file.read_bytes() for file in (self.tmp / "data/contacts").glob("*"))
        self.assertNotIn(b"PRIVATE TEXT", everything)

    def test_schema_guard(self):
        path = self.tmp / "data/gaggle/gaggle.db"
        with closing(sqlite3.connect(path)) as db, db:
            db.execute("ALTER TABLE messages RENAME COLUMN from_me TO mine")
        with self.assertRaises(backend.ContactError) as raised:
            enrichers.run(self.store, "gaggle")
        self.assertEqual(raised.exception.code, "unsupported_schema")
        reply = backend.handle({"op": "enrich", "source": "gaggle"})
        self.assertFalse(reply["ok"])
        self.assertEqual(reply["error"]["code"], "unsupported_schema")
        self.assertFalse((self.vdir.parent / "staging").exists())
        self.assertFalse(activity.db_path().exists())
        every = enrichers.run(self.store, "all")["sources"]  # one bad source never hides the others
        self.assertEqual(every["gaggle"]["error"]["code"], "unsupported_schema")
        self.assertEqual(every["mail"]["error"]["code"], "source_not_found")

    def test_missing_database(self):
        (self.tmp / "data/gaggle/gaggle.db").unlink()
        with self.assertRaises(backend.ContactError) as raised:
            enrichers.run(self.store, "gaggle")
        self.assertEqual(raised.exception.code, "source_not_found")

    def test_held_back_while_an_import_is_pending(self):
        incoming = self.tmp / "g.vcf"
        incoming.write_text(vcf("g1", "Cora Nou", "TEL:+40733111222"), encoding="utf-8")
        merge.stage(self.store, "google", [str(incoming)])
        self.run_gaggle()
        review = merge.review(self.store)
        self.assertEqual(review["held"], 1)  # Cora arrives with the Google import instead of twice
        self.assertEqual(review["counts"]["new"], 1)
        self.assertEqual(self.group_for("new")["members"][-1]["source"], "google")


class MailTests(EnrichCase):
    def setUp(self):
        super().setUp()
        self.live("dora", vcf("dora", "Dora Test", "EMAIL;TYPE=HOME:Dora@Example.COM"))
        self.build_mail()

    def run_mail(self):
        return enrichers.run(self.store, "mail")["sources"]["mail"]

    def test_relevance_matching_and_counts(self):
        result = self.run_mail()
        self.assertEqual({key: result[key] for key in ("ok", "scanned", "staged", "relevant", "matched")},
                         {"ok": True, "scanned": 3, "staged": 2, "relevant": 2, "matched": 1})
        self.assertEqual(result["skipped"], 1)  # Finn only wrote to the user: not proposed
        review = merge.review(self.store)
        self.assertEqual((review["counts"]["enrich"], review["counts"]["new"]), (1, 1))
        dora = self.group_for("enrich")
        self.assertEqual(dora["survivor"], "dora")  # matched by casefolded e-mail
        self.assertEqual(dora["merged"]["nicknames"], ["Dorothea T."])
        self.assertEqual(dora["merged"]["fn"], "Dora Test")
        self.assertEqual(self.group_for("new")["members"][-1]["fn"], "Erin Fox")
        self.assertNotIn("finn@example.org", json.dumps(review))
        self.assertNotIn("news@example.net", json.dumps(review))

    def test_activity_from_senders_and_messages(self):
        self.run_mail()
        rows = {row[0]: row for row in self.activity_rows()}
        self.assertEqual(set(rows), {"mail:dora@example.com", "mail:erin@example.org", "mail:finn@example.org"})
        erin = rows["mail:erin@example.org"]
        self.assertEqual(erin[1], "mail")
        self.assertEqual((erin[5], erin[7], erin[8]), (3, 2, 1))  # sent_to_count adds up over accounts
        self.assertAlmostEqual(erin[3], sec(100), delta=2)  # first seen from the senders ledger
        self.assertAlmostEqual(erin[4], sec(3), delta=2)  # last: the received mail; the draft is ignored
        self.assertEqual(erin[6], 3)  # two sent and one received within 90 days
        self.assertEqual(rows["mail:dora@example.com"][2], "dora")

    def test_idempotent_and_rejection(self):
        self.run_mail()
        self.assertEqual(self.run_mail()["staged"], 0)
        merge.apply(self.store, {"reject": [self.group_for("enrich")["id"], self.group_for("new")["id"]]})
        self.assertEqual(self.run_mail()["staged"], 0)
        self.assertEqual(merge.review(self.store)["groups"], [])
        self.assertEqual(self.card("dora").contents.get("nickname"), None)

    def test_apply_new_person(self):
        self.run_mail()
        merge.apply(self.store, {"import": [self.group_for("new")["id"]]})
        uid = next(path.stem for path in self.vdir.glob("*.vcf") if path.stem != "dora")
        self.assertEqual(self.values(uid, "email"), ["erin@example.org"])
        self.assertEqual(self.values(uid, "x-goose-origin"), ["mail:erin@example.org"])
        self.assertEqual(self.values(uid, "x-goose-source"), ["mail"])

    def test_schema_guard_refuses_other_versions(self):
        (self.tmp / "data/mailgoose/mailgoose.db").unlink()
        self.build_mail(version=7)
        with self.assertRaises(backend.ContactError) as raised:
            enrichers.run(self.store, "mail")
        self.assertEqual(raised.exception.code, "unsupported_schema")
        self.assertFalse((self.vdir.parent / "staging").exists())
        self.assertFalse(activity.db_path().exists())

    def test_missing_column_is_refused(self):
        with closing(sqlite3.connect(self.tmp / "data/mailgoose/mailgoose.db")) as db, db:
            db.execute("ALTER TABLE senders RENAME COLUMN sent_to_count TO sent")
        with self.assertRaises(backend.ContactError) as raised:
            enrichers.run(self.store, "mail")
        self.assertEqual(raised.exception.code, "unsupported_schema")

    def test_read_only(self):
        path = self.tmp / "data/mailgoose/mailgoose.db"
        before = path.read_bytes()
        self.run_mail()
        self.assertEqual(path.read_bytes(), before)


class PhonelogTests(EnrichCase):
    def setUp(self):
        super().setUp()
        self.live("hana", vcf("hana", "Hana Live", "TEL:+40755000002"))
        self.calls = self.xml("calls.xml", CALLS_XML)
        self.smses = self.xml("sms.xml", SMS_XML)

    def run_log(self, file=None):
        return enrichers.run(self.store, "phonelog", file)["sources"]["phonelog"]

    def test_xml_relevance_names_and_unsaved(self):
        calls = self.run_log(self.calls)
        # 3 parseable numbers; short code 7878 is not a line. 001: one call. 002: one 75 s call. 003: one missed call.
        self.assertEqual({key: calls[key] for key in ("ok", "scanned", "relevant", "matched", "staged")},
                         {"ok": True, "scanned": 3, "relevant": 1, "matched": 1, "staged": 0})  # Hana has nothing new
        sms = self.run_log(self.smses)  # 001: 2 sms + the call earlier is not counted in this file
        self.assertEqual((sms["scanned"], sms["relevant"]), (2, 1))
        review = merge.review(self.store)
        self.assertEqual(review["counts"].get("new"), 1)
        self.assertEqual(self.group_for("new")["members"][-1]["fn"], "Gigi Test")  # contact_name from the log
        self.assertEqual(self.group_for("new")["members"][-1]["phones"], ["+40755000001"])

    def test_unsaved_needs_a_name(self):
        def only_long_call():
            return self.xml("one.xml", '<calls><call number="+40766000009" duration="90" date="{d1}" type="1"'
                                       ' contact_name="" /></calls>')
        self.run_log(only_long_call())
        unsaved = self.group_for("unsaved")
        self.assertEqual(unsaved["members"][0]["origin"], "phonelog:+40766000009")
        self.assertEqual(unsaved["activity"][0]["channel"], "call")
        merge.apply(self.store, {"unsaved": [{"id": unsaved["id"], "fn": "Ion Plumber"}]})
        uid = next(path.stem for path in self.vdir.glob("*.vcf") if path.stem != "hana")
        self.assertEqual(self.values(uid, "fn"), ["Ion Plumber"])
        self.assertEqual(self.values(uid, "tel"), ["+40766000009"])
        self.assertEqual(self.run_log(only_long_call())["staged"], 0)

    def test_matched_number_only_offers_a_nickname(self):
        self.run_log(self.xml("hana.xml", '<calls><call number="0755 000 002" duration="5" date="{d1}" type="1"'
                                          ' contact_name="Hanna from work" /></calls>'))
        group = self.group_for("enrich")
        self.assertEqual((group["survivor"], group["changes"]), ("hana", {"name": "Hanna from work"}))
        self.assertEqual(group["merged"]["fn"], "Hana Live")

    def test_a_derived_name_is_never_offered(self):
        self.run_log(self.calls)
        # 002 matches Hana by number; its log name is "(Unknown)", so there is nothing to add.
        self.assertEqual(self.review("enrich"), [])

    def test_calls_and_sms_files_keep_each_others_activity(self):
        self.run_log(self.calls)
        self.run_log(self.smses)
        channels = {(row[0], row[1]) for row in self.activity_rows()}
        self.assertIn(("phonelog:+40755000001", "call"), channels)
        self.assertIn(("phonelog:+40755000001", "sms"), channels)
        sms = [row for row in self.activity_rows() if row[:2] == ("phonelog:+40755000001", "sms")][0]
        self.assertEqual((sms[5], sms[7], sms[8]), (2, 1, 1))
        call = [row for row in self.activity_rows() if row[:2] == ("phonelog:+40755000002", "call")][0]
        self.assertEqual((call[2], call[5], call[7], call[8]), ("hana", 1, 0, 1))  # linked to the live card

    def test_idempotent_and_rejection(self):
        self.run_log(self.calls)
        self.run_log(self.smses)
        self.assertEqual(self.run_log(self.smses)["staged"], 0)
        merge.apply(self.store, {"reject": [self.group_for("new")["id"]]})
        self.assertEqual(self.run_log(self.smses)["staged"], 0)
        self.assertEqual(merge.review(self.store)["groups"], [])

    def test_no_body_is_kept(self):
        self.run_log(self.smses)
        blob = b"".join(path.read_bytes() for path in self.tmp.rglob("*")
                        if path.is_file() and path.suffix != ".xml")
        self.assertNotIn(b"SECRET", blob)

    def test_name_falls_back_to_gaggle(self):
        GaggleTests.build_gaggle(self)
        self.run_log(self.xml("g.xml", '<calls><call number="+40733111222" duration="70" date="{d1}" type="1"'
                                       ' contact_name="" /></calls>'))
        self.assertEqual(self.group_for("new")["members"][-1]["fn"], "Cora New")

    def test_schema_guard(self):
        for text in ("<contacts><contact/></contacts>", "<calls><call number='1'/></calls>",
                     "<!DOCTYPE calls [<!ENTITY a 'b'>]><calls/>", "not xml", "<smses><sms address='1'/></smses>"):
            path = self.tmp / "bad.xml"
            path.write_text(text, encoding="utf-8")
            with self.assertRaises(backend.ContactError, msg=text) as raised:
                self.run_log(str(path))
            self.assertEqual(raised.exception.code, "unsupported_schema", text)
        self.assertFalse(activity.db_path().exists())
        self.assertFalse((self.vdir.parent / "staging").exists())

    def test_file_only_for_phonelog(self):
        with self.assertRaises(backend.ContactError):
            enrichers.run(self.store, "mail", self.calls)


class MonthlyTests(EnrichCase):
    """activity.db's `monthly` table (counts per origin, channel and month) and the activity op's `monthly`."""

    def monthly_rows(self):
        with closing(sqlite3.connect(activity.db_path())) as db:
            return db.execute("SELECT origin, channel, month, count FROM monthly ORDER BY origin, channel, month").fetchall()

    def months(self, origin, channel):
        return sum(count for row_origin, row_channel, _, count in self.monthly_rows()
                   if (row_origin, row_channel) == (origin, channel))

    def test_gaggle_counts_per_month(self):
        self.live("ana", vcf("ana", "Ana Popescu", "TEL;TYPE=CELL:0722 123 456"))
        self.build_gaggle()
        enrichers.run(self.store, "gaggle")
        self.assertEqual(self.months("gaggle:1", "whatsapp"), 5)  # the 200-day-old message is within 14 months
        self.assertEqual(self.months("gaggle:1", "telegram"), 2)
        self.assertEqual(self.months("gaggle:2", "whatsapp"), 2)  # the deleted reply is not counted
        mine = {month for origin, channel, month, _ in self.monthly_rows() if (origin, channel) == ("gaggle:1", "whatsapp")}
        self.assertIn(activity.month_key(sec(200)), mine)
        self.assertIn(activity.month_key(sec(1)), mine)

    def test_mail_counts_received_and_sent_without_drafts(self):
        self.live("dora", vcf("dora", "Dora Test", "EMAIL;TYPE=HOME:Dora@Example.COM"))
        self.build_mail()
        enrichers.run(self.store, "mail")
        self.assertEqual(self.months("mail:erin@example.org", "mail"), 3)  # two sent, one received, the draft left out
        self.assertEqual(self.months("mail:dora@example.com", "mail"), 1)

    def test_phonelog_counts_calls_and_sms(self):
        calls = self.xml("calls.xml", CALLS_XML)
        smses = self.xml("sms.xml", SMS_XML)
        enrichers.run(self.store, "phonelog", calls)
        enrichers.run(self.store, "phonelog", smses)
        self.assertEqual(self.months("phonelog:+40755000001", "call"), 1)
        self.assertEqual(self.months("phonelog:+40755000001", "sms"), 2)
        self.assertEqual(self.months("phonelog:+40755000003", "sms"), 1)

    def test_a_rebuild_replaces_and_old_months_are_dropped(self):
        activity.replace_channels(("mail",), [], [], [
            {"origin": "mail:a@x.org", "channel": "mail", "month": activity.month_ago(0), "count": 2},
            {"origin": "mail:a@x.org", "channel": "mail", "month": activity.month_ago(40), "count": 9},
            {"origin": "mail:a@x.org", "channel": "mail", "month": activity.month_ago(0), "count": 1}])
        self.assertEqual(self.monthly_rows(), [("mail:a@x.org", "mail", activity.month_ago(0), 3)])
        activity.replace_channels(("call",), [], [], [{"origin": "phonelog:+1", "channel": "call",
                                                       "month": activity.month_ago(1), "count": 4}])
        self.assertEqual(len(self.monthly_rows()), 2)  # another channel's rebuild leaves mail alone
        activity.replace_channels(("mail",), [], None, None)  # None leaves monthly alone
        self.assertEqual(len(self.monthly_rows()), 2)
        activity.replace_channels(("mail",), [], [], [])
        self.assertEqual([row[1] for row in self.monthly_rows()], ["call"])

    def test_the_activity_op_returns_the_last_twelve_months_of_a_contact(self):
        self.live("ana", vcf("ana", "Ana Popescu", "TEL;TYPE=CELL:0722 123 456", "X-GOOSE-ORIGIN:mail:ana@x.org"))
        self.live("quiet", vcf("quiet", "Quiet Person", "TEL:+40722000000"))
        self.build_gaggle()
        enrichers.run(self.store, "gaggle")
        activity.replace_channels(("mail",), [{"origin": "mail:ana@x.org", "channel": "mail", "uid": "ana",
                                               "first_at": sec(300), "last_at": sec(2), "count_total": 5}], [],
                                  [{"origin": "mail:ana@x.org", "channel": "mail", "month": activity.month_ago(11), "count": 2},
                                   {"origin": "mail:ana@x.org", "channel": "mail", "month": activity.month_ago(12), "count": 7},
                                   {"origin": "mail:ana@x.org", "channel": "mail", "month": activity.month_ago(0), "count": 3}])
        reply = backend.handle({"op": "activity", "uid": "ana"})
        self.assertTrue(reply["ok"])
        monthly = reply["monthly"]
        self.assertEqual([row["month"] for row in monthly], sorted(row["month"] for row in monthly))
        self.assertTrue(all(set(row) == {"channel", "month", "count"} for row in monthly))
        self.assertEqual({row["month"] for row in monthly if row["channel"] == "mail"},
                         {activity.month_ago(11), activity.month_ago(0)})  # month 12 is outside the window
        self.assertEqual(sum(row["count"] for row in monthly if row["channel"] == "whatsapp"), 5)
        self.assertNotIn("monthly", backend.handle({"op": "activity", "uid": "quiet"}))  # nothing counted: old shape


class DispatchTests(EnrichCase):
    def test_cli_and_op_shapes(self):
        reply = backend.handle({"op": "enrich", "source": "bogus"})
        self.assertEqual((reply["ok"], reply["error"]["code"]), (False, "invalid_request"))
        completed = subprocess.run(
            [sys.executable, "-B", str(LIB / "backend.py"), "enrich", "--source", "gaggle"],
            capture_output=True, text=True, env=dict(os.environ), check=False)
        self.assertEqual(json.loads(completed.stdout)["error"]["code"], "source_not_found")
        self.assertEqual(completed.returncode, 1)

    def test_all_reports_per_source(self):
        result = backend.handle({"op": "enrich", "source": "all"})
        self.assertTrue(result["ok"])
        self.assertEqual(set(result["sources"]), {"gaggle", "mail", "phonelog"})

    def test_stage_cli_knows_the_new_sources(self):
        self.assertIn("mail", backend.MERGE_SOURCES)
        self.assertIn("phonelog", backend.MERGE_SOURCES)


if __name__ == "__main__":
    unittest.main()
