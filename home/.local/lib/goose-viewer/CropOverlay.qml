pragma ComponentBehavior: Bound
import QtQuick
import "EditLogic.js" as Edit
import "style"

// The crop drawn over the picture (the Edit board): the outside dimmed, a 2px light border, thick L-shaped corner
// handles and, while Crop is the tool, rule-of-thirds lines. It fills the picture's frame; `crop` is in edit
// pixels and `unit` the screen pixels per edit pixel. It only draws: the pointer is Editor.qml's.
Item {
    id: overlay

    property var crop: ({x: 0, y: 0, w: 1, h: 1})
    property real unit: 1
    property bool thirds: true

    readonly property real edgeL: crop.x * unit
    readonly property real edgeT: crop.y * unit
    readonly property real cw: crop.w * unit
    readonly property real ch: crop.h * unit
    readonly property real arm: GooseMetrics.px(Edit.HANDLE_PX)
    readonly property real thick: GooseMetrics.px(4)

    Accessible.ignored: true

    // The dimmed outside: four bars around the crop.
    Rectangle { x: 0; y: 0; width: overlay.width; height: Math.max(0, overlay.edgeT); color: Theme.scrim }
    Rectangle { x: 0; y: overlay.edgeT + overlay.ch; width: overlay.width; height: Math.max(0, overlay.height - overlay.edgeT - overlay.ch); color: Theme.scrim }
    Rectangle { x: 0; y: overlay.edgeT; width: Math.max(0, overlay.edgeL); height: overlay.ch; color: Theme.scrim }
    Rectangle { x: overlay.edgeL + overlay.cw; y: overlay.edgeT; width: Math.max(0, overlay.width - overlay.edgeL - overlay.cw); height: overlay.ch; color: Theme.scrim }

    // The border, inside the crop's edge.
    Rectangle {
        x: overlay.edgeL
        y: overlay.edgeT
        width: overlay.cw
        height: overlay.ch
        color: Theme.clear
        border.width: Theme.focusWidth
        border.color: Theme.text
    }

    // Thirds.
    Repeater {
        model: overlay.thirds ? [1, 2] : []
        delegate: Item {
            required property int modelData
            Rectangle {
                x: overlay.edgeL + overlay.cw * parent.modelData / 3
                y: overlay.edgeT
                width: Theme.hairline
                height: overlay.ch
                color: Theme.alpha(Theme.text, 0.35)
            }
            Rectangle {
                x: overlay.edgeL
                y: overlay.edgeT + overlay.ch * parent.modelData / 3
                width: overlay.cw
                height: Theme.hairline
                color: Theme.alpha(Theme.text, 0.35)
            }
        }
    }

    // Corner handles: two arms each, inside the crop.
    Repeater {
        model: [{sx: 0, sy: 0}, {sx: 1, sy: 0}, {sx: 0, sy: 1}, {sx: 1, sy: 1}]
        delegate: Item {
            id: corner
            required property var modelData
            readonly property real cx: overlay.edgeL + corner.modelData.sx * overlay.cw
            readonly property real cy: overlay.edgeT + corner.modelData.sy * overlay.ch
            readonly property real armX: Math.min(overlay.arm, overlay.cw)
            readonly property real armY: Math.min(overlay.arm, overlay.ch)
            Rectangle {
                x: corner.modelData.sx === 0 ? corner.cx : corner.cx - corner.armX
                y: corner.modelData.sy === 0 ? corner.cy : corner.cy - overlay.thick
                width: corner.armX
                height: overlay.thick
                color: Theme.text
            }
            Rectangle {
                x: corner.modelData.sx === 0 ? corner.cx : corner.cx - overlay.thick
                y: corner.modelData.sy === 0 ? corner.cy : corner.cy - corner.armY
                width: overlay.thick
                height: corner.armY
                color: Theme.text
            }
        }
    }
}
