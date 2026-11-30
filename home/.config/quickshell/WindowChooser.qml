pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import "goose-style"
import "WindowGroups.js" as WindowGroups
import "Minimized.js" as Minimized

// The dock's window chooser: a menu-style card above a dock button that lists windows (WindowRow), for
// the running apps (Taskbar) and for the minimized windows that did not fit as buttons (MinimizedWindows).
// The owner sets `anchorItem` (the item the card is placed against), `anchorButton` (the button it opens
// over; call place() after setting it, before opening), `heading` and `windows`, then opens it:
//   followX         where anchorItem sits in the dock (its island's x plus its own): a popup's anchor does
//                   not follow its item, so when this changes while the card is open the card is moved
//                   with it (and put over its button again, if the buttons moved within the item)
//   subtitle        the line under the heading; the windows' count (and how many are minimized) by default
//   focusedAddress  the focus the rows and Enter go by (the owner's snapshot: the open chooser holds the
//                   keyboard, which Hyprland can report as no focus at all)
//   chosen(window)  a row was clicked or Enter was pressed on one; the owner decides what that does
// It closes itself when its windows run out.
PopupWindow {
    id: popup
    property Item anchorItem: null
    property Item anchorButton: null
    property real followX: 0
    property real popupX: 0
    property real popupWidth: Theme.controlLg
    property string heading: "Windows"
    property var windows: []
    property string focusedAddress: ""
    property alias currentIndex: chooser.currentIndex
    readonly property var summary: Minimized.summary(windows, "", focusedAddress)
    property string subtitle: summary.count + " windows"
        + (summary.minimized > 0 ? " · " + summary.minimized + " minimized" : "")
    signal chosen(var window)

    // Over the button again, where it is now (the one the owner set last; a button the owner has torn
    // down leaves the card where it was).
    function place(): void {
        if (!anchorButton || !anchorItem)
            return;
        popupX = anchorButton.mapToItem(anchorItem, 0, 0).x;
        popupWidth = anchorButton.width;
    }
    // Enter and Escape, as the list's keys do them.
    function chooseCurrent(): void {
        if (chooser.currentIndex >= 0 && chooser.currentIndex < windows.length)
            chosen(windows[chooser.currentIndex]);
    }
    function dismiss(): void {
        visible = false;
    }
    onFollowXChanged: {
        if (!visible)
            return;
        place();
        // Quickshell's qmltypes do not expose PopupAnchor's type, so qmllint cannot see updateAnchor().
        // qmllint disable unresolved-type
        anchor.updateAnchor();
        // qmllint enable unresolved-type
    }

    visible: false
    grabFocus: true
    onWindowsChanged: {
        if (windows.length === 0)
            visible = false;
        chooser.currentIndex = Math.min(Math.max(chooser.currentIndex, 0), windows.length - 1);
    }

    // Centred over the button; the card's bottom sits s2 above the island.
    anchor.item: popup.anchorItem
    anchor.rect.x: popup.popupX + popup.popupWidth / 2
    anchor.rect.y: frame.bottomRoom - Theme.s3
    anchor.rect.width: 1
    anchor.rect.height: 1
    anchor.edges: Edges.Top | Edges.Left
    anchor.gravity: Edges.Top
    anchor.adjustment: PopupAdjustment.SlideX | PopupAdjustment.FlipY
    implicitWidth: frame.implicitWidth
    implicitHeight: frame.implicitHeight
    color: "transparent"
    // Input only where the card rests, never following the entrance transform.
    mask: Region { item: frame.restItem }
    onVisibleChanged: {
        if (visible) {
            frame.enter();
            Qt.callLater(() => chooser.forceActiveFocus());
        }
    }
    // The chooser is a menu: it opens with a fade and a 0.97 scale from the
    // dock and closes at once.
    GoosePopoverFrame {
        id: frame
        anchors.fill: parent
        menu: true
        GooseCard {
            id: card
            readonly property int rows: Math.min(8, Math.max(1, popup.windows.length))
            x: frame.sideRoom
            y: frame.topRoom
            width: Math.min(GooseMetrics.px(360), popup.screen ? popup.screen.width - 2 * GooseMetrics.gap : GooseMetrics.px(360))
            height: implicitHeight
            fill: Theme.overlay
            elevation: 2
            padding: Theme.space(1.5)
            spacing: Theme.s1
            ColumnLayout {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.s2
                Layout.rightMargin: Theme.s2
                Layout.topMargin: Theme.space(1.5)
                Layout.bottomMargin: Theme.s1
                spacing: Theme.space(0.5)
                Text {
                    Layout.fillWidth: true
                    text: popup.heading
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontHeading
                    font.weight: Theme.weightSemibold
                }
                Text {
                    Layout.fillWidth: true
                    text: popup.subtitle
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.textMuted
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                }
            }
            ListView {
                id: chooser
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(contentHeight, card.rows * GooseMetrics.compactRow + (card.rows - 1) * spacing)
                model: popup.windows
                clip: true
                spacing: Theme.space(0.5)
                focus: true
                keyNavigationEnabled: true
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: GooseScrollBar {}
                Keys.onEscapePressed: popup.dismiss()
                Keys.onReturnPressed: popup.chooseCurrent()
                Keys.onEnterPressed: popup.chooseCurrent()
                delegate: WindowRow {
                    required property var modelData
                    required property int index
                    width: chooser.width
                    text: modelData.title || "Untitled window"
                    appId: WindowGroups.identity(modelData)
                    current: chooser.currentIndex === index
                    minimized: Minimized.isMinimized(modelData)
                    focusedWindow: !minimized && Minimized.sameAddress(modelData.address, popup.focusedAddress)
                    onPointed: chooser.currentIndex = index
                    onClicked: popup.chosen(modelData)
                }
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: Theme.s2
                Layout.rightMargin: Theme.s2
                Layout.topMargin: Theme.s2
                Layout.bottomMargin: Theme.s1
                spacing: Theme.s3
                // The key legend, s3 apart in this tight popover. Enter names what it does to the lit row.
                GooseKeyHint { keys: "Up+Down"; label: "Choose" }
                GooseKeyHint {
                    keys: "Enter"
                    label: Minimized.verb(Minimized.dockAction(popup.windows[chooser.currentIndex], popup.focusedAddress))
                }
                GooseKeyHint { keys: "Esc"; label: "Close" }
                Item { Layout.fillWidth: true }
            }
        }
    }
}
