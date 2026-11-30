//@ pragma NativeTextRendering
// (Glyphs rasterised like the software renderer, so the name and the messages keep the same shape
// on the GPU; Qt's distance-field text differs.)
import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Services.UPower
import "goose-style"

// The GoOSe lock screen: ~/.local/lib/goose-login/lock.qml, run by desktop-lock
// (quickshell --path ...), which holds the lock state and starts it again if it crashes.
// - WlSessionLock (ext-session-lock-v1) with one WlSessionLockSurface per screen, opaque Theme.bg
//   from the first frame under the Monument scene; the card (the lock-keyhole cue and the name, the
//   field, the message line, battery and power) lives on the pointer's screen (Hyprland's focused
//   monitor or the surface the pointer entered, after a 120 ms dwell). Every screen's field types
//   into the one AuthModel, so whichever surface the compositor gives the keyboard, no key is lost.
// - Start: the user's interface size and motion setting are read first (KitSettings), then the lock
//   waits for the first report of the pointer's screen (at most 150 ms, else the laptop panel, eDP-1 or eDP-2) and every
//   screen begins in its role at once: only the intro plays (the mark and the card fade in), never
//   a hand-off.
// - PAM: LockAuth (PamContext, config "login", the default /etc/pam.d), started once the compositor
//   confirms the lock.
// - Unlocked: the card leaves (durFast), then locked = false, then Qt.quit(): exit 0, the only
//   exit 0. The lock surface itself never fades (under it is nothing but black).
// - Exit 2 when the lock cannot be established (no ext-session-lock, another locker holds it, the
//   compositor ends it): desktop-lock then starts it again.
// - No Shortcut objects anywhere (Quickshell's teardown can crash in ~QQuickShortcut).
ShellRoot {
    id: shell

    readonly property string userName: Quickshell.env("USER") || "xhr1s"
    property bool unlocking: false
    property bool established: false
    property bool released: false
    property bool started: false                // the settings are applied; the first screen is awaited

    readonly property var battery: UPower.displayDevice
    readonly property bool hasBattery: battery !== null && battery.ready && battery.isLaptopBattery && battery.isPresent
    readonly property int batteryPercent: hasBattery ? Math.round(battery.percentage * 100) : 0
    readonly property bool batteryCharging: hasBattery && battery.state === UPowerDeviceState.Charging
    readonly property string pointerScreen: Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : ""

    signal leaving()

    settings.watchFiles: false

    function fallbackScreen(except) {
        const names = Quickshell.screens.map(screen => screen.name).filter(name => name !== except)
        // The laptop panel is eDP-1, or eDP-2 when the ASUS MUX gives it to the NVIDIA GPU.
        return names.includes(pointerScreen) ? pointerScreen
            : (names.find(name => /^eDP-[0-9]+$/.test(name)) || names[0] || "")
    }

    function refused(why) {
        if (unlocking)
            return
        console.error("goose-lock: the session could not be locked: " + why)
        Qt.exit(2)
    }

    // The answer was accepted: the card leaves, then the lock is released.
    function unlock() {
        if (unlocking)
            return
        unlocking = true
        console.info("goose-lock: unlocked")
        shell.leaving()
        releaseFallback.start()
    }

    function release() {
        if (released)
            return
        released = true
        releaseFallback.stop()
        sessionLock.locked = false
        // Give the event loop a turn to send the unlock to the compositor before the process ends.
        quitTimer.start()
    }

    KitSettings {
        id: kit
    }

    AuthModel {
        id: authModel
    }

    LockAuth {
        id: lockAuth
        auth: authModel
        backend: "pam"
        onUnlocked: shell.unlock()
    }

    // Caps Lock is read about four times a second while the field takes keys and someone is there:
    // a key, a typed character or the pointer moving keeps it going for a minute.
    property bool present: true
    function poke() {
        present = true
        idle.restart()
    }
    Timer {
        id: idle
        interval: 60000
        running: true
        onTriggered: shell.present = false
    }
    Connections {
        target: authModel
        function onTextChanged() { shell.poke() }
    }
    CapsLock {
        id: caps
        active: shell.present && !authModel.lockedOut
    }
    Binding {
        target: authModel
        property: "capsLock"
        value: caps.on
    }

    PowerActions {
        id: power
        onRequested: action => console.info("goose-lock: power " + action)
        onFailed: message => authModel.setError(message)
    }

    Handoff {
        id: handoff
        fallback: shell.fallbackScreen("")
    }

    SystemClock {
        id: clock
        precision: SystemClock.Minutes
    }

    Connections {
        target: Hyprland
        function onFocusedMonitorChanged() {
            if (shell.pointerScreen.length > 0)
                handoff.propose(shell.pointerScreen)
        }
    }

    Timer {
        id: releaseFallback
        interval: 400               // the card out takes durFast; never wait on it for long
        onTriggered: shell.release()
    }

    Timer {
        id: quitTimer
        interval: 100
        onTriggered: Qt.quit()
    }

    // Quickshell drops a lock the compositor cannot take without saying so: check it once started.
    Timer {
        interval: 300
        running: true
        onTriggered: if (!sessionLock.locked) shell.refused("the compositor did not take the lock")
    }

    // The views were made before this runs (and a lock surface learns its screen only after it is
    // made): nothing has been shown yet, and nothing moves until the first screen is chosen.
    Component.onCompleted: {
        kit.apply()
        console.info("goose-lock: interface scale " + GooseMetrics.scale + ", motion " + Theme.motionMode)
        started = true
        handoff.begin()
        if (pointerScreen.length > 0)
            handoff.propose(pointerScreen)
    }

    Connections {
        target: handoff
        function onPrimaryChanged() {
            if (handoff.chosen)
                console.info("goose-lock: card on " + handoff.primary)
        }
    }

    WlSessionLock {
        id: sessionLock
        locked: true

        onLockedChanged: if (!locked && !shell.unlocking) shell.refused("the compositor ended the lock")
        onSecureChanged: {
            if (secure && !shell.established) {
                shell.established = true
                console.info("goose-lock: locked")
                lockAuth.start()
            }
        }

        WlSessionLockSurface {
            id: surface

            readonly property string name: screen ? screen.name : ""
            readonly property bool primary: handoff.primary === name

            color: Theme.bg

            Component.onDestruction: if (!shell.unlocking) handoff.forget(surface.name, shell.fallbackScreen(surface.name))

            LoginScreen {
                id: view
                anchors.fill: parent
                auth: authModel
                mode: "lock"
                primary: surface.primary
                userName: shell.userName
                now: clock.date
                hasBattery: shell.hasBattery
                batteryPercent: shell.batteryPercent
                batteryCharging: shell.batteryCharging
                pluggedIn: !UPower.onBattery
                intro: true
                ready: shell.started && handoff.chosen
                onPowerAction: action => power.run(action)
                onActivity: shell.poke()
                onPointerInsideChanged: if (pointerInside) handoff.propose(surface.name)
                onExitFinished: if (surface.primary) shell.release()
                onPrimaryChanged: if (primary) focusField()
                Component.onCompleted: focusField()

                Connections {
                    target: shell
                    function onLeaving() { view.leave() }
                }
            }
        }
    }
}
