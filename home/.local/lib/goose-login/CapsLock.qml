import QtQuick
import QtQml
import Quickshell.Io

// Caps Lock from the keyboard LEDs: /sys/class/leds/*::capslock/brightness, world-readable, so the
// lock reads it without a compositor protocol.
// - While `active` (a password field takes keys and someone is there) the LEDs are read about four
//   times a second (intervalMs).
// - They are listed again whenever polling starts and every relistMs while it runs: a keyboard
//   plugged in later (a new inputN) is read, and one unplugged is forgotten.
// - Caps Lock is on when any LED that is still listed and still readable is lit: `levels` only
//   holds the current list, and an LED that cannot be read any more is dropped, never kept lit.
// With enabled: false (previews, tests) nothing is read and `on` stays as it is.
QtObject {
    id: caps

    property bool enabled: true
    property bool active: true
    property int intervalMs: 250
    property int relistMs: 5000
    property string pattern: "/sys/class/leds/*::capslock/brightness"
    property var paths: []
    property var levels: ({})
    readonly property bool on: _on
    readonly property bool polling: enabled && active
    property bool _on: false

    function refresh() {
        for (let i = 0; i < readers.count; ++i) {
            const reader = readers.objectAt(i)
            if (reader)
                reader.reload()
        }
    }

    function relist() {
        if (enabled && !lister.running)
            lister.running = true
    }

    function _listed(list) {
        if (JSON.stringify(list) !== JSON.stringify(paths))
            paths = list
        const next = {}
        for (const path of list) {
            if (path in levels)
                next[path] = levels[path]
        }
        _store(next)
    }

    function _update(path, text) {
        if (!paths.includes(path))
            return
        const next = Object.assign({}, levels)
        next[path] = parseInt(String(text).trim(), 10) > 0
        _store(next)
    }

    function _forget(path) {
        if (!(path in levels))
            return
        const next = Object.assign({}, levels)
        delete next[path]
        _store(next)
    }

    function _store(next) {
        levels = next
        _on = Object.keys(next).some(key => next[key])
    }

    onPollingChanged: if (polling) relist()
    Component.onCompleted: relist()

    property Process lister: Process {
        // The shell expands the glob; only readable files are kept.
        command: ["sh", "-c", "for f in " + caps.pattern + "; do [ -r \"$f\" ] && printf '%s\\n' \"$f\"; done; exit 0"]
        stdout: StdioCollector {
            onStreamFinished: caps._listed(text.split("\n").filter(line => line.startsWith("/")))
        }
    }

    property Instantiator readers: Instantiator {
        model: caps.enabled ? caps.paths : []
        delegate: FileView {
            required property string modelData
            path: modelData
            printErrors: false
            onLoaded: caps._update(modelData, text())
            onLoadFailed: caps._forget(modelData)
        }
        onObjectAdded: (index, object) => object.reload()
    }

    property Timer poll: Timer {
        interval: caps.intervalMs
        repeat: true
        running: caps.polling && caps.paths.length > 0
        triggeredOnStart: true
        onTriggered: caps.refresh()
    }

    property Timer relister: Timer {
        interval: caps.relistMs
        repeat: true
        running: caps.polling
        onTriggered: caps.relist()
    }
}
