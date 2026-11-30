#!/usr/bin/env python3
"""GoOSe Contacts storage backend — a vdir of vCard 3.0 files.

One .vcf file per contact under the vdir, filename = contact UID. All writes
follow these guardrails: surgical edits
via vobject (unknown and X-* properties are never dropped), temp-file +
os.replace atomic writes with fsync, and conflict copies named
<uid>.vcf.conflict-YYYYmmddHHMMSS when the file changed since it was read.

Interfaces:
- dispatch(request): dict in, dict out — used by the desktop-contacts CLI.
- --serve: newline-delimited JSON on stdin/stdout for the QML shell (phase 2).

Storage: ~/.local/share/goose-contacts/contacts/<uid>.vcf
Archive (CONTACTS-HUB.md 9.1): ~/.local/share/goose-contacts/archive/<uid>.vcf, the same format, a second
vdir collection. Tier, kind and archive marks are card-level X-GOOSE-TIER, X-GOOSE-KIND and
X-GOOSE-ARCHIVED lines (see triage.py for classification and the triage ops).
Birthdays: ~/.local/share/goose-contacts/birthdays.ics is regenerated on every
save (spec §7); Ember imports it as a read-only calendar in phase 4.
"""

from __future__ import annotations

import argparse
import base64
import glob
import binascii
from datetime import date, datetime, timezone
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import traceback
import uuid

import vobject
import vobject.vcard

import profile_schema
import titles

MAX_CARD_BYTES = 1024 * 1024
MAX_IMPORT_BYTES = 8 * 1024 * 1024
MAX_REQUEST = 512 * 1024
MAX_RESPONSE = 2 * 1024 * 1024
MAX_PHOTO_BYTES = 2 * 1024 * 1024
MAX_UI_STATE_BYTES = 8 * 1024
MAX_PHOTOS = 16
CUSTOM_TEMPLATE_MAX = 64
CUSTOM_TEMPLATE_OPTIONS_MAX = 24
CUSTOM_TEMPLATE_KEYS = {"name", "type", "options", "placeholder"}
IMAGE_SIGNATURES = (("jpeg", b"\xff\xd8\xff"), ("png", b"\x89PNG\r\n\x1a\n"), ("gif", b"GIF87a"), ("gif", b"GIF89a"))
PHOTO_EXTENSIONS = {"jpeg": "jpg", "jpg": "jpg", "png": "png", "gif": "gif",
                    "bmp": "bmp", "webp": "webp"}
UID_PATTERN = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}")
FULL_DATE = re.compile(r"\d{4}-\d{2}-\d{2}\Z")
YEARLESS_DATE = re.compile(r"--\d{2}-\d{2}\Z")
TYPE_TOKEN = re.compile(r"[A-Za-z0-9-]{1,32}\Z")
CONFLICT_STAMP = re.compile(r"\.conflict-\d{14}(-\d+)?\Z")

MERGE_SOURCES = ("google", "phone", "sim", "other", "gaggle", "mail", "phonelog")

EDITABLE_FIELDS = {
    "fn", "n", "nicknames", "emails", "phones",
    "birthday", "org", "title", "url", "note", "addresses",
    "tier", "kind",  # CONTACTS-HUB.md 9.1: the tier slug ("" clears it) and person|business
    *profile_schema.STORED_KEYS,  # CONTACTS-HUB.md 10: pronouns, country, languages, met, since, relations, education, interests, socials
}

# CONTACTS-HUB.md 9.1: acquaintance tiers (closest first), person/business kinds, the archive.
DEFAULT_TIERS = (
    {"slug": "family", "name": "Family",
     "description": "Relatives, and people who are family to you"},
    {"slug": "inner", "name": "Inner circle",
     "description": "The people who know you best, and you them"},
    {"slug": "close", "name": "Close friends",
     "description": "Real friends you trust and confide in, even if you rarely talk now"},
    {"slug": "friends", "name": "Friends",
     "description": "You know each other well and enjoy each other's company"},
    {"slug": "good", "name": "Good acquaintances",
     "description": "You know them personally, their life and story, but you're not close"},
    {"slug": "acquaintances", "name": "Acquaintances",
     "description": "You've met or dealt with them and know who they are, not much more"},
    {"slug": "recognisable", "name": "Recognisable",
     "description": "A name or face you'd recognise, nothing more"},
)
CARD_KINDS = ("person", "business")
ARCHIVE_REASONS = ("dont-know", "spam", "temporary", "automated", "other")
TIER_SLUG = re.compile(r"[a-z][a-z0-9-]{0,31}\Z")
ARCHIVED_VALUE = re.compile(r"(\d{4}-\d{2}-\d{2})\s*;\s*reason=([a-z-]+)\s*\Z")
DEFAULT_UNSAVED_WINDOW_DAYS = 3
DEFAULT_SWEEP_RECENT_DAYS = 365
SWEEP_RULES = ("ever", "days")
DEFAULT_SWEEP_RULE = "ever"


def xdg_path(variable: str, fallback: str) -> Path:
    value = os.environ.get(variable)
    return Path(value).expanduser() if value else Path.home() / fallback


def data_dir() -> Path:
    return xdg_path("XDG_DATA_HOME", ".local/share") / "goose-contacts"


def state_dir() -> Path:
    return xdg_path("XDG_STATE_HOME", ".local/state") / "goose-contacts"


def config_path() -> Path:
    return xdg_path("XDG_CONFIG_HOME", ".config") / "goose-contacts" / "config.json"


def read_config() -> dict:
    """<config>/goose-contacts/config.json; a missing or unreadable file means defaults."""
    try:
        data = json.loads(config_path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def tiers() -> list:
    """The acquaintance tiers, closest first: config.json "tiers" ([{slug, name, description?}]) or the defaults."""
    configured = read_config().get("tiers")
    found, seen = [], set()
    if isinstance(configured, list) and len(configured) <= 20:
        for entry in configured:
            if not isinstance(entry, dict):
                continue
            slug, name = entry.get("slug"), entry.get("name")
            if (isinstance(slug, str) and TIER_SLUG.fullmatch(slug) and slug not in seen
                    and isinstance(name, str) and name.strip() and len(name) <= 64
                    and "\0" not in name and "\n" not in name):
                seen.add(slug)
                description = entry.get("description")
                if not (isinstance(description, str) and description.strip() and len(description) <= 200
                        and "\0" not in description and "\n" not in description):
                    description = next((d["description"] for d in DEFAULT_TIERS if d["slug"] == slug), "")
                found.append({"slug": slug, "name": name.strip(), "description": description.strip()})
    return found or [dict(item) for item in DEFAULT_TIERS]


def unsaved_window_days() -> int:
    """Only numbers with an interaction in this many days are proposed as unsaved (CONTACTS-HUB.md 9.4)."""
    value = read_config().get("unsaved_window_days")
    return value if type(value) is int and 1 <= value <= 365 else DEFAULT_UNSAVED_WINDOW_DAYS


def sweep_recent_days() -> int:
    """With sweep_default_rule "days": anyone unmarked with a contact in this many days becomes an acquaintance."""
    value = read_config().get("sweep_recent_days")
    return value if type(value) is int and 1 <= value <= 3650 else DEFAULT_SWEEP_RECENT_DAYS


def sweep_default_rule() -> str:
    """Sweep's default for unmarked, untiered people (CONTACTS-HUB.md 9.7): "ever" (default) gives acquaintances to
    anyone with any recorded interaction at any time and recognisable to the rest; "days" uses sweep_recent_days."""
    value = read_config().get("sweep_default_rule")
    return value if value in SWEEP_RULES else DEFAULT_SWEEP_RULE


class ContactError(Exception):
    def __init__(self, code: str, message: str, **details):
        super().__init__(message)
        self.code = code
        self.message = message
        self.details = details


def error_result(exc: ContactError) -> dict:
    return {"ok": False, "error": {"code": exc.code, "message": exc.message, **exc.details}}


def atomic_write(path: Path, data: bytes) -> None:
    """House pattern: temp file in the same directory, fsync, os.replace."""
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    descriptor, temporary = tempfile.mkstemp(prefix="." + path.name + "-", dir=path.parent)
    try:
        with os.fdopen(descriptor, "wb") as output:
            output.write(data)
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, path)
        directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        Path(temporary).unlink(missing_ok=True)


def fingerprint(info) -> dict:
    # Microseconds: nanosecond epoch values exceed 2^53 and lose precision in
    # JavaScript consumers (the QML shell), which breaks conflict detection.
    return {"mtime_us": info.st_mtime_ns // 1000, "size": info.st_size}


# --- custom field templates (CONTACTS-HUB.md 11.1; config.json "custom_field_templates") ---------------------

def clean_template(raw) -> dict:
    """One template {name, type, options?, placeholder?} cleaned, or ContactError(invalid_request). `options` is for the
    enum type only (at most 24, each a single line of at most 128 characters, no repeats)."""
    clean_line = profile_schema.clean_line
    try:
        if not isinstance(raw, dict) or set(raw) - CUSTOM_TEMPLATE_KEYS:
            raise profile_schema.SchemaError("A template is {name, type, options?, placeholder?}")
        name = clean_line(raw.get("name"), "Template name", profile_schema.CUSTOM_NAME_MAX, required=True)
        if '"' in name:
            raise profile_schema.SchemaError("Template name must not contain a double quote")
        kind = raw.get("type")
        kind = kind.strip().lower() if isinstance(kind, str) else kind
        if kind not in profile_schema.vocab_keys("custom_types"):
            raise profile_schema.SchemaError(f"Template type must be one of: {', '.join(profile_schema.vocab_keys('custom_types'))}")
        result = {"name": name, "type": kind}
        options = raw.get("options")
        if kind == "enum":
            if options is None:
                options = []
            if not isinstance(options, list) or len(options) > CUSTOM_TEMPLATE_OPTIONS_MAX:
                raise profile_schema.SchemaError(f"Template options must be a list of at most {CUSTOM_TEMPLATE_OPTIONS_MAX} choices")
            cleaned, seen = [], set()
            for option in options:
                text = clean_line(option, "Template option", profile_schema.CUSTOM_ENUM_MAX, required=True)
                if text.casefold() not in seen:
                    seen.add(text.casefold())
                    cleaned.append(text)
            result["options"] = cleaned
        elif options not in (None, []):
            raise profile_schema.SchemaError("Only an enum template has options")
        placeholder = clean_line(raw.get("placeholder"), "Template placeholder", 128)
        if placeholder:
            result["placeholder"] = placeholder
    except profile_schema.SchemaError as exc:
        raise ContactError("invalid_request", str(exc)) from None
    return result


def custom_templates() -> list:
    """The custom field templates from config.json, in order; invalid or repeated (by name, case-insensitive) ones skipped."""
    configured = read_config().get("custom_field_templates")
    found, seen = [], set()
    if isinstance(configured, list):
        for raw in configured[:CUSTOM_TEMPLATE_MAX]:
            try:
                template = clean_template(raw)
            except ContactError:
                continue
            if template["name"].casefold() not in seen:
                seen.add(template["name"].casefold())
                found.append(template)
    return found


def update_config(change) -> None:
    """Read config.json, let change(data) edit the dict, write it back atomically. Every other key stays as it was. A file
    that cannot be parsed is never overwritten."""
    path = config_path()
    try:
        raw = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        data = {}
    except OSError as exc:
        raise ContactError("io_error", f"Could not read the settings: {exc}") from exc
    else:
        try:
            data = json.loads(raw)
        except ValueError:
            data = None
        if not isinstance(data, dict):
            raise ContactError("io_error", "config.json is not a JSON object; it was left untouched")
    change(data)
    atomic_write(path, (json.dumps(data, indent=2, ensure_ascii=False) + "\n").encode("utf-8"))


def save_custom_template(template) -> dict:
    """Add a template, or replace the one with the same name (case-insensitive) in place."""
    template = clean_template(template)
    templates = custom_templates()
    position = next((index for index, item in enumerate(templates) if item["name"].casefold() == template["name"].casefold()), None)
    if position is None:
        if len(templates) >= CUSTOM_TEMPLATE_MAX:
            raise ContactError("invalid_request", f"At most {CUSTOM_TEMPLATE_MAX} custom field templates")
        templates.append(template)
    else:
        templates[position] = template
    update_config(lambda data: data.__setitem__("custom_field_templates", templates))
    return {"templates": templates, "template": template}


def delete_custom_template(name) -> dict:
    name = squash_spaces(clean_text(name, "Template name", maximum=profile_schema.CUSTOM_NAME_MAX, required=True))
    templates = custom_templates()
    kept = [item for item in templates if item["name"].casefold() != name.casefold()]
    if len(kept) != len(templates):
        update_config(lambda data: data.__setitem__("custom_field_templates", kept))
    return {"templates": kept, "deleted": len(kept) != len(templates)}


def clean_text(value, label: str, *, maximum: int = 1024, required: bool = False) -> str:
    if value is None:
        value = ""
    if not isinstance(value, str) or "\0" in value or len(value) > maximum:
        raise ContactError("invalid_request", f"{label} must be text with at most {maximum} characters")
    if required and not value.strip():
        raise ContactError("invalid_request", f"{label} must not be empty")
    return value


def clean_types(value, label: str) -> list:
    if value is None:
        return []
    if not isinstance(value, list) or len(value) > 8:
        raise ContactError("invalid_request", f"{label} types must be a list of at most 8 entries")
    result = []
    for entry in value:
        if not isinstance(entry, str) or not TYPE_TOKEN.fullmatch(entry):
            raise ContactError("invalid_request", f"{label} type must match {TYPE_TOKEN.pattern}")
        lowered = entry.lower()
        if lowered not in result:
            result.append(lowered)
    return result


def clean_typed_values(value, label: str) -> list:
    if value is None:
        value = []
    if not isinstance(value, list) or len(value) > 32:
        raise ContactError("invalid_request", f"{label} must be a list of at most 32 entries")
    result = []
    for entry in value:
        if not isinstance(entry, dict) or set(entry) - {"value", "types"}:
            raise ContactError("invalid_request", f"Each {label} entry needs value and optional types")
        text = clean_text(entry.get("value"), label, maximum=320, required=True)
        result.append({"value": text, "types": clean_types(entry.get("types"), label)})
    return result


def validated_fields(fields) -> dict:
    if not isinstance(fields, dict):
        raise ContactError("invalid_request", "Contact fields must be a JSON object")
    unknown = set(fields) - EDITABLE_FIELDS
    if unknown:
        raise ContactError("invalid_request", f"Unknown contact fields: {', '.join(sorted(unknown))}")
    result = {}
    if "fn" in fields:
        result["fn"] = clean_text(fields["fn"], "Name (FN)", maximum=512)
    if "n" in fields:
        name = fields["n"]
        if not isinstance(name, dict) or set(name) - {"family", "given", "additional", "middle", "prefix", "suffix"}:
            raise ContactError("invalid_request", "n may contain family, given, additional (middle), prefix, suffix")
        result["n"] = {part: clean_text(name.get(part), f"n.{part}", maximum=256)
                       for part in ("family", "given", "additional", "prefix", "suffix")}
        if not result["n"]["additional"] and name.get("middle"):
            result["n"]["additional"] = clean_text(name["middle"], "n.middle", maximum=256)
    if "nicknames" in fields:
        nicknames = fields["nicknames"]
        if not isinstance(nicknames, list) or len(nicknames) > 16:
            raise ContactError("invalid_request", "nicknames must be a list of at most 16 names")
        result["nicknames"] = [clean_text(item, "Nickname", maximum=256, required=True)
                               for item in nicknames]
    if "emails" in fields:
        result["emails"] = clean_typed_values(fields["emails"], "Email")
    if "phones" in fields:
        result["phones"] = clean_typed_values(fields["phones"], "Phone")
    if "birthday" in fields:
        birthday = fields["birthday"]
        if birthday in (None, ""):
            result["birthday"] = ""
        elif isinstance(birthday, str) and (FULL_DATE.fullmatch(birthday) or YEARLESS_DATE.fullmatch(birthday)):
            try:
                if FULL_DATE.fullmatch(birthday):
                    date.fromisoformat(birthday)
                else:
                    date(2000, int(birthday[2:4]), int(birthday[5:7]))
            except ValueError:
                raise ContactError("invalid_request", "birthday is not a valid date") from None
            result["birthday"] = birthday
        else:
            raise ContactError("invalid_request", "birthday must be YYYY-MM-DD or --MM-DD")
    for key, label, maximum in (("org", "Organization", 512), ("title", "Title", 512),
                                ("url", "URL", 2048)):
        if key in fields:
            result[key] = clean_text(fields[key], label, maximum=maximum)
    if "note" in fields:
        result["note"] = clean_text(fields["note"], "Note", maximum=65536)
    if "kind" in fields:
        if fields["kind"] not in CARD_KINDS:
            raise ContactError("invalid_request", f"kind must be one of: {', '.join(CARD_KINDS)}")
        result["kind"] = fields["kind"]
    if "tier" in fields:
        tier = fields["tier"] or ""
        slugs = [item["slug"] for item in tiers()]
        if not isinstance(tier, str) or (tier and tier not in slugs):
            raise ContactError("invalid_request", f"tier must be empty or one of: {', '.join(slugs)}")
        if tier and result.get("kind", fields.get("kind")) == "business":
            raise ContactError("invalid_request", "Businesses have no tier")
        result["tier"] = tier
    if "addresses" in fields:
        addresses = fields["addresses"]
        if not isinstance(addresses, list) or len(addresses) > 16:
            raise ContactError("invalid_request", "addresses must be a list of at most 16 entries")
        cleaned = []
        for entry in addresses:
            if not isinstance(entry, dict) or set(entry) - {"street", "city", "region", "code", "country", "types"}:
                raise ContactError("invalid_request",
                                   "Each address may contain street, city, region, code, country, types")
            cleaned.append({part: clean_text(entry.get(part), f"Address {part}", maximum=512)
                            for part in ("street", "city", "region", "code", "country")}
                           | {"types": clean_types(entry.get("types"), "Address")})
        result["addresses"] = cleaned
    result.update(profile_schema.validated(fields))
    return result


def clear_properties(card, name: str) -> None:
    if name in card.contents:
        del card.contents[name]


def set_single(card, name: str, value: str) -> None:
    clear_properties(card, name)
    if value:
        card.add(name).value = value


NAME_PARTS = ("prefix", "given", "additional", "family", "suffix")
# Words that stay with the family name when a full name is split into parts ("Jan van der Berg").
NAME_PARTICLES = frozenset("""
de da di do dos das del della dei degli den der des du la le les van von ten ter el al bin ibn af av
""".split())


def squash_spaces(text) -> str:
    return re.sub(r"\s+", " ", str(text or "")).strip()


def compose_fn(name: dict) -> str:
    """The full name of a person: [prefix] given [middle] family [suffix], single spaces, no empty parts. The middle name
    is N's `additional` (also read as `middle`). CONTACTS-HUB.md 9.9: FN is always composed for people."""
    middle = name.get("additional") or name.get("middle")
    return squash_spaces(" ".join(squash_spaces(part) for part in (
        name.get("prefix"), name.get("given"), middle, name.get("family"), name.get("suffix")) if part))


def split_name(fn: str) -> dict:
    """N parts for a full name that has none that fit: leading titles ("Prof. Dr.") go to the prefix and trailing
    post-nominals ("PhD", "Jr.") to the suffix (titles.py); then given = the first word, family = the last word with
    the particles before it (de, van der...), middle = the words in between. Emoji and digits stay where they are."""
    prefix, core, suffix = titles.split_honorifics(fn)
    words = squash_spaces(core).split(" ") if squash_spaces(core) else []
    parts = {"prefix": prefix, "given": "", "additional": "", "family": "", "suffix": suffix}
    if not words:
        return parts
    parts["given"] = words[0]
    if len(words) > 1:
        start = len(words) - 1
        while start - 1 >= 1 and words[start - 1].casefold() in NAME_PARTICLES:
            start -= 1
        parts["family"] = " ".join(words[start:])
        parts["additional"] = " ".join(words[1:start])
    return parts


def name_parts_for(fn: str, name: dict) -> dict:
    """N parts that compose to fn when the given parts nearly do (a triage or dupes name with given and family only): the
    words between the given and the family name become the middle name, and titles the name carries around them become
    its prefix and suffix. Otherwise the parts of split_name(fn)."""
    parts = {part: squash_spaces(name.get(part) or (name.get("middle") if part == "additional" else "")) for part in NAME_PARTS}
    fn = squash_spaces(fn)
    if not fn:
        return parts
    if compose_fn(parts) == fn:
        return parts
    given, family = parts["given"], parts["family"]
    if given and family and not parts["additional"] and not (parts["prefix"] or parts["suffix"]):
        prefix, core, suffix = titles.split_honorifics(fn)
        if core.startswith(given + " ") and core.endswith(" " + family) and len(core) > len(given) + len(family) + 1:
            parts["prefix"], parts["suffix"] = prefix, suffix
            parts["additional"] = squash_spaces(core[len(given):len(core) - len(family)])
            if compose_fn(parts) == fn:
                return parts
        elif core == f"{given} {family}" and (prefix or suffix):
            parts["prefix"], parts["suffix"] = prefix, suffix
            if compose_fn(parts) == fn:
                return parts
    return split_name(fn)


def name_to_card(card, parts: dict) -> None:
    clear_properties(card, "n")
    if any(parts.values()):
        card.add("n").value = vobject.vcard.Name(
            family=parts["family"], given=parts["given"], additional=parts["additional"],
            prefix=parts["prefix"], suffix=parts["suffix"])


def apply_fields(card, fields: dict, compose: bool = True) -> None:
    """Surgical edit: only the keys present in fields are touched.

    A person's FN is composed from their N parts (compose_fn); a given fn is ignored when n comes with it, and an fn
    alone is split into parts. A business keeps FN as given and N untouched. compose=False writes fn and n literally
    (restoring an earlier text)."""
    if not compose:
        if "fn" in fields:
            set_single(card, "fn", fields["fn"])
        if "n" in fields:
            name_to_card(card, fields["n"])
    if "nicknames" in fields:
        clear_properties(card, "nickname")
        for nickname in fields["nicknames"]:
            card.add("nickname").value = nickname
    if "emails" in fields:
        clear_properties(card, "email")
        for entry in fields["emails"]:
            prop = card.add("email")
            prop.value = entry["value"]
            if entry["types"]:
                prop.params["TYPE"] = [item.upper() for item in entry["types"]]
    if "phones" in fields:
        clear_properties(card, "tel")
        for entry in fields["phones"]:
            prop = card.add("tel")
            prop.value = entry["value"]
            if entry["types"]:
                prop.params["TYPE"] = [item.upper() for item in entry["types"]]
    if "birthday" in fields:
        set_single(card, "bday", fields["birthday"])
    if "org" in fields:
        clear_properties(card, "org")
        if fields["org"]:
            card.add("org").value = [fields["org"], ""]
    if "title" in fields:
        set_single(card, "title", fields["title"])
    if "url" in fields:
        set_single(card, "url", fields["url"])
    if "note" in fields:
        set_single(card, "note", fields["note"])
    if "kind" in fields:
        set_card_kind(card, fields["kind"])
    if "tier" in fields:
        set_card_tier(card, fields["tier"])
    if compose and ("fn" in fields or "n" in fields):
        if card_kind(card) == "business":
            if "fn" in fields:
                set_single(card, "fn", fields["fn"])
            if "n" in fields:
                name_to_card(card, fields["n"])
        elif "n" in fields and any(fields["n"].values()):
            name_to_card(card, fields["n"])
            set_single(card, "fn", compose_fn(fields["n"]))
        elif "fn" in fields and fields["fn"].strip():
            parts = split_name(fields["fn"])
            name_to_card(card, parts)
            set_single(card, "fn", compose_fn(parts))
        else:
            if "n" in fields:
                name_to_card(card, fields["n"])
            if "fn" in fields:
                set_single(card, "fn", fields["fn"])
    profile_schema.apply(card, fields)
    if "addresses" in fields:
        clear_properties(card, "adr")
        for entry in fields["addresses"]:
            prop = card.add("adr")
            prop.value = vobject.vcard.Address(
                street=entry["street"], city=entry["city"], region=entry["region"],
                code=entry["code"], country=entry["country"])
            if entry["types"]:
                prop.params["TYPE"] = [item.upper() for item in entry["types"]]


def bump_rev(card) -> str:
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    clear_properties(card, "rev")
    card.add("rev").value = stamp
    return stamp


# --- tier, kind and archive marks on a card (CONTACTS-HUB.md 9.1) ----------------

def first_text(card, name: str) -> str:
    entries = card.contents.get(name)
    return str(entries[0].value).strip() if entries else ""


def card_tier(card) -> str:
    return first_text(card, "x-goose-tier")


def card_kind(card) -> str:
    """person or business; a missing or unknown value means person."""
    return "business" if first_text(card, "x-goose-kind").casefold() == "business" else "person"


def card_archive(card):
    """{"date", "reason"} of an archived card, else None. Reads the escaped (\\;) and the plain form."""
    text = first_text(card, "x-goose-archived")
    if not text:
        return None
    found = ARCHIVED_VALUE.match(text.replace("\\;", ";"))
    if found:
        return {"date": found.group(1), "reason": found.group(2)}
    return {"date": text[:10], "reason": "other"}


def tier_name(slug: str, tier_list=None) -> str:
    return next((item["name"] for item in (tier_list or tiers()) if item["slug"] == slug), "")


def category_values(card) -> list:
    found = []
    for prop in card.contents.get("categories", []):
        value = prop.value
        for item in (value if isinstance(value, (list, tuple)) else [value]):
            text = str(item).strip()
            if text and text not in found:
                found.append(text)
    return found


def write_categories(card, values: list) -> None:
    clear_properties(card, "categories")
    if values:
        card.add("categories").value = list(values)


def set_card_tier(card, slug, tier_list=None) -> None:
    """Set (or clear, with None/"") X-GOOSE-TIER and the tier's name as one CATEGORIES value.

    Only the previous tier's category is replaced; every other category stays. Businesses have no tier.
    """
    tier_list = tier_list or tiers()
    slug = slug or ""
    if slug and slug not in {item["slug"] for item in tier_list}:
        raise ContactError("invalid_request", f"tier must be one of: {', '.join(item['slug'] for item in tier_list)}")
    if slug and card_kind(card) == "business":
        raise ContactError("invalid_request", "Businesses have no tier")
    previous = tier_name(card_tier(card), tier_list)
    values = [item for item in category_values(card) if item != previous]
    if slug:
        values.append(tier_name(slug, tier_list))
    write_categories(card, list(dict.fromkeys(values)))
    set_single(card, "x-goose-tier", slug)


def set_card_kind(card, kind: str, tier_list=None) -> None:
    if kind not in CARD_KINDS:
        raise ContactError("invalid_request", f"kind must be one of: {', '.join(CARD_KINDS)}")
    set_single(card, "x-goose-kind", kind)
    if kind == "business" and card_tier(card):
        set_card_tier(card, None, tier_list)


def mark_archived(card, reason: str, day: str) -> None:
    if reason not in ARCHIVE_REASONS:
        raise ContactError("invalid_request", f"reason must be one of: {', '.join(ARCHIVE_REASONS)}")
    set_single(card, "x-goose-archived", f"{day};reason={reason}")


def clear_archived(card) -> None:
    clear_properties(card, "x-goose-archived")


def text_of(value) -> str:
    if isinstance(value, datetime):
        return value.date().isoformat()
    if isinstance(value, date):
        return value.isoformat()
    return str(value)


def types_of(prop) -> list:
    return [str(item).lower() for item in prop.params.get("TYPE", [])]


def photo_data(prop):
    """(bytes, file extension) of one embedded PHOTO property, or None for a remote (URI) photo, a broken one, an empty
    one or one over MAX_PHOTO_BYTES."""
    params = getattr(prop, "params", {})
    value_kinds = [str(item).lower() for item in params.get("VALUE", [])]
    if "uri" in value_kinds or "url" in value_kinds:
        return None
    extension = "jpg"
    for item in params.get("TYPE", []):
        lowered = str(item).lower()
        if lowered in PHOTO_EXTENSIONS:
            extension = PHOTO_EXTENSIONS[lowered]
            break
    raw = prop.value
    if isinstance(raw, str):
        squashed = re.sub(r"\s", "", raw)
        if len(squashed) > MAX_PHOTO_BYTES * 2:
            return None
        try:
            data = base64.b64decode(squashed, validate=False)
        except (ValueError, binascii.Error):
            return None
    elif isinstance(raw, bytes):
        data = raw
    else:
        return None
    if not data or len(data) > MAX_PHOTO_BYTES:
        return None
    return data, extension


def photo_cache_name(uid: str, position: int, extension: str) -> str:
    """The cache file of the PHOTO property at `position`: <uid>.<ext> for the first, <uid>.<n>.<ext> for the others."""
    return f"{uid}.{extension}" if position == 0 else f"{uid}.{position}.{extension}"


def cache_photo(prop, uid: str, position: int) -> str:
    """Cache one embedded PHOTO under the state dir; return the file path or ''."""
    found = photo_data(prop)
    if found is None:
        return ""
    data, extension = found
    photos_dir = state_dir() / "photos"
    target = photos_dir / photo_cache_name(uid, position, extension)
    try:
        if target.is_file() and target.stat().st_size == len(data) and target.read_bytes() == data:
            return str(target)
        atomic_write(target, data)
        for stale in photo_cache_files(uid, position):    # the same photo cached under another extension
            if stale != target:
                stale.unlink(missing_ok=True)
    except OSError:
        return ""
    return str(target)


def photo_cache_files(uid: str, position: int | None = None) -> list:
    """The cache files of one card: those of one PHOTO position, or (None) of all of them."""
    photos_dir = state_dir() / "photos"
    extensions = "|".join(sorted(set(PHOTO_EXTENSIONS.values())))
    if position is None:
        pattern = re.compile(re.escape(uid) + rf"(?:\.\d+)?\.(?:{extensions})\Z")
    elif position == 0:
        pattern = re.compile(re.escape(uid) + rf"\.(?:{extensions})\Z")
    else:
        pattern = re.compile(re.escape(uid) + rf"\.{position}\.(?:{extensions})\Z")
    try:
        return [path for path in photos_dir.glob(glob.escape(uid) + ".*") if pattern.fullmatch(path.name)]
    except OSError:
        return []


def extract_photo(card, uid: str) -> str:
    """Cache an embedded PHOTO under the state dir; return the file path or ''.

    The vdir stays the source of truth; the cache exists so the QML shell can
    load portraits as plain files. Remote (VALUE=URI) photos are not fetched.
    """
    entries = card.contents.get("photo")
    if not entries:
        return ""
    return cache_photo(entries[0], uid, 0)


def extract_photos(card, uid: str) -> list:
    """[(position, cached file)] of every embedded PHOTO, in card order (remote and broken ones skipped). The first PHOTO
    property is cached as <uid>.<ext> (the contact's `photo`), the others as <uid>.<n>.<ext>, n = the property's position.
    Cache files of PHOTO properties that are gone are removed once the card has more than one."""
    entries = card.contents.get("photo") or []
    found = []
    for position, prop in enumerate(entries):
        path = cache_photo(prop, uid, position)
        if path:
            found.append((position, path))
    if len(entries) > 1:
        wanted = {path for _, path in found}
        for stale in photo_cache_files(uid):
            if str(stale) not in wanted:
                stale.unlink(missing_ok=True)
    return found


def image_kind(data: bytes) -> str:
    """jpeg, png, gif, webp or bmp by magic bytes, else ''."""
    for kind, magic in IMAGE_SIGNATURES:
        if data.startswith(magic):
            return kind
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "webp"
    if data[:2] == b"BM" and len(data) > 26:
        return "bmp"
    return ""


def read_image_file(path) -> tuple:
    """(bytes, kind) of an image file the user picked; ContactError unless it is a jpeg/png/gif/webp/bmp (by its first
    bytes, not its name) of at most MAX_PHOTO_BYTES."""
    if not isinstance(path, str) or not path.strip() or "\0" in path:
        raise ContactError("invalid_request", "path must be the image file to add")
    target = Path(path).expanduser()
    try:
        if not target.is_file():
            raise ContactError("invalid_request", "That is not a file")
        with target.open("rb") as stream:
            data = stream.read(MAX_PHOTO_BYTES + 1)
    except OSError as exc:
        raise ContactError("io_error", f"Could not read the image: {exc}") from exc
    if len(data) > MAX_PHOTO_BYTES:
        raise ContactError("invalid_request", f"A photo can be at most {MAX_PHOTO_BYTES // (1024 * 1024)} MiB")
    kind = image_kind(data)
    if not kind:
        raise ContactError("invalid_request", "The photo must be a JPEG, PNG, GIF, WebP or BMP image")
    return data, kind


def ui_state_path() -> Path:
    return state_dir() / "ui.json"


def get_ui_state() -> dict:
    try:
        raw = ui_state_path().read_text(encoding="utf-8")
    except FileNotFoundError:
        return {"state": {}}
    except OSError as exc:
        raise ContactError("io_error", f"Could not read the UI state: {exc}") from exc
    try:
        state = json.loads(raw)
    except ValueError:
        return {"state": {}}
    return {"state": state if isinstance(state, dict) else {}}


def set_ui_state(state) -> dict:
    if not isinstance(state, dict):
        raise ContactError("invalid_request", "UI state must be a JSON object")
    data = json.dumps(state, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    if len(data) > MAX_UI_STATE_BYTES:
        raise ContactError("invalid_request", "The UI state exceeds the 8 KiB limit")
    atomic_write(ui_state_path(), data + b"\n")
    return {"state": state}


def editor_name_parts(model: dict) -> dict:
    """The parts the editor starts from: N when it composes to FN, else the parts split from FN (derived: true), so
    opening and saving a card changes only what the user changes. N is not migrated in bulk."""
    name = {"prefix": model["n"]["prefix"], "given": model["n"]["given"], "additional": model["n"]["additional"],
            "family": model["n"]["family"], "suffix": model["n"]["suffix"]}
    fn = squash_spaces(model["fn"])
    derived = bool(fn) and compose_fn(name) != fn
    if derived:
        name = split_name(fn)
    return {"prefix": name["prefix"], "given": name["given"], "middle": name["additional"], "family": name["family"],
            "suffix": name["suffix"], "full": compose_fn(name) if not derived else fn, "derived": derived}


def card_model(card, uid: str, with_photo: bool = True) -> dict:
    def first(name):
        entries = card.contents.get(name)
        return entries[0] if entries else None

    model = {"uid": uid, "fn": "", "n": {"family": "", "given": "", "additional": "",
                                         "prefix": "", "suffix": ""},
             "nicknames": [], "emails": [], "phones": [], "birthday": "",
             "org": "", "title": "", "url": "", "note": "", "addresses": [],
             "photo": "", "photos": [],
             "tier": card_tier(card), "kind": card_kind(card), "archive": card_archive(card),
             "sources": [str(prop.value) for prop in card.contents.get("x-goose-source", [])],
             "origins": [str(prop.value) for prop in card.contents.get("x-goose-origin", [])],
             "merged_uids": [str(prop.value) for prop in card.contents.get("x-goose-merged-uid", [])]}
    prop = first("fn")
    if prop is not None:
        model["fn"] = str(prop.value)
    prop = first("n")
    if prop is not None:
        name = prop.value
        if isinstance(name, vobject.vcard.Name):
            model["n"] = {"family": name.family or "", "given": name.given or "",
                          "additional": name.additional or "", "prefix": name.prefix or "",
                          "suffix": name.suffix or ""}
        else:
            model["n"]["family"] = str(name)
    for prop in card.contents.get("nickname", []):
        model["nicknames"].append(str(prop.value))
    for prop in card.contents.get("email", []):
        model["emails"].append({"value": str(prop.value), "types": types_of(prop)})
    for prop in card.contents.get("tel", []):
        model["phones"].append({"value": str(prop.value), "types": types_of(prop)})
    prop = first("bday")
    if prop is not None and text_of(prop.value):
        model["birthday"] = text_of(prop.value)
    prop = first("org")
    if prop is not None:
        value = prop.value
        model["org"] = str(value[0]) if isinstance(value, (list, tuple)) else str(value)
    for key in ("title", "url", "note"):
        prop = first(key)
        if prop is not None:
            model[key] = str(prop.value)
    for prop in card.contents.get("adr", []):
        address = prop.value
        if isinstance(address, vobject.vcard.Address):
            model["addresses"].append({"street": address.street or "", "city": address.city or "",
                                       "region": address.region or "", "code": address.code or "",
                                       "country": address.country or "", "types": types_of(prop)})
        else:
            model["addresses"].append({"street": str(address), "city": "", "region": "",
                                       "code": "", "country": "", "types": types_of(prop)})
    prop = first("rev")
    if prop is not None:
        model["rev"] = text_of(prop.value)
    if with_photo:
        cached = extract_photos(card, uid)
        model["photos"] = [path for _, path in cached]
        model["photo"] = next((path for position, path in cached if position == 0), "")
    model.update(profile_schema.read_all(card))
    model["name_parts"] = editor_name_parts(model)
    return model


def list_names(model: dict) -> tuple:
    """(given, family) the list sorts and files a person under: N's parts without titles typed into them, else the
    words of FN without its titles and post-nominals, so "Prof. Dar Moța" sorts under D (first) and M (last).
    A business keeps N as stored (the list sorts it by its whole name)."""
    given, family = model["n"]["given"], model["n"]["family"]
    if model["kind"] == "business":
        return given, family
    given, family = titles.strip_leading(given), titles.strip_trailing(family)
    if not (given.strip() or family.strip()):
        parts = split_name(model["fn"])
        given, family = parts["given"], parts["family"]
    return given, family


def summary(model: dict, last_contact=None) -> dict:
    """One list row. tier is a slug ("" for none); kind person|business; last_contact {channel, at} or None.
    The list's sort and filters read the rest: given/family are N's parts without titles (else FN's words without titles; a business keeps N as stored),
    sources the x-goose-source values, has_photo/has_note booleans, phone_count/email_count how many numbers/addresses."""
    result = {"uid": model["uid"], "fn": model["fn"],
              "nickname": model["nicknames"][0] if model["nicknames"] else "",
              "org": model["org"],
              "email": model["emails"][0]["value"] if model["emails"] else "",
              "city": next((entry["city"] for entry in model["addresses"] if entry["city"]), ""),
              "birthday": model["birthday"],
              "photo": model.get("photo", ""),
              "tier": model["tier"], "kind": model["kind"],
              "given": list_names(model)[0], "family": list_names(model)[1],
              "sources": list(model.get("sources", [])),
              "has_photo": bool(model.get("photo")), "has_note": bool(model["note"].strip()),
              "phone_count": len(model["phones"]), "email_count": len(model["emails"]),
              "last_contact": last_contact, "archived": bool(model["archive"])}
    if model["archive"]:
        result["archived_at"], result["archive_reason"] = model["archive"]["date"], model["archive"]["reason"]
    return result


def last_contact_of(model: dict, by_uid: dict, by_origin: dict):
    """The newest {channel, at} the activity db has for a contact (its uids and origins), else None."""
    best = None
    for found in (*(by_uid.get(key) for key in [model["uid"], *model["merged_uids"]]),
                  *(by_origin.get(key) for key in model["origins"])):
        if found is not None and (best is None or found[1] > best[1]):
            best = found
    return {"channel": best[0], "at": best[1]} if best else None


def ics_escape(text: str) -> str:
    return (text.replace("\\", "\\\\").replace(";", "\\;")
            .replace(",", "\\,").replace("\r\n", "\\n").replace("\n", "\\n"))


def ics_fold(line: str) -> list:
    """Fold a content line at 75 octets, never splitting a UTF-8 sequence."""
    encoded = line.encode("utf-8")
    if len(encoded) <= 75:
        return [line]
    lines = []
    limit = 75
    while encoded:
        cut = min(limit, len(encoded))
        while cut and encoded[:cut].decode("utf-8", "ignore").encode("utf-8") != encoded[:cut]:
            cut -= 1
        lines.append((" " if lines else "") + encoded[:cut].decode("utf-8"))  # continuation lines start with a space
        encoded = encoded[cut:]
        limit = 74
    return lines


def birthday_parts(model: dict):
    value = model.get("birthday") or ""
    if FULL_DATE.fullmatch(value):
        return int(value[:4]), int(value[5:7]), int(value[8:10])
    if YEARLESS_DATE.fullmatch(value):
        return 2000, int(value[2:4]), int(value[5:7])
    return None


class Store:
    def __init__(self, root: Path | None = None):
        self.data = root or data_dir()
        self.vdir = self.data / "contacts"
        # CONTACTS-HUB.md 9.1: the second collection, same vdir format, next to contacts/.
        self.archive_dir = self.data / "archive"
        self.birthdays_ics = self.data / "birthdays.ics"
        self.vdir.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.archive_dir.mkdir(parents=True, exist_ok=True, mode=0o700)

    def path(self, uid: str, archived: bool = False) -> Path:
        if not isinstance(uid, str) or not UID_PATTERN.fullmatch(uid):
            raise ContactError("invalid_request", "uid must be a contact identifier returned by list or search")
        path = (self.archive_dir if archived else self.vdir) / f"{uid}.vcf"
        if path.is_symlink():
            raise ContactError("invalid_request", "Symbolic-link contacts are not edited automatically")
        return path

    def read_card(self, path: Path):
        with path.open("rb") as stream:
            data = stream.read(MAX_CARD_BYTES + 1)
        if len(data) > MAX_CARD_BYTES:
            raise ContactError("invalid_contact", "This contact exceeds the 1 MiB limit", uid=path.stem)
        try:
            return vobject.readOne(data.decode("utf-8-sig"))
        except Exception as exc:
            raise ContactError("parse_error", f"Could not parse {path.name}: {exc}", uid=path.stem) from exc

    def models(self, archived: bool = False) -> tuple:
        """Every contact in the vdir (or in the archive); unparsable files are skipped and counted."""
        found = []
        skipped = 0
        try:
            paths = sorted((self.archive_dir if archived else self.vdir).glob("*.vcf"))
        except OSError as exc:
            raise ContactError("io_error", f"Could not read the contacts directory: {exc}") from exc
        for path in paths:
            if not path.is_file() or path.is_symlink():
                continue
            try:
                found.append(card_model(self.read_card(path), path.stem))
            except ContactError:
                skipped += 1
        return found, skipped

    def detail(self, uid: str, archived: bool = False) -> dict:
        path = self.path(uid, archived)
        try:
            info = path.stat()
        except FileNotFoundError:
            raise ContactError("not_found", "The contact no longer exists; find it again", uid=uid) from None
        card = self.read_card(path)
        model = card_model(card, uid)
        model["vcf"] = path.read_text(encoding="utf-8")
        model["expected"] = fingerprint(info)
        return model

    def summaries(self, models: list) -> list:
        """List rows for models, each with the last contact the activity db knows (one query for all)."""
        import activity
        by_uid, by_origin = activity.last_contacts()
        return [summary(model, last_contact_of(model, by_uid, by_origin)) for model in models]

    def list_contacts(self) -> dict:
        models, skipped = self.models()
        contacts = sorted(self.summaries(models), key=lambda item: (item["fn"].casefold(), item["uid"]))
        return {"contacts": contacts, "count": len(contacts), "skipped_unparsable": skipped}

    def archive_list(self) -> dict:
        """The archived cards (CONTACTS-HUB.md 9.3), newest archived first."""
        models, skipped = self.models(archived=True)
        contacts = sorted(self.summaries(models), key=lambda item: (item["fn"].casefold(), item["uid"]))
        contacts.sort(key=lambda item: item.get("archived_at", ""), reverse=True)
        return {"contacts": contacts, "count": len(contacts), "skipped_unparsable": skipped}

    def search(self, query: str) -> dict:
        query = clean_text(query, "Search query", maximum=512).casefold()
        models, skipped = self.models()
        if not query:
            result = self.list_contacts()
            result["contacts"].sort(key=lambda item: (item["fn"].casefold(), item["uid"]))
            return {"results": result["contacts"], "count": result["count"],
                    "skipped_unparsable": skipped}
        scored = []
        for model in models:
            names = [model["fn"], *model["nicknames"],
                     f"{model['n']['given']} {model['n']['family']}".strip()]
            fields = ((3, names), (2, [model["org"]]),
                      (1, [entry["value"] for entry in model["emails"]]))
            best = 0
            for weight, values in fields:
                for value in values:
                    folded = value.casefold()
                    if not folded:
                        continue
                    if folded.startswith(query) or any(
                            token.startswith(query) for token in folded.split()):
                        best = max(best, weight * 10 + 2)
                    elif query in folded:
                        best = max(best, weight * 10 + 1)
            if best:
                scored.append((best, model))
        scored.sort(key=lambda item: (-item[0], item[1]["fn"].casefold(), item[1]["uid"]))
        rows = self.summaries([model for _, model in scored])
        return {"results": rows, "count": len(rows), "skipped_unparsable": skipped}

    def save_new_card(self, card, uid: str) -> dict:
        bump_rev(card)
        data = card.serialize().encode("utf-8")
        if len(data) > MAX_CARD_BYTES:
            raise ContactError("contact_too_large", "The contact would exceed the 1 MiB limit; nothing was saved")
        atomic_write(self.path(uid), data)
        self.refresh_birthdays()
        return self.detail(uid)

    def create(self, fields: dict) -> dict:
        fields = validated_fields(fields)
        if not fields.get("fn", "").strip():
            derived = compose_fn(fields.get("n", {}))
            if not derived:
                raise ContactError("invalid_request", "A contact needs a name (fn or n.given/n.family)")
            fields["fn"] = derived
        uid = uuid.uuid4().hex
        card = vobject.vCard()
        card.add("uid").value = uid
        apply_fields(card, fields)
        return self.save_new_card(card, uid)

    def divert_to_conflict(self, uid: str, data: bytes, folder: Path | None = None) -> None:
        """Save the edit as <uid>.vcf.conflict-<stamp> and raise; the original stays untouched."""
        folder = folder or self.vdir
        stamp = datetime.now().strftime("%Y%m%d%H%M%S")
        conflict = folder / f"{uid}.vcf.conflict-{stamp}"
        counter = 0
        while conflict.exists():
            counter += 1
            conflict = folder / f"{uid}.vcf.conflict-{stamp}-{counter}"
        atomic_write(conflict, data)
        raise ContactError(
            "conflict",
            "The contact changed on disk since it was read; the edit was saved "
            "as a conflict copy instead of overwriting",
            uid=uid, conflict_file=conflict.name)

    def write_card(self, uid: str, card, expected=None) -> None:
        """Bulk write for the merge engine: bump REV, then write atomically.

        expected is the fingerprint the file had when the caller read it; if the
        file differs now, the write becomes a conflict copy. The caller refreshes
        birthdays.ics once at the end instead of once per card.
        """
        path = self.path(uid)
        bump_rev(card)
        data = card.serialize().encode("utf-8")
        if len(data) > MAX_CARD_BYTES:
            raise ContactError("contact_too_large",
                               "The contact would exceed the 1 MiB limit; nothing was saved", uid=uid)
        if expected is not None:
            try:
                current = fingerprint(path.stat())
            except FileNotFoundError:
                current = None
            if current != expected:
                self.divert_to_conflict(uid, data)
        atomic_write(path, data)

    def update(self, uid: str, fields: dict, expected=None) -> dict:
        fields = validated_fields(fields)
        return self.edit_card(uid, lambda card: apply_fields(card, fields), expected)

    def edit_card(self, uid: str, edit, expected=None) -> dict:
        """Read the card, let edit(card) change it surgically, bump REV and write it atomically."""
        path = self.path(uid)
        try:
            info = path.stat()
        except FileNotFoundError:
            raise ContactError("not_found", "The contact no longer exists; find it again", uid=uid) from None
        card = self.read_card(path)
        edit(card)
        bump_rev(card)
        data = card.serialize().encode("utf-8")
        if len(data) > MAX_CARD_BYTES:
            raise ContactError("contact_too_large", "The contact would exceed the 1 MiB limit; nothing was saved")
        if expected is not None and fingerprint(info) != expected:
            self.divert_to_conflict(uid, data)
        atomic_write(path, data)
        self.refresh_birthdays()
        return self.detail(uid)

    def add_photo(self, uid: str, path, expected=None) -> dict:
        """Append an embedded PHOTO (the file at `path`) to the card, through the same conflict-aware edit as every other
        change (REV bumps). The new photo is the last of `photos`."""
        data, kind = read_image_file(path)

        def edit(card):
            if len(card.contents.get("photo", [])) >= MAX_PHOTOS:
                raise ContactError("invalid_request", f"A contact can have at most {MAX_PHOTOS} photos")
            prop = card.add("photo")
            prop.encoding_param = "b"
            prop.params["ENCODING"] = ["b"]
            prop.params["TYPE"] = [kind.upper()]
            prop.value = data
        return self.edit_card(uid, edit, expected)

    def remove_photo(self, uid: str, index, expected=None) -> dict:
        """Remove the photo at `index` of the contact's `photos` list (embedded photos in card order)."""
        if type(index) is not int or index < 0:
            raise ContactError("invalid_request", "index must be the position in the contact's photos list")

        def edit(card):
            props = card.contents.get("photo", [])
            usable = [prop for prop in props if photo_data(prop) is not None]
            if index >= len(usable):
                raise ContactError("invalid_request", "The contact has no photo at that index")
            kept = [prop for prop in props if prop is not usable[index]]
            if kept:
                card.contents["photo"] = kept
            else:
                del card.contents["photo"]
        model = self.edit_card(uid, edit, expected)
        wanted = set(model.get("photos", []))
        for stale in photo_cache_files(uid):
            if str(stale) not in wanted:
                stale.unlink(missing_ok=True)
        return model

    def set_tier(self, uid: str, tier, expected=None) -> dict:
        tier_list = tiers()
        return self.edit_card(uid, lambda card: set_card_tier(card, tier, tier_list), expected)

    def set_kind(self, uid: str, kind, expected=None) -> dict:
        tier_list = tiers()
        return self.edit_card(uid, lambda card: set_card_kind(card, kind, tier_list), expected)

    def relocate(self, uid: str, source: Path, target: Path, edit, expected=None, card=None, fp=None) -> None:
        """Move one card between the contacts and archive collections.

        The edited card (REV bumped) is written to the target first and the source removed after, so a
        crash leaves a duplicate, never a loss. A card that changed on disk since it was read (against
        expected, or the fingerprint fp of the copy in `card`) becomes a conflict copy in the source
        folder and nothing moves. An existing card with the same uid in the target is never overwritten.
        """
        if not isinstance(uid, str) or not UID_PATTERN.fullmatch(uid):
            raise ContactError("invalid_request", "uid must be a contact identifier returned by list or search")
        origin, destination = source / f"{uid}.vcf", target / f"{uid}.vcf"
        if origin.is_symlink():
            raise ContactError("invalid_request", "Symbolic-link contacts are not moved automatically")
        if card is None:
            try:
                fp = fingerprint(origin.stat())
            except FileNotFoundError:
                raise ContactError("not_found", "The contact no longer exists; find it again", uid=uid) from None
            card = self.read_card(origin)
        edit(card)
        bump_rev(card)
        data = card.serialize().encode("utf-8")
        if len(data) > MAX_CARD_BYTES:
            raise ContactError("contact_too_large", "The contact would exceed the 1 MiB limit; nothing was moved")
        if expected is not None and fp != expected:
            self.divert_to_conflict(uid, data, source)
        if destination.exists():
            raise ContactError("conflict", "A contact with this id already exists at the destination; nothing was moved",
                               uid=uid)
        atomic_write(destination, data)
        try:
            changed = fingerprint(origin.stat()) != fp
        except FileNotFoundError:
            changed = True
        if changed:
            destination.unlink(missing_ok=True)
            self.divert_to_conflict(uid, data, source)
        origin.unlink()

    def archive(self, uid: str, reason: str, expected=None, card=None, fp=None) -> dict:
        """Move a contact to the archive with X-GOOSE-ARCHIVED:<date>;reason=<reason> (CONTACTS-HUB.md 9.1)."""
        if reason not in ARCHIVE_REASONS:
            raise ContactError("invalid_request", f"reason must be one of: {', '.join(ARCHIVE_REASONS)}")
        day = date.today().isoformat()
        self.relocate(uid, self.vdir, self.archive_dir, lambda c: mark_archived(c, reason, day),
                      expected, card, fp)
        self.refresh_birthdays()
        return {"archived": True, "uid": uid, "reason": reason, "date": day}

    def restore(self, uid: str, expected=None) -> dict:
        """Move an archived contact back; its X-GOOSE-ARCHIVED line is removed."""
        self.relocate(uid, self.archive_dir, self.vdir, clear_archived, expected)
        self.refresh_birthdays()
        return {"restored": True, "uid": uid, "contact": self.detail(uid)}

    def delete(self, uid: str, archived: bool = False) -> dict:
        path = self.path(uid, archived)
        try:
            path.unlink()
        except FileNotFoundError:
            raise ContactError("not_found", "The contact no longer exists; find it again", uid=uid) from None
        self.refresh_birthdays()
        return {"deleted": True, "uid": uid}

    def import_vcf(self, source: str) -> dict:
        source_path = Path(source).expanduser()
        try:
            with source_path.open("rb") as stream:
                data = stream.read(MAX_IMPORT_BYTES + 1)
        except FileNotFoundError:
            raise ContactError("not_found", f"Import file not found: {source}") from None
        except OSError as exc:
            raise ContactError("io_error", f"Could not read the import file: {exc}") from exc
        if len(data) > MAX_IMPORT_BYTES:
            raise ContactError("invalid_request", "The import file exceeds the 8 MiB limit")
        try:
            components = list(vobject.readComponents(data.decode("utf-8-sig")))
        except Exception as exc:
            raise ContactError("parse_error", f"Could not parse the import file: {exc}") from exc
        cards = [component for component in components if component.name == "VCARD"]
        if not cards:
            raise ContactError("parse_error", "The import file contains no vCards")
        imported = []
        for card in cards:
            prop = card.contents.get("uid")
            candidate = str(prop[0].value) if prop else ""
            if not UID_PATTERN.fullmatch(candidate) or (self.vdir / f"{candidate}.vcf").exists():
                candidate = uuid.uuid4().hex
                clear_properties(card, "uid")
                card.add("uid").value = candidate
            if not card.contents.get("fn"):
                raise ContactError("parse_error",
                                   "An imported vCard has no FN property; import aborted",
                                   imported_so_far=imported)
            bump_rev(card)
            atomic_write(self.path(candidate), card.serialize().encode("utf-8"))
            imported.append(candidate)
        self.refresh_birthdays()
        return {"imported": len(imported), "uids": imported}

    def export_vcf(self, uid: str | None) -> dict:
        if uid is not None:
            path = self.path(uid)
            try:
                text = path.read_text(encoding="utf-8")
            except FileNotFoundError:
                raise ContactError("not_found", "The contact no longer exists; find it again", uid=uid) from None
            return {"uid": uid, "vcf": text}
        models, skipped = self.models()
        if not models:
            raise ContactError("not_found", "There are no contacts to export")
        chunks = []
        for model in models:
            text = (self.vdir / f"{model['uid']}.vcf").read_text(encoding="utf-8")
            chunks.append(text if text.endswith("\n") else text + "\r\n")
        stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
        target = self.data / f"goose-contacts-export-{stamp}.vcf"
        atomic_write(target, "".join(chunks).encode("utf-8"))
        return {"path": str(target), "count": len(chunks), "skipped_unparsable": skipped}

    def birthdays(self) -> dict:
        models, skipped = self.models()
        entries = []
        for model in models:
            parts = birthday_parts(model)
            if parts:
                year, month, day = parts
                entries.append({"uid": model["uid"], "fn": model["fn"],
                                "month": month, "day": day,
                                "year": None if model["birthday"].startswith("--") else year})
        entries.sort(key=lambda item: (item["month"], item["day"], item["fn"].casefold()))
        return {"birthdays": entries, "count": len(entries), "ics": str(self.birthdays_ics),
                "skipped_unparsable": skipped}

    def refresh_birthdays(self) -> None:
        """Regenerate birthdays.ics, Ember's "People dates" layer, from the vdir (spec §7, CONTACTS-HUB.md 13.1).
        Runs on every save."""
        import peopledates
        models, _ = self.models()
        atomic_write(self.birthdays_ics, peopledates.render(models, ics_escape, ics_fold).encode("utf-8"))

    def stats(self) -> dict:
        models, skipped = self.models()
        size = 0
        try:
            for path in self.vdir.glob("*.vcf"):
                if path.is_file():
                    size += path.stat().st_size
        except OSError:
            pass
        return {"contacts": len(models), "archived": len(list(self.archive_dir.glob("*.vcf"))),
                "skipped_unparsable": skipped,
                "with_birthday": sum(1 for model in models if model["birthday"]),
                "vdir": str(self.vdir), "bytes": size,
                "birthdays_ics": str(self.birthdays_ics)}


def full_contact(model: dict, store=None) -> dict:
    """A contact for the UI: the card model plus its `profile` block (Known meter, derived values, resolved relations,
    pending suggestions; profiles.py)."""
    import profiles
    model["profile"] = profiles.view(store or Store(), model)
    return model


def dispatch(request: dict) -> dict:
    if not isinstance(request, dict):
        raise ContactError("invalid_request", "Request must be a JSON object")
    operation = request.get("op")
    store = Store()
    if operation == "list":
        return store.list_contacts()
    if operation == "search":
        return store.search(request.get("query", ""))
    if operation == "get":
        return {"contact": full_contact(store.detail(request.get("uid"), bool(request.get("archived"))), store)}
    if operation == "create":
        return {"contact": full_contact(store.create(request.get("fields")), store)}
    if operation == "update":
        return {"contact": full_contact(store.update(request.get("uid"), request.get("fields"),
                                                     request.get("expected")), store)}
    if operation == "delete":
        return store.delete(request.get("uid"), bool(request.get("archived")))
    if operation == "photo-add":
        return {"contact": full_contact(store.add_photo(request.get("uid"), request.get("path"), request.get("expected")), store)}
    if operation == "photo-remove":
        return {"contact": full_contact(store.remove_photo(request.get("uid"), request.get("index"), request.get("expected")), store)}
    if operation == "custom-templates":
        return {"templates": custom_templates()}
    if operation == "custom-template-save":
        return save_custom_template(request.get("template"))
    if operation == "custom-template-delete":
        return delete_custom_template(request.get("name"))
    if operation == "set-tier":
        return {"contact": full_contact(store.set_tier(request.get("uid"), request.get("tier"), request.get("expected")), store)}
    if operation == "set-kind":
        return {"contact": full_contact(store.set_kind(request.get("uid"), request.get("kind"), request.get("expected")), store)}
    if operation == "archive":
        return store.archive(request.get("uid"), request.get("reason", "dont-know"), request.get("expected"))
    if operation == "restore":
        return store.restore(request.get("uid"), request.get("expected"))
    if operation == "archive-list":
        return store.archive_list()
    if operation == "tiers":
        return {"tiers": tiers(), "unsaved_window_days": unsaved_window_days(),
                "sweep_recent_days": sweep_recent_days(), "sweep_default_rule": sweep_default_rule()}
    if operation in ("names-scan", "names", "names-apply"):
        import names
        if operation == "names-scan":
            return names.scan_names(store, request.get("limit"))
        if operation == "names":
            return names.list_pending(store)
        return names.apply(store, {key: value for key, value in request.items() if key not in ("op", "id")})
    if operation == "profile-schema":
        return profile_schema.public_schema()
    if operation in ("profile-scan", "profile-suggestions", "profile-apply"):
        import profiles
        if operation == "profile-scan":
            return profiles.scan(store)
        if operation == "profile-suggestions":
            return profiles.list_suggestions(store, request.get("uid"))
        return profiles.apply(store, {key: value for key, value in request.items() if key not in ("op", "id")})
    if operation in ("timeline", "graph", "world-map"):
        if operation == "world-map":
            import worldmap
            return worldmap.view()
        if operation == "timeline":
            import timeline
            return timeline.for_uid(store, request.get("uid"), request.get("gap"), bool(request.get("archived")))
        import relgraph
        return relgraph.for_uid(store, request.get("uid"), bool(request.get("archived")))
    if operation in ("capture", "capture-edit", "capture-undo", "dictation"):
        import capture
        body = {key: value for key, value in request.items() if key not in ("op", "id")}
        if operation == "capture":
            return capture.capture(store, body)
        if operation == "capture-edit":
            return capture.edit(store, body)
        if operation == "capture-undo":
            return capture.undo(store, body)
        return capture.dictation(body)
    if operation == "forget":
        import forget
        return forget.forget(store, request)
    if operation == "dupes-scan":
        import dupes
        return dupes.scan(store, request.get("limit"))
    if operation in ("classify", "triage", "triage-apply", "bulk-apply"):
        import triage
        if operation == "classify":
            return triage.classify(store, request.get("limit"))
        if operation == "triage":
            return triage.list_pending(store)
        if operation == "bulk-apply":
            return triage.bulk_apply(store, {key: value for key, value in request.items() if key not in ("op", "id")})
        return triage.apply(store, {key: value for key, value in request.items() if key not in ("op", "id")})
    if operation in ("merge-manual", "merge-undo", "merge-journal"):
        import merge
        if operation == "merge-manual":
            return merge.manual_merge(store, request)
        if operation == "merge-undo":
            return merge.undo_merge(store, request.get("id"))
        return merge.merge_journal(request.get("uid"))
    if operation == "import-vcf":
        return store.import_vcf(request.get("path"))
    if operation == "export-vcf":
        return store.export_vcf(request.get("uid"))
    if operation == "birthdays":
        store.refresh_birthdays()
        return store.birthdays()
    if operation == "stats":
        return store.stats()
    if operation == "enrich":
        import enrichers
        return enrichers.run(store, request.get("source", "all"), request.get("file"))
    if operation in ("stage", "review", "apply"):
        import merge
        if operation == "stage":
            return merge.stage(store, request.get("source"), request.get("paths"))
        if operation == "review":
            return merge.review(store)
        return merge.apply(store, {key: value for key, value in request.items()
                                   if key not in ("op", "id")})
    if operation == "extract":
        import extract
        return extract.extract(store, request.get("what", "all"))
    if operation in ("facts", "facts-apply"):
        import facts
        if operation == "facts":
            return facts.list_pending(store)
        return facts.apply(store, {key: value for key, value in request.items() if key not in ("op", "id")})
    if operation == "activity":
        import activity
        return activity.for_contact(store, request.get("uid"))
    if operation == "card":
        import card
        return card.for_contact(store, request.get("uid"))
    if operation == "get-ui-state":
        return get_ui_state()
    if operation == "set-ui-state":
        return set_ui_state(request.get("state"))
    raise ContactError("invalid_request",
                       "Supported operations: list, search, get, create, update, delete, "
                       "import-vcf, export-vcf, birthdays, stats, stage, review, apply, enrich, "
                       "extract, facts, facts-apply, activity, set-tier, set-kind, archive, restore, "
                       "archive-list, tiers, classify, triage, triage-apply, bulk-apply, names-scan, names, names-apply, "
                       "dupes-scan, forget, merge-manual, merge-undo, merge-journal, profile-schema, profile-scan, "
                       "profile-suggestions, profile-apply, capture, capture-edit, capture-undo, dictation, photo-add, photo-remove, custom-templates, custom-template-save, "
                       "custom-template-delete, timeline, graph, world-map, get-ui-state, set-ui-state")


def handle(request) -> dict:
    try:
        result = {"ok": True, **dispatch(request)}
    except ContactError as exc:
        return error_result(exc)
    except OSError as exc:
        return error_result(ContactError("io_error", f"Contacts storage error: {exc}"))
    if len(json.dumps(result, ensure_ascii=False).encode("utf-8")) > MAX_RESPONSE:
        return error_result(ContactError("output_limit", "The response exceeds the 2 MiB limit"))
    return result


def serve() -> None:
    for line in sys.stdin:
        identifier = None
        try:
            request = json.loads(line)
            if isinstance(request, dict):
                identifier = request.get("id")
            response = {"id": identifier, **handle(request)}
        except Exception as error:
            if not isinstance(error, (ValueError, json.JSONDecodeError)):
                traceback.print_exc(file=sys.stderr)
            response = {"id": identifier, "ok": False,
                        "error": {"code": "invalid_request", "message": str(error)}}
        print(json.dumps(response, ensure_ascii=False, separators=(",", ":")), flush=True)


def parse_json_fields(argument: str, label: str) -> dict:
    if len(argument.encode("utf-8")) > MAX_REQUEST:
        raise ContactError("invalid_request", f"The {label} JSON exceeds the 512 KiB request limit")
    try:
        value = json.loads(argument)
    except ValueError as exc:
        raise ContactError("invalid_request", f"The {label} JSON is invalid: {exc}") from exc
    if not isinstance(value, dict):
        raise ContactError("invalid_request", f"The {label} JSON must be an object")
    return value


def ui_not_installed() -> dict:
    return {"ok": False, "error": {
        "code": "ui_not_installed",
        "message": "The GoOSe Contacts QML interface is not installed yet (phase 2). "
                   "Use the desktop-contacts CLI subcommands."}}


def launch_gui(new_contact: bool = False, open_uid: str | None = None, prefill: dict | None = None) -> dict:
    """Focus the running QML shell, or start it (desktop-calendar pattern).

    open_uid shows that profile (IPC openContact; a started app gets GOOSE_CONTACTS_OPEN). prefill opens the editor on a new
    contact with those fields (IPC newContactPrefilled with the JSON; GOOSE_CONTACTS_PREFILL). Neither saves anything."""
    shell = Path(__file__).resolve().parent / "shell.qml"
    if not shell.is_file():
        return ui_not_installed()
    quickshell = shutil.which("quickshell")
    if quickshell is None:
        return {"ok": False, "error": {
            "code": "ui_unavailable",
            "message": "quickshell is not installed; the contacts interface cannot start."}}
    action = "newContact" if new_contact else "show"
    arguments: list = []
    if open_uid is not None:
        action, arguments = "openContact", [open_uid]
    elif prefill is not None:
        action, arguments = "newContactPrefilled", [json.dumps(prefill, ensure_ascii=False, separators=(",", ":"))]
    try:
        focused = subprocess.run(
            [quickshell, "ipc", "--path", str(shell), "call", "contacts", action, *arguments],
            capture_output=True, timeout=5)
        if focused.returncode == 0:
            return {"ok": True, "gui": "focused", "action": action}
    except (OSError, subprocess.SubprocessError):
        pass
    env = dict(os.environ)
    if new_contact:
        env["GOOSE_CONTACTS_NEW"] = "1"
    if open_uid is not None:
        env["GOOSE_CONTACTS_OPEN"] = open_uid
    if prefill is not None:
        env["GOOSE_CONTACTS_PREFILL"] = json.dumps(prefill, ensure_ascii=False, separators=(",", ":"))
    try:
        launched = subprocess.run(
            [quickshell, "--no-duplicate", "--daemonize", "--path", str(shell)],
            capture_output=True, timeout=15, env=env)
    except (OSError, subprocess.SubprocessError) as exc:
        return {"ok": False, "error": {
            "code": "ui_unavailable",
            "message": f"The contacts interface could not start: {exc}"}}
    if launched.returncode != 0:
        detail = launched.stderr.decode("utf-8", "replace").strip()[:400]
        return {"ok": False, "error": {
            "code": "ui_unavailable",
            "message": f"The contacts interface failed to start. {detail}".strip()}}
    return {"ok": True, "gui": "launched", "action": action}


def open_in_gui(uid: str) -> dict:
    """desktop-contacts open: a merged-away id is followed to the contact that absorbed it here; an unknown id still opens
    the app, which shows a short "not found" line."""
    if not isinstance(uid, str) or not UID_PATTERN.fullmatch(uid):
        return error_result(ContactError("invalid_request", "uid must be a contact identifier returned by list or search"))
    target, redirected = uid, None
    try:
        import card
        target, redirected = card.resolve_uid(Store(), uid)
    except (ContactError, OSError):
        pass
    result = launch_gui(open_uid=target)
    if result.get("ok"):
        result["uid"] = target
        if redirected:
            result["redirected_from"] = redirected
    return result


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(
        prog="desktop-contacts",
        description="GoOSe Contacts — JSON CLI over the vdir contacts store.")
    commands = parser.add_subparsers(dest="command")
    commands.add_parser("list", help="List all contacts")
    search = commands.add_parser("search", help="Search name, nickname, email and organization")
    search.add_argument("query")
    get = commands.add_parser("get", help="Show one contact as JSON, including the raw vCard")
    get.add_argument("uid")
    new = commands.add_parser("new", help="Create a contact from a JSON object")
    new.add_argument("--json", required=True, metavar="JSON")
    edit = commands.add_parser("edit", help="Edit a contact with a JSON object of changed fields")
    edit.add_argument("uid")
    edit.add_argument("--json", required=True, metavar="JSON")
    delete = commands.add_parser("delete", help="Delete a contact")
    delete.add_argument("uid")
    import_cmd = commands.add_parser("import", help="Import a .vcf file (multi-contact files are split)")
    import_cmd.add_argument("path")
    export = commands.add_parser("export", help="Export one contact, or all to a .vcf file")
    export.add_argument("uid", nargs="?")
    commands.add_parser("birthdays", help="List birthdays and regenerate birthdays.ics")
    commands.add_parser("stats", help="Show store statistics")
    stage_cmd = commands.add_parser(
        "stage", help="Stage .vcf files from a source for review (nothing enters the vdir)")
    stage_cmd.add_argument("--source", required=True, choices=MERGE_SOURCES, metavar="SOURCE",
                           help="google, phone, sim, other, gaggle, mail or phonelog")
    stage_cmd.add_argument("paths", nargs="+", metavar="PATH", help=".vcf files or directories of them")
    commands.add_parser("review", help="Propose merges, updates and new contacts over staged cards and the vdir")
    apply_cmd = commands.add_parser("apply", help="Apply review decisions (snapshots the vdir first)")
    apply_cmd.add_argument("--json", required=True, metavar="JSON",
                           help='{"merge":[ids],"reject":[ids],"import":[ids]|"all","update":[ids],"archive":[ids]}')
    enrich_cmd = commands.add_parser(
        "enrich", help="Propose details from Gaggle, Mailgoose and the phone's call log and SMS")
    enrich_cmd.add_argument("--source", default="all", choices=("gaggle", "mail", "phonelog", "all"))
    enrich_cmd.add_argument("--file", metavar="XML", help="SMS Backup & Restore export (phonelog)")
    extract_cmd = commands.add_parser(
        "extract", help="Read signatures and conversations with Haiku (capped calls) and propose details/facts")
    extract_cmd.add_argument("--what", choices=("signatures", "facts", "all"), default="all")
    commands.add_parser("facts", help="List pending facts from conversations, grouped by contact")
    facts_apply_cmd = commands.add_parser("facts-apply", help="Accept or reject pending facts")
    facts_apply_cmd.add_argument("--json", required=True, metavar="JSON", help='{"accept":[ids],"reject":[ids]}')
    tier_cmd = commands.add_parser("set-tier", help="Set a contact's acquaintance tier (slug), or none to clear it")
    tier_cmd.add_argument("uid")
    tier_cmd.add_argument("tier", help="a tier slug from `tiers`, or none")
    kind_cmd = commands.add_parser("set-kind", help="Mark a contact as a person or a business")
    kind_cmd.add_argument("uid")
    kind_cmd.add_argument("kind", choices=CARD_KINDS)
    archive_cmd = commands.add_parser("archive", help="Move a contact to the archive")
    archive_cmd.add_argument("uid")
    archive_cmd.add_argument("--reason", default="dont-know", choices=ARCHIVE_REASONS)
    restore_cmd = commands.add_parser("restore", help="Move an archived contact back")
    restore_cmd.add_argument("uid")
    commands.add_parser("archive-list", help="List the archived contacts")
    commands.add_parser("tiers", help="List the acquaintance tiers and the unsaved-number window")
    classify_cmd = commands.add_parser(
        "classify", help="Suggest tier, kind and name fixes with Haiku (capped calls); re-runnable")
    classify_cmd.add_argument("--limit", type=int, metavar="N", help="classify at most N contacts with the model")
    commands.add_parser("triage", help="List pending classification suggestions, clearest first")
    triage_apply_cmd = commands.add_parser("triage-apply", help="Apply triage decisions (snapshots first)")
    triage_apply_cmd.add_argument("--json", required=True, metavar="JSON",
                                  help='{"items":[{"uid","tier","kind","name":{"fn","given","family"},'
                                       '"note_add","archive":reason}]}')
    bulk_apply_cmd = commands.add_parser("bulk-apply", help="Apply many tier/kind/archive choices at once (one snapshot)")
    bulk_apply_cmd.add_argument("--json", required=True, metavar="JSON",
                                help='{"items":[{"uid","tier":slug|null,"kind","archive":reason}],"restore":[uid]}')
    names_scan_cmd = commands.add_parser(
        "names-scan", help="Find names that break 'Given Family' and propose fixes with Haiku (capped calls); re-runnable")
    names_scan_cmd.add_argument("--limit", type=int, metavar="N", help="ask the model about at most N contacts")
    commands.add_parser("names", help="List pending name proposals with their evidence")
    names_apply_cmd = commands.add_parser("names-apply", help="Apply name decisions (snapshots first)")
    names_apply_cmd.add_argument("--json", required=True, metavar="JSON",
                                 help='{"items":[{"uid","given","family","fn","note_add"}|{"uid","skip":true}]}')
    dupes_scan_cmd = commands.add_parser(
        "dupes-scan", help="Find people saved several times under different names and unwanted entries "
                           "(heuristics, then capped Haiku verdicts); re-runnable, review shows the result")
    dupes_scan_cmd.add_argument("--limit", type=int, metavar="N", help="ask the model about at most N groups or cards")
    commands.add_parser("profile-scan", help="Suggest countries (mobile numbers, addresses) and known-since dates "
                                             "(earliest activity) for every person; no model call, re-runnable")
    profile_sugg_cmd = commands.add_parser("profile-suggestions", help="List pending profile suggestions (one contact, or all by contact)")
    profile_sugg_cmd.add_argument("uid", nargs="?")
    profile_apply_cmd = commands.add_parser("profile-apply", help="Accept or dismiss profile suggestions (snapshots first)")
    profile_apply_cmd.add_argument("--json", required=True, metavar="JSON", help='{"items":[{"id":"p12","accept":true},{"id":"f3","dismiss":true}]}')
    capture_cmd = commands.add_parser("capture", help="Turn what you know about a person into profile suggestions with Haiku (capped call)")
    capture_cmd.add_argument("--json", required=True, metavar="JSON", help='{"uid":"...","text":"Ana\'s daughter Maria started school in Cluj"}')
    capture_undo_cmd = commands.add_parser("capture-undo", help="Put back what the accepted chips of one capture changed (snapshots first)")
    capture_undo_cmd.add_argument("capture_id")
    photo_add_cmd = commands.add_parser("photo-add", help="Add an image file (jpeg, png, gif, webp, bmp; at most 2 MiB) as a photo")
    photo_add_cmd.add_argument("uid")
    photo_add_cmd.add_argument("path")
    photo_add_cmd.add_argument("--expected", metavar="JSON", help='the expected object returned by get: {"mtime_us":N,"size":N}')
    photo_remove_cmd = commands.add_parser("photo-remove", help="Remove the photo at an index of the contact's photos list")
    photo_remove_cmd.add_argument("uid")
    photo_remove_cmd.add_argument("index", type=int)
    photo_remove_cmd.add_argument("--expected", metavar="JSON", help='the expected object returned by get: {"mtime_us":N,"size":N}')
    commands.add_parser("custom-templates", help="List the custom field templates")
    template_save_cmd = commands.add_parser("custom-template-save", help="Add or replace a custom field template")
    template_save_cmd.add_argument("--json", required=True, metavar="JSON", help='{"template":{"name","type","options"?,"placeholder"?}}')
    template_delete_cmd = commands.add_parser("custom-template-delete", help="Delete a custom field template by name")
    template_delete_cmd.add_argument("name")
    forget_cmd = commands.add_parser(
        "forget", help="Delete contacts and never suggest them again (snapshots first; stores one-way fingerprints)")
    forget_cmd.add_argument("uids", nargs="+", metavar="UID")
    merge_manual_cmd = commands.add_parser("merge-manual", help="Merge chosen contacts into one (snapshots first, undoable)")
    merge_manual_cmd.add_argument("--json", required=True, metavar="JSON",
                                  help='{"uids":[uid,uid],"name":{"given","middle","family","fn"},"tier":slug|null,"kind"}')
    merge_undo_cmd = commands.add_parser("merge-undo", help="Take back a merge from the merge journal")
    merge_undo_cmd.add_argument("id")
    merge_journal_cmd = commands.add_parser("merge-journal", help="List the merges that can be undone")
    merge_journal_cmd.add_argument("uid", nargs="?", help="only merges whose surviving contact is this uid")
    gui_cmd = commands.add_parser("gui", help="Open the QML interface (default when no command is given)")
    gui_cmd.add_argument("--new", action="store_true", help="Open straight into a new contact")
    open_cmd = commands.add_parser("open", help="Show a contact's profile in the app (focuses it, or starts it on that profile)")
    open_cmd.add_argument("uid")
    new_ui_cmd = commands.add_parser("new-ui", help="Open the editor on a new contact, prefilled; nothing is saved until you save")
    new_ui_cmd.add_argument("--fn", default=None, help="Full name (a business's name)")
    new_ui_cmd.add_argument("--email", default=None)
    new_ui_cmd.add_argument("--phone", default=None)
    new_ui_cmd.add_argument("--kind", choices=CARD_KINDS, default=None)
    arguments = parser.parse_args(argv)

    if arguments.command == "open":
        result = open_in_gui(arguments.uid)
        print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))
        return 0 if result.get("ok") else 1
    if arguments.command == "new-ui":
        prefill = {key: value.strip() for key, value in
                   (("fn", arguments.fn), ("email", arguments.email), ("phone", arguments.phone), ("kind", arguments.kind))
                   if value is not None and value.strip()}
        result = launch_gui(prefill=prefill)
        print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))
        return 0 if result.get("ok") else 1
    if arguments.command in (None, "gui"):
        result = launch_gui(new_contact=bool(getattr(arguments, "new", False)))
        print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))
        return 0 if result.get("ok") else 1
    try:
        if arguments.command == "list":
            request = {"op": "list"}
        elif arguments.command == "search":
            request = {"op": "search", "query": arguments.query}
        elif arguments.command == "get":
            request = {"op": "get", "uid": arguments.uid}
        elif arguments.command == "new":
            request = {"op": "create", "fields": parse_json_fields(arguments.json, "new")}
        elif arguments.command == "edit":
            fields = parse_json_fields(arguments.json, "edit")
            expected = fields.pop("expected", None)
            if expected is not None:
                if (not isinstance(expected, dict) or set(expected) != {"mtime_us", "size"}
                        or type(expected["mtime_us"]) is not int or type(expected["size"]) is not int):
                    raise ContactError("invalid_request",
                                       "expected must be the expected object returned by get")
            request = {"op": "update", "uid": arguments.uid, "fields": fields, "expected": expected}
        elif arguments.command == "delete":
            request = {"op": "delete", "uid": arguments.uid}
        elif arguments.command == "import":
            request = {"op": "import-vcf", "path": arguments.path}
        elif arguments.command == "export":
            request = {"op": "export-vcf", "uid": arguments.uid}
        elif arguments.command == "stage":
            request = {"op": "stage", "source": arguments.source, "paths": arguments.paths}
        elif arguments.command == "review":
            request = {"op": "review"}
        elif arguments.command == "apply":
            request = {**parse_json_fields(arguments.json, "apply"), "op": "apply"}
        elif arguments.command == "enrich":
            request = {"op": "enrich", "source": arguments.source, "file": arguments.file}
        elif arguments.command == "extract":
            request = {"op": "extract", "what": arguments.what}
        elif arguments.command == "facts":
            request = {"op": "facts"}
        elif arguments.command == "facts-apply":
            request = {**parse_json_fields(arguments.json, "facts-apply"), "op": "facts-apply"}
        elif arguments.command == "set-tier":
            request = {"op": "set-tier", "uid": arguments.uid,
                       "tier": None if arguments.tier.casefold() in ("none", "") else arguments.tier}
        elif arguments.command == "set-kind":
            request = {"op": "set-kind", "uid": arguments.uid, "kind": arguments.kind}
        elif arguments.command == "archive":
            request = {"op": "archive", "uid": arguments.uid, "reason": arguments.reason}
        elif arguments.command == "restore":
            request = {"op": "restore", "uid": arguments.uid}
        elif arguments.command == "archive-list":
            request = {"op": "archive-list"}
        elif arguments.command == "tiers":
            request = {"op": "tiers"}
        elif arguments.command == "classify":
            request = {"op": "classify", "limit": arguments.limit}
        elif arguments.command == "triage":
            request = {"op": "triage"}
        elif arguments.command == "triage-apply":
            request = {**parse_json_fields(arguments.json, "triage-apply"), "op": "triage-apply"}
        elif arguments.command == "bulk-apply":
            request = {**parse_json_fields(arguments.json, "bulk-apply"), "op": "bulk-apply"}
        elif arguments.command == "names-scan":
            request = {"op": "names-scan", "limit": arguments.limit}
        elif arguments.command == "dupes-scan":
            request = {"op": "dupes-scan", "limit": arguments.limit}
        elif arguments.command == "names":
            request = {"op": "names"}
        elif arguments.command == "names-apply":
            request = {**parse_json_fields(arguments.json, "names-apply"), "op": "names-apply"}
        elif arguments.command == "profile-scan":
            request = {"op": "profile-scan"}
        elif arguments.command == "profile-suggestions":
            request = {"op": "profile-suggestions", "uid": arguments.uid}
        elif arguments.command == "profile-apply":
            request = {**parse_json_fields(arguments.json, "profile-apply"), "op": "profile-apply"}
        elif arguments.command == "capture":
            request = {**parse_json_fields(arguments.json, "capture"), "op": "capture"}
        elif arguments.command == "capture-undo":
            request = {"op": "capture-undo", "capture_id": arguments.capture_id}
        elif arguments.command in ("photo-add", "photo-remove"):
            expected = parse_json_fields(arguments.expected, "expected") if arguments.expected else None
            if expected is not None and (set(expected) != {"mtime_us", "size"} or type(expected["mtime_us"]) is not int
                                         or type(expected["size"]) is not int):
                raise ContactError("invalid_request", "expected must be the expected object returned by get")
            if arguments.command == "photo-add":
                request = {"op": "photo-add", "uid": arguments.uid, "path": arguments.path, "expected": expected}
            else:
                request = {"op": "photo-remove", "uid": arguments.uid, "index": arguments.index, "expected": expected}
        elif arguments.command == "custom-templates":
            request = {"op": "custom-templates"}
        elif arguments.command == "custom-template-save":
            request = {"op": "custom-template-save", "template": parse_json_fields(arguments.json, "custom-template-save").get("template")}
        elif arguments.command == "custom-template-delete":
            request = {"op": "custom-template-delete", "name": arguments.name}
        elif arguments.command == "forget":
            request = {"op": "forget", "uids": arguments.uids}
        elif arguments.command == "merge-manual":
            request = {**parse_json_fields(arguments.json, "merge-manual"), "op": "merge-manual"}
        elif arguments.command == "merge-undo":
            request = {"op": "merge-undo", "id": arguments.id}
        elif arguments.command == "merge-journal":
            request = {"op": "merge-journal", "uid": arguments.uid}
        elif arguments.command == "birthdays":
            request = {"op": "birthdays"}
        else:
            request = {"op": "stats"}
        result = handle(request)
    except ContactError as exc:
        result = error_result(exc)
    print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))
    return 0 if result.get("ok") else 1


if __name__ == "__main__":
    sys.modules.setdefault("backend", sys.modules["__main__"])  # merge.py imports backend
    if "--serve" in sys.argv[1:]:
        serve()
    else:
        raise SystemExit(main())
