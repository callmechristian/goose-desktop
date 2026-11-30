import QtQuick
import QtQuick.Controls
import "Logic.js" as Logic
import "style"

// Send to: three rows, Messenger conversation, Your phone, New email (Details.dc.html and Grid.dc.html). Used on its own by
// the toolbar's Send to button and the grid's Send selected button, and as the "Send to" submenu of ActionsMenu. It only
// raises choose(kind); Viewer.qml's act() does the rest (an Edit screen never reaches it).
// A row that can't work right now stays in the menu, dimmed, with the reason beside it (a menu row has no tooltip: the
// reason is its secondary text), and stays a live row: choosing it says the whole reason in a toast, as the
// disabled Crop and Mark up do. `targets` is the helper's send-targets answer, null until it has answered (nothing is
// blocked then); a phone that is connected shows its name beside "Your phone".
GooseMenu {
    id: sendMenu

    property var targets: null
    readonly property var rows: Logic.sendRows(targets)

    signal choose(string kind)

    title: "Send to"
    implicitWidth: GooseMetrics.px(280)

    GooseMenuItem {
        text: sendMenu.rows[0].text
        iconName: sendMenu.rows[0].icon
        shortcutText: sendMenu.rows[0].note
        opacity: sendMenu.rows[0].reason.length > 0 ? Theme.disabledOpacity : 1
        Accessible.name: text + (sendMenu.rows[0].reason.length > 0 ? " (unavailable: " + sendMenu.rows[0].reason + ")" : "")
        onTriggered: sendMenu.choose("gaggle")
    }
    GooseMenuItem {
        text: sendMenu.rows[1].text
        iconName: sendMenu.rows[1].icon
        shortcutText: sendMenu.rows[1].note
        opacity: sendMenu.rows[1].reason.length > 0 ? Theme.disabledOpacity : 1
        Accessible.name: text + (sendMenu.rows[1].reason.length > 0 ? " (unavailable: " + sendMenu.rows[1].reason + ")" : "")
        onTriggered: sendMenu.choose("phone")
    }
    GooseMenuItem {
        text: sendMenu.rows[2].text
        iconName: sendMenu.rows[2].icon
        shortcutText: sendMenu.rows[2].note
        opacity: sendMenu.rows[2].reason.length > 0 ? Theme.disabledOpacity : 1
        Accessible.name: text + (sendMenu.rows[2].reason.length > 0 ? " (unavailable: " + sendMenu.rows[2].reason + ")" : "")
        onTriggered: sendMenu.choose("email")
    }
}
