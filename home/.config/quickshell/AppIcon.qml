import QtQuick
import Quickshell
import "goose-style"
import "LucideIcons.js" as Icons
import "GooseIconData.js" as IconData
import "SteamApps.js" as Steam

// An application's monochrome glyph: the desktop entry's icon (or the app id,
// then its categories) resolved to the pinned Lucide/Arcticons set and tinted.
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
        const entry = Steam.appEntry(DesktopEntries.applications.values, appId, id => DesktopEntries.heuristicLookup(id));
        // Without a desktop entry the id itself may name an icon ("bird", "battery-low").
        return Icons.resolve(iconName || (entry ? Steam.iconFor(entry) : appId), appId,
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
