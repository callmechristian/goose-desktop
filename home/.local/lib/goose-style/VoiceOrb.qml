import QtQuick
import QtQuick.Shapes
import "Characters.js" as Characters

// The GoOSe talk indicator: a smoked-glass orb of liquid light that listens, thinks and speaks.
//     VoiceOrb { level: mic.level; phase: "listening" }
//     VoiceOrb { level: tts.level; phase: "speaking"; skin: Characters.skin("honk") }
// phase: idle | listening | transcribing | thinking | preparing | sending | speaking | paused | error
//   (transcribing, preparing and sending share the thinking look).
// skin: a Characters.js skin object or a character id; listening always uses the pale "you"
//   palette (Characters.listeningSkin()), never a character's skin, so the turn change also
//   reads as a color change, for GoOSe too. The change blends in OKLCh, never through grey.
// The body rests at coreRadius (0.30 x the shorter side); the glow, listening dial, thinking
// comet and ripple rings use the rest of the item, so give it room rather than clipping it.
// Below ~110 px the body grows (to 0.375 x at 40 px), and below ~120 px the listening dial becomes
// one crisp ring, so a small listening orb (ring) never looks like a small speaking one (bloom).
// Motion: time advances only while running, visible and Theme.richMotion; reduced motion freezes
// the pattern (the glow still follows the level); motion off shows a still orb.
// Drawn by shaders/voice_orb.frag.qsb; the software renderer, or a shader that fails to load,
// gets a layered fallback with the same phases (in software it is drawn into a layer, so a
// clipping ancestor such as a Flickable clips it). For a permanent small face, use GooseAvatar:
// at rest it is a still portrait and builds no VoiceOrb.
Item {
    id: orb

    property real level: 0                  // 0..1 raw audio level; smoothed here
    property string phase: "idle"
    property var skin: Characters.skin(Characters.DEFAULT_ID)
    property bool running: visible
    property real seed: 0                   // seconds of time offset, so orbs side by side differ
    property string label                   // accessible name; defaults to phaseLabel
    property real bodyScale: 1              // 0.7-1.4; portraits use ~1.2 (idle and speaking only)

    readonly property real coreRadius: d.restRadius
    readonly property string mood: d.moods[phase] || "idle"   // idle | listening | thinking | speaking | paused | error
    readonly property string phaseLabel: d.labels[phase] || d.labels.idle
    readonly property bool usingShader: d.shaderOk

    implicitWidth: GooseMetrics.px(96)
    implicitHeight: implicitWidth

    Accessible.role: Accessible.Indicator
    Accessible.name: label.length > 0 ? label : phaseLabel

    onLevelChanged: d.settled = false
    onPhaseChanged: d.settled = false

    // Internal state: blended phase weights, palette, and the voice envelope drivers.
    Item {
        id: d
        visible: false

        readonly property var moods: ({
            idle: "idle", listening: "listening", transcribing: "thinking", thinking: "thinking",
            preparing: "thinking", sending: "thinking", speaking: "speaking", paused: "paused", error: "error"
        })
        readonly property var labels: ({
            idle: "Ready", listening: "Listening", transcribing: "Transcribing", thinking: "Thinking",
            preparing: "Preparing speech", sending: "Sending", speaking: "Speaking", paused: "Paused",
            error: "Something went wrong"
        })

        readonly property bool gpuApi: orb.GraphicsInfo.api === GraphicsInfo.OpenGL
            || orb.GraphicsInfo.api === GraphicsInfo.Vulkan || orb.GraphicsInfo.api === GraphicsInfo.Metal
            || orb.GraphicsInfo.api === GraphicsInfo.Direct3D11 || orb.GraphicsInfo.api === GraphicsInfo.Direct3D12
        readonly property bool shaderOk: gpuApi && probe.status !== ShaderEffect.Error
        readonly property bool windowShown: orb.Window.window ? orb.Window.window.visible : false
        readonly property bool live: orb.running && orb.visible && windowShown

        // Phase weights morph over durSlow, so every phase change is a smooth blend.
        property real wListen: orb.mood === "listening" ? 1 : 0
        property real wThink: orb.mood === "thinking" ? 1 : 0
        property real wSpeak: orb.mood === "speaking" ? 1 : 0
        property real wRest: orb.mood === "idle" || orb.mood === "paused" || orb.mood === "error" ? 1 : 0
        property real wError: orb.mood === "error" ? 1 : 0
        property real wPause: orb.mood === "paused" ? 1 : 0
        property real wYou: orb.mood === "listening" ? 1 : 0
        Behavior on wListen { NumberAnimation { duration: Theme.durSlow; easing.type: Easing.InOutQuad } }
        Behavior on wThink { NumberAnimation { duration: Theme.durSlow; easing.type: Easing.InOutQuad } }
        Behavior on wSpeak { NumberAnimation { duration: Theme.durSlow; easing.type: Easing.InOutQuad } }
        Behavior on wRest { NumberAnimation { duration: Theme.durSlow; easing.type: Easing.InOutQuad } }
        Behavior on wError { NumberAnimation { duration: Theme.durSlow; easing.type: Easing.InOutQuad } }
        Behavior on wPause { NumberAnimation { duration: Theme.durSlow; easing.type: Easing.InOutQuad } }
        Behavior on wYou { NumberAnimation { duration: Theme.durSlow; easing.type: Easing.InOutQuad } }

        // Palette: the character's skin, blended toward the pale "you" palette while listening.
        // The turn change blends in OKLCh (see turnPath), so a cool skin warms up through rose
        // instead of the dead grey an sRGB mix passes through (GLaDOS, SpongeBob's glow).
        readonly property var skinData: Characters.resolveSkin(orb.skin)
        readonly property var youData: Characters.listeningSkin()
        readonly property color skinDeep: skinData.colorDeep
        readonly property color skinCore: skinData.colorCore
        readonly property color skinGlow: skinData.colorGlow
        readonly property color skinSpark: skinData.colorSpark
        readonly property color youDeep: youData.colorDeep
        readonly property color youCore: youData.colorCore
        readonly property color youGlow: youData.colorGlow
        readonly property color youSpark: youData.colorSpark
        readonly property var turnDeep: turnPath(skinDeep, youDeep)
        readonly property var turnCore: turnPath(skinCore, youCore)
        readonly property var turnGlow: turnPath(skinGlow, youGlow)
        readonly property var turnSpark: turnPath(skinSpark, youSpark)
        readonly property color deep: turnColor(skinDeep, youDeep, turnDeep, wYou)
        readonly property color core: turnColor(skinCore, youCore, turnCore, wYou)
        readonly property color glow: turnColor(skinGlow, youGlow, turnGlow, wYou)
        readonly property color spark: turnColor(skinSpark, youSpark, turnSpark, wYou)
        readonly property real wobble: skinData.wobble + (youData.wobble - skinData.wobble) * wYou
        readonly property real swirl: skinData.swirl + (youData.swirl - skinData.swirl) * wYou
        readonly property real ringStyle: skinData.ringStyle + (youData.ringStyle - skinData.ringStyle) * wYou

        // Voice drivers (keep in sync with the render driver used for the shader sheets).
        readonly property bool voiced: orb.mood === "listening" || orb.mood === "speaking"
        property real lv: 0                 // smoothed level: fast attack, slower release
        property real en: 0                 // energy: 12 ms attack, 330 ms release on lv
        property real clock: 0              // seconds, wrapped at 900 (the shader's clocks are 900 s periodic)
        property real now: 0
        property real lastRing: -10
        property vector4d ages: Qt.vector4d(1, 1, 1, 1)   // ripple ring ages; >= 1 is inactive
        property bool settled: false

        // Motion off: a still orb at a representative level instead of a flickering one.
        readonly property real levelOut: Theme.motion ? lv : (voiced ? 0.3 : 0)
        readonly property real energyOut: Theme.motion ? en : (voiced ? 0.3 : 0)
        readonly property real time: (orb.seed % 900 + 900 + clock) % 900
        readonly property real reduced: Theme.richMotion ? 0 : 1
        readonly property real bodyScale: Math.max(0.7, Math.min(1.4, orb.bodyScale))
        // Size response, as in the shader: 0 above ~110 px, 1 at 40 px and below.
        readonly property real side: Math.max(1, Math.min(orb.width, orb.height))
        readonly property real small: {
            const t = Math.max(0, Math.min(1, (2 / side - 0.018) / 0.032))
            return t * t * (3 - 2 * t)
        }
        readonly property real restRadius: Math.min(0.3 * bodyScale * (1 + 0.25 * small), 0.42) * side
        readonly property bool softwareApi: orb.GraphicsInfo.api === GraphicsInfo.Software

        // OKLCh of an sRGB color: [lightness, chroma, hue in radians].
        function oklch(c) {
            const lin = v => v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4)
            const r = lin(c.r)
            const g = lin(c.g)
            const b = lin(c.b)
            const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
            const m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
            const s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
            const A = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
            const B = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
            return [0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s, Math.hypot(A, B), Math.atan2(B, A)]
        }

        // The turn-change path from a skin color to its "you" color: OKLCh at the skin end and the
        // change in each. Lightness and chroma move linearly, so the midpoint never greys out; the
        // hue turns the shorter way unless that crosses green (145 deg) while the other way is under
        // 215 deg, so a cool skin warms up through rose rather than a sour green. A near-grey end
        // (chroma below 0.02) has no hue of its own and takes the other end's.
        function turnPath(a, b) {
            const p = oklch(a)
            const q = oklch(b)
            if (p[1] < 0.02)
                p[2] = q[2]
            if (q[1] < 0.02)
                q[2] = p[2]
            const tau = 2 * Math.PI
            let dh = Math.atan2(Math.sin(q[2] - p[2]), Math.cos(q[2] - p[2]))
            const toGreen = ((145 / 180 * Math.PI - p[2]) * Math.sign(dh) % tau + tau) % tau
            if (toGreen > 0 && toGreen < Math.abs(dh) && tau - Math.abs(dh) < 215 / 180 * Math.PI)
                dh -= Math.sign(dh) * tau
            return [p[0], p[1], p[2], q[0] - p[0], q[1] - p[1], dh]
        }

        // A color t of the way along a turnPath; the ends are the exact skin and "you" colors.
        function turnColor(a, b, path, t) {
            if (t <= 0)
                return a
            if (t >= 1)
                return b
            const L = path[0] + path[3] * t
            const C = Math.max(0, path[1] + path[4] * t)
            const h = path[2] + path[5] * t
            const A = C * Math.cos(h)
            const B = C * Math.sin(h)
            const l = Math.pow(L + 0.3963377774 * A + 0.2158037573 * B, 3)
            const m = Math.pow(L - 0.1055613458 * A - 0.0638541728 * B, 3)
            const s = Math.pow(L - 0.0894841775 * A - 1.2914855480 * B, 3)
            const enc = v => {
                const x = Math.max(0, Math.min(1, v))
                return x <= 0.0031308 ? 12.92 * x : 1.055 * Math.pow(x, 1 / 2.4) - 0.055
            }
            return Qt.rgba(enc(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
                           enc(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                           enc(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s),
                           a.a + (b.a - a.a) * t)
        }

        // Onset detector: [time, level] samples over the last 120 ms in a fixed ring, so a
        // running orb allocates nothing per frame.
        readonly property int histSize: 32
        property var histT: new Array(32).fill(0)
        property var histV: new Array(32).fill(0)
        property int histHead: 0
        property int histCount: 0

        function emitRing(startAge) {
            const a = [ages.x, ages.y, ages.z, ages.w]
            let k = 0
            for (let i = 1; i < 4; ++i) {
                if (a[i] > a[k])
                    k = i
            }
            a[k] = startAge
            ages = Qt.vector4d(a[0], a[1], a[2], a[3])
            lastRing = now
        }

        function advance(frameTime) {
            const dt = Math.max(0, Math.min(0.1, frameTime))
            now += dt
            const raw = Number(orb.level)
            const target = voiced && isFinite(raw) ? Math.max(0, Math.min(1, raw)) : 0
            const listening = orb.mood === "listening"
            const tau = target > lv ? (listening ? 0.045 : 0.06) : (listening ? 0.16 : 0.22)
            lv += (target - lv) * (1 - Math.exp(-dt / tau))
            en += (lv - en) * (1 - Math.exp(-dt / (lv > en ? 0.012 : 0.33)))

            let active = false
            const inFlight = ages.x < 1 || ages.y < 1 || ages.z < 1 || ages.w < 1
            if (Theme.richMotion) {
                clock = (clock + dt) % 900
                if (inFlight) {
                    const step = dt / 1.2          // a ring lives 1.2 s
                    ages = Qt.vector4d(Math.min(1, ages.x + step), Math.min(1, ages.y + step),
                                       Math.min(1, ages.z + step), Math.min(1, ages.w + step))
                }
                if (voiced) {
                    histT[histHead] = now
                    histV[histHead] = lv
                    histHead = (histHead + 1) % histSize
                    histCount = Math.min(histCount + 1, histSize)
                    let low = lv
                    for (let i = 2; i <= histCount; ++i) {
                        const k = (histHead - i + histSize) % histSize
                        if (now - histT[k] > 0.12)
                            break
                        low = Math.min(low, histV[k])
                    }
                    // Syllable onsets: a sharp rise over the last 120 ms, at least 200 ms apart.
                    // A sustained voice still gets a soft ring (already in flight) every 1.1 s.
                    if (lv - low > 0.15 && lv > 0.22 && now - lastRing > 0.2)
                        emitRing(0)
                    else if (lv > 0.3 && now - lastRing > 1.1)
                        emitRing(0.2)
                } else {
                    histCount = 0
                }
                active = ages.x < 1 || ages.y < 1 || ages.z < 1 || ages.w < 1
            } else if (inFlight) {
                ages = Qt.vector4d(1, 1, 1, 1)
            }
            settled = !active && Math.abs(target - lv) < 0.002 && Math.abs(lv - en) < 0.002
        }

        // Time and the drivers run only while the orb is live; reduced motion runs them just
        // until the glow has settled on the level.
        FrameAnimation {
            running: d.live && Theme.motion && (Theme.richMotion || !d.settled)
            onTriggered: d.advance(frameTime)
        }
    }

    // A tiny copy whose built-in `status` is not shadowed by the `status` uniform below: it
    // reports whether the shader file loads at all. It declares every other uniform (unused
    // placeholders), so loading prints no "does not have a matching property" warnings.
    ShaderEffect {
        id: probe
        property real time
        property real level
        property real energy
        property real reduced
        property vector4d mode
        property vector4d rings
        property vector4d params
        property color colorDeep
        property color colorCore
        property color colorGlow
        property color colorSpark
        visible: false
        width: 1
        height: 1
        fragmentShader: d.gpuApi ? Qt.resolvedUrl("shaders/voice_orb.frag.qsb") : ""
    }

    Loader {
        anchors.fill: parent
        active: d.shaderOk
        sourceComponent: ShaderEffect {
            // Uniforms: names and types match the block in shaders/voice_orb.frag.
            property real time: d.time
            property real level: d.levelOut
            property real energy: d.energyOut
            property real reduced: d.reduced
            property vector4d mode: Qt.vector4d(d.wListen, d.wThink, d.wSpeak, d.wRest)
            property vector4d status: Qt.vector4d(d.wError, d.wPause, d.bodyScale - 1, 0)
            property vector4d rings: d.reduced > 0 ? Qt.vector4d(1, 1, 1, 1) : d.ages
            property vector4d params: Qt.vector4d(d.wobble, d.swirl, d.ringStyle, width / Math.max(1, height))
            property color colorDeep: d.deep
            property color colorCore: d.core
            property color colorGlow: d.glow
            property color colorSpark: d.spark
            fragmentShader: Qt.resolvedUrl("shaders/voice_orb.frag.qsb")
        }
    }

    Loader {
        anchors.fill: parent
        active: !d.shaderOk
        sourceComponent: fallback
    }

    // Software renderer fallback: the same phases from layered shapes. A radial-gradient body
    // with a hot core, a key-lit rim and highlight, a soft bloom, ripple rings, the listening dots
    // and the thinking comet.
    Component {
        id: fallback

        Item {
            id: fb

            // The software renderer can paint Shapes outside an ancestor's clip (seen in a popup's
            // scrolling body); drawn into a layer, the orb is one image that the clip applies to.
            layer.enabled: d.softwareApi
            layer.smooth: true

            readonly property real side: Math.min(width, height)
            readonly property real cx: width / 2
            readonly property real cy: height / 2
            readonly property real motion: Theme.richMotion ? 1 : 0
            readonly property real t: d.time
            readonly property real lv: d.levelOut * (d.wListen + d.wSpeak) * (1 - d.wPause)
            readonly property real en: d.energyOut * (d.wListen + d.wSpeak) * (1 - d.wPause)
            readonly property real calm: Math.min(1, d.wRest)
            readonly property real breath: 0.5 - 0.5 * Math.cos(2 * Math.PI * ((t / 4.5) % 1))
            readonly property real lubdub: {
                const ph = (t * 0.5) % 1
                const b1 = (ph - 0.10) / 0.045
                const b2 = (ph - 0.31) / 0.055
                return (Math.exp(-b1 * b1) + 0.75 * Math.exp(-b2 * b2)) * d.wError * motion
            }
            readonly property real gain: (0.45 * d.wRest + 0.9 * d.wListen + 0.85 * d.wThink + d.wSpeak)
                                         * (1 - 0.3 * d.wPause) * (1 + 0.3 * (breath - 0.5) * calm * motion)
            readonly property real drive: gain * (0.6 + 0.7 * lv + 0.3 * en) + 0.5 * lubdub
            readonly property real swell: motion * (0.024 * (breath - 0.5) * calm + 0.075 * lv + 0.045 * en + 0.03 * lubdub)
            readonly property real bodyR: d.restRadius * (1 - 0.10 * d.wThink - 0.04 * d.wRest) * (1 + swell)
            readonly property real orbitR: 0.5 * side * (0.792 + 0.108 * d.small)

            // Palette with the error tint (by role: a dark danger base, danger light) and the paused
            // desaturation applied.
            function tone(c, errTarget) {
                const e = Theme.mix(c, errTarget, d.wError * 0.85)
                const y = 0.299 * e.r + 0.587 * e.g + 0.114 * e.b
                return Theme.mix(e, Qt.rgba(y * 0.85, y * 0.85, y * 0.85, e.a), d.wPause * 0.9)
            }
            readonly property color alarm: {
                const c = Theme.danger
                const y = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
                const boost = v => Math.max(0, Math.min(1, y + (v - y) * 1.5))
                return Qt.rgba(boost(c.r), boost(c.g), 0.82 * boost(c.b), 1)   // as the shader: red, not pink
            }
            readonly property color deep: tone(d.deep, Theme.mix(Theme.bg, alarm, 0.3))
            readonly property color core: tone(d.core, alarm)
            readonly property color glow: tone(d.glow, alarm)
            readonly property color spark: tone(d.spark, Theme.mix(alarm, Theme.text, 0.7))
            readonly property color glass: Theme.mix(Theme.bg, deep, 0.35)
            readonly property color light: Theme.mix(core, glow, 0.45)
            // Body ramp: hotter with drive, like the shader's ember gradient.
            readonly property real heat: Math.min(1, drive * (0.55 + 0.45 * lv))
            readonly property color hot: Theme.mix(core, spark, Math.max(0, Math.min(1, (heat - 0.35) * 1.4)))

            // Bloom: a soft radial glow that widens and brightens with the level. Like the shader's
            // light, it ends at the inscribed circle (a loud voice or a portrait body would reach
            // past it, and the software layer would cut it square).
            Shape {
                id: bloom
                anchors.fill: parent
                readonly property real reach: Math.min(fb.bodyR * (1.32 + 0.3 * fb.lv + 0.12 * d.wSpeak), 0.5 * fb.side)
                readonly property real amount: Math.min(0.7, 0.75 * fb.gain * (0.14 + 0.08 * d.wSpeak + 0.5 * fb.lv + 0.3 * fb.en)
                                                         + 0.35 * fb.lubdub + 0.1 * d.wError)
                                               * (1 - 0.7 * d.wListen * d.small)
                ShapePath {
                    strokeColor: "transparent"
                    fillGradient: RadialGradient {
                        centerX: fb.cx
                        centerY: fb.cy
                        centerRadius: bloom.reach
                        focalX: fb.cx
                        focalY: fb.cy
                        GradientStop { position: 0; color: Theme.alpha(fb.light, bloom.amount) }
                        GradientStop {
                            position: fb.bodyR / Math.max(1, bloom.reach)
                            color: Theme.alpha(fb.light, bloom.amount * 0.85)
                        }
                        GradientStop { position: 1; color: Theme.alpha(fb.light, 0) }
                    }
                    PathAngleArc {
                        centerX: fb.cx
                        centerY: fb.cy
                        radiusX: bloom.reach
                        radiusY: bloom.reach
                        sweepAngle: 360
                    }
                }
            }

            // Ripple rings: ease out from the glass, fade over the first 2/3 of their life.
            Repeater {
                model: 4
                delegate: Rectangle {
                    required property int index
                    readonly property real age: [d.ages.x, d.ages.y, d.ages.z, d.ages.w][index]
                    readonly property real b: (age - 0.12) / 0.88
                    readonly property real va: Math.min(1, Math.max(0, b) * 1.5)
                    readonly property real k: 1 - va
                    readonly property real rr: fb.bodyR * 1.02 + (0.475 * fb.side - fb.bodyR * 1.02) * (1 - k * k * k)
                    visible: b > 0 && b < 1 && fb.motion > 0 && (d.wListen + d.wSpeak) > 0.01
                    x: fb.cx - rr
                    y: fb.cy - rr
                    width: 2 * rr
                    height: width
                    radius: rr
                    color: "transparent"
                    border.width: Math.max(1, fb.side * (0.004 + 0.006 * d.wSpeak) * (1 + va))
                    border.color: Theme.mix(fb.glow, fb.spark, 0.3)
                    opacity: k * k * (0.45 + 0.35 * d.ringStyle) * (0.55 + 0.45 * fb.en) * (d.wListen + d.wSpeak)
                }
            }

            // Listening: the open-mic dots on the orbit the thinking comet takes; below ~124 px
            // (where the shader is mostly ring) a solid 1px ring, as dots that small blur into a
            // band that reads like a bloom.
            Shape {
                id: dots
                anchors.fill: parent
                visible: d.wListen > 0.01
                readonly property bool solid: fb.side < 124
                opacity: d.wListen * (1 - d.wPause) * (solid ? 0.55 + 0.3 * Math.min(1, 0.4 * fb.lv + 0.6 * fb.en)
                                                             : 0.45 + 0.55 * Math.min(1, 0.4 * fb.lv + 0.6 * fb.en))
                readonly property real dotSize: solid ? 1 : Math.max(1.5, fb.side * 0.009)
                readonly property real gapUnits: (2 * Math.PI * fb.orbitR / (fb.side >= 150 ? 72 : 48)) / dotSize
                ShapePath {
                    strokeColor: Theme.mix(fb.glow, fb.spark, 0.35)
                    strokeWidth: dots.dotSize
                    fillColor: "transparent"
                    capStyle: ShapePath.RoundCap
                    strokeStyle: dots.solid ? ShapePath.SolidLine : ShapePath.DashLine
                    dashPattern: [0.01, dots.gapUnits - 0.01]
                    PathAngleArc {
                        centerX: fb.cx
                        centerY: fb.cy
                        radiusX: fb.orbitR
                        radiusY: fb.orbitR
                        sweepAngle: 360
                    }
                }
            }

            // Thinking: a faint track and a comet whose tail tapers and cools from spark to the
            // skin's light (arc segments, so it stays smooth without a shader).
            Item {
                id: comet
                anchors.fill: parent
                visible: d.wThink > 0.01
                opacity: d.wThink
                readonly property real th: 2 * Math.PI * ((fb.t * 0.42) % 1)
                readonly property real head: th + 0.32 * Math.sin(th)
                readonly property real span: 2.2 / 10          // radians per tail segment
                Rectangle {
                    x: fb.cx - fb.orbitR
                    y: fb.cy - fb.orbitR
                    width: 2 * fb.orbitR
                    height: width
                    radius: width / 2
                    color: "transparent"
                    border.width: 1
                    border.color: Theme.alpha(fb.glow, 0.14)
                }
                Repeater {
                    model: 10
                    delegate: Shape {
                        id: segment
                        required property int index
                        readonly property real f: index / 9
                        anchors.fill: parent
                        ShapePath {
                            // Cools from spark at the head to the skin's light, and fades along the tail.
                            strokeColor: Theme.alpha(Theme.mix(fb.spark, fb.light, Math.min(1, segment.f * 1.5)),
                                                     0.85 * (1 - segment.f) * (1 - 0.5 * segment.f))
                            strokeWidth: Math.max(1, fb.side * 0.016 * (1 - 0.75 * segment.f))
                            fillColor: "transparent"
                            capStyle: ShapePath.FlatCap
                            PathAngleArc {
                                centerX: fb.cx
                                centerY: fb.cy
                                radiusX: fb.orbitR
                                radiusY: fb.orbitR
                                startAngle: (comet.head - (segment.index + 1) * comet.span) * 180 / Math.PI
                                sweepAngle: comet.span * 180 / Math.PI + 0.5
                            }
                        }
                    }
                }
                Rectangle {
                    readonly property real s: Math.max(3, fb.side * 0.032)
                    x: fb.cx + fb.orbitR * Math.cos(comet.head) - s / 2
                    y: fb.cy + fb.orbitR * Math.sin(comet.head) - s / 2
                    width: s
                    height: s
                    radius: s / 2
                    color: fb.spark
                }
            }

            // Body: smoked glass filled with light; the hot center sits a little above the middle.
            Shape {
                anchors.fill: parent
                ShapePath {
                    strokeColor: "transparent"
                    fillGradient: RadialGradient {
                        centerX: fb.cx
                        centerY: fb.cy
                        centerRadius: fb.bodyR
                        focalX: fb.cx - 0.05 * fb.bodyR * (1 - fb.calm)
                        focalY: fb.cy - 0.14 * fb.bodyR * (1 - fb.calm)
                        focalRadius: 0
                        GradientStop { position: 0; color: fb.hot }
                        GradientStop { position: 0.22 + 0.12 * fb.lv; color: Theme.mix(fb.core, fb.hot, 0.4) }
                        GradientStop {
                            position: 0.5 + 0.12 * fb.lv
                            color: Theme.mix(fb.deep, fb.core, Math.min(1, 0.45 + 0.35 * fb.drive))
                        }
                        GradientStop { position: 0.82; color: Theme.mix(fb.glass, fb.deep, 0.75) }
                        GradientStop { position: 1; color: fb.glass }
                    }
                    PathAngleArc {
                        centerX: fb.cx
                        centerY: fb.cy
                        radiusX: fb.bodyR
                        radiusY: fb.bodyR
                        sweepAngle: 360
                    }
                }
            }

            // Glass: a reflected highlight at the top left and a rim lit from the same side.
            Shape {
                anchors.fill: parent
                ShapePath {
                    strokeColor: "transparent"
                    fillGradient: RadialGradient {
                        centerX: fb.cx - 0.42 * fb.bodyR
                        centerY: fb.cy - 0.5 * fb.bodyR
                        centerRadius: 0.5 * fb.bodyR
                        focalX: centerX
                        focalY: centerY
                        GradientStop { position: 0; color: Theme.alpha(fb.spark, 0.16 + 0.1 * fb.drive) }
                        GradientStop { position: 1; color: Theme.alpha(fb.spark, 0) }
                    }
                    PathAngleArc {
                        centerX: fb.cx - 0.42 * fb.bodyR
                        centerY: fb.cy - 0.5 * fb.bodyR
                        radiusX: 0.5 * fb.bodyR
                        radiusY: 0.5 * fb.bodyR
                        sweepAngle: 360
                    }
                }
                ShapePath {
                    // The rim: a thin ring (odd-even fill of two circles) with a conical key light.
                    strokeColor: "transparent"
                    fillRule: ShapePath.OddEvenFill
                    fillGradient: ConicalGradient {
                        centerX: fb.cx
                        centerY: fb.cy
                        angle: 124
                        GradientStop { position: 0; color: Theme.alpha(Theme.mix(fb.glow, fb.spark, 0.5), 0.95) }
                        GradientStop { position: 0.3; color: Theme.alpha(fb.glow, 0.28 + 0.3 * d.wError) }
                        GradientStop { position: 0.5; color: Theme.alpha(fb.glow, 0.18 + 0.3 * d.wError) }
                        GradientStop { position: 0.7; color: Theme.alpha(fb.glow, 0.28 + 0.3 * d.wError) }
                        GradientStop { position: 1; color: Theme.alpha(Theme.mix(fb.glow, fb.spark, 0.5), 0.95) }
                    }
                    PathAngleArc {
                        centerX: fb.cx
                        centerY: fb.cy
                        radiusX: fb.bodyR
                        radiusY: fb.bodyR
                        sweepAngle: 360
                    }
                    PathAngleArc {
                        centerX: fb.cx
                        centerY: fb.cy
                        radiusX: Math.max(0, fb.bodyR - Math.max(1, fb.side * 0.008) * (1 + 0.5 * d.wListen))
                        radiusY: radiusX
                        sweepAngle: 360
                        moveToStart: true
                    }
                }
            }
        }
    }
}
