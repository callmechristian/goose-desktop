.pragma library
// The login and lock screens' words and rules, shared by AuthModel and the views. Plain JS (no
// Theme, no Quickshell), so qmltestrunner can check it.

var copy = {
    wrong: "Wrong password. Try again.",
    wrongCaps: "Wrong password. Caps Lock is on.",
    caps: "Caps Lock is on",
    stalled: "Taking longer than usual. Press Esc to see details.",
    shuttingDown: "Shutting down",
    restarting: "Restarting",
    placeholder: "Password",
    signIn: "Sign in",
    unlock: "Unlock",
    power: "Power",
    lockNote: "Restarting or shutting down closes your open apps."
}

// PAM's account-lock words (pam_faillock: "The account is locked due to 3 failed logins.",
// "(10 minutes left to unlock)").
var lockPattern = /account is locked|locked due to|left to unlock|temporarily locked/i

function isLockText(text) {
    return lockPattern.test(String(text || ""))
}

// A key that types a character, by Qt's own rule for text inputs (QInputControl): printable text,
// and not Ctrl or Ctrl+Shift (shortcuts); AltGr (Ctrl+Alt) and Shift still type. On the login and
// lock screens such a key always ends up in the password, wherever the keyboard focus was.
var CONTROL = 0x04000000                        // Qt.ControlModifier
var SHIFT = 0x02000000                          // Qt.ShiftModifier
var KEYPAD = 0x20000000                         // Qt.KeypadModifier

function isTextKey(text, modifiers) {
    const s = String(text || "")
    if (s.length === 0)
        return false
    const code = s.charCodeAt(0)
    if (code < 32 || code === 127)
        return false
    const held = (Number(modifiers) || 0) & ~KEYPAD
    return held !== CONTROL && held !== (CONTROL | SHIFT)
}

// The one message line, highest first:
//   lockout     timer + PAM's text exactly as given (danger); the field is disabled
//   error       circle-alert + a system problem (danger)
//   wrong-caps  circle-alert + "Wrong password. Caps Lock is on." (danger)
//   wrong       circle-alert + "Wrong password. Try again." (danger)
//   caps        arrow-big-up-dash (warning) + "Caps Lock is on" (text)
// The wrong-password lines last until the next key; then the Caps line shows if Caps Lock is on.
// tone: "danger" (icon and text danger) | "caps" (icon warning, text Theme.text) | "muted".
// alert: an AlertMessage for assistive technology (Caps Lock is static text).
function message(state) {
    const s = state || {}
    if (s.lockoutText)
        return {kind: "lockout", icon: "timer", text: String(s.lockoutText), tone: "danger", alert: true}
    if (s.errorText)
        return {kind: "error", icon: "circle-alert", text: String(s.errorText), tone: "danger", alert: true}
    if (s.failed)
        return s.capsLock ? {kind: "wrong-caps", icon: "circle-alert", text: copy.wrongCaps, tone: "danger", alert: true}
                          : {kind: "wrong", icon: "circle-alert", text: copy.wrong, tone: "danger", alert: true}
    if (s.capsLock)
        return {kind: "caps", icon: "arrow-big-up-dash", text: copy.caps, tone: "caps", alert: false}
    return {kind: "", icon: "", text: "", tone: "", alert: false}
}

// How long a lockout lasts by PAM's own words, in ms: the first "N second(s)", "N minute(s)" or
// "N hour(s)" (also "sec", "min", "hr"), or -1 when the text names no time. pam_faillock rounds
// its minutes up, so the account is open again once that time has passed.
function lockoutDelayMs(text) {
    const match = /(\d+)\s*(seconds?|secs?|minutes?|mins?|hours?|hrs?)\b/i.exec(String(text || ""))
    if (!match)
        return -1
    const value = parseInt(match[1], 10)
    if (!isFinite(value) || value < 0)
        return -1
    const unit = match[2].toLowerCase()
    const factor = unit.startsWith("h") ? 3600000 : unit.startsWith("m") ? 60000 : 1000
    return value * factor
}

var DAYS = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
var MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
              "October", "November", "December"]

// "Friday, October 9", in English whatever the locale (the rest of the screen is English).
function clockDate(date) {
    const d = date instanceof Date ? date : new Date(date)
    if (isNaN(d.getTime()))
        return ""
    return DAYS[d.getDay()] + ", " + MONTHS[d.getMonth()] + " " + d.getDate()
}

// "09:41", 24 h.
function clockTime(date) {
    const d = date instanceof Date ? date : new Date(date)
    if (isNaN(d.getTime()))
        return ""
    const two = n => (n < 10 ? "0" : "") + n
    return two(d.getHours()) + ":" + two(d.getMinutes())
}

// The battery glyph by charge: charging, then full (90+), medium (40+), low (15+), empty.
function batteryIcon(percent, charging) {
    if (charging)
        return "battery-charging"
    return percent >= 90 ? "battery-full" : percent >= 40 ? "battery-medium" : percent >= 15 ? "battery-low" : "battery"
}

// Warning ink below 15% on battery (not charging, not plugged in).
function batteryLow(percent, charging, pluggedIn) {
    return !charging && !pluggedIn && percent < 15
}

function batteryName(percent, charging) {
    return "Battery " + percent + "%" + (charging ? ", charging" : "")
}
