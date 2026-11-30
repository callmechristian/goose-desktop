pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import "GooseStyle.js" as Goose

// The desktop wallpaper: one background-layer window per connected output.
// WallpaperController holds the shared state; WallpaperOutput decides, per
// output, what to show and whether it animates.
ShellRoot {
    WallpaperController {
        id: wallpaperController
        outputs: backgrounds.instances.map(function(window) { return window.output; })
    }

    Variants {
        id: backgrounds
        model: Quickshell.screens
        PanelWindow {
            id: background
            required property var modelData
            readonly property alias output: wallpaperOutput

            screen: modelData
            anchors { top: true; bottom: true; left: true; right: true }
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Background
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            WlrLayershell.namespace: "xhr1s-wallpaper"
            mask: Region {
                width: wallpaperOutput.inputEnabled ? background.width : 0
                height: wallpaperOutput.inputEnabled ? background.height : 0
            }
            color: Goose.background

            WallpaperOutput {
                id: wallpaperOutput
                anchors.fill: parent
                controller: wallpaperController
                outputName: background.modelData.name
                hyprlandMonitor: Hyprland.monitorFor(background.modelData)
            }
        }
    }
}
