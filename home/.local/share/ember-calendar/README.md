# Ember Calendar

A native calendar for this desktop: a week grid, a resizable agenda, and local event editing. Calendar data lives on this computer. The app does not configure an online account.

Open **Ember Calendar** from the application launcher, or run `desktop-calendar`.
Use `desktop-calendar --date YYYY-MM-DD` to open a particular day.

## Everyday use

- Click and drag the title or empty header space to move the window.
- Click the calendar button beside the clock in the right bottom bar for a mini month view and today's agenda. Select another date to see its events; **Open calendar** opens that day in this app.
- Click **New event**, press **N**, or click a time slot to add an event.
- Click an event in the grid or agenda to edit its title, dates, location, and notes.
- Use the all-day option for date-only events. Choose the **Last day** you want the event to cover.
- Delete asks for confirmation. A successful save is confirmed by the calendar backend before the editor closes.
- **Today** returns to the current week. The arrows move between weeks.
- Contact dates (birthdays, stored name days, important dates, wedding anniversaries, kids' birthdays) appear as a violet, read-only **Birthdays** layer ("People dates" in the contacts app). They follow the contacts app automatically; edit them there, not here.
- Drag the divider to resize the agenda. Settings control the accent, font, week start, hour height, and initial scroll hour.

The initial editor supports individual events. Recurring events can be displayed, but their series cannot be changed with this basic editor.

## Customize the app

All application source is here, in `~/.local/share/ember-calendar/`. QML and JavaScript define the layout and interactions; Python communicates with Evolution Data Server (EDS). Quickshell reloads changed QML files while the app is running.

- `shell.qml` is the application window and composition.
- The other QML files define calendar views, editing, settings, and controls.
- `Calendar.js` contains date and event-layout helpers.
- `CalendarStore.qml` communicates with the backend; `CalendarModel.qml` is a compatibility wrapper.
- `backend.py` stores events through the EDS calendar APIs.
- `calendar.svg` is the launcher icon.

The bottom bar integration lives in `~/.config/quickshell/DesktopCalendar.qml` and `CalendarAgendaContent.qml`. Its shared `CalendarAgendaModel.qml` reads this app's local calendar, refreshes while the popup is open, and follows the same appearance preferences.

Preferences are stored in `~/.config/ember-calendar/settings.json`. The EDS source used by this app is `ember-calendar-local`, named **Personal**. Other EDS sources and accounts are not modified.

The **Birthdays** layer is read from `~/.local/share/goose-contacts/birthdays.ics`, which GoOSe Contacts regenerates on every contact save. The app watches that file and merges its yearly all-day events into the display as a separate read-only calendar; they are never written into the EDS calendar and cannot be edited or deleted here.

The 30 most recent snapshots from before event changes are stored under `~/.local/state/ember-calendar/backups/`. They are standard iCalendar files and include any required timezone definitions. Calendar storage is managed by EDS; edit it through the app rather than changing its internal files while the service is running.

## Diagnostics and verification

`desktop-calendar --check` checks that Quickshell and the EDS Python bindings are available. `desktop-calendar --foreground` keeps application logs in the terminal.

The tests use a separate D-Bus session and temporary XDG directories. Their events never enter the personal calendar.

Run from this source directory:

```sh
python tests/integration.py
node tests/calendar_geometry.js
python tests/ui.py
python tests/ui.py --app
python tests/lifecycle.py
node tests/bar-calendar/dates.js
python tests/bar-calendar/run.py
```

Dependencies on this Arch installation are `quickshell`, `python-gobject`, and `evolution-data-server`.
