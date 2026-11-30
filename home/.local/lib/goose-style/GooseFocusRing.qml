import QtQuick

// Keyboard focus ring: a Theme.focusWidth (2px) Theme.focus outline drawn
// `offset` (2px) outside `target`, following its corner radius. Declare it
// inside the control so it paints above the content. Ancestors must not clip
// the 4px overhang; in tight clipped lists use offset: -thickness (inset ring).
Item {
    id: ring

    property Item target: parent
    property real radius: Theme.radiusMd        // the target's own corner radius
    property bool shown: !!target && (target.visualFocus === true || target.previewState === "focus")
    property int offset: 2
    property int thickness: Theme.focusWidth

    anchors.fill: target
    z: 100
    visible: opacity > 0
    opacity: shown ? 1 : 0
    Accessible.ignored: true

    Behavior on opacity {
        enabled: Theme.motion
        NumberAnimation { duration: Theme.durFast }
    }

    Rectangle {
        anchors.fill: parent
        anchors.margins: -(ring.offset + ring.thickness)
        radius: ring.radius > 0 ? Math.max(0, ring.radius + ring.offset + ring.thickness) : 0
        color: "transparent"
        border.width: ring.thickness
        border.color: Theme.focus
    }
}
