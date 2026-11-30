import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

// Test host for outputs_check.py: the production WallpaperController and two
// WallpaperOutputs (eDP-1 and HDMI-A-1) in plain windows, so the real
// selection, visibility, scheduling and rendering run under a private X server
// against a scripted Hyprland. Copied beside the production QML as shell.qml.
// It stands in for the production shell.qml, whose layer-shell PanelWindow
// cannot run on X11: that wiring (Variants over screens, Hyprland.monitorFor,
// the `output` alias) is only compile-checked.
ShellRoot {
    id: root
    readonly property string fixtureDir: Quickshell.env("WALLPAPER_FIXTURE_DIR")

    WallpaperController {
        id: wallpaperController
        outputs: [laptop, external]
        configDir: root.fixtureDir
        motionModeFile: root.fixtureDir + "/motion-mode"
        runtimeCommand: ["/usr/bin/python3", root.fixtureDir + "/fake_runtime.py", root.fixtureDir + "/runtime.json"]
        cursorCommand: ["/usr/bin/true"]
        reduceMotion: false
    }

    // Window sizes match the scripted monitors (outputs_check.py).
    FloatingWindow {
        implicitWidth: 1920
        implicitHeight: 1080
        color: "black"
        WallpaperOutput {
            id: laptop
            anchors.fill: parent
            controller: wallpaperController
            outputName: "eDP-1"
        }
    }
    FloatingWindow {
        implicitWidth: 2560
        implicitHeight: 1440
        color: "black"
        WallpaperOutput {
            id: external
            anchors.fill: parent
            controller: wallpaperController
            outputName: "HDMI-A-1"
        }
    }

    IpcHandler {
        target: "fixture"
        function grab(output: string, path: string): string {
            var item = output === "eDP-1" ? laptop : output === "HDMI-A-1" ? external : null;
            if (!item) return "unknown output";
            item.grabToImage(function(result) {
                result.saveToFile(path);
                console.log("GRABBED " + path);
            });
            return "started";
        }
        // The controller's Hyprland snapshot, for failure details.
        function snapshot(): string {
            return JSON.stringify(wallpaperController.hypr);
        }
        // Quickshell's own workspace objects, to see placeholder IDs (-1).
        function workspaces(): string {
            return JSON.stringify(Hyprland.workspaces.values.map(function(workspace) {
                return [workspace.id, workspace.name];
            }));
        }
        // Every ASCII scene under an output, to catch stale or duplicate scenes.
        function scenes(output: string): string {
            var item = output === "eDP-1" ? laptop : output === "HDMI-A-1" ? external : null;
            var found = [];
            function walk(node, depth) {
                if (!node || depth > 12) return;
                if (node.gridStatus !== undefined && node.frameData !== undefined)
                    found.push({ scene: node.animation ? node.animation.id || node.animation.kind : "",
                        visible: node.visible, live: node.live, timeMs: node.timeMs,
                        frameTimeMs: node.frameTimeMs, width: node.width, height: node.height,
                        cells: node.nativeDrawnCells, frames: node.renderedFrames });
                var children = node.children || [];
                for (var i = 0; i < children.length; ++i) walk(children[i], depth + 1);
            }
            walk(item, 0);
            return JSON.stringify(found);
        }
    }
}
