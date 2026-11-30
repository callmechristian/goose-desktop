# goose-notify

The desktop's notifications and quick reply, in one resident Quickshell instance of their own
(phase 6; the spec is `~/Projects/gaggle/docs/phase6-contract.md`). It owns
`org.freedesktop.Notifications`, draws every app's notifications as cards in the kit's look, keeps
the session's history (in memory, 100 rows at most) that the dock's notification center shows,
applies the modes (game, Do not disturb, presentation) and the "Show banners while gaming" setting, hosts the Super+. quick reply overlay for
Messenger, and lets any app that offers `inline-reply` (Mail first) be answered from its card in the same look.
mako is retired.

It is its own process, apart from the dock shell, so a shell restart never drops the bus name, and a
card's Reply opens quick reply in the same process.

Notification text never goes to disk: no log line, no file and no D-Bus signal of ours carries a
summary, a body, a hint, a message line, a draft or Messenger's token.

## Files

| File | What it is |
|---|---|
| `notify.qml` | The entry (`ShellRoot`): the pid writer, the takeover helper, the one `NotificationServer`, the history, the modes, the game-banners setting and its file, the `changed` file, IPC target `notify`, and the quick reply `Loader`. |
| `History.js` | Pure rules: a row from a notification, timeouts, what the modes and the setting hide, the layer the cards draw on, the settings file, the snapshot row, a card's data, lead images. |
| `Focus.js` | Pure rules for "a click brings the app forward": the id compare, which window is the notification's app, restore versus focus, the Lua and dispatch strings. |
| `NotificationCards.qml` | The stack: a `PanelWindow` (namespace `goose-notifications`, layer Top, or Overlay while `goose-game` is on, no keyboard, mask on the cards only) on the focused screen, three cards at a time, the "N more in the center" line. |
| `NotificationCard.qml` | One card (design A). |
| `AppIcon.qml` | A copy of the shell's app glyph lookup (the shell's lives in `~/.config/quickshell`, not the kit). |
| `QuickReply.qml` | Quick reply (design C, Focus): a `Scope` with its own shortcuts, overlay window (namespace `goose-quick-reply`) and sent toast (`goose-quick-reply-sent`). |
| `QuickReplyCard.qml`, `QuickReplySmall.qml`, `QuickReplyAvatar.qml` | The focused card, the small cards, the avatar with its network badge. The card is shared with `NotificationReply.qml`, which sets its `whereText` and `placeholderText` (empty for Messenger: the network and "Reply to <first name>"). |
| `QuickReplyThread.qml`, `QuickReplyLine.qml`, `QuickReplyGlyph.qml` | The card's thread (design A Ticks + D Window): a `ListView` laid out `BottomToTop` over a `ListModel` that is diffed by line key, one bubble with its meta row (time and status) and day pill per line, and the app's own check, double check, clock, alert and retry drawings. See "Quick reply thread". |
| `NotificationReply.qml` | The Reply overlay for an app's own notification (`inline-reply`): a `Scope` in the quick reply look (same card, dim, keys, window namespace `goose-quick-reply`), one notification, no Messenger. See "Reply to an app's notification". |
| `GaggleClient.js` | Messenger's local API as quick reply needs it: `GET /v1/quick`, `GET /v1/quick/lines`, `POST /v1/send`, photo URLs, and the pure rules of the thread (statuses, days, runs, keys, merging). |
| `style` | A symlink to `~/.local/lib/goose-style` (the kit). |

One `NotificationServer` per process, declared in `notify.qml` only: Quickshell holds the name in a
process-wide singleton, and every server object gets every notification.

## Runtime files

All under `$XDG_RUNTIME_DIR/goose-notify/` (folder 0700, files 0600, written atomically).

- `notify.pid`: line 1 the pid, line 2 `notifications`, plus ` quick-reply` when `QuickReply.qml` loaded.
  Written before the server exists, so a `NameOwnerChanged` always finds a pid file that names the new
  instance. Callers check that `/proc/PID/cmdline` holds `~/.local/lib/goose-notify/notify.qml`.
- `changed`: `{"seq":N,"pid":P,"modes":[...],"unseen":K,"owner":true,"gameBanners":false}`, rewritten on
  every history, mode or setting change (a change of the setting bumps `seq`). No text. The dock's
  `NotificationModel.qml` watches it (`FileView` `watchChanges`): the modes, the `gameBanners` setting, the
  bell dot (`unseen > 0`) and the instance pid come straight from it.
- `modes.json`: the active mode names, restored before the server is created, so a restart (every
  deploy) keeps game mode on while the user plays.
- `quick-reply.request`: epoch ms, written by the Super+. bind when no instance serves quick reply. A
  request younger than 5 s at start is removed, a "Quick reply is starting" card shows, and quick reply
  opens once ready.

Settings live apart, because a reboot clears the runtime folder and a setting must outlive it:

- `$XDG_STATE_HOME/goose-notify/settings.json` (`XDG_STATE_HOME` defaults to `~/.local/state`; folder 0700,
  file 0600, written atomically): `{"gameBanners": true|false}`. Only goose-notify writes it. The folder is
  made by the start-up command before anything is saved (nothing watches the file). A missing, unreadable or
  garbage file, or a value that is not `true`, means the defaults (`gameBanners` off). Tests point
  `XDG_STATE_HOME` at their scratch home; they never touch the real one.

## IPC

`quickshell ipc --pid <pid from notify.pid> call notify <function>`. Never `--path` (Quickshell's
by-path index can file one config's instances under another's path). The bridge
`~/.local/bin/desktop-notifications` is the caller everything else uses.

| Function | Answer |
|---|---|
| `snapshot()` | JSON rows, newest first: `{id, active, app, summary, body, icon, critical, time, actions:[{id,label}]}` plus optional `image`, `conversation`, `count`, `suppressed`, and `inlineReply: true` while the app takes a reply typed here. `actions` never holds `inline-reply`. |
| `modes()` | JSON list of the active modes. |
| `mode(name, on)` | `ok` or `invalid`; name is `goose-game`, `goose-dnd` or `xhr1s-presentation`. |
| `gameBanners()` | `true` or `false`: the "Show banners while gaming" setting. |
| `setGameBanners(on)` | `ok`; saves the setting, rewrites `changed`. Turning it off while `goose-game` is on takes the routine cards off the screen (they stay in the history), as a mode turning on does; turning it on never brings a hidden one back. |
| `dismiss(id)`, `dismissAll()` | `ok`. The app hears "dismissed"; the rows stay in the history. |
| `invoke(id, action)` | `ok`, or `expired` when the notification is gone or never offered that action. |
| `restore()` | `ok` or `none`: the last dismissed or expired comes back as a card that cannot act. |
| `seen()` | `ok`; resets `unseen` (the dock calls it when the center opens). |
| `quickReply(key)` | `ok`, or `unavailable` when quick reply did not load. `key` is `''` (the newest), `person:12` or `chat:5`; a leading `gaggle:` is stripped. |
| `reply(id)` | Opens the Reply overlay on an app's own notification: `ok`, `expired` (gone, or it takes no reply) or `unavailable` (the overlay did not load). |
| `status()` | Counts and ids only, never text; includes `gameBanners`, `layer` (`top` or `overlay`: the layer the card stack is on), `reply` (the Reply overlay loaded) and `replyOpen` (the notification id it is open on, 0 when closed). |

With `GOOSE_UISHOT=1` only (checks): `hold(on)` holds the card timers, `card(id, event)` sends a card's
own signal (`activate`, `middle`, `dismiss`, `expire`, `action:<id>`, `reply:<key>`, with `n:<id>` for an app's own card), `capture(path)`
draws the cards to a PNG. Without it they answer `refused`. Also with it: `windows(json)` hands the shell a
stand-in list of windows (`{"list": [{address, appId, class, initialClass, workspace, activated, focusHistoryID,
mapped, hidden}]}`; `null` puts Hyprland's own back) and installs a hook that records what would be focused or
restored (`focusLog()`, `[{address, kind: "focus" | "restore"}]`); `realFocus(true)` removes the hook so the real
path calls the stand-in's `activate()`. `refreshes()` counts how often a click asked for the window details again (goose-notify does not hear Hyprland's events, so a click calls `Hyprland.refreshToplevels()`, tries the app id at once and, without a window, checks again 100 ms later and then every 250 ms). `status()` carries `focusPending` (a click is waiting for its window).

Bridge CLI: `desktop-notifications snapshot | modes | toggle | mode add|remove NAME | game-banners [on|off|toggle] |
dismiss ID | dismiss --all | invoke ID ACTION | restore | seen | arrived`. `game-banners` alone prints `on` or `off`. Exit 0 ok, 2 "can no longer act" (invoke),
1 goose-notify unreachable; a 3 s timeout. `arrived` is a no-op kept for compatibility.

## Owning the name

Quickshell registers `org.freedesktop.Notifications` itself. When another process holds it at start,
Quickshell warns twice ("Could not register notification server …" and "Registration will be attempted
again …") and takes the name as soon as the owner leaves. So the only takeover step is a small helper
at start: it asks the bus who owns the name, and sends SIGTERM only to a process whose exe is exactly
`/usr/bin/mako` (and not us); a mako that was upgraded while it ran reads back `/usr/bin/mako (deleted)`
and is still stopped. Two seconds later it checks again and publishes `owner` in `changed`; while someone
else holds the name it looks again every 10 s.

`quickshell --no-duplicate` is not atomic: two starts within about 100 ms (login, where `hyprland.start`
and an early notifier's D-Bus activation meet) both come up. The helper also notices when the owner is
another goose-notify (its command line names `notify.qml`); seen twice in a row, 2 s apart, this instance
points `notify.pid` at the owner if it wrote last, and quits. The owner writes `notify.pid` and `changed`
once more at its second check, so both name it whichever started last.

D-Bus activation goes to goose-notify, not mako: `~/.local/share/dbus-1/services/fr.emersion.mako.service`
(`Name=org.freedesktop.Notifications`, `Exec=/bin/false`, `SystemdService=goose-notify.service`) overrides
the system file, and `~/.config/systemd/user/goose-notify.service` (Type=dbus, `ExecCondition` on
`WAYLAND_DISPLAY`, `PartOf=graphical-session.target`, `Restart=no`, no `[Install]`) runs the same command
Hyprland runs at login:

    uwsm app -- /usr/bin/quickshell --no-duplicate --path /home/xhr1s/.local/lib/goose-notify/notify.qml

## Modes

mako's semantics, kept:
- **goose-game** and **goose-dnd**: cards are hidden, the history keeps everything, critical ones still show.
- **Show banners while gaming** (the `gameBanners` setting, off by default; the center's second switch, under
  Do not disturb): with it on, `goose-game` hides nothing, so routine banners show during a fullscreen game.
  It changes `goose-game` only. Do not disturb still wins (game + Do not disturb + the setting: non-critical
  hidden), presentation is untouched, and critical ones show either way. `goose-game` itself keeps meaning "a
  fullscreen game is running": the dock sends it exactly as before, and goose-agent (quiet modes) and Messenger
  (voice-note transcription stays off the GPU) read it, so the setting is a separate bit, not a new mode name.
  Turning it off while gaming takes the routine cards on screen away (they stay in the history); turning it on
  never brings hidden ones back.
- **xhr1s-presentation**: everything is hidden, critical included, except Presenting's own notices (app
  name `Presenting` **and** hint `category` `goose.presenting`), which get a 6 s timeout.
- A hidden notification stays tracked with no card and no timer: it is in the history, the center's
  actions work, a replace updates the same row. It never pops up when the mode ends. `unseen` counts them
  until the center is next opened (the bell's dot).

The dock makes `$XDG_RUNTIME_DIR/goose-notify` (mode 700) itself before it watches `changed`: a watched
file in a folder that did not exist yet is never seen (Quickshell 0.3.2), and the dock may start before
goose-notify. The dock re-sends `goose-game` whenever the instance pid in `changed` changes, and desktop-presentation
re-applies its mode on `NameOwnerChanged`.

## The layer over a fullscreen game

Hyprland draws the layer-shell Top layer under a fullscreen window, so the cards that `goose-game` lets
through (critical ones always, routine ones with "Show banners while gaming") would land behind the game on
its monitor. While `goose-game` is on, `NotificationCards.qml` is therefore on `WlrLayer.Overlay`
(`cards.overlay`, bound to the modes in `notify.qml`); otherwise on `WlrLayer.Top`, below the presenter's drawing
overlay. Keyboard focus stays None and the input mask covers only the stack, so a card never takes the focus
from the game. `status().layer` says which.

The layer is a plain binding on the live window: Quickshell 0.3.2 sends a change of `WlrLayershell.layer` to the
compositor as `zwlr_layer_surface_v1.set_layer` (layer-shell version 2 and up; Hyprland speaks 4 and above), so
a card on screen moves layers without the window being recreated. `LayerShellTest` shows it: the real
`NotificationCards.qml` runs against `tests/fake_layer_shell.py`, a stand-in compositor that logs the layer
requests (`get_layer_surface ... layer=top`, then `set_layer overlay` when `goose-game` turns on, `set_layer top`
when it ends).

## Cards and timeouts

Design A (see DESIGN.md, "Notification cards"): top right of the screen that has focus when the first card
shows, 12 from the top and 18 from the right, 380 wide, three at a time. The app's `expire_timeout`
counts: -1 is the default (6 s, 4 s low urgency, never critical), 0 is never, a positive value is the
app's own. Hovering the stack holds every timer. Left click runs `default` (a card without one dismisses),
middle click runs `default`, right click dismisses. A replace (`replaces_id`) updates the card in place and
restarts its timer: Quickshell sends no new notification for it, only the changed properties' signals.

## Click brings the app forward

Running `default` (a left click on a card's body, a middle click, or `invoke(id, "default")` from the bridge
and the dock's center) also moves the focus to the app's window. The click happens on this shell's layer
surface, so the app has no xdg-activation token: Messenger's own `set_focus` (after the core's `ui.open`) is
ignored by Hyprland (`misc:focus_on_activate` stays off: the user games on another screen and no app may take
the focus). The shell does what the dock does (`shell.qml` `focusWindow`):

- **Match** (`Focus.js`): the notification's `desktop-entry` hint against each window's app id, class or initial
  class, case-insensitive, a `.desktop` suffix dropped; only when no window has the entry, the app name on an
  exact case-insensitive match (never a prefix or substring). Of several, the first listed (Quickshell lists
  windows in creation order, so the app's main window comes before a pop-out such as Messenger's player, which has the
  same app id; focus recency would pick the player). Unmapped or hidden windows do not count. A notification that
  names no app finds nothing.
- **Focus**: `wayland.activate()` (foreign-toplevel, the compositor's own call), else `Hyprland.dispatch` with
  `hl.dsp.focus({window="address:0x..."})` (`focuswindow` outside Lua).
- **Minimized** (`special:goose-minimized`, window-minimize.lua): restored with the same Lua call the dock sends
  (`desktop_minimize.dsp("restore", address)`; `Focus.restoreCall` is held to `Minimized.luaCall` by
  `tst_notify_focus.qml`), never focused: focusing would show the hidden special workspace.
- **No window yet** (Messenger hidden in the tray, or starting after the core launched it): the click keeps
  looking every 250 ms for 5 s and focuses the window when it appears. A newer click replaces the wait; it
  ends on its own.
- **Buttons never move focus**: Mark read, Reply (opens quick reply) and every other action, the X, the
  countdown, a dismiss, and a click on a card with no `default` (it only dismisses).

The desktop entry and app name are read before the action is invoked (the server may close the notification and
drop its fields). Nothing about the window (title, class) is logged.

## Hints

Any app may send these (contract §5); Messenger sends all of them.

| Hint | Type | Meaning |
|---|---|---|
| `image-path` | s | The lead image, a file path or `file://` URL (Messenger: the person's avatar with its network badge). `image-data` works too. A bare path reaches the shell as `image://icon//path` and is read back as the file. |
| `category` | s | `im.*` makes the lead a circle (Messenger: `im.received`, `im.error`). |
| `desktop-entry` | s | The app glyph and name. |
| `urgency` | y | 0 low, 1 normal, 2 critical. |
| `x-goose-conversation` | s | An opaque key, which also makes the lead a circle. `gaggle:person:<id>` or `gaggle:chat:<id>` turn on Reply. |
| `x-goose-label` | s | A short label after the app name ("WhatsApp"). |
| `x-goose-lines` | as | Up to 3 message lines, oldest first, plain text; shown instead of the body. |
| `x-goose-line-marks` | as | Parallel to `x-goose-lines`: each `""`, `"deleted"` or `"edited"`; ignored unless the same length and only those values. A deleted line is struck through with a "Deleted" pill, an edited one ends with an "edited" tag. |
| `x-goose-count` | i | The unread count, "3 new" when above 1. |
| `x-goose-thumbs` | as | Up to 3 image paths, 56 px thumbnails. |
| `x-goose-more` | i | How many images beyond the thumbs ("+N"). |
| `x-kde-reply-placeholder-text` | s | With the `inline-reply` action: what the Reply field says ("Reply to Dariana K."). Else the action's label. |

Images are never fetched: only `file://`, absolute paths and `image://qsimage/` load. The body is
sanitised (b, i, u and line breaks kept, a link shown as its text); the summary and the lines are plain
text. Capabilities: `persistence`, `body`, `body-markup`, `body-hyperlinks`, `actions`, `icon-static`, `inline-reply`.

## Quick reply

Opened by the `goose-notify:quick-reply` global shortcut (Hyprland's `SUPER + period`, gated on
`notify.pid` listing `quick-reply`; otherwise the bind writes `quick-reply.request` and starts goose-notify
when none runs), by `quickReply(key)` over IPC, and by a card's Reply (in-process, no action sent to
Messenger). `notify.qml` binds its `modes` and calls `notificationArrived(conversation)` for each new or
replaced Messenger notification, which refetches the open list.

It is a toggleable chat overlay, not a one-shot: it stays up until it is closed. Super+. closes it when it is
up (and not already closing) and opens it otherwise; a card's Reply and `quickReply(key)` only open, moving to
that conversation when it is already up. Esc closes it with one tap from anywhere in the overlay, a send in
flight and a draft of several lines included (the draft stays in memory); a click outside the cards, or on
another monitor (popup-dismiss.lua), closes it too. A successful send does not close it: the field empties, the
words show at once as the last bubble of that conversation (sending also brings the thread back to its newest
line), the conversation stays focused (the core moves it to the top of its list, so the focus follows its key, not its
position), and the list is read again at once and about 1.5 s later; the core's stored line replaces the one
shown (matched by its words, blanks and line breaks collapsed as the core keeps them, and by the time the core's
answer gave for the message, so the bubble is never doubled, not for a draft with line breaks and not for a retry
the core answers with the message it had already stored; a line the core never returns is given up after 30 s). The bubble is the confirmation, so there is no "Sent to" toast while it is open: a send that ends
after the overlay was closed (Esc during the request) still shows it, and a failure shows its own toast then.
While up it reads the list every 4 s; new lines of the focused conversation join it without moving the focus
or touching the field's text or cursor. A conversation that drops out of the core's list while it is focused (the
core keeps one only while it is recent) stays as it was until the person moves away; a background read never moves
the focus or swaps the field. The late answer of a send made before a close (and its retry after a 401) is not
this opening's: it only ends as a toast and leaves the clock of a send out now alone.

`QuickReply.qml` exposes `focusedConversation` (`person:12` or `chat:5`; `''` while closed, closing or
without a list). `notify.qml` gives a Messenger notification whose `x-goose-conversation` is that conversation no
card (it is in the history as usual and counts as seen, not as unseen, Do not disturb included), a replace of it
closes the card it had, and a card that waited in the queue for a free slot is dropped when its conversation
became the focused one; every other conversation pops as before.

Data comes from Messenger's local API: `api.json` (`{addr, token}`, `GOOSE_GAGGLE_API_FILE` overrides
`~/.local/share/gaggle/api.json`) is watched, read again after a 401 and read again before quick reply
says "Messenger isn't running". Only a loopback address is accepted. `GET /v1/quick?hours=3&limit=8&lines=12` when it
opens, on a Messenger notification, after a send (now and 1.5 s later) and every 4 s while open. QML's XMLHttpRequest has no timeout, so
`QuickReply.qml` keeps one clock per request (`requestTimeout`, 5 s): a list that gets no answer falls to
"Messenger isn't running" (one slow poll of a list on screen leaves it alone), and a send that gets none says
"Couldn't send: Messenger didn't answer", keeps the words and can be retried with the same request id.
Photos are `avatar_thumb` links the core signs (`/v1/media/<id>/thumbnail?size=96&sig=<hex>`, an HMAC of
the media id under the token): Qt logs the whole URL of an `Image` that fails to load (a 404 for a photo
that is not downloaded yet), so the token itself is never in a URL. A link without a signature is no photo.
`/v1/events` is never opened (an event-stream
client counts as the app being in use). `POST /v1/send {request_id, person_id|chat_id, network, text,
mark_read: true}`: a send marks the chat read and Messenger closes the conversation's notification. A send
only queues; a later network failure comes as Messenger's own "Couldn't send to <name>" notification.

### Quick reply thread (phase 22: A Ticks + D Window)

What the card shows: the conversation as bubbles in a window of its own (`QuickReplyThread.qml`), opened on its
newest line. Mine sit right in `controlPressed`, theirs left in `raised`; consecutive lines of one side within five
minutes on one day are a run (2 px apart, 8 px between runs, the last bubble of a run has the 4 px tail corner on its
sender's side; in a group the sender's name stands only on the first line of someone else's run). A day pill (the
Messenger app's `.g-day`: `Today`, `Yesterday`, `Sat, 17 Oct`, `1 Sep`, `31 Dec 2025`) opens every day, the first line
loaded included, so the opening card says "Today"; labels flip at midnight. Inside every bubble, at the bottom, is the
meta row, right-aligned in mine: the 24 h time (local, 11 px, `textSubtle`) and, for my lines only, the status as the
app draws it (`GaggleClient.statusView`): a clock while sending, one check once sent, two once delivered (both grey),
two in the accent once read, `· Played 09:41` in the accent with no ticks once played (the app's `absoluteLabel`: the
clock on the day it was sent, `Tue 09:41` within a week, `12 Oct 09:41` after), and the alert, `Failed` in the danger
colour and a bordered `Retry` pill for words. A line with no status (an old core, or anyone else's) shows its time
alone, never the clock; a line with no time (an app's notification) has no meta row. The core's error text is only
in the bubble's accessible name. A voice note of theirs that is not played yet has the app's 8 px accent dot before
its words; nothing plays here. A long message shows whole up to twelve lines. Lines are set at the app's 1.45 line
height (fixed, so a line with an emoji is as high as a plain one and runs are evenly spaced). In the small cards above
and below, a conversation whose newest line of mine failed has the alert before its preview (`Failed` to a screen
reader).

The window is as high as the screen allows, not as high as the lines: `windowHeight` in `QuickReply.qml` is
`clamp(floor(0.72 * screen) - 2 * keep * 60 - legend 40 - the card's other parts (card.chromeHeight, summed from the
header, field, notice and paddings, never the card's own height), ~3 lines (110 px), 300 px)`, and the thread is as high
as its lines up to that. `keep` is the number of neighbours kept on each side of the card: two, or one on a screen so low
(about 640 px) that two would leave the window under about four lines (160 px; decided from the card with a one-line
field, so a longer draft never takes the neighbours away); the window is worked out for `keep` on both sides whoever is
focused, so Up and Down never change the card's height, and with one neighbour each way the window gets the room of
the two that went (about 230 px at 640). The card never grows while you scroll or while older lines load, and `cardY`
still puts it near the top third. Short threads sit against the field.

How it goes back: the wheel scrolls natively; the keys go through the reply field, which keeps the keyboard (the list
takes no focus): `PgUp`/`PgDn` scroll a window less a line (only while the thread is longer than its window; the
legend shows `PgUp PgDn Scroll` then; also over a draft of several lines, Shift+PageUp/PageDown stay the text's own),
`Ctrl+End` goes to the newest line while the view is away from it (otherwise it is the text's own end-of-draft),
`Ctrl+R` sends the newest failed line of words again (the legend shows `Ctrl+R Retry` then; the Retry pill does the same
for its own line). The thread's keys match their modifiers exactly (the keypad's own flag aside): Ctrl+Shift+End still
selects to the end of a draft and Ctrl+Shift+R does nothing. A retry is a new `POST /v1/send` with the
same words, target and the failed line's network, `mark_read: true`; the failed line stays failed and the new one
appears as a new pending line. Its request id is new for each deliberate Ctrl+R, but a retry that went unanswered (timed
out: the core may have taken it) is asked again under its own id, as a send from the field is, so the words are never
delivered twice; the id is dropped once the core answers (2xx or 4xx). The failed line keeps its Retry after a retry was
accepted (it stays failed, as the core has it), so a second press sends the words again, deliberately. Up/Down, Tab, Enter, Shift+Enter and Esc mean what they did; the legend stays one
line at 600 px. Moving to another conversation opens it at its newest line. When the view is more than about 80 px
from the newest end a centred `Newest` pill (the app's arrow-down, `N new` when lines arrived meanwhile) is centred on
the window's bottom edge, half over its faded last 14 px and half in the gap above the field, so it never lands on a
line's words or a day pill. A sticky day pill at the top names the day of the line at the top edge, at the newest end
too (so the opening card says "Today" once today's own pill has scrolled off); not while the footer or that line's own
pill (at least half of it) is there, and the next day's pill pushes it up as it arrives, so the two never sit on each
other. Under the sticky pill the top edge is solid down to just below it and fades over 12 px; without it, a 16 px fade
shows at the top only while lines are clipped there. Scrolling never marks anything read: only a send does.

Paging: when the oldest loaded line comes within about a window of the top edge and older lines may exist
(`recent_more` of the list for the first page, then the page's `has_more`), the card asks
`GET /v1/quick/lines?key=<key>&before=<oldest id>&limit=30` and merges the page by id (`mergeThread`), appending it
at the end of the model so what is on the screen does not move. The footer (the list's end, at the visual top)
says `Loading earlier messages…`, `Couldn't load earlier messages · Try again` (a failed or unanswered page; Try again
is a click, and gives the keyboard back to the field; nothing retries by itself) or `Start of conversation` (only for a
thread longer than its window: a short conversation has no footer, so a short card does not grow 28 px for it). One page
at a time, with the same 5 s clock as the list, the 401 path of the list, and a guard on the opening and the
conversation: a page of another opening is dropped, moving away cancels the one in flight. A JSON 404 `not_found` for
`before` (a message the core merged away or deleted) is no failure: the loaded lines go back to what the list gives and
the next page is asked before the oldest of those (a second such answer in a row is a failure, with Try again). An old core (a plain 404,
`unsupported`) or lines without ids ask nothing and show no footer. What is loaded lives in `QuickReply.qml` by
conversation key, not on the items (which are replaced at every look), keeps at most 300 lines for 5 conversations and
is dropped with the overlay (`begin()` and `finish()`); the list's own window (12 lines) is merged into it at every look,
so lines slide into history unchanged, and a line the core no longer gives (a deleted message) goes. Known limit: the
status of a line older than the list's window is the one it had when it was read; a receipt that reaches it later shows
when the overlay is opened again.

How it stays still: the model is never reassigned. Every look is a diff by line key (`id:<id>`, else time, side and
words with a count): set what changed, insert, remove, move. An optimistic line of mine carries the send's id, so the
core's copy takes its place in the same row; a status that moves on changes that row's tick and nothing else; a line
arriving while the view is back keeps the lines on the screen where they are (it counts on the pill); a pinned view
(the person has not scrolled away) follows the newest line. Rows are made at the width they keep, from font metrics
and with one meta height whatever the status: a BottomToTop `ListView` does not place a line again when it grows after
it was made.

Presenting: no message text, time, status or day is held or drawn (the lines handed to the thread are empty), no
page is asked for, and the notice stays. `NotificationReply.qml` shares the card unchanged: its lines have no id,
time or status, so no meta row, no day pill, no paging, and they keep their four-line cap.

Privacy: nothing in `QuickReply*.qml` or `GaggleClient.js` logs (a static test checks), no hex colour is written in a
`QuickReply*.qml` (tokens only), `/v1/events` and `/v1/presence` are never touched, and `status()` carries counts and
flags only (`rows, olderRows, hasMore, loadingOlder, olderFailed, olderFetches, atNewest, scrollY, viewport, content,
windowHeight, ticks {by status}, days, jump, retryable, unsupported`, plus `built`, `newCount`, `scrollable`,
`paging`): never a name, a line, a draft or the token. The card exposes `thread` for checks.

The wire (the Messenger core builds it in phase 22; the fake core in `tests/fixtures/fake_gaggle_api.py` speaks it):

- `GET /v1/quick?hours=3&limit=8&lines=12`: `LINES = 12` in `GaggleClient.js` is how many lines each item's `recent`
  holds (the core's default is 3, 1..30). The list poll stays one request. `normalizeItem` keeps `recent` (the last
  `MAX_LINES = 3`, which the small cards preview) and adds `lines` (all of them, oldest first) and `recentMore` (older
  live lines exist beyond them). `QuickLine` is `{id, from_me, sender?, text, at, kind, network, status?, error?,
  played_at?, edited?, unread?}`; `status` (`pending|sent|delivered|read|played|failed`) exists only on my own lines,
  `error` only with `failed` (never logged). A core without these fields reads as id 0, kind `text`, no status.
- `GET /v1/quick/lines?key=person:12|chat:5&before=<message id>&limit=N` (limit 20 by default, 1..50; no `before`
  is the newest page) answers `{key, lines (oldest first), has_more}`; 400 for a bad key, `before` or scope, 404
  for an unknown or hidden conversation or an unknown `before`. A plain-text 404 with no JSON error body is an old
  core: `fetchLines` marks it `unsupported` ("no history on this core").
- `POST /v1/send` answers the stored message with its `id` and `status: "pending"` (a repeated `request_id` gives
  the first message and the same id). `send()` hands the id on as `result.id`; `ownLine(text, now, sentAtMs, id)`
  carries it, and `storedLine` finds the core's copy by id first, then by words and time as before.
- Pure helpers (unit-tested in `tests/qml/tst_quick_reply_client.qml`): `normalizeStatus`, `statusWord`,
  `statusView`, `absoluteLabel`, `glyphSvg`, `lineKeys`, `threadRows`, `mergeThread(older, newer)`, `absorbLines`,
  `storedLines`, `newestFailed`, `clockTime`, `dayKey`, `dayLabel` (the Messenger app's `formatDay` rules), `sameRun`
  (the app's 5 minute run gap), `linesPath`, `readLines`.
- Fake core controls: `GET /__test/status?key=person:1&id=<id>&to=read` moves a line of mine on,
  `/__test/history?key=person:1&count=60` seeds or extends a history, `/__test/lines?mode=ok|error|hang|plain404`
  (and `&delay=<s>`) changes how the new route answers, `/__test/old?on=1` makes `/v1/quick` answer as a core from
  before the thread does (three lines, no id, status, kind or `recent_more`), `/__test/items?set=ben` puts Ben (60
  lines, mixed receipts and kinds) on top.

## Reply to an app's notification

`inlineReplySupported` is on, so the server lists the `inline-reply` capability and an app (Mail's B3, or any
other) may add the `inline-reply` action to a notification. Quickshell 0.3.2 reads it as `Notification.hasInlineReply`
and does **not** list it in `Notification.actions`; `History.actions` drops it anyway, so it is never a plain button
(on the card, in the snapshot, for `invoke`). A row carries `inlineReply` and `replyPlaceholder` (the
`x-kde-reply-placeholder-text` hint, else Quickshell's `inlineReplyPlaceholder`, the action's label).

- **Card.** Reply is first under the three-button limit, with no `Super+.` hint (that key is Messenger's and stays so). It
  sends `n:<id>` to the card's `replyRequested`; Messenger's keeps `person:12` / `chat:5`, and a Messenger conversation
  never gets the inline one.
- **Overlay.** `NotificationReply.qml`, a sibling of `QuickReply.qml` (Messenger's list, polling and sends stay in that
  file, untouched but for the `dismissShortcut` signal) that reuses `QuickReplyCard.qml`: the name (the summary), where
  it came from (the label or app) and when, the card's lines (`x-goose-lines`, else the body's first lines), the field.
  No network picker, position text or Messenger call. Enter hands the words to `notify.qml`, which calls
  `Notification.sendInlineReply(text)` once and closes the overlay. Quickshell sends `NotificationReplied(id, text)`
  and then **closes the notification** itself (`NotificationClosed`, reason 2), so the app's follow-up ("Sending to
  ...", Undo) is a new notification, not an in-place replace. Esc closes on its release; a click outside, or on another
  monitor (QuickReply's dismiss shortcut, forwarded), closes it; keyboard exclusive only while open; presenting hides
  the lines (the field still works).
- **The notification stays alive while the overlay is open on it.** A card's timeout or dismiss (and `dismissAll`)
  only takes the card off the screen; the end is applied when the overlay closes without a send. If the app withdraws
  it anyway (`CloseNotification`, an action that closes it, the 100-row history trimming it) the words stay in the
  field with "This notification is gone, so nothing can be sent. Your words are on the clipboard.", and Enter sends
  nothing. Mail never received the words, so no draft exists anywhere else: they go to the clipboard **at once**
  (and again, debounced 250 ms, for words typed afterwards, and once more as the overlay closes), with `wl-copy
  --type text/plain;charset=utf-8` through a `Process`, the text on its stdin (never argv, a log or a file), so the
  selection outlives this process and needs no keyboard focus (Hyprland offers wlr-data-control). If wl-copy cannot
  run or fails, Qt's clipboard (`Quickshell.clipboardText`) is the fallback; if neither holds them the line says "Copy
  your words before you close this." The overlay stays open until the owner closes it. The desktop's clipboard history
  (`xhr1s-desktop/clipboard.py`) may record them like any other copy. A replace of it updates the lines and leaves the field alone. (Quickshell 0.3.2 never clears `hasInlineReply` when a
  replace drops the action, and warns, without text, "sent an action set with duplicate inline-reply actions" when a
  replace lists it again.)
- **Words stay in memory.** Drafts are kept by notification id until sent; Esc keeps them, a gone notification drops
  its draft once the overlay is not on it (its words are on the clipboard by then). Nothing is logged or written.
- **Two overlays never hold the keyboard.** A Reply closes quick reply if it is up; Super+. (quick reply's open)
  closes the Reply, its words stay as a draft.
- **The dock's center** offers no Reply on any row (Messenger's included), so it offers none here; its buttons come from
  `actions`, which never holds `inline-reply`.

## Environment

| Variable | Use |
|---|---|
| `GOOSE_GAGGLE_API_FILE` | Quick reply's `api.json` (tests). |
| `GOOSE_UISHOT=1` | Turns on the check hooks above. |
| `GOOSE_NOTIFY_TAKEOVER_EXE` | The only exe the takeover stops (default `/usr/bin/mako`; tests). |
| `GOOSE_NOTIFY_RECHECK_MS` | How often a foreign owner is looked at again (default 10000). |
| `GOOSE_NOTIFY_FOCUS_WATCH_MS` | How long a click waits for its app's window (default 5000; tests). |
| `GOOSE_NOTIFICATIONS_BRIDGE` | The dock model's bridge path (tests). |
| `XDG_STATE_HOME` | Where `goose-notify/settings.json` lives (default `~/.local/state`); tests set it to a scratch folder. |

## Testing

Everything runs offscreen on a private bus; nothing touches the session bus, the live Hyprland, the live
shell or a real Messenger home. `tests/notify_support.py` builds the world: a dbus-daemon of its own with no
service folders, a short 0700 runtime folder under `/tmp`, a scratch HOME, a stripped environment
(`QT_QPA_PLATFORM=offscreen`, no `DISPLAY`, `WAYLAND_DISPLAY` or `HYPRLAND_INSTANCE_SIGNATURE`), and a
scratch copy of this folder with each `PanelWindow` swapped for a `FloatingWindow` (offscreen Quickshell
has no layer shell). Instances are driven with `quickshell ipc --pid <own pid>`.

    python3 -m unittest tests.test_notify -v            # server, modes, takeover, restart, bridge, dock, cards, activation
    python3 -m unittest tests.test_quick_reply_ui tests.test_quick_reply_history tests.test_quick_reply_static tests.test_notification_reply_static
    python3 -m unittest tests.test_fake_gaggle_api       # the fake core's own controls
    python3 -m unittest tests.test_notify.InlineReplyTest tests.test_notify.InlineReplyAndGaggleTest   # Reply on an app's notification
    python3 -m unittest tests.test_qml_checks           # includes tests/qml/tst_notify_history.qml, tst_quick_reply_client.qml
    python3 tests/notify_shots.py [OUTDIR]             # card screenshots
    python3 tests/notify_center_shots.py [OUTDIR]      # the notification center with its two switches
    python3 tests/notify_gaggle_smoke.py GAGGLED [OUTDIR]  # cross-repo smoke against a fake gaggled
    python3 -m unittest tests.test_notify_chain -v      # card click -> ActionInvoked default -> ui.open, against a fake gaggled

`start_notify(layer_shell=True)` keeps `NotificationCards.qml` unpatched (a real layer-shell `PanelWindow`) for a
client of `tests/fake_layer_shell.py` (`Rig.start_layer_shell()` returns its log and the `QT_QPA_PLATFORM=wayland`
environment to pass); `LayerShellTest` is the only user.

Every scratch copy loads the real `NotificationReply.qml` (window made plain) with an extra `rcheck` IPC target
(`status`, `view`, `type`, `field`, `clipboard`, `key enter|escape`, `press`/`release escape`, `capture`; scratch copy only, real
key events through QtTest); the app's side is the dbus client, which sees `NotificationReplied` and `NotificationClosed`. The clipboard route is tested
(`InlineReplyClipboardTest`) with a stand-in `wl-copy` first on PATH that records its argv and its stdin up to EOF: that
proves what goose-notify hands wl-copy and how, not that the real wl-copy owns the selection under Hyprland.

`start_notify(quick_reply=True)` uses a stand-in that records `open()` and `notificationArrived()`;
`quick_reply='real'` loads the real `QuickReply.qml` with an extra `qrcheck` IPC target (status, type,
send, close, capture), only in the scratch copy. `tests/test_quick_reply_history.py` (the thread: receipts, times, days,
paging, what stays still, retries, an old core, presenting; fixture `tests/fixtures/quick_reply_history.qml`) runs its
own Quickshell like `test_quick_reply_ui` and also scrolls with the wheel (`FlowRunner.wheel`; QtTest's argument order
there is buttons, modifiers, xDelta, yDelta, delay). `notify_gaggle_smoke.py` needs a static fake core built
in Messenger's sandbox (`CGO_ENABLED=0 go build -o bin/ ./cmd/gaggled`); it runs it with `GAGGLE_FAKE=1
GAGGLE_NOTIFY=dbus`, a temp `GAGGLE_HOME`, a free port and the private bus.

`tests/test_notify_chain.py` runs a click on a Messenger card's body through the whole chain: the fake core's demo
contact answers a sent message, the card's own `activate` signal goes through the checks IPC, the core must hear
`ActionInvoked default` and put `ui.open {person_id}` on `/v1/events` (held for the next client when no app is
attached), and the shell must focus, or wait for, the app's window. It skips when the fake core is missing
(`GAGGLED_FAKE`, default `~/Projects/gaggle/.claude-work/bin/gaggled-fake`, built in the sandbox with
`go build -o /workspace/.claude-work/bin/gaggled-fake ./cmd/gaggled`); the core runs with `GAGGLE_APP_LAUNCH=[]`
so it never starts the app.

## Deploy

`deploy.py` treats goose-notify as its own instance, like the launcher: after a change to these files or
the kit it compiles them, SIGKILLs the instance by pid and starts it through Hyprland with the command
above; it starts it when none runs. The bus name is free for a moment, and a notification sent then starts
goose-notify through the unit (`--no-duplicate` turns a second start away). A deploy that changes a file
under `~/.config/systemd/user` runs `systemctl --user daemon-reload`; the unit is written before the
activation file. Deploying while the user plays is fine: the modes survive the restart.
