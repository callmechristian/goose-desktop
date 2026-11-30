"""Broad cleanup: classification, triage suggestions and the mail gate (CONTACTS-HUB.md section 9).

Heuristics run first and cost nothing: role addresses (info@, no-reply@, ...) and a built-in list of
disposable mail domains mark a contact automated or temporary. What is left goes to Haiku through
llm.py (caps, log, untrusted-input wrapping), about BATCH contacts per call; the strictly validated
answers are stored in <state>/goose-contacts/triage.db as suggestions per contact, each with the card
REV it was computed from. `triage` lists the pending ones, `triage-apply` writes the user's decisions
through the Store's conflict-aware path after one snapshot. The mail enricher uses `gate` to keep
automated, temporary and spam senders out of staging.

No message body is ever read here: mail threads contribute their subjects only.
"""

from __future__ import annotations

from contextlib import closing
from datetime import datetime, timedelta, timezone
import difflib
import json
import os
from pathlib import Path
import re
import sqlite3
import unicodedata
from urllib.parse import quote

import phonenumbers

import activity
import backend
from backend import ContactError
import llm
import phones
import sources

BATCH = 10
# Bump when TASK changes what a tier means: pending person suggestions made under an older prompt are
# recomputed by `classify` (accepted and skipped ones are never touched). 2: tier = familiarity (CONTACTS-HUB.md 9.7).
PROMPT_VERSION = 2
KINDS = ("person", "business", "automated", "temporary", "spam")
# The archive reason that goes with a suggested kind that is not a real contact.
ARCHIVE_KINDS = {"automated": "automated", "temporary": "temporary", "spam": "spam"}
MAX_SUBJECTS = 5
MAX_SUBJECT_CHARS = 100
MAX_REASON = 80
MAX_NOTE_ADD = 200
MAX_FAILURES = 3  # consecutive unusable replies before a run stops asking
GATE_TTL_DAYS = 60
MAX_ITEMS = 2000
MIN_NAME_OVERLAP = 0.8  # a name fix must be made of the old name's own letters

# CONTACTS-HUB.md 9.2: local parts that nobody personally writes from.
ROLE_LOCALS = frozenset({
    "info", "no-reply", "noreply", "support", "contact", "hello", "team", "admin", "office", "sales",
    "billing", "notifications", "newsletter", "news", "service", "help", "mailer-daemon", "postmaster"})
ROLE_TOKENS = frozenset({"info", "no", "reply", "noreply", "support", "contact", "hello", "team", "admin",
                         "office", "sales", "billing", "notifications", "newsletter", "news", "service",
                         "help", "mailer", "daemon", "postmaster"})
NOREPLY = re.compile(r"(?:no|do-?not)[-._]?reply|donotreply", re.I)
# Roles that are automated even on a card that also has a phone number.
STRONG_ROLES = frozenset({"no-reply", "mailer-daemon", "postmaster", "notifications", "newsletter"})

# Well-known throwaway mail services (a constant on purpose: no network, no updates).
DISPOSABLE_DOMAINS = frozenset("""
mailinator.com guerrillamail.com guerrillamail.net guerrillamail.org guerrillamail.biz guerrillamail.de
guerrillamailblock.com grr.la sharklasers.com 10minutemail.com 10minutemail.net minuteinbox.com
temp-mail.org temp-mail.io tempmail.com tempmail.net tempmailo.com tempr.email tempail.com tmpmail.org
tmpmail.net throwawaymail.com yopmail.com yopmail.fr yopmail.net getnada.com nada.email dispostable.com
maildrop.cc trashmail.com trashmail.net trashmail.de mailnesia.com mintemail.com fakeinbox.com
spamgourmet.com mytemp.email tempinbox.com emailondeck.com mohmal.com burnermail.io discard.email
mailcatch.com spambox.us spam4.me jetable.org incognitomail.com moakt.com mail.tm inboxkitten.com
harakirimail.com emailfake.com fakemail.net dropmail.me mailtemp.net spamex.com mailforspam.com
binkmail.com safetymail.info getairmail.com crazymailing.com owlymail.com
""".split())

TASK = (
    "TASK: sort the contacts of a personal address book for a cleanup.\n"
    "The data holds one JSON object per line, one contact each, with a short \"id\". For every contact "
    "decide:\n"
    "- kind: person (an individual human), business (a company, shop, service or organisation, even if "
    "a human writes for it), automated (a no-reply, notification, newsletter or system sender, or a role "
    "mailbox nobody writes personally), temporary (a disposable or throwaway address), spam (unsolicited "
    "bulk mail, phishing or scams).\n"
    "- tier: only for a person, else null. How well the user knows them, one of:\n"
    "{tiers}\n"
    "  The tier is FAMILIARITY: how well the user knows this person, never how often they talk. "
    "Activity is only evidence that they know each other: messages in both directions show a real "
    "relationship, and a long two-way history over years suggests a closer tier than a short one. "
    "Old or stopped contact NEVER lowers a tier: close friends who rarely talk are still close "
    "friends. Someone who only ever wrote to the user is at most the furthest tier. Use null when the "
    "data has no signal; never guess family, inner or close without clear two-way history.\n"
    "- confidence: 0 to 1, how sure you are of your kind and tier.\n"
    "- name_fix: null, or {{\"fn\": \"\", \"given\": \"\", \"family\": \"\"}} when the saved name is "
    "messy: fix the casing, remove emoji, digits and decorations, move words like \"Dari's mom\" out. "
    "Keep the same person: use only the letters already in the name, never add or change a name.\n"
    "- note_add: null, or the text you moved out of the name that is worth keeping (\"Dari's mom\").\n"
    "- reason: at most 80 characters, plain words, why.\n"
    "Return exactly this JSON object, with one result per contact and the same ids:\n"
    "{{\"results\": [{{\"id\": \"c1\", \"kind\": \"person\", \"tier\": null, \"confidence\": 0.5, "
    "\"name_fix\": null, \"note_add\": null, \"reason\": \"\"}}]}}\n"
    "Fields: emails carry only the domain and whether the part before the @ looks like a role; "
    "subjects are subject lines of recent mail threads; activity counts messages per channel."
)


# --- heuristics -------------------------------------------------------------------

def split_address(addr: str) -> tuple:
    local, _, domain = str(addr).strip().casefold().rpartition("@")
    return local, domain


def role_of(local: str) -> str:
    """The role a local part stands for ('' when it looks like a person's own address)."""
    local = local.split("+")[0].strip()
    if NOREPLY.match(local) and len(local) <= 30:
        return "no-reply"
    if local in ROLE_LOCALS:
        return local
    tokens = [token.rstrip("0123456789") for token in re.split(r"[._-]+", local) if token]
    if tokens and all(token in ROLE_TOKENS for token in tokens):
        return "-".join(tokens)
    return ""


def disposable_domain(domain: str) -> str:
    """The listed disposable domain this one is (or a subdomain of), else ''."""
    domain = domain.strip().strip(".").casefold()
    parts = domain.split(".")
    for start in range(len(parts) - 1):
        candidate = ".".join(parts[start:])
        if candidate in DISPOSABLE_DOMAINS:
            return candidate
    return ""


def address_flag(addr: str):
    """(kind, reason, strong) for one address, or None."""
    local, domain = split_address(addr)
    if not domain:
        return None
    listed = disposable_domain(domain)
    if listed:
        return "temporary", f"disposable address ({listed})", True
    role = role_of(local)
    if role:
        return "automated", f"role address ({role}@)", role in STRONG_ROLES
    return None


# Automated relay addresses: never worth a place on a card (a Google Chat relay, a GitHub or
# booking-site proxy). Small on purpose; role addresses such as info@ are NOT in here.
UUID_LOCAL = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
LONG_LOCAL = re.compile(r"[0-9a-z]{20,}")
# A first domain label that marks a relay or notification host (bounce* matches by prefix).
RELAY_LABELS = frozenset({"notifications", "notification", "reply", "mailer", "messaging", "relay",
                          "noreply", "no-reply"})
# Exact hosts, and hosts any subdomain of which is a relay.
RELAY_DOMAINS = frozenset({"guest.booking.com", "m.facebookmail.com", "facebookmail.com"})
RELAY_SUFFIXES = (".noreply.github.com", ".amazonses.com", ".sendgrid.net", ".mailgun.org",
                  ".mandrillapp.com", ".privaterelay.appleid.com")


def automated_address(addr) -> str | None:
    """Why this address is an automated relay (nobody writes from it), or None.

    Flags a UUID or 20+ character machine-looking local part (hex, or letters mixed with digits;
    a long purely alphabetic name is left alone), a no-reply style local part, and relay or
    notification domains. Role addresses (info@, contact@) are not flagged.
    """
    local, domain = split_address(addr or "")
    if not domain:
        return None
    base = local.split("+")[0].strip()
    if UUID_LOCAL.fullmatch(base):
        return "relay address (id-like)"
    if LONG_LOCAL.fullmatch(base) and (re.fullmatch(r"[0-9a-f]+", base) or re.search(r"\d", base)):
        return "relay address (machine-made name)"
    if role_of(base) == "no-reply" or NOREPLY.search(base):
        return "no-reply address"
    domain = domain.strip(".")
    first = domain.split(".")[0]
    if domain in RELAY_DOMAINS or domain.endswith(tuple(RELAY_SUFFIXES)) or domain.endswith(".guest.booking.com") \
            or first in RELAY_LABELS or first.startswith("bounce"):
        if "." in domain:
            return f"relay domain ({domain})"
    return None


def heuristic(emails, has_phone: bool = False):
    """{"kind", "reason"} when every address of a contact is a throwaway or a role mailbox, else None.

    A role address on a card that also has a phone number is left to the model unless it is a
    no-reply style address: "info@shop.ro" with a phone is probably a business, not automation.
    """
    flags = [address_flag(addr) for addr in emails]
    if not flags or any(flag is None for flag in flags):
        return None
    if has_phone and not all(flag[2] for flag in flags):
        return None
    temporary = [flag for flag in flags if flag[0] == "temporary"]
    chosen = temporary[0] if temporary else flags[0]
    return {"kind": chosen[0], "reason": chosen[1]}


# --- the store ----------------------------------------------------------------------

SCHEMA = """
CREATE TABLE IF NOT EXISTS suggestions (
    uid         TEXT PRIMARY KEY,
    rev         TEXT NOT NULL,
    kind        TEXT NOT NULL,
    tier        TEXT,
    confidence  REAL NOT NULL,
    name_fix    TEXT,
    note_add    TEXT,
    reason      TEXT NOT NULL DEFAULT '',
    source      TEXT NOT NULL,
    status      TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'skipped')),
    created_at  TEXT NOT NULL,
    decided_at  TEXT,
    prompt_version INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS suggestions_by_status ON suggestions (status);
CREATE TABLE IF NOT EXISTS gate (
    addr    TEXT PRIMARY KEY,
    kind    TEXT NOT NULL,
    reason  TEXT NOT NULL DEFAULT '',
    source  TEXT NOT NULL,
    at      TEXT NOT NULL
);
"""


def db_path() -> Path:
    return backend.state_dir() / "triage.db"


def open_db() -> sqlite3.Connection:
    path = db_path()
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    existed = path.exists()
    connection = sqlite3.connect(path, timeout=10)
    connection.row_factory = sqlite3.Row
    connection.executescript(SCHEMA)
    if "prompt_version" not in {row[1] for row in connection.execute("PRAGMA table_info(suggestions)")}:
        # A database from before PROMPT_VERSION: its suggestions count as made under prompt 0.
        connection.execute("ALTER TABLE suggestions ADD COLUMN prompt_version INTEGER NOT NULL DEFAULT 0")
    connection.execute("PRAGMA user_version = 2")
    connection.commit()
    if not existed:
        os.chmod(path, 0o600)
    return connection


def now_stamp() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def save_suggestion(db, uid: str, rev: str, found: dict) -> None:
    db.execute(
        "INSERT OR REPLACE INTO suggestions (uid, rev, kind, tier, confidence, name_fix, note_add, reason,"
        " source, status, created_at, decided_at, prompt_version) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?, NULL, ?)",
        (uid, rev, found["kind"], found.get("tier"), float(found.get("confidence", 1.0)),
         json.dumps(found["name_fix"], ensure_ascii=False) if found.get("name_fix") else None,
         found.get("note_add"), found.get("reason", ""), found.get("source", "model"), now_stamp(), PROMPT_VERSION))


def suggestion_view(row) -> dict:
    return {"kind": row["kind"], "tier": row["tier"], "confidence": row["confidence"],
            "name_fix": json.loads(row["name_fix"]) if row["name_fix"] else None,
            "note_add": row["note_add"], "reason": row["reason"], "source": row["source"],
            "archive": ARCHIVE_KINDS.get(row["kind"]), "at": row["created_at"]}


# --- reading the vdir -----------------------------------------------------------------

def scan(store) -> list:
    """Every readable live card: {uid, card, model, fp, triaged}. triaged: the user already has a tier or kind set."""
    found = []
    for path in sorted(store.vdir.glob("*.vcf")):
        if not path.is_file() or path.is_symlink():
            continue
        try:
            fp = backend.fingerprint(path.stat())
            card = store.read_card(path)
            model = backend.card_model(card, path.stem, with_photo=False)
        except (ContactError, OSError):
            continue
        found.append({"uid": path.stem, "card": card, "model": model, "fp": fp,
                      "triaged": bool(backend.card_tier(card) or backend.first_text(card, "x-goose-kind"))})
    return found


# --- the model's input ---------------------------------------------------------------

def day(stamp) -> str:
    try:
        return datetime.fromtimestamp(float(stamp)).strftime("%Y-%m-%d")
    except (TypeError, ValueError, OverflowError, OSError):
        return ""


def activity_view(rows: list) -> list:
    return [{"channel": row["channel"], "first": day(row["first_at"]), "last": day(row["last_at"]),
             "total": row["count_total"], "last_90_days": row["count_90d"],
             "sent": row["sent"], "received": row["received"]} for row in rows]


def email_view(addr: str) -> dict:
    local, domain = split_address(addr)
    return {"domain": domain, "role": bool(role_of(local))}


def phone_countries(phone_values) -> list:
    found = []
    for raw in phone_values:
        normal = phones.normalize(raw)
        if not normal:
            continue
        try:
            number = phonenumbers.parse(normal, None)
        except phonenumbers.NumberParseException:
            continue
        region = phonenumbers.region_code_for_number(number) or f"+{number.country_code}"
        if region not in found:
            found.append(region)
    return found


def clean_subject(text) -> str:
    text = re.sub(r"\s+", " ", llm.CONTROL_CHARS.sub(" ", str(text or ""))).strip()
    return text[:MAX_SUBJECT_CHARS]


def thread_key(subject: str) -> str:
    return re.sub(r"^(?:(?:re|fwd?|aw|sv|tr)\s*:\s*)+", "", subject.casefold()).strip()


def mail_subjects(addresses, per: int = MAX_SUBJECTS) -> dict:
    """{address: [subject, ...]}: the newest distinct thread subjects with each address, never a body.
    Mailgoose is opened read-only; a missing database or an unknown layout means no subjects."""
    wanted = [addr.strip().casefold() for addr in addresses if addr and addr.strip()]
    path = sources.mailgoose_path()
    if not wanted or not path.is_file():
        return {}
    found: dict = {}
    try:
        with closing(sqlite3.connect(f"file:{quote(str(path))}?mode=ro", uri=True, timeout=5)) as db:
            db.execute("PRAGMA query_only = ON")
            columns = {row[1] for row in db.execute("PRAGMA table_info(gm_messages)")}
            if not {"subject", "sender", "to_addr", "internaldate", "is_mine"} <= columns:
                return {}
            for addr in wanted:
                rows = db.execute(
                    "SELECT subject, internaldate FROM gm_messages WHERE sender = ? AND is_mine = 0 "
                    "UNION ALL SELECT subject, internaldate FROM gm_messages WHERE is_mine = 1 "
                    "AND instr(lower(to_addr), ?) > 0 ORDER BY internaldate DESC LIMIT 40", (addr, addr))
                seen, subjects = set(), []
                for subject, _ in rows:
                    subject = clean_subject(subject)
                    key = thread_key(subject)
                    if subject and key not in seen:
                        seen.add(key)
                        subjects.append(subject)
                    if len(subjects) >= per:
                        break
                if subjects:
                    found[addr] = subjects
    except sqlite3.Error:
        return {}
    return found


def accepted_facts(uids) -> dict:
    """{uid: [fact text, ...]} from facts.db (read-only; none when the file does not exist)."""
    import facts
    path = facts.facts_path()
    uids = [uid for uid in uids if uid]
    if not uids or not path.is_file():
        return {}
    found: dict = {}
    try:
        with closing(sqlite3.connect(f"file:{quote(str(path))}?mode=ro", uri=True, timeout=5)) as db:
            db.execute("PRAGMA query_only = ON")
            rows = db.execute(
                f"SELECT contact_uid, text FROM facts WHERE status = 'accepted' AND contact_uid IN "
                f"({','.join('?' * len(uids))}) ORDER BY id", uids).fetchall()
    except sqlite3.Error:
        return {}
    for uid, text in rows:
        if len(found.setdefault(uid, [])) < 5:
            found[uid].append(clean_subject(text)[:120])
    return found


def describe_contact(item: dict, subjects: dict, facts_by_uid: dict) -> dict:
    """The model's view of one live contact (no bodies, no full addresses, no raw numbers)."""
    model = item["model"]
    addresses = [entry["value"] for entry in model["emails"]]
    rows = activity.lookup([model["uid"], *model["merged_uids"]], model["origins"])
    threads = []
    for addr in addresses:
        for subject in subjects.get(addr.casefold(), []):
            if subject not in threads:
                threads.append(subject)
    view = {"name": model["fn"], "org": model["org"], "title": model["title"],
            "emails": [email_view(addr) for addr in addresses],
            "phone_countries": phone_countries([entry["value"] for entry in model["phones"]]),
            "sources": model["sources"], "activity": activity_view(rows),
            "facts": facts_by_uid.get(model["uid"], []), "subjects": threads[:MAX_SUBJECTS]}
    return {key: value for key, value in view.items() if value not in ("", [], None)}


def tier_lines(tier_list: list) -> str:
    return "\n".join(f"  {item['slug']}: {item['name']}" for item in tier_list)


def build_prompt(entries: dict, tier_list: list) -> str:
    """entries: {short id: view}. The contacts go in one fenced data block, one JSON object per line."""
    tag = llm.fence()
    lines = [json.dumps({"id": key, **view}, ensure_ascii=False, separators=(",", ":"))
             for key, view in entries.items()]
    return "\n\n".join([TASK.format(tiers=tier_lines(tier_list)),
                        llm.data_block("contacts", "\n".join(lines), tag),
                        "Reply with the JSON object only."])


# --- validating the reply ---------------------------------------------------------------

def letters(text: str) -> str:
    folded = unicodedata.normalize("NFKD", text)
    return "".join(char for char in folded.casefold() if char.isalpha() and not unicodedata.combining(char))


def plain_name(value, maximum: int):
    """A name part without digits, symbols, emoji, links or address-like text, or None."""
    text = llm.plain_line(value, maximum)
    if text is None or "@" in text or llm.URL_LIKE.search(text) or llm.instruction_like(text):
        return None
    if any(char.isdigit() or unicodedata.category(char) in ("So", "Sk", "Cs", "Co", "Cn") for char in text):
        return None
    return text


def valid_name_fix(old: str, fix):
    """{fn, given, family} when the fix is the same name cleaned up, else None.

    The new name must be made of the old name's letters (MIN_NAME_OVERLAP of them, in order): casing,
    emoji, digits and words moved out are fine; a different person is not.
    """
    if not isinstance(fix, dict) or set(fix) - {"fn", "given", "family"}:
        return None
    fn = plain_name(fix.get("fn"), 128)
    given = plain_name(fix["given"], 64) if fix.get("given") else ""
    family = plain_name(fix["family"], 64) if fix.get("family") else ""
    if fn is None or given is None or family is None:
        return None
    wanted, have = letters(fn), letters(old)
    if len(wanted) < 2 or fn == old.strip():
        return None
    matched = sum(block.size for block in difflib.SequenceMatcher(None, have, wanted, autojunk=False)
                  .get_matching_blocks())
    if matched / len(wanted) < MIN_NAME_OVERLAP:
        return None
    parts = letters(given + family)
    if parts and sum(block.size for block in difflib.SequenceMatcher(None, wanted, parts, autojunk=False)
                     .get_matching_blocks()) / len(parts) < MIN_NAME_OVERLAP:
        return None
    if not (given or family):
        head, _, tail = fn.rpartition(" ")
        given, family = (head, tail) if head else (tail, "")
    return {"fn": fn, "given": given, "family": family}


def clean_result(item, names: dict, slugs: set) -> tuple:
    """(suggestion | None, notes). names: {short id: current name}. Notes count what was dropped."""
    notes = {"tier": 0, "name_fix": 0}
    if not isinstance(item, dict) or set(item) - {"id", "kind", "tier", "confidence", "name_fix",
                                                  "note_add", "reason"}:
        return None, notes
    kind = item.get("kind")
    confidence = item.get("confidence")
    if kind not in KINDS or isinstance(confidence, bool) or not isinstance(confidence, (int, float)) \
            or not 0 <= confidence <= 1:
        return None, notes
    tier = item.get("tier")
    if tier is not None and (not isinstance(tier, str) or tier not in slugs):
        notes["tier"] = 1
        tier = None
    if kind != "person":
        tier = None  # only people have tiers
    name_fix = None
    if item.get("name_fix") is not None:
        name_fix = valid_name_fix(names.get(item.get("id"), ""), item["name_fix"])
        notes["name_fix"] = int(name_fix is None)
    note = llm.plain_line(item.get("note_add"), MAX_NOTE_ADD) if item.get("note_add") is not None else None
    if note and (llm.URL_LIKE.search(note) or llm.instruction_like(note)):
        note = None
    reason = llm.plain_line(item.get("reason"), 400) or ""
    if llm.instruction_like(reason):
        reason = ""
    if len(reason) > MAX_REASON:
        reason = reason[:MAX_REASON - 1].rstrip() + "…"
    return {"kind": kind, "tier": tier, "confidence": float(confidence), "name_fix": name_fix,
            "note_add": note, "reason": reason, "source": "model"}, notes


def clean_reply(answer, names: dict, tier_list: list):
    """({short id: suggestion}, counts) for a well-formed reply; None when its shape is wrong.

    A result with an unknown id or a bad kind or confidence is dropped (that contact is asked again
    next time); an unknown tier becomes null and an implausible name fix is discarded.
    """
    if not isinstance(answer, dict) or set(answer) != {"results"} or not isinstance(answer["results"], list):
        return None
    slugs = {item["slug"] for item in tier_list}
    found, counts = {}, {"invalid": 0, "bad_tier": 0, "bad_name_fix": 0}
    for item in answer["results"][:len(names) * 2]:
        identifier = item.get("id") if isinstance(item, dict) else None
        if not isinstance(identifier, str) or identifier not in names or identifier in found:
            counts["invalid"] += 1
            continue
        result, notes = clean_result(item, names, slugs)
        if result is None:
            counts["invalid"] += 1
            continue
        found[identifier] = result
        counts["bad_tier"] += notes["tier"]
        counts["bad_name_fix"] += notes["name_fix"]
    return found, counts


# --- classify ----------------------------------------------------------------------------

def batches(items: list, size: int = BATCH):
    for start in range(0, len(items), size):
        yield items[start:start + size]


def outdated(row) -> bool:
    """A pending person suggestion the model made under an older prompt (heuristic ones do not depend on it)."""
    return row["status"] == "pending" and row["source"] == "model" and row["kind"] == "person" \
        and row["prompt_version"] != PROMPT_VERSION


def classify(store, limit=None) -> dict:
    """`desktop-contacts classify`: suggestions for contacts without a current one. Re-runnable.

    A contact needs work when it has no suggestion, or a pending one computed from an older REV or (for a
    person) under an older PROMPT_VERSION. Decided suggestions and contacts the user already gave a tier
    or kind are left alone.
    Heuristics are free; `limit` caps how many contacts go to the model.
    """
    if limit is not None and (type(limit) is not int or limit < 0):
        raise ContactError("invalid_request", "limit must be a non-negative integer")
    tier_list = backend.tiers()
    cards = scan(store)
    counts = {"contacts": len(cards), "already_triaged": 0, "decided": 0, "current": 0, "heuristic": 0,
              "asked": 0, "classified": 0, "invalid": 0, "missing": 0, "bad_tier": 0, "bad_name_fix": 0,
              "left": 0, "outdated": 0}
    with closing(open_db()) as db:
        known = {row["uid"]: row for row in db.execute(
            "SELECT uid, rev, status, kind, source, prompt_version FROM suggestions")}
        live = {item["uid"] for item in cards}
        gone = [uid for uid, row in known.items() if row["status"] == "pending" and uid not in live]
        for uid in gone:  # merged away or deleted since: nothing left to decide
            db.execute("DELETE FROM suggestions WHERE uid = ?", (uid,))
        todo = []
        for item in cards:
            uid, model = item["uid"], item["model"]
            row = known.get(uid)
            if item["triaged"]:
                counts["already_triaged"] += 1
                if row is not None and row["status"] == "pending":  # the user decided by hand meanwhile
                    db.execute("UPDATE suggestions SET status = 'skipped', decided_at = ? WHERE uid = ?",
                               (now_stamp(), uid))
            elif row is not None and row["status"] != "pending":
                counts["decided"] += 1
            elif row is not None and row["rev"] == model.get("rev", "") and not outdated(row):
                counts["current"] += 1
            else:
                if row is not None and row["rev"] == model.get("rev", ""):
                    counts["outdated"] += 1
                found = heuristic([entry["value"] for entry in model["emails"]], bool(model["phones"]))
                if found:
                    save_suggestion(db, uid, model.get("rev", ""),
                                    {**found, "tier": None, "confidence": 1.0, "source": "heuristic"})
                    counts["heuristic"] += 1
                else:
                    todo.append(item)
        db.commit()
        if limit is not None:
            counts["left"] = max(0, len(todo) - limit)
            todo = todo[:limit]
        todo.sort(key=lambda item: (item["model"]["fn"].casefold(), item["uid"]))
        run = llm.Run()
        failures = 0
        try:
            for group in batches(todo):
                run.check()
                subjects = mail_subjects([entry["value"] for item in group for entry in item["model"]["emails"]])
                facts_by_uid = accepted_facts([item["uid"] for item in group])
                entries = {f"c{number}": describe_contact(item, subjects, facts_by_uid)
                           for number, item in enumerate(group, 1)}
                by_id = {f"c{number}": item for number, item in enumerate(group, 1)}
                names = {key: item["model"]["fn"] for key, item in by_id.items()}
                counts["asked"] += len(group)
                reply = clean_reply(run.ask(build_prompt(entries, tier_list), "triage", {"contacts": len(group)}),
                                    names, tier_list)
                if reply is None:
                    counts["invalid"] += len(group)
                    failures += 1
                    if failures >= MAX_FAILURES:
                        break
                    continue
                failures = 0
                results, notes = reply
                for key in ("invalid", "bad_tier", "bad_name_fix"):
                    counts[key] += notes[key]
                for key, result in results.items():
                    save_suggestion(db, by_id[key]["uid"], by_id[key]["model"].get("rev", ""), result)
                    counts["classified"] += 1
                counts["missing"] += len(group) - len(results)
                db.commit()
        except llm.LlmCapReached:
            pass
        db.commit()
        counts["left"] += len(todo) - counts["classified"]
        pending = db.execute("SELECT COUNT(*) FROM suggestions WHERE status = 'pending'").fetchone()[0]
    summary = run.summary()
    return {**counts, "pending": pending, "capped": summary["capped"], "llm": summary}


# --- triage list ---------------------------------------------------------------------------

def list_pending(store) -> dict:
    """`triage`: pending suggestions joined with the contact and its activity, clearest first.

    A name that says how the person is related ("Mama") is surfaced as `kinship`, a hint that they may be family;
    it never changes the suggestion. Suggestions computed from an older version of the card are not listed
    (counted in `stale`; run `classify` to refresh them).
    """
    import names   # lazy: names imports this module
    tier_list = backend.tiers()
    cards = scan(store)
    by_uid = {item["uid"]: item for item in cards}
    with closing(open_db()) as db:
        rows = db.execute("SELECT * FROM suggestions WHERE status = 'pending'").fetchall()
        decided = {row["uid"] for row in db.execute("SELECT uid FROM suggestions WHERE status <> 'pending'")}
    fresh, stale = [], 0
    for row in rows:
        item = by_uid.get(row["uid"])
        if item is None or item["triaged"]:  # gone, or the user set a tier or kind by hand since
            continue
        if row["rev"] != item["model"].get("rev", ""):
            stale += 1
            continue
        fresh.append((row, item))
    for _, item in fresh:  # the avatar the list shows
        item["model"]["photo"] = backend.extract_photo(item["card"], item["uid"])
    summaries = {summary["uid"]: summary for summary in store.summaries([item["model"] for _, item in fresh])}
    listed = []
    for row, item in fresh:
        model = item["model"]
        contact = {**summaries[row["uid"]],
                   "phones": [phones.normalize(entry["value"]) or entry["value"] for entry in model["phones"]],
                   "emails": [entry["value"] for entry in model["emails"]], "title": model["title"],
                   "sources": model["sources"], "note": model["note"][:160]}
        listed.append({"uid": row["uid"], "contact": contact, "suggestion": suggestion_view(row),
                       "kinship": names.kinship_word(model["fn"]),
                       "activity": activity.lookup([row["uid"], *model["merged_uids"]], model["origins"])})
    listed.sort(key=lambda entry: (-entry["suggestion"]["confidence"],
                                   0 if entry["suggestion"]["archive"] else 1,
                                   entry["contact"]["fn"].casefold(), entry["uid"]))
    suggested = {row["uid"] for row in rows}
    unclassified = sum(1 for item in cards if not item["triaged"] and item["uid"] not in decided
                       and item["uid"] not in suggested)
    return {"items": listed, "count": len(listed), "stale": stale, "unclassified": unclassified,
            "tiers": tier_list}


# --- triage-apply --------------------------------------------------------------------------

ITEM_KEYS = {"uid", "tier", "kind", "name", "note_add", "archive", "skip"}


def parse_items(plan) -> list:
    if not isinstance(plan, dict) or set(plan) != {"items"} or not isinstance(plan["items"], list) \
            or len(plan["items"]) > MAX_ITEMS:
        raise ContactError("invalid_request", "triage-apply takes {\"items\": [{uid, tier?, kind?, name?, "
                                              "note_add?, archive?}]}")
    slugs = {item["slug"] for item in backend.tiers()}
    items = []
    for raw in plan["items"]:
        if not isinstance(raw, dict) or set(raw) - ITEM_KEYS or not isinstance(raw.get("uid"), str) \
                or not backend.UID_PATTERN.fullmatch(raw["uid"]):
            raise ContactError("invalid_request", "Each item needs a uid and any of: tier, kind, name, "
                                                  "note_add, archive, skip")
        item = {"uid": raw["uid"], "skip": bool(raw.get("skip"))}
        if "tier" in raw:
            if raw["tier"] is not None and raw["tier"] not in slugs:
                raise ContactError("invalid_request", f"tier must be null or one of: {', '.join(sorted(slugs))}")
            item["tier"] = raw["tier"]
        if "kind" in raw:
            if raw["kind"] not in backend.CARD_KINDS:
                raise ContactError("invalid_request", f"kind must be one of: {', '.join(backend.CARD_KINDS)}")
            item["kind"] = raw["kind"]
        if raw.get("name") is not None:
            name = raw["name"]
            if not isinstance(name, dict) or set(name) - {"fn", "given", "family"}:
                raise ContactError("invalid_request", "name is {fn, given, family}")
            fn = backend.clean_text(name.get("fn"), "name.fn", maximum=512, required=True).strip()
            item["name"] = {"fn": fn,
                            "given": backend.clean_text(name.get("given"), "name.given", maximum=256).strip(),
                            "family": backend.clean_text(name.get("family"), "name.family", maximum=256).strip()}
        if raw.get("note_add") is not None:
            item["note_add"] = backend.clean_text(raw["note_add"], "note_add", maximum=1000, required=True).strip()
        if raw.get("archive") is not None:
            if raw["archive"] not in backend.ARCHIVE_REASONS:
                raise ContactError("invalid_request",
                                   f"archive must be one of: {', '.join(backend.ARCHIVE_REASONS)}")
            item["archive"] = raw["archive"]
        items.append(item)
    return items


def agrees(item: dict, row) -> bool:
    """True when everything the user chose is what was suggested; an override is 'skipped'."""
    if row is None:
        return False
    suggested_name = json.loads(row["name_fix"]) if row["name_fix"] else None
    checks = []
    if "tier" in item:
        checks.append(item["tier"] == row["tier"])
    if "kind" in item:
        checks.append(item["kind"] == row["kind"])
    if "name" in item:
        checks.append(suggested_name is not None and item["name"]["fn"] == suggested_name["fn"])
    if "note_add" in item:
        checks.append(item["note_add"] == row["note_add"])
    if "archive" in item:
        checks.append(ARCHIVE_KINDS.get(row["kind"]) == item["archive"])
    return bool(checks) and all(checks)


def edit_for(item: dict, tier_list: list):
    """The in-memory card edit for one item."""
    def edit(card):
        if "kind" in item:
            backend.set_card_kind(card, item["kind"], tier_list)
        if "tier" in item and not (backend.card_kind(card) == "business" and item["tier"]):
            backend.set_card_tier(card, item["tier"], tier_list)
        if "name" in item:
            # FN is composed from the parts (CONTACTS-HUB.md 9.9): given and family from the fix, any words between them
            # become the middle name, so the composed name is the fix itself.
            parts = backend.name_parts_for(item["name"]["fn"], {"given": item["name"]["given"],
                                                                "family": item["name"]["family"]})
            backend.apply_fields(card, backend.validated_fields({"fn": item["name"]["fn"], "n": parts}))
        if "note_add" in item:
            note = backend.card_model(card, "x", with_photo=False)["note"]
            squash = lambda text: re.sub(r"\s+", " ", text).strip()
            if squash(item["note_add"]) not in squash(note):
                backend.apply_fields(card, backend.validated_fields(
                    {"note": f"{note.rstrip()}\n\n{item['note_add']}" if note.strip() else item["note_add"]}))
    return edit


def write_item(store, db, item: dict, row, tier_list: list, result: dict) -> None:
    """Write one decision through the Store's conflict-aware path and settle its suggestion (if it has one).

    A failure is recorded in result["failed"]; when result has a "previous" list, the tier and kind the card
    had before the edit go there.
    """
    uid = item["uid"]
    try:
        path = store.path(uid)
        try:
            fp = backend.fingerprint(path.stat())
        except FileNotFoundError:
            raise ContactError("not_found", "The contact no longer exists; find it again", uid=uid) from None
        card = store.read_card(path)
        before = {"uid": uid, "tier": backend.card_tier(card), "kind": backend.card_kind(card)}
        edit_for(item, tier_list)(card)
        if "archive" in item:
            store.archive(uid, item["archive"], None, card, fp)
            result["archived"].append(uid)
        else:
            store.write_card(uid, card, fp)
            result["written"].append(uid)
        if "previous" in result:
            result["previous"].append(before)
    except ContactError as exc:
        result["failed"].append({"uid": uid, "code": exc.code, "message": exc.message})
        return
    if row is not None:
        status = "accepted" if agrees(item, row) else "skipped"
        # The write bumped REV: the decided suggestion follows the card, so it never reads as stale.
        db.execute("UPDATE suggestions SET status = ?, decided_at = ?, rev = ? WHERE uid = ?",
                   (status, now_stamp(), backend.first_text(card, "rev"), uid))
        result[status].append(uid)


def apply(store, plan) -> dict:
    """`triage-apply`: write the decisions after one snapshot; mark each suggestion accepted or skipped."""
    items = parse_items(plan)
    tier_list = backend.tiers()
    result = {"snapshot": None, "written": [], "archived": [], "accepted": [], "skipped": [],
              "ignored": [], "failed": []}
    seen = set()
    work = []
    for item in items:
        if item["uid"] in seen:
            result["ignored"].append({"uid": item["uid"], "reason": "duplicate"})
        else:
            seen.add(item["uid"])
            work.append(item)
    def changes(item):
        return not item["skip"] and bool(set(item) - {"uid", "skip"})

    if any(changes(item) for item in work):
        import merge
        result["snapshot"] = merge.snapshot(store)
    with closing(open_db()) as db:
        rows = {row["uid"]: row for row in db.execute("SELECT * FROM suggestions")}
        for item in work:
            uid, row = item["uid"], rows.get(item["uid"])
            if not changes(item):  # a skip, or an item with nothing to apply
                if row is not None and row["status"] == "pending":
                    db.execute("UPDATE suggestions SET status = 'skipped', decided_at = ? WHERE uid = ?",
                               (now_stamp(), uid))
                    result["skipped"].append(uid)
                continue
            write_item(store, db, item, row, tier_list, result)
        db.commit()
    if result["written"] or result["archived"]:
        store.refresh_birthdays()
    return result


# --- bulk-apply (Sweep) --------------------------------------------------------------------

BULK_ITEM_KEYS = {"uid", "tier", "kind", "archive"}


def bulk_apply(store, plan) -> dict:
    """`bulk-apply` {items: [{uid, tier?, kind?, archive?}], restore: [uid]}: many decisions, one snapshot.

    The Sweep view's one call, and its Undo. tier may be null (clears the tier). Items go through the same
    conflict-aware write as triage-apply and settle a matching triage suggestion the same way, but they need
    no suggestion. restore moves archived cards back first (so an item may then edit the restored card).
    Reply: {snapshot, written, archived, restored, accepted, skipped, ignored, failed, previous}; previous is
    [{uid, tier, kind}], what each written or archived card had before, which is all Undo has to send back.
    """
    if not isinstance(plan, dict) or set(plan) - {"items", "restore"} or not isinstance(plan.get("items", []), list) \
            or not isinstance(plan.get("restore", []), list) \
            or len(plan.get("items", [])) + len(plan.get("restore", [])) > MAX_ITEMS:
        raise ContactError("invalid_request", "bulk-apply takes {\"items\": [{uid, tier?, kind?, archive?}], "
                                              "\"restore\": [uid]}")
    for raw in plan.get("items", []):
        if isinstance(raw, dict) and set(raw) - BULK_ITEM_KEYS:
            raise ContactError("invalid_request", "Each bulk-apply item takes a uid and any of: tier, kind, archive")
    restore = []
    for uid in plan.get("restore", []):
        if not isinstance(uid, str) or not backend.UID_PATTERN.fullmatch(uid):
            raise ContactError("invalid_request", "restore is a list of contact uids")
        if uid not in restore:
            restore.append(uid)
    items = parse_items({"items": plan.get("items", [])})
    tier_list = backend.tiers()
    result = {"snapshot": None, "written": [], "archived": [], "restored": [], "accepted": [], "skipped": [],
              "ignored": [], "failed": [], "previous": []}
    seen = set()
    work = []
    for item in items:
        if item["uid"] in seen:
            result["ignored"].append({"uid": item["uid"], "reason": "duplicate"})
        elif set(item) - {"uid", "skip"}:  # nothing to write means nothing to do
            seen.add(item["uid"])
            work.append(item)
    if work or restore:
        import merge
        result["snapshot"] = merge.snapshot(store)
    for uid in restore:
        try:
            store.restore(uid)
            result["restored"].append(uid)
        except ContactError as exc:
            result["failed"].append({"uid": uid, "code": exc.code, "message": exc.message})
    with closing(open_db()) as db:
        rows = {row["uid"]: row for row in db.execute("SELECT * FROM suggestions")}
        for item in work:
            write_item(store, db, item, rows.get(item["uid"]), tier_list, result)
        db.commit()
    if result["written"] or result["archived"]:
        store.refresh_birthdays()
    return result


# --- the mail gate (CONTACTS-HUB.md 9.2) ------------------------------------------------------

def gate(candidates: list, run: llm.Run | None = None, now: datetime | None = None) -> dict:
    """Decide which unmatched mail candidates may be staged.

    candidates: [{"addr", "name", "first", "last", "sent", "received"}] (times in epoch seconds).
    Returns {"kinds": {addr: kind}, "held": [addr], "counts": {...}, "llm": {...}}. kinds holds the
    decided ones: person and business may be staged, automated, temporary and spam never. An address
    the model could not be asked about (cap reached, unusable reply) is held, not staged unclassified.
    Decisions are cached in triage.db for GATE_TTL_DAYS.
    """
    now = now or datetime.now(timezone.utc)
    run = run or llm.Run()
    tier_list = backend.tiers()
    kinds: dict = {}
    counts = {"cached": 0, "heuristic": 0, "asked": 0, "decided": 0, "held": 0, "invalid": 0}
    todo = []
    with closing(open_db()) as db:
        cutoff = (now - timedelta(days=GATE_TTL_DAYS)).strftime("%Y-%m-%dT%H:%M:%SZ")
        cached = {row["addr"]: row for row in db.execute("SELECT addr, kind, at FROM gate WHERE at >= ?", (cutoff,))}
        for candidate in candidates:
            addr = candidate["addr"].strip().casefold()
            if addr in cached:
                kinds[addr] = cached[addr]["kind"]
                counts["cached"] += 1
                continue
            found = heuristic([addr])
            if found:
                kinds[addr] = found["kind"]
                db.execute("INSERT OR REPLACE INTO gate (addr, kind, reason, source, at) VALUES (?, ?, ?, 'heuristic', ?)",
                           (addr, found["kind"], found["reason"], now_stamp()))
                counts["heuristic"] += 1
            else:
                todo.append(candidate)
        db.commit()
        failures = 0
        try:
            for group in batches(todo):
                run.check()
                subjects = mail_subjects([candidate["addr"] for candidate in group])
                entries, names = {}, {}
                for number, candidate in enumerate(group, 1):
                    addr = candidate["addr"].strip().casefold()
                    row = {"channel": "mail", "first_at": candidate.get("first"), "last_at": candidate.get("last"),
                           "count_total": candidate.get("sent", 0) + candidate.get("received", 0),
                           "count_90d": 0, "sent": candidate.get("sent", 0), "received": candidate.get("received", 0)}
                    view = {"name": candidate.get("name") or "", "emails": [email_view(addr)], "sources": ["mail"],
                            "activity": activity_view([row]), "subjects": subjects.get(addr, [])}
                    entries[f"c{number}"] = {key: value for key, value in view.items() if value not in ("", [], None)}
                    names[f"c{number}"] = candidate.get("name") or ""
                counts["asked"] += len(group)
                reply = clean_reply(run.ask(build_prompt(entries, tier_list), "gate", {"candidates": len(group)}),
                                    names, tier_list)
                if reply is None:
                    counts["invalid"] += len(group)
                    failures += 1
                    if failures >= MAX_FAILURES:
                        break
                    continue
                failures = 0
                for key, result in reply[0].items():
                    addr = group[int(key[1:]) - 1]["addr"].strip().casefold()
                    kinds[addr] = result["kind"]
                    counts["decided"] += 1
                    db.execute("INSERT OR REPLACE INTO gate (addr, kind, reason, source, at) VALUES (?, ?, ?, 'model', ?)",
                               (addr, result["kind"], result["reason"], now_stamp()))
                db.commit()
        except llm.LlmCapReached:
            pass
        db.commit()
    held = [candidate["addr"].strip().casefold() for candidate in candidates
            if candidate["addr"].strip().casefold() not in kinds]
    counts["held"] = len(held)
    return {"kinds": kinds, "held": held, "counts": counts, "llm": run.summary()}
