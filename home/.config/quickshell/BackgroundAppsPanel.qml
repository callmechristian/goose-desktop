pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "goose-style"
import "BackgroundApps.js" as Apps

// The background apps popover's card (BackgroundApps puts it in its PopupWindow), kept apart from
// the window so a fixture can render it: a title with the close X, one row per app, and a link to
// the Task Manager.
//
//   [icon]  Steam                          [Open] [Quit] [...]
//           No window · 1.0 GB
//
// A row's states follow BackgroundApps.rowView: "Quitting..." with a waiting Quit button; after
// ten seconds "Still running" and Force quit; a question in the row itself (Stop a Docker with
// containers, Quit a Steam that runs games, Force quit anything) with Cancel and the answer; a
// refusal as an inline notice. A service says Stop where an app says Quit.
// The rows are a ListModel kept by a keyed diff, so a snapshot never rebuilds the row you are on:
// an app that left says "Closed", fades out in place and then goes. "..." opens the app's own tray
// menu entries (when it has a tray item) and "Show in Task Manager" (on the page of the app).
FocusScope {
    id: panel
    required property var feed              // BackgroundAppsModel
    property bool shown: false              // the popover is open: rows fade out instead of vanishing
    property real screenWidth: GooseMetrics.px(1280)
    // The three dock popovers share GoosePopup's width.
    readonly property int popoverWidth: GooseMetrics.px(400)
    // The list reaches into the card's padding by an inset row's padding, so the rows' tint has
    // room while their text stays on the card's content edge.
    readonly property int listInset: Theme.s3
    // Taller than this (about five rows) and the list scrolls.
    readonly property int listLimit: GooseMetrics.px(320)
    readonly property bool empty: rows.count === 0
    readonly property alias listView: list
    // key -> "quit" | "force": the question a row asks first.
    property var asking: ({})
    // Rows whose "..." menu is open. The window lets input through only where the card is, except
    // while a menu is open: it opens over the card and may reach past it (see BackgroundApps).
    property int menusOpen: 0
    readonly property bool menuOpen: menusOpen > 0
    signal closeRequested(bool animated)
    signal menusClosing()
    signal questionsDropping()              // Escape takes the open questions back (a row that has the focus keeps it)

    width: card.width
    height: card.height
    focus: true
    Keys.onEscapePressed: panel.dismiss()
    // Escape first takes back a question a row asks, then closes the popover.
    function dismiss(): void {
        if (Object.keys(asking).length > 0) {
            questionsDropping();
            asking = ({});
            panel.forceActiveFocus();
        } else {
            panel.closeRequested(true);
        }
    }

    // ---- Rows follow the apps by key (BackgroundApps.syncPlan)

    ListModel { id: rows }
    function sync(): void {
        const current = [];
        for (let i = 0; i < rows.count; ++i)
            current.push(rows.get(i));
        const plan = Apps.syncPlan(current, feed ? feed.apps : []);
        plan.update.forEach(change => rows.set(change.index, change.fields));
        plan.revive.forEach(index => rows.setProperty(index, "gone", false));
        // Closed, nothing is seen to fade: the row just goes (from the end, so indexes hold).
        plan.leave.slice().reverse().forEach(index => {
            if (panel.shown) rows.setProperty(index, "gone", true);
            else rows.remove(index);
        });
        plan.append.forEach(row => rows.append(row));
    }
    function drop(key): void {
        for (let i = 0; i < rows.count; ++i) {
            if (rows.get(i).key === key && rows.get(i).gone) {
                rows.remove(i);
                return;
            }
        }
    }
    Connections {
        target: panel.feed
        function onAppsChanged() { panel.sync(); }
    }
    Component.onCompleted: sync()
    // Opening shows what is there now: rows that left while it was closed are already gone.
    onShownChanged: {
        sync();
        if (!shown)
            reset();
    }
    function reset(): void {
        asking = ({});
        menusClosing();
        menusOpen = 0;
    }

    function ask(key, op): void {
        const next = Object.assign({}, asking);
        next[key] = op;
        asking = next;
    }
    function settle(key): void {
        const next = Object.assign({}, asking);
        delete next[key];
        asking = next;
    }

    // Nothing runs any more: say so for a moment, then close.
    Timer {
        interval: 1600
        running: panel.shown && panel.empty
        onTriggered: panel.closeRequested(true)
    }

    GooseCard {
        id: card
        Accessible.name: "Running in the background"
        width: Math.min(panel.popoverWidth, panel.screenWidth - 2 * GooseMetrics.gap)
        height: implicitHeight
        fill: Theme.overlay
        elevation: 2
        padding: Theme.s4
        spacing: 0

        // Header (GoosePopup anatomy): the title and the close X on its first line.
        RowLayout {
            Layout.fillWidth: true
            Layout.bottomMargin: Theme.s3
            spacing: Theme.s2
            Text {
                id: title
                Layout.fillWidth: true
                text: "Running in the background"
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontTitle
                font.weight: Theme.weightSemibold
                font.letterSpacing: Theme.trackingTight
            }
            // On the title's line without growing it; the X's ink ends on the content edge.
            Item {
                Layout.alignment: Qt.AlignTop
                Layout.preferredWidth: closeButton.implicitWidth
                Layout.preferredHeight: title.implicitHeight
                Layout.rightMargin: -Theme.space(1.5)
                GooseIconButton {
                    id: closeButton
                    anchors.verticalCenter: parent.verticalCenter
                    size: "sm"
                    iconName: "x"
                    hint: "Close"
                    onClicked: panel.closeRequested(true)
                }
            }
        }

        Item {
            Layout.fillWidth: true
            Layout.leftMargin: -panel.listInset
            Layout.rightMargin: -panel.listInset
            Layout.preferredHeight: panel.empty ? emptyState.implicitHeight : Math.min(list.contentHeight, panel.listLimit)
            ListView {
                id: list
                objectName: "backgroundList"
                anchors.fill: parent
                visible: !panel.empty
                clip: true
                spacing: 0
                boundsBehavior: Flickable.StopAtBounds
                model: rows
                ScrollBar.vertical: GooseScrollBar {}
                delegate: AppRow {}
            }
            GooseEmptyState {
                id: emptyState
                objectName: "backgroundEmpty"
                anchors.fill: parent
                visible: panel.empty
                compact: true
                iconName: "check"
                title: "Nothing running in the background"
            }
        }

        GooseDivider {
            Layout.topMargin: Theme.s2
            Layout.bottomMargin: Theme.s2
        }
        // The way to everything else: the Task Manager, with its shortcut.
        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.s2
            GooseButton {
                objectName: "backgroundTaskManager"
                size: "sm"
                variant: "ghost"
                flushStart: true
                iconName: "activity"
                text: "Task Manager"
                hint: "End a stuck app, check startup and services"
                onClicked: {
                    panel.feed.showTaskManager();
                    panel.closeRequested(false);
                }
            }
            Item { Layout.fillWidth: true }
            GooseKbd { text: "Ctrl+Shift+Esc"; size: "sm" }
        }
    }

    // One app. `view` is what BackgroundApps.rowView makes of its state; the buttons only ask the model.
    component AppRow: ColumnLayout {
        id: row
        required property string key
        required property string name
        required property string icon
        required property string desktop
        required property string kind
        required property string subtitle
        required property string open
        required property int containers
        required property string games          // the games Steam runs, one to a line
        required property bool gone
        readonly property var app: ({key: key, name: name, icon: icon, desktop: desktop, kind: kind,
                                     subtitle: subtitle, open: open, containers: containers, games: Apps.gamesOf(games)})
        readonly property var view: Apps.rowView(app, panel.feed.requests[key], panel.feed.stuck[key] === true,
                                                 panel.feed.errors[key] || "", panel.asking[key] || "", panel.feed.hasTray(key), gone)
        readonly property string phase: view.phase

        width: ListView.view ? ListView.view.width : 0
        spacing: 0
        // Gone from the snapshot: it fades out where it is, then the list lets it go.
        opacity: gone ? 0 : 1
        Behavior on opacity {
            enabled: Theme.motion
            NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
        }
        onOpacityChanged: if (gone && opacity === 0) Qt.callLater(() => panel.drop(row.key))
        Timer {
            running: row.gone
            interval: Theme.durBase + 150
            onTriggered: panel.drop(row.key)
        }

        function runQuit(): void {
            if (panel.feed.quit(key, false) === "ask")
                panel.ask(key, "quit");
        }
        function runForce(): void { panel.ask(key, "force"); }
        // The row's action button takes the focus back when its question goes (answered, cancelled or taken back).
        function refocus(): void {
            Qt.callLater(() => { if (actionButton.visible) actionButton.forceActiveFocus(); });
        }
        function runAccept(): void {
            const op = panel.asking[key];
            panel.settle(key);
            if (op === "force") panel.feed.force(key);
            else panel.feed.quit(key, true);
            refocus();
        }
        function runCancel(): void {
            panel.settle(key);
            refocus();
        }
        function runOpen(): void {
            if (panel.feed.open(key) !== "")
                panel.closeRequested(false);
        }
        function runMenu(): void {
            moreMenu.popup(moreButton, moreButton.width - moreMenu.width, moreButton.height + Theme.s1);
        }
        Component.onDestruction: if (moreMenu.counted) panel.menusOpen--
        Connections {
            target: panel
            function onMenusClosing() { moreMenu.close(); }
            function onQuestionsDropping() { if (cancelButton.activeFocus || acceptButton.activeFocus) row.refocus(); }
        }
        // The question takes the focus, on Cancel: a reflexive Enter never confirms.
        onPhaseChanged: if (phase === "asking") Qt.callLater(() => cancelButton.forceActiveFocus())

        GooseRow {
            id: line
            Layout.fillWidth: true
            inset: true
            title: row.name
            subtitle: row.view.subtitle
            subtitleLines: 3
            leading: AppIcon {
                size: Theme.iconXl
                appId: Apps.appId(row.app)
                iconName: row.icon
                fallback: "box"
                fallbackColor: Theme.textMuted
            }
            trailing: [
                GooseButton {
                    id: openButton
                    objectName: "backgroundOpen"
                    visible: row.view.canOpen
                    enabled: row.view.openEnabled
                    size: "sm"
                    variant: "ghost"
                    text: "Open"
                    onClicked: row.runOpen()
                },
                GooseButton {
                    id: actionButton
                    objectName: row.view.quit === "force" ? "backgroundForce" : "backgroundQuit"
                    visible: row.view.quit !== ""
                    size: "sm"
                    text: row.view.label
                    busy: row.view.busy
                    onClicked: row.view.quit === "force" ? row.runForce() : row.runQuit()
                },
                GooseButton {
                    id: cancelButton
                    objectName: "backgroundCancel"
                    visible: row.phase === "asking"
                    size: "sm"
                    text: "Cancel"
                    onClicked: row.runCancel()
                },
                GooseButton {
                    id: acceptButton
                    objectName: "backgroundAccept"
                    visible: row.phase === "asking"
                    size: "sm"
                    variant: "danger"
                    text: row.view.accept
                    onClicked: row.runAccept()
                },
                GooseIconButton {
                    id: moreButton
                    objectName: "backgroundMore"
                    visible: row.view.more
                    size: "sm"
                    iconName: "ellipsis"
                    hint: "More actions"
                    onClicked: row.runMenu()
                }
            ]
        }
        // A refusal, under the row's text until the next request or the popover closes.
        GooseNotice {
            objectName: "backgroundError"
            Layout.fillWidth: true
            Layout.leftMargin: line.textStart
            Layout.rightMargin: line.padH
            Layout.bottomMargin: Theme.s2
            visible: row.view.error !== ""
            style: "inline"
            size: "sm"
            tone: "danger"
            text: row.view.error
            maximumLines: 3
        }

        // The app's own tray menu (what its tray icon would open), then ours.
        GooseMenu {
            id: moreMenu
            objectName: "backgroundMenu"
            property int tray: 0                // how many items come from the tray menu
            property bool counted: false        // this menu is in panel.menusOpen
            onClosed: {
                if (counted) {
                    counted = false;
                    panel.menusOpen--;
                }
            }
            // Built as it opens, so it shows what the app's menu holds now.
            onAboutToShow: {
                if (!counted) {
                    counted = true;
                    panel.menusOpen++;
                }
                while (tray > 0) {
                    const old = takeItem(0);
                    if (old) old.destroy();
                    tray--;
                }
                Apps.menuItems(panel.feed.menuEntries(row.key), panel.feed.quitEntry(row.key)).forEach((spec, at) => {
                    const item = (spec.separator ? separatorItem : entryItem).createObject(null, {spec: spec});
                    insertItem(at, item);
                    tray++;
                });
            }
            Component {
                id: entryItem
                GooseMenuItem {
                    required property var spec
                    text: spec.text
                    iconName: ""
                    enabled: spec.enabled
                    checkable: spec.checkable
                    checked: spec.checked
                    onTriggered: {
                        spec.entry.triggered();
                        panel.closeRequested(false);
                    }
                }
            }
            Component { id: separatorItem; GooseMenuSeparator { required property var spec } }
            GooseMenuSeparator { visible: moreMenu.tray > 0 }
            GooseMenuItem {
                text: "Show in Task Manager"
                iconName: "activity"
                onTriggered: {
                    panel.feed.showTaskManager(row.app);
                    panel.closeRequested(false);
                }
            }
        }
    }
}
