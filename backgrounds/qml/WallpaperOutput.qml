pragma ComponentBehavior: Bound
import QtQuick
import Quickshell.Hyprland
import "BackgroundPolicy.js" as Policy

// The wallpaper of one output (a monitor connector such as eDP-1). It picks
// the wallpaper for the output's workspace, decides from the controller's
// Hyprland snapshot whether that wallpaper can be seen, and animates when it
// can, unless a setting, battery power or idle time holds it (see
// BackgroundPolicy outputReasons). Focus plays no part: an unfocused monitor
// that shows its desktop keeps moving.
Item {
    id: output
    required property var controller
    required property string outputName
    // The shell passes Hyprland.monitorFor(screen): Quickshell only tracks the
    // monitors something asks for. Without it the output finds its monitor by name.
    property var hyprlandMonitor: null

    property real lastDragX: 0
    property real lastDragY: 0
    property real lastDragAt: 0

    readonly property var monitor: hyprlandMonitor || controller.monitorNamed(outputName)
    readonly property var view: Policy.outputView(outputName, controller.hypr)
    readonly property int activeWorkspaceId: view.workspaceId
    readonly property string activeWorkspaceName: view.workspaceName
    readonly property int effectiveWorkspaceId: Policy.effectiveWorkspaceId(view,
        controller.originWorkspaces[outputName])
    readonly property var selection: Policy.resolve(controller.configuration, effectiveWorkspaceId)
    readonly property var wallpaperItem: wallpaper
    readonly property var outputRect: Policy.outputRect(monitor)
    readonly property var canvasRect: selection.flowId
        ? Policy.flowCanvas(controller.configuration, selection.flowId, Hyprland.monitors.values)
        : outputRect
    // This output's own reasons; a Flow group combines its members' reasons.
    readonly property var ownReasons: Policy.outputReasons({
        config: controller.configuration, descriptor: selection.descriptor,
        workspaceId: effectiveWorkspaceId, view: view, runtime: controller.runtimeState,
        globalMotion: controller.globalMotionAllowed, idle: controller.userIdle, output: outputName })
    readonly property var flow: selection.flowId ? controller.flowState(selection.flowId, false) : null
    readonly property var pauseReasons: Policy.pauseReasons(ownReasons, flow)
    readonly property bool motionAllowed: pauseReasons.length === 0
    // Would animate if the session were unlocked and the display on.
    readonly property bool wouldAnimate: ownReasons.eligible
        && (!selection.flowId || controller.flowState(selection.flowId, true).runs)
    readonly property string kind: Policy.animationKind(selection.descriptor)
    readonly property bool activeAscii: motionAllowed
        && wallpaper.gridStatus.sourceLoaded === true
        && (kind === "ascii-preset" || kind === "ascii-3d" || kind === "ascii-file")
    readonly property bool rasterClickEligible: motionAllowed
        && (kind === "none" || kind === "gif")
        && wallpaper.posterStatus === Image.Ready
        && outputRect !== null && canvasRect !== null
        && selection.descriptor.interaction
        && selection.descriptor.interaction.level !== "off"
        && selection.descriptor.interaction.input_mode === "desktop"
        && (selection.descriptor.interaction.click === "ripple"
            || selection.descriptor.interaction.click === "burst")
    readonly property int rasterClickLifetimeMs: selection.descriptor.interaction.click === "burst"
        ? Math.min(selection.descriptor.interaction.decay_ms, 650)
        : selection.descriptor.interaction.decay_ms
    readonly property bool rasterRippleActive: rasterClickEligible
        && controller.impulsesFor(selection.key).some(function(event) {
            var age = controller.effectTimeFor(selection.key) - event.timeMs;
            return event.kind === "click" && age >= 0 && age < rasterClickLifetimeMs;
        })
    readonly property var animationOptions: selection.descriptor.animation.options || ({})
    readonly property bool baseTimed: (activeAscii && (kind === "ascii-file"
        || kind === "ascii-preset" && Number(animationOptions.motion_rate !== undefined
            ? animationOptions.motion_rate : animationOptions.speed !== undefined
            ? animationOptions.speed : 1) !== 0
        || kind === "ascii-3d" && Number(animationOptions.spin_deg_s !== undefined
            ? animationOptions.spin_deg_s : 18) !== 0))
        || (motionAllowed && kind === "gif" && wallpaper.animationLoaded
            && wallpaper.animationItem.frameCount > 1)
    readonly property bool effectTimed: motionAllowed && controller.impulsesFor(selection.key).length > 0
    readonly property bool activeTimed: baseTimed || effectTimed
    onActiveTimedChanged: { if (!activeTimed) controller.clearPausedImpulses(); }
    readonly property bool cursorEligible: activeAscii
        && selection.descriptor.interaction && selection.descriptor.interaction.level !== "off"
        && selection.descriptor.interaction.cursor !== "none"
    readonly property bool asciiInputEligible: activeAscii
        && outputRect !== null && canvasRect !== null
        && selection.descriptor.interaction && selection.descriptor.interaction.level !== "off"
        && selection.descriptor.interaction.input_mode === "desktop"
        && (selection.descriptor.interaction.click !== "none"
            || selection.descriptor.interaction.drag !== "none")
    readonly property bool inputEnabled: asciiInputEligible || rasterClickEligible

    onActiveWorkspaceIdChanged: controller.rememberWorkspace(outputName, activeWorkspaceId, activeWorkspaceName)
    onActiveWorkspaceNameChanged: controller.rememberWorkspace(outputName, activeWorkspaceId, activeWorkspaceName)
    Component.onCompleted: controller.rememberWorkspace(outputName, activeWorkspaceId, activeWorkspaceName)

    function report(): var {
        var gif = kind === "gif" && wallpaper.animationItem ? wallpaper.animationItem : null;
        var ascii = (kind === "ascii-preset" || kind === "ascii-file" || kind === "ascii-3d")
            ? wallpaper.asciiItem : null;
        var selectedAnimation = selection.descriptor.animation || {};
        var override = Number.isInteger(selectedAnimation.frame_interval_ms)
            ? selectedAnimation.frame_interval_ms : 0;
        var sourceTimed = kind === "gif" || kind === "ascii-file";
        var schedule = controller.sceneSchedules[selection.key] || null;
        return { monitor: outputName, workspaceId: effectiveWorkspaceId,
            source: selection.descriptor.name, kind: kind, flow: selection.flowId, key: selection.key,
            active: wallpaper.animationPlaying, animationLoaded: wallpaper.animationLoaded,
            animationStatus: wallpaper.animationStatus, posterStatus: wallpaper.posterStatus,
            sceneTimeMs: controller.timeFor(selection.key),
            frameSchedule: {interval: kind === "none" ? null
                : override || (sourceTimed ? "source" : 100),
                nextDueInMs: schedule && schedule.base
                    ? Math.max(0, Math.ceil(schedule.baseDue - Date.now())) : null},
            pauseReasons: pauseReasons, grid: wallpaper.gridStatus, inputEnabled: inputEnabled,
            rasterRippleGlyphCount: wallpaper.rasterRippleGlyphCount,
            gif: gif ? {error: gif.error, currentFrame: gif.currentFrame,
                frameCount: gif.frameCount, decoderActive: gif.decoderActive,
                sharedViewers: gif.sharedViewers, decodedFrames: gif.decodedFrames,
                retainedBytes: gif.retainedBytes} : null,
            renderer: ascii ? {generatedFrames: ascii.renderedFrames, scene: ascii.frameScene,
                frameTimeMs: ascii.frameTimeMs,
                nativeBuiltFrames: ascii.nativeBuiltFrames,
                drawnCells: ascii.nativeDrawnCells,
                lastNativeBuildMs: ascii.nativeLastBuildMs,
                origin: [ascii.frameData.originX, ascii.frameData.originY],
                output: [ascii.outputX, ascii.outputY], canvas: [ascii.canvasX, ascii.canvasY,
                    ascii.canvasWidth, ascii.canvasHeight],
                gridRect: [ascii.gridRect.x, ascii.gridRect.y, ascii.gridRect.width, ascii.gridRect.height],
                size: [ascii.width, ascii.height]} : null,
            workspace: view };
    }

    WallpaperView {
        id: wallpaper
        anchors.fill: parent
        posterPath: output.selection.descriptor.poster
        stillsDir: output.controller.stillsDir
        animation: output.selection.descriptor.animation
        sceneKey: output.selection.key
        grade: output.selection.descriptor.grade || Policy.defaultGrade()
        interaction: output.selection.descriptor.interaction || Policy.defaultInteraction()
        motionAllowed: output.motionAllowed
        baseMotionActive: output.baseTimed
        sceneTimeMs: output.controller.timeFor(output.selection.key)
        effectTimeMs: output.controller.effectTimeFor(output.selection.key)
        outputRect: output.outputRect
        canvasRect: output.canvasRect
        cursorX: output.controller.cursorKnown ? output.controller.cursorX : -100000
        cursorY: output.controller.cursorKnown ? output.controller.cursorY : -100000
        impulses: output.controller.impulsesFor(output.selection.key)
    }
    MouseArea {
        anchors.fill: parent
        enabled: output.inputEnabled
        hoverEnabled: enabled
        acceptedButtons: Qt.LeftButton
        onPressed: mouse => {
            output.lastDragX = mouse.x;
            output.lastDragY = mouse.y;
            output.lastDragAt = Date.now();
        }
        onClicked: mouse => {
            if (mouse.button === Qt.LeftButton
                    && output.selection.descriptor.interaction.click !== "none"
                    && output.outputRect)
                output.controller.pushImpulse(output.selection.key, output.outputRect.x + mouse.x,
                    output.outputRect.y + mouse.y, "click", 0, 0);
        }
        onPositionChanged: mouse => {
            if (!output.outputRect) return;
            output.controller.cursorX = output.outputRect.x + mouse.x;
            output.controller.cursorY = output.outputRect.y + mouse.y;
            output.controller.cursorKnown = true;
            if (!(mouse.buttons & Qt.LeftButton)
                    || output.selection.descriptor.interaction.drag === "none") return;
            var now = Date.now();
            var dx = mouse.x - output.lastDragX;
            var dy = mouse.y - output.lastDragY;
            if (now - output.lastDragAt < 45 || dx * dx + dy * dy < 36) return;
            output.controller.pushImpulse(output.selection.key, output.controller.cursorX,
                output.controller.cursorY, "drag", dx, dy);
            output.lastDragX = mouse.x;
            output.lastDragY = mouse.y;
            output.lastDragAt = now;
        }
    }
}
