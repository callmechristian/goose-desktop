pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person

// Kids and pets (CONTACTS-HUB.md 11.1): entries of a name plus a birth year (kids, shown as an age) or a species (pets, an
// emoji grid). The list above removes; the form below adds.
ColumnLayout {
    id: picker
    property var field: ({})
    property var value: null
    property var schema: ({vocab: {}})
    signal edited(var next)
    readonly property var list: Person.listOf(value)
    readonly property bool pets: Profile.paramOf(field, "species") !== null
    readonly property var speciesList: Person.vocabList(schema, "pet_species")
    property string species: ""
    spacing: GooseMetrics.px(10)
    objectName: "peoplePicker"

    function add() {
        const name = nameField.text.replace(/\s+/g, " ").trim();
        if (!name.length) return;
        const entry = {value: name};
        if (pets) entry.species = species;
        else entry.year = yearField.text.trim();
        edited(list.concat([entry]));
        nameField.text = "";
        yearField.text = "";
        species = "";
    }

    Flow {
        visible: picker.list.length > 0
        Layout.fillWidth: true
        spacing: GooseMetrics.px(6)
        objectName: "peopleList"
        Repeater {
            model: Person.chipItems(picker.schema, picker.field, picker.list, Date.now())
            delegate: EmojiChip {
                required property var modelData
                required property int index
                emoji: modelData.emoji || ""
                label: modelData.label
                sub: modelData.sub || ""
                removable: true
                onRemoved: picker.edited(picker.list.filter((item, at) => at !== index))
            }
        }
    }
    ColumnLayout {
        visible: picker.pets
        Layout.fillWidth: true
        spacing: GooseMetrics.px(6)
        Text { text: "Species"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 1.1; font.capitalization: Font.AllUppercase }
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(8)
            Repeater {
                model: picker.pets ? picker.speciesList : []
                delegate: Rectangle {
                    id: tile
                    required property var modelData
                    readonly property bool on: picker.species === modelData.key
                    width: GooseMetrics.px(68); height: GooseMetrics.px(60); radius: GooseMetrics.px(12)
                    color: on ? P.accentSoft : tileArea.containsMouse ? P.controlHover : P.control
                    border.width: GooseMetrics.border
                    border.color: on ? P.accent : P.line
                    objectName: "species_" + modelData.key
                    Column {
                        anchors.centerIn: parent
                        spacing: GooseMetrics.px(3)
                        Text { anchors.horizontalCenter: parent.horizontalCenter; text: tile.modelData.emoji; font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(24) }
                        Text { anchors.horizontalCenter: parent.horizontalCenter; text: tile.modelData.label; color: tile.on ? P.text : P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(10.5); font.weight: Font.DemiBold }
                    }
                    MouseArea { id: tileArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: picker.species = tile.on ? "" : tile.modelData.key }
                }
            }
        }
    }
    Text { text: picker.pets ? "Name" : "Name and birth year"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 1.1; font.capitalization: Font.AllUppercase }
    RowLayout {
        Layout.fillWidth: true
        spacing: GooseMetrics.px(8)
        SunkenField { id: nameField; objectName: "peopleName"; Layout.fillWidth: true; Layout.preferredWidth: 2; placeholderText: picker.pets ? "Bruno" : "Maria"; maximumLength: 80; onAccepted: picker.add() }
        SunkenField {
            id: yearField
            objectName: "peopleYear"
            visible: !picker.pets
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            iconName: "cake"
            placeholderText: "2018"
            maximumLength: 4
            inputMethodHints: Qt.ImhDigitsOnly
            invalid: text.length > 0 && !/^(19|20)\d{2}$/.test(text)
            onAccepted: picker.add()
        }
        Text { visible: !picker.pets && /^(19|20)\d{2}$/.test(yearField.text); text: Person.ageFromYear(yearField.text) + " y"; color: P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(13) }
        ContactButton { objectName: "peopleAdd"; text: "Add"; iconName: "plus"; primary: true; enabled: nameField.text.trim().length > 0 && !yearField.invalid; onClicked: picker.add() }
    }
}
