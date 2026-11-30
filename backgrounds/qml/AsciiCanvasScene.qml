pragma ComponentBehavior: Bound
import QtQuick
import Quickshell.Io
import "AsciiEngine.js" as Engine

Item {
    id: root
    property var animation: ({kind: "ascii-preset", id: "starfield", options: {}})
    property var grade: ({})
    property var interaction: ({level: "subtle"})
    // All positions use compositor-global logical coordinates. canvas* is the
    // shared Flow union; output* is this item's monitor top-left.
    property real timeMs: 0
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
                kind: metrics.kind, sourceLoaded: animation.kind === "ascii-file" ? loopLoaded
                    : animation.kind === "ascii-3d" && animation.model && animation.model.kind === "prepared"
                      ? meshLoaded : true,
                error: loopFailure || meshFailure};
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
    property bool paintQueued: false
    property double lastPaintWall: 0
    property int renderedFrames: 0
    property double firstRenderWall: 0
    property double latestRenderWall: 0
    property var frameWorkSamples: []

    function requestFrame() {
        if (!visible || width <= 0 || height <= 0) return;
        const interval = 1000 / Math.max(1, Math.min(30, maxFps));
        const remaining = interval - (Date.now() - lastPaintWall);
        if (remaining <= 0) {
            deferredPaint.stop();
            paintQueued = false;
            lastPaintWall = Date.now();
            sceneCanvas.requestPaint();
        } else if (!paintQueued) {
            paintQueued = true;
            deferredPaint.interval = Math.max(1, Math.ceil(remaining));
            deferredPaint.start();
        }
    }

    onAnimationChanged: requestFrame()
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
    onTimeMsChanged: requestFrame()
    onOutputXChanged: requestFrame()
    onOutputYChanged: requestFrame()
    onCanvasXChanged: requestFrame()
    onCanvasYChanged: requestFrame()
    onCanvasWidthChanged: requestFrame()
    onCanvasHeightChanged: requestFrame()
    onCursorXChanged: requestFrame()
    onCursorYChanged: requestFrame()
    onImpulsesChanged: requestFrame()
    onWidthChanged: requestFrame()
    onHeightChanged: requestFrame()
    onVisibleChanged: requestFrame()
    Component.onCompleted: requestFrame()

    Timer {
        id: deferredPaint
        repeat: false
        onTriggered: {
            root.paintQueued = false;
            root.lastPaintWall = Date.now();
            sceneCanvas.requestPaint();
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

    Canvas {
        id: sceneCanvas
        anchors.fill: parent
        renderTarget: Canvas.Image
        onPaint: {
            const started = Date.now();
            const ctx = getContext("2d");
            Engine.paint(ctx, width, height, {
                animation: root.animation,
                grade: root.grade,
                interaction: root.interaction,
                timeMs: root.timeMs,
                outputX: root.outputX,
                outputY: root.outputY,
                canvasX: root.canvasX,
                canvasY: root.canvasY,
                canvasWidth: root.canvasWidth,
                canvasHeight: root.canvasHeight,
                cursorX: root.cursorX,
                cursorY: root.cursorY,
                impulses: root.impulses,
                mesh: root.preparedMesh,
                loop: root.preparedLoop
            });
            root.renderedFrames += 1;
            if (root.firstRenderWall === 0) root.firstRenderWall = started;
            root.latestRenderWall = Date.now();
            if (root.frameWorkSamples.length < 256)
                root.frameWorkSamples.push(root.latestRenderWall - started);
        }
    }
}
