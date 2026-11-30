# GoOSe desktop backgrounds

This source tree contains the user-owned Quickshell wallpaper, Settings picker,
importer, runtime helpers, and tests. Config and
prepared assets stay local under `~/.config/xhr1s-backgrounds` and
`~/.local/share/xhr1s-backgrounds`.

## Choices

Version 3 stores one default wallpaper, optional overrides for regular
workspace IDs, and Flow groups. A Flow group connects selected workspaces to
distinct output slots and shows crops of one scene on their monitors. Sources
include still images, prepared GIFs, original ASCII scenes, prepared `.asciiwall`
loops, built-in 3D objects, and imported OBJ/STL/embedded GLTF/GLB meshes
rendered as ASCII. Each wallpaper has a color grade and interaction settings.
New ASCII selections use the GoOSe theme palette and an identity grade; their
interaction is off until enabled for that selection.
The original Plasma preset has 15 pattern families and saved palette, ASCII
character set, motion rate, coverage, scale, complexity, distortion, and pattern
contrast controls. Generated scenes also have a frame interval from 84 to
60,000 ms, an independent ASCII grid resolution, and 8–48 px glyph size.
The picker shows source-specific controls for each type. Plasma Reset and
Randomize change its preview until Apply. Image/GIF, imported loop, 3D, and still sections show
only controls supported by those sources.
Selecting a different source starts with a neutral grade and interaction off;
editing the same saved source keeps its grade and interaction.
For 3D objects, saved yaw, tilt, and roll set the base pose. Auto-spin can use
X, Y, Z, or a diagonal axis; signed spin speed reverses direction and zero
holds a still pose. Existing 3D selections default to their original Y axis.
Passive cursor reactions use bounded compositor position queries. Click and
drag reactions require explicit per-wallpaper desktop input and act only where
the background layer is exposed.

Open **Settings → Backgrounds** or run `desktop-background-picker`. The picker
previews scenes and click/drag effects without changing desktop input. CLI
examples:

```sh
desktop-background --workspace 2 ascii preset character-rain
desktop-background --workspace 1 ascii-options --preset plasma pattern interference palette goose charset dense speed 1 scale 1.2 complexity 4 distortion 0.4 contrast 1.1
desktop-background --workspace 1 ascii-options frame_interval_ms 60000 motion_rate 1 density 0.001 font_px 24 resolution high
desktop-background --workspace 1 interval source
desktop-background --workspace 1 ascii-options pattern ripple scale 0.9
desktop-background --workspace 3 ascii builtin torus
desktop-background --workspace 3 model yaw_deg 25
desktop-background --workspace 3 model spin_axis xz
desktop-background --workspace 3 model spin_deg_s -12
desktop-background --workspace 3 model-options spin_axis xz spin_deg_s -12 yaw_deg 25
desktop-background --workspace 3 model-options palette goose font_px 28 resolution 120x60 frame_interval_ms 1000
desktop-background --workspace 3 model light_x -0.5
desktop-background --workspace 3 grade highlight '#EEEAE4'
desktop-background --workspace 3 interaction cursor tilt
desktop-background flow create orbit --workspaces 3,4 --outputs HDMI-A-1,eDP-1 --model-builtin torus
desktop-background --flow orbit grade exposure 0.3
desktop-background --flow orbit interaction click ripple
desktop-background --workspace 5 preset ember
desktop-background --workspace 5 interaction click burst
desktop-background mode visible
desktop-background --workspace 2 motion toggle
desktop-background workspace reset 2
desktop-background flow remove orbit
desktop-background status --json
```

Existing `preset aurora|ember`, `import PATH`, and `mode empty|visible|off`
commands still edit the default or global animation policy. Add `--workspace N`
or `--flow ID` before `preset`, `import`, `ascii`, `ascii-options`, `model`, `grade`, or
`interaction` to target that wallpaper. `ascii-options --preset NAME` selects
and configures a preset in one write; without `--preset`, it edits the target's
current ASCII preset. `model FIELD VALUE` sets one 3D yaw,
tilt, roll, spin axis and signed speed, zoom, light direction, or glyph ramp
control. `model-options` saves several 3D controls in one validated write;
`model-options --builtin torus` selects the object and its controls together.
`resolution` accepts `auto`, `low`, `high`, or `COLSxROWS` within the source's
bounded cell budget. `font_px` changes glyph size without changing the grid.
`density` is normalized 0–1 in the CLI and displayed as 0–100% Coverage in
Settings. `motion_rate` is 0–4× for generated scenes; legacy `speed` remains
an alias. `frame_interval_ms` is the base update interval; `interval source`
restores the generated 100 ms default or original GIF/ASCII-loop timing. GIF
and ASCII-loop interval overrides step one source frame at a time, including
one frame per minute.
`mode visible` animates every screen whose wallpaper can be seen; which screen
has keyboard focus plays no part. A screen pauses under a fullscreen or
maximized window, or a window covering its whole work area (the screen minus
its bar, within 2 px: a borderless game, a floating window sized to the screen),
while its display is off or, for the laptop panel, its lid is closed, and while
the session is locked. On battery power, and after 10 minutes without input
(video playback and games that inhibit idle count as input), every screen
holds its frame. A sample the runtime helper could not complete never pauses.
`--workspace N motion toggle|on|off` saves a workspace-specific animation
allowance without replacing its wallpaper or changing the global mode. The
bottom bar's Desktop Tools menu targets the current workspace on that monitor.
Pausing a visible Flow member holds the shared group clock. Still images and GIFs
support desktop click ripples or bursts; cursor and drag effects require an
ASCII scene. A successful write migrates version 1 or 2 config to version
3, validates it, writes atomically, and saves a last-good copy. Migrated v2
scenes keep their previous glyph sizing until grid or font is edited. Invalid files
and oversized imports leave the previous selection in place.

The importer uses Pillow in an isolated runtime virtual environment; playback
uses Qt. Model and text-loop imports run in bounded local workers. No cloud
service is used.

Sparse scenes draw over a built-in still instead of a flat backdrop: Ember
Drift over the GoOSe Ember landscape, Starfield over the dark aurora
(`backdropStill` in `qml/AsciiEngine.js`); the picker's previews do the same.

The production renderer batches glyphs in a native Qt Quick scene graph item.
Grade lookup tables and normalized 3D mesh vertices are cached in the scene
engine. A paused output retains its frame without regenerating cells when
another output's scene clock advances. The terminal-renderer idea remains a possible simple preview for a
fixed loop; it has no measured performance benefit for the installed wallpaper.

## Install and deploy

`backgrounds/` is the source. The wallpaper, the picker, the plugins and the
helpers reach the desktop through the goose-desktop repo's `home/` mirror and
`goose-deploy`, like every other desktop file:

```sh
bash native/build.sh && bash gif_native/build.sh   # reproducible, see native/README.md
python3 install.py --dry-run && python3 install.py  # writes ~/src/goose-desktop/home only
git -C ~/src/goose-desktop add backgrounds home/.config/xhr1s-backgrounds \
    home/.local/share/xhr1s-backgrounds home/.local/bin/desktop-background-start \
    home/.local/bin/desktop-background-picker && git -C ~/src/goose-desktop commit
goose-deploy deploy --apply
~/.local/bin/desktop-background-start --replace    # after plugin or QML changes
~/.local/bin/desktop-background-start --status     # the new pid
```

Add only these paths: other work in the tree (and stray files) stays out of
the wallpaper's commit. The restart runs from any terminal or agent shell:
outside the session's own start it asks Hyprland to run
`uwsm app -- ~/.local/bin/desktop-background-start --here --replace` (the
autostart's line), waits for the new wallpaper and prints
`replaced pid A with pid B`. The same through Hyprland directly, for scripts:

```sh
hyprctl eval 'local r = hl.dispatch(hl.dsp.exec_cmd("uwsm app -- /home/xhr1s/.local/bin/desktop-background-start --replace")); assert(type(r) == "table" and r.ok == true)'
```

The hand-off exists because `uwsm app` makes its scope around the calling
process: started in place from a terminal or an agent's shell, Quickshell would
stay that caller's child, the command would never return, and closing the
terminal (or the agent's command timeout) would end the wallpaper.

`install.py` installs four components (`--only qml,picker,native,share`):
`shell.qml` of the wallpaper and of the picker and every QML, JS and shader file
they reach (imports, type names, quoted file names; development and validation
files stay here), the `Goose.Ascii` and `Goose.Gif` plugins, and
`backgroundctl.py`, the runtime and cursor helpers and the posters under
`~/.local/share/xhr1s-backgrounds`. Links are installed as links (`GooseStyle.js`
and the picker's `style` point at the live kit). It writes atomically and only
what changed, never `config.json` (the user's choices), and keeps an edit made
directly in `home/` (uncommitted) unless `--force`; `--dry-run` shows the plan,
`--build` builds the plugins first (a dry run only says it would), `--prune`
drops files no longer installed. A target below a linked directory (the
picker's `style` links to the live kit) or where a directory stands is refused,
also with `--force`. The launch scripts (`~/.local/bin/desktop-background*`)
live in the mirror itself. `--live` writes `$HOME` directly; it bypasses
goose-deploy's record, so keep it for emergencies.

Never copy a plugin over the installed one (`cp`, `shutil.copy`, an editor):
the running wallpaper maps it, and rewriting a mapped `.so` in place drops the
process's relocated pages, so its next call into the plugin jumps to a
link-time address and it segfaults (the 2026-10-02 crashes jumped to `0x8306`,
the unrelocated `setGlow@plt` slot, right after a focus change set `glow`).
`build.sh`, `install.py` and goose-deploy all replace by rename, which leaves a
running process its old copy. A running wallpaper keeps its loaded plugins until
it restarts; its QML reloads on its own when the files change.

`desktop-background-start` starts the wallpaper unless it runs, so a second
start never makes a duplicate. It finds the wallpaper by its exact config file:
`quickshell list --all --json`, the command lines of this user's Quickshell
processes (also when an upgrade replaced the binary under a running one), and
the process it last turned into Quickshell (pid and start time recorded in its
start lock, so a start that comes while that exec is still filling in the
command line counts it too). Never through Quickshell's `--path` index or
`--no-duplicate` (that index has filed the wallpaper under the desktop shell's
path). Concurrent starts take turns on the lock. Hyprland's autostart runs it
through `uwsm app`, which gives the wallpaper a unit of its own; run from
anywhere else it hands the start to Hyprland the same way (see above), and
`--here` starts Quickshell in the calling process instead (debugging).

`--replace` stops a confirmed wallpaper only: the same process as found (start
time), and its command line names the config, or it holds the lock file of the
instance `quickshell list` names for the config (after a crash Quickshell
relaunches an instance as a bare `quickshell`), or the launcher started it. It
freezes that process (SIGSTOP), collects its helper processes (the motion
runtime, the cursor helper), kills it (SIGKILL: Quickshell's graceful exit can
crash in Qt's shortcut teardown and its crash handler would relaunch it), sends
the helpers SIGTERM and SIGKILLs the ones still running a second later. A pid
`quickshell list` reports that nothing confirms is left alone, and then no new
wallpaper is started (the message names the pid). It prints
`replaced pid A with pid B`; `--status` prints the pids. Nothing else is ever
signalled. It puts `~/.config/xhr1s-backgrounds/native` first on
`QML_IMPORT_PATH`.

## Verification

```sh
python3 -m unittest      # backgroundctl, runtime, scheduler, visibility policy, outputs end to end, install, launcher
node qml/validation/test_engine_v3.cjs
node qml/validation/test_visibility_policy.cjs
python3 qml/validation/outputs_check.py                             # production controller + outputs against a scripted Hyprland
python3 qml/validation/compile_check.py                             # every installed QML file compiles
python3 qml/validation/run.py                                       # isolated: private bus, writes nothing here
node picker/validation/test_picker_model.cjs
(cd picker/validation && python3 -m unittest test_picker_apply test_launcher && python3 check_picker_live.py)
python3 native/stress/run.py --out /tmp/wallpaper-stress            # plugins + WallpaperView, GPU path
python3 native/stress/run.py --out /tmp/wallpaper-stress --asan     # the plugins under ASan/UBSan
python3 native/stress/idle.py                                       # CPU paused vs animating
python3 gif_native/playback_check.py                                # GIF resume, seek and pause rules
/usr/lib/qt6/bin/qmllint -I /usr/lib/qt6/qml -I native -I gif_native qml/shell.qml qml/WallpaperView.qml picker/shell.qml
```

The QML harness runs offscreen without the live compositor. It checks
workspace and Flow selection, pause policy, invalid live config, poster
loading, and a changing GIF frame. The stress and idle checks run a throwaway
Quickshell under a private Xvfb, runtime directory and session bus; they never
touch the running wallpaper or desktop shell. Native build, threading and
performance notes are in `native/README.md`. The installed process reports
per-output source, workspace, Flow, pause reasons, grid status, and input
status through its IPC target, addressed by pid (never by `--path`):

```sh
pid=$(desktop-background-start --status | python3 -c 'import json,sys; print(json.load(sys.stdin)["pids"][0])')
quickshell ipc --pid "$pid" call background status
python3 measure_process.py --wallpaper 20 --children    # CPU, wakeups and RSS, read-only
```
