import QtQuick
import QtQuick.Shapes
import "style"

// The spotlight: the whole screen dimmed except a soft-edged circle at the pointer. One full-screen rectangle
// filled with a radial gradient (clear inside `radius`, dim from `radius + feather` on), so following the
// pointer only moves the gradient's centre. It fades in and out with the motion setting.
Item {
    id: spot

    property bool shown: false
    property point center: Qt.point(width / 2, height / 2)
    property real radius: GooseMetrics.px(200)
    readonly property real feather: GooseMetrics.px(28)
    readonly property real reach: radius + feather
    // The kit's canvas at 72%: the slide stays legible around the light, the light reads at once.
    readonly property color dim: Theme.alpha(Theme.bg, 0.72)

    visible: opacity > 0
    opacity: shown ? 1 : 0
    Accessible.ignored: true

    Behavior on opacity {
        enabled: Theme.motion
        NumberAnimation { duration: Theme.durSlow; easing.type: Theme.easeStandard }
    }

    Shape {
        anchors.fill: parent
        ShapePath {
            strokeWidth: -1
            strokeColor: Theme.clear
            fillGradient: RadialGradient {
                centerX: spot.center.x
                centerY: spot.center.y
                centerRadius: spot.reach
                focalX: spot.center.x
                focalY: spot.center.y
                focalRadius: 0
                GradientStop { position: 0; color: Theme.alpha(spot.dim, 0) }
                GradientStop { position: spot.radius / spot.reach; color: Theme.alpha(spot.dim, 0) }
                GradientStop { position: 1; color: spot.dim }
            }
            PathRectangle { x: 0; y: 0; width: spot.width; height: spot.height }
        }
    }
}
