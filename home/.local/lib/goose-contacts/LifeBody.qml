pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person

// The Life panel's body: chips grouped by icon (kids and pets, status, food, play, media, travel, dates, going through).
// A group with nothing in it is one dashed ghost naming what it holds ("Kids & pets", "Diet, allergies, coffee order");
// a click opens a small menu of its fields, and every field opens its own picker as a sheet.
ColumnLayout {
    id: life
    property var contact: null
    property var schema: ({sections: [], fields: [], vocab: {}})
    property real nowMs: Date.now()
    signal fieldRequested(string key, string tab)
    spacing: 0

    readonly property var fields: Person.fieldsOfPanel(schema, "life")
    readonly property var knownKeys: contact && contact.profile && contact.profile.known ? contact.profile.known.keys : []
    // Group order, the icon and the ghost wording of each.
    readonly property var groups: [
        {key: "family", icon: "baby", ghost: "Kids & pets"},
        {key: "status", icon: "rings", ghost: "Relationship status"},
        {key: "food", icon: "utensils", ghost: "Diet, allergies, coffee order"},
        {key: "play", icon: "trophy", ghost: "Sports, teams, hobbies"},
        {key: "media", icon: "music", ghost: "Music, books, films"},
        {key: "travel", icon: "plane", ghost: "Places they have been"},
        {key: "dates", icon: "calendar-heart", ghost: "Important dates, life events"},
        {key: "now", icon: "sparkle", ghost: "Going through right now"}]

    function groupFields(key) { return fields.filter(field => field.group === key); }

    Repeater {
        model: life.groups
        delegate: Item {
            id: group
            required property var modelData
            required property int index
            readonly property var members: life.groupFields(modelData.key)
            readonly property var filled: members.filter(field => Profile.isFilled(life.contact, field))
            readonly property var items: {
                const found = [];
                for (const field of filled)
                    for (const chip of Person.chipItems(life.schema, field, Profile.valueOf(life.contact, field), life.nowMs))
                        found.push(Object.assign({fieldKey: field.key}, chip));
                return found;
            }
            visible: members.length > 0
            Layout.fillWidth: true
            implicitHeight: visible ? Math.max(groupRow.implicitHeight, GooseMetrics.px(30)) + 2 * GooseMetrics.px(10) : 0
            objectName: "lifeGroup_" + modelData.key
            Rectangle { visible: group.index > 0; anchors { left: parent.left; right: parent.right; top: parent.top } height: GooseMetrics.border; color: P.line }
            RowLayout {
                id: groupRow
                anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter }
                spacing: GooseMetrics.px(12)
                Rectangle {
                    Layout.alignment: Qt.AlignTop
                    width: GooseMetrics.px(30); height: width; radius: GooseMetrics.px(9)
                    color: group.filled.length ? P.control : "transparent"
                    border.width: group.filled.length ? GooseMetrics.border : 0
                    border.color: P.line
                    DashedRect { anchors.fill: parent; visible: group.filled.length === 0; radius: GooseMetrics.px(9) }
                    PIcon { anchors.centerIn: parent; name: group.modelData.icon; size: GooseMetrics.px(16); stroke: 1.8; color: group.filled.length ? P.muted : P.disabled }
                }
                Flow {
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(6)
                    Repeater {
                        model: group.items
                        delegate: EmojiChip {
                            required property var modelData
                            emoji: modelData.emoji || ""
                            iconName: modelData.iconName || ""
                            label: modelData.label || ""
                            sub: modelData.sub || ""
                            dots: modelData.dots || 0
                            tone: modelData.tone || "normal"
                            opacity: modelData.wish ? 0.8 : 1
                            clickable: true
                            onClicked: life.fieldRequested(modelData.fieldKey, "")
                        }
                    }
                    AddChip {
                        objectName: "add_" + group.modelData.key
                        label: group.modelData.ghost
                        iconOnly: group.filled.length > 0
                        onClicked: {
                            if (group.members.length === 1) life.fieldRequested(group.members[0].key, "");
                            else {
                                menu.members = group.members;
                                menu.popup();
                            }
                        }
                    }
                }
            }
        }
    }
    FieldMenu {
        id: menu
        contact: life.contact
        onPicked: key => life.fieldRequested(key, "")
    }
}
