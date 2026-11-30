pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell.Networking
import Quickshell.Services.Pipewire
import Quickshell.Services.UPower
import "goose-style"

// Network, audio output, battery and keep-awake: read-only indicators that
// open the matching tool. Icons rest muted; unavailable states dim further.
RowLayout {
    id: status
    spacing: Theme.s1
    signal launch(list<string> command)
    // One shared model in shell.qml serves all monitor panels.
    property var powerState: null
    readonly property bool keepAwake: powerState !== null && powerState.available && powerState.keepAwake

    // Track only the output device; no capture streams or volume writes.
    readonly property PwNode sink: Pipewire.defaultAudioSink
    readonly property bool audioReady: Pipewire.ready && sink !== null && sink.ready && sink.audio !== null
    readonly property int volumePercent: audioReady ? Math.round(sink.audio.volume * 100) : 0
    readonly property UPowerDevice battery: UPower.displayDevice
    readonly property bool hasBattery: battery !== null && battery.ready && battery.isLaptopBattery && battery.isPresent
    readonly property int batteryPercent: hasBattery ? Math.round(battery.percentage * 100) : 0
    readonly property string batteryEstimate: {
        if (!hasBattery)
            return "";
        let seconds = 0;
        let suffix = "";
        if (battery.state === UPowerDeviceState.Discharging) {
            seconds = battery.timeToEmpty;
            suffix = " remaining (estimate)";
        } else if (battery.state === UPowerDeviceState.Charging) {
            seconds = battery.timeToFull;
            suffix = " until full (estimate)";
        }
        if (!Number.isFinite(seconds) || seconds <= 0)
            return "";
        const minutes = Math.max(1, Math.round(seconds / 60));
        return " · " + (minutes >= 60 ? Math.floor(minutes / 60) + "h " : "") + (minutes % 60) + "m" + suffix;
    }
    readonly property var devices: Networking.devices.values
    readonly property var connectedDevices: devices.filter(device => device.connected)
    readonly property bool networkConnecting: devices.some(device => device.state === ConnectionState.Connecting)
    readonly property bool knownConnectivity: Networking.canCheckConnectivity && Networking.connectivityCheckEnabled

    readonly property string networkLabel: {
        if (Networking.backend === NetworkBackendType.None)
            return "Network unavailable";
        if (connectedDevices.length === 0)
            return networkConnecting ? "Connecting" : (devices.length > 0 ? "Offline" : "No network devices");
        if (knownConnectivity && Networking.connectivity === NetworkConnectivity.Portal)
            return "Sign in";
        if (knownConnectivity && Networking.connectivity === NetworkConnectivity.Limited)
            return "Limited";
        if (connectedDevices.some(device => device.type === DeviceType.Wired))
            return "Ethernet";
        if (connectedDevices.some(device => device.type === DeviceType.Wifi))
            return "Wi-Fi";
        return "Network";
    }
    readonly property string networkHint: {
        if (Networking.backend === NetworkBackendType.None)
            return "Network status unavailable · Open network settings";
        if (connectedDevices.length === 0)
            return (networkConnecting ? "Network connecting" : (devices.length > 0 ? "No connected network" : "Waiting for network devices")) + " · Open network settings";
        let connection = connectedDevices.map(device => device.name).join(", ");
        let detail = "Connected";
        if (knownConnectivity) {
            switch (Networking.connectivity) {
            case NetworkConnectivity.Portal: detail = "Sign-in required"; break;
            case NetworkConnectivity.Limited: detail = "Limited connectivity"; break;
            case NetworkConnectivity.Full: detail = "Internet available"; break;
            case NetworkConnectivity.None: detail = "No internet connectivity"; break;
            }
        }
        return detail + " · " + connection + " · Open network settings";
    }

    PwObjectTracker { objects: [status.sink] }

    PanelButton {
        iconName: status.connectedDevices.length === 0 ? "wifi-off"
            : status.connectedDevices.some(device => device.type === DeviceType.Wired) ? "ethernet-port" : "wifi"
        dimmed: status.connectedDevices.length === 0
        hint: status.networkHint
        onClicked: status.launch(["foot", "-e", "nmtui"])
    }
    PanelButton {
        iconName: status.audioReady && status.sink.audio.muted ? "volume-x" : "volume-2"
        dimmed: !status.audioReady
        hint: status.audioReady
            ? (status.sink.description || status.sink.name) + " · " + (status.sink.audio.muted ? "Muted" : status.volumePercent + "%") + " · Open audio settings"
            : "Audio output unavailable or loading · Open audio settings"
        onClicked: status.launch(["pavucontrol"])
    }
    PanelButton {
        id: batteryIndicator
        readonly property bool low: status.hasBattery && UPower.onBattery && status.batteryPercent <= 15
        tone: low ? "danger" : ""
        iconName: !UPower.onBattery
            ? (status.hasBattery && status.battery.state === UPowerDeviceState.FullyCharged ? "battery-full" : "battery-charging")
            : status.batteryPercent <= 15 ? "battery-low" : status.batteryPercent <= 60 ? "battery-medium" : "battery-full"
        hint: (status.hasBattery
            ? "Battery " + status.batteryPercent + "% · " + UPowerDeviceState.toString(status.battery.state) + (UPower.onBattery ? " · On battery" : " · External power") + status.batteryEstimate
            : "Battery status unavailable") + " · Open power controls"
        onClicked: status.launch(["/home/xhr1s/.local/bin/desktop-power", "--notify-errors", "menu"])
    }
    PanelButton {
        visible: status.keepAwake
        iconName: "coffee"
        selected: true
        hint: "Keep awake is on · Idle and lid sleep prevented until off or logout · Manual sleep and critical battery actions still apply · Click for power controls"
        onClicked: status.launch(["/home/xhr1s/.local/bin/desktop-power", "--notify-errors", "menu"])
    }
}
