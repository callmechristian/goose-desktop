pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "PersonLogic.js" as Person

// "Next time": what to ask about (sage chips), what to steer clear of (rose chips) and the shared memories and inside jokes.
ColumnLayout {
    id: next
    property var contact: null
    property var schema: ({vocab: {}})
    signal fieldRequested(string key, string tab)
    spacing: GooseMetrics.px(14)
    objectName: "nextBody"

    Repeater {
        model: [
            {key: "ask_about", label: "Ask about", icon: "message-square-text", color: "#A8B99A", tone: "ok", add: "Topic", ghost: "Something to ask next time", hot: true},
            {key: "avoid", label: "Avoid", icon: "hand", color: "#F2889B", tone: "warn", add: "Topic", ghost: "Something to steer clear of", hot: false},
            {key: "memories", label: "Inside jokes", icon: "sparkles", color: "#9AADB8", tone: "normal", add: "Memory", ghost: "A memory or inside joke", hot: false}]
        delegate: ColumnLayout {
            id: group
            required property var modelData
            readonly property var field: Person.fieldOf(next.schema, modelData.key) || ({key: modelData.key, type: "chips"})
            readonly property var values: next.contact ? Person.listOf(next.contact[modelData.key]) : []
            Layout.fillWidth: true
            spacing: GooseMetrics.px(9)
            objectName: "nextGroup_" + modelData.key
            RowLayout {
                spacing: GooseMetrics.px(8)
                PIcon { name: group.modelData.icon; size: GooseMetrics.px(14); stroke: 2; color: group.values.length || group.modelData.hot ? group.modelData.color : P.disabled }
                Text { text: group.modelData.label; color: group.values.length || group.modelData.hot ? group.modelData.color : P.disabled; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10.5); font.weight: Font.Bold; font.letterSpacing: 1.1; font.capitalization: Font.AllUppercase }
            }
            Flow {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(7)
                Repeater {
                    model: group.values
                    delegate: EmojiChip {
                        required property string modelData
                        emoji: Person.chipEmoji(next.schema, group.field, modelData)
                        label: modelData
                        tone: group.modelData.tone
                        clickable: true
                        onClicked: next.fieldRequested(group.modelData.key, "")
                    }
                }
                AddChip {
                    objectName: "add_" + group.modelData.key
                    label: group.values.length ? group.modelData.add : group.modelData.ghost
                    hot: group.modelData.hot && group.values.length === 0
                    onClicked: next.fieldRequested(group.modelData.key, "add")
                }
            }
        }
    }
}
