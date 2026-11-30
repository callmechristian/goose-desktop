# Native ASCII grid renderer (Goose.Ascii)

`bash build.sh` builds `Goose/Ascii/libgooseasciiplugin.so` (and
`../gif_native/build.sh` the GIF plugin) with Qt 6's own `moc`, `rcc` and
`qsb` (`/usr/lib/qt6`; `/usr/bin/rcc` is Qt 5's). Both share `qt-plugin.sh`:

- **Reproducible.** Fixed locale, time zone and resource timestamps, build
  paths mapped out of debug info: the same sources and toolchain give a
  byte-identical library from any checkout (compare `sha256sum`).
- **Debuggable and hardened.** Frame pointers and line tables (a crash report
  can walk through and name plugin frames), hidden visibility (no PLT calls
  inside the plugin), full RELRO, fortify and libstdc++ assertions.
- **Safe while a wallpaper runs.** The library is linked in a temporary
  directory and renamed into place only when it changed. Never copy a plugin
  over a loaded one: an in-place rewrite drops the running process's relocated
  pages and its next call into the plugin segfaults. Install with
  `python3 ../install.py --only native` (into the repo mirror), then deploy
  with goose-deploy and restart the wallpaper.

Set `QML_IMPORT_PATH` to the `native/` directory (or install `Goose/Ascii/`
under an existing Qt QML import path; `desktop-background-start` puts
`~/.config/xhr1s-backgrounds/native` first). From `qml/AsciiScene.qml`:

```qml
import Goose.Ascii 1.0 as Native

Item {
    clip: true
    Native.AsciiNativeGrid {
        x: cells.originX - outputX
        y: cells.originY - outputY
        width: columns * cellWidth
        height: rows * cellHeight
        columns: cells.metrics.cols
        rows: cells.metrics.rows
        fontPx: cells.metrics.fontPx
        glow: grade.glow || 0
        frame: cells.frame
        offsets: cells.offsets
        colors: cells.palette
    }
}
```

Each cell uses two UTF-16 code units in row-major order: an ASCII glyph (space
is transparent), then U+E000 plus a palette index 0–255. `colors` accepts a
QML array of CSS color strings (`#rgb`, `#rrggbb`, names, `rgb()`/`rgba()`) or
Qt colors. `palette` is its old name, kept until every `AsciiScene.qml` sets
`colors`: it shadows Qt Quick's `Item.palette` (virtual since Qt 6.10), which
plain Qt runtimes report as `Member palette ... overrides a member of the base
object` (Quickshell filters that message). `offsets` is optional; when present, it has two code units per cell,
each U+E000 + 128 + a signed integer pixel displacement (-128..127) for x and y.
The item width/height define cell spacing. A clipped parent provides the output
crop for Flow. Out-of-range glyphs, palette codes and too-short frames draw
nothing rather than overrun.

`builtFrames`, `lastBuildMs` and `drawnCells` are diagnostics with one notify
signal, `statsChanged`, emitted once per built frame (bind them where they are
read, not into state that other bindings depend on).

## Threading and lifetime

Every property lives on the GUI thread, and so does all parsing: `setColors`
parses the colors once per change, and the glyph atlas (coverage in red, a
blurred halo in green, so glow costs one texture sample) is drawn there once per
font size and shared by every grid, first when QML has set the item's
properties (`componentComplete`), so a grid never draws an atlas for the
default size it does not use. `updatePaintNode` runs on each
window's render thread while the GUI thread is blocked in the sync; it only
reads those members, builds one indexed triangle batch and uploads the shared
atlas image into that window's own texture. Build statistics go back to the GUI
thread through a queued call bound to the item, which Qt drops if the item is
destroyed first. Nodes own their geometry, material and texture, so window and
item teardown free them on the right render thread. A paused scene gets no
property changes, so nothing is rebuilt and the plugin costs nothing.

## Checks

```sh
bash benchmark.sh                                   # frame build p95 for 170x55 + 130x42 grids, offscreen
python3 stress/run.py --out /tmp/wallpaper-stress   # must not crash (see below)
python3 stress/run.py --out /tmp/wallpaper-stress --asan
python3 stress/idle.py                              # CPU of the real WallpaperView, paused vs animating
```

`stress/run.py` runs `stress/stress.qml` through uishot.py (`fixture --gpu
--strict`): a throwaway Quickshell under a private Xvfb, runtime directory and
session bus, RHI/OpenGL with the threaded render loop (one render thread per
window). For 25 s it switches scenes (ASCII presets, 3D, GIFs, missing and
truncated GIFs, none), pauses and resumes, jumps the clock back and far ahead,
resizes items and windows, feeds garbage frames, palettes and offsets, creates
and destroys grids, GIF viewers and Flow wallpaper pairs, and destroys and
recreates a second window with live nodes. It passes when the process
survives, logs no QML warning, prints `STRESS PASS` and saves a final frame
(960x600: a paused Flow pair, a known grid pattern and GIF viewers resumed at
frame 12). Its private bus lives directly under /tmp, whatever TMPDIR says (a
unix socket path stops at 107 bytes).
`--asan` builds both plugins with ASan and UBSan into a temporary directory and
runs the plugin part under Qt's `qml` runtime (Quickshell links jemalloc, which
cannot run under a preloaded ASan). `--modules DIR` compares another build,
`--surface DIR` another revision of `qml/`.

Offscreen (`benchmark.sh`) Qt uses its software scene graph: frames are built
but the custom material is not drawn, so it measures the plugin's CPU work. On
this desk (2026-10-03): 0.33–0.38 ms p95 for 170x55 and 0.21–0.25 ms for
130x42 per frame.
`stress/idle.py` renders on llvmpipe, so its animating figure is mostly
software rasterization that the GPU does at home; read its thread breakdown.
