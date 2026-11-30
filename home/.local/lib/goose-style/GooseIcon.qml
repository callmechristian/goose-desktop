import QtQuick
import "GooseIconData.js" as IconData

// A pinned Lucide (or attributed Arcticons) outline, tinted and rasterised at
// device pixels. Unknown names resolve like the desktop theme (app-window).
// This file is symlinked into surfaces without the Theme singleton, so it keeps
// literal defaults. `stroke` is in 24-unit icon space: 2 is the upstream width
// (existing callers render identically); new UI passes Theme.iconStroke.
Item {
    id: root
    property string name: "app-window"
    property color color: "#EEEAE4"
    property real size: 20
    property real stroke: 2
    readonly property int pixelSize: Math.max(1, Math.round(size))
    implicitWidth: pixelSize
    implicitHeight: pixelSize

    Image {
        anchors.fill: parent
        source: IconData.source(root.name, root.color, root.stroke)
        sourceSize.width: Math.max(1, Math.round(width * Screen.devicePixelRatio))
        sourceSize.height: Math.max(1, Math.round(height * Screen.devicePixelRatio))
        fillMode: Image.PreserveAspectFit
        smooth: true
        cache: true
        asynchronous: false
    }
}
