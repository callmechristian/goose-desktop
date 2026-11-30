import QtQuick
import QtTest
import "../../home/.local/lib/goose-login"
import "../../home/.local/lib/goose-login/LoginLogic.js" as Logic
import "../../home/.local/lib/goose-login/MonumentLayout.js" as L

// The login and lock screens' shared state (AuthModel), its words (LoginLogic.js), the one layout
// (MonumentLayout.js) and the wrong-password shake (Shake.qml). Plain QtQuick, no Quickshell.
TestCase {
    id: test
    name: "GooseLogin"

    property var submittedAnswers: []
    property int shakes: 0
    property int expiries: 0
    property int clears: 0

    AuthModel {
        id: auth
        lockoutRetryMs: 150
        lockoutSlackMs: 0
        onSubmitted: password => test.submittedAnswers.push(password)
        onShakeRequested: test.shakes++
        onLockoutExpired: test.expiries++
        onLockoutCleared: test.clears++
    }

    Shake {
        id: shake
    }

    function init() {
        auth.clearLockout()
        auth.busy = false
        auth.failed = false
        auth.errorText = ""
        auth.capsLock = false
        auth.text = ""
        auth.lockoutRetryMs = 150
        submittedAnswers = []
        shakes = 0
        expiries = 0
        clears = 0
        shake.stop()
        shake.mode = "subtle"
        shake.scale = 1
    }

    // ---- message precedence: lockout > error > wrong (+ Caps Lock) > Caps Lock > nothing
    function test_messages_have_the_documented_precedence() {
        compare(auth.messageKind, "")
        auth.capsLock = true
        compare(auth.message.kind, "caps")
        compare(auth.message.icon, "arrow-big-up-dash")
        compare(auth.message.text, "Caps Lock is on")
        compare(auth.message.tone, "caps")
        verify(!auth.message.alert, "Caps Lock is static text")
        auth.edit("hunter2")
        auth.submit()
        auth.fail()
        compare(auth.message.kind, "wrong-caps")
        compare(auth.message.icon, "circle-alert")
        compare(auth.message.text, "Wrong password. Caps Lock is on.")
        compare(auth.message.tone, "danger")
        verify(auth.message.alert)
        auth.capsLock = false
        compare(auth.message.kind, "wrong")
        compare(auth.message.text, "Wrong password. Try again.")
        auth.setError("The lock service is not answering.")
        compare(auth.message.kind, "error")
        compare(auth.message.text, "The lock service is not answering.")
        auth.setLockout("The account is locked due to 3 failed logins. (10 minutes left to unlock)")
        auth.capsLock = true
        compare(auth.message.kind, "lockout")
        compare(auth.message.icon, "timer")
        compare(auth.message.text, "The account is locked due to 3 failed logins. (10 minutes left to unlock)",
                "PAM's text exactly as given")
        compare(auth.message.tone, "danger")
        verify(auth.message.alert)
    }

    function test_the_wrong_password_line_lasts_until_the_next_key_then_caps_shows() {
        auth.capsLock = true
        auth.edit("GOOSE")
        verify(auth.submit())
        auth.fail()
        compare(auth.text, "", "the field empties")
        verify(auth.fieldError, "danger edge")
        compare(auth.messageKind, "wrong-caps")
        auth.edit("g")
        compare(auth.messageKind, "caps", "the next key ends the wrong-password line")
        verify(!auth.fieldError)
        auth.capsLock = false
        compare(auth.messageKind, "")
    }

    function test_submit_sends_one_answer_and_waits() {
        verify(!auth.submit(), "nothing to send")
        auth.edit("hunter2")
        verify(auth.submit())
        verify(auth.busy)
        compare(submittedAnswers, ["hunter2"])
        verify(!auth.submit(), "busy: no second answer")
        auth.edit("other")
        compare(auth.text, "hunter2", "no editing while the answer is checked")
        compare(submittedAnswers.length, 1)
    }

    function test_a_refusal_empties_the_field_and_shakes_once() {
        auth.edit("hunter2")
        auth.submit()
        auth.fail()
        verify(!auth.busy)
        verify(auth.failed)
        compare(auth.text, "")
        compare(shakes, 1)
    }

    function test_a_system_error_shows_until_the_next_key_and_stops_checking() {
        auth.edit("hunter2")
        auth.submit()
        auth.setError("The sign-in did not finish.")
        verify(!auth.busy)
        compare(auth.text, "hunter2", "what was typed stays, Enter sends it again")
        compare(auth.messageKind, "error")
        verify(!auth.fieldError, "not a password problem: no danger edge")
        auth.edit("hunter22")
        compare(auth.messageKind, "")
    }

    function test_succeed_ends_checking() {
        auth.edit("hunter2")
        auth.submit()
        auth.succeed()
        verify(!auth.busy)
        verify(!auth.failed)
    }

    // ---- lockout: the words name the time; the field re-enables when it has passed
    function test_lockout_times_are_parsed_from_pam_words() {
        compare(Logic.lockoutDelayMs("(10 minutes left to unlock)"), 600000)
        compare(Logic.lockoutDelayMs("(1 minute left to unlock)"), 60000)
        compare(Logic.lockoutDelayMs("Too many attempts. Try again in 30 seconds."), 30000)
        compare(Logic.lockoutDelayMs("Try again in 1 second."), 1000)
        compare(Logic.lockoutDelayMs("locked for 2 hours"), 7200000)
        compare(Logic.lockoutDelayMs("wait 5 min"), 300000)
        compare(Logic.lockoutDelayMs("wait 10 secs"), 10000)
        compare(Logic.lockoutDelayMs("The account is locked due to 3 failed logins. (10 minutes left to unlock)"), 600000,
                "the count of failed logins is not a time")
        compare(Logic.lockoutDelayMs("The account is locked due to 3 failed logins."), -1)
        compare(Logic.lockoutDelayMs(""), -1)
        compare(Logic.lockoutDelayMs(undefined), -1)
    }

    function test_lock_words_are_recognised() {
        verify(Logic.isLockText("The account is locked due to 3 failed logins."))
        verify(Logic.isLockText("(10 minutes left to unlock)"))
        verify(Logic.isLockText("Account temporarily locked"))
        verify(!Logic.isLockText("Password: "))
        verify(!Logic.isLockText(""))
    }

    function test_a_lockout_disables_the_field_and_ends_when_the_stated_time_passes() {
        auth.edit("hunter2")
        auth.setLockout("Too many attempts. Try again in 1 seconds.")
        verify(auth.lockedOut)
        verify(!auth.fieldEnabled)
        verify(auth.fieldError)
        compare(auth.text, "", "nothing typed survives a lockout")
        verify(auth.lockoutUntil > Date.now() + 500 && auth.lockoutUntil <= Date.now() + 1000)
        verify(!auth.submit())
        auth.edit("x")
        compare(auth.text, "")
        wait(700)
        compare(expiries, 0, "not before the stated time")
        tryCompare(test, "expiries", 1, 1500)
        // The backend still says locked: asked again every lockoutRetryMs until it does not.
        tryVerify(() => test.expiries >= 2, 1000)
        auth.clearLockout()
        verify(auth.fieldEnabled)
        compare(clears, 1)
        const seen = expiries
        wait(400)
        compare(expiries, seen, "no more retries once cleared")
    }

    function test_a_lockout_without_a_time_is_retried_every_interval() {
        auth.setLockout("The account is locked due to 3 failed logins.")
        compare(auth.lockoutUntil, 0)
        tryCompare(test, "expiries", 1, 600)
        tryVerify(() => test.expiries >= 3, 1500)
        auth.clearLockout()
    }

    function test_newer_lock_words_restart_the_wait() {
        auth.setLockout("The account is locked due to 3 failed logins.")
        auth.setLockout("The account is locked due to 3 failed logins. (10 minutes left to unlock)")
        compare(auth.lockoutText, "The account is locked due to 3 failed logins. (10 minutes left to unlock)")
        wait(450)
        compare(expiries, 0, "ten minutes, not the retry interval")
        auth.clearLockout()
    }

    // A Qt timer stands still while the machine sleeps; the lockout follows the wall clock.
    function test_a_lockout_ends_when_the_wall_clock_passes_the_stated_time_after_a_sleep() {
        let now = 1000000
        auth.clock = () => now
        auth.lockoutCheckMs = 100
        try {
            auth.setLockout("The account is locked due to 3 failed logins. (10 minutes left to unlock)")
            compare(auth.lockoutUntil, 1000000 + 600000)
            wait(350)
            compare(expiries, 0, "the monotonic time that passed is nowhere near ten minutes")
            now += 11 * 60000                   // the lid was closed for eleven minutes
            tryCompare(test, "expiries", 1, 500)
        } finally {
            auth.clearLockout()
            auth.clock = null
            auth.lockoutCheckMs = 1000
        }
    }

    function test_clearing_without_a_lockout_says_nothing() {
        auth.clearLockout()
        compare(clears, 0)
    }

    // ---- keys that type (they go into the password wherever the focus is)
    function test_text_keys_follow_qts_rule_for_text_inputs() {
        verify(Logic.isTextKey("a", Qt.NoModifier))
        verify(Logic.isTextKey(" ", Qt.NoModifier), "Space types")
        verify(Logic.isTextKey("A", Qt.ShiftModifier))
        verify(Logic.isTextKey("@", Qt.ControlModifier | Qt.AltModifier), "AltGr types")
        verify(Logic.isTextKey("5", Qt.KeypadModifier))
        verify(Logic.isTextKey("\u00e9", Qt.NoModifier))
        verify(!Logic.isTextKey("a", Qt.ControlModifier), "Ctrl+A is a shortcut")
        verify(!Logic.isTextKey("A", Qt.ControlModifier | Qt.ShiftModifier))
        for (const control of ["", "\r", "\t", "\b", "\u001b", "\u007f"])
            verify(!Logic.isTextKey(control, Qt.NoModifier), JSON.stringify(control))
    }

    // ---- the shake: the integer frames of MonumentLayout
    function test_the_shake_frames_follow_the_keyframes() {
        compare(L.shakeFrames("subtle"), [-3, -5, -8, -3, 2, 7, 3, 0, -4, -2, 0, 2, 1, 1, 0])
        const frames = L.shakeFrames("subtle")
        compare(frames.length * L.motion.frameMs, 300, "300 ms at 50 Hz")
        compare([frames[2], frames[5], frames[8], frames[11], frames[14]], [-8, 7, -4, 2, 0], "keyframes -8, +7, -4, +2, 0")
        compare(L.shakeFrames("reduced"), frames.map(v => Math.trunc(v / 2)), "reduced: half, toward zero")
        compare(L.shakeFrames("off"), [])
    }

    function test_the_shake_plays_its_frames_and_rests_at_zero() {
        const seen = []
        const record = () => seen.push(shake.offset)
        shake.offsetChanged.connect(record)
        const begun = Date.now()
        shake.start()
        verify(shake.running)
        compare(shake.offset, -3)
        tryVerify(() => !shake.running, 2000)
        const took = Date.now() - begun
        shake.offsetChanged.disconnect(record)
        compare(shake.offset, 0)
        verify(seen.includes(-8) && seen.includes(7) && seen.includes(-4) && seen.includes(2))
        verify(took >= 280, "about 300 ms, took " + took)
    }

    function test_the_shake_scales_and_stays_still_with_motion_off() {
        shake.scale = 1.25
        shake.start()
        compare(shake.offset, Math.round(-3 * 1.25))
        shake.stop()
        shake.mode = "off"
        shake.start()
        verify(!shake.running)
        compare(shake.offset, 0)
    }

    // ---- the one layout
    function test_the_layout_matches_the_spec() {
        const l = L.layout
        compare([l.markSize, l.markTop, l.lineTop, l.fieldWidth, l.fieldHeight, l.fieldTop], [240, -228, 30, 320, 40, 70])
        compare([l.textLeft, l.dotSize, l.dotPitch, l.dotTop, l.maxDots], [12, 10, 16, 15, 16])
        compare([l.caretWidth, l.caretHeight, l.caretTop], [1, 17, 12])
        compare([l.submitSize, l.submitLeft, l.submitTop], [28, 286, 6])
        compare([l.messageTop, l.messageHeight, l.messageIcon, l.messageGap], [122, 20, 16, 8])
        compare(l.messageTop, l.fieldTop + l.fieldHeight + 12, "12 px under the field")
        compare([l.spinnerSize, l.spinnerTop, l.spinnerFrames, l.spinnerTurnMs], [28, 76, 38, 760])
        compare(l.spinnerTop + l.spinnerSize / 2, l.fieldTop + l.fieldHeight / 2, "the spinner sits in the field slot")
        compare(l.textLeft + l.maxDots * l.dotPitch <= l.submitLeft, true, "the caret after 16 dots clears the button")
        compare(l.motion.dwellMs, 120)
        compare(l.motion.condenseMs, 240)
        compare([l.motion.cardInDelayMs, l.motion.cardInMs], [150, 110], "the card: 150 ms into the condense, over durFast")
        compare(l.motion.dwellMs + l.motion.cardInDelayMs + l.motion.cardInMs, 380, "120 + 150 + 110 ms")
        compare(l.motion.dwellMs + l.motion.condenseMs <= 400, true, "the hand-off takes about 400 ms or less")
    }

    function test_rows_centre_the_startup_screens_way() {
        compare(L.centre(960, 50), 935)
        compare(L.centre(960, 51), 935)
        compare(L.centre(1280, 195), 1183)
    }

    function test_the_giant_is_centred_on_the_visible_goose() {
        compare(L.giant(1920, 1080), {size: 864, x: 525, y: 99})
        compare(L.giant(2560, 1440), {size: 1152, x: 700, y: 132})
    }

    function test_mix_rests_exactly_on_its_ends() {
        compare(L.mix(1, 3.6, 0), 1)
        compare(L.mix(1 / 3.6, 1, 1), 1)
        compare(L.mix(0, 10, 0.5), 5)
    }

    // ---- words
    function test_the_clock_says_time_and_date_in_english() {
        const at = new Date(2026, 9, 9, 9, 41)
        compare(Logic.clockTime(at), "09:41")
        compare(Logic.clockDate(at), "Friday, October 9")
        compare(Logic.clockTime(new Date(2026, 0, 4, 23, 5)), "23:05")
        compare(Logic.clockDate(new Date(2026, 0, 4, 23, 5)), "Sunday, January 4")
        compare(Logic.clockDate("junk"), "")
    }

    function test_the_battery_glyph_follows_the_charge() {
        compare(Logic.batteryIcon(64, true), "battery-charging")
        compare(Logic.batteryIcon(95, false), "battery-full")
        compare(Logic.batteryIcon(90, false), "battery-full")
        compare(Logic.batteryIcon(64, false), "battery-medium")
        compare(Logic.batteryIcon(40, false), "battery-medium")
        compare(Logic.batteryIcon(39, false), "battery-low")
        compare(Logic.batteryIcon(15, false), "battery-low")
        compare(Logic.batteryIcon(14, false), "battery")
        verify(Logic.batteryLow(14, false, false))
        verify(!Logic.batteryLow(14, true, false), "charging")
        verify(!Logic.batteryLow(14, false, true), "plugged in")
        verify(!Logic.batteryLow(15, false, false))
        compare(Logic.batteryName(64, false), "Battery 64%")
        compare(Logic.batteryName(64, true), "Battery 64%, charging")
    }
}
