pragma ComponentBehavior: Bound
import QtQuick

// Every mark up op of the picture drawn as one layer of ink (AnnotationStroke each), over nothing: the background
// stays transparent, so the same item is what the screen shows over the picture and what is saved as the overlay
// PNG. `unit` is output pixels per edit pixel, (shiftX, shiftY) the edit pixel at the output's left-top corner.
// `live` is the op being drawn right now, shown with the others.
Item {
    id: marks

    property var ops: []
    property var live: null
    property real unit: 1
    property real shiftX: 0
    property real shiftY: 0

    Repeater {
        model: marks.ops
        delegate: AnnotationStroke {
            required property var modelData
            spec: modelData
            unit: marks.unit
            shiftX: marks.shiftX
            shiftY: marks.shiftY
        }
    }
    AnnotationStroke {
        spec: marks.live
        unit: marks.unit
        shiftX: marks.shiftX
        shiftY: marks.shiftY
    }
}
