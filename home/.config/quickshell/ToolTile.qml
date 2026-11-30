pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "goose-style"

// A tool tile (the Desktop tools grid, the phone popover): icon, name and a one-line status. `on` is
// the toggled look and `tone` a live state (recording, the phone camera). `chevron` marks a tile that
// opens a menu; `segment` makes it the body of a split tile (see TileMenuButton). Two columns of them
// sit Theme.s2 apart, each Layout.fillWidth with an equal preferred width.
AbstractButton {
    id: tile
    property string iconName
    property string status
    property string tone: ""
    property bool on: false
    property bool chevron: true
    property bool toggles: false
    property string segment: ""
    property string hintText: ""
    property string previewState: ""
    readonly property bool hoverActive: enabled && (hovered || previewState === "hover")
    readonly property bool pressActive: enabled && (down || previewState === "pressed")
    readonly property color ink: tone.length > 0 ? (tone === "accent" ? Theme.accentText : Theme.tone(tone))
        : on ? Theme.accentText : Theme.text
    readonly property real innerRadius: Theme.radiusXs
    Layout.fillWidth: true
    Layout.preferredWidth: 1
    implicitHeight: GooseMetrics.px(56)
    hoverEnabled: true
    focusPolicy: Qt.TabFocus
    leftPadding: Theme.s3
    rightPadding: chevron ? Theme.s2 : Theme.s3
    topPadding: Theme.s2
    bottomPadding: Theme.s2
    opacity: enabled ? 1 : Theme.disabledOpacity
    Accessible.role: Accessible.Button
    Accessible.name: text
    Accessible.description: status
    Accessible.checkable: toggles
    Accessible.checked: toggles && on
    Keys.onReturnPressed: if (enabled) clicked()
    Keys.onEnterPressed: if (enabled) clicked()
    background: Rectangle {
        radius: Theme.radiusMd
        topRightRadius: tile.segment === "start" ? tile.innerRadius : Theme.radiusMd
        bottomRightRadius: tile.segment === "start" ? tile.innerRadius : Theme.radiusMd
        color: tile.tone.length > 0 ? Theme.toneSoft(tile.tone)
            : tile.on ? Theme.accentSoft
            : tile.pressActive ? Theme.controlPressed : tile.hoverActive ? Theme.controlHover : Theme.control
        Behavior on color {
            enabled: Theme.motion
            ColorAnimation { duration: Theme.durFast }
        }
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            topRightRadius: parent.topRightRadius
            bottomRightRadius: parent.bottomRightRadius
            visible: tile.tone.length > 0 || tile.on
            color: tile.pressActive ? Theme.pressTint : tile.hoverActive ? Theme.hoverTint : Theme.clear
        }
        // The halves of a split tile sit 2px apart, so their rings are inset.
        GooseFocusRing {
            radius: Theme.radiusMd
            offset: tile.segment.length > 0 ? -Theme.focusWidth : Theme.focusWidth
            shown: tile.visualFocus || tile.previewState === "focus"
        }
    }
    contentItem: RowLayout {
        spacing: Theme.s2
        GooseIcon {
            Layout.alignment: Qt.AlignVCenter
            Layout.rightMargin: Theme.space(0.5)
            name: tile.iconName
            size: Theme.iconLg
            stroke: Theme.iconStroke
            color: tile.ink
        }
        ColumnLayout {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignVCenter
            spacing: Theme.space(0.25)
            Text {
                Layout.fillWidth: true
                text: tile.text
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontBody
                font.weight: Theme.weightMedium
            }
            Text {
                Layout.fillWidth: true
                visible: text.length > 0
                text: tile.status
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: tile.tone.length > 0 || tile.on ? tile.ink : Theme.textMuted
                font.family: Theme.font
                font.pixelSize: Theme.fontCaption
                font.features: { "tnum": 1 }
            }
        }
        GooseIcon {
            visible: tile.chevron
            Layout.alignment: Qt.AlignVCenter
            Layout.leftMargin: -Theme.s1
            name: "chevron-right"
            size: Theme.iconXs
            stroke: Theme.iconStroke
            color: Theme.textSubtle
        }
    }
    HoverHandler { cursorShape: Qt.PointingHandCursor }
    GooseToolTip { visible: tile.hovered && tile.hintText.length > 0; text: tile.hintText }
}
