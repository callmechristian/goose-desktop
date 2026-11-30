pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Hyprland
import "GaggleFocus.js" as GaggleFocus
import "NotifyFocus.js" as Focus

// Brings Messenger's main window forward after the Message button (phase 11), as goose-notify does for a click on a card. The
// decision is GaggleFocus.js; this file only wires it to Hyprland. Without HYPRLAND_INSTANCE_SIGNATURE (offscreen tests) it makes
// no Hyprland call at all and only records; stand-in windows (`windows`) and a recording `hook` replace Hyprland in checks.
QtObject {
    id: focuser
    property bool allowLive: true               // the store turns this off when links are mocked, so a harness never moves a live window
    readonly property bool live: allowLive && (Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE") || "") !== ""
    property var windows: null                  // checks only: stand-in toplevels
    property var hook: null                     // checks only: (window, kind) => void instead of a Hyprland call
    property int watchMs: parseInt(Quickshell.env("GOOSE_CONTACTS_FOCUS_WATCH_MS") || String(Focus.WATCH_MS), 10) || Focus.WATCH_MS
    property int requests: 0                    // clicks that asked for the window
    property int refreshCount: 0                // how often the window details were asked for again
    property var calls: []                      // [{address, kind}]: every focus or restore chosen, whether or not Hyprland got it

    function bringForward(): string {
        requests++;
        return control.start();
    }
    function isWatching(): bool { return control.pending(); }
    function cancel(): void { control.cancel(); }

    function toplevels() {
        if (windows !== null) return windows;
        if (!live) return [];
        return Hyprland.toplevels ? Hyprland.toplevels.values : [];
    }
    function refresh(): void {
        refreshCount++;
        // goose-notify-style: a window's class, hidden and mapped are as old as the start until they are fetched again.
        if (windows === null && live) Hyprland.refreshToplevels();
    }
    function act(window, kind): void {
        calls = calls.concat([{address: window.address, kind: kind}]);
        if (hook) {
            hook(window, kind);
        } else if (!live) {
            return;
        } else if (kind === "restore") {
            // Focusing a minimized window would show the hidden special workspace it is on.
            const call = Focus.restoreCall(window.address);
            if (Hyprland.usingLua && call !== "") Hyprland.dispatch(call);
        } else if (window.wayland) {
            window.wayland.activate();
        } else {
            const call = Focus.focusCall(window.address, Hyprland.usingLua);
            if (call !== "") Hyprland.dispatch(call);
        }
    }

    property var control: GaggleFocus.create({
        windows: () => focuser.toplevels(),
        refresh: () => focuser.refresh(),
        act: (window, kind) => focuser.act(window, kind),
        now: () => Date.now(),
        schedule: ms => { watchTimer.interval = ms; watchTimer.restart(); },
        cancel: () => watchTimer.stop(),
        get watchMs() { return focuser.watchMs; }
    })
    property Timer watchTimer: Timer {
        interval: Focus.WATCH_STEP_MS
        repeat: true
        onTriggered: focuser.control.tick()
    }
}
