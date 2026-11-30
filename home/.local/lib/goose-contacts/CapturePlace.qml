pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person

// The place editor of a quick-capture chip (CONTACTS-HUB.md 11.3): the city as Haiku read it and the country list with flags,
// opened by tapping a place chip. "Use" sends the pair back (the backend revalidates it and resolves the city's spelling).
Popup {
    id: pop
    property var schema: ({reference: {countries: []}})
    property string city: ""
    property string country: ""           // ISO code
    property bool askCity: true           // false for fields that hold only a country (nationality)
    property string title: "Where?"
    signal chosen(string city, string country)

    popupType: Popup.Item
    modal: true
    dim: true
    padding: 0
    width: Math.min(GooseMetrics.px(380), (parent ? parent.width : 380) - GooseMetrics.px(24))
    x: parent ? Math.round((parent.width - width) / 2) : 0
    y: parent ? Math.max(GooseMetrics.px(12), Math.round((parent.height - height) / 3)) : 0
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

    readonly property var allRows: ((pop.schema.reference || {}).countries || []).map(entry => ({key: entry.name, label: entry.name, flag: entry.flag, code: entry.code}))
    readonly property var rows: Profile.filterRows(allRows, search.text).slice(0, 60)
    readonly property var common: ["RO", "BE", "NL", "FR", "IT", "DE", "ES", "GB", "MD"]

    function openFor(place): void {
        city = place && place.city ? place.city : "";
        country = place && place.country ? place.country : "";
        cityField.text = city;
        search.text = "";
        open();
        cityField.forceActiveFocus();
    }

    background: Rectangle {
        radius: GooseMetrics.px(16)
        color: "#171A1D"
        border.width: GooseMetrics.border
        border.color: P.lineStrong
    }
    Overlay.modal: Rectangle { color: Qt.rgba(0, 0, 0, 0.5) }

    contentItem: ColumnLayout {
        spacing: GooseMetrics.px(10)
        objectName: "capturePlace"
        Item { Layout.preferredHeight: GooseMetrics.px(2) }
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(16)
            Layout.rightMargin: GooseMetrics.px(16)
            spacing: GooseMetrics.px(8)
            PIcon { name: "map-pin"; size: GooseMetrics.px(15); stroke: 2; color: P.accentText }
            MonoLabel { text: pop.title; Layout.fillWidth: true }
            Text {
                text: pop.country.length ? Person.flagOf(pop.country) + " " + Person.countryName(pop.schema, pop.country) : "Pick a country"
                color: pop.country.length ? P.text : P.subtle
                font.family: Style.font; font.pixelSize: GooseMetrics.px(13); font.weight: Font.DemiBold
                objectName: "capturePlaceCountry"
            }
        }
        SunkenField {
            id: cityField
            visible: pop.askCity
            objectName: "capturePlaceCity"
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(16)
            Layout.rightMargin: GooseMetrics.px(16)
            iconName: "map-pin"
            placeholderText: "City (optional)"
            onTextChanged: pop.city = text
            onAccepted: pop.finish()
        }
        Flow {
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(16)
            Layout.rightMargin: GooseMetrics.px(16)
            spacing: GooseMetrics.px(6)
            Repeater {
                model: pop.common
                delegate: Rectangle {
                    id: quick
                    required property string modelData
                    readonly property bool on: pop.country === modelData
                    width: GooseMetrics.px(44); height: GooseMetrics.px(36); radius: GooseMetrics.px(10)
                    color: on ? P.accentSoft : P.control
                    border.width: GooseMetrics.border
                    border.color: on ? P.accent : P.line
                    objectName: "placeQuick_" + modelData
                    Text { anchors.centerIn: parent; text: Person.flagOf(quick.modelData); font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(20) }
                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: pop.country = quick.modelData }
                }
            }
        }
        SunkenField {
            id: search
            objectName: "capturePlaceSearch"
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(16)
            Layout.rightMargin: GooseMetrics.px(16)
            iconName: "search"
            placeholderText: "Search countries"
            onAccepted: if (pop.rows.length) pop.country = pop.rows[0].code
        }
        Rectangle {
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(10)
            Layout.rightMargin: GooseMetrics.px(10)
            Layout.preferredHeight: GooseMetrics.px(4 * 42)
            color: "transparent"
            clip: true
            ListView {
                anchors.fill: parent
                model: pop.rows
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded; width: GooseMetrics.px(6) }
                delegate: Rectangle {
                    id: row
                    required property var modelData
                    readonly property bool on: pop.country === modelData.code
                    width: ListView.view ? ListView.view.width : 0
                    height: GooseMetrics.px(40)
                    radius: GooseMetrics.px(10)
                    color: on ? P.accentSoft : rowArea.containsMouse ? P.rgba("#EEEAE4", 0.05) : "transparent"
                    objectName: "placeRow_" + modelData.code
                    RowLayout {
                        anchors { fill: parent; leftMargin: GooseMetrics.px(10); rightMargin: GooseMetrics.px(12) }
                        spacing: GooseMetrics.px(10)
                        Text { text: row.modelData.flag; font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(20) }
                        Text { Layout.fillWidth: true; text: row.modelData.label; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(14); font.weight: Font.DemiBold; elide: Text.ElideRight }
                        PIcon { visible: row.on; name: "check"; size: GooseMetrics.px(15); stroke: 2.4; color: P.accentText }
                    }
                    MouseArea { id: rowArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: pop.country = row.modelData.code }
                }
            }
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: GooseMetrics.px(16)
            Layout.rightMargin: GooseMetrics.px(16)
            Layout.bottomMargin: GooseMetrics.px(14)
            spacing: GooseMetrics.px(8)
            Item { Layout.fillWidth: true }
            ContactButton { objectName: "capturePlaceCancel"; text: "Cancel"; onClicked: pop.close() }
            ContactButton { objectName: "capturePlaceUse"; text: "Use"; primary: true; iconName: "check"; enabled: pop.country.length > 0 || pop.city.length > 0; onClicked: pop.finish() }
        }
    }
    function finish(): void {
        chosen(askCity ? city : "", country);
        close();
    }
}
