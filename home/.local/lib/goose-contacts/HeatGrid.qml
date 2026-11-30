pragma ComponentBehavior: Bound
import QtQuick
import "PStyle.js" as P
import "PersonLogic.js" as Person

// The 7 x 24 "best time to reach" grid (CONTACTS-HUB.md 11.1) in THEIR local time: one cell per hour, Monday first. Levels:
// 0 unset, 1 best (solid Ember), 2 good, 3 ok, 4 avoid (rose hatching). Read-only it shows a "now" marker; paintable it drags
// out a rectangle and fills it with the brush (0 erases). `grid` is a flat list of 168 levels (index = day * 24 + hour).
Item {
    id: heat
    property var grid: []
    property int nowDay: -1
    property int nowHour: -1
    property bool paintable: false
    property int brush: 1
    property real cellHeight: GooseMetrics.px(17)
    property bool unknown: false          // the empty ghost: no cell is lit
    signal painted(var next, string range)
    readonly property real labelWidth: GooseMetrics.px(22)
    readonly property real headHeight: GooseMetrics.px(16)
    readonly property real gap: 2
    readonly property real cellWidth: Math.max(2, (width - labelWidth - 24 * gap) / 24)
    readonly property var cells: Person.gridOf(grid)
    // The rectangle being dragged: {d0, h0, d1, h1} or null.
    property var selection: null
    readonly property string levelName: brush === 0 ? "Clear" : brush === 1 ? "Best" : brush === 2 ? "Good" : brush === 3 ? "Ok" : "Avoid"
    readonly property string selectionText: selection ? Person.rangeText(selection.d0, selection.h0, selection.d1, selection.h1, levelName) : ""
    implicitHeight: headHeight + 7 * (cellHeight + gap)
    objectName: "heatGrid"

    function cellX(hour) { return labelWidth + hour * (cellWidth + gap); }
    function cellY(day) { return headHeight + day * (cellHeight + gap); }
    function hourAt(x) { return Math.max(0, Math.min(23, Math.floor((x - labelWidth) / (cellWidth + gap)))); }
    function dayAt(y) { return Math.max(0, Math.min(6, Math.floor((y - headHeight) / (cellHeight + gap)))); }

    onCellsChanged: canvas.requestPaint()
    onNowHourChanged: canvas.requestPaint()
    onNowDayChanged: canvas.requestPaint()
    onWidthChanged: canvas.requestPaint()
    onUnknownChanged: canvas.requestPaint()

    Canvas {
        id: canvas
        anchors.fill: parent
        onPaint: {
            const ctx = getContext("2d");
            ctx.reset();
            ctx.clearRect(0, 0, width, height);
            const days = "MTWTFSS";
            ctx.font = "600 " + Math.round(heat.headHeight * 0.6) + "px 'Adwaita Mono'";
            ctx.textBaseline = "middle";
            ctx.fillStyle = "#7D8583";
            for (let hour = 0; hour < 24; hour += 6) ctx.fillText(String(hour), heat.cellX(hour), heat.headHeight / 2);
            for (let day = 0; day < 7; day++) {
                ctx.fillStyle = "#7D8583";
                ctx.fillText(days.charAt(day), 2, heat.cellY(day) + heat.cellHeight / 2);
                for (let hour = 0; hour < 24; hour++) {
                    const level = heat.unknown ? 0 : heat.cells[day * 24 + hour];
                    const x = heat.cellX(hour);
                    const y = heat.cellY(day);
                    const w = heat.cellWidth;
                    const h = heat.cellHeight;
                    const round = (r) => {
                        ctx.beginPath();
                        ctx.moveTo(x + r, y); ctx.lineTo(x + w - r, y); ctx.quadraticCurveTo(x + w, y, x + w, y + r);
                        ctx.lineTo(x + w, y + h - r); ctx.quadraticCurveTo(x + w, y + h, x + w - r, y + h);
                        ctx.lineTo(x + r, y + h); ctx.quadraticCurveTo(x, y + h, x, y + h - r);
                        ctx.lineTo(x, y + r); ctx.quadraticCurveTo(x, y, x + r, y); ctx.closePath();
                    };
                    round(3.5);
                    if (level === 1) { ctx.fillStyle = "#F2803A"; ctx.fill(); }
                    else if (level === 2) { ctx.fillStyle = "rgba(242,128,58,0.70)"; ctx.fill(); }
                    else if (level === 3) { ctx.fillStyle = "rgba(242,128,58,0.36)"; ctx.fill(); }
                    else if (level === 4) {
                        ctx.fillStyle = "rgba(242,136,155,0.07)"; ctx.fill();
                        ctx.save(); ctx.clip();
                        ctx.strokeStyle = "rgba(242,136,155,0.30)"; ctx.lineWidth = 1.2;
                        for (let k = -h; k < w + h; k += 4) { ctx.beginPath(); ctx.moveTo(x + k, y); ctx.lineTo(x + k - h, y + h); ctx.stroke(); }
                        ctx.restore();
                    } else {
                        ctx.strokeStyle = "rgba(238,234,228,0.10)"; ctx.lineWidth = 1;
                        ctx.stroke();
                    }
                    if (day === heat.nowDay && hour === heat.nowHour && !heat.unknown) {
                        round(3.5);
                        ctx.strokeStyle = "#FFFFFF"; ctx.lineWidth = 1.6; ctx.stroke();
                    }
                }
            }
        }
    }
    // The selection being painted: a dashed outline over the cells it covers, with what it will do.
    Item {
        id: marquee
        visible: heat.selection !== null
        readonly property real x0: heat.selection ? heat.cellX(Math.min(heat.selection.h0, heat.selection.h1)) : 0
        readonly property real x1: heat.selection ? heat.cellX(Math.max(heat.selection.h0, heat.selection.h1)) + heat.cellWidth : 0
        readonly property real y0: heat.selection ? heat.cellY(Math.min(heat.selection.d0, heat.selection.d1)) : 0
        readonly property real y1: heat.selection ? heat.cellY(Math.max(heat.selection.d0, heat.selection.d1)) + heat.cellHeight : 0
        x: x0 - 1; y: y0 - 1; width: x1 - x0 + 2; height: y1 - y0 + 2
        DashedRect { anchors.fill: parent; radius: 4; dash: "#FFFFFF"; fill: Qt.rgba(1, 1, 1, 0.08) }
    }
    MouseArea {
        anchors.fill: parent
        enabled: heat.paintable
        hoverEnabled: heat.paintable
        cursorShape: heat.paintable ? Qt.CrossCursor : Qt.ArrowCursor
        property var start: null
        onPressed: mouse => {
            if (mouse.x < heat.labelWidth || mouse.y < heat.headHeight) return;
            start = {d: heat.dayAt(mouse.y), h: heat.hourAt(mouse.x)};
            heat.selection = {d0: start.d, h0: start.h, d1: start.d, h1: start.h};
        }
        onPositionChanged: mouse => {
            if (!start || !pressed) return;
            heat.selection = {d0: start.d, h0: start.h, d1: heat.dayAt(mouse.y), h1: heat.hourAt(mouse.x)};
        }
        onReleased: mouse => {
            if (!start || !heat.selection) { start = null; return; }
            const s = heat.selection;
            const text = heat.selectionText;
            heat.painted(Person.paintGrid(heat.cells, s.d0, s.h0, s.d1, s.h1, heat.brush), text);
            start = null;
            heat.selection = null;
        }
        onCanceled: { start = null; heat.selection = null; }
    }
}
