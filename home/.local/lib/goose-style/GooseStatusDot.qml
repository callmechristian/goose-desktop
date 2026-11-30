import QtQuick

// A small status dot. pulsing adds a soft expanding halo for live states
// (with rich motion, while visible and its window is shown; otherwise a still
// halo). Give it a label for screen readers.
//     GooseStatusDot { tone: "success"; label: "Online"; pulsing: true }
Item {
    id: dot

    property string tone: "success"         // neutral | accent | success | warning | danger | info
    property real size: Theme.s2
    property bool pulsing: false
    property string label

    property real previewPhase: -1          // 0..1 freezes the halo at that point of its pulse (galleries)

    readonly property color ink: tone === "neutral" ? Theme.textSubtle : Theme.tone(tone)
    readonly property bool frozen: previewPhase >= 0
    // A hidden Quickshell window keeps its items visible: the loop also waits for the window.
    readonly property bool windowShown: dot.Window.window ? dot.Window.window.visible : false
    readonly property bool animating: pulsing && !frozen && Theme.richMotion && visible && windowShown
    readonly property int period: 1800      // halo loop length (ms)

    implicitWidth: size
    implicitHeight: size
    Accessible.role: Accessible.Indicator
    Accessible.name: label

    Rectangle {
        id: halo
        anchors.centerIn: parent
        width: dot.size
        height: width
        radius: width / 2
        color: dot.ink
        visible: dot.pulsing
        // Still halo when loops are off; the animation drives these otherwise.
        scale: dot.frozen ? 1 + 1.8 * dot.previewPhase : 1.9
        opacity: dot.frozen ? 0.5 * (1 - dot.previewPhase) : 0.22
    }

    ParallelAnimation {
        running: dot.animating
        loops: Animation.Infinite
        onStopped: {
            halo.scale = Qt.binding(() => dot.frozen ? 1 + 1.8 * dot.previewPhase : 1.9)
            halo.opacity = Qt.binding(() => dot.frozen ? 0.5 * (1 - dot.previewPhase) : 0.22)
        }
        NumberAnimation {
            target: halo
            property: "scale"
            from: 1
            to: 2.8
            duration: dot.period
            easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: halo
            property: "opacity"
            from: 0.5
            to: 0
            duration: dot.period
            easing.type: Easing.OutQuad
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: dot.ink
    }
}
