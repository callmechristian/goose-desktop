"""The "People dates" layer of Ember Calendar (CONTACTS-HUB.md 13.1), written to the birthdays.ics path Ember already reads.

Kinds, each a yearly all-day event with a stable UID (kind + contact + index among that kind's stored entries):
    birthday    🎂  BDAY                                  bday-<uid>@goose-contacts.local       (unchanged since v1)
    nameday     😇  X-GOOSE-NAMEDAY (stored only)         nameday-<uid>@...
    date        📅  X-GOOSE-DATE, with its label          date-<uid>-<i>@...
    anniversary 💍  X-GOOSE-EVENT of type wedding + date  anniv-<uid>-<i>@...
    kid         🎂  X-GOOSE-KID whose born value is a full date   kid-<uid>-<i>@...
Every event carries URL:goose-contacts://contact/<uid> and a DESCRIPTION that names the command to open the contact.
"""

from datetime import date, datetime, timezone
import re

DOMAIN = "goose-contacts.local"
FULL = re.compile(r"(\d{4})-(\d{2})-(\d{2})\Z")
YEARLESS = re.compile(r"--(\d{2})-(\d{2})\Z")
CALENDAR_NAME = "People dates"


def parse_day(value: str):
    """(year, month, day) of YYYY-MM-DD, or (2000, month, day) of --MM-DD (2000 is a leap year); None when not a real date."""
    value = str(value or "")
    found = FULL.fullmatch(value)
    year, month, day = (int(found.group(1)), int(found.group(2)), int(found.group(3))) if found else (0, 0, 0)
    if not found:
        found = YEARLESS.fullmatch(value)
        if not found:
            return None
        year, month, day = 2000, int(found.group(1)), int(found.group(2))
    try:
        date(year if year >= 1 else 2000, month, day)
    except ValueError:
        return None
    return year, month, day


def events_for(model: dict) -> list:
    """[{uid, kind, emoji, summary, day: (y, m, d), label}] for one contact, without duplicates."""
    uid, name = model["uid"], model["fn"] or "Unnamed"
    found, seen = [], set()

    def add(kind, ident, emoji, summary, stamp):
        day = parse_day(stamp)
        if day is None:
            return
        key = (kind, day[1], day[2], summary)
        if key in seen:  # the same thing twice on the same day is one event
            return
        seen.add(key)
        found.append({"uid": ident, "kind": kind, "emoji": emoji, "summary": f"{emoji} {summary}", "day": day})

    add("birthday", f"bday-{uid}@{DOMAIN}", "🎂", name, model.get("birthday"))
    add("nameday", f"nameday-{uid}@{DOMAIN}", "😇", f"{name}: name day", model.get("nameday"))
    for index, entry in enumerate(model.get("important_dates", [])):
        label = (entry.get("value") or "").strip()
        add("date", f"date-{uid}-{index}@{DOMAIN}", "📅", f"{name}: {label}" if label else name, entry.get("date"))
    for index, entry in enumerate(model.get("life_events", [])):
        if entry.get("type") == "wedding":
            add("anniversary", f"anniv-{uid}-{index}@{DOMAIN}", "💍", f"{name}: anniversary", entry.get("date"))
    for index, entry in enumerate(model.get("kids", [])):
        kid = (entry.get("value") or "").strip()
        if kid and FULL.fullmatch(entry.get("year") or ""):  # a year alone is not a date
            add("kid", f"kid-{uid}-{index}@{DOMAIN}", "🎂", f"{kid} ({name}'s child)", entry["year"])
    return found


def sort_key(item: dict):
    return (item["day"][1], item["day"][2], item["summary"].casefold(), item["uid"])


def render(models: list, escape, fold, stamp: str | None = None) -> str:
    stamp = stamp or datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//GoOSe Contacts//People dates//EN", "CALSCALE:GREGORIAN",
             f"X-WR-CALNAME:{CALENDAR_NAME}"]
    people = {}
    for model in models:
        for item in events_for(model):
            people[item["uid"]] = (model["uid"], item)
    for contact, item in sorted(people.values(), key=lambda pair: sort_key(pair[1])):
        year, month, day = item["day"]
        lines += ["BEGIN:VEVENT",
                  f"UID:{item['uid']}",
                  f"DTSTAMP:{stamp}",
                  f"DTSTART;VALUE=DATE:{year:04d}{month:02d}{day:02d}",
                  "RRULE:FREQ=YEARLY",
                  f"SUMMARY:{escape(item['summary'])}",
                  f"DESCRIPTION:{escape('Open in Contacts: desktop-contacts open ' + contact)}",
                  f"URL:goose-contacts://contact/{contact}",
                  "TRANSP:TRANSPARENT",
                  "END:VEVENT"]
    lines.append("END:VCALENDAR")
    return "\r\n".join(piece for line in lines for piece in fold(line)) + "\r\n"
