pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "goose-style"

// A 32px menu-style row (the GooseMenuItem look) of the dock's window chooser: the app icon, the window
// title and a check on the focused window. A minimized window's title is
// textMuted, with the minimize glyph where the check would be. `current` is
// the menu's one highlight: the pointer moves it as the arrow keys do
// (`pointed`), so two rows never look lit and Enter acts on the row that does.
AbstractButton {
    id: row
    property string appId: ""
    property bool current: false
    property bool focusedWindow: false
    property bool minimized: false
    signal pointed()
    readonly property bool lit: enabled && current
    onHoveredChanged: if (hovered) pointed()
    implicitHeight: GooseMetrics.compactRow
    implicitWidth: GooseMetrics.px(240)
    leftPadding: Theme.s2
    rightPadding: Theme.s2
    hoverEnabled: true
    focusPolicy: Qt.NoFocus
    Accessible.role: Accessible.MenuItem
    Accessible.name: text + (minimized ? ", minimized" : "")
    Accessible.selected: current
    background: Rectangle {
        radius: Theme.radiusSm
        color: row.down ? Theme.pressTint : row.lit ? Theme.hoverTint : Theme.clear
        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }
    }
    contentItem: RowLayout {
        spacing: Theme.space(2.5)
        AppIcon {
            Layout.preferredWidth: Theme.iconSm
            Layout.preferredHeight: Theme.iconSm
            appId: row.appId
            size: Theme.iconSm
            fallbackColor: row.lit ? Theme.text : row.minimized ? Theme.textSubtle : Theme.textMuted
        }
        Text {
            Layout.fillWidth: true
            text: row.text
            textFormat: Text.PlainText
            elide: Text.ElideRight
            color: row.minimized ? Theme.textMuted : Theme.text
            font.family: Theme.font
            font.pixelSize: Theme.fontBody
            font.weight: row.focusedWindow ? Theme.weightMedium : Theme.weightRegular
        }
        GooseIcon {
            visible: row.focusedWindow || row.minimized
            name: row.minimized ? "minimize-2" : "check"
            size: Theme.iconSm
            stroke: Theme.iconStroke
            color: row.minimized ? Theme.textSubtle : Theme.accentText
        }
    }
    HoverHandler { cursorShape: Qt.PointingHandCursor }
}
