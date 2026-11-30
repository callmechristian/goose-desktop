# Shared GIF scene (Goose.Gif)

`bash gif_native/build.sh` builds `gif_native/Goose/Gif/libgoosegifplugin.so`
the same way as the ASCII plugin (reproducible, hardened, renamed into place;
see `native/README.md` and `native/qt-plugin.sh`). Install it with
`python3 install.py --only native`, which packages it as `Goose/Gif` under the
installed QML import root that `desktop-background-start` puts on
`QML_IMPORT_PATH`. `qml/GifScene.qml` loads the module only for GIF selections,
so static and ASCII posters still work if it is unavailable.

`SharedGifFrame` is a `QQuickItem`. A process-wide registry keyed by prepared
GIF path and scene key holds one decoder (`QImageReader`) and one current
`QImage` for all viewers of a Flow scene. Each output uploads that image into
its own Qt Quick window texture and displays its crop of the common virtual
canvas. The shell supplies the same scene clock and key to each Flow member.
Frames are converted to premultiplied RGBA once when published, not per window.

Playback:

- A viewer with motion shows the frame its clock selects. A paused viewer
  keeps the frame it shows, also while another viewer of the same scene plays
  on: a Flow member on a covered output stops changing (no texture uploads),
  and it takes the current frame again when it resumes.
- GIF frames are composited from the previous ones, so reaching frame N means
  reading frames 0..N: a seek back rewinds, a seek ahead reads through. (QMovie
  with `CacheNone`, used before, could do neither: resuming past frame 1 put
  the GIF into its error state.) Reading runs on the GUI thread in slices of
  about 12 ms, each continued from the event loop, and the current frame stays
  on screen until the wanted one is reached. Reading all 238 frames of a
  960x540 GIF takes 0.6–1.1 s on this desk; before, a resume at the last frame
  froze the whole wallpaper process (both outputs, ripples, Hyprland events)
  for that long, and now no call blocks for more than about 30 ms.
- A pause keeps the decoder for 30 s, so a resume after a short pause (a
  window un-maximized, a workspace switched back) reads only the frames that
  are due. It is released when nothing has played for 30 s, or at once when the
  held frame is one of the first 8 (reading back to it is cheap).
  `GOOSE_GIF_DECODER_HOLD_MS` changes the 30 s for tests.

Lifetime: viewers hold their entry by `shared_ptr` and the registry holds weak
references, so an entry lives exactly as long as a viewer or a running
operation uses it, and the last viewer frees decoder and image. Entry
operations never emit signals: a viewer publishes the entry's state to its own
properties at the end of its own setter (all fields first, then the signals,
stopping if a handler destroyed it), and other viewers of the entry get a
queued, coalesced sync bound to their lifetime. No QML runs while an entry is
being changed, a destructor emits nothing, and the registry is never torn down
at exit.

The decoder accepts local GIF files at most 128 MiB, 960 × 540 pixels, and 238
frames. These match the prepared importer bounds. Missing or unsupported media
reports an error and the wallpaper keeps its poster. The importer's total
duration is used when available; older GIFs fall back to 100 ms per frame. The
importer resamples to nearly uniform 90–100 ms frames, so the shared frame
index remains consistent across outputs. `decodedFrames` counts frames
published since the entry was created.

Checks:

- `python3 qml/validation/run.py` tests two Flow viewers, shared decode count,
  pause/resume and held frame.
- `qml/validation/fallback.qml` can run offscreen without native import paths
  to test static poster fallback.
- `python3 gif_native/playback_check.py` runs `gif_native/smoke.qml` (a shared
  paused decode, a shared frame step and the decoder release, on `smoke.gif`)
  and then the playback rules above on a generated 960 × 540, 238-frame GIF: a
  resume at frame 237 returns in about 13 ms and reaches the frame in slices
  (largest event-loop gap about 30 ms), a short pause resumes reading one
  frame, the decoder goes after the hold, and a paused Flow member keeps its
  frame. Both run under Qt's `qml` runtime, offscreen, with a private runtime
  directory and session bus.
- `python3 gif_native/benchmark.py` generates a 960 × 540, 120-frame GIF and
  checks shared decode, memory, pause release, and two joined crops, in a
  throwaway Quickshell on a private session bus and runtime directory. With
  this decoder: 121 frames published for two viewers over 12.14 s, 0.6–0.7 CPU
  seconds, about 100 MiB peak RSS, one 2.07 MiB image retained after pause
  (offscreen software rendering; the synthetic input is easy to decode).
- `python3 native/stress/run.py` (and `--asan`) churns GIF viewers across two
  windows: source and scene switches, missing, truncated and non-GIF sources,
  pause/resume, clock seeks and destruction.
