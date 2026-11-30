import QtQuick
import QtQuick.Window
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import Quickshell.Io
import "GooseStyle.js" as Goose

ShellRoot {
    id: root
    readonly property string outputName: Quickshell.env("MOUSE_RELEASE_OUTPUT") || ""
    readonly property string sourceAddress: Quickshell.env("MOUSE_RELEASE_SOURCE") || ""
    readonly property var targetScreen: Quickshell.screens.find(screen => screen.name === outputName) || null
    property bool acquired: false
    property bool cursorAcquired: false
    property bool handedOff: false
    property bool releaseVerified: false
    property bool showControls: true
    property bool returnRequested: false

    Component.onCompleted: {
        if (!targetScreen)
            Qt.quit();
    }
    onTargetScreenChanged: {
        if (!targetScreen)
            Qt.quit();
    }

    // A failed initial focus must never leave an exclusive overlay behind.
    Timer {
        id: startupTimeout
        interval: 1500
        running: true
        repeat: false
        onTriggered: Qt.quit()
    }

    Process {
        id: releaseState
        command: ["hyprctl", "repl", 'desktop_mouse_escape.status("' + root.sourceAddress + '")']
        running: /^0x[0-9a-fA-F]+$/.test(root.sourceAddress)
        stdout: StdioCollector {
            onStreamFinished: {
                if (text.trim() !== "RELEASED") {
                    Qt.quit();
                    return;
                }
                root.releaseVerified = true;
                if (root.acquired && !content.windowActive)
                    content.hideControls();
                else
                    Qt.callLater(content.finishHandoff);
            }
        }
    }

    function returnToSource() {
        if (returnRequested)
            return;
        returnRequested = true;
        Hyprland.dispatch("(function() desktop_mouse_escape.resume(); return hl.dsp.no_op() end)()");
    }

    Timer {
        interval: 1500
        running: root.returnRequested
        onTriggered: Qt.quit()
    }

    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (event.name === "custom" && (event.data === "goose-mouse-release-resumed"
                    || event.data === "goose-mouse-release-cancelled"))
                Qt.quit();
        }
    }

    IpcHandler {
        target: "mouseRelease"
        function state(): string {
            return JSON.stringify({output: root.outputName, acquired: root.acquired,
                cursorAcquired: root.cursorAcquired, handedOff: root.handedOff, active: content.windowActive,
                releaseVerified: root.releaseVerified, showControls: root.showControls,
                focusMode: panel.WlrLayershell.keyboardFocus});
        }
        function close(): void { root.returnToSource(); }
    }

    PanelWindow {
        id: panel
        screen: root.targetScreen
        visible: root.targetScreen !== null
        implicitWidth: 320
        implicitHeight: 108
        color: "transparent"
        exclusiveZone: 0
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "desktop-mouse-release"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
        mask: Region {
            width: root.showControls ? panel.width : 0
            height: root.showControls ? panel.height : 0
        }

        Rectangle {
            id: content
            anchors.fill: parent
            radius: Goose.radius
            color: Goose.surface
            border { color: Goose.border; width: 1 }
            focus: true
            visible: root.showControls
            readonly property bool windowActive: Window.active

            function hideControls() {
                panel.WlrLayershell.keyboardFocus = WlrKeyboardFocus.None;
                root.showControls = false;
                if (root.releaseVerified)
                    startupTimeout.stop();
            }

            function finishHandoff() {
                if (!windowActive || !root.releaseVerified || !root.acquired || root.handedOff)
                    return;
                root.cursorAcquired = pointerArea.containsMouse;
                panel.WlrLayershell.keyboardFocus = WlrKeyboardFocus.OnDemand;
                root.handedOff = true;
                startupTimeout.stop();
            }

            function observeFocus() {
                if (windowActive && !root.acquired) {
                    root.acquired = true;
                    // Native release already blocks the game's pointer focus.
                    // Keep the cursor in place while restoring desktop focus.
                    Qt.callLater(finishHandoff);
                } else if (!windowActive && root.acquired) {
                    // Keep native isolation while desktop apps are used. The
                    // hidden controller neither intercepts clicks nor owns keys.
                    hideControls();
                }
            }
            onWindowActiveChanged: observeFocus()
            Component.onCompleted: observeFocus()
            Keys.onPressed: event => {
                if (event.key === Qt.Key_Escape || event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                    root.returnToSource();
                event.accepted = true;
            }

            MouseArea {
                id: pointerArea
                anchors.fill: parent
                acceptedButtons: Qt.NoButton
                hoverEnabled: true
                cursorShape: Qt.ArrowCursor
                onEntered: root.cursorAcquired = true
            }

            Row {
                anchors { top: parent.top; topMargin: 14; horizontalCenter: parent.horizontalCenter }
                spacing: 8
                Rectangle {
                    width: 8; height: 8; radius: 4
                    anchors.verticalCenter: parent.verticalCenter
                    color: Goose.accent
                }
                Text {
                    text: "Mouse released"
                    color: Goose.text
                    font { family: Goose.font; pixelSize: 17; weight: Font.DemiBold }
                }
            }
            Rectangle {
                anchors { bottom: parent.bottom; bottomMargin: 12; horizontalCenter: parent.horizontalCenter }
                width: 270
                height: 34
                radius: Goose.controlRadius
                color: button.containsMouse ? Goose.pressed : Goose.raised
                border { width: 1; color: button.containsMouse ? Goose.focus : Goose.border }
                Text {
                    anchors.centerIn: parent
                    text: "Resume · Esc"
                    color: Goose.text
                    font { family: Goose.font; pixelSize: 14 }
                }
                MouseArea {
                    id: button
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.returnToSource()
                }
            }
        }
    }
}
