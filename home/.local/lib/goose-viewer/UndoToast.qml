import QtQuick
import QtQuick.Layouts
import "style"

// "Moved IMG_2040.jpg to Trash  [Undo] x" (Details.dc.html; also "Saved IMG_2040-edited.jpg  [Undo]"): GooseToast's look with an action. It
// stays eight seconds (not while the pointer rests on it), the action undoes, the x dismisses.
// GooseToast has no action slot; if a second surface needs one, this folds into the kit's toast.
Item {
    id: toast

    property int duration: 8000
    property string text: ""
    property string actionText: "Undo"
    property string iconName: "trash"       // the toast's glyph: the Trash, or "save" after an edit was saved
    property bool wanted: false
    readonly property bool shown: wanted

    signal actionTriggered()
    signal dismissed()

    function show(message) {
        text = String(message || "");
        wanted = text.length > 0;
        if (wanted) {
            hideTimer.restart();
            Accessible.announce(text);
        }
    }
    function hide() {
        const was = wanted;
        wanted = false;
        hideTimer.stop();
        if (was)
            dismissed();
    }

    anchors.horizontalCenter: parent ? parent.horizontalCenter : undefined
    anchors.bottom: parent ? parent.bottom : undefined
    anchors.bottomMargin: Theme.s8
    width: Math.min(GooseMetrics.px(560), parent ? parent.width - 2 * Theme.s4 : GooseMetrics.px(560), row.implicitWidth + Theme.s4 + Theme.s2)
    height: Math.max(row.implicitHeight, Theme.controlMd) + 2 * Theme.s2
    z: 1001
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
        running: toast.wanted && !hover.hovered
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
        anchors.rightMargin: Theme.s2
        spacing: Theme.s3

        GooseIcon {
            Layout.alignment: Qt.AlignVCenter
            name: toast.iconName
            size: Theme.iconSm
            stroke: Theme.iconStroke
            color: Theme.textMuted
        }
        Text {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignVCenter
            text: toast.text
            textFormat: Text.PlainText
            elide: Text.ElideMiddle
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: Theme.fontBody
        }
        GooseButton {
            objectName: "undoButton"
            size: "sm"
            text: toast.actionText
            selected: true
            focusPolicy: Qt.TabFocus
            onClicked: {
                toast.actionTriggered();
                toast.hide();
            }
        }
        GooseIconButton {
            size: "sm"
            iconName: "x"
            focusPolicy: Qt.TabFocus
            hint: "Dismiss"
            onClicked: toast.hide()
        }
    }
}
