# goose-viewer

The GoOSe image viewer's UI: a resident Quickshell instance that shows photos in one normal window.
The file work (listing a folder, copy, trash, rename, open with) is done by the helper, `goose-view`
(`~/.local/bin/goose-view`); this folder is only the window.

    quickshell --no-duplicate --path ~/.local/lib/goose-viewer/shell.qml

It starts with **no window** (so a restart never pops one over a fullscreen game) and maps the window on
`open`. Closing the window (Esc, q, the X, or the compositor: Super+Q) hides it, so the next open is instant.

## Window

- One toplevel (`FloatingWindow`), Wayland app id and class **`goose-viewer`** (`//@ pragma AppId`), so
  `goose-viewer.desktop` uses `StartupWMClass=goose-viewer`. It shows in the dock and in Alt+Tab.
- Title `<file name> — Viewer`.
- Size, background, grid sort and tile size are kept in `$XDG_STATE_HOME/goose-viewer/settings.json`
  (`~/.local/state/goose-viewer/settings.json`, 0600 in a 0700 folder).
- `$XDG_RUNTIME_DIR/goose-viewer/viewer.pid`: line 1 the pid, line 2 `viewer`, in a 0700 folder, written when
  the instance is up.

## IPC (target `viewer`, reached by pid: `quickshell ipc --pid <pid> call viewer ...`)

| call | does |
|---|---|
| `open '{"paths": [...], "index": 0}'` | maps the window and shows `paths[index]`. One path: the viewer lists that file's folder (`helper list`) and keeps the photo's place. Several paths: they are the list, nothing is scanned. Answers `ok` or `invalid` |
| `hide` | hides the window |
| `status` | JSON for checks: `visible`, `path`, `index`, `count`, `mode` (`view`, `grid` or `edit`), plus the zoom, the background, the undo stack, `revision` and `source` (the shown file's cache-busting URL), `editReason` and, in edit mode, the `edit` object (below) |
| `act <name>` / `actArg <name> <arg>` | the one door every key and button goes through: `trash`, `undo`, `next`, `grid`, `info`, `copyImage`, `actArg renameTo new.jpg`, `actArg setPercent 400`, `actArg sort name`, ... Answers `ok` or `unknown` |
| `act contextMenu` | opens the right-click menu at the picture's centre (view mode; for checks) |
| `act sendMenu` / `act gridSendMenu` | opens the Send to menu from the toolbar's button (view mode) / the grid's Send selected button (grid mode). It asks `helper send-targets` (answers are kept 4 s) |
| `act sendGaggle` / `sendPhone` / `sendEmail` | Send to for the photo on screen (view mode): the Messenger sheet, `helper phone-send`, `helper email`. A row the targets say can't work answers `ok` with its reason in a toast and runs nothing |
| `act gridSendGaggle` / `gridSendPhone` / `gridSendEmail` | the same for the grid's selection (the cursor's tile when nothing is selected), grid mode |
| `act gaggleSend` / `gaggleCancel`, `actArg gaggleQuery TEXT` / `gaggleSelect ID` / `gaggleText TEXT` / `gaggleMove up\|down` | the Messenger sheet's search field, pick (`invalid` for an id not in the filtered list), message field, Up/Down, Send (`invalid` with nothing picked) and Cancel. All `invalid` while the sheet is not open |
| `act crop` / `act markup` (keys `c`, `e`) | the Edit screen with the Crop tool / the Arrow tool. A picture that can't be edited (animated: a GIF, WebP or APNG with more than one frame, a still one is fine; SVG, failed or not decoded yet, capped or over 16384 px) answers `ok` with a toast giving the reason, and stays in view |
| `actArg editTool <crop\|arrow\|box\|pen\|highlighter\|text\|blur>`, `actArg editInk <ember\|red\|yellow\|white>`, `actArg editRatio <free\|1:1\|4:3\|16:9\|phone>`, `act editTurnRatio` | pick the tool, the ink, the crop's ratio, turn the crop; `invalid` for a bad name |
| `act editUndo` / `editRedo` / `editSave` (Save copy) / `editOverwrite` / `editCancel` / `editEscape` / `editDiscard` / `editKeep` | the Edit screen's buttons and keys (Ctrl+Z, Ctrl+Shift+Z or Ctrl+Y, Ctrl+S, Esc). All `invalid` outside edit mode; while a save runs or the discard question is up only the answer counts |
| `actArg editSetCrop "x,y,w,h"`, `actArg editAddOp '<op json>'` | test hooks: set the crop / add a mark up op, clamped and validated exactly like a drag (`invalid` when refused). An op is `{kind: arrow\|box\|pen\|highlighter\|text\|blur, ink?, points: [{x, y}], text?}` in edit pixels |

`status.send`: `{targets, menuOpen, menuRows, contextMenuOpen, contextMenuRows, sheetOpen, query, chats: [{id, name, networks}] (as filtered), total, loaded, error, selected, text, sources, sending}`. `targets` is the helper's last `send-targets` answer (null until asked), `*Rows` the rows the two Send to menus show now (`{kind, text, reason, note}`), `sending` the sends in flight.

`status.edit` (edit mode only): `{tool, ink, ratio, ratioTurned, crop: {x, y, w, h}, ops, kinds, undo, redo, dirty, saving, savingMode, canOverwrite, confirm, typing, quarter, flip, width, height}`. Everything in it is in **edit pixels**: the picture as it was on screen when editing began (turned by `quarter`, then mirrored when `flip`), at full size, so `width` and `height` swap for odd quarters.

## Helper commands it runs (`$GOOSE_VIEW_HELPER` or `$HOME/.local/bin/goose-view`, always run as `<program> helper <command> ...`: without `helper`, goose-view opens the paths)

`list PATH --sort name|date|mtime`, `info PATH`, `copy-image PATH`, `copy-path PATH`,
`copy-file PATH [PATH ...]` (several paths for a grid selection; text/uri-list, for chats and browsers),
`copy-for-files PATH [PATH ...]` (x-special/gnome-copied-files, what a folder's Paste takes; the menu's
"Copy for Files" and the grid's second copy button), `trash PATH [--expect STAMP]` (refused unless the file still has the size and
mtime a save answered), `untrash TOKEN [--check]` (`--check` only says whether it could),
`rename PATH NEWNAME`, `show-in-folder PATH`, `apps PATH`, `open-with DESKTOP_ID PATH`, the Send to commands (below), `save-edit SPEC` (SPEC is one JSON
argument: `{source, size: {w, h}, quarter, flip, crop | null, blurs: [{x, y, w, h}], overlay | null, mode: copy | overwrite}`; answers
`{path, mode, width, height, stamp, token?}`, the token being the Trash token of the original after an overwrite and the stamp
`"SIZE,MTIME_NS"` of the file written). Each prints one JSON
object; exit 0 ok, 2 refused or not found (message on stderr), 1 error.

`save-edit SPEC` (the Edit screen's Save): SPEC is one JSON argument, `{"source", "size" {w,h} (the oriented size the editor
used: the helper refuses when its own autorot + turn + mirror gives another, because Qt's autoTransform and vips can disagree about an
orientation tag), "quarter" (0..3 clockwise,
after the file's own EXIF orientation), "flip" (mirror after the turn), "crop" {x,y,w,h}|null (oriented
pixels), "blurs" [{x,y,w,h}] (cropped pixels), "overlay" (a PNG `edit-*.png` in `$XDG_RUNTIME_DIR/goose-viewer/`,
scaled to the crop, deleted after use)|null, "mode" "copy"|"overwrite"}`. Prints `{"path","mode","width","height","stamp"}`
plus `"token"` for an overwrite (the original went to the Trash first). Undo of an overwrite = `untrash --check TOKEN`, `trash PATH --expect STAMP`,
`untrash TOKEN` (and `untrash` of the edited file's own token if that last step fails: nothing is ever left missing). An overwrite is
refused on a drive other than the home Trash's (gio would use that drive's Trash, which Undo can't find); the original keeps a second
name until it is in the Trash and the new file is in place. A save with a blur or a crop drops the original's EXIF, XMP and IPTC
(`keep=icc`: vips would keep the EXIF preview picture, which shows what was hidden); the others keep them. The vips save options are
always spelled (`[Q=92]`, `[]`) so a folder like `[2024] Trip` is never read as options.
A copy is `<name>-edited.<ext>` (`-2`, `-3` ...), in `~/Pictures` when the folder is read-only; formats other
than png/jpeg/webp/tiff are saved as `.png` and cannot be overwritten. Animated pictures and SVG are refused.

### Send to commands

Each prints one JSON object; 0 ok, 2 refused with a message for the person, 1 error. Every path goes through the same image checks as the
other commands and nothing goes through a shell.

- `send-targets` -> `{"phone": {"name"} | null, "gaggle": bool, "email": bool}`. The phone is paired AND reachable per `desktop-phone status --json`
  (its status file as the fallback); gaggle is the core answering `GET /v1/status`; email is `~/.local/bin/mailgoose` being
  executable. The probes run side by side with 2 s limits: it answers within about 2.5 s whatever is down.
- `gaggle-chats` -> `{"chats": [{"id": "p3" | "c7", "name", "kind": "person" | "group", "networks": ["whatsapp", ...], "last_at", "unread"}]}`,
  people and groups merged, newest first, at most 60 (channels are never asked for). It reads `${GAGGLE_HOME:-~/.local/share/gaggle}/api.json` (token
  and address; only an IP literal on this computer, 127.0.0.0/8 or ::1, is used; a name, even localhost, and anything else is refused) and calls `GET /v1/inbox?tab=people|groups` with the bearer token, 3 s
  limit. The token is never printed or logged. Core down: exit 2, "Messenger isn't running."
- `gaggle-send TARGET_ID [--text TEXT] PATH...` -> `{"sent": n, "total": m}`, plus `"queued": q` when q messages were still `pending` at the end of the
  wait. `TARGET_ID` is `^[pc][0-9]{1,12}$`. Each photo is uploaded (`POST /v1/media`) and sent (`POST /v1/send`, the text with the first), then the
  network's verdict is waited for (up to 90 s each; 170 s for the whole call, converting included: the deadline starts first, vips gets only the time
  left, and the viewer's own limit is 200 s), like `gagglectl send`. A message still pending at the end is **queued, not failed**: the core keeps it
  and sends it when the network answers, exactly once by `request_id`, so a retry would send it twice (exit 0). When `POST /v1/send` is not answered
  it is asked once more with the same `request_id` (the core answers a repeat with the first message); if that is not answered either, exit 2,
  "Messenger didn't confirm the send. Check the chat before sending again." A failure after k of m went is exit 2, "Sent k of m. <reason>" (and
  "1 is still on its way." for the queued ones). SIGTERM (the viewer's limit) unwinds through the `finally`, so the converted copies are removed. jpeg, png and webp go as they are; any other format
  is converted to a JPEG (quality 90, upright, flattened onto white) with vips (Pillow when vips can't read it) in a private folder under
  `~/.cache/goose-viewer` that is removed afterwards; an animated picture is refused up front ("Animated pictures can't be sent to Messenger yet.")
  and nothing is sent. `--text VALUE` is rewritten `--text=VALUE` before argparse sees it, so a caption that starts with a dash is a caption.
  At most 30 photos and 4000 characters.
- `phone-send PATH...` -> `{"sent": m}` through `desktop-phone send`; exit 3 of that is "Your phone isn't connected. Open KDE Connect on the phone, then try again.". Stopped
  at 120 s: "Your phone didn't confirm in time. The files may still arrive."
- `email PATH...` -> `{"started": true}` at once: `uwsm app -- ~/.local/bin/mailgoose gui --compose --attach P1 --attach P2 ...`, detached in its own app scope.
  Without Mail: exit 2, "Mail isn't installed." More than 50 paths (Mail's `MAX_ATTACHMENTS`): exit 2, "A new email can take at most 50 files."

## Files

| file | what |
|---|---|
| `shell.qml` | the resident: window, IPC, pid file, settings and helper |
| `Viewer.qml` | the whole UI and its state; `act(name)` runs every action |
| `Logic.js` | the pure logic: zoom at the pointer, fit, navigation, auto-hide, key map (view, grid and edit keys), info wording, grid selection, the file URL with its revision |
| `EditLogic.js` | the Edit screen's pure logic, in edit pixels: crop clamping, ratios, handle hits and drags, op validation and sizes, drawing geometry (adapted from `goose-present-overlay/Ink.js`), undo and redo, what can be edited or overwritten, the `save-edit` spec |
| `Editor.qml`, `EditTopBar.qml`, `EditToolbar.qml`, `InkSwatch.qml` | the Edit screen: state, pointer gestures, the overlay export, the bars and the discard question |
| `OrientedPicture.qml`, `CropOverlay.qml`, `BlurPreview.qml`, `Annotations.qml`, `AnnotationStroke.qml` | the picture as edited (turned, mirrored), the dimmed crop with its handles and thirds, the pixelated blur preview, and the ink: the one item that draws the marks on screen and into the saved overlay PNG |
| `ImageStage.qml` | the picture: fit/zoom/pan/rotate/flip, animation, pinch and wheel (no drag-out: it held the pointer, 2026-11-12) |
| `TopBar.qml`, `Toolbar.qml`, `Strip.qml`, `InfoPanel.qml`, `FolderGrid.qml` | the controls, the info panel and the grid |
| `ActionsMenu.qml`, `AppsMenu.qml`, `KeyGuide.qml`, `UndoToast.qml` | the right-click menu, Open in, the `?` guide, the Trash toast with Undo |
| `SendMenu.qml`, `GaggleSheet.qml` | the Send to menu (three rows; the right-click menu's submenu, the toolbar's and the grid's button) and the Messenger sheet |
| `ViewerButton.qml`, `ViewerTextButton.qml`, `KeyTip.qml` | kit buttons with a tooltip that shows the key as chips |
| `Helper.qml`, `HelperJob.qml`, `ViewerSettings.qml` | running goose-view (a call may have its own time limit), and the settings file |
| `style` | link to the kit (`../goose-style`) |

## Edit (v2): Crop and Mark up

`c` or the toolbar's Crop opens the Edit screen with the crop tool, `e` or Mark up with the arrow; the right-click menu has both. It
replaces the view's bars, toolbar, strip and info panel; nothing navigates while it is up. The picture is edited as it is on screen
(Rotate and Flip first, then Crop: the save writes that orientation). Tools: Crop (ratios Free, 1:1, 4:3, 16:9, Phone, and Rotate the
crop), Arrow, Box, Pen, Highlighter, Text, Blur to hide, four inks. One undo step per finished gesture. Cancel with changes asks
"Discard your edits?"; hiding the window drops the edits.

- **Save copy** (Ctrl+S) / **Overwrite** (only jpg, jpeg, jpe, png, webp, tif, tiff): the marks other than blurs are drawn by `Annotations.qml` into
  `$XDG_RUNTIME_DIR/goose-viewer/edit-<pid>-<n>.png` (transparent, the crop's size at most 8192 px on a side and 36 MP), then
  `helper save-edit SPEC` does the pixels. The copy joins the list after the original and is shown; Undo (the toast, `act undo`) trashes it.
  Overwrite shows the new pixels of the same path; Undo checks the original can come back, trashes the edited file (only if it is still
  the one that was saved), and brings the original back; a refused step drops that Undo entry with the reason. A rename rewrites the paths in
  the Undo entries. The editor keeps the path it was opened on (`Editor.path`): the saves, the spec and the picture use it, whatever the
  list does while editing.
- Qt's pixmap cache keys on the URL, so each path has a revision counter (`Viewer.revisions`) and file URLs carry `?r=N` once it is above 0
  (`Logic.fileUrl`; the stage, strip, grid and preloads). Qt maps a file URL to its path without the query.
- No Qt drag-and-drop anywhere (2026-11-12); the crop and the marks are drawn with one `MouseArea`.

## Send to

Three doors, one menu (`SendMenu.qml`): the right-click menu's **Send to** submenu (after the copy entries, before Open in), the toolbar's **Send to**
button (after Copy path) and the grid's **Send selected** button (between the copy buttons and Trash, for the selection). Rows: **Messenger conversation...**,
**Your phone** (its name beside it), **New email**. Not in the Edit screen. Keys only in tooltips; Send to has no key.

- When a Send menu opens, `helper send-targets` is asked (cached 4 s). A row that can't work stays, dimmed, with a short reason beside it
  ("Not running", "Not connected", "Not installed"); choosing it says the whole reason in a toast (it is a live row, like the disabled Crop). Before the
  helper has answered nothing is blocked and the helper's own refusal is the reason.
- **Your phone** and **New email** act at once (`phone-send`, `email`) with a toast ("Sending to Galaxy S22...", then "Sent to Galaxy S22"; "Opening a new email").
- **Messenger conversation...** opens `GaggleSheet.qml`, a sheet over the photo: the photos as a thumbnail strip with their count, a search field (focused; case and
  accents ignored), the conversations newest first (initials, name, network, how long ago), one picked at a time (click, Up/Down), a message field, Cancel
  and "Send to <name>" (disabled until one is picked). Enter sends when one is picked, Esc closes. Send closes the sheet at once, the toast says "Sending to
  <name>..." (until it is done), then "Sent to <name>" or "Sent 2 of 3 to <name>: <reason>". A message Messenger still holds is neutral: "Messenger is still sending it to <name>" / "Sent 2 of 3 to <name>, the rest is still
  on its way"; one the core never confirmed, or that the viewer's limit stopped, says to check the chat before sending again (never "Couldn't send"). No Undo: a message can't be taken back from here. No list: "Messenger
  isn't running" or "No conversations yet" in the sheet.
- `gaggle-send` and `phone-send` get their own long time limit in `Helper.run(args, callback, limitMs)` (200 s and 150 s; `GOOSE_VIEWER_LIMIT_SCALE` shrinks them for checks); each helper call is its own
  process, so a long send never waits for, or blocks, another call. A call that passes its limit is stopped (SIGTERM) and answered, "That took too long.": the toasts then say the send may have gone
  ("Messenger may have sent some of them. Check the chat before sending again.", "Your phone didn't confirm in time. The files may still arrive.").
- **New email** checks the count first: over 50 files the toast says "A new email can take at most 50 files." and nothing is started. The Messenger sheet counts as open only once it has opened
  (`opened`, not `visible`), and clears its pick as it starts closing, so nothing can be sent after Cancel or Esc, not even a scripted `gaggleSend` during the fade-out. Photos go out as they are
  (GPS and EXIF are kept: the owner's decision); only the format is converted for Messenger.

## Still to come

The kit has no crop or text glyph yet (the dashed square and the text-lines icons stand in) and no plain `send` glyph (Send to uses `send-horizontal`).
Rotate and flip change the view only, and are baked in when a save follows.

Checks: `tests/qml/tst_viewer_logic.qml` (the logic), `tests/qml/tst_viewer_edit_logic.qml` (the Edit logic), `tests/test_viewer.py` (the resident, offscreen, against a fake
helper), and the viewer cases in `tests/test_deploy_restart.py`.
