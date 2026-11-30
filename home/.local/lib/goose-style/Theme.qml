pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// GoOSe design tokens: Graphite surfaces, warm type, one Ember accent.
// Every GoOSe surface (desktop shell, Super+A agent, Settings, launcher)
// reads colors, type, spacing, radii, elevation and motion from here.
// Colors are fixed; sizes scale with GooseMetrics (Settings > Interface size).
// GooseStyle.js keeps the legacy names for older files.
QtObject {
    id: theme

    // ---- Surfaces, darkest to most raised. Opaque: the compositor has no blur.
    readonly property color bg: "#0B0C0D"          // window and panel canvas
    readonly property color sunken: "#0E1012"      // wells: text fields, code blocks, tracks
    readonly property color surface: "#121517"     // cards, sidebars, docks
    readonly property color raised: "#171A1D"      // rows and controls on a surface
    readonly property color overlay: "#1A1E21"     // popups, menus, sheets, dialogs, tooltips
    readonly property color control: "#1F2326"     // secondary button / select fill
    readonly property color controlHover: "#262A2E"
    readonly property color controlPressed: "#2C3135"

    // Neutral state tints, drawn over any surface.
    readonly property color hoverTint: Qt.rgba(0.933, 0.918, 0.894, 0.05)
    readonly property color pressTint: Qt.rgba(0.933, 0.918, 0.894, 0.09)
    readonly property color scrim: Qt.rgba(0.02, 0.02, 0.03, 0.55)
    // Fully transparent warm white. Fade tints to this, not to "transparent"
    // (transparent black), so a color animation never dips darker on the way.
    readonly property color clear: Qt.rgba(0.933, 0.918, 0.894, 0)

    // ---- Lines
    readonly property color line: Qt.rgba(0.933, 0.918, 0.894, 0.075)        // hairlines, dividers, card edges
    readonly property color lineStrong: Qt.rgba(0.933, 0.918, 0.894, 0.13)   // inputs, outlined controls, tracks
    readonly property color lineHover: Qt.rgba(0.933, 0.918, 0.894, 0.20)    // input edge under the pointer
    // The resting edge of a control whose edge is its only boundary (unchecked
    // checkbox and radio): at least 3:1 on every surface (WCAG 1.4.11).
    readonly property color lineControl: Qt.rgba(0.933, 0.918, 0.894, 0.38)
    readonly property color lineHoverStrong: Qt.rgba(0.933, 0.918, 0.894, 0.55)   // lineControl under the pointer
    readonly property color lineInverse: Qt.rgba(0.0, 0.0, 0.0, 0.35)

    // ---- Text
    readonly property color text: "#EEEAE4"            // primary
    readonly property color textMuted: "#A6ACA9"       // secondary: descriptions, labels
    readonly property color textSubtle: "#7D8583"      // tertiary: captions, placeholders, meta
    readonly property color textDisabled: "#555C5B"
    readonly property color textOnAccent: "#1A0F08"    // on an Ember fill

    // ---- Ember accent: selection, primary action, live activity. Use sparingly.
    readonly property color accent: "#D98B5F"
    readonly property color accentHover: "#E49B70"
    readonly property color accentPressed: "#C57A50"
    readonly property color accentText: "#E8A477"      // accent-colored text and icons
    readonly property color accentSoft: Qt.rgba(0.851, 0.545, 0.373, 0.14)   // selected fills
    readonly property color accentLine: Qt.rgba(0.851, 0.545, 0.373, 0.50)   // selected outlines
    readonly property color selection: Qt.rgba(0.851, 0.545, 0.373, 0.30)    // selected text background
    readonly property color focus: "#E8A477"           // keyboard focus ring (2px)

    // ---- Status (state only, always with an icon or label, never as a series color)
    // Warning (amber, hue 45) and danger (rose, hue 349) sit well away from Ember (hue 22),
    // also for deuteranopes, so "needs you", "failed" and "live" never read alike.
    readonly property color success: "#A8B99A"
    readonly property color warning: "#E9C75F"
    readonly property color danger: "#F2889B"
    readonly property color info: "#9AADB8"
    readonly property color successSoft: Qt.rgba(0.659, 0.725, 0.604, 0.14)
    readonly property color warningSoft: Qt.rgba(0.914, 0.780, 0.373, 0.14)
    readonly property color dangerSoft: Qt.rgba(0.949, 0.533, 0.608, 0.14)
    readonly property color infoSoft: Qt.rgba(0.604, 0.678, 0.722, 0.14)
    // Danger buttons: dangerSoft at rest, solid danger on hover, this while pressed.
    readonly property color dangerPressed: mix(danger, bg, 0.16)

    // ---- Ink: what the presenter draws on screen (the presenting overlay's pen, shapes and laser).
    // Content the audience reads on a projected slide, not UI state: vivid, never for chrome.
    readonly property color inkEmber: accent
    readonly property color inkRed: "#F0544A"
    readonly property color inkYellow: "#F5CF3F"
    readonly property color inkWhite: text
    function ink(name) {
        return ({ember: inkEmber, red: inkRed, yellow: inkYellow, white: inkWhite})[name] || inkEmber
    }

    function tone(name) {
        return ({accent: accent, success: success, warning: warning, danger: danger, info: info,
                 neutral: textMuted})[name] || textMuted
    }
    function toneSoft(name) {
        return ({accent: accentSoft, success: successSoft, warning: warningSoft, danger: dangerSoft,
                 info: infoSoft, neutral: hoverTint})[name] || hoverTint
    }
    function alpha(c, a) { return Qt.rgba(c.r, c.g, c.b, a) }
    function mix(a, b, t) { return Qt.rgba(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t) }

    // ---- Type. Adwaita Sans is Inter-derived; keep weights to 400/500/600.
    readonly property string font: "Adwaita Sans"
    readonly property string mono: "Adwaita Mono"
    readonly property int fontMicro: GooseMetrics.px(11)      // overlines, badges
    readonly property int fontCaption: GooseMetrics.px(12)    // captions, meta, helper text
    readonly property int fontSmall: GooseMetrics.px(13)      // dense rows, secondary text
    readonly property int fontBody: GooseMetrics.px(14)       // default
    readonly property int fontLarge: GooseMetrics.px(15)      // reading text in the transcript
    readonly property int fontHeading: GooseMetrics.px(16)    // card and section titles
    readonly property int fontTitle: GooseMetrics.px(20)      // popup and page titles
    readonly property int fontDisplay: GooseMetrics.px(28)    // hero numbers, page headers
    readonly property int weightRegular: Font.Normal
    readonly property int weightMedium: Font.Medium
    readonly property int weightSemibold: Font.DemiBold
    readonly property real trackingTight: -0.2                // titles and display
    readonly property real trackingWide: 0.6                  // overlines only

    // ---- Space: a 4px grid.
    function space(n) { return GooseMetrics.px(4 * n) }
    readonly property int s1: GooseMetrics.px(4)
    readonly property int s2: GooseMetrics.px(8)
    readonly property int s3: GooseMetrics.px(12)
    readonly property int s4: GooseMetrics.px(16)
    readonly property int s5: GooseMetrics.px(20)
    readonly property int s6: GooseMetrics.px(24)
    readonly property int s8: GooseMetrics.px(32)
    readonly property int s10: GooseMetrics.px(40)

    // ---- Radii. Windows match the compositor; nested corners step down.
    readonly property int radiusXs: GooseMetrics.px(4)       // checkboxes, tiny chips
    readonly property int radiusSm: GooseMetrics.px(6)       // small buttons, menu rows
    readonly property int radiusMd: GooseMetrics.px(8)       // buttons, inputs, list rows
    readonly property int radiusLg: GooseMetrics.px(12)      // cards, popups, composer
    readonly property int radiusXl: GooseMetrics.px(16)     // sheets, large panels
    readonly property int radiusWindow: 10                   // Hyprland decoration.rounding
    readonly property int radiusPill: 999

    // ---- Sizes
    readonly property int controlSm: GooseMetrics.px(28)
    readonly property int controlMd: GooseMetrics.px(34)
    readonly property int controlLg: GooseMetrics.px(40)
    readonly property int rowHeight: GooseMetrics.px(44)      // settings and list rows
    readonly property int rowDense: GooseMetrics.px(36)       // data-table rows only (GooseTableRow)
    readonly property int iconXs: GooseMetrics.px(14)
    readonly property int iconSm: GooseMetrics.px(16)
    readonly property int iconMd: GooseMetrics.px(18)
    readonly property int iconLg: GooseMetrics.px(20)
    readonly property int iconXl: GooseMetrics.px(24)
    readonly property real iconStroke: 1.75                    // Lucide stroke for new UI
    readonly property int hairline: 1
    readonly property int focusWidth: 2
    readonly property real disabledOpacity: 0.4                // disabled content; no hover either

    // Control sizes: "sm" 28 | "md" 34 | "lg" 40. Every control of one size
    // (button, icon button, select, segmented, text field, pill tabs) shares
    // its height, corner radius, type size and icon size. Surface-specific
    // controls use these too, so they line up with the kit.
    function controlHeight(size) { return size === "sm" ? controlSm : size === "lg" ? controlLg : controlMd }
    function controlRadius(size) { return size === "sm" ? radiusSm : radiusMd }
    function controlFont(size) { return size === "sm" ? fontSmall : fontBody }
    function controlIcon(size) { return size === "sm" ? iconXs : size === "lg" ? iconMd : iconSm }

    // ---- Elevation (no compositor shadows): surface step + hairline + soft shadow.
    // `shadow` is a GooseShadow level.
    readonly property color shadow: Qt.rgba(0, 0, 0, 0.50)
    readonly property var elevation: ({
        flat:    {fill: surface, shadow: 0},
        raised:  {fill: raised, shadow: 1},
        overlay: {fill: overlay, shadow: 2},
        modal:   {fill: overlay, shadow: 3}
    })

    // ---- Motion. Short, calm, interruptible. Respects Settings > Motion and GOOSE_REDUCE_MOTION.
    property string motionMode: "subtle"           // subtle | reduced | off
    readonly property bool reduceMotionEnv: Quickshell.env("GOOSE_REDUCE_MOTION") === "1"
    readonly property bool motion: motionMode !== "off" && !reduceMotionEnv
    readonly property bool richMotion: motionMode === "subtle" && !reduceMotionEnv   // loops, orbs, shimmer
    readonly property real motionScale: !motion ? 0 : motionMode === "reduced" ? 0.5 : 1
    readonly property int durFast: Math.round(110 * motionScale)     // hover, press, color
    readonly property int durBase: Math.round(160 * motionScale)     // popups, toggles, tabs
    readonly property int durSlow: Math.round(240 * motionScale)     // panels, page changes
    readonly property int durEmphasis: Math.round(320 * motionScale) // hero moments only
    readonly property int easeStandard: Easing.OutCubic
    readonly property var easeEmphasized: [0.2, 0.0, 0.0, 1.0, 1.0, 1.0]   // Easing.BezierSpline curve

    property FileView motionPreference: FileView {
        path: "/home/xhr1s/.config/xhr1s-desktop/motion-mode"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            const value = text().trim()
            theme.motionMode = ["subtle", "reduced", "off"].includes(value) ? value : "subtle"
        }
    }
}
