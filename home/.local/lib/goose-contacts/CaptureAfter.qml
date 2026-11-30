pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "PersonLogic.js" as Person

// The side panel of a quick capture (capture.png "After accepting"): the Known count going from N to N+k, the sunburst with the
// segments the chips would fill outlined, one row per newly known field with its category, and how the details will look on the
// profile. Everything here is read off the chips and the capture reply; nothing is written.
Rectangle {
    id: after
    property var schema: ({sections: [], fields: [], vocab: {}})
    property var chips: []
    property var reach: ({before: 0, after: 0, total: 0, newKeys: [], keysAfter: []})
    property bool compact: false
    readonly property var burst: Person.sunburst(schema, reach.keysAfter || [])
    readonly property var shown: chips.filter(chip => chip.field !== "log")
    readonly property var logChip: chips.find(chip => chip.field === "log") || null

    implicitHeight: column.implicitHeight + GooseMetrics.px(26)
    radius: GooseMetrics.px(16)
    color: "#121517"
    border.width: GooseMetrics.border
    border.color: P.line
    objectName: "captureAfter"

    function sectionOf(key) {
        const field = Person.fieldOf(schema, key);
        return (schema.sections || []).find(entry => entry.key === (field ? field.section : "")) || ({color: "#9AADB8", label: "", short: ""});
    }
    function labelOf(key) {
        if (key === "country") return "Lives in";
        const field = Person.fieldOf(schema, key);
        return field ? field.label : key;
    }
    function dateText(chip) {
        const stamp = chip.entry_date || "";
        return stamp.length >= 4 ? stamp.slice(0, 4) : "";
    }

    ColumnLayout {
        id: column
        anchors { left: parent.left; right: parent.right; top: parent.top }
        spacing: 0
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: GooseMetrics.px(38)
            Rectangle { anchors { left: parent.left; right: parent.right; bottom: parent.bottom } height: GooseMetrics.border; color: P.line }
            RowLayout {
                anchors { fill: parent; leftMargin: GooseMetrics.px(14); rightMargin: GooseMetrics.px(14) }
                spacing: GooseMetrics.px(8)
                PIcon { name: "sparkles"; size: GooseMetrics.px(14); stroke: 1.9; color: P.accentText }
                MonoLabel { text: "After accepting"; color: P.muted; font.pixelSize: GooseMetrics.px(10.5); font.letterSpacing: 1.3 }
            }
        }
        ColumnLayout {
            Layout.fillWidth: true
            Layout.margins: GooseMetrics.px(14)
            spacing: GooseMetrics.px(12)
            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: GooseMetrics.px(12)
                Text { text: after.reach.before; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(30); font.weight: Font.Bold; font.letterSpacing: -1; objectName: "captureBefore" }
                PIcon { name: "arrow-right"; size: GooseMetrics.px(22); stroke: 2; color: P.subtle }
                Text { text: after.reach.after; color: P.accentText; font.family: Style.font; font.pixelSize: GooseMetrics.px(30); font.weight: Font.Bold; font.letterSpacing: -1; objectName: "captureAfterCount" }
                MonoLabel { text: "of " + after.reach.total + " known"; Layout.leftMargin: GooseMetrics.px(4) }
            }
            Sunburst {
                objectName: "captureSunburst"
                Layout.alignment: Qt.AlignHCenter
                size: GooseMetrics.px(after.compact ? 170 : 220)
                interactive: false
                sections: after.burst
                known: after.reach.after
                total: after.reach.total
                highlight: after.reach.newKeys || []
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(8)
                Repeater {
                    model: (after.reach.newKeys || []).slice(0, 8)
                    delegate: Rectangle {
                        id: row
                        required property string modelData
                        readonly property var section: after.sectionOf(modelData)
                        Layout.fillWidth: true
                        implicitHeight: GooseMetrics.px(40)
                        radius: GooseMetrics.px(11)
                        color: P.control
                        border.width: GooseMetrics.border
                        border.color: P.line
                        objectName: "captureNew_" + modelData
                        RowLayout {
                            anchors { fill: parent; leftMargin: GooseMetrics.px(10); rightMargin: GooseMetrics.px(10) }
                            spacing: GooseMetrics.px(10)
                            Rectangle { Layout.preferredWidth: GooseMetrics.px(8); Layout.preferredHeight: GooseMetrics.px(22); radius: GooseMetrics.px(3); color: row.section.color }
                            Text { Layout.fillWidth: true; text: after.labelOf(row.modelData); color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(13.5); font.weight: Font.DemiBold; elide: Text.ElideRight }
                            Rectangle {
                                implicitWidth: tagText.implicitWidth + GooseMetrics.px(14); implicitHeight: GooseMetrics.px(20); radius: GooseMetrics.px(6)
                                color: P.rgba(row.section.color, 0.16)
                                Text { id: tagText; anchors.centerIn: parent; text: row.section.short || row.section.label; color: row.section.color; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10); font.weight: Font.Bold; font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
                            }
                        }
                    }
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: GooseMetrics.border; color: P.line }
            MonoLabel { text: "Appears on profile"; color: P.subtle }
            Flow {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(7)
                objectName: "captureAppears"
                Repeater {
                    model: after.shown
                    delegate: EmojiChip {
                        required property var modelData
                        emoji: modelData.emoji
                        iconName: modelData.emoji.length ? "" : modelData.icon
                        label: modelData.label
                        sub: modelData.resolved && modelData.resolved.flag ? modelData.resolved.flag : modelData.sub
                        tone: modelData.confident ? "ok" : "acc"
                    }
                }
            }
            RowLayout {
                visible: after.logChip !== null
                Layout.fillWidth: true
                spacing: GooseMetrics.px(10)
                Rectangle {
                    Layout.preferredWidth: GooseMetrics.px(30); Layout.preferredHeight: GooseMetrics.px(30); radius: width / 2
                    color: "transparent"; border.width: GooseMetrics.px(1.5); border.color: "#86B5AE"
                    PIcon { anchors.centerIn: parent; name: "book-open"; size: GooseMetrics.px(15); stroke: 1.9; color: "#86B5AE" }
                }
                Text {
                    Layout.fillWidth: true
                    text: after.logChip ? after.dateText(after.logChip) + " · " + after.logChip.label : ""
                    color: P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(13)
                    elide: Text.ElideRight
                    objectName: "captureLogLine"
                }
            }
        }
    }
}
