pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import "goose-style"

// The desktop talk indicator: a click-through overlay above the dock's right island that shows
// dictation (listening, transcribing, sending), GoOSe at work on a question you asked by voice
// (thinking) and spoken replies (preparing, speaking) through the GoOSe VoiceOrb. A voice question
// keeps it on screen from the key press until the spoken reply ends, with no gap between the
// phases. Your words wear the pale "you" palette (listening, and plain dictation while it
// transcribes); a character's turn wears its skin (personality.preset in goose-voice.json);
// read-aloud in the plain desktop voice wears GoOSe's own. Live talk has its own stage
// (LiveTalkPanel), so its speech never shows here; while live talk waits for GoOSe's own voice,
// its stage steps aside and the detail line says live talk comes next.
// Styles (indicator_style in goose-voice.json; the Voice & personality picker uses the same names):
//   pulse    "Pulse"    The living orb with a status label.
//   capsule  "Capsule"  A compact pill with a mini orb and a waveform.
//   bloom    "Bloom"    Just the orb: no text, maximum ambience.
// Around the orb (pulse, bloom) its light spills onto the desktop and sonar rings leave it on
// voice onsets. The window is a fixed size per style with the composition right-aligned in it, so
// phase and text changes never resize the layer surface. It enters and leaves with a short bloom.
PanelWindow {
    id: indicator

    required property DesktopUtilitiesModel utilities
    property string indicatorStyle: "pulse"
    property string characterId: Characters.DEFAULT_ID
    property string profilePath: "/home/xhr1s/.config/xhr1s-desktop/goose-voice.json"

    // ---- Live state, from the dictation and speech status files.
    readonly property bool listening: utilities.microphoneActive
    readonly property bool transcribing: !listening && utilities.dictation.phase === "transcribing"
    readonly property bool sending: !listening && utilities.dictation.phase === "sending"
    readonly property bool speaking: !listening && !transcribing && !sending && utilities.speechBusy && utilities.speech.source !== "talk"
    // The question was sent and GoOSe has not answered yet (utilities.voiceReplyPending: the agent's
    // status, which covers the gap between "Sending" and the spoken reply). Live talk has its own
    // stage and the priority, and presentation mode keeps GoOSe quiet, so it steps aside for both;
    // it returns when they end, if the question is still unanswered.
    readonly property bool thinking: !listening && !transcribing && !sending && !speaking
        && utilities.voiceReplyPending && utilities.liveTalk.active !== true && !utilities.presentationActive
    readonly property string phase: listening ? "listening" : transcribing ? "transcribing"
        : sending ? "sending" : speaking ? "speaking" : thinking ? "thinking" : "idle"
    readonly property bool motionEnabled: Theme.motion
    readonly property var character: Characters.get(characterId)
    readonly property string speechSource: utilities.speech.source
    readonly property bool voiceOut: speaking && utilities.speech.phase === "speaking"
    // Read-aloud (a selection, the clipboard, typed text) speaks in the plain desktop voice:
    // speech_controller applies the character's voice profile only to agent, voice, preview and
    // talk speech. So it shows no character: no name, and GoOSe's own skin.
    readonly property bool readingAloud: ["selection", "clipboard", "manual"].includes(speechSource)
    // VoiceOrb phase: queued and synthesizing speech share the working look ("preparing").
    readonly property string orbPhase: listening ? "listening" : transcribing ? "transcribing"
        : sending ? "sending" : speaking ? (voiceOut ? "speaking" : "preparing") : thinking ? "thinking" : "idle"
    readonly property string statusText: listening ? "Listening" : transcribing ? "Transcribing"
        : sending ? "Sending" : thinking ? "Thinking" : !speaking ? ""
        : voiceOut ? (readingAloud ? "Reading aloud" : "Speaking") : "Preparing speech"
    // Where the speech comes from, only when that says more than the character's name. Not for
    // "preview": GoOSe also reads its conversation replies aloud with that source (its own
    // read-aloud gate is per conversation), and a Listen preview is the character speaking too.
    readonly property string sourceText: ({selection: "Selection", clipboard: "Clipboard",
                                          manual: "Text"})[speechSource] || ""
    readonly property int queueCount: Number(utilities.speech.queue_count) || 0
    // Live talk waits while GoOSe's own voice speaks (a conversion can take minutes), and its
    // stage steps aside for this indicator, so the detail says live talk comes next: by its
    // status's `waiting_for`, never its wording. Before its first turn, it starts after this.
    readonly property bool liveTalkNext: speaking && utilities.gooseVoice && utilities.liveTalk.active === true
        && utilities.liveTalk.phase === "paused" && utilities.liveTalk.waiting_for === "goose_voice"
    readonly property string detailText: listening
        ? (utilities.agentDictation ? "To " + character.name : "Dictation") + " · " + utilities.dictationElapsed
        : transcribing ? (utilities.agentDictation ? "For " + character.name : "Dictation")
        : sending ? "To " + character.name
        : thinking ? character.name + " is working on it"
        : liveTalkNext && utilities.liveTalk.started !== true ? "Live talk starts after this"
        : speaking ? [readingAloud ? "" : character.name, sourceText, queueCount > 0 ? queueCount + " queued" : "",
                      liveTalkNext ? "Live talk next" : ""].filter(s => s.length > 0).join(" · ")
        : ""
    // The capsule's one-word label.
    readonly property string shortText: listening ? utilities.dictationElapsed
        : speaking && voiceOut ? (readingAloud ? "Reading" : character.name)
        : speaking ? "Preparing" : statusText
    // The orb's face by turn: your words wear the pale "you" palette (while you speak, and while
    // plain dictation turns them into text); a character's turn wears its skin; read-aloud in the
    // desktop voice wears GoOSe's own.
    readonly property var liveSkin: listening || (transcribing && !utilities.agentDictation) ? Characters.listeningSkin()
        : speaking && readingAloud ? Characters.skin(Characters.DEFAULT_ID) : character.skin
    // Raw level: the orb, the waveform and the light around the orb smooth it themselves.
    readonly property real displayLevel: listening ? utilities.dictation.level : voiceOut ? utilities.speech.level : 0

    // ---- A short notice when dictation, a voice question or speech fails mid-way. The
    // controllers also send a notification with the reason, so the notice says what to do next.
    property string failure: ""                 // "" | dictation | send | speech
    property bool failureAgent: false           // the failed dictation was a voice question
    property string lastDictationPhase: "idle"
    readonly property string dictationPhase: utilities.dictation.phase
    readonly property string failureTitle: failure === "send" ? "Couldn't send to " + character.name
        : failure === "dictation" ? "Dictation didn't finish" : "Couldn't play speech"
    readonly property string failureDetail: failure === "send" ? "Your draft is in Dictation controls"
        : failure === "dictation" ? "Try again with " + (failureAgent ? "Super+Shift+A" : "Super+Ctrl+Space")
        : "Check the speech engine and audio"
    readonly property string failureShort: failure === "send" ? "Not sent"
        : failure === "dictation" ? "Dictation failed" : "Speech failed"
    onDictationPhaseChanged: {
        if (dictationPhase === "error" && ["recording", "transcribing", "sending"].includes(lastDictationPhase))
            showFailure("dictation")
        // A direct send that GoOSe does not confirm parks the draft: sending -> ready (a
        // confirmed send goes sending -> idle; a reviewed draft goes transcribing -> ready).
        else if (dictationPhase === "ready" && lastDictationPhase === "sending")
            showFailure("send")
        lastDictationPhase = dictationPhase
    }
    // Desktop speech that failed mid-way (the model watches its own statuses, so GoOSe's voice
    // ending over an old desktop error is no failure). A live talk reply that fails belongs to
    // the stage.
    Connections {
        target: indicator.utilities
        function onSpeechFailed(source) {
            if (source !== "talk")
                indicator.showFailure("speech")
        }
    }
    function showFailure(kind) {
        failure = kind
        failureAgent = utilities.agentDictation
        failureHold.restart()
    }
    Timer {
        id: failureHold
        interval: 2600          // reading time for the notice (not motion: it holds with motion off)
        onTriggered: indicator.failure = ""
    }

    // ---- What is on screen: a snapshot of the live state, taken once bindings have settled
    // (Qt.callLater), and held through the exit so the orb and labels leave as they were.
    readonly property bool live: phase !== "idle"
    readonly property bool active: live || failure.length > 0
    readonly property var liveView: ({
        phase: live ? orbPhase : "error",
        title: live ? statusText : failureTitle,
        detail: live ? detailText : failureDetail,
        short: live ? shortText : failureShort,
        elapsed: listening ? utilities.dictationElapsed : "",
        skin: live ? liveSkin : character.skin
    })
    property var view: ({phase: "idle", title: "", detail: "", short: "", elapsed: "", skin: Characters.skin(Characters.DEFAULT_ID)})
    readonly property string shownPhase: view.phase
    readonly property string shownTitle: view.title
    readonly property string shownDetail: view.detail
    readonly property string shownShort: view.short
    readonly property string shownElapsed: view.elapsed
    readonly property var shownSkin: view.skin
    readonly property real shownLevel: active && live ? displayLevel : 0
    readonly property bool voiced: shownPhase === "listening" || shownPhase === "speaking"
    onLiveChanged: if (live) failure = ""
    onLiveViewChanged: Qt.callLater(capture)
    function capture() {
        if (active)
            view = liveView
    }

    // The orb's light takes the turn's palette: the pale "you" palette while listening (the orb
    // blends to it by itself), the shown skin otherwise, alarm red for a failure.
    readonly property var lightSkin: shownPhase === "listening" ? Characters.listeningSkin() : shownSkin
    readonly property color lightCore: lightSkin.colorCore      // skins hold hex strings: type them
    readonly property color lightGlow: lightSkin.colorGlow
    // The light takes the skin's glow color, as the orb's own bloom and rings do (a core/glow mix
    // would turn a yellow-and-blue skin muddy). It blends at a turn change over the orb's own
    // palette blend; it starts in the right color on entry (presented is set after the capture).
    property color lightColor: shownPhase === "error" ? Theme.danger : lightGlow
    Behavior on lightColor {
        enabled: Theme.motion && indicator.presented
        ColorAnimation { duration: Theme.durSlow; easing.type: Easing.InOutQuad }
    }

    // Smoothed level for the light around the orb (the orb smooths its own). The timings are a
    // filter on the audio signal, not motion tokens.
    property real glowLevel: shownLevel
    Behavior on glowLevel {
        enabled: Theme.motion
        SmoothedAnimation { duration: 200; velocity: -1; maximumEasingTime: 110 }
    }
    // With motion off the light holds still at a representative level, as the orb does.
    readonly property real lightLevel: Theme.motion ? glowLevel : (voiced ? 0.3 : 0)
    // Aura strength 0..1: follows the voice, steady while working, raised for a failure.
    readonly property real lightAmount: shownPhase === "error" ? 0.75
        : voiced ? 0.32 + 0.68 * Math.min(1, Math.sqrt(lightLevel) * 1.15)
        : shownPhase === "idle" ? 0.2 : 0.42

    // ---- Sonar rings: on a voice onset (or every ~1.4 s of sustained voice) a ring leaves the
    // orb, eases out past it and fades. Rich motion only; the clock runs only while needed.
    // Three rings (x, y, z): ages 0..1 (1 = idle) and their strength; value types, so a running
    // clock allocates nothing per frame.
    property vector4d ringAges: Qt.vector4d(1, 1, 1, 1)
    property vector4d ringPower: Qt.vector4d(0, 0, 0, 0)
    property real ringClock: 0
    property real lastRing: -10
    // An onset is a rise over the last 120 ms (as in VoiceOrb), not between two frames, so it
    // counts the same whatever rate the controllers publish the level at (about 25 a second).
    // [time, level] samples in a fixed ring: a running clock allocates nothing per frame.
    property var levelTimes: new Array(32).fill(0)
    property var levelValues: new Array(32).fill(0)
    property int levelHead: 0
    property int levelCount: 0
    readonly property bool ringsInFlight: ringAges.x < 1 || ringAges.y < 1 || ringAges.z < 1
    function stepRings(frameTime) {
        const dt = Math.max(0, Math.min(0.1, frameTime))
        ringClock += dt
        const inFlight = ringsInFlight
        let a0 = Math.min(1, ringAges.x + dt / 1.5)
        let a1 = Math.min(1, ringAges.y + dt / 1.5)
        let a2 = Math.min(1, ringAges.z + dt / 1.5)
        const level = voiced ? Math.max(0, Math.min(1, Number(shownLevel) || 0)) : 0
        levelTimes[levelHead] = ringClock
        levelValues[levelHead] = level
        levelHead = (levelHead + 1) % 32
        levelCount = Math.min(levelCount + 1, 32)
        let low = level
        for (let i = 2; i <= levelCount; ++i) {
            const k = (levelHead - i + 32) % 32
            if (ringClock - levelTimes[k] > 0.12)
                break
            low = Math.min(low, levelValues[k])
        }
        const onset = level - low > 0.12 && level > 0.24 && ringClock - lastRing > 0.34
        const sustained = level > 0.36 && ringClock - lastRing > 1.4
        if (onset || sustained) {
            // Reuse the oldest ring.
            const power = Math.min(1, 0.4 + level * (onset ? 0.9 : 0.5))
            if (a0 >= a1 && a0 >= a2) {
                a0 = 0
                ringPower = Qt.vector4d(power, ringPower.y, ringPower.z, 0)
            } else if (a1 >= a2) {
                a1 = 0
                ringPower = Qt.vector4d(ringPower.x, power, ringPower.z, 0)
            } else {
                a2 = 0
                ringPower = Qt.vector4d(ringPower.x, ringPower.y, power, 0)
            }
            lastRing = ringClock
        } else if (!inFlight) {
            return
        }
        ringAges = Qt.vector4d(a0, a1, a2, 1)
    }
    FrameAnimation {
        running: indicator.visible && Theme.richMotion && indicator.indicatorStyle !== "capsule"
            && ((indicator.voiced && indicator.active) || indicator.ringsInFlight)
        onTriggered: indicator.stepRings(frameTime)
    }

    // ---- Enter and leave: reveal 0..1 drives each style's choreography; ignite 0..1 is the
    // one-shot ring that flares out of the orb as it appears (rich motion only).
    property real reveal: 0
    property real ignite: 1
    property bool presented: false
    onActiveChanged: Qt.callLater(syncPresence)
    Component.onCompleted: {
        lastDictationPhase = dictationPhase
        syncPresence()
    }
    function syncPresence() {
        if (active) {
            capture()
            present()
        } else {
            exitDelay.restart()
        }
    }
    function present() {
        exitDelay.stop()
        leave.stop()
        presented = true
        if (!Theme.motion) {
            enter.stop()
            reveal = 1
            return
        }
        if (Theme.richMotion && reveal < 0.05)
            flare.restart()
        enter.from = reveal
        enter.restart()
    }
    function dismiss() {
        if (active)
            return
        enter.stop()
        if (!Theme.motion || !presented) {
            reveal = 0
            presented = false
            return
        }
        leave.from = reveal
        leave.restart()
    }
    // Phases hand over within a moment (sending -> a spoken reply); don't blink in between. A
    // debounce for the status files, not motion: it holds with motion off too.
    Timer {
        id: exitDelay
        interval: 320
        onTriggered: indicator.dismiss()
    }
    NumberAnimation {
        id: enter
        target: indicator
        property: "reveal"
        to: 1
        duration: Theme.durEmphasis + Theme.durBase
        easing.type: Easing.BezierSpline
        easing.bezierCurve: Theme.easeEmphasized
    }
    NumberAnimation {
        id: leave
        target: indicator
        property: "reveal"
        to: 0
        duration: Theme.durSlow
        easing.type: Easing.InOutCubic
        onFinished: if (!indicator.active) indicator.presented = false
    }
    NumberAnimation {
        id: flare
        target: indicator
        property: "ignite"
        from: 0
        to: 1
        duration: Theme.durEmphasis * 2.5
        easing.type: Easing.OutCubic
    }

    // ---- Geometry shared by the styles: compositions sit a step above the dock's right island
    // and keep its right edge (the dock's islands keep GooseMetrics.gap from the screen edges).
    readonly property int edgeGap: GooseMetrics.gap
    // The islands' visible top edge (DesktopDock: edgeClearance + islandHeight; its window adds
    // islandTop of shadow room above that, which is not part of the island).
    readonly property int dockTop: GooseMetrics.gap + Theme.controlLg + 2 * Theme.s1
    readonly property real bottomInset: styleLoader.item ? styleLoader.item.bottomInset : 0
    readonly property int bottomMargin: Math.max(0, Math.round(dockTop + Theme.s6 - bottomInset))

    // ---- Layer-shell window: bottom-right, above everything, never takes input or focus.
    anchors { bottom: true; right: true }
    margins { bottom: indicator.bottomMargin; right: 0 }
    implicitWidth: styleLoader.item ? Math.ceil(styleLoader.item.implicitWidth) : 1
    implicitHeight: styleLoader.item ? Math.ceil(styleLoader.item.implicitHeight) : 1
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    exclusiveZone: 0
    WlrLayershell.namespace: "xhr1s-voice-indicator"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    mask: Region {} // Pure status display; pointer input passes to the application.
    visible: presented

    FileView {
        path: indicator.profilePath
        watchChanges: indicator.profilePath.length > 0
        printErrors: false
        onFileChanged: reload()
        onLoaded: indicator.applyProfile(text())
        onLoadFailed: indicator.applyProfile("")
    }
    function applyProfile(raw) {
        let data = null
        try { data = JSON.parse(raw) } catch (_) { data = null }
        const valid = data !== null && typeof data === "object" && !Array.isArray(data)
        const style = valid ? data.indicator_style : ""
        indicatorStyle = ["pulse", "capsule", "bloom"].includes(style) ? style : "pulse"
        const preset = valid && data.personality && typeof data.personality === "object" ? data.personality.preset : ""
        characterId = typeof preset === "string" && Characters.has(preset) ? preset : Characters.DEFAULT_ID
    }

    // Built only while presented: the orb then starts in the current phase instead of blending
    // in from idle, and nothing of it lives while the indicator is hidden.
    Loader {
        id: styleLoader
        active: indicator.presented
        width: indicator.implicitWidth
        height: indicator.implicitHeight
        sourceComponent: indicator.indicatorStyle === "capsule" ? capsuleStyle
            : indicator.indicatorStyle === "bloom" ? bloomStyle : pulseStyle
    }

    // The orb's surroundings, centred on it and drawn under it: a soft dark pool so its light
    // reads over bright wallpapers too (invisible on a dark desktop), the colored aura, the
    // sonar rings and the entrance flare. Gradients keep fixed geometry; only opacity and scale
    // move, so nothing is re-tessellated per frame.
    component OrbLight: Item {
        id: light

        property real orbSize: 112
        property real coreRadius: 34
        property real reach: 80             // outer radius of the aura
        property real ringReach: reach      // how far the sonar rings and the entrance flare travel
        property color tint: Theme.accent
        property real amount: 0.4           // aura opacity 0..1
        property real swell: 0              // 0..1: the aura grows with the voice
        property real shown: 1              // entrance 0..1
        property real ignite: 1             // entrance flare 0..1 (1 = done)
        property vector4d ringAges: Qt.vector4d(1, 1, 1, 1)
        property vector4d ringPower: Qt.vector4d(0, 0, 0, 0)
        property bool rings: true

        width: 2 * reach
        height: 2 * reach

        Shape {
            id: pool
            readonly property real r: light.orbSize / 2 + (light.reach - light.orbSize / 2) * 0.45
            x: light.reach - r
            y: light.reach - r + GooseMetrics.px(3)
            width: 2 * r
            height: 2 * r
            opacity: light.shown
            ShapePath {
                strokeColor: "transparent"
                fillGradient: RadialGradient {
                    centerX: pool.r
                    centerY: pool.r
                    centerRadius: pool.r
                    focalX: pool.r
                    focalY: pool.r
                    GradientStop { position: 0; color: Theme.alpha(Theme.bg, 0.46) }
                    GradientStop { position: light.coreRadius / Math.max(1, pool.r); color: Theme.alpha(Theme.bg, 0.4) }
                    GradientStop { position: 1; color: Theme.alpha(Theme.bg, 0) }
                }
                PathAngleArc {
                    centerX: pool.r
                    centerY: pool.r
                    radiusX: pool.r
                    radiusY: pool.r
                    sweepAngle: 360
                }
            }
        }

        Shape {
            id: aura
            readonly property real edge: light.coreRadius / Math.max(1, light.reach)
            anchors.fill: parent
            opacity: light.amount * light.shown
            scale: 0.86 + 0.18 * light.swell
            ShapePath {
                strokeColor: "transparent"
                fillGradient: RadialGradient {
                    centerX: light.reach
                    centerY: light.reach
                    centerRadius: light.reach
                    focalX: light.reach
                    focalY: light.reach
                    GradientStop { position: 0; color: Theme.alpha(light.tint, 0.55) }
                    GradientStop { position: aura.edge; color: Theme.alpha(light.tint, 0.46) }
                    GradientStop { position: aura.edge + (1 - aura.edge) * 0.3; color: Theme.alpha(light.tint, 0.17) }
                    GradientStop { position: aura.edge + (1 - aura.edge) * 0.65; color: Theme.alpha(light.tint, 0.05) }
                    GradientStop { position: 1; color: Theme.alpha(light.tint, 0) }
                }
                PathAngleArc {
                    centerX: light.reach
                    centerY: light.reach
                    radiusX: light.reach
                    radiusY: light.reach
                    sweepAngle: 360
                }
            }
        }

        // Sonar rings: a soft wave front (bright leading edge, a trailing glow) drawn once at full
        // reach and scaled out from the orb, so the band widens as it travels.
        Repeater {
            model: light.rings ? 3 : 0
            delegate: Shape {
                id: ring
                required property int index
                readonly property real age: index === 0 ? light.ringAges.x : index === 1 ? light.ringAges.y : light.ringAges.z
                readonly property real power: index === 0 ? light.ringPower.x : index === 1 ? light.ringPower.y : light.ringPower.z
                readonly property real eased: 1 - Math.pow(1 - age, 2.4)
                readonly property real start: light.coreRadius * 1.02 / Math.max(1, light.reach)
                readonly property real end: Math.min(1, light.ringReach / Math.max(1, light.reach))
                visible: age < 1 && Theme.richMotion
                anchors.fill: parent
                scale: start + (end - start) * eased
                opacity: light.shown * Math.pow(1 - age, 2.2) * (0.35 + 0.65 * power)
                ShapePath {
                    strokeColor: "transparent"
                    fillGradient: RadialGradient {
                        centerX: light.reach
                        centerY: light.reach
                        centerRadius: light.reach
                        focalX: light.reach
                        focalY: light.reach
                        GradientStop { position: 0; color: Theme.alpha(light.tint, 0) }
                        GradientStop { position: 0.74; color: Theme.alpha(light.tint, 0) }
                        GradientStop { position: 0.9; color: Theme.alpha(light.tint, 0.16) }
                        GradientStop { position: 0.965; color: Theme.alpha(light.tint, 0.62) }
                        GradientStop { position: 1; color: Theme.alpha(light.tint, 0) }
                    }
                    PathAngleArc {
                        centerX: light.reach
                        centerY: light.reach
                        radiusX: light.reach
                        radiusY: light.reach
                        sweepAngle: 360
                    }
                }
            }
        }

        // The entrance flare: one bright ring that leaves the orb as it appears.
        Rectangle {
            readonly property real r: light.coreRadius * 1.04 + (light.ringReach - light.coreRadius * 1.04) * light.ignite
            visible: light.ignite < 1 && Theme.richMotion
            x: light.reach - r
            y: light.reach - r
            width: 2 * r
            height: 2 * r
            radius: r
            color: "transparent"
            border.width: Math.max(1, GooseMetrics.px(2.5) * (1 - 0.6 * light.ignite))
            border.color: Theme.mix(light.tint, Theme.text, 0.35)
            opacity: 0.85 * Math.pow(1 - light.ignite, 1.5)
        }
    }

    // ---- Pulse: the orb as the hero, overhanging a slim elevated capsule with the phase and one
    // line of detail (DESIGN.md, "The desktop talk indicator"), its light and rings around it.
    Component {
        id: pulseStyle

        Item {
            id: pulse

            readonly property int orbSize: GooseMetrics.px(112)
            readonly property int pad: GooseMetrics.px(24)
            readonly property int pillHeight: GooseMetrics.px(48)
            // Text clears the listening dial (0.4 x the orb size from its centre) plus a step.
            readonly property real textX: Math.round(0.95 * orbSize) + Theme.s1
            readonly property real minTextWidth: GooseMetrics.px(116)
            readonly property real maxTextWidth: GooseMetrics.px(232)
            readonly property real naturalTextWidth: Math.ceil(Math.max(title.implicitWidth, detail.implicitWidth))
            readonly property real textWidth: Math.min(maxTextWidth, Math.max(minTextWidth, naturalTextWidth))
            property real shownTextWidth: textWidth
            Behavior on shownTextWidth {
                enabled: Theme.motion && indicator.reveal > 0.99
                NumberAnimation { duration: Theme.durSlow; easing.type: Theme.easeStandard }
            }
            readonly property real compositionWidth: textX + shownTextWidth + Theme.s5
            readonly property real bottomInset: pad + orbSize / 2 - orb.coreRadius

            // Choreography: the orb blooms in, the capsule unrolls from behind it, the text follows.
            readonly property real orbIn: Math.min(1, indicator.reveal / 0.7)
            readonly property real pillIn: Math.max(0, Math.min(1, (indicator.reveal - 0.18) / 0.72))
            readonly property real textIn: Math.max(0, Math.min(1, (indicator.reveal - 0.5) / 0.5))

            implicitWidth: pad + textX + maxTextWidth + Theme.s5 + indicator.edgeGap
            implicitHeight: orbSize + 2 * pad

            Item {
                id: composition
                x: Math.round(pulse.width - indicator.edgeGap - pulse.compositionWidth)
                y: pulse.pad
                width: pulse.compositionWidth
                height: pulse.orbSize

                OrbLight {
                    x: pulse.orbSize / 2 - reach
                    y: pulse.orbSize / 2 - reach
                    orbSize: pulse.orbSize
                    coreRadius: orb.coreRadius
                    reach: pulse.orbSize / 2 + pulse.pad
                    ringReach: orb.coreRadius + GooseMetrics.px(40)
                    tint: indicator.lightColor
                    amount: 0.8 * indicator.lightAmount
                    swell: indicator.voiced ? Math.min(1, indicator.lightLevel * 1.4) : 0
                    shown: pulse.orbIn
                    ignite: indicator.ignite
                    ringAges: indicator.ringAges
                    ringPower: indicator.ringPower
                }

                GooseShadow {
                    x: capsule.x
                    y: capsule.y
                    width: capsule.width
                    height: capsule.height
                    radius: capsule.radius
                    level: 2
                    opacity: pulse.pillIn
                }
                Rectangle {
                    id: capsule
                    readonly property real fullWidth: composition.width - pulse.orbSize / 2
                    x: pulse.orbSize / 2
                    y: Math.round((pulse.orbSize - height) / 2)
                    width: pulse.pillHeight + (fullWidth - pulse.pillHeight) * pulse.pillIn
                    height: pulse.pillHeight
                    radius: height / 2
                    color: Theme.overlay
                    opacity: Math.min(1, pulse.pillIn * 3)
                    // The hairline over the opaque fill, as kit panels draw it.
                    Rectangle {
                        anchors.fill: parent
                        radius: parent.radius
                        color: "transparent"
                        border.width: Theme.hairline
                        border.color: Theme.line
                    }
                }

                VoiceOrb {
                    id: orb
                    width: pulse.orbSize
                    height: pulse.orbSize
                    phase: indicator.shownPhase
                    level: indicator.shownLevel
                    skin: indicator.shownSkin
                    running: indicator.visible
                    label: indicator.shownTitle
                    scale: 0.72 + 0.28 * pulse.orbIn
                    opacity: Math.min(1, indicator.reveal / 0.4)
                }

                Column {
                    id: textColumn
                    property real rise: 0
                    x: pulse.textX - GooseMetrics.px(6) * (1 - pulse.textIn)
                    y: Math.round((pulse.orbSize - height) / 2 + rise)
                    width: pulse.shownTextWidth
                    spacing: Theme.space(0.25)
                    opacity: pulse.textIn
                    Text {
                        id: title
                        width: parent.width
                        text: indicator.shownTitle
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: Theme.text
                        font.family: Theme.font
                        font.pixelSize: Theme.fontBody
                        font.weight: Theme.weightMedium
                    }
                    Text {
                        id: detail
                        width: parent.width
                        text: indicator.shownDetail
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: Theme.textMuted
                        font.family: Theme.font
                        font.pixelSize: Theme.fontCaption
                        font.features: ({ "tnum": 1 })
                    }
                    // A new phase settles in with a short rise.
                    Connections {
                        target: indicator
                        function onShownPhaseChanged() {
                            if (Theme.motion && indicator.reveal > 0.99)
                                settle.restart()
                        }
                    }
                    ParallelAnimation {
                        id: settle
                        NumberAnimation { target: textColumn; property: "rise"; from: GooseMetrics.px(4); to: 0; duration: Theme.durBase; easing.type: Theme.easeStandard }
                        NumberAnimation { target: textColumn; property: "opacity"; from: 0; to: 1; duration: Theme.durBase; easing.type: Theme.easeStandard }
                        onFinished: textColumn.opacity = Qt.binding(() => pulse.textIn)
                    }
                }
            }
        }
    }

    // ---- Capsule: a compact pill; the waveform flows out of a mini orb, with the elapsed time
    // or a one-word phase at the end. A failure swaps the waveform for an alert icon and says
    // what failed.
    Component {
        id: capsuleStyle

        Item {
            id: cap

            readonly property int capsuleHeight: GooseMetrics.px(44)
            readonly property int orbSize: GooseMetrics.px(36)
            readonly property real inset: (capsuleHeight - orbSize) / 2
            readonly property real padTop: GooseMetrics.px(16)
            readonly property real padBottom: GooseMetrics.px(28)
            readonly property real padStart: GooseMetrics.px(24)
            readonly property real maxLabelWidth: GooseMetrics.px(108)
            readonly property bool failed: indicator.shownPhase === "error"
            readonly property bool strong: failed || indicator.shownPhase === "listening"
            // 0 = the waveform, 1 = the alert icon; the slot between the orb and the label follows.
            property real failMix: failed ? 1 : 0
            Behavior on failMix {
                enabled: Theme.motion && indicator.reveal > 0.99
                NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
            readonly property real slotWidth: wave.implicitWidth + (Theme.iconSm - wave.implicitWidth) * failMix
            // A failure's label may use the room the waveform leaves.
            readonly property real labelLimit: maxLabelWidth + wave.implicitWidth - slotWidth
            readonly property real labelWidth: Math.min(labelLimit, Math.ceil(labelText.implicitWidth))
            property real shownLabelWidth: labelWidth
            Behavior on shownLabelWidth {
                enabled: Theme.motion && indicator.reveal > 0.99
                NumberAnimation { duration: Theme.durSlow; easing.type: Theme.easeStandard }
            }
            readonly property real capsuleWidth: inset + orbSize + Theme.s2 + slotWidth + Theme.s3 + shownLabelWidth + Theme.s4
            readonly property real bottomInset: padBottom
            // Content after the capsule: bars rise in after it, the label last.
            readonly property real waveIn: Math.max(0, Math.min(1, (indicator.reveal - 0.3) / 0.7))

            implicitWidth: padStart + inset + orbSize + Theme.s2 + wave.implicitWidth + Theme.s3 + maxLabelWidth + Theme.s4 + indicator.edgeGap
            implicitHeight: padTop + capsuleHeight + padBottom

            Item {
                id: capsuleBox
                x: Math.round(cap.width - indicator.edgeGap - cap.capsuleWidth)
                y: cap.padTop
                width: cap.capsuleWidth
                height: cap.capsuleHeight
                opacity: Math.min(1, indicator.reveal * 1.6)
                scale: 0.94 + 0.06 * indicator.reveal
                transformOrigin: Item.Right

                GooseShadow {
                    anchors.fill: parent
                    radius: height / 2
                    level: 2
                }
                Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: Theme.overlay
                    // The hairline over the opaque fill, as kit panels draw it.
                    Rectangle {
                        anchors.fill: parent
                        radius: parent.radius
                        color: "transparent"
                        border.width: Theme.hairline
                        border.color: Theme.line
                    }
                }
                VoiceOrb {
                    id: miniOrb
                    x: cap.inset
                    y: cap.inset
                    width: cap.orbSize
                    height: cap.orbSize
                    phase: indicator.shownPhase
                    level: indicator.shownLevel
                    skin: indicator.shownSkin
                    running: indicator.visible
                    label: indicator.shownTitle
                }
                VoiceWave {
                    id: wave
                    x: cap.inset + cap.orbSize + Theme.s2
                    anchors.verticalCenter: parent.verticalCenter
                    bars: 16
                    level: indicator.shownLevel
                    phase: indicator.shownPhase
                    tone: indicator.lightCore
                    active: indicator.visible && !cap.failed
                    visible: cap.failMix < 1
                    opacity: cap.waveIn * (1 - cap.failMix)
                }
                GooseIcon {
                    x: wave.x
                    anchors.verticalCenter: parent.verticalCenter
                    visible: cap.failMix > 0
                    opacity: cap.waveIn * cap.failMix
                    name: "circle-alert"
                    size: Theme.iconSm
                    stroke: Theme.iconStroke
                    color: Theme.danger
                }
                Text {
                    id: labelText
                    x: wave.x + cap.slotWidth + Theme.s3
                    anchors.verticalCenter: parent.verticalCenter
                    width: cap.shownLabelWidth
                    text: indicator.shownShort
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: cap.strong ? Theme.text : Theme.textMuted
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                    font.weight: cap.strong ? Theme.weightMedium : Theme.weightRegular
                    font.features: ({ "tnum": 1 })
                    opacity: Math.max(0, Math.min(1, (indicator.reveal - 0.45) / 0.55))
                }
            }
        }
    }

    // ---- Bloom: just the orb, larger, with its light spilling into the corner of the desktop.
    Component {
        id: bloomStyle

        Item {
            id: bloom

            readonly property int orbSize: GooseMetrics.px(136)
            readonly property real reach: Math.round(orbSize * 0.78)                 // the aura
            readonly property real ringReach: orb.coreRadius + GooseMetrics.px(44)   // rings and flare
            // Floats a little higher than the other styles, so its rings fade out above the dock.
            readonly property real lift: GooseMetrics.px(16)
            readonly property real centreX: width - Math.max(orbSize / 2 + indicator.edgeGap, ringReach)
            readonly property real orbIn: Math.min(1, indicator.reveal / 0.75)
            readonly property real lightIn: Math.max(0, Math.min(1, (indicator.reveal - 0.2) / 0.8))
            readonly property real bottomInset: reach - orb.coreRadius - lift

            implicitWidth: reach + Math.max(orbSize / 2 + indicator.edgeGap, ringReach)
            implicitHeight: 2 * reach

            OrbLight {
                x: bloom.centreX - reach
                y: 0
                orbSize: bloom.orbSize
                coreRadius: orb.coreRadius
                reach: bloom.reach
                ringReach: bloom.ringReach
                tint: indicator.lightColor
                amount: Math.min(1, 1.3 * indicator.lightAmount)
                swell: indicator.voiced ? Math.min(1, indicator.lightLevel * 1.4) : 0
                shown: bloom.lightIn
                ignite: indicator.ignite
                ringAges: indicator.ringAges
                ringPower: indicator.ringPower
            }
            VoiceOrb {
                id: orb
                x: bloom.centreX - bloom.orbSize / 2
                y: bloom.reach - bloom.orbSize / 2
                width: bloom.orbSize
                height: bloom.orbSize
                phase: indicator.shownPhase
                level: indicator.shownLevel
                skin: indicator.shownSkin
                running: indicator.visible
                label: indicator.shownTitle + (indicator.shownDetail.length > 0 ? ", " + indicator.shownDetail : "")
                scale: 0.6 + 0.4 * bloom.orbIn
                opacity: Math.min(1, indicator.reveal / 0.45)
            }
        }
    }
}
