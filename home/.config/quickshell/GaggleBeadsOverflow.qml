pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "goose-style"
import "GaggleBeads.js" as Beads

// The card of the "+N" list (GaggleBeads puts it in its PopupWindow), kept apart from the window so a fixture can
// render it: the conversations that did not fit as bubbles, one row each, and a way to close them all.
//
//   More conversations                                           [x]
//   (avatar)  Name                                               [x]
//             the last line
//   ...
//   ----------------------------------------------------------------
//   Close all 12
//
// A click on a row opens that conversation in a window of its own (as a click on its bubble would), the x on a row closes just that
// bubble, "Close all" closes every bubble (shown or not). Only the user closes a bubble; the card never closes one by
// itself. The avatar is the bubble itself at row size: ring and mark are the ones the bubble has.
// A right click on a row turns the card into that bubble's menu (GaggleBeadMenuRows, the same rows as a bubble's own menu) under its
// name; the arrow on the left, or Escape, goes back to the list. A popup cannot open another grabbing popup, so the menu is a page of this one.
FocusScope {
    id: panel
    required property var strip             // GaggleBeads: the items it hides and the actions
    property bool shown: false              // the popup is open: rows exist only then
    property real screenWidth: GooseMetrics.px(1280)
    readonly property int popoverWidth: GooseMetrics.px(360)
    readonly property int listInset: Theme.s3
    readonly property int rowHeight: GooseMetrics.px(56)
    // Taller than this many rows and the list scrolls.
    readonly property int listRows: 6
    readonly property var hiddenItems: strip.hiddenItems
    readonly property alias listView: list
    // The bubble whose menu the card shows instead of the list (by key: the live one while the core lists it), or none.
    property string menuKey: ""
    property var menuSnapshot: null
    readonly property bool menuShown: menuKey !== ""
    readonly property var menuItem: {
        for (let i = 0; i < strip.items.length; ++i)
            if (strip.items[i].key === menuKey)
                return strip.items[i];
        return menuSnapshot;
    }
    readonly property alias menuRows: menuList
    signal closeRequested(bool animated)

    width: card.width
    height: card.height
    focus: true
    function showMenu(item: var): void {
        if (!item)
            return;
        menuSnapshot = item;
        menuKey = item.key;
    }
    function backToList(): void {
        menuKey = "";
        menuSnapshot = null;
    }
    // Gone from the core's list while the core answers (snoozed, closed elsewhere): back to the list.
    readonly property bool menuGone: menuShown && !strip.items.some(item => item.key === menuKey)
    onMenuGoneChanged: if (menuGone && strip.reachable) backToList()
    readonly property bool listReachable: strip.reachable
    onListReachableChanged: if (menuGone && listReachable) backToList()
    onShownChanged: if (!shown) backToList()
    Keys.onEscapePressed: if (menuShown) panel.backToList(); else panel.closeRequested(true)
    Keys.onUpPressed: if (menuShown) menuList.move(-1)
    Keys.onDownPressed: if (menuShown) menuList.move(1)
    Keys.onReturnPressed: if (menuShown) menuList.activate()
    Keys.onEnterPressed: if (menuShown) menuList.activate()

    GooseCard {
        id: card
        Accessible.name: "More conversations"
        width: Math.min(panel.popoverWidth, panel.screenWidth - 2 * GooseMetrics.gap)
        height: implicitHeight
        fill: Theme.overlay
        elevation: 2
        padding: Theme.s4
        spacing: 0

        GaggleBeadMenuRows {
            id: menuList
            objectName: "overflowMenu"
            visible: panel.menuShown
            Layout.fillWidth: true
            strip: panel.strip
            item: panel.menuItem
            titled: true
            reachable: panel.strip.reachable
            count: panel.strip.items.length
            onCloseRequested: animated => panel.closeRequested(animated)
            onBack: panel.backToList()
        }

        RowLayout {
            visible: !panel.menuShown
            Layout.fillWidth: true
            Layout.bottomMargin: Theme.s3
            spacing: Theme.s2
            Text {
                id: title
                Layout.fillWidth: true
                text: panel.hiddenItems.length === 1 ? "1 more conversation" : panel.hiddenItems.length + " more conversations"
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontTitle
                font.weight: Theme.weightSemibold
                font.letterSpacing: Theme.trackingTight
            }
            Item {
                Layout.alignment: Qt.AlignTop
                Layout.preferredWidth: dismiss.implicitWidth
                Layout.preferredHeight: title.implicitHeight
                Layout.rightMargin: -Theme.space(1.5)
                GooseIconButton {
                    id: dismiss
                    objectName: "overflowDismiss"
                    anchors.verticalCenter: parent.verticalCenter
                    size: "sm"
                    iconName: "x"
                    hint: "Close this list"
                    onClicked: panel.closeRequested(true)
                }
            }
        }

        Item {
            visible: !panel.menuShown
            Layout.fillWidth: true
            Layout.leftMargin: -panel.listInset
            Layout.rightMargin: -panel.listInset
            Layout.preferredHeight: Math.min(list.contentHeight, panel.listRows * panel.rowHeight)
            ListView {
                id: list
                objectName: "overflowList"
                anchors.fill: parent
                clip: true
                spacing: 0
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: GooseScrollBar {}
                // The count, not the array, is the model: a new list (a message came in) keeps the rows and the scroll
                // place, and a row reads its bubble from the strip.
                model: panel.shown ? panel.hiddenItems.length : 0
                delegate: GooseRow {
                    id: row
                    required property int index
                    readonly property var bead: panel.hiddenItems[row.index] || null
                    objectName: "overflowRow"
                    width: ListView.view ? ListView.view.width : 0
                    inset: true
                    clickable: true
                    chevron: false
                    enabled: bead !== null
                    title: bead !== null ? bead.name : ""
                    subtitle: bead !== null && bead.last ? bead.last.line : ""
                    subtitleLines: 1
                    Accessible.name: bead !== null ? Beads.describe(bead) : ""
                    onClicked: {
                        const item = row.bead;
                        panel.closeRequested(false);
                        if (item !== null)
                            panel.strip.openItem(item);
                    }
                    // A right click shows that bubble's menu in this card.
                    MouseArea {
                        objectName: "overflowRowMenu"
                        anchors.fill: parent
                        acceptedButtons: Qt.RightButton
                        onClicked: panel.showMenu(row.bead)
                    }
                    leading: GaggleBead {
                        objectName: "overflowAvatar"
                        size: GooseMetrics.px(34)
                        markReach: GooseMetrics.px(11)
                        item: row.bead
                        interactive: false
                    }
                    trailing: GooseIconButton {
                        objectName: "overflowClose"
                        size: "sm"
                        iconName: "x"
                        hint: "Close this bubble"
                        onClicked: {
                            const item = row.bead;
                            if (item !== null)
                                panel.strip.closeItem(item);
                        }
                    }
                }
            }
        }

        GooseDivider {
            visible: !panel.menuShown
            Layout.topMargin: Theme.s2
            Layout.bottomMargin: Theme.s2
        }
        GooseButton {
            id: closeAll
            visible: !panel.menuShown
            objectName: "overflowCloseAll"
            Layout.fillWidth: true
            size: "sm"
            variant: "subtle"
            iconName: "x"
            text: "Close all " + panel.strip.items.length
            onClicked: {
                panel.closeRequested(false);
                panel.strip.closeAll();
            }
        }
    }
}
