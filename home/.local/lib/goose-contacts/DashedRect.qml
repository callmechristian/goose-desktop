import QtQuick
import QtQuick.Shapes

// A rounded rectangle with a dashed edge (Rectangle has no dashed border): the "unknown, add it here" ghost of the person
// database. `fill` paints inside, `dash` is the stroke colour, `radius` the corner (a pill when it is half the height).
Item {
    id: box
    property real radius: GooseMetrics.px(10)
    property color dash: Qt.rgba(0.933, 0.918, 0.894, 0.22)
    property color fill: "transparent"
    property real strokeWidth: 1
    readonly property real r: Math.min(radius, width / 2, height / 2)
    readonly property real inset: strokeWidth / 2
    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        ShapePath {
            strokeColor: box.dash
            strokeWidth: box.strokeWidth
            fillColor: box.fill
            strokeStyle: ShapePath.DashLine
            dashPattern: [3.5, 3]
            capStyle: ShapePath.FlatCap
            startX: box.inset + box.r
            startY: box.inset
            PathLine { x: box.width - box.inset - box.r; y: box.inset }
            PathArc { x: box.width - box.inset; y: box.inset + box.r; radiusX: box.r; radiusY: box.r }
            PathLine { x: box.width - box.inset; y: box.height - box.inset - box.r }
            PathArc { x: box.width - box.inset - box.r; y: box.height - box.inset; radiusX: box.r; radiusY: box.r }
            PathLine { x: box.inset + box.r; y: box.height - box.inset }
            PathArc { x: box.inset; y: box.height - box.inset - box.r; radiusX: box.r; radiusY: box.r }
            PathLine { x: box.inset; y: box.inset + box.r }
            PathArc { x: box.inset + box.r; y: box.inset; radiusX: box.r; radiusY: box.r }
        }
    }
}
