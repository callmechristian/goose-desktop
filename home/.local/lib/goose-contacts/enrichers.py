"""Enrichment from the user's own channels.

`gaggle`, `mail` and `phonelog` read the other apps' stores read-only behind a schema guard (an unknown
layout is refused and nothing is touched), build one vCard per person, stage them through
`merge.stage(source=...)` and rebuild their channels in activity.db. Nothing reaches a card without the
user's confirmation in Clean up. Only counts and dates are kept; message bodies are never read.
"""

from __future__ import annotations

from collections import Counter, defaultdict
from contextlib import closing
import os
from pathlib import Path
import re
import sqlite3
import tempfile
import time
import xml.etree.ElementTree as ElementTree

import activity
import backend
from backend import ContactError
import forget
import merge
import phones
import triage

SOURCES = ("gaggle", "mail", "phonelog")
DAY = 86400
RECENT_DAYS = 90
LONG_CALL_SECONDS = 60
MIN_INTERACTIONS = 2
MAIL_SCHEMA_VERSION = 6
MAX_XML_BYTES = 512 * 1024 * 1024
UNKNOWN_NAMES = {"", "null", "(unknown)", "unknown", "<unknown>"}

GAGGLE_LAYOUT = {
    "people": {"id", "display_name"},
    "identities": {"id", "person_id", "network", "phone", "username", "display_name", "is_self"},
    "chats": {"id", "kind", "network", "person_id", "peer_identity_id"},
    "messages": {"id", "chat_id", "from_me", "sent_at", "kind", "deleted_at"},
}
MAIL_LAYOUT = {
    "senders": {"account", "addr", "display_name", "class", "sent_to_count", "received_count",
                "first_seen", "last_seen"},
    "gm_messages": {"account", "to_addr", "cc_addr", "bcc_addr", "internaldate", "is_mine", "flags",
                    "sender"},
}


# --- shared pieces ----------------------------------------------------------------

def unsupported(message: str) -> ContactError:
    return ContactError("unsupported_schema", message)


def home_path(variable: str, fallback: str, *parts: str) -> Path:
    return backend.xdg_path(variable, fallback).joinpath(*parts)


def open_readonly(path: Path, layout: dict, label: str) -> sqlite3.Connection:
    """The other app's database, opened read-only, after checking every table and column we read."""
    if not path.is_file():
        raise ContactError("source_not_found", f"{label} has no database at {path}")
    try:
        connection = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=5)
        connection.execute("PRAGMA query_only = ON")
        for table, columns in layout.items():
            found = {row[1] for row in connection.execute(f"PRAGMA table_info({table})")}
            if not columns <= found:
                connection.close()
                raise unsupported(f"{label}: table {table} lacks {', '.join(sorted(columns - found))}")
    except sqlite3.Error as exc:
        raise ContactError("source_unreadable", f"{label}: {exc}") from exc
    return connection


def vcard_escape(text: str) -> str:
    return text.replace("\\", "\\\\").replace(";", "\\;").replace(",", "\\,").replace("\n", " ").strip()


def vcard_text(card: dict) -> str:
    name = card["name"].strip() or (card["phones"] or card["emails"] or [card["uid"]])[0]
    given, _, family = name.rpartition(" ")
    lines = ["BEGIN:VCARD", "VERSION:3.0", f"UID:{card['uid']}", f"FN:{vcard_escape(name)}",
             f"N:{vcard_escape(family if given else '')};{vcard_escape(given or family)};;;"]
    lines += [f"TEL;TYPE=CELL:{number}" for number in card["phones"]]
    lines += [f"EMAIL;TYPE=INTERNET:{vcard_escape(address)}" for address in card["emails"]]
    lines += [f"IMPP;X-SERVICE-TYPE=Telegram:https://t.me/{handle}" for handle in card["handles"]]
    if card["relevant"]:
        lines.append("X-GOOSE-RELEVANT:1")
    if card.get("kind") == "business":
        lines.append("X-GOOSE-KIND:business")
    lines.append("END:VCARD")
    return "\r\n".join(lines) + "\r\n"


def new_card(uid: str, name: str = "", *, phones_=(), emails=(), handles=(), relevant=False) -> dict:
    return {"uid": uid, "name": name or "", "phones": list(dict.fromkeys(phones_)),
            "emails": list(dict.fromkeys(emails)), "handles": list(dict.fromkeys(handles)),
            "relevant": relevant}


def channel_row(origin: str, channel: str, *, first=None, last=None, total=0, recent=0, sent=0,
                received=0) -> dict:
    return {"origin": origin, "channel": channel, "uid": "", "first_at": first, "last_at": last,
            "count_total": total, "count_90d": recent, "sent": sent, "received": received}


def publish(store, source: str, cards: list, rows: list, channels: tuple, screen=None, events=None,
            monthly=None) -> dict:
    """Stage the cards, resolve activity rows against the live vdir, rebuild the channels.

    screen(unmatched cards, rows) may refuse cards before staging (the mail gate, the unsaved window):
    it returns (set of card uids to leave out, details for the result). Left-out cards are also taken
    out of earlier, still unapplied batches and lose their activity rows. Cards that match an archived
    person count as known: they match nothing live, so they are never proposed (merge.stage).
    """
    # Forgotten people and automated relay addresses never reach a card or an activity row.
    dropped_origins = {f"{source}:{card['uid']}" for card in cards if forget.is_forgotten({**card, "origin": f"{source}:{card['uid']}"})}
    for card in cards:
        card["emails"] = [addr for addr in card["emails"] if not triage.automated_address(addr)]
    cards = [card for card in cards if f"{source}:{card['uid']}" not in dropped_origins]
    rows = [row for row in rows if row["origin"] not in dropped_origins and not forget.origin_forgotten(row["origin"])]
    events = [item for item in events if item["origin"] not in dropped_origins] if events is not None else None
    monthly = [item for item in monthly if item["origin"] not in dropped_origins] if monthly is not None else None
    index = merge.LiveIndex(merge.load_live(store))
    archived = merge.LiveIndex(merge.load_live(store, archived=True))
    uids = {}
    known = set()
    matched = 0
    scanned = len(cards)
    for card in cards:
        origin = f"{source}:{card['uid']}"
        entry = merge.Entry("staged", origin, merge.parse_block(vcard_text(card)), source=source)
        target = index.target(entry)
        if target is not None:
            matched += 1
            uids[origin] = target.uid
        elif archived.target(entry) is not None:
            known.add(card["uid"])
    removed, screened = set(), {}
    if screen is not None:
        unmatched = [card for card in cards if f"{source}:{card['uid']}" not in uids and card["uid"] not in known]
        removed, screened = screen(unmatched, rows)
        merge.unstage(store, [f"{source}:{uid}" for uid in removed])
        cards = [card for card in cards if card["uid"] not in removed]
        gone = {f"{source}:{uid}" for uid in removed}
        rows = [row for row in rows if row["origin"] not in gone]
        events = [item for item in events if item["origin"] not in gone] if events is not None else None
        monthly = [item for item in monthly if item["origin"] not in gone] if monthly is not None else None
    for row in rows:
        row["uid"] = uids.get(row["origin"], "")
    staged = {"batch": None, "staged": 0, "skipped_already_imported": 0, "updates": 0, "dropped": 0,
              "pending": 0, "unreadable": 0}
    if cards:
        with tempfile.TemporaryDirectory(prefix="goose-contacts-enrich-") as folder:
            path = Path(folder) / f"{source}.vcf"
            path.write_text("".join(vcard_text(card) for card in cards), encoding="utf-8")
            staged = merge.stage(store, source, [str(path)])
    activity.replace_channels(channels, rows, events, monthly)
    result = {"ok": True, "scanned": scanned, "staged": staged["staged"],
              "relevant": sum(1 for card in cards if card["relevant"]), "matched": matched,
              "skipped": staged["skipped_already_imported"] + staged["dropped"] + staged["pending"],
              "errors": staged["unreadable"], "activity": len(rows), "batch": staged["batch"],
              "forgotten": len(dropped_origins)}
    result.update(screened)
    return result


# --- gaggle -----------------------------------------------------------------------

def gaggle_db() -> Path:
    return home_path("XDG_DATA_HOME", ".local/share", "gaggle", "gaggle.db")


def enrich_gaggle(store, now: float | None = None) -> dict:
    now = time.time() if now is None else now
    cutoff = int((now - RECENT_DAYS * DAY) * 1000)
    with closing(open_readonly(gaggle_db(), GAGGLE_LAYOUT, "Gaggle")) as db:
        people = {}
        for person, name in db.execute(
                """SELECT DISTINCT p.id, p.display_name FROM chats c
                   LEFT JOIN identities i ON i.id = c.peer_identity_id
                   JOIN people p ON p.id = COALESCE(c.person_id, i.person_id)
                   WHERE c.kind = 'direct'"""):
            people[person] = new_card(str(person), (name or "").strip())
        stats = defaultdict(lambda: {"sent": 0, "received": 0, "first": None, "last": None, "recent": 0})
        for person, network, from_me, count, first, last, recent in db.execute(
                """SELECT pid, network, from_me, COUNT(*), MIN(sent_at), MAX(sent_at), SUM(sent_at >= ?)
                   FROM (SELECT COALESCE(c.person_id, i.person_id) AS pid, c.network AS network,
                                m.from_me AS from_me, m.sent_at AS sent_at
                         FROM chats c LEFT JOIN identities i ON i.id = c.peer_identity_id
                         JOIN messages m ON m.chat_id = c.id
                         WHERE c.kind = 'direct' AND m.deleted_at IS NULL AND m.kind <> 'system')
                   WHERE pid IS NOT NULL GROUP BY pid, network, from_me""", (cutoff,)):
            slot = stats[(person, network)]
            slot["sent" if from_me else "received"] += count
            slot["recent"] += recent or 0
            slot["first"] = first if slot["first"] is None else min(slot["first"], first)
            slot["last"] = last if slot["last"] is None else max(slot["last"], last)
        db_months = db.execute(
            """SELECT pid, network, strftime('%Y-%m', sent_at / 1000, 'unixepoch', 'localtime'), COUNT(*)
               FROM (SELECT COALESCE(c.person_id, i.person_id) AS pid, c.network AS network, m.sent_at AS sent_at
                     FROM chats c LEFT JOIN identities i ON i.id = c.peer_identity_id
                     JOIN messages m ON m.chat_id = c.id
                     WHERE c.kind = 'direct' AND m.deleted_at IS NULL AND m.kind <> 'system')
               WHERE pid IS NOT NULL GROUP BY pid, network, 3""").fetchall()
        for person, network, phone, username, name in db.execute(
                "SELECT person_id, network, phone, username, display_name FROM identities "
                "WHERE person_id IS NOT NULL AND is_self = 0 ORDER BY id"):
            card = people.get(person)
            if card is None:
                continue
            number = phones.normalize(phone) if phone else None
            if number:
                card["phones"].append(number)
            if network == "telegram" and re.fullmatch(r"[A-Za-z0-9_]{1,64}", username or ""):
                card["handles"].append(username)
            if not card["name"] and (name or "").strip():
                card["name"] = name.strip()
    totals = defaultdict(lambda: [0, 0])
    for (person, _), slot in stats.items():
        totals[person][0] += slot["sent"]
        totals[person][1] += slot["received"]
    cards, rows = [], []
    for person, card in sorted(people.items()):
        card.update(phones=list(dict.fromkeys(card["phones"])), handles=list(dict.fromkeys(card["handles"])),
                    relevant=totals[person][0] > 0 and totals[person][1] > 0)
        if not (card["phones"] or card["handles"]):
            continue  # nothing to match or to add
        cards.append(card)
    wanted = {card["uid"] for card in cards}
    for (person, network), slot in sorted(stats.items()):
        if str(person) in wanted and network in ("whatsapp", "telegram"):
            rows.append(channel_row(f"gaggle:{person}", network, first=slot["first"] // 1000,
                                    last=slot["last"] // 1000, total=slot["sent"] + slot["received"],
                                    recent=slot["recent"], sent=slot["sent"], received=slot["received"]))
    monthly = []
    for person, network, month, count in db_months:
        if str(person) in wanted and network in ("whatsapp", "telegram"):
            monthly.append({"origin": f"gaggle:{person}", "channel": network, "month": month, "count": count})
    return publish(store, "gaggle", cards, rows, ("whatsapp", "telegram"), monthly=monthly)


# --- mail -------------------------------------------------------------------------

def mail_db() -> Path:
    return home_path("XDG_DATA_HOME", ".local/share", "mailgoose", "mailgoose.db")


def mail_addresses(*lists: str) -> set:
    """Lower-cased addresses of Mailgoose's encoded lists (0x1e between entries, 0x1f between name and address)."""
    found = set()
    for text in lists:
        for entry in (text or "").split("\x1e"):
            address = entry.rpartition("\x1f")[2].strip().lower()
            if address:
                found.add(address)
    return found


def mail_gate(unmatched: list, rows: list) -> tuple:
    """CONTACTS-HUB.md 9.2: heuristics, then Haiku, on people who match no contact, before anything is staged.

    Automated, temporary and spam senders are never staged; businesses are staged as X-GOOSE-KIND:business;
    when the model cannot be asked (call cap, unusable reply) the candidate is held back for the next run.
    """
    by_origin = {row["origin"]: row for row in rows}
    candidates = []
    for card in unmatched:
        if card["relevant"]:  # the others are not staged anyway
            row = by_origin.get(f"mail:{card['uid']}", {})
            candidates.append({"addr": card["uid"], "name": card["name"], "first": row.get("first_at"),
                               "last": row.get("last_at"), "sent": row.get("sent", 0),
                               "received": row.get("received", 0)})
    if not candidates:
        return set(), {}
    decision = triage.gate(candidates)
    kinds = decision["kinds"]
    removed = set(decision["held"]) | {addr for addr, kind in kinds.items() if kind in triage.ARCHIVE_KINDS}
    for card in unmatched:
        if kinds.get(card["uid"]) == "business":
            card["kind"] = "business"
    tally = {kind: sum(1 for addr in kinds.values() if addr == kind) for kind in triage.KINDS}
    summary = decision["llm"]
    return removed, {"gate": {**tally, "held": len(decision["held"]), "cached": decision["counts"]["cached"],
                              "heuristic": decision["counts"]["heuristic"], "asked": decision["counts"]["asked"],
                              "calls": summary["calls"], "capped": summary["capped"]}}


def enrich_mail(store, now: float | None = None) -> dict:
    now = time.time() if now is None else now
    cutoff = int(now - RECENT_DAYS * DAY)
    with closing(open_readonly(mail_db(), MAIL_LAYOUT, "Mailgoose")) as db:
        version = db.execute("PRAGMA user_version").fetchone()[0]
        if version != MAIL_SCHEMA_VERSION:
            raise unsupported(f"Mailgoose: database layout {version}, expected {MAIL_SCHEMA_VERSION}")
        people = {}
        for addr, name, sent, received, first, last in db.execute(
                "SELECT lower(addr), display_name, sent_to_count, received_count, first_seen, last_seen "
                "FROM senders WHERE class = 'person' ORDER BY sent_to_count + received_count DESC, addr"):
            if "@" not in addr or sent + received <= 0 or triage.automated_address(addr):
                continue
            slot = people.setdefault(addr, {"name": "", "sent": 0, "received": 0, "first": None,
                                            "last": None, "recent": 0})
            slot["name"] = slot["name"] or (name or "").strip().strip("\"'")
            slot["sent"] += sent
            slot["received"] += received
            for key, value, pick in (("first", first, min), ("last", last, max)):
                if value:
                    slot[key] = value if slot[key] is None else pick(slot[key], value)
        for sender, count, first, last, recent in db.execute(
                """SELECT sender, COUNT(*), MIN(internaldate), MAX(internaldate), SUM(internaldate >= ?)
                   FROM gm_messages WHERE is_mine = 0 AND sender <> ''
                   AND instr(' ' || flags || ' ', ' \\Draft ') = 0 GROUP BY sender""", (cutoff,)):
            slot = people.get(sender.lower())
            if slot is not None:
                slot["first"] = first if slot["first"] is None else min(slot["first"], first)
                slot["last"] = last if slot["last"] is None else max(slot["last"], last)
                slot["recent"] += recent or 0
        months = defaultdict(int)
        for sender, month, count in db.execute(
                """SELECT sender, strftime('%Y-%m', internaldate, 'unixepoch', 'localtime'), COUNT(*)
                   FROM gm_messages WHERE is_mine = 0 AND sender <> ''
                   AND instr(' ' || flags || ' ', ' \\Draft ') = 0 GROUP BY sender, 2"""):
            if sender.lower() in people:
                months[(sender.lower(), month)] += count
        for to_addr, cc_addr, bcc_addr, date, in db.execute(
                "SELECT to_addr, cc_addr, bcc_addr, internaldate FROM gm_messages WHERE is_mine = 1 "
                "AND instr(' ' || flags || ' ', ' \\Draft ') = 0"):
            for address in mail_addresses(to_addr, cc_addr, bcc_addr) & people.keys():
                slot = people[address]
                slot["first"] = date if slot["first"] is None else min(slot["first"], date)
                slot["last"] = date if slot["last"] is None else max(slot["last"], date)
                slot["recent"] += date >= cutoff
                months[(address, activity.month_key(date))] += 1
    cards, rows = [], []
    for addr, slot in sorted(people.items()):
        name = slot["name"] if slot["name"].casefold() != addr else ""
        cards.append(new_card(addr, name, emails=[addr], relevant=slot["sent"] >= 1))
        rows.append(channel_row(f"mail:{addr}", "mail", first=slot["first"], last=slot["last"],
                                total=slot["sent"] + slot["received"], recent=slot["recent"],
                                sent=slot["sent"], received=slot["received"]))
    monthly = [{"origin": f"mail:{addr}", "channel": "mail", "month": month, "count": count}
               for (addr, month), count in sorted(months.items())]
    return publish(store, "mail", cards, rows, ("mail",), screen=mail_gate, monthly=monthly)


# --- phone log --------------------------------------------------------------------

CALL_SENT = {2}
SMS_SENT = {2, 4, 5, 6}
SMS_DRAFT = 3
# Android CallLog.Calls.TYPE: 1 incoming, 2 outgoing, 3 missed, 4 voicemail, 5 rejected, 6 blocked,
# 7 answered externally. Telephony.Sms.TYPE: 1 inbox, 2 sent, 3 draft, 4 outbox, 5 failed, 6 queued.
# The direction the unsaved-number lines show (blocked calls and drafts are left out):
CALL_DIRECTION = {1: "in", 2: "out", 3: "missed", 4: "in", 5: "missed", 7: "in"}
SMS_DIRECTION = {1: "in", 2: "out", 4: "out", 5: "out", 6: "out"}


def parse_int(value, default: int = 0) -> int:
    try:
        return int(str(value).strip())
    except ValueError:
        return default


def read_backup_xml(path: Path) -> tuple:
    """(calls, texts, channels) from an "SMS Backup & Restore" export; calls and SMS come as separate files.

    Entries are (number, ms, seconds, type, name); channels are the ones this file speaks for.
    """
    try:
        size = path.stat().st_size
        with path.open("rb") as stream:
            head = stream.read(65536)
    except OSError as exc:
        raise ContactError("source_not_found", f"Cannot read {path}: {exc}") from exc
    if size > MAX_XML_BYTES:
        raise ContactError("invalid_request", f"{path.name} is larger than {MAX_XML_BYTES // (1024 * 1024)} MiB")
    if b"<!ENTITY" in head or b"<!DOCTYPE" in head.upper():
        raise unsupported("The export declares a DOCTYPE or entities, which are not accepted")
    calls, texts = [], []
    root = None
    try:
        for event, element in ElementTree.iterparse(path, events=("start", "end")):
            if root is None:
                root = element.tag
                if root not in ("calls", "smses"):
                    raise unsupported(f"Unknown export root <{root}>, expected <calls> or <smses>")
            if event != "end":
                continue
            attributes = element.attrib
            if element.tag == "call":
                if not {"number", "date", "duration", "type"} <= attributes.keys():
                    raise unsupported("A <call> lacks number, date, duration or type")
                calls.append((attributes["number"], parse_int(attributes["date"]),
                              parse_int(attributes["duration"]), parse_int(attributes["type"]),
                              attributes.get("contact_name", "")))
            elif element.tag == "sms":
                if not {"address", "date", "type"} <= attributes.keys():
                    raise unsupported("An <sms> lacks address, date or type")
                texts.append((attributes["address"], parse_int(attributes["date"]), 0,
                              parse_int(attributes["type"]), attributes.get("contact_name", "")))
            element.clear()
    except ElementTree.ParseError as exc:
        raise unsupported(f"The export is not valid XML: {exc}") from exc
    if root is None:
        raise unsupported("The export is empty")
    return calls, texts, ("call",) if root == "calls" else ("sms",)


def gaggle_names() -> dict:
    """E.164 number -> name for Gaggle identities, best effort (no Gaggle, no names)."""
    try:
        with closing(open_readonly(gaggle_db(), GAGGLE_LAYOUT, "Gaggle")) as db:
            found = {}
            for phone, identity_name, person_name in db.execute(
                    "SELECT i.phone, i.display_name, p.display_name FROM identities i "
                    "LEFT JOIN people p ON p.id = i.person_id WHERE i.phone <> '' AND i.is_self = 0"):
                number = phones.normalize(phone)
                name = (person_name or identity_name or "").strip()
                if number and name and not merge.DERIVED_NAME.match(name):
                    found.setdefault(number, name)
            return found
    except ContactError:
        return {}


def unsaved_window(now: float):
    """CONTACTS-HUB.md 9.4: a number nobody saved is only worth proposing for unsaved_window_days after its
    last interaction (any channel, so a calls file does not forget a recent SMS). Older ones are left
    out of staging and dropped from batches that still wait."""
    window = backend.unsaved_window_days()

    def screen(unmatched: list, rows: list) -> tuple:
        newest = {}
        for row in rows:
            newest[row["origin"]] = max(newest.get(row["origin"], 0), row["last_at"] or 0)
        expired = set()
        for card in unmatched:
            if not card["relevant"] or card["name"]:
                continue
            origin = f"phonelog:{card['uid']}"
            last = max(newest.get(origin, 0), activity.last_at([origin]) or 0)
            if last < now - window * DAY:
                expired.add(card["uid"])
        return expired, {"expired": len(expired), "unsaved_window_days": window}
    return screen


def enrich_phonelog(store, file: str | None = None, now: float | None = None) -> dict:
    now = time.time() if now is None else now
    cutoff = (now - RECENT_DAYS * DAY) * 1000
    if not file:
        expired = merge.prune_unsaved(store, backend.unsaved_window_days(), now)  # what the last run knew
        return {"ok": True, "note": "no_phone_log", "reason": "the phone log is read from an exported XML file",
                "scanned": 0, "staged": 0, "relevant": 0, "matched": 0, "skipped": 0, "errors": 0, "activity": 0,
                "batch": None, "expired": expired}
    calls, texts, channels = read_backup_xml(Path(file).expanduser())
    people = {}
    for channel, entries in (("call", calls), ("sms", texts)):
        for raw, date, duration, kind, name in entries:
            number = phones.normalize(raw)
            if not number or date <= 0:
                continue
            sent = kind in (CALL_SENT if channel == "call" else SMS_SENT)
            if channel == "sms" and kind == SMS_DRAFT:
                continue
            person = people.setdefault(number, {"names": Counter(), "long": False, "channels": {}, "events": [],
                                                "months": Counter()})
            person["months"][(channel, activity.month_key(date // 1000))] += 1
            slot = person["channels"].setdefault(channel, {"sent": 0, "received": 0, "first": date,
                                                           "last": date, "recent": 0})
            slot["sent" if sent else "received"] += 1
            slot["first"], slot["last"] = min(slot["first"], date), max(slot["last"], date)
            slot["recent"] += date >= cutoff
            direction = (CALL_DIRECTION if channel == "call" else SMS_DIRECTION).get(kind)
            if direction:
                person["events"].append((date, channel, direction, duration if channel == "call" else 0))
            if channel == "call" and duration >= LONG_CALL_SECONDS:
                person["long"] = True
            label = (name or "").strip()
            if label.casefold() not in UNKNOWN_NAMES and phones.normalize(label) is None:
                person["names"][label] += 1
    fallback = gaggle_names() if any(not person["names"] for person in people.values()) else {}
    cards, rows, events, monthly = [], [], [], []
    for number, person in sorted(people.items()):
        for (channel, month), count in sorted(person["months"].items()):
            monthly.append({"origin": f"phonelog:{number}", "channel": channel, "month": month, "count": count})
        interactions = sum(slot["sent"] + slot["received"] for slot in person["channels"].values())
        name = person["names"].most_common(1)[0][0] if person["names"] else fallback.get(number, "")
        cards.append(new_card(number, name, phones_=[number],
                              relevant=interactions >= MIN_INTERACTIONS or person["long"]))
        for date, channel, direction, duration in sorted(person["events"], reverse=True)[:activity.EVENTS_PER_ORIGIN]:
            events.append({"origin": f"phonelog:{number}", "channel": channel, "at": date // 1000,
                           "direction": direction, "duration": duration})
        for channel, slot in sorted(person["channels"].items()):
            rows.append(channel_row(f"phonelog:{number}", channel, first=slot["first"] // 1000,
                                    last=slot["last"] // 1000, total=slot["sent"] + slot["received"],
                                    recent=slot["recent"], sent=slot["sent"], received=slot["received"]))
    return publish(store, "phonelog", cards, [row for row in rows if row["channel"] in channels], channels,
                   screen=unsaved_window(now), events=[item for item in events if item["channel"] in channels],
                   monthly=[item for item in monthly if item["channel"] in channels])


# --- entry point ------------------------------------------------------------------

def run(store, source="all", file: str | None = None) -> dict:
    """`desktop-contacts enrich`: {"sources": {name: counts}}. One source that fails raises its error;
    with "all" each source reports on its own, so a missing phone never hides the others."""
    if source not in (*SOURCES, "all"):
        raise ContactError("invalid_request", "source must be gaggle, mail, phonelog or all")
    if file is not None and (not isinstance(file, str) or not file or source not in ("phonelog", "all")):
        raise ContactError("invalid_request", "file is an SMS Backup & Restore XML export for phonelog")
    jobs = {"gaggle": lambda: enrich_gaggle(store), "mail": lambda: enrich_mail(store),
            "phonelog": lambda: enrich_phonelog(store, file)}
    results = {}
    for name in SOURCES if source == "all" else (source,):
        try:
            results[name] = jobs[name]()
        except ContactError as exc:
            if source != "all":
                raise
            results[name] = backend.error_result(exc)
        except (OSError, sqlite3.Error) as exc:
            error = ContactError("source_unreadable", f"{name}: {exc}")
            if source != "all":
                raise error from exc
            results[name] = backend.error_result(error)
    return {"sources": results}
