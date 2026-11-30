pragma ComponentBehavior: Bound
import QtQuick
import "PersonLogic.js" as Person
import "ProfileLogic.js" as Profile

// A field's value as a row of emoji chips (CONTACTS-HUB.md 11.2: chips with icons everywhere). One component for every
// chip-shaped type: chip lists, icon enums, kids and pets, countries, levelled languages and the dated entry lists.
Flow {
    id: chips
    property var field: ({})
    property var contact: null
    property var schema: ({})
    property real nowMs: Date.now()
    property bool small: false
    property bool clickable: true
    property bool addable: false
    signal clicked(var item)
    signal addClicked()
    readonly property var value: Profile.valueOf(contact, field)
    readonly property var items: Person.chipItems(schema, field, value, nowMs)
    spacing: GooseMetrics.px(6)
    objectName: "chips_" + (field.key || "")
    Repeater {
        model: chips.items
        delegate: EmojiChip {
            required property var modelData
            small: chips.small
            emoji: modelData.emoji || ""
            iconName: modelData.iconName || ""
            label: modelData.label || ""
            sub: modelData.sub || ""
            dots: modelData.dots || 0
            tone: modelData.tone || "normal"
            opacity: modelData.wish ? 0.8 : 1
            clickable: chips.clickable
            onClicked: chips.clicked(modelData)
        }
    }
    AddChip { visible: chips.addable; small: chips.small; iconOnly: true; label: "Add"; onClicked: chips.addClicked() }
}
