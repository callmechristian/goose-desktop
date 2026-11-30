pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Wayland
import "BackgroundPolicy.js" as Policy

// Process-wide wallpaper state shared by every output: settings, one Hyprland
// snapshot, lock, display and power state from the runtime helper, the idle
// hold, and the scene clocks. Each WallpaperOutput reads it; the hosting shell
// lists its outputs in `outputs`. Nothing here polls: Hyprland events schedule
// one IPC refresh, and the scene timer is armed only while some output animates.
Scope {
    id: controller

    // The shell sets these; tests point them at fixtures.
    property var outputs: []
    // An output whose window is being destroyed (a monitor unplugged) can stay
    // listed for a moment; it no longer has a selection.
    readonly property var liveOutputs: outputs.filter(function(output) {
        return !!output && !!output.selection;
    })
    property string configDir: "/home/xhr1s/.config/xhr1s-backgrounds"
    property string motionModeFile: "/home/xhr1s/.config/xhr1s-desktop/motion-mode"
    property var runtimeCommand: ["/home/xhr1s/.local/bin/desktop-background-runtime"]
    property var cursorCommand: ["/usr/bin/python3", "/home/xhr1s/.local/share/xhr1s-backgrounds/cursor_runtime.py"]
    // backgroundctl's built-in stills; sparse scenes draw over one.
    property string stillsDir: "/home/xhr1s/.local/share/xhr1s-backgrounds"
    property bool reduceMotion: Quickshell.env("GOOSE_REDUCE_MOTION") === "1"

    property var configuration: Policy.fallbackConfig()
    property string configError: "Configuration not loaded"
    property bool configAccepted: false
    property var runtimeState: Policy.unknownRuntime()
    property string runtimeError: "Runtime not started"
    // The desktop's motion setting: Settings > Motion writes subtle, reduced or
    // off; a missing or unreadable file means the default, subtle.
    property string globalMotionMode: "subtle"
    property var originWorkspaces: ({})
    property var sceneTimes: ({})
    property var effectTimes: ({})
    property var sceneSchedules: ({})
    property var impulses: []
    property real cursorX: -100000
    property real cursorY: -100000
    property bool cursorKnown: false
    property string cursorError: ""
    property real armedSceneDue: 0
    property bool schedulerBusy: false
    property int hyprlandRefreshes: 0

    readonly property bool globalMotionAllowed: globalMotionMode === "subtle" && !reduceMotion
    readonly property bool sceneTimerRunning: sceneTimer.running

    // One snapshot of the compositor in `hyprctl -j` shape (see BackgroundPolicy
    // outputView). Native Quickshell fields that follow events at once (active
    // workspace, a window's workspace and output, Wayland fullscreen and
    // maximized states) override the last IPC reply; the rest (monitor and
    // window geometry among it) comes from the refresh that every relevant
    // event schedules. Workspace references go through Policy.workspaceRef,
    // which covers Quickshell's placeholder ID until Hyprland's reply repairs it.
    readonly property var hypr: ({
        monitors: Hyprland.monitors.values.map(function(monitor) {
            var ipc = monitor.lastIpcObject || {};
            return { name: monitor.name, id: monitor.id,
                x: ipc.x, y: ipc.y, width: ipc.width, height: ipc.height, scale: ipc.scale,
                transform: ipc.transform, reserved: Policy.numberList(ipc.reserved, 4),
                activeWorkspace: Policy.workspaceRef(monitor.activeWorkspace, ipc.activeWorkspace),
                specialWorkspace: ipc.specialWorkspace || null };
        }),
        workspaces: Hyprland.workspaces.values.map(function(workspace) {
            var ipc = workspace.lastIpcObject || {};
            var reference = Policy.workspaceRef(workspace, ipc);
            return { id: reference.id, name: reference.name,
                monitor: workspace.monitor ? workspace.monitor.name : ipc.monitor,
                hasfullscreen: workspace.hasFullscreen === true };
        }),
        clients: Hyprland.toplevels.values.map(function(toplevel) {
            var ipc = toplevel.lastIpcObject || {};
            var wayland = toplevel.wayland;
            return { address: toplevel.address, mapped: ipc.mapped, hidden: ipc.hidden,
                pinned: ipc.pinned === true, fullscreen: ipc.fullscreen,
                at: Policy.numberList(ipc.at, 2), size: Policy.numberList(ipc.size, 2),
                monitor: toplevel.monitor ? toplevel.monitor.name : ipc.monitor,
                workspace: Policy.workspaceRef(toplevel.workspace, ipc.workspace),
                waylandMaximized: wayland ? wayland.maximized === true : false,
                waylandFullscreen: wayland ? wayland.fullscreen === true : false };
        })
    })

    readonly property bool anyAnimated: globalMotionAllowed && configuration.mode !== "off"
        && liveOutputs.some(function(output) { return Policy.isAnimated(output.selection.descriptor); })
    // Nobody is watching after this long without input: every output holds its
    // frame until the next input. Idle inhibitors (video playback, a game that
    // asks) count as activity. 0 turns the hold off.
    property int idleTimeoutSeconds: 600
    readonly property bool userIdle: idleMonitor.enabled && idleMonitor.isIdle
    // The runtime helper samples the lock, display power (and the lid) and the
    // power source. It runs while some output would animate but for those
    // states, so it also sees the end of a lock, a dark display or battery
    // power, and stops otherwise.
    readonly property bool needsRuntime: liveOutputs.some(function(output) { return output.wouldAnimate; })
    readonly property bool needsCursor: liveOutputs.some(function(output) { return output.cursorEligible; })
    readonly property var scenePlans: {
        var plans = {};
        liveOutputs.forEach(function(output) {
            if (!output.baseTimed && !output.effectTimed) return;
            var key = output.selection.key;
            var animation = output.selection.descriptor.animation || {};
            var interval = animation.frame_interval_ms;
            var override = Number.isInteger(interval) && interval >= 84 && interval <= 60000;
            var view = output.wallpaperItem;
            var gif = view && output.kind === "gif" ? view.animationItem : null;
            var loop = view && output.kind === "ascii-file" && view.asciiItem
                ? view.asciiItem.preparedLoop : null;
            if (!plans[key]) {
                plans[key] = {base: output.baseTimed, effects: output.effectTimed,
                    kind: output.kind, source: JSON.stringify(animation),
                    interval: override ? interval : 0, loop: loop,
                    gifCount: gif ? gif.frameCount : 0,
                    gifDuration: view ? view.gifDurationMs : 0};
            } else {
                plans[key].base = plans[key].base || output.baseTimed;
                plans[key].effects = plans[key].effects || output.effectTimed;
                if (!plans[key].loop && loop) plans[key].loop = loop;
                if (gif && gif.frameCount > 0) plans[key].gifCount = gif.frameCount;
                if (view && view.gifDurationMs > 0)
                    plans[key].gifDuration = view.gifDurationMs;
            }
        });
        return plans;
    }

    function monitorNamed(name: string): var {
        var monitors = Hyprland.monitors.values;
        for (var i = 0; i < monitors.length; ++i)
            if (monitors[i].name === name) return monitors[i];
        return null;
    }
    function timeFor(key: string): real { return Number(sceneTimes[key] || 0); }
    function effectTimeFor(key: string): real { return Number(effectTimes[key] || 0); }
    function impulsesFor(key: string): var {
        return impulses.filter(function(event) { return event.key === key; });
    }
    // A temporary Show Desktop workspace keeps the regular workspace's wallpaper.
    function rememberWorkspace(output: string, id: int, name: string): void {
        if (id > 0 && id <= 999 && !name.startsWith("mouse-free-") && originWorkspaces[output] !== id) {
            var origins = Object.assign({}, originWorkspaces);
            origins[output] = id;
            originWorkspaces = origins;
        }
    }
    function flowState(flowId: string, local: bool): var {
        return Policy.flowMotion(liveOutputs.filter(function(output) {
            return output.selection.flowId === flowId;
        }).map(function(output) { return output.ownReasons; }), local);
    }
    function pushImpulse(key: string, x: real, y: real, kind: string, dx: real, dy: real): void {
        var event = { key: key, x: x, y: y, kind: kind, dx: dx, dy: dy, timeMs: effectTimeFor(key) };
        var events = impulses.concat([event]);
        impulses = events.filter(function(item) { return item.kind === "click"; }).slice(-8)
            .concat(events.filter(function(item) { return item.kind !== "click"; }).slice(-64));
    }
    function clearPausedImpulses(): void {
        var active = {};
        liveOutputs.forEach(function(output) {
            if (output.activeTimed) active[output.selection.key] = true;
        });
        var kept = impulses.filter(function(event) { return active[event.key]; });
        if (kept.length !== impulses.length) impulses = kept;
    }

    // ---- Scene clocks. One single-shot timer serves every scene: it is armed
    // for the earliest due frame and stopped when nothing animates, so a paused
    // desktop runs no timer at all. A paused scene keeps its time; on resume it
    // continues from the frame it showed, without catching up wall time.
    function baseDelay(plan, schedule): int {
        if (plan.kind === "ascii-file" && !plan.interval && plan.loop && plan.loop.frames.length)
            return plan.loop.frames[schedule.frameIndex % plan.loop.frames.length].duration_ms;
        return plan.interval || 100;
    }
    function armSceneTimer(): void {
        var next = 0;
        Object.keys(sceneSchedules).forEach(function(key) {
            var schedule = sceneSchedules[key];
            if (schedule.base && (!next || schedule.baseDue < next)) next = schedule.baseDue;
            if (schedule.effects && (!next || schedule.effectDue < next)) next = schedule.effectDue;
        });
        if (!next) {
            sceneTimer.stop();
            armedSceneDue = 0;
            return;
        }
        if (sceneTimer.running && Math.abs(armedSceneDue - next) < 1) return;
        armedSceneDue = next;
        sceneTimer.interval = Math.max(1, Math.ceil(next - Date.now()));
        sceneTimer.restart();
    }
    function syncSceneSchedules(): void {
        if (schedulerBusy) return;
        schedulerBusy = true;
        var now = Date.now();
        var old = sceneSchedules;
        var schedules = {};
        var times = Object.assign({}, sceneTimes);
        var effects = Object.assign({}, effectTimes);
        var resetKeys = {};
        var resetTimes = false;
        Object.keys(old).forEach(function(key) {
            if (!scenePlans[key]) schedules[key] = Object.assign({}, old[key],
                {base: false, effects: false, baseDue: 0, effectDue: 0});
        });
        Object.keys(scenePlans).forEach(function(key) {
            var plan = scenePlans[key];
            var previous = old[key];
            var changed = !previous || previous.source !== plan.source || previous.kind !== plan.kind;
            var schedule = changed
                ? {source: plan.source, kind: plan.kind, frameIndex: 0, loopCycle: 0,
                   base: false, effects: false, baseDue: 0, effectDue: 0,
                   interval: plan.interval, lastBaseAt: 0}
                : Object.assign({}, previous);
            if (changed) {
                times[key] = 0;
                effects[key] = 0;
                resetTimes = true;
                if (previous) resetKeys[key] = true;
            }
            var intervalChanged = schedule.interval !== plan.interval;
            schedule.interval = plan.interval;
            if (plan.base && (!schedule.base || intervalChanged)) {
                schedule.baseDue = now + baseDelay(plan, schedule);
                if (!schedule.base) schedule.lastBaseAt = 0;
            }
            if (plan.effects && !schedule.effects)
                schedule.effectDue = now + 100;
            schedule.base = plan.base;
            schedule.effects = plan.effects;
            if (!plan.base) schedule.baseDue = 0;
            if (!plan.effects) schedule.effectDue = 0;
            schedules[key] = schedule;
        });
        sceneSchedules = schedules;
        if (resetTimes) {
            sceneTimes = times;
            effectTimes = effects;
        }
        if (Object.keys(resetKeys).length) {
            impulses = impulses.filter(function(event) { return !resetKeys[event.key]; });
        }
        schedulerBusy = false;
        armSceneTimer();
        if (Object.keys(resetKeys).length) Qt.callLater(controller.syncSceneSchedules);
    }
    function processSceneTick(): void {
        if (schedulerBusy) return;
        schedulerBusy = true;
        armedSceneDue = 0;
        var now = Date.now();
        var schedules = Object.assign({}, sceneSchedules);
        var times = Object.assign({}, sceneTimes);
        var effects = Object.assign({}, effectTimes);
        Object.keys(schedules).forEach(function(key) {
            var plan = scenePlans[key];
            if (!plan) return;
            var schedule = Object.assign({}, schedules[key]);
            if (schedule.base && schedule.baseDue <= now) {
                if (plan.kind === "ascii-file" && plan.loop && plan.loop.frames.length) {
                    var index = schedule.frameIndex % plan.loop.frames.length;
                    times[key] = (times[key] || 0) + plan.loop.frames[index].duration_ms;
                    schedule.frameIndex = (index + 1) % plan.loop.frames.length;
                } else if (plan.kind === "gif" && plan.interval && plan.gifCount > 0) {
                    schedule.frameIndex = (schedule.frameIndex + 1) % plan.gifCount;
                    if (schedule.frameIndex === 0) schedule.loopCycle += 1;
                    var duration = plan.gifDuration > 0 ? plan.gifDuration : plan.gifCount * 100;
                    times[key] = (schedule.loopCycle * plan.gifCount + schedule.frameIndex + 0.5)
                        * duration / plan.gifCount;
                } else if (plan.kind === "gif") {
                    times[key] = (times[key] || 0) + (schedule.lastBaseAt
                        ? Math.min(250, Math.max(0, now - schedule.lastBaseAt)) : 100);
                } else {
                    times[key] = (times[key] || 0) + Math.min(baseDelay(plan, schedule), 100);
                }
                schedule.lastBaseAt = now;
                schedule.baseDue = now + baseDelay(plan, schedule);
            }
            if (schedule.effects && schedule.effectDue <= now) {
                effects[key] = (effects[key] || 0) + 100;
                schedule.effectDue = now + 100;
            }
            schedules[key] = schedule;
        });
        sceneSchedules = schedules;
        sceneTimes = times;
        effectTimes = effects;
        var retained = impulses.filter(function(event) {
            return scenePlans[event.key] && scenePlans[event.key].effects
                && (effects[event.key] || 0) - event.timeMs <= 5000;
        });
        if (retained.length !== impulses.length) impulses = retained;
        schedulerBusy = false;
        syncSceneSchedules();
    }
    // Plans change while bindings evaluate (a pause, a new source). Apply them
    // once that evaluation has finished rather than in the middle of it.
    onScenePlansChanged: Qt.callLater(controller.syncSceneSchedules)

    function resetRuntime(reason: string): void {
        runtimeState = Policy.unknownRuntime();
        runtimeError = reason;
    }
    // Lock, display and power state go stale while the helper is stopped, so
    // they return to unknown (which never pauses) and the next sample replaces
    // them.
    function syncRuntime(): void {
        runtimeRetry.stop();
        if (!needsRuntime) resetRuntime("Motion not currently eligible");
        else if (!runtime.running) runtimeError = "Waiting for runtime status";
        runtime.running = needsRuntime;
    }
    // Deferred: output reasons are still evaluating when this changes.
    onNeedsRuntimeChanged: Qt.callLater(controller.syncRuntime)
    onNeedsCursorChanged: {
        cursorRetry.stop();
        cursorProcess.running = needsCursor;
        if (!needsCursor) {
            cursorKnown = false; cursorX = -100000; cursorY = -100000; cursorError = "";
        }
    }

    // ---- Hyprland. Window, workspace and monitor events schedule a snapshot
    // refresh shortly after (coalescing bursts); a second, later refresh
    // catches state Hyprland settles after its first event. Neither timer runs
    // between events.
    // Hyprland has no event for a window resizing itself; a borderless game
    // that grows to fill its output is seen at its next open, focus or mode
    // change (activewindowv2 covers focus).
    readonly property var refreshEvents: ({
        workspace: true, workspacev2: true, focusedmon: true, focusedmonv2: true, activewindowv2: true,
        fullscreen: true, openwindow: true, closewindow: true, movewindow: true, movewindowv2: true,
        changefloatingmode: true, activespecial: true, activespecialv2: true,
        monitoradded: true, monitoraddedv2: true, monitorremoved: true, monitorremovedv2: true,
        moveworkspace: true, moveworkspacev2: true, renameworkspace: true,
        createworkspace: true, createworkspacev2: true, destroyworkspace: true, destroyworkspacev2: true,
        pin: true, minimized: true, configreloaded: true
    })
    function refreshHyprland(): void {
        hyprlandRefreshes += 1;
        Hyprland.refreshMonitors();
        Hyprland.refreshWorkspaces();
        Hyprland.refreshToplevels();
    }
    Timer {
        id: hyprlandRefresh
        interval: 60
        onTriggered: controller.refreshHyprland()
    }
    Timer {
        id: hyprlandSettle
        interval: 600
        onTriggered: controller.refreshHyprland()
    }
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (controller.refreshEvents[event.name] !== true) return;
            if (!hyprlandRefresh.running) hyprlandRefresh.start();
            hyprlandSettle.restart();
        }
    }

    Component.onCompleted: {
        refreshHyprland();
        syncRuntime();
    }

    FileView {
        id: configFile
        path: controller.configDir + "/config.json"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            try {
                controller.configuration = Policy.parseConfig(text());
                controller.configError = "";
                controller.configAccepted = true;
            } catch (error) {
                controller.configError = String(error);
                if (!controller.configAccepted) lastGoodFile.reload();
            }
        }
        onLoadFailed: {
            controller.configError = "Background configuration unavailable";
            if (!controller.configAccepted) lastGoodFile.reload();
        }
    }
    FileView {
        id: lastGoodFile
        path: controller.configDir + "/config.last-good.json"
        watchChanges: false
        printErrors: false
        onLoaded: {
            if (controller.configAccepted) return;
            try {
                controller.configuration = Policy.parseConfig(text());
                controller.configError = "Using last-good background settings";
            } catch (error) { controller.configError = "Background settings and last-good copy are invalid"; }
        }
    }
    FileView {
        path: controller.motionModeFile
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            var value = text().trim();
            controller.globalMotionMode = ["subtle", "reduced", "off"].indexOf(value) !== -1 ? value : "subtle";
        }
        onLoadFailed: controller.globalMotionMode = "subtle"
    }

    Process {
        id: runtime
        command: controller.runtimeCommand
        stdout: SplitParser {
            onRead: data => {
                try { controller.runtimeState = Policy.parseRuntime(data); controller.runtimeError = ""; }
                catch (error) { controller.resetRuntime("Invalid runtime status"); }
            }
        }
        onRunningChanged: {
            if (!running) {
                controller.resetRuntime(controller.needsRuntime ? "Runtime stopped" : "Motion not currently eligible");
                if (controller.needsRuntime) runtimeRetry.restart();
            }
        }
    }
    Timer {
        id: runtimeRetry
        interval: 5000
        onTriggered: { if (controller.needsRuntime && !runtime.running) runtime.running = true; }
    }

    Process {
        id: cursorProcess
        command: controller.cursorCommand
        stdout: SplitParser {
            onRead: data => {
                try {
                    var point = JSON.parse(data);
                    if (Number.isFinite(point.x) && Number.isFinite(point.y)) {
                        controller.cursorX = point.x;
                        controller.cursorY = point.y;
                        controller.cursorKnown = true;
                        controller.cursorError = "";
                        var trailed = {};
                        controller.liveOutputs.forEach(function(output) {
                            var rect = output.outputRect;
                            if (!rect || !output.cursorEligible
                                    || output.selection.descriptor.interaction.cursor !== "trail"
                                    || trailed[output.selection.key]
                                    || point.x < rect.x || point.y < rect.y
                                    || point.x >= rect.x + rect.width || point.y >= rect.y + rect.height) return;
                            trailed[output.selection.key] = true;
                            controller.pushImpulse(output.selection.key, point.x, point.y, "cursor", 0, 0);
                        });
                    } else { controller.cursorKnown = false; controller.cursorError = "Cursor position unavailable"; }
                } catch (error) { controller.cursorKnown = false; controller.cursorError = "Invalid cursor status"; }
            }
        }
        onRunningChanged: {
            if (!running) {
                controller.cursorKnown = false;
                if (controller.needsCursor) {
                    controller.cursorError = "Cursor feed stopped";
                    cursorRetry.restart();
                }
            }
        }
    }
    Timer {
        id: cursorRetry
        interval: 3000
        onTriggered: { if (controller.needsCursor && !cursorProcess.running) cursorProcess.running = true; }
    }

    Timer {
        id: sceneTimer
        repeat: false
        onTriggered: controller.processSceneTick()
    }

    IdleMonitor {
        id: idleMonitor
        enabled: controller.anyAnimated && controller.idleTimeoutSeconds > 0
        timeout: Math.max(1, controller.idleTimeoutSeconds)
        respectInhibitors: true
    }

    IpcHandler {
        target: "background"
        function status(): string {
            return JSON.stringify({ name: controller.configuration.default.name,
                mode: controller.configuration.mode, motion: controller.globalMotionMode,
                anyAnimated: controller.anyAnimated, runtimeNeeded: controller.needsRuntime,
                cursorFeed: cursorProcess.running, cursorError: controller.cursorError,
                configError: controller.configError, idle: controller.userIdle,
                idleTimeoutSeconds: controller.idleTimeoutSeconds,
                runtimeRunning: runtime.running, runtime: controller.runtimeState,
                runtimeError: controller.runtimeError,
                sceneTimerRunning: sceneTimer.running, hyprlandRefreshes: controller.hyprlandRefreshes,
                outputs: controller.liveOutputs.map(function(output) { return output.report(); }) });
        }
    }
}
