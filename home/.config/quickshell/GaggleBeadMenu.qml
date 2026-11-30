pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "goose-style"

// The card of a Messenger bubble's right-click menu (GaggleBeads puts it in its PopupWindow), kept apart from the window so a fixture can
// render it. The rows are GaggleBeadMenuRows. Keyboard: Up and Down move the light, Enter acts on the lit row, Escape closes the menu
// (the popup takes the keyboard while it is open, as the "+N" list's does).
FocusScope {
    id: menu
    required property var strip             // GaggleBeads: the actions and what it knows (the bubbles, the core)
    property var item: null                 // the bubble the menu is for (GaggleBeads.normalizeItem)
    property bool reachable: true
    property int count: 1                   // how many bubbles there are in all
    property real screenWidth: GooseMetrics.px(1280)
    readonly property int menuWidth: GooseMetrics.px(256)
    readonly property alias rows: list
    readonly property alias card: card
    signal closeRequested(bool animated)

    width: card.width
    height: card.height
    focus: true
    Keys.onEscapePressed: menu.closeRequested(true)
    Keys.onUpPressed: list.move(-1)
    Keys.onDownPressed: list.move(1)
    Keys.onReturnPressed: list.activate()
    Keys.onEnterPressed: list.activate()

    GooseCard {
        id: card
        objectName: "beadMenuCard"
        Accessible.name: menu.item !== null ? menu.item.name : "Bubble menu"
        width: Math.min(menu.menuWidth, menu.screenWidth - 2 * GooseMetrics.gap)
        height: implicitHeight
        fill: Theme.overlay
        elevation: 2
        padding: Theme.space(1.5)
        spacing: 0
        GaggleBeadMenuRows {
            id: list
            Layout.fillWidth: true
            strip: menu.strip
            item: menu.item
            reachable: menu.reachable
            count: menu.count
            onCloseRequested: animated => menu.closeRequested(animated)
        }
    }
}
