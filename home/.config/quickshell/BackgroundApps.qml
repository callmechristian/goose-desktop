pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import "goose-style"
import "BackgroundApps.js" as Apps

// The dock's slot for apps that run in the background (Steam without a window, Docker's engine),
// at the end of the left island, after the workspaces. A small cluster of their icons: up to three, from
// four on two and "+N". It looks like a PanelButton and holds the same states, but its icons are
// small and it shows no window marks, so it never reads as a running app. A click opens the
// popover above it (BackgroundAppsPanel), centred on the slot unless that would hang the card past the island's left
// edge, as it would from this far into the island: then its left edge lines up with the island's; the slot hides while nothing runs in the background, but
// not under its own open card (which then says so for a moment): the island must not shrink under it.
Item {
    id: slot
    property var model: null                    // BackgroundAppsModel
    property bool panelVisible: true
    property real islandX: 0                    // where the island sits: the open card follows the slot when it moves
    readonly property var apps: model ? model.apps : []
    readonly property bool shown: apps.length > 0 || popup.visible
    readonly property bool popupVisible: popup.visible
    // The icons the slot shows: the apps, or, while the open card says nothing runs any more, the last ones it had.
    property var iconApps: []
    Binding {
        target: slot
        property: "iconApps"
        value: slot.apps
        when: slot.apps.length > 0
        restoreMode: Binding.RestoreNone
    }
    readonly property var cluster: Apps.cluster(iconApps)
    readonly property int sidePadding: Theme.s2
    // An app with a tray menu has a longer "..." menu, which opens over the card and may reach
    // above it: its window is that tall (transparent above the card, which sits at the bottom).
    readonly property bool hasTrayMenus: model !== null && Object.keys(model.menus).some(key => model.menus[key].length > 0)
    readonly property real menuRoom: Math.min(GooseMetrics.px(560), (popup.screen ? popup.screen.height : GooseMetrics.px(900)) - GooseMetrics.px(200))
    implicitWidth: button.implicitWidth
    implicitHeight: button.implicitHeight
    visible: shown
    onPanelVisibleChanged: if (!panelVisible) closePopover(false)
    // A popup's anchor does not follow its item: the slot moves as workspaces come and go, so the open card is told.
    onXChanged: follow()
    onWidthChanged: follow()
    onIslandXChanged: follow()
    // How far right the card moves from being centred on the slot, so that it starts no further left than the
    // island does (0 when it fits). The dock sits at the left of its window, so the slot's x there is its x on the screen.
    property real cardShift: 0
    function measure(): void {
        const centre = button.mapToItem(null, 0, 0).x + button.width / 2;
        cardShift = Math.max(0, islandX - (centre - panel.width / 2));
    }
    function follow(): void {
        measure();
        // Quickshell's qmltypes do not expose PopupAnchor's type, so qmllint cannot see updateAnchor().
        // qmllint disable unresolved-type
        if (popup.visible) popup.anchor.updateAnchor();
        // qmllint enable unresolved-type
    }

    function openPopover(): void {
        if (popup.visible) frame.enter();
        else popup.visible = true;
    }
    // Animated closes fade out; hiding with the dock is immediate.
    function closePopover(animated): void {
        if (!popup.visible) return;
        if (animated) frame.leave();
        else popup.visible = false;
    }
    function togglePopover(): void {
        if (popup.visible && !frame.leaving) closePopover(true);
        else openPopover();
    }

    PanelButton {
        id: button
        objectName: "backgroundAppsButton"
        anchors.fill: parent
        showIndicator: false
        held: popup.visible && !frame.leaving
        hint: Apps.slotHint(slot.iconApps)
        implicitWidth: Math.max(Theme.controlLg, Math.ceil(strip.implicitWidth) + 2 * slot.sidePadding)
        onClicked: if (slot.panelVisible) slot.togglePopover()
        contentItem: Item {
            implicitWidth: strip.implicitWidth
            implicitHeight: Theme.controlLg
            Row {
                id: strip
                objectName: "backgroundAppsStrip"
                anchors.centerIn: parent
                spacing: Theme.space(1)
                // Icons press in a little, as on every dock button.
                scale: button.pressActive ? 0.92 : 1
                Behavior on scale {
                    enabled: Theme.motion
                    NumberAnimation { duration: Theme.durFast; easing.type: Theme.easeStandard }
                }
                Repeater {
                    model: slot.cluster.icons
                    AppIcon {
                        required property var modelData
                        anchors.verticalCenter: strip.verticalCenter
                        size: Theme.iconSm
                        appId: Apps.appId(modelData)
                        iconName: modelData.icon
                        fallback: "box"
                        fallbackColor: button.foreground
                    }
                }
                Text {
                    anchors.verticalCenter: strip.verticalCenter
                    visible: slot.cluster.more > 0
                    text: "+" + slot.cluster.more
                    textFormat: Text.PlainText
                    color: button.foreground
                    font.family: Theme.font
                    font.pixelSize: button.labelSize
                    font.weight: button.labelWeight
                    font.features: { "tnum": 1 }
                }
            }
        }
    }

    PopupWindow {
        id: popup
        visible: false
        grabFocus: true
        // Centred over the slot; the card's bottom sits s2 above the island.
        anchor.item: button
        anchor.rect.x: button.width / 2 + slot.cardShift
        anchor.rect.y: frame.bottomRoom - Theme.s3
        anchor.rect.width: 1
        anchor.rect.height: 1
        // Quickshell's qmltypes leave PopupAnchor's flags untyped, so qmllint cannot check these three.
        // qmllint disable missing-type
        anchor.edges: Edges.Top | Edges.Left
        anchor.gravity: Edges.Top
        anchor.adjustment: PopupAdjustment.SlideX | PopupAdjustment.FlipY
        // qmllint enable missing-type
        implicitWidth: frame.implicitWidth
        // The card's own height, not the frame's: the frame's implicit size reads where the card is, and the
        // card sits at the bottom of this window, so this window's height would depend on itself.
        implicitHeight: Math.max(panel.height + frame.topRoom + frame.bottomRoom, slot.hasTrayMenus ? slot.menuRoom : 0)
        color: "transparent"
        // Input only where the card rests, never following the entrance transform; while a "..."
        // menu is open, the whole window (a click beside the menu then closes it, not the desktop's).
        mask: Region { item: panel.menuOpen ? frame : frame.restItem }
        onVisibleChanged: {
            if (visible) {
                slot.measure();
                if (slot.model) slot.model.refresh();
                frame.enter();
                Qt.callLater(() => panel.forceActiveFocus());
            } else if (slot.model) {
                slot.model.clearErrors();
            }
        }
        // Enter: a fade, a 6px rise and 0.98 -> 1 over durBase; leave: a fade over durFast.
        GoosePopoverFrame {
            id: frame
            anchors.fill: parent
            onLeaveFinished: popup.visible = false
            BackgroundAppsPanel {
                id: panel
                x: frame.sideRoom
                y: popup.implicitHeight - frame.bottomRoom - height
                feed: slot.model
                shown: popup.visible
                screenWidth: popup.screen ? popup.screen.width : GooseMetrics.px(1280)
                onWidthChanged: slot.follow()
                onCloseRequested: animated => slot.closePopover(animated)
            }
        }
    }
}
