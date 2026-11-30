import QtQuick

// A progress ring (the vitals strip's days-to-go): a quiet track, `fraction` of it drawn in `color`, content in the middle.
Item {
    id: ring
    property real fraction: 0
    property color color: "#F2803A"
    property real thickness: GooseMetrics.px(4)
    property real size: GooseMetrics.px(48)
    default property alias content: inner.data
    implicitWidth: size
    implicitHeight: size
    onFractionChanged: canvas.requestPaint()
    onColorChanged: canvas.requestPaint()
    Canvas {
        id: canvas
        anchors.fill: parent
        onPaint: {
            const ctx = getContext("2d");
            ctx.reset();
            const c = width / 2;
            const r = c - ring.thickness / 2;
            ctx.lineWidth = ring.thickness;
            ctx.lineCap = "round";
            ctx.beginPath();
            ctx.arc(c, c, r, 0, 2 * Math.PI);
            ctx.strokeStyle = "rgba(238,234,228,0.10)";
            ctx.stroke();
            if (ring.fraction > 0.001) {
                ctx.beginPath();
                ctx.arc(c, c, r, -Math.PI / 2, -Math.PI / 2 + 2 * Math.PI * Math.min(1, ring.fraction), false);
                ctx.strokeStyle = ring.color;
                ctx.stroke();
            }
        }
        Component.onCompleted: requestPaint()
    }
    Item { id: inner; anchors.fill: parent }
}
