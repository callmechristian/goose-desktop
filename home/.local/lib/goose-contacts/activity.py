"""Channel activity for GoOSe Contacts.

<state>/goose-contacts/activity.db is laptop-only and rebuildable: the enrichers replace the rows of
their own channels on every run. One row per (origin, channel); `uid` is the live contact the origin
matched when the rows were built, '' while nothing matches yet. Rows for an unmatched number or address
stay keyed by their origin (`phonelog:+4072...`) and attach to a contact as soon as that contact
carries the origin (or a rebuild finds a matching number, address or handle).

Times are epoch seconds. No message text is ever stored here, only counts and dates.

`events` keeps the last EVENTS_PER_ORIGIN interactions per origin (CONTACTS-HUB.md 9.4): when, channel
(call|sms), direction (in|out|missed) and a call's duration in seconds. It feeds the "Missed call
yesterday 14:32" lines on unsaved numbers.

`monthly` keeps message/call counts per (origin, channel, month YYYY-MM) for the last MONTHLY_KEEP months,
rebuilt with the channel rows. It feeds the 12-month activity chart of the detail view.
"""

from __future__ import annotations

from contextlib import closing
from datetime import datetime
from pathlib import Path
import sqlite3
import time

import backend

SCHEMA_VERSION = 3
EVENTS_PER_ORIGIN = 5
MONTHLY_KEEP = 14
MONTHS_SHOWN = 12
DIRECTIONS = ("in", "out", "missed")
CHANNELS = ("whatsapp", "telegram", "mail", "call", "sms")
FIELDS = ("first_at", "last_at", "count_total", "count_90d", "sent", "received")
SCHEMA = """
CREATE TABLE IF NOT EXISTS activity (
    origin      TEXT NOT NULL,
    channel     TEXT NOT NULL,
    uid         TEXT NOT NULL DEFAULT '',
    first_at    INTEGER,
    last_at     INTEGER,
    count_total INTEGER NOT NULL DEFAULT 0,
    count_90d   INTEGER NOT NULL DEFAULT 0,
    sent        INTEGER NOT NULL DEFAULT 0,
    received    INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (origin, channel)
);
CREATE INDEX IF NOT EXISTS activity_uid ON activity (uid) WHERE uid <> '';
CREATE TABLE IF NOT EXISTS events (
    origin    TEXT NOT NULL,
    channel   TEXT NOT NULL,
    at        INTEGER NOT NULL,
    direction TEXT NOT NULL,
    duration  INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS events_origin ON events (origin, at DESC);
CREATE TABLE IF NOT EXISTS monthly (
    origin  TEXT NOT NULL,
    channel TEXT NOT NULL,
    month   TEXT NOT NULL,
    count   INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (origin, channel, month)
);
"""


def month_key(at) -> str:
    """YYYY-MM of an epoch-seconds time, in the viewer's time zone."""
    return datetime.fromtimestamp(at).strftime("%Y-%m")


def month_ago(count: int, now: float | None = None) -> str:
    """YYYY-MM of the month `count` months before the current one."""
    moment = datetime.fromtimestamp(time.time() if now is None else now)
    index = moment.year * 12 + moment.month - 1 - count
    return f"{index // 12:04d}-{index % 12 + 1:02d}"


def db_path() -> Path:
    return backend.state_dir() / "activity.db"


def replace_channels(channels: tuple, rows: list, events: list | None = None, monthly: list | None = None) -> int:
    """Replace every row of `channels` with `rows` (dicts with origin, channel, uid and FIELDS).

    With `events` (dicts with origin, channel, at, direction, duration) the events of those channels are
    replaced too and every origin is cut back to its newest EVENTS_PER_ORIGIN. None leaves events alone.
    With `monthly` (dicts with origin, channel, month YYYY-MM, count) the monthly counts of those channels are
    replaced, older than MONTHLY_KEEP months dropped. None leaves them alone.
    """
    path = db_path()
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with closing(sqlite3.connect(path, timeout=10)) as connection:
        connection.executescript(SCHEMA)
        connection.execute(f"PRAGMA user_version = {SCHEMA_VERSION}")
        with connection:
            connection.execute(f"DELETE FROM activity WHERE channel IN ({','.join('?' * len(channels))})",
                               channels)
            connection.executemany(
                "INSERT OR REPLACE INTO activity (origin, channel, uid, first_at, last_at, count_total,"
                " count_90d, sent, received) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                [(row["origin"], row["channel"], row.get("uid", ""), row.get("first_at"),
                  row.get("last_at"), row.get("count_total", 0), row.get("count_90d", 0),
                  row.get("sent", 0), row.get("received", 0)) for row in rows if row["channel"] in channels])
            if events is not None:
                connection.execute(f"DELETE FROM events WHERE channel IN ({','.join('?' * len(channels))})",
                                   channels)
                connection.executemany(
                    "INSERT INTO events (origin, channel, at, direction, duration) VALUES (?, ?, ?, ?, ?)",
                    [(item["origin"], item["channel"], int(item["at"]), item["direction"],
                      int(item.get("duration", 0))) for item in events
                     if item["channel"] in channels and item["direction"] in DIRECTIONS])
                connection.execute(
                    "DELETE FROM events WHERE rowid IN (SELECT rowid FROM (SELECT rowid, ROW_NUMBER() OVER "
                    "(PARTITION BY origin ORDER BY at DESC, rowid DESC) AS position FROM events) "
                    "WHERE position > ?)", (EVENTS_PER_ORIGIN,))
            if monthly is not None:
                oldest = month_ago(MONTHLY_KEEP - 1)
                connection.execute(f"DELETE FROM monthly WHERE channel IN ({','.join('?' * len(channels))})",
                                   channels)
                totals: dict = {}
                for item in monthly:
                    if item["channel"] in channels and item["month"] >= oldest and int(item["count"]) > 0:
                        key = (item["origin"], item["channel"], item["month"])
                        totals[key] = totals.get(key, 0) + int(item["count"])
                connection.executemany("INSERT INTO monthly (origin, channel, month, count) VALUES (?, ?, ?, ?)",
                                       [(*key, count) for key, count in totals.items()])
    path.chmod(0o600)
    return len(rows)


def lookup(uids=(), origins=()) -> list:
    """One entry per channel, summed over every row that belongs to the given uids or origins."""
    path = db_path()
    uids, origins = [u for u in uids if u], [o for o in origins if o]
    if not path.is_file() or not (uids or origins):
        return []
    clauses, arguments = [], []
    for column, wanted in (("uid", uids), ("origin", origins)):
        if wanted:
            clauses.append(f"{column} IN ({','.join('?' * len(wanted))})")
            arguments += wanted
    try:
        with closing(sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=5)) as connection:
            connection.execute("PRAGMA query_only = ON")
            found = connection.execute(
                f"SELECT channel, {', '.join(FIELDS)} FROM activity WHERE " + " OR ".join(clauses),
                arguments).fetchall()
    except sqlite3.Error:
        return []
    merged: dict = {}
    for channel, first_at, last_at, total, recent, sent, received in found:
        slot = merged.setdefault(channel, {"channel": channel, "first_at": None, "last_at": None,
                                           "count_total": 0, "count_90d": 0, "sent": 0, "received": 0})
        if first_at is not None:
            slot["first_at"] = first_at if slot["first_at"] is None else min(slot["first_at"], first_at)
        if last_at is not None:
            slot["last_at"] = last_at if slot["last_at"] is None else max(slot["last_at"], last_at)
        slot["count_total"] += total
        slot["count_90d"] += recent
        slot["sent"] += sent
        slot["received"] += received
    return sorted(merged.values(), key=lambda item: (-(item["last_at"] or 0), item["channel"]))


def monthly_for(uids=(), origins=(), now: float | None = None) -> list:
    """The last MONTHS_SHOWN months of counts per channel, summed over the given uids and origins:
    [{channel, month, count}], oldest month first. Months without activity are left out."""
    path = db_path()
    uids, origins = [u for u in uids if u], [o for o in origins if o]
    if not path.is_file() or not (uids or origins):
        return []
    clauses, arguments = [], []
    for column, wanted in (("uid", uids), ("origin", origins)):
        if wanted:
            clauses.append(f"origin IN (SELECT origin FROM activity WHERE {column} IN ({','.join('?' * len(wanted))}))"
                           if column == "uid" else f"origin IN ({','.join('?' * len(wanted))})")
            arguments += wanted
    try:
        with closing(sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=5)) as connection:
            connection.execute("PRAGMA query_only = ON")
            found = connection.execute(
                f"SELECT channel, month, SUM(count) FROM monthly WHERE month >= ? AND ({' OR '.join(clauses)}) "
                "GROUP BY channel, month ORDER BY month, channel",
                [month_ago(MONTHS_SHOWN - 1, now), *arguments]).fetchall()
    except sqlite3.Error:  # an activity.db from before the monthly table
        return []
    return [{"channel": channel, "month": month, "count": count} for channel, month, count in found]


def last_contacts() -> tuple:
    """({uid: (channel, at)}, {origin: (channel, at)}): the newest interaction per key, in one query."""
    path = db_path()
    by_uid: dict = {}
    by_origin: dict = {}
    if not path.is_file():
        return by_uid, by_origin
    try:
        with closing(sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=5)) as connection:
            connection.execute("PRAGMA query_only = ON")
            found = connection.execute(
                "SELECT uid, origin, channel, last_at FROM activity WHERE last_at IS NOT NULL").fetchall()
    except sqlite3.Error:
        return by_uid, by_origin
    for uid, origin, channel, last_at in found:
        for table, key in ((by_uid, uid), (by_origin, origin)):
            if key and (key not in table or last_at > table[key][1]):
                table[key] = (channel, last_at)
    return by_uid, by_origin


def first_contacts() -> tuple:
    """({uid: (channel, at)}, {origin: (channel, at)}): the OLDEST interaction per key (first_at), in one query."""
    path = db_path()
    by_uid: dict = {}
    by_origin: dict = {}
    if not path.is_file():
        return by_uid, by_origin
    try:
        with closing(sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=5)) as connection:
            connection.execute("PRAGMA query_only = ON")
            found = connection.execute(
                "SELECT uid, origin, channel, first_at FROM activity WHERE first_at IS NOT NULL").fetchall()
    except sqlite3.Error:
        return by_uid, by_origin
    for uid, origin, channel, first_at in found:
        for table, key in ((by_uid, uid), (by_origin, origin)):
            if key and (key not in table or first_at < table[key][1]):
                table[key] = (channel, first_at)
    return by_uid, by_origin


def recent_events(origins=(), limit: int = 3) -> list:
    """The newest `limit` events over the given origins: {at, channel, direction, duration}, newest first."""
    path = db_path()
    origins = [origin for origin in origins if origin]
    if not path.is_file() or not origins:
        return []
    try:
        with closing(sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=5)) as connection:
            connection.execute("PRAGMA query_only = ON")
            found = connection.execute(
                f"SELECT at, channel, direction, duration FROM events WHERE origin IN ({','.join('?' * len(origins))})"
                " ORDER BY at DESC, rowid DESC LIMIT ?", [*origins, limit]).fetchall()
    except sqlite3.Error:  # no events table yet: an activity.db from before this feature
        return []
    return [{"at": at, "channel": channel, "direction": direction, "duration": duration}
            for at, channel, direction, duration in found]


def last_at(origins=()) -> int | None:
    """The newest interaction of any channel over the given origins (epoch seconds), else None."""
    found = [row["last_at"] for row in lookup(origins=list(origins)) if row["last_at"] is not None]
    return max(found) if found else None


def card_keys(store, uid: str) -> tuple:
    """(uids, origins) of one card: its own id plus the ids it absorbed, and its X-GOOSE-ORIGIN lines."""
    card = store.read_card(store.path(uid))
    values = lambda name: [str(prop.value) for prop in card.contents.get(name, []) if str(prop.value)]
    return [uid, *values("x-goose-merged-uid")], values("x-goose-origin")


def for_contact(store, uid) -> dict:
    """The activity op: like GET /v1/contacts/{id}/activity, including the redirect for a merged-away id.
    The contact id is `uid` here (not `id`): in the --serve protocol `id` is the request's correlation id."""
    path = store.path(uid)  # validates the id
    redirected = None
    if not path.is_file():
        targets: dict = {}
        for other in sorted(store.vdir.glob("*.vcf")):
            try:
                text = other.read_text(encoding="utf-8")
            except OSError:
                continue
            if uid in text and not other.is_symlink():
                for old in card_keys(store, other.stem)[0][1:]:
                    targets.setdefault(old, other.stem)
        target, hops = targets.get(uid), 0
        while target and not (store.vdir / f"{target}.vcf").is_file() and hops < 16:
            target, hops = targets.get(target), hops + 1
        if not target or not (store.vdir / f"{target}.vcf").is_file():
            raise backend.ContactError("not_found", "No such contact", uid=uid)
        redirected, uid = uid, target
    uids, origins = card_keys(store, uid)
    payload = {"uid": uid, "activity": lookup(uids, origins)}
    monthly = monthly_for(uids, origins)
    if monthly:  # only when the enrichers have counted months, so older readers see the old shape
        payload["monthly"] = monthly
    if redirected:
        payload["redirected_from"] = redirected
    return payload
