pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "ContactText.js" as Words
import "ProfileLogic.js" as Profile
import "Tier.js" as Tier

// One field of the profile view, generated from its registry entry (profile_schema.json): the label, then the value drawn by
// the renderer of the field's TYPE, or a muted "Unknown" with an inline Add that opens the editor at that field. Derived values
// (age, local time, first contact) sit under it in a lighter style with their source, and pending suggestions are chips with
// Accept and Dismiss. There is no per-field code here: a new field in the registry shows up with its type's renderer.
Item {
    id: row
    property var field: ({})
    property var contact: null
    property var tiers: []
    property var schema: ({sections: [], fields: [], vocab: {}})
    property bool showUnknown: true
    property real hereOffset: -new Date().getTimezoneOffset() / 60
    signal addRequested(string key)
    signal contactRequested(string uid)
    signal decided(var items)

    readonly property var value: Profile.valueOf(contact, field)
    readonly property bool filled: Profile.isFilled(contact, field)
    readonly property var suggestions: Profile.suggestionsFor(contact, field.key)
    readonly property var derivedLines: Profile.derivedFor(contact, field, hereOffset)
    readonly property var profile: contact && contact.profile ? contact.profile : ({})
    readonly property bool shown: filled || showUnknown || suggestions.length > 0
    objectName: "profileRow_" + field.key
    visible: shown
    Layout.fillWidth: true
    implicitHeight: shown ? body.implicitHeight + 2 * GooseMetrics.px(9) : 0

    Rectangle {
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: GooseMetrics.border
        color: Qt.rgba(0.933, 0.918, 0.894, 0.075)
    }
    RowLayout {
        id: body
        anchors { left: parent.left; right: parent.right; top: parent.top; topMargin: GooseMetrics.px(9) }
        spacing: GooseMetrics.px(10)
        Text {
            objectName: "profileLabel"
            Layout.preferredWidth: GooseMetrics.px(92)
            Layout.alignment: Qt.AlignTop
            Layout.topMargin: GooseMetrics.px(2)
            text: row.field.label || ""
            color: Style.muted
            font.family: Style.font
            font.pixelSize: GooseMetrics.px(12.5)
            font.weight: Font.Medium
            wrapMode: Text.WordWrap
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(5)
            Loader {
                id: valueLoader
                Layout.fillWidth: true
                Layout.preferredHeight: item ? item.implicitHeight : 0
                sourceComponent: row.filled ? row.rendererFor(row.field.type) : unknownView
            }
            Repeater {
                model: row.derivedLines
                delegate: RowLayout {
                    id: derived
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(6)
                    GooseIcon { name: "sparkles"; size: GooseMetrics.px(11); stroke: 2; color: Style.subtle; Layout.alignment: Qt.AlignVCenter }
                    Text {
                        objectName: "derivedLine"
                        Layout.fillWidth: true
                        text: derived.modelData.text + (derived.modelData.source ? "  ·  " + derived.modelData.source : "")
                        color: Style.quiet
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(12.5)
                        font.italic: true
                        wrapMode: Text.WordWrap
                    }
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: GooseMetrics.px(5)
                Repeater {
                    model: row.suggestions
                    delegate: Rectangle {
                        id: suggestion
                        required property var modelData
                        objectName: "suggestion_" + modelData.id
                        Layout.fillWidth: true
                        implicitHeight: sRow.implicitHeight + 2 * GooseMetrics.px(6)
                        radius: GooseMetrics.px(16)
                        color: Qt.rgba(0.851, 0.545, 0.373, 0.10)
                        border.width: GooseMetrics.border
                        border.color: Qt.rgba(0.851, 0.545, 0.373, suggestion.modelData.confident ? 0.6 : 0.35)
                        RowLayout {
                            id: sRow
                            anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter; leftMargin: GooseMetrics.px(12); rightMargin: GooseMetrics.px(6) }
                            spacing: GooseMetrics.px(8)
                            Text {
                                visible: suggestion.modelData.flag.length > 0
                                text: suggestion.modelData.flag
                                font.pixelSize: GooseMetrics.px(18)
                                font.family: "Noto Color Emoji"
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 0
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: GooseMetrics.px(7)
                                    Text {
                                        text: "Suggested"
                                        color: Style.focus
                                        font.family: Style.mono
                                        font.pixelSize: GooseMetrics.px(9.5)
                                        font.weight: Font.DemiBold
                                        font.capitalization: Font.AllUppercase
                                        font.letterSpacing: 0.5
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: suggestion.modelData.label
                                        color: Style.text
                                        font.family: Style.font
                                        font.pixelSize: GooseMetrics.px(13.5)
                                        font.weight: Font.DemiBold
                                        elide: Text.ElideRight
                                    }
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: suggestion.modelData.source_label
                                    color: Style.subtle
                                    font.family: Style.font
                                    font.pixelSize: GooseMetrics.px(11.5)
                                    wrapMode: Text.WordWrap
                                    maximumLineCount: 2
                                    elide: Text.ElideRight
                                }
                            }
                            Rectangle {
                                objectName: "accept_" + suggestion.modelData.id
                                width: GooseMetrics.px(26); height: width; radius: width / 2
                                color: acceptArea.containsMouse ? Style.accent : Qt.rgba(0.851, 0.545, 0.373, 0.25)
                                GooseIcon { anchors.centerIn: parent; name: "check"; size: GooseMetrics.px(14); stroke: 2.6; color: acceptArea.containsMouse ? "#1A0F08" : Style.focus }
                                MouseArea { id: acceptArea; anchors.fill: parent; hoverEnabled: true; onClicked: row.decided([{id: suggestion.modelData.id, accept: true}]) }
                                Accessible.name: "Accept " + suggestion.modelData.label
                            }
                            Rectangle {
                                objectName: "dismiss_" + suggestion.modelData.id
                                width: GooseMetrics.px(26); height: width; radius: width / 2
                                color: dismissArea.containsMouse ? Qt.rgba(0.933, 0.918, 0.894, 0.18) : Qt.rgba(0.933, 0.918, 0.894, 0.07)
                                GooseIcon { anchors.centerIn: parent; name: "x"; size: GooseMetrics.px(13); stroke: 2.4; color: Style.muted }
                                MouseArea { id: dismissArea; anchors.fill: parent; hoverEnabled: true; onClicked: row.decided([{id: suggestion.modelData.id, dismiss: true}]) }
                                Accessible.name: "Dismiss " + suggestion.modelData.label
                            }
                        }
                    }
                }
            }
        }
    }

    function rendererFor(type) {
        switch (type) {
        case "country": return countryView;
        case "level-list": return languageView;
        case "chips": return chipsView;
        case "handle-list": return handleView;
        case "relation": return relationView;
        case "tier": return tierView;
        case "typedlist": return typedView;
        case "address": return addressView;
        case "facts": return factsView;
        case "multiline": return noteView;
        case "date": return dateView;
        default: return textView;
        }
    }

    component PlainText: TextEdit {
        readOnly: true
        selectByMouse: true
        color: Style.text
        font.family: Style.font
        font.pixelSize: GooseMetrics.px(14.5)
        wrapMode: TextEdit.WordWrap
    }
    component Badge: Rectangle {
        id: badge
        property string label: ""
        implicitWidth: badgeText.implicitWidth + 2 * GooseMetrics.px(7)
        implicitHeight: badgeText.implicitHeight + 2 * GooseMetrics.px(2)
        radius: GooseMetrics.px(4)
        color: Qt.rgba(0.851, 0.545, 0.373, 0.14)
        Text {
            id: badgeText
            anchors.centerIn: parent
            text: badge.label
            color: Style.focus
            font.family: Style.mono
            font.pixelSize: GooseMetrics.px(10)
            font.weight: Font.DemiBold
            font.capitalization: Font.AllUppercase
        }
    }

    Component {
        id: unknownView
        RowLayout {
            spacing: GooseMetrics.px(8)
            Text {
                objectName: "unknownText"
                Layout.fillWidth: true
                text: row.showUnknown ? "Unknown" : ""
                color: Style.subtle
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(14)
                font.italic: true
            }
            AbstractButton {
                id: add
                objectName: "add_" + row.field.key
                visible: row.showUnknown
                hoverEnabled: true
                implicitHeight: GooseMetrics.px(26)
                implicitWidth: addRow.implicitWidth + 2 * GooseMetrics.px(9)
                Accessible.name: "Add " + (row.field.label || "").toLowerCase()
                onClicked: row.addRequested(row.field.key)
                background: Rectangle {
                    radius: height / 2
                    color: add.hovered ? Qt.rgba(0.851, 0.545, 0.373, 0.2) : Qt.rgba(0.851, 0.545, 0.373, 0.1)
                    border.width: GooseMetrics.border
                    border.color: add.visualFocus ? Style.text : Qt.rgba(0.851, 0.545, 0.373, 0.35)
                }
                contentItem: Row {
                    id: addRow
                    spacing: GooseMetrics.px(4)
                    GooseIcon { anchors.verticalCenter: parent.verticalCenter; name: "plus"; size: GooseMetrics.px(12); stroke: 2.4; color: Style.focus }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Add"
                        color: Style.focus
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(12.5)
                        font.weight: Font.DemiBold
                    }
                }
            }
        }
    }
    Component {
        id: textView
        PlainText { width: valueLoader.width; text: String(row.value) }
    }
    Component {
        id: dateView
        PlainText { width: valueLoader.width; text: Profile.dateLabel(row.value) }
    }
    Component {
        id: noteView
        PlainText { width: valueLoader.width; text: Words.splitNote(row.contact ? row.contact.note : "").body }
    }
    Component {
        id: countryView
        Flow {
            width: valueLoader.width
            spacing: GooseMetrics.px(6)
            Repeater {
                model: row.profile.countries || []
                delegate: ChipPill {
                    required property var modelData
                    flag: modelData.flag
                    label: modelData.name
                    badge: modelData.role === "origin" ? "from" : "lives in"
                }
            }
        }
    }
    Component {
        id: languageView
        Flow {
            width: valueLoader.width
            spacing: GooseMetrics.px(6)
            Repeater {
                model: row.profile.languages || []
                delegate: ChipPill {
                    required property var modelData
                    label: modelData.name
                    dots: Profile.levelDots(modelData.level)
                }
            }
        }
    }
    Component {
        id: chipsView
        Flow {
            width: valueLoader.width
            spacing: GooseMetrics.px(6)
            Repeater {
                model: row.value
                delegate: ChipPill {
                    required property string modelData
                    label: modelData
                }
            }
        }
    }
    Component {
        id: handleView
        ColumnLayout {
            width: valueLoader.width
            spacing: GooseMetrics.px(4)
            Repeater {
                model: row.value
                delegate: RowLayout {
                    id: handle
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(8)
                    Badge { label: Profile.optionLabel(Profile.optionsOf(row.schema, Profile.paramOf(row.field, "network")), handle.modelData.network) }
                    PlainText { Layout.fillWidth: true; text: handle.modelData.value }
                }
            }
        }
    }
    Component {
        id: relationView
        ColumnLayout {
            width: valueLoader.width
            spacing: GooseMetrics.px(4)
            Repeater {
                model: row.profile.relations || []
                delegate: Item {
                    id: relation
                    required property var modelData
                    readonly property bool linked: modelData.state === "contact" || modelData.state === "redirected" || modelData.state === "archived"
                    objectName: "relation_" + modelData.kind
                    Layout.fillWidth: true
                    implicitHeight: Math.max(GooseMetrics.px(44), relationRow.implicitHeight + GooseMetrics.px(8))
                    Rectangle {
                        anchors.fill: parent
                        radius: GooseMetrics.controlRadius
                        color: relationArea.containsMouse && relation.linked ? Qt.rgba(0.933, 0.918, 0.894, 0.06) : "transparent"
                    }
                    RowLayout {
                        id: relationRow
                        anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter; leftMargin: GooseMetrics.px(2); rightMargin: GooseMetrics.px(6) }
                        spacing: GooseMetrics.px(10)
                        ContactMark {
                            Layout.alignment: Qt.AlignVCenter
                            name: relation.modelData.state === "text" ? "" : relation.modelData.name
                            kind: relation.modelData.contact_kind || "person"
                            tier: relation.modelData.tier || ""
                            tiers: row.tiers
                            size: GooseMetrics.px(34)
                            forceDashed: !relation.linked
                            dim: !relation.linked
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0
                            Text {
                                objectName: "relationName"
                                Layout.fillWidth: true
                                text: relation.modelData.name
                                color: relation.linked ? Style.text : Style.muted
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.px(14.5)
                                font.weight: Font.DemiBold
                                font.italic: relation.modelData.state === "removed"
                                wrapMode: Text.WordWrap
                                maximumLineCount: 2
                                elide: Text.ElideRight
                            }
                            Text {
                                Layout.fillWidth: true
                                text: relation.modelData.state === "text" ? "not in your contacts" : relation.modelData.state === "removed" ? "removed from your contacts" : relation.modelData.state === "archived" ? "archived" : ""
                                visible: text.length > 0
                                color: Style.subtle
                                font.family: Style.font
                                font.pixelSize: GooseMetrics.fontCaption
                            }
                        }
                        Badge { label: relation.modelData.kind_label }
                        GooseIcon { visible: relation.linked; name: "chevron-right"; size: GooseMetrics.px(14); stroke: 2; color: Style.subtle }
                    }
                    MouseArea {
                        id: relationArea
                        anchors.fill: parent
                        hoverEnabled: true
                        enabled: relation.linked
                        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: row.contactRequested(relation.modelData.uid)
                    }
                }
            }
        }
    }
    Component {
        id: tierView
        RowLayout {
            width: valueLoader.width
            spacing: GooseMetrics.px(8)
            Rectangle { width: GooseMetrics.px(10); height: width; radius: width / 2; color: Tier.color(row.tiers, String(row.value)) }
            Text {
                text: Tier.name(row.tiers, String(row.value))
                color: Tier.color(row.tiers, String(row.value))
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(14.5)
                font.weight: Font.Bold
            }
            Text {
                text: (Tier.indexOf(row.tiers, String(row.value)) + 1) + " of " + Tier.segments(row.tiers)
                color: Style.subtle
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(12.5)
            }
            Item { Layout.fillWidth: true }
        }
    }
    Component {
        id: typedView
        ColumnLayout {
            width: valueLoader.width
            spacing: GooseMetrics.px(3)
            Repeater {
                model: row.value
                delegate: RowLayout {
                    id: typed
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(8)
                    PlainText { Layout.fillWidth: true; text: typed.modelData.value }
                    Badge { visible: typed.modelData.types.length > 0; label: typed.modelData.types.join(", ") }
                }
            }
        }
    }
    Component {
        id: addressView
        ColumnLayout {
            width: valueLoader.width
            spacing: GooseMetrics.px(3)
            Repeater {
                model: row.value
                delegate: RowLayout {
                    id: address
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(8)
                    PlainText {
                        Layout.fillWidth: true
                        text: [address.modelData.street, address.modelData.city,
                               [address.modelData.region, address.modelData.code].filter(part => part.length).join(" "),
                               address.modelData.country].filter(part => part.length).join(", ")
                    }
                    Badge { visible: address.modelData.types.length > 0; label: address.modelData.types.join(", ") }
                }
            }
        }
    }
    Component {
        id: factsView
        ColumnLayout {
            width: valueLoader.width
            spacing: GooseMetrics.px(4)
            Repeater {
                model: Words.splitNote(row.contact ? row.contact.note : "").facts
                delegate: RowLayout {
                    id: fact
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: GooseMetrics.px(8)
                    Text {
                        Layout.fillWidth: true
                        text: fact.modelData.text
                        color: Style.text
                        font.family: Style.font
                        font.pixelSize: GooseMetrics.px(14)
                        wrapMode: Text.WordWrap
                    }
                    Text {
                        visible: fact.modelData.meta.length > 0
                        text: fact.modelData.meta
                        color: Style.subtle
                        font.family: Style.mono
                        font.pixelSize: GooseMetrics.px(10.5)
                    }
                }
            }
        }
    }
}
