import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "style"
import "Ink.js" as Ink

// The drawing's toolbar, floating at the top of the screen (drag it by its grip): the seven tools and the four
// ink colours, each with its key in the corner (the glyph or the dot sits up and to the left, so the two never
// touch), then Undo, Clear and Done. An overlay surface with its hairline
// and a level-2 shadow; md controls in Theme.s1 padding, so the 12 px corners stay concentric. It stays
// clickable while the laser or the spotlight lets everything else through (the overlay's input region is the
// toolbar's `pill`). The overlay never takes the keyboard, so nothing here takes focus: the goose-ink keys
// are the keyboard's way in.
Item {
    id: bar

    property string tool: "pen"
    property string color: "ember"
    property bool canUndo: false
    property bool canClear: false

    signal toolPicked(string tool)
    signal colorPicked(string color)
    signal undoClicked()
    signal clearClicked()
    signal doneClicked()

    readonly property int sideRoom: Math.ceil(shadow.reachSide)
    readonly property int topRoom: Math.ceil(shadow.reachTop)
    readonly property int bottomRoom: Math.ceil(shadow.reachBottom)
    readonly property Item pillItem: pill
    readonly property bool dragging: drag.active
    // The corner a key takes in a tool or ink button: the glyph (or the dot) is centred in what is left.
    readonly property int keyRoom: GooseMetrics.px(4)
    // Moved by hand: its place no longer follows the screen's centre.
    property bool dragged: false

    implicitWidth: pill.width + 2 * sideRoom
    implicitHeight: pill.height + topRoom + bottomRoom

    // Keeps a toolbar that was dragged near an edge on the screen when the screen changes size.
    function clamp(): void {
        if (!parent)
            return;
        x = Math.round(Math.max(-sideRoom, Math.min(x, parent.width - width + sideRoom)));
        y = Math.round(Math.max(-topRoom, Math.min(y, parent.height - height + bottomRoom)));
    }
    width: implicitWidth
    height: implicitHeight
    Accessible.role: Accessible.ToolBar
    Accessible.name: "Drawing tools"

    // A key in a button's corner.
    component KeyCaption: Text {
        anchors { right: parent.right; bottom: parent.bottom; rightMargin: GooseMetrics.px(3); bottomMargin: GooseMetrics.px(1) }
        textFormat: Text.PlainText
        color: Theme.textSubtle
        font.family: Theme.font
        font.pixelSize: Theme.fontMicro
        font.weight: Theme.weightMedium
        Accessible.ignored: true
    }
    component GroupDivider: GooseDivider {
        orientation: Qt.Vertical
        Layout.fillHeight: false
        Layout.preferredHeight: Theme.iconLg
        Layout.leftMargin: Theme.s1
        Layout.rightMargin: Theme.s1
    }

    GooseShadow {
        id: shadow
        x: pill.x
        y: pill.y
        width: pill.width
        height: pill.height
        radius: pill.radius
        level: 2
    }

    Rectangle {
        id: pill
        x: bar.sideRoom
        y: bar.topRoom
        width: row.implicitWidth + 2 * Theme.s1
        height: Theme.controlMd + 2 * Theme.s1
        radius: Theme.radiusLg
        color: Theme.overlay

        // The hairline over the opaque fill, as kit panels draw it.
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            color: Theme.clear
            border.width: Theme.hairline
            border.color: Theme.line
        }

        RowLayout {
            id: row
            x: Theme.s1
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.s1

            Item {
                objectName: "inkToolbarGrip"
                Layout.preferredWidth: GooseMetrics.px(18)
                Layout.preferredHeight: Theme.controlMd
                Accessible.role: Accessible.Grip
                Accessible.name: "Move the toolbar"
                GooseIcon {
                    anchors.centerIn: parent
                    name: "grip-vertical"
                    size: Theme.iconSm
                    stroke: Theme.iconStroke
                    color: grip.hovered || drag.active ? Theme.textMuted : Theme.textSubtle
                }
                HoverHandler {
                    id: grip
                    cursorShape: drag.active ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                }
                DragHandler {
                    id: drag
                    target: bar
                    onActiveChanged: if (active) bar.dragged = true
                    xAxis.minimum: -bar.sideRoom
                    xAxis.maximum: bar.parent ? bar.parent.width - bar.width + bar.sideRoom : 0
                    yAxis.minimum: -bar.topRoom
                    yAxis.maximum: bar.parent ? bar.parent.height - bar.height + bar.bottomRoom : 0
                }
            }

            Repeater {
                model: Ink.TOOLS
                GooseIconButton {
                    id: toolButton
                    required property var modelData
                    objectName: "inkTool_" + modelData.id
                    iconName: modelData.glyph
                    iconSize: Theme.iconSm
                    rightPadding: bar.keyRoom
                    bottomPadding: bar.keyRoom
                    hint: modelData.label + " · " + modelData.key
                    selected: bar.tool === modelData.id
                    focusPolicy: Qt.NoFocus
                    onClicked: bar.toolPicked(modelData.id)
                    KeyCaption {
                        objectName: "inkKey_" + toolButton.modelData.id
                        text: toolButton.modelData.key
                        color: toolButton.selected ? Theme.accentText : Theme.textSubtle
                    }
                }
            }

            GroupDivider {}

            Repeater {
                model: Ink.COLORS
                InkSwatch {
                    required property var modelData
                    objectName: "inkColor_" + modelData.id
                    colorId: modelData.id
                    keyName: modelData.key
                    keyRoom: bar.keyRoom
                    hint: modelData.label + " · " + modelData.key
                    selected: bar.color === modelData.id
                    onClicked: bar.colorPicked(modelData.id)
                }
            }

            GroupDivider {}

            GooseIconButton {
                objectName: "inkUndo"
                iconName: "undo-2"
                hint: "Undo · Ctrl+Z"
                enabled: bar.canUndo
                focusPolicy: Qt.NoFocus
                onClicked: bar.undoClicked()
            }
            GooseIconButton {
                objectName: "inkClear"
                iconName: "trash"
                hint: "Clear the drawing · C"
                enabled: bar.canClear
                focusPolicy: Qt.NoFocus
                onClicked: bar.clearClicked()
            }

            GroupDivider {}

            GooseButton {
                objectName: "inkDone"
                text: "Done"
                hint: "Stop drawing · Esc"
                focusPolicy: Qt.NoFocus
                onClicked: bar.doneClicked()
            }
        }
    }
}
