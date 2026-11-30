//@ pragma AppId goose-present-overlay
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import "style"
import "Ink.js" as Ink

// The presenting overlay: drawing on screen (pen, highlighter, arrows, rectangles, eraser), the laser pointer,
// the spotlight and shortcut keys on screen. A Quickshell instance of its own, started and steered by
// desktop-present-overlay (`quickshell ipc --pid PID call presentOverlay ...`), so a restart of the desktop shell
// never takes a talk's drawing with it. Its keys come from Hyprland (presenter-ink.lua, presenter-keys.lua).
//
// Two layer surfaces on the Overlay layer of one screen (OverlayController picks it):
// - goose-present-ink, the whole screen, while drawing: the strokes, the spotlight, the laser and the toolbar.
//   The draw tools take the pointer (no input mask); the laser and the spotlight let clicks and scrolling
//   through to the slides, keeping only the toolbar clickable. It never takes the keyboard, so a clicker's
//   keys still turn the slides. Order 1 puts it under other overlays (menus, the volume display).
// - goose-present-keys, a strip at the bottom, while keys show: the shortcut chips, fully click-through.
// Neither hides from screen sharing: the projector's mirror and recordings must show them.
//
// GOOSE_PRESENT_OVERLAY_TEST=1 (offscreen checks): plain windows instead of layer surfaces, no compositor and
// no global shortcuts; the IPC target and the status file work as they do for real.
ShellRoot {
    id: root

    readonly property bool testMode: Quickshell.env("GOOSE_PRESENT_OVERLAY_TEST") === "1"

    function shortcutText(name: string): string {
        const tool = Ink.tool(name);
        if (tool)
            return tool.label;
        const color = Ink.color(name);
        if (color)
            return color.label + " ink";
        return ({undo: "Undo the last change to the drawing", clear: "Clear the drawing", off: "Stop drawing",
                 bigger: "Thicker ink or a bigger spotlight", smaller: "Thinner ink or a smaller spotlight"})[name] || name;
    }

    OverlayController {
        id: overlay
        testMode: root.testMode
    }

    IpcHandler {
        target: "presentOverlay"
        function ink(action: string): string { return overlay.apply("ink", action); }
        function tool(name: string): string { return overlay.apply("tool", name); }
        function color(name: string): string { return overlay.apply("color", name); }
        function undo(): string { return overlay.apply("undo", ""); }
        function clear(): string { return overlay.apply("clear", ""); }
        function keys(action: string): string { return overlay.apply("keys", action); }
        function spotlight(action: string): string { return overlay.apply("spotlight", action); }
        function size(step: string): string { return overlay.apply("size", step); }
        function prefs(tool: string, color: string): string { return overlay.restore(tool, color); }
        function status(): string { return JSON.stringify(overlay.statusObject()); }
        // Everything off and the compositor told so; the helper then ends this process (SIGKILL by pid).
        function quit(): string { return overlay.apply("quit", ""); }
    }

    // The goose-ink submap's keys (presenter-ink.lua) and goose-keys:toggle.
    Instantiator {
        active: !root.testMode
        model: Ink.SHORTCUTS
        delegate: GlobalShortcut {
            required property string modelData
            appid: "goose-ink"
            name: modelData
            description: root.shortcutText(modelData)
            onPressed: overlay.shortcut(modelData)
        }
    }
    Instantiator {
        active: !root.testMode
        model: ["toggle"]
        delegate: GlobalShortcut {
            appid: "goose-keys"
            name: "toggle"
            description: "Show shortcut keys on screen"
            onPressed: overlay.apply("keys", "toggle")
        }
    }

    // The layer surfaces (OverlayPanels.qml): made here, outside test mode, because Quickshell refuses a
    // PanelWindow where there is no layer shell, even one it never shows.
    property var panels: null
    Component.onCompleted: {
        if (testMode)
            return;
        const component = Qt.createComponent("OverlayPanels.qml");
        if (component.status === Component.Ready)
            panels = component.createObject(root, {controller: overlay});
        else
            console.error("goose-present-overlay: " + component.errorString());
    }

    // Offscreen checks: the same scene and chips in one plain window the size of a laptop panel.
    LazyLoader {
        active: root.testMode
        FloatingWindow {
            implicitWidth: 1280
            implicitHeight: 800
            color: Theme.bg
            visible: true
            OverlayScene {
                objectName: "overlayScene"
                anchors.fill: parent
                visible: overlay.ink
                controller: overlay
            }
            KeyChips {
                id: testChips
                objectName: "keyChips"
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                height: implicitHeight
                visible: overlay.keys
            }
            Connections {
                target: overlay
                function onKeyPressed(combo) { testChips.add(combo); }
            }
        }
    }
}
