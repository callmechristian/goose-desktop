pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "PersonLogic.js" as Person
import "ProfileLogic.js" as Profile

// A grid of big emoji (or icon) tiles for a vocabulary: diet, allergens, relationship status, living situation, industry,
// pet peeves, reply speed. Tap to set; several tiles light up when the field is repeatable (a single one toggles off on a
// second tap). `tone` "warn" marks the picks with a rose edge and a warning badge (allergens: never serve).
Item {
    id: grid
    property var field: ({})
    property var value: null
    property var schema: ({vocab: {}})
    property int columns: 4
    readonly property bool multi: !!field.repeatable
    readonly property var entries: Person.vocabList(schema, field.vocab)
    readonly property var picked: multi ? Person.listOf(value) : (Profile.squash(value).length ? [String(value)] : [])
    readonly property bool warn: field.tone === "warn"
    signal edited(var next)
    implicitHeight: flow.implicitHeight
    implicitWidth: GooseMetrics.px(320)

    function toggle(key) {
        if (multi) {
            const has = picked.indexOf(key) >= 0;
            edited(has ? picked.filter(item => item !== key) : picked.concat([key]));
        } else {
            edited(picked.indexOf(key) >= 0 ? "" : key);
        }
    }

    Flow {
        id: flow
        width: parent.width
        spacing: GooseMetrics.px(8)
        Repeater {
            model: grid.entries
            delegate: Item {
                id: tile
                required property var modelData
                readonly property bool on: grid.picked.indexOf(modelData.key) >= 0
                width: (flow.width - (grid.columns - 1) * flow.spacing) / grid.columns
                height: GooseMetrics.px(64)
                objectName: "tile_" + modelData.key
                Rectangle {
                    anchors.fill: parent
                    radius: GooseMetrics.px(12)
                    color: tile.on ? (grid.warn ? P.rgba("#F2889B", 0.14) : P.rgba("#A8B99A", 0.13)) : tileArea.containsMouse ? P.controlHover : P.control
                    border.width: GooseMetrics.border
                    border.color: tile.on ? (grid.warn ? P.rgba("#F2889B", 0.7) : P.rgba("#A8B99A", 0.6)) : P.line
                }
                Column {
                    anchors.centerIn: parent
                    spacing: GooseMetrics.px(4)
                    Text { visible: (tile.modelData.emoji || "").length > 0; anchors.horizontalCenter: parent.horizontalCenter; text: tile.modelData.emoji || ""; font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(26) }
                    PIcon { visible: !(tile.modelData.emoji || "").length; anchors.horizontalCenter: parent.horizontalCenter; name: tile.modelData.icon || "circle"; size: GooseMetrics.px(24); stroke: 1.8; color: tile.on ? P.text : P.muted }
                    Text { anchors.horizontalCenter: parent.horizontalCenter; text: tile.modelData.label; color: tile.on ? P.text : P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(11.5); font.weight: Font.DemiBold; elide: Text.ElideRight; width: Math.min(implicitWidth, tile.width - 8) }
                }
                Rectangle {
                    visible: tile.on
                    width: GooseMetrics.px(18); height: width; radius: width / 2
                    anchors { top: parent.top; right: parent.right; topMargin: -GooseMetrics.px(5); rightMargin: -GooseMetrics.px(4) }
                    color: grid.warn ? P.danger : "#A8B99A"
                    PIcon { anchors.centerIn: parent; name: grid.warn ? "triangle-alert" : "check"; size: GooseMetrics.px(11); stroke: 2.8; color: "#14100c" }
                }
                MouseArea { id: tileArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: grid.toggle(tile.modelData.key) }
            }
        }
    }
}
