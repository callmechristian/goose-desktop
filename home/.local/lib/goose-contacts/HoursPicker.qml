pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "HoursLogic.js" as Hours

// The editor of opening hours (CONTACTS-HUB.md 12.1): presets (weekdays 9-18, every day, round the clock, clear), then one row per
// day with its ranges as small "09:00-18:00" fields, a "+" to add another range and an x on each, and the week strip below as the
// live preview. A range that is not a real time range is put back as it was. The value is the registry's `hours` list.
ColumnLayout {
    id: picker
    property var field: ({})
    property var value: null
    property var schema: ({vocab: {}})
    signal edited(var next)
    readonly property var week: Hours.weekOf(value)
    spacing: GooseMetrics.px(10)
    objectName: "hoursPicker"

    function emit(next): void { edited(Hours.filled(next) ? next : []); }
    function focusFirst(): void { }

    Flow {
        Layout.fillWidth: true
        spacing: GooseMetrics.px(6)
        Repeater {
            model: [{key: "weekdays", label: "Mon-Fri 9-18"}, {key: "daily", label: "Every day 9-18"}, {key: "always", label: "Round the clock"}, {key: "clear", label: "Clear"}]
            delegate: Rectangle {
                id: preset
                required property var modelData
                implicitHeight: GooseMetrics.px(28)
                implicitWidth: presetText.implicitWidth + GooseMetrics.px(22)
                radius: height / 2
                color: presetArea.containsMouse ? P.controlHover : P.control
                border.width: GooseMetrics.border
                border.color: P.lineStrong
                objectName: "hoursPreset_" + modelData.key
                Text { id: presetText; anchors.centerIn: parent; text: preset.modelData.label; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); font.weight: Font.DemiBold }
                MouseArea { id: presetArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                    onClicked: picker.emit(preset.modelData.key === "clear" ? Hours.emptyWeek() : Hours.preset(preset.modelData.key)) }
            }
        }
        Rectangle {
            objectName: "hoursCopyMonday"
            implicitHeight: GooseMetrics.px(28)
            implicitWidth: copyText.implicitWidth + GooseMetrics.px(22)
            radius: height / 2
            visible: picker.week[0].length > 0
            color: copyArea.containsMouse ? P.controlHover : P.control
            border.width: GooseMetrics.border
            border.color: P.lineStrong
            Text { id: copyText; anchors.centerIn: parent; text: "Copy Monday to the week"; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(12.5); font.weight: Font.DemiBold }
            MouseArea { id: copyArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                onClicked: picker.emit(Hours.copyDay(picker.week, 0, [1, 2, 3, 4, 5, 6])) }
        }
    }
    Repeater {
        model: 7
        delegate: RowLayout {
            id: dayRow
            required property int index
            readonly property var ranges: picker.week[index]
            Layout.fillWidth: true
            spacing: GooseMetrics.px(8)
            objectName: "hoursRow_" + index
            Text {
                Layout.preferredWidth: GooseMetrics.px(40)
                Layout.alignment: Qt.AlignTop
                Layout.topMargin: GooseMetrics.px(9)
                text: Hours.DAYS[dayRow.index]
                color: P.muted
                font.family: Style.mono
                font.pixelSize: GooseMetrics.px(11)
                font.weight: Font.Bold
                font.letterSpacing: 0.6
                font.capitalization: Font.AllUppercase
            }
            Flow {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(6)
                Text {
                    visible: dayRow.ranges.length === 0
                    height: GooseMetrics.px(32)
                    verticalAlignment: Text.AlignVCenter
                    text: "Closed"
                    color: P.subtle
                    font.family: Style.font
                    font.pixelSize: GooseMetrics.px(13)
                    font.italic: true
                }
                Repeater {
                    model: dayRow.ranges
                    delegate: Row {
                        id: rangeItem
                        required property string modelData
                        required property int index
                        spacing: GooseMetrics.px(3)
                        TextField {
                            id: rangeField
                            objectName: "hoursRange_" + dayRow.index + "_" + rangeItem.index
                            width: GooseMetrics.px(120)
                            height: GooseMetrics.px(32)
                            text: rangeItem.modelData
                            placeholderText: "09:00-18:00"
                            placeholderTextColor: Style.subtle
                            color: Hours.validRange(text) ? Style.text : Style.red
                            font.family: Style.mono
                            font.pixelSize: GooseMetrics.px(12.5)
                            maximumLength: 11
                            inputMethodHints: Qt.ImhPreferNumbers
                            background: Rectangle {
                                color: P.sunken
                                radius: GooseMetrics.px(8)
                                border.width: GooseMetrics.border
                                border.color: rangeField.activeFocus ? Style.accent : P.lineStrong
                            }
                            onEditingFinished: {
                                const fixed = Hours.normalizeRange(text);
                                if (!fixed.length) { text = rangeItem.modelData; return; }
                                if (fixed === rangeItem.modelData) { text = fixed; return; }
                                const next = dayRow.ranges.slice();
                                next[rangeItem.index] = fixed;
                                picker.emit(Hours.setDay(picker.week, dayRow.index, next));
                            }
                        }
                        Rectangle {
                            width: GooseMetrics.px(26); height: GooseMetrics.px(32); radius: GooseMetrics.px(8)
                            color: removeArea.containsMouse ? P.controlHover : "transparent"
                            objectName: "hoursRemove_" + dayRow.index + "_" + rangeItem.index
                            PIcon { anchors.centerIn: parent; name: "x"; size: GooseMetrics.px(12); stroke: 2.4; color: P.subtle }
                            MouseArea { id: removeArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                onClicked: { const next = dayRow.ranges.slice(); next.splice(rangeItem.index, 1); picker.emit(Hours.setDay(picker.week, dayRow.index, next)); } }
                        }
                    }
                }
                AddChip {
                    objectName: "hoursAdd_" + dayRow.index
                    visible: dayRow.ranges.length < 4
                    label: dayRow.ranges.length ? "Range" : "Open"
                    small: true
                    onClicked: picker.emit(Hours.setDay(picker.week, dayRow.index, dayRow.ranges.concat([dayRow.ranges.length ? "14:00-18:00" : "09:00-18:00"])))
                }
            }
        }
    }
    HoursStrip { Layout.fillWidth: true; week: picker.week; compact: true }
}
