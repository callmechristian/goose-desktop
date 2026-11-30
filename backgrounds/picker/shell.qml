import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import "style"
import "PickerModel.js" as Model

// Backgrounds (desktop-background-picker; Settings > Desktop > Backgrounds).
// PickerView is the whole window; this file connects it to the session:
//   - Hyprland's monitors and workspaces, for the target list and the previews
//   - the desktop-background CLI: `status --json`, and the commands an Apply or an
//     action runs, one at a time (a failure stops the rest and is shown)
//   - the file and color choosers
//   - the `background-picker` IPC target: `open workspace:N|default|flow:ID|motion|current`,
//     which the launcher calls on a picker that is already open
// Tests point GOOSE_BACKGROUND_CLI at a wrapper with a scratch config, and
// GOOSE_BACKGROUND_CONFIG at that config so changes made elsewhere reload here.
ApplicationWindow {
    id: win

    readonly property string home: Quickshell.env("HOME") || "/home/xhr1s"
    readonly property string cli: Quickshell.env("GOOSE_BACKGROUND_CLI") || home + "/.local/bin/desktop-background"
    readonly property string assetsDir: Quickshell.env("GOOSE_BACKGROUND_ASSETS")
        || (Quickshell.env("XDG_DATA_HOME") || home + "/.local/share") + "/xhr1s-backgrounds"
    readonly property string configPath: Quickshell.env("GOOSE_BACKGROUND_CONFIG")
        || (Quickshell.env("XDG_CONFIG_HOME") || home + "/.config") + "/xhr1s-backgrounds/config.json"
    // Opens at 1000 × 760 at 100% interface size, scaled with it and kept on the screen.
    readonly property size baseSize: Qt.size(1000, 760)
    readonly property alias picker: view        // for checks (validation/check_picker_live.py)

    property var queue: []
    property int queueIndex: 0
    property string queueLabel: ""
    property string queueKind: ""
    property string queueAfter: ""
    property string showAfterLoad: ""
    property bool reloadPending: false

    function fitted(base, room) {
        const want = GooseMetrics.px(base)
        return !(room > 0) ? want : Math.min(want, room - 2 * Theme.s8)
    }
    // Runs CLI commands in order; a failure stops the rest.
    function run(commands, label, kind, after) {
        if (view.busy || commands.length === 0)
            return
        view.applyError = ""
        view.doneText = ""
        queue = commands
        queueIndex = 0
        queueLabel = label
        queueKind = kind
        queueAfter = after || ""
        view.busyKind = kind
        view.busy = true
        startNext()
    }
    function startNext() {
        if (queueIndex >= queue.length) {
            finish(true, "")
            return
        }
        runner.command = [cli, "--no-notify"].concat(queue[queueIndex])
        runner.exitSeen = false
        runner.running = true
    }
    // Quickshell's Process emits no `exited` for a program that can't start (missing, not
    // executable): only `running` turns false. Without this the page would wait forever.
    function checkStarted(process, failed) {
        Qt.callLater(() => {
            if (!process.running && !process.exitSeen)
                failed()
        })
    }
    function finish(ok, message) {
        const kind = queueKind
        queue = []
        view.busy = false
        view.busyKind = ""
        if (ok) {
            view.doneText = queueLabel
            doneTimer.restart()
            if (kind === "apply" || kind === "replace")
                view.applied()
            showAfterLoad = queueAfter
        } else {
            view.applyError = message
        }
        loadStatus()
    }
    function loadStatus() {
        if (statusLoader.running) {
            reloadPending = true
        } else {
            statusLoader.exitSeen = false
            statusLoader.running = true
        }
    }
    // A CLI message without its "backgroundctl: " prefix.
    function cleanError(text) {
        return String(text || "").trim().split("\n").filter(line => line.trim().length > 0).slice(-3)
            .map(line => line.replace(/^backgroundctl:\s*/, "")).join(" ").slice(0, 600)
    }
    function hexOf(value) {
        const byte = channel => {
            const text = Math.round(channel * 255).toString(16).toUpperCase()
            return text.length < 2 ? "0" + text : text
        }
        return "#" + byte(value.r) + byte(value.g) + byte(value.b)
    }

    width: fitted(baseSize.width, Screen.width)
    height: fitted(baseSize.height, Screen.height)
    minimumWidth: Math.min(GooseMetrics.px(420), Screen.desktopAvailableWidth)
    minimumHeight: Math.min(GooseMetrics.px(480), Screen.desktopAvailableHeight)
    visible: true
    title: "Backgrounds"
    color: Theme.bg
    font.family: Theme.font
    font.pixelSize: Theme.fontBody

    onClosing: close => {
        if (view.busy || !view.confirmClose())
            close.accepted = false
        else
            Qt.quit()
    }
    onActiveFocusItemChanged: view.revealFocus(activeFocusItem)
    Component.onCompleted: {
        Hyprland.refreshMonitors()
        Hyprland.refreshWorkspaces()
        loadStatus()
    }

    PickerView {
        id: view
        anchors.fill: parent
        focus: true
        // Hyprland only focuses a window on a workspace that is on screen.
        seen: win.active
        assetsDir: win.assetsDir
        initialTarget: Quickshell.env("GOOSE_BACKGROUND_TARGET") || ""
        focusedWorkspace: {
            const focused = Hyprland.focusedWorkspace
            const id = Model.workspaceId(focused, focused ? focused.lastIpcObject : null)
            return focused && Model.regularWorkspace(id, focused.name) ? id : 0
        }
        // Regular workspaces only: not special ones, nor the temporary show-desktop ones.
        workspaces: Hyprland.workspaces.values.map(workspace => {
            const ipc = workspace.lastIpcObject || {}
            return {id: Model.workspaceId(workspace, ipc), name: String(workspace.name || ipc.name || ""),
                    monitor: workspace.monitor ? workspace.monitor.name : String(ipc.monitor || "")}
        }).filter(workspace => Model.regularWorkspace(workspace.id, workspace.name))
        monitors: Hyprland.monitors.values.map(monitor => {
            const ipc = monitor.lastIpcObject || {}
            const scale = monitor.scale > 0 ? monitor.scale : 1
            const active = monitor.activeWorkspace
            const id = Model.workspaceId(active, ipc.activeWorkspace)
            return {name: monitor.name, model: String(ipc.model || ""), x: monitor.x, y: monitor.y,
                    width: Math.round(monitor.width / scale), height: Math.round(monitor.height / scale),
                    workspace: Model.regularWorkspace(id, active ? active.name : "") ? id : 0, focused: monitor.focused}
        })
        onRunCommands: (commands, label, kind, after) => win.run(commands, label, kind, after)
        onChooseFile: kind => {
            chooser.kind = kind
            chooser.open()
        }
        onChooseColor: (field, current) => {
            colorChooser.field = field
            colorChooser.selectedColor = current
            colorChooser.open()
        }
        onRetryLoad: {
            view.loadError = ""
            win.loadStatus()
        }
        onDismissError: view.applyError = ""
        onCloseRequested: if (!view.busy) Qt.quit()
    }

    // Hyprland's own replies (lastIpcObject) back the IDs above: refresh them after the events that
    // move workspaces between screens, as the wallpaper does.
    Timer {
        id: hyprlandRefresh
        interval: 80
        onTriggered: {
            Hyprland.refreshMonitors()
            Hyprland.refreshWorkspaces()
        }
    }
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (/^(workspace|workspacev2|focusedmon|focusedmonv2|createworkspace|createworkspacev2|destroyworkspace|destroyworkspacev2|moveworkspace|moveworkspacev2|renameworkspace|monitoradded|monitoraddedv2|monitorremoved|monitorremovedv2|configreloaded)$/.test(event.name))
                hyprlandRefresh.restart()
        }
    }

    Timer {
        id: doneTimer
        interval: 4000
        onTriggered: view.doneText = ""
    }

    IpcHandler {
        target: "background-picker"
        // Shows a target: workspace:N, default, flow:ID or motion ("current" only raises the
        // window). Not `show`: Quickshell's `ipc show` would swallow the call.
        function open(target: string): void {
            if (/^(workspace:[1-9][0-9]{0,2}|default|motion|flow:[A-Za-z0-9_-]{1,40})$/.test(target))
                view.showTarget(target)
            win.raise()
            win.requestActivate()
        }
        function status(): string {
            return JSON.stringify({loaded: view.loaded, target: view.targetKey, page: view.page, dirty: view.dirty,
                                   busy: view.busy, error: view.applyError || view.loadError})
        }
    }

    // Changes made elsewhere (the dock's desktop tools, the CLI) reload the status.
    FileView {
        path: win.configPath
        watchChanges: true
        printErrors: false
        onFileChanged: win.loadStatus()
    }

    Process {
        id: runner
        property bool exitSeen: false
        stdout: StdioCollector {}
        stderr: StdioCollector { id: runnerErrors }
        onRunningChanged: {
            if (!running && !exitSeen)
                win.checkStarted(runner, () => {
                    if (view.busy)
                        win.finish(false, "The background tool couldn't start. Check that " + win.cli + " is installed.")
                })
        }
        onExited: code => {
            exitSeen = true
            if (code !== 0) {
                win.finish(false, win.cleanError(runnerErrors.text)
                           || "The background wasn't saved. Check the file or the settings and try again.")
                return
            }
            win.queueIndex += 1
            Qt.callLater(win.startNext)
        }
    }
    Process {
        id: statusLoader
        property bool exitSeen: false
        command: [win.cli, "--no-notify", "status", "--json"]
        stdout: StdioCollector { id: statusOutput }
        stderr: StdioCollector { id: statusErrors }
        onRunningChanged: {
            if (!running && !exitSeen)
                win.checkStarted(statusLoader, () => {
                    if (!view.loaded)
                        view.loadError = "The background tool couldn't start. Check that " + win.cli + " is installed."
                    if (win.reloadPending) {
                        win.reloadPending = false
                        Qt.callLater(win.loadStatus)
                    }
                })
        }
        onExited: code => {
            exitSeen = true
            if (code !== 0) {
                if (!view.loaded)
                    view.loadError = win.cleanError(statusErrors.text) || "The background settings could not be read."
            } else {
                try {
                    const data = JSON.parse(statusOutput.text)
                    if ((data.version !== 2 && data.version !== 3) || !data.default || !data.workspaces || !data.flows)
                        throw new Error("unsupported settings")
                    view.loadError = ""
                    view.config = data
                    if (win.showAfterLoad) {
                        view.switchTo(win.showAfterLoad)
                        win.showAfterLoad = ""
                    }
                } catch (error) {
                    if (!view.loaded)
                        view.loadError = "The background settings could not be read."
                }
            }
            if (win.reloadPending) {
                win.reloadPending = false
                Qt.callLater(win.loadStatus)
            }
        }
    }

    FileDialog {
        id: chooser
        property string kind: "image"
        parentWindow: win
        title: ({image: "Choose an image", gif: "Choose a GIF", loop: "Choose an ASCII loop", model: "Choose a 3D model"})[kind]
        fileMode: FileDialog.OpenFile
        currentFolder: "file://" + win.home
        nameFilters: kind === "image" ? ["Images (*.png *.jpg *.jpeg *.webp)", "All files (*)"]
            : kind === "gif" ? ["GIF animations (*.gif)", "All files (*)"]
            : kind === "loop" ? ["ASCII loops (*.asciiwall)", "All files (*)"]
            : ["3D models (*.obj *.stl *.gltf *.glb)", "All files (*)"]
        onAccepted: {
            const url = selectedFile.toString()
            if (!url.startsWith("file:///")) {
                view.applyError = "Choose a file stored on this computer."
                return
            }
            view.fileChosen(kind, decodeURIComponent(url.slice(7)))
        }
    }
    ColorDialog {
        id: colorChooser
        property string field: ""
        parentWindow: win
        title: "Choose a color"
        onAccepted: view.colorChosen(field, win.hexOf(selectedColor))
    }
}
