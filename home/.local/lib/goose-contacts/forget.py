"""Forgotten people: one-way fingerprints of contacts the user never wants suggested again.

`<state>/goose-contacts/forgotten.json` holds {"salt", "keys", "note"}. A key is
sha256(f"{salt}:{kind}:{value}") with kind `tel` (E.164 when it parses, else the raw stripped value),
`email` (stripped, casefolded) or `origin` (an X-GOOSE-ORIGIN value such as gaggle:123). The raw
values are never stored or logged. A card is forgotten when ANY of its phones, e-mails or origins
matches. A missing or corrupt file means nothing is forgotten.

`forget` (op, {uids:[...]}) takes a snapshot, adds the cards' keys, deletes the cards (live and
archive) and removes their rows from facts.db, triage.db and activity.db.
"""

from __future__ import annotations

from contextlib import closing
import hashlib
import json
import os
from pathlib import Path
import secrets
import sqlite3

import backend
from backend import ContactError
import phones

MAX_FORGET = 200
_cache: dict = {"stamp": None, "salt": "", "keys": frozenset()}


def path() -> Path:
    return backend.state_dir() / "forgotten.json"


def fingerprint(salt: str, kind: str, value: str) -> str:
    return hashlib.sha256(f"{salt}:{kind}:{value}".encode("utf-8")).hexdigest()


def read_file() -> dict:
    """The parsed file, or an empty record when it is missing or unusable."""
    empty = {"salt": "", "keys": [], "note": ""}
    try:
        data = json.loads(path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return empty
    if not (isinstance(data, dict) and isinstance(data.get("salt"), str) and data["salt"]
            and isinstance(data.get("keys"), list)):
        return empty
    return {"salt": data["salt"], "keys": [key for key in data["keys"] if isinstance(key, str)],
            "note": data["note"] if isinstance(data.get("note"), str) else ""}


def load() -> dict:
    """{"salt", "keys": frozenset}, cached by the file's mtime."""
    target = path()
    try:
        info = target.stat()
        stamp = (str(target), info.st_mtime_ns, info.st_size)
    except OSError:
        stamp = None
    if stamp is not None and _cache["stamp"] == stamp:
        return {"salt": _cache["salt"], "keys": _cache["keys"]}
    if stamp is None:
        data = {"salt": "", "keys": []}
    else:
        data = read_file()
    _cache.update(stamp=stamp, salt=data["salt"], keys=frozenset(data["keys"]))
    return {"salt": _cache["salt"], "keys": _cache["keys"]}


def clear_cache() -> None:
    _cache.update(stamp=None, salt="", keys=frozenset())


# --- what a card is made of ---------------------------------------------------------

def value_texts(items) -> list:
    found = []
    for item in items or []:
        value = item.get("value") if isinstance(item, dict) else item
        text = str(value).strip() if value is not None else ""
        if text:
            found.append(text)
    return found


def parts_of(card) -> tuple:
    """(phones, emails, origins) as plain strings, from a vCard, a merge Entry, a card model or an enricher card."""
    if hasattr(card, "card") and hasattr(card, "model"):
        card = card.card
    contents = getattr(card, "contents", None)
    if contents is not None:
        def lines(name):
            return [str(prop.value) for prop in contents.get(name, [])]
        return lines("tel"), lines("email"), lines("x-goose-origin")
    if isinstance(card, dict):
        origins = list(card.get("origins") or [])
        if card.get("origin"):
            origins.append(card["origin"])
        return value_texts(card.get("phones")), value_texts(card.get("emails")), value_texts(origins)
    return [], [], []


def keys_of(card, salt: str) -> list:
    telephones, emails, origins = parts_of(card)
    found = []
    for raw in telephones:
        text = raw.strip()
        if text[:4].lower() == "tel:":
            text = text[4:].strip()
        for value in dict.fromkeys(item for item in (phones.normalize(text), text) if item):
            found.append(fingerprint(salt, "tel", value))
    for address in emails:
        found.append(fingerprint(salt, "email", address.strip().casefold()))
    for origin in origins:
        found.append(fingerprint(salt, "origin", origin.strip()))
    return found


def is_forgotten(card) -> bool:
    """True when ANY phone, e-mail or origin of the card is on the list."""
    state = load()
    if not state["keys"]:
        return False
    return any(key in state["keys"] for key in keys_of(card, state["salt"]))


def origin_forgotten(origin) -> bool:
    return is_forgotten({"origin": str(origin)})


def add(card) -> int:
    """Add a card's keys; returns how many were new. Several cards: add_all."""
    return add_all([card])


def add_all(cards) -> int:
    state = read_file()
    if not state["salt"]:
        if path().exists():  # keep an unusable file for the user to look at
            try:
                os.replace(path(), path().with_name(path().name + ".bad"))
            except OSError:
                pass
        state["salt"] = secrets.token_hex(16)
    known = set(state["keys"])
    before = len(known)
    for card in cards:
        for key in keys_of(card, state["salt"]):
            if key not in known:
                known.add(key)
                state["keys"].append(key)
    added = len(known) - before
    if added or not path().exists():
        state["note"] = state["note"] or "One-way fingerprints of forgotten people; the values are not recoverable."
        target = path()
        target.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        backend.atomic_write(target, json.dumps(state, indent=1).encode("utf-8"))
        os.chmod(target, 0o600)
    clear_cache()
    return added


# --- the op -----------------------------------------------------------------------

def table_exists(db, name: str) -> bool:
    return db.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", (name,)).fetchone() is not None


def delete_rows(file: Path, jobs: list) -> int:
    """Run (table, sql, params) deletes on an existing database; returns the rows removed."""
    if not file.is_file():
        return 0
    removed = 0
    try:
        with closing(sqlite3.connect(file, timeout=10)) as db:
            for table, sql, params in jobs:
                if table_exists(db, table):
                    removed += max(db.execute(sql, params).rowcount, 0)
            db.commit()
    except sqlite3.Error:
        pass
    return removed


def dupes_rows(file: Path, uids: set) -> list:
    """Keys of the dupes rows whose uids include one of these."""
    if not file.is_file():
        return []
    try:
        with closing(sqlite3.connect(file, timeout=10)) as db:
            if not table_exists(db, "dupes"):
                return []
            keys = []
            for key, text in db.execute("SELECT key, uids FROM dupes"):
                try:
                    if uids & set(json.loads(text)):
                        keys.append(key)
                except (TypeError, ValueError):
                    continue
            return keys
    except sqlite3.Error:
        return []


def forget(store, request) -> dict:
    import merge  # merge imports this module at load time
    request = request if isinstance(request, dict) else {}
    uids = request.get("uids")
    if (not isinstance(uids, list) or not uids or len(uids) > MAX_FORGET
            or not all(isinstance(uid, str) for uid in uids)):
        raise ContactError("invalid_request", f"uids must be a list of 1 to {MAX_FORGET} contact identifiers")
    found = []
    for uid in dict.fromkeys(uids):
        for archived in (False, True):
            target = store.path(uid, archived)
            if target.exists():
                found.append((uid, archived, store.read_card(target)))
                break
        else:
            raise ContactError("not_found", "The contact no longer exists; find it again", uid=uid)
    merge.snapshot(store)
    keys_added = add_all([card for _, _, card in found])
    gone = [uid for uid, _, _ in found]
    for uid, archived, _ in found:
        store.delete(uid, archived)
    wanted = set(gone)
    marks = ",".join("?" for _ in gone)
    removed = 0
    import activity
    import facts
    import triage
    removed += delete_rows(facts.facts_path(), [("facts", f"DELETE FROM facts WHERE contact_uid IN ({marks})", gone)])
    removed += delete_rows(activity.db_path(), [("activity", f"DELETE FROM activity WHERE uid IN ({marks})", gone)])
    keys = dupes_rows(triage.db_path(), wanted)
    jobs = [("suggestions", f"DELETE FROM suggestions WHERE uid IN ({marks})", gone),
            ("names", f"DELETE FROM names WHERE uid IN ({marks})", gone)]
    if keys:
        jobs.append(("dupes", f"DELETE FROM dupes WHERE key IN ({','.join('?' for _ in keys)})", keys))
    removed += delete_rows(triage.db_path(), jobs)
    return {"forgotten": gone, "keys_added": keys_added, "rows_removed": removed}
