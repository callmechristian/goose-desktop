import QtQuick
import QtQuick.Window
import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import Quickshell.Hyprland
ShellRoot {
    id: root
    property bool masked: true
    property var events: []
    Connections {
        target: Hyprland
        function onRawEvent(event) { root.events.push(event.name + '>>' + event.data); }
    }
    IpcHandler {
        target: "fixture"
        function state(): string { return JSON.stringify({active: content.Window.active, mode: panel.WlrLayershell.keyboardFocus, masked: root.masked, events: root.events}); }
        function close(): void { Qt.quit(); }
        function hide(): void { panel.WlrLayershell.keyboardFocus = WlrKeyboardFocus.None; root.masked=false; }
        function exclusive(): void { panel.WlrLayershell.keyboardFocus = WlrKeyboardFocus.Exclusive; }
        function none(): void { panel.WlrLayershell.keyboardFocus = WlrKeyboardFocus.None; }
    }
    PanelWindow {
        id: panel
        screen: Quickshell.screens.find(screen => screen.name === "fixture-headless")
        visible: true
        implicitWidth: 320
        implicitHeight: 108
        color: "transparent"
        exclusiveZone: 0
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: Quickshell.env("FIXTURE_NAMESPACE") || "desktop-mouse-release"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: Quickshell.env("FIXTURE_FOCUS") === "none" ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive
        mask: Region { width: root.masked ? panel.width : 0; height: root.masked ? panel.height : 0 }
        Rectangle { id: content; anchors.fill: parent; color: "#80307090"; focus: true }
    }
}
