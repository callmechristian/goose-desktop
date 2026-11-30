pragma ComponentBehavior: Bound
import QtQuick
import "style"
import "AsciiEngine.js" as Engine
import "PickerModel.js" as Model

// One wallpaper as it looks on a screen of canvasWidth × canvasHeight logical
// pixels, scaled into this item (keep the item at the canvas aspect, so a preview
// shows the real grid and glyph size in miniature). Static by default: one frame at
// stillTimeMs. A live preview advances its scene clock at the scene's frame
// interval while its window is shown and rich motion is on, and with `interactive`
// it answers the pointer as the desktop would: cursor effects, click ripples and
// drag trails; dragging a 3D object without a drag effect turns it (poseDragged).
// The corners are rounded by painting `capColor` (what the preview sits on) outside
// them, which needs no layer, so it looks the same in both renderers. 3D scenes are
// drawn without the smoothing layer: inside an item layer the native grid shows
// nothing for them. A preview that redraws every frame sets `textureScale` (the layer
// at that multiple of its shown size instead of the whole screen's), and a host can
// keep it moving while the pointer is over it (`pointerInside`).
Item {
    id: preview

    property var animation: ({kind: "none"})
    property var grade: ({})
    property var interaction: ({level: "off", input_mode: "passive", cursor: "none", click: "none",
                                drag: "none", radius: 120, strength: 0.5, decay_ms: 600})
    property string posterPath: ""          // an image or a built-in still
    property string stillsDir: ""           // the built-in stills: a sparse scene draws over one, as on the desktop
    property string gifPath: ""             // a GIF, prepared or just chosen
    property int mediaInterval: 0           // a GIF's frame override in ms; 0 = the file's own timing
    property real canvasWidth: 1920
    property real canvasHeight: 1080
    property bool live: false
    property bool interactive: false
    property real stillTimeMs: 2400         // the moment a static scene shows
    property real radius: Theme.radiusMd
    property bool posable: false            // a 3D object: dragging turns it unless a drag effect is on
    property color fill: Theme.sunken
    property color capColor: Theme.bg       // the surface around the preview, painted outside its corners
    property bool smoothScaling: true       // draw the screen into a mipmapped layer before scaling
    // 0: the layer is the screen's full size, mipmapped (a still that draws once). Above 0: that
    // many times the shown size, without mipmaps, for a live preview that redraws every frame.
    property real textureScale: 0
    signal poseDragged(real dx, real dy)

    readonly property string kind: animation && animation.kind ? animation.kind : "none"
    readonly property bool ascii: kind === "ascii-preset" || kind === "ascii-3d" || kind === "ascii-file"
    readonly property bool showsGif: !ascii && gifPath.length > 0
    readonly property bool showsImage: !ascii && !showsGif && posterPath.length > 0
    readonly property string backdropStill: ascii && stillsDir ? Engine.backdropStill(animation, grade) : ""
    readonly property var gridStatus: scene.gridStatus
    // The picture's own size in pixels (0 until it loads; a small static preview decodes it smaller).
    readonly property size pixelSize: showsGif ? Qt.size(gif.implicitWidth, gif.implicitHeight)
                                    : showsImage && interactive ? Qt.size(still.implicitWidth, still.implicitHeight)
                                    : Qt.size(0, 0)
    readonly property bool sourceReady: ascii ? scene.gridStatus.sourceLoaded === true && scene.frameData.loaded === true
                                       : showsGif ? gif.status === Image.Ready : showsImage && still.status === Image.Ready
    readonly property bool failed: ascii ? (scene.gridStatus.error || "").length > 0
                                  : showsGif ? gif.status === Image.Error : showsImage && still.status === Image.Error
    readonly property bool windowShown: Window.window ? Window.window.visible : false
    // The pointer is over an interactive preview (its own hover, so a host can wake it).
    readonly property bool pointerInside: pointer.containsMouse
    readonly property real pixelRatio: Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1
    readonly property bool moving: live && Theme.richMotion && visible && windowShown
    // Whether the scene names its own frame interval (a loop without one keeps its file's timing).
    readonly property bool timed: {
        const value = Number(animation && animation.frame_interval_ms)
        return Number.isInteger(value) && value >= 84 && value <= 60000
    }
    readonly property int interval: timed ? Number(animation.frame_interval_ms) : 100
    // Whether the scene changes over time at all (a still pose or speed 0 holds).
    readonly property bool animates: {
        const options = animation && animation.options ? animation.options : {}
        if (kind === "ascii-preset")
            return Number(options.motion_rate !== undefined ? options.motion_rate : 1) > 0
        if (kind === "ascii-3d")
            return Number(options.spin_deg_s !== undefined ? options.spin_deg_s : 12) !== 0
        return kind === "ascii-file" || showsGif
    }
    // Slow intervals (a frame a second or slower) get a step button instead of a wait.
    readonly property bool slow: animates && (ascii ? interval >= 1000 : showsGif && mediaInterval >= 1000)
    readonly property string sceneKey: JSON.stringify([kind, animation && animation.id, animation && animation.model,
                                                       animation && animation.path, gifPath, posterPath])

    property real timeMs: stillTimeMs
    property real effectTimeMs: 0
    property var impulses: []
    property real cursorX: -100000
    property real cursorY: -100000
    property real lastX: 0
    property real lastY: 0

    function loopStep() {
        const loop = scene.preparedLoop
        if (!loop || !loop.totalMs || !loop.frames || !loop.frames.length)
            return 100
        const offset = timeMs % loop.totalMs
        for (const frame of loop.frames)
            if (offset < frame.end)
                return frame.end - offset
        return loop.frames[0].duration_ms
    }
    // One frame on: the step button and the clock share it.
    function step() {
        if (showsGif) {
            if (gif.frameCount > 0)
                gif.currentFrame = (gif.currentFrame + 1) % gif.frameCount
        } else {
            timeMs += kind === "ascii-file" ? loopStep() : Math.min(interval, 100)
        }
    }
    function addImpulse(type, x, y, dx) {
        if (!moving || interaction.level === "off")
            return
        const recent = impulses.filter(point => effectTimeMs - point.timeMs < 5000)
        recent.push({kind: type, x: x, y: y, dx: dx || 0, timeMs: effectTimeMs})
        impulses = recent.slice(-16)
    }

    onSceneKeyChanged: {
        timeMs = live ? 0 : stillTimeMs
        effectTimeMs = 0
        impulses = []
    }
    onMovingChanged: if (!moving) impulses = []

    implicitWidth: GooseMetrics.px(320)
    implicitHeight: Math.round(implicitWidth * canvasHeight / Math.max(1, canvasWidth))
    Accessible.role: Accessible.Graphic
    Accessible.name: "Wallpaper preview"

    // The scene clock: a generated scene moves min(interval, 100) ms per frame, as the
    // desktop's scheduler does; a loop steps through its own frame durations.
    Timer {
        interval: preview.kind === "ascii-file" && !preview.timed ? Math.max(16, preview.loopStep()) : preview.interval
        repeat: true
        running: preview.moving && preview.ascii && preview.animates && preview.sourceReady && !preview.slow
        onTriggered: preview.step()
    }
    // A GIF frame override steps one source frame per interval.
    Timer {
        interval: Math.max(84, preview.mediaInterval)
        repeat: true
        running: preview.moving && preview.showsGif && preview.mediaInterval > 0 && !preview.slow
                 && gif.status === Image.Ready
        onTriggered: preview.step()
    }
    // Pointer effects fade on their own clock.
    Timer {
        interval: 84
        repeat: true
        running: preview.moving && preview.impulses.length > 0
        onTriggered: {
            preview.effectTimeMs += interval
            const decay = Math.max(100, Math.min(5000, Number(preview.interaction.decay_ms) || 600))
            preview.impulses = preview.impulses.filter(point => preview.effectTimeMs - point.timeMs < decay)
        }
    }

    Item {
        id: frame
        anchors.fill: parent
        clip: true

        Rectangle {
            anchors.fill: parent
            color: preview.fill
        }

        // The screen, at its own size, scaled into the frame. Drawn into a mipmapped
        // layer, so the miniature stays smooth instead of shimmering.
        Item {
            id: canvas
            width: preview.canvasWidth
            height: preview.canvasHeight
            transformOrigin: Item.TopLeft
            scale: Math.min(frame.width / Math.max(1, width), frame.height / Math.max(1, height))
            layer.enabled: preview.smoothScaling && preview.kind !== "ascii-3d"
                           && (preview.ascii || preview.showsGif || preview.showsImage)
            layer.smooth: true
            layer.mipmap: preview.textureScale <= 0
            layer.textureSize: preview.textureScale <= 0 ? Qt.size(0, 0)
                : Qt.size(Math.ceil(Math.min(width, frame.width * preview.textureScale) * preview.pixelRatio),
                          Math.ceil(Math.min(height, frame.height * preview.textureScale) * preview.pixelRatio))

            // The picture, or the built-in still a sparse scene draws over.
            Image {
                id: still
                anchors.fill: parent
                visible: preview.showsImage || preview.backdropStill.length > 0
                source: !visible ? "" : preview.fileUrl(preview.showsImage ? preview.posterPath
                                                                           : preview.stillsDir + "/" + preview.backdropStill)
                // Small static previews decode the picture at the screen's size, the large one at its own.
                sourceSize: preview.interactive ? undefined : Qt.size(Math.ceil(preview.canvasWidth), Math.ceil(preview.canvasHeight))
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                layer.enabled: visible && GraphicsInfo.api !== GraphicsInfo.Software && Model.gradeActive(preview.grade)
                layer.effect: PickerGradeEffect { grade: preview.grade }
            }
            AsciiScene {
                id: scene
                anchors.fill: parent
                visible: preview.ascii
                animation: preview.ascii ? preview.animation : ({kind: "none"})
                grade: preview.grade
                interaction: preview.interaction
                glowAllowed: true
                timeMs: preview.timeMs
                effectTimeMs: preview.effectTimeMs
                cursorX: preview.interaction.cursor === "none" ? -100000 : preview.cursorX
                cursorY: preview.interaction.cursor === "none" ? -100000 : preview.cursorY
                impulses: preview.impulses
            }
            AnimatedImage {
                id: gif
                anchors.fill: parent
                visible: preview.showsGif
                source: visible ? preview.fileUrl(preview.gifPath) : ""
                fillMode: Image.PreserveAspectCrop
                playing: preview.moving && preview.mediaInterval === 0
                layer.enabled: visible && GraphicsInfo.api !== GraphicsInfo.Software && Model.gradeActive(preview.grade)
                layer.effect: PickerGradeEffect { grade: preview.grade }
            }
            RasterRipple {
                anchors.fill: parent
                visible: !preview.ascii && preview.interaction.level !== "off"
                         && preview.interaction.input_mode === "desktop" && preview.interaction.click !== "none"
                interaction: preview.interaction
                grade: preview.grade
                impulses: preview.impulses
                timeMs: preview.effectTimeMs
                motionAllowed: preview.moving
            }
            // Inside the scaled canvas, so positions arrive in screen pixels.
            MouseArea {
                id: pointer
                anchors.fill: parent
                enabled: preview.interactive
                hoverEnabled: preview.interactive
                cursorShape: preview.posable && preview.interaction.drag === "none" ? Qt.OpenHandCursor : Qt.ArrowCursor
                onPressed: mouse => { preview.lastX = mouse.x; preview.lastY = mouse.y; }
                onPositionChanged: mouse => {
                    preview.cursorX = mouse.x
                    preview.cursorY = mouse.y
                    if (pressed && preview.interaction.drag !== "none")
                        preview.addImpulse("drag", mouse.x, mouse.y, mouse.x - preview.lastX)
                    else if (pressed && preview.posable)
                        preview.poseDragged(mouse.x - preview.lastX, mouse.y - preview.lastY)
                    else if (preview.interaction.cursor === "trail")
                        preview.addImpulse("cursor", mouse.x, mouse.y, 0)
                    preview.lastX = mouse.x
                    preview.lastY = mouse.y
                }
                onExited: { preview.cursorX = -100000; preview.cursorY = -100000; }
                onClicked: mouse => {
                    if (preview.interaction.click !== "none")
                        preview.addImpulse("click", mouse.x, mouse.y, 0)
                }
            }
        }
    }

    // Rounded corners: a border whose inner edge is the rounded frame, clipped to the
    // preview, leaves capColor in the four corners only.
    Item {
        anchors.fill: parent
        clip: true
        visible: preview.radius > 0
        Rectangle {
            anchors.fill: parent
            anchors.margins: -preview.radius
            radius: 2 * preview.radius
            color: "transparent"
            border.width: preview.radius
            border.color: preview.capColor
        }
    }
    Rectangle {
        anchors.fill: parent
        radius: preview.radius
        color: "transparent"
        border.width: Theme.hairline
        border.color: Theme.line
    }

    function fileUrl(path) {
        return typeof path === "string" && path.startsWith("/")
            ? "file://" + path.split("/").map(part => encodeURIComponent(part)).join("/") : ""
    }
}
