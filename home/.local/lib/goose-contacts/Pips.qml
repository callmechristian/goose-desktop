import QtQuick
import "PStyle.js" as P

// "3/8" with one small bar per known field (scaled down past 12 so a big panel stays narrow): a sparse panel reads sparse.
Row {
    id: pips
    property int known: 0
    property int total: 0
    property bool showCount: true
    readonly property int cells: Math.min(total, 12)
    readonly property int lit: total > 12 ? Math.round(known * 12 / total) : known
    spacing: GooseMetrics.px(6)
    visible: total > 0
    Row {
        anchors.verticalCenter: parent.verticalCenter
        spacing: GooseMetrics.px(3)
        Repeater {
            model: pips.cells
            delegate: Rectangle {
                required property int index
                width: GooseMetrics.px(5); height: GooseMetrics.px(9); radius: GooseMetrics.px(2)
                color: index < pips.lit ? P.accent : "transparent"
                border.width: index < pips.lit ? 0 : 1
                border.color: Qt.rgba(0.933, 0.918, 0.894, 0.22)
            }
        }
    }
    Text {
        visible: pips.showCount
        anchors.verticalCenter: parent.verticalCenter
        text: pips.known + "/" + pips.total
        color: P.subtle
        font.family: "Adwaita Mono"
        font.pixelSize: GooseMetrics.px(10.5)
        font.weight: Font.DemiBold
        font.letterSpacing: 0.5
    }
}
