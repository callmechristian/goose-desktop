import QtQuick
import Quickshell
import Quickshell.Io

// The dock's NotificationModel under a private Quickshell, against a private goose-notify: the
// test (tests/test_notify.py) drives it over IPC and reads what it shows.
ShellRoot {
    id: root
    property var results: []
    NotificationModel {
        id: model
    }
    Connections {
        target: model
        function onInvokeFinished(id, action, result) { root.results = root.results.concat([id + " " + action + " " + result]); }
    }
    IpcHandler {
        target: "model"
        function state(): string {
            return JSON.stringify({pid: model.instancePid, modes: model.modes, unseen: model.unseen, quiet: model.quiet,
                                   manual: model.manualQuiet, gameBanners: model.gameBanners, reason: model.reason, error: model.error, results: root.results,
                                   entries: model.entries.map(e => ({id: e.id, active: e.active, suppressed: e.suppressed === true,
                                                                     app: e.app, count: e.count || 0}))});
        }
        function gaming(on: bool): void { model.gaming = on; }
        function view(on: bool): void { model.viewing = on; }
        function toggle(): void { model.toggle(); }
        function toggleGameBanners(): void { model.toggleGameBanners(); }
        function dismiss(id: int): void { model.dismiss(id); }
        function invoke(id: int, action: string): string { return model.invoke(id, action) ? "queued" : "refused"; }
        function open(id: int): string { return model.openSender(id) ? "queued" : "refused"; }
    }
}
