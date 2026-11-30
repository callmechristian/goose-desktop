import QtQuick
import Quickshell.Io

// The power menu's actions on the lock screen:
//   "sleep" systemctl suspend · "restart" systemctl reboot · "poweroff" systemctl poweroff
// One action at a time; a refusal (an inhibitor, another session) is reported with
// failed(message), which the view shows on its message line. dryRun (previews) runs nothing.
QtObject {
    id: power

    property bool dryRun: false
    property string systemctl: "/usr/bin/systemctl"
    readonly property bool busy: _step.length > 0
    property string _action: ""
    property string _step: ""                   // "act" while an action runs
    property int _code: -1                      // the step's exit status (-1: it did not start)

    signal requested(string action)
    signal failed(string message)

    readonly property var names: ({sleep: "Sleep", restart: "Restart", poweroff: "Shut down"})

    // Returns true when the action was started (or, with dryRun, accepted).
    function run(action) {
        if (!(action in names) || busy)
            return false
        requested(action)
        if (dryRun)
            return true
        _action = action
        _start("act", [systemctl, action === "sleep" ? "suspend" : action === "restart" ? "reboot" : "poweroff"])
        return true
    }

    function _start(step, command) {
        _step = step
        _code = -1
        worker.command = command
        worker.running = true
    }

    function _done(message) {
        _step = ""
        if (message.length > 0)
            failed(message)
    }

    function _exited(code) {
        _done(code === 0 ? "" : names[_action] + " is currently unavailable.")
    }

    // exited() comes before running goes false; a program that cannot start only goes not running.
    property Process worker: Process {
        onExited: (code, status) => power._code = code
        onRunningChanged: if (!running && power._step.length > 0) power._exited(power._code)
    }
}
