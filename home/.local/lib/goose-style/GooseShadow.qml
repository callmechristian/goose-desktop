import QtQuick

// Soft shadow built from stacked rounded rectangles, so it looks the same in the
// software renderer and on the GPU (no blur effect needed).
// Put it behind an opaque rounded surface with the same geometry:
//     GooseShadow { anchors.fill: panel; radius: panel.radius; level: 2 }
// It paints outside its own bounds (its reach plus a downward offset); the surface
// on top hides the middle. Levels follow Theme.elevation: 1 raised, 2 overlay,
// 3 modal. Each level is a tight contact shadow plus a wide ambient one, each
// modelled on a Gaussian box shadow and drawn in 1px bands (merged where the
// falloff is flat), so the falloff is smooth even over a white window: no rings.
// Layers are built the first time the shadow is visible (a closed popup or
// menu, or a hidden item that only measures the reach, builds none) and then
// kept. active: false never builds them; the reach properties always work.
Item {
    id: shadow

    property int level: 1
    property real radius: Theme.radiusLg
    property real strength: 1.0     // scales every component's opacity
    property bool active: true

    // Per level: [contact, ambient]. blur is the reach (2 sigma) and offset the
    // downward shift, in px at 100%; alpha is the opacity of the shadow's body
    // (about half of it shows at the panel's side edges).
    readonly property var specs: [
        [],
        [{blur: 4, offset: 1, alpha: 0.36}, {blur: 10, offset: 3, alpha: 0.40}],
        [{blur: 6, offset: 1, alpha: 0.50}, {blur: 20, offset: 6, alpha: 0.60}],
        [{blur: 8, offset: 2, alpha: 0.50}, {blur: 36, offset: 14, alpha: 0.70}]
    ]

    // Abramowitz and Stegun 7.1.26 (error below 1.5e-7).
    function erfc(x) {
        const z = Math.abs(x)
        const t = 1 / (1 + 0.3275911 * z)
        const y = t * (0.254829592 + t * (-0.284496736 + t * (1.421413741 + t * (-1.453152027 + t * 1.061405429))))
                  * Math.exp(-z * z)
        return x >= 0 ? y : 2 - y
    }

    // Layers {d: grow px (negative: smaller than the panel, seen only below it),
    // y: offset, a: alpha}. The composite of all layers covering a point at
    // distance r outside the offset edge is a Gaussian edge, tapered to 0 at the
    // reach: alpha * erfc(r / (sigma * sqrt 2)) / 2.
    readonly property var layers: {
        const out = []
        const list = specs[Math.max(0, Math.min(3, level))]
        const gain = Math.max(0, strength)
        for (let n = 0; n < list.length; ++n) {
            const s = list[n]
            const blur = Math.max(1, GooseMetrics.px(s.blur))
            const offset = GooseMetrics.px(s.offset)
            const peak = Math.min(1, s.alpha * gain)
            const scale = 1 / (blur / 2 * Math.SQRT2)
            const fadeFrom = 0.7 * blur
            const target = r => {
                const u = Math.max(0, Math.min(1, (r - fadeFrom) / (blur - fadeFrom)))
                return peak * 0.5 * erfc(r * scale) * (1 - u * u * (3 - 2 * u))
            }
            // Bands from just below the panel (inside the offset edge) out to the reach;
            // a band extends outwards while the falloff stays within 0.6% of its start.
            const bands = []
            for (let d = 1 - offset; d <= blur; ++d) {
                const t = target(d - 0.5)
                const last = bands.length > 0 ? bands[bands.length - 1] : null
                if (last && Math.abs(last.t - t) < 0.006)
                    last.d = d
                else
                    bands.push({d: d, t: t})
            }
            // Stacked alphas: the composite inside band k is 1 - prod(1 - a_j), j >= k.
            let outer = 0
            const stackOut = []
            for (let k = bands.length - 1; k >= 0; --k) {
                const b = bands[k]
                if (b.t > outer + 0.0005) {
                    stackOut.push({d: b.d, y: offset, a: 1 - (1 - b.t) / (1 - outer)})
                    outer = b.t
                }
            }
            for (let k = stackOut.length - 1; k >= 0; --k)
                out.push(stackOut[k])
        }
        return out
    }

    // Room the shadow paints outside the surface (popups reserve it with
    // negative background insets so screenshots and popup windows include it).
    readonly property real reachSide: layers.reduce((m, l) => Math.max(m, l.d), 0)
    readonly property real reachTop: layers.reduce((m, l) => Math.max(m, l.d - l.y), 0)
    readonly property real reachBottom: layers.reduce((m, l) => Math.max(m, l.d + l.y), 0)

    QtObject {
        id: built
        property bool once: false
    }
    onVisibleChanged: if (visible) built.once = true
    Component.onCompleted: if (visible) built.once = true

    Repeater {
        model: shadow.active && (built.once || shadow.visible) ? shadow.layers : []
        delegate: Rectangle {
            required property var modelData
            x: -modelData.d
            y: -modelData.d + modelData.y
            width: Math.max(0, shadow.width + 2 * modelData.d)
            height: Math.max(0, shadow.height + 2 * modelData.d)
            radius: Math.max(0, shadow.radius + modelData.d)
            color: Theme.alpha(Theme.shadow, modelData.a)
        }
    }
}
