pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "goose-style"

// The menu half of a split tile: a chevron on the tile's own fill (its `tone` too, beside a live
// tile), a control-sm wide strip 2px after the ToolTile whose `segment` is "start".
AbstractButton {
    id: menuButton
    property bool on: false
    property string tone: ""
    property string hint: ""
    Layout.preferredWidth: Theme.controlSm
    Layout.fillHeight: true
    hoverEnabled: true
    focusPolicy: Qt.TabFocus
    opacity: enabled ? 1 : Theme.disabledOpacity
    Accessible.role: Accessible.Button
    Accessible.name: hint
    Keys.onReturnPressed: if (enabled) clicked()
    Keys.onEnterPressed: if (enabled) clicked()
    background: Rectangle {
        radius: Theme.radiusMd
        topLeftRadius: Theme.radiusXs
        bottomLeftRadius: Theme.radiusXs
        color: menuButton.tone.length > 0 ? Theme.toneSoft(menuButton.tone)
            : menuButton.on ? Theme.accentSoft
            : menuButton.down ? Theme.controlPressed : menuButton.hovered ? Theme.controlHover : Theme.control
        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            topLeftRadius: parent.topLeftRadius
            bottomLeftRadius: parent.bottomLeftRadius
            visible: menuButton.on || menuButton.tone.length > 0
            color: menuButton.down ? Theme.pressTint : menuButton.hovered ? Theme.hoverTint : Theme.clear
        }
        GooseFocusRing {
            radius: Theme.radiusMd
            offset: -Theme.focusWidth
            shown: menuButton.visualFocus
        }
    }
    contentItem: Item {
        GooseIcon {
            anchors.centerIn: parent
            name: "chevron-right"
            size: Theme.iconSm
            stroke: Theme.iconStroke
            color: menuButton.tone.length > 0 ? (menuButton.tone === "accent" ? Theme.accentText : Theme.tone(menuButton.tone))
                : menuButton.hovered ? Theme.text : Theme.textMuted
        }
    }
    HoverHandler { cursorShape: Qt.PointingHandCursor }
    GooseToolTip { visible: menuButton.hovered && menuButton.hint.length > 0; text: menuButton.hint }
}
