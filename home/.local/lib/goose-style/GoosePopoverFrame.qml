import QtQuick

// The desktop shell's popover frame. Fill a PopupWindow with it and put the
// card at (sideRoom, topRoom): it reserves the room the card's shadow paints
// in, runs the entrance and exit, and gives the window an untransformed rest
// rectangle for its input mask (the mask never follows the entrance transform).
//     PopupWindow {
//         id: popup
//         implicitWidth: frame.implicitWidth
//         implicitHeight: frame.implicitHeight
//         color: "transparent"
//         mask: Region { item: frame.restItem }
//         onVisibleChanged: if (visible) frame.enter()
//         GoosePopoverFrame {
//             id: frame
//             anchors.fill: parent
//             onLeaveFinished: popup.visible = false
//             GooseCard { x: frame.sideRoom; y: frame.topRoom; fill: Theme.overlay; elevation: 2 }
//         }
//     }
// enter(): a fade, a 6px rise and 0.98 -> 1 over durBase, growing from `origin`
// (the bottom: popovers open above the dock). leave(): a durFast fade, then
// leaveFinished() (at once without motion). Guard timers finish either
// transition if frames stall, so an invisible popover never keeps its window
// and input region. menu: true is the menu flavour (a fade and 0.97 -> 1, no
// rise; leave() finishes at once). The rest rectangle is the bounds of the
// frame's children, so it follows the card's size.
Item {
    id: frame

    property int level: 2                       // the card's GooseShadow level: room to reserve
    property bool menu: false
    property int origin: Item.Bottom            // transform origin of the entrance
    property int maxSideRoom: GooseMetrics.gap  // side room is capped by the window's margin
    readonly property int sideRoom: Math.min(Math.ceil(reach.reachSide), maxSideRoom)
    readonly property int topRoom: Math.ceil(reach.reachTop)
    readonly property int bottomRoom: Math.ceil(reach.reachBottom)
    readonly property bool leaving: exit.running
    readonly property Item restItem: rest
    property real progress: 1                   // entrance, 0 -> 1
    property real fade: 1                       // exit, 1 -> 0
    default property alias content: stage.data
    signal leaveFinished()

    implicitWidth: rest.width + 2 * sideRoom
    implicitHeight: rest.height + topRoom + bottomRoom

    function enter() {
        exit.stop()
        exitGuard.stop()
        entrance.stop()
        fade = 1
        progress = Theme.motion ? 0 : 1
        if (Theme.motion) {
            entrance.start()
            entranceGuard.restart()
        }
    }
    function leave() {
        entrance.stop()
        entranceGuard.stop()
        progress = 1
        if (!Theme.motion || menu) {
            exit.stop()
            fade = 1
            leaveFinished()
        } else if (!exit.running) {
            exit.start()
            exitGuard.restart()
        }
    }

    // Measures the shadow's reach only; hidden, it builds no layers.
    GooseShadow {
        id: reach
        visible: false
        level: frame.level
    }

    // Where the card rests: its children's bounds, outside the transformed stage.
    Item {
        id: rest
        x: stage.childrenRect.x
        y: stage.childrenRect.y
        width: stage.childrenRect.width
        height: stage.childrenRect.height
    }

    Item {
        id: stage
        anchors.fill: parent
        opacity: frame.progress * frame.fade
        scale: frame.menu ? 0.97 + 0.03 * frame.progress : 0.98 + 0.02 * frame.progress
        transformOrigin: frame.origin
        transform: Translate { y: frame.menu ? 0 : Theme.space(1.5) * (1 - frame.progress) }
    }

    NumberAnimation {
        id: entrance
        target: frame
        property: "progress"
        from: 0
        to: 1
        duration: Theme.durBase
        easing.type: Easing.BezierSpline
        easing.bezierCurve: Theme.easeEmphasized
        onFinished: entranceGuard.stop()
    }
    NumberAnimation {
        id: exit
        target: frame
        property: "fade"
        from: 1
        to: 0
        duration: Theme.durFast
        easing.type: Theme.easeStandard
        onFinished: {
            exitGuard.stop()
            frame.leaveFinished()
        }
    }
    // Stalled frames never leave the card invisible or hold a faded-out popover
    // (and its input region) open.
    Timer {
        id: entranceGuard
        interval: Theme.durBase + 150
        onTriggered: if (entrance.running) entrance.complete()
    }
    Timer {
        id: exitGuard
        interval: Theme.durFast + 150
        onTriggered: {
            if (!exit.running)
                return
            exit.stop()
            frame.leaveFinished()
        }
    }
}
