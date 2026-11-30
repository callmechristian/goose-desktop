pragma ComponentBehavior: Bound
import QtQuick
import Quickshell.Io
import "goose-style"

// Speech in the dock while it plays: an accent split pill, the chip and a stop segment, like
// the dock's other live chips. The chip's mini VoiceOrb speaks with the voice (the comet while
// speech is queued or synthesizing). A character's reply wears its skin; read-aloud in the plain
// desktop voice wears GoOSe's own and names no character. The chip opens the speech menu (mute
// lives there, on the tools tile and on Super+Ctrl+M). Muted speech is never busy (muting stops
// it), so the dock shows its quiet Muted chip instead. GoOSe's own voice (route goose_rvc, the
// agent speaking in a trained voice) shows here too; its chip opens GoOSe, which controls that
// voice (desktop speech's menu can only stop it). The Stop is the same for both, and the same as
// Super+Ctrl+Esc, the speech menu's Stop and the launcher's, with the same name: it stops desktop
// speech and clears its queue, and stops GoOSe's voice through the agent. Every part works from
// the keyboard like the dock's other buttons.
//     SpeechBadge { utilities: control.utilities }   // in the dock's utilities row
Item {
    id: badge

    required property DesktopUtilitiesModel utilities
    property bool panelVisible: true                 // kept for callers; the host decides visibility
    property int controlHeight: Theme.controlLg      // the dock's 40px buttons
    property string previewState: ""                 // the chip: "" | "hover" | "pressed" | "focus" (galleries)
    property string characterId: Characters.DEFAULT_ID
    property string profilePath: "/home/xhr1s/.config/xhr1s-desktop/goose-voice.json"

    readonly property var character: Characters.get(characterId)
    readonly property bool voiceOut: utilities.speech.phase === "speaking"
    // speech_controller applies the character's voice only to agent, voice, preview and talk
    // speech; a selection, the clipboard or typed text is read in the plain desktop voice.
    readonly property bool readingAloud: ["selection", "clipboard", "manual"].includes(utilities.speech.source)
    readonly property string sourceText: ({selection: "Selection", clipboard: "Clipboard", manual: "Text"})[utilities.speech.source] || ""
    readonly property var skin: readingAloud ? Characters.skin(Characters.DEFAULT_ID) : character.skin
    readonly property bool gooseVoice: utilities.speech.route === "goose_rvc"
    // Like the talk indicator: the state, then who speaks (or what is read), then what a click opens.
    readonly property string hint: (voiceOut ? (readingAloud ? "Reading aloud" : "Speaking") : "Preparing speech")
        + " · " + (readingAloud ? sourceText : character.name) + (gooseVoice ? " · Open GoOSe" : " · Speech controls")

    visible: utilities.speechBusy && utilities.speech.muted !== true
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
            objectName: "speechButton"
            controlHeight: badge.controlHeight
            tone: "accent"
            hint: badge.hint
            previewState: badge.previewState
            phase: badge.voiceOut ? "speaking" : "preparing"
            level: badge.voiceOut ? badge.utilities.speech.level : 0
            skin: badge.skin
            orbRunning: badge.visible
            enabled: badge.utilities.enabled
            onClicked: badge.gooseVoice ? badge.utilities.openGoose() : badge.utilities.openSpeechMenu()
        }
        PanelButton {
            objectName: "speechStopButton"
            segment: "end"
            stopMark: true
            implicitWidth: Theme.controlSm
            implicitHeight: badge.controlHeight
            tone: "accent"
            enabled: badge.utilities.enabled
            // One name and one key, whichever voice speaks: Super+Ctrl+Esc runs the same Stop.
            hint: "Stop speech and clear its queue · Super+Ctrl+Esc"
            onClicked: badge.utilities.stopSpeech()
        }
    }
}
