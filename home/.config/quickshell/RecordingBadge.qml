pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import "goose-style"

// While the dock's right island is hidden (fullscreen) a recording stays
// visible here: a pill at the top right with the elapsed time and a round Stop
// (concentric with the pill). The dot turns amber while the recorder's status
// cannot be read.
PanelWindow {
    id: badge
    required property DesktopUtilitiesModel utilities
    property bool panelVisible: true
    visible: utilities.recording && !panelVisible
    anchors { top: true; right: true }
    // The pill sits one gap from the corner; the window adds room for its shadow.
    margins { top: Math.max(0, GooseMetrics.gap - pill.topRoom); right: Math.max(0, GooseMetrics.gap - pill.sideRoom) }
    implicitWidth: pill.implicitWidth
    implicitHeight: pill.implicitHeight
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "xhr1s-recording-indicator"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    // Everything except Stop is click-through, including the elapsed-time label.
    mask: Region { item: pill.stopButton }

    Pill {
        id: pill
        anchors.fill: parent
        utilities: badge.utilities
    }

    component Pill: Item {
        id: badgePill
        required property var utilities
        readonly property alias stopButton: stop
        readonly property bool known: utilities.capture.available === true
        readonly property int sideRoom: Math.min(Math.ceil(shadow.reachSide), GooseMetrics.gap)
        readonly property int topRoom: Math.min(Math.ceil(shadow.reachTop), GooseMetrics.gap)
        readonly property int bottomRoom: Math.ceil(shadow.reachBottom)
        implicitWidth: row.implicitWidth + Theme.s4 + Theme.space(1.5) + 2 * sideRoom
        implicitHeight: Theme.controlLg + topRoom + bottomRoom
        Accessible.role: Accessible.StaticText
        Accessible.name: (known ? "Recording " : "Recording, status unavailable, ") + utilities.elapsedText
        Accessible.description: known ? "" : "Status unavailable"

        Item {
            x: badgePill.sideRoom
            y: badgePill.topRoom
            width: parent.width - 2 * badgePill.sideRoom
            height: Theme.controlLg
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
                id: row
                anchors { left: parent.left; verticalCenter: parent.verticalCenter; leftMargin: Theme.s4 }
                spacing: Theme.s2
                Rectangle {
                    Layout.alignment: Qt.AlignVCenter
                    implicitWidth: Theme.s2
                    implicitHeight: Theme.s2
                    radius: width / 2
                    // Amber while the recorder's status cannot be read.
                    color: badgePill.known ? Theme.danger : Theme.warning
                }
                Text {
                    Layout.alignment: Qt.AlignVCenter
                    text: "Recording"
                    textFormat: Text.PlainText
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                    font.weight: Theme.weightMedium
                }
                Text {
                    Layout.alignment: Qt.AlignVCenter
                    text: badgePill.utilities.elapsedText
                    textFormat: Text.PlainText
                    color: Theme.textMuted
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                    font.features: { "tnum": 1 }
                }
                // The dock's stop: a filled square on the tone's soft fill, round here.
                PanelButton {
                    id: stop
                    objectName: "recordingStopButton"
                    Layout.alignment: Qt.AlignVCenter
                    Layout.leftMargin: Theme.s1
                    implicitWidth: Theme.controlSm
                    implicitHeight: Theme.controlSm
                    cornerRadius: Theme.controlSm / 2
                    stopMark: true
                    tone: badgePill.known ? "danger" : "warning"
                    hint: badgePill.known ? "Stop screen recording" : "Stop screen recording · Status unavailable"
                    focusPolicy: Qt.NoFocus
                    enabled: badgePill.utilities.enabled
                    onClicked: badgePill.utilities.stopRecording()
                }
            }
        }
    }
}
