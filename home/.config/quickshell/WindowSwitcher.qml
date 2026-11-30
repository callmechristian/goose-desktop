pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "goose-style"
import "WindowGroups.js" as WindowGroups
import "SteamApps.js" as Steam
import "Minimized.js" as Minimized

// Alt+Tab: windows in recently used order as large app tiles, the selected one
// outlined in Ember with its full title underneath. An app with several windows
// labels each tile with its window title; a window on another workspace carries
// a workspace badge. Minimized windows come last, their icon fainter and a
// minimize badge in the other corner; choosing one restores it. The compositor
// owns the selection (desktop-switcher.lua); this shows it, and the mouse reaches
// it through the compositor: a click on a tile, real pointer movement over one, and
// the card's place are told to desktop_switcher (hyprctl eval), whose clicks outside
// the card still cancel and whose wheel over the card cycles. Keyboard input stays
// with the compositor.
PanelWindow {
    id: switcher
    property var addresses: []
    property string selectedAddress: ""
    // How the compositor is told (a test swaps this), and what was told: every command is announced
    // before it runs.
    property var controlCommand: ["hyprctl", "eval"]
    signal control(string code)
    property var queue: []
    property bool committed: false
    readonly property var rows: addresses.map(address => Minimized.switcherRow(address,
        Hyprland.toplevels.values.find(w => Minimized.sameAddress(w.address, address)) || null))
    // The focused workspace (windows elsewhere carry their workspace number) and
    // the room the switcher may take.
    property int currentWorkspace: Hyprland.focusedWorkspace ? Hyprland.focusedWorkspace.id : 0
    property real availableWidth: (screen ? screen.width : GooseMetrics.px(1280)) - 2 * GooseMetrics.gap
    property real availableHeight: (screen ? screen.height : GooseMetrics.px(900)) - 2 * GooseMetrics.gap
    implicitWidth: card.implicitWidth
    implicitHeight: card.implicitHeight
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    exclusiveZone: 0
    // Only the card takes the pointer; the shadow around it and the rest of the screen stay click-through.
    mask: Region { item: card.panelItem }
    WlrLayershell.namespace: "goose-window-switcher"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    // One command at a time, in order. Only the newest hover and the newest card report wait; a click
    // clears everything before it, and once a window is chosen nothing follows it.
    function luaCall(method, address, extra): string {
        if (!/^0x[0-9a-fA-F]+$/.test(address)) return "";
        return "desktop_switcher:" + method + '("' + address + '"' + extra + ")";
    }
    function send(kind, code): void {
        if (code === "" || (committed && kind !== "click")) return;
        if (kind === "click") {
            committed = true;
            queue = [];
        }
        queue = queue.filter(item => item.kind !== kind).concat([{kind: kind, code: code}]);
        pump();
    }
    function pump(): void {
        if (runner.running || queue.length === 0) return;
        const item = queue[0];
        queue = queue.slice(1);
        control(item.code);
        runner.command = controlCommand.concat([item.code]);
        runner.running = true;
    }
    function choose(address): void { send("click", luaCall("select", address, ", true")); }
    function hoverOver(address): void { send("hover", luaCall("hover", address, "")); }
    // The card's panel in the surface's own coordinates, so the compositor can tell a click on it from one in
    // its shadow or beyond. Told again if it moves while the switcher is up.
    function reportCard(): void {
        const panel = card.panelItem;
        if (!visible || panel.width <= 0 || panel.height <= 0) return;
        send("card", "desktop_switcher:card(" + [panel.x, panel.y, panel.width, panel.height].map(Math.round).join(", ") + ")");
    }
    onVisibleChanged: {
        committed = false;
        queue = [];
        card.pointerAt = Qt.point(-1, -1);
        if (visible) reportCard();
    }
    Connections {
        target: card.panelItem
        function onXChanged() { switcher.reportCard(); }
        function onYChanged() { switcher.reportCard(); }
        function onWidthChanged() { switcher.reportCard(); }
        function onHeightChanged() { switcher.reportCard(); }
    }
    Process {
        id: runner
        onRunningChanged: if (!running) switcher.pump()
    }

    Card {
        id: card
        anchors.fill: parent
        onChosen: address => switcher.choose(address)
        onHovered: address => switcher.hoverOver(address)
        rows: switcher.rows
        selectedAddress: switcher.selectedAddress
        currentWorkspace: switcher.currentWorkspace
        maxWidth: switcher.availableWidth
        maxHeight: switcher.availableHeight
    }

    // The switcher's panel, sized to its tiles (up to six across, three rows
    // visible; it scrolls to keep the selection in view) and wide enough for the
    // selected window's title. implicit size includes room for the shadow.
    component Card: Item {
        id: tiles
        property var rows: []
        property string selectedAddress: ""
        property int currentWorkspace: 0
        property real maxWidth: GooseMetrics.px(1280)
        property real maxHeight: GooseMetrics.px(900)
        readonly property Item panelItem: panel
        // Where the pointer last was, in window coordinates: a tile is picked by hover only when the pointer
        // itself moved, not when the tiles scroll under it (the same rule as the launcher's list).
        property point pointerAt: Qt.point(-1, -1)
        signal chosen(string address)
        signal hovered(string address)
        function pointerMoved(item, x, y): bool {
            const at = item.mapToItem(null, x, y);
            const moved = (pointerAt.x >= 0 || pointerAt.y >= 0)
                && (Math.abs(at.x - pointerAt.x) >= 1 || Math.abs(at.y - pointerAt.y) >= 1);
            pointerAt = at;
            return moved;
        }
        readonly property int pad: Theme.s4
        readonly property int gap: Theme.s2
        readonly property int tileWidth: GooseMetrics.px(116)
        readonly property int tileHeight: GooseMetrics.px(108)
        readonly property int margin: Math.ceil(shadow.reachSide)
        readonly property int columns: Math.max(1, Math.min(rows.length, 6,
            Math.floor((maxWidth - 2 * margin - 2 * pad + gap) / (tileWidth + gap))))
        readonly property int rowCount: Math.max(1, Math.ceil(rows.length / columns))
        readonly property int visibleRows: Math.max(1, Math.min(rowCount, 3,
            Math.floor((maxHeight - 2 * margin - 2 * pad - captionBox.height) / (tileHeight + gap))))
        readonly property int selectedIndex: rows.findIndex(row => row.address === selectedAddress)
        readonly property var selectedRow: selectedIndex >= 0 ? rows[selectedIndex] : null
        // Windows per app: an app shown more than once names each tile by its title.
        readonly property var appCount: {
            const counts = {};
            for (const row of rows) counts[row.app] = (counts[row.app] || 0) + 1;
            return counts;
        }
        readonly property real gridWidth: columns * tileWidth + (columns - 1) * gap
        // Wide enough for the longest caption of the session (up to 720), so the
        // panel keeps one width while the selection moves.
        readonly property real captionWidth: {
            let widest = 0;
            for (const row of rows)
                widest = Math.max(widest, captionMetrics.advanceWidth(captionText(row)) + captionMetrics.advanceWidth(placeText(row)));
            return Math.ceil(widest);
        }
        readonly property real panelWidth: Math.min(maxWidth - 2 * margin,
            Math.max(gridWidth + 2 * pad, Math.min(captionWidth, GooseMetrics.px(720)) + 2 * pad, GooseMetrics.px(440)))
        readonly property real panelHeight: visibleRows * tileHeight + (visibleRows - 1) * gap + gap + captionBox.height + 2 * pad
        implicitWidth: panelWidth + 2 * margin
        implicitHeight: panelHeight + Math.ceil(shadow.reachTop) + Math.ceil(shadow.reachBottom)

        function appName(app): string {
            if (!app) return "Window";
            return Steam.appName(DesktopEntries.applications.values, app, id => DesktopEntries.heuristicLookup(id))
                || WindowGroups.fallbackName(app);
        }
        function elsewhere(row): bool {
            return row.workspace > 0 && currentWorkspace > 0 && row.workspace !== currentWorkspace;
        }
        function tileLabel(row): string {
            return (appCount[row.app] || 0) > 1 && row.title ? row.title : appName(row.app);
        }
        function captionText(row): string {
            return row ? (row.title || appName(row.app)) : "";
        }
        // What the caption adds to the title: the workspace when it is another one (for a
        // minimized window, the one it goes back to), and that the window is minimized.
        function placeText(row): string {
            if (!row) return "";
            return (elsewhere(row) ? " · Workspace " + row.workspace : "") + (row.minimized ? " · Minimized" : "");
        }
        FontMetrics {
            id: captionMetrics
            font.family: Theme.font
            font.pixelSize: Theme.fontBody
        }
        function ensureSelection(): void {
            const view = flick.height;
            if (selectedIndex < 0 || view <= 0) return;
            const top = Math.floor(selectedIndex / columns) * (tileHeight + gap);
            let y = flick.contentY;
            if (top < y) y = top;
            else if (top + tileHeight > y + view) y = top + tileHeight - view;
            flick.contentY = Math.max(0, Math.min(y, flick.contentHeight - view));
        }
        onColumnsChanged: ensureSelection()
        onSelectedIndexChanged: ensureSelection()

        Item {
            id: panel
            x: tiles.margin
            y: Math.ceil(shadow.reachTop)
            width: tiles.panelWidth
            height: tiles.panelHeight
            GooseShadow {
                id: shadow
                anchors.fill: parent
                radius: Theme.radiusXl
                level: 2
            }
            Rectangle {
                anchors.fill: parent
                radius: Theme.radiusXl
                color: Theme.overlay
                // The hairline over the opaque fill, as kit panels draw it.
                Rectangle {
                    anchors.fill: parent
                    radius: parent.radius
                    color: "transparent"
                    border.width: Theme.hairline
                    border.color: Theme.line
                }
            }
            Flickable {
                id: flick
                x: Math.round((parent.width - width) / 2)
                y: tiles.pad
                width: tiles.gridWidth
                height: tiles.visibleRows * tiles.tileHeight + (tiles.visibleRows - 1) * tiles.gap
                contentHeight: grid.height
                interactive: false
                clip: true
                onHeightChanged: tiles.ensureSelection()
                onContentHeightChanged: tiles.ensureSelection()
                Grid {
                    id: grid
                    columns: tiles.columns
                    spacing: tiles.gap
                    Repeater {
                        model: tiles.rows
                        Rectangle {
                            id: tile
                            required property var modelData
                            readonly property bool selected: modelData.address === tiles.selectedAddress
                            width: tiles.tileWidth
                            height: tiles.tileHeight
                            radius: Theme.radiusLg
                            color: selected ? Theme.hoverTint : Theme.clear
                            border.width: selected ? Theme.focusWidth : 0
                            border.color: Theme.accentLine
                            Accessible.role: Accessible.ListItem
                            Accessible.name: modelData.title + (modelData.minimized ? ", minimized" : "")
                            Accessible.selected: selected
                            AppIcon {
                                anchors.horizontalCenter: parent.horizontalCenter
                                y: Theme.s5
                                size: GooseMetrics.px(40)
                                appId: tile.modelData.app
                                fallbackColor: tile.selected ? Theme.text : tile.modelData.minimized ? Theme.textSubtle : Theme.textMuted
                            }
                            Text {
                                x: Theme.s2
                                width: parent.width - 2 * Theme.s2
                                anchors.bottom: parent.bottom
                                anchors.bottomMargin: Theme.s3
                                text: tiles.tileLabel(tile.modelData)
                                textFormat: Text.PlainText
                                horizontalAlignment: Text.AlignHCenter
                                elide: Text.ElideRight
                                color: tile.selected ? Theme.text : Theme.textMuted
                                font.family: Theme.font
                                font.pixelSize: Theme.fontSmall
                                font.weight: tile.selected ? Theme.weightMedium : Theme.weightRegular
                            }
                            // Windows on another workspace carry its number beside a
                            // workspace glyph, so it never reads as a count.
                            GooseBadge {
                                visible: tiles.elsewhere(tile.modelData)
                                anchors { top: parent.top; right: parent.right; margins: Theme.s2 }
                                size: "sm"
                                iconName: "layers"
                                text: String(tile.modelData.workspace)
                                Accessible.name: "Workspace " + tile.modelData.workspace
                            }
                            // A minimized window: the minimize glyph, in the corner the workspace
                            // badge leaves free.
                            GooseBadge {
                                visible: tile.modelData.minimized === true
                                anchors { top: parent.top; left: parent.left; margins: Theme.s2 }
                                size: "sm"
                                iconName: "minimize-2"
                                Accessible.name: "Minimized"
                            }
                            // A click takes this window; hover (real movement only) moves the selection here.
                            MouseArea {
                                id: pointer
                                objectName: "switcherTile"
                                anchors.fill: parent
                                hoverEnabled: true
                                acceptedButtons: Qt.LeftButton
                                cursorShape: Qt.PointingHandCursor
                                onPositionChanged: mouse => {
                                    if (tiles.pointerMoved(pointer, mouse.x, mouse.y) && !tile.selected)
                                        tiles.hovered(tile.modelData.address);
                                }
                                onClicked: tiles.chosen(tile.modelData.address)
                            }
                        }
                    }
                }
            }
            // More rows than fit: a quiet scroll indicator beside the tiles.
            GooseScrollBar {
                orientation: Qt.Vertical
                x: flick.x + flick.width + Math.round((parent.width - flick.x - flick.width - width) / 2)
                y: flick.y
                height: flick.height
                size: flick.visibleArea.heightRatio
                position: flick.visibleArea.yPosition
                policy: tiles.rowCount > tiles.visibleRows ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                interactive: false
            }
            // The selected window's full title, and its workspace when that is elsewhere
            // or that it is minimized.
            Item {
                id: captionBox
                x: tiles.pad
                width: parent.width - 2 * tiles.pad
                height: Theme.s6
                anchors.bottom: parent.bottom
                anchors.bottomMargin: tiles.pad
                Row {
                    anchors.centerIn: parent
                    Text {
                        id: captionTitle
                        width: Math.min(implicitWidth, captionBox.width - (captionPlace.visible ? captionPlace.implicitWidth : 0))
                        text: tiles.captionText(tiles.selectedRow)
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: Theme.text
                        font.family: Theme.font
                        font.pixelSize: Theme.fontBody
                    }
                    Text {
                        id: captionPlace
                        visible: text.length > 0
                        text: tiles.placeText(tiles.selectedRow)
                        textFormat: Text.PlainText
                        color: Theme.textMuted
                        font.family: Theme.font
                        font.pixelSize: Theme.fontBody
                    }
                }
            }
        }
    }
}
