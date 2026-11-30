import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style

// "Known: 6 of 17" with one segment per counted profile field, the known ones lit: a sparse profile reads as sparse at
// a glance (CONTACTS-HUB.md 10.2). n and m come from the backend's profile.known (m is defined once, in profile_schema.json).
ColumnLayout {
    id: meter
    objectName: "knownMeter"
    property int known: 0
    property int total: 0
    spacing: GooseMetrics.px(5)
    visible: total > 0
    Text {
        objectName: "knownText"
        Layout.alignment: Qt.AlignHCenter
        text: "Known: " + meter.known + " of " + meter.total
        color: meter.known * 3 < meter.total ? Style.muted : Style.text
        font.family: Style.mono
        font.pixelSize: GooseMetrics.px(12)
        font.weight: Font.DemiBold
        font.letterSpacing: 0.4
    }
    Row {
        Layout.alignment: Qt.AlignHCenter
        spacing: GooseMetrics.px(3)
        Repeater {
            model: meter.total
            delegate: Rectangle {
                required property int index
                width: GooseMetrics.px(10)
                height: GooseMetrics.px(5)
                radius: GooseMetrics.px(2)
                color: index < meter.known ? Style.accent : Qt.rgba(0.933, 0.918, 0.894, 0.13)
            }
        }
    }
}
