import QtQuick

// A small analog clock face (the vitals strip's "their local time"): ticks, a white hour hand, an Ember minute hand.
Canvas {
    id: face
    property int hour: 0
    property int minute: 0
    property real size: GooseMetrics.px(52)
    implicitWidth: size
    implicitHeight: size
    onHourChanged: requestPaint()
    onMinuteChanged: requestPaint()
    onSizeChanged: requestPaint()
    onPaint: {
        const ctx = getContext("2d");
        ctx.reset();
        const c = width / 2;
        const at = (deg, r) => ({x: c + r * Math.sin(deg * Math.PI / 180), y: c - r * Math.cos(deg * Math.PI / 180)});
        ctx.beginPath();
        ctx.arc(c, c, c - 1, 0, 2 * Math.PI);
        ctx.fillStyle = "#0E1012";
        ctx.fill();
        ctx.strokeStyle = "rgba(238,234,228,0.16)";
        ctx.lineWidth = 1;
        ctx.stroke();
        for (let deg = 0; deg < 360; deg += 30) {
            const a = at(deg, width * 0.43);
            const b = at(deg, width * 0.47);
            ctx.beginPath();
            ctx.moveTo(a.x, a.y);
            ctx.lineTo(b.x, b.y);
            ctx.strokeStyle = deg % 90 === 0 ? "rgba(238,234,228,0.55)" : "rgba(238,234,228,0.25)";
            ctx.lineWidth = 1.4;
            ctx.lineCap = "round";
            ctx.stroke();
        }
        const h = at(((face.hour % 12) + face.minute / 60) * 30, width * 0.26);
        const m = at(face.minute * 6, width * 0.38);
        ctx.beginPath(); ctx.moveTo(c, c); ctx.lineTo(h.x, h.y); ctx.strokeStyle = "#EEEAE4"; ctx.lineWidth = 2.6; ctx.stroke();
        ctx.beginPath(); ctx.moveTo(c, c); ctx.lineTo(m.x, m.y); ctx.strokeStyle = "#D98B5F"; ctx.lineWidth = 1.8; ctx.stroke();
        ctx.beginPath(); ctx.arc(c, c, 2.2, 0, 2 * Math.PI); ctx.fillStyle = "#D98B5F"; ctx.fill();
    }
    Component.onCompleted: requestPaint()
}
