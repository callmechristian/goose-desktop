import QtQuick
import "PersonIcons.js" as Icons

// A person-database icon: the app-local extras and brand glyphs (PersonIcons.js), else the pinned Lucide outline through
// GooseIcon. Same properties as GooseIcon so either can stand in the other's place.
Item {
    id: root
    property string name: "app-window"
    property color color: "#EEEAE4"
    property real size: 20
    property real stroke: 1.75
    readonly property int pixelSize: Math.max(1, Math.round(size))
    readonly property bool local: Icons.has(name)
    implicitWidth: pixelSize
    implicitHeight: pixelSize

    Image {
        visible: root.local
        anchors.fill: parent
        source: root.local ? Icons.source(root.name, root.color, root.stroke) : ""
        sourceSize.width: Math.max(1, Math.round(width * Screen.devicePixelRatio))
        sourceSize.height: Math.max(1, Math.round(height * Screen.devicePixelRatio))
        fillMode: Image.PreserveAspectFit
        smooth: true
        cache: true
        asynchronous: false
    }
    GooseIcon {
        visible: !root.local
        anchors.fill: parent
        name: root.name
        color: root.color
        size: root.size
        stroke: root.stroke
    }
}
