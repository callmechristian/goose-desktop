pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person

// The vitals strip (CONTACTS-HUB.md 11.2): their local-time clock, the birthday and name day in N days, how long you have
// known them and when you last met in person. Every tile has an empty state with the "+ Add" that opens its picker.
// `compact` shows the first four in two columns (the narrow layout).
GridLayout {
    id: strip
    property var contact: null
    property bool compact: false
    property real nowMs: Date.now()
    property real elapsedMs: 0          // since the contact was loaded: moves their clock on
    signal fieldRequested(string key, string tab)
    signal decided(var items)

    readonly property var profile: contact && contact.profile ? contact.profile : ({})
    readonly property var derived: profile.derived || ({})
    readonly property var clock: Person.localClock(derived.local_time, elapsedMs)
    readonly property string place: {
        const found = (profile.countries || []).find(entry => entry.role === "home") || (profile.countries || [])[0];
        const city = contact && (contact.addresses || []).find(entry => entry.city && entry.city.length);
        return city ? city.city : found ? found.name : "";
    }
    readonly property var birthday: contact ? Person.nextBirthday(contact.birthday, nowMs) : null
    readonly property var nameday: contact ? Person.nextNameday(contact.nameday, nowMs) : null
    readonly property var namedaySuggestions: Profile.suggestionsFor(contact, "nameday")
    readonly property var since: {
        if (!contact) return null;
        const own = Person.sinceParts(contact.since, nowMs);
        if (own) return {parts: own, label: Profile.dateLabel(contact.since), derived: false};
        const first = derived.first_contact ? Person.sinceParts(derived.first_contact.month, nowMs) : null;
        return first ? {parts: first, label: derived.first_contact.label, derived: true} : null;
    }
    // Last met in person: the saved date, else the newest "met" log entry.
    readonly property string lastSeen: {
        if (!contact) return "";
        if (contact.last_seen) return contact.last_seen;
        let best = "";
        for (const entry of contact.log || []) {
            if (entry.type === "met" && entry.date && Person.dateStamp(entry.date) > Person.dateStamp(best)) best = entry.date;
        }
        return best;
    }
    readonly property var seenSpan: Person.spanParts(Person.daysSince(lastSeen, nowMs))
    objectName: "vitalsStrip"
    columns: compact ? 2 : 5
    columnSpacing: GooseMetrics.px(compact ? 10 : 12)
    rowSpacing: GooseMetrics.px(10)
    readonly property real tileHeight: GooseMetrics.px(compact ? 82 : 92)

    component Tile: Item {
        id: tile
        property bool empty: false
        property bool hot: false
        property string tileName: ""
        signal clicked()
        Layout.fillWidth: true
        Layout.preferredWidth: 1
        Layout.preferredHeight: strip.tileHeight
        objectName: "vital_" + tileName
        Rectangle {
            anchors.fill: parent
            visible: !tile.empty
            radius: GooseMetrics.px(16)
            color: "#121517"
            border.width: GooseMetrics.border
            border.color: tile.hot ? P.accentLine : P.line
            gradient: tile.hot ? hotFill : null
            Gradient { id: hotFill; orientation: Gradient.Horizontal; GradientStop { position: 0; color: Qt.rgba(0.949, 0.502, 0.227, 0.14) } GradientStop { position: 1; color: Qt.rgba(0.949, 0.502, 0.227, 0.03) } }
        }
        DashedRect { anchors.fill: parent; visible: tile.empty; radius: GooseMetrics.px(16); dash: P.ghostLine; fill: tileArea.containsMouse ? P.accentSoft : "transparent" }
        MouseArea { id: tileArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: tile.clicked() }
    }
    component Big: Text {
        color: P.text
        font.family: Style.font
        font.pixelSize: GooseMetrics.px(strip.compact ? 22 : 26)
        font.weight: Font.Bold
        font.letterSpacing: -0.8
    }
    component Sub: Text {
        color: P.muted
        font.family: Style.font
        font.pixelSize: GooseMetrics.px(12)
        elide: Text.ElideRight
    }
    component Unit: Text {
        color: P.muted
        font.family: Style.font
        font.pixelSize: GooseMetrics.px(12)
        font.weight: Font.DemiBold
    }
    component BigUnit: RowLayout {
        property string value: ""
        property string unit: ""
        property color ink: P.text
        property string valueName: ""
        spacing: GooseMetrics.px(3)
        Big { objectName: parent.valueName; text: parent.value; color: parent.ink }
        Unit { visible: parent.unit.length > 0; Layout.alignment: Qt.AlignBottom; Layout.bottomMargin: GooseMetrics.px(3); text: parent.unit }
    }
    component AddLine: Row {
        property string text: "Add"
        spacing: GooseMetrics.px(4)
        PIcon { anchors.verticalCenter: parent.verticalCenter; name: "plus"; size: GooseMetrics.px(12); stroke: 2.6; color: P.accentText }
        Text { anchors.verticalCenter: parent.verticalCenter; text: parent.text; color: P.accentText; font.family: Style.font; font.pixelSize: GooseMetrics.px(12); font.weight: Font.Bold }
    }
    component Medallion: Rectangle {
        property string iconName: ""
        property color ink: P.disabled
        property bool dashed: true
        width: GooseMetrics.px(strip.compact ? 46 : 52); height: width; radius: width / 2
        color: "transparent"
        border.width: dashed ? 1.5 : 0
        border.color: P.dashed
        PIcon { anchors.centerIn: parent; name: parent.iconName; size: GooseMetrics.px(22); stroke: 1.6; color: parent.ink }
    }

    // ---- their clock
    Tile {
        tileName: "clock"
        empty: strip.clock === null
        onClicked: strip.fieldRequested("country", "home")
        RowLayout {
            anchors { fill: parent; leftMargin: GooseMetrics.px(12); rightMargin: GooseMetrics.px(10) }
            spacing: GooseMetrics.px(11)
            ClockFace { visible: strip.clock !== null; hour: strip.clock ? strip.clock.hour : 0; minute: strip.clock ? strip.clock.minute : 0; size: GooseMetrics.px(strip.compact ? 46 : 52) }
            Medallion { visible: strip.clock === null; iconName: "clock" }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(3)
                Big { objectName: "clockText"; text: strip.clock ? strip.clock.text : "--:--"; color: strip.clock ? P.text : P.disabled; font.family: Style.font }
                Sub { visible: strip.clock !== null; Layout.fillWidth: true; text: strip.place + (Person.offsetText(strip.derived.local_time).length ? " · " + Person.offsetText(strip.derived.local_time) : "") }
                AddLine { visible: strip.clock === null; text: "Country" }
                Row {
                    visible: strip.clock !== null
                    Layout.fillWidth: true
                    spacing: 1
                    Repeater {
                        model: 24
                        delegate: Rectangle {
                            required property int index
                            width: (strip.tileHeight * 0.9 - 23) / 24 + 0.2
                            height: GooseMetrics.px(6)
                            radius: 1
                            color: index === (strip.clock ? strip.clock.hour : -1) ? "#FFFFFF" : index >= 7 && index < 22 ? Qt.rgba(0.914, 0.78, 0.373, 0.55) : Qt.rgba(0.933, 0.918, 0.894, 0.10)
                        }
                    }
                }
            }
        }
    }
    // ---- birthday
    Tile {
        tileName: "birthday"
        empty: strip.birthday === null
        hot: strip.birthday !== null && strip.birthday.days <= 30
        onClicked: strip.fieldRequested("birthday", "")
        RowLayout {
            anchors { fill: parent; leftMargin: GooseMetrics.px(12); rightMargin: GooseMetrics.px(10) }
            spacing: GooseMetrics.px(11)
            RingProgress {
                visible: strip.birthday !== null
                fraction: strip.birthday ? 1 - strip.birthday.days / 365 : 0
                color: "#F2803A"
                size: GooseMetrics.px(strip.compact ? 44 : 48)
                PIcon { anchors.centerIn: parent; name: "cake"; size: GooseMetrics.px(21); stroke: 1.9; color: "#F2A56B" }
            }
            Medallion { visible: strip.birthday === null; iconName: "cake" }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(3)
                BigUnit {
                    valueName: "birthdayDays"
                    value: strip.birthday ? (strip.birthday.days === 0 ? "Today" : String(strip.birthday.days)) : "?"
                    unit: strip.birthday && strip.birthday.days > 0 ? (strip.birthday.days === 1 ? "day" : "days") : ""
                    ink: strip.birthday ? P.text : P.disabled
                }
                Sub { visible: strip.birthday !== null; Layout.fillWidth: true; text: strip.birthday ? strip.birthday.label + (strip.birthday.turns > 0 ? " · turns " + strip.birthday.turns : "") : "" }
                AddLine { visible: strip.birthday === null; text: "Birthday" }
            }
        }
    }
    // ---- name day (suggested from the given name, never saved on its own)
    Tile {
        tileName: "nameday"
        empty: strip.nameday === null
        hot: false
        onClicked: strip.fieldRequested("nameday", "")
        RowLayout {
            anchors { fill: parent; leftMargin: GooseMetrics.px(12); rightMargin: GooseMetrics.px(10) }
            spacing: GooseMetrics.px(11)
            RingProgress {
                visible: strip.nameday !== null
                fraction: strip.nameday ? 1 - strip.nameday.days / 365 : 0
                color: "#E9C75F"
                size: GooseMetrics.px(strip.compact ? 44 : 48)
                PIcon { anchors.centerIn: parent; name: "calendar-heart"; size: GooseMetrics.px(21); stroke: 1.8; color: "#E9C75F" }
            }
            Medallion { visible: strip.nameday === null; iconName: "calendar-heart" }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(3)
                BigUnit {
                    valueName: "namedayDays"
                    value: strip.nameday ? (strip.nameday.days === 0 ? "Today" : String(strip.nameday.days)) : "?"
                    unit: strip.nameday && strip.nameday.days > 0 ? (strip.nameday.days === 1 ? "day" : "days") : ""
                    ink: strip.nameday ? P.text : P.disabled
                }
                Sub { visible: strip.nameday !== null; Layout.fillWidth: true; text: strip.nameday ? "Name day · " + strip.nameday.label : "" }
                Sub { visible: strip.nameday === null && strip.namedaySuggestions.length === 0; text: "Name day"; color: P.subtle }
                Row {
                    visible: strip.nameday === null && strip.namedaySuggestions.length > 0
                    spacing: GooseMetrics.px(5)
                    Text { anchors.verticalCenter: parent.verticalCenter; text: strip.namedaySuggestions.length ? strip.namedaySuggestions[0].label : ""; color: P.warning; font.family: Style.font; font.pixelSize: GooseMetrics.px(12); font.weight: Font.DemiBold; elide: Text.ElideRight; width: Math.min(implicitWidth, GooseMetrics.px(90)) }
                    Rectangle {
                        objectName: "accept_nameday"
                        anchors.verticalCenter: parent.verticalCenter
                        width: GooseMetrics.px(22); height: width; radius: GooseMetrics.px(6); color: P.warning
                        PIcon { anchors.centerIn: parent; name: "check"; size: GooseMetrics.px(12); stroke: 2.8; color: "#1a1405" }
                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: strip.decided([{id: strip.namedaySuggestions[0].id, accept: true}]) }
                    }
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: GooseMetrics.px(22); height: width; radius: GooseMetrics.px(6); color: P.control
                        PIcon { anchors.centerIn: parent; name: "x"; size: GooseMetrics.px(11); stroke: 2.4; color: P.subtle }
                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: strip.decided([{id: strip.namedaySuggestions[0].id, dismiss: true}]) }
                    }
                }
            }
        }
    }
    // ---- known for
    Tile {
        tileName: "since"
        empty: strip.since === null
        onClicked: strip.fieldRequested("since", "")
        ColumnLayout {
            anchors { fill: parent; leftMargin: GooseMetrics.px(13); rightMargin: GooseMetrics.px(10); topMargin: GooseMetrics.px(strip.compact ? 10 : 12); bottomMargin: GooseMetrics.px(8) }
            spacing: GooseMetrics.px(3)
            Item { Layout.fillHeight: true }
            BigUnit {
                valueName: "sinceYears"
                value: strip.since ? strip.since.parts.value : "?"
                unit: strip.since ? strip.since.parts.unit : ""
                ink: strip.since ? P.text : P.disabled
            }
            Sub { visible: strip.since !== null; Layout.fillWidth: true; text: strip.since ? (strip.since.derived ? "Since " + strip.since.label + " · derived" : "Known since " + strip.since.label) : ""; color: strip.since && strip.since.derived ? P.muted : P.muted }
            AddLine { visible: strip.since === null; text: "Known since" }
            Row {
                visible: strip.since !== null
                spacing: 2
                Repeater {
                    model: 16
                    delegate: Rectangle {
                        required property int index
                        width: GooseMetrics.px(5); height: GooseMetrics.px(8 + index % 3); radius: 2
                        color: strip.since && index < Math.max(1, strip.since.parts.years || 1) ? (strip.since.derived ? Qt.rgba(0.604, 0.678, 0.722, 0.75) : P.accent) : Qt.rgba(0.933, 0.918, 0.894, 0.10)
                    }
                }
            }
            Item { Layout.fillHeight: true }
        }
    }
    // ---- last seen in person
    Tile {
        visible: !strip.compact
        tileName: "lastseen"
        empty: strip.seenSpan === null
        onClicked: strip.fieldRequested("last_seen", "")
        RowLayout {
            anchors { fill: parent; leftMargin: GooseMetrics.px(12); rightMargin: GooseMetrics.px(10) }
            spacing: GooseMetrics.px(11)
            Rectangle {
                visible: strip.seenSpan !== null
                width: GooseMetrics.px(52); height: width; radius: GooseMetrics.px(15); color: P.control
                PIcon { anchors.centerIn: parent; name: "users"; size: GooseMetrics.px(24); stroke: 1.7; color: P.teal }
            }
            Rectangle {
                visible: strip.seenSpan === null
                width: GooseMetrics.px(52); height: width; radius: GooseMetrics.px(15); color: "transparent"
                DashedRect { anchors.fill: parent; radius: GooseMetrics.px(15) }
                PIcon { anchors.centerIn: parent; name: "users"; size: GooseMetrics.px(22); stroke: 1.6; color: P.disabled }
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(3)
                BigUnit {
                    valueName: "lastSeenValue"
                    value: strip.seenSpan ? strip.seenSpan.value : "?"
                    unit: strip.seenSpan ? strip.seenSpan.unit : ""
                    ink: strip.seenSpan ? P.text : P.disabled
                }
                Sub { visible: strip.seenSpan !== null; text: "In person" }
                AddLine { visible: strip.seenSpan === null; text: "Last seen" }
            }
        }
    }
}
