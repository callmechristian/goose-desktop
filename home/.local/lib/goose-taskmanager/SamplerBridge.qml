pragma ComponentBehavior: Bound
import QtQuick
import Quickshell.Io

// The link to sampler.py: one long-running Python process that prints a JSON line per tick and
// reads JSON command lines on stdin (see the protocol in sampler.py). Closing stdin ends it, so
// it dies with the app. The bridge never parses meaning, only lines: every well-formed object goes
// out through message(); TaskManager.receive() sanitises and acts on it.
//
// It is event driven, like AgentStatusModel: nothing polls while the process lives. When it exits
// it restarts after 1 s, then 3 s, then 10 s; after five failures in a row it stops trying and
// reports `failed` with the reason until retry() is called. Only a run that lasted stableMs (30 s)
// resets the count: a helper that dies right after its hello, every time, still gives up.
// Nothing starts in test mode, so a fixture feeds TaskManager.sample instead.
QtObject {
    id: bridge

    property bool enabled: true             // false stops the sampler (a hidden window sends pause instead)
    property bool testMode: false           // never start a process
    property string script: ""              // absolute path of sampler.py
    property var extraArguments: []         // e.g. ["--interval", "1000"]

    readonly property bool running: process.running
    property bool connected: false          // a hello has arrived on this process
    property bool failed: false             // gave up after maxFailures
    property string error: ""               // why, in words for a person
    property int failures: 0                // exits in a row, reset by a run that lasted stableMs
    property double startedAt: 0            // when the process last came up (ms)
    readonly property int stableMs: 30000
    readonly property int maxFailures: 5
    readonly property var backoff: [1000, 3000, 10000]

    signal message(var message)             // one parsed JSON object from stdout
    signal started()                        // the process is up: send the first view now
    signal lost()                           // it exited

    function send(command) {
        if (!process.running || !process.stdinEnabled)
            return false;
        try {
            process.write(JSON.stringify(command) + "\n");
            return true;
        } catch (e) {
            return false;
        }
    }

    // Try again after a failure (the error state's button): a fresh start.
    function retry() {
        failures = 0;
        failed = false;
        error = "";
        if (!bridge.testMode && bridge.enabled && !process.running)
            process.running = true;
    }

    function stop() {
        reconnect.stop();
        if (process.running)
            process.running = false;
    }

    function begin() {
        if (bridge.testMode || !bridge.enabled || bridge.failed || process.running)
            return;
        process.running = true;
    }

    onEnabledChanged: enabled ? begin() : stop()
    Component.onCompleted: begin()

    property Process process: Process {
        id: process
        command: ["/usr/bin/python3", "-I", bridge.script, "--stream"].concat(bridge.extraArguments)
        stdinEnabled: true
        stdout: SplitParser {
            onRead: data => {
                let value;
                try { value = JSON.parse(data); } catch (_) { return; }
                if (!value || typeof value !== "object" || Array.isArray(value))
                    return;
                if (value.t === "hello")
                    bridge.connected = true;
                bridge.message(value);
            }
        }
        // Diagnostics only; the sampler rate-limits them. Never shown raw.
        stderr: SplitParser { onRead: data => {} }
        onStarted: {
            bridge.startedAt = Date.now();
            bridge.started();
        }
        onExited: code => {
            bridge.connected = false;
            bridge.lost();
            if (!bridge.enabled || bridge.testMode)
                return;
            if (bridge.startedAt > 0 && Date.now() - bridge.startedAt >= bridge.stableMs)
                bridge.failures = 0;
            bridge.failures = Math.min(bridge.failures + 1, bridge.maxFailures);
            if (bridge.failures >= bridge.maxFailures) {
                bridge.failed = true;
                bridge.error = "The activity helper stopped" + (code ? " (exit code " + code + ")" : "")
                               + " and didn't come back.";
            } else {
                reconnect.restart();
            }
        }
    }

    property Timer reconnect: Timer {
        id: reconnect
        interval: bridge.backoff[Math.max(0, Math.min(bridge.failures - 1, bridge.backoff.length - 1))]
        repeat: false
        onTriggered: bridge.begin()
    }
}
