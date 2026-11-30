import QtQuick
import QtQuick.Shapes
import "style"
import "GaggleClient.js" as Gaggle

// A conversation's face for quick reply: the photo in a circle, else the person's initials on a
// muted tile, or the Lucide `users` glyph for a group, with the network's badge at the bottom
// right. The photo is cut to a circle by a mask the colour of the surface behind it (`backdrop`),
// which draws the same in the software renderer and on the GPU (no shader needed).
Item {
    id: avatar

    property real size: 64
    property string source: ""              // the photo's URL (it carries a signature, never the token), or ""
    property string name: ""
    property bool group: false
    property string network: ""             // "whatsapp" | "telegram" | "" (no badge)
    property color backdrop: Theme.overlay  // the surface this sits on: the mask and the badge's rim
    readonly property bool photoShown: photo.status === Image.Ready

    implicitWidth: size
    implicitHeight: size
    width: size
    height: size
    Accessible.ignored: true

    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: Theme.control
    }
    Text {
        anchors.centerIn: parent
        visible: !avatar.group && !avatar.photoShown
        text: Gaggle.initials(avatar.name)
        textFormat: Text.PlainText
        color: Theme.textMuted
        font.family: Theme.font
        font.pixelSize: Math.round(avatar.size * 0.36)
        font.weight: Theme.weightMedium
    }
    GooseIcon {
        anchors.centerIn: parent
        visible: avatar.group && !avatar.photoShown
        name: "users"
        size: Math.round(avatar.size * 0.46)
        stroke: Theme.iconStroke
        color: Theme.textMuted
    }
    Image {
        id: photo
        anchors.fill: parent
        source: avatar.source
        sourceSize.width: Math.max(1, Math.round(avatar.size * 2))
        sourceSize.height: Math.max(1, Math.round(avatar.size * 2))
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        cache: true
        smooth: true
        visible: status === Image.Ready
    }
    // The square's corners, painted over in the surface's colour: an even-odd square with a circle
    // taken out of it.
    Shape {
        anchors.fill: parent
        anchors.margins: -1
        visible: avatar.photoShown
        antialiasing: true
        layer.enabled: true
        layer.samples: 4
        ShapePath {
            fillRule: ShapePath.OddEvenFill
            fillColor: avatar.backdrop
            strokeWidth: -1
            PathSvg {
                path: "M0,0 H" + (avatar.size + 2) + " V" + (avatar.size + 2) + " H0 Z "
                      + "M1," + (avatar.size / 2 + 1) + " a" + (avatar.size / 2) + "," + (avatar.size / 2) + " 0 1,0 " + avatar.size + ",0 "
                      + "a" + (avatar.size / 2) + "," + (avatar.size / 2) + " 0 1,0 " + (-avatar.size) + ",0 Z"
            }
        }
    }

    // The network's badge: a disc in the network's tone with its glyph, rimmed in the backdrop.
    Rectangle {
        id: badge
        visible: avatar.network.length > 0
        readonly property real diameter: Math.round(avatar.size * 0.36)
        width: diameter
        height: diameter
        radius: diameter / 2
        x: avatar.width - diameter + Math.round(diameter * 0.12)
        y: avatar.height - diameter + Math.round(diameter * 0.12)
        color: Gaggle.networkColor(avatar.network)
        border.width: Math.max(2, Math.round(avatar.size / 28))
        border.color: avatar.backdrop
        GooseIcon {
            anchors.centerIn: parent
            name: Gaggle.networkIcon(avatar.network)
            size: Math.round(badge.diameter * 0.56)
            stroke: 2.2
            color: Theme.text
        }
    }
}
