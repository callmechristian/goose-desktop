import QtQuick
import Quickshell.Services.Pam
import "LoginLogic.js" as Logic

// The lock screen's PAM conversation, driving the shared AuthModel: PamContext with config "login"
// (the default /etc/pam.d), as the user who runs the lock.
// - start() begins a conversation; it waits at its prompt until the answer is submitted (an answer
//   typed before the prompt waits, busy, and goes out when it comes). A refused answer starts a
//   fresh conversation; success emits unlocked().
// - pam_faillock's lock words arrive as information before the prompt ("The account is locked due
//   to 3 failed logins.", "(10 minutes left to unlock)"): the field shows the words
//   (AuthModel.setLockout) and the conversation starts again when the stated time has passed (or
//   every 5 s). With faillock's preauth `required` the prompt still comes and is left unanswered;
//   with `requisite` PAM ends the conversation at once, and the lockout simply stands until then. A
//   conversation ended while it waits records no failure.
// - A conversation PAM refuses before it ever asks (pam_nologin while /run/nologin exists, from 5
//   minutes before a scheduled shutdown; a broken stack) is not a wrong password: no shake, no
//   "Wrong password". PAM's own words show ("System is going down.", else refusedText) and the
//   conversation starts again after restartDelayMs, twice as long after each refusal in a row (at
//   most maxRestartDelayMs) until a prompt comes. A submitted answer starts one at once.
// - A conversation that fails to start or breaks (PamResult.Error) shows brokenText and starts
//   again the same way; the lock never gives up (only a correct password ends it).
// backend "mock" (previews and tests) runs the same machine against a scripted stand-in, no PAM:
// mockScenario success | wrong-then-success | lockout | lockout-requisite | refused-before-prompt |
// error, mockPassword ("" takes any answer).
QtObject {
    id: lockAuth

    required property AuthModel auth
    property string backend: "pam"              // "pam" | "mock"
    property string config: "login"
    property int restartDelayMs: 1000
    property int maxRestartDelayMs: 30000
    property string mockScenario: "success"
    property string mockPassword: ""
    property int mockDelayMs: 60
    property var mockLockText: ["The account is locked due to 3 failed logins.", "(10 minutes left to unlock)"]
    property int mockLockedStarts: 1            // conversations that report the lock (lockout scenarios)
    property string mockRefusalText: "System is going down."
    property int mockRefusals: 2                // conversations refused before the prompt (refused-before-prompt)

    readonly property bool waiting: _prompted && _lockText.length === 0
    readonly property bool running: _running
    property bool _running: false
    property bool _prompted: false
    property bool _answered: false              // an answer went out in this conversation
    property string _lockText: ""
    property string _pamText: ""                // PAM's last words in this conversation (not the prompt)
    property bool _systemError: false
    property int _refusals: 0                   // conversations in a row that ended before a prompt
    property int conversations: 0               // started so far (tests)

    signal unlocked()

    readonly property string brokenText: "The password could not be checked. Try again."
    readonly property string refusedText: "Unlocking is not possible right now."

    function start() {
        if (_running)
            return true
        restart.stop()
        _prompted = false
        _answered = false
        _lockText = ""
        _pamText = ""
        conversations++
        if (backend === "mock") {
            _running = true
            mock.begin()
            return true
        }
        _running = pam.start()
        if (!_running)
            _broken(brokenText)
        return _running
    }

    function stop() {
        restart.stop()
        _prompted = false
        _running = false
        if (backend === "mock")
            mock.cancel()
        else
            pam.abort()
    }

    function retry() {
        stop()
        start()
    }

    // No prompt came: say why and ask again later, a little later each time.
    function _broken(text) {
        _running = false
        _prompted = false
        _systemError = true
        auth.setError(text)
        restart.interval = Math.min(maxRestartDelayMs, restartDelayMs * Math.pow(2, Math.min(_refusals, 16)))
        _refusals++
        restart.restart()
    }

    function _message(text, isError, responseRequired) {
        if (Logic.isLockText(text)) {
            _lockText = _lockText.length > 0 ? _lockText + " " + text : String(text)
            auth.setLockout(_lockText)
            return
        }
        if (!responseRequired) {
            const words = String(text || "").trim()
            if (words.length > 0)
                _pamText = words
            return
        }
        _refusals = 0
        if (_lockText.length > 0) {
            _prompted = true                    // locked: unanswered until lockoutExpired
            return
        }
        auth.clearLockout()
        if (_systemError) {
            _systemError = false
            auth.errorText = ""
        }
        _prompted = true
        if (auth.busy)
            _respond(auth.text)
    }

    function _respond(password) {
        _prompted = false
        _answered = true
        if (backend === "mock")
            mock.respond(password)
        else
            pam.respond(password)
    }

    // result: "success" | "failed" | "error"
    function _completed(result) {
        _prompted = false
        _running = false
        if (result === "success") {
            _refusals = 0
            unlocked()                          // the answer stays "checking" while the card leaves
            return
        }
        if (result === "failed" && _answered) {
            _refusals = 0
            auth.fail()
            start()
            return
        }
        if (result === "failed" && _lockText.length > 0)
            return                              // refused while locked: lockoutExpired asks again
        _broken(result === "failed" ? (_pamText.length > 0 ? _pamText : refusedText) : brokenText)
    }

    property Connections authEvents: Connections {
        target: lockAuth.auth
        function onSubmitted(password) {
            if (lockAuth.waiting)
                lockAuth._respond(password)
            else if (!lockAuth._running)
                lockAuth.start()
        }
        function onLockoutExpired() { lockAuth.retry() }
    }

    property Timer restart: Timer {
        interval: lockAuth.restartDelayMs
        onTriggered: lockAuth.start()
    }

    property PamContext pam: PamContext {
        config: lockAuth.config
        onPamMessage: lockAuth._message(message, messageIsError, responseRequired)
        onCompleted: result => lockAuth._completed(result === PamResult.Success ? "success"
                                                   : result === PamResult.Error ? "error" : "failed")
    }

    // The scripted stand-in: the same order of events as a PAM conversation.
    property QtObject mock: QtObject {
        id: mock
        property int attempts: 0
        property int lockedLeft: lockAuth.mockLockedStarts
        property int refusalsLeft: lockAuth.mockRefusals
        property var queue: []

        function later(fn) {
            queue.push(fn)
            tick.restart()
        }
        function begin() {
            queue = []
            const scenario = lockAuth.mockScenario
            if ((scenario === "lockout" || scenario === "lockout-requisite") && lockedLeft > 0) {
                lockedLeft--
                for (const line of lockAuth.mockLockText)
                    later(() => lockAuth._message(line, false, false))
                if (scenario === "lockout-requisite") {
                    later(() => lockAuth._completed("failed"))       // faillock preauth `requisite`
                    return
                }
            }
            if (scenario === "refused-before-prompt" && refusalsLeft > 0) {
                refusalsLeft--
                later(() => lockAuth._message(lockAuth.mockRefusalText, true, false))   // pam_nologin
                later(() => lockAuth._completed("failed"))
                return
            }
            if (scenario === "error")
                later(() => lockAuth._completed("error"))
            else
                later(() => lockAuth._message("Password: ", false, true))
        }
        function respond(password) {
            attempts++
            const good = password.length > 0 && (lockAuth.mockPassword === "" || password === lockAuth.mockPassword)
                && !(lockAuth.mockScenario === "wrong-then-success" && attempts === 1)
            later(() => lockAuth._completed(good ? "success" : "failed"))
        }
        function cancel() {
            queue = []
            tick.stop()
        }
        property Timer tick: Timer {
            interval: lockAuth.mockDelayMs
            onTriggered: {
                const next = mock.queue.shift()
                if (next)
                    next()
                if (mock.queue.length > 0)
                    mock.tick.restart()
            }
        }
    }
}
