pragma ComponentBehavior: Bound
import QtQuick
import "PStyle.js" as P

// The knowledge sunburst (CONTACTS-HUB.md 11.2): the inner band is one slice per registry section (its icon, as strong as
// the share known), the outer ring one segment per counted field, filled when known. Hover or click a slice to see its
// label in the middle; a click asks the page to jump to that section/field's panel. `sections` comes from
// PersonLogic.sunburst(schema, knownKeys); the colours are the sections' own (never the tier ramp).
Item {
    id: sb
    property var sections: []
    property int known: 0
    property int total: 0
    property string caption: "KNOWN"
    property var highlight: []          // field keys drawn with a white outline: what quick capture is about to fill
    property bool interactive: true
    property real size: GooseMetrics.px(238)
    // The slice under the pointer: {kind: "field" | "section", key, label, known, section, color}; empty when none.
    property var hovered: null
    signal sliceClicked(var slice)
    implicitWidth: size
    implicitHeight: size
    objectName: "sunburst"

    readonly property real scaleK: size / 230
    readonly property real outerR: 112 * scaleK
    readonly property real outerInner: 94 * scaleK
    readonly property real bandR: 89 * scaleK
    readonly property real bandInner: 60 * scaleK
    readonly property real sectionGap: 3

    // Angles in degrees clockwise from the top: [{key, a0, a1, mid, fields: [{key, a0, a1}]}].
    readonly property var geometry: {
        const all = sb.sections || [];
        let count = 0;
        for (const section of all) count += section.fields.length;
        const avail = 360 - sb.sectionGap * all.length;
        const found = [];
        let at = sb.sectionGap / 2;
        for (const section of all) {
            const span = count ? avail * section.fields.length / count : 0;
            const step = section.fields.length ? span / section.fields.length : 0;
            const fields = [];
            for (let each = 0; each < section.fields.length; each++)
                fields.push({key: section.fields[each].key, a0: at + each * step, a1: at + (each + 1) * step});
            found.push({key: section.key, a0: at, a1: at + span, mid: at + span / 2, fields: fields});
            at += span + sb.sectionGap;
        }
        return found;
    }

    function pointOf(radius, degrees) {
        const radians = (degrees - 90) * Math.PI / 180;
        return {x: sb.width / 2 + radius * Math.cos(radians), y: sb.height / 2 + radius * Math.sin(radians)};
    }
    function sliceAt(x, y) {
        const dx = x - sb.width / 2;
        const dy = y - sb.height / 2;
        const radius = Math.sqrt(dx * dx + dy * dy);
        let degrees = Math.atan2(dx, -dy) * 180 / Math.PI;
        if (degrees < 0) degrees += 360;
        const ring = radius >= sb.outerInner - 1 && radius <= sb.outerR + 2 ? "field" : radius >= sb.bandInner && radius <= sb.bandR + 1 ? "section" : "";
        if (!ring) return null;
        for (let at = 0; at < sb.geometry.length; at++) {
            const g = sb.geometry[at];
            if (degrees < g.a0 - sb.sectionGap / 2 || degrees > g.a1 + sb.sectionGap / 2) continue;
            const section = sb.sections[at];
            if (ring === "section")
                return {kind: "section", key: section.key, label: section.label, known: section.n > 0, section: section.key, color: section.color,
                        detail: section.n + " of " + section.m + " known"};
            for (let each = 0; each < g.fields.length; each++) {
                if (degrees >= g.fields[each].a0 - 0.2 && degrees <= g.fields[each].a1 + 0.2) {
                    const field = section.fields[each];
                    return {kind: "field", key: field.key, label: field.label, known: field.known, section: section.key, panel: field.panel, color: section.color,
                            detail: field.known ? "known" : "unknown · click to add"};
                }
            }
        }
        return null;
    }

    // Test hook: act as if the pointer were over the slice of this field (or section) key.
    function hoverKey(key) {
        for (let at = 0; at < sb.sections.length; at++) {
            const section = sb.sections[at];
            if (section.key === key) {
                sb.hovered = {kind: "section", key: section.key, label: section.label, known: section.n > 0, section: section.key, color: section.color,
                              detail: section.n + " of " + section.m + " known"};
                return true;
            }
            for (const field of section.fields) {
                if (field.key !== key) continue;
                sb.hovered = {kind: "field", key: field.key, label: field.label, known: field.known, section: section.key, panel: field.panel, color: section.color,
                              detail: field.known ? "known" : "unknown · click to add"};
                return true;
            }
        }
        sb.hovered = null;
        return false;
    }
    Canvas {
        id: canvas
        anchors.fill: parent
        renderTarget: Canvas.Image
        onPaint: {
            const ctx = getContext("2d");
            ctx.reset();
            ctx.clearRect(0, 0, width, height);
            const cx = width / 2;
            const cy = height / 2;
            const rad = deg => (deg - 90) * Math.PI / 180;
            const sector = (r0, r1, a0, a1) => {
                ctx.beginPath();
                ctx.arc(cx, cy, r1, rad(a0), rad(a1), false);
                ctx.arc(cx, cy, r0, rad(a1), rad(a0), true);
                ctx.closePath();
            };
            const parse = hex => [parseInt(hex.substr(1, 2), 16), parseInt(hex.substr(3, 2), 16), parseInt(hex.substr(5, 2), 16)];
            const tint = (hex, alpha) => { const c = parse(hex); return "rgba(" + c[0] + "," + c[1] + "," + c[2] + "," + alpha + ")"; };
            const hot = sb.hovered;
            for (let at = 0; at < sb.sections.length; at++) {
                const section = sb.sections[at];
                const g = sb.geometry[at];
                const share = section.m ? section.n / section.m : 0;
                sector(sb.bandInner, sb.bandR, g.a0 + 0.6, g.a1 - 0.6);
                ctx.fillStyle = tint(section.color, section.n ? 0.10 + 0.88 * share : 0.10);
                ctx.fill();
                if (!section.n) {
                    ctx.setLineDash([3, 3]);
                    ctx.strokeStyle = tint(section.color, 0.28);
                    ctx.lineWidth = 1;
                    ctx.stroke();
                    ctx.setLineDash([]);
                }
                if (hot && hot.kind === "section" && hot.key === section.key) {
                    sector(sb.bandInner, sb.bandR, g.a0 + 0.6, g.a1 - 0.6);
                    ctx.strokeStyle = "rgba(255,255,255,0.9)";
                    ctx.lineWidth = 1.5;
                    ctx.stroke();
                }
                for (let each = 0; each < section.fields.length; each++) {
                    const field = section.fields[each];
                    const f = g.fields[each];
                    sector(sb.outerInner, sb.outerR, f.a0 + 0.45, f.a1 - 0.45);
                    if (field.known) {
                        ctx.fillStyle = tint(section.color, 1);
                        ctx.fill();
                    } else {
                        ctx.fillStyle = "rgba(238,234,228,0.07)";
                        ctx.fill();
                        ctx.strokeStyle = tint(section.color, 0.3);
                        ctx.lineWidth = 0.8;
                        ctx.stroke();
                    }
                    if (sb.highlight.indexOf(field.key) >= 0) {
                        sector(sb.outerInner - 1.5, sb.outerR + 2.5, f.a0 + 0.2, f.a1 - 0.2);
                        ctx.strokeStyle = "rgba(255,255,255,0.95)";
                        ctx.lineWidth = 1.7;
                        ctx.stroke();
                    }
                    if (hot && hot.kind === "field" && hot.key === field.key) {
                        sector(sb.outerInner - 1, sb.outerR + 1.5, f.a0 + 0.2, f.a1 - 0.2);
                        ctx.strokeStyle = "rgba(255,255,255,0.95)";
                        ctx.lineWidth = 1.4;
                        ctx.stroke();
                    }
                }
            }
        }
    }
    Connections {
        target: sb
        function onSectionsChanged() { canvas.requestPaint(); }
        function onHoveredChanged() { canvas.requestPaint(); }
        function onHighlightChanged() { canvas.requestPaint(); }
        function onSizeChanged() { canvas.requestPaint(); }
    }
    Component.onCompleted: canvas.requestPaint()

    Repeater {
        model: sb.sections
        delegate: PIcon {
            id: band
            required property var modelData
            required property int index
            readonly property var spot: sb.pointOf((sb.bandR + sb.bandInner) / 2, sb.geometry[index] ? sb.geometry[index].mid : 0)
            readonly property real share: modelData.m ? modelData.n / modelData.m : 0
            x: spot.x - width / 2
            y: spot.y - height / 2
            size: GooseMetrics.px(modelData.fields.length > 6 ? 15 : 13) * sb.scaleK
            name: modelData.icon
            stroke: 2.1
            color: share > 0.5 ? "#14100c" : modelData.color
            opacity: 1
            objectName: "sunburstIcon_" + modelData.key
        }
    }
    Column {
        anchors.centerIn: parent
        spacing: GooseMetrics.px(1)
        width: sb.bandInner * 1.7
        Text {
            id: bigText
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: sb.hovered ? sb.hovered.label : String(sb.known)
            color: sb.hovered ? sb.hovered.color : P.text
            font.family: "Adwaita Sans"
            font.pixelSize: Math.round((sb.hovered ? 15 : 46) * sb.scaleK)
            font.weight: Font.Bold
            font.letterSpacing: sb.hovered ? 0 : -1
            elide: Text.ElideRight
            objectName: "sunburstCenter"
        }
        Text {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: sb.hovered ? sb.hovered.detail : "OF " + sb.total + " " + sb.caption
            color: P.subtle
            font.family: "Adwaita Mono"
            font.pixelSize: Math.round((sb.hovered ? 9.5 : 10.5) * sb.scaleK)
            font.letterSpacing: 1
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
        }
    }
    MouseArea {
        anchors.fill: parent
        enabled: sb.interactive
        hoverEnabled: true
        cursorShape: sb.hovered ? Qt.PointingHandCursor : Qt.ArrowCursor
        onPositionChanged: mouse => { sb.hovered = sb.sliceAt(mouse.x, mouse.y); }
        onExited: sb.hovered = null
        onClicked: mouse => {
            const slice = sb.sliceAt(mouse.x, mouse.y);
            if (slice) sb.sliceClicked(slice);
        }
    }
}
