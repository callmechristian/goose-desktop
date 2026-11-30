# Messenger beads in the dock

Open Messenger conversations as round bubbles on the wallpaper, in the free space between the left and the center
island. A bubble stays until the user closes it (since phase 19; before, they went by themselves after 15 minutes). The pick is "M · Beads" (`docs/design/p17/M-Beads.dc.html` and `Dock-with-a-game.dc.html` in the Messenger repo).
Messenger's side is `GET /v1/beads` (`docs/phase17-beads.md` there).

## What is drawn

- 44 px bubbles (`islandHeight - itemGap`) straight on the wallpaper, no surface behind them, 10 px apart (the board
  has 8: a ring is 4 px outside its bead, so two ringed neighbours would touch).
- A photo cut to a circle (the core's signed thumbnail), or the initials on a tint picked from the key. The photo's
  circle is a `MultiEffect` mask, which the software renderer lacks: there the initials show.
- An Ember ring (a 2 px surface band, then 2 px Ember, outside the bead) when the conversation asks for me.
- A mark at the top right: `@` for an unread mention or reply, else the unread count (`99+`), else the newest
  reaction's emoji. A quiet group is only here for a mention, so its mark is `@`.
- No fading: a bubble is as it is until the user closes it.
- **Closing** is the user's call and never opens the chat: **Close bubble** in the bubble's right-click menu (see "The right-click menu"), the
  same in a row of the `+N` list, **Close other bubbles**, **Close all bubbles**, or a **middle click** on the bubble. There is no `x`
  on a bubble any more (phase 20: a hover `x` "gets in the way when I just want to click the bubble"); a bubble does not change under the
  pointer at all, so the badge stays and nothing appears. `+N` has no menu and no middle click. The dock window has no keyboard focus:
  no keys on the strip itself.
  - **Input is static, as a plain circle.** A bead's region (`GaggleBeadRegion`) is the round bubble and ring, nothing else. It never
    depends on hover or on the menu: Hyprland clips the layer's input to the mask it has, so a target that appeared only after hover began
    lost the pointer on its way (an earlier floating `x` failed that way on the real desktop; Xvfb has no such mask, so the pointer test
    could not see it, and the corner `x` that followed got in the way of plain clicks). The menu is a popup of its own, so it needs no
    part of this region, and the fixture asserts the regions are identical hovered or not and have no child.
  - **Hover.** A `HoverHandler` on the bubble (`hovered`) only tints it and holds the strip's order.
- At most five beads, then `+N` for the rest. A click on `+N` opens a list above it (see "The `+N` list").
- Hover (after 160 ms): a card above the bead with the name, the network dot, the time and the last line (two lines
  at most, "You: " for mine, "Sender: " in a group). Moving to another bead moves the card at once.
- Not drawn: typing dots (the board has them; the core keeps typing as a live event with no snapshot, so the beads
  cannot know it).

## The `+N` list (`GaggleBeadsOverflow.qml`, in a `PopupWindow` of the strip)

A click on `+N` toggles a popup above it, in the style of the dock's other popovers (`GoosePopoverFrame`, a `GooseCard` on
`Theme.overlay`, `GooseRow` rows, as `BackgroundAppsPanel`): a header ("3 more conversations", with an `x` that closes the
list), one row for each conversation the strip does not draw (the bubble at row size as the avatar, so the same ring and mark;
the name; the last line; an `x`), a divider and **"Close all N"** (N is every bubble, shown or not). A click on a row opens
that conversation in its own window (as a click on its bubble) and closes the list; a right click on a row shows the bubble's menu in the card
(see "The right-click menu"); a row's `x` closes only that bubble and leaves the
list open; "Close all" closes everything and the list. The list closes when nothing is hidden any more.
- **Dismissal.** The popup has `grabFocus: true`, as the Notes and background-apps popovers: a click anywhere else dismisses it
  (the compositor's popup grab; Escape too, as the card takes the keyboard while it is open). It is, with the bubble's menu, a beads popup that
  takes input, and only where the card rests (`mask: Region { item: frame.restItem }`). The hover card keeps `mask: Region {}`
  and no grab. The strip itself still takes input only where it draws: the popup is a separate surface.
- **Layer unmaps.** The popup is a child of the dock's own panel window, and the panel and its hint window stay mapped while it
  is open, so nothing unmaps a layer under the grab (the "any layer unmap closes grabbing popups" trap). It anchors on the `+N`
  bead, which is found before the popup shows (moving a popup's anchor while it is open leaves Quickshell's window stuck open).
- **Game and fullscreen modes.** In `game-fullscreen` the strip's `panelVisible` goes false and the list is closed at once
  (`closeList(false)`), with no input anywhere. In a fullscreen or maximized app (or a released game) the list holds the beads'
  reveal like an island's popover (`beadsReveal.popupOpen: dock.beadsPopupOpen`).
- Rows exist only while the popup is open (the list's model is a count, so a new list keeps the rows and the scroll place).

## The right-click menu (`GaggleBeadMenu.qml`, `GaggleBeadMenuRows.qml`, in a `PopupWindow` of the strip)

A right click on a bubble opens a small menu just above it, in the dock's own popover style (a `GooseCard` on `Theme.overlay`, `GooseMenuItem`
rows without icons, a `GooseMenuSeparator`; `GoosePopoverFrame` with `menu: true` as the window chooser). Plain words, in this order, each row
only when it applies (`GaggleBeads.menuEntries`, tested without a window):

| Row | When | What it does |
|---|---|---|
| **Pop out** | always | the same as a left click: `POST /v1/ui/open {person_id \| chat_id, popout: true}`: the app opens the conversation in its own window (phase 17 J, Slip) or focuses the one that is open; the shell then brings **that** window forward (`pickWindow(..., strict)`: never the main window in its place, waiting up to 15 s for it, a cold start included) |
| **Open in Messenger** | always | the conversation in Messenger's main window (what a click used to do): `POST /v1/ui/open {person_id \| chat_id}`, then Messenger's window comes forward |
| **Mark as read** | the bubble has news (its ring) | `POST /v1/chats/{id}/read` for a group's chat, or for each of a person's chats with something unread (`unread_chats` on the bead), so receipts go out as for any read; the ring clears, the bubble stays. Absent for a person from a core that does not send `unread_chats` |
| **Snooze for 1 hour** | always | `POST /v1/snooze {person_id \| chat_id, until}`, `until` = the app's "In 1 hour" (now + 1 h, up to the next 5 minutes) |
| **Snooze until tomorrow morning** | always | the same with the app's "Tomorrow morning": 09:00 local tomorrow. The bubble hides until the snooze ends (the core's rule) |
| **Turn notifications off / on** | a group (not a person) | `PATCH /v1/chats/{id} {quiet}`; the label names the opposite of the state now (belled: "off", quiet: "on") |
| (hairline) | | |
| **Close bubble** | always | `POST /v1/beads/close {key}` |
| **Close other bubbles** | there is another bubble (shown or in `+N`) | `POST /v1/beads/close {except: key}`, one atomic call; a core from before the menu answers 400 and the model then closes the others one by one |
| **Close all bubbles** | there is another bubble (with only one it would repeat Close bubble) | `POST /v1/beads/close {all: true}` |

A row acts and the menu closes. Closing never opens the chat; only Pop out and Open in Messenger show one. Snoozing and the bell do not move the bubble.
Keys: the popup takes the keyboard while it is open, **Escape** closes it, Up and Down move the light over the rows that can act (the dock's
other menus have them) and Enter acts on the lit one.
- **The core out of reach.** Every row stays but is disabled (`GaggleBeads.menuEntries(..., reachable = false)`), under a line "Messenger is not
  reachable right now"; the menu keeps what it knew of the bubble (a snapshot by key). With the core reachable again and the bubble not in
  its list (closed elsewhere, snoozed) the menu closes. In practice the model empties the strip when the core goes away, which closes the
  menu with it (as the panel's layer unmaps); the disabled state shows only for the moment between.
- **A popup of its own.** `grabFocus: true`, as the `+N` list, so the compositor's popup grab dismisses it on a click anywhere else (an X server
  has no such grab, so `tests/gaggle_beads_pointer.py` checks Escape there; the outside click is a live check), with input only where the
  card rests (`mask: Region { item: menuFrame.restItem }`). It is a child of the dock's own panel window, which stays mapped, so no layer
  unmaps under the grab. It is anchored on the strip's **row**, with the bubble's place as a fixed `anchor.rect.x` set before it shows: a
  bubble that is removed under an open popup would otherwise move the anchor and leave Quickshell's window stuck open (found by the
  fixture). Opening it hides the hover card and holds the beads' order; it closes the `+N` list (and the list closes it), and a right click
  on another bubble moves it there (closed, then opened on the next turn).
- **Game and fullscreen modes.** In `game-fullscreen` the strip's `panelVisible` goes false and the menu is closed at once
  (`closeMenu(false)`, like the list), with no input anywhere; a game starting while it is open closes it. `beadsReveal.popupOpen`
  (`dock.beadsPopupOpen`) is true while the menu or the list is open, so an edge reveal holds.
- **A row of the `+N` list** has the same menu by right click: a popup cannot open another grabbing popup, so the card of the list turns
  into that bubble's menu (the name and a way back above the rows, Escape goes back to the list), and an action closes the whole list.

## The order, and what "stable" means

The core sends news first, then the newest activity. That order would move a bubble under the pointer whenever a ring clears
or a count changes, so the dock keeps its own (`GaggleBeads.reorder`, kept in `GaggleBeadsModel.items`):
- beads already shown **keep their places**, whatever the core's order says now: a ring that clears moves nothing;
- a bead that is **new**, has a **later `last_at`** (a new message) or has **just got news** (a reaction) moves to the front,
  several of them in the core's order, like a chat head that jumps up;
- while the pointer is on the strip, or the `+N` list or a bubble's menu is open, the model **holds** the order (`holds` counts the strips: every
  screen's dock has one): nothing moves; the beads that arrive go to the end, and the ones that moved up take their places when
  the last hold ends (a moment after the pointer leaves). Counts, rings and last lines update at once, only the places wait.
- after a restart of the shell the order is the core's own (news first, then newest).
A close removes a bubble, so the ones after it move one place left: unavoidable, and it only happens by the user's own click.

## Motion

The strip keeps one row per drawn bubble, by conversation (`beads`, a `ListModel` of `{key, place, leaving}`; `+N` has its own
key), not one per place, so a bubble keeps its identity as it moves:
- **In:** a new bubble grows in (scale 0.55 to 1 with a slight overshoot, and a fade), `Theme.durBase`.
- **Out:** a closed, snoozed or hidden bubble shrinks and fades out, then its row is dropped. It is not interactive while it goes,
  and the input regions follow the places at once, so the pointer never hits a ghost.
- **Moves:** the others slide to their new places (`Theme.durSlow`). A bubble that moves into the `+N` list leaves like a closed one.
- **Width:** the strip is centred, so a width change would move every bubble by half a step at once; the row starts where it was
  drawn and glides home instead.
- **New activity:** a new message, unread count, mention or reaction bumps the bubble (1.14 and back), and a new mark pops.
  The Ember ring fades in and out, and the hover tint fades.

While the pointer is on the strip the model holds the order (above), so nothing slides under the pointer. With `Theme.motion` off
(motion mode "off" or `GOOSE_REDUCE_MOTION=1`) every change is instant.

## Where it sits and how it fits

`DesktopDock.beadsSlot` (a `GaggleBeads`) is centred in `[workspaceIsland.right + gap, mainIsland.x - gap]`, one window
gap (`edgeClearance`, 14 px) from each island. The room is read from the islands as they are laid out, shown or not,
so it recomputes when workspaces or running apps come and go and when the screen width changes. `GaggleBeads.layout`
(pure, `GaggleBeads.js`) picks the places: as many whole beads as fit, at most five, and the last place is `+N` when
more are active than are shown (or fit). With room for one place, `+N` is all of them. With no room, or no
conversation, the strip is 0 wide and has no input. At most 100 conversations arrive (the core's `BeadLimit`). It never touches an island (swept by the fixture over nine widths,
four workspace counts and eight bead counts).

## Input

The beads are not an island: the panel window's input region (`shell.qml`) holds one rounded region per place
(`GaggleBeadRegion`, the bead and its ring, six at most) and nothing between them, so a click on the wallpaper falls
through to the desktop. Only behind the edge reveal (a fullscreen or maximized app, a released game) a bridge region
joins the strip to the bottom edge, as an island has.

The hover card is a `PopupWindow` with `mask: Region {}` and `grabFocus: false`: it takes no input and no keyboard
focus, clicks pass through it, and the pointer is never "on" it. The dock window takes no keyboard focus.

## Visibility policy

The beads have a `PanelReveal` of their own (`beadsReveal`) bound like the islands': normal mode shows them;
`game-fullscreen` draws nothing, gives no input and hides the card at once; `app-fullscreen` / `app-maximized` (also a
game whose mouse Super+Escape released) hide them until the pointer reaches the edge, for which the beads are a
fourth segment (`PanelVisibility.edgeRegions(..., beads)`: between the left and the center segment, taking nothing
from either, empty with no beads) with a cue (`beadsHint`) and a bridge. The panel window maps for the beads only
when there is at least one place. Each screen has its own dock, so both screens show the beads, and a game on one
screen leaves the other's alone. The hover card is a non-grabbing popup, so the "a layer unmap closes grabbing popups"
trap does not apply to it.

## The model (`GaggleBeadsModel`, one instance in `shell.qml`)

- **No Messenger core, no request.** `api.json` (`GOOSE_GAGGLE_API_FILE`, else `~/.local/share/gaggle/api.json`) is
  the core's sign that it runs (it removes the file when it stops). Missing: no connection, no beads, and the file is
  looked at again every 20 s (a stat, no network). A crashed core that left the file gets refused: the beads go and
  it is asked again after 2, 5, 15, then 30 s.
- **One parked request.** `GET /v1/beads?wait=25&etag=<rev>`: the core answers when the list differs from the
  revision the model holds, or after 25 s unchanged. A change arrives within a fraction of a second (the fixture
  measures 20 ms); an idle shell costs one request per 25 s. QML's `XMLHttpRequest` has no timeout, so a 40 s clock drops
  and re-asks a request nobody answered.
- **Never `/v1/events`.** An event-stream client counts as the app being in use: it would silence Messenger's
  notifications and receive its held `ui.open`. A static test holds this.
- **A new token** (the core restarted) gets a 401: `api.json` is read again, once, and the poll carries on. **404** (a
  core from before the beads): no beads, asked again after 60 s.
- **Close** = `POST /v1/beads/close {"key": "person:12"}`, `{"all": true}` or `{"except": "person:12"}`. The bubble goes **when the core's answer comes** (it is
  the new list, and the parked long poll is woken at once too): with no core, or an error, nothing changes and the click can be
  made again. Nothing is retried. Closing never touches `/v1/ui/open`.
- **Click** = Pop out: `POST /v1/ui/open {person_id | chat_id, popout: true}`; a click on a bubble, or on a row of the `+N` list, opens the
  conversation in its own window, not the main Messenger app. With Messenger closed the core starts the app for the pop-out (the core-side
  change that starts it hidden, so that only the pop-out shows, is the companion change in Messenger's own repo, the "quick reply thread"
  phase). The shell waits (up to 15 s, a cold start included) for the window titled `gaggle-popout:<person|chat>:<id>` and brings only that
  one forward (`pickWindow(..., strict)`), never the main window in its place. **Open in Messenger** in the right-click menu is the plain
  open (`POST /v1/ui/open {person_id | chat_id}`, the conversation in the main window); the shell brings Messenger's window forward as a notification click does
  (`GaggleBeads.pickWindow` = goose-notify's `Focus.pick` for the entry `gaggle`, held equal by `tst_gaggle_beads.qml`):
  `focusWindow(window, "")`, so a window already focused is never minimized and a minimized one is restored. With no
  window yet it looks every 250 ms for 5 s. A conversation popped out of Messenger is mapped with the title `gaggle-popout:<person|chat>:<id>`, which Hyprland keeps as
  `initialTitle`; the bead's key (`person:12`) picks that exact window (`GaggleBeads.pickWindow(windows, key)`), restored if
  minimized. For Open in Messenger, without such a pop-out the main window is focused (a click never takes this fallback), and another conversation's pop-out never is (goose-notify's
  `Focus.pick` does the same for a card's `x-goose-conversation`).
- **Avatars** are the core's signed thumbnail links (`...thumbnail?size=96&sig=<hex>`): no token in a URL, and
  a link without a signature is no photo. The `Image` caches by that URL (`cache: true`), which only changes when the core
  restarts, so a bead that comes back does not fetch again.
- **Privacy.** Nothing in these files logs (a static test checks); the names and the message words are only in `items`
  and the card. The token goes in one `Authorization` header, to the loopback address `api.json` names and nowhere else.

## Files

`GaggleBeads.js` (pure logic), `GaggleBeadsModel.qml`, `GaggleBeads.qml` (the slot), `GaggleBead.qml`,
`GaggleBeadPreview.qml`, `GaggleBeadRegion.qml`, `GaggleBeadsOverflow.qml` (the `+N` list), `GaggleBeadMenu.qml` and
`GaggleBeadMenuRows.qml` (the right-click menu); changes in `DesktopDock.qml`, `shell.qml` and
`PanelVisibility.js` (`edgeRegions` takes an optional fourth segment).

## Deploying

Order: **Messenger's core first** (branch `p19-beads-stay`, then `p20-bead-menu`: `popout` on `ui.open`, `except` on close, `unread_chats`; the
core and the app install together with `scripts/install.sh`, which the dock does not do), then this branch. The menu's other rows work
against today's core; a click (Pop out) needs the new core and app: with an older app, or a hidden one, a click visibly does nothing (an older app ignores `popout` and selects the conversation in a main window that never comes forward; the shell waits for a pop-out window that never comes and focuses nothing), so deploy this dock only on an installed Messenger that has `p20-bead-menu` (`popout` on `ui.open`), and confirm the installed build before any `goose-deploy`, a person's Mark as read needs `unread_chats`, and Close other bubbles has its fallback.
Earlier: **Messenger's core first** (the branch `p19-beads-stay`: migration 24, `POST /v1/beads/close`, bubbles that stay), then this
branch. A dock from this branch against a core older than p19 shows the old time-window bubbles and its Close rows get a 404 (nothing
happens, the bubble stays); an older dock against the new core shows bubbles that never fade or go and cannot be closed.
`GaggleBeadsOverflow.qml` is a new QML file in the shell, so `goose-deploy deploy --apply` restarts the desktop shell (it waits while dictation, a
recording or live talk runs; `goose-deploy restart` after). Install Messenger's core first (the branch with `GET /v1/beads`,
`scripts/install.sh`); a dock deployed before it shows nothing and asks again every 60 s (404), a core installed after it
restarts with a new `api.json` and the dock connects at once.

## Tests

    python3 -m unittest tests.test_gaggle_beads_ui -v     # the real dock, the model against a fake core, the wiring, the renders
    qmltestrunner (tests/test_qml_checks.py)              # tests/qml/tst_gaggle_beads.qml (incl. the order), tst_panel_reveal.qml
    python3 tests/gaggle_beads_shots.py OUTDIR [WIDTH...]  # renders on a private Xvfb (:200 and up, never -displayfd)
    python3 tests/gaggle_beads_pointer.py OUTDIR            # a REAL pointer (XTest) on a private Xvfb; renders of the hover card, the menu (and a zoom), the +N list
