pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "Tier.js" as Tier
import "ListLogic.js" as ListLogic

// The filter menu of the main list: Tier, Source, Has and Last contact as toggles. It stays open while you pick, so
// several filters go in one visit; the pane owns the selection and this only reports clicks.
Popup {
    id: menu
    property var tiers: []
    property string kind: "person"
    property var tierSel: []
    property var sourceSel: []
    property var hasSel: []
    property string lastSel: ""
    property int activeCount: 0
    signal tierToggled(string slug)
    signal sourceToggled(string key)
    signal hasToggled(string key)
    signal lastPicked(string key)
    signal clearRequested()

    popupType: Popup.Item
    width: Math.min(GooseMetrics.px(372), (parent ? parent.width : GooseMetrics.px(372)) - 2 * GooseMetrics.px(12))
    padding: GooseMetrics.px(14)
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    transformOrigin: Item.TopRight
    enter: Transition {
        NumberAnimation { property: "opacity"; from: 0; to: 1; duration: Theme.durFast; easing.type: Theme.easeStandard }
    }
    exit: null

    background: Item {
        GooseShadow { anchors.fill: panel; radius: Theme.radiusLg; level: 2 }
        Rectangle {
            id: panel
            anchors.fill: parent
            radius: Theme.radiusLg
            color: Theme.overlay
            border.width: Theme.hairline
            border.color: Theme.lineStrong
        }
    }

    component Toggle: AbstractButton {
        id: toggle
        property bool on: false
        property color dot: "transparent"
        property bool dashed: false
        implicitHeight: GooseMetrics.px(30)
        implicitWidth: toggleRow.implicitWidth + 2 * GooseMetrics.px(12)
        hoverEnabled: true
        Accessible.name: text
        Accessible.checked: on
        background: Rectangle {
            radius: height / 2
            color: toggle.on ? Qt.rgba(0.851, 0.545, 0.373, toggle.hovered ? 0.26 : 0.18) : toggle.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.08) : Qt.rgba(0.933, 0.918, 0.894, 0.04)
            border.width: GooseMetrics.border
            border.color: toggle.visualFocus ? Style.text : toggle.on ? Qt.rgba(0.851, 0.545, 0.373, 0.6) : Qt.rgba(0.933, 0.918, 0.894, 0.13)
        }
        contentItem: Row {
            id: toggleRow
            spacing: GooseMetrics.px(7)
            Rectangle {
                visible: toggle.dot.a > 0 || toggle.dashed
                anchors.verticalCenter: parent.verticalCenter
                width: GooseMetrics.px(9)
                height: width
                radius: width / 2
                color: toggle.dashed ? "transparent" : toggle.dot
                border.width: toggle.dashed ? GooseMetrics.border : 0
                border.color: Style.subtle
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: toggle.text
                color: toggle.on ? Style.focus : Style.text
                font.family: Style.font
                font.pixelSize: GooseMetrics.px(13)
                font.weight: toggle.on ? Font.DemiBold : Font.Medium
            }
            GooseIcon {
                visible: toggle.on
                anchors.verticalCenter: parent.verticalCenter
                name: "check"
                size: GooseMetrics.px(13)
                stroke: 2.4
                color: Style.focus
            }
        }
    }
    component Heading: RowLayout {
        id: heading
        property string title: ""
        property string note: ""
        Layout.fillWidth: true
        Layout.topMargin: GooseMetrics.px(4)
        spacing: GooseMetrics.px(8)
        MonoLabel { text: heading.title }
        Text {
            Layout.fillWidth: true
            visible: text.length > 0
            text: heading.note
            color: Style.subtle
            font.family: Style.font
            font.pixelSize: GooseMetrics.fontCaption
            elide: Text.ElideRight
        }
        Item { Layout.fillWidth: true; visible: heading.note.length === 0 }
    }

    contentItem: ColumnLayout {
        spacing: GooseMetrics.px(8)
        Heading { title: "Tier"; note: "any of these"; visible: menu.kind !== "business" }
        Flow {
            objectName: "filterTiers"
            visible: menu.kind !== "business"
            Layout.fillWidth: true
            spacing: GooseMetrics.px(6)
            Repeater {
                model: Tier.list(menu.tiers)
                delegate: Toggle {
                    id: tierToggle
                    required property var modelData
                    required property int index
                    objectName: "ft_tier_" + modelData.slug
                    text: modelData.name
                    dot: Tier.colorAt(menu.tiers, index)
                    on: menu.tierSel.indexOf(modelData.slug) >= 0
                    onClicked: menu.tierToggled(modelData.slug)
                }
            }
            Toggle {
                objectName: "ft_tier_~none"
                text: "No tier"
                dashed: true
                on: menu.tierSel.indexOf("~none") >= 0
                onClicked: menu.tierToggled("~none")
            }
        }
        Heading { title: "Source"; note: "any of these" }
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(6)
            Repeater {
                model: ListLogic.SOURCES
                delegate: Toggle {
                    required property var modelData
                    objectName: "ft_source_" + modelData.key
                    text: modelData.label
                    on: menu.sourceSel.indexOf(modelData.key) >= 0
                    onClicked: menu.sourceToggled(modelData.key)
                }
            }
        }
        Heading { title: "Has"; note: "all of these" }
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(6)
            Repeater {
                model: ListLogic.HAS
                delegate: Toggle {
                    required property var modelData
                    objectName: "ft_has_" + modelData.key
                    text: modelData.label
                    on: menu.hasSel.indexOf(modelData.key) >= 0
                    onClicked: menu.hasToggled(modelData.key)
                }
            }
        }
        Heading { title: "Last contact" }
        Flow {
            Layout.fillWidth: true
            spacing: GooseMetrics.px(6)
            Repeater {
                model: ListLogic.LAST
                delegate: Toggle {
                    required property var modelData
                    objectName: "ft_last_" + modelData.key
                    text: modelData.label
                    on: menu.lastSel === modelData.key
                    onClicked: menu.lastPicked(modelData.key)
                }
            }
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: GooseMetrics.px(6)
            spacing: GooseMetrics.px(8)
            ContactButton {
                objectName: "ft_clear"
                text: "Clear all"
                enabled: menu.activeCount > 0
                onClicked: menu.clearRequested()
            }
            Item { Layout.fillWidth: true }
            ContactButton {
                objectName: "ft_done"
                text: "Done"
                primary: true
                onClicked: menu.close()
            }
        }
    }
}
