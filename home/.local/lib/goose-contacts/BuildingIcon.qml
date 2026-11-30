import QtQuick
import QtQuick.Shapes

// Lucide's building-2, inlined: the kit's pinned icon set does not have it yet (the business tile and the
// Business toggle use it). Same 24-unit outline, drawn at any size.
Item {
    id: icon
    property color color: "#9AADB8"
    property real size: GooseMetrics.px(20)
    property real stroke: 1.75
    implicitWidth: size
    implicitHeight: size
    Shape {
        width: 24
        height: 24
        scale: icon.size / 24
        transformOrigin: Item.TopLeft
        preferredRendererType: Shape.CurveRenderer
        ShapePath {
            strokeColor: icon.color
            strokeWidth: icon.stroke
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            PathSvg {
                path: "M6 22V4a2 2 0 0 1 2-2h8a2 2 0 0 1 2 2v18Z M6 12H4a2 2 0 0 0-2 2v6a2 2 0 0 0 2 2h2 "
                    + "M18 9h2a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2h-2 M10 6h4 M10 10h4 M10 14h4 M10 18h4"
            }
        }
    }
}
