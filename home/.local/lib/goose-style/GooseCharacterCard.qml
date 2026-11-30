import QtQuick
import QtQuick.Controls
import "Characters.js" as Characters

// A portrait card for picking a character: the character's face (GooseAvatar), its name
// and, optionally, its archetype. Cards sit side by side in a cast strip or grid, one per
// character, with equal widths; `selected` marks the current one with the avatar's
// accentLine rim and a full white name (the others rest muted). The face is a live orb while
// `animated` (the default) or `speaking`; otherwise it is a still portrait with no orb.
//     Row {
//         spacing: Theme.s1
//         Repeater {
//             model: Characters.list()
//             GooseCharacterCard { required property var modelData; width: GooseMetrics.px(80)
//                                  characterId: modelData.id; selected: modelData.id === current
//                                  onClicked: current = modelData.id }
//         }
//     }
// It is a radio-like button: Space, Return and Enter pick it.
AbstractButton {
    id: card

    property string characterId: Characters.DEFAULT_ID
    property bool selected: false
    property real avatarSize: GooseMetrics.px(48)
    property bool showTitle: true           // the archetype line under the name
    property bool speaking: false           // the avatar's orb speaks at `level`
    property real level: 0
    property bool animated: true            // the avatar's `live`; false: a still portrait, no orb
    property string previewState: ""        // "" | "hover" | "pressed" | "focus"

    readonly property var character: Characters.get(characterId)
    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool pressActive: enabled && (down || previewState === "pressed")
    readonly property bool focusActive: visualFocus || previewState === "focus"

    // Natural text widths (not the Column's), so the width never depends on itself.
    implicitWidth: Math.max(avatarSize + 2 * Theme.s3,
                            Math.ceil(Math.max(nameText.implicitWidth, showTitle ? titleText.implicitWidth : 0))
                            + 2 * Theme.s1)
    implicitHeight: topPadding + bottomPadding + avatarSize + Theme.s2 + labels.implicitHeight
    // No side padding: labels may use the whole card (the avatar is centred anyway).
    padding: 0
    topPadding: Theme.s2
    bottomPadding: Theme.s2
    hoverEnabled: true
    focusPolicy: Qt.StrongFocus
    opacity: enabled ? 1 : Theme.disabledOpacity

    Accessible.role: Accessible.RadioButton
    Accessible.name: character.name
    Accessible.description: character.title
    Accessible.checkable: true
    Accessible.checked: selected

    Keys.onReturnPressed: event => {
        event.accepted = true
        card.click()
    }
    Keys.onEnterPressed: event => {
        event.accepted = true
        card.click()
    }

    background: Rectangle {
        radius: Theme.radiusLg
        color: card.pressActive ? Theme.pressTint : card.hoverActive ? Theme.hoverTint : Theme.clear
        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }
    }

    contentItem: Item {
        GooseAvatar {
            id: avatar
            x: Math.round((parent.width - width) / 2)
            characterId: card.characterId
            size: card.avatarSize
            selected: card.selected
            speaking: card.speaking
            level: card.level
            live: card.animated
        }
        Column {
            id: labels
            y: avatar.height + Theme.s2
            width: parent.width
            spacing: GooseMetrics.px(2)

            Text {
                id: nameText
                width: parent.width
                text: card.character.name
                textFormat: Text.PlainText
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                color: card.selected || card.hoverActive ? Theme.text : Theme.textMuted
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
                font.weight: Theme.weightMedium
            }
            Text {
                id: titleText
                visible: card.showTitle
                width: parent.width
                text: card.character.title
                textFormat: Text.PlainText
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                color: Theme.textSubtle
                font.family: Theme.font
                font.pixelSize: Theme.fontCaption
            }
        }
    }

    GooseFocusRing {
        target: card
        radius: Theme.radiusLg
        offset: -Theme.focusWidth           // cards sit close together: an inset ring
        shown: card.focusActive
    }
}
