#!/usr/bin/env python3
"""Evolution Data Server bridge for Ember Calendar.

The UI speaks one JSON object per line. All event writes go through ECal;
this module never edits EDS's calendar files. Configuration and pre-mutation
snapshots follow XDG_CONFIG_HOME and XDG_STATE_HOME.
"""

from __future__ import annotations

import argparse
from datetime import date, datetime, time, timedelta, timezone
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import traceback
import uuid
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

import gi

gi.require_version("ECal", "2.0")
gi.require_version("EDataServer", "1.2")
# Arch's current ECal is built against libical 4; older supported desktops use 3.
for _ical_version in ("4.0", "3.0"):
    try:
        gi.require_version("ICalGLib", _ical_version)
        break
    except ValueError:
        pass
else:
    raise RuntimeError("The ICalGLib introspection package is missing")

from gi.repository import ECal, EDataServer, GLib, ICalGLib as ICal  # noqa: E402


DEFAULT_SETTINGS = {
    "accent": "#D98B5F",
    "fontFamily": "Adwaita Sans",
    "weekStart": 1,
    "hourHeight": 64,
    "agendaWidth": 300,
    "startHour": 8,
    # Minutes before a new event's start for its reminder; -1 adds none.
    "reminderMinutes": 15,
    # Source UIDs shown next to the main calendar; null picks them automatically.
    "visibleCalendars": None,
}
INTEGER_SETTINGS = {
    "weekStart": (0, 6),
    "hourHeight": (32, 128),
    "agendaWidth": (220, 600),
    "startHour": (0, 23),
    "reminderMinutes": (-1, 10080),
}
DATE_PATTERN = re.compile(r"\d{4}-\d{2}-\d{2}\Z")
UTC = timezone.utc
LOCAL_SOURCE_ID = "ember-calendar-local"
HOLIDAY_REGION = "Romania"
BIRTHDAYS_CALENDAR = {"id": "goose-contacts-birthdays", "name": "Birthdays", "color": "#C78BD9"}


def xdg_path(variable: str, fallback: str) -> Path:
    value = os.environ.get(variable)
    return Path(value).expanduser() if value else Path.home() / fallback


def local_timezone_name() -> str:
    candidates = [os.environ.get("TZ", "").removeprefix(":")]
    localtime = Path("/etc/localtime")
    if localtime.is_symlink():
        resolved = str(localtime.resolve())
        if "/zoneinfo/" in resolved:
            candidates.append(resolved.split("/zoneinfo/", 1)[1])
    try:
        candidates.append(Path("/etc/timezone").read_text().strip())
    except OSError:
        pass
    for candidate in candidates:
        if candidate:
            try:
                ZoneInfo(candidate)
                return candidate
            except (ValueError, ZoneInfoNotFoundError):
                continue
    return "UTC"


def write_atomic(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    descriptor, temporary = tempfile.mkstemp(prefix=".ember-", dir=path.parent)
    try:
        os.fchmod(descriptor, 0o600)
        with os.fdopen(descriptor, "w", encoding="utf-8", newline="") as output:
            output.write(content)
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, path)
    finally:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass


def validated_settings(values: dict, base: dict | None = None) -> dict:
    if not isinstance(values, dict):
        raise ValueError("Settings must be an object")
    result = dict(DEFAULT_SETTINGS if base is None else base)
    for key, value in values.items():
        if key not in DEFAULT_SETTINGS:
            raise ValueError(f"Unknown setting: {key}")
        if key in INTEGER_SETTINGS:
            minimum, maximum = INTEGER_SETTINGS[key]
            if type(value) is not int or not minimum <= value <= maximum:
                raise ValueError(f"{key} must be an integer from {minimum} to {maximum}")
        elif key == "accent":
            if not isinstance(value, str) or not re.fullmatch(r"#[0-9a-fA-F]{6}", value):
                raise ValueError("Accent must be a color such as #D98B5F")
            value = value.upper()
        elif key == "visibleCalendars":
            if value is not None and (not isinstance(value, list) or len(value) > 100 or not all(
                    isinstance(item, str) and re.fullmatch(r"[A-Za-z0-9._-]{1,128}", item) for item in value)):
                raise ValueError("visibleCalendars must be null or a list of calendar identifiers")
        elif key == "fontFamily":
            if not isinstance(value, str) or not value.strip() or len(value) > 128:
                raise ValueError("Font family must be a nonempty name")
            if any(ord(character) < 32 for character in value):
                raise ValueError("Font family cannot contain control characters")
            value = value.strip()
        result[key] = value
    return result


def parsed_date(value, label: str) -> date:
    if not isinstance(value, str) or not DATE_PATTERN.fullmatch(value):
        raise ValueError(f"{label} must be a date in YYYY-MM-DD format")
    try:
        return date.fromisoformat(value)
    except ValueError as error:
        raise ValueError(f"{label} is not a valid date") from error


def clean_text(value, label: str, *, maximum: int, required: bool = False) -> str:
    if value is None:
        value = ""
    if not isinstance(value, str) or "\0" in value or len(value) > maximum:
        raise ValueError(f"{label} must be text with at most {maximum} characters")
    if required:
        value = value.strip()
        if not value:
            raise ValueError("Give the event a title")
    return value


def remove_properties(component, kind) -> None:
    while (prop := component.get_first_property(kind)) is not None:
        component.remove_property(prop)


def has_recurrence(component) -> bool:
    return any(component.get_first_property(kind) is not None for kind in (
        ICal.PropertyKind.RRULE_PROPERTY,
        ICal.PropertyKind.RDATE_PROPERTY,
        ICal.PropertyKind.EXRULE_PROPERTY,
        ICal.PropertyKind.EXDATE_PROPERTY,
        ICal.PropertyKind.RECURRENCEID_PROPERTY,
    ))


class CalendarBackend:
    def __init__(self):
        # Tests pin a throwaway source; otherwise the Google primary calendar, when an
        # account is set up, else the local Personal calendar.
        self.source_id = os.environ.get("EMBER_CALENDAR_SOURCE_ID") or None
        if self.source_id is not None and not re.fullmatch(r"[A-Za-z0-9._-]{1,128}", self.source_id):
            raise ValueError("Calendar source identifier is invalid")
        self.timezone_name = local_timezone_name()
        self.zone = ZoneInfo(self.timezone_name)
        self.ical_zone = ICal.Timezone.get_builtin_timezone(self.timezone_name)
        if self.ical_zone is None:
            self.ical_zone = ICal.Timezone.get_utc_timezone()
        self.settings_path = xdg_path("XDG_CONFIG_HOME", ".config") / "ember-calendar/settings.json"
        self.backup_path = xdg_path("XDG_STATE_HOME", ".local/state") / "ember-calendar/backups"
        self.birthdays_path = xdg_path("XDG_DATA_HOME", ".local/share") / "goose-contacts/birthdays.ics"
        self.birthdays_signature = None
        self.birthdays_cache = []
        self.registry = None
        self.source = None
        self.client = None
        self.clients = {}
        self.timezone_cache = {}
        self.settings = dict(DEFAULT_SETTINGS)
        try:
            self.settings = validated_settings(json.loads(self.settings_path.read_text()))
        except FileNotFoundError:
            pass
        except (OSError, ValueError, TypeError) as error:
            print(f"Ignoring invalid calendar settings: {error}", file=sys.stderr)

    def connect(self) -> None:
        if self.client is not None:
            return
        self.registry = EDataServer.SourceRegistry.new_sync(None)
        if self.source_id is None:
            self.source_id = self.google_primary() or LOCAL_SOURCE_ID
        source = self.registry.ref_source(self.source_id)
        if source is None and self.source_id.startswith("ember-"):
            source = self.local_source()
        if source is None:
            raise ValueError(f"Calendar {self.source_id} is not set up in Evolution Data Server")
        if not source.has_extension(EDataServer.SOURCE_EXTENSION_CALENDAR):
            raise ValueError("The Ember source identifier belongs to a non-calendar source")
        self.source = source
        self.client = self.open_client(source)
        self.client.set_default_timezone(self.ical_zone)

    def local_source(self):
        source = EDataServer.Source.new_with_uid(self.source_id, None)
        source.set_display_name("Personal")
        source.set_parent("local-stub")
        source.set_enabled(True)
        extension = source.get_extension(EDataServer.SOURCE_EXTENSION_CALENDAR)
        extension.set_backend_name("local")
        extension.set_color(DEFAULT_SETTINGS["accent"])
        self.registry.commit_source_sync(source, None)
        # commit_source_sync may complete before the source-added signal arrives.
        context = GLib.MainContext.default()
        for _ in range(100):
            while context.pending():
                context.iteration(False)
            committed = self.registry.ref_source(self.source_id)
            if committed is not None:
                return committed
        return source

    def google_primary(self):
        # A Google collection names its primary calendar after the account address.
        for collection in self.registry.list_sources(EDataServer.SOURCE_EXTENSION_COLLECTION):
            extension = collection.get_extension(EDataServer.SOURCE_EXTENSION_COLLECTION)
            if not collection.get_enabled() or extension.get_backend_name() != "google":
                continue
            identity = extension.get_identity() or collection.get_display_name()
            for source in self.calendar_sources():
                if source.get_parent() == collection.get_uid() and source.get_display_name() == identity:
                    return source.get_uid()
        return None

    def calendar_sources(self) -> list:
        return [source for source in self.registry.list_sources(EDataServer.SOURCE_EXTENSION_CALENDAR)
                if source.get_enabled()]

    def open_client(self, source):
        uid = source.get_uid()
        if uid not in self.clients:
            client = ECal.Client.connect_sync(source, ECal.ClientSourceType.EVENTS, 10, None)
            if client is None:
                raise RuntimeError(f"Could not open the calendar {source.get_display_name()}")
            client.set_default_timezone(self.ical_zone)
            self.clients[uid] = client
        return self.clients[uid]

    def visible_sources(self) -> list:
        """The main calendar first, then the other calendars shown read-along."""
        self.connect()
        chosen = self.settings["visibleCalendars"]
        others = []
        if self.source.get_parent() != "local-stub":
            siblings = [source for source in self.calendar_sources()
                        if source.get_parent() == self.source.get_parent() and source.get_uid() != self.source_id]
            if chosen is not None:
                others = [source for source in siblings if source.get_uid() in chosen]
            else:
                # Automatic choice: the account's own calendars plus one copy of the local
                # public holidays; other holiday feeds and Google's contact birthdays
                # (Ember shows Contacts birthdays itself) stay hidden.
                region = HOLIDAY_REGION
                seen_holidays = False
                for source in sorted(siblings, key=lambda item: item.get_uid()):
                    name = source.get_display_name()
                    if name == "Birthdays":
                        continue
                    if "holiday" in name.casefold():
                        if name != f"Holidays in {region}" or seen_holidays:
                            continue
                        seen_holidays = True
                    others.append(source)
                others.sort(key=lambda item: item.get_display_name().casefold())
        return [self.source] + others

    def calendar_model(self, source) -> dict:
        extension = source.get_extension(EDataServer.SOURCE_EXTENSION_CALENDAR)
        main = source.get_uid() == self.source_id
        return {
            "id": source.get_uid(),
            "name": source.get_display_name(),
            "color": self.settings["accent"] if main else (extension.get_color() or self.settings["accent"]).upper(),
            "main": main,
            "local": source.get_parent() == "local-stub",
        }

    def calendar(self) -> dict:
        self.connect()
        return self.calendar_model(self.source)

    def components(self, client=None) -> list:
        self.connect()
        client = client or self.client
        success, components = client.get_object_list_as_comps_sync("#t", None)
        if not success:
            raise RuntimeError("Could not read the calendar")
        return [component.get_icalcomponent() for component in components]

    def writable_client(self, identifier):
        """The client for an event's calendar, or the main one for a new event."""
        self.connect()
        if identifier in (None, "", self.source_id):
            return self.source_id, self.client
        for source in self.visible_sources():
            if source.get_uid() == identifier:
                client = self.open_client(source)
                if client.is_readonly():
                    raise ValueError(f"{source.get_display_name()} is read-only")
                return identifier, client
        raise ValueError("This event belongs to another calendar")

    def original(self, uid, rid=None, client=None):
        self.connect()
        client = client or self.client
        uid = clean_text(uid, "Event identifier", maximum=512, required=True)
        if rid:
            raise ValueError("Recurring events are read-only in this version")
        success, family = client.get_objects_for_uid_sync(uid, None)
        if not success or not family:
            raise ValueError("The event no longer exists")
        raw = [component.get_icalcomponent() for component in family]
        if len(raw) != 1 or any(has_recurrence(component) for component in raw):
            raise ValueError("Recurring events are read-only in this version")
        return raw[0].clone()

    def parsed_datetime(self, value, label: str) -> datetime:
        if not isinstance(value, str) or "T" not in value:
            raise ValueError(f"{label} must include a date and time")
        try:
            result = datetime.fromisoformat(value)
        except ValueError as error:
            raise ValueError(f"{label} is not a valid date and time") from error
        if result.tzinfo is None or result.utcoffset() is None:
            raise ValueError(f"{label} must include its UTC offset, such as +03:00")
        return result.astimezone(self.zone).replace(microsecond=0)

    def time_for(self, value: date | datetime):
        if isinstance(value, datetime):
            utc = value.astimezone(UTC)
            text = f"{utc.year:04d}{utc.month:02d}{utc.day:02d}T{utc.hour:02d}{utc.minute:02d}{utc.second:02d}Z"
        else:
            text = f"{value.year:04d}{value.month:02d}{value.day:02d}"
        return ICal.Time.new_from_string(text)

    def snapshot(self, reason: str, source_id=None, client=None) -> None:
        source_id = source_id or self.source_id
        client = client or self.client
        calendar = ICal.Component.new_vcalendar()
        calendar.add_property(ICal.Property.new_version("2.0"))
        calendar.add_property(ICal.Property.new_prodid("-//Ember Calendar//Local Calendar//EN"))
        exported_timezones = set()
        for component in self.components(client):
            # ECal supplies every referenced timezone, including custom definitions
            # stored in this calendar. A raw VEVENT-only export would lose them.
            complete_text = client.get_component_as_string(component)
            if not complete_text:
                raise RuntimeError("Could not create a complete calendar backup")
            complete = ICal.Component.new_from_string(complete_text)
            if complete is None:
                raise RuntimeError("Could not parse the calendar backup")
            definition = complete.get_first_component(ICal.ComponentKind.VTIMEZONE_COMPONENT)
            while definition is not None:
                tzid_property = definition.get_first_property(ICal.PropertyKind.TZID_PROPERTY)
                tzid = tzid_property.get_value_as_string() if tzid_property is not None else definition.as_ical_string()
                if tzid not in exported_timezones:
                    calendar.add_component(definition.clone())
                    exported_timezones.add(tzid)
                definition = complete.get_next_component(ICal.ComponentKind.VTIMEZONE_COMPONENT)
            calendar.add_component(component.clone())
        stamp = datetime.now(UTC).strftime("%Y%m%dT%H%M%S.%fZ")
        filename = f"{source_id}-{stamp}-{reason}-{uuid.uuid4().hex[:8]}.ics"
        write_atomic(self.backup_path / filename, calendar.as_ical_string())
        # Keep a bounded history per source; failed operations also keep snapshots.
        previous = sorted(self.backup_path.glob(f"{source_id}-*.ics"), key=lambda path: path.name)
        for path in previous[:-30]:
            path.unlink()

    def ical_datetime(self, value, component, kind, client=None) -> date | datetime:
        if value is None or value.is_null_time() or not value.is_valid_time():
            raise ValueError("An event has an invalid calendar time")
        if value.is_date():
            return date(value.get_year(), value.get_month(), value.get_day())
        zone = value.get_timezone()
        if value.is_utc():
            zone = ICal.Timezone.get_utc_timezone()
        if zone is None:
            prop = component.get_first_property(kind)
            parameter = prop.get_first_parameter(ICal.ParameterKind.TZID_PARAMETER) if prop else None
            tzid = parameter.get_tzid() if parameter else None
            if tzid:
                if tzid not in self.timezone_cache:
                    resolved = ICal.Timezone.get_builtin_timezone(tzid)
                    if resolved is None:
                        success, resolved = (client or self.client).get_timezone_sync(tzid, None)
                        if not success:
                            raise ValueError(f"Unknown event timezone: {tzid}")
                    self.timezone_cache[tzid] = resolved
                zone = self.timezone_cache[tzid]
        return datetime.fromtimestamp(value.as_timet_with_zone(zone or self.ical_zone), self.zone)

    def event_model(self, component, start=None, end=None, *, recurring=None, calendar_id=None,
                    client=None, writable=True) -> dict:
        start = self.ical_datetime(start or component.get_dtstart(), component, ICal.PropertyKind.DTSTART_PROPERTY, client)
        end_time = end or component.get_dtend()
        if end_time is None or end_time.is_null_time():
            # Some feeds omit DTEND: a date lasts one day (fixed below), a time is an instant.
            end = start
        else:
            end = self.ical_datetime(end_time, component, ICal.PropertyKind.DTEND_PROPERTY, client)
        all_day = not isinstance(start, datetime)
        if all_day and end <= start:
            end = start + timedelta(days=1)
        recurring = has_recurrence(component) if recurring is None else recurring
        rid_prop = component.get_first_property(ICal.PropertyKind.RECURRENCEID_PROPERTY)
        rid = rid_prop.get_value_as_string() if rid_prop is not None else ""
        if recurring and not rid:
            rid = start.isoformat()
        return {
            "uid": component.get_uid(),
            "calendarId": calendar_id or self.source_id,
            "rid": rid,
            "summary": component.get_summary() or "Untitled event",
            "description": component.get_description() or "",
            "location": component.get_location() or "",
            "start": start.isoformat() if all_day else start.isoformat(timespec="seconds"),
            "end": end.isoformat() if all_day else end.isoformat(timespec="seconds"),
            "allDay": all_day,
            "recurring": recurring,
            "editable": writable and not recurring,
        }

    def birthdays(self) -> list:
        # Read-only contact birthday layer: goose-contacts regenerates this .ics
        # on every contact save. Re-parse only when the file actually changed.
        try:
            stat = self.birthdays_path.stat()
            signature = (stat.st_mtime_ns, stat.st_size)
        except OSError:
            signature = None
        if signature != self.birthdays_signature:
            self.birthdays_signature = signature
            self.birthdays_cache = self.parse_birthdays()
        return self.birthdays_cache

    def parse_birthdays(self) -> list:
        if self.birthdays_signature is None:
            return []
        try:
            calendar = ICal.Component.new_from_string(self.birthdays_path.read_text(encoding="utf-8"))
            if calendar is None:
                raise ValueError("not an iCalendar stream")
            entries = []
            component = calendar.get_first_component(ICal.ComponentKind.VEVENT_COMPONENT)
            while component is not None:
                start = component.get_dtstart()
                rule = component.get_first_property(ICal.PropertyKind.RRULE_PROPERTY)
                yearly = rule is None or "FREQ=YEARLY" in (rule.get_value_as_string() or "")
                if (component.get_uid() and yearly and start is not None
                        and start.is_valid_time() and start.is_date()):
                    month, day = start.get_month(), start.get_day()
                    entries.append({
                        "uid": component.get_uid(),
                        "summary": component.get_summary() or "Birthday",
                        "description": component.get_description() or "",
                        "month": month,
                        "day": day,
                        "single": None if rule else date(start.get_year(), month, day),
                    })
                component = calendar.get_next_component(ICal.ComponentKind.VEVENT_COMPONENT)
            return entries
        except (OSError, TypeError, ValueError, GLib.Error) as error:
            print(f"Ignoring unreadable birthdays file: {error}", file=sys.stderr)
            return []

    def birthday_events(self, begin: date, finish: date) -> tuple[list, bool]:
        entries = self.birthdays()
        events = []
        for entry in entries:
            if entry["single"] is not None:
                dates = [entry["single"]] if begin <= entry["single"] < finish else []
            else:
                dates = []
                for year in range(begin.year - 1, finish.year + 2):
                    try:
                        occurrence = date(year, entry["month"], entry["day"])
                    except ValueError:
                        continue  # February 29 has no occurrence in a common year
                    if begin <= occurrence < finish:
                        dates.append(occurrence)
            for occurrence in dates:
                events.append({
                    "uid": entry["uid"],
                    "calendarId": BIRTHDAYS_CALENDAR["id"],
                    "rid": occurrence.isoformat(),
                    "summary": entry["summary"],
                    "description": entry["description"],
                    "location": "",
                    "start": occurrence.isoformat(),
                    "end": (occurrence + timedelta(days=1)).isoformat(),
                    "allDay": True,
                    "recurring": entry["single"] is None,
                    "editable": False,
                })
        return events, bool(entries)

    def list_events(self, request: dict) -> dict:
        begin = parsed_date(request.get("start"), "Range start")
        finish = parsed_date(request.get("end"), "Range end")
        if not 0 < (finish - begin).days <= 370:
            raise ValueError("The calendar range must span 1 to 370 days")
        self.connect()
        begin_timestamp = int(datetime.combine(begin, time(), self.zone).timestamp())
        finish_timestamp = int(datetime.combine(finish, time(), self.zone).timestamp())
        events = []
        calendars = []
        for source in self.visible_sources():
            main = source.get_uid() == self.source_id
            try:
                client = self.open_client(source)
                self.collect_events(client, source.get_uid(), not client.is_readonly(),
                                    begin, finish, begin_timestamp, finish_timestamp, events)
            except (GLib.Error, RuntimeError) as error:
                if main:
                    raise
                # One unreachable extra calendar must not hide the others.
                print(f"Skipping calendar {source.get_display_name()}: {error}", file=sys.stderr)
                continue
            calendars.append(self.calendar_model(source))
        birthday_events, has_birthdays = self.birthday_events(begin, finish)
        events.extend(birthday_events)
        if has_birthdays:
            calendars.append(BIRTHDAYS_CALENDAR)
        events.sort(key=lambda event: (event["start"], event["end"], event["summary"].casefold()))
        return {"events": events, "calendars": calendars, "timezone": self.timezone_name}

    def collect_events(self, client, calendar_id, writable, begin, finish, begin_timestamp, finish_timestamp, events):
        components = self.components(client)
        recurring_uids = {component.get_uid() for component in components if has_recurrence(component)}
        errors = []

        def collect(component, instance_start, instance_end, *_):
            try:
                model = self.event_model(component, instance_start, instance_end,
                                         recurring=component.get_uid() in recurring_uids,
                                         calendar_id=calendar_id, client=client, writable=writable)
                if model["allDay"]:
                    overlaps = model["start"] < finish.isoformat() and model["end"] > begin.isoformat()
                else:
                    start_timestamp = datetime.fromisoformat(model["start"]).timestamp()
                    end_timestamp = datetime.fromisoformat(model["end"]).timestamp()
                    overlaps = start_timestamp < finish_timestamp and (
                        end_timestamp > begin_timestamp or start_timestamp >= begin_timestamp)
                if overlaps:
                    events.append(model)
                if len(events) > 10000:
                    errors.append(ValueError("Too many events in the selected range"))
                    return False
                return True
            except Exception as error:
                errors.append(error)
                return False

        client.generate_instances_sync(begin_timestamp, finish_timestamp, None, collect, None)
        if errors:
            raise errors[0]

    def save(self, request: dict) -> dict:
        event = request.get("event")
        if not isinstance(event, dict):
            raise ValueError("Event must be an object")
        if event.get("rid"):
            raise ValueError("Recurring events are read-only in this version")
        summary = clean_text(event.get("summary"), "Title", maximum=512, required=True)
        description = clean_text(event.get("description", ""), "Notes", maximum=65536)
        location = clean_text(event.get("location", ""), "Location", maximum=2048)
        all_day = event.get("allDay", False)
        if type(all_day) is not bool:
            raise ValueError("All-day must be true or false")
        if all_day:
            start = parsed_date(event.get("start"), "Start")
            end = parsed_date(event.get("end"), "End")
            positive_duration = end > start
        else:
            start = self.parsed_datetime(event.get("start"), "Start")
            end = self.parsed_datetime(event.get("end"), "End")
            positive_duration = end.astimezone(UTC) > start.astimezone(UTC)
        if not positive_duration:
            raise ValueError("The event must end after it starts")
        self.connect()
        uid = event.get("uid")
        calendar_id, client = self.writable_client(event.get("calendarId"))
        component = self.original(uid, client=client) if uid else ICal.Component.new_vevent()
        if not uid:
            component.set_uid(uuid.uuid4().hex + "@ember-calendar.local")
            if self.settings["reminderMinutes"] >= 0:
                component.add_component(self.reminder(summary, self.settings["reminderMinutes"]))
        for kind in (ICal.PropertyKind.SUMMARY_PROPERTY, ICal.PropertyKind.DESCRIPTION_PROPERTY,
                     ICal.PropertyKind.LOCATION_PROPERTY, ICal.PropertyKind.DTSTART_PROPERTY,
                     ICal.PropertyKind.DTEND_PROPERTY, ICal.PropertyKind.DURATION_PROPERTY):
            remove_properties(component, kind)
        component.set_summary(summary)
        if description:
            component.set_description(description)
        if location:
            component.set_location(location)
        component.set_dtstart(self.time_for(start))
        component.set_dtend(self.time_for(end))
        now = self.time_for(datetime.now(UTC))
        component.set_dtstamp(now)
        remove_properties(component, ICal.PropertyKind.LASTMODIFIED_PROPERTY)
        component.add_property(ICal.Property.new_lastmodified(now))
        if not uid:
            component.add_property(ICal.Property.new_created(now))
        else:
            component.set_sequence(component.get_sequence() + 1)
        self.snapshot("edit" if uid else "create", calendar_id, client)
        if uid:
            if not client.modify_object_sync(component, ECal.ObjModType.ALL, ECal.OperationFlags.NONE, None):
                raise RuntimeError("Could not save the event")
        else:
            success, uid = client.create_object_sync(component, ECal.OperationFlags.NONE, None)
            if not success:
                raise RuntimeError("Could not create the event")
        success, stored = client.get_object_sync(uid, None, None)
        if not success:
            raise RuntimeError("The event was saved but could not be read back")
        return {"uid": uid, "event": self.event_model(stored, calendar_id=calendar_id, client=client)}

    @staticmethod
    def reminder(summary: str, minutes: int):
        # A display alarm: Google turns it into a phone notification, and
        # evolution-alarm-notify shows it on the desktop.
        alarm = ICal.Component.new_valarm()
        alarm.add_property(ICal.Property.new_action(ICal.PropertyAction.DISPLAY))
        alarm.add_property(ICal.Property.new_description(summary))
        alarm.add_property(ICal.Property.new_trigger(ICal.Trigger.new_from_seconds(-60 * minutes)))
        return alarm

    def delete(self, request: dict) -> dict:
        calendar_id, client = self.writable_client(request.get("calendarId"))
        component = self.original(request.get("uid"), request.get("rid"), client)
        self.snapshot("delete", calendar_id, client)
        if not client.remove_object_sync(component.get_uid(), None, ECal.ObjModType.ALL,
                                             ECal.OperationFlags.NONE, None):
            raise RuntimeError("Could not delete the event")
        return {"deleted": True}

    def dispatch(self, request: dict) -> dict:
        if not isinstance(request, dict):
            raise ValueError("Request must be an object")
        operation = request.get("op")
        if operation == "init":
            return {"calendar": self.calendar(), "timezone": self.timezone_name, "settings": self.settings}
        if operation == "list":
            return self.list_events(request)
        if operation == "save":
            return self.save(request)
        if operation == "delete":
            return self.delete(request)
        if operation == "settings":
            if "settings" in request:
                result = validated_settings(request["settings"], self.settings)
                write_atomic(self.settings_path, json.dumps(result, ensure_ascii=False, indent=2) + "\n")
                self.settings = result
            return {"settings": self.settings}
        raise ValueError(f"Unknown calendar operation: {operation}")


def serve() -> None:
    backend = CalendarBackend()
    for line in sys.stdin:
        request = None
        identifier = None
        try:
            request = json.loads(line)
            if isinstance(request, dict):
                identifier = request.get("id")
            response = {"id": identifier, "ok": True, "data": backend.dispatch(request)}
        except Exception as error:
            if not isinstance(error, (ValueError, GLib.Error, json.JSONDecodeError)):
                traceback.print_exc(file=sys.stderr)
            response = {"id": identifier, "ok": False, "error": str(error)}
        print(json.dumps(response, ensure_ascii=False, separators=(",", ":")), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serve", action="store_true", help="Serve newline-delimited JSON on stdin/stdout")
    arguments = parser.parse_args()
    if not arguments.serve:
        parser.error("Pass --serve to start the local calendar bridge")
    serve()
