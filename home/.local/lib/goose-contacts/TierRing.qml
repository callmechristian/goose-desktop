import QtQuick
import QtQuick.Shapes
import "GooseStyle.js" as Style
import "Tier.js" as Tier

// The Rings look: a ring of `segments` arcs around its content (default content = children), the first
// `level` of them lit in `color` (clockwise from the top), the rest dim. `dashed` draws the dashed ring of
// someone without a tier yet. Resolution independent (QtQuick.Shapes, curve renderer).
Item {
    id: ring
    property real size: GooseMetrics.px(46)
    property real thickness: GooseMetrics.px(4)
    property int segments: 7
    property int level: 0
    property color color: Style.accent
    property bool dashed: false
    property color dashColor: Tier.UNTIERED
    property color dimColor: Tier.DIM
    // Gap between neighbouring segments, in degrees (wider on small rings, where 9 would close up).
    property real gap: size >= GooseMetrics.px(40) ? 9 : 14
    readonly property real inset: thickness + GooseMetrics.px(3)
    readonly property real innerSize: Math.max(0, size - 2 * inset)
    default property alias content: inner.data
    implicitWidth: size
    implicitHeight: size

    function arcs(from, to) {
        const radius = size / 2 - thickness / 2;
        const centre = size / 2;
        const step = 360 / Math.max(1, segments);
        const point = degrees => {
            const radians = degrees * Math.PI / 180;
            return (centre + radius * Math.sin(radians)).toFixed(2) + " " + (centre - radius * Math.cos(radians)).toFixed(2);
        };
        let path = "";
        for (let at = from; at < to; at++) {
            const start = at * step + gap / 2;
            const end = (at + 1) * step - gap / 2;
            path += "M " + point(start) + " A " + radius + " " + radius + " 0 " + (end - start > 180 ? 1 : 0) + " 1 " + point(end) + " ";
        }
        return path;
    }
    readonly property string litPath: arcs(0, Math.min(segments, level))
    readonly property string dimPath: arcs(Math.min(segments, level), segments)
    readonly property string circlePath: {
        const radius = size / 2 - thickness / 2;
        const centre = size / 2;
        return "M " + centre + " " + (centre - radius) + " A " + radius + " " + radius + " 0 1 1 " + centre + " " + (centre + radius)
            + " A " + radius + " " + radius + " 0 1 1 " + centre + " " + (centre - radius);
    }

    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        ShapePath {
            strokeColor: ring.dimColor
            strokeWidth: ring.thickness
            fillColor: "transparent"
            capStyle: ShapePath.FlatCap
            PathSvg { path: ring.dashed ? "" : ring.dimPath }
        }
        ShapePath {
            strokeColor: ring.color
            strokeWidth: ring.thickness
            fillColor: "transparent"
            capStyle: ShapePath.FlatCap
            PathSvg { path: ring.dashed ? "" : ring.litPath }
        }
        ShapePath {
            strokeColor: ring.dashed ? ring.dashColor : "transparent"
            strokeWidth: ring.thickness
            fillColor: "transparent"
            strokeStyle: ShapePath.DashLine
            dashPattern: [1.6, 1.6]
            capStyle: ShapePath.FlatCap
            PathSvg { path: ring.dashed ? ring.circlePath : "" }
        }
    }
    Item {
        id: inner
        anchors.fill: parent
        anchors.margins: ring.inset
    }
}
