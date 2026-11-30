pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "CaptureLogic.js" as Capture
import "PersonLogic.js" as Person

// The chip cards of a quick capture (CONTACTS-HUB.md 11.3, capture.png): per suggestion an icon tile, the value, a quiet second
// word ("dog", "Romania"), a kicker (field, add or set, category, "+1 known") and the buttons x and a ring-plus that becomes a
// check once it is accepted. A place chip shows the resolved form ("Cluj-Napoca 🇷🇴 Romania") and a tap opens the place picker;
// every other chip is accepted by a tap on its body. The log entry chip carries the entry-type picker.
// `states` maps a chip id to "accepted" | "busy"; dismissed chips are left out by the owner.
Item {
    id: list
    property var chips: []
    property var states: ({})
    property var schema: ({sections: [], vocab: {}})
    property bool locked: false           // an accept is in flight: no second tap
    signal acceptRequested(string id)
    signal dismissRequested(string id)
    signal placeRequested(string id)
    signal typeRequested(string id, string type)
    implicitHeight: stack.height
    objectName: "captureChips"

    function colorOf(chip) {
        const section = (schema.sections || []).find(entry => entry.key === chip.section);
        return section ? section.color : "#9AADB8";
    }
    function isPlace(chip) { return !!chip.resolved && chip.kind === "country"; }
    function word(chip) {
        // "Lives in" and "From" are the country field's two roles; the same for Visited and Wish list.
        if (chip.kind === "country" && chip.value && chip.value.role) {
            const key = chip.field === "travel" ? "travel_roles" : "country_roles";
            const entry = Person.entryOf(schema, key, chip.value.role);
            if (entry && entry.label) return entry.label;
        }
        return chip.field_label;
    }
    function kicker(chip) {
        const parts = [word(chip), chip.field === "log" ? "log entry" : chip.op];
        if (chip.previous && chip.previous.length) parts.push("was " + chip.previous.join(", "));
        if (chip.field === "log") parts.push(chip.entry_date_label);
        if (chip.origin && chip.origin.label) parts.push("from " + chip.origin.label);
        return parts.join(" · ");
    }

    Column {
      id: stack
      width: list.width
      spacing: GooseMetrics.px(10)
    Repeater {
        model: list.chips
        delegate: Rectangle {
            id: card
            required property var modelData
            required property int index
            readonly property var chip: modelData
            readonly property string state_: list.states[chip.id] || ""
            readonly property bool done: state_ === "accepted"
            readonly property bool busy: state_ === "busy"
            readonly property bool log: chip.field === "log"
            readonly property bool place: list.isPlace(chip)
            readonly property color tone: list.colorOf(chip)
            readonly property int number: Capture.numberOf(list.chips, chip.id)
            width: list.width
            implicitHeight: body.implicitHeight
            height: implicitHeight
            radius: GooseMetrics.px(16)
            color: done ? P.rgba(tone, 0.15) : log ? P.rgba(tone, 0.06) : P.rgba("#FFFFFF", 0.02)
            border.width: GooseMetrics.px(1.5)
            border.color: done ? tone : P.rgba(tone, 0.6)
            objectName: "captureChip_" + chip.id
            opacity: busy ? 0.6 : 1
            Behavior on color { ColorAnimation { duration: 140 } }

            // the dashed edge of a chip not decided yet
            DashedRect {
                anchors.fill: parent
                visible: !card.done
                radius: card.radius
                dash: P.rgba(card.tone, 0.65)
                strokeWidth: GooseMetrics.px(1.5)
                Rectangle { anchors.fill: parent; radius: card.radius; color: "#121517"; z: -1 }
            }
            MouseArea {
                anchors.fill: parent
                enabled: !card.done && !card.busy && !list.locked
                cursorShape: Qt.PointingHandCursor
                objectName: "captureBody_" + card.chip.id
                onClicked: card.place ? list.placeRequested(card.chip.id) : card.log ? undefined : list.acceptRequested(card.chip.id)
            }
            ColumnLayout {
                id: body
                anchors { left: parent.left; right: parent.right; top: parent.top }
                spacing: 0
                RowLayout {
                    Layout.fillWidth: true
                    Layout.minimumHeight: GooseMetrics.px(card.log ? 62 : 76)
                    Layout.topMargin: GooseMetrics.px(4)
                    Layout.bottomMargin: GooseMetrics.px(4)
                    Layout.leftMargin: GooseMetrics.px(card.log ? 12 : 12)
                    Layout.rightMargin: GooseMetrics.px(14)
                    spacing: GooseMetrics.px(14)
                    Rectangle {
                        Layout.preferredWidth: GooseMetrics.px(card.log ? 38 : 50)
                        Layout.preferredHeight: GooseMetrics.px(card.log ? 38 : 50)
                        radius: card.log ? width / 2 : GooseMetrics.px(14)
                        color: card.log ? "transparent" : Qt.rgba(0, 0, 0, 0.28)
                        border.width: card.log ? GooseMetrics.px(1.5) : 0
                        border.color: card.tone
                        Text {
                            visible: !card.log && card.chip.emoji.length > 0
                            anchors.centerIn: parent
                            text: card.chip.emoji
                            font.family: "Noto Color Emoji"
                            font.pixelSize: GooseMetrics.px(27)
                        }
                        PIcon {
                            visible: card.log || card.chip.emoji.length === 0
                            anchors.centerIn: parent
                            name: card.place && !card.chip.emoji.length ? "map-pin" : card.log ? "notebook-pen" : card.chip.icon
                            size: GooseMetrics.px(card.log ? 17 : 25)
                            stroke: 1.9
                            color: card.tone
                        }
                        Rectangle {          // the number the span carries in the text above
                            visible: card.number > 0
                            x: -GooseMetrics.px(4); y: -GooseMetrics.px(4)
                            width: GooseMetrics.px(16); height: GooseMetrics.px(16); radius: GooseMetrics.px(5)
                            color: card.tone
                            Text { anchors.centerIn: parent; text: card.number; color: "#14100c"; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10); font.weight: Font.Bold }
                        }
                    }
                    ColumnLayout {
                        id: info
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        spacing: GooseMetrics.px(4)
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: GooseMetrics.px(8)
                            Text {
                                Layout.fillWidth: card.log
                                Layout.maximumWidth: card.log ? -1 : Math.max(GooseMetrics.px(120), info.width - GooseMetrics.px(110))
                                text: card.chip.label
                                color: P.text
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.px(card.log ? 15.5 : 19)
                                font.weight: card.log ? Font.DemiBold : Font.Bold
                                font.letterSpacing: -0.3
                                elide: Text.ElideRight
                                wrapMode: card.log ? Text.WordWrap : Text.NoWrap
                                maximumLineCount: card.log ? 2 : 1
                                objectName: "captureLabel_" + card.chip.id
                            }
                            Text {
                                visible: !card.log && card.place
                                text: card.chip.resolved ? card.chip.resolved.flag : ""
                                font.family: "Noto Color Emoji"; font.pixelSize: GooseMetrics.px(15)
                            }
                            Text {
                                visible: !card.log && card.chip.sub.length > 0
                                Layout.fillWidth: true
                                text: card.chip.sub
                                color: P.muted
                                font.family: Style.font; font.pixelSize: GooseMetrics.px(14)
                                elide: Text.ElideRight
                                objectName: "captureSub_" + card.chip.id
                            }
                            PIcon { visible: card.place && !card.done; name: "pencil"; size: GooseMetrics.px(12); stroke: 2.1; color: P.subtle }
                        }
                        Flow {
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            spacing: GooseMetrics.px(7)
                            Text {
                                text: list.kicker(card.chip)
                                height: GooseMetrics.px(18)
                                verticalAlignment: Text.AlignVCenter
                                color: card.tone
                                font.family: Style.mono; font.pixelSize: GooseMetrics.px(10.5); font.weight: Font.DemiBold
                                font.letterSpacing: 0.9; font.capitalization: Font.AllUppercase
                                objectName: "captureKicker_" + card.chip.id
                            }
                            Rectangle {
                                visible: !card.log
                                implicitWidth: sectionText.implicitWidth + GooseMetrics.px(14); implicitHeight: GooseMetrics.px(18); radius: GooseMetrics.px(5)
                                color: P.rgba(card.tone, 0.16)
                                Text { id: sectionText; anchors.centerIn: parent; text: card.chip.section_label; color: card.tone; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.DemiBold; font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
                            }
                            Rectangle {
                                visible: card.chip.gain > 0
                                implicitWidth: gainText.implicitWidth + GooseMetrics.px(14); implicitHeight: GooseMetrics.px(18); radius: GooseMetrics.px(5)
                                color: P.rgba("#FFFFFF", 0.07)
                                Text { id: gainText; anchors.centerIn: parent; text: "+" + card.chip.gain + " known"; color: P.muted; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.DemiBold; font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
                            }
                            Rectangle {
                                visible: card.chip.field !== "log" && !card.chip.confident
                                implicitWidth: maybe.implicitWidth + GooseMetrics.px(14); implicitHeight: GooseMetrics.px(18); radius: GooseMetrics.px(5)
                                color: P.rgba("#E9C75F", 0.14)
                                Text { id: maybe; anchors.centerIn: parent; text: "not sure"; color: "#E9C75F"; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.weight: Font.DemiBold; font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
                            }
                        }
                    }
                    Rectangle {
                        visible: !card.done
                        Layout.preferredWidth: GooseMetrics.px(30); Layout.preferredHeight: GooseMetrics.px(30)
                        radius: GooseMetrics.px(9)
                        color: noArea.containsMouse ? P.rgba("#FFFFFF", 0.12) : P.rgba("#FFFFFF", 0.05)
                        objectName: "captureDismiss_" + card.chip.id
                        PIcon { anchors.centerIn: parent; name: "x"; size: GooseMetrics.px(15); stroke: 2.2; color: P.subtle }
                        MouseArea { id: noArea; anchors.fill: parent; hoverEnabled: true; enabled: !card.busy && !list.locked; cursorShape: Qt.PointingHandCursor; onClicked: list.dismissRequested(card.chip.id) }
                    }
                    Rectangle {
                        Layout.preferredWidth: GooseMetrics.px(42); Layout.preferredHeight: GooseMetrics.px(42)
                        radius: width / 2
                        color: card.done ? card.tone : goArea.containsMouse ? P.rgba(card.tone, 0.18) : "transparent"
                        border.width: GooseMetrics.px(1.5)
                        border.color: card.done ? card.tone : P.rgba(card.tone, 0.55)
                        objectName: "captureAccept_" + card.chip.id
                        PIcon { anchors.centerIn: parent; name: card.done ? "check" : "plus"; size: GooseMetrics.px(card.done ? 22 : 20); stroke: card.done ? 3 : 2.4; color: card.done ? "#14100c" : card.tone }
                        MouseArea { id: goArea; anchors.fill: parent; hoverEnabled: true; enabled: !card.done && !card.busy && !list.locked; cursorShape: Qt.PointingHandCursor; onClicked: list.acceptRequested(card.chip.id) }
                    }
                }
                // the entry-type picker of the log chip
                Flow {
                    visible: card.log
                    Layout.fillWidth: true
                    Layout.leftMargin: GooseMetrics.px(12)
                    Layout.rightMargin: GooseMetrics.px(12)
                    Layout.bottomMargin: GooseMetrics.px(12)
                    spacing: GooseMetrics.px(6)
                    Repeater {
                        model: Person.vocabList(list.schema, "log_types")
                        delegate: Rectangle {
                            id: kind
                            required property var modelData
                            readonly property bool on: card.chip.entry_type === modelData.key
                            height: GooseMetrics.px(28)
                            width: kindRow.implicitWidth + GooseMetrics.px(20)
                            radius: GooseMetrics.px(9)
                            color: on ? P.rgba(card.tone, 0.18) : P.control
                            border.width: GooseMetrics.border
                            border.color: on ? card.tone : "transparent"
                            objectName: "captureType_" + card.chip.id + "_" + modelData.key
                            Row {
                                id: kindRow
                                anchors.centerIn: parent
                                spacing: GooseMetrics.px(6)
                                PIcon { anchors.verticalCenter: parent.verticalCenter; name: kind.modelData.icon || "circle-dot"; size: GooseMetrics.px(13); stroke: 2; color: kind.on ? "#C6D3DA" : P.muted }
                                Text { anchors.verticalCenter: parent.verticalCenter; text: kind.modelData.label; color: kind.on ? "#C6D3DA" : P.muted; font.family: Style.mono; font.pixelSize: GooseMetrics.px(10.5); font.weight: Font.DemiBold; font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
                            }
                            MouseArea { anchors.fill: parent; enabled: !card.done && !card.busy; cursorShape: Qt.PointingHandCursor; onClicked: list.typeRequested(card.chip.id, kind.modelData.key) }
                        }
                    }
                }
            }
        }
    }
    }
}
