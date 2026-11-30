pragma ComponentBehavior: Bound
import QtQuick
import "goose-style"

// GoOSe agent launcher with a small live status dot from the shared model. message-square is
// the agent's glyph everywhere it means "open GoOSe" (Settings uses it too); audio-lines means
// voice (live talk, dictation) and the bird is the OS mark (the dock's applications button).
PanelButton {
    id: control
    property var agent: null
    property bool panelVisible: true
    readonly property bool popupVisible: false
    readonly property string agentState: agent ? agent.state : "unknown"
    readonly property string stateText: ({
        idle: "Idle", working: "Working", attention: "Needs attention", offline: "Offline"
    })[agentState] || ""
    readonly property string detailText: agent && agent.detail.length > 0 && agent.detail !== stateText ? agent.detail : ""
    signal launch(list<string> command)
    iconName: "message-square"
    dimmed: agentState === "offline"
    hint: "GoOSe agent" + (stateText.length ? " · " + (detailText.length && agentState !== "idle" ? detailText : stateText) : "") + " · Super+A"
    onClicked: launch(["/home/xhr1s/.local/bin/desktop-agent", "toggle"])

    // Static only, so long-running work never keeps the panel repainting.
    // Shapes differ as well as hues: working is an Ember ring (live), needs-you a
    // larger solid amber dot, offline a grey ring. A ring in the button's own
    // ground cuts the mark out of the glyph.
    Rectangle {
        id: dot
        readonly property bool shown: ["working", "attention", "offline"].includes(control.agentState)
        readonly property bool attention: control.agentState === "attention"
        readonly property real cut: GooseMetrics.px(2)
        readonly property real core: attention ? Theme.s2 : Theme.space(1.5)
        readonly property color ground: control.pressActive || control.held ? Theme.mix(Theme.surface, Theme.text, 0.09)
            : control.hoverActive ? Theme.mix(Theme.surface, Theme.text, 0.05) : Theme.surface
        visible: shown
        width: core + 2 * cut
        height: width
        radius: width / 2
        x: Math.round(control.width / 2 + control.iconSize / 2 - width / 2 - GooseMetrics.px(1))
        y: Math.round((control.height - control.iconSize) / 2 - width / 2 + GooseMetrics.px(2))
        color: ground
        Rectangle {
            anchors.centerIn: parent
            width: dot.core
            height: width
            radius: width / 2
            color: dot.attention ? Theme.warning : dot.ground
            border.width: dot.attention ? 0 : Math.max(1, GooseMetrics.px(1.5))
            border.color: control.agentState === "working" ? Theme.accent : Theme.textSubtle
        }
    }
    Accessible.description: stateText
}
