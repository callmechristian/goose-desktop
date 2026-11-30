//@ pragma AppId goose-taskmanager
import QtQuick
import Quickshell
import Quickshell.Io
import "StartupModel.js" as StartupModel
import "style"

// GoOSe Task Manager: a floating window around TaskManager (all the UI and logic live there, so
// fixtures can host it in any window). Closing the window quits the app.
//
// It opens on the page named by GOOSE_TASKMANAGER_PAGE (desktop-taskmanager --page sets it): apps,
// processes, startup, services, cpu, memory, gpu, disk or network. A running window is steered by
// `quickshell ipc call taskmanager show <page>`; an unknown name changes nothing.
ShellRoot {
    FloatingWindow {
        id: window
        title: "GoOSe Task Manager"
        color: Theme.bg
        visible: true
        // Opens at 1120 x 740 at 100% interface size, scaled with it and kept on the screen
        // (at 150% it would not fit a 1080 px panel).
        function fitted(base, room) {
            const want = GooseMetrics.px(base);
            return room > 0 ? Math.min(want, room - 2 * Theme.s8) : want;
        }
        implicitWidth: fitted(1120, window.screen ? window.screen.width : 0)
        implicitHeight: fitted(740, window.screen ? window.screen.height : 0)
        // Tall enough for the sidebar: Apps, Processes, Startup, Services, the five resources and the footer.
        minimumSize: Qt.size(GooseMetrics.px(420), GooseMetrics.px(600))
        onVisibleChanged: if (!visible) Qt.quit()

        TaskManager {
            id: app
            anchors.fill: parent
            page: StartupModel.pageId(Quickshell.env("GOOSE_TASKMANAGER_PAGE")) || "apps"
            onCloseRequested: window.visible = false
        }
    }

    IpcHandler {
        target: "taskmanager"
        function status(): string { return JSON.stringify(app.statusSnapshot()); }
        // Goes to a page: "ok" with the page id, "unavailable" with it when the sampler has no such backend, or "unknown";
        // nothing changes in the last two. The caller (desktop-taskmanager)
        // raises the window; this only navigates.
        function show(page: string): string {
            const id = StartupModel.pageId(page);
            if (id === "")
                return "unknown";
            // A page the sampler doesn't offer is skipped by go(): say so, so the caller isn't told "ok".
            if (!app.pageAvailable(id))
                return "unavailable " + id;
            app.go(id);
            return "ok " + id;
        }
    }
}
