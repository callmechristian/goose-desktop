pragma ComponentBehavior: Bound
import QtQuick
import Quickshell.Io
import Quickshell.Services.UPower

QtObject {
    id: model
    property bool available: false
    property bool keepAwake: false
    property string state: "unavailable"

    // Read-only inspection of the running panel; no screen capture or actions.
    property IpcHandler inspection: IpcHandler {
        target: "desktopPower"
        function status(): string {
            const battery = UPower.displayDevice;
            return JSON.stringify({available: model.available, keep_awake: model.keepAwake,
                state: model.state, battery_ready: battery !== null && battery.ready,
                battery_present: battery !== null && battery.isPresent,
                battery_percent: battery !== null && battery.ready ? Math.round(battery.percentage * 100) : null,
                on_battery: UPower.onBattery});
        }
    }

    function receive(line): void {
        try {
            const value = JSON.parse(line);
            if (typeof value.available !== "boolean" || typeof value.keep_awake !== "boolean" || typeof value.state !== "string")
                throw new Error("Invalid status");
            available = value.available;
            keepAwake = available && value.keep_awake;
            state = value.state;
        } catch (_) {
            available = false;
            keepAwake = false;
            state = "unavailable";
        }
    }

    property Process watcher: Process {
        command: ["/home/xhr1s/.local/bin/desktop-power", "watch"]
        running: true
        stdout: SplitParser { onRead: data => model.receive(data) }
        stderr: SplitParser { onRead: data => {} }
        onExited: model.receive('{}')
    }
    property Timer reconnect: Timer {
        interval: 5000
        repeat: true
        running: !model.watcher.running
        onTriggered: model.watcher.running = true
    }
}
