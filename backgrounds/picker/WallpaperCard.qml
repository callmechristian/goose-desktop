pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import "style"

// A gallery card: a 16:9 preview over a name and a caption. The chosen card's
// preview takes an accentLine rim and its name turns white, never a filled card;
// hover brightens the rim's hairline. The gallery is one tab stop (the chosen
// card): the arrow keys move between cards, and Space, Return or Enter chooses.
//     WallpaperCard { text: "Plasma"; caption: "Flowing patterns"; selected: true
//                     ScenePreview { anchors.fill: parent; animation: ... } }
// placeholderIcon replaces the preview while there is nothing to show (a file not
// chosen yet). inUse says the card is the wallpaper saved for this target.
AbstractButton {
    id: card

    property string caption
    property bool selected: false
    property bool inUse: false
    property string placeholderIcon: ""
    property string previewState: ""        // "" | "hover" | "pressed" | "focus" (screenshots)
    default property alias preview: previewSlot.data

    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool pressActive: enabled && (down || previewState === "pressed")
    readonly property bool focusActive: visualFocus || previewState === "focus"
    readonly property real previewHeight: Math.round(width * 9 / 16)
    readonly property string shownCaption: inUse ? "In use" : caption

    implicitWidth: GooseMetrics.px(176)
    implicitHeight: previewHeight + Theme.s2 + nameText.implicitHeight + Theme.space(0.5) + captionText.implicitHeight
    padding: 0
    hoverEnabled: true
    focusPolicy: Qt.StrongFocus
    opacity: enabled ? 1 : Theme.disabledOpacity

    Accessible.role: Accessible.RadioButton
    Accessible.name: text
    Accessible.description: shownCaption
    Accessible.checkable: true
    Accessible.checked: selected

    Keys.onReturnPressed: card.clicked()
    Keys.onEnterPressed: card.clicked()

    background: Item {}
    contentItem: Item {
        implicitWidth: card.implicitWidth
        implicitHeight: card.implicitHeight

        Item {
            id: previewBox
            width: card.width
            height: card.previewHeight

            Item {
                id: previewSlot
                anchors.fill: parent
                visible: card.placeholderIcon.length === 0
            }
            Rectangle {
                anchors.fill: parent
                visible: card.placeholderIcon.length > 0
                radius: Theme.radiusMd
                color: Theme.sunken
                border.width: Theme.hairline
                border.color: Theme.line
                GooseIcon {
                    anchors.centerIn: parent
                    name: card.placeholderIcon
                    size: Theme.iconXl
                    stroke: Theme.iconStroke
                    color: card.hoverActive ? Theme.textMuted : Theme.textSubtle
                }
            }
            // Pressed: a brief tint over the picture.
            Rectangle {
                anchors.fill: parent
                radius: Theme.radiusMd
                color: card.pressActive ? Theme.pressTint : Theme.clear
                Behavior on color {
                    enabled: Theme.motion
                    ColorAnimation { duration: Theme.durFast }
                }
            }
            // The selection rim sits on the preview's edge; the focus ring stays outside it.
            Rectangle {
                anchors.fill: parent
                radius: Theme.radiusMd
                color: "transparent"
                border.width: card.selected ? Theme.focusWidth : Theme.hairline
                border.color: card.selected ? Theme.accentLine : card.hoverActive ? Theme.lineHover : Theme.clear
                Behavior on border.color {
                    enabled: Theme.motion
                    ColorAnimation { duration: Theme.durFast }
                }
            }
            GooseFocusRing {
                target: previewBox
                radius: Theme.radiusMd
                shown: card.focusActive
            }
        }

        Text {
            id: nameText
            y: previewBox.height + Theme.s2
            width: card.width
            text: card.text
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: card.selected || card.hoverActive ? Theme.text : Theme.textMuted
            font.family: Theme.font
            font.pixelSize: Theme.fontSmall
            font.weight: card.selected ? Theme.weightMedium : Theme.weightRegular
        }
        Text {
            id: captionText
            y: nameText.y + nameText.height + Theme.space(0.5)
            width: card.width
            text: card.shownCaption
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: Theme.textSubtle
            font.family: Theme.font
            font.pixelSize: Theme.fontCaption
        }
    }
}
