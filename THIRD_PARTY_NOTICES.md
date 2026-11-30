# Third-party notices

The GoOSe desktop code in this repository is under the MIT licence in `LICENSE`. The pieces below come
from other projects and keep their own licences. Their notices stay in the files or folders named here.

| Piece | Licence | Where | Notes |
|---|---|---|---|
| [Lucide](https://github.com/lucide-icons/lucide) icons, release 1.48.0 (commit `f53e5bf`) | ISC (Lucide), with the retained MIT notice for Feather | `home/.local/lib/goose-style/icons/lucide/` (with its `LICENSE`), `home/.config/quickshell/icons/lucide/LICENSE`, `home/.local/lib/goose-notes/LICENSE-lucide`, `home/.local/lib/goose-settings/LICENSE-lucide` | The upstream SVGs are unmodified. Their path data is also embedded in the generated `GooseIconData.js`, `LucideIcons.js` and `lucide-map.json` files under `home/.local/lib/goose-style/` (and their copies), and in the `goose-*-symbolic.svg` icons under `home/.local/lib/goose-notes/icons/`. |
| Icons adapted from [Arcticons](https://github.com/Arcticons-Team/Arcticons) (commit `8866512`) | CC BY-SA 4.0 | `home/.local/lib/goose-style/icons/arcticons/`, attributed in its `NOTICE.md`; listed in `home/.local/lib/goose-style/icons-source/app-icons.json` | The adaptations are under the same licence. Some of these icons show brand marks (WhatsApp, Steam, Warframe, Bitwarden, Google Gemini, Blender, VLC, Okular). The marks are trademarks of their owners, and using them here does not imply any endorsement. |
| Patches to [Thunar](https://gitlab.xfce.org/xfce/thunar) 4.20.10 | GPL-2.0-or-later, the licence of Thunar | `system/thunar-custom-folder/*.patch` | Applied to the official Thunar release tarball by `system/thunar-custom-folder/build.sh`. |
| tinywl, the reference compositor of [wlroots](https://gitlab.freedesktop.org/wlroots/wlroots) | MIT (wlroots) | `native/mouse-release/validation/tinywl.c` | Adapted for the plugin's test harness. The wlroots copyright and permission notice is at the top of the file. |
| Wayland protocol definitions: `virtual-keyboard-unstable-v1`, `wlr-virtual-pointer-unstable-v1` | MIT-style, as stated in each file | `native/mouse-release/validation/protocols/` | Unmodified, with their copyright blocks. |
| World map outlines from [Natural Earth](https://www.naturalearthdata.com) 110m admin-0 countries, via the [world-atlas](https://github.com/topojson/world-atlas) 2.0.2 package | Natural Earth: public domain. world-atlas: ISC | `home/.local/lib/goose-contacts/world_map.json`, built by `home/.local/lib/goose-contacts/tools/build_world_map.py` | The file records its source and licence. |

Programs that GoOSe calls at runtime (Hyprland, Quickshell, Qt, GTK, PipeWire, Chromium, KDE Connect,
file-roller, gpu-screen-recorder and others) are not part of this repository and are not
redistributed here.
