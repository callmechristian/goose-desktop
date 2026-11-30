import QtQuick
import QtQuick.Shapes

// Indeterminate activity: an arc over a faint track. It turns only while
// running, visible, its window is shown and Theme.motion is on; otherwise it
// rests as a static arc. size: 14 | 16 | 20 (Theme.iconXs / iconSm / iconLg).
// The speed is fixed, not scaled by the motion mode, because a slower spinner
// reads as stalled. In the software renderer the arc is drawn through a layer,
// because Shapes there ignore a clipping ancestor (a scrolled list).
// phase (degrees, clockwise) turns the resting arc; a renderer that draws its own frames poses
// each frame with it instead of rotating a raster.
Item {
    id: spinner

    property real size: Theme.iconSm
    property color color: Theme.textMuted
    property bool running: true
    property real phase: 0
    readonly property bool windowShown: spinner.Window.window ? spinner.Window.window.visible : false
    readonly property bool spinning: running && visible && windowShown && Theme.motion

    implicitWidth: size
    implicitHeight: size
    Accessible.role: Accessible.Indicator
    Accessible.name: "Loading"

    Item {
        id: frame
        anchors.centerIn: parent
        width: Math.round(spinner.size)
        height: width
        // The layer holds the turning arc, so it is redrawn upright every frame.
        layer.enabled: spinner.GraphicsInfo.api === GraphicsInfo.Software

        Shape {
            id: shape
            readonly property real stroke: Math.max(1.5, Math.round(spinner.size / 8 * 2) / 2)
            readonly property real r: (width - stroke) / 2

            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer

            ShapePath {
                strokeColor: Theme.alpha(spinner.color, 0.2)
                strokeWidth: shape.stroke
                fillColor: "transparent"
                PathAngleArc {
                    centerX: shape.width / 2
                    centerY: shape.height / 2
                    radiusX: shape.r
                    radiusY: shape.r
                    startAngle: 0
                    sweepAngle: 360
                }
            }
            ShapePath {
                strokeColor: spinner.color
                strokeWidth: shape.stroke
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap
                PathAngleArc {
                    centerX: shape.width / 2
                    centerY: shape.height / 2
                    radiusX: shape.r
                    radiusY: shape.r
                    startAngle: -90 + spinner.phase
                    sweepAngle: 110
                }
            }

            RotationAnimator on rotation {
                from: 0
                to: 360
                duration: 760
                loops: Animation.Infinite
                running: spinner.spinning
            }
        }
    }
}
