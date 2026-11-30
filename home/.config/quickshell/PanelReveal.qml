import QtQuick

// One-shot hover timers only; no animation loop or background polling.
Item {
    id: reveal
    property string mode: "normal"
    property string contextKey: ""
    property bool edgeHovered: false
    property bool panelHovered: false
    property bool popupOpen: false
    property int revealDelay: 0
    property int hideDelay: 260
    property bool revealed: false
    // A shortcut opened a popover on this island (Super+N): it shows in any mode, a fullscreen game's
    // included, until that popover closes.
    property bool summoned: false
    readonly property bool panelVisible: mode === "normal" || (overlay && revealed) || summoned
    readonly property bool edgeVisible: overlay
    readonly property bool overlay: mode === "app-fullscreen" || mode === "app-maximized"
    readonly property bool interacting: edgeHovered || panelHovered || popupOpen

    onEdgeHoveredChanged: {
        if (overlay && edgeHovered && revealDelay === 0) revealed = true;
    }
    onModeChanged: reset()
    onContextKeyChanged: reset()
    // Closed: an island the pointer is on stays up as a revealed one; any other goes.
    onPopupOpenChanged: {
        if (popupOpen || !summoned) return;
        summoned = false;
        // Hover only: `interacting` can still hold the popover that just closed.
        if (overlay && (edgeHovered || panelHovered)) revealed = true;
    }
    function reset(): void {
        revealTimer.stop();
        hideTimer.stop();
        revealed = false;
    }

    Timer {
        id: revealTimer
        interval: reveal.revealDelay
        running: reveal.revealDelay > 0 && reveal.overlay && !reveal.revealed && reveal.edgeHovered
        onTriggered: {
            if (reveal.overlay && reveal.edgeHovered)
                reveal.revealed = true;
        }
    }
    // The summoned popover never opened.
    Timer {
        interval: 1000
        running: reveal.summoned && !reveal.popupOpen
        onTriggered: reveal.summoned = false
    }
    Timer {
        id: hideTimer
        interval: reveal.hideDelay
        running: reveal.overlay && reveal.revealed && !reveal.interacting
        onTriggered: {
            if (!reveal.interacting)
                reveal.revealed = false;
        }
    }
}
