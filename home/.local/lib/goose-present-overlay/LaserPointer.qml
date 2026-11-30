import QtQuick
import "style"
import "Ink.js" as Ink

// The laser pointer: a bright dot at the pointer with a soft glow, and a short trail that thins out over
// Ink.TRAIL_MS. The trail's segments are drawn opaque into one layer shown at 70%, so where they overlap at a
// bend they blend once. With motion off there is no trail, only the dot.
Item {
    id: laser

    property bool shown: false
    property point position: Qt.point(-10000, -10000)
    property bool present: false             // the pointer is on this screen
    property color ink: Theme.inkEmber
    property var trail: []
    property real now: 0
    // Renders: false keeps `trail` and `now` as they are set (no clock, no new points).
    property bool live: true

    readonly property var segments: Ink.trailSegments(trail, now)
    readonly property real dot: GooseMetrics.px(12)
    readonly property real thickness: GooseMetrics.px(7)

    visible: shown
    Accessible.ignored: true

    onPositionChanged: {
        if (!live)
            return;
        const t = Date.now();
        now = t;
        trail = Theme.motion && present ? Ink.trailAdd(Ink.trailPrune(trail, t), position.x, position.y, t) : [];
    }
    onShownChanged: if (live) trail = []

    FrameAnimation {
        running: laser.live && laser.shown && laser.trail.length > 1
        onTriggered: {
            laser.now = Date.now();
            if (laser.segments.length === 0)
                laser.trail = laser.trail.slice(-1);
        }
    }

    Item {
        anchors.fill: parent
        opacity: 0.7
        layer.enabled: laser.segments.length > 0
        Repeater {
            model: Ink.TRAIL_POINTS
            Rectangle {
                required property int index
                readonly property var segment: laser.segments[index] || null
                visible: segment !== null
                height: segment ? Math.max(1, laser.thickness * segment.life) : 0
                width: segment ? segment.length + height : 0
                x: segment ? segment.x - width / 2 : 0
                y: segment ? segment.y - height / 2 : 0
                radius: height / 2
                rotation: segment ? segment.angle : 0
                antialiasing: true
                color: laser.ink
            }
        }
    }

    Item {
        x: laser.position.x
        y: laser.position.y
        visible: laser.present
        Rectangle {          // glow
            width: laser.dot * 2.6
            height: width
            radius: width / 2
            x: -width / 2
            y: -height / 2
            color: Theme.alpha(laser.ink, 0.28)
        }
        Rectangle {          // the dot, with a dark edge so it reads on a light slide
            width: laser.dot
            height: width
            radius: width / 2
            x: -width / 2
            y: -height / 2
            color: laser.ink
            border.width: Theme.hairline
            border.color: Theme.lineInverse
        }
        Rectangle {          // hot core
            width: Math.round(laser.dot * 0.38)
            height: width
            radius: width / 2
            x: -width / 2
            y: -height / 2
            color: Theme.alpha(Theme.text, 0.85)
        }
    }
}
