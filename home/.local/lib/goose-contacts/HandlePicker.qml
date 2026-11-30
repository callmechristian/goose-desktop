pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P
import "ProfileLogic.js" as Profile
import "PersonLogic.js" as Person

// A messenger or social handle (CONTACTS-HUB.md 11.3): a grid of brand-glyph tiles (a dot marks the networks already known),
// a handle or link field with the network's glyph in it, and Save. The saved handles are listed above, each editable in place.
ColumnLayout {
    id: picker
    property var field: ({})
    property var value: null
    property var schema: ({vocab: {}})
    property string startNetwork: ""
    signal edited(var next)
    readonly property var list: Person.listOf(value)
    readonly property var networks: Profile.optionsOf(schema, Profile.paramOf(field, "network"))
    property string network: startNetwork.length ? startNetwork : (networks.length ? networks[0].key : "other")
    readonly property var entry: Person.entryOf(schema, Profile.paramOf(field, "network").options, network)
    spacing: GooseMetrics.px(10)
    objectName: "handlePicker"

    onStartNetworkChanged: if (startNetwork.length) network = startNetwork

    function known(key) { return list.some(item => item.network === key); }
    function save() {
        const text = handle.text.trim();
        if (!text.length) return;
        edited(list.concat([{value: text, network: network}]));
        handle.text = "";
    }

    Repeater {
        model: picker.list
        delegate: RowLayout {
            id: saved
            required property var modelData
            required property int index
            Layout.fillWidth: true
            spacing: GooseMetrics.px(8)
            objectName: "handle_" + index
            Rectangle {
                Layout.preferredWidth: GooseMetrics.px(38); Layout.preferredHeight: GooseMetrics.px(38); radius: GooseMetrics.px(10); color: P.control
                PIcon { anchors.centerIn: parent; name: Person.entryOf(picker.schema, Profile.paramOf(picker.field, "network").options, saved.modelData.network).icon || saved.modelData.network; size: GooseMetrics.px(19); stroke: 1.7; color: P.accentText }
            }
            SunkenField {
                Layout.fillWidth: true
                text: saved.modelData.value
                maximumLength: 300
                // In place, like TypedValueList: re-emitting would rebuild the rows and steal the focus on every key.
                onTextEdited: picker.list[saved.index].value = text
            }
            ContactButton { iconName: "x"; implicitWidth: GooseMetrics.px(36); implicitHeight: GooseMetrics.px(38); Accessible.name: "Remove this handle"; onClicked: picker.edited(picker.list.filter((item, at) => at !== saved.index)) }
        }
    }
    Text { text: "Network · dot = already known"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 1.1; font.capitalization: Font.AllUppercase }
    Flow {
        Layout.fillWidth: true
        spacing: GooseMetrics.px(8)
        objectName: "networkGrid"
        Repeater {
            model: picker.networks
            delegate: Rectangle {
                id: tile
                required property var modelData
                readonly property bool on: picker.network === modelData.key
                width: GooseMetrics.px(46); height: GooseMetrics.px(44); radius: GooseMetrics.px(11)
                color: on ? P.accentSoft : tileArea.containsMouse ? P.controlHover : P.control
                border.width: on ? 1.5 : GooseMetrics.border
                border.color: on ? P.accent : P.line
                objectName: "network_" + modelData.key
                PIcon { anchors.centerIn: parent; name: tile.modelData.icon || tile.modelData.key; size: GooseMetrics.px(20); stroke: 1.7; color: tile.on ? P.accentText : P.muted }
                Rectangle { visible: picker.known(tile.modelData.key); width: GooseMetrics.px(6); height: width; radius: width / 2; color: P.text; anchors { top: parent.top; right: parent.right; margins: GooseMetrics.px(5) } }
                MouseArea { id: tileArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: picker.network = tile.modelData.key; ToolTip.visible: containsMouse; ToolTip.text: tile.modelData.label }
            }
        }
    }
    Rectangle {
        Layout.fillWidth: true
        implicitHeight: GooseMetrics.px(46)
        radius: GooseMetrics.controlRadius
        color: "#0E1012"
        border.width: GooseMetrics.border
        border.color: handle.activeFocus ? Style.accent : P.lineStrong
        RowLayout {
            anchors { fill: parent; leftMargin: GooseMetrics.px(12); rightMargin: GooseMetrics.px(12) }
            spacing: GooseMetrics.px(8)
            PIcon { name: picker.entry.icon || picker.network; size: GooseMetrics.px(20); stroke: 1.7; color: P.accentText }
            PIcon { name: "link"; size: GooseMetrics.px(13); stroke: 1.8; color: P.subtle }
            TextInput {
                id: handle
                objectName: "handleInput"
                Layout.fillWidth: true
                color: P.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(15)
                font.weight: Font.Medium
                selectByMouse: true
                clip: true
                maximumLength: 300
                onAccepted: picker.save()
                Text { visible: handle.text.length === 0 && !handle.activeFocus; anchors.verticalCenter: parent.verticalCenter; text: picker.field.placeholder || "handle or link"; color: P.subtle; font: handle.font }
            }
            Text { text: "or paste link"; color: P.subtle; font.family: Style.mono; font.pixelSize: GooseMetrics.px(9.5); font.letterSpacing: 0.8; font.capitalization: Font.AllUppercase }
        }
    }
    ContactButton { objectName: "saveHandle"; Layout.fillWidth: true; text: "Save handle"; iconName: "check"; primary: true; implicitHeight: GooseMetrics.px(42); enabled: handle.text.trim().length > 0; onClicked: picker.save() }
}
