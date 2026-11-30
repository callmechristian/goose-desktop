pragma ComponentBehavior: Bound
import QtQuick
import Quickshell.Io
import "AsciiEngine.js" as Engine
import "BackgroundPolicy.js" as Policy
import "GooseStyle.js" as Goose

Rectangle {
    id: root
    required property string posterPath
    // backgroundctl's built-in stills. A sparse scene draws over its own still
    // (Engine.backdropStill) in place of the wallpaper's poster.
    property string stillsDir: ""
    property string animationPath: "" // Kept for older isolated validation fixtures.
    property var animation: ({ kind: "none" })
    property var grade: Policy.defaultGrade()
    property var interaction: Policy.defaultInteraction()
    required property bool motionAllowed
    property bool baseMotionActive: true
    property string sceneKey: ""
    property real sceneTimeMs: 0
    property real effectTimeMs: sceneTimeMs
    property var outputRect: null
    property var canvasRect: null
    property real cursorX: -100000
    property real cursorY: -100000
    property var impulses: []
    property real gifDurationMs: 0
    readonly property var selectedAnimation: animationPath && animation.kind === "none"
        ? { kind: "gif", path: animationPath } : animation
    readonly property string sourceKind: selectedAnimation.kind || "none"
    readonly property bool asciiSource: sourceKind === "ascii-preset" || sourceKind === "ascii-file" || sourceKind === "ascii-3d"
    readonly property bool rasterSource: sourceKind === "none" || sourceKind === "gif"
    readonly property string backdropStill: asciiSource && stillsDir ? Engine.backdropStill(selectedAnimation, grade) : ""
    readonly property real visualX: canvasRect && outputRect ? canvasRect.x - outputRect.x : 0
    readonly property real visualY: canvasRect && outputRect ? canvasRect.y - outputRect.y : 0
    readonly property real visualWidth: canvasRect ? canvasRect.width : width
    readonly property real visualHeight: canvasRect ? canvasRect.height : height
    readonly property var animationItem: animationLoader.item
    readonly property var asciiItem: asciiLoader.item
    readonly property int posterStatus: poster.status
    readonly property bool animationLoaded: asciiSource ? (asciiItem !== null && gridStatus.sourceLoaded === true)
        : (animationItem !== null && animationItem.ready === true)
    readonly property int animationStatus: asciiSource ? (animationLoaded ? Image.Ready
        : asciiLoader.status === Loader.Error || gridStatus.error ? Image.Error : Image.Loading)
        : sourceKind === "gif" ? (animationItem ? (animationItem.ready ? Image.Ready
            : animationItem.error ? Image.Error : Image.Loading)
            : animationLoader.status === Loader.Error ? Image.Error : Image.Loading) : Image.Null
    readonly property bool animationPlaying: asciiSource
        ? (animationLoaded && motionAllowed && baseMotionActive)
        : (animationItem !== null && animationItem.ready && motionAllowed && baseMotionActive)
    readonly property var gridStatus: asciiItem ? asciiItem.gridStatus : ({})
    readonly property int rasterRippleGlyphCount: rasterRipple.glyphCount
    color: Goose.background
    clip: true

    FileView {
        path: root.sourceKind === "gif" && /\/animation\.gif$/.test(root.selectedAnimation.path)
            ? root.selectedAnimation.path.replace(/\/animation\.gif$/, "/manifest.json") : ""
        printErrors: false
        onPathChanged: root.gifDurationMs = 0
        onLoaded: {
            try {
                var result = JSON.parse(text()).result;
                root.gifDurationMs = result && Number.isFinite(result.duration_ms)
                    && result.duration_ms > 0 ? result.duration_ms : 0;
            } catch (error) { root.gifDurationMs = 0; }
        }
    }

    Image {
        id: poster
        x: root.visualX
        y: root.visualY
        width: root.visualWidth
        height: root.visualHeight
        source: Policy.fileUrl(root.backdropStill ? root.stillsDir + "/" + root.backdropStill : root.posterPath)
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        cache: false
        sourceSize: Qt.size(Math.max(1, Math.ceil(width)), Math.max(1, Math.ceil(height)))
        layer.enabled: Policy.gradeNeedsProcessing(root.grade)
        layer.effect: GradeEffect { grade: root.grade }
    }

    // A process-wide decoder shares each active scene's frame across outputs.
    // Scenes load by URL so a missing native module leaves the poster in place;
    // their inputs are bindings owned by the loaded item and die with it.
    Loader {
        id: animationLoader
        x: root.visualX
        y: root.visualY
        width: root.visualWidth
        height: root.visualHeight
        active: root.sourceKind === "gif"
        layer.enabled: Policy.gradeNeedsProcessing(root.grade)
        layer.effect: GradeEffect { grade: root.grade }
        Component.onCompleted: setSource(Qt.resolvedUrl("GifScene.qml"), {
            sceneKey: Qt.binding(function() { return root.sceneKey; }),
            sceneTimeMs: Qt.binding(function() { return root.sceneTimeMs; }),
            durationMs: Qt.binding(function() { return root.gifDurationMs; }),
            motionAllowed: Qt.binding(function() { return root.motionAllowed; }),
            source: Qt.binding(function() {
                return root.sourceKind === "gif" ? String(root.selectedAnimation.path || "") : "";
            })
        })
    }

    // ASCII scenes remain visible as a held frame while their output is paused;
    // `live` stops them regenerating cells when a shared Flow clock advances.
    // A scene whose source fails hides its own background and grid, so the
    // poster shows through.
    Loader {
        id: asciiLoader
        anchors.fill: parent
        active: root.asciiSource
        Component.onCompleted: setSource(Qt.resolvedUrl("AsciiScene.qml"), {
            animation: Qt.binding(function() { return root.selectedAnimation; }),
            grade: Qt.binding(function() { return root.grade; }),
            glowAllowed: Qt.binding(function() { return root.motionAllowed; }),
            live: Qt.binding(function() { return root.motionAllowed; }),
            interaction: Qt.binding(function() { return root.interaction; }),
            timeMs: Qt.binding(function() { return root.sceneTimeMs; }),
            effectTimeMs: Qt.binding(function() { return root.effectTimeMs; }),
            outputX: Qt.binding(function() { return root.outputRect ? root.outputRect.x : 0; }),
            outputY: Qt.binding(function() { return root.outputRect ? root.outputRect.y : 0; }),
            canvasX: Qt.binding(function() { return root.canvasRect ? root.canvasRect.x : 0; }),
            canvasY: Qt.binding(function() { return root.canvasRect ? root.canvasRect.y : 0; }),
            canvasWidth: Qt.binding(function() { return root.canvasRect ? root.canvasRect.width : root.width; }),
            canvasHeight: Qt.binding(function() { return root.canvasRect ? root.canvasRect.height : root.height; }),
            cursorX: Qt.binding(function() { return root.cursorX; }),
            cursorY: Qt.binding(function() { return root.cursorY; }),
            impulses: Qt.binding(function() { return root.impulses; })
        })
    }

    RasterRipple {
        id: rasterRipple
        anchors.fill: parent
        visible: root.rasterSource && root.motionAllowed && root.posterStatus === Image.Ready
            && root.interaction && root.interaction.level !== "off"
            && root.interaction.input_mode === "desktop"
            && (root.interaction.click === "ripple" || root.interaction.click === "burst")
        interaction: root.interaction
        grade: root.grade
        impulses: root.impulses
        timeMs: root.effectTimeMs
        motionAllowed: root.motionAllowed
        outputX: root.outputRect ? root.outputRect.x : 0
        outputY: root.outputRect ? root.outputRect.y : 0
        canvasX: root.canvasRect ? root.canvasRect.x : root.outputRect ? root.outputRect.x : 0
        canvasY: root.canvasRect ? root.canvasRect.y : root.outputRect ? root.outputRect.y : 0
    }
}
