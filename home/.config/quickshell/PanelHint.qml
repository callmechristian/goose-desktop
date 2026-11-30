import QtQuick
import "goose-style"

// Smart-hide cue: when the pointer nears the bottom edge over a hidden island,
// a short Ember pill (with a soft glow) shows where that island will appear.
// indicatorWidth is the reveal hit width the shell measures; sizes stay
// unscaled so the edge trigger geometry never changes.
Item {
    id: hint
    property bool active: false
    readonly property int indicatorWidth: 44
    implicitWidth: 56
    implicitHeight: 10
    opacity: active ? 1 : 0
    visible: opacity > 0

    Behavior on opacity {
        enabled: Theme.motion
        NumberAnimation { duration: Theme.durFast; easing.type: Theme.easeStandard }
    }
    Rectangle {
        anchors.centerIn: parent
        width: parent.width
        height: parent.height
        radius: height / 2
        color: Theme.accentSoft
    }
    Rectangle {
        anchors.centerIn: parent
        width: hint.indicatorWidth
        height: Theme.s1
        radius: height / 2
        color: Theme.accent
    }
}
