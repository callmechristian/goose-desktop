pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person

// Interests, sports, music, games, food... (CONTACTS-HUB.md 11.3): a search, a strip of what is picked, category tabs
// (Sports, Music, Games, Outdoors, Arts, Food, Mind) over a grid of emoji tiles, and free text for anything the catalogue
// lacks (a team, a band, a book): type it and press Enter. The stored value is the plain label.
ColumnLayout {
    id: picker
    property var field: ({})
    property var value: null
    property var schema: ({vocab: {}})
    signal edited(var next)
    readonly property var list: Person.listOf(value)
    readonly property var tabs: Person.catalogTabs(schema)
    property string tab: tabs.length ? tabs[0].key : ""
    readonly property var allItems: {
        const found = [];
        for (const category of tabs) for (const item of category.items) found.push(Object.assign({category: category.key}, item));
        return found;
    }
    readonly property bool searching: search.text.trim().length > 0
    readonly property var shown: searching ? Profile.filterRows(allItems.map(item => Object.assign({}, item, {key: item.label})), search.text).slice(0, 24)
                                           : (tabs.find(entry => entry.key === tab) || {items: []}).items
    readonly property bool exact: allItems.some(item => Profile.fold(item.label) === Profile.fold(search.text.trim()))
    spacing: GooseMetrics.px(10)
    objectName: "interestPicker"

    function has(label) { return list.some(item => Profile.fold(item) === Profile.fold(label)); }
    function toggle(label) {
        if (has(label)) edited(list.filter(item => Profile.fold(item) !== Profile.fold(label)));
        else edited(list.concat([label]));
    }
    function addTyped() {
        const text = search.text.replace(/\s+/g, " ").trim();
        if (!text.length) return;
        if (!has(text)) edited(list.concat([text]));
        search.text = "";
    }

    SunkenField {
        id: search
        objectName: "interestSearch"
        Layout.fillWidth: true
        iconName: "search"
        placeholderText: (field.placeholder ? field.placeholder + "  ·  " : "") + "Search or type, Enter adds"
        maximumLength: field.max || 80
        onAccepted: picker.addTyped()
    }
    Flow {
        visible: picker.list.length > 0
        Layout.fillWidth: true
        spacing: GooseMetrics.px(6)
        objectName: "interestPicked"
        Repeater {
            model: picker.list
            delegate: EmojiChip {
                required property string modelData
                emoji: Person.chipEmoji(picker.schema, picker.field, modelData)
                label: modelData
                removable: true
                onRemoved: picker.toggle(modelData)
            }
        }
    }
    Flow {
        visible: picker.searching && !picker.exact
        Layout.fillWidth: true
        AddChip { objectName: "addTyped"; label: "Add “" + search.text.trim() + "”"; hot: true; solid: true; onClicked: picker.addTyped() }
    }
    Row {
        visible: !picker.searching
        spacing: GooseMetrics.px(6)
        Repeater {
            model: picker.tabs
            delegate: Rectangle {
                id: tabButton
                required property var modelData
                readonly property bool on: picker.tab === modelData.key
                width: GooseMetrics.px(38); height: GooseMetrics.px(34); radius: GooseMetrics.px(10)
                color: on ? P.accentSoft : tabArea.containsMouse ? P.controlHover : P.control
                border.width: GooseMetrics.border
                border.color: on ? P.accent : P.line
                objectName: "interestTab_" + modelData.key
                PIcon { anchors.centerIn: parent; name: tabButton.modelData.icon || "star"; size: GooseMetrics.px(16); stroke: 1.9; color: tabButton.on ? P.accentText : P.muted }
                MouseArea { id: tabArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: picker.tab = tabButton.modelData.key; ToolTip.visible: containsMouse; ToolTip.text: tabButton.modelData.label }
            }
        }
    }
    Flow {
        Layout.fillWidth: true
        spacing: GooseMetrics.px(8)
        objectName: "interestGrid"
        Repeater {
            model: picker.shown
            delegate: Item {
                id: tile
                required property var modelData
                readonly property bool on: picker.has(modelData.label)
                width: GooseMetrics.px(78); height: GooseMetrics.px(64)
                objectName: "interest_" + modelData.label
                Rectangle {
                    anchors.fill: parent; radius: GooseMetrics.px(12)
                    color: tile.on ? P.accentSoft : tileArea.containsMouse ? P.controlHover : P.control
                    border.width: GooseMetrics.border
                    border.color: tile.on ? P.accent : P.line
                }
                Column {
                    anchors.centerIn: parent
                    spacing: GooseMetrics.px(3)
                    Text { anchors.horizontalCenter: parent.horizontalCenter; text: tile.modelData.emoji; font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(25) }
                    Text { anchors.horizontalCenter: parent.horizontalCenter; text: tile.modelData.label; color: tile.on ? P.text : P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(10.5); font.weight: Font.DemiBold; elide: Text.ElideRight; width: Math.min(implicitWidth, tile.width - 6) }
                }
                MouseArea { id: tileArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: picker.toggle(tile.modelData.label) }
            }
        }
    }
}
