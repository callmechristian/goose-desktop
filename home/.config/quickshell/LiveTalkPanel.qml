pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import "goose-style"

// Hands-free live talk (Super+Ctrl+A): a click-through stage above the dock's right island, in
// the voice corner the talk indicator also uses (the bottom centre belongs to the volume,
// brightness and microphone display). A large VoiceOrb straddles the top of an elevated card and
// answers both sides of the conversation: the pale "you" palette with the microphone level while
// listening, the active character's skin with the speech level while it replies. Below: the
// phase, who you are talking to, the last exchange as captions (the previous turn fades back
// while you speak again), and the keys. While live talk waits for dictation, other desktop speech
// or GoOSe's own voice, the talk indicator shows that activity in this corner and the stage steps
// aside. Status comes from $XDG_RUNTIME_DIR/desktop-live-talk/status.json (desktop-live-talk);
// what a pause waits for is its `waiting_for`, never the wording of its message.
PanelWindow {
    id: panel

    property string statusPath: Quickshell.env("XDG_RUNTIME_DIR") + "/desktop-live-talk/status.json"
    property string profilePath: "/home/xhr1s/.config/xhr1s-desktop/goose-voice.json"
    readonly property bool motionEnabled: Theme.motion
    property bool sessionActive: false
    property string sessionPhase: "preparing"
    property bool starting: false
    property real level: 0
    property string caption: ""
    property string reply: ""
    property string errorMessage: ""
    // While paused, what live talk waits for (the controller's `waiting_for`: lock, presentation,
    // dictation, mute, speech, goose_voice, or status when a status can't be read); "" otherwise.
    property string waitingFor: ""
    property bool errorVisible: false
    property string lastErrorKey: ""
    property string characterId: Characters.DEFAULT_ID
    readonly property var character: Characters.get(characterId)
    readonly property bool voiced: sessionActive && (sessionPhase === "listening" || sessionPhase === "speaking")
    // The raw level the orb follows: the microphone while you speak (live talk's status); while
    // the reply plays, the speech daemon's playback level straight from its status file (40 ms
    // steps), not live talk's slower re-publish of it. Live talk's own level stays the fallback
    // while the speech status can't be read.
    property bool talkSpeaking: false
    property real talkSpeechLevel: 0
    readonly property real liveLevel: sessionPhase === "speaking" && talkSpeaking ? talkSpeechLevel : level
    // The timings are a filter on the audio signal, not motion tokens.
    property real displayLevel: voiced ? liveLevel : 0
    Behavior on displayLevel {
        enabled: Theme.motion && panel.visible
        SmoothedAnimation { duration: 180; velocity: -1; maximumEasingTime: 100 }
    }

    readonly property string displayPhase: sessionPhase === "paused" ? "paused"
        : errorMessage.length > 0 ? "error" : sessionPhase
    // Whether this session got going (it reached a turn, so a conversation exists): a failure
    // then reads "Stopped" rather than "Couldn't start". The controller names the conversation
    // in the error once there is one, which also covers a shell started after the session.
    property bool sawTalk: false
    readonly property bool reachedTalk: sawTalk || /Conversation:\s*[0-9a-f]/i.test(errorMessage)
    onStartingChanged: noteProgress()
    onSessionPhaseChanged: noteProgress()
    onSessionActiveChanged: noteProgress()
    function noteProgress() {
        if (starting)
            sawTalk = false
        else if (sessionActive && ["listening", "transcribing", "thinking", "speaking"].includes(sessionPhase))
            sawTalk = true
    }
    readonly property string phaseText: displayPhase === "error" ? (reachedTalk ? "Stopped" : "Couldn't start")
        : starting && displayPhase === "preparing" ? "Starting"
        : displayPhase === "listening" ? "Listening"
        : displayPhase === "transcribing" ? "Transcribing"
        : displayPhase === "thinking" ? "Thinking"
        : displayPhase === "preparing" ? "Preparing reply"
        : displayPhase === "speaking" ? "Speaking"
        : displayPhase === "paused" ? "Paused" : "Live talk"
    readonly property string emptyMessage: displayPhase === "error" ? errorText(errorMessage)
        : starting && displayPhase === "preparing" ? "Get ready to speak."
        : displayPhase === "listening" ? "Speak naturally. You can pause to think."
        : displayPhase === "transcribing" ? "Putting your words together…"
        : displayPhase === "thinking" ? character.name + " is working on a reply…"
        : displayPhase === "preparing" ? "Getting ready to speak…"
        : displayPhase === "speaking" ? "Listening resumes after this reply."
        : displayPhase === "paused" ? (errorMessage.length > 0 ? pauseText(errorMessage) : "Listening resumes when audio is available.")
        : "Live conversation is ready."
    // Captions: the current exchange while GoOSe thinks and answers; the previous one, faded,
    // while you speak again. Pauses and errors show their message instead.
    readonly property bool captionsFresh: ["thinking", "preparing", "speaking"].includes(displayPhase) && !starting
    readonly property bool showCaptions: (caption.length > 0 || reply.length > 0)
        && ["listening", "transcribing", "thinking", "preparing", "speaking"].includes(displayPhase) && !starting
    readonly property bool mutedPause: displayPhase === "paused" && waitingFor === "mute"

    // ---- Sharing the corner with the talk indicator. Dictation, desktop speech other than live
    // talk's own, and GoOSe's own voice show in the talk indicator, in this corner, and live talk
    // pauses for them. The stage steps aside the moment that activity starts (read from the same
    // status files as DesktopUtilitiesModel, rather than waiting for live talk to report its
    // pause), and comes back once the indicator has left: its hand-over grace (320 ms) plus its
    // exit (durSlow).
    property string dictationStatusPath: Quickshell.env("XDG_RUNTIME_DIR") + "/desktop-dictation/status.json"
    property string speechStatusPath: Quickshell.env("XDG_RUNTIME_DIR") + "/desktop-speech/status.json"
    property bool dictationBusy: false
    property bool otherSpeechBusy: false
    // GoOSe's own voice (the agent's RVC speech) also shows in the talk indicator: the shared
    // DesktopUtilitiesModel reads and ages its status (null in fixtures: never busy).
    property var utilities: null
    readonly property bool gooseSpeechBusy: !!utilities && utilities.gooseSpeechBusy === true
    readonly property bool cornerBusy: dictationBusy || otherSpeechBusy || gooseSpeechBusy
    property bool cornerHeld: false
    onCornerBusyChanged: {
        if (cornerBusy) {
            cornerRelease.stop()
            cornerHeld = true
        } else {
            cornerRelease.restart()
        }
    }
    Timer { id: cornerRelease; interval: 320 + Theme.durSlow; onTriggered: panel.cornerHeld = false }
    function statusObject(raw) {
        try {
            const data = JSON.parse(raw);
            return data && typeof data === "object" && !Array.isArray(data) ? data : {};
        } catch (_) { return {}; }
    }
    FileView {
        path: panel.dictationStatusPath
        watchChanges: panel.dictationStatusPath.length > 0
        printErrors: false
        onFileChanged: reload()
        onLoaded: panel.dictationBusy = ["recording", "transcribing", "sending"].includes(panel.statusObject(text()).phase)
        onLoadFailed: panel.dictationBusy = false
    }
    FileView {
        path: panel.speechStatusPath
        watchChanges: panel.speechStatusPath.length > 0
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            const data = panel.statusObject(text());
            panel.otherSpeechBusy = ["queued", "synthesizing", "speaking"].includes(data.phase) && data.source !== "talk";
            panel.talkSpeaking = data.phase === "speaking" && data.source === "talk";
            panel.talkSpeechLevel = panel.talkSpeaking ? panel.clampLevel(data.level) : 0;
        }
        onLoadFailed: {
            panel.otherSpeechBusy = false;
            panel.talkSpeaking = false;
            panel.talkSpeechLevel = 0;
        }
    }
    // Also while live talk reports that pause, until it resumes: the indicator has the corner
    // (or, for a dictation draft under review, the user is busy with it).
    readonly property bool yieldsCorner: sessionActive && (cornerHeld
        || (sessionPhase === "paused" && ["dictation", "speech", "goose_voice"].includes(waitingFor)))

    function cleanText(value, maximum) {
        return typeof value === "string" ? value.replace(/[\r\n\t]+/g, " ").trim().slice(0, maximum) : "";
    }

    function clampLevel(value) {
        const number = Number(value);
        return isFinite(number) ? Math.max(0, Math.min(1, number)) : 0;
    }

    // What the card says, cleaned for display only (the notification keeps the full message):
    // the conversation id the controller appends goes, and so does a lead-in the title says.
    function errorText(message) {
        const text = message.replace(/\s*Conversation:\s*[0-9a-f]*\s*$/i, "").replace(/^Live talk stopped\.\s*/i, "").trim();
        return text.length > 0 ? text : "Something went wrong.";
    }
    // "Paused while the screen is locked." -> "The screen is locked." (the title says Paused);
    // "Paused during presentation mode." -> "Presentation mode is on."
    function pauseText(message) {
        const match = message.match(/^Paused (while|during) (.+)$/i);
        if (!match)
            return message;
        const rest = match[1].toLowerCase() === "during" ? match[2].replace(/\.$/, "") + " is on." : match[2];
        return rest.charAt(0).toUpperCase() + rest.slice(1);
    }

    function receiveStatus(raw) {
        let data;
        try { data = JSON.parse(raw); } catch (_) { data = null; }
        if (!data || typeof data !== "object" || Array.isArray(data) || typeof data.active !== "boolean") {
            panel.sessionActive = false;
            return;
        }

        const phases = ["listening", "transcribing", "thinking", "preparing", "speaking", "paused"];
        const nextPhase = phases.includes(data.phase) ? data.phase : "preparing";
        const nextLevel = panel.clampLevel(data.level);
        const nextCaption = panel.cleanText(data.caption, 240);
        const nextReply = panel.cleanText(data.reply, 240);
        const nextError = panel.cleanText(data.error, 200);
        const nextWaiting = nextPhase === "paused" ? panel.cleanText(data.waiting_for, 32) : "";

        // Commit one parsed snapshot together, so partial writes never appear.
        panel.sessionPhase = nextPhase;
        panel.starting = data.phase === "starting";
        panel.level = nextLevel;
        panel.caption = nextCaption;
        panel.reply = nextReply;
        panel.errorMessage = nextError;
        panel.waitingFor = nextWaiting;
        panel.sessionActive = data.active;

        if (data.active) {
            panel.errorVisible = false;
            panel.lastErrorKey = "";
            errorHold.stop();
        } else if (nextError.length > 0) {
            const errorKey = String(data.session_id || "") + "\u0000" + nextError;
            if (errorKey !== panel.lastErrorKey) {
                panel.lastErrorKey = errorKey;
                panel.errorVisible = true;
                errorHold.restart();
            }
        } else {
            panel.errorVisible = false;
            errorHold.stop();
        }
    }

    // ---- What is on screen: a snapshot taken once a status update has settled (Qt.callLater),
    // held while the panel fades out, so the last words stay put instead of flipping to the
    // final idle status.
    readonly property var liveView: ({
        phase: displayPhase, title: phaseText, hint: emptyMessage, caption: caption, reply: reply,
        captions: showCaptions, fresh: captionsFresh, mutedPause: mutedPause, active: sessionActive,
        name: character.name
    })
    property var view: ({phase: "preparing", title: "", hint: "", caption: "", reply: "", captions: false,
                         fresh: false, mutedPause: false, active: false, name: ""})
    onLiveViewChanged: Qt.callLater(capture)
    function capture() {
        if (wanted)
            view = liveView
    }

    // ---- Enter and leave: the card rises in as the orb blooms; it fades out when the session
    // ends (an error stays readable for five seconds first, once the corner is free; the
    // notification carries it too) or while it yields the corner.
    readonly property bool wanted: (sessionActive && !yieldsCorner) || (errorVisible && !cornerHeld)
    property real reveal: 0
    property bool presented: false
    onWantedChanged: Qt.callLater(syncPresence)
    Component.onCompleted: syncPresence()
    function syncPresence() {
        if (wanted) {
            capture()
            present()
        } else {
            dismiss()
        }
    }
    function present() {
        leave.stop()
        presented = true
        if (!Theme.motion) {
            enter.stop()
            reveal = 1
            return
        }
        enter.from = reveal
        enter.restart()
    }
    function dismiss() {
        enter.stop()
        if (!Theme.motion || !presented) {
            reveal = 0
            presented = false
            return
        }
        leave.from = reveal
        leave.restart()
    }
    NumberAnimation {
        id: enter
        target: panel
        property: "reveal"
        to: 1
        duration: Theme.durEmphasis + Theme.durBase
        easing.type: Easing.BezierSpline
        easing.bezierCurve: Theme.easeEmphasized
    }
    NumberAnimation {
        id: leave
        target: panel
        property: "reveal"
        to: 0
        duration: Theme.durSlow
        easing.type: Easing.InOutCubic
        onFinished: if (!panel.wanted) panel.presented = false
    }

    // ---- Geometry. The card sits a step above the dock's right island and keeps its right
    // edge (the dock's islands keep GooseMetrics.gap from the screen edges); the window holds the
    // orb's overhang and the card's shadow, and runs to the screen's right edge.
    readonly property int orbSize: GooseMetrics.px(176)
    readonly property int cardWidth: GooseMetrics.px(440)
    readonly property int orbDrop: 0                              // the orb's centre on the card's top edge
    readonly property int lightReach: orbSize / 2 + GooseMetrics.px(36)
    readonly property real overhang: lightReach - orbDrop        // room above the card for the orb's light
    readonly property int edgeGap: GooseMetrics.gap
    // The islands' visible top edge (DesktopDock: edgeClearance + islandHeight; its window adds
    // islandTop of shadow room above that, which is not part of the island).
    readonly property int dockTop: GooseMetrics.gap + Theme.controlLg + 2 * Theme.s1
    readonly property real shadowSide: cardShadow.reachSide
    readonly property real shadowBottom: cardShadow.reachBottom

    anchors { bottom: true; right: true }
    margins { bottom: Math.max(0, Math.round(panel.dockTop + Theme.s5 - panel.shadowBottom)); right: 0 }
    implicitWidth: Math.ceil(shadowSide + cardWidth + edgeGap)
    implicitHeight: Math.ceil(overhang + card.height + shadowBottom)
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    exclusiveZone: 0
    WlrLayershell.namespace: "xhr1s-live-talk"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    mask: Region {} // Status only; all pointer input goes to the active app.
    visible: presented

    FileView {
        id: statusFile
        path: panel.statusPath
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: panel.receiveStatus(text())
        onLoadFailed: panel.sessionActive = false
    }
    // Atomic replacement may change the watched inode. Polling also recovers
    // when a session starts after the shell is already running.
    Timer { interval: 500; repeat: true; running: panel.statusPath.length > 0; onTriggered: statusFile.reload() }
    Timer { id: errorHold; interval: 5000; onTriggered: panel.errorVisible = false }

    // The active character (who replies, and whose skin the orb wears while it speaks).
    FileView {
        path: panel.profilePath
        watchChanges: panel.profilePath.length > 0
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            let preset = "";
            try {
                const data = JSON.parse(text());
                preset = data && data.personality && typeof data.personality === "object" ? data.personality.preset : "";
            } catch (_) { preset = ""; }
            panel.characterId = typeof preset === "string" && Characters.has(preset) ? preset : Characters.DEFAULT_ID;
        }
        onLoadFailed: panel.characterId = Characters.DEFAULT_ID
    }

    // The orb's light color by turn, for the aura behind it. It blends at a turn change over the
    // orb's own palette blend, and starts in the right color on entry (presented is set after
    // the capture).
    readonly property var lightSkin: view.phase === "listening" ? Characters.listeningSkin() : character.skin
    readonly property color lightGlow: lightSkin.colorGlow      // skins hold hex strings: type them
    property color lightColor: view.phase === "error" ? Theme.danger : view.phase === "paused" ? Theme.textSubtle : lightGlow
    Behavior on lightColor {
        enabled: Theme.motion && panel.presented
        ColorAnimation { duration: Theme.durSlow; easing.type: Easing.InOutQuad }
    }
    readonly property real lightLevel: Theme.motion ? displayLevel : (voiced ? 0.3 : 0)

    Item {
        id: stage
        width: panel.implicitWidth
        height: panel.implicitHeight
        readonly property real cardIn: Math.max(0, Math.min(1, (panel.reveal - 0.1) / 0.9))
        readonly property real orbIn: Math.min(1, panel.reveal / 0.75)

        // Light behind the orb: a soft dark pool so it reads over bright windows, and the
        // character's glow, breathing with the voice. Fixed geometry; only opacity and scale move.
        Item {
            id: light
            readonly property real reach: panel.lightReach
            x: orb.x + panel.orbSize / 2 - reach
            y: orb.y + panel.orbSize / 2 - reach
            width: 2 * reach
            height: 2 * reach
            opacity: stage.orbIn

            Shape {
                id: pool
                readonly property real r: light.reach * 0.86
                x: light.reach - r
                y: light.reach - r + GooseMetrics.px(4)
                width: 2 * r
                height: 2 * r
                ShapePath {
                    strokeColor: "transparent"
                    fillGradient: RadialGradient {
                        centerX: pool.r
                        centerY: pool.r
                        centerRadius: pool.r
                        focalX: pool.r
                        focalY: pool.r
                        GradientStop { position: 0; color: Theme.alpha(Theme.bg, 0.3) }
                        GradientStop { position: orb.coreRadius / Math.max(1, pool.r); color: Theme.alpha(Theme.bg, 0.24) }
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
                readonly property real edge: orb.coreRadius / Math.max(1, light.reach)
                anchors.fill: parent
                opacity: panel.view.phase === "error" ? 0.7
                    : panel.voiced ? 0.35 + 0.65 * Math.min(1, Math.sqrt(panel.lightLevel) * 1.15)
                    : panel.view.phase === "paused" ? 0.2 : 0.45
                scale: 0.86 + 0.18 * (panel.voiced ? Math.min(1, panel.lightLevel * 1.4) : 0)
                ShapePath {
                    strokeColor: "transparent"
                    fillGradient: RadialGradient {
                        centerX: light.reach
                        centerY: light.reach
                        centerRadius: light.reach
                        focalX: light.reach
                        focalY: light.reach
                        GradientStop { position: 0; color: Theme.alpha(panel.lightColor, 0.5) }
                        GradientStop { position: aura.edge; color: Theme.alpha(panel.lightColor, 0.4) }
                        GradientStop { position: aura.edge + (1 - aura.edge) * 0.3; color: Theme.alpha(panel.lightColor, 0.14) }
                        GradientStop { position: aura.edge + (1 - aura.edge) * 0.65; color: Theme.alpha(panel.lightColor, 0.04) }
                        GradientStop { position: 1; color: Theme.alpha(panel.lightColor, 0) }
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

        GooseShadow {
            id: cardShadow
            x: card.x
            y: card.y
            width: card.width
            height: card.height
            radius: card.radius
            level: 2
            opacity: stage.cardIn
        }
        Rectangle {
            id: card
            x: Math.round(stage.width - panel.edgeGap - width)
            y: Math.round(panel.overhang + GooseMetrics.px(8) * (1 - stage.cardIn))
            width: panel.cardWidth
            height: Math.round(content.y + content.implicitHeight + Theme.s5)
            radius: Theme.radiusXl
            color: Theme.overlay
            opacity: stage.cardIn

            // The hairline over the opaque fill, as kit panels draw it.
            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                color: "transparent"
                border.width: Theme.hairline
                border.color: Theme.line
            }

            Column {
                id: content
                x: Theme.s6
                // Below the listening dial and the thinking comet's orbit (~0.4 x the orb size).
                y: Math.round(panel.orbDrop + 0.42 * panel.orbSize + Theme.s1)
                width: parent.width - 2 * Theme.s6
                spacing: 0

                Text {
                    id: title
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: panel.view.title
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontTitle
                    font.weight: Theme.weightSemibold
                    font.letterSpacing: Theme.trackingTight
                }
                Text {
                    width: parent.width
                    topPadding: Theme.space(0.5)
                    horizontalAlignment: Text.AlignHCenter
                    text: "Live talk with " + panel.view.name
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.textSubtle
                    font.family: Theme.font
                    font.pixelSize: Theme.fontCaption
                }

                // Captions, or the phase's hint or message, in a fixed-height area so the card
                // never jumps between phases.
                Item {
                    id: captionArea
                    width: parent.width
                    height: Math.ceil(youMetrics.height + Theme.s2 + 3 * replyMetrics.height) + Theme.s4 + Theme.s5
                    FontMetrics {
                        id: youMetrics
                        font.family: Theme.font
                        font.pixelSize: Theme.fontSmall
                    }
                    FontMetrics {
                        id: replyMetrics
                        font.family: Theme.font
                        font.pixelSize: Theme.fontLarge
                    }

                    Column {
                        id: captions
                        property real rise: 0
                        width: parent.width
                        y: Math.round(Theme.s4 + (parent.height - Theme.s4 - Theme.s5 - height) / 2 + rise)
                        spacing: Theme.s2
                        visible: panel.view.captions
                        opacity: panel.view.fresh ? 1 : 0.45
                        Behavior on opacity {
                            enabled: Theme.motion
                            NumberAnimation { duration: Theme.durSlow; easing.type: Theme.easeStandard }
                        }
                        Text {
                            id: youLine
                            width: parent.width
                            visible: text.length > 0
                            horizontalAlignment: Text.AlignHCenter
                            text: panel.view.caption.length > 0 ? "“" + panel.view.caption + "”" : ""
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            maximumLineCount: 1
                            color: Theme.textMuted
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                        }
                        Text {
                            id: replyLine
                            width: parent.width
                            visible: text.length > 0
                            horizontalAlignment: Text.AlignHCenter
                            text: panel.view.reply
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            elide: Text.ElideRight
                            maximumLineCount: 3
                            color: Theme.text
                            font.family: Theme.font
                            font.pixelSize: Theme.fontLarge
                        }
                        // New words arrive with a short rise.
                        property string shownCaption: ""
                        property string shownReply: ""
                        Connections {
                            target: panel
                            function onViewChanged() {
                                const fresh = panel.view.caption !== captions.shownCaption
                                    || (panel.view.reply.length > 0 && panel.view.reply !== captions.shownReply)
                                captions.shownCaption = panel.view.caption
                                captions.shownReply = panel.view.reply
                                if (fresh && panel.view.captions)
                                    captionRise.restart()
                            }
                        }
                        NumberAnimation {
                            id: captionRise
                            target: captions
                            property: "rise"
                            from: Theme.motion ? GooseMetrics.px(6) : 0
                            to: 0
                            duration: Theme.durSlow
                            easing.type: Theme.easeStandard
                        }
                    }

                    // The hint, pause reason or error.
                    Row {
                        id: notice
                        anchors.verticalCenterOffset: Math.round((Theme.s4 - Theme.s5) / 2)
                        readonly property bool alert: panel.view.phase === "error"
                        readonly property string iconName: alert ? "circle-alert" : panel.view.mutedPause ? "volume-x"
                            : panel.view.phase === "paused" ? "pause" : ""
                        visible: !panel.view.captions
                        anchors.centerIn: parent
                        width: Math.min(parent.width, implicitWidth)
                        spacing: Theme.s2
                        GooseIcon {
                            visible: notice.iconName.length > 0
                            anchors.top: parent.top
                            anchors.topMargin: Math.round((noticeText.lineHeightPx - height) / 2)
                            name: notice.iconName
                            size: Theme.iconSm
                            stroke: Theme.iconStroke
                            color: notice.alert ? Theme.danger : Theme.textMuted
                        }
                        Text {
                            id: noticeText
                            readonly property real lineHeightPx: noticeMetrics.height
                            width: Math.min(implicitWidth, captionArea.width - (notice.iconName.length > 0 ? Theme.iconSm + Theme.s2 : 0))
                            horizontalAlignment: lineCount > 1 ? Text.AlignLeft : Text.AlignHCenter
                            text: panel.view.hint
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            elide: Text.ElideRight
                            maximumLineCount: 4
                            color: notice.alert ? Theme.text : Theme.textMuted
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                            FontMetrics {
                                id: noticeMetrics
                                font.family: Theme.font
                                font.pixelSize: Theme.fontSmall
                            }
                        }
                    }
                }

                // Keys: end (or start again after an error) and mute. The panel is click-through,
                // so these are its controls: essential hints (textMuted verbs), s5 apart.
                Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: Theme.s5
                    GooseKeyHint {
                        keys: "Super+Ctrl+A"
                        label: panel.view.active ? "End" : "Start again"
                        essential: true
                    }
                    GooseKeyHint {
                        visible: panel.view.active
                        keys: "Super+Ctrl+M"
                        label: panel.view.mutedPause ? "Unmute speech" : "Mute speech"
                        essential: true
                    }
                }
            }
        }

        VoiceOrb {
            id: orb
            x: Math.round(card.x + (card.width - width) / 2)
            y: Math.round(card.y + panel.orbDrop - height / 2)
            width: panel.orbSize
            height: panel.orbSize
            phase: panel.view.phase
            level: panel.voiced ? panel.liveLevel : 0
            skin: panel.character.skin
            running: panel.visible
            label: panel.view.title
            scale: 0.8 + 0.2 * stage.orbIn
            opacity: Math.min(1, panel.reveal / 0.45)
        }
    }
}
