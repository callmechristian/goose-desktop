import QtQuick
import "EditLogic.js" as Edit

// The picture as the editor edits it: turned `quarter` quarter turns clockwise, then mirrored left-right (the
// order ImageStage shows it in), drawn at `unit` screen pixels per edit pixel. The item is the oriented picture's
// box (its width and height swap for odd quarters). `decodeSize` set to a small size draws a coarse copy of the
// same file with the pixels left square: the blur preview. The file's own EXIF turn is the Image's autoTransform.
Item {
    id: picture

    property string source: ""
    property int natW: 0                    // the file's size as the viewer decoded it (EXIF turn applied)
    property int natH: 0
    property int quarter: 0
    property bool flipped: false
    property real unit: 1
    property size decodeSize: Qt.size(0, 0)
    property bool pixelated: false

    readonly property var oriented: Edit.orientedSize(natW, natH, quarter)

    width: oriented.w * unit
    height: oriented.h * unit

    Item {
        x: picture.width / 2
        y: picture.height / 2
        width: 0
        height: 0
        transform: Scale { xScale: picture.flipped ? -1 : 1 }

        Item {
            width: 0
            height: 0
            rotation: picture.quarter * 90

            Image {
                id: image
                width: picture.natW * picture.unit
                height: picture.natH * picture.unit
                x: -width / 2
                y: -height / 2
                source: picture.source
                asynchronous: true
                autoTransform: true
                cache: true
                fillMode: Image.Stretch
                smooth: !picture.pixelated
                mipmap: !picture.pixelated && picture.unit < 1
                sourceSize: picture.decodeSize
            }
        }
    }
}
