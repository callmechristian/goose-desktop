import QtQuick
import QtQuick.Controls
import "style"

// An ink colour on the drawing's toolbar: a dot of the colour (Theme.ink) in a square button the size of the
// toolbar's icon buttons, with the same hover, press and selected looks as a ghost GooseIconButton (selected:
// accentSoft), its key in the corner (the dot is centred in the rest, keyRoom up and to the left), and the
// colour's name with its key as the tooltip and accessible name.
AbstractButton {
    id: swatch

    property string colorId: "ember"
    property string keyName: ""
    property string hint: ""
    property bool selected: false
    property string size: "md"
    property string previewState: ""         // "" | "hover" | "pressed"
    property int keyRoom: 0

    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool pressActive: enabled && (down || previewState === "pressed")
    readonly property int controlHeight: Theme.controlHeight(size)
    readonly property real dot: size === "sm" ? GooseMetrics.px(14) : GooseMetrics.px(16)

    implicitWidth: controlHeight
    implicitHeight: controlHeight
    padding: 0
    hoverEnabled: true
    focusPolicy: Qt.NoFocus
    opacity: enabled ? 1 : Theme.disabledOpacity
    Accessible.role: Accessible.Button
    Accessible.name: hint
    Accessible.selected: selected

    background: Rectangle {
        radius: Theme.controlRadius(swatch.size)
        color: swatch.selected ? Theme.accentSoft
             : swatch.pressActive ? Theme.pressTint : swatch.hoverActive ? Theme.hoverTint : Theme.clear
        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            visible: swatch.selected
            color: swatch.pressActive ? Theme.pressTint : swatch.hoverActive ? Theme.hoverTint : Theme.clear
        }
    }

    contentItem: Item {
        Rectangle {
            objectName: "inkDot"
            width: swatch.dot
            height: width
            radius: width / 2
            x: Math.round((parent.width - swatch.keyRoom - width) / 2)
            y: Math.round((parent.height - swatch.keyRoom - height) / 2)
            color: Theme.ink(swatch.colorId)
            border.width: Theme.hairline
            border.color: Theme.lineStrong
        }
    }

    Text {
        objectName: "inkKey"
        visible: swatch.keyName.length > 0
        anchors { right: parent.right; bottom: parent.bottom; rightMargin: GooseMetrics.px(3); bottomMargin: GooseMetrics.px(1) }
        text: swatch.keyName
        textFormat: Text.PlainText
        color: swatch.selected ? Theme.accentText : Theme.textSubtle
        font.family: Theme.font
        font.pixelSize: Theme.fontMicro
        font.weight: Theme.weightMedium
        Accessible.ignored: true
    }

    Loader {
        active: swatch.hint.length > 0 && swatch.hovered && !swatch.pressed
        sourceComponent: GooseToolTip {
            parent: swatch
            text: swatch.hint
            visible: true
        }
    }
}
