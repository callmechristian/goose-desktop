import QtQuick
import Quickshell
import Quickshell.Io

// One run of the helper (goose-view): its stdout is one JSON object. `done` is called once, with
// {code, data, error}: code 0 ok, 2 refused or not found (the message in error), 1 an error, 127 the
// helper could not be started. `data` is null when stdout was not JSON. Helper.qml makes these.
// `limitMs` (0: none) ends a run that has not finished by then: the process is stopped and the answer is code 1,
// "That took too long." The quick calls have none (goose-view bounds them); a send to a chat gets its own, long one.
Scope {
    id: job

    property var done: null
    property alias command: proc.command
    property alias running: proc.running
    property bool launched: false
    property bool exitSeen: false
    property bool outSeen: false
    property bool errSeen: false
    property bool finished: false
    property int code: -1
    property int limitMs: 0
    property bool timedOut: false

    Process {
        id: proc
        stdout: StdioCollector {
            id: out
            onStreamFinished: {
                job.outSeen = true;
                job.settle();
            }
        }
        stderr: StdioCollector {
            id: err
            onStreamFinished: {
                job.errSeen = true;
                job.settle();
            }
        }
        onStarted: job.launched = true
        onExited: exitCode => {
            job.code = exitCode;
            job.exitSeen = true;
            job.settle();
        }
        // A command that never starts (no helper installed) neither exits nor finishes its streams.
        onRunningChanged: {
            if (!running && !job.launched) {
                job.code = 127;
                job.finish();
            }
        }
    }
    // A start that fails without a word must still be answered.
    Timer {
        interval: 4000
        running: true
        onTriggered: {
            if (!job.launched && !job.finished) {
                job.code = 127;
                job.finish();
            }
        }
    }

    // A run that outlives its limit is stopped and answered, so a send that hangs is never waited for forever.
    Timer {
        interval: Math.max(1, job.limitMs)
        running: job.limitMs > 0 && job.launched && !job.finished
        onTriggered: {
            job.timedOut = true;
            proc.signal(15);
            job.code = 1;
            job.finish();
        }
    }

    function settle() {
        if (exitSeen && outSeen && errSeen)
            finish();
    }
    function finish() {
        if (finished)
            return;
        finished = true;
        let data = null;
        try {
            data = JSON.parse(out.text);
        } catch (error) {
            data = null;
        }
        const callback = done;
        done = null;
        if (callback)
            callback({code: code, data: timedOut ? null : data,
                      error: timedOut ? "That took too long." : String(err.text || "").trim()});
        job.destroy();
    }
}
