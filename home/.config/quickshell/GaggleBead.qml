pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Effects
import "goose-style"
import "GaggleBeads.js" as Beads

// One bubble of the dock's Messenger beads (docs/design/p17/M-Beads.dc.html in the Messenger repo): a
// conversation's photo (or its initials on a tint) in a circle straight on the wallpaper, an Ember ring
// when it asks for me, a mark at the top right for the unread count, an @ or a reaction. A bubble never fades: it
// stays until the user closes it, from its right-click menu (`menuRequested`) or with a middle click. A plain left click opens the chat.
// Nothing on the bubble changes under the pointer: no x, no badge giving way (docs/messenger-beads.md). With `hidden` > 0 it is the "+N" bead for the conversations that did not
// fit. With `interactive` off it is only an avatar (a row of the "+N" list draws it so). A plain Item: the dock's panel
// window cuts its input to the circle (the ring is a hit area too).
Item {
    id: bead
    property var item: null                     // GaggleBeads.normalizeItem, null for "+N"
    property int hidden: 0
    property real size: Theme.controlLg + Theme.s1
    property bool interactive: true
    // How far the mark reaches past the bead's right edge and above its top: the strip's own, or more for a small avatar in
    // a row of the "+N" list, so the mark does not cover the initials.
    property real markReach: Theme.s1 * 0.75
    readonly property bool overflow: hidden > 0
    readonly property bool pressed: tap.pressed
    // A real conversation's bubble (not "+N", not an avatar in a row): it has the menu and the middle click.
    readonly property bool closable: interactive && item !== null && !overflow
    readonly property bool hovered: hover.hovered
    readonly property bool ringed: item !== null && item.news
    readonly property var mark: item !== null ? Beads.badge(item) : null
    readonly property string label: overflow ? hidden + " more conversations" : Beads.describe(item)
    // The ring: a surface-coloured band, then an Ember one, outside the bead.
    readonly property real ringWidth: Theme.s1 / 2
    readonly property real ringOuter: ringWidth * 2
    // A photo is cut to the circle by a mask (a shader), which the software renderer lacks: initials show there.
    readonly property bool gpu: GraphicsInfo.api === GraphicsInfo.OpenGL || GraphicsInfo.api === GraphicsInfo.Vulkan
        || GraphicsInfo.api === GraphicsInfo.Metal || GraphicsInfo.api === GraphicsInfo.Direct3D11
        || GraphicsInfo.api === GraphicsInfo.Direct3D12
    readonly property bool photoShown: !overflow && gpu && photo.status === Image.Ready
    signal clicked()
    signal closeRequested()
    signal menuRequested()

    width: size
    height: size
    scale: pressed ? 0.94 : 1
    Behavior on scale { enabled: Theme.motion; NumberAnimation { duration: Theme.durFast } }
    Accessible.role: Accessible.Button
    Accessible.name: label

    Rectangle {
        visible: opacity > 0
        opacity: bead.ringed ? 1 : 0
        Behavior on opacity { enabled: Theme.motion; NumberAnimation { duration: Theme.durBase } }
        anchors.centerIn: parent
        width: bead.size + 2 * bead.ringOuter
        height: width
        radius: width / 2
        color: Theme.accent
        Rectangle {
            anchors.centerIn: parent
            width: bead.size + 2 * bead.ringWidth
            height: width
            radius: width / 2
            color: Theme.surface
        }
    }
    // The disc: a tint with initials, or the "+N" well.
    Rectangle {
        id: disc
        anchors.fill: parent
        radius: width / 2
        color: bead.overflow ? Theme.surface : (bead.item !== null ? Beads.tint(bead.item.key) : Theme.control)
        border.width: bead.overflow ? Theme.hairline : 0
        border.color: Theme.lineStrong
        Text {
            anchors.centerIn: parent
            visible: !bead.photoShown
            text: bead.overflow ? "+" + bead.hidden : Beads.initials(bead.item !== null ? bead.item.name : "")
            textFormat: Text.PlainText
            color: bead.overflow ? Theme.textMuted : Theme.text
            font.family: Theme.font
            font.pixelSize: Math.round(bead.size * (bead.overflow ? 0.34 : 0.36))
            font.weight: bead.overflow ? Theme.weightMedium : Theme.weightSemibold
        }
    }
    // The photo, cut to the circle.
    Image {
        id: photo
        anchors.fill: parent
        visible: false
        layer.enabled: bead.gpu
        source: bead.gpu && !bead.overflow && bead.item !== null ? bead.item.photo : ""
        sourceSize.width: Math.max(1, Math.round(bead.size * 2))
        sourceSize.height: Math.max(1, Math.round(bead.size * 2))
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        cache: true
        smooth: true
    }
    Item {
        id: circle
        anchors.fill: parent
        visible: false
        layer.enabled: bead.gpu
        Rectangle { anchors.fill: parent; radius: width / 2; color: "black" }
    }
    MultiEffect {
        anchors.fill: parent
        visible: bead.photoShown
        source: photo
        maskEnabled: true
        maskSource: circle
        maskThresholdMin: 0.5
        maskSpreadAtMin: 1.0
    }
    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: bead.hovered ? Theme.hoverTint : "transparent"
        Behavior on color { enabled: Theme.motion; ColorAnimation { duration: Theme.durFast } }
    }

    // The mark: the unread count, an @ or a reaction, Ember with a surface rim.
    Rectangle {
        id: rim
        objectName: "beadBadge"
        visible: bead.mark !== null
        // A new count, @ or reaction pops the mark.
        readonly property string shownText: bead.mark !== null ? bead.mark.text : ""
        property string lastText: ""
        onShownTextChanged: {
            if (shownText !== "" && shownText !== lastText && Theme.motion && bead.interactive)
                markPop.restart();
            lastText = shownText;
        }
        transformOrigin: Item.Center
        Component.onCompleted: lastText = shownText
        SequentialAnimation {
            id: markPop
            NumberAnimation { target: rim; property: "scale"; from: 0.6; to: 1.18; duration: Theme.durFast; easing.type: Easing.OutCubic }
            NumberAnimation { target: rim; property: "scale"; to: 1; duration: Theme.durBase; easing.type: Easing.OutBack }
        }
        x: bead.size - width + bead.markReach
        y: -bead.markReach
        width: Math.max(markText.implicitWidth + Theme.s2 + Theme.s1, GooseMetrics.px(18) + 2 * Theme.s1 / 2)
        height: GooseMetrics.px(18) + Theme.s1
        radius: height / 2
        color: Theme.surface
        Rectangle {
            anchors.centerIn: parent
            width: parent.width - Theme.s1
            height: parent.height - Theme.s1
            radius: height / 2
            color: Theme.accent
            Text {
                id: markText
                anchors.centerIn: parent
                text: bead.mark !== null ? bead.mark.text : ""
                textFormat: Text.PlainText
                color: Theme.textOnAccent
                font.family: Theme.font
                font.pixelSize: Theme.fontCaption - 1
                font.weight: Theme.weightSemibold
            }
        }
    }

    HoverHandler {
        id: hover
        enabled: bead.interactive
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        cursorShape: Qt.PointingHandCursor
    }
    TapHandler {
        id: tap
        enabled: bead.interactive
        acceptedButtons: Qt.LeftButton
        gesturePolicy: TapHandler.ReleaseWithinBounds
        onTapped: bead.clicked()
    }
    // A right click opens the bubble's menu (never the chat); "+N" has none.
    TapHandler {
        enabled: bead.closable
        acceptedButtons: Qt.RightButton
        gesturePolicy: TapHandler.ReleaseWithinBounds
        onTapped: bead.menuRequested()
    }
    // A middle click closes it too (never opens it).
    TapHandler {
        enabled: bead.closable
        acceptedButtons: Qt.MiddleButton
        gesturePolicy: TapHandler.ReleaseWithinBounds
        onTapped: bead.closeRequested()
    }
}
