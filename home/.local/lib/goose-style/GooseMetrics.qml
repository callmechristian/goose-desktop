pragma Singleton
import QtQuick
import Quickshell.Io

// GoOSe unified UI sizing. Reads ~/.config/goose/ui.json live.
// Scaled tokens are Math.round(base*scale); gap and border are fixed px.
QtObject {
    id: metrics
    property real scale: 1.0
    property int gap: 14
    property int border: 1

    function px(base) { return Math.round(base * metrics.scale) }

    readonly property int unit: px(4)
    readonly property int iconSmall: px(16)
    readonly property int icon: px(20)
    readonly property int iconLarge: px(24)
    readonly property int appIcon: px(28)
    readonly property int fontCaption: px(11)
    readonly property int fontSmall: px(12)
    readonly property int fontBody: px(14)
    readonly property int fontTitle: px(18)
    readonly property int fontDisplay: px(28)
    readonly property int itemGap: px(4)
    readonly property int controlPadding: px(8)
    readonly property int sectionGap: px(8)
    readonly property int windowPadding: px(12)
    readonly property int menuPadding: px(12)
    // Legacy default corner for code that predates Theme (controls, rows, chips,
    // panels); it keeps its old scaled 6px so unmigrated surfaces do not change.
    // New UI uses Theme radii.
    readonly property int radius: px(6)
    // Compositor window rounding (= Theme.radiusWindow; Hyprland does not scale it).
    readonly property int windowRadius: 10
    readonly property int controlRadius: px(8)      // Theme.radiusMd
    readonly property int cardRadius: px(12)        // Theme.radiusLg
    // Legacy 40px rows (the dock's PanelButton height); new rows use Theme.rowHeight.
    readonly property int rowHeight: px(40)
    readonly property int controlSize: px(40)
    readonly property int compactRow: px(32)

    function apply(raw) {
        let data = null
        try { data = JSON.parse(raw) } catch (e) { data = null }
        if (!data || typeof data !== "object") { metrics.scale = 1.0; metrics.gap = 14; metrics.border = 1; return }
        const s = Number(data.scale)
        metrics.scale = isFinite(s) && s > 0 ? Math.max(0.8, Math.min(1.6, s)) : 1.0
        const g = Number(data.gap)
        metrics.gap = isFinite(g) && g >= 0 ? Math.round(g) : 14
        const b = Number(data.border)
        metrics.border = isFinite(b) && b >= 0 ? Math.round(b) : 1
    }

    property FileView source: FileView {
        path: "/home/xhr1s/.config/goose/ui.json"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: metrics.apply(text())
        onLoadFailed: metrics.apply("")
    }
}
