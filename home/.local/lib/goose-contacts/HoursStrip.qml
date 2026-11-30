pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "HoursLogic.js" as Hours

// The opening hours of a business as a week strip (CONTACTS-HUB.md 12.1): one row per day with a 24-hour track, the open ranges
// as bars, today's row marked with the current time, and an "Open until 18:00" / "Closed · opens tomorrow 09:00" pill on top.
// The week is the registry's `opening_hours` value: seven lists of "HH:MM-HH:MM", Monday first.
ColumnLayout {
    id: strip
    property var week: Hours.emptyWeek()
    property real nowMs: Date.now()
    property bool compact: false
    signal clicked()
    spacing: GooseMetrics.px(6)
    objectName: "hoursStrip"

    readonly property var days: Hours.weekOf(week)
    readonly property var bars: Hours.segments(days)
    readonly property var now: new Date(nowMs)
    readonly property int today: Hours.dayIndex(now)
    readonly property int minute: now.getHours() * 60 + now.getMinutes()
    readonly property var state_: Hours.status(days, now)
    function dump() {
        return {status: state_.state, text: state_.text, summary: Hours.summary(days), today: today, days: days.map(day => day.length)};
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: GooseMetrics.px(8)
        Rectangle {
            objectName: "hoursStatus"
            implicitHeight: GooseMetrics.px(26)
            implicitWidth: statusRow.implicitWidth + GooseMetrics.px(20)
            radius: height / 2
            color: strip.state_.state === "open" ? P.rgba("#A8B99A", 0.14) : P.control
            border.width: GooseMetrics.border
            border.color: strip.state_.state === "open" ? P.rgba("#A8B99A", 0.5) : P.lineStrong
            Row {
                id: statusRow
                anchors.centerIn: parent
                spacing: GooseMetrics.px(7)
                Rectangle { anchors.verticalCenter: parent.verticalCenter; width: GooseMetrics.px(8); height: width; radius: width / 2
                    color: strip.state_.state === "open" ? P.success : strip.state_.state === "closed" ? P.disabled : P.subtle }
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: strip.state_.text
                    color: strip.state_.state === "open" ? P.success : P.muted
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(12.5)
                    font.weight: Font.DemiBold
                }
            }
        }
        Item { Layout.fillWidth: true }
    }
    // the axis labels sit above the tracks
    RowLayout {
        Layout.fillWidth: true
        spacing: GooseMetrics.px(8)
        Item { Layout.preferredWidth: GooseMetrics.px(34) }
        Item {
            id: axis
            Layout.fillWidth: true
            implicitHeight: GooseMetrics.px(12)
            Repeater {
                model: [0, 6, 12, 18, 24]
                delegate: Text {
                    required property int modelData
                    x: modelData / 24 * axis.width - (modelData === 24 ? width : modelData === 0 ? 0 : width / 2)
                    text: (modelData < 10 ? "0" : "") + modelData
                    color: P.subtle
                    font.family: Style.mono
                    font.pixelSize: GooseMetrics.px(9)
                    font.weight: Font.DemiBold
                }
            }
        }
        Item { Layout.preferredWidth: strip.compact ? 0 : GooseMetrics.px(188) }
    }
    Repeater {
        model: 7
        delegate: RowLayout {
            id: row
            required property int index
            readonly property bool isToday: index === strip.today
            readonly property var ranges: strip.days[index]
            Layout.fillWidth: true
            spacing: GooseMetrics.px(8)
            objectName: "hoursDay_" + index
            Text {
                Layout.preferredWidth: GooseMetrics.px(34)
                text: Hours.DAYS[row.index]
                color: row.isToday ? P.accentText : P.muted
                font.family: Style.mono
                font.pixelSize: GooseMetrics.px(10.5)
                font.weight: row.isToday ? Font.Bold : Font.DemiBold
                font.letterSpacing: 0.6
                font.capitalization: Font.AllUppercase
            }
            Rectangle {
                id: track
                objectName: "hoursTrack_" + row.index
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(16)
                radius: GooseMetrics.px(5)
                color: P.sunken
                border.width: GooseMetrics.border
                border.color: row.isToday ? P.accentLine : P.line
                Repeater {
                    model: [6, 12, 18]
                    delegate: Rectangle {
                        required property int modelData
                        x: modelData / 24 * track.width
                        width: 1; height: track.height
                        color: P.rgba("#EEEAE4", 0.07)
                    }
                }
                Repeater {
                    model: strip.bars[row.index]
                    delegate: Rectangle {
                        id: bar
                        required property var modelData
                        required property int index
                        objectName: "hoursBar_" + row.index + "_" + index
                        x: modelData.from / 1440 * track.width
                        width: Math.max(2, (modelData.to - modelData.from) / 1440 * track.width)
                        y: GooseMetrics.px(2)
                        height: track.height - GooseMetrics.px(4)
                        radius: GooseMetrics.px(3)
                        color: modelData.carried ? P.rgba("#D98B5F", 0.5) : row.isToday ? P.accent : P.rgba("#D98B5F", 0.78)
                    }
                }
                Rectangle {
                    visible: row.isToday
                    objectName: "hoursNow"
                    x: strip.minute / 1440 * track.width - 1
                    y: -GooseMetrics.px(2)
                    width: 2; height: track.height + GooseMetrics.px(4)
                    radius: 1
                    color: P.text
                }
            }
            Text {
                visible: !strip.compact
                Layout.preferredWidth: GooseMetrics.px(188)
                text: row.ranges.length ? row.ranges.map(item => item.replace("-", "\u2013")).join(", ") : "Closed"
                color: row.ranges.length ? (row.isToday ? P.text : P.muted) : P.subtle
                font.family: Style.mono
                font.pixelSize: GooseMetrics.px(10.5)
                font.weight: row.isToday ? Font.Bold : Font.Medium
                elide: Text.ElideRight
            }
        }
    }
    TapHandler { onTapped: strip.clicked() }
}
