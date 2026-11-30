import QtQuick
import QtQuick.Layouts
import "Logic.js" as Logic
import "style"

// The floating toolbar at the bottom centre (the mockup's layout A): zoom, view, copy and file
// actions, in groups. It only raises `action(name)`; Viewer.qml's act() does the work. The zoom
// percentage is a button that turns into a field (click it, type a number, Enter).
//
// Crop and Mark up (the Edit screen) follow Rotate/Flip; they look disabled, with the reason as their tooltip, for a
// picture that can't be edited. Send to (a menu: Messenger conversation, your phone, new email) follows Copy path; the
// Viewer opens it. The kit has no crop glyph yet: the dashed square stands in.
Item {
    id: bar

    property string zoomText: "100%"
    property bool fitActive: true
    property bool actualActive: false
    property bool fullscreen: false
    property string background: "dark"
    property string editReason: ""          // not empty: Crop and Mark up are unavailable for this picture, and why
    property bool tipShown: false           // out: a tooltip of the bar is up
    property bool editing: zoomField.visible
    property alias sendAnchor: sendButton

    signal action(string name)
    signal openInRequested(Item anchor)
    signal sendRequested(Item anchor)
    signal percentTyped(string text)

    implicitWidth: panel.implicitWidth
    implicitHeight: panel.implicitHeight

    function editZoom() {
        zoomField.text = String(Math.round(parseFloat(bar.zoomText)) || 100);
        zoomField.visible = true;
        zoomField.forceActiveFocus();
        zoomField.selectAll();
    }
    function endEdit() {
        zoomField.visible = false;
    }

    readonly property bool anyTip: fitButton.tipShown || actualButton.tipShown || outButton.tipShown || zoomButton.tipShown
                                   || inButton.tipShown || fullButton.tipShown || backgroundButton.tipShown
                                   || leftButton.tipShown || rightButton.tipShown || flipButton.tipShown
                                   || copyButton.tipShown || pathButton.tipShown || sendButton.tipShown || openButton.tipShown
                                   || folderButton.tipShown || trashButton.tipShown || cropButton.tipShown || markupButton.tipShown
    onAnyTipChanged: tipShown = anyTip

    GooseShadow {
        anchors.fill: panel
        radius: panel.radius
        level: 2
    }
    Rectangle {
        id: panel
        anchors.fill: parent
        implicitWidth: row.implicitWidth + 2 * Theme.s2 - Theme.s1
        implicitHeight: row.implicitHeight + 2 * Theme.s2 - Theme.s1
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
        anchors.centerIn: parent
        spacing: Theme.hairline * 2

        // Zoom and view
        ViewerButton {
            id: fitButton
            iconName: "maximize-2"
            label: "Fit to window"
            keys: Logic.KEYS.fit
            selected: bar.fitActive
            onClicked: bar.action("fit")
        }
        ViewerTextButton {
            id: actualButton
            text: "1:1"
            label: "Real size"
            keys: Logic.KEYS.actual
            selected: bar.actualActive
            onClicked: bar.action("actual")
        }
        ViewerButton {
            id: outButton
            iconName: "minus"
            label: "Zoom out"
            keys: Logic.KEYS.zoomOut
            onClicked: bar.action("zoomOut")
        }
        // Room for the widest label ("3200%", ZOOM_MAX 32) so it never elides to "10.." (owner, 2026-11-12).
        TextMetrics {
            id: zoomMetrics
            font: zoomButton.font
            text: "3200%"
        }
        Item {
            Layout.preferredWidth: Math.max(GooseMetrics.px(56), Math.ceil(zoomMetrics.advanceWidth) + GooseMetrics.px(16))
            Layout.preferredHeight: Theme.controlMd
            ViewerTextButton {
                id: zoomButton
                anchors.fill: parent
                leftPadding: GooseMetrics.px(6)
                rightPadding: GooseMetrics.px(6)
                visible: !zoomField.visible
                text: bar.zoomText
                label: "Zoom level, click to type a value"
                onClicked: bar.editZoom()
            }
            GooseTextField {
                id: zoomField
                anchors.fill: parent
                visible: false
                horizontalAlignment: Text.AlignHCenter
                Accessible.name: "Zoom in percent"
                onAccepted: {
                    bar.percentTyped(text);
                    bar.endEdit();
                }
                Keys.onEscapePressed: event => {
                    event.accepted = true;
                    bar.endEdit();
                }
                onActiveFocusChanged: if (!activeFocus && visible) bar.endEdit()
            }
        }
        ViewerButton {
            id: inButton
            iconName: "plus"
            label: "Zoom in"
            keys: Logic.KEYS.zoomIn
            onClicked: bar.action("zoomIn")
        }
        ViewerButton {
            id: fullButton
            iconName: bar.fullscreen ? "minimize-2" : "monitor"
            label: bar.fullscreen ? "Leave full screen" : "Full screen"
            keys: Logic.KEYS.fullscreen
            selected: bar.fullscreen
            onClicked: bar.action("fullscreen")
        }
        ViewerButton {
            id: backgroundButton
            iconName: bar.background === "light" ? "sun" : bar.background === "checker" ? "grid-2x2" : "moon"
            label: Logic.backgroundLabel(bar.background) + ", click for the next"
            keys: Logic.KEYS.background
            onClicked: bar.action("background")
        }

        GooseDivider { orientation: Qt.Vertical; Layout.fillHeight: false; Layout.alignment: Qt.AlignVCenter; Layout.preferredHeight: Theme.iconLg; Layout.leftMargin: Theme.s1; Layout.rightMargin: Theme.s1 }

        // Turn and flip: the view only in v1 (saving an edit is v2)
        ViewerButton {
            id: leftButton
            iconName: "rotate-ccw"
            label: "Rotate view left"
            keys: Logic.KEYS.rotateLeft
            onClicked: bar.action("rotateLeft")
        }
        ViewerButton {
            id: rightButton
            iconName: "rotate-cw"
            label: "Rotate view right"
            keys: Logic.KEYS.rotateRight
            onClicked: bar.action("rotateRight")
        }
        ViewerButton {
            id: flipButton
            iconName: "square-split-horizontal"
            label: "Flip view"
            keys: Logic.KEYS.flip
            onClicked: bar.action("flip")
        }

        GooseDivider { orientation: Qt.Vertical; Layout.fillHeight: false; Layout.alignment: Qt.AlignVCenter; Layout.preferredHeight: Theme.iconLg; Layout.leftMargin: Theme.s1; Layout.rightMargin: Theme.s1 }

        // The Edit screen
        ViewerButton {
            id: cropButton
            iconName: "square-dashed"
            label: "Crop"
            keys: Logic.KEYS.crop
            disabledReason: bar.editReason
            onClicked: bar.action("crop")
        }
        ViewerButton {
            id: markupButton
            iconName: "pencil"
            label: "Mark up"
            keys: Logic.KEYS.markup
            disabledReason: bar.editReason
            onClicked: bar.action("markup")
        }

        GooseDivider { orientation: Qt.Vertical; Layout.fillHeight: false; Layout.alignment: Qt.AlignVCenter; Layout.preferredHeight: Theme.iconLg; Layout.leftMargin: Theme.s1; Layout.rightMargin: Theme.s1 }

        ViewerButton {
            id: copyButton
            iconName: "copy"
            label: "Copy image"
            keys: Logic.KEYS.copyImage
            onClicked: bar.action("copyImage")
        }
        ViewerButton {
            id: pathButton
            iconName: "link"
            label: "Copy path"
            keys: Logic.KEYS.copyPath
            onClicked: bar.action("copyPath")
        }
        ViewerButton {
            id: sendButton
            iconName: "send-horizontal"
            label: "Send to"
            onClicked: bar.sendRequested(sendButton)
        }
        ViewerButton {
            id: openButton
            iconName: "external-link"
            label: "Open in another app"
            onClicked: bar.openInRequested(openButton)
        }

        GooseDivider { orientation: Qt.Vertical; Layout.fillHeight: false; Layout.alignment: Qt.AlignVCenter; Layout.preferredHeight: Theme.iconLg; Layout.leftMargin: Theme.s1; Layout.rightMargin: Theme.s1 }

        ViewerButton {
            id: folderButton
            iconName: "folder-open"
            label: "Show in folder"
            onClicked: bar.action("showInFolder")
        }
        ViewerButton {
            id: trashButton
            iconName: "trash"
            label: "Move to Trash"
            keys: Logic.KEYS.trash
            onClicked: bar.action("trash")
        }
    }
}
