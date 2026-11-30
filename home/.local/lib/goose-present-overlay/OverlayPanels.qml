import QtQuick
import Quickshell
import Quickshell.Wayland
import "style"

// The presenting overlay's two layer surfaces, on the controller's screen (shell.qml explains them). A file of
// its own, created by shell.qml outside test mode: Quickshell refuses a PanelWindow wherever there is no layer
// shell (offscreen checks), even one it never shows.
Scope {
    id: panels

    required property var controller

    PanelWindow {
        id: inkWindow
        screen: panels.controller.screen
        visible: panels.controller.ink && panels.controller.screen !== null
        anchors { top: true; bottom: true; left: true; right: true }
        exclusionMode: ExclusionMode.Ignore
        color: "transparent"
        WlrLayershell.namespace: "goose-present-ink"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        // Drawing: the whole surface takes the pointer. Laser and spotlight: only the toolbar does.
        mask: panels.controller.drawing ? null : toolbarRegion

        Region {
            id: toolbarRegion
            x: scene.toolbarRect.x
            y: scene.toolbarRect.y
            width: scene.toolbarRect.width
            height: scene.toolbarRect.height
        }
        OverlayScene {
            id: scene
            anchors.fill: parent
            controller: panels.controller
        }
    }

    PanelWindow {
        id: keysWindow
        screen: panels.controller.screen
        visible: panels.controller.keys && panels.controller.screen !== null
        anchors { left: true; right: true; bottom: true }
        // The chips' bottom edge sits above the dock.
        margins.bottom: Math.max(0, GooseMetrics.px(96) - chips.bottomRoom)
        implicitHeight: chips.implicitHeight
        exclusionMode: ExclusionMode.Ignore
        color: "transparent"
        WlrLayershell.namespace: "goose-present-keys"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        mask: Region {}
        onVisibleChanged: if (!visible) chips.clear()

        KeyChips {
            id: chips
            anchors.fill: parent
        }
        Connections {
            target: panels.controller
            function onKeyPressed(combo) { chips.add(combo); }
        }
    }
}
