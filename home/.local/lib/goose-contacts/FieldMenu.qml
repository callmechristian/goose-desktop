pragma ComponentBehavior: Bound
import QtQuick
import "ProfileLogic.js" as Profile

// A small menu of fields (the "+" of a group): each row is a field, ticked when it has something in it; picking one asks
// the page to open that field's picker.
GooseMenu {
    id: menu
    property var members: []
    property var contact: null
    signal picked(string key)
    implicitWidth: GooseMetrics.px(220)
    Repeater {
        model: menu.members
        delegate: GooseMenuItem {
            required property var modelData
            text: modelData.label
            iconName: modelData.icon || (Profile.isFilled(menu.contact, modelData) ? "check" : "plus")
            onTriggered: menu.picked(modelData.key)
        }
    }
}
