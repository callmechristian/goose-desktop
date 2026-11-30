"""The profile field registry and its card mapping (CONTACTS-HUB.md 10, 11).

`profile_schema.json` is the one declaration of the profile fields: section, key, label, type, repeatable, storage (the
vCard property and its params), the counts-toward-Known flag, placeholder and help. This module loads it and generates
everything the backend needs from it: card_model reads the fields, apply_fields writes them (surgically: property lines
that do not change are kept as they are, with whatever extra params another app put on them), validated_fields checks
them, the merge engine unions them, and `known()` computes the Known meter. The QML views read the same file through the
`profile-schema` op, so a field added to the JSON appears in the profile view, the editor and the meter with no other
change.

MODEL SHAPE and STORAGE per field type (the "type" of a registry field). A model value is what `get` returns under the
field's key and what `update` takes; storage is the vCard line. Unknown params on a line that did not change are kept.

    text, multiline   str                                   X-GOOSE-<KEY>:text
    date              str, "" when unknown. What it may hold is the field's `precision` list: "year" YYYY, "month" YYYY-MM,
                      "day" YYYY-MM-DD, "yearless" --MM-DD (a real month/day, Feb 29 allowed).      X-GOOSE-<KEY>:2019-03
                      `merge: "earliest"|"latest"` picks the earliest/latest date when cards merge.
    enum              str, a key of the field's `vocab` ("" unset)          X-GOOSE-TREND:up
                      Write: the key must be in the vocab OR a lower-case token (a-z, 0-9, "-"; starts with a letter, at
                      most 32), so foreign data never blocks a save. Read: the stored text, lower-cased.
    icon-enum         as enum; with repeatable:true a list [str], one property per value     X-GOOSE-DIET:vegan
    chips             [str]                                                 X-GOOSE-INTEREST:climbing
    country           [{value: "RO", role?}]  ISO 3166-1 alpha-2, upper case. `country` has role home|origin
                      (X-GOOSE-COUNTRY;TYPE=home:RO), `travel` has role visited|wish (TYPE=), `nationality` no params.
    level-list        [{value: "ro", level: ""|"native"|"fluent"|"basic"}]  (was "language")
                      X-GOOSE-LANG;X-LEVEL=fluent:en            `catalog: "languages"` names the picker data.
    handle-list       [{value: "ana.p", network: "instagram"}]  (was "handle"); the network token is lenient on read,
                      aliases (twitter, ig...) are mapped.   X-SOCIALPROFILE;TYPE=instagram:ana.p
                      and X-GOOSE-MESSENGER;TYPE=whatsapp:+40722000111
    relation          [{value: "<uid>" | "free text", kind: "sibling", name: "stored name of the contact"}]
                      X-GOOSE-RELATED;TYPE=sibling;X-NAME=Ion Popescu:<uid>      (introduced_by: X-GOOSE-INTRODUCED, name only)
    people-list       [{value: "Maria", <params>}]  kids {year: "2018"}, pets {species: "dog"}
                      X-GOOSE-KID;X-YEAR=2018:Maria      X-GOOSE-PET;X-SPECIES=dog:Bruno
                      A param with kind "year" is a 4-digit year 1900..(this year + 1).
    entry-list        [{value: "main text (<= 300)", <one key per param>}]; the property value is the text and every param
                      is a property param named in the registry (TYPE, X-DATE, X-FROM ...). A param with `options` is
                      validated against that vocab (with its `default`); `kind: "date"` is a date checked against that
                      param's `precision` list; `free: true` is free single-line text (<= 256); `optional` allows empty
                      (and the param is left off the line). A bare legacy value reads with the defaults filled.
                      gifts        X-GOOSE-GIFT;TYPE=bought;X-DATE=2026-03-04;X-PRICE=30 EUR:Climbing shoes
                      ledger       X-GOOSE-LEDGER;X-DIR=they_owe;TYPE=open;X-AMOUNT=50 EUR:Loaned the drill
                      log          X-GOOSE-LOG;TYPE=met;X-DATE=2026-05-01:Coffee at Origo
                      work_history X-GOOSE-WORK;X-ROLE=Designer;X-FROM=2019;X-TO=2022-06:Acme
                      important_dates / life_events similarly (X-DATE may be --MM-DD for important dates).
                      Entry IDENTITY (union, dedupe, merge): when any param declares `identity`, it is the value plus
                      exactly the params with identity:true (so a gift's status or a ledger entry's status can change
                      without it becoming another entry); otherwise the value plus the params that are neither free nor
                      optional. A line is kept as it is when its full signature (value + every param) is unchanged;
                      an entry with the same identity but another param is updated in place (extra params stay).
    rank              [str]  ONE property: X-GOOSE-CHANNELS:whatsapp,signal,email,!call
                      Ordered keys of the field's `vocab` (or tokens); a leading "!" means "never this channel". A key
                      appears once, plain or with "!" (a duplicate is dropped, the first wins). [] = unknown.
    heatgrid          [int] * 168, or [] (unknown)   ONE property: X-GOOSE-BESTTIME:u54b3g8...
                      index = day * 24 + hour, day 0 = Monday, hour 0..23 in THEIR local time; level 0 unset,
                      1 best, 2 good, 3 ok, 4 avoid. Stored run-length encoded, letters u b g o x for levels 0..4, each
                      followed by its run length; the runs cover exactly 168 cells. An all-zero grid is "unknown" (no
                      property, model []); a stored value that does not decode to 168 cells reads as [].
    hours             [[str]] * 7, or [] (unknown)   ONE property: X-GOOSE-HOURS:0900-1800/0900-1800/.../-
                      Opening hours (CONTACTS-HUB.md 12.1): seven groups separated by "/", Monday first, each "-" (closed) or
                      ranges HHMM-HHMM joined by "+" in local time ("0900-1300+1400-1800"; a close earlier than the open runs past midnight,
                      "2400" is the end of the day). The model is a list of seven lists of "HH:MM-HH:MM" strings. A week with
                      no range at all is "unknown" (no property, model []); a stored value that does not decode is [].
    custom            [{name: "Allergy card no.", type: "text", value: "..."}]   X-GOOSE-FIELD;NAME=<name>;TYPE=<type>:<value>
                      type text|date|url|number|enum. name 1..48 chars, single line, no double quote, unique per card
                      (case-insensitive; the later duplicate is dropped). value <= 512 and single line (enum <= 128);
                      number must be a finite number (kept as typed), date YYYY, YYYY-MM or YYYY-MM-DD. An EMPTY value
                      is allowed (a template instance not filled yet) and does not count as filled. Identity: the name.
                      Merge: union by name, the survivor's value wins (an empty one is filled from the next card).
                      The templates ([{name, type, options?, placeholder?}]) are in config.json and in
                      public_schema()["custom_templates"] (ops custom-templates, custom-template-save/-delete).

Fields with `core: true` (names, nicknames, phones, e-mails, addresses, tier, org, job title, birthday, website, note,
facts, photos) keep their own hand-written storage and editors in backend.py / the QML; the registry lists them so the
profile view shows them in their section and the Known meter counts them. Core model: `nicknames` [str], `photos` [path
of the cached file of every embedded PHOTO] (the first is also `photo`).

Repeatable fields are lists (one property per entry). `rank` and `heatgrid` have a list model but are ONE property:
use `is_single_list(field)`; `has_list_model(field)` is true for both kinds; `empty_value(field)` is [] for them.

Storage convention for future fields: `X-GOOSE-<KEY>`, params for typed or repeatable values, and the standard vCard
properties where vCard has them.
"""

from __future__ import annotations

import datetime
import json
import math
from pathlib import Path
import re

HERE = Path(__file__).resolve().parent
SCHEMA_FILE = HERE / "profile_schema.json"

with SCHEMA_FILE.open("r", encoding="utf-8") as _stream:
    SCHEMA = json.load(_stream)

FIELDS = SCHEMA["fields"]
BY_KEY = {field["key"]: field for field in FIELDS}
SECTIONS = SCHEMA["sections"]
VOCAB = SCHEMA["vocab"]
# The fields stored in the card by this module; core fields have their own code.
STORED = [field for field in FIELDS if not field.get("core")]
STORED_KEYS = [field["key"] for field in STORED]
STORED_PROPS = {field["storage"]["prop"].lower(): field for field in STORED}
CODE_PATTERN = re.compile(r"[A-Za-z]{2,3}\Z")
DATE_PATTERN = re.compile(r"(\d{4})(?:-(\d{2})(?:-(\d{2}))?)?\Z")
YEARLESS_PATTERN = re.compile(r"--(\d{2})-(\d{2})\Z")
YEAR_PATTERN = re.compile(r"\d{4}\Z")
NUMBER_PATTERN = re.compile(r"[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?\Z")
UID_LIKE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}\Z")
HEX_UID = re.compile(r"[0-9a-f]{32}\Z")
KEY_TOKEN = re.compile(r"[a-z][a-z0-9-]{0,31}\Z")        # a lenient vocabulary key
RANK_TOKEN = re.compile(r"!?[a-z][a-z0-9-]{0,31}\Z")
ALIASES = {"twitter": "x", "x-twitter": "x", "li": "linkedin", "ig": "instagram", "fb": "facebook", "yt": "youtube"}
HEAT_CELLS = 168
HEAT_LETTERS = "ubgox"          # levels 0..4
HEAT_RUNS = re.compile(r"(?:[ubgox]\d{1,3})+\Z")
CUSTOM_NAME_MAX = 48
CUSTOM_VALUE_MAX = 512
CUSTOM_ENUM_MAX = 128
CUSTOM_PARAMS = ({"key": "name", "param": "NAME"}, {"key": "type", "param": "TYPE"})
HOURS_DAYS = 7
HOURS_MAX_RANGES = 4
HOURS_RANGE = re.compile(r"(\d{2}):(\d{2})-(\d{2}):(\d{2})\Z")
HOURS_STORED = re.compile(r"(?:-|\d{4}-\d{4}(?:\+\d{4}-\d{4}){0,3})(?:/(?:-|\d{4}-\d{4}(?:\+\d{4}-\d{4}){0,3})){6}\Z")
SINGLE_LIST_TYPES = ("rank", "heatgrid", "hours")


class SchemaError(ValueError):
    """A value does not fit its field; the backend turns it into an invalid_request."""


def applies_to(field: dict, kind: str) -> bool:
    """False for a field made for the other kind of contact (`kinds: ["business"]` fields are not a person's)."""
    kinds = field.get("kinds")
    return not kinds or kind in kinds


def known_total() -> int:
    """M of the Known meter, "Known: N of M": the number of registry fields flagged `known`. The one place it is defined."""
    return sum(1 for field in FIELDS if field.get("known"))


def vocab_keys(name) -> list:
    """The keys of a vocab list (items are {key, ...} dicts or plain strings)."""
    items = VOCAB.get(name, []) if isinstance(name, str) else name or []
    return [item["key"] if isinstance(item, dict) else item for item in items]


def options_of(param: dict) -> list:
    return vocab_keys(param.get("options"))


def params_of(field: dict) -> list:
    if field["type"] == "custom":
        return list(CUSTOM_PARAMS)
    return field.get("params", [])


def is_list(field: dict) -> bool:
    """One property per entry (the field is `repeatable`)."""
    return bool(field.get("repeatable"))


def is_single_list(field: dict) -> bool:
    """A list model that is stored as ONE property (rank, heatgrid)."""
    return field["type"] in SINGLE_LIST_TYPES


def has_list_model(field: dict) -> bool:
    return is_list(field) or is_single_list(field)


def kind_of(field: dict) -> str:
    """"list" (one property per entry), "single-list" (a list model in one property) or "single" (a str)."""
    return "list" if is_list(field) else "single-list" if is_single_list(field) else "single"


def empty_value(field: dict):
    return [] if has_list_model(field) else ""


# --- reading a card --------------------------------------------------------------------------

def _text(prop) -> str:
    return str(prop.value).strip()


def _param(prop, name: str) -> str:
    values = prop.params.get(name) or prop.params.get(name.lower()) or []
    return ",".join(str(item) for item in values)


def _choose(field_param: dict, raw: str) -> str:
    """The param value to keep: lower case, aliases mapped, the first listed one that is a known option."""
    options = options_of(field_param)
    candidates = [ALIASES.get(item.strip().lower(), item.strip().lower()) for item in raw.split(",") if item.strip()]
    for candidate in candidates:
        if candidate in options:
            return candidate
    if candidates and field_param.get("lenient", True) and not field_param.get("free") and KEY_TOKEN.fullmatch(candidates[0]):
        return candidates[0]
    return field_param.get("default", "")


def _raw_param(param: dict) -> bool:
    """Params kept as the text on the line (free text, dates, years) rather than matched against a vocab."""
    return bool(param.get("free")) or param.get("kind") in ("date", "year")


def _custom_entry(prop) -> dict:
    kind = _param(prop, "TYPE").strip().lower()
    return {"name": _param(prop, "NAME").strip(), "type": kind if kind in vocab_keys("custom_types") else "text",
            "value": str(prop.value).strip()}


def prop_entry(field: dict, prop):
    """One model entry from one property (a str for chips, a dict for typed fields)."""
    kind = field["type"]
    if kind == "custom":
        return _custom_entry(prop)
    value = _text(prop)
    if kind == "chips":
        return value
    if kind == "icon-enum":
        return value.lower()
    entry = {"value": value}
    for param in params_of(field):
        raw = _param(prop, param["param"])
        entry[param["key"]] = raw.strip() if _raw_param(param) else _choose(param, raw)
    if kind == "country":
        entry["value"] = value.upper()
    elif kind == "level-list":
        entry["value"] = value.lower()
    return entry


def _entry_present(field: dict, entry) -> bool:
    if isinstance(entry, str):
        return bool(entry)
    return bool(entry["name"] if field["type"] == "custom" else entry["value"])


def decode_rank(text: str) -> list:
    """The tokens of a stored ranking, in order: lower case, invalid ones and repeated keys dropped."""
    found, seen = [], set()
    for token in str(text or "").split(","):
        token = token.strip().lower()
        key = token.lstrip("!")
        if RANK_TOKEN.fullmatch(token) and key not in seen:
            seen.add(key)
            found.append(token)
    return found


def decode_heatgrid(text: str) -> list:
    """168 levels from the run-length text, or [] when it is malformed, not 168 cells long, or all unset."""
    text = str(text or "").strip().lower()
    if not HEAT_RUNS.fullmatch(text):
        return []
    cells: list = []
    for letter, count in re.findall(r"([ubgox])(\d+)", text):
        if int(count) < 1:
            return []
        cells.extend([HEAT_LETTERS.index(letter)] * int(count))
        if len(cells) > HEAT_CELLS:
            return []
    if len(cells) != HEAT_CELLS or not any(cells):
        return []
    return cells


def encode_heatgrid(cells: list) -> str:
    """The run-length text of a grid, "" for an all-unset (or empty) one."""
    if not cells or not any(cells):
        return ""
    runs, start = [], 0
    for position in range(1, len(cells) + 1):
        if position == len(cells) or cells[position] != cells[start]:
            runs.append(f"{HEAT_LETTERS[cells[start]]}{position - start}")
            start = position
    return "".join(runs)


def valid_hours_range(text) -> bool:
    """"HH:MM-HH:MM": real times (24:00 only as the end), not an empty range."""
    found = HOURS_RANGE.fullmatch(text) if isinstance(text, str) else None
    if not found:
        return False
    start_h, start_m, end_h, end_m = (int(part) for part in found.groups())
    if start_h > 23 or start_m > 59 or end_m > 59 or end_h > 24 or (end_h == 24 and end_m):
        return False
    return (start_h, start_m) != (end_h, end_m)


def decode_hours(text: str) -> list:
    """Seven lists of "HH:MM-HH:MM" from the stored text, or [] when it is malformed or has no open range at all."""
    text = str(text or "").strip()
    if not HOURS_STORED.fullmatch(text):
        return []
    week = []
    for group in text.split("/"):
        ranges = [] if group == "-" else [f"{item[0:2]}:{item[2:4]}-{item[5:7]}:{item[7:9]}" for item in group.split("+")]
        if not all(valid_hours_range(item) for item in ranges):
            return []
        week.append(ranges)
    return week if any(week) else []


def encode_hours(week: list) -> str:
    """The stored text of a week, "" for an unknown (empty or all closed) one."""
    if not week or not any(week):
        return ""
    return "/".join("+".join(item.replace(":", "") for item in day) if day else "-" for day in week)


def _single_text(field: dict, props: list) -> str:
    for prop in props:
        if _text(prop):
            return _text(prop)
    return ""


def read_value(card, field: dict):
    props = card.contents.get(field["storage"]["prop"].lower(), [])
    kind = kind_of(field)
    if kind == "list":
        found, seen = [], set()
        for prop in props:
            entry = prop_entry(field, prop)
            if not _entry_present(field, entry):
                continue
            if field["type"] == "custom":     # names are unique per card: the first of a repeated name wins
                marker = entry_key(field, entry)
                if marker in seen:
                    continue
                seen.add(marker)
            found.append(entry)
        return found
    text = _single_text(field, props)
    if kind == "single-list":
        return {"rank": decode_rank, "heatgrid": decode_heatgrid, "hours": decode_hours}[field["type"]](text)
    return text.lower() if field["type"] == "enum" else text


def read_all(card) -> dict:
    return {field["key"]: read_value(card, field) for field in STORED}


# --- writing a card (surgical) -----------------------------------------------------------------

def _norm(value) -> str:
    return re.sub(r"\s+", " ", str(value or "")).strip().casefold()


def uses_identity(field: dict) -> bool:
    return any("identity" in param for param in params_of(field))


def entry_key(field: dict, entry) -> tuple:
    """What makes two entries of a repeatable field the same: the value and the params that are part of the identity.

    A field whose params declare `identity` uses exactly the params flagged identity:true; a custom field is its name;
    any other field uses the params that are neither free nor optional."""
    if isinstance(entry, str):
        return (_norm(entry),)
    if field["type"] == "custom":
        return (_norm(entry.get("name")),)
    key = [_norm(entry.get("value"))]
    if uses_identity(field):
        for param in params_of(field):
            if param.get("identity") is True:
                key.append(_norm(entry.get(param["key"])))
        return tuple(key)
    for param in params_of(field):
        if not (param.get("free") or param.get("optional")):
            key.append(_norm(entry.get(param["key"])))
    return tuple(key)


def _signature(field: dict, entry) -> tuple:
    """Full identity of an entry including its optional params: a kept line must match on every param."""
    if isinstance(entry, str):
        return (_norm(entry),)
    if field["type"] == "custom":
        return (_norm(entry.get("name")), _norm(entry.get("type")), str(entry.get("value") or "").strip())
    return (_norm(entry.get("value")), *(_norm(entry.get(param["key"])) for param in params_of(field)))


def _write_params(field: dict, prop, entry: dict) -> None:
    for param in params_of(field):
        value = str(entry.get(param["key"]) or "").strip()
        if value:
            prop.params[param["param"]] = [value]
        else:
            prop.params.pop(param["param"], None)


def _fill_prop(field: dict, prop, entry) -> None:
    if isinstance(entry, str):
        prop.value = entry
    else:
        prop.value = entry["value"]
        _write_params(field, prop, entry)


def _write_single_prop(card, name: str, text: str, same=None) -> None:
    existing = card.contents.get(name, [])
    if len(existing) == 1 and (_text(existing[0]) == text if same is None else same(_text(existing[0]))):
        return
    if name in card.contents:
        del card.contents[name]
    if text:
        card.add(name).value = text


def write_value(card, field: dict, value) -> None:
    """Set one stored field. Lines whose entry did not change are left exactly as they were (extra params included)."""
    name = field["storage"]["prop"].lower()
    kind = kind_of(field)
    if kind == "single":
        _write_single_prop(card, name, value)
        return
    if kind == "single-list":
        if field["type"] == "rank":
            _write_single_prop(card, name, ",".join(value), same=lambda stored: decode_rank(stored) == list(value) and bool(value))
        elif field["type"] == "hours":
            text = encode_hours(value)
            _write_single_prop(card, name, text, same=lambda stored: decode_hours(stored) == list(value) and bool(text))
        else:
            text = encode_heatgrid(value)
            _write_single_prop(card, name, text, same=lambda stored: decode_heatgrid(stored) == list(value) and bool(text))
        return
    existing = list(card.contents.get(name, []))
    pool: dict = {}
    for prop in existing:
        pool.setdefault(_signature(field, prop_entry(field, prop)), []).append(prop)
    chosen = [None] * len(value)
    for position, entry in enumerate(value):          # 1. a line whose whole entry is unchanged stays as it is
        match = pool.get(_signature(field, entry))
        if match:
            chosen[position] = match.pop(0)
    order = {id(prop): position for position, prop in enumerate(existing)}
    leftover = sorted((prop for props in pool.values() for prop in props), key=lambda prop: order[id(prop)])
    for position, entry in enumerate(value):          # 2. same entry, another param (a gift got bought): update the line
        if chosen[position] is not None or isinstance(entry, str):
            continue
        key = entry_key(field, entry)
        for index, prop in enumerate(leftover):
            if entry_key(field, prop_entry(field, prop)) == key:
                _fill_prop(field, prop, entry)
                chosen[position] = prop
                del leftover[index]
                break
    if name in card.contents:
        del card.contents[name]
    for position, entry in enumerate(value):
        prop = chosen[position]
        if prop is not None:
            card.contents.setdefault(name, []).append(prop)
        else:
            _fill_prop(field, card.add(name), entry)


# --- validating input ------------------------------------------------------------------------

def _clean_line(value, label: str, maximum: int, required: bool = False) -> str:
    if value is None:
        value = ""
    if not isinstance(value, str) or "\0" in value or "\n" in value or "\r" in value:
        raise SchemaError(f"{label} must be a single line of text")
    value = re.sub(r"\s+", " ", value).strip()
    if len(value) > maximum:
        raise SchemaError(f"{label} must have at most {maximum} characters")
    if required and not value:
        raise SchemaError(f"{label} must not be empty")
    return value


clean_line = _clean_line      # the same single-line cleaner for the backend's own validators


def _clean_multiline(value, label: str, maximum: int) -> str:
    if value is None:
        value = ""
    if not isinstance(value, str) or "\0" in value:
        raise SchemaError(f"{label} must be text")
    value = value.replace("\r\n", "\n").replace("\r", "\n").strip()
    if len(value) > maximum:
        raise SchemaError(f"{label} must have at most {maximum} characters")
    return value


def valid_date(value: str, precisions: list) -> bool:
    yearless = YEARLESS_PATTERN.fullmatch(value)
    if yearless:
        try:
            datetime.date(2000, int(yearless.group(1)), int(yearless.group(2)))
        except ValueError:
            return False
        return "yearless" in precisions
    found = DATE_PATTERN.fullmatch(value)
    if not found:
        return False
    year, month, day = found.groups()
    level = "day" if day else "month" if month else "year"
    if level not in precisions:
        return False
    try:
        datetime.date(int(year), int(month or 1), int(day or 1))
    except ValueError:
        return False
    return int(year) >= 1


def date_hint(precisions: list) -> str:
    shapes = {"year": "YYYY", "month": "YYYY-MM", "day": "YYYY-MM-DD", "yearless": "--MM-DD"}
    return ", ".join(shapes[item] for item in precisions if item in shapes) or "a date"


def _clean_token(value, label: str, vocab) -> str:
    """A vocabulary key: lower case, in the vocab or token-shaped (so foreign data never blocks a save)."""
    if not isinstance(value, str):
        raise SchemaError(f"{label} must be text")
    token = re.sub(r"\s+", " ", value).strip().lower()
    if token in vocab_keys(vocab):
        return token
    if not KEY_TOKEN.fullmatch(token):
        raise SchemaError(f"{label} must be one of its options")
    return token


def _clean_rank(field: dict, value) -> list:
    label = field["label"]
    if value is None:
        value = []
    maximum = field.get("max_items", 16)
    if not isinstance(value, list) or len(value) > maximum:
        raise SchemaError(f"{label} must be a list of at most {maximum} channels")
    found, seen = [], set()
    for raw in value:
        if not isinstance(raw, str):
            raise SchemaError(f"{label} entries must be text")
        token = raw.strip().lower()
        bang = token.startswith("!")
        key = _clean_token(token.lstrip("!").strip(), label, field.get("vocab"))
        if key not in seen:
            seen.add(key)
            found.append(("!" if bang else "") + key)
    return found


def _clean_heatgrid(field: dict, value) -> list:
    if value is None or value == []:
        return []
    if not isinstance(value, list) or len(value) != HEAT_CELLS \
            or any(type(cell) is not int or not 0 <= cell <= 4 for cell in value):
        raise SchemaError(f"{field['label']} must be {HEAT_CELLS} numbers from 0 to 4 (day * 24 + hour, Monday first)")
    return list(value) if any(value) else []


def _clean_hours(field: dict, value) -> list:
    if value is None or value == []:
        return []
    label = field["label"]
    if not isinstance(value, list) or len(value) != HOURS_DAYS:
        raise SchemaError(f"{label} must be {HOURS_DAYS} lists of ranges, Monday first")
    week = []
    for day in value:
        if not isinstance(day, list) or len(day) > HOURS_MAX_RANGES or not all(valid_hours_range(item) for item in day):
            raise SchemaError(f"{label} ranges must look like 09:00-18:00 (at most {HOURS_MAX_RANGES} a day)")
        week.append(list(day))
    return week if any(week) else []


def clean_value(field: dict, value):
    """The value normalised for storage, or SchemaError. A list-model field takes a list; None clears it."""
    label, kind = field["label"], field["type"]
    if kind == "rank":
        return _clean_rank(field, value)
    if kind == "hours":
        return _clean_hours(field, value)
    if kind == "heatgrid":
        return _clean_heatgrid(field, value)
    if is_list(field):
        if value is None:
            value = []
        if not isinstance(value, list) or len(value) > field.get("max_items", 32):
            raise SchemaError(f"{label} must be a list of at most {field.get('max_items', 32)} entries")
        found, seen = [], set()
        for raw in value:
            entry = clean_entry(field, raw)
            marker = entry_key(field, entry)
            if marker not in seen:
                seen.add(marker)
                found.append(entry)
        return found
    if kind == "multiline":
        return _clean_multiline(value, label, field.get("max", 4096))
    text = _clean_line(value, label, field.get("max", 256))
    if kind == "date":
        precisions = field.get("precision", ["year", "month", "day"])
        if text and not valid_date(text, precisions):
            raise SchemaError(f"{label} must be a date: {date_hint(precisions)}")
    elif kind in ("enum", "icon-enum") and text:
        text = _clean_token(text, label, field.get("vocab") or field.get("options"))
    return text


def _clean_param(field: dict, param: dict, given):
    label = f"{field['label']} {param.get('label') or param['key']}"
    optional = bool(param.get("optional")) or "default" in param
    if param.get("free"):
        text = _clean_line(given, label, 256)
        if '"' in text:
            raise SchemaError(f"{label} must not contain a double quote")
        return text
    if param.get("kind") == "date":
        text = _clean_line(given, label, 32)
        precisions = param.get("precision", ["year", "month", "day"])
        if text and not valid_date(text, precisions):
            raise SchemaError(f"{label} must be a date: {date_hint(precisions)}")
        if not text and not optional:
            raise SchemaError(f"{label} must not be empty")
        return text
    if param.get("kind") == "year":
        text = _clean_line(given, label, 32)
        if text and not (YEAR_PATTERN.fullmatch(text) and 1900 <= int(text) <= datetime.date.today().year + 1):
            raise SchemaError(f"{label} must be a four-digit year from 1900 to {datetime.date.today().year + 1}")
        return text
    text = _clean_line(given, label, 32).lower() if given is not None else ""
    text = ALIASES.get(text, text) or param.get("default", "")
    options = options_of(param)
    if text and options and text not in options:
        raise SchemaError(f"{label} must be one of: {', '.join(options)}")
    return text


def _clean_custom_value(kind: str, value, label: str) -> str:
    text = _clean_line(value, f"{label} value", CUSTOM_ENUM_MAX if kind == "enum" else CUSTOM_VALUE_MAX)
    if not text:
        return ""
    if kind == "number":
        if not NUMBER_PATTERN.fullmatch(text) or not math.isfinite(float(text)):
            raise SchemaError(f"{label} value must be a number")
    elif kind == "date" and not valid_date(text, ["year", "month", "day"]):
        raise SchemaError(f"{label} value must be a date: YYYY, YYYY-MM or YYYY-MM-DD")
    return text


def _clean_custom_entry(field: dict, raw) -> dict:
    label = field["label"]
    if not isinstance(raw, dict) or set(raw) - {"name", "type", "value"}:
        raise SchemaError(f"Each {label} entry needs a name, a type and a value")
    name = _clean_line(raw.get("name"), f"{label} name", CUSTOM_NAME_MAX, required=True)
    if '"' in name:
        raise SchemaError(f"{label} name must not contain a double quote")
    kind = raw.get("type") if raw.get("type") not in (None, "") else "text"
    if not isinstance(kind, str) or kind.strip().lower() not in vocab_keys("custom_types"):
        raise SchemaError(f"{label} type must be one of: {', '.join(vocab_keys('custom_types'))}")
    kind = kind.strip().lower()
    return {"name": name, "type": kind, "value": _clean_custom_value(kind, raw.get("value"), label)}


def clean_entry(field: dict, raw):
    label, kind = field["label"], field["type"]
    if kind == "chips":
        return _clean_line(raw, label, field.get("max", 80), required=True)
    if kind == "icon-enum":
        return _clean_token(raw, label, field.get("vocab"))
    if kind == "custom":
        return _clean_custom_entry(field, raw)
    if not isinstance(raw, dict) or set(raw) - {"value", *(param["key"] for param in params_of(field))}:
        raise SchemaError(f"Each {label} entry needs a value and optional {', '.join(param['key'] for param in params_of(field)) or 'nothing else'}")
    maximum = 16 if kind in ("country", "level-list") else 300
    entry = {"value": _clean_line(raw.get("value"), label, maximum, required=True)}
    if kind == "country":
        entry["value"] = entry["value"].upper()
        if not re.fullmatch(r"[A-Z]{2}", entry["value"]):
            raise SchemaError("Country must be a two-letter ISO 3166 code")
    elif kind == "level-list":
        entry["value"] = entry["value"].lower()
        if not CODE_PATTERN.fullmatch(entry["value"]):
            raise SchemaError("Language must be an ISO 639-1 code")
    for param in params_of(field):
        entry[param["key"]] = _clean_param(field, param, raw.get(param["key"]))
    return entry


def validated(fields: dict) -> dict:
    """The registry fields found in `fields`, cleaned. Unknown keys are the caller's business."""
    result = {}
    for key in STORED_KEYS:
        if key in fields:
            try:
                result[key] = clean_value(BY_KEY[key], fields[key])
            except SchemaError as exc:
                from backend import ContactError
                raise ContactError("invalid_request", str(exc)) from None
    return result


def apply(card, fields: dict) -> None:
    """Write the registry fields present in `fields` (already validated) to the card."""
    for key in STORED_KEYS:
        if key in fields:
            write_value(card, BY_KEY[key], fields[key])


# --- the Known meter ------------------------------------------------------------------------

def facts_lines(note: str) -> list:
    """The "- " lines of the note's trailing Facts: block (what facts-apply wrote), without the dash."""
    lines = str(note or "").split("\n")
    marks = [position for position, line in enumerate(lines) if line.strip() == "Facts:"]
    if not marks or not all(not line.strip() or line.startswith("- ") for line in lines[marks[-1] + 1:]):
        return []
    return [line[2:].strip() for line in lines[marks[-1] + 1:] if line.startswith("- ") and line[2:].strip()]


def note_body(note: str) -> str:
    """The note without its trailing Facts: block."""
    lines = str(note or "").split("\n")
    marks = [position for position, line in enumerate(lines) if line.strip() == "Facts:"]
    if marks and all(not line.strip() or line.startswith("- ") for line in lines[marks[-1] + 1:]):
        lines = lines[:marks[-1]]
    return "\n".join(lines).strip()


def _entry_filled(entry) -> bool:
    if isinstance(entry, dict):
        return bool(str(entry.get("value") or "").strip())
    return bool(str(entry or "").strip())


def is_filled(field: dict, model: dict) -> bool:
    if field.get("core"):
        value = model.get(field["model"])
        how = field.get("filled", "text")
        if how == "facts":
            return bool(facts_lines(model.get("note", "")))
        if how == "note":
            return bool(note_body(model.get("note", "")))
        if how == "list":
            if field["key"] == "addresses":
                return any(any(str(entry.get(part) or "").strip() for part in ("street", "city", "region", "code", "country"))
                           for entry in value or [])
            return any(_entry_filled(entry) for entry in value or [])
        return bool(str(value or "").strip())
    value = model.get(field["key"])
    if field["type"] == "heatgrid":
        return any(cell for cell in value or [])
    if field["type"] == "hours":
        return any(day for day in value or [])
    if field["type"] == "custom":
        return any(str(entry.get("value") or "").strip() for entry in value or [])
    if has_list_model(field):
        return bool(value)
    return bool(str(value or "").strip())


def known(model: dict) -> dict:
    """Known: N of M. {n, m, keys: the filled counted fields, missing: the empty counted ones, sections: {key: {n, m}}}.

    Counted: every registry field flagged `known`; one is filled when it holds a non-empty value (a list with an entry,
    a text with a character, an enum with a key, a heat grid with a painted cell, the Facts block with a line, the
    address list with any part). `sections` splits the same count by section (every section is listed). A business has
    no profile to know, so its meter is {n: 0, m: 0}."""
    if model.get("kind") == "business":
        return {"n": 0, "m": 0, "keys": [], "missing": [],
                "sections": {section["key"]: {"n": 0, "m": 0} for section in SECTIONS}}
    counted = [field for field in FIELDS if field.get("known")]
    filled = [field["key"] for field in counted if is_filled(field, model)]
    sections = {section["key"]: {"n": 0, "m": 0} for section in SECTIONS}
    for field in counted:
        entry = sections.setdefault(field["section"], {"n": 0, "m": 0})
        entry["m"] += 1
        entry["n"] += 1 if field["key"] in filled else 0
    return {"n": len(filled), "m": len(counted), "keys": filled,
            "missing": [field["key"] for field in counted if field["key"] not in filled], "sections": sections}


# --- merging (CONTACTS-HUB.md 10: union the repeatable fields, fill the single ones) -------------------

def date_sort_key(value: str) -> tuple:
    found = DATE_PATTERN.fullmatch(value or "")
    if not found:
        return (9999, 99, 99, 0)
    year, month, day = found.groups()
    return (int(year), int(month or 0), int(day or 0), -len([part for part in (month, day) if part]))


def _latest_key(value: str) -> tuple:
    found = DATE_PATTERN.fullmatch(value or "")
    if not found:
        return (-1, 0, 0, 0)
    year, month, day = found.groups()
    return (int(year), int(month or 0), int(day or 0), len([part for part in (month, day) if part]))


def merge_values(field: dict, values: list, drop=None):
    """One merged value from the members' values (survivor first).

    Repeatable: the union, in order, each entry once (by entry_key); a country's role, a gift's status, a relation's
    kind... come from the first member that has the entry; a custom field whose value is empty on the survivor takes the
    next member's value. A list stored as one property (rank, heatgrid) and a single value: the survivor's, filled from
    the next member only when empty; a field marked merge=earliest (known since) takes the earliest date and merge=latest
    (last seen) the latest, on a tie the more precise one. `drop(entry)` removes entries that no longer make sense (a
    relation to a card that was just absorbed)."""
    if is_list(field):
        merged, seen = [], {}
        for value in values:
            for entry in value or []:
                marker = entry_key(field, entry)
                if drop is not None and drop(entry):
                    continue
                if marker in seen:
                    if field["type"] == "custom":
                        position = seen[marker]
                        if not merged[position]["value"] and entry["value"]:
                            merged[position] = dict(merged[position], value=entry["value"], type=entry["type"])
                    continue
                seen[marker] = len(merged)
                merged.append(entry)
        return merged
    if is_single_list(field):
        return next((list(value) for value in values if value), [])
    present = [value for value in values if str(value or "").strip()]
    if not present:
        return ""
    if field.get("merge") == "earliest":
        return min(present, key=date_sort_key)
    if field.get("merge") == "latest":
        return max(present, key=_latest_key)
    return present[0]


# --- what the QML reads -----------------------------------------------------------------------

def public_schema() -> dict:
    """The registry for the views (op `profile-schema`), plus the picker data they need."""
    import backend
    import iso
    import titles
    return {"version": SCHEMA["version"], "sections": SECTIONS, "vocab": VOCAB, "fields": FIELDS,
            "known_total": known_total(),
            "custom_templates": backend.custom_templates(),
            "reference": {"countries": iso.country_list(), "languages": iso.language_list(),
                          "title_suggestions": list(titles.SUGGESTED_TITLES),
                          "suffix_suggestions": list(titles.SUGGESTED_SUFFIXES)}}
