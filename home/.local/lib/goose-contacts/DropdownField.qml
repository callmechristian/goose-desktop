pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "GooseStyle.js" as Style

// A small dropdown in the tool look: the current choice on a sunken button, the options in a menu card. `options` is
// [{key, label}]; picking one emits picked(key). Used for the relation kind and the social network.
Item {
    id: drop
    property var options: []
    property string current: ""
    property real popupWidth: GooseMetrics.px(180)
    signal picked(string key)
    implicitWidth: GooseMetrics.px(112)
    implicitHeight: GooseMetrics.px(38)
    function bump(delta): void {
        let item = drop.parent;
        while (item && item.popupCount === undefined) item = item.parent;
        if (item) item.popupCount += delta;
    }
    readonly property string currentLabel: {
        for (const option of options) if (option.key === current) return option.label;
        return current.length ? current.charAt(0).toUpperCase() + current.slice(1) : "Choose";
    }

    AbstractButton {
        id: button
        objectName: "dropdownButton"
        anchors.fill: parent
        hoverEnabled: true
        Accessible.name: drop.currentLabel + ". Activate to change."
        onClicked: menu.visible ? menu.close() : menu.open()
        background: Rectangle {
            radius: GooseMetrics.controlRadius
            color: button.down ? Qt.rgba(0.851, 0.545, 0.373, 0.28) : button.hovered ? Qt.rgba(0.851, 0.545, 0.373, 0.2) : Qt.rgba(0.851, 0.545, 0.373, 0.14)
            border.width: GooseMetrics.border
            border.color: button.visualFocus || menu.visible ? Style.text : Qt.rgba(0.851, 0.545, 0.373, 0.3)
        }
        contentItem: RowLayout {
            spacing: GooseMetrics.px(4)
            Text {
                Layout.fillWidth: true
                Layout.leftMargin: GooseMetrics.px(10)
                text: drop.currentLabel
                color: Style.focus
                font.family: Style.mono
                font.pixelSize: GooseMetrics.px(10.5)
                font.weight: Font.DemiBold
                font.capitalization: Font.AllUppercase
                font.letterSpacing: 0.6
                elide: Text.ElideRight
            }
            GooseIcon { Layout.rightMargin: GooseMetrics.px(8); name: "chevron-down"; size: GooseMetrics.px(13); stroke: 2.2; color: Style.focus }
        }
    }
    Popup {
        id: menu
        parent: button
        y: button.height + GooseMetrics.px(4)
        width: drop.popupWidth
        padding: GooseMetrics.px(6)
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        onOpened: drop.bump(1)
        onClosed: drop.bump(-1)
        background: Rectangle {
            radius: GooseMetrics.px(12)
            color: Style.overlay
            border.width: GooseMetrics.border
            border.color: Qt.rgba(0.933, 0.918, 0.894, 0.2)
        }
        contentItem: Column {
            spacing: GooseMetrics.px(2)
            Repeater {
                model: drop.options
                delegate: AbstractButton {
                    id: item
                    required property var modelData
                    width: menu.width - 2 * menu.padding
                    height: GooseMetrics.px(32)
                    hoverEnabled: true
                    onClicked: { drop.picked(item.modelData.key); menu.close(); }
                    background: Rectangle {
                        radius: GooseMetrics.px(8)
                        color: item.hovered ? Qt.rgba(0.933, 0.918, 0.894, 0.08) : "transparent"
                    }
                    contentItem: RowLayout {
                        Text {
                            Layout.fillWidth: true
                            Layout.leftMargin: GooseMetrics.px(10)
                            text: item.modelData.label
                            color: item.modelData.key === drop.current ? Style.focus : Style.text
                            font.family: Style.font
                            font.pixelSize: GooseMetrics.px(13.5)
                            font.weight: item.modelData.key === drop.current ? Font.Bold : Font.Medium
                        }
                        GooseIcon { visible: item.modelData.key === drop.current; Layout.rightMargin: GooseMetrics.px(8); name: "check"; size: GooseMetrics.px(13); stroke: 2.4; color: Style.focus }
                    }
                }
            }
        }
    }
}
