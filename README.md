# GoOSe desktop

[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue.svg)](LICENSE)

![GoOSe desktop: a wallpaper, the dock, the agent sidebar and the command palette](docs/images/hero.webp)

GoOSe is an AI-first Linux desktop built on Hyprland and Quickshell, with its own agent wired into the shell: one
key opens a chat with it, your voice can reach it, and it can read and write your notes. This repository is the
desktop half: the Hyprland config (written in Lua), the Quickshell shell and resident apps, the `desktop-*` and
`goose-*` commands, the Python modules behind them, the user systemd units and the deploy tool.

It is a personal desktop shared as a reference, not a supported distribution. It is shaped for one laptop and one
person, many paths are hard-coded to that home directory, and nothing here is packaged or meant to be installed as
is.

Every picture below is an offscreen render of the real QML, run against invented data: a scratch home folder, made-up
people and files, a synthetic process list. The contacts picture also runs the real backend. The wallpaper and the
photos are generated placeholder images.

## A tour

### Talk to the desktop

<img src="docs/images/agent-sidebar.webp" alt="The agent chat sidebar" width="420" align="right">

`Super+A` opens the chat sidebar (`desktop-agent`), `Super+Shift+A` dictates straight to the agent, `Super+Ctrl+A`
starts a hands-free, turn-based voice conversation (`xhr1s-live-talk`), and `Super+Ctrl+S` reads the selected text
aloud.

The agent runtime itself (`~/goose-agent`, with the sidebar's own QML) is a separate repository and is not
included. This repo is everything around it: the shared component kit the sidebar is drawn with, the commands that
open and steer it, and the user units for the agent's service, a quiet health observer (`goose-steward`), a nightly
review job that finds, fixes, proves and ships improvements (`goose-review`), and a metrics collector for agent
runs (`goose-insights`).

<br clear="all">

### A voice indicator that is a piece of light

![The voice orb at rest, listening, thinking and speaking](docs/images/voice-orb.webp)

`VoiceOrb` (`home/.local/lib/goose-style/VoiceOrb.qml`, with a fragment shader) is the talk indicator: a smoked-glass
orb that listens, thinks and speaks, with a software fallback for renderers that cannot run the shader.

Voice stays local. Dictation records only when asked, transcribes offline and delivers the text with guards
(`xhr1s-dictation`). Speech playback is local with immediate stop and mute keys (`xhr1s-speech`). In a live talk
session the microphone and audio files never leave the machine; only the corrected transcript is sent.

### One palette for every menu

![The command palette](docs/images/command-palette.webp)

`goose-pick` is a drop-in for `fuzzel --dmenu` that hands the menu to a resident Quickshell launcher, so menus open
on the key press with no process to start (and fall back to fuzzel if the resident does not answer). The same
palette serves `Super+Space`, file search, clipboard history, workspaces and projects.

### Notifications that survive a shell restart

<img src="docs/images/notifications.webp" alt="Notification cards" width="520">

`goose-notify` owns `org.freedesktop.Notifications` in its own Quickshell process, so a shell restart never drops
the bus name. It draws cards, keeps the session history for the notification center, handles game, Do not disturb
and presentation modes, and offers inline reply for any app that sends `inline-reply`. Notification text is never
written to disk or logged.

### The dock

![The dock: workspaces, running apps and status](docs/images/dock.webp)

Islands for running apps, minimized windows, background apps (the shell is the tray host), notes and status.

### Task Manager

![The Task Manager's CPU page](docs/images/task-manager.webp)

`Ctrl+Shift+Escape`: apps, processes, performance, services and startup entries, with per-app GPU use and per-app
TCP traffic from the kernel's `sock_diag`.

### Lock screen

![The lock screen](docs/images/lock-screen.webp)

Written in Quickshell on `ext-session-lock`: one goose on the centre line, the password field under it, and a very
large faint goose on every screen without the pointer. The card follows the pointer between screens.

### Notes

<img src="docs/images/notes.webp" alt="Two Markdown sticky notes" width="720">

Markdown sticky notes (GTK) with a dock slot and a notes browser. The agent gets bounded, journalled operations
instead of file access (`goose-notes/agent_api.py`): read, append, replace, create, and trash to the system Trash.

### Contacts, with a duplicate review

![The contacts app's Clean up view proposing merges](docs/images/contacts-cleanup.webp)

A contacts app on a local vCard folder, with duplicate review: local heuristics first, then a capped model check.

### Image viewer

![The image viewer](docs/images/image-viewer.webp)

Crop and mark-up, a filmstrip of the folder, and a Send to menu.

### Presenting

![The presenter overlay drawing on a slide](docs/images/presenter.webp)

A presenter overlay with ink, a laser pointer, a spotlight and key chips, plus a projector mirror and pointer zoom.

### And the rest

**Releasing a captured pointer.** `Super+Escape` frees the mouse from a game that has captured it, through a small
native Hyprland plugin (`native/mouse-release`): it queries the real pointer constraint, releases held buttons,
keeps the game from grabbing the pointer again, and hands it back on a click. A 30-case suite runs each test in a
nested Hyprland inside a sandbox, with no host input or GPU.

Also here: screenshots, screen recording and an instant replay buffer; a webcam bubble for recordings and calls; a
calendar; and animated ASCII and GIF wallpapers with native Qt plugins and a visibility policy.

## Architecture

```mermaid
flowchart LR
  subgraph Session["Hyprland session (uwsm)"]
    H["Hyprland<br/>Lua config: keys, rules, window memory, grid, presenter"]
    Shell["Quickshell desktop shell<br/>dock, notification center, status"]
    Res["Resident Quickshell apps<br/>launcher/palette, goose-notify, viewer"]
    Apps["Quickshell and GTK apps<br/>Task Manager, Settings, Notes, Contacts, Calendar"]
  end
  Cmd["desktop-* / goose-* commands<br/>(~/.local/bin)"]
  Lib["Python modules<br/>(~/.local/lib): voice, capture, presenting, contacts"]
  Units["systemd --user units and timers"]
  Agent["GoOSe agent<br/>(separate repo, not included)"]

  H -- "keys run" --> Cmd
  Shell -- "IPC" --> Cmd
  Cmd --> Lib
  Cmd -- "quickshell ipc" --> Res
  Units --> Lib
  Units --> Agent
  Agent -- "notes API, notifications" --> Lib
  Cmd -- "chat sidebar, dictation, live talk" --> Agent
  Apps -. "shared kit" .- Shell
```

- **One QML kit.** `home/.local/lib/goose-style` is the shared component kit (theme, controls, icons, the voice orb
  shader); `goose-motion` holds motion tokens. Every Quickshell surface imports them, mostly through symlinks.
- **Commands are the seams.** Hyprland binds and shell buttons run small commands; the commands talk to the
  resident instances over `quickshell ipc`, addressed by pid, never by path.
- **Icons.** Lucide for symbolic icons, a few app icons adapted from Arcticons, and a generated alias map
  from desktop entries to Lucide names.

## Layout

| Path | What it is |
|---|---|
| `home/` | Mirrors `$HOME`: `.config/hypr`, `.config/quickshell`, `.config/systemd/user`, `.local/bin`, `.local/lib`, `.local/share` |
| `deploy.py` | Keeps `$HOME` and `home/` in step (below) |
| `backgrounds/` | Wallpaper engine sources, native Qt plugins and their validation |
| `native/` | The mouse-release Hyprland plugin and its test harness |
| `system/` | Patches to Thunar (custom folder icons, dialog styling) and their build script |
| `tests/` | Python, QML and Lua tests (fake Hyprland, fake D-Bus services) |
| `docs/` | Notes on the dock's conversation bubbles and on launcher keywords; `docs/images/` holds the pictures in this README |

## How it is deployed

The repository is the source of truth and `home/` mirrors `$HOME`. `deploy.py` (installed as `goose-deploy`)
moves changes across:

- `goose-deploy status` shows drift (files edited live, outside git), pending files (repo ahead) and new live files;
  `goose-deploy diff [PATH]` shows the differences.
- `goose-deploy deploy` is a dry run that also says what it would restart; `--apply` writes only pending files and
  never overwrites drifted ones.
- **Preflight.** Before the shell is restarted or reloaded, every QML file is compiled in a throwaway Quickshell (a
  private Xvfb and runtime directory, no session bus, no Wayland). A file that does not compile leaves the running
  shell alone and is reported with its cause.
- **Restart or reload, as needed.** New QML types and kit changes need a real restart (hot reload does not see
  them); content-only changes get a reload. A restart waits while dictation, a recording or a live talk is running.
  The shell is killed by pid and started again through Hyprland, then checked until it answers on IPC. Resident
  apps (notifications, viewer, launcher) are restarted the same way after their files or the kit change.

## Requirements, roughly

Arch Linux, Hyprland with its Lua config, Quickshell, uwsm, PipeWire, Python 3 (mostly standard library; some
modules use PyGObject, vobject, numpy and Pillow), and Qt 6 for the native plugins. Compiled binaries (`*.so`)
are not committed; each has a build script next to its sources.

## Licence

The GoOSe code is under the MIT licence: see `LICENSE`. Icons, patches and data from other projects keep their
own licences, listed with their paths in `THIRD_PARTY_NOTICES.md`.
