# Captured mouse release

This local Hyprland plugin gives Super+Escape an actual pointer-constraint query
and keeps the captured source from regaining pointer focus until an explicit
return. It supports captured games and other captured applications; an ordinary
window, or an uncaptured fullscreen game, is not a release target.

`home/.config/hypr/desktop-controls.lua` registers the deployed shared library on
every config parse; Hyprland loads it after parsing and retains it across reloads.
The Lua action validates the focused capture owner,
starts native isolation, and launches the small Quickshell controller with the
source address and output name. The controller remains mapped with an empty
input mask after another application takes keyboard focus.

The native helper temporarily owns the source window's `no_focus` SET_PROP slot,
clears its seat pointer and keyboard focus, and deactivates its active pointer
constraint. Held mouse buttons receive their releases before pointer focus
leaves the source. Public pointer-focus and mouse-motion listeners prevent the source
from reclaiming pointer focus or activating a new constraint. A press on the
visible source uses Hyprland's window and layer input hit tests to resume before
normal button delivery. Resume, source close, controller close, startup timeout
and plugin unload restore the owned property and cursor override. Existing
controllers are rejected at startup so an old closing popup cannot own a new
release session.

Hyprland's native focus-to-none path (still in 0.57.0) can leave an X11 source
genuinely focused in Xwayland. For a validated X11 source, the helper also clears focus
through the original `CXWM::activateSurface(nullptr, false)` function after
native focus is empty. The official plugin lookup resolves its unique exact
mangled and demangled signatures once, after the ABI check; the pinned GCC
member-function ABI is verified. No function is hooked or patched. Clearing
XWM's own cache lets ordinary explicit source focus restore X11 focus correctly.

The controller hands off keyboard focus after verifying native release. It
does not call `acquire()`, so Super+Escape leaves the pointer in place. The
`acquire()` API remains available for callers that explicitly want to warp to
the mapped owned controller's center and force a pointer-focus refresh. It
requires exact controller keyboard focus and rejects session lock, drag-and-drop,
seat grabs and another exclusive layer.

If Resume is requested during the controller's initial exclusive phase, source
eligibility is restored immediately and focus is deferred until that controller
unmaps. One owned callback runs after exclusivity is removed. Cancellation,
source close, unload and a bounded controller-close timeout discard stale work.

The plugin does not hook binary functions or poll the compositor. It uses the
installed C++ headers and therefore has the same version sensitivity as other
Hyprland plugins. The checked build is Hyprland 0.57.2, commit
`11cbc6c577b84ffb1edf4df3fc5b6128c3ae6947`, GCC 16.2.1 and Lua 5.5. Compile-time
header checks and the runtime Hyprland ABI hash reject a mismatched build.
After a Hyprland upgrade the plugin fails to load until it is rebuilt, and
Super+Escape does nothing, with only an `API version mismatch` line in the
Hyprland log. `build.py` rebuilds it against the installed headers.

The linker marks the module `NODELETE` because the compositor can retain copied
callback code until its current event-loop batch completes. Weak lifetime tokens
guard the helper object; unload still removes listeners, timers, Lua functions
and owned release state. The library's code stays mapped until Hyprland exits,
so `dlopen` of the same path returns that mapping, even after a failed load and
with a correct file on disk, and a config reload does not retry. A running
compositor therefore loads a rebuilt binary from a different path (a copy under
`$XDG_RUNTIME_DIR`); otherwise the new file loads at the next start.

## Pin

`PIN.json` is the only place that names the Hyprland build the source is
reviewed for (`version`, `tag`, `commit`). `build.py` refuses to build unless
`pkg-config --modversion hyprland` equals it (exit 2, as for a GCC or Lua
mismatch), and passes the tag and commit to the compiler, where `static_assert`s
compare them with the headers' `GIT_TAG` and `GIT_COMMIT_HASH`. `--pin PATH`
builds against another pin file.

The commit alone does not say a binary fits: Hyprland's plugin ABI hash also
covers the minor versions of aquamarine, hyprutils, hyprgraphics, hyprcursor and
hyprlang, which can move without a new Hyprland commit. `build.py` computes the
hash from the installed `version.h` exactly as `__hyprland_api_get_client_hash`
does, and the plugin keeps it as the string `goose-abi:<hash>`. A deployed
plugin is in sync when its bytes contain the marker computed from the installed
headers; one built before the marker existed reads as drift.

## Build and validate

Build from the repository root:

```sh
python native/mouse-release/build.py
python native/mouse-release/validation/verify.py \
  --plugin home/.local/lib/xhr1s-mouse-release/hyprland-mouse-release.so --tree . --result /tmp/verify.json
goose-deploy deploy --apply --only .local/lib/xhr1s-mouse-release/hyprland-mouse-release.so --no-restart
```

The build script never loads the library. Its default output is the tracked
`home/.local/lib/xhr1s-mouse-release/hyprland-mouse-release.so`; `--output PATH`
can produce a separate artifact.

`validation/verify.py` runs the tracked isolated suite against a build: eight
tests, 30 cases, each in a private bwrap sandbox with a nested Hyprland, a
tinywl parent compositor and no host input or DRM card (`launch.py` and the
guards in `session.py` keep it that way). `late-load.py` starts a session
without the plugin and loads it with `hyprctl plugin load` from an unconfigured
path, as a running desktop does after a rebuild, then runs a full capture, begin,
resume lifecycle. The fixtures are copied to
`~/.cache/goose-desktop/mouse-release-verify/<hyprland commit>/`, and the
production `mouse-escape.lua`, popup `shell.qml`, `GooseStyle.js` and
`desktop-mouse-release` come from `--tree`. wlroots 0.20 and libliftoff come from
`pacman -Sp` URLs, signature-checked against the pacman keyring and cached in
`~/.cache/goose-desktop/mouse-release-fixtures/`; nothing needs root. Tests run
one at a time and a failed test is retried once (recorded as `retried`). The
result JSON is `ok` only when every test passed for this exact plugin file and
all 30 cases ran. Exit 0 ok, 1 tests failed, 2 the harness could not be
prepared. `--prepare-only` stops after preparing the fixtures and needs no
plugin.

Every session has exactly one monitor, `fixture-headless`. Hyprland 0.57.1's
nested wayland backend also brings up its own output (`WAYLAND-1`); `session.py`
removes every other output and waits until the list is exactly
`[fixture-headless]` and focused (a backend that brings up nothing, as on 0.57.0,
passes at once). When that cannot be reached the test fails with a message
starting `HARNESS:`, so an upgrade that changes output handling fails loudly
rather than as many confusing test failures.

The Lua namespace is `hl.plugin.goose_mouse`:

| Function | Result |
| --- | --- |
| `capture()` | `{constrained, locked, window}` for the focused active constraint |
| `state()` | `{released, source, blocked, controller, controller_focused}` for this release session |
| `begin(address)` | Boolean; requires the focused actual capture owner and no active controller |
| `acquire()` | Boolean; acquires pointer focus for the mapped owned keyboard-focused controller |
| `resume()` | Boolean; restores eligibility and focuses the source |
| `cancel()` | Boolean; restores eligibility without focusing the source |

Resume and cancellation emit the respective `custom` socket events
`goose-mouse-release-resumed` and `goose-mouse-release-cancelled`. The controller
uses these acknowledgements to exit. The property restore preserves different
explicit changes made while release was active, and removes only this helper's
optional priority slot when no prior explicit value existed.

This provides desktop capture release, not per-client X11 input security.
Xwayland apps share a Wayland client. An X11 app that keeps selecting root raw
events after genuine FocusOut can still observe motion when another Xwayland
window receives pointer focus. Source hover is filtered, and cooperative apps
can release their internal X grab on FocusOut; isolated evidence distinguishes
these behaviors.

The repository's capture-gating, pointer-policy and wrapper checks run without
desktop interaction:

```sh
lua tests/test-mouse-release-capture.lua home/.config/hypr/mouse-escape.lua
lua tests/test-mouse-release-pointer.lua home/.config/hypr/mouse-escape.lua
python tests/test_mouse_release_wrapper.py
```

The 30-case suite is `validation/`.
