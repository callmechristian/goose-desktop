import QtQuick
import QtQuick.Shapes
import "GooseStyle.js" as Style

// A tiny history line with no axes: the last `capacity` values, the newest on the right edge,
// over a faint area. For a sidebar entry or a table cell that says "what has this been doing".
//     GooseSparkline { width: GooseMetrics.px(56); height: Theme.iconLg; values: cpuHistory
//                      tone: selected ? "accent" : "neutral"; label: "CPU, last minute" }
// values: numbers, oldest first. Assign a fresh array to redraw (cpuHistory = cpuHistory.concat([x])
//   or a slice), because an array changed in place raises no change.
// maxValue is the value at the top edge (100 for a percentage). 0 scales to the data, rounded up to
//   a round step so the line doesn't jump about. minCeiling is the lowest top edge that scaling
//   to the data may pick (a rate's floor, 1 MB/s for traffic), so idle noise stays a flat line
//   instead of stretching to the full height; it has no effect while maxValue is set.
// minSamples is how many values the line needs before it draws (5 by default). Fewer than that, a
//   right-anchored stub of a pixel or two would read as a stray mark, so only the baseline shows
//   and the line grows in from the right once there is a shape to see. The baseline is always drawn:
//   a faint hairline along the bottom, so the box is never blank (idle data lies on it too).
// tone: "neutral" (textMuted ink) | "accent" (Ember: the one live series of a graph).
// The window being hidden freezes it (a hidden Quickshell window keeps its items visible), so a
// sidebar full of sparklines costs nothing while nobody looks. In the software renderer the shapes
// draw through a layer, because Shapes there ignore a clipping ancestor (a scrolled list).
Item {
    id: spark

    property var values: []
    property real maxValue: 100             // 0: scale to the data
    property real minCeiling: 0             // with maxValue 0: the lowest top edge
    property int capacity: 60               // samples across the full width
    property string tone: "neutral"         // neutral | accent
    property bool fill: true                // the low-alpha area under the line
    property int minSamples: 5              // the line draws from this many values; the baseline always does
    property string label                   // accessible name ("CPU, last minute")

    readonly property bool windowShown: spark.Window.window ? spark.Window.window.visible : false
    readonly property bool live: visible && windowShown
    // What is drawn: the values while live, else the last ones it saw alive.
    property var held: []
    readonly property var shown: live ? (values || []) : held
    onLiveChanged: if (!live) held = values || []
    readonly property bool ready: shown.length >= minSamples

    readonly property color ink: tone === "accent" ? Theme.accent : Theme.textMuted
    readonly property color areaInk: tone === "accent" ? Theme.accentSoft : Theme.alpha(Theme.textMuted, 0.12)
    readonly property real stroke: Theme.iconStroke
    readonly property real ceiling: spark.maxValue > 0 ? spark.maxValue : Math.max(autoTop, spark.minCeiling)
    readonly property real autoTop: {
        let peak = 0
        const list = shown
        const from = Math.max(0, list.length - capacity)
        for (let i = from; i < list.length; ++i) {
            const v = Number(list[i])
            if (isFinite(v) && v > peak)
                peak = v
        }
        return Style.niceCeiling(peak, false)
    }
    // The line sits inside the box by half its width, so the stroke is never cut off.
    readonly property real inset: Math.ceil(stroke / 2)
    readonly property var points: Style.chartPoints(shown, capacity, ceiling, inset, inset,
                                                    width - 2 * inset, height - 2 * inset).map(p => Qt.point(p.x, p.y))
    readonly property var areaPoints: {
        const list = points
        if (list.length < 2)
            return []
        return list.concat([Qt.point(list[list.length - 1].x, height), Qt.point(list[0].x, height)])
    }

    implicitWidth: GooseMetrics.px(56)
    implicitHeight: Theme.iconLg
    Accessible.role: Accessible.Graphic
    Accessible.name: label

    Item {
        id: canvas
        anchors.fill: parent
        clip: true
        // The software renderer ignores a clipping ancestor for a Shape, so it paints into a layer.
        layer.enabled: spark.GraphicsInfo.api === GraphicsInfo.Software

        // The baseline: always there, so a young or idle line never leaves the box blank.
        Rectangle {
            x: spark.inset
            y: spark.height - spark.inset - Theme.hairline
            width: Math.max(0, spark.width - 2 * spark.inset)
            height: Theme.hairline
            color: Theme.alpha(Theme.textMuted, 0.18)
        }

        Shape {
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer
            visible: spark.ready && spark.points.length > 1

            ShapePath {
                strokeWidth: -1
                fillColor: spark.fill && spark.areaPoints.length > 0 ? spark.areaInk : Theme.clear
                PathPolyline { path: spark.areaPoints }
            }
            ShapePath {
                strokeColor: spark.ink
                strokeWidth: spark.stroke
                fillColor: Theme.clear
                joinStyle: ShapePath.RoundJoin
                capStyle: ShapePath.RoundCap
                PathPolyline { path: spark.points }
            }
        }
    }
}
