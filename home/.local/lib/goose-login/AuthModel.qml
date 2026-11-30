import QtQuick
import "LoginLogic.js" as Logic

// The one sign-in state every screen of the lock surface binds to. The password text
// lives here, not in a screen: whichever screen holds keyboard focus edits it, so a key typed while
// the card moves between screens is never lost, and what was typed moves with the card.
// The shell (lock.qml) owns the backend (PAM) and calls:
//   submit()            Enter or the submit button: emits submitted(text) once, then busy
//   fail()              the answer was refused: empty, danger edge, shake, "Wrong password"
//   succeed()           accepted: stop the busy state (the shell plays the card out)
//   setError(text)      a system problem, until the next key
//   setLockout(text)    PAM's lockout words: the field is disabled; lockoutExpired() fires when
//                       the stated time has passed (lockoutDelayMs), else every lockoutRetryMs
//   clearLockout()      the backend asks for a password again
// The lockout is timed by the wall clock (Date.now()), checked at least every lockoutCheckMs: a Qt
// timer runs on the monotonic clock, which stands still while the machine sleeps, so a lid closed
// for hours would otherwise keep the field disabled for whatever part of the stated time was left.
// Views call edit(text) when the field's text changes (typing, Backspace, Escape).
// Plain QtQuick: qmltestrunner checks it (tests/qml/tst_goose_login.qml).
QtObject {
    id: auth

    // ---- state
    property string text: ""
    property bool busy: false                   // the answer is being checked
    property bool failed: false                 // the last answer was wrong; until the next key
    property bool capsLock: false
    property string lockoutText: ""             // non-empty: locked out, PAM's words
    property string errorText: ""               // a system problem, until the next key or answer
    property int lockoutRetryMs: 5000           // when PAM names no time
    property int lockoutSlackMs: 1000           // past the stated time, before asking again
    property int lockoutCheckMs: 1000           // the longest the wall clock goes unread while locked out
    property real lockoutUntil: 0               // epoch ms when the stated time passes (0: none)
    property real _lockoutDue: 0                // epoch ms of the next lockoutExpired()
    property var clock: null                    // tests: a function that gives the time in epoch ms

    readonly property bool lockedOut: lockoutText.length > 0
    readonly property bool fieldEnabled: !lockedOut
    readonly property bool fieldError: failed || lockedOut
    readonly property var message: Logic.message({lockoutText: lockoutText, errorText: errorText,
                                                  failed: failed, capsLock: capsLock})
    readonly property string messageKind: message.kind

    // ---- events
    signal submitted(string password)           // the shell answers PAM with it
    signal shakeRequested()                     // a wrong answer: the primary field shakes once
    signal lockoutExpired()                     // ask the backend again
    signal lockoutCleared()                     // the field takes keys again (views refocus it)

    function edit(value) {
        const next = String(value)
        if (next === text)
            return
        if (busy || lockedOut)
            return
        text = next
        failed = false
        errorText = ""
    }

    // Returns true when an answer went out.
    function submit() {
        if (busy || lockedOut || text.length === 0)
            return false
        busy = true
        failed = false
        errorText = ""
        submitted(text)
        return true
    }

    function fail() {
        busy = false
        text = ""
        errorText = ""
        failed = true
        shakeRequested()
    }

    function succeed() {
        busy = false
        failed = false
        errorText = ""
    }

    function setError(value) {
        busy = false
        failed = false
        errorText = String(value || "")
    }

    function setLockout(value) {
        const words = String(value || "")
        if (words.length === 0) {
            clearLockout()
            return
        }
        busy = false
        failed = false
        errorText = ""
        text = ""
        lockoutText = words
        const stated = Logic.lockoutDelayMs(words)
        const now = _now()
        lockoutUntil = stated >= 0 ? now + stated : 0
        _lockoutDue = stated >= 0 ? now + stated + lockoutSlackMs : now + lockoutRetryMs
        _scheduleLockout()
    }

    function clearLockout() {
        lockoutTimer.stop()
        lockoutUntil = 0
        _lockoutDue = 0
        if (lockoutText.length === 0)
            return
        lockoutText = ""
        lockoutCleared()
    }

    function _now() {
        return clock ? Number(clock()) : Date.now()
    }

    // The timer wakes when the lockout is due, or after lockoutCheckMs, whichever comes first, and
    // then compares the wall clock: after a suspend it fires within lockoutCheckMs of the resume.
    function _scheduleLockout() {
        if (!lockedOut) {
            lockoutTimer.stop()
            return
        }
        const left = Math.ceil(_lockoutDue - _now())
        lockoutTimer.interval = Math.max(1, Math.min(lockoutCheckMs, left))
        lockoutTimer.restart()
    }

    property Timer lockoutTimer: Timer {
        repeat: false
        onTriggered: {
            if (!auth.lockedOut)
                return
            if (auth._now() < auth._lockoutDue) {
                auth._scheduleLockout()
                return
            }
            // Until the backend answers, ask again every lockoutRetryMs.
            auth._lockoutDue = auth._now() + auth.lockoutRetryMs
            auth._scheduleLockout()
            auth.lockoutExpired()
        }
    }
}
