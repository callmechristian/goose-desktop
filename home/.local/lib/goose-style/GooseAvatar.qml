import QtQuick
import "Characters.js" as Characters

// A character portrait: the character's orb in a soft circular well, with an optional emblem
// badge. Display only (put it inside a clickable card or row for selection and focus).
//     GooseAvatar { characterId: "honk"; size: GooseMetrics.px(64); selected: true }
//     GooseAvatar { characterId: "lab_ai"; speaking: player.busy; level: player.level }
//     GooseAvatar { characterId: "butler"; live: true }      // breathes at rest too
// size: 24-160. At rest it is a still portrait: the live orb's first frame as a small image
// (Characters.portrait, shared by every avatar of that character and size), so a permanent
// avatar builds no VoiceOrb. While `speaking`, or with `live: true`, the live VoiceOrb fades in
// over it and follows `level`; it is released a moment after it is no longer wanted.
// `animated` is the older name for `live`.
// `selected` turns the well's own edge into a 2px accentLine ring: a selection mark, never the 2px
// focus ring with its gap (that belongs to the card or row around the avatar).
Item {
    id: avatar

    property string characterId: Characters.DEFAULT_ID
    property real size: GooseMetrics.px(64)
    property bool speaking: false
    property real level: 0
    property bool selected: false
    property bool live: false                   // true: the live orb (breathing) also at rest
    property alias animated: avatar.live        // older name for `live`
    property bool showEmblem: size >= GooseMetrics.px(48)
    property color wellColor: Theme.sunken      // the frame's fill; match the surface it sits on

    readonly property var character: Characters.get(characterId)
    readonly property bool orbActive: orbLoader.status === Loader.Ready   // the live VoiceOrb exists

    implicitWidth: size
    implicitHeight: size
    Accessible.role: Accessible.Graphic
    Accessible.name: character.name + (speaking ? ", speaking" : "") + (selected ? ", selected" : "")

    Rectangle {
        id: well
        anchors.fill: parent
        radius: width / 2
        color: avatar.wellColor
        border.width: Theme.hairline
        border.color: Theme.line
    }

    // The orb fills the well: its light fades out at its inscribed circle, and a portrait body
    // fills ~70% of it. A hidden avatar (say, in a closed popup) makes no portrait.
    Image {
        id: still
        readonly property int pixels: Math.max(8, Math.round(width * avatar.Screen.devicePixelRatio))
        x: orbLoader.x
        y: orbLoader.y
        width: orbLoader.width
        height: orbLoader.height
        visible: !(avatar.orbActive && orbLoader.opacity >= 1)
        source: avatar.visible ? Characters.portrait(avatar.characterId, pixels) : ""
        sourceSize.width: pixels
        sourceSize.height: pixels
        smooth: true
        cache: true
        asynchronous: false
    }

    // The live orb: built while speaking or live (and shown), faded in over the still portrait and
    // released a moment after it is no longer wanted (a quick stop and start reuses it).
    Loader {
        id: orbLoader
        readonly property bool wanted: (avatar.speaking || avatar.live) && avatar.visible
        width: Math.round(avatar.size)
        height: width
        x: Math.round((avatar.width - width) / 2)
        y: Math.round((avatar.height - height) / 2)
        active: wanted || linger.running
        opacity: wanted && status === Loader.Ready ? 1 : 0
        Behavior on opacity {
            enabled: Theme.motion
            NumberAnimation { duration: Theme.durBase }
        }
        onWantedChanged: {
            if (wanted || !Theme.motion || !avatar.orbActive)
                linger.stop()
            else
                linger.restart()
        }
        sourceComponent: VoiceOrb {
            bodyScale: 1.2
            skin: avatar.character.skin
            phase: avatar.speaking ? "speaking" : "idle"
            level: avatar.speaking ? avatar.level : 0
            running: avatar.visible
            seed: Characters.indexOf(avatar.characterId) * 131.7     // as Characters.portrait
            label: avatar.character.name
            Accessible.ignored: true
        }
    }
    Timer {
        id: linger
        interval: Theme.durSlow + Theme.durBase       // the fade out and the orb's blend to idle
    }

    // Selection: the well's edge in accentLine, flush with it (no gap, inside the bounds).
    Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: "transparent"
        border.width: GooseMetrics.px(2)
        border.color: Theme.accentLine
        visible: opacity > 0
        opacity: avatar.selected ? 1 : 0
        Behavior on opacity {
            enabled: Theme.motion
            NumberAnimation { duration: Theme.durFast }
        }
    }

    // Emblem: the character's Lucide mark in a small badge on the lower right of the well.
    Rectangle {
        id: badge
        visible: avatar.showEmblem
        readonly property real d: Math.round(Math.max(GooseMetrics.px(16), Math.min(GooseMetrics.px(28), avatar.size * 0.3)))
        width: d
        height: d
        radius: d / 2
        // Centered on the well's edge at 45 degrees, nudged inward so it stays inside the bounds.
        x: Math.round(avatar.size * (0.5 + 0.5 * Math.SQRT1_2) - d * 0.62)
        y: x
        color: Theme.overlay
        border.width: Theme.hairline
        border.color: Theme.lineStrong
        GooseIcon {
            anchors.centerIn: parent
            name: avatar.character.emblem
            size: Math.round(badge.d * 0.58)
            stroke: Theme.iconStroke
            color: avatar.character.skin.colorCore
        }
    }
}
