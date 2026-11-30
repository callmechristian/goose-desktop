# GoOSe design system (goose-style)

One QML kit for every GoOSe surface: the desktop shell, Settings, the Super+A agent, the
launcher and Projects. Dark only. Qt 6.11 + Quickshell 0.3.1.

- **Source:** `~/src/goose-desktop/home/.local/lib/goose-style`, deployed to `~/.local/lib/goose-style`.
- **See it:** `gallery/Gallery.qml` shows the kit in real compositions (Settings, the Voice &
  personality panel over a chat, a form, a status list with a notice, empty/loading/error states,
  the three talk indicator styles, the cast).
  `StatesGallery.qml` puts every interactive control's states on one grid. The catalogs
  `ControlsGallery.qml`, `ContainersGallery.qml` and `VoiceGallery.qml` cover every variant
  (ContainersGallery also shows a data table, live graphs, sparklines and toasts).
  To render them, see [Screenshots, galleries and shaders](#9-screenshots-galleries-and-shaders).

**Contents:** [1 Principles](#1-principles-quiet-graphite-live-ember) ·
[2 Using the kit](#2-using-the-kit) · [3 Tokens](#3-tokens) · [4 Components](#4-components) ·
[5 Patterns](#5-patterns) · [6 Motion](#6-motion) · [7 Accessibility](#7-accessibility) ·
[8 Voice and characters](#8-voice-orb-and-characters) ·
[9 Screenshots, galleries and shaders](#9-screenshots-galleries-and-shaders) ·
[10 Reloading and deploying](#10-reloading-and-deploying) ·
[11 Ship checklist](#11-ship-checklist) ·
[12 Retiring local workarounds](#12-retiring-local-workarounds)

---

## 1. Principles: Quiet Graphite, live Ember

| Principle | In practice |
|---|---|
| **Quiet Graphite** | Hierarchy comes from surface steps and type, not borders. Fewer lines, more air. |
| **Live Ember** | One accent. Use it for the primary action, the current-selection mark, the focus ring and live activity. |
| **Goose where it matters** | Personality lives in the voice orb and the cast, not in decoration everywhere. |
| **Modern, calm** | 4px grid, 6/8/12 radii, soft elevation, 110–240 ms motion, Lucide icons at 1.75 stroke, Adwaita Sans. |

**Rules for every surface**

1. **Tokens only.** Colors, type, spacing, radii and durations come from `Theme` (or `GooseMetrics.px`).
   Surface files contain no hex literals. Shader code and character skins are the only exceptions.
2. **Components first.** Use Goose* components. Don't hand-roll buttons, fields, switches, popups or rows.
   If a piece is missing, add it here (and document it) rather than in one surface.
3. **Accent discipline.** Large Ember fills appear only on the primary button. Selection is an
   `accentSoft` fill, a slim Ember bar or dot, or an `accentLine` outline. Never put orange text on an orange fill.
4. **Lines carry meaning.** Hairlines mark card edges on the canvas, input edges and list separators
   (inset to the text). Buttons have no border; the `outline` variant is the only exception.
5. **Spacing.** Panels pad 16 (12 when compact). Use 4/8 inside a control group, 12 between related
   rows and 20–24 between groups. Each container has one left edge; numbers and controls share one right edge.
6. **Text.** Use sentence case ("Save changes"). No ALL CAPS, except rare micro overlines. Use at most
   two type sizes per row. Elide, never clip. Never show placeholder dashes ("—", "—%"): hide unknown
   values or show a real empty state.
7. **States.** Every interactive element has hover (`hoverTint`), pressed (`pressTint`), keyboard
   focus (2px `focus` ring, 2px out) and disabled (40%, no hover) states.
8. **Motion** follows `Theme.motion` and `Theme.richMotion`; loops stop when not visible or when
   their window is hidden.
9. **Keep behavior.** Preserve objectNames, accessible names and public properties/signals that other
   files or validation scripts use.

---

## 2. Using the kit

```qml
import "style"                    // the agent UI, Settings, launcher: `style` -> goose-style
import "style" as Desktop         // qualified: Desktop.GooseButton, Desktop.Theme.accent
import "goose-style"              // the desktop shell (~/.config/quickshell)
```

- `Theme` (tokens) and `GooseMetrics` (interface scale) are singletons. `Characters` (the cast,
  `Characters.js`) and `GooseStyle` (`GooseStyle.js`: legacy tokens and the shared
  [time wording](#times-and-durations), now with `clockTime` for a time of day) are qmldir namespaces, so `Characters.get("honk")` and
  `GooseStyle.relativeTime(t, now)` work after the import. `GooseStyle` also holds the
  [machine-number formatters](#sizes-rates-and-shares) (`bytes`, `rate`, `percent`, `frequency`). Files inside goose-style use
  `import "Characters.js" as Characters`.
- Every size token is already scaled by Settings > Interface size (`GooseMetrics.scale`, 0.8–1.6).
  For a size that has no token, use `GooseMetrics.px(n)` and never a bare number.
- **Theme-free files.** `GooseIcon.qml`, `GooseToolTip.qml`, `GooseWordmark.qml`, `GooseMetrics.qml`
  and `GooseStyle.js` are also symlinked one by one into the shell's own directory, where `Theme`
  does not resolve (shell files that need the whole kit `import "goose-style"`). They may only use
  `GooseStyle.js` and `GooseMetrics`. A small shell without the kit reaches the time wording with
  `import "GooseStyle.js" as GooseStyle`.
- **Legacy names.** `GooseStyle.js`'s color and size names and the older `GooseMetrics` sizes (fonts
  11/12/14/18/28, `rowHeight` 40, `windowPadding` 12…) stay for existing code. New code reads
  `Theme` (and uses GooseStyle only for its time wording). They keep their old values where
  unmigrated surfaces depend on them: `GooseMetrics.radius` is still the scaled 6px corner (window
  corners are `GooseMetrics.windowRadius` = `Theme.radiusWindow`) and `GooseStyle.quiet` is still
  `#88908E` (legacy fills need its contrast; new UI uses `textSubtle`).
- **previewState.** Interactive components take `previewState: "" | "hover" | "pressed" | "focus"`,
  so galleries and screenshots can show states without real input.

---

## 3. Tokens

All tokens live in `Theme.qml`. Values are at 100% interface size.

### Color

**Surfaces**, from darkest to most raised (opaque; the compositor has no blur):

| Token | Value | Use |
|---|---|---|
| `bg` | `#0B0C0D` | Window and panel canvas |
| `sunken` | `#0E1012` | Wells: text fields, tracks, code blocks, avatar wells |
| `surface` | `#121517` | Cards, sidebars, docks, row groups |
| `raised` | `#171A1D` | Things on a surface: level-1 cards, chat bubbles, kbd chips |
| `overlay` | `#1A1E21` | Popups, menus, dialogs, tooltips, the talk indicator capsule |
| `control` / `controlHover` / `controlPressed` | `#1F2326` / `#262A2E` / `#2C3135` | Secondary button and select fills; selected segment pill |

**Tints and lines** (warm white `#EEEAE4` at an alpha; they work on any surface):

| Token | Alpha | Use |
|---|---|---|
| `hoverTint` | 5% | Hover on rows, ghost buttons, menu items, nav items |
| `pressTint` | 9% | Pressed; the selected nav item; neutral badges |
| `clear` | 0% | Animate tints to this, never to `"transparent"` (black), which dips darker on the way |
| `line` | 7.5% | Hairlines: card edges, dividers, list separators, popup edges |
| `lineStrong` | 13% | Input edges, outlined buttons, slider and progress tracks |
| `lineHover` | 20% | Input edge under the pointer, and while it has keyboard focus (the ring shows focus) |
| `lineControl` | 38% | The resting edge of a control whose edge is its only boundary (unchecked checkbox, radio): 3.1–3.2:1 on every surface |
| `lineHoverStrong` | 55% | `lineControl` under the pointer |
| `scrim` | black 55% | Behind modal dialogs |
| `shadow` | black 50% | GooseShadow layers |

**Text**

| Token | Value | Use |
|---|---|---|
| `text` | `#EEEAE4` | Primary text and active icons |
| `textMuted` | `#A6ACA9` | Descriptions, labels, values, resting icons |
| `textSubtle` | `#7D8583` | Captions, placeholders, meta, accessories. Not for essential text on `overlay` (4.4:1) |
| `textDisabled` | `#555C5B` | Rare: prefer 40% opacity on the whole control |
| `textOnAccent` | `#1A0F08` | Text and icons on an Ember or solid status fill |

**Ember accent**

| Token | Value | Use |
|---|---|---|
| `accent` / `accentHover` / `accentPressed` | `#D98B5F` / `#E49B70` / `#C57A50` | Primary button, switch on, slider fill, selection bars, underline tab |
| `accentText` | `#E8A477` | Accent-colored text and icons (links, checks, badges) |
| `accentSoft` | Ember 14% | Selected fills (toggle buttons, badges) |
| `accentLine` | Ember 50% | Selected outlines; a text field's edge while editing |
| `selection` | Ember 30% | Selected text background |
| `focus` | `#E8A477` | The 2px keyboard focus ring |

**Status** (for state only; always paired with an icon or a label, never used as a chart color):

| Tone | Color | Soft fill (14%) |
|---|---|---|
| success | `#A8B99A` | `successSoft` |
| warning | `#E9C75F` (amber, hue 45°) | `warningSoft` |
| danger | `#F2889B` (rose, hue 349°; pressed: `dangerPressed`) | `dangerSoft` |
| info | `#9AADB8` | `infoSoft` |

Warning and danger sit well away from Ember (hue 22°): CIE ΔE 36 and 33 against `accent`, still 23
and 26 for deuteranopes. So "Needs you", "Failed" and a live Ember mark never read alike, and a
field's error edge never looks like its editing edge. Danger also marks privacy-live states (a
screen recording, the microphone on), and warning a live state whose status can't be read (see
[Badges, chips and status](#badges-chips-and-status)).

Helpers: `Theme.tone(name)` and `Theme.toneSoft(name)` resolve `neutral | accent | success | warning |
danger | info`. `Theme.alpha(c, a)` and `Theme.mix(a, b, t)` derive a color from tokens. Keep
derived colors inside components; surfaces should rarely need them.

**Ink** (what a presenter draws on screen: the [presenting overlay](#presenting-overlay)'s pen, shapes,
laser and colour swatches). Content the audience reads on a projected slide, never chrome or state:

| Token | Value | Use |
|---|---|---|
| `inkEmber` | `accent` | The default ink |
| `inkRed` | `#F0544A` | Marking up light slides |
| `inkYellow` | `#F5CF3F` | The highlighter's ink; dark slides |
| `inkWhite` | `text` | Dark slides |

`Theme.ink(name)` resolves `ember | red | yellow | white` (anything else: ember). The light inks (yellow,
white) are drawn with a faint `lineInverse` halo, 1 px each side, so they still read on a light slide.

### Type

Adwaita Sans (`Theme.font`; Inter-derived), Adwaita Mono (`Theme.mono`). Weights: 400 `weightRegular`,
500 `weightMedium`, 600 `weightSemibold`.

| Token | px | Use |
|---|---|---|
| `fontMicro` | 11 | Overlines, small badges, kbd sm |
| `fontCaption` | 12 | Captions, helper and error text, meta, shortcuts |
| `fontSmall` | 13 | Descriptions, subtitles, sm controls, field labels |
| `fontBody` | 14 | Default: rows, md/lg controls, menus |
| `fontLarge` | 15 | Reading text in the chat transcript |
| `fontHeading` | 16 | Card, section and row group titles |
| `fontTitle` | 20 | Page and popup titles (`trackingTight`, -0.2) |
| `fontDisplay` | 28 | Hero numbers (`trackingTight`) |

For changing numbers (timers, percentages, counts), use tabular figures: `font.features: { "tnum": 1 }`.

### Space, radii, sizes

| Space | px | | Radius | px | Use |
|---|---|---|---|---|---|
| `s1` | 4 | | `radiusXs` | 4 | Checkboxes, kbd chips |
| `s2` | 8 | | `radiusSm` | 6 | sm controls, menu and list rows |
| `s3` | 12 | | `radiusMd` | 8 | md/lg controls, icon tiles, nav items, tooltips |
| `s4` | 16 | | `radiusLg` | 12 | Cards, row groups, popups, menus, composer |
| `s5` | 20 | | `radiusXl` | 16 | Sheets, large panels |
| `s6` | 24 | | `radiusWindow` | 10 | Window corners (= Hyprland rounding; not scaled) |
| `s8` | 32 | | `radiusPill` | 999 | Pills |
| `s10` | 40 | | | | |

`Theme.space(n)` = 4n (half steps such as `space(1.5)` = 6 are fine). Nested corners step down:
a 6px row inside a 6px padded 12px panel stays concentric.

| Size | px | | Size | px |
|---|---|---|---|---|
| `controlSm` | 28 | | `iconXs` / `iconSm` / `iconMd` / `iconLg` / `iconXl` | 14 / 16 / 18 / 20 / 24 |
| `controlMd` | 34 | | `iconStroke` | 1.75 (Lucide stroke for all new UI) |
| `controlLg` | 40 | | `hairline` / `focusWidth` | 1 / 2 |
| `rowHeight` | 44 | | `disabledOpacity` | 0.4 |
| `rowDense` | 36 | | | |

`rowDense` (36) is for data tables only (see [Data tables](#data-tables)); every other list keeps `rowHeight`.

**Control sizes.** One size means one height, corner radius, type size and icon size across buttons,
icon buttons, selects, segmented controls, text fields and pill tabs. Surface-specific controls use
the same helpers so they line up:

| size | `Theme.controlHeight(size)` | `controlRadius` | `controlFont` | `controlIcon` |
|---|---|---|---|---|
| `"sm"` | 28 | 6 | 13 | 14 |
| `"md"` (default) | 34 | 8 | 14 | 16 |
| `"lg"` | 40 | 8 | 14 | 18 |

Icon-only buttons use one icon step larger (16 / 18 / 20).

### Elevation

There are no compositor shadows. Elevation is a surface step plus a hairline plus `GooseShadow`.

| Level | Fill | GooseShadow | Use |
|---|---|---|---|
| flat | `surface` | 0 | Cards and groups on the canvas |
| raised | `raised` | 1 | Lifted cards, chips |
| overlay | `overlay` | 2 | Popups, menus, select lists, shell popovers, the talk indicator capsule |
| modal | `overlay` | 3 + `scrim` | Dialogs |

The `line` hairline of an elevated panel (GooseCard, GooseRowGroup, GoosePopup, GooseMenu, the
GooseSelect list) is drawn over its fill, so its edge reads the same over any window behind it
instead of showing the shadow through as a dark rim. A surface's own elevated panel does the same:
an opaque fill with a border-only Rectangle on top, never a translucent `border` on the fill itself.

---

## 4. Components

Every component uses Theme tokens, scales with the interface size, supports keyboard focus and sets
accessible roles. Defaults are shown with `=`.

### Controls

**GooseButton** (Button): a text action.
- `variant` = `"secondary"` · `"primary"` (Ember fill; one per view) · `"ghost"` · `"subtle"` (a ghost
  with muted ink that brightens under the pointer, for quiet actions such as Dismiss or Show more) ·
  `"outline"` · `"danger"`
- `size` = `"md"` · `iconName`, `trailingIconName` · `busy` (spinner, keeps width, ignores clicks)
- `selected` (toggle look: accentSoft + accentText; follows `checked` when `checkable`) · `hint` (tooltip + description)
- `display` = `AbstractButton.TextBesideIcon` · `TextOnly` (no icons) · `IconOnly`: the GooseIconButton
  look (a square, its icon one step larger, ghost ink resting muted). The label becomes the tooltip
  ("label · hint") and stays the accessible name, so a toolbar collapses without swapping components.
- `flushStart` (in a layout: pulls the button out by `leadInset`, its leading padding, so the icon or
  label sits on the content edge; for a ghost action that starts a footer or toolbar)
- Read-only: `iconOnly`, `textOnly`, `hasLabel`, `hasLeadingIcon`, `hasTrailingIcon`, `tooltipText`,
  `naturalContentWidth`, `leadInset`
```qml
GooseButton { text: "Save changes"; variant: "primary"; onClicked: save() }
GooseButton { text: "New chat"; iconName: "plus"; size: "sm" }
GooseButton { text: "Test connection"; iconName: "plug"; variant: "ghost"; flushStart: true }
GooseButton { text: "Terminal"; iconName: "terminal"; hint: "Open a shell"
              display: narrow ? AbstractButton.IconOnly : AbstractButton.TextBesideIcon }
```
The natural width follows what the button would show (text, icon names, `display`), never its
children's visibility: a hidden button measures like a shown one, so `visible: row.width >=
button.implicitWidth` cannot loop and no measuring copy is needed. The label's width is rounded up,
so a layout that rounds widths down never elides it.

Space, Return and Enter activate it, and a focused button consumes Return, so it never reaches an
enclosing popup's `submitted()`. Do: put the primary action last in a footer and use one primary per
view. Don't: add borders, build an icon-only button by hand (use GooseIconButton, or `display:
IconOnly` to collapse a labelled one), or rely on `hint` to explain a disabled button (a disabled
control gets no hover).

**GooseIconButton** (Button): a square icon action.
- `iconName`, `hint` (tooltip and accessible name; always set it) · `variant` = `"ghost"` · secondary · primary · outline · danger
- `size` = `"md"` (28/34/40; icons 16/18/20) · `selected` · `busy` · `badge` ("3", "9+") · `badgeDot` · `badgeTone` = `"accent"`
- `round` (a circle: the fill, selected overlay, tints and focus ring; a count badge or dot sits on
  the rim at 45°) for floating or terminal actions such as send, stop and jump to latest. A
  non-square round button is a pill. Read-only `cornerRadius` follows it.
- `flushStart` (as on GooseButton: the icon box sits on the content edge)
```qml
GooseIconButton { iconName: "square-pen"; hint: "New chat"; size: "sm" }
GooseIconButton { iconName: "arrow-up"; hint: "Send"; size: "sm"; variant: "primary"; round: true }
```
Ghost icons rest in `textMuted` and brighten on hover. The count badge overhangs 3px, so don't clip
the parent; it is also the accessible description ("3", or "New activity" for a dot). Space, Return
and Enter activate.

**GooseTextField** (TextField): single-line input in a sunken well.
- `size` = `"md"` · `leadingIconName` (alias `iconName`) · `placeholder` · `mono`
- `error`, `errorText` (caption below; the control grows, the field keeps its height) · `editMenu` = true · `trailingWidth`
```qml
GooseTextField { placeholder: "Home server"; leadingIconName: "link"; error: !valid; errorText: "Start with http://" }
```
States: `lineStrong` edge; `lineHover` under the pointer; `accentLine` while editing after a click;
keyboard focus shows the ring alone (the edge stays `lineHover`, so there are never two Ember outlines).
The right-click edit menu is built in. `editMenu: false` turns it off completely, shortcuts included;
a surface's own `GooseEditMenu { editor: field }` nested in the field takes over automatically (still
remove leftover ones when you migrate).

**GooseTextArea** (TextArea): multi-line input with the same look. `placeholder` (wraps), `error`,
`errorText`, `mono`, `editMenu`, `minimumLines` = 3 (1 matches a md field). Inside a ScrollView it
becomes the view's background, and its focus ring then draws just inside the well, because the view
clips (read-only `hostedInView`).

**GooseSearchField** (GooseTextField): search icon, a clear button and `placeholderText` "Search".
Signal `cleared()`, function `clearSearch()`. Escape clears; with nothing to clear it passes on, so
an enclosing popup closes.

**GoosePasswordField** (Templates TextField): a password input with GooseTextField's sunken well and
an echo of its own (the login and lock screens use it; see `goose-login/PasswordField.qml`).
- `size` = `"md"` · `placeholder` · `error` (danger edge) · `busy` (the answer is being checked:
  read-only, caret hidden, dots stay) · `trailingWidth` (room for children at the right, such as a
  docked submit button) · `previewState` `""` · `"hover"` · `"editing"` · `"focus"`
- `canvas`: the field sits on the bare canvas (login, lock), where the kit's edges are too faint:
  Ember 60% while editing (3.3:1) and `lineControl` at rest (3.15:1), danger after an error.
  Inside panels keep it false (the GooseTextField edges: `accentLine`, `lineStrong`).
- The echo: round dots drawn by the field, never font glyphs. Dot i sits at `leftPadding + i *
  dotPitch` on whole pixels (`dotSize` 10 on `dotPitch` 16 at md and lg; 8 on 13 at sm), at most
  `maxDots` show (16 in a 320 px lg field with a 28 px button docked inside; read-only `shownDots`),
  and the field keeps taking text past them. The caret (1 px wide, the line's height) stands at
  `leftPadding + shownDots * dotPitch` and blinks 530 ms (solid with motion off and just after a
  key). Another renderer can draw the same picture from these numbers.
- No edit menu and no Shortcut object: it is built on the Templates TextField, so the style's context
  menu does not exist, and it has no GooseEditMenu. Clipboard, selection, undo and redo keys, the
  arrow and Home/End keys, and middle- and right-clicks do nothing; the caret cannot leave the end.
  Escape clears (with nothing to clear it passes on). Use it, not GooseTextField, wherever a
  surface must hold no Shortcut objects (Quickshell's teardown can crash in ~QQuickShortcut) or a
  password must not be copied.
```qml
GoosePasswordField { size: "lg"; canvas: true; placeholder: "Password"; onAccepted: submit(text) }
```

**GooseField** (ColumnLayout): a labelled form field.
- `label` (fontSmall medium, `textMuted`) · `note` (right of the label: "Optional", "12 / 280") · `helper` (caption below)
- The child is the control; give it `Layout.fillWidth: true`. An unnamed control gets the label as its
  accessible name. The helper hides while the control shows its error.
```qml
GooseField {
    label: "Endpoint"; helper: "Ollama listens on port 11434."
    GooseTextField { Layout.fillWidth: true; leadingIconName: "link" }
}
```

**GooseSelect** (ComboBox): a drop-down choice that looks like a secondary button with
`chevrons-up-down` (or `variant: "ghost"` for quiet choices in toolbars).
- `size` = `"md"` · `iconName` · `placeholder` = "Choose" · `emptyText` · `maxVisibleRows` = 8
- Everything else is ComboBox: `model`, `textRole`, `valueRole`, `currentIndex`, `currentValue`, `activated(index)`
```qml
GooseSelect { size: "sm"; model: ["Bottom", "Left", "Right"]; currentIndex: dock.index
              onActivated: index => dock.index = index }
```
A secondary select keeps the width of its widest option (re-measured when the interface size
changes); a ghost select hugs its current label, with the chevron beside it. The list matches
GooseMenu (overlay, 6px padding, 32px rows, level-2 shadow, one highlight that the pointer and the
arrow keys share), its row text starts where the control's text starts (after an `iconName`), and
it stays 12px inside the window, growing from the control when it flips above. Choosing reassigns
`currentIndex` (Qt convention), so write the value back in `onActivated`. A trigger that opens a
popup is a GooseButton, not a select (see [Toolbars](#toolbars)).

**GooseSegmented** (Control): one choice out of 2–5, a sunken track with a raised pill that slides.
- `model`: `[{id, label, iconName?, enabled?, objectName?}]` or strings · `currentId` · `size` = `"md"` · `equalWidth` = true · `iconOnly`
- `objectNamePrefix`: each segment (an AbstractButton) is named prefix + id, so checks can find and
  click it; an entry's own `objectName` wins, and with neither it stays unnamed
- Signal `activated(id)`; functions `choose(index)`, `step(direction)`
```qml
GooseSegmented { size: "sm"; model: ["90%", "100%", "110%", "125%"]; currentId: scaleId
                 Accessible.name: "Interface size"; onActivated: id => setScale(id) }
```
One tab stop; arrows, Home and End move the choice, and the new choice is announced to screen
readers (its label is also the accessible description). Set `Accessible.name`. Never use an Ember fill.
Swap it for a GooseSelect when the row is narrow (GooseChoice does both; see [Narrow layouts](#narrow-layouts)).

**Controlled choice.** Choosing assigns `currentId` (like `ComboBox.currentIndex`), which removes a
plain `currentId: state.x` binding. To keep following your state, drive the control with a Binding
and write back in `onActivated`:
```qml
GooseSegmented { id: range; model: ranges; onActivated: id => state.range = id }
Binding { target: range; property: "currentId"; value: state.range }   // or: Binding on currentId { value: state.range }
```
If the state may refuse a choice, rebind in `onActivated` instead, so the pill snaps back:
`onActivated: id => { state.request(id); currentId = Qt.binding(() => state.range) }`. GooseTabs
works the same way with `currentIndex`.

**GooseChoice** (Item): one choice for a setting that something else applies (a helper, a
service): a GooseSegmented that becomes a GooseSelect with `compact` (a narrow row).
- `model` (as GooseSegmented: `[{id, label, iconName?, enabled?, objectName?}]` or strings) ·
  `currentId` (the confirmed value) · `compact` · `size` = `"md"` · `objectNamePrefix` (segments) ·
  `controlObjectName` (the objectName of the form on screen, for checks that drive the segmented
  control or the select; the hidden form has none)
- `placeholder` = "Choose" (the select's text while no option matches `currentId`) · `emptyText`
  (the disabled select's text with no options) · `settleTime` = 4000
- Signal `activated(id)` (a pick of another value); function `pick(id)`; read-only `shownId`,
  `pending`, `options` (normalised entries), `control` (the form on screen)
```qml
GooseRow { title: "Visibility"
           trailing: GooseChoice { size: "sm"; compact: narrow; currentId: dock.mode
                                   Layout.preferredWidth: choiceWidth; Accessible.name: "Dock visibility"
                                   model: [{id: "smart", label: "Smart hide"}, {id: "always", label: "Always visible"}]
                                   onActivated: id => dock.request(id) } }
```
`currentId` is never assigned by the control, so bind it straight to your state (no Binding
needed). A pick shows at once and emits `activated`; the control follows `currentId` again as soon
as it changes, or after `settleTime` if the change never lands, so a refused change snaps back by
itself. Each form is built the first time it shows. Set `Accessible.name`: both forms take it.
Settings' `DeviceChoice` is GooseChoice under its Settings names.

**GooseSwitch** (Switch): on/off. On its own it is a 36×20 track: give it an `Accessible.name`.
With `text` (+ `description`) it becomes a whole clickable setting line, with the switch on the right edge.
```qml
GooseSwitch { text: "Speak replies"; description: "Read answers aloud in the character's voice." }
```

**GooseCheckbox** / **GooseRadio**: 16px box or circle, with `text` + `description`. Unchecked, the
`lineControl` edge keeps 3:1 against any surface. The box aligns with the first text line. Radios in
one parent are exclusive; otherwise use ButtonGroup. Prefer a switch for settings that apply
immediately.

**GooseSlider** (Slider): 4px track with an Ember fill and a 16px thumb.
- `iconName`, `trailingIconName` (end icons) · `showValue`, `valueText` = rounded value · `valueWidth` = 36
- `fillColor` = `Theme.accent` (the filled track and the drag halo) · `muted`: the fill turns
  `textSubtle` at full opacity, for a level that is kept but silent (a muted volume); the slider
  stays fully usable. Read-only `shownFill`.
```qml
GooseSlider { iconName: "volume-1"; trailingIconName: "volume-2"; showValue: true; muted: audio.muted
              valueText: Math.round(value) + "%"; from: 0; to: 100; Accessible.name: "Volume" }
```
`implicitHeight` is 28. In a form row beside md controls, give it `Layout.preferredHeight: Theme.controlMd`
so the rows line up. Don't dim a muted slider with opacity: that reads as disabled.

**GooseStepper** (SpinBox): `[ −  value  + ]` in a sunken well, for small whole numbers (a display
offset, a count, a port).
- `size` = `"md"` (28/34/40, like every control) · `previewState` (`"pressed"` shows on +)
- Everything else is SpinBox: `value`, `from`, `to`, `stepSize`, `editable` = false, `wrap`,
  `increase()`, `decrease()`, signal `valueModified()` (user changes only). Values are plain integers
  ("-1080", no group separators); `valueFromText` also accepts U+2212 minus.
- Functions `stepBy(steps)` (emits `valueModified` once), `resyncText()`
- Read-only: `hoverActive`, `focusActive`, `editing`, `controlHeight`, `cornerRadius`, `buttonSize`, `iconSize`, `valueWidth`
```qml
GooseRow { title: "Vertical position"; subtitle: "In layout pixels from the top"
           trailing: GooseStepper { size: "sm"; from: -16384; to: 16384; editable: true; value: display.y
                                    Accessible.name: "Vertical position in pixels"; onValueModified: setY(value) } }
```
The − and + ends are ghost buttons (hover and press tints, press and hold repeats) that dim at the
limits. The value is centred in tabular figures, and the natural width fits the wider of `from` and
`to`, so it never jitters. One Tab stop: Up and Down step, Page Up and Down step ten, and Left and
Right step unless it is editable. Typing commits on Return or when focus leaves, clamped to the
range, and the field then shows the committed value. Keyboard focus shows the ring; editing after a
click shows the `accentLine` edge. User changes keep a `value:` binding (SpinBox semantics), so write
them back in `onValueModified`. Units go in the row's subtitle, not in the field.

**GooseKbd**: shortcut chips. `text` ("Ctrl+Shift+K" becomes 3 chips), `split` = true, `size` = `"md"` (20px) · `"sm"` (18px). Display only.
- Key names are normalised, so a key reads the same on every surface, data-driven labels (the
  launcher's catalogue, Settings' action keys) included: Return, Enter, KP_Enter and ↵ read
  **Enter**; Escape reads **Esc**; Delete reads **Del**; Up, Down, Left and Right read **↑ ↓ ← →**; modifiers have one
  spelling (Ctrl, Shift, Alt, Super; Control and Meta map to them); single letters are capitals.
  Names it doesn't know ("Print", "Volume up") stay as written. `"Ctrl++"` is Ctrl and the plus key.
- Read-only `keys` (the normalised chips) and `spokenText`, the accessible name in words
  ("Super+Enter", "Up+Down", and Del is spoken "Delete"); functions `splitKeys(text)`, `keyLabel(name)`.
```qml
GooseKbd { text: "Super+Return"; size: "sm" }      // [Super] [Enter]
```

**GooseKeyHint** (Item): one entry of a key legend, the chips, then what the key does.
- `keys` (a GooseKbd `text`), `label` (the verb, sentence case: "Open", "Send", "Not now"; for an
  action whose button is in view, that button's label exactly) · `size` = `"sm"` (18px chips,
  fontCaption verb) · `"md"` (20px, fontSmall)
- `essential`: the keys are the surface's only controls (the click-through live talk card), so the
  verb reads `textMuted` (7.3:1 on overlay) instead of `textSubtle` (4.4:1, meta only)
- Read-only `gap` (6, chips to verb), `hasLabel`
```qml
Row { spacing: Theme.s4                              // [↑] [↓] Navigate   [Enter] Open   [Esc] Close
      GooseKeyHint { keys: "Up+Down"; label: "Navigate" }
      GooseKeyHint { keys: "Enter"; label: "Open" }
      GooseKeyHint { keys: "Esc"; label: "Close" } }
```
The natural width follows the keys and the label, never the children's visibility, so a legend that
shows only with room to spare can measure it while hidden. With less room the verb elides; the chips
never shrink. It is one static-text node for screen readers ("Open, Enter"). See
[Key legends](#key-legends).

**GooseSpinner**: indeterminate activity. `size` 14/16/20, `color` = textMuted, `running`. It turns
only while running, visible and its window is shown (read-only `windowShown`; a hidden Quickshell
window keeps its items `visible`), and it is a static arc when motion is off. In the software
renderer the arc draws through a layer, so a clipping, scrolled ancestor clips it. `phase` = 0
(degrees, clockwise) turns the resting arc: a renderer that cannot run the animation poses frames
with it (for example 38 frames per 760 ms turn) instead of rotating a raster.

**GooseFocusRing**: the keyboard ring. Every component already has one. For a surface-specific
control: `GooseFocusRing { target: control; radius: control.radius; shown: control.visualFocus }`.
`offset` = 2 (negative draws an inset ring), `thickness` = 2. Parents must not clip the 4px overhang.

**GooseIcon**: a pinned Lucide (or Arcticons) icon. `name`, `color`, `size`, `stroke`. Always pass
`stroke: Theme.iconStroke` in new UI. Unknown names fall back to `app-window`. The full set (231
canonical icons, among them `inbox`, `hourglass`, `chart-column`, `brain`, `arrow-big-up-dash`
(Lucide's Caps Lock key, for the login and lock screens' Caps Lock line) and the phone, recording,
presenting and sharing set: `share-2`, `cast`, `screen-share`, `monitor-up`, `webcam`, `qr-code`,
`highlighter`, `pen-line`, `eraser`, `move-up-right`, `flashlight`, `smartphone-charging`,
`vibrate` and `signal`) is in `GooseIconData.js`, and `icons-source/README.md` explains how to add
icons.

### Navigation and containers

**GooseNavItem** (AbstractButton): a sidebar item (Settings pages, agent sections).
- `iconName`, `text` · `selected` · `badge` (count) · `dot` (Ember attention dot) · `compact` (icon rail; label becomes tooltip)
- `subtitle` = "" (a second line in `fontCaption` `textSubtle`, tabular: a live reading such as "12% · 2.1 GHz";
  with it the item stands `rowHeight` tall) · `trailing` (a slot at the right edge, vertically centred, before the badge and dot)
```qml
Column {
    spacing: Theme.space(0.5)
    GooseNavItem { iconName: "monitor"; text: "Displays"; selected: page === 2; onClicked: page = 2 }
    GooseNavItem { iconName: "cpu"; text: "CPU"; subtitle: "12% · 2.1 GHz"; selected: page === 3
                   trailing: GooseSparkline { values: cpuHistory; tone: page === 3 ? "accent" : "neutral"
                                              label: "CPU, last minute" } }
}
```
34px tall with radiusMd. Selected = a 12% warm-white pill, a 3×16 Ember bar on its leading edge and a
white medium label. Hover is deliberately quieter, so it never reads as a second selection: a
`hoverTint` wash and a label only halfway from muted to white. In the rail, resting icons are
`textSubtle` and the selected one is white. It uses an inset focus ring. Sidebar: `Theme.surface`,
12px padding. In the rail the `subtitle` joins the tooltip ("CPU · 12% · 2.1 GHz") and the accessible
description, and the `trailing` slot is hidden. The subtitle sits at `textSubtle` (`textMuted` while
selected, like the badge), so keep it to a short reading, never essential text.

**GooseTabs** (Control): page tabs.
- `model` (strings or `{id, label, iconName, objectName}`) · `currentIndex` · `style` = `"underline"` · `"pill"` · `size` (pill) · `fill`
- `objectNamePrefix`: each tab (an AbstractButton) is named by its entry's `objectName`, else prefix + id
- Signal `activated(index, id)`; function `select(index)`; read-only `currentId`, `count`
- `previewState` = `"" | "hover" | "pressed"` (both on the next tab) `| "focus"`
```qml
GooseTabs { model: ["Character", "Voice", "Indicator", "Corrections"]; onActivated: index => section = index }
```
Underline tabs are 40px with a 2px Ember bar that slides to the current label. Pill tabs are identical
to a GooseSegmented of the same size. The natural width fits the labels (`fill`, the pill default,
makes the tabs equal), so tabs need no explicit width. When the strip does not fit, the gaps close to
12px and then the longest tabs shrink and elide, so a 400px popup at 125% never clips. One tab stop;
Left, Right, Home and End select, and the new tab is announced to screen readers. GooseTabs takes
`currentIndex` and GooseSegmented `currentId`; both expose the other read-only. Selecting assigns
`currentIndex`, so tabs that follow your state use a Binding, as in
[GooseSegmented](#controls) ("Controlled choice"):
`Binding { target: tabs; property: "currentIndex"; value: state.tab }` with
`onActivated: index => state.tab = index`.

**GooseSectionHeader**: `title`, `description`, `leading`, `trailing`, `count`, `countInline`, `clickable`; `style` = `"heading"` (16) · `"page"` (20, tight; one per page) · `"label"` (a group label above list rows) · `"overline"` (11 uppercase, rare).
- `"label"`: fontCaption medium in `textMuted`, starting on the rows' content edge (`indent` =
  `Theme.s3`, an inset row's padding; 0 in the other styles), with an optional `count` in
  `textSubtle` tabular figures on the rows' trailing edge. It carries the list rhythm:
  `topPadding` s4 (s1 with `first: true`, the list's first label) and `bottomPadding` 6.
- `count` = -1 (hidden) · `countLabel` (its accessible text, "3 notifications"; default the number)
  · `leading` (an app icon before the title)
- `countInline` = false: the count follows the title ("Agents  3": `textSubtle`, tabular figures, the label's own
  type) instead of trailing. Use it in a [data table](#data-tables), where a figure at the far right would read as
  a column.
- `clickable` = false: a disclosure label (a section that opens and closes). It adds a chevron after the title
  (`chevron-down` while `expanded`, else `chevron-right`, `iconXs` `textSubtle`), so every label keeps one left
  edge; `hoverTint` and `pressTint` on a 28px pill; the signal `clicked()`; and `current`, the table's keyboard
  cursor drawn as GooseTableRow draws it (the 12% warm-white pill and the 3×16 Ember bar). `Accessible.role` is
  Button, described "Expanded" or "Collapsed". Never draw the pill or the bar locally. `previewState` for galleries.
  The defaults keep the plain label: not clickable, the count on the trailing edge.
```qml
GooseSectionHeader { width: ListView.view.width; style: "label"; first: index === 0
                     title: "Actions"; count: 122 }
GooseSectionHeader { width: list.width; style: "label"; title: "System"; count: 12; countInline: true
                     clickable: true; expanded: open; current: list.currentKey === "system"; onClicked: open = !open }
```
See [List rows](#list-rows).

**GooseCard**: a rounded surface with an optional header and a column of content.
- `title`, `subtitle`, `trailing` · `level` 0 (surface, on bg) | 1 (raised, on a surface) · `fill` · `hairline` = true
- `elevation` = 0 (GooseShadow level) · `padding` = 16 · `spacing` = 12 · `radius` = 12; children use `Layout.fillWidth`
- The hairline is drawn over the fill (as on GooseRowGroup), so an elevated card reads the same over
  any window behind it.

**GooseRowGroup**: a card of GooseRows with hairline separators that start at the text edge.
- `title` (fontHeading semibold, like card and section titles), `description`, `headerTrailing` · `level` · `fill` · `hairline` · `radius`
- `inset`: a quiet list with rounded hover rows and no separators (pickers inside popups)
- `notice` (default off): a slot between the header and the card for a GooseNotice, or a few, 8
  apart: a failure of this group or a state it is in ("Can't read your sound devices"). It sits 12
  below the header and 12 above the card, at the card's full width, and wraps (it never widens the
  group). Show and hide the notice itself; the slot always exists and takes no room while nothing
  in it shows, so a notice that starts hidden can appear later. Read-only `hasNotice`.
- A group without rows draws no card and ends at its notice (or header): a header and its notice
  over content of your own, such as a ListView that follows the group. Read-only `hasRows` (declared
  rows or Repeaters, shown or not).
```qml
GooseRowGroup {
    title: "Sound"; description: "Choosing a device makes it the default."
    headerTrailing: GooseIconButton { size: "sm"; iconName: "refresh-cw"; hint: "Refresh devices" }
    notice: GooseNotice {
        visible: audio.error.length > 0
        tone: "danger"; heading: "Can't read your sound devices"; text: audio.error; maximumLines: 3
        actionText: "Try again"; actionIconName: "refresh-cw"; onActionTriggered: audio.refresh()
    }
    GooseRow { iconName: "headphones"; title: "Output"; trailing: GooseSelect { size: "sm"; model: sinks } }
}
```
Never hand-place a banner above a group or inside its card: the slot keeps the group's rhythm
(the first row keeps its rounded corners, and the gaps match the header's).

**GooseRow** (AbstractButton): one row of a group or list.
```
[icon tile]  Title                         value  [trailing]  [ > | ^ | check ]
             Subtitle (wraps to subtitleLines)
```
- `title`, `subtitle`, `subtitleLines` = 2 (1 for meta lines such as "214 files · Opus", which then
  elide instead of leaving a word alone on a second line) · `value` (muted, before the trailing slot)
- `subtitleElide` = `Text.ElideRight`; `Text.ElideMiddle` (or `ElideLeft`) puts the subtitle on one
  line and elides there, so a path keeps both ends ("~/Projects/…/goose-agent")
- `iconName`, `iconStyle` = `"tile"` · `"bare"`, `iconTone` · `leading` (custom item, e.g. an avatar)
- `trailing` (controls) · `clickable` (adds hover, focus and a chevron) · `external` (opens another
  app: an external-link icon) · `chevron` · `selected` (check + medium title) · signal `clicked()`
- `current`: the row a master-detail list is showing, or a keyboard cursor. It takes the selected nav
  item's look: a 12% warm-white pill (15% pressed) with a 3×16 Ember bar on its leading edge, so
  Ember badges in the row never sit on an Ember fill. It shows whether or not the row is clickable,
  hides the separators around the row, lifts a neutral icon tile and sets `Accessible.selected`. It
  is independent of `selected` (the picker check): a row can be both.
- `muted`: a quiet row (a note whose window is closed, an item that is off). The title reads
  `textMuted` and the subtitle `textSubtle`, one step down; the row stays fully clickable.
```qml
GooseRow { iconName: "palette"; title: "Theme"; value: "Ember"; clickable: true; onClicked: openThemes() }
GooseRow { title: "Smart hide"; subtitle: "Slides in at the bottom edge"
           trailing: GooseSwitch { checked: dock.smart; Accessible.name: "Smart hide" } }
GooseRow { title: provider.name; subtitle: provider.detail; clickable: true; chevron: false
           current: provider.id === viewing; onClicked: viewing = provider.id }
GooseRow { iconName: "folder-code"; title: project.name; subtitle: project.path; subtitleElide: Text.ElideMiddle }
```
The minimum height is 44. Separators and first/last corners follow visible siblings automatically;
in a ListView set `first`/`last` yourself. A hovered or pressed row hides the separators along its
edges, so its tint is one clean band, and its neutral icon tile lifts to `controlHover`. The
accessory (chevron, check, external link) is trimmed so its ink ends on the trailing controls' right
edge. In a ColumnLayout (a popup body) the row fills the width by itself. A whole row that toggles its
switch: `clickable: true; chevron: false; onClicked: sw.toggle()`, and give the switch
`focusPolicy: Qt.NoFocus` so the setting has one Tab stop.

The trailing slot is never hidden, and the row's gaps are margins (12 before the text after a
leading item, before the value and before a non-empty slot). So a trailing control that hides leaves
no gap, and one that starts hidden shows again with its gap: hide the control, never the slot, and
don't bind the slot's visibility to its children.

**GooseTableHeader** (Item): the column headings of a [data table](#data-tables).
- `columns`: `[{id, label, width, align, sortable}]`: `width` in px (0 or left out: the column fills; keep exactly one,
  the name), `align` = `"left"` · `"right"` (numbers), `sortable` = true
- `sortColumn` (the id of the sorted column) · `sortDescending` = false · `previewState` = `"" | "hover" | "pressed" | "focus"`
  (on the first unsorted heading) · signal `sortRequested(id)`
```qml
GooseTableHeader { width: parent.width; sortColumn: table.sortId; sortDescending: table.descending
                   columns: [{id: "name", label: "Name"},
                             {id: "cpu", label: "CPU", width: GooseMetrics.px(72), align: "right"}]
                   onSortRequested: id => table.sortBy(id) }
```
Nothing sorts by itself: the header only asks, and the view picks the direction (usually descending for
numbers, ascending for names, a second click reverses). It is `controlSm` (28) tall with a `lineStrong`
hairline beneath. Labels are `fontCaption` medium in `textMuted` (`text` while sorted, hovered or focused)
and the sorted heading shows `arrow-up` or `arrow-down` at `iconXs`, before the label in a right-aligned
column so the label stays on the numbers' right edge. Labels start on the rows' content edge (`Theme.s3`),
so give the rows the same widths. Each sortable heading is one tab stop with an inset ring; Left and Right
move between headings, Enter and Space sort. Cells are `Accessible.ColumnHeader` ("Sort by CPU", "Sorted high
to low"); the strip itself is a row named "Columns". Put it above the list, not inside it, so it stays while
the rows scroll.

**GooseTableRow** (AbstractButton): one dense row of a [data table](#data-tables), `Theme.rowDense` (36) tall.
```
[v] [icon] Title  subtitle (elides first)    [status]     ▌ 12%    ▌ 1.4 GB    4.1 MB/s
```
- `iconName` (bare, `iconMd`) · `iconTone` = `"neutral"` · `title` (`fontBody`) · `subtitle` (inline after the title, `textSubtle`)
- `indent` = 0 (levels, `Theme.s6` each) · `expandable` (a chevron: `chevron-right`, `chevron-down` while `expanded`) ·
  `expanded` · `reserveDisclosure` (keep the chevron's room on rows that don't expand, so icons share one edge)
- `current` (the table's keyboard cursor) · `dimmed` (a row being ended: the name and the figures fade to 60%; the
  status slot stays at full strength, because it says what is happening)
- `inert` (a row that stays in place but is over, such as a "Closed" placeholder: the look of `dimmed`, the status at full
  strength, and no hover, press, click, context menu, Enter or chevron. Use it, never `enabled: false`: that fades the
  status to about 2.4:1, which is the one word the row still has to say, and reads as unavailable to a screen
  reader. See [a row that stays after it closes](#data-tables))
- `subtleTitle` (the name in `textMuted`: a row that is there only for context, such as the ancestors of a search match in a tree; the row is not faded)
- `cells`: `[{text, width, align, heat, muted, strong}]`: one fixed-width column each, after the name and status. `width`
  in px (the header's), `align` = `"right"` · `"left"`, `heat` 0..1 (below), `muted` (`textSubtle`), `strong` (`text`
  in `weightMedium`: a cell that is a word whose size is the point, such as a "High" cost)
- `status` (a slot right after the name, for a badge or a spinner and label) · `statusWidth` = 0 (px; 0 is as wide as the content) ·
  `statusText` (the status in words: a badge that shows only an icon or a dot still has a name; joined into the
  accessible name after the subtitle)
- `trailing` (a slot after the last cell, for a control that belongs to the row and not to a figure: a bare
  GooseSwitch, a lock, a small button) · `trailingWidth` = 0 (px; 0 is no column). Give the header a column of the same width
  (an empty or short label, `sortable: false`). The slot is a row of its children, `Theme.s2` apart, centred vertically
  and starting `Theme.s2` into the column. Declare the control first, then `Item { Layout.fillWidth: true }`, then the
  row's menu button, so the control and the menu button never overlap; the column is as wide as the widest control
  (a `sm` Repair button, "On demand") plus a gap and the menu button. A press on a control in it is the control's own;
  the rest of the row still raises `clicked()`
- signals `clicked()`, `toggled()` (the chevron; AbstractButton's own signal, the row is never checkable) ·
  `contextMenuRequested(x, y)` (right click, and Menu or Shift+F10 while the row has focus; row coordinates, so
  `menu.popup(row, x, y)`) · `previewState`
```qml
GooseTableRow {
    iconName: "globe"; title: "Firefox"; subtitle: "3 windows"
    expandable: true; expanded: open; onToggled: open = !open
    current: list.currentIndex === index; onContextMenuRequested: (x, y) => menu.popup(row, x, y)
    statusWidth: GooseMetrics.px(128)
    status: GooseBadge { text: "Working"; tone: "accent"; dot: true; size: "sm" }
    statusText: "Working"
    cells: [{text: GooseStyle.percent(cpu), width: GooseMetrics.px(72), heat: cpu / 100},
            {text: GooseStyle.bytes(memory), width: GooseMetrics.px(88), heat: memory / total}]
}
```
Hover is `hoverTint`, pressed `pressTint`, and `current` is the nav item's look: a 12% warm-white pill (15% pressed)
and a 3×16 Ember bar, so a badge in the row never sits on an Ember fill. There are no separators. The pill is
inset `Theme.s1`, with the focus ring inside it. The name takes the room the cells leave; the subtitle takes what
the title leaves and hides when it can't show whole or in a 96px strip. **Heat is a neutral tint behind the figure;
its strength is the share of the machine, in steps (5, 25, 50%), and an idle machine shows none.** `heat` is that
absolute share, 0..1 (`cpu / 100`, `memory / total`), never scaled to the busiest row: under 0.05 nothing, from 0.05
the `hoverTint`, from 0.25 the `pressTint` (and the figure turns `text`), from 0.5 a stronger tint. A quiet figure
that should recede is `muted`. The chevron's target is 28×28, centred on the chevron (it reaches into the left
padding), with its own hover and press tint. Numbers are tabular
and elide; an empty `text` shows nothing, never a dash. The row takes no keyboard focus by default
(`focusPolicy: Qt.NoFocus`): the list drives `current` with the arrow keys, as the launcher does. It scans no
siblings and runs no timers (unlike GooseRow's first/last bookkeeping), and a tick that only changes `text` and
`heat` updates its cells in place, so assign the `cells` array once per change of data and keep its length stable.
Its accessible name is the title, subtitle, `statusText` and cell texts, and `Accessible.selected` follows `current`.

**GooseDivider**: a 1px `line`. `orientation`, `inset`, `insetStart`, `insetEnd`, `strong`. It fills its layout axis.

**GooseScrollBar**: a 6px overlay thumb with no track. It fades in on scroll and on hover.
`Flickable { ScrollBar.vertical: GooseScrollBar {} }`.

### Overlays

**GoosePopup** (Popup): every agent popup and sheet. See [Popup anatomy](#popup-anatomy).
- Content: `title`, `subtitle`, `iconName`, `showClose` = true, `compact`, `scrollable` = true, `bodySpacing` = 12, `bodyPadding` = 16
- Slots: default (body, a ColumnLayout), `headerActions`, `toolbar`, `footer` (right-aligned, primary last), `footerLeading`
- `footerVisible` = true: false hides the whole footer (`footer` and `footerLeading`) and `hasFooter`
  reads false, for a save bar shown only while there is something to save. Hiding the footer's
  children does not work: children of a hidden footer report invisible.
- Lazy body: `bodyComponent` (a Component built into the body on the first open, after any declared
  body children; its root's `Layout.*` apply as for a declared child) · `lazy` = true (false builds it,
  and the chrome, at once) · read-only `bodyItem` · `ensureBody()` builds it now and returns
  `bodyItem`. Ids inside the component are local to it: reach them through `bodyItem`, or bind
  outwards from inside. `bodyComponent` is read once (see the lazy slots).
- Lazy slots, the same way for the rest of a heavy panel: `toolbarComponent`,
  `headerActionsComponent`, `footerComponent`, `footerLeadingComponent`, each built into its slot
  when the chrome is (the first show, `ensureBody()` or `lazy: false`), after any items declared
  there; read-only `toolbarItem`, `headerActionsItem`, `footerItem`, `footerLeadingItem`. A pending
  one already counts for `hasToolbar`, `hasHeader` and `hasFooter` (`footerVisible` still rules the
  footer), and the panel opens at the size it would have with the same items declared.
- One root per slot, with the slot's own spacing: header actions in a `RowLayout { spacing:
  Theme.s1 }`, footer buttons in a `RowLayout { spacing: Theme.s2 }`, a toolbar with a banner in a
  `ColumnLayout { spacing: Theme.s2 }`. A leading ghost action sits on the content edge as the root
  of `footerLeadingComponent` or as the first item of its root row, as it does when declared.
- Ids stay inside their component, so a binding across slots goes through `footerItem` and the
  like, and a controlled GooseTabs takes its Binding inside the component. The `*Item`s are null
  until the first show, so the body and the host read them null-safe (`pane.footerItem?.width ??
  0`). The footer is built before `footerLeadingComponent`, so a leading label sized against
  `footerItem` already finds it. ObjectNames inside are findable once built: a check that needs
  one before opening calls `ensureBody()`.
- Each lazy component is read once. One assigned after the popup built it is ignored, and the
  popup logs a warning (a ` WARN qml:` line in a `--verbose` render), so never bind one to changing
  state (`footerComponent: canEdit ? bar : null`); keep the component and hide what it builds.
- Placement: `anchorItem`, `placement` = `"center"` · `"above"` · `"below"` · `"fill"`, `align` = `"start"` · `"center"` · `"end"`, `edgeMargin` = 12, `anchorGap` = 8
- `backdrop` = `Theme.bg`: with `"fill"`, the margin around the panel is painted in this color over the
  whole anchor region, so nothing under the popup (a scrolled transcript) shows around it. Match it to
  the canvas the region sits on.
- Size: `preferredWidth` = 400 (0 fits the content, the body included), `maxWidth` = 640, `preferredHeight` = 0 (fits), `maxHeight` = 720, `elevation`, `radius` = 12
- `closeInstantly` = `placement === "above" || placement === "below"`: anchored, menu-like popups
  close at once; `"center"` and `"fill"` fade out over `durFast`. An explicit `exit:` still wins.
- Signal `submitted()` fires on Return/Enter that no child consumed (a focused button consumes its
  own). Read-only `flickable`, `side`, `hasHeader`, `hasToolbar`, `hasFooter`, `overflowing`, and
  `closeButton`: the built-in close GooseIconButton (objectName `"popupClose"`, hint "Close"), null
  until the popup first shows. A check that needs the close button finds `"popupClose"` instead of
  building its own.
- While open it re-places itself when its anchor, its parent or any of their ancestors move, when the
  anchor resizes and when the window does, so hosts need no `relayout` bumps. `relayout` (an int)
  still forces a fresh placement.
- The body scrolls to keep keyboard focus in view. A leading ghost action in `footerLeading` sits on
  the content edge by itself, like the close X in the header.
```qml
GoosePopup {
    title: "Model"; anchorItem: composer; placement: "above"; bodyPadding: Theme.s1
    toolbar: GooseSearchField { Layout.fillWidth: true; placeholderText: "Search models" }
    GooseRowGroup { Layout.fillWidth: true; inset: true; hairline: false; fill: Theme.clear
        GooseRow { title: "Claude Opus 5.5"; subtitle: "Most capable"; selected: true; clickable: true } }
}
GoosePopup {
    id: voice
    title: "Voice & personality"; anchorItem: panelRegion; placement: "fill"
    onAboutToShow: load()                       // setup belongs here, not in onOpened
    // A heavy panel builds its tabs, body and save bar on the first open.
    toolbarComponent: GooseTabs {
        Layout.fillWidth: true; model: sections; onActivated: index => voice.section = index
        Binding on currentIndex { value: voice.section }
    }
    bodyComponent: ColumnLayout { GooseRowGroup { Layout.fillWidth: true /* ... */ } }
    footerVisible: dirty || saving              // the save bar shows only while it has work
    footerComponent: RowLayout {
        spacing: Theme.s2
        GooseButton { visible: voice.dirty; text: "Revert"; variant: "ghost"; onClicked: voice.load() }
        GooseButton { text: "Save changes"; variant: "primary"; busy: voice.saving; onClicked: voice.save() }
    }
}
```
**Cost.** A closed popup holds only the containers for what its host declares (body, toolbar, header
actions, footer) and the scrolling body (`flickable`). Its chrome (the panel and its shadow, the
"fill" backdrop, the header, the toolbar strip, the footer, the close button and the scroll bar) is
built when it first shows, or on `ensureBody()` or with `lazy: false`, and the containers then move
into it; its placement (`x`, `y`, `width`, `height`, `side`) is computed from then on. So
`closeButton` and `flickable.ScrollBar.vertical` are null until the first show, and a check that
needs the chrome or the body before opening calls `ensureBody()`. Declared items are still built
at mount. Measured in one offscreen run (software; the difference between 10 and 70 closed popups,
the median of 7):

| A closed popup with | At mount, each | Its first show's dress |
|---|---|---|
| A title and subtitle | 0.22 ms, 76 KB | 0.83 ms |
| … and two footer buttons, declared | 0.67 ms, 263 KB | 0.85 ms |
| … and a group of three rows in its body, declared | 1.67 ms, 635 KB | 0.85 ms |
| Voice & personality's slots, declared (tabs and a banner, a More button with its menu, the save state, three footer buttons) | 3.17 ms, 1120 KB | 0.88 ms |
| The same slots, lazy | 0.20 ms, 68 KB | 4.22 ms |

So a heavy panel puts its body in `bodyComponent` and its toolbar, header actions and footer in
their components: closed, it costs about what a bare popup does, and the work moves to its first
show.

**GooseDialog** (GoosePopup): a modal confirm. `text`, `acceptText` = "OK", `rejectText` = "Cancel",
`tone` = `"primary"` · `"destructive"`, `showReject`, `dismissable`. Signals `accepted()` and
`rejected()` (every dismissal that isn't an accept); functions `accept()`, `reject()`. Return accepts a
primary dialog. A destructive action is never the default: Cancel takes the focus when the dialog
opens, so a reflexive Return dismisses it, and Delete needs a click (or Tab, then Space or Return).
```qml
GooseDialog { title: "Delete this conversation?"; text: "It disappears from History."
              acceptText: "Delete"; tone: "destructive"; onAccepted: session.remove(id) }
```

**GooseMenu / GooseMenuItem / GooseMenuSeparator**: context and overflow menus (232px, 32px rows,
`overlay` fill with its hairline drawn over it, level-2 shadow).
MenuItem: `text`, `iconName` (the default is "app-window": set it, or `""` for none), `shortcutText`,
`destructive`, `checkable`/`checked` (shows a check), `subMenu` (shows a chevron). A menu has one
highlight, its current item, which the pointer and the arrow keys both move: the row under a
resting pointer goes dark once the keys move on, and Enter acts on the lit row (read-only `active`).
`note: true` makes an information row, the visible reason an action is unavailable ("Part of the system"): it is
not interactive (disabled, so the highlight and the arrow keys skip it) but stays readable at full strength,
`fontSmall` `textMuted` text and icon, wrapping to two lines. Put it first, then a GooseMenuSeparator, then the
disabled actions it explains; a disabled item alone is drawn at 40% and says nothing.

**GooseEditMenu**: the right-click / Shift+F10 / Menu-key edit menu for any text editor:
`GooseEditMenu { editor: parent }`. GooseTextField and GooseTextArea already include it. `enabled:
false` turns off its pointer handling and its shortcuts. "Delete" is a plain item: removing a
selection is routine and undoable, so it is not painted as destructive.

**GooseToolTip**: `ToolTip` with a 600 ms delay as a native popup window, so it can leave a panel.
It has an overlay fill and a lineStrong edge. It is Theme-free (see [Using the kit](#2-using-the-kit)).
Prefer `hint` on buttons.

**GooseShadow**: a soft shadow that renders the same on the GPU and in software.
`GooseShadow { anchors.fill: panel; radius: panel.radius; level: 2 }` placed behind an opaque panel.
- `level` 1–3, `radius`, `strength` (scales every part's opacity) · `active` = true (false never
  builds layers; the reach still works)
- Read-only `reachSide`, `reachTop`, `reachBottom`: the room it paints outside the panel. Popups
  reserve that room with negative background insets, so the shadow belongs to their layer.

Each level is a tight contact shadow plus a wide ambient one, each modelled on a Gaussian box shadow
(blur = reach = 2σ, offset down) and drawn as stacked 1px bands, merged where the falloff changes by
less than 0.6%. So there are no rings, even over a white window behind the panel, and both renderers
give the same pixels.

| Level | Contact (blur / offset / alpha) | Ambient | Reach side / top / bottom | Layers |
|---|---|---|---|---|
| 1 | 4 / 1 / 0.36 | 10 / 3 / 0.40 | 10 / 7 / 13 | ~18 |
| 2 | 6 / 1 / 0.50 | 20 / 6 / 0.60 | 20 / 14 / 26 | ~32 |
| 3 | 8 / 2 / 0.50 | 36 / 14 / 0.70 | 35 / 21 / 49 | ~56 |

Layers are built the first time the shadow is visible, then kept: a closed popup, menu or select
list, or a hidden shadow that only measures the reach (`GooseShadow { visible: false }`), builds none.

**On the bare canvas** (a menu over the login or lock screen's near-black backdrop) each faint band
rounds away on its own when it is blended into the 8-bit window one at a time: the falloff then ends
about 5px out and the body darkens about 3 levels. Compose the bands once, in a layer, and the falloff
reaches the documented 20px again (measured on `Theme.bg`): for a GooseMenu,
`Component.onCompleted: if (background) background.layer.enabled = true`. Over windows and panels the
plain bands are fine, so the kit leaves layers off.

**GoosePopoverFrame**: the desktop shell's popover frame. Fill a `PopupWindow` with it and put the
card at (`sideRoom`, `topRoom`): it reserves the room the card's shadow paints in, runs the entrance
and exit, and gives the window an untransformed rest rectangle for its input mask (the mask never
follows the entrance transform).
- `level` = 2 (the card's shadow level: the room to reserve) · `menu` (the menu flavour: a fade and
  0.97 → 1, no rise; `leave()` finishes at once) · `origin` = `Item.Bottom` (popovers open above the
  dock) · `maxSideRoom` = `GooseMetrics.gap` (side room is capped by the window's margin)
- Read-only `sideRoom`, `topRoom`, `bottomRoom`, `leaving`, `restItem` (the card's bounds); writable
  `progress` and `fade`
- `enter()`: a fade, a 6px rise and 0.98 → 1 over `durBase`. `leave()`: a `durFast` fade, then
  `leaveFinished()` (at once without motion). Guard timers finish a stalled entrance (durBase + 150
  ms) or exit (durFast + 150 ms), so an invisible popover never keeps its window and input region.
```qml
PopupWindow {
    id: popover
    implicitWidth: frame.implicitWidth; implicitHeight: frame.implicitHeight
    color: "transparent"
    mask: Region { item: frame.restItem }
    onVisibleChanged: if (visible) frame.enter()
    GoosePopoverFrame {
        id: frame
        anchors.fill: parent
        onLeaveFinished: popover.visible = false
        GooseCard { x: frame.sideRoom; y: frame.topRoom; fill: Theme.overlay; elevation: 2 /* ... */ }
    }
}
```
Its implicit size is the card plus the room. Side room stays capped at the gap (14), so over very
light content about 4% of the ambient shadow is cut at the window's side edges.

### Feedback

**GooseBadge**: a status pill. `text`, `tone` = `"neutral"` (accent, success, warning, danger,
info), `dot`, `iconName`, `size` = `"md"` (20) · `"sm"` (18), `maximumWidth` = Infinity.
`GooseBadge { text: "Failed"; tone: "danger"; iconName: "circle-alert" }`
Whenever a badge gets less room than its text needs (`maximumWidth`, a layout or an explicit width),
the text elides on the right while the accessible name keeps all of it. The natural width follows
the text, icon and dot, never the children's visibility, so a hidden badge measures like a shown one
(read-only `naturalWidth`; also `showIcon`, `showDot`, `showText`, `sidePadding`, `gap`, `dotSize`,
`iconSize`, `leadWidth`).

**GooseNotice**: inline status. A tone icon (or a spinner while `busy`), an optional heading, wrapped
text and optional actions. The icon carries the tone; the text stays in text tokens.
- `tone` = `"neutral"` (accent, success, warning, danger, info) · `iconName` defaults by tone
  (success `circle-check`, warning `triangle-alert`, danger `circle-alert`, otherwise `info`; `""`
  for none) · `busy`
- `style` = `"banner"` (a `toneSoft` fill, radiusMd, 12px padding; neutral is a faint tint with the
  `line` hairline) · `"inline"` (no fill, no padding: a quiet line in a form, card or toolbar)
- `size` = `"md"` (13px text, 16px icon) · `"sm"` (12px text, 14px icon; a banner pads 8 vertically),
  for cards and lists
- `heading`, `text`, `maximumLines` = 0 (unlimited; otherwise it elides)
- `actionText`, `actionIconName`, `actionVariant` = `"secondary"` (an sm GooseButton) · `actions` (a
  slot for more buttons, or for one that needs its own objectName) · `actionsBelow` = a heading is
  set (otherwise the actions trail, centred on the text)
- `alert` = danger or warning (`Accessible.AlertMessage`, otherwise StaticText) · signal
  `actionTriggered()` · read-only `hasActions`, `ink`
```qml
GooseNotice { tone: "danger"; heading: "Can't load your agenda"; text: model.error; maximumLines: 3
              actionText: "Try again"; actionIconName: "refresh-cw"; onActionTriggered: model.retry() }
GooseNotice { style: "inline"; iconName: "timer"; text: "You can switch models when this turn finishes." }
```
The icon centres on the first line of text, wherever that line sits. Trailing actions taller than
the text (one line beside sm buttons) set the row's height: the line moves down to their centre and
the icon with it, so icon, line and buttons share one centre. Longer text sets the height, and the
actions centre on it. The heading is fontSmall medium in `text`; the text is
`text` as a banner's message or an inline alert, and `textMuted` under a heading or as a quiet
inline line. In a ColumnLayout it fills the width. Use a banner for a message about the surface it
sits on ("Disconnected", "Can't load your agenda") and an inline notice for a remark beside the
thing it is about.

**Dismiss.** After another action, a notice is dismissed with a ghost x at the end of its
actions: `actions: GooseIconButton { size: "sm"; iconName: "x"; hint: "Dismiss" }` (Try again,
then the x). When dismissing is its only action, it is a quiet text button instead:
`actions: GooseButton { size: "sm"; variant: "subtle"; text: "Dismiss" }`.

**GooseToast** (Item): a transient message at the bottom centre of its parent window.
- `show(text, tone)` with `tone` = `"neutral"` (info icon) · `"success"` (`circle-check`) · `"danger"` (`circle-alert`) ·
  `hide()` · `duration` = 3000 (ms; 0 stays until `hide()`) · `maxWidth` = 480 · read-only `shown`
```qml
GooseToast { id: toast }                    // once, in the window's root item
onEnded: name => toast.show("Ended " + name, "success")
```
It fades in over `durBase` (at once without motion), waits `duration` (not while the pointer rests on it) and fades
out; a new `show()` replaces the message. The tone is the icon's colour only. A screen reader hears it once, politely
(`Accessible.announce`), and it is an `AlertMessage` while it shows. It takes no focus. Use it for what already
happened and needs no answer ("Ended Firefox", "Couldn't end Steam: It's protected"); something the user must act on
stays a GooseNotice. Settings' own toast is this component built locally (see
[Retiring local workarounds](#12-retiring-local-workarounds)).

**GooseStatusDot**: an 8px dot. `tone`, `size`, `pulsing` (a halo with rich motion), `label` (always set it).

**GooseProgress**: a 4px bar. `value` 0..1, `indeterminate`, `tone` = `"accent"`, `thickness`, `label`.

The status dot's halo and the indeterminate bar loop only while visible and while their window is
shown (read-only `windowShown`), like the spinner and the skeleton.

**GooseRingMeter**: a small ring gauge (context usage). `value`, `tone` = `"auto"` (neutral; warning
from 75%; danger from 90%), `size` = 20, `centerText` (shown at 28px and up), `label`. Below 28px it
reads like a spinner, so pair it with text.

**GooseSparkline** (Item): a tiny history line with no axes, for a sidebar entry or a table cell.
- `values` (numbers, oldest first) · `maxValue` = 100 (the value at the top edge; 0 scales to the data, rounded up to a
  round step) · `capacity` = 60 (samples across the full width; fewer values start part way, the newest at the right edge)
- `minCeiling` = 0: with `maxValue: 0`, the lowest top edge that scaling to the data may choose (a rate's floor,
  1 MB/s for traffic), so idle noise stays a flat line beside "Idle" instead of stretching to the full height
- `tone` = `"neutral"` (`textMuted` ink) · `"accent"` (Ember: the one live series of a graph) · `fill` = true (a low-alpha
  area under the line) · `label` (the accessible name; always set it)
- `minSamples` = 5: the line draws from this many values. Fewer would be a one to eight pixel stub at the right edge
  that reads as a stray mark, so a young sparkline shows only its **baseline**: a faint `textMuted` hairline along the
  bottom, always drawn (so the box is never blank, and an idle line lies on it), and the line grows in from the right
  once there is a shape. Keep it below `capacity`.
```qml
GooseSparkline { width: GooseMetrics.px(56); height: Theme.iconLg; values: cpuHistory; label: "CPU, last minute"
                 tone: selected ? "accent" : "neutral" }
```
The natural size is 56 × 20. Assign a fresh array to redraw (`history = history.concat([x])`); an array changed in
place raises no change. While its window is hidden (a hidden Quickshell window keeps its items `visible`) it keeps
what it last drew, so a sidebar of sparklines costs nothing while nobody looks. In the software renderer the shapes
draw through a layer. See [Live graphs](#live-graphs).

**GooseHistoryGraph** (Item): a live history graph for a page's main reading: one or two series in a sunken well.
- `series`: `[{values, label, tone}]` (1 or 2; `tone` = `"neutral"` · `"accent"`) · `capacity` = 60 · `maxValue` = 0 (the
  value at the top grid line; 0 scales to the data) · `binaryScale` = false (byte values: the auto scale steps in 1024s,
  so the top reads "10 MB/s", not "9.5 MB/s") · `gridLines` = 3 (evenly spaced, top to baseline) · `label` ·
  `minSamples` = 5 (a series draws from this many values, counted per series; a young graph shows the well and its
  grid, the bottom line being the baseline, and the line grows in once there is a shape)
- `formatValue` = `v => String(v)`: words the top value in the corner and the current value in the accessible name
```qml
GooseHistoryGraph { Layout.fillWidth: true; Layout.preferredHeight: GooseMetrics.px(220); label: "CPU utilization"
                    maxValue: 100; formatValue: v => GooseStyle.percent(v)
                    series: [{values: cpuHistory, label: "CPU", tone: "accent"}] }
GooseHistoryGraph { label: "Disk throughput"; binaryScale: true; formatValue: v => GooseStyle.rate(v)
                    series: [{values: reads, label: "Read", tone: "accent"}, {values: writes, label: "Write", tone: "neutral"}] }
```
A `Theme.sunken` well with `radiusMd`, a hairline over it, and `Theme.line` grid lines; the top value sits in the
top-right corner in `fontMicro` `textSubtle` (a round step, so "5 MB/s", never "5.0 MB/s"; the accessible name keeps
the formatter's wording). An accent series is an Ember line over an `accentSoft` area; a neutral
one is a `textMuted` line with no area, dashed when it shares the graph, so two series differ by more than hue. The
first series is the primary one: drawn on top, with a dot on its newest sample. Never a status colour. There is no
tweening: a tick redraws. Assign fresh arrays per tick (see GooseSparkline), and name the series in text beside
the graph (a legend or the facts under it). `Accessible.role` is Graphic; its name is the label and the current value.

**GooseChartKey** (Item): a legend key for a graph series, drawn the way GooseHistoryGraph draws it (the same
stroke, round caps and dash), so a value or a name beside it says which line it belongs to.
- `tone` = `"neutral"` · `"accent"` (the series' tone: `textMuted` or Ember) · `dashed` = false (a neutral series
  that shares a graph is dashed; pass the same value) · `label` (optional text after the mark, `fontSmall`
  `textMuted`; without it the key is just the mark, to lead a hero value that carries the name)
```qml
Row { spacing: Theme.s2
      GooseChartKey { tone: "accent"; anchors.verticalCenter: parent.verticalCenter }
      Text { text: GooseStyle.rate(download); font.pixelSize: Theme.fontDisplay; color: Theme.text } }
GooseChartKey { tone: "neutral"; dashed: true; label: "Upload" }
```
The mark is 16 stroke widths wide (three dashes and two gaps of the graph's dash) and the key one text line tall, sized for an inline key. A StaticText whose name is the
label, or "Solid line" / "Dashed line". A card with two series shows two hero values side by side, each led by
its key, rather than a separate legend.

**GooseEmptyState**: an icon disc, a title, a body and an action.
- `iconName`, `title`, `body`, `actionText`, `actionIconName`, `actionVariant` = `"secondary"`, `actions` (extra buttons), signal `actionTriggered()`
- `tone` = `"neutral"`; `"danger"` for failures (pair it with a retry), `"warning"` when the user must act · `compact` · `maxTextWidth` = 320
- Read-only `hasActions`. Extra actions count only while visible: the main action stays centred when
  an extra button is hidden, and an extra action that starts hidden can show later.

**GooseSkeleton**: a loading block that matches the content it stands for:
`GooseSkeleton { width: 180; height: Theme.s3 }` or `{ circle: true }`. A `pressTint` block (visible at a
glance on any surface) with a `lineHover` glint; it shimmers only with rich motion, while visible and
while its window is shown (read-only `windowShown`).

### Brand and voice

**GooseWordmark**: "Go**OS**e" with "OS" in Ember. Set `font.pixelSize`. It is Theme-free.

**VoiceOrb**, **GooseAvatar**, **GooseCharacterCard** and **Characters.js** are covered in
[section 8](#8-voice-orb-and-characters).

---

## 5. Patterns

### Settings page

```
+-- sidebar: surface, 208 --+-- content: bg, padding 24 / 20 --------------------+
| (goose) GoOSe             | Desktop                    <- SectionHeader page   |
| |Desktop    selected      | A quieter space.                                   |
|  Hardware                 |                                                    |
|  Displays                 | Appearance                 <- RowGroup title       |
|  ...                      | +-----------------------------------------------+  |
|                           | | [i] Theme                         Ember  >    |  |
|                           | | [i] Interface size    [90|100|110|125%]       |  |
| Open with [Super] [,]     | | [i] Backgrounds                          ^    |  |
|                           | +-----------------------------------------------+  |
+---------------------------+----------------------------------------------------+
```
- One `GooseSectionHeader { style: "page" }` per page, then one GooseRowGroup per section, 24 apart.
- Trailing controls: `GooseSwitch`, `GooseSelect { size: "sm" }`, `GooseSegmented { size: "sm" }`,
  `GooseChoice { size: "sm"; compact: narrow }` for a setting a helper applies,
  `GooseStepper { size: "sm" }` (units in the subtitle).
  Stacked trailing segmented controls, or the selects that replace them when narrow, share one
  `Layout.preferredWidth` (the widest one's) so their edges line up.
- Replace walls of "Open" buttons with rows: `clickable: true` (chevron: goes somewhere) or `external: true` (opens another app).
- Choices of 2–4 options use GooseSegmented; longer lists use GooseSelect. Never use a row of separate buttons.
- Icon tiles go on every row of a page or on none, so the page keeps one text edge.
- A group's own failure ("That change didn't apply", "Can't read your sound devices") is a danger
  GooseNotice in the group's `notice` slot, with Try again (and an x for a change that didn't
  apply). A failure that replaces a whole page's content is a page-level banner instead.
- The current page in the sidebar is the only selected-looking item; hover never competes with it.

### Popup anatomy

```
+----------------------------------------------+  overlay, radiusLg, line hairline, GooseShadow 2
| [icon] Title (20, semibold)          [~] [x] |  header: pad 16; close is an icon, never "Close" text
|        Subtitle (13, muted, up to 3 lines)   |
| Character   Voice   Indicator   Corrections  |  toolbar: tabs or a search field (fixed)
| -------------------------------------------- |  hairline appears only once the body scrolls
| body (scrolls past maxHeight)                |
| -------------------------------------------- |  hairline only while content runs under it
| (/) Unsaved changes     [Revert] [Save ...]  |  footer: a leading action or save state, primary last
+----------------------------------------------+
```
| Kind | Placement | Notes |
|---|---|---|
| Picker (model, folder) | `anchorItem: composer; placement: "above"` | Inset rows: `bodyPadding: Theme.s1` lines row text up with the title; a `compact` picker uses `bodyPadding: 0` (see below). Closes at once |
| Large panel (Voice & personality, providers, goal, agents, Nest) | `anchorItem: panelRegion; placement: "fill"` | Covers the region between the header and the composer, on the composer's edges |
| Confirm | `GooseDialog` | Modal, centred, 400 wide |
| Context menu | `GooseMenu.popup()` | 32px rows |
| Shell popover (dock) | a `PopupWindow` filled by `GoosePopoverFrame` | Opens above the dock; `menu: true` for choosers |

**Compact pickers.** Inset rows pad their text 12 from the body's edge. A popup pads 16, so a picker
gives its body `bodyPadding: Theme.s1` (4 + 12 = 16) and the rows' text starts under the title. A
`compact` popup pads 12, so a compact picker needs `bodyPadding: 0` (0 + 12 = 12); with s1 its rows
sit 4 to the right of the title.

A popup is opaque and covers its region fully: no transcript may peek through or around it. A
`"fill"` panel paints its 12px margin with `backdrop`, and the region should start inside the
window's hairline (`x: Theme.hairline`) so the backdrop never covers the window edge. A picker
`"above"` the composer covers what it overlaps and is a menu-like layer, not a region. It stays 12px
inside its window.

**Rules**
- The popup's own file sets its kind (`placement`, `preferredWidth`, `maxHeight`); the host sets
  `anchorItem`. Never compute `placement` from `anchorItem`: hosts bind the anchor from the placement
  (the composer for `"above"`, the panel region for `"fill"`), so the two would form a binding loop.
- `aboutToShow()` fires before the enter transition and `opened()` after it, `durBase` later (longer
  offscreen). Put setup (focus, selection, data requests) in `onAboutToShow`. Checks wait for
  `opened`, or test `visible`, never a fixed delay.
- Hosts don't bump `relayout` when the window, the overlay or the anchor moves: the popup follows
  them while open.
- A footer carries work. A save bar shows only while there is something to save, saving, a conflict
  or an invalid field (`footerVisible`); a brief "All changes saved" may follow a save.
- A heavy body (a whole panel's pages) goes in `bodyComponent`, and a heavy panel's tabs, header
  menu and save bar in `toolbarComponent`, `headerActionsComponent` and `footerComponent`, so a
  closed popup costs little. A check that needs their children before opening calls `ensureBody()`.
- One close affordance: the header's X (`closeButton`, objectName `"popupClose"`). Ending a session
  or another destructive exit is a separate, labelled action (in an overflow menu), never a second X.

### List rows

- Use GooseRowGroup + GooseRow for settings and short lists, and a ListView of GooseRows for long ones
  (set `first`/`last`).
- Status goes on the right as a GooseBadge. Use neutral icon tiles; color comes from the badge.
- One trailing pattern per list: badge + chevron, a control, or a value + chevron.
- Selected rows in pickers show a check (`selected: true`), never an Ember fill.
- The row a master-detail list is showing, and a keyboard cursor in a list (the launcher, Projects),
  is `current: true`: the nav item's pill and Ember bar. Never fake it with `previewState` or a
  local bar.
- A menu has one highlight. In a GooseMenu, a GooseSelect's list or a menu-like chooser (the dock's
  window chooser), the pointer and the arrow keys move the same `hoverTint` highlight, so two rows
  never look lit and Enter acts on the lit one. The `current` pill and Ember bar are for lists
  whose keyboard cursor is separate from hover; there the pointer only tints.
- Paths keep both ends: `subtitleElide: Text.ElideMiddle`. Don't shorten them yourself.
- **Group labels** above the rows ("Today", "Running", "Actions 122", a provider, an app) are
  `GooseSectionHeader { style: "label" }`, never a hand-styled Text: fontCaption medium `textMuted`
  on the rows' content edge, a count (if any) in `textSubtle` tabular figures on their trailing edge,
  s4 above (`first: true`: s1) and 6 below. A count is a number, not a badge. Labels belong to quiet
  lists (inset rows: popups, the launcher, History); a settings page splits its groups into
  GooseRowGroups with titles instead. In a ListView the delegate that starts a section builds it (a
  Loader, as the launcher does), with the delegate's width.
```
  Running                                  2    <- label: caption medium textMuted · count textSubtle
  [i] goose-agent-rebuild                       <- inset GooseRows
      Running for 1 h 5 min
  Earlier                                 14
  [i] Tidy the Downloads folder        5 min
```

### Data tables

For long lists of things with numbers, such as the Task Manager's apps and processes: GooseTableHeader over a
ListView of GooseTableRows, on the canvas with no card.
```
  Name                          Status          ↓ CPU     Memory      Disk      <- sticky sortable header, lineStrong hairline
  Agents  1                                                                         <- GooseSectionHeader style: "label", countInline
  [v] (o) Claude Code  goose-desktop    (Working)   12%      1.4 GB    4.1 MB/s   <- 36px rows, right-aligned tnum numbers
  Apps  4
  [>] (o) Firefox  3 windows            (Idle)       8%      2.6 GB    176 KB/s
```
- **Dense rows (36px, `Theme.rowDense`) are allowed only in data tables**, where scanning many rows is the job.
  Every other list keeps 44. Targets stay at least 28px: the header is 28, the chevron's hit area is 28, and the
  row itself is 36.
- Numbers are right-aligned in tabular figures, in fixed columns that the header's widths and the rows' `cells`
  share. Units come from `GooseStyle` (`bytes`, `rate`, `percent`, `frequency`), the same everywhere. A value that
  isn't known is empty, never a dash.
- **Heat is a neutral tint behind the figure; its strength is the share of the machine (5/25/50% steps); an idle
  machine shows none.** A hot row is never red: status colours belong to a badge with an icon or label.
- **Section labels** are `GooseSectionHeader { style: "label"; countInline: true }` ("Agents  3": the count follows
  the title). A section that opens and closes (System) is `clickable`, with `expanded` and `current`: the chevron
  follows the title and the keyboard cursor is the kit's, never a local pill.
- The header is sticky (it sits above the list) and sortable: a click asks, the view sorts and sets
  `sortColumn` and `sortDescending`; Left and Right move between headings. Sort defaults to the column that answers
  "what is using the machine" (CPU, descending).
- **Never reorder under the pointer.** Rows keep their positions for as long as the pointer is over the list, while a key
  (Ctrl) freezes it, and while a menu or dialog is open; values may still change, positions re-sort at most every
  couple of seconds. Update a list with a keyed diff (set, insert, remove, move) so delegates persist; never
  reassign the whole model per tick. Don't animate list layout. Scrolling counts as the pointer being active.
- **A row that stays in place after it closes.** While the order is held, a row whose thing has ended stays where it
  was as a **placeholder**: the same row and height, `inert`, a neutral `x` "Closed" badge at full strength, no figures,
  no live subtitle ("2 windows"), no tint, no menu, and the keyboard cursor never settles on it (a cursor that sat on it
  clears, so a repeated Delete can't end the row that slid up). A row that only left the view (a search that no longer
  matches it, a group that regrouped) is never "Closed": it keeps its place until the hold ends. A newcomer waits at the end
  (Apps: under a trailing "Just started" header; in a tree, until the hold ends, because at the end it would sit under
  the wrong parent). The hold has two parts: the **order** is held for as long as the pointer is over the list
  (positions never re-sort under it), while the **placeholders** go after the pointer has rested for 30 s (the next
  update drops them and slots newcomers in by their held rank, without re-sorting). A key, a menu and a dialog hold both.
- **Tree.** A table of things that have parents (Processes) offers `Flat | Tree` in the page header. The tree opens one
  level (the roots); a chevron, Right or Enter opens a node, Left closes it (or moves to its parent), `*` or Shift+Right
  opens everything under the row, and a search opens the tree down to the matches, with the matches' ancestors drawn
  with a `textMuted` title as context (`subtleTitle`; the cursor settles on a match, never on one). A node's rows are indented one
  level each (`indent`, capped at 8). The caption counts the processes, not the rows shown. End task on a node that has
  children ends that process only, and says so ("Only this process is asked to close; the ones it started are not.").
- **Hover rows only on real pointer movement.** A list that refreshes under a still pointer gets synthetic hover
  events; the keyboard cursor (`current`) follows the pointer or the keys, never the content moving.
- The keyboard cursor is `current: true`. The list owns the keys (Up, Down, PageUp, PageDown, Home, End, Enter or
  Right to expand, Left to collapse, `*` or Shift+Right to expand everything under a tree row, Delete to end), and the
  row's context menu opens from
  `contextMenuRequested` (right click, Menu, Shift+F10).
- A group is a row with a chevron and its members indented one level (`indent: 1`); give every row of the table
  `reserveDisclosure: true` so single rows' icons line up with the groups'. Expanding is not animated.
- Empty, loading and error follow [Empty, loading, error](#empty-loading-error): an empty search is a compact
  GooseEmptyState, loading is skeleton rows shaped like rows, a failure is a danger empty state with Try again.
- Below about 700px wide, drop the columns that matter least: the Status column drops and the status shows as a
  content-wide `sm` badge at the end of the name (icon only below 440, with `statusText` as its name and tooltip);
  Disk goes first. The name column fills and elides. A status is never only a colour.
- **A control column.** A table whose rows are things to turn on or off (Startup, Services) ends in a fixed
  trailing column ("At login") that holds a bare `GooseSwitch` (`focusPolicy: Qt.NoFocus`, `Accessible.name` "Start
  Notes at login"; the column is `GooseTableRow.trailing`). The switch shows what the data source says: it asks
  (`toggled`), the page sends the request and shows the new state at once, dimmed while the request is out (a second
  press while it is out is ignored), and the next message from the source confirms it or the row goes back **with a
  danger toast** that says why, never silently. Rebind `checked` in `onToggled`, so a refused change snaps back. The
  switch's whole cell, not only its 36px track, is the target. A row that cannot be changed shows a `lock-keyhole`
  icon, never a dead switch, with the reason in a tooltip. A reason says why, in the page's words ("Needed for
  notifications", "Needed for saved passwords", "Turned on for every user by the system"), never "Can't be changed
  here". A unit that starts only when something asks (a socket or a timer turns it on) shows "On demand" in
  `textSubtle` instead of a lock; a row that is broken shows a `sm` "Repair" button instead (and no lock note). A
  turn-off that costs something (the source says so: `needs_confirm`) asks first in a `GooseDialog`
  (`tone: "destructive"`, so Cancel has the focus), in words that fit the action: turning off says it keeps running now
  and what stops from the next login; Stop says what stops until it is started again; Restart is primary (`refresh-cw`)
  and says it stops for a moment. The name goes inside the sentence, not on a line of its own.
- **Row actions.** The row's context menu holds the verbs (Start now, Stop, Restart, Repair, Show log, Copy file path),
  opened by right click, Menu or Shift+F10, and by a quiet `ellipsis` `GooseIconButton` ("More actions") that shows on the
  row under the pointer and on the cursor's row. A locked row's menu starts with its reason as a note row; its groups
  are separated by one `GooseMenuSeparator` each, never two in a row. No Start is offered for a unit that is already
  active, or for one that is locked. "Copy file path" copies the full path; only the display uses `~`. An error toast
  gives the reason for the action that failed ("It no longer exists" for a start, "It isn't running" only for a stop), and
  a log opens in a `GoosePopup` (`center`, modal, `showClose`, a "Copy" secondary button in the footer) with the newest line at the
  bottom in view, wrapped at word boundaries.
- **Sections and cost.** Section labels are the table's own (`style: "label"`, `countInline: true`); a failed or
  broken row stays at the top of its section whatever the sort. A cost tier ("Idle cost") is a **word that steps in
  weight**, not a block: Low `textSubtle`, Medium `textMuted`, High `text` in `weightMedium` (the cell's `muted` and
  `strong`). A block of tint next to a Repair button reads as a button, so heat stays on numeric cells only. A cost
  column's tooltip says how it is rated and that it is not a measure of something it is not (never "Startup impact":
  nothing records boot-time cost). A figure that is not known is empty.
- **CPU and memory mean the same thing on every page.** "Avg CPU" is the share of the whole machine (one core's
  average divided by the number of cores, as Processes shows it), and its header's tooltip says "Average since it
  started"; a service's memory is its whole cgroup, file cache included, and its tooltip says so.
- **A narrow control table drops what only repeats.** Below about `px(700)` the Status column goes after the name: a
  routine state shows as muted text, an exception (failed, broken, restarting) as a badge, icon only below
  `px(440)`; the figures that other pages also show (Avg CPU, Memory) drop before the ones only this page has (Started,
  Idle cost).
- **A line above the table.** One quiet line of label and value pairs (the boot-timing line of Startup) sits above the
  header, in `fontSmall`, on the caption's left edge; it is text, not a card. Its total says what it includes
  ("Last startup 1 min 19 s, including the boot menu and your disk password"), with the phases named for what the
  user sees ("Boot menu", "Disk unlock and early boot"). The icon sits outside the wrapping text so a wrapped line
  starts under the words; the height is reserved with a `GooseSkeleton` while it loads, so the table doesn't jump; below
  about `px(560)` the phases go into a tooltip.

### Live graphs

For readings that change every second (CPU, memory, a network link).
- **One live series per graph is Ember.** In a graph or sparkline the series that stands for "now" (the selected
  resource, the download) takes `accent`; every other series of that graph is `textMuted` (neutral), dashed when it shares a graph. A
  sparkline in a list is neutral until its row is the selected one.
- **No status colours in marks.** Never colour a line or area warning or danger because a value is high; say it in
  words beside the graph ("Strained", with a `triangle-alert` badge), as a GooseBadge carries state.
- **A sunken well.** Graphs sit in `Theme.sunken` with a hairline and `Theme.line` grid lines, the top value named
  in the corner; the current value is a display number above it (`fontDisplay`, semibold, tabular) with a caption.
  A GooseCard (level 0) holds the whole.
- **Freeze when hidden.** The kit's graphs keep what they last drew while their window is hidden (a hidden Quickshell
  window keeps its items `visible`). The data source stops sampling the same way: tick on a Timer that runs only
  while the window is shown.
- Ring buffers: keep a fixed number of samples (3600 for an hour at 1 Hz) and give a graph a fresh array per tick.
  A short window (a minute) is the default; a longer one is a GooseSegmented ("1 min", "5 min", "1 h"). A window of
  more than a few hundred samples is reduced to about 300 bins before it is drawn: a rate, a percentage or a
  utilization takes the **maximum** of each bin (a one-second spike must survive a longer window), a level such as
  memory takes the **mean**. A graph's `capacity` is the number of bins then, and a short history keeps the bins
  aligned to the newest sample.
- A line with fewer than `minSamples` (5) points does not draw: a young graph shows its well and baseline only.
- A graph with two series is keyed by GooseChartKey: two hero values side by side, each led by a key that carries
  that series' own tone and dash.
- Every graph needs a text equivalent (`label` and the current value; the facts under it), because a line is not a
  reading for a screen reader.

### Task Manager pages

The Task Manager's sidebar is Apps, Processes, a **System** label over Startup and Services, then a **Performance**
label over the five resources (a rail of icons when narrow, the labels giving way to a gap). Its window needs about
`px(600)` of height. Alt+1 to Alt+5 open Apps, Processes, Startup, Services and CPU; the palette's "Startup apps" (`power`)
and "Services" (`wrench`) and `desktop-taskmanager --page NAME` (apps, processes, startup, services, performance, cpu,
memory, gpu, disk, network; `performance` is the CPU page) open a page directly, the running window or a new one. A
page the sampler can't provide (no startup backend) shows "Startup isn't available right now" and is skipped by
Alt+3, Alt+4 and the palette.

The **page header** is the Task Manager's own, and the same on every list page: the title and the caption on the left,
the controls on the right. Processes has the search, `Mine | All` and `Flat | Tree`; Services has the search, `Mine |
System` and a `GooseSelect` filter (All, Running, Failed, Starts automatically; the `list-filter` icon). A page does not carry its
own toolbar below the header. The key legend under the list is per page: Apps and Processes show navigation, Enter (on
Apps, and in the tree), Delete and Menu; Startup shows "↑ ↓ Navigate · Space Turn on or off · Menu More actions";
Services adds "/ Search".
- **Startup** lists what starts at login in four sections (Desktop session, Apps and helpers, Background services,
  Scheduled) as a [data table](#data-tables) with a switch column. The desktop session's own lines are read-only: a lock
  and a reason, and no Stop (the session is the wallpaper, the launcher and the panel that the rest relies on). Cost is
  "Idle cost" (a word that steps in weight) and "Avg CPU" and Memory are the since-started figures; Started is seconds
  after login (a restart long after login says the clock time), and a timer says when it runs next in place of a start
  time. The boot-timing line sits above the header. Names and glyphs are the Apps page's.
- **Services** is the same table for user services (Start, Stop, Restart, a switch for starting at login, a read-only
  log in a popup: the last 200 lines in a mono `GooseTextArea`, newest at the bottom) with the header's `Mine | System`
  scope. The System scope is read-only: a `GooseNotice` says changing one needs administrator access, and each row shows a
  lock and, when it starts at boot, "On". The caption reads "N of 43 services" while a search or filter is on, and "No
  matches" when it empties; the System scope is one list, not the user scope's groups.
- **Top lists** on Performance pages (Network's Top apps, GPU's Top apps) are a `GooseCard` (its default padding; the
  header and rows reach the card's content edge with a negative margin, so there is one left edge) of a non-sorting
  `GooseTableHeader` over up to eight `GooseTableRow`s, the biggest first, with two right-aligned figures, plus one quieter
  remainder row ("Unattributed", its title muted too). A row that does not act on press does not press. A row with
  no traffic (both figures under 1 KB/s) is left out. A neutral badge in the card header carries a caveat
  (Network's "TCP only", with its reason in the line under the title and in a tooltip; the Network column and the Details
  figures say "TCP" too while the helper that counts the rest is off); the empty state keeps the page's glyph (`network`,
  `gpu`). They show only once the sampler sends the data.
- **Details** (Apps and Processes): the panel for the cursor's row. Docked at the right edge at `px(320)` when the
  window is at least `px(1000)` wide, it follows the cursor row to row and shows compact one-line label and value rows
  (a path is cut in the middle, both ends kept, with the whole value in a tooltip). Narrower, it is a `GoosePopup` on the
  row that closes when the cursor moves; the popup keeps the two-column `FactsGrid` (a path spans both columns), and its
  End task, Force quit and Copy command line sit in the popup's footer so the body scrolls under the hairline. It opens
  with Alt+Enter or the menu's "Details" (not a bare letter: it would take the first letter of every search word
  starting with it). Sections are `style: "label"` headings over `FactsGrid`s (Identity, Resources, Graphics, Origin).
  Force quit is a secondary or ghost button with its icon (the destructive tone is for its confirm dialog); End task and
  Force quit follow the row menu's rules, and when one is unavailable the reason shows above them in an inline
  `GooseNotice` (and both hide, with the "closed" notice, once the process is gone). A figure the sampler did not give is
  left out, never a dash, and nothing in it reads or shows a process's environment.
- **Graph range** is a `GooseSegmented` ("1 min", "5 min", "1 h"). An hour is 3600 samples reduced to 300 bins before
  it is drawn (the maximum of each bin for rates and utilization, the mean for memory), aligned to the newest sample, and
  a small "1 h ago ... Now" line under each graph says what it spans ("1 min ago", "5 min ago", "1 h ago").

### Forms

- A GooseCard (title + one-line subtitle) with a 2-column GridLayout of GooseFields: 16 between rows
  and columns, and full-width fields spanning both columns.
- Validate on blur or submit: `error` + `errorText` on the control replaces the helper line.
- Footer: a row under the fields with no divider: secondary actions on the left (ghost), `Cancel` +
  primary on the right.
- Mono (`mono: true`) for URLs, keys, paths and commands.

### Empty, loading, error

| State | Use | Example |
|---|---|---|
| Empty | GooseEmptyState (neutral) + the action that fills it | "No notes yet" · New note |
| Loading | GooseSkeleton shaped like the content; GooseSpinner only inside buttons and small spots | rows of a circle + 2 lines |
| Error | GooseEmptyState `tone: "danger"` + retry; inline field errors use `errorText` | "Can't reach Claude" · Try again |
| Error in part of a view | GooseNotice `tone: "danger"` with a heading, the reason (`maximumLines: 3`) and Try again | "Can't load your agenda" · Try again |
| Status of the surface | GooseNotice banner (`busy` while it works) | "Disconnected. Your draft is kept; reconnect before sending." · Reconnect |
| A remark beside its subject | GooseNotice `style: "inline"` (`size: "sm"` in cards and lists) | "You can switch models when this turn finishes." |
| Unknown value | Hide it. Never show "—" or "—%" | |

Retry buttons say "Try again" with `refresh-cw`, and the message beside them uses the same words.

### Toolbars

Order: `GooseSearchField` (fills) → filters (`GooseSelect` with `iconName: "list-filter"`, or ghost
selects) → the primary action last. Use 8 between items and md size. In headers, use sm ghost icon
buttons 4 apart.

**The composer** (agent): the character's face (a 28px GooseAvatar, a still portrait that speaks
with the voice; it opens Voice & personality), attach, the folder, then the model trigger, talk and
send at the end. The model trigger opens a picker popup, so it is a button, not a select, and it
reads as held while its popup is open. Send and stop are round: they end the composer.
```qml
GooseButton { size: "sm"; variant: "ghost"; text: model.name; trailingIconName: "chevrons-up-down"
              down: modelPicker.visible; onClicked: modelPicker.open() }
GooseIconButton { iconName: "arrow-up"; hint: "Send"; round: true
                  variant: canSend ? "primary" : "secondary"; enabled: canSend }
```
Send is primary only when it can send: an empty composer shows it disabled, so the view never has two
Ember fills competing (a popup's own primary wins). Jump to latest is a round secondary button with
a level-1 GooseShadow (`radius: jump.cornerRadius`).

### Badges, chips and status

- GooseBadge carries state: accent = live (Running), warning = needs the user, danger = failed,
  success = done, neutral = scheduled or other.
- `dot: true` marks a live, ongoing state (Running, Connected, Healthy). Warning and danger badges
  always carry an `iconName` instead (`user-round` for "Needs you", `timer` for rate limits,
  `circle-alert` for failures), so they never differ from a live badge by hue alone; terminal states
  use one too (`check` for done).
- **Privacy-live states are danger.** A screen recording and the microphone being on are live
  chips in the danger tone, so they read as "something is capturing you", never as a plain status:
  the dock's recording chip (a live dot and the elapsed time) and dictation chip (`mic` and the
  elapsed time). Once the microphone is off (transcribing, sending) the same chip turns accent.
- **Unknown is warning.** A live state whose status can't be read (a recording the recorder can't
  report) shows in the warning tone, with the reason in its tooltip ("Status unavailable").
- **Live chips in the dock** are split pills: the chip (it opens the tool's menu) and a square stop
  segment (a filled stop mark) in the same tone, 2px apart, with square inner corners. Speech is an
  accent chip with its stop while it speaks; muted, a quiet "Muted" chip without a stop. A segment
  between them is another action on the same thing, in the same tone: the recording's camera bubble
  (`webcam`, centred; while the bubble shows, a small dot on the icon's top-right corner, never a
  second leading dot: the chip's live dot is the one mark of the recording).
- **Instant replay is privacy-live too.** While its buffer keeps the last seconds of a screen, it is a
  danger split pill (`rotate-ccw-clock` "Replay"; "Saving" while it saves) whose chip saves rather than
  opening a menu (the key is Alt+F10; a right click opens its menu), and the stop turns it off. A save
  is confirmed by the on-screen indicator ("Replay saved", its length), which shows over a fullscreen
  game where banners don't; the share sheet never opens by itself after a save.
- **Over a game, capture answers on the on-screen indicator.** Banners and the dock are hidden there,
  so instant replay turning on ("Instant replay on", what it keeps) or off, and failing to start or
  save, show on the indicator too, as does a recording started, saved or failing to start while a game
  has the focus (a recording started elsewhere shows on the dock instead, since the indicator would be
  in its first seconds). A recording stopped over a game never opens the share sheet, which would take
  the game's keyboard: "Share last capture" in the capture menu shares it later.
- **In a data table, only an exception gets a badge.** A routine state (Running, Stopped, Finished, Skipped, Scheduled,
  Listening) is plain `textMuted` text in the status column: a page of two dozen Ember "Running" pills would make the
  one thing that needs a look impossible to find. The exceptions are Failed (danger, `circle-alert`), Broken (warning,
  `triangle-alert`) and Restarting (warning, `refresh-cw`); Failed and Broken never share an icon. The Apps and
  Processes tables badge their live states (Working, Needs you) because those are the page's subject.
- GooseStatusDot sits beside a label; it is not a status by itself.
- GooseKbd for shortcuts (GooseKeyHint in legends), GooseIconButton `badge` for counts.

### Entity glyphs

Each of these has one glyph, the same in the dock, Settings, the launcher, menus, notifications
and the agent. Don't give these glyphs to unrelated things; the voice glyphs keep their plain
meaning elsewhere (`mic` is any microphone, as on Settings' input device row and its Capture & voice
page; `audio-lines` a live audio level).

| Entity | Glyph |
|---|---|
| Open GoOSe, the agent (Super+A) | `message-square` |
| Live talk (Super+Ctrl+A) | `audio-lines` |
| Dictation (Super+Ctrl+Space) | `mic`; `audio-lines` while it transcribes or sends |
| Ask by voice (Super+Shift+A) | `mic` |
| Speech (read-aloud) | `speech`; `volume-x` while muted |
| GoOSe applications, the launcher (Super+D), and app headers | `goose`, the OS mark (GoOSe's own glyph; `bird` is only the Lucide bird) |
| Desktop tools (the dock's tools popover) | `layout-grid` |
| Settings (Super+,) | `settings-2` |
| Task manager (Ctrl+Shift+Esc) | `activity`; its Startup page and palette entry (Startup apps) `power`, its Services page and entry `wrench` |
| System check (Settings, the palette) | `circle-check` (`activity` is the Task manager's) |
| Processor (CPU) | `cpu` |
| Memory | `memory-stick` |
| Graphics processor (GPU) | `gpu` |
| Storage (a disk) | `hard-drive` |
| Network | `network` |
| Notifications | `bell`, `bell-off` while quiet; `bell` also stands in for a sender without an icon |
| Lock (Super+L) | `lock-keyhole` |
| Phone | `smartphone` |
| Share | `share-2` |
| Replay | `rotate-ccw-clock` |
| Present | `presentation` |
| Mirror | `cast` |
| Camera bubble | `webcam` |
| Draw on screen (Super+Shift+I) | `pen-line` |
| Spotlight | `flashlight`; the laser pointer `circle-dot` |
| Shortcut keys on screen (Super+Shift+K) | `keyboard`, as the keyboard shortcuts guide |
| A minimized window, and Minimize (Super+H) | `minimize-2` |
| Notes (Super+N) | `notebook-pen` |
| Opens another app | `external-link` (GooseRow `external: true` draws it) |

- Settings' pages and rows follow the table: Agent is `message-square` (and so are the agent's
  read-aloud replies), Launcher `goose`, Lock screen `lock-keyhole`, Live talk `audio-lines`, speech
  playback `speech`. A workspace is `layers`, as on the window switcher's workspace badge, never
  `layout-grid`.
- A state of an entity changes its glyph only where the table says so (dictation, speech,
  notifications); color carries the rest (see [Badges, chips and status](#badges-chips-and-status)).
- **A minimized window keeps its place in the dock**, never by color alone: each one is a hollow
  `textSubtle` ring under the app's icon where an open window has a dot (the Ember bar never marks it),
  the icon turns `textSubtle` once all of the app's windows are minimized (hover and press still lift
  it), and the tooltip says "Minimized". The window chooser gives its row a `textMuted` title and
  `minimize-2` where the check would be (lit, its legend reads "Enter Restore"), and Alt+Tab badges its
  tile with `minimize-2`.
- **The minimized slot** (`MinimizedWindows`) is where those windows live in the dock: the end of the center
  island, after the running apps and behind its own divider, empty (and the divider gone) while nothing is
  minimized. One 40px button per window from the current workspace, the most recently minimized first, at
  most four. Each button's icon is faded to 0.55 and lifts to 1 on hover and press; it carries the
  `minimize-2` corner badge (a pill cut out of the icon by a ring in the island's colour, where an app's
  count sits) and the hollow ring under the icon. That fade is not the disabled look (`disabledOpacity`,
  which says "unavailable"): the window is one click from back, so the cue is the badge plus the ring and
  the fade only lowers its weight beside the running apps, which is why it lifts when the pointer shows
  intent. When more are minimized than fit, the last button is "+N" (the badge too, so it is never taken for
  a running app's, and its label sits just below the badge so the digit stays whole). It opens a chooser
  titled "Minimized windows" with the rest ("3 windows"), Enter restoring the cursor's row.
- **The left island** holds the goose mark, the workspaces and, after them, the background-apps slot
  (windowless apps such as Steam or Docker, with a neat Quit); it never holds a window's button. The right
  island holds live activity, the desktop tools, then the **Notes button** (`notebook-pen`, after the
  tools): a dot under the icon for each open note window and a ring for a minimized one, as an app's
  button marks its windows, and a tooltip of "Notes", its shortcut and the counts ("Notes · Super+N · 3 open ·
  1 minimized"). Super+N opens this browser on the focused screen, over a fullscreen app or game too (the island
  shows until the card closes); its All notes button opens the library window. Note windows are never apps in
  the center island or in Alt+Tab; the button's card is the browser of every note: the cursor row is the
  one Ember mark (pill and bar), a window's state is a neutral badge (`On screen` with its dot, `layers`
  with a workspace, `minimize-2` for minimized), a closed note reads muted, and a note the app cannot read
  (over 1 MiB, not text) is muted too, with its reason in place of a preview, and does nothing when chosen.
- **`lock-keyhole` has one more meaning: read-only.** A row the user cannot change shows it where its switch would be
  (Startup and Services: a session service that is needed, a system service), with the reason in a tooltip and as the
  first line of its menu. It is the only second use of an entity glyph, because a lock is what a read-only row is.
- **The same thing has one name and one glyph on every page.** The Task Manager's Startup and Services pages use the
  names and glyphs of the Apps page ("GoOSe agent" with `message-square`, the launcher with `goose`; a service with no
  glyph of its own gets `box`, as an app does), with the unit's own description as the subtitle or tooltip, and
  the palette and Settings use the entity table above.

### Key legends

A legend tells keyboard users what the keys do: a launcher or chooser footer, a form's send keys, the
live talk card. Every one is built the same way.
- Each entry is a `GooseKeyHint`: the chips first, then one verb in sentence case ("Enter Open",
  "↑ ↓ Navigate", "Ctrl Enter Send", "Esc Not now"). No "to send" or "for later" phrasing, and no verb
  before the chips. (A sentence that names a shortcut, such as Settings' "Open with [Super] [,]", is
  not a legend: it keeps an inline GooseKbd.)
- **One action, one name.** A hint for an action whose button is in view uses that button's label
  exactly ("Esc Not now" beside Not now, "Ctrl Enter Send" beside Send), so one action never reads
  under two names. Keep both short: shorten the button rather than lengthen the hint. When the
  button's label changes with its state ("Try again" after a send that didn't go through), the hint
  changes with it.
- Spell keys as GooseKbd does: Enter (never Return or ↵), Esc, Del (never Delete), arrows as ↑ ↓ ← →. GooseKbd normalises
  what it is given, so data-driven labels agree by themselves; write new literals that way too.
- Hints in a row sit `Theme.s4` apart (`Theme.s3` in a tight popover such as the window chooser,
  `Theme.s5` on the roomy live talk card); a legend on both ends of a footer puts navigation on the
  left and the action on the right.
- The verb is `textSubtle` meta. Where the keys are the surface's only controls (a click-through
  panel), set `essential: true` for `textMuted`.
- A legend that only fits with room to spare hides as a whole (measure it while hidden: the hints
  measure by intent), never one hint at a time.
```
  [↑] [↓] Navigate                                              [Enter] Open   <- launcher footer
  [↑] [↓] Choose   [Enter] Focus   [Esc] Close                                 <- window chooser
  Decline             [Esc] Not now   [Ctrl] [Enter] Send   (Not now) (Send)   <- input window
```
Each hint names its button: on an unconfirmed answer the input window's Ctrl+Enter reads Try again.

### Presenting overlay

Drawing on screen, the laser pointer, the spotlight and shortcut keys on screen are one Quickshell instance of
their own (`~/.local/lib/goose-present-overlay`, steered by `desktop-present-overlay`), shown to an audience
over whatever is presented. Its rules:
- **It never takes the keyboard** (`WlrKeyboardFocus.None`), so a clicker's keys always reach the slides. Its keys
  are a Hyprland submap while drawing (goose-ink: P H A R L S E tools, 1–4 inks, − and = size, C clear, Ctrl+Z
  undo, Esc done). The draw tools take the pointer; the laser and the spotlight let clicks and scrolling through.
- **The toolbar** floats at the top of the screen (drag it by its `grip-vertical`): the seven tools and the four
  inks as md controls with their key in the corner (`fontMicro`, `textSubtle`; `accentText` on the selected one),
  then Undo, Clear (`trash`) and a secondary **Done**. The key keeps its corner: the glyph (`iconSm`) or the ink's
  dot is centred in the rest of the button, 4 px up and to the left, so the two never touch. An `overlay` surface
  with its hairline and GooseShadow 2, `radiusLg` corners round `Theme.s1` padding, so they stay concentric.
  Selected tool and ink: `accentSoft`, as a selected icon button.
- **Strokes** take the [ink tokens](#color). The highlighter is drawn once into a layer at 35%, so where it
  crosses itself it blends once; a click with the pen leaves a dot twice the line across.
- **The spotlight** dims to `Theme.bg` at 72% outside a soft circle (a 28 px feather) and fades with the motion
  setting. It has its own switch: turned on while drawing, turning it off goes back to the tool in hand with the
  drawing kept, and drawing never starts with it (nor with the eraser). **The laser** is an ink dot with a glow and
  a trail that thins out over 320 ms (no trail with motion off); the arrow hides on its screen, so the dot is drawn
  over the toolbar too.
- **Shortcut chips** sit at the bottom centre, above the dock: keycaps (`control` fill, `lineStrong` hairline,
  `radiusMd`, `fontTitle` medium, so a room can read them) `Theme.s2` in from every edge of an `overlay` chip whose
  corners are `radiusMd + s2`, so they stay concentric; the same shortcut again counts on its chip (×3); each fades
  1.8 s after its last press. Only shortcuts and named keys ever show, never typing.
- **Layers.** Both surfaces are on the Overlay layer; the drawing's has `order` 1, so other Overlay-layer surfaces
  (menus, the volume display) stay above it. Notifications are not among them: goose-notify's cards are on the Top
  layer, under the drawing (and dimmed by the spotlight). Never `no_screen_share` on either: the mirror and recordings
  must show them.

### Notification cards

goose-notify (`~/.local/lib/goose-notify`, a Quickshell instance of its own that owns `org.freedesktop.Notifications`)
draws every app's notifications as cards (`NotificationCard.qml`), up to three at the top right of the focused screen,
12 px from the top and 18 px from the right, 10 apart, newest on top; more wait and show as a quiet "N more in the
center" line. The window is on the Top layer (the drawing overlay stays above), takes no keyboard focus and its input
mask covers only the stack.
- **A card** is 380 wide: `overlay`, `radiusLg`, a `line` hairline drawn over the fill (`danger` for a critical one),
  `GooseShadow` level 2, padding 12 by 14. The app line (`fontCaption`, `textSubtle`) holds the app glyph at 14, the
  app, "· label" (the `x-goose-label` hint) and the age; the X (ghost, sm) takes the age's place on hover. Under it
  a 40 px lead (a circle for a message from a person, a `radiusMd` tile for anything else; the app's glyph on a
  `control` tile, `dangerSoft` with a `danger` glyph when critical) and the text column: the summary (`fontBody`
  semibold) with "3 new" in `textSubtle`, then the body (up to four lines, only b, i, u and line breaks kept) or,
  for a conversation, its last three lines (the newest in `text` at `fontBody`, the ones before in `textMuted`
  then `textSubtle` at `fontSmall`), a row of 56 px thumbnails with a "+N" tile, and the action buttons on the
  text column's edge.
- **Actions.** `default` is the card's own click, never a button. Up to three buttons: the first `secondary` sm, the
  rest `ghost` sm. A Messenger conversation gets Reply first, with a `GooseKbd` "Super+." (the kit has no Lucide `reply`
  glyph, so `undo-2`); it opens quick reply in the same process and runs no action.
- **Pointer.** Left click runs `default` (a card without one dismisses), middle click runs `default`, right click
  dismisses. Hovering the stack holds every timer.
- **Click brings the app forward.** Running `default` (a left or middle click, or the center's invoke) also brings the
  app's window forward, as the dock does: the click happened on the shell, so the app's own `set_focus` has no
  activation token and the compositor ignores it. A window minimized with Super+H is restored, never focused. An app
  with no window yet (hidden in the tray, starting) is waited for about five seconds. The buttons never move focus.
- **Time.** The app's `expire_timeout` (-1: 6 s, 4 s for low urgency, never for critical; 0: never), shown as a 2 px
  hairline on the bottom edge. An expired card leaves the screen and stays in the center's history; the app hears
  "expired".
- **Motion.** In: a fade, a 6 px rise and 0.98 to 1 over `durBase`, only for a new notification (a replace updates
  the card in place and restarts its timer). Out: a fade over `durFast`, then the others slide up over `durBase`.
  All gated by `Theme.motion`.
- **Images** are never fetched: a lead or a thumbnail is a file or an image the server decoded. Its corners are cut by
  a shape in the card's own fill (no shader), so it draws the same in the software renderer.
- **Modes.** Game and Do not disturb keep routine cards off the screen (critical ones show); presentation keeps
  everything off, critical included, except Presenting's own notices (app `Presenting` and category
  `goose.presenting`, both). A hidden notification is still tracked and in the history (it can still act), and never
  pops up when the mode ends; the dock's bell shows a dot until the center is next opened.
- **Accessibility.** A card's accessible name says what it is ("Message from Mina Park"); every button has a name.

### Quick reply

Super+. (and a card's Reply) opens quick reply (`QuickReply.qml` in goose-notify, design C "Focus"): the
conversations of the last few hours from Messenger, the chosen one as a big card with its last messages and the reply
field inside it, two smaller cards above and two below. It is a palette-like overlay, not a popup, and a toggleable
chat: it stays up after a send until it is closed:
- **Window.** A `PanelWindow` on the focused screen, all anchors, Overlay layer, namespace `goose-quick-reply`;
  `WlrKeyboardFocus.Exclusive` while open and `None` (with an empty mask) the moment it starts closing, as the
  launcher does. A full-screen `scrim` dims the screen; a click outside the cards closes it, and popup-dismiss.lua
  closes it for a click on another monitor (the `goose-notify:dismiss` shortcut). It enters like the palette: a fade,
  a 6 px rise and 0.98 to 1 over `durBase`; it leaves with a fade over `durFast`.
- **Column.** Centred, `px(600)` wide, the focused card near the top third whoever is focused (the cards above grow
  upwards, the ones below downwards).
- **Focused card.** `overlay`, `radiusXl`, an `accentLine` hairline, `GooseShadow` 2, padding 20 (`s5`). Header: a
  64 px avatar (the photo, else initials on a muted tile, a group the Lucide `users` glyph) with the network badge,
  the name in `fontTitle` semibold, "WhatsApp · 2 min" in `fontSmall` `textMuted`, and "1 of 5" in `textSubtle` on
  the right. Then up to three bubbles, newest last: incoming in `raised`, own in `controlPressed`, `radiusLg`, a
  group's sender in `accentText` caption above the line. Then the field, **strictly below the messages**: 44 high,
  `sunken`, with the focus ring, "Reply to Mina", a trailing chip with the network dot (`success` WhatsApp, `info`
  Telegram) and name; Shift+Enter grows it to four lines.
- **Small cards.** 520 by 52, `raised`, at 72% (the nearer) then 42% opacity: a 30 px avatar, the name, the last
  line ("You: …" for one's own) and the time. A click focuses one.
- **Legend.** `GooseKeyHint`s under the column: "↑ ↓ Choose", "Tab Network", "Enter Send", "Esc Close".
- **Keys.** The field has the keyboard from the first frame, so the first key is never lost, even before the list
  arrives (typed text joins the conversation that comes up). ↑ and ↓ move without wrapping, Tab cycles a person's
  networks from the reply network, Enter sends. An empty Enter does nothing. Super+. toggles: it closes the overlay
  when it is up and opens it otherwise (a card's Reply only opens or moves). **Esc closes with one tap**, from
  anywhere in the overlay, while a send is out and with a draft of several lines (the draft stays).
- **Sending.** The overlay stays. The field empties and the words appear at once as the last own bubble of that
  conversation (the oldest of the three drops); the conversation stays focused even when the core moves it to the
  top of the list, and the list is read again at once and 1.5 s later so the core's copy replaces the bubble shown
  (never a second bubble, whatever line breaks or blanks the words had: the core keeps them as one line). The bubble is the confirmation: there is no toast while the overlay is up. A quiet
  `GooseToast` ("Sent to Mina · WhatsApp", 1.6 s, no keys, no pointer, top centre of that screen) is only for a
  send that ends after the overlay was closed. A request that fails keeps the overlay and the text, with a `danger`
  line under the field, "Couldn't send: …". Drafts are kept per conversation, in memory only, until sent.
- **Live.** While up it reads the list every 4 s: new lines of the focused conversation appear without moving the
  focus or touching the field's text or cursor. A Messenger notification for the focused conversation of an open
  overlay gets no card, nor a queued one that waited for a slot (the person is looking at it; it is in the history
  and counts as seen, even under Do not disturb); other conversations' cards pop as usual. A conversation that
  falls out of the core's list while it is focused stays until the person moves away.
- **States.** "Nothing in the last 3 hours" and "Messenger isn't running" (`GooseEmptyState` in a card of the focused
  card's size). While presenting the bubbles and previews are hidden ("Messages are hidden while presenting"); names
  and the field still work.
- **Privacy.** Nothing logs a name, a line, a draft or the token; showing messages reads nothing on the networks;
  only a send marks the chat read.

### Times and durations

Moments and lengths of time read the same everywhere. Use `GooseStyle` (Theme-free plain JS, so the
shell has it too); never format them locally.

| Call | Gives | Use |
|---|---|---|
| `GooseStyle.relativeTime(epochSeconds, nowMs)` | "Now", "5 min", "3 h", "2 d", then "Sep 26" ("Sep 26, 2025" in another year) | When something happened, in list meta: History, notifications, agents |
| `GooseStyle.relativeTime(epochSeconds, nowMs, {ago: true})` | "Just now", "5 min ago", "3 h ago", "2 d ago", then the date | Running text that starts with the moment: "5 min ago", "Just now" |
| `GooseStyle.relativeTime(epochSeconds, nowMs, {ago: true, midSentence: true})` | "just now", "5 min ago", "3 h ago", then the date | After other words: "Last report " + …, "Last activity " + … |
| `GooseStyle.relativeTime(epochSeconds, nowMs, {midSentence: true})` | "now", "in 5 min", "5 min", then the date | A moment ahead after other words: "Preview expires " + … |
| `GooseStyle.midSentence(text)` | The text with a leading "Just", "In" or "Now" lowered; anything else unchanged | relativeTime's wording you already hold: "Last seen " + midSentence(stamp(value)) |
| `GooseStyle.duration(seconds)` | "45 s", "1 min 30 s", "5 min", "1 h 5 min", "2 d 3 h" | How long something took or has run: stats, goals, agents' time on the clock |
| `GooseStyle.shortDate(epochSeconds, nowMs)` | "Sep 26" ("Sep 26, 2025" in another year) | A calendar day on its own |
| `GooseStyle.clockTime(epochSeconds)` / `{seconds: true}` | "14:02" / "14:02:09" (24 hour, the viewer's time zone) | A time of day: when a service started long after login, a log line |

- Moments are epoch seconds (a Date works too); `0`, `null` or junk give "" (hide the meta, never a
  dash). Units floor: 59 s is still "Now". Moments ahead read "In 5 min", "In 3 h", "In 2 d".
- Pass a ticking clock as `nowMs` (a property your view updates every 30–60 s) so bindings refresh;
  without it the text is computed once.
- Durations show at most two units and leave out the smaller one when it is zero ("1 h", never
  "1 h 0 min" or "1 h 60 min"). Set times in tabular figures (`font.features: { "tnum": 1 }`) where
  they tick.
- After other words, word the moment with `midSentence` (the option, or the function on text you
  already hold), never a local regex: it lowers only the words that start a sentence, so "Last
  report just now", "Preview expires in 5 min" and "Last seen Sep 26" all read right. It gives ""
  for nothing, so hide the whole phrase then: `ago ? "Last report " + ago : ""`.

### Sizes, rates and shares

Machine numbers read the same everywhere. Use `GooseStyle` (Theme-free plain JS); never format them locally.

| Call | Gives | Use |
|---|---|---|
| `GooseStyle.bytes(n)` | "0 B", "512 B", "1.4 KB", "9.6 GB", "64 GB" | A size or amount of memory, disk or traffic |
| `GooseStyle.rate(n)` | "4.1 MB/s", "0 B/s" | Bytes per second |
| `GooseStyle.percent(x)` | "0%", "0.4%", "12%" | A share (x is already 0..100) |
| `GooseStyle.frequency(mhz)` | "800 MHz", "2.1 GHz" | A clock speed |

- Base 1024 with the units B, KB, MB, GB and TB; one decimal below 10, whole numbers from 10 up ("9.6 GB",
  "64 GB"); a value that rounds up into the next unit carries ("1.0 KB", never "1024 B" or "10.0 GB").
  A space before the unit, like the rest of the kit ("5 min", "212 GB").
- `percent` reads a tiny share as "0%" (below 0.05) and one decimal below 10 ("0.4%", "9.6%"), then whole numbers.
  `frequency` is MHz below a gigahertz.
- All four return `""` for null, undefined, NaN, Infinity, a negative or junk (a boolean or an object too), so a
  view hides the value: `text: GooseStyle.bytes(mem)` and a hidden empty label, never a dash.
- Set changing numbers in tabular figures (`font.features: { "tnum": 1 }`).
- Two chart helpers sit beside them for the graphs (`niceCeiling(value, binary)` and `chartPoints(...)`); they are
  GooseSparkline's and GooseHistoryGraph's internals, there so a test can reach them.

### Character picker

The cast is a set of characters, not a style setting, so pick one the way you pick a person. The
Character page of Voice & personality, top to bottom: the cast, the roleplay strength, the stage,
then Adjust response.
```
+-- GoosePopup "fill" over the chat column -------------------------+
| Voice & personality                                     [...] [x] |
| Who answers, and how it sounds.                                   |
| Character   Voice   Indicator   Corrections                       |  GooseTabs
|    (o)        (o)        (o)         (o)          (o)             |  GooseCharacterCard x 5 (avatar 48,
|   GoOSe      Honk      GLaDOS     SpongeBob     Sterling          |    40 narrow; archetypes when wide)
| Roleplay strength              [ Light | Playful | Full ]         |  label + GooseSegmented with icons (a
| The character's voice and humor, kept brief.                      |    select when narrow), its description
| +---------------------------------------------------------------+ |
| |  (O)   GoOSe                                                  | |  stage: GooseCard level 1. A VoiceOrb
| |        (goose) The guide                                      | |    (72-104, bodyScale 1.15), name (20),
| |        Clear, calm help that gets things done.                | |    emblem + archetype, tagline, traits
| |        [Clear] [Calm] [Direct]                                | |    as sm GooseBadges
| |  Wit ===--   Warmth ===--   Brevity ====-   Whimsy ==---      | |  the character sheet (1-5)
| |                        [ My laptop fan is loud all the time. ] | |  a sample chat in the transcript's
| |  Something is keeping the processor busy: a browser tab ...   | |    look: the prompt in a bubble, the
| |  [> Listen]  In the desktop voice                  < 1 / 2 >  | |    reply as reading text
| +---------------------------------------------------------------+ |
| [=] Adjust response  Balanced length · Direct tone          [v]   |  a disclosure GooseRowGroup
| (/) Unsaved changes                     [Revert] [Save changes]   |  the save bar, only while it has work
+-------------------------------------------------------------------+
```
- The selected card is marked by its avatar's accentLine rim and a white name; never a filled card.
  The chosen card breathes and a hovered one says hello (`animated: selected || hovered`, `speaking`
  on hover); the others are still portraits.
- The sample follows the roleplay strength: `light`, `reply` (Playful) or `full`, and at Full the
  character opens with its greeting. The facts never change between them.
- The stage orb speaks while the sample plays (`phase: "speaking"`, `level` from the player); Listen
  plays it in the character's own voice when it has one.
- Picking a character with its own voice switches to that voice and says so inline, as a GooseNotice
  (`style: "inline"`, `audio-lines`): "Switched to SpongeBob's own voice." with a way back named after
  the voice it replaced ("Keep Kristin"; "Undo" when narrow; accessible name "Keep my current voice").
  A character without one speaks in the current voice ("Speaks in Kristin's voice for now." · Change
  voice).
- Serious, urgent or sensitive moments drop the act whatever the strength (see
  [Characters.js](#charactersjs)).
- Settings may show the cast as a grid of cards with archetypes (`showTitle`), 5 across when there is
  room and 3 + 2 (second row centred) when narrow, as in Gallery.qml.

### Narrow layouts

Below about 560px a surface reflows; Gallery.qml shows it at 420px.
- The sidebar becomes an icon rail (`GooseNavItem { compact: true }`).
- Row-trailing GooseSegmented controls become `GooseSelect { size: "sm" }`: a GooseChoice does it
  with `compact: narrow`.
- Form grids drop to one column.
- Layouts never shrink a button below its natural width, so secondary text actions collapse to icons:
  `display: AbstractButton.IconOnly` on the same GooseButton (its label becomes the tooltip and stays
  the accessible name), or a GooseIconButton with a `hint`.
- Side-by-side states stack, with horizontal dividers.

### QML and layout pitfalls

Each of these has frozen or broken a GoOSe surface once.
- **Implicit widths.** A layout item without `Layout.fillWidth` stays at its implicit width, so a long
  heading beside a button can force a narrow sheet wider than its viewport. Let titles fill (up to
  `Math.ceil(implicitWidth)`) and elide; the ceiling also stops a label from eliding when the layout
  rounds its width down.
- **Measure by intent.** Never bind `visible` to a width comparison with something whose width
  depends on visible children: it loops. Kit controls measure by intent (GooseButton, GooseBadge), so
  `visible: row.width >= button.implicitWidth` is safe, and no hidden measuring copy is needed.
- **Hidden slots stay hidden.** A container whose `visible` follows its children (`visible:
  children.length > 0`, `visibleChildren`) can never show a child that starts hidden. Keep slots
  visible and turn their gaps into margins, as GooseRow, GooseNotice and GooseEmptyState do.
- **Loaders around negative margins.** A Loader around rows that use negative `Layout` margins (inset
  rows reaching into the padding), inside a layout, can fail to settle and freeze the UI. Use a plain
  column with empty Repeaters instead.
- **Inline components and `ComponentBehavior: Bound`.** Instantiating an inline component declared in
  another file hangs when that file has `pragma ComponentBehavior: Bound`. Inline components used
  only inside their own file, and top-level files, are fine.
- **Hidden Quickshell windows.** Their items stay `visible`, so a loop must also check its window
  (`Window.window.visible`), as the kit's loops do (spinner, skeleton, status dot, progress, orb).
- **Software clipping.** The software renderer paints QtQuick Shapes outside an ancestor's clip. Kit
  shapes (GooseSpinner, the VoiceOrb fallback) draw through a layer there; give your own Shapes in a
  scrolling area `layer.enabled: GraphicsInfo.api === GraphicsInfo.Software`.
- **Loader `item`.** Inside a Loader's `sourceComponent`, an unqualified `item` is the Loader's own
  `item`, not an outer id named `item`. Reach outer items through the Loader (`tipLoader.parent`).
- **Binding loops through the kit.** Never compute a GoosePopup's `placement` from its `anchorItem`,
  and drive a controlled GooseSegmented or GooseTabs with a Binding, not a plain property binding
  that the first click removes.

---

## 6. Motion

| Token | ms (subtle) | Use |
|---|---|---|
| `durFast` | 110 | Hover, press, color, opacity, focus ring |
| `durBase` | 160 | Popups in, toggles, tabs and segmented slides |
| `durSlow` | 240 | Panels, page changes, value changes (progress, ring meter, orb phase blends) |
| `durEmphasis` | 320 | Hero moments only |

- `easeStandard` (OutCubic) for most things. `easeEmphasized` (bezier 0.2, 0, 0, 1) for entrances and indicator slides.
- **Modes:** Settings > Motion writes `subtle | reduced | off` to `~/.config/xhr1s-desktop/motion-mode`.
  Reduced halves the durations and stops loops (`richMotion` false). Off makes every duration 0.
  `GOOSE_REDUCE_MOTION=1` acts as Off.
- **Gate every Behavior:** `Behavior on color { enabled: Theme.motion; ColorAnimation { duration: Theme.durFast } }`.
- **Loops** (orb, shimmer, status pulse, indeterminate progress) run only with `Theme.richMotion`,
  while visible and while their window is shown. Spinners keep their speed (760 ms per turn) and rest
  as a static arc when motion is off.
- **Popups** enter with a fade, a 6px rise and a 0.98 → 1 scale over `durBase`. A `"center"` or
  `"fill"` popup exits with a fade over `durFast`; a `"fill"` popup's backdrop only fades: it never
  rises or scales, so the region stays covered. Anchored popups (`"above"`, `"below"`: pickers) are
  menu-like and close at once (`closeInstantly`). Menus and select lists open with a fade and a 0.97
  scale (from the bottom when they open upward) and close at once, so a menu never lingers over the
  action just chosen.
- **Shell popovers** (GoosePopoverFrame) enter and leave like popups, growing from the dock; a chooser
  uses the menu flavour. Guard timers finish a stalled transition, because offscreen and under load
  animations can run slower than wall time.
- Slides (segmented pill, tab bar) animate only when the choice changes, never on first layout or resize.
- Don't animate list layout or use springs, and don't animate tints to `"transparent"` (use `Theme.clear`).

---

## 7. Accessibility

**Focus.** Keyboard focus shows `GooseFocusRing`: 2px `Theme.focus`, 2px outside the control, following
its radius. List items (GooseRow, GooseNavItem) draw it inset. A mouse click shows no ring. Text inputs
show the ring only for Tab, Backtab or shortcut focus.

**Keyboard**

| Where | Keys |
|---|---|
| Everywhere | Tab / Backtab move between controls |
| Segmented, tabs | One tab stop; arrows move; Home / End; the new choice is announced |
| Stepper | One tab stop; Up / Down step, Page Up / Page Down step ten, Left / Right step unless editable; typing commits on Return or when focus leaves |
| Rows, nav items, buttons, character cards | Space, Return, Enter activate |
| Table header | Each sortable heading is a tab stop; Left / Right move between headings; Enter and Space sort |
| Data table | The list owns one cursor (`current`): Up / Down / PageUp / PageDown / Home / End, Enter or Right / Left to expand and collapse, `*` or Shift+Right to expand everything under a tree row, Delete to act, Space to flip a row's switch (Startup and Services), Menu or Shift+F10 for the context menu; the rows themselves take no focus |
| Popups | Escape closes; Return fires `submitted()` unless a focused button takes it; the body scrolls to the focus |
| Dialogs | Return accepts a primary dialog; a destructive one opens with Cancel focused, so Return cancels; Escape rejects |
| Text | Right click, Shift+F10 or the Menu key opens the edit menu; in a search field Escape clears first |

**Names.** Every control needs an accessible name. Components set it from their text. Set it yourself
on icon-only controls (GooseIconButton `hint`), bare GooseSwitch, GooseSegmented, GooseChoice,
GooseSlider, GooseStepper and selects without a visible label. A GooseButton collapsed with `display: IconOnly`
keeps its label as its name. GooseField names its control from its label. GooseStatusDot and
GooseProgress need `label`.

**Roles.** A danger or warning GooseNotice is an alert (`Accessible.AlertMessage`), so screen readers
announce it; other notices are static text. A GooseToast is announced once, politely, when it shows.
Table headings are column headers and table rows are rows; a graph is a `Graphic` named by its label and its
current value. A `current` GooseRow and a picked one (`selected`) report
`Accessible.selected`. Character cards are radio buttons.

**Contrast** (WCAG ratio):

| | on bg | on surface | on overlay |
|---|---|---|---|
| `text` | 16.3 | 15.3 | 14.0 |
| `textMuted` | 8.5 | 7.9 | 7.3 |
| `textSubtle` | 5.2 | 4.8 | 4.4 (meta only) |
| `accentText` | 9.3 | 8.7 | 8.0 |
| `warning` | 11.9 | 11.2 | 10.2 |
| `danger` | 8.2 | 7.7 | 7.0 |

`textOnAccent` on `accent` is 7.0 (on solid `danger` 7.9), and badge text on its soft fill is
5.5–8.3. Control boundaries meet 3:1 (WCAG 1.4.11): unchecked checkbox and radio edges
(`lineControl`) are 3.1–3.2:1 on every surface; an off switch is identified by its `textMuted`
thumb.

**Never color alone.** Status pairs color with an icon or label. Errors show an edge, an icon and text.
The voice orb's error state adds a rim and double-beat rings, not just red.

**Disabled.** Disabled means 40% opacity and no hover, so no tooltip appears. Explain unavailable
actions in visible text.

**Targets and scale.** Interactive targets are at least 28px and rows at least 44px. The one exception is the
dense row of a [data table](#data-tables) (`Theme.rowDense`, 36px): the table's header is 28px, the disclosure
chevron's target is 28px, and the whole 36px row is the pointer target, so no target is below 28px. Check every
surface at 125% interface size: everything scales through tokens, and text elides instead of clipping.

---

## 8. Voice orb and characters

### VoiceOrb (the talk indicator)

```qml
VoiceOrb { width: 112; height: 112; phase: session.voicePhase; level: audio.level
           skin: Characters.skin(personality.preset); running: panel.visible }
```
| Property | Notes |
|---|---|
| `level` | Raw 0..1 audio level (mic while listening, TTS while speaking). It is smoothed internally: feed it at audio rate |
| `phase` | `idle · listening · transcribing · thinking · preparing · sending · speaking · paused · error` (unknown = idle) |
| `skin` | A `Characters.skin(id)` object or a character id. Listening always uses the pale "you" palette (`Characters.listeningSkin()`), never a character's skin, so the turn change shows for GoOSe too. The change blends in OKLCh (lightness and chroma move linearly; the hue turns the short way unless that crosses green), so a cool skin warms up through rose and never passes through grey |
| `running` = visible | Bind it to the panel's visibility; time advances only while running, visible and the window is shown |
| `seed` | A time offset so orbs side by side don't move in lockstep |
| `bodyScale` = 1 | 0.7–1.4; portraits use 1.2 |
| `label` | Overrides the accessible name; the default is `phaseLabel` ("Listening", "Preparing speech"…) |
| read-only | `coreRadius`, `mood` (idle, listening, thinking, speaking, paused, error), `phaseLabel`, `usingShader` |

| Phase | Look |
|---|---|
| idle | One dim ember with soft clouds; a 4.5 s breath |
| listening | The pale, white-hot "you" palette, rim-lit glass, a tick dial that grows with your voice (one crisp ring below ~120px), rings on syllable onsets |
| transcribing, thinking, preparing, sending | Tightened body, an orbiting comet with a tapering tail, a faster inner swirl; level ignored |
| speaking | The character's skin, a hot core, broad bloom, rounder pulses and rings following TTS |
| paused | Desaturated and still |
| error | An alarm red from `danger` (chroma-boosted, blue held back), a lit rim, a double beat with a ring per beat (a still ring in reduced motion) |

- **Size.** The body is 0.30 × the shorter side; glow, dial, comet and rings use the rest. Give it room
  rather than clipping it. A good desktop size is 112; 28–160 works. Below ~110px the glow and rings
  barely show, so the body grows (0.375 × at 40px, capped at 0.42 × for portraits) and the orbit moves
  out with it; below ~120px the listening dial is one crisp ring while speaking keeps a soft bloom: a
  small listening orb and a small speaking one differ by shape as well as color.
- **Turn-taking.** Listening (the user's turn) is always the "you" palette plus the dial or ring;
  speaking (GoOSe's turn) is always the character's skin plus bloom. Never rely on the capsule's label alone.
- **Cost.** Each orb runs its own clock while visible and allocates nothing per frame. Avatars are
  still portraits at rest and build no orb; only a speaking (or `live`) avatar runs one. In the
  software path a VoiceOrb costs 14 to 16 MB, a still 28px avatar about 2 MB.
- **Motion.** Rich motion animates everything. Reduced motion freezes the pattern while the glow still
  follows the level. Off shows a still orb.
- **Renderers.** On the GPU it is `shaders/voice_orb.frag.qsb` (0.01 ms at 200px on an RTX 4060). In
  software, or if the shader fails to load, a layered fallback shows the same phases (the error state
  has no beat rings there). In software the fallback is drawn into a layer, so a clipping ancestor (a
  Flickable or a popup's scrolling body) clips it, and its bloom ends at the inscribed circle like the
  shader's light.

### The desktop talk indicator

A click-through overlay above the dock's right island, on its right edge, that shows dictation
(listening, transcribing, sending) and spoken replies (preparing, speaking) through a VoiceOrb. Your
words wear the "you" palette; a character's turn wears its skin; read-aloud in the plain desktop
voice wears GoOSe's own and names no character. Three styles (`indicator_style` in
`goose-voice.json`); the Indicator page of Voice & personality uses the same names and copy:

| Style | Copy | Composition |
|---|---|---|
| Pulse (default) | "The living orb with a status label." | A 112px orb overhanging a 48px pill capsule (`overlay`, `line` hairline, GooseShadow 2) that starts at the orb's centre. Text starts at 0.95 × the orb size + 4: the title in fontBody medium ("Listening") and the detail in fontCaption `textMuted` with tabular figures ("To GoOSe · 0:07"). Right padding 20 |
| Capsule | "A compact pill with a mini orb and a waveform." | A 44px pill with the same fill, edge and shadow: a 36px orb inset 4, a 16-bar waveform in the turn's color (3px bars, 3px gaps; the voice flows out of the orb), then the elapsed time or a one-word label in fontSmall, medium while listening. Right padding 16 |
| Bloom | "Just the orb: no text, maximum ambience." | A 136px orb alone, floating 16px higher, its light spilling into the corner. The phase and detail are its accessible name |

- **Light.** Around a Pulse or Bloom orb the desktop lights up: a soft dark pool under it (so the
  light reads over bright wallpapers), an aura in the skin's glow color that swells with the voice,
  sonar rings on voice onsets (rich motion only) and a one-shot flare as it appears.
- **Entrance and exit.** It blooms in over `durEmphasis + durBase` (the orb grows in, Pulse's capsule
  unrolls from behind it, then the text) and leaves over `durSlow`. Phases that hand over within 320
  ms (sending, then a spoken reply) never blink, and a new phase's text settles with a 4px rise.
- **Geometry.** The window has a fixed size per style with the composition on its right edge, so text
  and phase changes never resize the layer surface, and it never takes input or focus.
- **Failures** show for 2.6 s in the error look and say what to do next ("Dictation didn't finish" ·
  "Try again with Super+Ctrl+Space"); Capsule swaps its waveform for a `circle-alert` icon.
- Sentence case, no ALL CAPS; only Capsule has bars. Gallery.qml shows all three (`TalkIndicator`,
  `TalkCapsule`, `TalkBloom`); the shell's `VoiceIndicator.qml` is the real thing.

### Live talk

Hands-free live talk (Super+Ctrl+A) has its own stage in the same voice corner; the bottom centre
belongs to the volume, brightness and microphone display. A 176px VoiceOrb straddles the top edge of
a 440px card (`overlay`, radiusXl, `line` hairline, GooseShadow 2) and answers both sides: the "you"
palette with the microphone level while you speak, the character's skin with the speech level while
it replies. In the card, centred:
- the phase in fontTitle semibold ("Listening", "Thinking", "Speaking", "Couldn't start"), then "Live
  talk with GoOSe" (it names the character) in `textMuted`;
- the last exchange as captions (your words, then the reply; the previous turn fades back while you
  speak again), or a hint ("Speak naturally. You can pause to think.");
- its keys as `GooseKeyHint { essential: true }` entries, `Theme.s5` apart (Super Ctrl A End, Super
  Ctrl M Mute speech). The stage is click-through, so the keys are its controls and their verbs
  read `textMuted`.

**Sharing the corner.** While live talk waits for dictation, other desktop speech or GoOSe's own
voice, the stage steps aside the moment that activity starts (it reads the same status files rather
than waiting for live talk's pause), and the talk indicator blooms into the corner. The stage comes
back once the indicator has left: its 320 ms hand-over grace plus its `durSlow` exit. The two
overlap for about 200 ms by design. An error stays readable for 5 s once the corner is free.
- GoOSe's voice can take minutes to convert, so while live talk waits for it the indicator's detail
  says what comes next: "SpongeBob · Live talk next", or "Live talk starts after this" before live
  talk's first turn.
- A reply that waits for GoOSe's voice is skipped when that voice is stopped (Stop means quiet): its
  caption stays, and live talk listens again.
- Live talk's status says why it is paused twice: the sentence in `error` for people, and
  `waiting_for` for programs (`lock`, `presentation`, `dictation`, `mute`, `speech`, `goose_voice`,
  or `status` when a status can't be read; "" while not paused). Readers use `waiting_for`, never
  the wording.

### Voice in the dock

Dictation and speech in the dock are live chips (see [Badges, chips and status](#badges-chips-and-status)):
- While the microphone is on, dictation is a danger chip with `mic` and the elapsed time, a privacy
  cue like the recording chip. While it transcribes or sends, the chip turns accent (`audio-lines`).
- While speech plays, an accent chip with `speech`; muted, a quiet "Muted" chip.
- Each chip opens its tool's menu, and its stop segment (a filled stop mark in the chip's tone) stops
  it. The hint says what is live and how to stop it ("Microphone on · 0:13 · Super+Ctrl+Space to stop").
- GoOSe's own voice (the agent speaking in a trained voice) shows as the same speech chip. Its chip
  opens GoOSe ("Speaking · Honk · Open GoOSe"), which controls that voice: desktop speech's menu can
  only stop it. The stop segment, Super+Ctrl+Esc, the speech menu's Stop and the launcher's run one
  command, `desktop-agent stop-speech --all`: it stops desktop speech and clears its queue, and stops
  GoOSe's voice through the agent. So they share one name, and the stop hint is the same whichever
  voice speaks ("Stop speech and clear its queue · Super+Ctrl+Esc").
- Mini-orb chips (`DictationBadge`, `SpeechBadge`: a 24px VoiceOrb in the chip, in the "you" palette
  while you speak and the character's skin once the turn is its own) follow the same split pill.

### GooseAvatar

```qml
GooseAvatar { characterId: "honk"; size: 56; selected: current === "honk"
              speaking: player.busy; level: player.level }
```
A character's face in a circular `sunken` well (`wellColor`), with an emblem badge from 48px up
(`showEmblem`). At rest it is a still portrait: the live orb's first frame (bodyScale 1.2) as one
small image from `Characters.portrait`, shared by every avatar of that character and size, so a
permanent avatar (the composer's 28px face) builds no VoiceOrb. While `speaking`, or with `live:
true`, the live VoiceOrb fades in over it (`durBase`) and follows `level`; it is released about 400 ms
after it is no longer wanted, and a quick stop and start reuses it.
- `live` = false (`animated` is its older name; it was true by default before the still portraits) ·
  read-only `orbActive` (true while the orb exists) · `character`
- A hidden avatar (in a closed popup) builds neither the image nor the orb. The first portrait of a
  character and size is computed on the GUI thread (about 5 ms at 28px, 25 ms at 96px), then cached.
- `selected` turns the well's own edge into a 2px `accentLine` rim, flush with the well: a selection
  mark that never looks like the 2px focus ring with its gap (that ring belongs to the card or row
  around the avatar).
- On the GPU the still and the live orb are identical at rest. In software the still portrait keeps
  the shader's look while the live fallback is smooth shapes, so the crossfade changes style there.

It is display only: put it in a GooseCharacterCard, a row (GooseRow `leading`) or a button of your
own (the composer's face opens Voice & personality).

### GooseCharacterCard

```qml
GooseCharacterCard { characterId: "honk"; selected: current === "honk"; width: GooseMetrics.px(80)
                     onClicked: current = "honk" }
```
A portrait card for picking a character (AbstractButton, radio-like): a GooseAvatar, the name and,
with `showTitle` = true, the archetype. `avatarSize` = 48 · `selected` (the avatar's rim and a white
name; others rest muted) · `speaking`, `level` (passed to the avatar) · `previewState` · `animated` =
true, the avatar's `live`: a live orb, while false shows the still portrait (no orb). The picker
passes `animated: selected || hovered`, so only the chosen card breathes and a hovered one says hello.
Hover and pressed are the usual tints on a radiusLg card; focus is an inset ring, as cards sit close
together. Give cards in one strip or grid equal widths; labels use the whole width and elide. See
[Character picker](#character-picker).

### Characters.js

| Function | Returns |
|---|---|
| `list()` | The cast in order (frozen objects) |
| `get(id)` · `has(id)` · `indexOf(id)` | A character; unknown ids fall back to GoOSe |
| `skin(id)` · `listeningSkin()` · `resolveSkin(v)` | VoiceOrb skins (`colorDeep/Core/Glow/Spark`, `wobble`, `swirl`, `ringStyle`); `listeningSkin()` is the "you" palette, which is no character's skin |
| `statKeys()` | `[{key, label}]`: Wit, Warmth, Brevity, Whimsy (values 1–5) |
| `roleplayLevels()` | `[{id, label, description}]`: `light`, `playful` (default), `full` |
| `portrait(idOrSkin, pixels[, seed])` | A PNG data URL of the orb at rest, `pixels` device pixels square (8–512), cached (64 entries); the seed defaults to the one GooseAvatar gives its live orb |

A character has `id, name, title, tagline, traits[3], stats, greeting, samples[2]{prompt, reply,
light, full}, voice, emblem, skin`. Each sample has a reply per roleplay strength: `reply` is
Playful, `light` almost neutral, and `full` fully in character with a sign-off; the greeting opens a
Full conversation.

| id | Name | Archetype | Tagline | Traits | Emblem | Voice |
|---|---|---|---|---|---|---|
| `balanced` | GoOSe | The guide (default) | Clear, calm help that gets things done. | Clear, Calm, Direct | goose | Desktop voice |
| `honk` | Honk | The rascal | A chaotic-good goose. Gets it done, loudly. | Bold, Cheeky, Loyal | feather | Desktop voice |
| `lab_ai` | GLaDOS | The overseer | Cake and grief counseling will be available at the conclusion of the test. | Passive-aggressive, Sadistic, Cake-obsessed | flask-conical | `en_US-glados-medium` |
| `spongebob` | SpongeBob | The optimist | Cheerful help from the bottom of the sea. | Cheerful, Eager, Kind | shell | `en_US-spongebob-rvc` |
| `butler` | Sterling | The butler | Impeccable service, quietly done. | Polite, Discreet, Thorough | bell-ring | Desktop voice |

Voice is a speech runtime voice id (desktop-speech's preferences list it, with `available`): the
GLaDOS Piper model `en_US-glados-medium` and the trained `en_US-spongebob-rvc`. "Desktop voice"
means none of its own: the character speaks in the current English voice.

| Name | Greeting | Sample prompts | Wit · Warmth · Brevity · Whimsy |
|---|---|---|---|
| GoOSe | "Hi, I'm GoOSe. Tell me what you need and I'll take it from there." | "My laptop fan is loud all the time." · "Free up some disk space." | 3 · 3 · 4 · 2 |
| Honk | "Honk! Point me at a problem and stand back." | "Remind me to call the bank at four." · "Tidy up my desktop." | 4 · 3 · 3 · 5 |
| GLaDOS | "Hello, and again, welcome to the Aperture Science computer-aided Enrichment Center. Describe what you broke this time. There will be cake." | "Why is my Wi-Fi so slow?" · "Should I restart?" | 5 · 1 · 4 · 3 |
| SpongeBob | "Ahoy, friend! What are we making shipshape today?" | "Help me write a cover letter." · "My code won't compile." | 2 · 5 · 2 · 5 |
| Sterling | "Good day. How may I be of service?" | "Tidy my inbox." · "What's on today?" | 3 · 4 · 3 · 1 |

**Roleplay strength** (`personality.roleplay`, default Playful) sets how strongly the character comes
through. The descriptions are the picker's copy; the last column shows one sample at each strength.

| Strength | Description | Honk: "Remind me to call the bank at four." |
|---|---|---|
| Light | A hint of character; answers read almost neutral. | Reminder set for 4:00 PM: call the bank. I'll keep an eye on it. |
| Playful | The character's voice and humor, kept brief. | Reminder set for 4:00 PM: call the bank. Snooze it and I start honking. Politely, at first. |
| Full | Fully in character, with greetings and sign-offs. Still accurate. | Reminder set for 4:00 PM: call the bank. Snooze it and I start honking. Politely, at first. The pond is guarded. Honk out. |

Rules:
- Ids must match the backend presets (`voice_profile.py` PRESETS).
- Sample lines put the useful answer first and are original, except GLaDOS's, which may borrow short
  lines from the games. The facts are the same at every strength
  (GLaDOS's Wi-Fi fix is channel 6 in all three replies); only the voice changes.
- Serious, urgent or sensitive moments drop the act, and facts stay literal.
- No character claims to literally be a copyrighted character or quotes one, except GLaDOS (the user's
  choice, 2026-10-03): she is GLaDOS, quotes the games in short lines (never song lyrics or long passages,
  which the model's content filter blocks) and insults the user directly. What she reports about real
  work stays exact, and a real emergency ends the act.
- Picking a character switches to its voice when that voice is available, with a clear way to keep
  the current voice; without it installed, the current voice stays. Picking another character undoes
  an automatic switch, and a voice that belongs to another cast member reads as borrowed ("Speaks in
  GLaDOS's voice for now." · Change voice).
- Skin colors are shader data: with shader code they are the only literal colors outside Theme.

---

## 9. Screenshots, galleries and shaders

Never open windows on real monitors. Everything renders offscreen.

**uishot** (`~/goose-agent-rebuild/validation/uishot.py`):
```sh
uishot.py agent    --out DIR [STATE ...]          # states: uishot.py list
uishot.py settings --out DIR [PAGE ...]
uishot.py fixture  --surface DIR --qml FIXTURE.qml --out OUT.png [--gpu] [--strict]
uishot.py sheet    OUT.png A.png B.png --scale 0.6
```
- `--gpu` renders through OpenGL under a private Xvfb (`:200`+). It is needed for the VoiceOrb shader.
  The default path is software (the orb fallback). Never start an X server yourself with
  `-displayfd` or on a display below `:200`: one exiting on `:0` deletes the desktop's X11 socket.
- `--strict` fails on uishot's list of QML errors. Also grep the `--verbose` log for ` WARN`, because
  some warnings are not on that list: the engine's (` WARN:`, such as non-bindable reads and
  ShaderEffect uniforms) and the kit's own (` WARN qml:`, such as GoosePopup's "read once"). The
  galleries render with zero warnings in both paths (a GPU run may log an Xvfb D-Bus portal message,
  which is not QML).
- If the software path aborts with "cannot open display", run it as
  `env -u DISPLAY -u QT_QPA_PLATFORMTHEME python3 uishot.py …`. Run validation checks with
  `QT_QPA_PLATFORMTHEME` unset (or `NO_AT_BRIDGE=1`), or the at-spi `dbind-WARNING` reads as a failure.
- Offscreen, animations can run about 2.5 times slower than wall time: wait for a state (`opened`, a
  transition's end) instead of sleeping a fixed time.

**Harness safety.** A test harness must never touch the desktop session it runs beside.
- **X servers.** Start Xvfb only on a display from `:200` up, after checking that neither
  `/tmp/.X<n>-lock` nor `/tmp/.X11-unix/X<n>` exists, and confirm the lock file holds your
  server's PID before using it (uishot's `Xvfb` class does all of this; reuse it). Never pass
  `-displayfd`: it can pick `:0`, and an X server exiting there deletes the desktop's Xwayland
  socket, so new X11 apps stop starting.
- **Runtime directory.** Run Quickshell with a private, short `XDG_RUNTIME_DIR` (`/tmp/…`, since
  socket paths are limited to 108 bytes): otherwise every test instance registers itself, with an
  IPC socket, in the session's `/run/user/<uid>/quickshell`. uishot gives every run its own
  (`qsruntime.private_dir()`); an offscreen check starts with `import qsruntime`.
- **D-Bus.** A harness that starts its own `dbus-daemon` gives it a config with no service
  directories (no `<servicedir>`, no `<standard_session_servicedirs/>`) and runs it with a private
  `XDG_RUNTIME_DIR`. A bus that can activate services starts the accessibility bus launcher, which
  can replace the session's accessibility bus socket. `validation/check_notes_api.py` is the model.
- **Processes.** Stop every process you start, by PID. Never `pkill -f`: the pattern also matches
  your own shell and other sessions' processes.

**Galleries.** Each takes its natural height (`implicitHeight`) and lists the popups it opens in
`popups`.
- `Gallery.qml`: the compositions, reflowing to one column below 760px. Its Voice & personality
  panel builds its header action, tabs and save bar lazily, as a heavy panel should.
- `StatesGallery.qml`: every interactive control at md in each state (nav items with a reading and a
  sparkline, the table header and table rows included).
- `ControlsGallery.qml`: `page` = -1 (everything), 0 (buttons with their variants and `display`, icon
  buttons with `round`, text fields and a text area in a ScrollView, toggles, segmented and
  GooseChoice wide and compact) or 1 (select,
  sliders with fill and muted, spinner, keys with their normalised spellings and key hints, stepper,
  badges with `maximumWidth`, setting lines, in context, shared heights, icons, the password field
  in a panel and on the bare canvas).
- `ContainersGallery.qml`: cards, rows and lists (group labels with counts and the time wording,
  mid-sentence included, a current row, a middle-elided path, a hidden trailing control), notices
  (trailing actions beside one and two lines, both ways to dismiss, and a group with one in its
  `notice` slot), popups (a picker, a provider panel, an idle "fill" panel whose body, toolbar and
  footer are lazy, its footer hidden), a dialog, menus, a shell popover, tooltips, feedback, and the data
  table with its graphs: a dense table (header, section labels, a current row, a group with members, a
  row being ended, an inert "Closed" placeholder, heat tints and a status in words, a clickable section label with an
  inline count), a table with a control column (a switch, a lock, "On demand", Repair and the row menu button in
  `GooseTableRow.trailing`; plain-word statuses, the three exception badges, and the cost tiers in weight; it drops its
  columns at 600, 480 and 420px), history graphs
  with one and two series and their GooseChartKeys, sparklines (with a `minCeiling`, and a young one that shows only
  its baseline) and nav items with a reading, a menu with a note row, and toasts.
- `VoiceGallery.qml`: the orb in every phase, the cast, still and live portraits, the desktop indicator.

**Gallery fixture.** The fixture runs inside a temp copy of goose-style, so kit types need no import.
Grab the window root so popups, shadows and scrims (which live in the window overlay) are included:
```qml
import QtQuick
import QtQuick.Controls
import "gallery"
ApplicationWindow {
    id: win; visible: true; width: 1280; height: gallery.implicitHeight; color: Theme.bg   // narrow: width 420
    Gallery { id: gallery; width: win.width; height: implicitHeight }
    QtObject { id: noLayers }
    ShotHelper {
        target: win.contentItem.parent ? (win.contentItem.parent.parent || win.contentItem.parent) : win.contentItem
        scanRoot: noLayers; dest: DEST; delay: 1600
    }
}
```
```sh
uishot.py fixture --surface ~/src/goose-desktop/home/.local/lib/goose-style --qml gallery.qml --out gallery.png --gpu --strict
```
Use `previewState` to show hover, pressed and focus states statically. Open popups from a short Timer
once layouts have settled. ShotHelper only finds popups in `data`; a ComboBox list or a popup held in
a property needs the window-root grab above. A fixture that sets `GooseMetrics.scale` sets it again
after start-up (a short Timer), because the kit reads the interface-size file later and overwrites it.

**Shaders.** The VoiceOrb shader is GLSL 440 in `shaders/voice_orb.frag`:
```sh
/usr/lib/qt6/bin/qsb --glsl "100 es,120,150" --hlsl 50 --msl 12 -o voice_orb.frag.qsb voice_orb.frag
```
- **Uniform contract** (names and order are fixed: VoiceOrb and orbshot read them): `qt_Matrix,
  qt_Opacity, time, level, energy, reduced, mode (listen, think, speak, rest weights), status (error,
  paused, bodyScale - 1, free), rings (4 ages; ≥ 1 is inactive), params (wobble, swirl, ringStyle,
  aspect), colorDeep, colorCore, colorGlow, colorSpark`.
- Every clock is a whole number of cycles per 900 s, and QML wraps `time` at 900.
- Output is premultiplied alpha (rgb never above alpha) on a transparent background.
- The `status` uniform hides ShaderEffect's own `status`, so VoiceOrb checks loading with a hidden
  probe effect, which declares every other uniform as a placeholder to stay warning-free.

**orbshot** renders raw shader frames headlessly on the GPU, with no Qt and no window:
```sh
python3 -m venv ~/.cache/goose-orbshot && ~/.cache/goose-orbshot/bin/pip install moderngl numpy pillow
~/.cache/goose-orbshot/bin/python shaders/orbshot.py shaders/voice_orb.frag --out orb.png --size 200 \
    --frame '{"time":3,"level":0.6,"energy":0.5,"mode":[0,0,1,0],"rings":[1,1,1,1],"params":[0.6,0.5,0.45,1],
              "colorDeep":"#3A1A0C","colorCore":"#D98B5F","colorGlow":"#F0B48E","colorSpark":"#FFF1E0"}'
# --sweep time 0 3 45 --gif for an animation; uniforms you leave out are 0
```

**Icons.** `icons-source/README.md` covers the pinned Lucide set. After deploying new SVGs, run
`python3 ~/.local/lib/goose-style/icons-source/rebuild.py` so the GoOSe-Lucide theme (GTK) and
`lucide.py` see them too. `rebuild.py --check` verifies a build without writing it.

---

## 10. Reloading and deploying

The kit lives in `~/src/goose-desktop/home/.local/lib/goose-style` and reaches the desktop with
`goose-deploy deploy --apply` (`goose-deploy deploy` alone is a dry run that also says what it would
restart). It writes goose-style and goose-motion first and the desktop shell last, then brings the
running programs up to date as below. The repo README's Deploying section has every step.
- **Hot reload sees only part of a change.** Quickshell reloads the shell by itself when one of the
  shell's own QML files changes content. That reload never sees a QML file added since the shell
  started (the new type reads "X is not a type"), a kit file it reaches through the symlinked
  `goose-style` folder, or a JS file. So a deploy that contains such a change restarts the shell, and
  one that only changes shell QML asks it to reload (`shell reload`); gallery files, docs and tools
  restart nothing. Never rely on a hot reload to pick up a new kit component.
- **Compile preflight.** Before the shell restarts or reloads, goose-deploy compiles every shell QML
  file against the deployed kit in a throwaway Quickshell that reaches nothing of the session (a
  private Xvfb from `:200`, a private runtime directory, no session bus; it builds components, never
  objects, so nothing runs or shows). If a file doesn't compile ("X is not a type", "Cannot assign to
  non-existent property", a syntax error), the running shell is left alone and the root cause is
  reported loudly (`!!` lines, exit status 3). The agent UI's files are checked the same way before it
  restarts.
- **A restart never cuts off dictation, a recording or live talk.** While one of them is running (the
  dock shows them), the shell restart waits, and goose-deploy says so (exit status 3). Once it is
  over, run `goose-deploy restart`; `goose-deploy restart --force` restarts at once. `restart` runs
  the same preflight and checks, so it also picks up kit changes by hand.
- **Instances are addressed by exact config path and pid.** goose-deploy finds a surface in
  `quickshell list --all --json` by its exact config file (`~/.config/quickshell/shell.qml`,
  `~/goose-agent/ui/main.qml`) and talks to it with `--pid`, never `--path`: Quickshell's by-path index
  can name another config's instance, such as the wallpaper. A restart hard-kills the old instance
  (SIGKILL, by pid, waiting until it is gone, since `--no-duplicate` refuses to start beside it),
  starts the new one through Hyprland and waits until it answers on its IPC target. It retries once,
  then reports loudly; Super+Ctrl+R starts the shell by hand. Never `quickshell kill`: Quickshell's
  graceful exit can crash in Qt's shortcut teardown, and its crash handler then relaunches the
  default config. By hand, too: `kill -KILL <pid>`.
- **The other surfaces load the kit when they start.** After a kit change the agent UI restarts the
  same way while it is hidden with no popout; otherwise goose-deploy reminds you. Settings, the
  launcher and Projects read goose-style once, at start-up: restart any that is open to see the
  change. `--no-restart` restarts nothing and only asks the shell to reload, with a reminder.
- **Order.** Deploy goose-style together with (or before) every surface that uses a new kit feature.
  A shell deployed first fails its preflight and keeps running the old files; any other surface
  fails to load ("X is not a type", "Cannot assign to non-existent property").

---

## 11. Ship checklist

- [ ] No hex literals, magic sizes or durations in surface files; every value is a token or `GooseMetrics.px`.
- [ ] Only Goose* components; anything missing was added to goose-style and documented here.
- [ ] One primary action per view; Ember used only for primary, selection mark, focus and live activity.
- [ ] Destructive actions are never the default (Return in a destructive dialog cancels); hover never
      looks like selection; warning and danger badges carry an icon (dots only for live states).
- [ ] Sentence case, no ALL CAPS, no "Close" text buttons, no placeholder dashes, nothing clipped.
- [ ] Hover, pressed, focus and disabled checked; the whole surface works with the keyboard alone.
- [ ] Popups opaque, covering their region, 12px inside the window, primary last in the footer.
- [ ] Popups keep `placement` constant, do setup in `onAboutToShow`, need no `relayout` bumps, and
      show a footer only while it carries work; a heavy one builds its body and slots on first show.
- [ ] No local copies of kit pieces (notices, popover frames, row cursors, measuring copies, round
      focus rings, key legends, group labels, time formatters, mid-sentence time wording); see
      [Retiring local workarounds](#12-retiring-local-workarounds).
- [ ] Loops stop when hidden and when their window is hidden; Shapes in scrolling areas clip in software.
- [ ] Dense 36px rows only in a data table; chart marks neutral except the one live Ember series of a graph.
- [ ] Rendered at 420 / 560 / 960 wide and at 125% interface size; screenshots opened and judged.
- [ ] Software and `--gpu` renders, `--strict`, zero ` WARN` lines in the `--verbose` log.
- [ ] Glyphs follow [Entity glyphs](#entity-glyphs); a group's failure sits in its `notice` slot.
- [ ] Test harnesses follow the [harness safety](#9-screenshots-galleries-and-shaders) rules: Xvfb
      from `:200` up, a private runtime directory, a private bus without service directories,
      processes stopped by PID.
- [ ] objectNames, accessible names and public APIs other files use are unchanged; validation checks pass.

---

## 12. Retiring local workarounds

Surfaces built before these kit features carry local stand-ins. Replace them when you next touch the
file; keep every objectName and accessible name a check uses. A row leaves the table once no surface
carries its workaround; the kit feature stays documented above.

| Local workaround | Kit feature | Where |
|---|---|---|
| A local segmented-or-select choice (VoicePersonalityPopup's `Choice`; Settings' former DeviceChoice) | GooseChoice (`options` → `model`, `name` → `controlObjectName`, `picked(id)` → `activated(id)`; `currentId` and `compact` as before) | VoicePersonalityPopup |
| A private close button for a check (ProviderSettings' former `providerClose`) | `showClose: true`; find `"popupClose"` (`closeButton`) | ChatView: the project setup popup's `closeProjectSetupPopup` (check_ui.py asserts its name) |
| Hidden measuring copies (`outputProbe`, `terminalProbe`, `runProbe`) | GooseButton and GooseBadge measure by intent; `display: IconOnly` | ProjectSetupCard |
| A local `Note` or a hand-built alert: tone-colored text, a tone icon beside a Text, a `toneSoft` Rectangle as a banner | GooseNotice (map below) | ChatView (the capability errors under the skills list, danger-tone text) |
| Tabs, a header menu or a save bar declared in a heavy popup's slots, built at mount though the popup may never open | `toolbarComponent`, `headerActionsComponent`, `footerComponent`, `footerLeadingComponent` (map below) | VoicePersonalityPopup |
| A local mid-sentence regex (`midSentence`, `when`, `reported`, each lowering a leading "Just", "In" or "Now") | `GooseStyle.relativeTime(…, {midSentence: true})`, `GooseStyle.midSentence(text)` (map below) | ChatView, IntelligencePopup, SessionStatus, MaintenanceTasksPopup |
| A local sortable table header and cell (`SortHeader`, `Cell`), local `number`, `compact` and `percent` formatters | GooseTableHeader, GooseTableRow `cells`, `GooseStyle.bytes`, `rate`, `percent`, `frequency` | goose-agent `ui/StatsView.qml` (no migration yet; its stat `Tile` has no kit twin: a caption, a `fontDisplay` tabular value and a note) |
| A local toast (a panel, shadow, tone icon and timer in `main.qml`) | GooseToast (`show(text, tone)`) | goose-settings `main.qml` (no migration yet) |

**GooseNotice map.** Keep every objectName, `visible` and `Layout.*`; `.text` still reads the
message. The tone moves to the icon, and the text reads in text tokens.
- VoicePersonalityPopup `banner`: `GooseNotice { visible: !!pane.draft && message.length > 0; tone:
  pane.session.voiceProfileError ? "danger" : "warning"; text: message; Layout.topMargin: Theme.s1 }`,
  keeping its `readonly property string message`, with the Reload button in `actions` (`objectName:
  "reloadProfile"`, `size: "sm"`, `variant: "ghost"`, `iconName: "refresh-cw"`, its `visible` and
  `enabled` as today, `onClicked: pane.reloadProfile()`). It then pads 12 like every banner.
- VoicePersonalityPopup `Note`: delete the component. Each use becomes `GooseNotice { style:
  "inline"; tone: …; iconName: … (where set); text: pane.nb(…) }`, with `size: "sm"` inside the
  stage card (a card) and the default size on the pages. The two voice lines (a Note in a
  RowLayout beside buttons) drop the RowLayout: its `visible` moves to the notice and the buttons
  into its `actions`, keeping their objectNames (`characterChangeVoice`; `characterKeepVoice`,
  `characterUseMatchingVoice`, `characterVoiceChange`). The save state's label stays `textMuted`
  on a validation error: its `circle-alert` icon already carries the danger tone.
- SessionStatus: the `statusError` RowLayout becomes `GooseNotice { visible:
  !!panel.session.statusError; style: "inline"; tone: "danger"; text: panel.session.statusError }`;
  "Usage is currently blocked." and "Usage was reported for …" become `GooseNotice { style:
  "inline"; size: "sm"; tone: "danger" }` and `{ …; tone: "warning" }`, shown on the conditions
  that set their text today (a notice doesn't hide itself when its text is empty, as `Note` did).
- ProjectSetupCard: the `errorText` RowLayout becomes `GooseNotice { visible: card.errorText.length
  > 0; style: "inline"; tone: "danger"; text: card.errorText }`.

**Lazy slot map** (VoicePersonalityPopup). Keep the objectNames.
- `headerActions` becomes `headerActionsComponent`: the More button with its menu inside, as it is.
- `toolbar: [tabs, banner]` becomes `toolbarComponent: ColumnLayout { spacing: Theme.s2 }` holding
  the tabs and the GooseNotice banner (the notice map above), so one pass makes both changes.
  `onSectionChanged`'s write to `tabs.currentIndex` becomes `Binding on currentIndex { value:
  pane.section }` inside the tabs.
- `footerLeading` becomes `footerLeadingComponent`; its label's width reads the footer row
  (`pane.footerItem.width`: the footer is built first) instead of `saveButton.width` and
  `revertButton.width`. Anything outside the slots that reads it does so null-safe
  (`pane.footerItem?.width ?? 0`).
- `footer: [...]` becomes `footerComponent: RowLayout { spacing: Theme.s2 }` holding the three buttons.
- check_voice_personality_ui opens the panel before it looks up `voiceSections`, `voiceMore`,
  `saveChanges`, `revertChanges`, `retryEdits` or `reloadProfile`, so it finds them; a lookup before
  the first open calls `pane.ensureBody()` first.

**Mid-sentence map.** Each view keeps its clock; delete the local function.
- ChatView `lastActivity(worker)`: `"Last activity " + GooseStyle.relativeTime(worker?.last_activity_at,
  displayTime, {ago: true, midSentence: true})`, behind the same empty check.
- IntelligencePopup: `"Preview expires " + GooseStyle.relativeTime(popup.workflowPreview.expires, popup.now,
  {midSentence: true})`; `"Last seen " + GooseStyle.midSentence(popup.stamp(…))` (stamp may fall back to
  the raw value, which midSentence leaves alone).
- SessionStatus `when(seconds, ago)`: `GooseStyle.relativeTime(seconds, panel.now, {ago: ago,
  midSentence: true})`.
- MaintenanceTasksPopup `reported(task)`: `"Last report " + GooseStyle.relativeTime(Number(task.updated_at),
  now, {ago: true, midSentence: true})`, behind the same empty check.

GooseAvatar's `animated` default changed from true to false (still portraits). An avatar that should
breathe at rest says `live: true`, such as the Settings Agent card's face if wanted.
