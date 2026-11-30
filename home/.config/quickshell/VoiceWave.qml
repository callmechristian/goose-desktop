pragma ComponentBehavior: Bound
import QtQuick
import "goose-style"

// A live voice waveform of rounded bars, for the capsule talk indicator.
//     VoiceWave { level: mic.level; tone: Theme.accent; phase: "listening"; active: shown }
// listening, speaking: the level's recent history flows out of the start edge (where the orb
//   sits), newest first, each bar fading as it ages.
// transcribing, thinking, preparing, sending: a soft wave travels along the bars; level ignored.
// idle, paused: quiet dots.
// Reduced motion: no flow; the bars follow the (smoothed) level in a bell shape. Motion off: a
// still wave at a representative level, like the orb. The clock runs only while `active`, visible,
// Theme.richMotion and in a phase whose bars move.
Item {
    id: wave

    required property real level            // 0..1 raw level; smoothed here
    required property color tone
    property string phase: "listening"
    property bool active: true
    property bool motionEnabled: Theme.richMotion
    property int bars: 16
    property real barWidth: GooseMetrics.px(3)
    property real barGap: GooseMetrics.px(3)
    property real stepSeconds: 0.075        // one history sample per bar step

    readonly property bool working: ["transcribing", "thinking", "preparing", "sending"].includes(phase)
    readonly property bool voiced: phase === "listening" || phase === "speaking"
    readonly property real step: barWidth + barGap
    readonly property real boundedLevel: Math.max(0, Math.min(1, Number(level) || 0))
    // The clock runs only where the bars move: voiced and working phases (idle, paused and error
    // bars are still dots).
    readonly property bool flowing: active && visible && motionEnabled && (voiced || working)
    // Without the flow: the level eased (reduced motion), or held still (motion off). The timings
    // are a filter on the audio signal, not motion tokens.
    property real easedLevel: boundedLevel
    Behavior on easedLevel {
        enabled: Theme.motion && !wave.flowing
        SmoothedAnimation { duration: 160; velocity: -1; maximumEasingTime: 90 }
    }
    readonly property real stillLevel: Theme.motion ? easedLevel : 0.35

    implicitWidth: bars * barWidth + (bars - 1) * barGap
    implicitHeight: GooseMetrics.px(24)
    clip: true
    Accessible.ignored: true

    // Envelope (fast attack, slower release), history ring and the scroll position between samples.
    property real envelope: 0
    property real clock: 0
    property real frac: 0
    property int revision: 0
    property var history: new Array(64).fill(0)
    property int head: 0

    function sample(age) {
        return history[(head - age + 64 * 4) % 64]
    }

    function advance(frameTime) {
        const dt = Math.max(0, Math.min(0.1, frameTime))
        const target = voiced ? boundedLevel : 0
        const tau = target > envelope ? 0.04 : 0.14
        envelope += (target - envelope) * (1 - Math.exp(-dt / tau))
        clock = (clock + dt) % 600
        frac += dt / stepSeconds
        while (frac >= 1) {
            frac -= 1
            head = (head + 1) % 64
            history[head] = envelope
        }
        revision++
    }

    FrameAnimation {
        running: wave.flowing
        onTriggered: wave.advance(frameTime)
    }

    // Speech levels are peaky: lift the quiet part so syllables between peaks still read.
    function shape(v) {
        return Math.pow(Math.max(0, Math.min(1, v)), 0.7)
    }

    // Still bell for reduced motion and the resting state.
    function bell(i) {
        const c = (bars - 1) / 2
        const d = (i - c) / Math.max(1, c)
        return 0.35 + 0.65 * Math.exp(-2.2 * d * d)
    }

    Repeater {
        model: wave.bars

        Rectangle {
            id: bar
            required property int index

            // Fraction 0..1 of the bar's height, and its opacity, by mode.
            readonly property real amount: {
                const rev = wave.revision
                if (wave.working) {
                    if (!wave.flowing)
                        return 0.22 + 0.18 * wave.bell(index)
                    const s = 0.5 + 0.5 * Math.sin(2 * Math.PI * (wave.clock / 1.3) - index * 0.5)
                    return 0.12 + 0.42 * s * s
                }
                if (!wave.voiced)
                    return 0
                if (!wave.flowing)
                    return wave.shape(wave.stillLevel) * wave.bell(index)
                // The live envelope grows in at the start edge while the history slides outwards;
                // each step pushes the value bar 0 ends on, so bar 1 continues it seamlessly.
                return index === 0 ? wave.shape(wave.envelope) * Math.min(1, wave.frac * 1.4) : wave.shape(wave.sample(index - 1))
            }
            readonly property real age: wave.flowing && wave.voiced ? (index + wave.frac) / wave.bars : index / wave.bars
            readonly property real minimum: wave.barWidth

            // Sub-pixel x: the flow is ~1.3 px a frame, and whole-pixel steps would judder.
            x: (index + (wave.flowing && wave.voiced ? wave.frac : 0)) * wave.step
            width: wave.barWidth
            height: Math.max(minimum, Math.round(minimum + amount * (wave.height - minimum)))
            y: Math.round((wave.height - height) / 2)
            radius: width / 2
            color: wave.tone
            opacity: wave.working ? 0.45 + 0.55 * amount
                : wave.voiced ? (0.3 + 0.7 * Math.pow(1 - Math.min(1, age), 0.8)) * (0.55 + 0.45 * Math.min(1, amount * 2.5))
                : 0.3
        }
    }
}
