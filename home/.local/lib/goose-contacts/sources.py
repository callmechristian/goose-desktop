"""Read-only access to the user's own channels for model-assisted extraction (CONTACTS-HUB.md 8.3/8.4).

Mailgoose (~/.local/share/mailgoose/mailgoose.db) and Gaggle (~/.local/share/gaggle/gaggle.db)
are opened with mode=ro and query_only; a schema guard refuses an unknown layout. Nothing here
writes to either database. The only outward step is `fetch_body`, which runs
`mailgoose agent read --fetch` for one message whose body was never cached.
"""

from __future__ import annotations

from datetime import datetime
import json
import re
import shutil
import sqlite3
import subprocess
from urllib.parse import quote

import api
import backend
from backend import ContactError

MAIL_NETWORK = "Mail"
NETWORK_LABELS = {"whatsapp": "WhatsApp", "telegram": "Telegram"}

MAIL_COLUMNS = {
    "senders": {"account", "addr", "display_name", "class", "sent_to_count", "received_count",
                "last_seen"},
    "gm_messages": {"id", "account", "gm_msgid", "subject", "to_addr", "internaldate", "is_mine",
                    "sender"},
    "bodies": {"account", "gm_msgid", "body_text"},
    "mailbox_uids": {"account", "mailbox", "uid", "gm_msgid"},
}
GAGGLE_COLUMNS = {
    "messages": {"id", "chat_id", "sender_identity_id", "from_me", "sent_at", "text", "deleted_at"},
    "chats": {"id", "network", "kind", "title", "person_id", "peer_identity_id"},
    "people": {"id", "display_name"},
    "identities": {"id", "person_id", "network", "phone", "username", "display_name", "is_self"},
}


def data_home():
    return backend.xdg_path("XDG_DATA_HOME", ".local/share")


def mailgoose_path():
    return data_home() / "mailgoose" / "mailgoose.db"


def gaggle_path():
    return data_home() / "gaggle" / "gaggle.db"


def open_readonly(path, columns: dict, label: str) -> sqlite3.Connection:
    if not path.is_file():
        raise ContactError("source_missing", f"{label} has no database at {path}")
    connection = sqlite3.connect(f"file:{quote(str(path))}?mode=ro", uri=True, timeout=5)
    connection.row_factory = sqlite3.Row
    try:
        connection.execute("PRAGMA query_only = 1")
        for table, needed in columns.items():
            found = {row["name"] for row in connection.execute(f"PRAGMA table_info({table})")}
            if not needed <= found:
                raise ContactError("unsupported_schema",
                                   f"{label} has an unknown layout ({table} lacks "
                                   f"{', '.join(sorted(needed - found)) or 'columns'}); update the extractor")
    except Exception:
        connection.close()
        raise
    return connection


def day_of(stamp) -> str:
    """YYYY-MM-DD (local) of a unix time in seconds or milliseconds."""
    try:
        value = float(stamp)
        if value > 1e11:
            value /= 1000
        return datetime.fromtimestamp(value).astimezone().strftime("%Y-%m-%d")
    except (TypeError, ValueError, OverflowError, OSError):
        return ""


# --- message text ---------------------------------------------------------------

REPLY_HEADERS = (
    re.compile(r"^\s*On .{5,200}wrote:\s*$", re.I),
    re.compile(r"^\s*Le .{5,200}a écrit\s*:\s*$", re.I),
    re.compile(r"^\s*Am .{5,200}schrieb .{0,100}:\s*$", re.I),
    re.compile(r"^\s*-{2,}\s*(Original Message|Forwarded message|Ursprüngliche Nachricht)\s*-{2,}", re.I),
    re.compile(r"^\s*_{10,}\s*$"),
)
HEADER_BLOCK = re.compile(r"^\s*(From|De|Von)\s*:\s*.+", re.I)
HEADER_FOLLOW = re.compile(r"^\s*(Sent|Date|To|Subject|Envoy|Objet|Gesendet)[^:]{0,12}:", re.I)
SIGNATURE_DELIMITER = re.compile(r"^--\s?$")
CONTROL = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")


def strip_quoted(text: str) -> str:
    """The new part of a message: quoted lines and everything from a reply header on are removed."""
    lines = CONTROL.sub("", text or "").replace("\r\n", "\n").replace("\r", "\n").split("\n")
    kept = []
    for position, line in enumerate(lines):
        if any(pattern.match(line) for pattern in REPLY_HEADERS):
            break
        # "On Tue, ... <a@b> \n wrote:" wrapped over two lines
        if re.match(r"^\s*(On|Le) .{5,200}$", line) and position + 1 < len(lines) \
                and re.match(r"^\s*.{0,100}(wrote|a écrit):\s*$", lines[position + 1], re.I):
            break
        if HEADER_BLOCK.match(line) and any(HEADER_FOLLOW.match(follow)
                                            for follow in lines[position + 1:position + 4]):
            break
        if line.lstrip().startswith(">"):
            continue
        kept.append(line.rstrip())
    return "\n".join(kept).strip()


def signature_part(text: str, max_lines: int = 28, max_chars: int = 1600) -> str:
    """The bottom of a message, where the signature lives: from the last '-- ' line, else the last lines."""
    lines = strip_quoted(text).split("\n")
    marks = [position for position, line in enumerate(lines) if SIGNATURE_DELIMITER.match(line)]
    if marks:
        lines = lines[marks[-1]:]
    lines = lines[-max_lines:]
    result = "\n".join(lines).strip()
    return result[-max_chars:] if len(result) > max_chars else result


def clip(text: str, limit: int) -> str:
    text = re.sub(r"\n{3,}", "\n\n", text).strip()
    return text if len(text) <= limit else text[:limit].rstrip() + " [...]"


# --- Mail --------------------------------------------------------------------

def mail_people(connection) -> list:
    """Person correspondents the user has written to, newest first."""
    rows = connection.execute(
        "SELECT account, addr, display_name, sent_to_count, received_count, last_seen FROM senders "
        "WHERE class = 'person' AND sent_to_count >= 1 ORDER BY COALESCE(last_seen, 0) DESC, addr")
    return [dict(row) for row in rows]


def cached_body(connection, account: str, gm_msgid: int):
    """The cached body text of one message, or None when it was never fetched."""
    row = connection.execute("SELECT body_text FROM bodies WHERE account = ? AND gm_msgid = ?",
                             (account, gm_msgid)).fetchone()
    if row is not None and row["body_text"]:
        return row["body_text"]
    try:
        row = connection.execute(
            "SELECT m.body_text FROM mailbox_uids u JOIN messages m "
            "ON m.account = u.account AND m.mailbox = u.mailbox AND m.uid = u.uid "
            "WHERE u.account = ? AND u.gm_msgid = ? AND m.body_text IS NOT NULL AND m.body_text <> '' "
            "LIMIT 1", (account, gm_msgid)).fetchone()
    except sqlite3.DatabaseError:
        return None
    return row["body_text"] if row is not None else None


def latest_received(connection, account: str, addr: str, limit: int = 5) -> list:
    rows = connection.execute(
        "SELECT id, gm_msgid, internaldate, subject FROM gm_messages "
        "WHERE account = ? AND sender = ? AND is_mine = 0 ORDER BY internaldate DESC, id DESC LIMIT ?",
        (account, addr.casefold(), limit))
    return [dict(row) for row in rows]


def conversation_messages(connection, account: str, addr: str, after: int, mine_index: dict) -> list:
    """Messages with a person after a cursor: theirs (sender) and the user's to them. Oldest first."""
    rows = connection.execute(
        "SELECT id, gm_msgid, internaldate, subject, is_mine FROM gm_messages "
        "WHERE account = ? AND sender = ? AND is_mine = 0 AND id > ?", (account, addr.casefold(), after))
    found = [dict(row, mine=False) for row in rows]
    for item in mine_index.get((account, addr.casefold()), []):
        if item["id"] > after:
            found.append(dict(item, mine=True))
    found.sort(key=lambda item: item["id"])
    return found


def mine_index(connection) -> dict:
    """{(account, addr): [message rows]} for everything the user sent; one pass over the partial index."""
    index: dict = {}
    rows = connection.execute(
        "SELECT id, account, gm_msgid, internaldate, subject, to_addr FROM gm_messages WHERE is_mine = 1")
    for row in rows:
        for found in re.findall(r"[\w.+'-]+@[\w.-]+\.\w+", row["to_addr"] or ""):
            index.setdefault((row["account"], found.casefold()), []).append(
                {"id": row["id"], "gm_msgid": row["gm_msgid"], "internaldate": row["internaldate"],
                 "subject": row["subject"]})
    return index


class FetchUnavailable(Exception):
    """Mailgoose refuses `read --fetch` altogether (a v6 migrated cache: only the app downloads bodies)."""


def fetch_body(account: str, mailbox: str, uid: int) -> str | None:
    """`mailgoose agent read --fetch`: download one missing body over IMAP; returns its text or None."""
    binary = shutil.which("mailgoose")
    if binary is None:
        return None
    try:
        done = subprocess.run([binary, "agent", "read", "--account", account, "--mailbox", mailbox,
                               "--uid", str(int(uid)), "--fetch"],
                              capture_output=True, text=True, timeout=90)
        if done.returncode != 0:
            if "not available on a migrated cache" in done.stderr:
                raise FetchUnavailable(done.stderr.strip()[:200])
            return None
        body = json.loads(done.stdout).get("body_text")
    except (OSError, subprocess.SubprocessError, ValueError, AttributeError):
        return None
    return body if isinstance(body, str) and body.strip() else None


def mailbox_of(connection, account: str, gm_msgid: int):
    """(mailbox, uid) of a message for `read --fetch`, preferring INBOX."""
    rows = connection.execute(
        "SELECT mailbox, uid FROM mailbox_uids WHERE account = ? AND gm_msgid = ? "
        "ORDER BY mailbox = 'INBOX' DESC, mailbox LIMIT 1", (account, gm_msgid)).fetchone()
    return (rows["mailbox"], rows["uid"]) if rows is not None else None


# --- Messenger ---------------------------------------------------------------------

def network_label(network: str) -> str:
    return NETWORK_LABELS.get((network or "").casefold(), (network or "Chat").capitalize())


def gaggle_phone(raw: str) -> str:
    """Gaggle stores numbers without a plus on some networks; a long digit string not starting with 0 is international."""
    text = (raw or "").strip()
    digits = re.sub(r"\D", "", text)
    if text and not text.startswith("+") and digits == text and not text.startswith("0") and len(text) >= 9:
        return "+" + text
    return text


def direct_chats(connection) -> list:
    """Direct chats with another person: {chat, network, label, keys} (self chats are left out)."""
    chats = []
    for row in connection.execute(
            "SELECT c.id, c.network, c.title, c.person_id, c.peer_identity_id, p.display_name AS person_name "
            "FROM chats c LEFT JOIN people p ON p.id = c.person_id WHERE c.kind = 'direct' ORDER BY c.id"):
        identities = [dict(item) for item in connection.execute(
            "SELECT id, network, phone, username, display_name, is_self FROM identities "
            "WHERE id = ? OR (person_id IS NOT NULL AND person_id = ?)",
            (row["peer_identity_id"], row["person_id"]))]
        if any(item["is_self"] for item in identities if item["id"] == row["peer_identity_id"]):
            continue
        identities = [item for item in identities if not item["is_self"]]
        phones = [gaggle_phone(item["phone"]) for item in identities if item["phone"]]
        handles = [item["username"] for item in identities
                   if item["username"] and (item["network"] or "").casefold() == "telegram"]
        label = (row["person_name"] or row["title"]
                 or next((item["display_name"] for item in identities if item["display_name"]), "") or "")
        chats.append({"chat": row["id"], "person": row["person_id"], "network": row["network"],
                      "label": label.strip(), "keys": {"phones": phones, "emails": [], "telegram": handles}})
    return chats


def chat_messages(connection, chat_id: int, after: int) -> list:
    rows = connection.execute(
        "SELECT id, from_me, sent_at, text FROM messages WHERE chat_id = ? AND id > ? "
        "AND deleted_at IS NULL AND text <> '' ORDER BY id", (chat_id, after))
    return [dict(row) for row in rows]


# --- the live contacts ------------------------------------------------------------

class ContactIndex:
    """Phone/e-mail/Telegram keys of the live vdir, built with the API's own parsing helpers."""

    def __init__(self, store):
        self.names: dict = {}
        self.by_key: dict = {}
        for path in sorted(store.vdir.glob("*.vcf")):
            if path.is_symlink() or not path.is_file():
                continue
            try:
                card = store.read_card(path)
            except (ContactError, OSError):
                continue
            uid = path.stem
            fn = card.contents.get("fn")
            self.names[uid] = str(fn[0].value) if fn else uid
            for prop in card.contents.get("tel", []):
                if re.search(r"\d", str(prop.value)):
                    self.add(uid, "phone", api.phone_key(str(prop.value)))
            for prop in card.contents.get("email", []):
                self.add(uid, "email", str(prop.value).strip().casefold())
            for handle in api.telegram_handles(card):
                self.add(uid, "telegram", handle.casefold())

    def add(self, uid: str, kind: str, key: str) -> None:
        if key:
            self.by_key.setdefault((kind, key), set()).add(uid)

    def find(self, keys: dict) -> str | None:
        """The one contact these keys point at; None when there is none or they disagree."""
        found: set = set()
        for raw in keys.get("phones", []):
            if re.search(r"\d", raw or ""):
                found |= self.by_key.get(("phone", api.phone_key(raw)), set())
        for raw in keys.get("emails", []):
            found |= self.by_key.get(("email", (raw or "").strip().casefold()), set())
        for raw in keys.get("telegram", []):
            found |= self.by_key.get(("telegram", (raw or "").strip().lstrip("@").casefold()), set())
        return next(iter(found)) if len(found) == 1 else None

    def name(self, uid: str) -> str:
        return self.names.get(uid, "")
