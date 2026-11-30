import QtQuick

// Which screen holds the card: the pointer's.
// - The first choice: begin() when the shell starts; the first report (propose(): Hyprland's focused
//   monitor, or a surface the pointer entered) is taken at once, with no dwell. If none comes
//   within firstWaitMs (150), the card goes to `fallback` (the shell binds it: the focused monitor
//   if known, else the laptop panel (eDP-1, or eDP-2 in dGPU mode), else any screen). The views then begin in their roles with no hand-off.
// - Every later report moves the card only once the pointer has stayed there for dwellMs (120), so
//   crossing a corner of another screen moves nothing.
// - forget(name, fallback): a screen went away; the card moves at once.
// Plain QtQuick (tests/qml/tst_goose_login_handoff.qml).
QtObject {
    id: handoff

    property string primary: ""                 // the screen that shows the card ("" until chosen)
    property string candidate: ""               // where the pointer is now
    property string fallback: ""                // where the card goes when nothing reports in time
    property int dwellMs: 120
    property int firstWaitMs: 150
    readonly property bool chosen: primary.length > 0
    readonly property bool pending: dwell.running
    property bool _waited: false                // firstWaitMs passed with no report

    function begin() {
        if (chosen || firstWait.running)
            return
        if (firstWaitMs <= 0)
            _takeFallback()
        else
            firstWait.restart()
    }

    function propose(name) {
        const screen = String(name || "")
        if (screen.length === 0)
            return
        candidate = screen
        if (!chosen) {
            firstWait.stop()
            dwell.stop()
            primary = screen
        } else if (screen === primary) {
            dwell.stop()
        } else {
            dwell.restart()
        }
    }

    // A screen went away: the card moves at once to `fallback` (the pointer's screen, or any).
    function forget(name, fallback) {
        if (name !== primary)
            return
        dwell.stop()
        primary = String(fallback || "")
        candidate = primary
    }

    function _takeFallback() {
        _waited = true
        if (!chosen && fallback.length > 0) {
            primary = fallback
            candidate = fallback
        }
    }

    // No screen yet when the wait ended: the first one that appears takes the card.
    onFallbackChanged: if (_waited && !chosen) _takeFallback()

    property Timer firstWait: Timer {
        interval: handoff.firstWaitMs
        repeat: false
        onTriggered: handoff._takeFallback()
    }

    property Timer dwell: Timer {
        interval: handoff.dwellMs
        repeat: false
        onTriggered: handoff.primary = handoff.candidate
    }
}
