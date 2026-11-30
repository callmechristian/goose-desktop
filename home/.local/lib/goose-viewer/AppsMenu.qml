pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import "style"

// The apps that can open the photo (`helper apps`: Swayimg included): one row each. Used on its own
// by the toolbar's "Open in" button and as the "Open in" submenu of ActionsMenu.
GooseMenu {
    id: appList

    property var apps: []                   // [{id, name, icon}]
    property bool appsKnown: false          // the helper has answered

    signal openWith(string desktopId)

    title: "Open in"
    implicitWidth: GooseMetrics.px(240)

    // Shown while there is nothing to list: the wait, or an empty answer.
    GooseMenuItem {
        text: appList.appsKnown ? "No apps found" : "Loading apps"
        iconName: ""
        note: true
        visible: appList.apps.length === 0
    }
    Instantiator {
        model: appList.apps
        delegate: GooseMenuItem {
            required property var modelData
            text: modelData.name
            iconName: modelData.icon || "app-window"
            onTriggered: appList.openWith(modelData.id)
        }
        onObjectAdded: (index, object) => appList.insertItem(index + 1, object)
        onObjectRemoved: (index, object) => appList.removeItem(object)
    }
}
