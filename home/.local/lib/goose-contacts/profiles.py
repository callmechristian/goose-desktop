"""Full profiles: derived values, resolved relations, suggestions (CONTACTS-HUB.md section 10).

`view(store, model)` is the `profile` block of a full contact (op `get`): the Known meter, what is derived (age from the
birthday, local time from the country, "first contact Mar 2019 via Mail" from the activity), the relations resolved to
the people they point at, and the pending suggestions. Nothing here is written to a card on its own.

Suggestions (10.3, never auto-applied) live in <state>/goose-contacts/triage.db, table `profile_suggestions`
(uid, field, value, source, confidence, rev, status). The deterministic ones are computed here without a model:
    country  from the region of mobile numbers (phonenumbers) and from the country of an address (ADR)
    since    from the earliest first_at over all channels of the activity db (the mail date included)
    nameday  from the given name, in the built-in Romanian Orthodox and Catholic calendars (nameday.py). Confidence 0.6,
             below CONFIDENT: "Accept all confident" never applies it, it is never saved on its own, and it shows in the
             person's profile only (the cross-contact list and its counters leave name days out: one per person would
             flood Clean up).
The model-assisted ones (language, how_met, education, interest, relation, pronouns) come from the facts pass
(facts.py) and are listed together with these; accepting one runs facts-apply's mapping to the field.

Ops: `profile-suggestions {uid?}`, `profile-apply {items:[{id, accept|dismiss}]}` and the CLI `profile-scan`.
A suggestion is stale when the card changed since it was computed (REV); listing and scanning recompute the cheap ones
in place, so ids stay stable while they still hold.
"""

from __future__ import annotations

from contextlib import closing
from datetime import date, datetime, timezone
import re

import phonenumbers

import activity
import backend
from backend import ContactError
import iso
import nameday
import profile_schema
import triage

CONFIDENT = 0.8          # "Accept all confident" and the chips' emphasis
MAX_ITEMS = 2000
PROFILE_FIELDS = ("country", "since", "nameday")   # fields the non-model scan can suggest
NAMEDAY_CONFIDENCE = 0.6
STRUCTURED_SOURCES = ("capture", "lookup")   # rows whose value is a JSON payload {entry, op, ...}, shown as chips by their own panel
QUIET_FIELDS = ("nameday",)   # suggested per person, left out of the cross-contact list and counts (see module docstring)
SCHEMA = """
CREATE TABLE IF NOT EXISTS profile_suggestions (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    uid         TEXT NOT NULL,
    field       TEXT NOT NULL,
    value       TEXT NOT NULL,
    source      TEXT NOT NULL,
    confidence  REAL NOT NULL,
    rev         TEXT NOT NULL,
    status      TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'dismissed')),
    created_at  TEXT NOT NULL,
    decided_at  TEXT,
    meta        TEXT NOT NULL DEFAULT '',
    UNIQUE (uid, field, value)
);
CREATE INDEX IF NOT EXISTS profile_suggestions_by_uid ON profile_suggestions (uid, status);
CREATE TABLE IF NOT EXISTS captures (
    id          TEXT PRIMARY KEY,
    uid         TEXT NOT NULL,
    text        TEXT NOT NULL,
    created_at  TEXT NOT NULL,
    undo        TEXT NOT NULL DEFAULT '{}',
    undone_at   TEXT
);
"""
SOURCE_LABELS = {"phone": "mobile number", "address": "address", "phone+address": "mobile number and address"}
CHANNEL_NAMES = {"whatsapp": "WhatsApp", "telegram": "Telegram", "mail": "Mail", "call": "Phone", "sms": "SMS"}
MONTHS = ("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")


def open_db():
    connection = triage.open_db()
    connection.executescript(SCHEMA)
    if "meta" not in {row[1] for row in connection.execute("PRAGMA table_info(profile_suggestions)")}:
        connection.execute("ALTER TABLE profile_suggestions ADD COLUMN meta TEXT NOT NULL DEFAULT ''")   # tables from before quick capture
    connection.commit()
    return connection


# --- derived values --------------------------------------------------------------------------------

def age_of(birthday: str, today: date | None = None):
    """Whole years since a full birthday date (YYYY-MM-DD), else None (no year, no date, or in the future)."""
    if not backend.FULL_DATE.fullmatch(birthday or ""):
        return None
    try:
        born = date.fromisoformat(birthday)
    except ValueError:
        return None
    today = today or date.today()
    years = today.year - born.year - ((today.month, today.day) < (born.month, born.day))
    return years if years >= 0 else None


def month_label(stamp: str) -> str:
    """"2019-03" gives "Mar 2019"; "2019" stays "2019"; "2019-03-14" gives "14 Mar 2019"."""
    found = re.fullmatch(r"(\d{4})(?:-(\d{2})(?:-(\d{2}))?)?", stamp or "")
    if not found:
        return stamp or ""
    year, month, day = found.groups()
    if not month:
        return year
    name = MONTHS[int(month) - 1] if 1 <= int(month) <= 12 else month
    return f"{int(day)} {name} {year}" if day else f"{name} {year}"


def home_country(model: dict) -> str:
    """The country their local time follows: the one marked as where they live, else the first."""
    entries = model.get("country") or []
    home = next((entry["value"] for entry in entries if entry.get("role") == "home"), "")
    return home or (entries[0]["value"] if entries else "")


def city_of(model: dict) -> str:
    return next((entry["city"] for entry in model.get("addresses", []) if entry.get("city")), "")


def first_contact(model: dict, firsts=None):
    """{at, month, channel} of the oldest recorded interaction, from the activity db; None when there is none."""
    by_uid, by_origin = firsts if firsts is not None else activity.first_contacts()
    best = None
    for found in (*(by_uid.get(key) for key in [model["uid"], *model.get("merged_uids", [])]),
                  *(by_origin.get(key) for key in model.get("origins", []))):
        if found is not None and (best is None or found[1] < best[1]):
            best = found
    if best is None or best[1] < 631152000:   # before 1990: a broken clock, not a first contact
        return None
    return {"at": best[1], "month": datetime.fromtimestamp(best[1]).strftime("%Y-%m"), "channel": best[0]}


def derived(model: dict, now: datetime | None = None, firsts=None, home_zone: str | None = None) -> dict:
    """What the profile shows in a lighter style with its source: age, local time and the first contact."""
    found: dict = {}
    age = age_of(model.get("birthday", ""), now.date() if now else None)
    if age is not None:
        found["age"] = {"value": age, "source": "birthday"}
    code = home_country(model)
    if code:
        moment = iso.local_time(code, city_of(model), now, home_zone)
        if moment is not None:
            found["local_time"] = dict(moment, source="country" + (" and city" if city_of(model) and moment["zone"] else ""),
                                       country_name=iso.country_name(code), flag=iso.flag(code))
    first = first_contact(model, firsts)
    if first is not None:
        found["first_contact"] = dict(first, label=month_label(first["month"]), channel_name=CHANNEL_NAMES.get(first["channel"], first["channel"]),
                                      source="activity")
    return found


# --- relations ---------------------------------------------------------------------------------------

def is_reference(entry: dict) -> bool:
    """A relation entry points at a contact when it has a stored name or its value looks like a contact id that is not
    plain text; free text (a name with spaces, a word) is shown as written."""
    value = entry.get("value", "")
    if entry.get("name"):
        return True
    return bool(profile_schema.HEX_UID.fullmatch(value))


def redirect_target(store, uid: str):
    """The live uid that absorbed `uid` (X-GOOSE-MERGED-UID), following the chain; None when nothing did."""
    needle = uid.casefold()
    hops, current = 0, uid
    while hops < 16:
        found = None
        for path in sorted(store.vdir.glob("*.vcf")):
            if path.is_symlink() or not path.is_file():
                continue
            try:
                text = path.read_text(encoding="utf-8")
            except OSError:
                continue
            if current.casefold() in text.casefold():
                try:
                    card = store.read_card(path)
                except ContactError:
                    continue
                if any(str(prop.value).casefold() == current.casefold() for prop in card.contents.get("x-goose-merged-uid", [])):
                    found = path.stem
                    break
        if found is None:
            return None
        if (store.vdir / f"{found}.vcf").is_file():
            return found
        current, hops = found, hops + 1
    return None


def resolve_relation(store, entry: dict, own_uid: str = "") -> dict:
    """One relation for the views: {kind, kind_label, state, uid, name, tier, contact_kind, photo}.

    state "contact": the contact exists (uid is the live one; "redirected" when the stored id was merged away);
    "removed": the contact is gone, name is the stored name or "a removed contact"; "text": free text as written."""
    kinds = {item["key"]: item["label"] for item in profile_schema.VOCAB["relation_kinds"]}
    kind = entry.get("kind", "")
    result = {"kind": kind, "kind_label": kinds.get(kind, kind.capitalize()), "value": entry.get("value", ""),
              "state": "text", "uid": "", "name": entry.get("value", ""), "tier": "", "contact_kind": "person",
              "self_reference": False}
    if not is_reference(entry) and not (profile_schema.UID_LIKE.fullmatch(entry.get("value", "")) and
                                        (store.vdir / f"{entry.get('value', '')}.vcf").is_file()):
        return result
    uid = entry["value"]
    live = uid
    state = "contact"
    path = store.vdir / f"{uid}.vcf" if profile_schema.UID_LIKE.fullmatch(uid) else None
    if path is None or not path.is_file():
        target = redirect_target(store, uid) if path is not None else None
        if target:
            live, state = target, "redirected"
            path = store.vdir / f"{target}.vcf"
        else:
            archived = store.archive_dir / f"{uid}.vcf" if path is not None else None
            if archived is not None and archived.is_file():
                path, state = archived, "archived"
            else:
                path = None
    if path is None:
        result.update(state="removed", name=entry.get("name") or "a removed contact")
        return result
    try:
        card = store.read_card(path)
        model = backend.card_model(card, live, with_photo=False)
    except ContactError:
        result.update(state="removed", name=entry.get("name") or "a removed contact")
        return result
    result.update(state=state, uid=live, name=model["fn"] or entry.get("name") or "a removed contact", tier=model["tier"],
                  contact_kind=model["kind"], self_reference=(live == own_uid))
    return result


def resolved_relations(store, model: dict, key: str = "relations") -> list:
    """The entries of a relation field (relations, introduced_by) resolved to the people they point at."""
    return [resolve_relation(store, entry, model["uid"]) for entry in model.get(key, [])]


# --- the profile block of a full contact ---------------------------------------------------------------

def decorate(model: dict) -> dict:
    countries = [{"code": entry["value"], "name": iso.country_name(entry["value"]), "flag": iso.flag(entry["value"]),
                  "role": entry.get("role", "home")} for entry in model.get("country", [])]
    languages = [{"code": entry["value"], "name": iso.language_name(entry["value"]), "level": entry.get("level", "")}
                 for entry in model.get("languages", [])]
    travel = [{"code": entry["value"], "name": iso.country_name(entry["value"]), "flag": iso.flag(entry["value"]),
               "role": entry.get("role", "visited")} for entry in model.get("travel", [])]
    nationality = [{"code": entry["value"], "name": iso.country_name(entry["value"]), "flag": iso.flag(entry["value"])}
                   for entry in model.get("nationality", [])]
    return {"countries": countries, "languages": languages, "travel": travel, "nationality": nationality}


def view(store, model: dict, now: datetime | None = None) -> dict:
    """The `profile` block: {known, derived, countries, languages, travel, nationality, relations, introduced_by, suggestions}."""
    block = {"known": profile_schema.known(model)}
    if model["kind"] == "business":
        block.update(derived={}, countries=[], languages=[], travel=[], nationality=[], relations=[], introduced_by=[],
                     suggestions=[])
        return block
    block["derived"] = derived(model, now)
    block.update(decorate(model))
    block["relations"] = resolved_relations(store, model)
    block["introduced_by"] = resolved_relations(store, model, "introduced_by")
    try:
        block["suggestions"] = suggestions_for(store, model["uid"], model)
    except Exception:  # a broken triage db must not hide the contact
        block["suggestions"] = []
    return block


# --- computing the cheap suggestions ---------------------------------------------------------------------

def phone_regions(model: dict) -> set:
    """ISO regions of the mobile numbers of a contact (phonenumbers); a number typed 'cell' counts when it parses."""
    found = set()
    for entry in model.get("phones", []):
        try:
            number = phonenumbers.parse(entry["value"], None if entry["value"].strip().startswith("+") else "RO")
        except phonenumbers.NumberParseException:
            continue
        if not phonenumbers.is_possible_number(number):
            continue
        kind = phonenumbers.number_type(number)
        mobile = kind in (phonenumbers.PhoneNumberType.MOBILE, phonenumbers.PhoneNumberType.FIXED_LINE_OR_MOBILE) \
            or "cell" in entry.get("types", [])
        region = phonenumbers.region_code_for_number(number)
        if mobile and region in iso.COUNTRIES:
            found.add(region)
    return found


def address_countries(model: dict) -> set:
    return {code for code in (iso.country_code(entry.get("country", "")) for entry in model.get("addresses", [])) if code}


def compute(model: dict, firsts=None) -> list:
    """[{field, value, source, confidence}] the data supports for this card, whatever is already saved left out."""
    if model["kind"] == "business":
        return []
    have = {entry["value"] for entry in model.get("country", [])}
    by_phone, by_address = phone_regions(model), address_countries(model)
    found = []
    for code in sorted(by_phone | by_address):
        if code in have:
            continue
        both = code in by_phone and code in by_address
        source = "phone+address" if both else "address" if code in by_address else "phone"
        found.append({"field": "country", "value": code, "source": source,
                      "confidence": 0.95 if both else 0.85 if source == "address" else 0.7})
    if not model.get("since"):
        first = first_contact(model, firsts)
        if first is not None:
            found.append({"field": "since", "value": first["month"], "source": "activity:" + first["channel"],
                          "confidence": 0.85})
    if not model.get("nameday"):
        given = backend.list_names(model)[0]
        days: dict = {}
        for entry in nameday.suggest(given):
            days.setdefault(entry["date"], []).append(entry["calendar"])
        for date_, calendars in days.items():
            found.append({"field": "nameday", "value": date_, "source": "name:" + "+".join(c for c in ("orthodox", "catholic") if c in calendars),
                          "confidence": NAMEDAY_CONFIDENCE})
    return found


def now_stamp() -> str:
    return triage.now_stamp()


def sync_uid(db, model: dict, firsts=None) -> dict:
    """Make the pending rows of one card match what compute() says; decided rows are never touched or recreated."""
    uid, rev = model["uid"], model.get("rev", "")
    wanted = {(item["field"], item["value"]): item for item in compute(model, firsts)}
    rows = db.execute("SELECT id, field, value, status, source FROM profile_suggestions WHERE uid = ?", (uid,)).fetchall()
    counts = {"kept": 0, "added": 0, "removed": 0}
    known = set()
    for row in rows:
        key = (row["field"], row["value"])
        known.add(key)
        if row["status"] != "pending" or row["field"] not in PROFILE_FIELDS or row["source"] in STRUCTURED_SOURCES:
            continue
        item = wanted.get(key)
        if item is None:
            db.execute("DELETE FROM profile_suggestions WHERE id = ?", (row["id"],))
            counts["removed"] += row["field"] not in QUIET_FIELDS
        else:
            db.execute("UPDATE profile_suggestions SET rev = ?, source = ?, confidence = ? WHERE id = ?",
                       (rev, item["source"], item["confidence"], row["id"]))
            counts["kept"] += row["field"] not in QUIET_FIELDS
    for key, item in wanted.items():
        if key in known:
            continue
        db.execute("INSERT INTO profile_suggestions (uid, field, value, source, confidence, rev, created_at) "
                   "VALUES (?, ?, ?, ?, ?, ?, ?)", (uid, item["field"], item["value"], item["source"],
                                                    item["confidence"], rev, now_stamp()))
        counts["added"] += item["field"] not in QUIET_FIELDS
    return counts


def scan(store, uid: str | None = None) -> dict:
    """`desktop-contacts profile-scan`: compute the non-model suggestions (country, since) for every live person (or
    one). Re-runnable and cheap; no model call. Returns {people, added, kept, removed, pending}."""
    models, _ = store.models()
    if uid is not None:
        models = [model for model in models if model["uid"] == uid]
    firsts = activity.first_contacts()
    total = {"people": 0, "added": 0, "kept": 0, "removed": 0}
    with closing(open_db()) as db:
        for model in models:
            counts = sync_uid(db, model, firsts)
            total["people"] += 1
            for key in ("added", "kept", "removed"):
                total[key] += counts[key]
        if uid is None:   # a card that is gone takes its pending suggestions with it
            live = {model["uid"] for model in models}
            for row in db.execute("SELECT DISTINCT uid FROM profile_suggestions WHERE status = 'pending'").fetchall():
                if row["uid"] not in live:
                    total["removed"] += db.execute("DELETE FROM profile_suggestions WHERE uid = ? AND status = 'pending'",
                                                   (row["uid"],)).rowcount
        db.commit()
        total["pending"] = db.execute("SELECT COUNT(*) FROM profile_suggestions WHERE status = 'pending' AND field NOT IN ("
                                      + ",".join("?" * len(QUIET_FIELDS)) + ")", QUIET_FIELDS).fetchone()[0]
    return total


# --- listing ------------------------------------------------------------------------------------------------

def describe_item(field: str, value: str, source: str, name: str = "") -> dict:
    """The words of one suggestion: label (the thing), flag, and where it came from. `name` is the table name behind a
    name day."""
    spec = profile_schema.BY_KEY.get(field, {"label": field})
    item = {"field_label": spec.get("label", field), "label": value, "flag": ""}
    if field == "country":
        item.update(label=iso.country_name(value), flag=iso.flag(value))
    elif field == "since":
        item.update(label=month_label(value))
    elif field == "nameday":
        item.update(label=nameday.day_text(value))
    if source.startswith("name:"):
        calendars = source.split(":", 1)[1].split("+")
        words = {"orthodox": "Romanian Orthodox calendar", "catholic": "Catholic calendar"}
        item["source_label"] = " and ".join(words.get(calendar, calendar) for calendar in calendars) + (f", {name}" if name else "")
    elif source.startswith("activity:"):
        item["source_label"] = "first contact via " + CHANNEL_NAMES.get(source.split(":", 1)[1], source.split(":", 1)[1])
    elif source.startswith("facts"):
        item["source_label"] = "from your conversations"
    else:
        item["source_label"] = SOURCE_LABELS.get(source, source)
    return item


def row_item(row, model: dict | None = None) -> dict:
    item = {"id": f"p{row['id']}", "uid": row["uid"], "field": row["field"], "value": row["value"], "source": row["source"],
            "confidence": row["confidence"], "confident": row["confidence"] >= CONFIDENT, "origin": "profile"}
    name = ""
    if row["field"] == "nameday" and model is not None:
        name = next((entry["name"] for entry in nameday.suggest(backend.list_names(model)[0]) if entry["date"] == row["value"]), "")
    item.update(describe_item(row["field"], row["value"], row["source"], name))
    return item


def fact_items(store, uid: str | None = None) -> list:
    """Pending facts of the profile kinds (language, how_met, education, interest, relation, pronouns) that carry their
    structure, as suggestions. Listing everyone attaches facts to contacts first; one contact's view does not (cheap)."""
    import facts
    with closing(facts.open_facts()) as connection:
        if uid is None:
            import sources
            facts.attach(connection, sources.ContactIndex(store))
        marks = ",".join("?" * len(facts.PROFILE_KINDS))
        rows = connection.execute(
            f"SELECT * FROM facts WHERE status = 'pending' AND contact_uid IS NOT NULL AND kind IN ({marks}) ORDER BY id",
            list(facts.PROFILE_KINDS)).fetchall()
    return [facts.suggestion_item(row) for row in rows
            if facts.is_profile_fact(row) and (uid is None or row["contact_uid"] == uid)]


def suggestions_for(store, uid: str, model: dict | None = None) -> list:
    """Pending suggestions of one contact, fresh: [{id, field, value, label, flag, source_label, confidence, ...}]."""
    if model is None:
        model = store.detail(uid)
    with closing(open_db()) as db:
        sync_uid(db, model)
        db.commit()
        rows = db.execute("SELECT * FROM profile_suggestions WHERE uid = ? AND status = 'pending' AND rev = ? AND source NOT IN ('capture', 'lookup') ORDER BY id",
                          (uid, model.get("rev", ""))).fetchall()
    items = [row_item(row, model) for row in rows]
    items += fact_items(store, uid)
    return sorted(items, key=lambda item: (-item["confidence"], item["field"], item["label"].casefold()))


def list_suggestions(store, uid: str | None = None) -> dict:
    """`profile-suggestions {uid?}`. With a uid: {uid, suggestions}. Without: every contact's, grouped by contact
    (name order), plus counts: {groups: [{uid, name, items}], count, confident}."""
    if uid is not None:
        if not isinstance(uid, str) or not backend.UID_PATTERN.fullmatch(uid):
            raise ContactError("invalid_request", "uid must be a contact identifier returned by list or search")
        return {"uid": uid, "suggestions": suggestions_for(store, uid)}
    scan(store)
    models, _ = store.models()
    names = {model["uid"]: model["fn"] for model in models}
    revs = {model["uid"]: model.get("rev", "") for model in models}
    with closing(open_db()) as db:
        rows = db.execute("SELECT * FROM profile_suggestions WHERE status = 'pending' AND source NOT IN ('capture', 'lookup') AND field NOT IN ("
                          + ",".join("?" * len(QUIET_FIELDS)) + ") ORDER BY id", QUIET_FIELDS).fetchall()
    grouped: dict = {}
    for row in rows:
        if row["uid"] in names and revs.get(row["uid"]) == row["rev"]:
            grouped.setdefault(row["uid"], []).append(row_item(row))
    for item in fact_items(store):
        if item["uid"] in names:
            grouped.setdefault(item["uid"], []).append(item)
    groups = []
    for uid_, items in sorted(grouped.items(), key=lambda pair: (names[pair[0]].casefold(), pair[0])):
        items.sort(key=lambda item: (-item["confidence"], item["field"], item["label"].casefold()))
        groups.append({"uid": uid_, "name": names[uid_], "items": items})
    count = sum(len(group["items"]) for group in groups)
    return {"groups": groups, "count": count,
            "confident": sum(1 for group in groups for item in group["items"] if item["confident"])}


# --- profile-apply ------------------------------------------------------------------------------------------

ITEM_KEYS = {"id", "accept", "dismiss"}


def parse_items(plan) -> list:
    if not isinstance(plan, dict) or set(plan) != {"items"} or not isinstance(plan["items"], list) or len(plan["items"]) > MAX_ITEMS:
        raise ContactError("invalid_request", "profile-apply takes {\"items\": [{id, accept: true} | {id, dismiss: true}]}")
    items = []
    for raw in plan["items"]:
        if not isinstance(raw, dict) or set(raw) - ITEM_KEYS or not isinstance(raw.get("id"), str) \
                or not re.fullmatch(r"[pf]\d{1,12}", raw["id"]) or bool(raw.get("accept")) == bool(raw.get("dismiss")):
            raise ContactError("invalid_request", "Each item needs an id (from profile-suggestions) and exactly one of accept, dismiss")
        items.append({"id": raw["id"], "accept": bool(raw.get("accept"))})
    return items


def fields_for(detail: dict, rows: list, touched: dict | None = None, photos: list | None = None) -> tuple:
    """(fields to update, {row id: where}) for the accepted rows of one contact. Rows of source capture (any registry field,
    capture.py) are merged by capture.apply_suggestion, which also notes in `touched` which fields each one changed."""
    fields: dict = {}
    where: dict = {}
    for row in rows:
        if row["source"] == "capture":
            import capture
            where[row["id"]] = capture.apply_suggestion(detail, fields, row, touched)
        elif row["field"] == "country":
            current = list(fields.get("country", detail.get("country", [])))
            if any(entry["value"] == row["value"] for entry in current):
                where[row["id"]] = "unchanged"
                continue
            role = "origin" if any(entry.get("role") == "home" for entry in current) else "home"
            fields["country"] = [*current, {"value": row["value"], "role": role}]
            where[row["id"]] = "COUNTRY"
        elif row["field"] == "since":
            if fields.get("since") or detail.get("since"):
                where[row["id"]] = "unchanged"
                continue
            fields["since"] = row["value"]
            where[row["id"]] = "SINCE"
        elif row["field"] == "nameday":
            if fields.get("nameday") or detail.get("nameday"):
                where[row["id"]] = "unchanged"
                continue
            fields["nameday"] = row["value"]
            where[row["id"]] = "NAMEDAY"
        else:
            where[row["id"]] = "unsupported"
    return fields, where


def apply(store, plan) -> dict:
    """`profile-apply`: write the accepted suggestions and settle the dismissed ones, after one snapshot, through the
    Store's conflict-aware path. Ids: "p<N>" a profile_suggestions row, "f<N>" a pending fact of a profile kind.
    Reply: {snapshot, accepted, dismissed, written, applied, skipped, failed}. A suggestion computed from an older
    version of the card (REV) is skipped as "stale"; run profile-suggestions again."""
    items = parse_items(plan)
    result = {"snapshot": None, "accepted": [], "dismissed": [], "written": [], "applied": [], "skipped": [], "failed": []}
    seen, work = set(), []
    for item in items:
        if item["id"] in seen:
            result["skipped"].append({"id": item["id"], "reason": "duplicate"})
        else:
            seen.add(item["id"])
            work.append(item)
    if any(item["accept"] for item in work):
        import merge
        result["snapshot"] = merge.snapshot(store)
    fact_accept = [int(item["id"][1:]) for item in work if item["id"][0] == "f" and item["accept"]]
    fact_reject = [int(item["id"][1:]) for item in work if item["id"][0] == "f" and not item["accept"]]
    stamp = now_stamp()
    with closing(open_db()) as db:
        rows = {item["id"]: db.execute("SELECT * FROM profile_suggestions WHERE id = ?", (int(item["id"][1:]),)).fetchone()
                for item in work if item["id"][0] == "p"}
        by_uid: dict = {}
        for item in work:
            if item["id"][0] != "p":
                continue
            row = rows[item["id"]]
            if row is None:
                result["skipped"].append({"id": item["id"], "reason": "unknown_suggestion"})
            elif row["status"] != "pending":
                result["skipped"].append({"id": item["id"], "reason": "not_pending"})
            elif not item["accept"]:
                db.execute("UPDATE profile_suggestions SET status = 'dismissed', decided_at = ? WHERE id = ?", (stamp, row["id"]))
                result["dismissed"].append(item["id"])
            else:
                by_uid.setdefault(row["uid"], []).append((item["id"], row))
        for uid, pairs in by_uid.items():
            try:
                detail = store.detail(uid)
            except ContactError as exc:
                for identifier, _ in pairs:
                    result["failed"].append({"id": identifier, "code": exc.code, "message": exc.message})
                continue
            fresh = []
            for identifier, row in pairs:
                if row["rev"] != detail.get("rev", ""):
                    result["skipped"].append({"id": identifier, "reason": "stale"})
                else:
                    fresh.append((identifier, row))
            if not fresh:
                continue
            touched: dict = {}
            photos: list = []
            fields, where = fields_for(detail, [dict(row, id=identifier) for identifier, row in fresh], touched, photos)
            try:
                if fields or photos:
                    written = detail
                    if fields:
                        written = store.update(uid, fields, detail["expected"])
                    for path in photos:      # a logo or avatar: the existing photo op, one file at a time
                        written = store.add_photo(uid, path, written.get("expected"))
                    result["written"].append(uid)
                    if touched:   # quick capture: what each field held before and after, for capture-undo
                        import capture
                        capture.record_apply(db, uid, detail, written, touched)
                    new_rev = written.get("rev", "")
                    # The write bumped REV: the suggestions still pending for this card follow it, so they never read as stale.
                    db.execute("UPDATE profile_suggestions SET rev = ? WHERE uid = ? AND status = 'pending'", (new_rev, uid))
            except ContactError as exc:
                for identifier, _ in fresh:
                    result["failed"].append({"id": identifier, "code": exc.code, "message": exc.message})
                continue
            for identifier, row in fresh:
                db.execute("UPDATE profile_suggestions SET status = 'accepted', decided_at = ? WHERE id = ?", (stamp, row["id"]))
                result["accepted"].append(identifier)
                result["applied"].append({"id": identifier, "uid": uid, "into": where[identifier]})
        db.commit()
    if fact_accept or fact_reject:
        import facts
        reply = facts.apply(store, {"accept": fact_accept, "reject": fact_reject}, snapshot=result["snapshot"] or "")
        result["accepted"] += [f"f{identifier}" for identifier in reply["accepted"]]
        result["dismissed"] += [f"f{identifier}" for identifier in reply["rejected"]]
        result["written"] += [uid for uid in reply["written"] if uid not in result["written"]]
        result["applied"] += [dict(item, id=f"f{item['id']}") for item in reply["applied"]]
        result["skipped"] += [dict(item, id=f"f{item['id']}") for item in reply["skipped"]]
        result["failed"] += [dict(item, id=f"f{item['id']}") for item in reply["failed"]]
    return result
