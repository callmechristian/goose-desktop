import QtQuick
import Quickshell
import Quickshell.Wayland
ShellRoot {
    Variants {
        model: Quickshell.screens
        PanelWindow {
            required property var modelData
            screen: modelData
            anchors { top: true; bottom: true; left: true; right: true }
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Background
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            WlrLayershell.namespace: "xhr1s-wallpaper-preview"
            mask: Region {}
            color: "#070b19"
            Image {
                anchors.fill: parent
                source: "file:///home/xhr1s/desktop-staging/backgrounds/assets/dark-aurora.svg"
                sourceSize.width: 2560
                sourceSize.height: 1440
                fillMode: Image.PreserveAspectCrop
            }
        }
    }
}
