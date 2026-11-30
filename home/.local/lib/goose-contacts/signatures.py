"""Phone, title, organization, website and address from e-mail signatures (CONTACTS-HUB.md 8.4).

For each Mailgoose person the user has written to (sent_to_count >= 1), the latest received
message is read (cached body, or `mailgoose agent read --fetch`, at most MAX_FETCH per run), its
quoted replies are stripped, and Haiku reads the sender's own signature from the bottom part.
The answer is validated against what the text actually says, then staged as a vCard with source
`mail` (origin `mail:<address>`, X-GOOSE-RELEVANT:1) through merge.stage. The Clean up view turns
that into a "New details" proposal; nothing reaches a contact without the user's confirmation.
"""

from __future__ import annotations

import json
from pathlib import Path
import re
import tempfile

import phonenumbers
import vobject

import backend
import llm
import phones
import sources
import triage

MAX_FETCH = 50
MAX_TRIES = 3
STATE_VERSION = 1
KEYS = ("phones", "title", "org", "url", "address")

TASK = (
    "TASK: read the e-mail signature of the message's sender.\n"
    "The sender is the person named below. The data is the bottom part of one message that "
    "person wrote (quoted replies were removed). Return exactly this JSON object:\n"
    '{"phones": [], "title": "", "org": "", "url": "", "address": ""}\n'
    "Rules:\n"
    "- Copy values ONLY from the sender's own signature block, exactly as written. Never guess, "
    "infer, translate or complete anything.\n"
    "- phones: the sender's own telephone numbers (mobile, direct line, office). Not fax numbers, "
    "not numbers of other people, not customer-service lines in disclaimers.\n"
    "- title: the sender's job title. org: their company or organisation.\n"
    "- url: the sender's own or their company's website. address: their postal address on one line.\n"
    "- Use [] or \"\" for anything that is not in the signature. If there is no signature, return "
    "the empty object above."
)


def state_path() -> Path:
    return backend.state_dir() / "signatures-state.json"


def load_state() -> dict:
    try:
        data = json.loads(state_path().read_text(encoding="utf-8"))
        if data.get("v") == STATE_VERSION and isinstance(data.get("done"), dict):
            return data
    except (OSError, ValueError, AttributeError):
        pass
    return {"v": STATE_VERSION, "done": {}}


def save_state(state: dict) -> None:
    backend.atomic_write(state_path(), (json.dumps(state, ensure_ascii=False, indent=1) + "\n").encode("utf-8"))


def build_prompt(name: str, addr: str, text: str) -> str:
    tag = llm.fence()
    sender = f"{name} <{addr}>" if name else addr
    return "\n\n".join([TASK, llm.data_block("sender", sender, tag),
                        llm.data_block("message bottom", text, tag), "Reply with the JSON object only."])


# --- validation -------------------------------------------------------------------

def tokens(text: str) -> set:
    return set(re.findall(r"\w+", text.casefold()))


def grounded(value: str, text: str, ratio: float = 1.0) -> bool:
    """Every word of the value (or a share of them) is also in the signature text."""
    wanted = re.findall(r"\w+", re.sub(r"^(?:https?://)?(?:www\.)?", "", value.casefold()))
    if not wanted:
        return False
    have = tokens(text)
    return sum(1 for word in wanted if word in have) / len(wanted) >= ratio


def valid_phone(raw, text: str) -> str | None:
    value = llm.plain_line(raw, 40)
    if value is None:
        return None
    normal = phones.normalize(value)
    if normal is None:
        return None
    try:
        national = str(phonenumbers.parse(normal, None).national_number)
    except phonenumbers.NumberParseException:
        return None
    return normal if national in re.sub(r"\D", "", text) else None


def valid_url(raw, text: str) -> str | None:
    value = llm.plain_line(raw, 200)
    if value is None or " " in value or llm.instruction_like(value):
        return None
    if not re.fullmatch(r"(?:https?://)?[\w-]+(?:\.[\w-]+)+(?:[/?#][^\s]*)?", value, re.I):
        return None
    if not grounded(value, text):
        return None
    return value if re.match(r"https?://", value, re.I) else "https://" + value


def validate(answer, text: str) -> dict | None:
    """The reply as {phones, title, org, url, address}; None when it breaks the shape.

    Values that the signature text does not contain, or that look like instructions, are dropped
    one by one; a reply with the wrong keys or types is discarded entirely.
    """
    if not isinstance(answer, dict) or set(answer) - set(KEYS):
        return None
    raw_phones = answer.get("phones", [])
    if not isinstance(raw_phones, list) or len(raw_phones) > 12:
        return None
    for key in ("title", "org", "url", "address"):
        if not isinstance(answer.get(key, ""), str):
            return None
    result = {"phones": [], "title": "", "org": "", "url": "", "address": ""}
    for raw in raw_phones:
        normal = valid_phone(raw, text)
        if normal and normal not in result["phones"]:
            result["phones"].append(normal)
    for key, maximum, ratio in (("title", 100, 1.0), ("org", 100, 1.0), ("address", 240, 0.8)):
        value = llm.plain_line(answer.get(key, ""), maximum)
        if value and not llm.instruction_like(value) and not llm.URL_LIKE.search(value) \
                and grounded(value, text, ratio):
            result[key] = value
    if answer.get("url"):
        result["url"] = valid_url(answer["url"], text) or ""
    return result


def has_details(details: dict) -> bool:
    return bool(details["phones"] or details["title"] or details["org"] or details["url"]
                or details["address"])


# --- staging ----------------------------------------------------------------------

def vcard_for(person: dict, details: dict) -> str:
    card = vobject.vCard()
    card.add("uid").value = person["addr"]
    # vobject refuses a card without FN; a nameless sender gets the full address, which
    # merge.name_score treats as a derived name (same fallback as merge.derive_fn).
    card.add("fn").value = (person.get("display_name") or "").strip() or person["addr"]
    card.add("email").value = person["addr"]
    for number in details["phones"]:
        card.add("tel").value = number
    if details["org"]:
        card.add("org").value = [details["org"], ""]
    if details["title"]:
        card.add("title").value = details["title"]
    if details["url"]:
        card.add("url").value = details["url"]
    if details["address"]:
        prop = card.add("adr")
        prop.value = vobject.vcard.Address(street=details["address"])
        prop.params["TYPE"] = ["WORK"]
    card.add("x-goose-relevant").value = "1"
    return card.serialize()


def stage_cards(store, cards: list) -> dict:
    import merge
    if not cards:
        return {"batch": None, "staged": 0, "skipped_already_imported": 0, "updates": 0}
    with tempfile.TemporaryDirectory(prefix="goose-contacts-mail-") as folder:
        for position, text in enumerate(cards):
            Path(folder, f"{position:04d}.vcf").write_text(text, encoding="utf-8")
        return merge.stage(store, "mail", [folder])


# --- the run ----------------------------------------------------------------------

def extract(store, run: llm.Run) -> dict:
    connection = sources.open_readonly(sources.mailgoose_path(), sources.MAIL_COLUMNS, "Mailgoose")
    state = load_state()
    done = state["done"]
    counts = {"people": 0, "skipped": 0, "no_body": 0, "fetch_attempts": 0, "fetched": 0, "asked": 0,
              "invalid": 0, "found": 0, "empty": 0, "fetch_unavailable": False}
    cards = []
    try:
        for person in sources.mail_people(connection):
            counts["people"] += 1
            if triage.automated_address(person["addr"]):
                counts["skipped"] += 1
                continue
            key = f"{person['account']}:{person['addr'].casefold()}"
            known = done.get(key, {})
            latest = sources.latest_received(connection, person["account"], person["addr"])
            if not latest:
                counts["skipped"] += 1
                continue
            if known.get("found") or (known.get("latest") == latest[0]["id"]
                                      and (known.get("done") or known.get("tries", 0) >= MAX_TRIES)):
                counts["skipped"] += 1
                continue
            run.check()
            message, body = None, None
            for position, candidate in enumerate(latest):
                body = sources.cached_body(connection, person["account"], candidate["gm_msgid"])
                if (body is None and position == 0 and not counts["fetch_unavailable"]
                        and counts["fetch_attempts"] < MAX_FETCH):
                    place = sources.mailbox_of(connection, person["account"], candidate["gm_msgid"])
                    if place is not None:
                        counts["fetch_attempts"] += 1
                        try:
                            body = sources.fetch_body(person["account"], place[0], place[1])
                        except sources.FetchUnavailable:
                            counts["fetch_unavailable"] = True
                        counts["fetched"] += 1 if body else 0
                if body:
                    message = candidate
                    break
            if message is None:
                counts["no_body"] += 1
                continue
            text = sources.signature_part(body)
            entry = {"latest": latest[0]["id"], "msg": message["id"], "done": True, "found": False,
                     "tries": known.get("tries", 0) if known.get("latest") == latest[0]["id"] else 0}
            if len(text) < 8:
                done[key] = entry
                counts["empty"] += 1
                continue
            prompt = build_prompt(person.get("display_name") or "", person["addr"], text)
            counts["asked"] += 1
            details = validate(run.ask(prompt, "signature", {"msg": f"mail:{message['id']}"}), text)
            if details is None:
                counts["invalid"] += 1
                entry["done"] = False
                entry["tries"] += 1
            elif has_details(details):
                try:
                    cards.append(vcard_for(person, details))
                except Exception:  # one bad record must not lose the run: count it, retry later
                    counts["invalid"] += 1
                    entry["done"] = False
                    entry["tries"] += 1
                else:
                    counts["found"] += 1
                    entry["found"] = True
            else:
                counts["empty"] += 1
            done[key] = entry
    except llm.LlmCapReached:
        pass
    finally:
        connection.close()
    staged = stage_cards(store, cards)
    save_state(state)  # after staging: a failed stage leaves the people to be read again
    return {**counts, "staged": staged["staged"], "batch": staged["batch"],
            "updates": staged["updates"], "skipped_already_imported": staged["skipped_already_imported"]}
