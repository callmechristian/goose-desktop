import QtQuick
import QtQuick.Shapes
import "style"
import "Ink.js" as Ink

// One stroke of the drawing, as Ink.js describes it ({tool, color, width, points}). The item covers only the
// stroke's own box, so a highlighter's layer is no bigger than the stroke.
// - Light ink (yellow, white) gets a faint dark halo (Theme.lineInverse, 1 px each side), so it still reads on a
//   light slide; the highlighter never does.
// - The highlighter is drawn once into a layer and shown at 35%: where it crosses itself it blends once, as a
//   marker does.
// - A click with the pen is a dot; an arrow's head is a filled, slightly rounded triangle.
Item {
    id: stroke

    property var spec: null

    readonly property real halo: GooseMetrics.px(1)
    readonly property var geometry: spec ? Ink.geometry(spec, halo) : null
    readonly property bool highlighter: !!spec && spec.tool === "highlighter"
    readonly property bool arrow: !!spec && spec.tool === "arrow"
    readonly property bool haloed: !!spec && !highlighter && Ink.needsHalo(spec.color)
    readonly property color ink: spec ? Theme.ink(spec.color) : Theme.clear
    readonly property real lineWidth: spec ? spec.width : 0
    readonly property var lines: geometry ? geometry.lines.map(line => line.map(p => Qt.point(p.x, p.y))) : []
    readonly property var head: geometry ? geometry.head.map(p => Qt.point(p.x, p.y)) : []
    readonly property var headRing: head.length > 2 ? [head.concat([head[0]])] : []
    // The head's outline is drawn in the ink too (round joins soften its corners); a dot is a plain disc.
    readonly property real headLine: arrow ? Math.max(1, lineWidth / 2) : 0

    x: geometry ? geometry.box.x : 0
    y: geometry ? geometry.box.y : 0
    width: geometry ? geometry.box.w : 0
    height: geometry ? geometry.box.h : 0
    opacity: highlighter ? Ink.HIGHLIGHTER_OPACITY : 1
    layer.enabled: highlighter
    layer.smooth: true
    Accessible.ignored: true

    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        // The halo: under the line, and around the head.
        ShapePath {
            strokeColor: stroke.haloed ? Theme.lineInverse : Theme.clear
            strokeWidth: !stroke.haloed || stroke.lines.length === 0 ? -1 : stroke.lineWidth + 2 * stroke.halo
            fillColor: Theme.clear
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            PathMultiline { paths: stroke.lines }
        }
        ShapePath {
            strokeColor: stroke.haloed ? Theme.lineInverse : Theme.clear
            strokeWidth: !stroke.haloed || stroke.headRing.length === 0 ? -1 : stroke.headLine + 2 * stroke.halo
            fillColor: Theme.clear
            joinStyle: ShapePath.RoundJoin
            PathMultiline { paths: stroke.headRing }
        }
        // The ink.
        ShapePath {
            strokeColor: stroke.ink
            strokeWidth: stroke.lines.length === 0 ? -1 : stroke.lineWidth
            fillColor: Theme.clear
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            PathMultiline { paths: stroke.lines }
        }
        ShapePath {
            strokeColor: stroke.ink
            strokeWidth: stroke.headLine > 0 ? stroke.headLine : -1
            fillColor: stroke.head.length > 2 ? stroke.ink : Theme.clear
            joinStyle: ShapePath.RoundJoin
            PathPolyline { path: stroke.head }
        }
    }
}
