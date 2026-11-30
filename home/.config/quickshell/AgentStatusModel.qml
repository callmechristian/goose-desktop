pragma ComponentBehavior: Bound
import QtQuick
import Quickshell.Io

// One shared, event-driven GoOSe status feed for all dock panels. The service
// pushes a compact frame only when the summary changes (`watch`); nothing polls
// while connected. Reconnect attempts run only after the bridge has exited.
QtObject {
    id: model
    // idle | working | attention | offline | unknown (connected, no status feed)
    property string state: "unknown"
    property string detail: ""
    property int working: 0
    property int attention: 0
    property bool connected: false
    property int failures: 0

    property IpcHandler inspection: IpcHandler {
        target: "desktopAgent"
        function status(): string {
            return JSON.stringify({state: model.state, detail: model.detail, working: model.working,
                attention: model.attention, connected: model.connected, watching: model.watcher.running});
        }
    }

    function clean(value, limit): string {
        return String(value || "").replace(/[\u0000-\u001f\u007f-\u009f‪-‮⁦-⁩]/g, "").slice(0, limit);
    }
    function receive(line): void {
        let value;
        try { value = JSON.parse(line); } catch (_) { return; }
        if (!value || typeof value !== "object") return;
        if (value.id === 1) {
            connected = true;
            failures = 0;
            // A service without `watch` (not yet restarted) stays neutral.
            if (value.error !== undefined) state = "unknown";
            return;
        }
        if (value.event !== "status" || !value.data || typeof value.data !== "object") return;
        const data = value.data;
        connected = true;
        failures = 0;
        state = ["idle", "working", "attention"].includes(data.state) ? data.state : "unknown";
        detail = clean(data.detail, 160);
        working = Math.max(0, Number(data.working) || 0);
        attention = Math.max(0, Number(data.attention) || 0);
    }
    function disconnected(): void {
        connected = false;
        failures = Math.min(failures + 1, 10);
        state = "offline";
        detail = "";
        working = 0;
        attention = 0;
    }

    property Process watcher: Process {
        command: ["/home/xhr1s/.local/bin/goose-agentctl", "bridge"]
        running: true
        stdinEnabled: true
        onStarted: write('{"id":1,"method":"watch","params":{}}\n')
        stdout: SplitParser { onRead: data => model.receive(data) }
        stderr: SplitParser { onRead: data => {} }
        onExited: model.disconnected()
    }
    property Timer reconnect: Timer {
        // Quick retries after a restart, then back off while the service stays down.
        interval: model.failures <= 3 ? 3000 : 30000
        repeat: true
        running: !model.watcher.running
        onTriggered: model.watcher.running = true
    }
}
