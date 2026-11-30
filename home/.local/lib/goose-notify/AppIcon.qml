import QtQuick
import Quickshell
import "style"
import "style/LucideIcons.js" as Icons
import "style/GooseIconData.js" as IconData

// The shell's AppIcon (home/.config/quickshell/AppIcon.qml, which lives outside the kit) with the
// kit imported by path: an application's monochrome glyph, the desktop entry's icon (or the app
// id, then its categories) resolved to the pinned Lucide/Arcticons set and tinted.
Item {
    id: root
    property string appId: ""
    property string iconName: ""
    property string fallback: "app-window"
    property color fallbackColor: Theme.text
    property real size: Theme.iconXl
    property real stroke: Theme.iconStroke
    implicitWidth: size
    implicitHeight: size

    property int entryRevision: 0
    Connections {
        target: DesktopEntries
        function onApplicationsChanged() { root.entryRevision++; }
    }
    readonly property string resolvedName: {
        const revision = entryRevision;
        const entry = appId ? DesktopEntries.heuristicLookup(appId) : null;
        // Without a desktop entry the id itself may name an icon ("bird", "battery-low").
        return Icons.resolve(iconName || (entry ? entry.icon : appId), appId,
                             entry ? entry.categories : [], fallback);
    }
    readonly property string resolvedSource: IconData.source(resolvedName, fallbackColor, stroke)
    GooseIcon {
        anchors.fill: parent
        name: root.resolvedName
        color: root.fallbackColor
        stroke: root.stroke
        size: root.size
    }
}
