# Wallpaper shell

`shell.qml` owns one background-layer `PanelWindow` per connected output and
hosts a `WallpaperOutput` in each. `WallpaperController.qml` holds what the
outputs share: the settings, one Hyprland snapshot, the runtime helper's lock,
display and power state, the idle hold, and the scene clocks.

Each output resolves its current regular workspace to a Flow group, workspace
override, or default descriptor. A temporary Show Desktop workspace uses the
remembered regular workspace selection. Flow groups use one logical monitor
canvas, shared scene time, and global pointer positions; each output clips its
own portion.

## When an output animates

An output animates when its wallpaper can be seen. Keyboard focus never pauses
it. It pauses while

- its active workspace, or the special workspace open on it, shows a
  fullscreen or maximized window (Hyprland modes 2, 1 or 3) or a window that
  covers its whole work area, the monitor less the bars it reserves, within
  2 px (a borderless game, a floating window sized to the screen); a pinned
  window counts on its own output,
- its display is off, or it is the laptop panel (eDP, LVDS, DSI) and the lid is
  closed (docked with the lid shut, the panel stays enabled),
- the session is locked.

Two holds keep power down where nobody is watching: battery power, and ten
minutes without input (`idleTimeoutSeconds`; an idle inhibitor, such as video
playback or a game that asks, counts as input). The runtime helper reports the
lock, display power, the lid and the power source. Until its first sample they
are unknown, and only positive evidence pauses: a lock the helper could not
determine, a failed or timed-out compositor query, and power it cannot name
(`power-unknown`, `power-conflict`, `power-unavailable`) pause nothing.

Tiled and floating windows that leave gaps or edges of the wallpaper in view
never pause it. Settings can still hold a visible output: animation mode
`off`, mode `empty` with windows on the workspace, the per-workspace motion
switch (`paused_workspaces`), the desktop's Motion setting (`reduced` or `off`,
or `GOOSE_REDUCE_MOTION=1`), or a still source.

A Flow group's clock runs while any member shows the scene. A covered member
keeps its last frame; a setting that holds a visible member holds the whole
group, so the crops never drift apart in view.

`BackgroundPolicy.js` makes these decisions with pure functions over
`hyprctl -j` shaped input (`outputView`, `outputReasons`, `flowMotion`,
`pauseReasons`, `parseRuntime`). Quickshell creates a workspace it first meets
by name (a window or event that arrives before Hyprland's workspace reply, as
at login) with the placeholder ID -1 until its next workspaces reply repairs
it; meanwhile `workspaceRef` takes Hyprland's own reply for the same workspace,
or the ID a regular workspace's name spells, so the output still finds its
own wallpaper.

## Events, not polling

Workspace, focus (monitor and window), window, fullscreen, special-workspace
and monitor events schedule one Hyprland refresh 60 ms later (coalescing
bursts) and a settle refresh after 600 ms. Neither timer runs between events.
Hyprland has no event for a window resizing itself, so a game that grows to
fill its output after it opened is seen at the next focus or mode change. The
runtime helper samples every 3 s, and only while some output would animate
but for its states (so it sees a lock, a dark display, a closed lid or battery
power end); it exits with the wallpaper (parent-death signal), so a SIGKILLed
wallpaper never leaves one behind.

## Frames

One single-shot scene timer serves every scene. It is armed for the earliest
due frame and stopped when nothing animates, so a fully paused desktop runs no
timer. A paused scene keeps its time and its frame; on resume it continues
from the frame it showed, without catching up wall time. A paused ASCII scene
(`live` false) ignores clock, cursor and impulse changes, cancels a pending
clock-driven frame, and still redraws when its source, grade or geometry
changes, so a wallpaper saved for a paused workspace shows at once. GIF scenes
hold their frame and release the shared decoder.

An ASCII scene paints once the binding update that asked for a frame has
finished (`Qt.callLater`), never in its middle: a workspace switch changes
source, grade, interaction and clock one by one, and the Loader creates a new
scene while its host's properties are still updating. Every request of one
update makes one frame, from the inputs as they end up, so switching from a
still to an ASCII scene draws one frame with its real time and canvas.

`WallpaperView.qml` keeps a poster below a GIF or ASCII scene. Scenes load by
URL with item-owned bindings (no `Binding` elements), so a missing native
module leaves the poster in place. A sparse scene (Ember Drift, Starfield)
draws over a built-in still from `stillsDir` in place of the wallpaper's
poster, with no flat backdrop of its own (`Engine.backdropStill`), so it reads
as a background whatever poster the wallpaper carries; the picker links
`AsciiScene.qml` and `AsciiEngine.js` from here and previews the same. `AsciiScene.qml` and `AsciiEngine.js`
create deterministic cells from source, shared Flow clock, grade, and bounded
interaction events; the production renderer is the native `Goose.Ascii` glyph
atlas. `RasterRipple.qml` adds bounded click ripples and bursts to still
images and GIFs.

The input region is empty by default. It becomes active only on an eligible
scene whose descriptor explicitly selects desktop input and a supported click
or drag effect. The cursor helper samples Hyprland position no more than eight
times per second, only while an eligible cursor reaction is visible.

## Checks

```sh
python3 -m unittest test_backgroundctl test_background_runtime test_frame_scheduler \
    test_visibility_policy test_wallpaper_outputs      # from backgrounds/
node qml/validation/test_visibility_policy.cjs          # pure policy, live fixtures
node qml/validation/test_engine_v3.cjs                  # scene engine
python3 qml/validation/outputs_check.py OUT_DIR         # end to end, renders to OUT_DIR
python3 qml/validation/compile_check.py                 # compiles the installed QML, shell.qml too
python3 qml/validation/run.py [LOG]                     # older isolated QML checks
```

Every QML check runs in `validation/sandbox.py`: a private runtime directory
and a private session bus with no service directories (nothing on it can be
activated, nothing reaches the desktop's bus), a private Xvfb from :200 up
when it renders, and each process it starts in its own process group, killed
with its children at the end. Checks stage their QML in a temporary directory;
nothing in the repo is written.

`outputs_check.py` runs the production controller and outputs (through
`validation/outputs_shell.qml`) against `validation/fake_hyprland.py`: a login
race that gives Quickshell placeholder workspace IDs, focus changes,
fullscreen and maximized windows, windows covering an output, special
workspaces, dark displays, locking, battery power and uncertain helper
samples, Flow groups, a scene saved for a held workspace, a still-to-ASCII
switch, a workspace first met through a window, an unplugged monitor, and the
helper exiting when the wallpaper is SIGKILLed, with frame counts and renders.
The production `shell.qml` (a layer-shell `PanelWindow` per screen, Variants
over `Quickshell.screens`, `Hyprland.monitorFor`) cannot run on X11, so that
host is only compile-checked: `compile_check.py` compiles every installed file
with goose-deploy's preflight (goose-deploy itself preflights only the desktop
shell and the agent UI, not the wallpaper).

Inspect a running instance with its exact config path and pid (see the repo
README), never with `--path`:

```sh
quickshell ipc --pid PID call background status
```

Status reports per-output source, workspace, pause reasons, the frame on
screen (scene and time), frame counts and the scene schedule, the idle hold
and the runtime helper's last sample, without pointer coordinates or frame
contents.
