pragma ComponentBehavior: Bound
import QtQuick
import Quickshell.Io
import "goose-style"

// Dictation in the dock: a live split pill like the screen recording's. While the microphone is
// on it is danger (a privacy cue that never reads as a plain status): the chip's mini VoiceOrb
// hears your voice beside the elapsed time. While it transcribes or sends, the pill turns accent
// and the orb's comet circles. The chip opens the dictation menu; the stop segment stops the
// recording (cancels a transcription). Every part works from the keyboard like the dock's other
// buttons.
//     DictationBadge { utilities: control.utilities }   // in the dock's utilities row
Item {
    id: badge

    required property DesktopUtilitiesModel utilities
    property bool panelVisible: true                 // kept for callers; the host decides visibility
    property int controlHeight: Theme.controlLg      // the dock's 40px buttons
    property string previewState: ""                 // the chip: "" | "hover" | "pressed" | "focus" (galleries)
    property string characterId: Characters.DEFAULT_ID
    property string profilePath: "/home/xhr1s/.config/xhr1s-desktop/goose-voice.json"

    readonly property var character: Characters.get(characterId)
    readonly property bool listening: utilities.microphoneActive
    readonly property bool agent: utilities.agentDictation
    readonly property bool sending: !listening && utilities.dictation.phase === "sending"
    readonly property string phase: listening ? "listening" : sending ? "sending" : "transcribing"
    // A voice question wears its character's skin once your words go to it; plain dictation
    // keeps your pale "you" palette (the orb wears it while listening either way).
    readonly property var skin: agent ? character.skin : Characters.listeningSkin()
    readonly property string tone: listening ? "danger" : "accent"
    readonly property string hint: listening
        ? (agent ? "Voice to " + character.name + " · " + utilities.dictationElapsed + " · Super+Shift+A to stop"
                 : "Microphone on · " + utilities.dictationElapsed + " · Super+Ctrl+Space to stop")
        : sending ? "Sending to " + character.name
        : agent ? "Transcribing for " + character.name + " · Microphone off" : "Transcribing locally · Microphone off"

    visible: utilities.dictationBusy
    implicitWidth: row.implicitWidth
    implicitHeight: controlHeight

    FileView {
        path: badge.profilePath
        watchChanges: badge.profilePath.length > 0
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            let preset = "";
            try {
                const data = JSON.parse(text());
                preset = data && data.personality && typeof data.personality === "object" ? data.personality.preset : "";
            } catch (_) { preset = ""; }
            badge.characterId = typeof preset === "string" && Characters.has(preset) ? preset : Characters.DEFAULT_ID;
        }
        onLoadFailed: badge.characterId = Characters.DEFAULT_ID
    }

    Row {
        id: row
        height: parent.height
        spacing: GooseMetrics.px(2)                  // the split pill's gap

        VoiceChip {
            objectName: "dictationButton"
            controlHeight: badge.controlHeight
            tone: badge.tone
            label: badge.listening ? badge.utilities.dictationElapsed : ""
            hint: badge.hint
            previewState: badge.previewState
            phase: badge.phase
            level: badge.listening ? badge.utilities.dictation.level : 0
            skin: badge.skin
            orbRunning: badge.visible
            enabled: badge.utilities.enabled
            onClicked: badge.utilities.openDictationMenu()
        }
        PanelButton {
            objectName: "dictationStopButton"
            segment: "end"
            stopMark: true
            implicitWidth: Theme.controlSm
            implicitHeight: badge.controlHeight
            tone: badge.tone
            enabled: badge.utilities.enabled
            hint: badge.listening
                ? (badge.agent ? "Stop recording for " + badge.character.name : "Stop dictation recording")
                : (badge.agent ? "Cancel voice question" : "Cancel transcription")
            onClicked: badge.utilities.stopDictation()
        }
    }
}
