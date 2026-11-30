"""The compact contact card other apps embed (CONTACTS-HUB.md 13.1): GET /v1/contacts/{id}/card and the `card` op.

    {id, fn, title, initials, kind, tier:{slug,name,color}|null, photo_hash, last_contact:{channel,at}|null,
     birthday_in_days, nameday_in_days, countries:[{code,flag}], languages:[code], facts:[<=3 short lines],
     next_time:{ask:[<=3], avoid:[<=3]}, ledger:{they_owe:n, i_owe:n}, known:{n,m}}

Built from a card model (backend.card_model) so the HTTP endpoint and the op give the same answer.
"""

from datetime import date
import hashlib
import re

import activity
import backend
import profile_schema
import profiles

# Tier.js PALETTE, closest tier first; with other than seven tiers the ramp is stretched the same way.
PALETTE = ("#F2803A", "#EBA14F", "#E9C75F", "#A8B99A", "#86B5AE", "#9AADB8", "#6A7378")
MAX_LINES = 3
MAX_LINE = 120
FACT_SOURCE = re.compile(r"\s*\[[^\]]*\]\s*\Z")


def initials(text: str) -> str:
    """Tier.js initials(): first letters of the first and last word that starts with a letter, else "?"."""
    parts = [part for part in str(text or "").split() if re.match(r"[A-Za-zÀ-ɏ]", part)]
    if not parts:
        return "?"
    return (parts[0][0] + (parts[-1][0] if len(parts) > 1 else "")).upper()


def tier_of(slug: str):
    tiers = backend.tiers()
    for position, entry in enumerate(tiers):
        if entry["slug"] == slug:
            step = 0 if len(tiers) <= 1 else round(position * (len(PALETTE) - 1) / (len(tiers) - 1))
            return {"slug": slug, "name": entry["name"], "color": PALETTE[min(len(PALETTE) - 1, step)]}
    return None


def clip(text: str) -> str:
    text = " ".join(str(text).split())
    return text if len(text) <= MAX_LINE else text[:MAX_LINE - 1].rstrip() + "…"


def fact_lines(note: str) -> list:
    """The first lines of the NOTE's trailing "Facts:" block, without the "- " and the "[network date]" source."""
    lines = str(note or "").split("\n")
    marks = [at for at, line in enumerate(lines) if line.strip() == "Facts:"]
    if not marks:
        return []
    found = []
    for line in lines[marks[-1] + 1:]:
        if not line.startswith("- "):
            continue
        text = clip(FACT_SOURCE.sub("", line[2:]))
        if text:
            found.append(text)
        if len(found) == MAX_LINES:
            break
    return found


def days_until(stamp: str, today: date):
    """Days from today to the next --MM-DD / YYYY-MM-DD anniversary (0 = today); None when unknown or not a date.
    February 29 counts as February 28 in a common year."""
    found = re.fullmatch(r"(?:\d{4}-|--)(\d{2})-(\d{2})", stamp or "")
    if not found:
        return None
    month, day = int(found.group(1)), int(found.group(2))
    for year in (today.year, today.year + 1):
        target = None
        for attempt in (day, day - 1):
            try:
                target = date(year, month, attempt)
                break
            except ValueError:
                continue
        if target is not None and target >= today:
            return (target - today).days
    return None


def last_contact(model: dict):
    uids = [model["uid"], *model.get("merged_uids", [])]
    rows = [row for row in activity.lookup(uids, model.get("origins", [])) if row.get("last_at") is not None]
    if not rows:
        return None
    newest = max(rows, key=lambda row: row["last_at"])
    return {"channel": newest["channel"], "at": newest["last_at"]}


def build(model: dict, photo_hash: str = "", today: date | None = None) -> dict:
    today = today or date.today()
    decorated = profiles.decorate(model) if model["kind"] != "business" else {"countries": [], "languages": []}
    ledger = {"they_owe": 0, "i_owe": 0}
    for entry in model.get("ledger", []):
        if entry.get("status") != "done" and entry.get("direction") in ledger:
            ledger[entry["direction"]] += 1  # open and late entries; a done one is settled
    known = profile_schema.known(model)
    return {
        "id": model["uid"],
        "fn": model["fn"],
        "title": model["title"],
        "initials": initials(model["fn"]),
        "kind": model["kind"],
        "tier": tier_of(model["tier"]) if model["tier"] else None,
        "photo_hash": photo_hash,
        "last_contact": last_contact(model),
        "birthday_in_days": days_until(model["birthday"], today),
        "nameday_in_days": days_until(model.get("nameday", ""), today),  # a stored name day only, never a suggestion
        "countries": [{"code": item["code"], "flag": item["flag"]} for item in decorated["countries"]],
        "languages": [item["code"] for item in decorated["languages"]],
        "facts": fact_lines(model["note"]),
        "next_time": {"ask": [clip(item) for item in model.get("ask_about", [])[:MAX_LINES]],
                      "avoid": [clip(item) for item in model.get("avoid", [])[:MAX_LINES]]},
        "ledger": ledger,
        "known": {"n": known["n"], "m": known["m"]},
    }


def resolve_uid(store, uid: str):
    """(uid, redirected_from): a merged-away id leads to the card that absorbed it (like the activity op)."""
    path = store.path(uid)  # validates the id
    if path.is_file():
        return uid, None
    targets: dict = {}
    for other in sorted(store.vdir.glob("*.vcf")):
        try:
            text = other.read_text(encoding="utf-8")
        except OSError:
            continue
        if uid in text and not other.is_symlink():
            for old in activity.card_keys(store, other.stem)[0][1:]:
                targets.setdefault(old, other.stem)
    target, hops = targets.get(uid), 0
    while target and not (store.vdir / f"{target}.vcf").is_file() and hops < 16:
        target, hops = targets.get(target), hops + 1
    if not target or not (store.vdir / f"{target}.vcf").is_file():
        raise backend.ContactError("not_found", "No such contact", uid=uid)
    return target, uid


def for_card(store, uid: str, photo_hash: str | None = None) -> dict:
    """The model of one live card and its photo hash, read from disk."""
    card = store.read_card(store.path(uid))
    if photo_hash is None:
        import api  # photo helpers; api imports backend, so not at module scope
        data, _ = api.photo_of(card)
        photo_hash = hashlib.sha256(data).hexdigest() if data else ""
    return build(backend.card_model(card, uid, with_photo=False), photo_hash)


def for_contact(store, uid) -> dict:
    """The `card` op: {"card": {...}} plus "redirected_from" for a merged-away id. Nested because a flat `id` would
    clobber the --serve correlation id."""
    target, redirected = resolve_uid(store, uid)
    reply = {"card": for_card(store, target)}
    if redirected:
        reply["redirected_from"] = redirected
    return reply
