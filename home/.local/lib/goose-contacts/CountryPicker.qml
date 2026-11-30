pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person

// The country picker (CONTACTS-HUB.md 11.3): tabs (Lives in, From, Visited, Wish list), a searchable list with flags, a row of
// common countries. Lives in and From take one country each; Visited and Wish list take as many as you like. The first two
// are the `country` field (home/origin), the last two its companion `travel` field (visited/wish); the picker edits both.
ColumnLayout {
    id: picker
    property var field: ({})
    property var value: null
    property var schema: ({vocab: {}, reference: {countries: []}})
    property var profile: ({})            // the draft values of every field (the companion's list)
    property string startTab: ""
    signal edited(var next)
    signal otherEdited(string key, var next)

    readonly property string companionKey: field.companion || ""
    readonly property var own: Person.listOf(value)
    readonly property var other: companionKey.length ? Person.listOf(profile[companionKey]) : []
    readonly property var tabs: {
        const found = Person.vocabList(schema, "country_roles").map(entry => ({key: entry.key, label: entry.label, owner: "own", multi: false}));
        if (field.key === "travel" || !companionKey.length) {
            if (field.key === "travel") return Person.vocabList(schema, "travel_roles").map(entry => ({key: entry.key, label: entry.label, owner: "own", multi: true}));
            return field.params && field.params.length ? found : [{key: "", label: field.label, owner: "own", multi: true}];
        }
        return found.concat(Person.vocabList(schema, "travel_roles").map(entry => ({key: entry.key, label: entry.label, owner: "other", multi: true})));
    }
    property string tab: startTab.length ? startTab : (tabs.length ? tabs[0].key : "")
    readonly property var tabInfo: tabs.find(entry => entry.key === tab) || tabs[0] || ({key: "", owner: "own", multi: true})
    readonly property var current: (tabInfo.owner === "own" ? own : other).filter(entry => (entry.role || "") === tabInfo.key)
    readonly property var chosenCodes: current.map(entry => entry.value)
    readonly property var allRows: (schema.reference.countries || []).map(entry => ({key: entry.name, label: entry.name, flag: entry.flag, code: entry.code}))
    readonly property var rows: Profile.filterRows(allRows, search.text).slice(0, 80)
    readonly property var common: ["RO", "BE", "NL", "FR", "IT", "DE", "ES", "GB"]
    spacing: GooseMetrics.px(10)
    objectName: "countryPicker"

    onStartTabChanged: if (startTab.length) tab = startTab

    function setCodes(codes) {
        // the entries of the active tab become `codes`; the other tabs' entries stay
        const list = tabInfo.owner === "own" ? own : other;
        const keep = list.filter(entry => (entry.role || "") !== tabInfo.key);
        const mine = codes.map(code => tabInfo.key.length ? ({value: code, role: tabInfo.key}) : ({value: code}));
        const next = keep.concat(mine);
        if (tabInfo.owner === "own") edited(next);
        else otherEdited(companionKey, next);
    }
    function pick(code) {
        const has = chosenCodes.indexOf(code) >= 0;
        if (tabInfo.multi) setCodes(has ? chosenCodes.filter(item => item !== code) : chosenCodes.concat([code]));
        else setCodes(has ? [] : [code]);
    }

    Rectangle {
        Layout.fillWidth: true
        visible: picker.tabs.length > 1
        implicitHeight: GooseMetrics.px(40)
        radius: GooseMetrics.px(11)
        color: "#0E1012"
        border.width: GooseMetrics.border
        border.color: P.line
        RowLayout {
            anchors { fill: parent; margins: 3 }
            spacing: 2
            Repeater {
                model: picker.tabs
                delegate: Rectangle {
                    id: tabButton
                    required property var modelData
                    readonly property bool on: picker.tab === modelData.key
                    readonly property int count: (modelData.owner === "own" ? picker.own : picker.other).filter(entry => (entry.role || "") === modelData.key).length
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    radius: GooseMetrics.px(8)
                    color: on ? P.accent : tabArea.containsMouse ? P.rgba("#EEEAE4", 0.06) : "transparent"
                    objectName: "countryTab_" + modelData.key
                    Row {
                        anchors.centerIn: parent
                        spacing: GooseMetrics.px(5)
                        Text { anchors.verticalCenter: parent.verticalCenter; text: tabButton.modelData.label; color: tabButton.on ? P.onAccent : P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); font.weight: tabButton.on ? Font.Bold : Font.DemiBold }
                        Text { visible: tabButton.count > 0 && tabButton.modelData.multi; anchors.verticalCenter: parent.verticalCenter; text: tabButton.count; color: tabButton.on ? P.onAccent : P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10.5); font.weight: Font.Bold }
                    }
                    MouseArea { id: tabArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: picker.tab = tabButton.modelData.key }
                }
            }
        }
    }
    // chosen flags of this tab
    Flow {
        visible: picker.tabInfo.multi && picker.current.length > 0
        Layout.fillWidth: true
        spacing: GooseMetrics.px(6)
        Repeater {
            model: picker.current
            delegate: EmojiChip {
                required property var modelData
                emoji: Person.flagOf(modelData.value)
                label: Person.countryName(picker.schema, modelData.value)
                removable: true
                onRemoved: picker.pick(modelData.value)
            }
        }
    }
    SunkenField {
        id: search
        objectName: "countrySearch"
        Layout.fillWidth: true
        iconName: "search"
        placeholderText: "Search countries"
        onAccepted: if (picker.rows.length) picker.pick(picker.rows[0].code)
    }
    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(GooseMetrics.px(6 * 46), Math.max(1, list.contentHeight) + 2)
        radius: GooseMetrics.px(10)
        color: "transparent"
        clip: true
        ListView {
            id: list
            objectName: "countryList"
            anchors.fill: parent
            model: picker.rows
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: GooseMetrics.px(6) }
            delegate: Rectangle {
                id: row
                required property var modelData
                required property int index
                readonly property bool on: picker.chosenCodes.indexOf(modelData.code) >= 0
                width: ListView.view ? ListView.view.width : 0
                height: GooseMetrics.px(44)
                radius: GooseMetrics.px(10)
                color: on ? P.accentSoft : rowArea.containsMouse ? P.rgba("#EEEAE4", 0.05) : "transparent"
                border.width: on ? GooseMetrics.border : 0
                border.color: P.accentLine
                objectName: "countryRow_" + modelData.code
                RowLayout {
                    anchors { fill: parent; leftMargin: GooseMetrics.px(10); rightMargin: GooseMetrics.px(12) }
                    spacing: GooseMetrics.px(12)
                    Text { text: row.modelData.flag; font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(22) }
                    Text { Layout.fillWidth: true; text: row.modelData.label; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(15); font.weight: Font.DemiBold; elide: Text.ElideRight }
                    Text { text: row.modelData.code; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10.5) }
                    PIcon { visible: row.on; name: "check"; size: GooseMetrics.px(16); stroke: 2.4; color: P.accentText }
                }
                MouseArea { id: rowArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: picker.pick(row.modelData.code) }
            }
        }
    }
    ColumnLayout {
        visible: search.text.length === 0
        Layout.fillWidth: true
        spacing: GooseMetrics.px(6)
        Text { text: "Common"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 1.1; font.capitalization: Font.AllUppercase }
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(6)
            Repeater {
                model: picker.common
                delegate: Rectangle {
                    id: quick
                    required property string modelData
                    readonly property bool on: picker.chosenCodes.indexOf(modelData) >= 0
                    width: GooseMetrics.px(44); height: GooseMetrics.px(36); radius: GooseMetrics.px(10)
                    color: on ? P.accentSoft : P.control
                    border.width: GooseMetrics.border
                    border.color: on ? P.accent : P.line
                    objectName: "quick_" + modelData
                    Text { anchors.centerIn: parent; text: Person.flagOf(quick.modelData); font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(20) }
                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: picker.pick(quick.modelData) }
                }
            }
        }
    }
}
