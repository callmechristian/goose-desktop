pragma ComponentBehavior: Bound
import QtQuick
import Quickshell.Io
import Goose.Ascii 1.0 as Native
import "AsciiEngine.js" as Engine
import "GooseStyle.js" as Goose

Item {
    id: root
    clip: true
    // A host sets the real scene; until then nothing renders (an ASCII default
    // would draw one wrong frame while the host's properties arrive).
    property var animation: ({kind: "none"})
    property var grade: ({})
    property bool glowAllowed: true
    // While false the scene keeps its frame: clock, cursor and impulse changes
    // do not regenerate cells. Other inputs (source, grade, size) still do.
    property bool live: true
    property var interaction: ({level: "subtle"})
    // All positions use compositor-global logical coordinates. canvas* is the
    // shared Flow union; output* is this item's monitor top-left.
    property real timeMs: 0
    property real effectTimeMs: timeMs
    property real outputX: 0
    property real outputY: 0
    property real canvasX: 0
    property real canvasY: 0
    property real canvasWidth: width
    property real canvasHeight: height
    property real cursorX: -1e9
    property real cursorY: -1e9
    property var impulses: []
    property int maxFps: 12
    readonly property bool meshLoaded: preparedMesh !== null
    readonly property string meshError: meshFailure
    readonly property bool loopLoaded: preparedLoop !== null
    readonly property string loopError: loopFailure
    readonly property var gridStatus: {
        const metrics = Engine.gridMetrics(width, height, animation, canvasWidth, canvasHeight, preparedLoop);
        return {cols: metrics.cols, rows: metrics.rows, fontPx: Math.round(metrics.fontPx),
                kind: metrics.kind, sourceLoaded: rendererFailure === "" && (animation.kind === "ascii-file" ? loopLoaded
                    : animation.kind === "ascii-3d" && animation.model && animation.model.kind === "prepared"
                      ? meshLoaded : true),
                error: rendererFailure || loopFailure || meshFailure};
    }
    readonly property string meshPath: {
        const model = animation && animation.model ? animation.model : {};
        const options = animation && animation.options ? animation.options : {};
        return model.kind === "prepared" && typeof model.path === "string" ? model.path
             : typeof options.meshPath === "string" ? options.meshPath : "";
    }
    property var preparedMesh: null
    property string meshFailure: ""
    readonly property string loopPath: animation && animation.kind === "ascii-file"
        && typeof animation.path === "string" ? animation.path : ""
    property var preparedLoop: null
    property string loopFailure: ""
    property string rendererFailure: ""
    property var frameData: ({loaded: false, metrics: {cols: 1, rows: 1, fontPx: 20,
                             cellWidth: 12, cellHeight: 24}, frame: "", offsets: "",
                             palette: [], originX: 0, originY: 0})
    property bool paintQueued: false
    // A request waits for the end of the current binding update (flushFrame).
    property bool flushQueued: false
    // The queued paint carries a source, grade or geometry change.
    property bool structuralPending: false
    property double lastPaintWall: 0
    property int renderedFrames: 0
    property double firstRenderWall: 0
    property double latestRenderWall: 0
    property var frameWorkSamples: []
    // The scene of the frame on screen ("" before the first frame) and the
    // scene time it shows.
    property string frameScene: ""
    property real frameTimeMs: 0
    // Set at completion: a host (WallpaperView's Loader) sets the initial
    // properties one by one before then, so no frame draws defaults (time 0, a
    // canvas at 0,0).
    property bool inputsComplete: false
    readonly property bool asciiAnimation: !!animation && (animation.kind === "ascii-preset"
        || animation.kind === "ascii-3d" || animation.kind === "ascii-file")
    // The scene draws over a built-in still instead of its flat backdrop.
    readonly property bool overStill: Engine.backdropStill(animation, grade) !== ""
    readonly property int nativeBuiltFrames: nativeGrid.builtFrames
    readonly property real nativeLastBuildMs: nativeGrid.lastBuildMs
    readonly property int nativeDrawnCells: nativeGrid.drawnCells
    readonly property rect gridRect: Qt.rect(nativeGrid.x, nativeGrid.y, nativeGrid.width, nativeGrid.height)

    function refreshFrame() {
        const started = Date.now();
        try {
            frameData = Engine.frameCells(width, height, {
                animation: animation,
                grade: grade,
                interaction: interaction,
                timeMs: timeMs,
                effectTimeMs: effectTimeMs,
                outputX: outputX,
                outputY: outputY,
                canvasX: canvasX,
                canvasY: canvasY,
                canvasWidth: canvasWidth,
                canvasHeight: canvasHeight,
                cursorX: cursorX,
                cursorY: cursorY,
                impulses: impulses,
                mesh: preparedMesh,
                loop: preparedLoop
            });
            rendererFailure = "";
            frameScene = String(animation.id || (animation.model && animation.model.id) || animation.kind);
            frameTimeMs = timeMs;
        } catch (error) {
            frameData = {loaded: false, metrics: frameData.metrics, frame: "", offsets: "",
                         palette: [], originX: canvasX, originY: canvasY};
            rendererFailure = String(error);
        }
        renderedFrames += 1;
        if (firstRenderWall === 0) firstRenderWall = started;
        latestRenderWall = Date.now();
        if (frameWorkSamples.length < 256) frameWorkSamples.push(latestRenderWall - started);
    }

    // Requests made before completion, while hidden or while unsized are
    // dropped; completing, becoming visible or sized requests a frame again, so
    // the latest inputs always reach the screen.
    // `structural` is false for clock, cursor and impulse changes: those are the
    // only requests a pause may cancel.
    //
    // A request paints once the current binding update has finished
    // (Qt.callLater), never in its middle: inputs change one by one (a new
    // workspace's source, grade, interaction and clock), and the Loader creates
    // a scene while its host's own properties are still updating. All requests
    // of one update make one frame, from the inputs as they end up.
    function requestFrame(structural) {
        if (structural !== false) structuralPending = true;
        if (!inputsComplete || !asciiAnimation || !visible || width <= 0 || height <= 0) return;
        if (!flushQueued) {
            flushQueued = true;
            Qt.callLater(root.flushFrame);
        }
    }
    function flushFrame() {
        flushQueued = false;
        if (!inputsComplete || !asciiAnimation || !visible || width <= 0 || height <= 0) return;
        // Only a clock, cursor or impulse change asked, and the scene paused since.
        if (!live && !structuralPending) return;
        const interval = 1000 / Math.max(1, Math.min(30, maxFps));
        const remaining = interval - (Date.now() - lastPaintWall);
        if (remaining <= 0) {
            deferredPaint.stop();
            paintQueued = false;
            structuralPending = false;
            lastPaintWall = Date.now();
            refreshFrame();
        } else if (!paintQueued) {
            paintQueued = true;
            deferredPaint.interval = Math.max(1, Math.ceil(remaining));
            deferredPaint.start();
        }
    }

    onAnimationChanged: { rendererFailure = ""; requestFrame(); }
    onMeshPathChanged: {
        preparedMesh = null; meshFailure = "";
        if (meshPath !== "") Qt.callLater(function() { meshFile.reload(); });
        requestFrame();
    }
    onLoopPathChanged: {
        preparedLoop = null; loopFailure = "";
        if (loopPath !== "") Qt.callLater(function() { loopFile.reload(); });
        requestFrame();
    }
    onGradeChanged: requestFrame()
    onInteractionChanged: requestFrame()
    onTimeMsChanged: if (live) requestFrame(false)
    onEffectTimeMsChanged: if (live) requestFrame(false)
    onLiveChanged: {
        if (live) requestFrame();
        else if (paintQueued && !structuralPending) {
            deferredPaint.stop();
            paintQueued = false;
        }
    }
    onOutputXChanged: requestFrame()
    onOutputYChanged: requestFrame()
    onCanvasXChanged: requestFrame()
    onCanvasYChanged: requestFrame()
    onCanvasWidthChanged: requestFrame()
    onCanvasHeightChanged: requestFrame()
    onCursorXChanged: if (live) requestFrame(false)
    onCursorYChanged: if (live) requestFrame(false)
    onImpulsesChanged: if (live) requestFrame(false)
    onWidthChanged: requestFrame()
    onHeightChanged: requestFrame()
    onVisibleChanged: requestFrame()
    Component.onCompleted: {
        inputsComplete = true;
        requestFrame();
    }

    Timer {
        id: deferredPaint
        repeat: false
        onTriggered: {
            root.paintQueued = false;
            root.structuralPending = false;
            root.lastPaintWall = Date.now();
            root.refreshFrame();
        }
    }

    FileView {
        id: meshFile
        path: root.meshPath
        watchChanges: false
        printErrors: false
        onLoaded: {
            try {
                const raw = text();
                if (raw.length > 2 * 1024 * 1024) throw new Error("Mesh exceeds 2 MiB");
                const parsed = Engine.validateMesh(JSON.parse(raw));
                if (!parsed) throw new Error("Invalid prepared mesh");
                root.preparedMesh = parsed;
                root.meshFailure = "";
            } catch (error) {
                root.preparedMesh = null;
                root.meshFailure = String(error);
            }
            root.requestFrame();
        }
        onLoadFailed: {
            root.preparedMesh = null;
            root.meshFailure = "Prepared mesh unavailable";
            root.requestFrame();
        }
    }

    FileView {
        id: loopFile
        path: root.loopPath
        watchChanges: false
        printErrors: false
        onLoaded: {
            try {
                const raw = text();
                if (raw.length > 16 * 1024 * 1024) throw new Error("ASCII loop exceeds 16 MiB");
                const parsed = Engine.validateLoop(JSON.parse(raw));
                if (!parsed) throw new Error("Invalid prepared ASCII loop");
                root.preparedLoop = parsed;
                root.loopFailure = "";
            } catch (error) {
                root.preparedLoop = null;
                root.loopFailure = String(error);
            }
            root.requestFrame();
        }
        onLoadFailed: {
            root.preparedLoop = null;
            root.loopFailure = "Prepared ASCII loop unavailable";
            root.requestFrame();
        }
    }

    // A sparse scene draws over its built-in still, which the host shows beneath
    // this item (Engine.backdropStill); every other scene covers it.
    Rectangle {
        anchors.fill: parent
        visible: root.frameData.loaded && root.gridStatus.sourceLoaded && !root.overStill
        color: root.grade.background || (root.animation.options && root.animation.options.background) || Goose.background
    }

    Native.AsciiNativeGrid {
        id: nativeGrid
        x: root.frameData.originX - root.outputX
        y: root.frameData.originY - root.outputY
        width: root.frameData.metrics.cols * root.frameData.metrics.cellWidth
        height: root.frameData.metrics.rows * root.frameData.metrics.cellHeight
        visible: root.frameData.loaded && root.gridStatus.sourceLoaded
        columns: root.frameData.metrics.cols
        rows: root.frameData.metrics.rows
        fontPx: root.frameData.metrics.fontPx
        glow: root.glowAllowed ? Number(root.grade.glow || 0) : 0
        frame: root.frameData.frame
        offsets: root.frameData.offsets
        palette: root.frameData.palette
    }
}
