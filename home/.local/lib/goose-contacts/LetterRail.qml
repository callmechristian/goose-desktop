import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "ListLogic.js" as ListLogic

// The A-Z rail on the right edge of the list. A letter with no contacts is dimmed. Clicking a letter picks it, clicking
// the picked letter again clears it (the pane decides; this only reports the click).
Item {
    id: rail
    property var available: ({})        // {letter: count}
    property string current: ""
    signal picked(string letter)
    implicitWidth: GooseMetrics.px(20)

    ColumnLayout {
        anchors.fill: parent
        spacing: 0
        Repeater {
            model: ListLogic.LETTERS
            delegate: Item {
                id: cell
                required property string modelData
                readonly property bool has: (rail.available[modelData] || 0) > 0
                readonly property bool on: rail.current === modelData
                objectName: "rail_" + modelData
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.maximumHeight: GooseMetrics.px(26)
                Layout.alignment: Qt.AlignVCenter
                Accessible.role: Accessible.Button
                Accessible.name: modelData === "#" ? "Names starting with a digit or symbol" : "Names starting with " + modelData
                Rectangle {
                    anchors.centerIn: parent
                    width: GooseMetrics.px(18)
                    height: Math.min(parent.height, GooseMetrics.px(18))
                    radius: width / 2
                    color: cell.on ? Style.accent : mouse.containsMouse && cell.has ? Qt.rgba(0.933, 0.918, 0.894, 0.1) : "transparent"
                }
                Text {
                    anchors.centerIn: parent
                    text: cell.modelData
                    color: cell.on ? "#1A0F08" : cell.has ? Style.text : Style.subtle
                    opacity: cell.has || cell.on ? 1 : 0.4
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(10.5)
                    font.weight: cell.on ? Font.Bold : Font.DemiBold
                }
                MouseArea {
                    id: mouse
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: cell.has || cell.on
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: rail.picked(cell.modelData)
                }
            }
        }
    }
}
