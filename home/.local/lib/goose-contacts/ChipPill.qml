import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style

// A small pill for the profile's values: an optional flag or glyph, the label, an optional quiet badge, and an x when it can
// be removed (the editor's chips). `tone` "suggest" is the lighter pill of a suggestion.
Rectangle {
    id: pill
    property string flag: ""
    property string label: ""
    property string badge: ""
    property int dots: 0              // 0-3 level dots after the label (language level)
    property bool removable: false
    property bool clickable: false
    property string tone: "normal"    // normal | suggest | muted
    signal removed()
    signal clicked()
    implicitHeight: GooseMetrics.px(28)
    implicitWidth: row.implicitWidth + 2 * GooseMetrics.px(10)
    radius: height / 2
    color: tone === "suggest" ? Qt.rgba(0.851, 0.545, 0.373, 0.10) : "#171B1D"
    border.width: GooseMetrics.border
    border.color: tone === "suggest" ? Qt.rgba(0.851, 0.545, 0.373, 0.45) : Qt.rgba(0.933, 0.918, 0.894, 0.13)
    Row {
        id: row
        anchors.centerIn: parent
        spacing: GooseMetrics.px(6)
        Text {
            visible: pill.flag.length > 0
            anchors.verticalCenter: parent.verticalCenter
            text: pill.flag
            font.pixelSize: GooseMetrics.px(15)
            font.family: "Noto Color Emoji"
        }
        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: pill.label
            color: pill.tone === "muted" ? Style.muted : Style.text
            font.family: Style.font
            font.pixelSize: GooseMetrics.px(13)
            font.weight: Font.Medium
        }
        Row {
            visible: pill.dots > 0
            anchors.verticalCenter: parent.verticalCenter
            spacing: GooseMetrics.px(2)
            Repeater {
                model: 3
                delegate: Rectangle {
                    required property int index
                    width: GooseMetrics.px(5); height: width; radius: width / 2
                    color: index < pill.dots ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.2)
                }
            }
        }
        Text {
            visible: pill.badge.length > 0
            anchors.verticalCenter: parent.verticalCenter
            text: pill.badge
            color: Style.focus
            font.family: Style.mono
            font.pixelSize: GooseMetrics.px(9.5)
            font.weight: Font.DemiBold
            font.capitalization: Font.AllUppercase
            font.letterSpacing: 0.5
        }
        GooseIcon {
            visible: pill.removable
            anchors.verticalCenter: parent.verticalCenter
            name: "x"
            size: GooseMetrics.px(12)
            stroke: 2.4
            color: removeArea.containsMouse ? Style.text : Style.subtle
        }
    }
    MouseArea {
        id: removeArea
        anchors.fill: parent
        enabled: pill.removable || pill.clickable
        hoverEnabled: true
        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: pill.removable ? pill.removed() : pill.clicked()
    }
}
