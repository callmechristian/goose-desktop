import QtQuick
import QtQuick.Layouts

// Hairline separator. Horizontal by default; insetStart/insetEnd trim either end
// (e.g. insetStart to the text edge of a list).
Item {
    id: divider

    property int orientation: Qt.Horizontal
    property real inset: 0
    property real insetStart: inset
    property real insetEnd: inset
    property bool strong: false
    readonly property bool horizontal: orientation === Qt.Horizontal

    implicitWidth: horizontal ? 0 : Theme.hairline
    implicitHeight: horizontal ? Theme.hairline : 0
    Layout.fillWidth: horizontal
    Layout.fillHeight: !horizontal
    Accessible.role: Accessible.Separator

    Rectangle {
        x: divider.horizontal ? divider.insetStart : Math.round((divider.width - width) / 2)
        y: divider.horizontal ? Math.round((divider.height - height) / 2) : divider.insetStart
        width: divider.horizontal
               ? Math.max(0, divider.width - divider.insetStart - divider.insetEnd) : Theme.hairline
        height: divider.horizontal
                ? Theme.hairline : Math.max(0, divider.height - divider.insetStart - divider.insetEnd)
        color: divider.strong ? Theme.lineStrong : Theme.line
    }
}
