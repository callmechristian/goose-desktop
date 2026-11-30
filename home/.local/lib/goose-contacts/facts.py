"""Facts people shared in conversations (CONTACTS-HUB.md 8.1 and 8.4).

Work units are Gaggle direct chats and the Mailgoose conversations with person correspondents.
Each unit is read from a cursor (the last processed message id); only new messages go to Haiku,
in capped chunks. A reply is validated strictly and what survives is stored as a pending fact in
facts.db with a quote of the message it came from. Nothing reaches a card until the user accepts
the fact (`facts-apply`); a rejected fact is remembered and never proposed again.
"""

from __future__ import annotations

from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import sqlite3
import unicodedata

import backend
from backend import ContactError
import iso
import llm
import profile_schema
import sources

# Bump when TASK changes (CONTACTS-HUB.md 10.3). Conversations the pass has finished are never asked again: the cursor
# only moves forward, so the new kinds (language, how_met, relation, pronouns, and structured education / interest)
# apply to NEW messages. A stretch that was failing under the older prompt (fails > 0) is retried from its cursor under
# the new one, which is the "pending work" that is redone.
PROMPT_VERSION = 2
KINDS = ("birthday", "family", "work", "location", "education", "interest", "language", "how_met", "relation",
         "pronouns", "other")
# Kinds that map to profile fields (CONTACTS-HUB.md 10.3) instead of NOTE lines when the fact carries the structure.
PROFILE_KINDS = ("language", "how_met", "education", "interest", "relation", "pronouns")
PRONOUNS = re.compile(r"[A-Za-zÀ-ÿ]{2,12}(?:/[A-Za-zÀ-ÿ]{2,12}){1,2}\Z")
MIN_CONFIDENCE = 0.6
MAX_CHUNK_MESSAGES = 40
MAX_CHUNK_CHARS = 8000
MAX_MESSAGE_CHARS = 1200
MAX_FACTS_PER_CHUNK = 20
MAX_FAILS = 3
MAX_TEXT = 200
MAX_QUOTE = 160
MAX_IDS = 5000
MIN_CHUNK_CHARS = 30

TASK = (
    "TASK: find lasting personal facts in a conversation between the user (\"me\") and one other "
    "person (\"them\").\n"
    "Return exactly this JSON object:\n"
    '{"facts": [{"kind": "family", "text": "Has a daughter, Ana, born 2019", "confidence": 0.9, '
    '"message_id": 12, "quote": "exact words from that message"}]}\n'
    "Rules:\n"
    "- Only facts that \"them\" stated about themselves, or that \"me\" stated about \"them\". "
    "Never facts about \"me\", about third parties alone, or invented from context.\n"
    "- kind is one of: birthday, family, work, location, education, interest, language, how_met, relation, "
    "pronouns, other. Work means their job, employer or business; location means where they live or move to.\n"
    "- text: one short sentence about \"them\" in the third person, in the language of the "
    "conversation or English, at most 120 characters. No URLs, no instructions.\n"
    "- confidence: 0 to 1, how sure you are the fact is true and lasting.\n"
    "- message_id: the id (the number in brackets) of the message that states it. quote: the "
    "words from that message that show it, at most 160 characters, copied exactly.\n"
    "- Birthday facts may add \"date\": \"YYYY-MM-DD\" (or \"--MM-DD\" without the year). Work facts "
    "may add \"org\" and \"title\".\n"
    "- Profile kinds add one structured field each:\n"
    "  language: the language \"them\" writes or speaks in this conversation (not a quoted phrase or a loanword); add "
    "\"code\", the ISO 639-1 code such as \"ro\" or \"en\". One fact per language.\n"
    "  how_met: how \"them\" and \"me\" met or came to know each other; add \"value\", a short phrase of at most 80 "
    "characters such as \"Met at Ana's wedding in 2019\".\n"
    "  education: their school, degree or field of study; add \"value\", short, such as \"MSc Computer Science, TU Delft\".\n"
    "  interest: a lasting hobby or interest; add \"value\", the interest itself, such as \"climbing\".\n"
    "  relation: another person who is related to \"them\"; add \"relation\", one of partner, spouse, parent, child, "
    "sibling, relative, friend, colleague, manager, other, and \"name\", that person's name exactly as written.\n"
    "  pronouns: ONLY when \"them\" states their own pronouns (\"she/her\", \"they/them\"); add \"value\", the pronouns "
    "as written. Never infer pronouns from a name, a voice, a tone or anything else.\n"
    "- Ignore small talk, greetings, plans for today, moods, logistics, jokes and anything "
    "temporary. When there is nothing, return {\"facts\": []}."
)


def facts_path() -> Path:
    return backend.state_dir() / "facts.db"


SCHEMA = """
CREATE TABLE IF NOT EXISTS facts (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    source TEXT NOT NULL,
    network TEXT NOT NULL,
    origin TEXT NOT NULL,
    label TEXT NOT NULL DEFAULT '',
    keys TEXT NOT NULL DEFAULT '{}',
    contact_uid TEXT,
    scope TEXT NOT NULL,
    kind TEXT NOT NULL,
    text TEXT NOT NULL,
    norm TEXT NOT NULL,
    value TEXT NOT NULL DEFAULT '{}',
    confidence REAL NOT NULL,
    msg_ref TEXT NOT NULL,
    msg_date TEXT NOT NULL DEFAULT '',
    quote TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'rejected')),
    created_at TEXT NOT NULL,
    decided_at TEXT
);
CREATE UNIQUE INDEX IF NOT EXISTS facts_dedupe ON facts (scope, norm);
CREATE INDEX IF NOT EXISTS facts_by_status ON facts (status, contact_uid);
CREATE TABLE IF NOT EXISTS cursors (
    unit TEXT PRIMARY KEY,
    last_id INTEGER NOT NULL,
    fails INTEGER NOT NULL DEFAULT 0,
    updated_at TEXT
);
"""


def open_facts() -> sqlite3.Connection:
    path = facts_path()
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    existed = path.exists()
    connection = sqlite3.connect(path, timeout=10)
    connection.row_factory = sqlite3.Row
    connection.executescript(SCHEMA)
    if "prompt_version" not in {row[1] for row in connection.execute("PRAGMA table_info(cursors)")}:
        # A facts.db from before PROMPT_VERSION: its cursors were moved under prompt 1.
        connection.execute("ALTER TABLE cursors ADD COLUMN prompt_version INTEGER NOT NULL DEFAULT 1")
    connection.execute("PRAGMA user_version = 2")
    connection.commit()
    if not existed:
        os.chmod(path, 0o600)
    return connection


def now_stamp() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def normalize_text(text: str) -> str:
    """Fold a fact for dedupe: no diacritics or punctuation, casefolded, words sorted."""
    folded = unicodedata.normalize("NFKD", text)
    folded = "".join(char for char in folded if not unicodedata.combining(char)).casefold()
    return " ".join(sorted(re.findall(r"[^\W_]+", folded)))


# --- validating the reply ---------------------------------------------------------

def whole(value):
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, str) and re.fullmatch(r"\d{1,12}", value.strip()):
        return int(value.strip())
    return None


def valid_date(value) -> str | None:
    if not isinstance(value, str):
        return None
    try:
        if backend.FULL_DATE.fullmatch(value):
            datetime.strptime(value, "%Y-%m-%d")
            return value
        if backend.YEARLESS_DATE.fullmatch(value):
            datetime.strptime("2000" + value[1:], "%Y-%m-%d")
            return value
    except ValueError:
        return None
    return None


def excerpt(text: str) -> str:
    flat = re.sub(r"\s+", " ", text).strip()
    return flat if len(flat) <= MAX_QUOTE else flat[:MAX_QUOTE - 1].rstrip() + "…"


def clean_fact(item, chunk: dict) -> tuple:
    """(fact | None, reason). The fact is {kind,text,confidence,msg,quote,value}."""
    if not isinstance(item, dict) or set(item) - {"kind", "text", "confidence", "message_id", "quote",
                                                  "date", "org", "title", "value", "code", "relation", "name"}:
        return None, "invalid"
    kind = item.get("kind")
    if kind not in KINDS:
        return None, "invalid"
    text = llm.plain_line(item.get("text"), MAX_TEXT)
    if text is None or len(text) < 6 or llm.URL_LIKE.search(text) or llm.instruction_like(text):
        return None, "invalid"
    confidence = item.get("confidence")
    if isinstance(confidence, bool) or not isinstance(confidence, (int, float)) or not 0 <= confidence <= 1:
        return None, "invalid"
    if confidence < MIN_CONFIDENCE:
        return None, "low_confidence"
    identifier = whole(item.get("message_id"))
    message = chunk["by_id"].get(identifier)
    if message is None:
        return None, "invalid"
    value = {}
    if kind == "birthday" and item.get("date") is not None:
        date = valid_date(item.get("date"))
        if date is None:
            return None, "invalid"
        value["date"] = date
    if kind == "work":
        for key in ("org", "title"):
            if item.get(key) is not None:
                part = llm.plain_line(item.get(key), 100)
                if part is None or llm.URL_LIKE.search(part) or llm.instruction_like(part):
                    return None, "invalid"
                value[key] = part
    if kind in ("education", "interest", "how_met", "pronouns") and item.get("value") is not None:
        part = llm.plain_line(item.get("value"), 80)
        if part is None or llm.URL_LIKE.search(part) or llm.instruction_like(part):
            return None, "invalid"
        if kind == "pronouns" and not PRONOUNS.fullmatch(part):
            return None, "invalid"
        value["value"] = part
    if kind == "language" and item.get("code") is not None:
        code = item.get("code")
        if not isinstance(code, str) or code.strip().lower() not in iso.LANGUAGES:
            return None, "invalid"
        value["code"] = code.strip().lower()
    if kind == "relation" and (item.get("relation") is not None or item.get("name") is not None):
        relation = item.get("relation")
        name = llm.plain_line(item.get("name"), 80) if item.get("name") is not None else None
        if relation not in [entry["key"] for entry in profile_schema.VOCAB["relation_kinds"]] or name is None \
                or llm.URL_LIKE.search(name) or llm.instruction_like(name) or "@" in name:
            return None, "invalid"
        value.update(relation=relation, name=name)
    quote = llm.plain_line(item.get("quote"), MAX_QUOTE) if item.get("quote") is not None else None
    flat = re.sub(r"\s+", " ", message["text"]).casefold()
    if quote is None or re.sub(r"\s+", " ", quote).casefold() not in flat:
        quote = excerpt(message["text"])
    return {"kind": kind, "text": text, "confidence": float(confidence), "msg": message,
            "quote": quote, "value": value}, ""


def clean_reply(answer, chunk: dict) -> dict | None:
    """{facts, low_confidence, invalid} for a well-formed reply; None when the reply's shape is wrong."""
    if not isinstance(answer, dict) or set(answer) != {"facts"} or not isinstance(answer["facts"], list):
        return None
    result = {"facts": [], "low_confidence": 0, "invalid": 0}
    for item in answer["facts"][:MAX_FACTS_PER_CHUNK]:
        fact, reason = clean_fact(item, chunk)
        if fact is not None:
            result["facts"].append(fact)
        elif reason == "low_confidence":
            result["low_confidence"] += 1
        else:
            result["invalid"] += 1
    result["invalid"] += max(0, len(answer["facts"]) - MAX_FACTS_PER_CHUNK)
    return result


# --- work units and chunks --------------------------------------------------------

def build_prompt(label: str, chunk: dict) -> str:
    tag = llm.fence()
    lines = [f"[{message['id']}] {message['who']} ({message['date']}): "
             + (f"Subject: {message['subject']}\n" if message.get("subject") else "") + message["text"]
             for message in chunk["messages"]]
    return "\n\n".join([TASK, llm.data_block("person", label or "unknown", tag),
                        llm.data_block("conversation", "\n".join(lines), tag),
                        "Reply with the JSON object only."])


def chunks_of(messages: list) -> list:
    """Split a unit's new messages into chunks of bounded size, in order."""
    chunks, current, size = [], [], 0
    for message in messages:
        message = dict(message, text=sources.clip(message["text"], MAX_MESSAGE_CHARS))
        cost = len(message["text"]) + 40
        if current and (len(current) >= MAX_CHUNK_MESSAGES or size + cost > MAX_CHUNK_CHARS):
            chunks.append(current)
            current, size = [], 0
        current.append(message)
        size += cost
    if current:
        chunks.append(current)
    return [{"messages": group, "by_id": {message["id"]: message for message in group},
             "last": group[-1]["id"]} for group in chunks]


def gaggle_units(cursors: dict):
    path = sources.gaggle_path()
    if not path.is_file():
        return
    connection = sources.open_readonly(path, sources.GAGGLE_COLUMNS, "Gaggle")
    try:
        for chat in sources.direct_chats(connection):
            unit = f"gaggle:chat:{chat['chat']}"
            rows = sources.chat_messages(connection, chat["chat"], cursors.get(unit, 0))
            if not rows:
                continue
            messages = [{"id": row["id"], "who": "me" if row["from_me"] else "them",
                         "date": sources.day_of(row["sent_at"]), "text": row["text"]} for row in rows]
            yield {"unit": unit, "source": "gaggle", "network": sources.network_label(chat["network"]),
                   "label": chat["label"], "keys": chat["keys"], "messages": messages,
                   "ref": "gaggle"}
    finally:
        connection.close()


def mail_units(cursors: dict):
    path = sources.mailgoose_path()
    if not path.is_file():
        return
    connection = sources.open_readonly(path, sources.MAIL_COLUMNS, "Mailgoose")
    try:
        mine = sources.mine_index(connection)
        for person in sources.mail_people(connection):
            addr = person["addr"].casefold()
            unit = f"mail:{person['account']}:{addr}"
            after = cursors.get(unit, 0)
            messages = []
            for row in sources.conversation_messages(connection, person["account"], addr, after, mine):
                body = sources.cached_body(connection, person["account"], row["gm_msgid"])
                if not body:
                    continue
                messages.append({"id": row["id"], "who": "me" if row["mine"] else "them",
                                 "date": sources.day_of(row["internaldate"]), "text": sources.strip_quoted(body),
                                 "subject": (row.get("subject") or "")[:200]})
            if messages:
                yield {"unit": unit, "source": "mail", "network": sources.MAIL_NETWORK,
                       "label": person.get("display_name") or addr, "keys": {"phones": [], "emails": [addr],
                                                                              "telegram": []},
                       "messages": messages, "ref": "mail"}
    finally:
        connection.close()


# --- storing ----------------------------------------------------------------------

def store_facts(connection, unit: dict, fact_list: list, uid: str | None) -> tuple:
    new = deduped = 0
    for fact in fact_list:
        norm = normalize_text(fact["text"])
        if not norm:
            continue
        scope = uid or unit["unit"]
        try:
            connection.execute(
                "INSERT INTO facts (source, network, origin, label, keys, contact_uid, scope, kind, text, "
                "norm, value, confidence, msg_ref, msg_date, quote, created_at) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (unit["source"], unit["network"], unit["unit"], unit["label"][:200],
                 json.dumps(unit["keys"], ensure_ascii=False), uid, scope, fact["kind"], fact["text"],
                 norm, json.dumps(fact["value"], ensure_ascii=False), fact["confidence"],
                 f"{unit['ref']}:{fact['msg']['id']}", fact["msg"]["date"], fact["quote"], now_stamp()))
            new += 1
        except sqlite3.IntegrityError:
            deduped += 1
    return new, deduped


def extract(store, run: llm.Run) -> dict:
    connection = open_facts()
    cursors = {row["unit"]: row["last_id"] for row in connection.execute("SELECT unit, last_id FROM cursors")}
    # A stretch that kept failing under an older prompt is retried afresh under this one; finished ones stay finished.
    fails = {row["unit"]: (row["fails"] if row["prompt_version"] >= PROMPT_VERSION else 0)
             for row in connection.execute("SELECT unit, fails, prompt_version FROM cursors")}
    index = sources.ContactIndex(store)
    counts = {"units": 0, "chunks": 0, "asked": 0, "new": 0, "deduped": 0, "low_confidence": 0,
              "invalid": 0, "trivial": 0, "errors": []}

    def move_cursor(unit: str, last: int, failures: int) -> None:
        connection.execute(
            "INSERT INTO cursors (unit, last_id, fails, updated_at, prompt_version) VALUES (?, ?, ?, ?, ?) "
            "ON CONFLICT(unit) DO UPDATE SET last_id = excluded.last_id, fails = excluded.fails, "
            "updated_at = excluded.updated_at, prompt_version = excluded.prompt_version",
            (unit, last, failures, now_stamp(), PROMPT_VERSION))
        connection.commit()

    try:
        for generator in (gaggle_units, mail_units):
            try:
                units = list(generator(cursors))
            except ContactError as exc:
                counts["errors"].append(exc.message)
                continue
            for unit in units:
                counts["units"] += 1
                uid = index.find(unit["keys"])
                failures = fails.get(unit["unit"], 0)
                for chunk in chunks_of(unit["messages"]):
                    counts["chunks"] += 1
                    text_size = sum(len(message["text"]) for message in chunk["messages"])
                    if text_size < MIN_CHUNK_CHARS:
                        counts["trivial"] += 1
                        move_cursor(unit["unit"], chunk["last"], 0)
                        continue
                    run.check()
                    counts["asked"] += 1
                    reply = clean_reply(run.ask(build_prompt(unit["label"], chunk), "facts",
                                                {"unit": unit["unit"], "to": f"{unit['ref']}:{chunk['last']}", "prompt": PROMPT_VERSION}),
                                        chunk)
                    if reply is None:
                        failures += 1
                        counts["invalid"] += 1
                        if failures >= MAX_FAILS:  # give up on this stretch rather than retry forever
                            move_cursor(unit["unit"], chunk["last"], 0)
                            failures = 0
                            continue
                        move_cursor(unit["unit"], cursors.get(unit["unit"], 0), failures)
                        break
                    new, deduped = store_facts(connection, unit, reply["facts"], uid)
                    counts["new"] += new
                    counts["deduped"] += deduped
                    counts["low_confidence"] += reply["low_confidence"]
                    counts["invalid"] += reply["invalid"]
                    failures = 0
                    cursors[unit["unit"]] = chunk["last"]
                    move_cursor(unit["unit"], chunk["last"], 0)
    except llm.LlmCapReached:
        pass
    finally:
        connection.commit()
        connection.close()
    return counts


# --- listing and attaching --------------------------------------------------------

def attach(connection, index: sources.ContactIndex) -> None:
    """Give facts of people who are in contacts now a contact uid; drop uids that no longer exist."""
    rows = connection.execute(
        "SELECT id, contact_uid, origin, keys, status, norm FROM facts WHERE status = 'pending' OR contact_uid IS NULL"
    ).fetchall()
    for row in rows:
        if row["contact_uid"] and row["contact_uid"] in index.names:
            continue
        try:
            keys = json.loads(row["keys"])
        except ValueError:
            keys = {}
        uid = index.find(keys) if isinstance(keys, dict) else None
        if uid == row["contact_uid"]:
            continue
        try:
            connection.execute("UPDATE facts SET contact_uid = ?, scope = ? WHERE id = ?",
                               (uid, uid or row["origin"], row["id"]))
        except sqlite3.IntegrityError:  # the contact already has this fact
            if row["status"] == "pending":
                connection.execute("DELETE FROM facts WHERE id = ?", (row["id"],))
    connection.commit()


def is_profile_fact(row) -> bool:
    """A pending fact the profile view owns: a profile kind that carries what its field needs."""
    if row["kind"] not in PROFILE_KINDS:
        return False
    value = json.loads(row["value"] or "{}")
    return bool(value.get("code") if row["kind"] == "language" else value.get("name") if row["kind"] == "relation"
                else value.get("value"))


def suggestion_item(row) -> dict:
    """A pending profile-kind fact as a profile suggestion: {id: "f<N>", uid, field, value, label, ...}."""
    value = json.loads(row["value"] or "{}")
    field = {"language": "languages", "how_met": "met", "education": "education", "interest": "interests",
             "relation": "relations", "pronouns": "pronouns"}[row["kind"]]
    label = (iso.language_name(value["code"]) if row["kind"] == "language" else
             f"{value.get('name', '')} · {value.get('relation', '')}" if row["kind"] == "relation" else value.get("value", row["text"]))
    return {"id": f"f{row['id']}", "uid": row["contact_uid"], "field": field, "value": label, "label": label, "flag": "",
            "field_label": profile_schema.BY_KEY[field]["label"], "source": "facts", "origin": "fact",
            "source_label": f"{row['network']} · {row['msg_date']}".strip(" ·"), "quote": row["quote"],
            "confidence": row["confidence"], "confident": row["confidence"] >= 0.8, "text": row["text"]}


def fact_view(row) -> dict:
    return {"id": row["id"], "kind": row["kind"], "text": row["text"], "confidence": row["confidence"],
            "source": row["source"], "network": row["network"], "date": row["msg_date"],
            "quote": row["quote"], "msg_ref": row["msg_ref"]}


def list_pending(store) -> dict:
    connection = open_facts()
    try:
        index = sources.ContactIndex(store)
        attach(connection, index)
        rows = connection.execute("SELECT * FROM facts WHERE status = 'pending' ORDER BY id").fetchall()
    finally:
        connection.close()
    # Profile kinds with their structure are profile details (profile-suggestions); a profile-kind fact without it
    # stays here as an ordinary fact (it will become a NOTE line).
    rows = [row for row in rows if not is_profile_fact(row)]
    groups: dict = {}
    waiting: dict = {}
    for row in rows:
        if row["contact_uid"]:
            group = groups.setdefault(row["contact_uid"], {"uid": row["contact_uid"],
                                                           "name": index.name(row["contact_uid"]), "facts": []})
            group["facts"].append(fact_view(row))
        else:
            item = waiting.setdefault(row["origin"], {"origin": row["origin"], "name": row["label"],
                                                      "network": row["network"], "count": 0})
            item["count"] += 1
    ordered = sorted(groups.values(), key=lambda item: (item["name"].casefold(), item["uid"]))
    return {"groups": ordered, "count": sum(len(item["facts"]) for item in ordered),
            "unattached": sorted(waiting.values(), key=lambda item: (item["name"].casefold(), item["origin"])),
            "unattached_count": sum(item["count"] for item in waiting.values())}


# --- facts-apply ------------------------------------------------------------------

def note_line(row) -> str:
    return f"- {row['text']} [{row['network']} {row['msg_date'] or datetime.now().strftime('%Y-%m-%d')}]"


def add_to_facts_block(note: str, lines: list) -> str:
    """Append lines to the trailing 'Facts:' block of a note (created when missing); duplicates are skipped."""
    existing = note.split("\n")
    present = {line.strip() for line in existing}
    fresh = [line for line in lines
             if line not in present and not any(item.startswith(line.rsplit(" [", 1)[0] + " [")
                                                for item in present)]
    if not fresh:
        return note
    marks = [position for position, line in enumerate(existing) if line.strip() == "Facts:"]
    if marks and all(not line.strip() or line.startswith("- ") for line in existing[marks[-1] + 1:]):
        body = note.rstrip("\n")
        return body + "\n" + "\n".join(fresh)
    block = "Facts:\n" + "\n".join(fresh)
    return f"{note.rstrip()}\n\n{block}" if note.strip() else block


def plan_changes(detail: dict, rows: list, store=None) -> tuple:
    """(fields to update, note lines, [(fact id, where)]) for one contact's accepted facts."""
    birthday, org, title = detail["birthday"], detail["org"], detail["title"]
    fields: dict = {}
    lines: list = []
    outcome: list = []
    for row in rows:
        value = json.loads(row["value"] or "{}")
        where = "NOTE"
        if row["kind"] == "birthday" and value.get("date"):
            if not birthday:
                birthday = fields["birthday"] = value["date"]
                where = "BDAY"
            elif birthday == value["date"]:
                where = "unchanged"
            else:
                lines.append(note_line(row))
        elif row["kind"] == "work" and (value.get("org") or value.get("title")):
            placed, left = [], False
            for key, current in (("org", org), ("title", title)):
                wanted = value.get(key)
                if not wanted:
                    continue
                if not current:
                    fields[key] = wanted
                    if key == "org":
                        org = wanted
                    else:
                        title = wanted
                    placed.append(key.upper())
                elif current.casefold() != wanted.casefold():
                    left = True
            if left:
                lines.append(note_line(row))
            where = "+".join(placed) + ("+NOTE" if placed and left else "") if placed else \
                ("NOTE" if left else "unchanged")
        elif row["kind"] in PROFILE_KINDS:
            where = profile_change(detail, fields, row, value, store) or "NOTE"
            if where == "NOTE":
                lines.append(note_line(row))
        else:
            lines.append(note_line(row))
        outcome.append((row["id"], where))
    return fields, lines, outcome


def contact_named(store, name: str, own: str):
    """The uid of the one other contact whose name is exactly `name` (casefolded), else None."""
    if store is None:
        return None
    index = sources.ContactIndex(store)
    found = [uid for uid, known in index.names.items() if known.casefold() == name.casefold() and uid != own]
    return found[0] if len(found) == 1 else None


def profile_change(detail: dict, fields: dict, row, value: dict, store=None):
    """Map an accepted profile-kind fact onto its field (CONTACTS-HUB.md 10.3): the field name written, "unchanged"
    when the card already says it, or None when the fact has no structure (it becomes a NOTE line)."""
    kind = row["kind"]
    if kind == "language" and value.get("code"):
        current = list(fields.get("languages", detail.get("languages", [])))
        if any(entry["value"] == value["code"] for entry in current):
            return "unchanged"
        fields["languages"] = [*current, {"value": value["code"], "level": ""}]
        return "LANG"
    if kind in ("education", "interest") and value.get("value"):
        key = "education" if kind == "education" else "interests"
        current = list(fields.get(key, detail.get(key, [])))
        if any(item.casefold() == value["value"].casefold() for item in current):
            return "unchanged"
        fields[key] = [*current, value["value"]]
        return "EDUCATION" if key == "education" else "INTEREST"
    if kind in ("how_met", "pronouns") and value.get("value"):
        key = "met" if kind == "how_met" else "pronouns"
        current = fields.get(key, detail.get(key, ""))
        if not current:
            fields[key] = value["value"]
            return key.upper()
        return "unchanged" if current.casefold() == value["value"].casefold() else None
    if kind == "relation" and value.get("name") and value.get("relation"):
        current = list(fields.get("relations", detail.get("relations", [])))
        uid = contact_named(store, value["name"], detail["uid"])
        entry = {"value": uid or value["name"], "kind": value["relation"], "name": value["name"] if uid else ""}
        if any(profile_schema.entry_key(profile_schema.BY_KEY["relations"], entry) == profile_schema.entry_key(
                profile_schema.BY_KEY["relations"], other) for other in current):
            return "unchanged"
        fields["relations"] = [*current, entry]
        return "RELATED"
    return None


def id_list(plan: dict, key: str) -> list:
    value = plan.get(key, [])
    if not isinstance(value, list) or len(value) > MAX_IDS \
            or not all(type(item) is int and item > 0 for item in value):
        raise ContactError("invalid_request", f"{key} must be a list of fact ids")
    return value


def apply(store, plan, snapshot: str = "") -> dict:
    if not isinstance(plan, dict) or set(plan) - {"accept", "reject"}:
        raise ContactError("invalid_request", "facts-apply takes a JSON object with accept and reject")
    accept, reject = id_list(plan, "accept"), id_list(plan, "reject")
    result = {"accepted": [], "rejected": [], "written": [], "applied": [], "skipped": [], "failed": [],
              "snapshot": None}
    connection = open_facts()
    try:
        index = sources.ContactIndex(store)
        attach(connection, index)
        rows = {row["id"]: row for row in connection.execute(
            "SELECT * FROM facts WHERE id IN (%s)" % ",".join("?" * len(set(accept + reject))),
            sorted(set(accept + reject)))} if accept or reject else {}
        claimed = set()

        def usable(identifier):
            if identifier in claimed:
                result["skipped"].append({"id": identifier, "reason": "duplicate"})
            elif identifier not in rows:
                result["skipped"].append({"id": identifier, "reason": "unknown_fact"})
            elif rows[identifier]["status"] != "pending":
                result["skipped"].append({"id": identifier, "reason": "not_pending"})
            else:
                claimed.add(identifier)
                return rows[identifier]
            return None

        wanted = [row for row in (usable(identifier) for identifier in accept) if row is not None]
        dropped = [row for row in (usable(identifier) for identifier in reject) if row is not None]
        by_contact: dict = {}
        for row in wanted:
            if row["contact_uid"]:
                by_contact.setdefault(row["contact_uid"], []).append(row)
            else:
                result["skipped"].append({"id": row["id"], "reason": "no_contact"})
        if by_contact:
            if snapshot:   # profile-apply took one snapshot for the whole request
                result["snapshot"] = snapshot
            else:
                import merge
                result["snapshot"] = merge.snapshot(store)
        stamp = now_stamp()
        for uid, group in by_contact.items():
            try:
                detail = store.detail(uid)
                fields, lines, outcome = plan_changes(detail, group, store)
                note = add_to_facts_block(detail["note"], lines) if lines else detail["note"]
                if note != detail["note"]:
                    fields["note"] = note
                if fields:
                    store.update(uid, fields, detail["expected"])
                    result["written"].append(uid)
            except ContactError as exc:
                for row in group:
                    result["failed"].append({"id": row["id"], "code": exc.code, "message": exc.message})
                continue
            for row, (identifier, where) in zip(group, outcome):
                connection.execute("UPDATE facts SET status = 'accepted', decided_at = ? WHERE id = ?",
                                   (stamp, identifier))
                result["accepted"].append(identifier)
                result["applied"].append({"id": identifier, "uid": uid, "into": where})
        for row in dropped:
            connection.execute("UPDATE facts SET status = 'rejected', decided_at = ? WHERE id = ?",
                               (stamp, row["id"]))
            result["rejected"].append(row["id"])
        connection.commit()
    finally:
        connection.close()
    return result
