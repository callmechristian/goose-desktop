import QtQuick
import QtQuick.Controls
import "Logic.js" as Logic
import "style"

// The right-click menu and the top bar's More menu (Details.dc.html): every action with its key.
// "Open in" is a submenu (AppsMenu) filled from the helper's app list.
// Crop (C) and Mark up (E) open the Edit screen; they are disabled for a picture that can't be edited.
// Send to is a submenu (SendMenu) between the copy entries and Open in, as in Details.dc.html.
GooseMenu {
    id: actions

    property alias openInMenu: openIn
    property var apps: []                   // [{id, name, icon}] from `helper apps`
    property bool appsKnown: false
    property bool controlsShown: true
    property bool editable: true            // false: this picture can't be cropped or marked up
    property var sendTargets: null          // the helper's send-targets answer (null: not known yet)
    property alias sendMenu: sendTo

    signal action(string name)
    signal openWith(string desktopId)

    implicitWidth: GooseMetrics.px(280)
    // A submenu's row is made with this delegate: GooseMenuItem, with the icon of its title.
    delegate: Component {
        GooseMenuItem {
            iconName: text === "Open in" ? "external-link" : text === "Send to" ? "send-horizontal" : ""
        }
    }

    GooseMenuItem { text: "Copy image"; iconName: "copy"; shortcutText: Logic.KEYS.copyImage; onTriggered: actions.action("copyImage") }
    GooseMenuItem { text: "Copy path"; iconName: "link"; shortcutText: Logic.KEYS.copyPath; onTriggered: actions.action("copyPath") }
    // Hints: Copy as file = text/uri-list, Copy for Files = what a folder's Paste takes.
    GooseMenuItem { text: "Copy as file"; iconName: "file"; onTriggered: actions.action("copyFile") }
    GooseMenuItem { text: "Copy for Files"; iconName: "folder"; onTriggered: actions.action("copyForFiles") }
    GooseMenuSeparator {}
    SendMenu {
        id: sendTo
        targets: actions.sendTargets
        onChoose: kind => actions.action(Logic.sendAct(kind, false))
    }
    AppsMenu {
        id: openIn
        apps: actions.apps
        appsKnown: actions.appsKnown
        onOpenWith: desktopId => actions.openWith(desktopId)
    }
    GooseMenuItem { text: "Show in folder"; iconName: "folder-open"; onTriggered: actions.action("showInFolder") }
    GooseMenuSeparator {}
    GooseMenuItem { text: "Rotate view right"; iconName: "rotate-cw"; shortcutText: Logic.KEYS.rotateRight; onTriggered: actions.action("rotateRight") }
    GooseMenuItem { text: "Rotate view left"; iconName: "rotate-ccw"; shortcutText: Logic.KEYS.rotateLeft; onTriggered: actions.action("rotateLeft") }
    GooseMenuItem { text: "Flip view"; iconName: "square-split-horizontal"; shortcutText: Logic.KEYS.flip; onTriggered: actions.action("flip") }
    GooseMenuSeparator {}
    GooseMenuItem { text: "Crop"; iconName: "square-dashed"; shortcutText: Logic.KEYS.crop; enabled: actions.editable; onTriggered: actions.action("crop") }
    GooseMenuItem { text: "Mark up"; iconName: "pencil"; shortcutText: Logic.KEYS.markup; enabled: actions.editable; onTriggered: actions.action("markup") }
    GooseMenuSeparator {}
    GooseMenuItem { text: "Rename"; iconName: "pencil"; shortcutText: Logic.KEYS.rename; onTriggered: actions.action("rename") }
    GooseMenuItem { text: "Move to Trash"; iconName: "trash"; shortcutText: Logic.KEYS.trash; destructive: true; onTriggered: actions.action("trash") }
    GooseMenuSeparator {}
    GooseMenuItem {
        text: actions.controlsShown ? "Hide controls" : "Show controls"
        iconName: actions.controlsShown ? "eye-off" : "eye"
        shortcutText: Logic.KEYS.toggleControls
        onTriggered: actions.action("toggleControls")
    }
    GooseMenuItem { text: "All keys"; iconName: "keyboard"; shortcutText: Logic.KEYS.help; onTriggered: actions.action("help") }
}
