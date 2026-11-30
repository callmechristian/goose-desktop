import QtQuick
import Quickshell
import Quickshell.Io

// The viewer's door to goose-view, the helper that does the file work: list, info, copy, trash,
// rename, show-in-folder, apps and open-with. GOOSE_VIEW_HELPER names another program (checks use a
// fake one); otherwise $HOME/.local/bin/goose-view. Every call runs `<program> helper <args...>` once,
// off the UI thread, and answers through its callback with {code, data, error} (see HelperJob).
//     helper.run(["info", path], reply => { if (reply.code === 0) use(reply.data) })
// A call that can take long (a send to a chat: up to 3 minutes) says so with a third argument, its own limit in ms; it
// runs beside every other call (each is its own process) and is stopped, and answered, when the limit passes.
//     helper.run(["gaggle-send", id, path], reply => ..., 200000)
// The word `helper` is not optional: without it goose-view takes `list /a/b.gif --sort date` for files to
// OPEN, which opened the photo again, which listed it again, without end (2026-11-12).
// A circuit breaker on top: more than `burst` calls inside `windowMs` are refused (code 1) instead of run,
// so a loop somewhere can never fork processes at the rate of the loop.
Scope {
    id: helper

    readonly property string program: Quickshell.env("GOOSE_VIEW_HELPER") || (Quickshell.env("HOME") + "/.local/bin/goose-view")
    property int running: 0     // calls in flight (status, for checks)
    property int served: 0      // calls answered
    property int tripped: 0     // calls refused by the breaker
    property int burst: 30
    property int windowMs: 1000
    property var recent: []     // start times (ms) of the calls inside the window

    Component {
        id: jobFactory
        HelperJob {}
    }

    function run(args, callback, limitMs) {
        const now = Date.now();
        const fresh = recent.filter(at => now - at < windowMs);
        if (fresh.length >= burst) {
            recent = fresh;
            ++tripped;
            if (callback)
                callback({code: 1, data: null, error: "too many helper calls"});
            return;
        }
        fresh.push(now);
        recent = fresh;
        ++running;
        const job = jobFactory.createObject(helper, {
            command: [program, "helper"].concat(args),
            limitMs: limitMs > 0 ? limitMs : 0,
            done: reply => {
                helper.running = Math.max(0, helper.running - 1);
                ++helper.served;
                if (callback)
                    callback(reply);
            },
            running: true
        });
        if (!job) {
            running = Math.max(0, running - 1);
            if (callback)
                callback({code: 127, data: null, error: "could not start the helper"});
        }
    }
}
