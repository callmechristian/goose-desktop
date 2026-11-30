import QtQuick
import "GaggleClient.js" as Gaggle

// A small drawing of the quick reply card: the clock, check, double check and alert of a bubble's status and the
// Retry arrow, the Messenger app's own paths (GaggleClient.glyphSvg). The kit's GooseIcon has no double check (an
// unknown name quietly draws the app-window glyph), so these are drawn here the way the kit draws its icons: an SVG
// rasterised at device pixels in an Image. An Image is a textured item, so it is cut by a clipping list in the
// software renderer too (a Shape there ignores the clip), and crisp in both.
Item {
    id: glyph

    property string name: ""
    property color color: Theme.textSubtle
    property real size: 14

    implicitWidth: Math.round(size)
    implicitHeight: Math.round(size)

    readonly property string ink: "rgb(" + Math.round(color.r * 255) + "," + Math.round(color.g * 255) + ","
                                  + Math.round(color.b * 255) + ")"

    Image {
        anchors.fill: parent
        source: {
            const svg = Gaggle.glyphSvg(glyph.name, glyph.ink, 0)
            return svg.length ? "data:image/svg+xml," + encodeURIComponent(svg) : ""
        }
        sourceSize.width: Math.max(1, Math.round(width * Screen.devicePixelRatio))
        sourceSize.height: Math.max(1, Math.round(height * Screen.devicePixelRatio))
        fillMode: Image.PreserveAspectFit
        smooth: true
        cache: true
        asynchronous: false
    }
}
