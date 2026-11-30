pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import "goose-style"

// The chip of a live voice pill in the dock (DictationBadge, SpeechBadge): a mini VoiceOrb and
// an optional label on the tone's soft fill. It is PanelButton's toned chip with an orb for its
// icon: the same 40px height, padding, ink, tints, inset focus ring and keys, and `segment:
// "start"` squares its inner corners for the pill's other parts (2px after it).
//     VoiceChip { tone: "danger"; label: "0:13"; phase: "listening"; level: mic.level
//                 skin: Characters.listeningSkin(); hint: "Microphone on · 0:13"; onClicked: menu() }
AbstractButton {
    id: chip

    property string tone: "accent"
    property string label: ""
    property string hint: label
    property string segment: "start"        // "" | "start" (the pill continues after it)
    property string previewState: ""        // "" | "hover" | "pressed" | "focus" (galleries)
    property int controlHeight: Theme.controlLg
    // The orb: the voice's phase, its 0..1 level and skin (a Characters skin or id).
    property string phase: "idle"
    property real level: 0
    property var skin: null
    property bool orbRunning: visible
    readonly property int orbSize: GooseMetrics.px(24)
    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool pressActive: enabled && (down || previewState === "pressed")
    readonly property real cornerRadius: Theme.radiusMd
    readonly property real innerRadius: Math.min(cornerRadius, Theme.radiusXs)
    readonly property int sidePadding: GooseMetrics.px(10)
    readonly property color foreground: tone === "accent" ? Theme.accentText : Theme.tone(tone)
    // From implicit sizes only, like PanelButton.
    readonly property real naturalContentWidth: orbSize + (label.length > 0 ? content.spacing + caption.implicitWidth : 0)

    implicitWidth: label.length > 0 ? Math.max(controlHeight, Math.ceil(naturalContentWidth) + 2 * sidePadding) : controlHeight
    implicitHeight: controlHeight
    padding: 0
    hoverEnabled: true
    focusPolicy: Qt.TabFocus
    opacity: enabled ? 1 : Theme.disabledOpacity
    text: label

    Accessible.role: Accessible.Button
    Accessible.name: hint.length > 0 ? hint : label
    Accessible.onPressAction: chip.clicked()
    Keys.onReturnPressed: if (enabled) clicked()
    Keys.onEnterPressed: if (enabled) clicked()

    background: Rectangle {
        radius: chip.cornerRadius
        topRightRadius: chip.segment === "start" ? chip.innerRadius : chip.cornerRadius
        bottomRightRadius: chip.segment === "start" ? chip.innerRadius : chip.cornerRadius
        color: Theme.toneSoft(chip.tone)
        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }
        // Hover and press over the live fill.
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            topRightRadius: parent.topRightRadius
            bottomRightRadius: parent.bottomRightRadius
            color: chip.pressActive ? Theme.pressTint : chip.hoverActive ? Theme.hoverTint : Theme.clear
            Behavior on color {
                enabled: Theme.motion
                ColorAnimation { duration: Theme.durFast }
            }
        }
    }

    contentItem: Item {
        implicitWidth: chip.naturalContentWidth
        implicitHeight: chip.controlHeight
        Row {
            id: content
            anchors.centerIn: parent
            spacing: GooseMetrics.px(6)
            // The orb alone presses in a little, like the dock's icons.
            scale: chip.pressActive && chip.label.length === 0 ? 0.92 : 1
            Behavior on scale {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durFast; easing.type: Theme.easeStandard }
            }
            // A hidden pill (no dictation, no speech: nearly always) builds no orb.
            Loader {
                anchors.verticalCenter: parent.verticalCenter
                width: chip.orbSize
                height: width
                active: chip.visible
                sourceComponent: VoiceOrb {
                    phase: chip.phase
                    level: chip.level
                    skin: chip.skin
                    running: chip.orbRunning
                    Accessible.ignored: true
                }
            }
            Text {
                id: caption
                anchors.verticalCenter: parent.verticalCenter
                visible: text.length > 0
                text: chip.label
                textFormat: Text.PlainText
                color: chip.foreground
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
                font.weight: Theme.weightMedium
                font.features: ({ "tnum": 1 })
            }
        }
    }

    HoverHandler { cursorShape: Qt.PointingHandCursor }
    GooseToolTip {
        visible: chip.hovered && !chip.down && chip.hint.length > 0
        text: chip.hint
    }
    // Inset, as on the dock's buttons: an outer ring would touch the island edge.
    GooseFocusRing {
        target: chip
        radius: chip.cornerRadius
        offset: -Theme.focusWidth
        shown: chip.visualFocus || chip.previewState === "focus"
    }
}
