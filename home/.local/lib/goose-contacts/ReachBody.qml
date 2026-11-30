pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person

// The Reach panel's body (CONTACTS-HUB.md 11.2): messenger and social handles as brand-glyph rows (with dashed tiles for the
// networks not known yet), the preferred-channel ranking, pet-peeve badges and the reply speed, and the best-time heat grid
// with a marker for their "now". Everything unknown is a ghost that opens the right picker.
GridLayout {
    id: reach
    property var contact: null
    property var schema: ({sections: [], fields: [], vocab: {}})
    property bool compact: false
    property var clock: null            // PersonLogic.localClock(...)
    signal fieldRequested(string key, string tab)

    columns: compact ? 1 : 3
    columnSpacing: GooseMetrics.px(26)
    rowSpacing: GooseMetrics.px(18)
    objectName: "reachBody"

    readonly property var messengers: contact ? Person.listOf(contact.messengers) : []
    readonly property var socials: contact ? Person.listOf(contact.socials) : []
    readonly property var phones: contact ? Person.listOf(contact.phones) : []
    readonly property var emails: contact ? Person.listOf(contact.emails) : []
    readonly property var rank: contact ? Person.listOf(contact.channel_rank) : []
    readonly property var order: Person.rankOrder(rank)
    readonly property var never: Person.rankNever(rank)
    readonly property var peeves: contact ? Person.listOf(contact.peeves) : []
    readonly property var grid: contact ? Person.gridOf(contact.best_time) : Person.emptyGrid()
    readonly property bool gridKnown: Person.gridFilled(grid)
    readonly property var messengerVocab: Person.vocabList(schema, "messengers").filter(entry => entry.key !== "other")
    readonly property var networkVocab: Person.vocabList(schema, "networks").filter(entry => entry.key !== "other")
    readonly property var speedVocab: Person.vocabList(schema, "reply_speed")

    function networkIcon(vocab, key) { return Person.entryOf(schema, vocab, key).icon || key; }
    function has(list, key) { return list.some(entry => entry.network === key); }
    function channel(key) { return Person.entryOf(schema, "channels", key); }

    component HandleRow: Rectangle {
        id: handle
        property string iconName: ""
        property string text: ""
        property string tag: ""
        Layout.fillWidth: true
        implicitHeight: GooseMetrics.px(38)
        radius: GooseMetrics.px(11)
        color: P.control
        border.width: GooseMetrics.border
        border.color: P.lineStrong
        RowLayout {
            anchors { fill: parent; leftMargin: GooseMetrics.px(9); rightMargin: GooseMetrics.px(12) }
            spacing: GooseMetrics.px(9)
            PIcon { name: handle.iconName; size: GooseMetrics.px(19); stroke: 1.7; color: P.accentText }
            Text { Layout.fillWidth: true; text: handle.text; color: P.text; font.family: Style.font; font.pixelSize: GooseMetrics.px(13); font.weight: Font.DemiBold; elide: Text.ElideRight }
            Text { visible: handle.tag.length > 0; text: handle.tag; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.DemiBold; font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
        }
    }
    component NetworkTile: Item {
        id: tile
        property string iconName: ""
        property bool hot: false
        signal clicked()
        width: GooseMetrics.px(38); height: width
        DashedRect { anchors.fill: parent; radius: GooseMetrics.px(11); dash: tile.hot ? P.accentLine : P.dashed; fill: tileArea.containsMouse ? P.accentSoft : "transparent" }
        PIcon { anchors.centerIn: parent; name: tile.iconName; size: GooseMetrics.px(18); stroke: 1.7; color: tile.hot ? P.accentText : P.disabled }
        MouseArea { id: tileArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: tile.clicked() }
    }
    component Label: RowLayout {
        property string text: ""
        Layout.fillWidth: true
        spacing: GooseMetrics.px(8)
        Text { text: parent.text; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.DemiBold; font.letterSpacing: 1.2; font.capitalization: Font.AllUppercase }
        Rectangle { Layout.fillWidth: true; height: GooseMetrics.border; color: P.line }
    }

    // ---- column 1: messengers and socials
    ColumnLayout {
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignTop
        Layout.preferredWidth: 1
        spacing: GooseMetrics.px(7)
        Label { text: "Messengers" }
        Repeater {
            model: reach.phones.slice(0, 2)
            delegate: HandleRow { required property var modelData; iconName: "phone"; text: modelData.value; tag: (modelData.types || []).length ? modelData.types[0] : "" }
        }
        Repeater {
            model: reach.emails.slice(0, 1)
            delegate: HandleRow { required property var modelData; iconName: "mail"; text: modelData.value; tag: (modelData.types || []).length ? modelData.types[0] : "" }
        }
        Repeater {
            model: reach.messengers
            delegate: HandleRow {
                required property var modelData
                required property int index
                iconName: reach.networkIcon("messengers", modelData.network)
                text: modelData.value
                tag: index === 0 ? "main" : ""
            }
        }
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(6)
            Repeater {
                model: reach.messengerVocab.filter(entry => !reach.has(reach.messengers, entry.key))
                delegate: NetworkTile {
                    required property var modelData
                    objectName: "tile_" + modelData.key
                    iconName: modelData.icon || modelData.key
                    hot: reach.messengers.length === 0
                    onClicked: reach.fieldRequested("messengers", "add:" + modelData.key)
                }
            }
        }
        Label { text: "Socials" }
        Repeater {
            model: reach.socials
            delegate: HandleRow {
                required property var modelData
                iconName: reach.networkIcon("networks", modelData.network)
                text: modelData.value
            }
        }
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(6)
            Repeater {
                model: reach.networkVocab.filter(entry => !reach.has(reach.socials, entry.key))
                delegate: NetworkTile {
                    required property var modelData
                    objectName: "tile_" + modelData.key
                    iconName: modelData.icon || modelData.key
                    onClicked: reach.fieldRequested("socials", "add:" + modelData.key)
                }
            }
        }
        AddChip {
            visible: reach.messengers.length === 0 && reach.socials.length === 0
            objectName: "add_handle"
            label: "Add handle"
            hot: true
            solid: true
            onClicked: reach.fieldRequested("messengers", "")
        }
    }

    // ---- column 2: preferred channel, peeves, reply speed
    ColumnLayout {
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignTop
        Layout.preferredWidth: 1
        spacing: GooseMetrics.px(7)
        Label { text: "Preferred channel" }
        Repeater {
            model: reach.order.length ? reach.order : [1, 2, 3]
            delegate: Item {
                id: rankRow
                required property var modelData
                required property int index
                readonly property bool real: reach.order.length > 0
                readonly property var entry: real ? reach.channel(modelData) : null
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(46)
                objectName: "rank_" + index
                Rectangle {
                    anchors.fill: parent
                    visible: rankRow.real
                    radius: GooseMetrics.px(12)
                    border.width: GooseMetrics.border
                    border.color: rankRow.index === 0 ? P.accentLine : P.lineStrong
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop { position: 0; color: rankRow.index === 0 ? Qt.rgba(0.949, 0.502, 0.227, 0.18) : P.control }
                        GradientStop { position: 1; color: rankRow.index === 0 ? Qt.rgba(0.949, 0.502, 0.227, 0.04) : P.control }
                    }
                }
                DashedRect { anchors.fill: parent; visible: !rankRow.real; radius: GooseMetrics.px(12); dash: P.ghostLine }
                RowLayout {
                    anchors { fill: parent; leftMargin: GooseMetrics.px(6); rightMargin: GooseMetrics.px(10) }
                    spacing: GooseMetrics.px(10)
                    Rectangle {
                        width: GooseMetrics.px(26); height: width; radius: GooseMetrics.px(8)
                        color: rankRow.real ? (rankRow.index === 0 ? P.ember : "#0B0C0D") : "transparent"
                        border.width: rankRow.real ? 0 : 1
                        border.color: P.ghostLine
                        Text { anchors.centerIn: parent; text: rankRow.index + 1; color: rankRow.real && rankRow.index === 0 ? P.onAccent : P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(13); font.weight: Font.Bold }
                    }
                    PIcon { visible: rankRow.real; name: rankRow.entry ? rankRow.entry.icon || rankRow.modelData : ""; size: GooseMetrics.px(20); stroke: 1.8; color: rankRow.index === 0 ? P.accentText : P.muted }
                    Text {
                        Layout.fillWidth: true
                        text: rankRow.real ? rankRow.entry.label : "Drag a channel here"
                        color: rankRow.real ? P.text : P.disabled
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(14)
                        font.weight: rankRow.real ? Font.Bold : Font.Normal
                    }
                    PIcon { visible: rankRow.real; name: "grip-dots"; size: GooseMetrics.px(16); stroke: 1.6; color: P.disabled }
                }
                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: reach.fieldRequested("channel_rank", "") }
            }
        }
        Repeater {
            model: reach.never
            delegate: Item {
                id: neverRow
                required property var modelData
                Layout.fillWidth: true
                implicitHeight: GooseMetrics.px(46)
                DashedRect { anchors.fill: parent; radius: GooseMetrics.px(12); dash: P.rgba("#F2889B", 0.4) }
                RowLayout {
                    anchors { fill: parent; leftMargin: GooseMetrics.px(6); rightMargin: GooseMetrics.px(10) }
                    spacing: GooseMetrics.px(10)
                    Rectangle { width: GooseMetrics.px(26); height: width; radius: GooseMetrics.px(8); color: P.rgba("#F2889B", 0.15); PIcon { anchors.centerIn: parent; name: "x"; size: GooseMetrics.px(14); stroke: 2.6; color: P.danger } }
                    PIcon { name: reach.channel(neverRow.modelData).icon || neverRow.modelData; size: GooseMetrics.px(20); stroke: 1.8; color: "#C98A96" }
                    Text { Layout.fillWidth: true; text: reach.channel(neverRow.modelData).label + " · never"; color: "#C98A96"; font.family: Style.font; font.pixelSize: GooseMetrics.px(14); font.weight: Font.Bold }
                }
                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: reach.fieldRequested("channel_rank", "") }
            }
        }
        Label { text: "Pet peeves" }
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(6)
            Repeater {
                model: reach.peeves
                delegate: EmojiChip {
                    required property var modelData
                    readonly property var entry: Person.entryOf(reach.schema, "peeves", modelData)
                    iconName: entry.icon || ""
                    label: entry.label
                    tone: "warn"
                    clickable: true
                    onClicked: reach.fieldRequested("peeves", "")
                }
            }
            Repeater {
                model: reach.peeves.length ? [] : Person.vocabList(reach.schema, "peeves").slice(0, 3)
                delegate: AddChip {
                    required property var modelData
                    small: true
                    label: modelData.label
                    iconName: modelData.icon || "plus"
                    onClicked: reach.fieldRequested("peeves", "")
                }
            }
            AddChip { visible: reach.peeves.length > 0; small: true; iconOnly: true; onClicked: reach.fieldRequested("peeves", "") }
        }
        Item {
            Layout.fillWidth: true
            Layout.topMargin: GooseMetrics.px(4)
            implicitHeight: speedRow.implicitHeight
            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: reach.fieldRequested("reply_speed", "") }
        RowLayout {
            id: speedRow
            anchors { left: parent.left; right: parent.right }
            spacing: GooseMetrics.px(10)
            readonly property string speed: reach.contact ? reach.contact.reply_speed || "" : ""
            readonly property int at: reach.speedVocab.findIndex(entry => entry.key === speed)
            objectName: "replySpeed"
            PIcon { name: "hourglass"; size: GooseMetrics.px(15); stroke: 1.8; color: P.subtle }
            Row {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(3)
                Repeater {
                    model: 5
                    delegate: Rectangle {
                        required property int index
                        readonly property var row: parent.parent
                        width: (parent.width - 4 * parent.spacing) / 5
                        height: GooseMetrics.px(7); radius: 2
                        color: row.at >= 0 && index < 5 - row.at ? "#E8A477" : Qt.rgba(0.933, 0.918, 0.894, 0.10)
                    }
                }
            }
            Text {
                text: parent.at >= 0 ? reach.speedVocab[parent.at].label : "Reply speed"
                color: P.subtle
                font.family: Style.mono
                font.pixelSize: GooseMetrics.px(9.5)
                font.letterSpacing: 0.8
                font.capitalization: Font.AllUppercase
            }
        }
        }
    }

    // ---- column 3: best time
    ColumnLayout {
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignTop
        Layout.preferredWidth: 1.5
        spacing: GooseMetrics.px(7)
        Label { text: "Best time to reach · their local time" }
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: heat.implicitHeight
            HeatGrid {
                id: heat
                anchors.fill: parent
                grid: reach.grid
                unknown: !reach.gridKnown
                nowDay: reach.clock ? reach.clock.weekday : -1
                nowHour: reach.clock ? reach.clock.hour : -1
            }
            Rectangle {
                visible: !reach.gridKnown
                anchors.centerIn: parent
                width: ghostCol.implicitWidth + GooseMetrics.px(36); height: ghostCol.implicitHeight + GooseMetrics.px(24)
                radius: GooseMetrics.px(14)
                color: Qt.rgba(0.07, 0.082, 0.09, 0.9)
                border.width: GooseMetrics.border
                border.color: P.line
                ColumnLayout {
                    id: ghostCol
                    anchors.centerIn: parent
                    spacing: GooseMetrics.px(9)
                    Text { Layout.alignment: Qt.AlignHCenter; text: "Paint when they are easy to reach"; color: P.subtle; font.family: Style.font; font.pixelSize: GooseMetrics.px(13) }
                    AddChip { Layout.alignment: Qt.AlignHCenter; objectName: "add_best_time"; label: "Paint the week"; iconName: "pencil"; hot: true; solid: true; onClicked: reach.fieldRequested("best_time", "") }
                }
            }
            MouseArea { anchors.fill: parent; enabled: reach.gridKnown; cursorShape: Qt.PointingHandCursor; onClicked: reach.fieldRequested("best_time", "") }
        }
        RowLayout {
            visible: reach.gridKnown
            Layout.fillWidth: true
            Layout.topMargin: GooseMetrics.px(4)
            spacing: GooseMetrics.px(12)
            Repeater {
                model: [{label: "Best", color: "#F2803A"}, {label: "Good", color: "#F2803A", alpha: 0.62}, {label: "Ok", color: "#F2803A", alpha: 0.30}, {label: "Avoid", color: "#F2889B", alpha: 0.25}]
                delegate: Row {
                    required property var modelData
                    spacing: GooseMetrics.px(5)
                    Rectangle { anchors.verticalCenter: parent.verticalCenter; width: GooseMetrics.px(14); height: GooseMetrics.px(10); radius: 3; color: modelData.alpha ? P.rgba(modelData.color, modelData.alpha) : modelData.color }
                    Text { anchors.verticalCenter: parent.verticalCenter; text: modelData.label; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
                }
            }
            Row {
                visible: reach.clock !== null
                spacing: GooseMetrics.px(5)
                Rectangle { anchors.verticalCenter: parent.verticalCenter; width: GooseMetrics.px(14); height: GooseMetrics.px(10); radius: 3; color: "transparent"; border.width: 1.5; border.color: "#FFFFFF" }
                Text { anchors.verticalCenter: parent.verticalCenter; text: reach.clock ? "Now · " + reach.clock.name + " " + reach.clock.text : ""; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
            }
            Item { Layout.fillWidth: true }
        }
    }
}
