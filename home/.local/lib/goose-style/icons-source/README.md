# Shared GoOSe icons

The default icons use official Lucide outlines. The upstream release is **1.48.0**, pinned to immutable commit **f53e5bfff0f909f3f451933538744330650d3ce0**:
<https://github.com/lucide-icons/lucide/tree/f53e5bfff0f909f3f451933538744330650d3ce0>.

`../icons/lucide/` contains 261 unmodified upstream SVGs and the retained Lucide ISC/Feather MIT license. `original-manifest.json` preserves the former 61-icon manifest. `manifest.json` adds the reviewed SVG names and exact SHA-256 hashes; every original SVG/license hash remains unchanged. No upstream executable code, font or package is used.

The 2026-10-01 UI redesign added 43 icons for characters, voice and controls (for example `sparkles`, `drama`, `venetian-mask`, `chevrons-up-down`, `sliders-horizontal`, `audio-waveform`, `circle-play`). Two requested names do not exist at the pinned commit, so they are aliases of the closest upstream icon: `waves` → `waves-horizontal` and `smile` → `face-slightly-smiling`. Two Papirus names that previously fell back to `app-window`, `feather` and `timer-symbolic`, now resolve to the matching new glyphs; every other identifier resolves exactly as before.

The 2026-10-02 integration round added `inbox`, `hourglass`, `chart-column` and `brain` from the same pinned commit (for the agent panels, Stats and memory; `palette` was already pinned). The Papirus names `inbox`, `hourglass` and `hourglass-symbolic`, which fell back to `app-window`, now resolve to the new glyphs; every other identifier resolves exactly as before, in both resolvers.

The 2026-10-09 login round added `arrow-big-up-dash` (Lucide's Caps Lock key) from the same pinned commit, for the Caps Lock line on the login and lock screens. It is a new canonical name only: no alias or app identifier changed, so every other identifier resolves exactly as before (the freedesktop `caps-lock-*` names keep their existing targets).

The 2026-10-13 phone, recording, presenting and sharing round added 14 icons from the same pinned commit, all of them present upstream, so none needed an alias: `share-2` (the share sheet), `cast`, `monitor-up` and `screen-share` (mirror to a projector, phone mirroring), `webcam` (the camera bubble, the phone's camera), `qr-code` (the link QR card), `highlighter`, `pen-line`, `eraser` and `move-up-right` (the on-screen drawing tools), `flashlight` (the spotlight) and `smartphone-charging`, `vibrate` and `signal` (the phone tile: charging, ring and signal). The round's other glyphs, `smartphone` for the phone, `presentation` and `rotate-ccw-clock`, were already pinned. The 14 are new canonical names only: none of them, nor their `-symbolic` forms, was an alias or app identifier, so every other identifier resolves exactly as before, in both resolvers.

The 2026-10-17 removable-media round fixed the eject button and the device icons in Thunar's side pane, which showed a plain square because `media-eject` and its siblings fell back to `app-window`. No icon was drawn and no upstream Lucide glyph was added. Eject uses the existing Arcticons outline `emoji_eject_symbol.svg` (a triangle over a bar) at the pinned Arcticons commit, adapted like the folder marks as `icons/arcticons/goose-eject.svg` (pinned in `app-icons.json`, row in the Arcticons notice). `media-eject`, `player-eject`, `player_eject`, `nemo-eject`, `udiskie-eject` (was `hard-drive`) and `notification-device-eject` (was `bell`), and all their `-symbolic` forms, now resolve to `goose-eject`. The drives and media use glyphs already pinned: hard disks, external disks and SSDs use `hard-drive` (`drive-harddisk-usb` and `drive-harddisk-usb-symbolic` are `hard-drive`, as `drive-harddisk-usb-symbolic` was before; the plain `drive-harddisk-usb` had no entry and is new in the `devices` context). USB sticks use `usb`: `media-removable`, `drive-removable-media-usb` (the name GIO and udisks give a USB stick, was `hard-drive`), `drive-removable-media-usb-pendrive` and `drive-removable-media-pendrive` (new, `devices` context), and their `-symbolic` forms. `media-optical` uses `disc`. `media-flash` uses `hard-drive`: the pinned set has no SD-card or card glyph, and `memory-stick` reads as RAM, so it is not used. The other `drive-*`, `gnome-dev-*` and `media-*` identifiers (`drive-harddisk`, `drive-removable-media`, `drive-optical`, `media-flash-memory-stick`, `media-optical-dvd`, `media-floppy` and the rest) resolve exactly as before, as does every other identifier, in both resolvers. `drive-eject` is not in the inventory, so it was not added. The eject names are pinned in `build_map.py` (`EJECT_NAMES`) so a map refresh does not put them back into `generic_aliases`, where they would defer to an app or category; the drive and media names are `EXACT` pins there. `tests/test_goose_icons.py` covers the mappings, the unchanged names, the generated files and a GTK 3 theme lookup.

The 2026-10-17 glyph round pinned 51 more Lucide glyphs (210 to 261), all unmodified upstream bytes at the same commit `f53e5bf` (1.48.0), fetched one file at a time and hashed in `manifest.json`, so that standard names which showed `app-window`, `archive` (Papirus rules matched "star" and "start" as an archive) or a wrong arrow now show a fitting glyph: `star` and `star-half` (`starred`, `non-starred`, `semi-starred`), `phone`, `phone-off`, `phone-incoming`, `phone-outgoing`, `phone-missed` (`call-*`), `lock-open` (`changes-allow`, `channel-insecure`), `bookmark` and `bookmark-plus` (`bookmark-new` and the other bookmark names that were `app-window`; the ones that already show `folder` stay), the GTK emoji chooser tabs (`emoji-recent` `clock`, `emoji-people` and `face-smile` `face-slightly-smiling`, `emoji-body` `hand`, `emoji-nature` `leaf`, `emoji-food` `apple`, `emoji-travel` `plane`, `emoji-activities` `trophy`, `emoji-objects` `lightbulb`, `emoji-symbols` `heart`, `emoji-flags` `flag`), `bold`, `italic`, `underline`, `strikethrough`, `text-align-start/center/end/justify` (`format-justify-*`), `list-indent-increase/decrease` (`format-indent-more/less`), `shuffle`, `repeat-1`, `fast-forward`, `rewind`, `skip-forward`, `skip-back` (`media-skip-*` were `arrow-right` and `arrow-left`), `arrow-up-to-line`, `arrow-down-to-line`, `arrow-left-to-line`, `arrow-right-to-line` (`go-top`, `go-bottom`, `go-first`, `go-last`), `arrow-up-narrow-wide`, `arrow-down-wide-narrow` (`view-sort-*`), `panel-left` (`sidebar-show`), `cloud-sun`, `cloud`, `cloud-rain`, `cloud-snow`, `cloud-lightning`, `cloud-fog` (`weather-*`; `weather-clear` and `weather-clear-night` already were `sun` and `moon`), `rotate-cw` (`object-rotate-right`), `plane` (`airplane-mode`), `spell-check` (`tools-check-spelling`), `mouse` and `touchpad` (`input-mouse`, `input-touchpad`). Three requested names do not exist at the pinned commit, so the names Lucide used then are pinned instead: `align-left/center/right/justify` are `text-align-start/center/end/justify`, `indent-increase/decrease` are `list-indent-increase/decrease`, and `smile` is `face-slightly-smiling` (already pinned, see above). Lucide 1.48.0 has no flip glyph at all, so `object-flip-horizontal` and `object-flip-vertical` use `square-split-horizontal` and `square-split-vertical` (a square split by a vertical or a horizontal axis, the two halves mirroring each other). The pins are in `build_map.py` (`UI_PINS`), so a map refresh keeps them, and each pins its `-symbolic`, `-rtl`, `-symbolic-rtl` and `-rtl-symbolic` forms only where the name already exists. `UI_PINS_RTL` gives the right-to-left twins the mirrored glyph (`go-first`/`go-last`, `media-seek-*`, `media-skip-*`, `sidebar-show` is `panel-right`); the indent glyphs have no mirrored twin. `open-menu` stays on `ellipsis` and the `user-available`, `user-away`, `user-busy` and `user-offline` status names are untouched. Every new glyph passes `symbolic_outline.py` (round caps and joins), so every `-symbolic` form is a fill-only outline. Every other identifier resolves exactly as before, in both resolvers. `tests/test_goose_icons.py` covers the mappings, a diff of `lucide-map.json` against main 12f72f3, the whole-set outline masks and a GTK 3 `load_symbolic` proof of every name.

`../lucide-map.json` is the shared source of truth for Lucide canonical names, freedesktop aliases, application identities, category priority, generic aliases and numeric Steam identity patterns. `inventory.json` records the local desktop-entry and Papirus-name snapshot used to create that map. Papirus supplies identifier names only; no Papirus geometry, colors or icon bytes are copied.

The 2026-10-21 Messenger round added the `gaggle` mark: GoOSe's own art (`icons/goose/gaggle.svg`, license `LicenseRef-GoOSe`, no third-party source), the goose's neck, head and bill rising out of a chat bubble with typing dots, for the Messenger messenger. It is pinned in `app-icons.json` and maps exactly two app ids, `gaggle` and `local.gaggle.desktop` (resolved as `local.gaggle`, because the resolvers drop the `.desktop` suffix). No generic chat alias was added, so every other identifier, including other messengers, resolves exactly as before, in both resolvers.

## Symbolic names

GTK 3 draws any icon file whose name ends in `-symbolic.svg` through librsvg with an injected stylesheet, `rect, circle, path { fill: <foreground> !important }`. Lucide glyphs are stroke-only, so a closed shape became a solid blob and an open line vanished: the eject button was a filled square, and `list-add`, `list-remove` and `window-close` were invisible. `symbolic_outline.py` (standard library only) turns each stroke glyph into one fill-only path that has exactly the stroke's shape, and `rebuild.py` writes it to `scalable/symbolic/<glyph>.svg` for every canonical glyph. That directory is deliberately not listed in `index.theme`; every `-symbolic` name in the context directories links to it, while the regular names keep linking to the stroke files in `scalable/apps/`.

Round caps and round joins make a stroke the union of discs of radius w/2 swept along the path, which needs no boolean operations. Curves and arcs are flattened to 0.01 glyph units, each flattened segment becomes a capsule (two semicircles joined by the offset edges), a zero-length segment becomes a disc, and a circle or rect becomes an exact annulus (outer offset contour plus the reversed inner contour). Every contour runs the same way round, so under `fill-rule` nonzero they union. A shape with its own fill keeps that fill as a second path. The tool raises `OutlineError` naming the glyph for anything it cannot outline exactly (other caps or joins, a non-uniform scale on a stroke, dashes, markers, masks, clip paths, text, `use`, styles, unknown elements), so a new source glyph can never silently produce a wrong symbolic icon. `tests/test_goose_icons.py` renders every outline and its stroke source with librsvg and compares the alpha masks, and loads the common symbolic names through GTK 3's `load_symbolic` at two foreground colours. A deploy that copies the theme must copy `scalable/symbolic/` and keep the links relative.

## Specific icon standard

The Gemini trial was approved on 2026-09-29 as the visual standard for future
app-specific icons. Keep Lucide for shared actions and generic app categories.
When a program or folder needs its own recognizable mark, check Arcticons for
an appropriate outline first. Adapt it to the Lucide 24-unit grid with
monochrome `currentColor`, no fill, a 2-unit stroke, and rounded caps and
joins. Check app marks at the Run list's 20-pixel size and folder marks at
Thunar's sidebar and grid sizes. Apply app marks to exact desktop IDs or window
classes so unrelated apps with similar names retain their existing icons.
Pin the source and hash, and keep attribution and license separate from Lucide.

`app-icons.json` pins eight app-specific Arcticons outlines: Gemini, Okular,
Bitwarden, Blender, Steam, VLC, WhatsApp and Warframe, plus twelve semantic folder outlines
and the eject symbol (`goose-eject`, for the eject names and the Thunar side pane).
Their upstream links, modifications and CC
BY-SA 4.0 attribution are in [the Arcticons notice](../icons/arcticons/NOTICE.md).
The Gemini and WhatsApp Chromium app IDs and window classes, the local Blender
launcher, and Warframe's Steam game ID have exact overrides. The two Chromium
launchers and Blender entry name their matching canonical icons. The generic `gemini` identifier
keeps its previous Lucide mapping so unrelated Gemini-named programs do not
change. The custom SVGs, notice and hashes stay separate from Lucide's ISC
manifest and assets.

The Arcticons folder family covers Archive, Desktop, Documents, Downloads, Home,
Music, Notes, Pictures, Projects, Public, Records and Videos. Standard freedesktop/GTK folder names
point to these outlines in the `places` context. Projects uses an adaptation
of Arcticons `folder_idea.svg` for `folder-projects`, `folder-development`,
`folder-goose-projects`, `projects` and the `xhr1s-projects` launcher. The
generic `folder` remains the pinned Lucide glyph. Personal folders use exact
GIO custom-icon metadata, applied by `system/thunar-custom-folder/apply-explorer-icons.sh`,
so similarly named folders elsewhere are unaffected. Templates remains generic
until a clear matching Arcticons symbol is available.

Thunar's toolbar, view controls and column sort indicator use explicit Lucide
action aliases for navigation chevrons, list and split views, and filters. Its
Computer and Recent shortcuts use monitor and history outlines. The Home action
uses the same Arcticons home-folder outline as the Places sidebar. Thunar's toolbar
uses regular icon names; that dates from before the symbolic outlines (see
[Symbolic names](#symbolic-names)), when GTK 3's symbolic renderer filled the strokes.
Every `-symbolic` name now links to the fill-only outline of its glyph, so a surface that asks
for `media-eject-symbolic` (Thunar's side pane does) gets the same eject shape as `media-eject`.

The generated `~/.local/share/icons/GoOSe-Lucide/` theme has 261 Lucide SVGs
plus 21 Arcticons SVGs and the GoOSe mark. Lucide geometry remains unchanged; the
adapted app and folder marks share its 24-unit grid and rounded 2-unit stroke. The builder
replaces `currentColor` with GoOSe foreground `#EEEAE4`. Theme directories are
scalable from 16 to 512 pixels; symbolic names point to fill-only outlines of the same geometry.
The theme includes separate Lucide and Arcticons notices. `Inherits` is empty:
the theme does not request Papirus or hicolor inheritance.

## The GoOSe mark

`icons/goose/goose.svg` is GoOSe's own mark, drawn for GoOSe on 2026-10-03. It
replaced Lucide's `bird` (a songbird) as the OS mark. It is a standing goose in
profile: one closed outline draws the short raised tail, the flat back, the long
forward-leaning neck, the head, a level wedge bill, the chest and the belly, and two
legs stand under it. The neck's two walls run 0.25 to 0.9 units apart, so the neck
renders as one solid band, the strongest goose cue at small sizes. The head is a
small ring (radius 1.8 around (17.55, 4.3)) whose counter is the eye, placed so
that the eye opens as a whole pixel at 20 and 24 px and stays visible at 13-18 px in
Qt's renderer. Keep the head small: a head much bigger than the neck is thick reads
as a duck. It keeps the Lucide rules: 24 units, stroke 2 with round caps and joins,
nothing filled, ink inside 1..23, and ink coverage 0.233 against the Lucide set's 0.239.

It is pinned in `app-icons.json` next to the Arcticons outlines, under
`icons/goose/` with the license `LicenseRef-GoOSe` (it has no third-party source,
so it needs no notice). The overlay makes `goose` a canonical name and points
`goose-mark`, `gosse`, `nest` and the `desktop-commands` and
`desktop-command-menu` app IDs at it. Surfaces that show the OS mark ask for
`goose`: the dock's GoOSe applications button, the launcher, app headers,
Settings' brand and Launcher page, the agent header and Nest chip, and the GoOSe
character's emblem. `bird` stays Lucide's songbird for anything that only means a bird.
goose-style's `goose-mark.svg` links to the theme's `goose.svg`; the hicolor
`goose` app icon and the agent UI's `goose-mark.svg` follow that link.

To change the mark, edit the SVG, update its `sha256` in `app-icons.json` and
rebuild. Check it at actual 1x pixels before shipping, at stroke 1.75 in `text`,
`textMuted` and Ember. It is drawn at 24 px (dock, launcher), 20 px (agent header,
Nest chip), 18 px (Settings) and 9-16 px (the Ember emblem badge on the avatar).

## Desktop theme selection

The desktop shell and Fuzzel select `GoOSe-Lucide` explicitly. GTK 3/4 settings and the GNOME interface icon-theme setting select the same theme. Local desktop entries that formerly used absolute image paths now use canonical Lucide names.

Native Qt apps use the installed GTK 3 platform-theme bridge. `~/.config/uwsm/env.d/lucide-icons` exports `QT_QPA_PLATFORMTHEME=gtk3` for graphical sessions; the current compositor and systemd/D-Bus activation environments also received this setting. Existing app processes retain their launch environment, so a new login refreshes all launchers consistently.

Activation receipts, native Qt comparisons and backups are saved in `~/.local/state/lucide-unification/`. The Qt check verifies `QIcon::themeName()` is `GoOSe-Lucide` and that save, back and generic application icons render identically to the shared Lucide SVGs.

## Rebuild and restore

```sh
python3 ~/.local/lib/goose-style/icons-source/rebuild.py
python3 ~/.local/lib/goose-style/icons-source/rebuild.py --check
```

`--theme DIR` writes the icon theme somewhere else. Use it to regenerate the shared code in a repository checkout without creating a theme tree there, for example `rebuild.py --theme /tmp/GoOSe-Lucide`.

The normal rebuild is offline and deterministic. It verifies every vendored
Lucide and Arcticons source hash and SVG geometry before writing any output,
then generates `GooseIconData.js`, `LucideIcons.js`, `lucide.py` and the icon
theme from the saved maps. `--check` reads and verifies generated files and
alias targets without modifying them. Existing matching files/links are left
in place.

After a restore that omitted upstream SVG assets, retrieve the exact pinned files:

```sh
python3 ~/.local/lib/goose-style/icons-source/rebuild.py --fetch
```

Fetched SVG/license bytes must match the saved hashes before any source or output is replaced. The manifest is never updated by a rebuild or fetch. `--shared-only` generates shared code and canonical SVGs before the broad alias tree when bringing up a new install.
`--fetch` retrieves only the pinned Lucide sources; the adapted Arcticons SVGs
are carried in this repository and checked against `app-icons.json`.

To deliberately refresh identifiers for newly installed apps/themes, run `build_map.py`, review the resulting `lucide-map.json` and `inventory.json`, then rebuild. A normal rebuild does not inspect installed apps or change the saved map. Add upstream SVGs only after reviewing their content at the pinned commit and separately recording their hashes in the manifest.

## APIs

QML imports `GooseIcon.qml`; its existing `name`, `color`, and `size` properties are unchanged. The optional `stroke` (24-unit icon space, default 2, the upstream width) lets new UI use `Theme.iconStroke` (1.75). `GooseIconData.source(name, color, stroke)` returns a cached SVG data URL; without `stroke` the URL is byte-identical to the former two-argument call. A custom stroke scales every stroke width proportionally, so Arcticons dots keep their balance. Keep `LucideIcons.js` beside `GooseIconData.js`, because the latter imports the resolver.

```javascript
LucideIcons.resolve(identifier, appId, categories, fallback)
// Example: resolve("application-x-executable", "foot", [], "app-window")
// returns "terminal".
```

```python
resolve(identifier='', app_id='', categories=(), fallback='app-window')
path(name_or_alias)  # absolute generated-theme canonical SVG path
```

Both resolvers follow the same order:

1. Explicit canonical names, then specific known icon identifiers.
2. Known application IDs, installed names/classes and numeric `steam_app_`/`steam_icon_` identities.
3. The configured category priority, independent of input category ordering.
4. A deferred generic alias, the supplied fallback, then `app-window`.

Generic aliases such as `application-x-executable`, generic category icons and ambiguous shared app icons defer to a specific app identity. For example `org.xfce.thunar` resolves to `folder`, `pencil` or `settings-2` with the corresponding Thunar app ID. Canonical names deliberately win immediately for explicit pins, including an explicit `app-window`.
The Arcticons icon overlay applies after the Lucide map is generated, so a later
`build_map.py` inventory refresh cannot silently replace Gemini's exact ID
overrides. The installed desktop entry must still name `google-gemini`: its
previous explicit `message-square` was a canonical Lucide pin and would win
before app-ID matching.

Identifiers accept names, `.desktop` IDs, absolute paths, file URLs, symbolic suffixes and comma-separated icon fallbacks. Paths are reduced to icon basenames; original image files are never returned or copied. Categories can be a list/tuple or a semicolon/comma separated string. Unknown brands receive a Lucide `app-window`; known file/folder and application categories receive semantic Lucide glyphs. `goose-settings` uses `settings-2`; brand/Nest controls use `goose`, GoOSe's own mark (see [The GoOSe mark](#the-goose-mark)).

Native theme lookup has no application/category context and cannot provide a wildcard for an unknown future identifier. GTK may use its implicit toolkit fallback for names absent from every theme, regardless of an empty inheritance list. Use the resolver for unknown identifiers, refresh the saved inventory when needed, and replace absolute `Icon=` desktop-entry paths with canonical names so native launchers use this theme consistently.
