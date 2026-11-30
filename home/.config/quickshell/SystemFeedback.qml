import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import "goose-style"
import "Capture.js" as Capture

// Volume, brightness and microphone feedback: a pill above the dock with the
// level as a bar. It fades in, follows repeated key presses and fades out.
// Capture's answers show here too, as a sentence (Capture.js): instant replay
// saved ("Replay saved" and how long it is), turned on or off, or failing, and
// a recording started, saved or failing over a game. Over a fullscreen game,
// where banners and the dock don't show, this is what answers Alt+F10,
// Super+Alt+R and the recording keys.
PanelWindow {
    id: feedback
    property string kind: "volume"
    property int value: 0
    property bool muted: false
    readonly property bool shown: expiry.running
    visible: shown || osd.opacity > 0
    anchors { bottom: true }
    // The pill sits 140px above the screen edge; the window adds room for its shadow.
    margins.bottom: Math.max(0, GooseMetrics.px(140) - osd.bottomRoom)
    implicitWidth: osd.implicitWidth
    implicitHeight: osd.implicitHeight
    exclusionMode: ExclusionMode.Ignore
    color: "transparent"
    WlrLayershell.namespace: "goose-system-feedback"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    mask: Region {}
    function indicate(type, amount, isMuted): void {
        const worded = Capture.isFeedbackKind(type);
        if (!worded && ["volume", "brightness", "microphone"].indexOf(type) === -1) return;
        kind = type; value = Math.max(0, Math.min(worded ? 86400 : 150, amount)); muted = !worded && isMuted;
        // A sentence takes longer to read than a level.
        expiry.interval = worded ? 2600 : 1400;
        expiry.restart();
    }
    Timer { id: expiry; interval: 1400 }

    Osd {
        id: osd
        objectName: "feedbackPill"
        anchors.fill: parent
        kind: feedback.kind
        value: feedback.value
        muted: feedback.muted
        shown: feedback.shown
    }

    // The pill itself: icon, level bar and the value. Above 100% (amplified
    // volume) the bar splits at 100%: the normal range stays Ember and the
    // amplified range runs on to 150% in amber, with the value amber too.
    // Muted shows the level greyed.
    component Osd: Item {
        id: osdPill
        property string kind: "volume"
        property int value: 0
        property bool muted: false
        property bool shown: true
        readonly property int sideRoom: Math.ceil(shadow.reachSide)
        readonly property int topRoom: Math.ceil(shadow.reachTop)
        readonly property int bottomRoom: Math.ceil(shadow.reachBottom)
        // The capture kinds' words (Capture.js); null for a level.
        readonly property var message: Capture.feedback(kind, value, GooseStyle.duration)
        readonly property bool amplified: !message && !muted && value > 100
        readonly property string label: message ? message.label
            : kind === "brightness" ? "Brightness" : kind === "microphone" ? "Microphone" : "Volume"
        readonly property string iconName: message ? message.icon
            : kind === "brightness" ? "sun"
            : kind === "microphone" ? (muted ? "mic-off" : "mic")
            : muted ? "volume-x" : value === 0 ? "volume" : value < 50 ? "volume-1" : "volume-2"
        // A level is a fixed 280; a sentence (the capture kinds) grows to fit its words and value.
        readonly property real sentenceWidth: Theme.s4 + Theme.iconLg + Theme.s3 + Math.ceil(sentence.implicitWidth)
            + (valueText.text.length > 0 ? Theme.s3 + Math.ceil(valueText.implicitWidth) : 0) + Theme.s5
        implicitWidth: (message ? Math.max(GooseMetrics.px(280), sentenceWidth) : GooseMetrics.px(280)) + 2 * sideRoom
        implicitHeight: Theme.space(12) + topRoom + bottomRoom
        opacity: shown ? 1 : 0
        Behavior on opacity {
            enabled: Theme.motion
            NumberAnimation { duration: osdPill.shown ? Theme.durFast : Theme.durSlow; easing.type: Theme.easeStandard }
        }
        Accessible.role: message ? Accessible.StaticText : Accessible.ProgressBar
        Accessible.name: label
        Accessible.description: message ? message.value : muted ? "Muted" : value + "%"

        Item {
            id: pill
            x: osdPill.sideRoom
            y: osdPill.topRoom
            width: parent.width - 2 * osdPill.sideRoom
            height: Theme.space(12)
            scale: osdPill.shown ? 1 : 0.98
            Behavior on scale {
                enabled: Theme.motion
                NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
            }
            GooseShadow {
                id: shadow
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
            RowLayout {
                anchors { fill: parent; leftMargin: Theme.s4; rightMargin: Theme.s5 }
                spacing: Theme.s3
                GooseIcon {
                    Layout.alignment: Qt.AlignVCenter
                    name: osdPill.iconName
                    size: Theme.iconLg
                    stroke: Theme.iconStroke
                    color: osdPill.message ? (osdPill.message.tone === "danger" ? Theme.danger
                                              : osdPill.message.tone === "muted" ? Theme.textMuted : Theme.text)
                        : osdPill.muted ? Theme.textMuted : Theme.text
                }
                Text {
                    id: sentence
                    visible: osdPill.message !== null
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    text: osdPill.label
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                    font.weight: Theme.weightMedium
                }
                Item {
                    id: meter
                    visible: osdPill.message === null
                    // 0-100% takes two thirds of the track when amplified; the gap marks 100%.
                    readonly property real normalWidth: osdPill.amplified ? Math.round((width - Theme.hairline * 2) * 2 / 3) : width
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    implicitHeight: Theme.space(1.5)
                    GooseProgress {
                        width: meter.normalWidth
                        anchors.verticalCenter: parent.verticalCenter
                        thickness: Theme.space(1.5)
                        value: Math.min(100, osdPill.value) / 100
                        tone: osdPill.muted ? "neutral" : "accent"
                        label: osdPill.label
                    }
                    GooseProgress {
                        visible: osdPill.amplified
                        x: meter.normalWidth + Theme.hairline * 2
                        width: meter.width - x
                        anchors.verticalCenter: parent.verticalCenter
                        thickness: Theme.space(1.5)
                        value: (Math.min(150, osdPill.value) - 100) / 50
                        tone: "warning"
                        label: osdPill.label + " amplified"
                    }
                }
                Text {
                    id: valueText
                    visible: text.length > 0
                    Layout.preferredWidth: osdPill.message ? implicitWidth : Theme.space(11)
                    Layout.alignment: Qt.AlignVCenter
                    horizontalAlignment: Text.AlignRight
                    text: osdPill.message ? osdPill.message.value : osdPill.muted ? "Muted" : osdPill.value + "%"
                    textFormat: Text.PlainText
                    color: osdPill.message ? Theme.textMuted
                        : osdPill.muted ? Theme.textMuted : osdPill.value > 100 ? Theme.warning : Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                    font.weight: Theme.weightMedium
                    font.features: { "tnum": 1 }
                }
            }
        }
    }
}
