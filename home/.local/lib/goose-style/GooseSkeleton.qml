import QtQuick

// Loading placeholder: a rounded block with a slow, subtle shimmer (rich motion
// only, and only while visible with its window shown; static otherwise). Size
// it like the content it stands in for.
//     GooseSkeleton { width: 180; height: Theme.s3 }          // a text line
//     GooseSkeleton { circle: true; width: 32; height: 32 }   // an avatar
Rectangle {
    id: skeleton

    property bool circle: false
    property real phase: -0.5               // shimmer centre across the width, -0.5..1.5

    readonly property bool windowShown: skeleton.Window.window ? skeleton.Window.window.visible : false
    readonly property bool shimmering: Theme.richMotion && visible && windowShown && width > 0
    readonly property real band: 0.35       // half-width of the highlight, in widths
    readonly property color base: Theme.pressTint      // visible at a glance on any surface
    readonly property color glint: Theme.lineHover

    function at(t) {
        return Theme.mix(base, glint, Math.max(0, 1 - Math.abs(t - phase) / band))
    }
    function clamp01(t) { return Math.max(0, Math.min(1, t)) }

    implicitWidth: GooseMetrics.px(160)
    implicitHeight: Theme.s3
    radius: circle ? Math.min(width, height) / 2 : Math.min(Theme.radiusSm, height / 2)
    color: base
    gradient: shimmering ? sheen : null
    Accessible.role: Accessible.Indicator
    Accessible.name: "Loading"

    // Stops sit at clamped positions with colours sampled from the band, so a
    // highlight entering or leaving the edge is cut off correctly. Each stop
    // keeps its position in `pos`: GradientStop.position has no change signal,
    // so a binding that reads it warns.
    Gradient {
        id: sheen
        orientation: Gradient.Horizontal
        GradientStop { position: 0; color: skeleton.at(0) }
        GradientStop {
            readonly property real pos: skeleton.clamp01(skeleton.phase - skeleton.band)
            position: pos
            color: skeleton.at(pos)
        }
        GradientStop {
            readonly property real pos: skeleton.clamp01(skeleton.phase)
            position: pos
            color: skeleton.at(pos)
        }
        GradientStop {
            readonly property real pos: skeleton.clamp01(skeleton.phase + skeleton.band)
            position: pos
            color: skeleton.at(pos)
        }
        GradientStop { position: 1; color: skeleton.at(1) }
    }

    NumberAnimation on phase {
        running: skeleton.shimmering
        from: -0.5
        to: 1.5
        duration: 1600                      // loop length (ms)
        loops: Animation.Infinite
        easing.type: Easing.InOutSine
    }
}
