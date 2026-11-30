import QtQuick
import QtQuick.Layouts
import "Logic.js" as Logic
import "style"

// The bar across the top: the file name (click it, or F2, to rename), the line of facts
// ("3 of 48 · 4032 × 3024 · 2.1 MB · Sat 8 Nov, 17:42"), then Hide controls, Info, More and Close.
// Renaming turns the name into a field: Enter saves, Esc cancels, a refusal shows beside the field.
Item {
    id: bar

    property string fileName: ""
    property string meta: ""
    property bool infoOpen: false
    property string renameError: ""         // the helper's refusal, shown while the field is open
    property bool tipShown: false
    readonly property bool renaming: nameField.visible

    signal action(string name)
    signal moreRequested(Item anchor)
    signal renameSubmitted(string name)
    signal renameCancelled()

    implicitHeight: Theme.controlLg + Theme.s3

    function beginRename() {
        nameField.text = bar.fileName;
        nameField.visible = true;
        nameField.forceActiveFocus();
        nameField.select(0, Logic.stemLength(bar.fileName));
    }
    function endRename() {
        nameField.visible = false;
    }

    readonly property bool anyTip: hideButton.tipShown || infoButton.tipShown || moreButton.tipShown || closeButton.tipShown
    onAnyTipChanged: tipShown = anyTip

    Rectangle {
        anchors.fill: parent
        color: Theme.alpha(Theme.overlay, 0.92)
    }
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: Theme.hairline
        color: Theme.line
    }
    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: Theme.s3
        anchors.rightMargin: Theme.s3
        spacing: Theme.s3

        GooseButton {
            id: nameButton
            visible: !nameField.visible
            Layout.maximumWidth: bar.width / 2
            text: bar.fileName
            focusPolicy: Qt.TabFocus
            trailingIconName: "pencil"
            variant: "ghost"
            Accessible.name: "Rename " + bar.fileName + " (F2)"
            onClicked: bar.beginRename()
        }
        GooseTextField {
            id: nameField
            visible: false
            Layout.preferredWidth: Math.min(GooseMetrics.px(360), bar.width / 2)
            error: bar.renameError.length > 0
            Accessible.name: "New file name"
            onAccepted: bar.renameSubmitted(text)
            Keys.onEscapePressed: event => {
                event.accepted = true;
                bar.endRename();
                bar.renameCancelled();
            }
            onActiveFocusChanged: if (!activeFocus && visible) {
                bar.endRename();
                bar.renameCancelled();
            }
        }
        GooseNotice {
            visible: nameField.visible && bar.renameError.length > 0
            style: "inline"
            tone: "danger"
            size: "sm"
            text: bar.renameError
            Layout.maximumWidth: bar.width / 3
        }
        Text {
            visible: !nameField.visible && bar.meta.length > 0
            Layout.fillWidth: true
            text: bar.meta
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: Theme.textSubtle
            font.family: Theme.font
            font.pixelSize: Theme.fontSmall
            font.features: { "tnum": 1 }
        }
        Item {
            visible: nameField.visible
            Layout.fillWidth: true
        }
        ViewerButton {
            id: hideButton
            iconName: "eye-off"
            label: "Hide controls"
            keys: Logic.KEYS.toggleControls
            onClicked: bar.action("toggleControls")
        }
        ViewerButton {
            id: infoButton
            iconName: "info"
            label: "Info"
            keys: Logic.KEYS.info
            selected: bar.infoOpen
            onClicked: bar.action("info")
        }
        ViewerButton {
            id: moreButton
            iconName: "ellipsis"
            label: "More"
            onClicked: bar.moreRequested(moreButton)
        }
        ViewerButton {
            id: closeButton
            iconName: "x"
            label: "Close"
            keys: Logic.KEYS.escape
            onClicked: bar.action("hide")
        }
    }
}
