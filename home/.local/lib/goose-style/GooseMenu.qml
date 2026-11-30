import QtQuick
import QtQuick.Controls

// Context / overflow menu: Theme.overlay panel, radiusLg, hairline edge and a
// soft shadow. Fill it with GooseMenuItem (32px rows) and GooseMenuSeparator.
Menu {
    id: menu
    popupType: Popup.Item
    implicitWidth: GooseMetrics.px(232)
    padding: Theme.space(1.5)
    margins: GooseMetrics.windowPadding
    font.family: Theme.font
    font.pixelSize: Theme.fontBody
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    transformOrigin: Item.Top

    enter: Transition {
        NumberAnimation { property: "opacity"; from: 0; to: 1; duration: Theme.durFast; easing.type: Theme.easeStandard }
        NumberAnimation { property: "scale"; from: 0.97; to: 1; duration: Theme.durBase; easing.type: Theme.easeStandard }
    }
    // Menus close at once: a fading menu would linger over the action just chosen (and
    // Escape must dismiss it immediately).
    exit: null

    // The background reaches past the panel by the shadow's extent (see GoosePopup).
    leftInset: -Math.ceil(dropShadow.reachSide)
    rightInset: -Math.ceil(dropShadow.reachSide)
    topInset: -Math.ceil(dropShadow.reachTop)
    bottomInset: -Math.ceil(dropShadow.reachBottom)

    background: Item {
        GooseShadow {
            id: dropShadow
            anchors.fill: panel
            radius: Theme.radiusLg
            level: 2
        }
        Rectangle {
            id: panel
            anchors.fill: parent
            anchors.leftMargin: -menu.leftInset
            anchors.rightMargin: -menu.rightInset
            anchors.topMargin: -menu.topInset
            anchors.bottomMargin: -menu.bottomInset
            radius: Theme.radiusLg
            color: Theme.overlay
            // Hairline over the fill: the same edge over any window behind the menu.
            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                color: "transparent"
                border.width: Theme.hairline
                border.color: Theme.line
            }
        }
    }
}
