#!/usr/bin/env python3
"""Card-reading helpers shared by the GoOSe Contacts modules: phone keys, Telegram handles, photos and the
compact list entry of one card. The vdir is the only source of truth."""

from __future__ import annotations

import hashlib
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))

import backend  # noqa: E402
import phones  # noqa: E402
import profile_schema  # noqa: E402

TELEGRAM_URL = re.compile(r"(?:https?://)?(?:t\.me|telegram\.me)/@?([A-Za-z0-9_]{1,64})", re.I)
TELEGRAM_RESOLVE = re.compile(r"tg://resolve\?(?:.*&)?domain=([A-Za-z0-9_]{1,64})", re.I)
IMAGE_MAGIC = ((b"\xff\xd8\xff", "image/jpeg"), (b"\x89PNG\r\n\x1a\n", "image/png"),
               (b"GIF8", "image/gif"), (b"RIFF", "image/webp"), (b"BM", "image/bmp"))


# --- card reading ---------------------------------------------------------

def photos_of(card) -> list:
    """[(bytes, content type)] of every embedded PHOTO, in card order (the same order as the contact's `photos`)."""
    found = [photo_of(card, position) for position in range(len(card.contents.get("photo") or []))]
    return [item for item in found if item[0]]


def photo_of(card, position: int = 0) -> tuple:
    """(bytes, content type) of the embedded PHOTO at `position` (the first by default), or (b'', '')."""
    entries = card.contents.get("photo")
    if not entries or position >= len(entries):
        return b"", ""
    prop = entries[position]
    params = getattr(prop, "params", {})
    if {str(v).lower() for v in params.get("VALUE", [])} & {"uri", "url"}:
        return b"", ""
    raw = prop.value
    if isinstance(raw, str):
        squashed = re.sub(r"\s", "", raw)
        if len(squashed) > backend.MAX_PHOTO_BYTES * 2:
            return b"", ""
        try:
            data = backend.base64.b64decode(squashed, validate=False)
        except (ValueError, backend.binascii.Error):
            return b"", ""
    elif isinstance(raw, bytes):
        data = raw
    else:
        return b"", ""
    if not data or len(data) > backend.MAX_PHOTO_BYTES:
        return b"", ""
    for magic, kind in IMAGE_MAGIC:
        if data.startswith(magic):
            return data, kind
    for item in params.get("TYPE", []):
        extension = backend.PHOTO_EXTENSIONS.get(str(item).lower())
        if extension:
            return data, "image/jpeg" if extension == "jpg" else f"image/{extension}"
    return data, "application/octet-stream"


def x_values(card, name: str) -> list:
    return [str(prop.value).strip() for prop in card.contents.get(name, []) if str(prop.value).strip()]


def telegram_handles(card) -> list:
    found = []
    for prop in card.contents.get("impp", []):
        service = ""
        for key, values in prop.params.items():
            if key.upper() == "X-SERVICE-TYPE":
                service = " ".join(str(v) for v in values).lower()
        value = str(prop.value).strip()
        if "telegram" not in service and not re.match(r"(?:https?://)?(?:t\.me|telegram\.me)/|tg:", value, re.I):
            continue
        match = TELEGRAM_URL.match(value) or TELEGRAM_RESOLVE.match(value)
        handle = match.group(1) if match else value.removeprefix("telegram:").lstrip("@")
        if re.fullmatch(r"[A-Za-z0-9_]{1,64}", handle) and handle not in found:
            found.append(handle)
    return found


def phone_value(raw: str) -> str:
    return phones.normalize(raw) or raw


def phone_key(raw: str) -> str:
    """E.164 when parseable, else the digits as written (compared only against the same)."""
    normal = phones.normalize(raw)
    return normal or "raw:" + re.sub(r"\D", "", raw)


def build_entry(card, uid: str) -> dict:
    model = backend.card_model(card, uid)
    data, _ = photo_of(card)
    photo_list = photos_of(card)
    telegram = telegram_handles(card)
    phone_list = [phone_value(item["value"]) for item in model["phones"]]
    email_list = [item["value"] for item in model["emails"]]
    summary = {"id": uid, "fn": model["fn"], "given": model["n"]["given"],
               "family": model["n"]["family"], "phones": phone_list, "emails": email_list,
               "telegram": telegram, "birthday": model["birthday"],
               "sources": x_values(card, "x-goose-source"),
               "photo_hash": hashlib.sha256(data).hexdigest() if data else "",
               "rev": model.get("rev", ""),
               # CONTACTS-HUB.md 9.1: tier is a slug ("" for none), kind person|business.
               "tier": model["tier"], "kind": model["kind"], "archived": bool(model["archive"])}
    full = dict(summary)
    full.update({"nicknames": model["nicknames"], "org": model["org"], "title": model["title"],
                 "url": model["url"], "note": model["note"], "addresses": model["addresses"],
                 "phone_entries": [{"value": phone_value(item["value"]), "types": item["types"]}
                                   for item in model["phones"]],
                 "email_entries": model["emails"],
                 "origins": x_values(card, "x-goose-origin"),
                 "merged_uids": x_values(card, "x-goose-merged-uid"),
                 "archive": model["archive"],
                 # CONTACTS-HUB.md 10: the name parts (title = prefix, post-nominals = suffix) and the profile fields,
                 # generated from profile_schema.json (pronouns, country, languages, met, since, relations, education,
                 # interests, socials).
                 "name_parts": {"prefix": model["name_parts"]["prefix"], "given": model["name_parts"]["given"],
                                "middle": model["name_parts"]["middle"], "family": model["name_parts"]["family"],
                                "suffix": model["name_parts"]["suffix"]},
                 # CONTACTS-HUB.md 11: the sha256 of every embedded photo, in card order; /v1/contacts/<id>/photo?n=<i> serves
                 # the i-th (the first without n)
                 "photo_hashes": [hashlib.sha256(item[0]).hexdigest() for item in photo_list],
                 **{key: model[key] for key in profile_schema.STORED_KEYS}})
    return {"summary": summary, "full": full,
            "keys": {"phones": sorted({phone_key(item["value"]) for item in model["phones"]}),
                     "emails": sorted({value.casefold() for value in email_list}),
                     "telegram": sorted({value.casefold() for value in telegram})},
            "names": [value.casefold() for value in
                      [model["fn"], model["n"]["given"], model["n"]["family"], *model["nicknames"],
                       f"{model['n']['given']} {model['n']['family']}"] if value]}
