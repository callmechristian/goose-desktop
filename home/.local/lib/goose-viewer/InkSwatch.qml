pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import "style"

// A round ink swatch of the Edit toolbar: the colour as a disc, the chosen one with a 2px light outline offset 2px.
// A 36px hit target with the key as chips in its tooltip, like the toolbar's buttons.
Button {
    id: swatch

    property string ink: "ember"            // a Theme.ink() name
    property string label: ""
    property string keys: ""
    property bool selected: false
    property bool tipShown: tipLoader.active

    implicitWidth: GooseMetrics.px(36)
    implicitHeight: GooseMetrics.px(36)
    padding: 0
    hoverEnabled: true
    focusPolicy: Qt.TabFocus
    Accessible.name: keys.length > 0 ? label + " ink (" + keys + ")" : label + " ink"
    Accessible.checked: selected

    contentItem: Item {}
    background: Item {
        Rectangle {
            anchors.centerIn: parent
            width: GooseMetrics.px(24) + (swatch.hovered ? GooseMetrics.px(2) : 0)
            height: width
            radius: width / 2
            color: Theme.ink(swatch.ink)
            border.width: Theme.hairline
            border.color: Theme.lineInverse
        }
        Rectangle {
            anchors.centerIn: parent
            visible: swatch.selected
            width: GooseMetrics.px(24) + 2 * GooseMetrics.px(2) + 2 * Theme.focusWidth
            height: width
            radius: width / 2
            color: Theme.clear
            border.width: Theme.focusWidth
            border.color: Theme.text
        }
    }

    GooseFocusRing {
        target: swatch
        radius: swatch.width / 2
        shown: swatch.visualFocus
    }

    Loader {
        id: tipLoader
        active: swatch.label.length > 0 && swatch.hovered && !swatch.pressed
        sourceComponent: KeyTip {
            parent: swatch
            text: swatch.label
            keys: swatch.keys
            visible: true
        }
    }
}
