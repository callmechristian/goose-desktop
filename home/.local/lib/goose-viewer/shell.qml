//@ pragma AppId goose-viewer
import QtQuick
import Quickshell
import Quickshell.Io
import "style"

// The GoOSe image viewer, resident: quickshell --no-duplicate --path ~/.local/lib/goose-viewer/shell.qml
// It starts with no window at all (so a restart never pops one over a fullscreen game) and maps the
// window only when asked: `quickshell ipc --pid <pid> call viewer open '{"paths": [...], "index": 0}'`
// (goose-view, the helper, does that). Closing the window hides it, so the next open is instant.
// - One toplevel (FloatingWindow), app id and class "goose-viewer" (goose-viewer.desktop's
//   StartupWMClass), titled "<file name> - Viewer"; it shows in the dock and in Alt+Tab.
// - Viewer.qml is the whole UI; Helper.qml runs goose-view for the file work; ViewerSettings.qml
//   keeps the window size, background, sort and tile size in ~/.local/state/goose-viewer/settings.json.
// - $XDG_RUNTIME_DIR/goose-viewer/viewer.pid: line 1 the pid, line 2 "viewer" (what it serves), in a
//   private folder (700), written when the instance is up. The helper checks it before it relies on
//   this instance.
// - IPC target `viewer`: open(json) -> "ok" | "invalid", hide(), status() (JSON), and act(name) /
//   actArg(name, arg), the one door every key and button goes through (checks drive the viewer with it).
ShellRoot {
    id: shell

    property bool folderReady: false

    Helper {
        id: runner
    }
    ViewerSettings {
        id: store
        onRestored: {
            if (store.width > 0)
                window.implicitWidth = window.fitted(store.width, true);
            if (store.height > 0)
                window.implicitHeight = window.fitted(store.height, false);
        }
    }

    FloatingWindow {
        id: window
        title: viewer.title
        color: Theme.bg
        visible: false

        // The size at 100% interface size, kept on the screen (at 150% a 1280 px window would not fit a 1080 px panel).
        function fitted(base, wide) {
            const want = base;
            const room = window.screen ? (wide ? window.screen.width : window.screen.height) : 0;
            return room > 0 ? Math.min(want, room) : want;
        }
        implicitWidth: Math.min(GooseMetrics.px(1280), window.screen ? window.screen.width - 2 * Theme.s8 : GooseMetrics.px(1280))
        implicitHeight: Math.min(GooseMetrics.px(800), window.screen ? window.screen.height - 2 * Theme.s8 : GooseMetrics.px(800))
        minimumSize: Qt.size(GooseMetrics.px(720), GooseMetrics.px(440))

        onVisibleChanged: {
            viewer.shown = visible;
            if (!visible)
                viewer.fullscreen = false;
        }
        // Closed by the compositor (Super+Q, the title bar, Alt+F4): Quickshell drops the window but keeps
        // `visible` wanted, so every later show request was a no-op and the viewer never showed
        // again (2026-11-16). Hide the same way q does, which also tells Quickshell it is not wanted now.
        onClosed: viewer.hide()
        onFullscreenChanged: viewer.fullscreen = fullscreen
        // The size to remember: what the user dragged it to, not full screen.
        onWidthChanged: sizeLater.restart()
        onHeightChanged: sizeLater.restart()

        Viewer {
            id: viewer
            anchors.fill: parent
            helper: runner
            settings: store
            onShowRequested: window.visible = true
            onHideRequested: window.visible = false
            onFullscreenRequested: on => window.fullscreen = on
        }
    }

    Timer {
        id: sizeLater
        interval: 800
        onTriggered: {
            if (window.visible && !window.fullscreen && store.loaded && window.width > 0 && window.height > 0)
                store.remember({width: window.width, height: window.height});
        }
    }

    IpcHandler {
        target: "viewer"
        function open(json: string): string { return viewer.openFromIpc(json); }
        function hide(): string { viewer.hide(); return "ok"; }
        function status(): string {
            const state = JSON.parse(viewer.statusJson());
            state.pid = Quickshell.processId;
            state.folderReady = shell.folderReady;
            state.settingsLoaded = store.loaded;
            state.settingsWrites = store.writes;
            state.width = window.width;
            state.height = window.height;
            state.title = window.title;
            return JSON.stringify(state);
        }
        // Every key and button as a name, for checks and scripts: act("trash"), act("undo"), and with one
        // argument actArg("renameTo", "new.jpg"), actArg("setPercent", "400"), actArg("sort", "name").
        function act(name: string): string { return viewer.act(name, ""); }
        function actArg(name: string, arg: string): string { return viewer.act(name, arg); }
    }

    Process {
        running: true
        command: ["/bin/sh", "-c", "d=\"${XDG_RUNTIME_DIR:?}/goose-viewer\" && mkdir -p -m 700 \"$d\" && chmod 700 \"$d\" "
                  + "&& printf '%s\\n%s\\n' \"$PPID\" \"$1\" > \"$d/viewer.pid.$$\" && mv -f \"$d/viewer.pid.$$\" \"$d/viewer.pid\"",
                  "sh", "viewer"]
        onExited: code => shell.folderReady = code === 0
    }
}
