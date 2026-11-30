import QtQuick
import QtQuick.Shapes
import "EditLogic.js" as Edit
import "style"

// One mark up op (EditLogic.js: {kind, ink, width, points, text, size}, in edit pixels) drawn at `unit` output
// pixels per edit pixel with the output's left-top at (shiftX, shiftY) edit pixels. The screen (unit = the fit
// scale, no shift) and the saved overlay (unit = the export scale, shift = the crop's corner) draw through this
// one item, so they cannot drift. Adapted from goose-present-overlay/InkStroke.qml:
// - Light ink (yellow, white) gets a faint dark halo, so it still reads on a light picture; the highlighter never does.
// - The highlighter is drawn once into a layer and shown at 35%: where it crosses itself it blends once, as a marker does.
// - A click with the pen is a dot; an arrow's head is a filled, slightly rounded triangle; a box has rounded corners.
// - Text is the ink on a dark rounded chip, its top left where the op's point is.
// A blur op draws nothing here: it is shown pixelated on screen (BlurPreview) and done by the helper at save.
Item {
    id: stroke

    property var spec: null
    property real unit: 1
    property real shiftX: 0
    property real shiftY: 0

    readonly property var op: spec ? Edit.scaledOp(spec, unit, shiftX, shiftY) : null
    readonly property bool isText: !!op && op.kind === "text"
    readonly property bool drawsLines: !!op && op.kind !== "blur" && op.kind !== "text"
    readonly property real halo: op ? Math.max(1, op.width * 0.12) : 1
    readonly property var geometry: drawsLines ? Edit.geometry(op, halo) : null
    readonly property bool highlighter: !!op && op.kind === "highlighter"
    readonly property bool arrow: !!op && op.kind === "arrow"
    readonly property bool haloed: !!op && !highlighter && Edit.needsHalo(op.ink)
    readonly property color ink: op ? Theme.ink(op.ink) : Theme.clear
    readonly property real lineWidth: op ? op.width : 0
    readonly property var lines: geometry ? geometry.lines.map(line => line.map(p => Qt.point(p.x, p.y))) : []
    readonly property var head: geometry ? geometry.head.map(p => Qt.point(p.x, p.y)) : []
    readonly property var headRing: head.length > 2 ? [head.concat([head[0]])] : []
    // The head's outline is drawn in the ink too (round joins soften its corners); a dot is a plain disc.
    readonly property real headLine: arrow ? Math.max(1, lineWidth / 2) : 0
    readonly property real textPx: isText ? Math.max(1, Math.round(op.size)) : 1

    x: isText ? op.points[0].x : (geometry ? geometry.box.x : 0)
    y: isText ? op.points[0].y : (geometry ? geometry.box.y : 0)
    width: isText ? chip.width : (geometry ? geometry.box.w : 0)
    height: isText ? chip.height : (geometry ? geometry.box.h : 0)
    opacity: highlighter ? Edit.HIGHLIGHTER_OPACITY : 1
    layer.enabled: highlighter
    layer.smooth: true
    Accessible.ignored: true

    Shape {
        anchors.fill: parent
        visible: stroke.drawsLines
        preferredRendererType: Shape.CurveRenderer

        // The halo: under the line, and around the head.
        ShapePath {
            strokeColor: stroke.haloed ? Theme.lineInverse : Theme.clear
            strokeWidth: !stroke.haloed || stroke.lines.length === 0 ? -1 : stroke.lineWidth + 2 * stroke.halo
            fillColor: Theme.clear
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            PathMultiline { paths: stroke.lines }
        }
        ShapePath {
            strokeColor: stroke.haloed ? Theme.lineInverse : Theme.clear
            strokeWidth: !stroke.haloed || stroke.headRing.length === 0 ? -1 : stroke.headLine + 2 * stroke.halo
            fillColor: Theme.clear
            joinStyle: ShapePath.RoundJoin
            PathMultiline { paths: stroke.headRing }
        }
        // The ink.
        ShapePath {
            strokeColor: stroke.ink
            strokeWidth: stroke.lines.length === 0 ? -1 : stroke.lineWidth
            fillColor: Theme.clear
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            PathMultiline { paths: stroke.lines }
        }
        ShapePath {
            strokeColor: stroke.ink
            strokeWidth: stroke.headLine > 0 ? stroke.headLine : -1
            fillColor: stroke.head.length > 2 ? stroke.ink : Theme.clear
            joinStyle: ShapePath.RoundJoin
            PathPolyline { path: stroke.head }
        }
    }

    Rectangle {
        id: chip
        visible: stroke.isText
        readonly property real padX: stroke.textPx * 0.5
        readonly property real padY: stroke.textPx * 0.28
        width: label.implicitWidth + 2 * padX
        height: label.implicitHeight + 2 * padY
        radius: stroke.textPx * 0.3
        color: Theme.overlay

        Text {
            id: label
            x: chip.padX
            y: chip.padY
            text: stroke.isText ? stroke.op.text : ""
            textFormat: Text.PlainText
            color: stroke.ink
            font.family: Theme.font
            font.pixelSize: stroke.textPx
            font.weight: Theme.weightMedium
        }
    }
}
