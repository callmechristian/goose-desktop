"""The life timeline of a person (CONTACTS-HUB.md 11.2): the normalized lanes, spans and marks the profile draws.

`build(model, now, first_contact)` turns the fields of a card into four lanes, each a list of spans (a stretch of time:
a place they lived, a school, a job) and marks (a moment: a wedding, a birth, a met-up). Positions are fractional years
(2018.46 is mid-June 2018) so the view only has to scale them. Nothing here is written back; every span and mark names the
field and entry it came from, so a click can open that field's picker.

    Places      lives-in / from (country and city), split at the "moved" life events; the birthday starts the first span
    Study·Work  education_history and work_history spans; the current job (org, title, job_since) when no open job is listed
    Life        born, the kids' birth years, life events, important dates that carry a year
    With you    known since, the first contact the activity knows when "since" is empty, the log entries, last seen

Date precision: a year (2014), a month (2014-06) and a day (2014-06-18) place a mark at mid-year, mid-month and the day; a
span edge at the start of its year or month, so "2014 to 2019" and "2019 to now" meet. A span with no end is open (to "now").
A yearless date (--06-18) has no place on a time axis and is left out; an entry with no usable date is listed in `undated`.

`cluster(items, gap)` groups marks of one lane that sit within `gap` years of each other, so a crowd of log entries can be
one dot with a popover. Op `timeline {uid, gap?}` returns `build` for a stored card, `gap` defaulting to a fortieth of the axis.
"""

from __future__ import annotations

from datetime import date, datetime
import re

import iso
import profile_schema

MAX_MARKS = 240                 # per lane; the oldest are dropped first (a log of years of calls)
AXIS_MIN_YEARS = 30             # the axis reaches at least this far back, so a sparse profile looks like a timeline
SOURCE_FIELDS = ("work_history", "education_history", "life_events", "important_dates", "log", "since", "last_seen")
MONTHS = ("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")
LANES = (
    {"key": "places", "label": "Places", "hint": "Where they lived", "field": "country", "tab": "add"},
    {"key": "study", "label": "Study · Work", "hint": "Schools, jobs", "field": "work_history", "tab": "add"},
    {"key": "life", "label": "Life", "hint": "Moves, wedding, kids, big moments", "field": "life_events", "tab": "add"},
    {"key": "with", "label": "With you", "hint": "Met, calls, visits", "field": "log", "tab": "add"},
)
EVENT_ICONS = {item["key"]: item["icon"] for item in profile_schema.VOCAB["event_types"]}
LOG_ICONS = {item["key"]: item["icon"] for item in profile_schema.VOCAB["log_types"]}
LOG_LABELS = {item["key"]: item["label"] for item in profile_schema.VOCAB["log_types"]}
EVENT_LABELS = {item["key"]: item["label"] for item in profile_schema.VOCAB["event_types"]}
DATE_PATTERN = re.compile(r"(\d{4})(?:-(\d{2})(?:-(\d{2}))?)?\Z")


def parse_date(text) -> dict | None:
    """{year, month, day, precision} of "YYYY", "YYYY-MM" or "YYYY-MM-DD"; None for yearless, empty or impossible dates."""
    found = DATE_PATTERN.fullmatch(str(text or "").strip())
    if not found:
        return None
    year, month, day = int(found.group(1)), found.group(2), found.group(3)
    if not 1000 <= year <= 2999:
        return None
    try:
        if day:
            date(year, int(month), int(day))
        elif month and not 1 <= int(month) <= 12:
            return None
    except ValueError:
        return None
    return {"year": year, "month": int(month) if month else 0, "day": int(day) if day else 0,
            "precision": "day" if day else "month" if month else "year"}


def position(parsed: dict, role: str = "point") -> float:
    """The fractional year of a parsed date. role "point" centres an approximate date in its year or month; "start" and "end"
    (the edges of a span) use the start of the year or month, so adjacent spans touch."""
    year, month, day = parsed["year"], parsed["month"], parsed["day"]
    if day:
        spent = date(year, month, day).timetuple().tm_yday - 1
        return year + spent / (366.0 if year % 4 == 0 and (year % 100 or year % 400 == 0) else 365.0)
    if month:
        return year + (month - 1) / 12.0 + (1 / 24.0 if role == "point" else 0.0)
    return year + (0.5 if role == "point" else 0.0)


def now_position(now: date) -> float:
    return position({"year": now.year, "month": now.month, "day": now.day, "precision": "day"})


def when_label(parsed: dict) -> str:
    if parsed["day"]:
        return f"{parsed['day']} {MONTHS[parsed['month'] - 1]} {parsed['year']}"
    if parsed["month"]:
        return f"{MONTHS[parsed['month'] - 1]} {parsed['year']}"
    return str(parsed["year"])


def duration_label(years: float) -> str:
    if years >= 1.5:
        return f"{round(years)} years"
    if years >= 0.95:
        return "1 year"
    months = round(years * 12)
    return f"{months} months" if months >= 2 else ""


def birth_of(model: dict) -> dict | None:
    """The birthday as a parsed date when it carries a year (a yearless birthday has no place on the axis)."""
    return parse_date(model.get("birthday", ""))


def entries_of(model: dict, key: str) -> list:
    value = model.get(key)
    return value if isinstance(value, list) else []


# --- the lanes ---------------------------------------------------------------------------------------------

def span(lane, kind, label, start, end, now_at, **extra) -> dict:
    """One span. start / end are parsed dates or None; an end of None is open (to now), a start of None open at the left."""
    at_from = position(start, "start") if start else None
    at_to = position(end, "end") if end else now_at
    if at_from is not None and at_to < at_from:
        at_from, at_to = at_to, at_from
    result = {"lane": lane, "kind": kind, "label": label, "from": at_from, "to": at_to,
              "from_label": when_label(start) if start else "?", "to_label": when_label(end) if end else "now",
              "open": end is None, "open_start": start is None}
    if at_from is not None:
        result["duration"] = duration_label(at_to - at_from)
    result.update(extra)
    return result


def mentions(text: str, place: str) -> bool:
    """Whether a life event's wording names the place ("New flat in Cluj" names Cluj-Napoca)."""
    words = [word for word in re.split(r"[\s,\-]+", iso.fold(place)) if len(word) >= 4]
    return any(word in iso.fold(text) for word in words)


def places_lane(model: dict, now: date, now_at: float, moves: list) -> tuple:
    """(spans, marks) of the Places lane: the origin up to the first "moved" event, the home from the first move that names it
    (else the last move), or from the birth when they are the same place; the card has no other history of where someone
    lived, so nothing else is invented. `moves` are (parsed date, wording) sorted by date."""
    countries = entries_of(model, "country")
    home = next((entry for entry in countries if entry.get("role") == "home"), None)
    origin = next((entry for entry in countries if entry.get("role") == "origin"), None)
    birth = birth_of(model)
    city = next((entry["city"] for entry in entries_of(model, "addresses") if entry.get("city")), "")
    birthplace = (model.get("birthplace") or "").strip()
    spans, marks = [], []

    def place(code, role, index):
        return {"country": code, "flag": iso.flag(code), "country_name": iso.country_name(code), "field": "country", "index": index,
                "id": f"country:{role}", "icon": "map-pin", "tab": ""}

    home_label = (city or (iso.country_name(home["value"]) if home else "")).strip()
    origin_label = (birthplace or (iso.country_name(origin["value"]) if origin else "")).strip()
    same = home is not None and (origin is None or origin["value"] == home["value"])
    if home is not None and same:
        spans.append(span("places", "home", home_label, birth, None, now_at, sub=iso.country_name(home["value"]),
                          **place(home["value"], "home", countries.index(home))))
    elif home is not None:
        first_move = moves[0][0] if moves else None
        naming = [stamp for stamp, wording in moves if mentions(wording, city) or mentions(wording, iso.country_name(home["value"]))]
        last_move = naming[0] if naming else moves[-1][0] if moves else None
        if first_move is not None:
            spans.append(span("places", "origin", origin_label, birth, first_move, now_at, sub=iso.country_name(origin["value"]),
                              **place(origin["value"], "origin", countries.index(origin))))
        elif origin is not None and birth is not None:
            marks.append({"lane": "places", "kind": "origin", "label": origin_label, "sub": "Born here", "at": position(birth, "point"),
                          "date": model.get("birthday", ""), "precision": "day", "when": when_label(birth),
                          **place(origin["value"], "origin", countries.index(origin))})
        spans.append(span("places", "home", home_label, last_move, None, now_at, sub=iso.country_name(home["value"]),
                          **place(home["value"], "home", countries.index(home))))
    elif origin is not None:
        spans.append(span("places", "origin", origin_label, birth, None, now_at, sub=iso.country_name(origin["value"]),
                          **place(origin["value"], "origin", countries.index(origin))))
    return spans, marks


def study_lane(model: dict, now_at: float, undated: list) -> list:
    spans = []
    for key, kind, icon in (("education_history", "study", "graduation-cap"), ("work_history", "work", "briefcase")):
        for index, entry in enumerate(entries_of(model, key)):
            start, end = parse_date(entry.get("from", "")), parse_date(entry.get("to", ""))
            if start is None and end is None:
                undated.append({"field": key, "index": index, "label": entry.get("value", "")})
                continue
            spans.append(span("study", kind, entry.get("value", ""), start, end, now_at, sub=entry.get("role", ""), icon=icon,
                              field=key, index=index, id=f"{key}:{index}", tab=""))
    # the current job, when the card says one (org, title, since) and no listed job runs to now
    if model.get("org") and not any(item["kind"] == "work" and item["open"] for item in spans):
        since = parse_date(model.get("job_since", ""))
        if since is not None:
            spans.append(span("study", "work", model["org"], since, None, now_at, sub=model.get("title", ""), icon="briefcase",
                              field="job_since", index=0, id="job_since", tab="", derived=True))
    return spans


def life_marks(model: dict, undated: list) -> list:
    marks = []
    birth = birth_of(model)
    if birth is not None:
        marks.append({"lane": "life", "kind": "born", "label": "Born", "sub": "", "icon": "cake", "at": position(birth, "point"),
                      "date": model.get("birthday", ""), "precision": birth["precision"], "when": when_label(birth),
                      "field": "birthday", "index": 0, "id": "birthday", "tab": ""})
    for index, entry in enumerate(entries_of(model, "kids")):
        born = parse_date(entry.get("year", ""))
        if born is None:
            continue
        marks.append({"lane": "life", "kind": "kid", "label": entry.get("value", "Child"), "sub": "Born " + when_label(born),
                      "icon": "baby", "at": position(born, "point"), "date": entry.get("year", ""), "precision": born["precision"],
                      "when": when_label(born), "field": "kids", "index": index, "id": f"kids:{index}", "tab": ""})
    for index, entry in enumerate(entries_of(model, "life_events")):
        stamp = parse_date(entry.get("date", ""))
        kind = entry.get("type") or "other"
        if stamp is None:
            undated.append({"field": "life_events", "index": index, "label": entry.get("value", "")})
            continue
        marks.append({"lane": "life", "kind": kind, "label": entry.get("value") or EVENT_LABELS.get(kind, "Event"),
                      "sub": EVENT_LABELS.get(kind, ""), "icon": EVENT_ICONS.get(kind, "star"), "at": position(stamp, "point"),
                      "date": entry.get("date", ""), "precision": stamp["precision"], "when": when_label(stamp),
                      "field": "life_events", "index": index, "id": f"life_events:{index}", "tab": ""})
    for index, entry in enumerate(entries_of(model, "important_dates")):
        stamp = parse_date(entry.get("date", ""))
        if stamp is None:                            # yearless dates recur every year: no place on an axis
            continue
        marks.append({"lane": "life", "kind": "date", "label": entry.get("value", ""), "sub": "Important date", "icon": "calendar-heart",
                      "at": position(stamp, "point"), "date": entry.get("date", ""), "precision": stamp["precision"],
                      "when": when_label(stamp), "field": "important_dates", "index": index, "id": f"important_dates:{index}", "tab": ""})
    return marks


def with_you(model: dict, now: date, now_at: float, first: dict | None, undated: list) -> tuple:
    marks, spans = [], []
    since = parse_date(model.get("since", ""))
    start_at = None
    if since is not None:
        start_at = position(since, "point")
        marks.append({"lane": "with", "kind": "met", "label": "Met · " + when_label(since), "short": "Met", "sub": model.get("met", ""),
                      "icon": "goose", "at": start_at, "date": model.get("since", ""), "precision": since["precision"],
                      "when": when_label(since), "field": "since", "index": 0, "id": "since", "tab": ""})
    elif first is not None and parse_date(first.get("month", "")) is not None:
        stamp = parse_date(first["month"])
        start_at = position(stamp, "point")
        marks.append({"lane": "with", "kind": "first_contact", "label": f"First {str(first.get('channel_name') or first.get('channel') or 'contact').lower()} · {stamp['year']}",
                      "short": "First contact", "sub": "Derived from your messages", "icon": "goose", "at": start_at,
                      "date": first["month"], "precision": "month", "when": when_label(stamp), "field": "since", "index": 0,
                      "id": "first_contact", "tab": "", "derived": True})
    if start_at is not None and start_at < now_at:
        spans.append({"lane": "with", "kind": "bond", "label": "", "from": start_at, "to": now_at, "from_label": "", "to_label": "now",
                      "open": True, "open_start": False, "row": 0, "id": "bond", "field": "since", "index": 0, "tab": ""})
    for index, entry in enumerate(entries_of(model, "log")):
        stamp = parse_date(entry.get("date", ""))
        kind = entry.get("type") or "note"
        if stamp is None:
            undated.append({"field": "log", "index": index, "label": entry.get("value", "")})
            continue
        marks.append({"lane": "with", "kind": kind, "label": entry.get("value", ""), "sub": LOG_LABELS.get(kind, ""),
                      "icon": LOG_ICONS.get(kind, "notebook-pen"), "at": position(stamp, "point"), "date": entry.get("date", ""),
                      "precision": stamp["precision"], "when": when_label(stamp), "field": "log", "index": index,
                      "id": f"log:{index}", "tab": "", "minor": kind not in ("met", "event")})
    seen = parse_date(model.get("last_seen", ""))
    if seen is not None:
        for item in marks:                  # a logged meeting on the day of "last seen" is the same moment: it stays as a tick
            if item["kind"] == "met" and item["field"] == "log" and item["date"] == model.get("last_seen", ""):
                item["minor"] = True
        at = position(seen, "point")
        marks.append({"lane": "with", "kind": "last_seen", "label": "Last seen · " + when_label(seen), "short": "Last seen", "sub": "In person",
                      "icon": "users", "at": at, "date": model.get("last_seen", ""), "precision": seen["precision"],
                      "when": when_label(seen), "ago_days": max(0, (now - date(seen["year"], seen["month"] or 6, seen["day"] or 15)).days),
                      "field": "last_seen", "index": 0, "id": "last_seen", "tab": ""})
    return spans, marks


# --- rows, clusters and the whole timeline -----------------------------------------------------------------

def assign_rows(spans: list) -> int:
    """Greedy rows so spans that overlap in time do not sit on top of each other; returns the number of rows."""
    ends: list = []
    for item in sorted(spans, key=lambda s: (s["from"] if s["from"] is not None else -1e9, s["to"])):
        start = item["from"] if item["from"] is not None else -1e9
        for row, end in enumerate(ends):
            if start >= end - 1e-9:
                ends[row] = item["to"]
                item["row"] = row
                break
        else:
            item["row"] = len(ends)
            ends.append(item["to"])
    return len(ends)


def cluster(items: list, gap: float, minor_gap: float | None = None) -> list:
    """Groups of two or more items of one lane and one weight within `gap` years of the previous one: [{id, lane, minor, at,
    from, to, count, ids}]. The two weights are marks with a label and the minor ones drawn as thin ticks, which group only
    within `minor_gap` (a quarter of `gap` unless given). Each grouped item gets the group's id in `cluster`; an item that
    stands alone gets ""."""
    groups, current = [], None
    for item in sorted(items, key=lambda m: (m["lane"], bool(m.get("minor")), m["at"])):
        item["cluster"] = ""
        minor = bool(item.get("minor"))
        limit = (gap / 4 if minor_gap is None else minor_gap) if minor else gap
        same = current is not None and item["lane"] == current["lane"] and minor == current["minor"]
        if same and item["at"] - current["items"][-1]["at"] <= limit:
            current["items"].append(item)
        else:
            current = {"lane": item["lane"], "minor": minor, "items": [item]}
            groups.append(current)
    result = []
    for group in groups:
        members = group["items"]
        if len(members) < 2:
            continue
        identifier = f"c{len(result)}"
        for member in members:
            member["cluster"] = identifier
        result.append({"id": identifier, "lane": group["lane"], "minor": group["minor"],
                       "at": sum(m["at"] for m in members) / len(members), "from": members[0]["at"], "to": members[-1]["at"],
                       "count": len(members), "ids": [m["id"] for m in members]})
    return result


def build(model: dict, now: date | None = None, first_contact: dict | None = None, gap: float | None = None) -> dict:
    """The timeline of one card: {uid, now, start, end, lanes: [{key, label, hint, field, tab, rows, spans, marks, empty}],
    clusters, undated, known: {n, m}, empty, first_contact}. Positions are fractional years."""
    now = now or date.today()
    now_at = now_position(now)
    undated: list = []
    moves = sorted(((parse_date(entry.get("date", "")), entry.get("value", "")) for entry in entries_of(model, "life_events")
                    if entry.get("type") == "moved" and parse_date(entry.get("date", "")) is not None),
                   key=lambda move: position(move[0], "start"))
    place_spans, place_marks = places_lane(model, now, now_at, moves)
    with_spans, with_marks = with_you(model, now, now_at, first_contact, undated)
    parts = {
        "places": (place_spans, place_marks),
        "study": (study_lane(model, now_at, undated), []),
        "life": ([], life_marks(model, undated)),
        "with": (with_spans, with_marks),
    }
    positions = [p for spans, marks in parts.values() for item in spans for p in (item["from"],) if p is not None]
    positions += [mark["at"] for _, marks in parts.values() for mark in marks]
    start = float(int(min([now_at - AXIS_MIN_YEARS] + positions) // 5 * 5))
    end = now_at + 0.35
    lanes = []
    all_marks = []
    for definition in LANES:
        spans, marks = parts[definition["key"]]
        marks = sorted(marks, key=lambda mark: mark["at"])[-MAX_MARKS:]
        for item in spans:
            if item["from"] is None:
                item["from"] = start
        lanes.append(dict(definition, spans=spans, marks=marks, rows=assign_rows([s for s in spans if s["kind"] != "bond"]) or 1,
                          empty=not spans and not marks))
        all_marks.extend(marks)
    window = max(1.0, end - start)
    clusters = cluster(all_marks, gap if gap is not None else window / 40.0)
    filled = sum(1 for key in SOURCE_FIELDS if profile_schema.is_filled(profile_schema.BY_KEY[key], model))
    first = None
    if first_contact is not None:
        first = {key: first_contact.get(key) for key in ("at", "month", "channel", "channel_name", "label")}
    return {"uid": model.get("uid", ""), "now": now.isoformat(), "now_at": now_at, "start": start, "end": end, "lanes": lanes,
            "clusters": clusters, "undated": undated, "known": {"n": filled, "m": len(SOURCE_FIELDS)},
            "empty": all(lane["empty"] for lane in lanes), "first_contact": first}


def for_uid(store, uid, gap=None, archived: bool = False, now: date | None = None) -> dict:
    """Op `timeline`: the timeline of a stored card (the first contact comes from the activity db)."""
    import backend
    import profiles
    if not isinstance(uid, str) or not uid:
        raise backend.ContactError("invalid_request", "timeline needs a uid")
    if gap is not None and (isinstance(gap, bool) or not isinstance(gap, (int, float)) or not 0 < gap <= 50):
        raise backend.ContactError("invalid_request", "gap must be a number of years between 0 and 50")
    model = store.detail(uid, archived)
    if model["kind"] == "business":
        return {"timeline": None}
    derived = profiles.derived(model, datetime.combine(now, datetime.min.time()) if now else None)
    return {"timeline": build(model, now, derived.get("first_contact"), float(gap) if gap is not None else None)}
