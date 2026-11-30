pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "PersonLogic.js" as Person

// Trust as five bars (Guarded .. Rock-solid; a second tap on the lit bar clears it), and the closeness trend as a segmented
// control (Closer, Steady, Drifting). Which one it draws follows the field's vocabulary.
ColumnLayout {
    id: scale
    property var field: ({})
    property var value: null
    property var schema: ({vocab: {}})
    signal edited(var next)
    readonly property var entries: Person.vocabList(schema, field.vocab)
    readonly property bool bars: field.display === "bars"
    readonly property string current: value === null || value === undefined ? "" : String(value)
    spacing: GooseMetrics.px(8)

    RowLayout {
        visible: scale.bars
        Layout.fillWidth: true
        spacing: GooseMetrics.px(7)
        Repeater {
            model: scale.bars ? scale.entries : []
            delegate: Rectangle {
                id: bar
                required property var modelData
                required property int index
                readonly property bool on: (parseInt(scale.current, 10) || 0) > index
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(28)
                radius: GooseMetrics.px(7)
                color: on ? "#E8A477" : P.control
                opacity: barArea.containsMouse && !on ? 0.8 : 1
                objectName: "bar_" + modelData.key
                MouseArea { id: barArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: scale.edited(scale.current === bar.modelData.key ? "" : bar.modelData.key) }
            }
        }
    }
    RowLayout {
        visible: scale.bars
        Layout.fillWidth: true
        Text { text: scale.entries.length ? scale.entries[0].label : ""; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
        Item { Layout.fillWidth: true }
        Text { text: scale.current.length ? Person.entryOf(scale.schema, scale.field.vocab, scale.current).label : "Not set"; color: scale.current.length ? "#E8A477" : P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.Bold; font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
        Item { Layout.fillWidth: true }
        Text { text: scale.entries.length ? scale.entries[scale.entries.length - 1].label : ""; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
    }
    PSeg {
        visible: !scale.bars
        Layout.fillWidth: true
        model: scale.bars ? [] : scale.entries.map(entry => ({key: entry.key, label: entry.label, iconName: entry.icon || ""}))
        current: scale.current
        allowClear: true
        onPicked: key => scale.edited(key)
    }
}
