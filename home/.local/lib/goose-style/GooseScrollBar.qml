import QtQuick
import QtQuick.Controls

// Thin overlay scrollbar (6px thumb, no track). Hidden at rest; fades in while
// content scrolls or the pointer is over it, and lingers briefly afterwards.
//     Flickable { ScrollBar.vertical: GooseScrollBar {} }
ScrollBar {
    id: bar

    property string previewState: ""     // "hover" | "pressed": show statically (galleries)
    readonly property int thickness: Theme.space(1.5)
    readonly property bool engaged: hovered || pressed || previewState.length > 0
    readonly property bool wanted: policy === ScrollBar.AlwaysOn || previewState.length > 0
                                   || (policy === ScrollBar.AsNeeded && size < 1.0 && (active || engaged))
    property bool lingering: false

    onWantedChanged: {
        if (!wanted) {
            lingering = true
            lingerTimer.restart()
        }
    }
    Timer {
        id: lingerTimer
        interval: 650           // hide delay after scrolling stops (not a transition)
        onTriggered: bar.lingering = false
    }

    visible: policy !== ScrollBar.AlwaysOff
    hoverEnabled: true
    minimumSize: 0.08
    padding: Theme.space(0.5)
    implicitWidth: horizontal ? 0 : thickness + leftPadding + rightPadding
    implicitHeight: horizontal ? thickness + topPadding + bottomPadding : 0

    contentItem: Rectangle {
        implicitWidth: bar.thickness
        implicitHeight: bar.thickness
        radius: Math.min(width, height) / 2
        color: bar.engaged ? Theme.textMuted : Theme.textSubtle
        opacity: bar.wanted || bar.lingering ? (bar.engaged ? 0.75 : 0.5) : 0
        Behavior on opacity {
            enabled: Theme.motion
            NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
        }
        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }
    }
    background: Item {}
}
