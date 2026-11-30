import QtQuick
import "Tier.js" as Tier

// A business: a rounded-square tile with a building glyph, no ring. With a logo (a photo of the card, CONTACTS-HUB.md 12.1) the
// logo stands in for the glyph.
Rectangle {
    id: tile
    property real size: GooseMetrics.px(46)
    property string photo: ""
    implicitWidth: size
    implicitHeight: size
    radius: Math.round(size * 0.3)
    border.width: 1
    border.color: Qt.rgba(0.604, 0.678, 0.722, 0.35)
    gradient: Gradient {
        GradientStop { position: 0; color: "#1E2428" }
        GradientStop { position: 1; color: "#14181B" }
    }
    Image {
        visible: tile.photo.length > 0 && status === Image.Ready
        anchors { fill: parent; margins: Math.round(tile.size * 0.12) }
        source: tile.photo.length ? "file://" + tile.photo : ""
        fillMode: Image.PreserveAspectFit
        asynchronous: true
        smooth: true
        sourceSize.width: Math.max(32, Math.round(tile.size * 2))
        sourceSize.height: Math.max(32, Math.round(tile.size * 2))
        objectName: "bizLogo"
    }
    BuildingIcon {
        visible: tile.photo.length === 0
        anchors.centerIn: parent
        size: Math.round(tile.size * 0.46)
        color: Tier.BUSINESS
        stroke: 1.6
    }
}
