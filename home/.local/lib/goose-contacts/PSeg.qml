pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P

// A segmented control of the pickers (Year | Month | Day, Basic | Fluent | Native, Closer | Steady | Drifting): a sunken
// track with the chosen segment lit in Ember. model: [{key, label, iconName?}].
Rectangle {
    id: seg
    property var model: []
    property string current: ""
    property bool allowClear: false
    property bool dots: false           // show 1-3 level dots in the segments (language levels)
    property real segHeight: GooseMetrics.px(32)
    signal picked(string key)
    implicitHeight: segHeight + 6
    implicitWidth: row.implicitWidth + 6
    radius: GooseMetrics.px(10)
    color: "#0E1012"
    border.width: GooseMetrics.border
    border.color: P.line
    RowLayout {
        id: row
        anchors { fill: parent; margins: 3 }
        spacing: 2
        Repeater {
            model: seg.model
            delegate: Rectangle {
                id: item
                required property var modelData
                required property int index
                readonly property bool on: seg.current === modelData.key
                Layout.fillWidth: true
                Layout.fillHeight: true
                implicitWidth: label.implicitWidth + GooseMetrics.px(22)
                radius: GooseMetrics.px(8)
                color: on ? P.accent : itemArea.containsMouse ? P.rgba("#EEEAE4", 0.06) : "transparent"
                objectName: "seg_" + modelData.key
                Row {
                    anchors.centerIn: parent
                    spacing: GooseMetrics.px(6)
                    Row {
                        visible: seg.dots
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 2
                        Repeater {
                            model: 3
                            delegate: Rectangle { required property int index; width: GooseMetrics.px(4); height: width; radius: width / 2; color: index <= item.index ? (item.on ? P.onAccent : P.muted) : P.rgba("#EEEAE4", 0.2) }
                        }
                    }
                    PIcon { visible: (item.modelData.iconName || "").length > 0; anchors.verticalCenter: parent.verticalCenter; name: item.modelData.iconName || ""; size: GooseMetrics.px(14); stroke: 2; color: item.on ? P.onAccent : P.muted }
                    Text { id: label; anchors.verticalCenter: parent.verticalCenter; text: item.modelData.label; color: item.on ? P.onAccent : P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); font.weight: item.on ? Font.Bold : Font.DemiBold }
                }
                MouseArea { id: itemArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: seg.picked(seg.allowClear && item.on ? "" : item.modelData.key) }
            }
        }
    }
}
