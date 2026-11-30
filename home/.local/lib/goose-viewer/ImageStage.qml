import QtQuick
import "Logic.js" as Logic
import "style"

// The picture and everything done to it with the pointer: fit, zoom at the pointer (wheel, pinch,
// keys), pan by dragging, rotate and flip (the view only), the background, animated images, the
// picture dragged out of the window as a file, and a double click that flips fit <-> real size.
// All the arithmetic is Logic.js's; this file holds the state and the items.
//
// The picture sits at the viewport centre plus `pan`: `anchorPoint` is that centre, `rotor` turns
// about it by quarters and `picture` is the image at its on-screen size (natural size x scale), so a
// flip (a negative x scale of the anchor) mirrors what the screen shows whatever the rotation.
Item {
    id: stage

    // ---- In
    property string path: ""                // the file shown ("" = nothing)
    property string background: "dark"      // dark | light | checker
    property bool paused: false             // an animated image stands still
    property string thumbSource: ""         // a small stand-in while the picture decodes
    property var revisions: ({})            // path -> revision: a file rewritten under its path is read again (Logic.fileUrl)
    property var neighbours: []             // paths decoded ahead (kept referenced, so the next step is instant)
    property int loadCap: 0                 // > 0: decode no wider/taller than this (a huge file), else the full size

    // ---- View state
    property string mode: "fit"             // fit | actual | zoom
    property real zoom: 1                   // the scale while mode is zoom
    property point pan: Qt.point(0, 0)      // offset from the centre while zoomed in
    property int quarter: 0                 // quarter turns clockwise, 0..3
    property bool flipped: false

    // ---- Out
    readonly property bool animated: Logic.isAnimatedKind(path)
    readonly property Image active: animated ? movie : still
    // The natural size, kept while the same photo reloads under a new name (a rename), so it doesn't blink.
    property int keptW: 0
    property int keptH: 0
    readonly property bool decoded: active.status === Image.Ready
    // How many frames the decoded picture has: 1 for a still (a still GIF or WebP is one), 0 until it is decoded. Qt
    // answers 0 for a format that can't count its frames: that is taken as "more than one", never as a still.
    readonly property int frames: !animated ? 1 : (!decoded ? 0 : (movie.frameCount > 0 ? movie.frameCount : 2))
    onDecodedChanged: if (decoded) {
        keptW = Math.max(1, active.implicitWidth);
        keptH = Math.max(1, active.implicitHeight);
    }
    readonly property int natW: decoded ? Math.max(1, active.implicitWidth) : (path.length > 0 ? keptW : 0)
    readonly property int natH: decoded ? Math.max(1, active.implicitHeight) : (path.length > 0 ? keptH : 0)
    readonly property bool ready: natW > 0
    readonly property bool failed: path.length > 0 && active.status === Image.Error
    readonly property bool loading: path.length > 0 && (active.status === Image.Loading || active.status === Image.Null)
    readonly property real viewScale: Logic.effectiveScale(mode, zoom, natW, natH, width, height, quarter)
    readonly property var shownBox: Logic.shownSize(natW, natH, quarter)    // the picture's size on screen at scale 1
    readonly property var clampedPan: Logic.clampPan(pan, viewScale, natW, natH, width, height, quarter)
    readonly property point shownPan: mode === "fit" || !ready ? Qt.point(0, 0) : Qt.point(clampedPan.x, clampedPan.y)
    readonly property bool canPan: ready && (shownBox.w * viewScale > width + 0.5 || shownBox.h * viewScale > height + 0.5)
    readonly property bool pointerInside: hover.hovered
    readonly property string zoomText: Logic.percentLabel(viewScale)
    readonly property bool dragging: panDrag.active

    signal contextRequested(real x, real y)
    signal tapped(real x, real y)           // one left click on the picture (not a double click, not a drag)

    // ---- Actions (Viewer.act calls these)

    // The viewport point a keyboard zoom is anchored to: the pointer when it is over the picture, else the centre.
    function anchorX() { return hover.hovered ? hover.point.position.x : width / 2; }
    function anchorY() { return hover.hovered ? hover.point.position.y : height / 2; }

    function resetView() {
        mode = "fit";
        zoom = 1;
        pan = Qt.point(0, 0);
        quarter = 0;
        flipped = false;
    }
    function fit() {
        mode = "fit";
        pan = Qt.point(0, 0);
    }
    // Zooms to an absolute scale around (px, py).
    function zoomTo(target, px, py) {
        if (!ready)
            return;
        const result = Logic.zoomAt(viewScale, shownPan, target, px, py, natW, natH, width, height, quarter);
        zoom = result.scale;
        pan = Qt.point(result.pan.x, result.pan.y);
        mode = "zoom";
    }
    function zoomBy(factor, px, py) {
        zoomTo(viewScale * factor, px, py);
    }
    function zoomStep(direction) {
        zoomTo(Logic.stepScale(viewScale, direction), anchorX(), anchorY());
    }
    function setActual(px, py) {
        if (!ready)
            return;
        const result = Logic.zoomAt(viewScale, shownPan, 1, px === undefined ? anchorX() : px, py === undefined ? anchorY() : py,
                                    natW, natH, width, height, quarter);
        pan = Qt.point(result.pan.x, result.pan.y);
        zoom = 1;
        mode = "actual";
    }
    function toggleFit() {
        if (Logic.toggleMode(mode) === "actual")
            setActual(anchorX(), anchorY());
        else
            fit();
    }
    function setPercent(value) {
        zoomTo(value, width / 2, height / 2);
    }
    function rotate(direction) {
        quarter = Logic.rotateQuarter(quarter, direction);
        if (mode !== "fit")
            pan = Qt.point(0, 0);
    }
    function flip() {
        flipped = !flipped;
    }
    function panBy(dx, dy) {
        const moved = Logic.clampPan(Qt.point(shownPan.x + dx, shownPan.y + dy), viewScale, natW, natH, width, height, quarter);
        pan = Qt.point(moved.x, moved.y);
    }

    // Viewer.qml bumps viewId when another photo comes on (not on a rename): the view starts afresh.
    property int viewId: 0
    onViewIdChanged: {
        keptW = 0;
        keptH = 0;
        resetView();
    }
    clip: true

    // ---- The background
    Rectangle {
        anchors.fill: parent
        color: stage.background === "light" ? Theme.text : Theme.bg
    }

    // A small stand-in until the real picture has decoded.
    Image {
        anchors.fill: parent
        visible: stage.path.length > 0 && !stage.ready && !stage.failed && status === Image.Ready
        source: stage.thumbSource
        fillMode: Image.PreserveAspectFit
        asynchronous: true
        smooth: true
        opacity: 0.85
    }

    Item {
        id: anchorPoint
        x: stage.width / 2 + stage.shownPan.x
        y: stage.height / 2 + stage.shownPan.y
        width: 0
        height: 0
        visible: stage.ready
        transform: Scale { xScale: stage.flipped ? -1 : 1 }

        Item {
            id: rotor
            width: 0
            height: 0
            rotation: stage.quarter * 90

            Item {
                id: picture
                width: stage.natW * stage.viewScale
                height: stage.natH * stage.viewScale
                x: -width / 2
                y: -height / 2

                Loader {
                    anchors.fill: parent
                    active: stage.background === "checker" && stage.ready
                    sourceComponent: Item {
                        // One 2x2 tile of squares repeated over the picture (ShaderEffectSource, wrap mode repeat).
                        Item {
                            id: tile
                            width: Theme.s5 * 2
                            height: Theme.s5 * 2
                            Rectangle { x: 0; y: 0; width: Theme.s5; height: Theme.s5; color: Theme.control }
                            Rectangle { x: Theme.s5; y: 0; width: Theme.s5; height: Theme.s5; color: Theme.surface }
                            Rectangle { x: 0; y: Theme.s5; width: Theme.s5; height: Theme.s5; color: Theme.surface }
                            Rectangle { x: Theme.s5; y: Theme.s5; width: Theme.s5; height: Theme.s5; color: Theme.control }
                        }
                        ShaderEffectSource {
                            anchors.fill: parent
                            sourceItem: tile
                            hideSource: true
                            wrapMode: ShaderEffectSource.Repeat
                            sourceRect: Qt.rect(0, 0, parent.width, parent.height)
                            textureSize: Qt.size(tile.width, tile.height)
                        }
                    }
                }

                Image {
                    id: still
                    anchors.fill: parent
                    visible: !stage.animated
                    source: !stage.animated ? Logic.fileUrl(stage.path, stage.revisions[stage.path]) : ""
                    asynchronous: true
                    autoTransform: true
                    cache: true
                    retainWhileLoading: true
                    fillMode: Image.Stretch
                    // Smooth down to 3x; beyond it the pixels show as pixels, which is what zooming in to look at them means.
                    smooth: stage.viewScale < 3
                    // Not viewScale < 1: changing mipmap reloads the Image, so its status (decoded -> natW ->
                    // viewScale -> mipmap -> status) made a binding loop. Fit and zoomed-out minify; real size doesn't.
                    mipmap: stage.mode === "fit" || (stage.mode === "zoom" && stage.zoom < 1)
                    sourceSize: stage.loadCap > 0 ? Qt.size(stage.loadCap, stage.loadCap) : Qt.size(0, 0)
                }
                AnimatedImage {
                    id: movie
                    anchors.fill: parent
                    visible: stage.animated
                    source: stage.animated ? Logic.fileUrl(stage.path, stage.revisions[stage.path]) : ""
                    paused: stage.paused
                    autoTransform: true
                    cache: true
                    fillMode: Image.Stretch
                    smooth: stage.viewScale < 3
                }
            }
        }
    }

    // Pictures decoded ahead: held here (hidden), so stepping to one finds it in Qt's pixmap cache.
    Repeater {
        model: stage.neighbours
        delegate: Image {
            required property string modelData
            visible: false
            width: 1
            height: 1
            source: modelData.length > 0 && !Logic.isAnimatedKind(modelData) ? Logic.fileUrl(modelData, stage.revisions[modelData]) : ""
            asynchronous: true
            autoTransform: true
            cache: true
        }
    }

    // ---- Pointer
    HoverHandler {
        id: hover
    }
    // Wheel: a mouse wheel zooms at the pointer; two-finger scrolling on a touchpad pans (Ctrl zooms).
    WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onWheel: event => {
            const touchpad = event.pixelDelta.x !== 0 || event.pixelDelta.y !== 0;
            if (touchpad && !(event.modifiers & Qt.ControlModifier)) {
                if (stage.canPan)
                    stage.panBy(event.pixelDelta.x, event.pixelDelta.y);
                return;
            }
            stage.zoomBy(Logic.wheelFactor(event.angleDelta.y), stage.anchorX(), stage.anchorY());
        }
    }
    PinchHandler {
        id: pinch
        target: null
        property real startScale: 1
        onActiveChanged: if (active) startScale = stage.viewScale
        onActiveScaleChanged: if (active) stage.zoomTo(startScale * activeScale, centroid.position.x, centroid.position.y)
    }
    // Drag pans a picture bigger than the window.
    DragHandler {
        id: panDrag
        target: null
        enabled: stage.canPan
        acceptedModifiers: Qt.NoModifier
        property point startPan: Qt.point(0, 0)
        onActiveChanged: {
            if (active) {
                startPan = stage.shownPan;
                if (stage.mode === "fit")
                    stage.mode = "zoom";
            }
        }
        onTranslationChanged: if (active) {
            const moved = Logic.clampPan(Qt.point(startPan.x + translation.x, startPan.y + translation.y), stage.viewScale,
                                         stage.natW, stage.natH, stage.width, stage.height, stage.quarter);
            stage.pan = Qt.point(moved.x, moved.y);
        }
    }
    // No drag-out of the file (2026-11-12): Drag.Automatic bound to a DragHandler started a Wayland drag that never
    // ended on a plain drag over a picture that fits (a GIF), and the owner's pointer stayed held by it. Dragging a file
    // out comes back only as an explicit drag handle, tested on the real compositor first.
    // One click toggles the controls (singleTapped fires only once the double-tap interval has passed without a
    // second click); a double click is fit <-> 1:1 and nothing else. A press that becomes a drag is neither.
    function doubleTap(x, y) {
        if (Logic.toggleMode(stage.mode) === "actual")
            stage.setActual(x, y);
        else
            stage.fit();
    }
    TapHandler {
        acceptedButtons: Qt.LeftButton
        onSingleTapped: eventPoint => stage.tapped(eventPoint.position.x, eventPoint.position.y)
        onDoubleTapped: eventPoint => stage.doubleTap(eventPoint.position.x, eventPoint.position.y)
    }
    TapHandler {
        acceptedButtons: Qt.RightButton
        onTapped: eventPoint => stage.contextRequested(eventPoint.position.x, eventPoint.position.y)
    }
}
