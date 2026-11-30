pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import "GooseStyle.js" as Style

// The Person / Business segmented control: a sunken track with an even inner padding and a raised pill
// that floats inside it with the same gap on every side; segments have equal horizontal padding.
Rectangle {
    id: toggle
    property string kind: "person"
    property bool showKey: false          // the B key cap on the Business segment
    property string objectPrefix: "kind_"
    property string objectSuffix: ""
    property string personLabel: "Person"
    property string businessLabel: "Business"
    signal picked(string kind)

    readonly property int pad: GooseMetrics.px(4)
    readonly property int segmentHeight: GooseMetrics.px(32)
    implicitWidth: row.implicitWidth + 2 * pad
    implicitHeight: segmentHeight + 2 * pad
    radius: GooseMetrics.px(11)
    color: "#0E1012"
    border.width: GooseMetrics.border
    border.color: Qt.rgba(0.933, 0.918, 0.894, 0.13)

    Row {
        id: row
        x: toggle.pad
        y: toggle.pad
        spacing: GooseMetrics.px(2)
        Repeater {
            model: [{kind: "person", label: toggle.personLabel}, {kind: "business", label: toggle.businessLabel}]
            delegate: AbstractButton {
                id: button
                required property var modelData
                readonly property bool on: toggle.kind === modelData.kind
                objectName: toggle.objectPrefix + modelData.kind + toggle.objectSuffix
                implicitHeight: toggle.segmentHeight
                implicitWidth: content.implicitWidth + 2 * GooseMetrics.px(14)
                hoverEnabled: true
                Accessible.name: modelData.label
                onClicked: toggle.picked(modelData.kind)
                background: Rectangle {
                    radius: GooseMetrics.px(7)
                    color: button.on ? "#262A2E" : button.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.05) : "transparent"
                    border.width: button.on ? GooseMetrics.border : 0
                    border.color: Qt.rgba(0.933, 0.918, 0.894, 0.13)
                }
                contentItem: Item {
                    Row {
                        id: content
                        anchors.centerIn: parent
                        spacing: GooseMetrics.px(6)
                        BuildingIcon { visible: button.modelData.kind === "business"; anchors.verticalCenter: parent.verticalCenter; size: GooseMetrics.px(15); stroke: 1.9; color: button.on ? Style.text : Style.muted }
                        GooseIcon { visible: button.modelData.kind !== "business"; anchors.verticalCenter: parent.verticalCenter; name: "user-round"; size: GooseMetrics.px(15); stroke: 1.9; color: button.on ? Style.text : Style.muted }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: button.modelData.label
                            color: button.on ? Style.text : Style.muted
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.px(13.5)
                            font.weight: Font.DemiBold
                        }
                        KeyCap { visible: toggle.showKey && button.modelData.kind === "business"; anchors.verticalCenter: parent.verticalCenter; label: "B"; implicitHeight: GooseMetrics.px(18) }
                    }
                }
            }
        }
    }
}
