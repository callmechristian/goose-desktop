pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Shapes
import "GooseStyle.js" as Style

// A live history graph: one or two series over the last `capacity` samples, the newest on the
// right, in a sunken well with faint horizontal grid lines and the top value named in the corner.
//     GooseHistoryGraph {
//         height: GooseMetrics.px(220); width: parent.width; label: "CPU utilization"
//         maxValue: 100; formatValue: v => GooseStyle.percent(v)
//         series: [{values: cpuHistory, label: "CPU", tone: "accent"}]
//     }
//     GooseHistoryGraph {                       // two series: the first is the primary one
//         label: "Disk throughput"; formatValue: v => GooseStyle.rate(v); binaryScale: true
//         series: [{values: reads, label: "Read", tone: "accent"}, {values: writes, label: "Write", tone: "neutral"}]
//     }
// series: 1 or 2 of {values, label, tone}. tone "accent" is the one live series (Ember line over a
//   soft area); "neutral" is a textMuted line with no area, dashed when it shares the graph.
//   Never a status colour: a mark does not say "good" or "bad". Assign fresh arrays to redraw (an
//   array changed in place raises no change). The first series is drawn on top and its newest
//   sample carries a dot.
// maxValue is the value at the top grid line; 0 scales to the data, rounded up to a round step
//   (1, 2, 5 x 10^k, or with binaryScale a 1024 decade for byte values) so the graph doesn't jump.
// formatValue(v) words the top value and the current value of the accessible name.
// minSamples (5) is how many values a series needs before it draws: fewer would be a stub at the right
//   edge, so a young graph shows the well and its grid (the bottom line is the baseline) and the line
//   grows in once there is a shape. Each series counts its own values.
// gridLines evenly spaced lines from the top to the baseline. No tweening: a tick just redraws.
// While the window is hidden (a hidden Quickshell window keeps its items visible) it keeps what it
// last drew. In the software renderer the shapes draw through a layer.
Item {
    id: graph

    property var series: []
    property int capacity: 60
    property real maxValue: 0               // 0: scale to the data
    property bool binaryScale: false        // byte values: the auto scale steps in 1024s
    property var formatValue: function (v) { return String(v) }
    property int gridLines: 3
    property int minSamples: 5              // a series draws from this many values
    property string label

    readonly property bool windowShown: graph.Window.window ? graph.Window.window.visible : false
    readonly property bool live: visible && windowShown
    property var held: []
    readonly property var shown: live ? (series || []) : held
    onLiveChanged: if (!live) held = series || []

    readonly property var primary: shown.length > 0 ? shown[0] : null
    readonly property var secondary: shown.length > 1 ? shown[1] : null
    readonly property real ceiling: graph.maxValue > 0 ? graph.maxValue : autoTop
    readonly property real autoTop: {
        let peak = 0
        for (let s = 0; s < shown.length; ++s) {
            const list = (shown[s] && shown[s].values) || []
            for (let i = Math.max(0, list.length - capacity); i < list.length; ++i) {
                const v = Number(list[i])
                if (isFinite(v) && v > peak)
                    peak = v
            }
        }
        return Style.niceCeiling(peak, binaryScale)
    }

    // The plot box inside the well: room above for the top value, a margin below the baseline and
    // a margin at each end so the newest dot is never cut off.
    readonly property real padX: Theme.s3
    readonly property real padTop: Theme.s5
    readonly property real padBottom: Theme.s3
    readonly property real plotX: padX
    readonly property real plotY: padTop
    readonly property real plotW: Math.max(0, width - 2 * padX)
    readonly property real plotH: Math.max(0, height - padTop - padBottom)
    readonly property real stroke: Theme.iconStroke

    function pointsOf(item) {
        if (!item || !item.values || item.values.length < minSamples)
            return []
        return Style.chartPoints(item ? item.values : [], capacity, ceiling, plotX, plotY, plotW, plotH)
                    .map(p => Qt.point(p.x, p.y))
    }
    function areaOf(points) {
        if (points.length < 2)
            return []
        const base = plotY + plotH
        return points.concat([Qt.point(points[points.length - 1].x, base), Qt.point(points[0].x, base)])
    }
    function inkOf(item) { return item && item.tone === "accent" ? Theme.accent : Theme.textMuted }
    function wording(v) {
        return typeof formatValue === "function" ? String(formatValue(v)) : String(v)
    }

    readonly property var primaryPoints: pointsOf(primary)
    readonly property var secondaryPoints: pointsOf(secondary)
    readonly property var primaryArea: primary && primary.tone === "accent" ? areaOf(primaryPoints) : []
    readonly property var secondaryArea: secondary && secondary.tone === "accent" ? areaOf(secondaryPoints) : []
    readonly property var lastPoint: primaryPoints.length > 0 ? primaryPoints[primaryPoints.length - 1] : null
    readonly property real currentValue: {
        const list = primary && primary.values ? primary.values : []
        return list.length > 0 ? Number(list[list.length - 1]) : NaN
    }

    implicitWidth: GooseMetrics.px(320)
    implicitHeight: GooseMetrics.px(160)
    Accessible.role: Accessible.Graphic
    Accessible.name: isFinite(currentValue) && wording(currentValue).length > 0
                     ? label + ", " + wording(currentValue) : label

    Rectangle {
        anchors.fill: parent
        radius: Theme.radiusMd
        color: Theme.sunken
    }

    Repeater {
        model: Math.max(0, graph.gridLines)
        delegate: Rectangle {
            required property int index
            x: 0
            y: Math.round(graph.plotY + (graph.gridLines > 1 ? index * graph.plotH / (graph.gridLines - 1) : 0))
               - (index === graph.gridLines - 1 ? Theme.hairline : 0)
            width: graph.width
            height: Theme.hairline
            color: Theme.line
        }
    }

    Text {
        // The top grid line's value.
        anchors.right: parent.right
        anchors.rightMargin: graph.padX
        y: Theme.s1
        // "5.0 MB/s" reads "5 MB/s": the ceiling is a round step, so a ".0" is noise (the accessible
        // name keeps the formatter's wording).
        text: graph.wording(graph.ceiling).replace(/\.0(?=\s|$)/, "")
        textFormat: Text.PlainText
        color: Theme.textSubtle
        font.family: Theme.font
        font.pixelSize: Theme.fontMicro
        font.features: { "tnum": 1 }
        Accessible.ignored: true
    }

    Item {
        id: canvas
        anchors.fill: parent
        clip: true
        layer.enabled: graph.GraphicsInfo.api === GraphicsInfo.Software

        Shape {
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer

            // The second series first, so the primary one is drawn on top.
            ShapePath {
                strokeWidth: -1
                fillColor: graph.secondaryArea.length > 0 ? Theme.accentSoft : Theme.clear
                PathPolyline { path: graph.secondaryArea }
            }
            ShapePath {
                strokeColor: graph.secondaryPoints.length > 1 ? graph.inkOf(graph.secondary) : Theme.clear
                strokeWidth: graph.stroke
                fillColor: Theme.clear
                joinStyle: ShapePath.RoundJoin
                capStyle: ShapePath.RoundCap
                strokeStyle: graph.secondary && graph.secondary.tone !== "accent" ? ShapePath.DashLine : ShapePath.SolidLine
                dashPattern: [3, 3]
                PathPolyline { path: graph.secondaryPoints }
            }
            ShapePath {
                strokeWidth: -1
                fillColor: graph.primaryArea.length > 0 ? Theme.accentSoft : Theme.clear
                PathPolyline { path: graph.primaryArea }
            }
            ShapePath {
                strokeColor: graph.primaryPoints.length > 1 ? graph.inkOf(graph.primary) : Theme.clear
                strokeWidth: graph.stroke
                fillColor: Theme.clear
                joinStyle: ShapePath.RoundJoin
                capStyle: ShapePath.RoundCap
                strokeStyle: graph.primary && graph.primary.tone !== "accent" && graph.secondary ? ShapePath.DashLine : ShapePath.SolidLine
                dashPattern: [3, 3]
                PathPolyline { path: graph.primaryPoints }
            }
        }

        // The newest sample of the first series.
        Rectangle {
            visible: graph.lastPoint !== null
            width: Theme.space(1.5)
            height: width
            radius: width / 2
            x: graph.lastPoint ? graph.lastPoint.x - width / 2 : 0
            y: graph.lastPoint ? graph.lastPoint.y - height / 2 : 0
            color: graph.inkOf(graph.primary)
        }
    }

    // The well's hairline, drawn over the content like a card's.
    Rectangle {
        anchors.fill: parent
        radius: Theme.radiusMd
        color: Theme.clear
        border.width: Theme.hairline
        border.color: Theme.line
    }
}
