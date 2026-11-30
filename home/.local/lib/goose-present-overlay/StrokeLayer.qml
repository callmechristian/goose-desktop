import QtQuick
import "Ink.js" as Ink

// The finished strokes of the drawing: one InkStroke each, made when the stroke joins the drawing and dropped
// when it leaves it (erased, undone, cleared), so a new stroke never rebuilds the others. Stacked in drawing
// order.
Item {
    id: layer

    property var strokes: []
    readonly property int count: strokes.length
    // Stroke id -> its item.
    property var items: ({})

    Accessible.ignored: true
    onStrokesChanged: sync()
    Component.onCompleted: sync()

    function sync(): void {
        const plan = Ink.syncPlan(Object.keys(items).map(Number), strokes.map(s => s.id));
        for (const id of plan.destroy) {
            items[id].destroy();
            delete items[id];
        }
        for (let i = 0; i < strokes.length; ++i) {
            const spec = strokes[i];
            let item = items[spec.id];
            if (!item) {
                item = strokeItem.createObject(layer, {spec: spec});
                items[spec.id] = item;
            }
            item.z = i;
        }
    }

    Component {
        id: strokeItem
        InkStroke {}
    }
}
