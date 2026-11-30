"""Import -> review -> apply merge engine for GoOSe Contacts.

Staged cards live outside the vdir (<data>/staging/<batch>/), so a sync tool never
sees them. `review` proposes groups over the staged cards and the live vdir;
`apply` snapshots the vdir, then writes through Store.write_card (atomic,
conflict-aware). Merges are surgical vobject edits that never drop properties
this module does not understand (CONTACTS.md §2 write rule 1).
"""

from __future__ import annotations

from collections import defaultdict
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import quopri
import re
import secrets
import shutil
import tarfile
import tempfile
import unicodedata
import uuid

import vobject
from vobject.base import ContentLine

import backend
from backend import (ContactError, MAX_CARD_BYTES, atomic_write, card_model, clear_properties,
                     fingerprint, state_dir, text_of)
import activity
import forget
import phones
import profile_schema
import titles
import triage

SOURCES = backend.MERGE_SOURCES
SOURCE_RANK = {"google": 0, "phone": 1, "sim": 2}
KINDS = ("exact", "likely", "check", "maybe", "update", "new")
# CONTACTS-HUB.md §8.2: cards from the user's own channels only ever attach to a live card or stand alone.
ENRICH_SOURCES = ("gaggle", "mail", "phonelog")
# CONTACTS-HUB.md 9.8: fuzzy duplicates from dupes.py and unwanted entries. Like enrich and unsaved, their counts are
# absent when empty, so the six classic counts keep their shape.
SIMILAR_KINDS = ("similar", "similar-unsure")
EXTRA_KINDS = (*SIMILAR_KINDS, "unwanted")
MERGE_KINDS = {"exact", "likely", "check", "maybe", *SIMILAR_KINDS}
ORDER = ("exact", "likely", "check", "similar", "similar-unsure", "maybe", "update", "enrich", "new", "unsaved", "unwanted")
LONE_KINDS = ("new", "unsaved")
MAX_STAGE_FILE = 64 * 1024 * 1024
MAX_SNAPSHOTS = 10
MAX_JOURNAL = 50   # CONTACTS-HUB.md 9.9: the newest merge-journal entries kept
MAX_MANUAL_MEMBERS = 20
MAX_NICKNAMES = 16
MAX_IDS = 5000
NOTE_PREVIEW = 160
MERGED_NOTE_PREVIEW = 2000

CARD_BLOCK = re.compile(r"^BEGIN:VCARD[ \t]*$.*?^END:VCARD[ \t]*$", re.I | re.M | re.S)
DERIVED_NAME = re.compile(r"[\d\s+().-]+\Z")
# Properties the merge handles itself; everything else is carried over verbatim.
HANDLED = {"version", "uid", "rev", "prodid", "fn", "n", "nickname", "tel", "email", "adr",
           "bday", "org", "title", "url", "note", "photo",
           "x-goose-source", "x-goose-origin", "x-goose-merged-uid", "x-goose-relevant",
           "x-goose-tier", "x-goose-kind", "x-goose-archived",
           # CONTACTS-HUB.md 10: the profile fields are merged by merge_members (union / fill / earliest), not carried verbatim
           *profile_schema.STORED_PROPS}
TELEGRAM_URL = re.compile(r"(?:https?://)?(?:t\.me|telegram\.me)/@?([A-Za-z0-9_]{1,64})", re.I)


# --- reading source files -------------------------------------------------------

def decode_text(data: bytes) -> str:
    try:
        return data.decode("utf-8-sig")
    except UnicodeDecodeError:
        return data.decode("cp1252", errors="replace")


def split_line(line: str):
    """(head, value) split at the first colon outside double quotes, or None."""
    quoted = False
    for index, character in enumerate(line):
        if character == '"':
            quoted = not quoted
        elif character == ":" and not quoted:
            return line[:index], line[index + 1:]
    return None


def unfold(block: str) -> list:
    """Logical lines: quoted-printable soft breaks first (2.1), then ordinary folding."""
    raw = block.split("\n")
    joined = []
    index = 0
    while index < len(raw):
        line = raw[index]
        index += 1
        while ("QUOTED-PRINTABLE" in line.split(":", 1)[0].upper() and line.endswith("=")
               and index < len(raw)):
            line = line[:-1] + raw[index]
            index += 1
        joined.append(line)
    lines = []
    for line in joined:
        if line[:1] in (" ", "\t") and lines:
            lines[-1] += line[1:]
        elif line.strip():
            lines.append(line)
    return lines


def decode_quoted_printable(value: str, charset: str | None) -> str:
    raw = quopri.decodestring(value.encode("utf-8"))
    text = None
    for codec in (charset or "utf-8", "utf-8", "cp1252"):
        try:
            text = raw.decode(codec)
            break
        except (LookupError, UnicodeDecodeError):
            continue
    return text.replace("\r\n", "\n").replace("\r", "\n").replace("\n", "\\n")


def convert_line(line: str, legacy: bool) -> str:
    """One content line to its vCard 3.0 form; modern lines pass through untouched."""
    parts = split_line(line)
    if parts is None:
        return ""
    head, value = parts
    upper = head.upper()
    if legacy and upper == "VERSION":
        return "VERSION:3.0"
    if not (legacy or "QUOTED-PRINTABLE" in upper or "CHARSET" in upper) or '"' in head:
        return line
    name, *params = head.split(";")
    kept = []
    quoted_printable = False
    charset = None
    for param in params:
        key, separator, argument = param.partition("=")
        key = key.upper()
        if separator:
            if key == "ENCODING":
                kind = argument.upper()
                if kind in ("QUOTED-PRINTABLE", "Q"):
                    quoted_printable = True
                elif kind in ("BASE64", "B"):
                    kept.append("ENCODING=b")
                elif kind not in ("8BIT", "7BIT"):
                    kept.append(param)
            elif key == "CHARSET":
                charset = argument
            else:
                kept.append(param)
        elif legacy and param:
            # vCard 2.1 writes bare parameter values: TEL;CELL;VOICE
            if key == "QUOTED-PRINTABLE":
                quoted_printable = True
            elif key in ("BASE64", "B"):
                kept.append("ENCODING=b")
            elif key not in ("8BIT", "7BIT"):
                kept.append("TYPE=" + param)
        elif param:
            kept.append(param)
    if quoted_printable:
        value = decode_quoted_printable(value, charset)
    if (legacy or quoted_printable) and "ENCODING=b" not in kept:
        # vCard 2.1 has no comma escape; in 3.0 an unescaped comma splits the value.
        value = re.sub(r"(?<!\\),", r"\\,", value)
    return ";".join([name, *kept]) + ":" + value


def parse_block(block: str):
    lines = unfold(block)
    legacy = any(re.fullmatch(r"VERSION:\s*[12]\.\d+\s*", line, re.I) for line in lines)
    text = "\r\n".join(filter(None, (convert_line(line, legacy) for line in lines))) + "\r\n"
    try:
        card = vobject.readOne(text)
    except Exception as exc:
        raise ContactError("parse_error", f"Could not parse a vCard: {exc}") from exc
    clear_properties(card, "version")
    card.add("version").value = "3.0"
    return card


# --- small helpers over vobject cards -------------------------------------------

def values(card, name: str) -> list:
    """Distinct non-empty string values of every property called name, in order."""
    found = []
    for prop in card.contents.get(name, []):
        text = str(prop.value).strip()
        if text and text not in found:
            found.append(text)
    return found


def set_values(card, name: str, items) -> None:
    clear_properties(card, name)
    for item in dict.fromkeys(items):
        card.add(name).value = item


def clone(card):
    return vobject.readOne(card.serialize())


def name_words(text: str) -> list:
    """The folded words of a name WITHOUT its titles and post-nominals ("Prof. Dar Moța, PhD" is dar, mota), which is what
    two names are compared by: a title never makes two people different, nor the same."""
    return fold_name(titles.strip_honorifics(text))


def fold_name(text: str) -> list:
    text = unicodedata.normalize("NFKD", text)
    text = "".join(character for character in text if not unicodedata.combining(character))
    text = re.sub(r"['’`]", "", text.casefold())
    return re.sub(r"[^\w\s]|_", " ", text).split()


def phone_key(value) -> str:
    """E.164 when the number parses, else its letters and digits (keeps short codes apart)."""
    normalized = phones.normalize(value)
    if normalized:
        return normalized
    raw = re.sub(r"[^0-9a-z+#*]", "", str(value).casefold())
    return "raw:" + raw if raw else ""


def email_key(value) -> str:
    return str(value).strip().casefold()


def telegram_handle(prop) -> str:
    """The Telegram username an IMPP property carries, else ''."""
    service = " ".join(str(item) for key, items in prop.params.items()
                       if key.upper() == "X-SERVICE-TYPE" for item in items).lower()
    value = str(prop.value).strip()
    match = TELEGRAM_URL.match(value)
    if match:
        return match.group(1)
    if "telegram" in service:
        handle = value.removeprefix("telegram:").lstrip("@")
        if re.fullmatch(r"[A-Za-z0-9_]{1,64}", handle):
            return handle
    return ""


def card_signature(card) -> str:
    """The card's content without REV: equal for two copies of the same data."""
    text = re.sub(r"\r?\n[ \t]", "", clone(card).serialize())
    return "\n".join(sorted(line for line in text.splitlines() if line and not line.upper().startswith("REV")))


def photo_size(card) -> int:
    entries = card.contents.get("photo")
    if not entries:
        return 0
    value = entries[0].value
    if isinstance(value, bytes):
        return len(value)
    return len(value) * 3 // 4 if isinstance(value, str) else 0


def address_key(prop) -> tuple:
    value = prop.value
    if isinstance(value, vobject.vcard.Address):
        parts = [value.street, value.city, value.region, value.code, value.country]
    else:
        parts = [str(value)]
    return tuple(" ".join(fold_name(str(part or ""))) for part in parts)


def property_signature(prop) -> tuple:
    params = tuple(sorted((key.upper(), tuple(str(item) for item in items))
                          for key, items in prop.params.items()))
    value = prop.value if isinstance(prop.value, (str, bytes)) else repr(prop.value)
    return (prop.name.lower(), params, value)


def squash(text: str) -> str:
    return re.sub(r"\s+", " ", text).strip()


def derive_fn(card) -> str:
    """FN from N, then ORG, then the first e-mail, then the first phone ('' when none)."""
    model = card_model(card, "x", with_photo=False)
    name = model["n"]
    for candidate in (" ".join(part for part in (name["prefix"], name["given"], name["additional"],
                                                 name["family"], name["suffix"]) if part),
                      model["org"],
                      model["emails"][0]["value"] if model["emails"] else "",
                      phones.normalize(model["phones"][0]["value"]) or model["phones"][0]["value"]
                      if model["phones"] else ""):
        if candidate.strip():
            return candidate.strip()
    return ""


def merge_types(target, source) -> None:
    have = [str(item) for item in target.params.get("TYPE", [])]
    lowered = {item.lower() for item in have}
    for item in source.params.get("TYPE", []):
        if str(item).lower() not in lowered:
            have.append(str(item))
            lowered.add(str(item).lower())
    if have:
        target.params["TYPE"] = have


# --- staged card preparation ----------------------------------------------------

def prepare_staged(card, source: str, block: str) -> tuple:
    """Normalize a freshly read card for staging; returns (card, origin uid)."""
    for name in [name for name in card.contents if name.startswith("x-evolution-")]:
        del card.contents[name]
    for props in card.contents.values():
        for prop in props:
            for key in [key for key in prop.params if key.upper().startswith("X-EVOLUTION-")]:
                del prop.params[key]
    uids = values(card, "uid")
    uid = uids[0] if uids else "h" + hashlib.sha1(squash(block).encode("utf-8")).hexdigest()[:16]
    clear_properties(card, "uid")
    card.add("uid").value = uid
    if not values(card, "fn"):
        derived = derive_fn(card)
        if not derived:
            raise ContactError("parse_error", "A vCard has no name, organization, e-mail or phone")
        clear_properties(card, "fn")
        card.add("fn").value = derived
    normalize_phones(card)
    set_values(card, "x-goose-source", [source, *values(card, "x-goose-source")])
    set_values(card, "x-goose-origin",
               [f"{source}:{uid}", *values(card, "x-goose-origin")])
    backend.bump_rev(card)
    return card, uid


def normalize_phones(card) -> None:
    """TEL values become E.164 when they parse; numbers with the same key are folded together."""
    seen = {}
    for prop in list(card.contents.get("tel", [])):
        key = phone_key(prop.value)
        if key in seen:
            merge_types(seen[key], prop)
            card.contents["tel"].remove(prop)
            continue
        if key and not key.startswith("raw:"):
            prop.value = key
        seen[key] = prop


def new_batch_id(staging: Path, source: str) -> str:
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    batch = f"{source}-{stamp}"
    counter = 1
    while (staging / batch).exists():
        counter += 1
        batch = f"{source}-{stamp}-{counter}"
    return batch


def file_slug(origin_uid: str, taken: set) -> str:
    slug = re.sub(r"[^A-Za-z0-9._-]", "_", origin_uid).lstrip(".")[:100] or "card"
    if slug != origin_uid or slug in taken:
        slug = f"{slug[:80]}-{hashlib.sha1(origin_uid.encode('utf-8')).hexdigest()[:8]}"
    taken.add(slug)
    return slug


def collect_files(paths) -> list:
    if not isinstance(paths, list) or not paths or len(paths) > 64 \
            or not all(isinstance(item, str) and item for item in paths):
        raise ContactError("invalid_request", "paths must be a list of 1 to 64 file or directory paths")
    files = []
    for raw in paths:
        path = Path(raw).expanduser()
        if path.is_dir():
            files.extend(sorted(found for found in path.rglob("*")
                                if found.suffix.lower() in (".vcf", ".vcard")
                                and found.is_file() and not found.is_symlink()))
        elif path.is_file():
            files.append(path)
        else:
            raise ContactError("not_found", f"Not found: {raw}")
    if not files:
        raise ContactError("not_found", "No .vcf files found in the given paths")
    return files


# --- entries: one live or staged card with everything the review needs ---------

class Entry:
    def __init__(self, kind: str, ident: str, card, *, path: Path | None = None, fp=None,
                 batch: str = "", source: str = ""):
        self.kind = kind
        self.id = ident
        self.card = card
        self.path = path
        self.fp = fp
        self.batch = batch
        self.uid = ident if kind == "live" else ""
        self.model = card_model(card, ident, with_photo=False)
        self.sources = values(card, "x-goose-source")
        self.origins = values(card, "x-goose-origin")
        # A staged card and the live card imported from it hash the same, so a rejection survives the import.
        self.identity = "|".join(sorted(self.origins)) or ident
        self.merged_uids = values(card, "x-goose-merged-uid")
        self.source = source or (self.sources[0] if self.sources else "")
        self.rank = -1 if kind == "live" else SOURCE_RANK.get(self.source, 3)
        tel = [entry["value"] for entry in self.model["phones"]]
        self.phone_keys = {key for key in map(phone_key, tel) if key}
        self.strong_phones = {key for key in self.phone_keys if not key.startswith("raw:")}
        self.emails = {key for key in map(email_key, (e["value"] for e in self.model["emails"]))
                       if key and not triage.automated_address(key)}
        self.handles = {handle.casefold() for handle in
                        (telegram_handle(prop) for prop in card.contents.get("impp", [])) if handle}
        self.enrichment = kind == "staged" and self.source in ENRICH_SOURCES
        self.relevant = bool(values(card, "x-goose-relevant"))
        self.tokens = name_words(self.model["fn"])
        self.name_key = " ".join(sorted(self.tokens))
        name = self.model["n"]
        self.alias_tokens = {token for text in (*self.model["nicknames"], *name.values())
                             for token in fold_name(text)}
        self.photo_size = photo_size(card)
        self.score = (sum(1 for part in name.values() if part) + bool(self.model["fn"])
                      + len(self.model["nicknames"]) + len(self.model["emails"])
                      + len(self.model["phones"]) + len(self.model["addresses"])
                      + sum(1 for key in ("birthday", "org", "title", "url", "note") if self.model[key])
                      + (2 if self.photo_size else 0))
        self.extras = {property_signature(prop): prop.name
                       for name_, props in card.contents.items()
                       if name_ not in HANDLED and not name_.startswith("x-evolution-")
                       for prop in props if not (name_ == "impp" and telegram_handle(prop))}

    def derived_name(self) -> bool:
        """An enrichment card whose FN is only its number or address says nothing about the person's name."""
        return self.enrichment and self.name_score() == 0

    def name_score(self) -> int:
        fn = self.model["fn"]
        if "@" in fn or DERIVED_NAME.match(fn):
            return 0
        return sum(1 for part in self.model["n"].values() if part) + len(self.tokens)


def load_live(store, archived: bool = False) -> list:
    """The cards of the vdir as entries; archived=True reads the archive instead. Archived cards count as
    known when enrichment cards are matched (CONTACTS-HUB.md 9.1), but are never merge or update targets."""
    entries = []
    for path in sorted((store.archive_dir if archived else store.vdir).glob("*.vcf")):
        if not path.is_file() or path.is_symlink():
            continue
        try:
            fp = fingerprint(path.stat())
            card = store.read_card(path)
        except (ContactError, OSError):
            continue
        entries.append(Entry("live", path.stem, card, path=path, fp=fp))
    return entries


def staging_dir(store) -> Path:
    return store.data / "staging"


def read_meta(directory: Path) -> dict | None:
    try:
        meta = json.loads((directory / "batch.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return meta if isinstance(meta, dict) else None


def write_meta(directory: Path, meta: dict) -> None:
    atomic_write(directory / "batch.json",
                 (json.dumps(meta, ensure_ascii=False, indent=1) + "\n").encode("utf-8"))


def open_batches(store) -> list:
    """(directory, meta) for every batch that still has unapplied cards, oldest first."""
    found = []
    root = staging_dir(store)
    if root.is_dir():
        for directory in sorted(root.iterdir()):
            meta = read_meta(directory) if directory.is_dir() else None
            if meta and not meta.get("applied"):
                found.append((directory, meta))
    return found


def load_staged(store) -> tuple:
    entries = []
    batches = []
    for directory, meta in open_batches(store):
        source = meta.get("source") if meta.get("source") in SOURCES else "other"
        count = 0
        for path in sorted(directory.glob("*.vcf")):
            try:
                card = store.read_card(path)
            except (ContactError, OSError):
                continue
            origins = values(card, "x-goose-origin")
            entry = Entry("staged", origins[0] if origins else f"{source}:{path.stem}", card,
                          path=path, batch=directory.name, source=source)
            entries.append(entry)
            count += 1
        batches.append({"batch": directory.name, "source": source, "created": meta.get("created", ""),
                        "count": meta.get("count", count), "remaining": count})
    return entries, batches


def unstage(store, origins) -> int:
    """Remove the staged cards whose origin is in `origins` (enrichers use it for cards they now refuse)."""
    wanted = set(origins)
    removed = 0
    if not wanted:
        return removed
    for directory, _ in open_batches(store):
        for path in directory.glob("*.vcf"):
            try:
                found = values(store.read_card(path), "x-goose-origin")
            except (ContactError, OSError):
                continue
            if found and found[0] in wanted:
                path.unlink(missing_ok=True)
                removed += 1
        if not any(directory.glob("*.vcf")):
            shutil.rmtree(directory, ignore_errors=True)
    return removed


def prune_unsaved(store, window_days: int, now: float) -> int:
    """Drop staged unsaved numbers (phone-log cards without a real name) whose last interaction, as the
    activity db knows it, is older than the window (CONTACTS-HUB.md 9.4)."""
    staged, _ = load_staged(store)
    stale = [entry.origins[0] for entry in staged
             if entry.source == "phonelog" and entry.origins and entry.derived_name() and entry.relevant
             and (activity.last_at(entry.origins) or 0) < now - window_days * 86400]
    return unstage(store, stale)


# --- what a staged card would add to a live card --------------------------------

def diff_new(live: Entry, staged: Entry) -> dict:
    """Everything the staged card brings that the live card lacks (empty: nothing)."""
    changes = {}
    found = [entry["value"] for entry in staged.model["phones"]
             if phone_key(entry["value"]) and phone_key(entry["value"]) not in live.phone_keys]
    if found:
        changes["phones"] = found
    found = [entry["value"] for entry in staged.model["emails"]
             if email_key(entry["value"]) and email_key(entry["value"]) not in live.emails
             and not triage.automated_address(entry["value"])]
    if found:
        changes["emails"] = found
    found = sorted({telegram_handle(prop) for prop in staged.card.contents.get("impp", [])
                    if telegram_handle(prop) and telegram_handle(prop).casefold() not in live.handles})
    if found:
        changes["telegram"] = found
    known = set(live.tokens) | live.alias_tokens
    if not set(staged.tokens) <= known and not staged.derived_name():
        changes["name"] = staged.model["fn"]
    live_nicknames = {text.casefold() for text in live.model["nicknames"]} | {live.model["fn"].casefold()}
    found = [text for text in staged.model["nicknames"] if text.casefold() not in live_nicknames]
    if found:
        changes["nicknames"] = found
    birthday, current = staged.model["birthday"], live.model["birthday"]
    if birthday and (not current or (backend.YEARLESS_DATE.fullmatch(current)
                                     and backend.FULL_DATE.fullmatch(birthday)
                                     and birthday[5:] == current[2:])):
        changes["birthday"] = birthday
    for key in ("org", "title", "url"):
        if staged.model[key] and not live.model[key]:
            changes[key] = staged.model[key]
    note = squash(staged.model["note"])
    if note and note not in squash(live.model["note"]):
        changes["note"] = True
    known_addresses = {address_key(prop) for prop in live.card.contents.get("adr", [])}
    found = [prop for prop in staged.card.contents.get("adr", []) if address_key(prop) not in known_addresses]
    if found:
        changes["addresses"] = len(found)
    if staged.photo_size and not live.photo_size:
        changes["photo"] = True
    found = [name for signature, name in staged.extras.items() if signature not in live.extras]
    if found:
        changes["other"] = sorted(set(found))
    return changes


# --- matching enrichment cards to live cards ------------------------------------

class LiveIndex:
    """Live cards by origin and by strong key (E.164 phone, e-mail, Telegram handle)."""

    def __init__(self, live: list):
        self.by_origin = {}
        self.by_key = defaultdict(list)
        for entry in live:
            for origin in entry.origins:
                self.by_origin.setdefault(origin, entry)
            for key in [*("p" + key for key in entry.strong_phones), *("e" + key for key in entry.emails),
                        *("t" + key for key in entry.handles)]:
                self.by_key[key].append(entry)

    def origin_target(self, entry: Entry):
        return next((self.by_origin[origin] for origin in entry.origins if origin in self.by_origin), None)

    def target(self, entry: Entry):
        """The live card an enrichment card attaches to: its origin's card, else the best key match."""
        found = self.origin_target(entry)
        if found is not None:
            return found
        votes = defaultdict(int)
        owners = {}
        for key in [*("p" + key for key in entry.strong_phones), *("e" + key for key in entry.emails),
                    *("t" + key for key in entry.handles)]:
            for live in self.by_key.get(key, []):
                votes[live.id] += 1
                owners[live.id] = live
        if not votes:
            return None
        return owners[min(votes, key=lambda uid: (-votes[uid], -owners[uid].score, uid))]


def group_id(idents: list) -> str:
    return hashlib.sha1("\n".join(idents).encode("utf-8")).hexdigest()[:12]


def enrich_id(entry: Entry) -> str:
    """Identity of one enrichment proposal: the source card and its content, so a changed card resurfaces."""
    text = (entry.origins[0] if entry.origins else entry.id) + "\n" + card_signature(entry.card)
    return hashlib.sha1(text.encode("utf-8")).hexdigest()[:12]


# --- stage ----------------------------------------------------------------------

def stage(store, source, paths) -> dict:
    if source not in SOURCES:
        raise ContactError("invalid_request", f"source must be one of: {', '.join(SOURCES)}")
    files = collect_files(paths)
    prepared = []
    problems = []
    seen = set()
    for file in files:
        try:
            with file.open("rb") as stream:
                data = stream.read(MAX_STAGE_FILE + 1)
        except OSError as exc:
            problems.append(f"{file.name}: {exc}")
            continue
        if len(data) > MAX_STAGE_FILE:
            problems.append(f"{file.name}: larger than {MAX_STAGE_FILE // (1024 * 1024)} MiB")
            continue
        text = decode_text(data).replace("\r\n", "\n").replace("\r", "\n")
        for block in CARD_BLOCK.findall(text):
            try:
                card, uid = prepare_staged(parse_block(block), source, block)
                if f"{source}:{uid}" in seen:
                    # Two different cards claiming one uid: keep both, tell them apart.
                    uid = f"{uid}~{hashlib.sha1(squash(block).encode('utf-8')).hexdigest()[:8]}"
                    set_values(card, "x-goose-origin",
                               [f"{source}:{uid}", *values(card, "x-goose-origin")[1:]])
                seen.add(f"{source}:{uid}")
                entry = Entry("staged", f"{source}:{uid}", card, source=source)
                if len(card.serialize().encode("utf-8")) > MAX_CARD_BYTES:
                    raise ContactError("contact_too_large", "A vCard exceeds the 1 MiB limit")
            except Exception as exc:
                problems.append(f"{file.name}: {getattr(exc, 'message', exc)}")
                continue
            prepared.append((entry, uid))
    enrichment = source in ENRICH_SOURCES
    # Forgotten people never come back, whatever the source (before any grouping).
    forgotten = len([1 for entry, _ in prepared if forget.is_forgotten(entry)])
    if forgotten:
        prepared = [(entry, uid) for entry, uid in prepared if not forget.is_forgotten(entry)]
    if not prepared:
        return {"batch": None, "source": source, "staged": 0, "skipped_already_imported": 0,
                "updates": 0, "matched": 0, "dropped": 0, "pending": 0, "forgotten": forgotten,
                "unreadable": len(problems), "errors": problems[:10]}

    live_index = LiveIndex(load_live(store))
    archived_index = LiveIndex(load_live(store, archived=True))
    rejected = load_decisions()["rejected"] if enrichment else {}
    root = staging_dir(store)
    batch = new_batch_id(root, source)
    directory = root / batch
    previous = {}
    for old_directory, _ in open_batches(store):
        for path in old_directory.glob("*.vcf"):
            try:
                origins = values(store.read_card(path), "x-goose-origin")
            except (ContactError, OSError):
                continue
            if origins:
                previous[origins[0]] = path
    staged = skipped = updates = matched = dropped = pending = 0
    taken = set()
    for entry, uid in prepared:
        if enrichment:
            target = live_index.target(entry)
            if target is None:
                # An archived person is known: never proposed again (CONTACTS-HUB.md 9.1).
                keep = entry.relevant and archived_index.target(entry) is None
            else:
                keep = bool(diff_new(target, entry))
                if not keep and live_index.origin_target(entry) is not None:
                    skipped += 1
            if not keep or enrich_id(entry) in rejected or (
                    target is None and group_id([entry.identity]) in rejected):
                dropped += 1  # not worth proposing, or turned down before
                stale = previous.pop(entry.id, None)
                if stale is not None:
                    stale.unlink(missing_ok=True)
                continue
            old = previous.get(entry.id)
            if old is not None:
                try:
                    same = card_signature(store.read_card(old)) == card_signature(entry.card)
                except (ContactError, OSError):
                    same = False
                if same:
                    pending += 1  # already waiting for review, unchanged
                    del previous[entry.id]
                    continue
            matched += target is not None
            updates += target is not None
        target = None if enrichment else live_index.origin_target(entry)
        if not enrichment and target is None and archived_index.origin_target(entry) is not None:
            skipped += 1  # already imported, then archived
            continue
        if target is not None:
            if not diff_new(target, entry):
                skipped += 1
                continue
            updates += 1
        atomic_write(directory / f"{file_slug(uid, taken)}.vcf", entry.card.serialize().encode("utf-8"))
        staged += 1
        old = previous.pop(entry.id, None)
        if old is not None:
            old.unlink(missing_ok=True)  # re-staging replaces the earlier copy
    if staged:
        write_meta(directory, {"batch": batch, "source": source,
                               "created": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                               "count": staged, "applied": False})
    for old_directory, _ in open_batches(store):
        if not any(old_directory.glob("*.vcf")):
            shutil.rmtree(old_directory, ignore_errors=True)
    return {"batch": batch if staged else None, "source": source, "staged": staged,
            "skipped_already_imported": skipped, "updates": updates,
            "matched": matched, "dropped": dropped, "pending": pending, "forgotten": forgotten,
            "unreadable": len(problems), "errors": problems[:10]}


# --- merging cards --------------------------------------------------------------

class Grafter:
    """Copies properties between cards; item groups are renamed so labels stay with their value."""

    def __init__(self, target):
        self.target = target
        self.used = {prop.group for props in target.contents.values() for prop in props if prop.group}
        self.renamed = {}

    def group(self, source_id: str, group: str) -> str:
        key = (source_id, group)
        if key not in self.renamed:
            number = 1
            while f"item{number}" in self.used:
                number += 1
            self.used.add(f"item{number}")
            self.renamed[key] = f"item{number}"
        return self.renamed[key]

    def copy(self, source_id: str, prop):
        copy = ContentLine.duplicate(prop)
        if prop.group:
            copy.group = self.group(source_id, prop.group)
        self.target.add(copy)
        return copy


def union_typed(base, ordered, grafter, name, key_of, normalize_value=None, skipped=None, refuse=None) -> None:
    """De-duplicated union of TEL/EMAIL/ADR-like properties with TYPEs merged.

    refuse(prop): a member's property that is never carried into the survivor (the base keeps its own)."""
    slots = {}
    for prop in list(base.contents.get(name, [])):
        key = key_of(prop)
        if key in slots:
            merge_types(slots[key], prop)
            base.contents[name].remove(prop)
            continue
        if normalize_value and key:
            normalize_value(prop, key)
        slots[key] = prop
    for entry in ordered[1:]:
        for prop in entry.card.contents.get(name, []):
            key = key_of(prop)
            if not key or (refuse is not None and refuse(prop)):
                continue
            if key in slots:
                merge_types(slots[key], prop)
                if prop.group:
                    skipped.add((entry.id, prop.group))
            else:
                slots[key] = grafter.copy(entry.id, prop)


def first_value(card, name: str) -> str:
    props = card.contents.get(name)
    if not props:
        return ""
    value = props[0].value
    if isinstance(value, (list, tuple)):
        return next((str(item) for item in value if item), "")
    return text_of(value).strip()


def replace_property(base, name: str, source_prop, grafter, source_id: str) -> None:
    clear_properties(base, name)
    grafter.copy(source_id, source_prop)


def merge_members(members: list, mode: str, names: bool = True, keep=None):
    """The card an apply would write, and the live entry that survives (None: all staged).

    mode "merge": the full rule of CONTACTS-HUB.md §3. mode "update": the first member is a
    live card; staged data is unioned in and nothing is replaced or removed. With names=False an
    update does not remember a staged name as a NICKNAME (the staged cards' own NICKNAME lines still count).

    keep (CONTACTS-HUB.md 9.8, live cards saved under different names): a dict, {} or {given, family, fn}. The most
    complete card survives and is named keep["fn"] (FN and N; without one, the most complete name); every other member
    name that differs becomes a NICKNAME; the tier is the closest among the members; the kind is person unless every
    member is a business. Photo, phones and e-mails follow the rule as before.
    """
    live = sorted((m for m in members if m.kind == "live"), key=lambda m: (-m.score, m.id))
    staged = sorted((m for m in members if m.kind == "staged"), key=lambda m: (m.rank, -m.score, m.id))
    ordered = live + staged
    survivor = live[0] if live else None
    base_entry = ordered[0]
    base = clone(base_entry.card)
    grafter = Grafter(base)
    skipped_groups = set()

    # Name: the most complete name, live > google > phone > sim on a tie. An update keeps the live name.
    chosen = base_entry if mode == "update" else min(
        ordered, key=lambda m: (-m.name_score(), -m.score, m.rank, m.id))
    if chosen is not base_entry:
        clear_properties(base, "fn")
        grafter.copy(chosen.id, chosen.card.contents["fn"][0])
        donor = next((m for m in ordered if m.name_key == chosen.name_key and "n" in m.card.contents
                      and any(m.model["n"].values())), None)
        if donor is not None:
            clear_properties(base, "n")
            grafter.copy(donor.id, donor.card.contents["n"][0])
        elif set(base_entry.tokens) != set(chosen.tokens):
            clear_properties(base, "n")

    union_typed(base, ordered, grafter, "tel", lambda prop: phone_key(prop.value),
                lambda prop, key: setattr(prop, "value", key) if not key.startswith("raw:") else None,
                skipped_groups)
    union_typed(base, ordered, grafter, "email", lambda prop: email_key(prop.value), None, skipped_groups,
                refuse=lambda prop: bool(triage.automated_address(prop.value)))
    union_typed(base, ordered, grafter, "adr", address_key, None, skipped_groups)

    # Nicknames: union; an update remembers a staged name the live card did not know.
    have = {str(prop.value).casefold() for prop in base.contents.get("nickname", [])}
    candidates = [(entry, str(prop.value)) for entry in ordered[1:]
                  for prop in entry.card.contents.get("nickname", [])]
    if mode == "update" and names:
        known = set(base_entry.tokens) | base_entry.alias_tokens
        candidates += [(entry, entry.model["fn"]) for entry in staged
                       if not set(entry.tokens) <= known and not entry.derived_name()]
    for entry, text in candidates:
        if text.strip() and text.casefold() not in have:
            have.add(text.casefold())
            base.add("nickname").value = text

    # Profile fields (CONTACTS-HUB.md 10): repeatable ones are a union, the single ones keep the survivor's value and are
    # filled from the next member only when empty; "known since" takes the EARLIEST date. A relation between the merged
    # cards themselves is dropped.
    own_ids = {m.uid for m in ordered if m.uid} | {old for m in ordered for old in m.merged_uids}
    for field in profile_schema.STORED:
        values = [profile_schema.read_value(m.card, field) for m in ordered]
        drop = (lambda entry: entry.get("value") in own_ids) if field["key"] in ("relations", "introduced_by") else None
        merged = profile_schema.merge_values(field, values, drop)
        if mode == "update" and not profile_schema.is_list(field) and values[0]:
            continue   # an update never replaces what the live card already says
        if merged != values[0]:
            profile_schema.write_value(base, field, merged)

    # Birthday: a full date beats a yearless one. An update only refines the same day.
    current = first_value(base, "bday")
    if not backend.FULL_DATE.fullmatch(current):
        offered = [m for m in ordered[1:] if m.model["birthday"]]
        pick = next((m for m in offered if backend.FULL_DATE.fullmatch(m.model["birthday"])
                     and (mode == "merge" or not current or m.model["birthday"][5:] == current[2:])), None)
        if pick is None and not current and offered:
            pick = offered[0]
        if pick is not None:
            replace_property(base, "bday", pick.card.contents["bday"][0], grafter, pick.id)

    # ORG, TITLE, URL: the first non-empty value.
    for name in ("org", "title", "url"):
        if not first_value(base, name):
            donor = next((m for m in ordered[1:] if first_value(m.card, name)), None)
            if donor is not None:
                replace_property(base, name, donor.card.contents[name][0], grafter, donor.id)

    # NOTE: differing notes joined with a blank line.
    notes = []
    for entry in ordered:
        text = entry.model["note"].strip()
        if text and not any(squash(text) in squash(kept) for kept in notes):
            notes = [kept for kept in notes if squash(kept) not in squash(text)] + [text]
    joined = "\n\n".join(notes)
    if joined != base_entry.model["note"].strip():
        clear_properties(base, "note")
        if joined:
            base.add("note").value = joined

    # PHOTO: the largest (an update only fills a missing one).
    best = max(ordered, key=lambda m: (m.photo_size, -ordered.index(m)))
    if best.photo_size and (best.photo_size > base_entry.photo_size and (mode == "merge" or not base_entry.photo_size)):
        replace_property(base, "photo", best.card.contents["photo"][0], grafter, best.id)

    # X-GOOSE-*: unions. A merged-away live card leaves a redirect behind.
    set_values(base, "x-goose-source", [text for m in ordered for text in m.sources])
    set_values(base, "x-goose-origin", [text for m in ordered for text in m.origins])
    set_values(base, "x-goose-merged-uid",
               [text for m in ordered for text in m.merged_uids]
               + [m.uid for m in live if m is not survivor])
    # Tier and kind: a merge keeps the surviving card's own and otherwise adopts the first member's
    # (its tier category travels with the other CATEGORIES); an update from an enrichment source never touches them.
    if mode == "merge":
        for name in ("x-goose-tier", "x-goose-kind"):
            if not first_value(base, name):
                donor = next((m for m in ordered[1:] if first_value(m.card, name)), None)
                if donor is not None:
                    grafter.copy(donor.id, donor.card.contents[name][0])  # its CATEGORIES line is carried below

    # Everything else is carried over verbatim, once.
    present = {property_signature(prop) for props in base.contents.values() for prop in props}
    handles = {telegram_handle(prop).casefold() for prop in base.contents.get("impp", [])}
    for entry in ordered[1:]:
        for name, props in entry.card.contents.items():
            if name in HANDLED or name.startswith("x-evolution-"):
                continue
            for prop in props:
                handle = telegram_handle(prop).casefold() if name == "impp" else ""
                if handle:
                    if handle in handles:
                        continue
                    handles.add(handle)
                signature = property_signature(prop)
                if signature in present or (entry.id, prop.group) in skipped_groups:
                    continue
                present.add(signature)
                grafter.copy(entry.id, prop)
    if keep is not None and mode == "merge":
        apply_keep(base, ordered, keep, grafter)
    return base, survivor


def apply_keep(base, ordered: list, keep: dict, grafter) -> None:
    """The name, nicknames, tier and kind of a merge of cards saved under different names (see merge_members)."""
    tier_list = backend.tiers()
    kind = keep.get("kind") or ("business" if all(m.model["kind"] == "business" for m in ordered) else "person")
    fn = (keep.get("fn") or "").strip()
    parts = {part: (keep.get(key) or "").strip() for part, key in (("prefix", "prefix"), ("given", "given"),
                                                                    ("additional", "middle"), ("family", "family"),
                                                                    ("suffix", "suffix"))}
    explicit = any(parts.values())
    if not fn and not explicit:   # no chosen name: the fullest one (an initial counts for nothing), then the most complete card
        named = [m for m in ordered if m.name_score() > 0]
        if named:
            fn = max(named, key=lambda m: (sum(len(token) for token in m.tokens if len(token) > 1), m.name_score(),
                                           m.score, [-ord(c) for c in m.id])).model["fn"].strip()
    if kind == "business" and not fn and explicit:
        fn = backend.compose_fn(parts)
    if kind == "person" and explicit:   # a person's FN is composed from the parts (CONTACTS-HUB.md 9.9)
        parts = backend.name_parts_for(fn, parts)
        fn = backend.compose_fn(parts)
    if fn:
        key = " ".join(sorted(name_words(fn)))
        donor = None if explicit else next((m for m in ordered if m.name_key == key and m.model["fn"].strip()), None)
        clear_properties(base, "fn")
        if kind == "business":   # a business keeps one name: FN is the name, N is not touched
            base.add("fn").value = fn
        else:
            clear_properties(base, "n")
            if donor is not None and "n" in donor.card.contents and any(donor.model["n"].values()):
                grafter.copy(donor.id, donor.card.contents["fn"][0])
                grafter.copy(donor.id, donor.card.contents["n"][0])
            else:
                if not explicit:
                    parts = backend.split_name(fn)
                base.add("fn").value = fn
                backend.name_to_card(base, parts)
    # A member's name is kept as a nickname only when it adds words: "Dariana Kessler" says nothing that
    # "Dariana Rose Kessler" doesn't, while "Dari" and "Dariana K" are how the user saved them.
    final = set(name_words(first_value(base, "fn")))
    have = {str(prop.value).casefold() for prop in base.contents.get("nickname", [])}
    for entry in ordered:
        text = entry.model["fn"].strip()
        if text and not set(name_words(text)) <= final and not DERIVED_NAME.match(text) and text.casefold() not in have \
                and len(have) < MAX_NICKNAMES:
            have.add(text.casefold())
            base.add("nickname").value = text
    # Tier: the closest among the members (the order of the tiers op). Every tier name is taken out of CATEGORIES first,
    # so two members' tiers never leave two tier categories behind.
    order = {item["slug"]: position for position, item in enumerate(tier_list)}
    tiers = [slug for slug in (backend.card_tier(m.card) for m in ordered) if slug in order]
    backend.write_categories(base, [item for item in backend.category_values(base)
                                    if item not in {entry["name"] for entry in tier_list}])
    clear_properties(base, "x-goose-tier")
    if kind == "business" or any(first_value(m.card, "x-goose-kind") for m in ordered):
        backend.set_card_kind(base, kind, tier_list)
    else:
        clear_properties(base, "x-goose-kind")
    if kind == "person" and tiers:
        backend.set_card_tier(base, min(tiers, key=order.get), tier_list)


# --- review ---------------------------------------------------------------------

class Group:
    def __init__(self, kind: str, members: list, mode: str, shared=None, changes=None, idents=None, keep=None,
                 details=None):
        self.kind = kind
        self.members = sorted(members, key=lambda m: (m.rank, -m.score, m.id))
        self.id = group_id(idents or sorted(m.identity for m in members))
        self.shared = shared or {"phones": [], "emails": []}
        self.changes = changes or {}
        self.details = details or {}   # similar and unwanted groups: confidence, reason, evidence chips, keeps
        if kind in LONE_KINDS:
            self.card, self.survivor = self.members[0].card, None
        elif kind == "unwanted":
            self.card, self.survivor = self.members[0].card, self.members[0]
        elif kind in SIMILAR_KINDS:
            self.card, self.survivor = merge_members(self.members, mode, keep=keep if keep is not None else {})
            before = {text.casefold() for text in self.survivor.model["nicknames"]}
            self.details["keeps"] = [str(prop.value) for prop in self.card.contents.get("nickname", [])
                                     if str(prop.value).casefold() not in before]
        else:
            self.card, self.survivor = merge_members(self.members, mode)


class Components:
    def __init__(self, size: int):
        self.parent = list(range(size))

    def find(self, index: int) -> int:
        while self.parent[index] != index:
            self.parent[index] = self.parent[self.parent[index]]
            index = self.parent[index]
        return index

    def union(self, first: int, second: int) -> None:
        self.parent[self.find(first)] = self.find(second)


def similar_names(first: Entry, second: Entry) -> bool:
    if not first.name_key or not second.name_key:
        return False
    if first.name_key == second.name_key or first.name_key in second.name_key \
            or second.name_key in first.name_key:
        return True
    return any(len(token) > 1 for token in set(first.tokens) & set(second.tokens))


def classify(members: list) -> str:
    """exact, likely or check for members that share a strong key."""
    if (len({m.name_key for m in members}) == 1 and members[0].name_key
            and len({frozenset(m.phone_keys) for m in members}) == 1
            and len({frozenset(m.emails) for m in members}) == 1):
        return "exact"
    names = Components(len(members))
    for first in range(len(members)):
        for second in range(first + 1, len(members)):
            if similar_names(members[first], members[second]):
                names.union(first, second)
    return "likely" if len({names.find(i) for i in range(len(members))}) == 1 else "check"


def shared_keys(members: list) -> dict:
    counts = defaultdict(int)
    for member in members:
        for key in member.strong_phones:
            counts["p" + key] += 1
        for key in member.emails:
            counts["e" + key] += 1
    return {"phones": sorted(key[1:] for key, count in counts.items() if key[0] == "p" and count > 1),
            "emails": sorted(key[1:] for key, count in counts.items() if key[0] == "e" and count > 1)}


def build_groups(store) -> tuple:
    """(groups, batches, redundant staged entries, live count, staged count, unmergeable count)."""
    live = load_live(store)
    staged, batches = load_staged(store)
    live_index = LiveIndex(live)
    archived_index = LiveIndex(load_live(store, archived=True))
    rejected = load_decisions()["rejected"]

    updates = defaultdict(list)
    enrichments = defaultdict(list)
    lone = []
    pool = list(live)
    redundant = []
    turned_down = 0
    for entry in staged:
        if entry.enrichment:
            target = live_index.target(entry)
            if enrich_id(entry) in rejected or (target is None and group_id([entry.identity]) in rejected):
                turned_down += 1
                redundant.append(entry)
            elif target is None:
                known = archived_index.target(entry) is not None  # an archived person is not proposed again
                (lone if entry.relevant and not known else redundant).append(entry)
            elif diff_new(target, entry):
                enrichments[target.id].append(entry)
            else:
                redundant.append(entry)
            continue
        target = live_index.origin_target(entry)
        if target is None:
            (redundant if archived_index.origin_target(entry) is not None else pool).append(entry)
        elif diff_new(target, entry):
            updates[target.id].append(entry)
        else:
            redundant.append(entry)
    for batch in batches:
        batch["remaining"] -= sum(1 for entry in redundant if entry.batch == batch["batch"])

    groups = []
    broken = []

    def add(kind, members, mode, **extra):
        try:
            group = Group(kind, members, mode, **extra)
        except Exception:  # a card vobject cannot re-serialize (e.g. no FN); leave it alone
            broken.append(members[0].id)
            return
        groups.append(group)
        if group.id in rejected and kind in ("exact", "likely", "check", "maybe"):
            # "Not the same": its staged cards become importable on their own.
            for member in members:
                if member.kind == "staged":
                    add("new", [member], "merge")

    by_id = {entry.id: entry for entry in live}
    for kind, found in (("update", updates), ("enrich", enrichments)):
        for uid, entries in found.items():
            target = by_id[uid]
            changes = {}
            for entry in entries:
                for key, value in diff_new(target, entry).items():
                    if isinstance(value, list):
                        changes[key] = sorted(set(changes.get(key, [])) | set(value))
                    else:
                        changes.setdefault(key, value)
            add(kind, [target, *entries], "update", changes=changes,
                idents=["enrich", *sorted(enrich_id(entry) for entry in entries)] if kind == "enrich" else None)

    components = Components(len(pool))
    owner = {}
    for index, entry in enumerate(pool):
        for key in [*("p" + key for key in entry.strong_phones), *("e" + key for key in entry.emails)]:
            if key in owner:
                components.union(owner[key], index)
            else:
                owner[key] = index
    buckets = defaultdict(list)
    for index, entry in enumerate(pool):
        buckets[components.find(index)].append(entry)
    singles = []
    for members in buckets.values():
        if len(members) > 1:
            add(classify(members), members, "merge", shared=shared_keys(members))
        else:
            singles.append(members[0])
    names = defaultdict(list)
    for entry in singles:
        if entry.name_key:
            names[entry.name_key].append(entry)
    for entry in singles:
        peers = names.get(entry.name_key, [])
        if len(peers) == 1 and entry.kind == "staged":
            add("new", [entry], "merge")
        elif len(peers) > 1 and peers[0] is entry:
            add("maybe", peers, "merge")
        elif not entry.name_key and entry.kind == "staged":
            add("new", [entry], "merge")
    # Enrichment cards that match nothing live stand alone, unless a pending import is about to bring their person.
    waiting = {key for entry in pool if entry.kind == "staged"
               for key in [*("p" + key for key in entry.strong_phones), *("e" + key for key in entry.emails)]}
    held = 0
    for entry in lone:
        if waiting & {*("p" + key for key in entry.strong_phones), *("e" + key for key in entry.emails)}:
            held += 1
        else:
            add("unsaved" if entry.derived_name() else "new", [entry], "merge")
    # CONTACTS-HUB.md 9.8: fuzzy duplicates (stored verdicts) and unwanted entries, over the live cards only. A card the
    # classic groups already use waits for them; a card in a "same person" group is not also offered as unwanted.
    import dupes
    classic = {member.id for group in groups if group.kind in ("exact", "likely", "check", "maybe")
               for member in group.members if member.kind == "live"}
    shown, waiting = dupes.similar_groups(live, rejected, classic)
    for item in shown:
        add(item["kind"], item["members"], "merge", keep=item["keep"] or {},
            details={"confidence": item["confidence"], "reason": item["reason"], "evidence": item["evidence"]})
    claimed = classic | {member.id for group in groups if group.kind in SIMILAR_KINDS for member in group.members}
    for item in dupes.unwanted_groups(live, rejected, claimed):
        add("unwanted", [item["member"]], "merge", idents=["unwanted", item["member"].identity],
            details={"confidence": item["confidence"], "reason": item["reason"], "heuristic": item["heuristic"]})
    held += waiting
    groups.sort(key=lambda g: (ORDER.index(g.kind), -g.details.get("confidence", 0), g.members[0].model["fn"].casefold(), g.id))
    return groups, batches, redundant, len(live), len(staged), len(broken), held, turned_down


def decisions_path() -> Path:
    return state_dir() / "merge-decisions.json"


def load_decisions() -> dict:
    try:
        data = json.loads(decisions_path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {"rejected": {}}
    rejected = data.get("rejected") if isinstance(data, dict) else None
    return {"rejected": rejected if isinstance(rejected, dict) else {}}


def member_view(entry: Entry) -> dict:
    model = entry.model
    note = squash(model["note"])
    return {"id": entry.id, "kind": entry.kind, "uid": entry.uid or None,
            "origin": entry.id if entry.kind == "staged" else None,
            "batch": entry.batch or None, "source": entry.source, "sources": entry.sources,
            "fn": model["fn"],
            "phones": [phones.normalize(item["value"]) or item["value"] for item in model["phones"]],
            "emails": [item["value"] for item in model["emails"]],
            "nicknames": model["nicknames"], "org": model["org"], "title": model["title"],
            "birthday": model["birthday"], "addresses": len(model["addresses"]),
            "note": note[:NOTE_PREVIEW], "has_photo": bool(entry.photo_size)}


def extra_member(member: dict, entry: Entry, summaries: dict) -> dict:
    """What the similar and unwanted cards draw per member: the tier ring, the avatar and the last contact."""
    found = summaries.get(entry.id, {})
    return {**member, "tier": entry.model["tier"], "kind_of": entry.model["kind"], "photo": found.get("photo", ""),
            "last_contact": found.get("last_contact")}


def merged_view(group: Group) -> dict:
    uid = group.survivor.uid if group.survivor else ""
    model = card_model(group.card, uid, with_photo=False)
    model["uid"] = uid
    model.pop("photo", None)
    model.pop("photos", None)
    model.pop("rev", None)
    for key in profile_schema.STORED_KEYS:    # the review rows stay compact: the profile fields it has nothing in are left out
        if model.get(key) in ("", [], None):
            model.pop(key, None)
    model["note"] = model["note"][:MERGED_NOTE_PREVIEW]
    model["has_photo"] = photo_size(group.card) > 0
    model["sources"] = values(group.card, "x-goose-source")
    model["origins"] = values(group.card, "x-goose-origin")
    model["merged_uids"] = values(group.card, "x-goose-merged-uid")
    return model


def group_view(group: Group, summaries=None) -> dict:
    view = {"id": group.id, "kind": group.kind, "survivor": group.survivor.uid if group.survivor else None,
            "members": [member_view(member) for member in group.members],
            "merged": merged_view(group), "shared": group.shared, "changes": group.changes}
    if group.kind in EXTRA_KINDS:
        view["members"] = [extra_member(item, member, summaries or {})
                           for item, member in zip(view["members"], group.members)]
        view["confidence"] = group.details.get("confidence", 0.0)
        view["reason"] = group.details.get("reason", "")
        if group.kind == "unwanted":
            view["heuristic"] = bool(group.details.get("heuristic"))
        else:
            view["evidence"] = list(dict.fromkeys(item["text"] for item in group.details.get("evidence", [])))[:8]
            view["keeps"] = group.details.get("keeps", [])
    sources = [member for member in group.members if member.enrichment]
    if sources:  # what the channels show about this person, from activity.db (laptop-only)
        origins = [origin for member in sources for origin in member.origins]
        view["activity"] = activity.lookup(origins=origins)
        if group.kind == "unsaved":  # CONTACTS-HUB.md 9.4: the last 3 events, no message text
            view["recent"] = activity.recent_events(origins)
    return view


def review(store) -> dict:
    groups, batches, _, live_count, staged_count, broken, held, turned_down = build_groups(store)
    rejected = load_decisions()["rejected"]
    visible = [group for group in groups if group.id not in rejected]
    counts = {kind: sum(1 for group in visible if group.kind == kind) for kind in KINDS}
    for kind in ("enrich", "unsaved", *EXTRA_KINDS):  # absent when empty, so the six classic counts keep their shape
        found = sum(1 for group in visible if group.kind == kind)
        if found:
            counts[kind] = found
    summaries = {}
    extra = [member for group in visible if group.kind in EXTRA_KINDS for member in group.members]
    if extra:   # the avatar and the last contact the activity db knows, in one query
        for member in extra:
            member.model["photo"] = backend.extract_photo(member.card, member.id)
        summaries = {item["uid"]: item for item in store.summaries([member.model for member in extra])}
    return {"groups": [group_view(group, summaries) for group in visible], "counts": counts,
            "batches": [batch for batch in batches if batch["remaining"] > 0],
            "suppressed": len(groups) - len(visible) + turned_down, "unmergeable": broken,
            "live": live_count, "staged": staged_count, "held": held}


# --- apply ----------------------------------------------------------------------

def snapshot(store) -> str:
    """tar.gz of the whole vdir under <state>/snapshots/, keeping the newest MAX_SNAPSHOTS."""
    folder = state_dir() / "snapshots"
    folder.mkdir(parents=True, exist_ok=True, mode=0o700)
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    target = folder / f"{stamp}.tar.gz"
    counter = 1
    while target.exists():
        counter += 1
        target = folder / f"{stamp}-{counter}.tar.gz"
    descriptor, temporary = tempfile.mkstemp(prefix="." + target.name + "-", dir=folder)
    try:
        with os.fdopen(descriptor, "wb") as output:
            with tarfile.open(fileobj=output, mode="w:gz") as archive:
                archive.add(store.vdir, arcname="contacts")
                if store.archive_dir.is_dir():
                    archive.add(store.archive_dir, arcname="archive")
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, target)
    finally:
        Path(temporary).unlink(missing_ok=True)
    old = sorted(folder.glob("*.tar.gz"), key=lambda item: (item.stat().st_mtime_ns, item.name))
    for stale in old[:-MAX_SNAPSHOTS]:
        stale.unlink(missing_ok=True)
    return str(target)


def remove_absorbed(members: list, survivor) -> tuple:
    """Delete the live cards a merge absorbed (every member but the survivor). One that changed since it was read is
    kept. Returns (uids deleted, uids kept)."""
    deleted, kept = [], []
    for member in members:
        if member is survivor:
            continue
        try:
            if fingerprint(member.path.stat()) != member.fp:
                kept.append(member.uid)
                continue
            member.path.unlink()
        except FileNotFoundError:
            pass
        deleted.append(member.uid)
    return deleted, kept


# --- merge journal (CONTACTS-HUB.md 9.9) ---------------------------------------------

JOURNAL_ID = re.compile(r"\d{20}-[0-9a-f]{4}\Z")


def journal_dir() -> Path:
    return state_dir() / "merge-journal"


def raw_text(entry):
    """The card file's text exactly as it is now (byte-identical when written back), None when it changed since the
    entry was read."""
    try:
        data = entry.path.read_bytes()
        if fingerprint(entry.path.stat()) != entry.fp:
            return None
        return data.decode("utf-8")
    except (OSError, UnicodeDecodeError):
        return None


def write_journal(record: dict) -> None:
    atomic_write(journal_dir() / f"{record['id']}.json",
                 (json.dumps(record, ensure_ascii=False, indent=1) + "\n").encode("utf-8"))   # mkstemp: mode 0600


def prune_journal() -> None:
    files = sorted(journal_dir().glob("*.json"), key=lambda item: item.name)
    for stale in files[:-MAX_JOURNAL]:
        stale.unlink(missing_ok=True)


def journal_open(source: str, survivor, absorbed: list, fn: str):
    """Write the journal entry BEFORE the absorbed cards are deleted: the survivor's text as it is now and the absorbed
    cards' texts. Returns the record, or None when a card changed since it was read (nothing is journaled then)."""
    previous = raw_text(survivor)
    if previous is None:
        return None
    cards = []
    for member in absorbed:
        text = raw_text(member)
        if text is not None:   # one that changed since it was read is kept by the merge, so it is not absorbed
            cards.append({"uid": member.uid, "fn": member.model["fn"], "vcf": text})
    now = datetime.now(timezone.utc)
    record = {"id": f"{now:%Y%m%d%H%M%S%f}-{secrets.token_hex(2)}", "at": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
              "source": source, "survivor_uid": survivor.uid, "survivor_previous": previous, "survivor_after": None,
              "fn": fn, "absorbed": cards}
    write_journal(record)
    prune_journal()
    return record


def journal_close(store, record: dict, survivor_uid: str, deleted: list) -> None:
    """After the merge: what the survivor looks like now (to tell later whether it changed), and only the absorbed cards
    that were really deleted."""
    path = store.path(survivor_uid)
    try:
        data = path.read_bytes()
        rev = backend.first_text(store.read_card(path), "rev")
        record["survivor_after"] = {"rev": rev, "sha256": hashlib.sha256(data).hexdigest()}
    except (OSError, ContactError):
        record["survivor_after"] = None   # unknown: an undo treats the survivor as changed
    record["absorbed"] = [item for item in record["absorbed"] if item["uid"] in set(deleted)]
    try:
        write_journal(record)
    except OSError:
        pass   # the first write stands; it lists every absorbed card, and an undo refuses cards that exist again


def journal_drop(record) -> None:
    if record is not None:
        (journal_dir() / f"{record['id']}.json").unlink(missing_ok=True)


def journal_entries(uid=None) -> list:
    """Journal entries, newest first, optionally those whose survivor is uid. Unreadable files are skipped."""
    found = []
    for path in sorted(journal_dir().glob("*.json"), key=lambda item: item.name, reverse=True):
        try:
            record = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if (isinstance(record, dict) and record.get("id") == path.stem and JOURNAL_ID.match(path.stem)
                and isinstance(record.get("absorbed"), list) and isinstance(record.get("survivor_uid"), str)
                and isinstance(record.get("survivor_previous"), str)
                and (uid is None or record["survivor_uid"] == uid)):
            found.append(record)
    return found


def journal_view(record: dict) -> dict:
    return {"id": record["id"], "at": record.get("at", ""), "source": record.get("source", ""),
            "survivor": record["survivor_uid"], "fn": record.get("fn", ""),
            "absorbed": [{"uid": item.get("uid", ""), "fn": item.get("fn", "")} for item in record["absorbed"]]}


def merge_journal(uid=None) -> dict:
    """Op merge-journal: the entries an undo can take back, newest first."""
    if uid is not None and not (isinstance(uid, str) and backend.UID_PATTERN.fullmatch(uid)):
        raise ContactError("invalid_request", "uid must be a contact identifier returned by list or search")
    entries = [journal_view(record) for record in journal_entries(uid)]
    return {"entries": entries, "count": len(entries)}


def name_choice(value, kind: str) -> dict:
    """The keep dict of a merge-manual name {given, middle, family, prefix, suffix, fn}. A person's fn is always composed
    from the parts (a given fn is ignored); a business takes fn as its one name."""
    if not isinstance(value, dict) or set(value) - {"given", "middle", "family", "prefix", "suffix", "fn"}:
        raise ContactError("invalid_request", "name must be an object with given, middle, family and fn")
    parts = {key: squash(backend.clean_text(value.get(key), f"name.{key}", maximum=256))
             for key in ("prefix", "given", "middle", "family", "suffix", "fn")}
    if kind == "business":
        fn = parts["fn"] or backend.compose_fn({**parts, "additional": parts["middle"]})
    else:
        fn = backend.compose_fn({**parts, "additional": parts["middle"]}) or backend.squash_spaces(parts["fn"])
    if not fn:
        raise ContactError("invalid_request", "name needs a given name, a family name or fn")
    return {**parts, "fn": fn}


def manual_merge(store, request: dict) -> dict:
    """Op merge-manual (CONTACTS-HUB.md 9.9): {uids:[>=2], name?:{given,middle,family,fn}, tier?:slug|null, kind?}. Replies
    {merge_id, survivor, absorbed, kept, snapshot, contact}.

    The same rule as a Clean up merge of live cards (merge_members with keep = the chosen name): the most complete
    card survives, the other names become NICKNAME, the absorbed uids go into X-GOOSE-MERGED-UID. The tier defaults to the
    closest among the members (null clears it; ignored for a business), the kind to person unless every member is a
    business. One snapshot, a journal entry before anything is deleted, a conflict-aware write."""
    uids = request.get("uids")
    if not isinstance(uids, list) or not all(isinstance(uid, str) for uid in uids):
        raise ContactError("invalid_request", "uids must be a list of contact identifiers")
    if len(uids) < 2:
        raise ContactError("invalid_request", "A merge needs at least two contacts")
    if len(uids) > MAX_MANUAL_MEMBERS:
        raise ContactError("invalid_request", f"A merge takes at most {MAX_MANUAL_MEMBERS} contacts")
    if len(set(uids)) != len(uids):
        raise ContactError("invalid_request", "uids must not repeat a contact")
    tier_list = backend.tiers()
    set_tier = "tier" in request
    tier = request.get("tier") or None
    if tier is not None and tier not in {item["slug"] for item in tier_list}:
        raise ContactError("invalid_request", f"tier must be one of: {', '.join(item['slug'] for item in tier_list)}, or null")
    kind = request.get("kind")
    if kind is not None and kind not in backend.CARD_KINDS:
        raise ContactError("invalid_request", f"kind must be one of: {', '.join(backend.CARD_KINDS)}")

    members = []
    for uid in uids:
        path = store.path(uid)
        if not path.is_file():
            if store.path(uid, archived=True).is_file():
                raise ContactError("archived", "An archived contact cannot be merged; restore it first", uid=uid)
            raise ContactError("not_found", "The contact no longer exists; find it again", uid=uid)
        try:
            fp = fingerprint(path.stat())
            members.append(Entry("live", uid, store.read_card(path), path=path, fp=fp))
        except FileNotFoundError:
            raise ContactError("not_found", "The contact no longer exists; find it again", uid=uid) from None

    result_kind = kind or ("business" if all(member.model["kind"] == "business" for member in members) else "person")
    keep = name_choice(request["name"], result_kind) if request.get("name") is not None else {}
    card, survivor = merge_members(members, "merge", keep={**keep, "kind": result_kind})
    if set_tier and backend.card_kind(card) == "person":
        backend.set_card_tier(card, tier, tier_list)

    snapshot_path = snapshot(store)
    absorbed = [member for member in members if member is not survivor]
    record = journal_open("manual", survivor, absorbed, first_value(card, "fn"))
    if record is None:
        raise ContactError("conflict", "A contact changed while the merge was prepared; nothing was merged")
    try:
        store.write_card(survivor.uid, card, survivor.fp)
    except ContactError:
        journal_drop(record)
        raise
    deleted, kept = remove_absorbed(members, survivor)
    journal_close(store, record, survivor.uid, deleted)
    store.refresh_birthdays()
    model = card_model(store.read_card(store.path(survivor.uid)), survivor.uid, with_photo=False)
    # merge_id, not id: the --serve reply already carries the request's id
    return {"merge_id": record["id"], "survivor": survivor.uid, "absorbed": deleted, "kept": kept,
            "snapshot": snapshot_path, "contact": backend.summary(model)}


def undo_merge(store, merge_id) -> dict:
    """Op merge-undo {id}: put the absorbed cards back and the survivor's previous text. A survivor that changed since the
    merge keeps its changes: the old text becomes a conflict copy next to it instead. Refused while an absorbed uid exists
    again."""
    if not isinstance(merge_id, str) or not JOURNAL_ID.match(merge_id):
        raise ContactError("invalid_request", "id must be a merge id returned by merge-manual or merge-journal")
    record = next((item for item in journal_entries() if item["id"] == merge_id), None)
    if record is None:
        raise ContactError("not_found", "That merge is no longer in the journal")
    absorbed = [item for item in record["absorbed"] if isinstance(item, dict)
                and isinstance(item.get("uid"), str) and isinstance(item.get("vcf"), str)]
    existing = [item["uid"] for item in absorbed if store.path(item["uid"]).exists()]
    if existing:
        raise ContactError("uid_exists", "A merged-away contact exists again; nothing was restored", uids=existing)
    uid = record["survivor_uid"]
    path = store.path(uid)
    after = record.get("survivor_after")
    try:
        unchanged = bool(after) and hashlib.sha256(path.read_bytes()).hexdigest() == after.get("sha256")
    except OSError:
        unchanged = False
    snapshot_path = snapshot(store)
    for item in absorbed:   # absorbed first: a crash in between leaves a duplicate, never a loss
        atomic_write(store.path(item["uid"]), item["vcf"].encode("utf-8"))
    previous = record["survivor_previous"].encode("utf-8")
    conflict_file = None
    if unchanged or not path.exists():
        atomic_write(path, previous)
    else:
        try:
            store.divert_to_conflict(uid, previous)
        except ContactError as exc:
            if exc.code != "conflict":
                raise
            conflict_file = exc.details["conflict_file"]
    (journal_dir() / f"{merge_id}.json").unlink(missing_ok=True)
    store.refresh_birthdays()
    return {"undone": merge_id, "survivor": uid, "restored": [item["uid"] for item in absorbed],
            "survivor_restored": conflict_file is None, "conflict_file": conflict_file, "snapshot": snapshot_path}


def id_list(plan: dict, key: str):
    value = plan.get(key, [])
    if key == "import" and value == "all":
        return "all"
    if not isinstance(value, list) or len(value) > MAX_IDS \
            or not all(isinstance(item, str) and re.fullmatch(r"[0-9a-f]{12}", item) for item in value):
        raise ContactError("invalid_request", f"{key} must be a list of group ids" +
                           (' (or "all")' if key == "import" else ""))
    return value


def unsaved_list(plan: dict) -> dict:
    """{group id: typed name} from [{"id", "fn"}, ...]."""
    value = plan.get("unsaved", [])
    if not isinstance(value, list) or len(value) > MAX_IDS:
        raise ContactError("invalid_request", "unsaved must be a list of {id, fn} objects")
    names = {}
    for item in value:
        if not isinstance(item, dict) or set(item) != {"id", "fn"} or not isinstance(item["id"], str) \
                or not re.fullmatch(r"[0-9a-f]{12}", item["id"]):
            raise ContactError("invalid_request", "unsaved must be a list of {id, fn} objects")
        names.setdefault(item["id"], squash(backend.clean_text(item["fn"], "fn", maximum=256, required=True)))
    return names


def enrich_list(plan: dict) -> tuple:
    """([group ids], {id: add the suggested name?}) from enrich entries: plain ids, or {"id", "names"}."""
    value = plan.get("enrich", [])
    if not isinstance(value, list) or len(value) > MAX_IDS:
        raise ContactError("invalid_request", "enrich must be a list of group ids or {id, names} objects")
    found, names = [], {}
    for item in value:
        if isinstance(item, dict):
            valid = set(item) <= {"id", "names"} and "id" in item and isinstance(item.get("names", True), bool)
            identifier, wanted = item.get("id"), item.get("names", True)
        else:
            valid, identifier, wanted = True, item, True
        if not valid or not isinstance(identifier, str) or not re.fullmatch(r"[0-9a-f]{12}", identifier):
            raise ContactError("invalid_request", "enrich must be a list of group ids or {id, names} objects")
        found.append(identifier)
        names.setdefault(identifier, wanted)
    return found, names


def named_card(card, name: str):
    """A copy of a staged card named by the user; N is split at the last space."""
    card = clone(card)
    clear_properties(card, "fn")
    card.add("fn").value = name
    clear_properties(card, "n")
    given, _, family = name.rpartition(" ")
    card.add("n").value = vobject.vcard.Name(family=family if given else "", given=given or family)
    return card


def apply(store, plan) -> dict:
    keys = ("merge", "reject", "import", "update", "enrich", "archive")
    if not isinstance(plan, dict) or set(plan) - {*keys, "unsaved"}:
        raise ContactError("invalid_request",
                           "apply takes a JSON object with merge, reject, import, update, enrich, archive, unsaved")
    requested = {key: id_list(plan, key) for key in keys if key != "enrich"}
    requested["enrich"], enrich_names = enrich_list(plan)
    typed = unsaved_list(plan)
    groups, _, redundant, *_ = build_groups(store)
    by_id = {group.id: group for group in groups}
    rejected_before = load_decisions()["rejected"]

    skipped = []
    claimed = set()
    jobs = []

    def claim(identifier: str, allowed, action: str):
        group = by_id.get(identifier)
        if group is None:
            skipped.append({"id": identifier, "reason": "unknown_group"})
        elif identifier in claimed:
            skipped.append({"id": identifier, "reason": "duplicate"})
        elif allowed and group.kind not in allowed:
            skipped.append({"id": identifier, "reason": "wrong_kind"})
        else:
            claimed.add(identifier)
            jobs.append((action, group))

    for identifier in requested["merge"]:
        claim(identifier, MERGE_KINDS, "merge")
    for identifier in requested["archive"]:   # unwanted entries (CONTACTS-HUB.md 9.8): archive with the reason "other"
        claim(identifier, {"unwanted"}, "archive")
    if requested["import"] == "all":
        for group in groups:
            if group.kind == "new" and group.id not in rejected_before:
                claim(group.id, {"new"}, "import")
    else:
        for identifier in requested["import"]:
            claim(identifier, {"new"}, "import")
    for identifier in requested["update"]:
        claim(identifier, {"update"}, "update")
    for identifier in requested["enrich"]:
        claim(identifier, {"enrich"}, "enrich")
    for identifier in typed:
        claim(identifier, {"unsaved"}, "unsaved")
    reject = []
    for identifier in requested["reject"]:
        if identifier not in by_id:
            skipped.append({"id": identifier, "reason": "unknown_group"})
        elif identifier in claimed:
            skipped.append({"id": identifier, "reason": "duplicate"})
        else:
            claimed.add(identifier)
            reject.append(by_id[identifier])

    result = {"written": [], "deleted": [], "rejected": [], "snapshot": None,
              "applied": {"merge": 0, "import": 0, "update": 0,
                          **{key: 0 for key in ("enrich", "unsaved", "archive") if key in plan}},
              "skipped": skipped, "failed": []}
    if "archive" in plan:
        result["archived"] = []
    touched = set()
    declined = []  # enrich groups applied without their suggested name: that card must not offer it again
    if jobs:
        result["snapshot"] = snapshot(store)
    for action, group in jobs:
        live = [member for member in group.members if member.kind == "live"]
        if any(member.uid in touched for member in live):
            skipped.append({"id": group.id, "reason": "overlaps_another_group"})
            continue
        names_off = False
        if action == "archive":
            member = group.members[0]
            try:
                store.archive(member.uid, "other", member.fp)
            except ContactError as exc:
                result["failed"].append({"id": group.id, "code": exc.code, "message": exc.message, **exc.details})
                continue
            result["archived"].append(member.uid)
            result["applied"]["archive"] += 1
            touched.add(member.uid)
            continue
        record = None
        try:
            if group.survivor is not None:
                card = group.card
                if action == "enrich" and not enrich_names.get(group.id, True) and "name" in group.changes:
                    card = merge_members(group.members, "update", names=False)[0]
                    names_off = True
                absorbed = [member for member in live if member is not group.survivor]
                if absorbed:   # CONTACTS-HUB.md 9.9: Clean up's merges can be undone like manual ones
                    try:
                        record = journal_open("cleanup", group.survivor, absorbed,
                                              first_value(card, "fn") or group.survivor.model["fn"])
                    except OSError:
                        record = None   # the snapshot above is the safety net
                try:
                    store.write_card(group.survivor.uid, card, group.survivor.fp)
                except ContactError:
                    journal_drop(record)
                    raise
                uid = group.survivor.uid
            else:
                uid = uuid.uuid4().hex
                card = named_card(group.card, typed[group.id]) if action == "unsaved" else group.card
                clear_properties(card, "uid")
                card.add("uid").value = uid
                clear_properties(card, "x-goose-relevant")
                store.write_card(uid, card)
        except ContactError as exc:
            result["failed"].append({"id": group.id, "code": exc.code, "message": exc.message, **exc.details})
            continue
        result["written"].append(uid)
        result["applied"][action] += 1
        if names_off:
            declined.append(group)
        touched.update(member.uid for member in live)
        deleted, kept = remove_absorbed(live, group.survivor)
        for uid in kept:
            result["failed"].append({"id": group.id, "code": "kept",
                                     "message": "A merged-away contact changed meanwhile and was kept", "uid": uid})
        result["deleted"].extend(deleted)
        if record is not None:
            journal_close(store, record, group.survivor.uid, deleted)
        for member in group.members:
            if member.kind == "staged":
                member.path.unlink(missing_ok=True)
    if result["written"] or result["deleted"]:
        for entry in redundant:
            entry.path.unlink(missing_ok=True)
        store.refresh_birthdays()

    if reject or declined:
        decisions = load_decisions()
        stamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        for group in declined:  # a changed source card has another id and resurfaces
            for member in group.members:
                if member.kind == "staged":
                    decisions["rejected"][enrich_id(member)] = {"kind": "enrich", "at": stamp,
                                                               "members": [member.id], "names": False}
        for group in reject:
            decisions["rejected"][group.id] = {"kind": group.kind, "at": stamp,
                                               "members": [member.id for member in group.members]}
            if group.kind == "enrich":  # each source card stays turned down, even if the group changes
                for member in group.members:
                    if member.kind == "staged":
                        decisions["rejected"][enrich_id(member)] = {"kind": "enrich", "at": stamp,
                                                                   "members": [member.id]}
            result["rejected"].append(group.id)
        atomic_write(decisions_path(), (json.dumps(decisions, ensure_ascii=False, indent=1) + "\n").encode("utf-8"))

    for directory, meta in open_batches(store):
        if not any(directory.glob("*.vcf")):
            write_meta(directory, {**meta, "applied": True})
    return result
