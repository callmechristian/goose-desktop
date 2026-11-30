import QtQuick
import "style"
import "Ink.js" as Ink

// The presenting overlay's drawing surface, the size of its screen: the finished strokes, the one being drawn,
// the spotlight, the laser, the eraser's ring, a brief preview of a new pen size, and the toolbar on top.
// The draw tools take the pointer here (the window's input region is all of it); the laser and the spotlight
// follow the controller's pointer, which the compositor feeds while clicks go through to the slides. The laser's
// dot is drawn over the toolbar too: the compositor hides the arrow on the laser's screen, so over the toolbar
// the dot is the pointer.
Item {
    id: scene

    required property var controller

    readonly property Item toolbarItem: toolbar
    readonly property Item laser: laserPointer
    readonly property int strokeCount: strokes.count
    // The toolbar's own rectangle in the scene: the window's input region while the laser or spotlight is on.
    readonly property rect toolbarRect: Qt.rect(toolbar.x + toolbar.pillItem.x, toolbar.y + toolbar.pillItem.y,
                                                toolbar.pillItem.width, toolbar.pillItem.height)
    // A touchpad scrolls in small steps: one size step per notch's worth.
    property real wheelRest: 0

    Accessible.role: Accessible.Pane
    Accessible.name: "Drawing on screen"
    onWidthChanged: if (toolbar.dragged) toolbar.clamp()
    onHeightChanged: if (toolbar.dragged) toolbar.clamp()

    StrokeLayer {
        id: strokes
        anchors.fill: parent
        strokes: scene.controller.doc.strokes
    }

    InkStroke {
        spec: scene.controller.live
    }

    Spotlight {
        anchors.fill: parent
        shown: scene.controller.ink && scene.controller.tool === "spotlight"
        center: scene.controller.pointer
        radius: scene.controller.spotlightRadius
    }

    LaserPointer {
        id: laserPointer
        anchors.fill: parent
        z: 1                 // over the toolbar (it takes no input)
        shown: scene.controller.ink && scene.controller.tool === "laser"
        position: scene.controller.pointer
        present: scene.controller.pointerInside
        ink: Theme.ink(scene.controller.color)
    }

    // The eraser's reach, at the pointer: a light ring with a dark edge, readable on any slide.
    Rectangle {
        visible: scene.controller.drawing && scene.controller.tool === "eraser" && scene.controller.pointerInside
        width: 2 * scene.controller.eraserRadius
        height: width
        radius: width / 2
        x: scene.controller.pointer.x - width / 2
        y: scene.controller.pointer.y - height / 2
        color: Theme.alpha(Theme.text, 0.12)
        border.width: Theme.focusWidth
        border.color: Theme.text
        Rectangle {
            anchors.fill: parent
            anchors.margins: -Theme.hairline
            radius: width / 2
            color: Theme.clear
            border.width: Theme.hairline
            border.color: Theme.lineInverse
        }
    }

    // A new pen or highlighter size, shown at the pointer for a moment.
    Rectangle {
        id: sizePreview
        property real size: 0
        width: Math.max(size, GooseMetrics.px(4))
        height: width
        radius: width / 2
        x: scene.controller.pointer.x - width / 2
        y: scene.controller.pointer.y - height / 2
        color: Theme.ink(scene.controller.color)
        border.width: Theme.hairline
        border.color: Theme.lineInverse
        opacity: 0
        visible: opacity > 0
        SequentialAnimation {
            id: sizeFlash
            PropertyAction { target: sizePreview; property: "opacity"; value: scene.controller.tool === "highlighter" ? Ink.HIGHLIGHTER_OPACITY : 1 }
            PauseAnimation { duration: 500 }
            NumberAnimation { target: sizePreview; property: "opacity"; to: 0; duration: Theme.durSlow; easing.type: Theme.easeStandard }
        }
        Connections {
            target: scene.controller
            function onSizeStepped(width) {
                sizePreview.size = width;
                sizeFlash.restart();
            }
        }
    }

    MouseArea {
        id: input
        anchors.fill: parent
        enabled: scene.controller.drawing
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton
        cursorShape: Qt.CrossCursor
        onPressed: mouse => scene.controller.strokeBegin(mouse.x, mouse.y)
        onPositionChanged: mouse => {
            scene.controller.hover(mouse.x, mouse.y, true);
            if (pressed)
                scene.controller.strokeMove(mouse.x, mouse.y);
        }
        onReleased: mouse => scene.controller.strokeEnd(mouse.x, mouse.y)
        onCanceled: scene.controller.strokeCancel()
        onExited: scene.controller.hover(scene.controller.pointer.x, scene.controller.pointer.y, false)
        onWheel: wheel => {
            scene.wheelRest += wheel.angleDelta.y;
            while (Math.abs(scene.wheelRest) >= 120) {
                scene.controller.wheel(scene.wheelRest > 0 ? 1 : -1);
                scene.wheelRest -= scene.wheelRest > 0 ? 120 : -120;
            }
        }
    }

    InkToolbar {
        id: toolbar
        objectName: "inkToolbar"
        x: Math.round((scene.width - width) / 2)
        y: Theme.s6 - topRoom
        visible: scene.controller.ink
        tool: scene.controller.tool
        color: scene.controller.color
        canUndo: scene.controller.doc.history.length > 0
        canClear: scene.controller.doc.strokes.length > 0
        onToolPicked: name => scene.controller.shortcut(name)
        onColorPicked: name => scene.controller.shortcut(name)
        onUndoClicked: scene.controller.shortcut("undo")
        onClearClicked: scene.controller.shortcut("clear")
        onDoneClicked: scene.controller.shortcut("off")
    }
}
