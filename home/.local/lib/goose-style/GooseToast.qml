import QtQuick
import QtQuick.Layouts

// A transient message at the bottom centre of its parent: "Ended Firefox", "Couldn't end Steam: It's
// protected". Declare one near the top of the window's root (it anchors itself to its parent) and
// call show():
//     GooseToast { id: toast }
//     ...
//     toast.show("Ended Firefox", "success")
//     toast.show("Couldn't end Steam: It's protected", "danger")
// tone: "neutral" (info icon) | "success" (circle-check) | "danger" (circle-alert). The tone is the
//   icon's colour; the text stays in `text`. A new show() replaces the message on screen.
// It fades in over durBase (instantly when motion is off), stays `duration` ms (3000; not while the
//   pointer is on it) and fades out. duration 0 keeps it until hide() (galleries, screenshots).
// A screen reader hears the message once, politely (Accessible.announce), and the toast reports
//   Accessible.AlertMessage while it shows. It takes no focus and no input except the pointer
//   resting on it, so it never covers a control for keyboard users.
// Don't use it for something the user must act on or can't miss: that is a GooseNotice, which stays.
// Settings' own toast (main.qml) is this one built locally; it can move here when next touched.
Item {
    id: toast

    property int duration: 3000             // ms on screen; 0 stays until hide()
    property string text                    // the message now shown or fading out
    property string tone: "neutral"         // neutral | success | danger
    property real maxWidth: GooseMetrics.px(480)
    property bool wanted: false             // read-only in use: show() and hide() set it
    readonly property bool shown: wanted

    function show(message, messageTone) {
        text = String(message === undefined || message === null ? "" : message)
        tone = messageTone === "success" || messageTone === "danger" ? messageTone : "neutral"
        wanted = text.length > 0
        if (wanted) {
            if (duration > 0)
                hideTimer.restart()
            Accessible.announce(text)
        }
    }
    function hide() {
        wanted = false
        hideTimer.stop()
    }

    readonly property string iconName: tone === "success" ? "circle-check" : tone === "danger" ? "circle-alert" : "info"
    readonly property color iconInk: tone === "success" ? Theme.success : tone === "danger" ? Theme.danger : Theme.textMuted

    anchors.horizontalCenter: parent ? parent.horizontalCenter : undefined
    anchors.bottom: parent ? parent.bottom : undefined
    anchors.bottomMargin: Theme.s5
    width: Math.min(maxWidth, parent ? parent.width - 2 * Theme.s4 : maxWidth, row.implicitWidth + 2 * Theme.s4)
    height: row.implicitHeight + 2 * Theme.s3
    z: 1000
    opacity: wanted ? 1 : 0
    visible: opacity > 0
    Behavior on opacity {
        enabled: Theme.motion
        NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
    }

    Accessible.role: wanted ? Accessible.AlertMessage : Accessible.StaticText
    Accessible.name: text

    HoverHandler { id: hover }
    Timer {
        id: hideTimer
        interval: toast.duration
        running: toast.wanted && toast.duration > 0 && !hover.hovered
        onTriggered: toast.hide()
    }

    GooseShadow {
        anchors.fill: panel
        radius: panel.radius
        level: 2
    }
    Rectangle {
        id: panel
        anchors.fill: parent
        radius: Theme.radiusLg
        color: Theme.overlay
    }
    // The hairline over the fill, as every elevated panel draws it.
    Rectangle {
        anchors.fill: panel
        radius: panel.radius
        color: Theme.clear
        border.width: Theme.hairline
        border.color: Theme.line
    }
    RowLayout {
        id: row
        anchors.fill: parent
        anchors.leftMargin: Theme.s4
        anchors.rightMargin: Theme.s4
        anchors.topMargin: Theme.s3
        anchors.bottomMargin: Theme.s3
        spacing: Theme.s3

        GooseIcon {
            Layout.alignment: Qt.AlignVCenter
            name: toast.iconName
            size: Theme.iconSm
            stroke: Theme.iconStroke
            color: toast.iconInk
        }
        Text {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignVCenter
            text: toast.text
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: Theme.fontSmall
        }
    }
}
