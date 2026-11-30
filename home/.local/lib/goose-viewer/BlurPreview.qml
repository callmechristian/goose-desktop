import QtQuick
import "style"

// What a "Blur to hide" rectangle will look like: the picture again, decoded coarsely (about 64 blocks along its
// longer side, so a block is longer side / 64 edit pixels, aligned to the oriented picture's top left) and drawn with
// square pixels, turned and mirrored like the picture, clipped to the rectangle. No shader: it works with the
// software renderer too. The real pixelation is the helper's, at save.
Item {
    id: blur

    property var rect: ({x: 0, y: 0, w: 0, h: 0})     // edit pixels
    property string source: ""
    property int natW: 0
    property int natH: 0
    property int quarter: 0
    property bool flipped: false
    property real unit: 1

    x: rect.x * unit
    y: rect.y * unit
    width: rect.w * unit
    height: rect.h * unit
    clip: true
    Accessible.ignored: true

    OrientedPicture {
        x: -blur.x
        y: -blur.y
        source: blur.source
        natW: blur.natW
        natH: blur.natH
        quarter: blur.quarter
        flipped: blur.flipped
        unit: blur.unit
        decodeSize: Qt.size(64, 64)
        pixelated: true
    }
    Rectangle {
        anchors.fill: parent
        color: Theme.clear
        border.width: Theme.hairline
        border.color: Theme.alpha(Theme.text, 0.35)
    }
}
