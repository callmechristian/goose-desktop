pragma ComponentBehavior: Bound
import QtQuick

Item {
    id: root
    clip: true
    property var interaction: ({click: "none", radius: 180, strength: 0.5, decay_ms: 800})
    property var grade: ({shadow: "#000000", highlight: "#FFFFFF"})
    property var impulses: []
    property real timeMs: 0
    property bool motionAllowed: false
    property real outputX: 0
    property real outputY: 0
    property real canvasX: 0
    property real canvasY: 0
    readonly property int glyphCount: glyphs.length
    readonly property var glyphs: {
        const settings = interaction || {};
        const mode = settings.click;
        if (!visible || !motionAllowed || (mode !== "ripple" && mode !== "burst")
                || settings.input_mode !== "desktop" || settings.level === "off") return [];
        const events = (impulses || []).filter(function(event) { return event.kind === "click"; }).slice(-8);
        const radius = Math.max(16, Math.min(800, Number(settings.radius) || 180));
        const strength = Math.max(0, Math.min(1, Number(settings.strength) || 0));
        const decay = Math.max(100, Math.min(5000, Number(settings.decay_ms) || 800));
        const lifetime = mode === "burst" ? Math.min(decay, 650) : decay;
        const pitch = 20;
        const result = [];
        for (const event of events) {
            const age = timeMs - Number(event.timeMs);
            if (!Number.isFinite(age) || age < 0 || age >= lifetime) continue;
            const phase = age / lifetime;
            const opacity = strength * (1 - phase) * (1 - phase);
            if (opacity < 0.025) continue;
            const count = mode === "burst" ? 12 : 40;
            const distances = mode === "burst" ? [0.38, 0.69, 1] : [1];
            const travel = mode === "burst" ? Math.min(1, phase * 3) : phase;
            const seen = {};
            for (let ring = 0; ring < distances.length; ++ring) {
                const distance = Math.max(10, radius * travel * distances[ring]);
                for (let point = 0; point < count; ++point) {
                    const angle = 2 * Math.PI * point / count;
                    const globalX = canvasX + Math.round((Number(event.x) + Math.cos(angle) * distance - canvasX) / pitch) * pitch;
                    const globalY = canvasY + Math.round((Number(event.y) + Math.sin(angle) * distance - canvasY) / pitch) * pitch;
                    const localX = globalX - outputX;
                    const localY = globalY - outputY;
                    if (localX < -pitch || localX > width + pitch || localY < -pitch || localY > height + pitch) continue;
                    const key = globalX + ":" + globalY;
                    if (seen[key]) continue;
                    seen[key] = true;
                    result.push({x: localX - pitch / 2, y: localY - pitch / 2,
                        character: mode === "burst" ? (ring === 2 ? "*" : "+")
                            : (phase < 0.35 ? "*" : phase < 0.7 ? "+" : "."),
                        alpha: Math.min(0.9, opacity * (mode === "burst" ? 0.92 : 0.8))});
                }
            }
        }
        return result;
    }

    Repeater {
        model: root.glyphs
        delegate: Text {
            required property var modelData
            x: modelData.x
            y: modelData.y
            width: 20
            height: 20
            text: modelData.character
            color: root.grade && root.grade.highlight || "#FFFFFF"
            opacity: modelData.alpha
            font.family: "DejaVu Sans Mono"
            font.pixelSize: 18
            font.bold: true
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            style: Text.Outline
            styleColor: root.grade && root.grade.shadow || "#000000"
        }
    }
}
