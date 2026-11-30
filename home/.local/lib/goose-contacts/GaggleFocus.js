.pragma library
.import "NotifyFocus.js" as Focus

// Bringing Messenger's main window forward after the Message button (phase 11), the way goose-notify does for a click on a card
// (notify.qml bringForward / focusApp / watchFocus / focusWindow). The window choice and the Hyprland calls are Focus.js's own,
// reused by import. What is here is only the decision: look now, else watch every Focus.WATCH_STEP_MS for up to `watchMs`
// (the window maps when the app shows it, or when a started app comes up), and a newer click replaces the watch.
//
// create(env) returns the focuser. `env` is everything it touches, so a test can stand in for all of it:
//   windows()        the toplevels to choose from (Quickshell HyprlandToplevels or objects shaped like them)
//   refresh()        fetch the window details again
//   act(window, kind) kind is Focus.action(window): "focus" or "restore"
//   now()            milliseconds
//   schedule(ms)     (re)start the repeating timer at that interval
//   cancel()         stop the timer
//   watchMs          how long a click waits for the window

function wanted() {
    return Focus.target("gaggle", "Gaggle")
}

function create(env) {
    var want = wanted()
    var pending = null          // {until}: a click waiting for the window
    var stepped = false

    function attempt() {
        var window = Focus.pick(env.windows(), want)
        if (!window)
            return false
        env.act(window, Focus.action(window))
        return true
    }

    function stop() {
        pending = null
        stepped = false
        env.cancel()
    }

    return {
        // A click: forget an older watch, ask for fresh window details, try at once, else watch. "focused" or "watching".
        start: function () {
            stop()
            env.refresh()
            if (attempt())
                return "focused"
            pending = {until: env.now() + env.watchMs}
            env.schedule(Focus.REFRESH_MS)
            return "watching"
        },
        // One timer tick. "focused", "waiting", "gave up" or "idle".
        tick: function () {
            if (!pending) {
                stop()
                return "idle"
            }
            if (!stepped) {
                stepped = true
                env.schedule(Focus.WATCH_STEP_MS)
            }
            if (attempt()) {
                stop()
                return "focused"
            }
            if (env.now() >= pending.until) {
                stop()
                return "gave up"
            }
            env.refresh()
            return "waiting"
        },
        pending: function () { return pending !== null },
        cancel: stop
    }
}
