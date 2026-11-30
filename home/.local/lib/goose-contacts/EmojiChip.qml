import QtQuick
import "PStyle.js" as P

// A value chip of the person database: an emoji (or an icon, or a flag), the label, a quiet sub text ("dog", "7", "oat") and
// a tone (normal, ok = sage, warn = rose, acc = ember). Removable in the editors (an x), clickable where it opens something.
Item {
    id: chip
    property string emoji: ""
    property string iconName: ""
    property string label: ""
    property string sub: ""
    property string tone: "normal"     // normal | ok | warn | acc
    property bool small: false
    property bool removable: false
    property bool clickable: false
    property int dots: 0               // 0-3 level dots after the label (languages)
    readonly property color ink: tone === "warn" ? "#F7B6C2" : tone === "ok" ? "#C3D0B7" : tone === "acc" ? P.accentText : P.text
    readonly property color edge: tone === "warn" ? P.rgba("#F2889B", 0.45) : tone === "ok" ? P.rgba("#A8B99A", 0.4) : tone === "acc" ? P.accentLine : P.lineStrong
    readonly property color fillColor: tone === "warn" ? P.rgba("#F2889B", 0.10) : tone === "ok" ? P.rgba("#A8B99A", 0.10) : tone === "acc" ? P.accentSoft : P.control
    signal clicked()
    signal removed()
    implicitHeight: small ? GooseMetrics.px(26) : GooseMetrics.px(32)
    implicitWidth: row.implicitWidth + GooseMetrics.px(small ? 17 : 22)
    Rectangle {
        anchors.fill: parent
        radius: height / 2
        color: chip.fillColor
        border.width: GooseMetrics.border
        border.color: chip.edge
    }
    Row {
        id: row
        anchors.centerIn: parent
        spacing: GooseMetrics.px(chip.small ? 5 : 7)
        Text {
            visible: chip.emoji.length > 0
            anchors.verticalCenter: parent.verticalCenter
            text: chip.emoji
            font.family: "Noto Color Emoji"
            font.pixelSize: GooseMetrics.px(chip.small ? 13 : 16)
        }
        PIcon {
            visible: chip.iconName.length > 0 && chip.emoji.length === 0
            anchors.verticalCenter: parent.verticalCenter
            name: chip.iconName
            size: GooseMetrics.px(chip.small ? 13 : 15)
            stroke: 2
            color: chip.ink
        }
        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: chip.label
            color: chip.ink
            font.family: "Adwaita Sans"
            font.pixelSize: GooseMetrics.px(chip.small ? 12 : 13.5)
            font.weight: Font.DemiBold
        }
        Row {
            visible: chip.dots > 0
            anchors.verticalCenter: parent.verticalCenter
            spacing: GooseMetrics.px(2)
            Repeater {
                model: 3
                delegate: Rectangle {
                    required property int index
                    width: GooseMetrics.px(5); height: width; radius: width / 2
                    color: index < chip.dots ? P.accent : P.rgba("#EEEAE4", 0.2)
                }
            }
        }
        Text {
            visible: chip.sub.length > 0
            anchors.verticalCenter: parent.verticalCenter
            text: chip.sub
            color: P.subtle
            font.family: "Adwaita Sans"
            font.pixelSize: GooseMetrics.px(chip.small ? 11 : 12.5)
        }
        PIcon {
            visible: chip.removable
            anchors.verticalCenter: parent.verticalCenter
            name: "x"
            size: GooseMetrics.px(12)
            stroke: 2.4
            color: area.containsMouse ? P.text : P.subtle
        }
    }
    MouseArea {
        id: area
        anchors.fill: parent
        enabled: chip.removable || chip.clickable
        hoverEnabled: true
        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: chip.removable ? chip.removed() : chip.clicked()
    }
}
