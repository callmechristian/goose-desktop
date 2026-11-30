pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import "goose-style"

// The bell, and recent notifications in a popover above the dock: Do not
// disturb, then the notifications grouped by app (newest first) as a quiet
// list: an app label (its icon, name and count), then its notifications as
// rows on the same content edge. A notification that can still act (goose-notify has not told its
// app it is gone: on screen, or kept quiet by a mode) acts: a click runs its default action and
// its other actions are buttons under it; history is text. A dot on the bell says notifications
// arrived hidden since the popover was last opened. Ages tick only while the popover is open.
Item {
    id: center
    required property var model
    function openHistory(): void { openPopover(); }
    property bool panelVisible: true
    // The island the popover lines up with (its right edge); the button otherwise.
    property Item popupAnchor: null
    readonly property bool popupVisible: popup.visible
    // The three dock popovers share GoosePopup's width.
    readonly property int popoverWidth: GooseMetrics.px(400)
    // The list reaches into the card's padding by an inset row's padding, so the rows' tint has
    // room while their text stays on the card's content edge.
    readonly property int listInset: Theme.s3
    // The clock ages read from ("Now", "5 min", "3 h"…): refreshed every 30 s while the popover
    // is open, and whenever the list changes. Never ticks while it is closed.
    property double now: Date.now()
    Timer {
        interval: 30000
        repeat: true
        triggeredOnStart: true
        running: popup.visible
        onTriggered: center.now = Date.now()
    }
    implicitWidth: button.implicitWidth
    implicitHeight: button.implicitHeight
    onPanelVisibleChanged: if (!panelVisible) closePopover(false)
    Connections {
        target: center.model
        function onPresentationChanged() { if (center.model.presentation) center.closePopover(false); }
        function onEntriesChanged() { center.now = Date.now(); }
        function onInvokeFinished(id, action, result) { center.invokeFinished(id, action, result); }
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

    // ---- What the list shows. It follows the model, except while the pointer is over the list
    // or keyboard focus is in it: a new snapshot (a banner that timed out, a new arrival) would
    // move the rows under the pointer and rebuild the focused one. Held rows keep their place
    // and height and act on the latest snapshot: one that left the screen meanwhile keeps its
    // buttons, disabled. The list catches up when the pointer leaves, focus leaves or the
    // popover closes. An empty list never holds, so the first snapshot always lands.
    readonly property var liveEntries: center.model && !center.model.presentation ? center.model.entries || [] : []
    property var shownEntries: []
    readonly property bool holding: popup.visible && (listHover.hovered || list.activeFocus)
    onLiveEntriesChanged: if (!holding || shownEntries.length === 0) shownEntries = liveEntries
    // Caught up once the hold has ended, never inside its change: rebuilding the rows moves focus.
    onHoldingChanged: if (!holding) Qt.callLater(catchUp)
    function catchUp(): void { if (!holding) shownEntries = liveEntries; }
    Component.onCompleted: shownEntries = liveEntries
    // Ids the latest snapshot says can still act: only those can.
    readonly property var actionable: {
        const out = {};
        for (const entry of liveEntries)
            if (entry && entry.active === true) out[entry.id] = true;
        return out;
    }

    // Entries grouped by app in first-seen order (the snapshot is newest first).
    readonly property var groups: {
        const out = [];
        const index = {};
        for (const entry of shownEntries) {
            const key = String(entry.app || "Application");
            if (index[key] === undefined) {
                index[key] = out.length;
                out.push({app: key, icon: entry.icon || "", items: []});
            }
            out[index[key]].items.push(entry);
        }
        return out;
    }
    readonly property bool failed: !!center.model.error && !center.model.presentation
    // The skeleton waits a moment, so a quick read goes straight to the list.
    readonly property bool skeletonWanted: popup.visible && center.model.loading === true
    readonly property bool showSkeleton: skeletonWanted && skeletonDelay.elapsed && !center.model.presentation
        && list.count === 0 && !failed
    onSkeletonWantedChanged: {
        skeletonDelay.elapsed = false;
        if (skeletonWanted) skeletonDelay.restart();
        else skeletonDelay.stop();
    }
    Timer {
        id: skeletonDelay
        property bool elapsed: false
        interval: 200
        onTriggered: elapsed = true
    }

    // ---- Actions. A row click runs the default action and, once it ran, the popover closes like
    // a menu (the app usually answers with a window). Other actions run in place: the popover
    // stays, so the row visibly settles into history. An action that didn't run says so in its
    // row until the popover closes. One action per notification at a time.
    property var pendingActions: ({})       // id -> action, while it runs
    property var actionErrors: ({})         // id -> "expired" | "failed"
    function act(id, action): void {
        if (center.pendingActions[id] !== undefined)
            return;
        // A click on the row brings the sender forward (goose-notify also runs the default action while the
        // notification can still act); the buttons run their own action.
        if (!(action === "default" ? center.model.openSender(id) : center.model.invoke(id, action)))
            return;
        const pending = Object.assign({}, center.pendingActions);
        pending[id] = action;
        center.pendingActions = pending;
        if (center.actionErrors[id] !== undefined) {
            const errors = Object.assign({}, center.actionErrors);
            delete errors[id];
            center.actionErrors = errors;
        }
    }
    function invokeFinished(id, action, result): void {
        const pending = Object.assign({}, center.pendingActions);
        delete pending[id];
        center.pendingActions = pending;
        if (!popup.visible || frame.leaving)
            return;
        if (result === "ok") {
            if (action === "default") center.closePopover(true);
        } else {
            const errors = Object.assign({}, center.actionErrors);
            // A row click that found nothing to open says so; "expired" is for a button of a notification that is gone.
            errors[id] = action === "default" ? (result === "failed" ? "failed" : "unresolved")
                       : result === "expired" ? "expired" : "failed";
            center.actionErrors = errors;
        }
    }

    // Keyboard focus moving through the list scrolls the focused row or button into view, which
    // also builds the rows past it, so Tab reaches every notification.
    function reveal(item): void {
        if (!item || !popup.visible) return;
        let inside = item;
        while (inside && inside !== list.contentItem) inside = inside.parent;
        if (!inside) return;
        const top = item.mapToItem(list.contentItem, 0, 0).y;
        const bottom = top + item.height;
        // Below, clear of the "more below" fade.
        const above = Theme.s2;
        const below = Theme.s6;
        const first = list.originY - list.topMargin;
        const last = Math.max(first, list.originY + list.contentHeight + list.bottomMargin - list.height);
        if (top - above < list.contentY)
            list.contentY = Math.max(first, top - above);
        else if (bottom + below > list.contentY + list.height)
            list.contentY = Math.min(last, bottom + below - list.height);
    }
    Connections {
        target: content.Window.window
        function onActiveFocusItemChanged() { center.reveal(content.Window.window.activeFocusItem); }
    }

    PanelButton {
        id: button
        anchors.fill: parent
        iconName: center.model.quiet ? "bell-off" : "bell"
        held: popup.visible && !frame.leaving
        hint: "Notifications · " + center.model.reason + (center.model.arrivedHidden === true ? " · new while quiet" : "")
        onClicked: center.togglePopover()
    }
    // Notifications arrived hidden (a quiet mode) and the popover has not been opened since.
    Rectangle {
        objectName: "notificationBellDot"
        visible: center.model.arrivedHidden === true && !popup.visible
        x: Math.round(button.width / 2) + GooseMetrics.px(4)
        y: GooseMetrics.px(8)
        width: GooseMetrics.px(8)
        height: width
        radius: width / 2
        color: Theme.accent
        z: 2
    }

    // A switch whose state lives in the model: it flips at once and settles on
    // the model's value when that changes (or after a few seconds if it never does).
    component ModelSwitch: GooseSwitch {
        id: modelSwitch
        property bool modelChecked: false
        property bool pending: false
        property bool pendingChecked: false
        signal requested()
        checkable: false
        checked: pending ? pendingChecked : modelChecked
        onModelCheckedChanged: pending = false
        onClicked: {
            pendingChecked = !checked;
            pending = true;
            settle.restart();
            requested();
        }
        Accessible.checkable: true
        Accessible.checked: checked
        Timer { id: settle; interval: 4000; onTriggered: modelSwitch.pending = false }
    }
    PopupWindow {
        id: popup
        visible: false
        grabFocus: true
        anchor.item: center.popupAnchor || button
        // The anchor rect stays inside the panel window: its right edge is the
        // island's right edge plus the shadow room (the screen edge at most).
        anchor.rect.x: center.popupAnchor ? center.popupAnchor.width + frame.sideRoom - 1 : 0
        anchor.rect.y: frame.bottomRoom - (center.popupAnchor ? Theme.s2 : Theme.s3)
        anchor.rect.width: 1
        anchor.rect.height: 1
        anchor.edges: center.popupAnchor ? Edges.Top | Edges.Right : Edges.Top | Edges.Left
        anchor.gravity: center.popupAnchor ? Edges.Top | Edges.Left : Edges.Top | Edges.Right
        anchor.adjustment: PopupAdjustment.SlideX | PopupAdjustment.FlipY
        implicitWidth: frame.implicitWidth
        implicitHeight: frame.implicitHeight
        color: "transparent"
        // Input only where the card rests, never following the entrance transform.
        mask: Region { item: frame.restItem }
        onVisibleChanged: {
            center.model.viewing = visible;
            center.pendingActions = {};
            center.actionErrors = {};
            if (visible) {
                frame.enter();
                Qt.callLater(() => content.forceActiveFocus());
            }
        }
        // Enter: a fade, a 6px rise and 0.98 -> 1 over durBase; leave: a fade over durFast.
        GoosePopoverFrame {
            id: frame
            anchors.fill: parent
            onLeaveFinished: popup.visible = false
            FocusScope {
                id: content
                x: frame.sideRoom
                y: frame.topRoom
                width: card.width
                height: card.height
                focus: true
                Keys.onEscapePressed: center.closePopover(true)
                GooseCard {
                    id: card
                    objectName: "notificationCard"
                    readonly property real screenWidth: popup.screen ? popup.screen.width : GooseMetrics.px(1280)
                    readonly property real screenHeight: popup.screen ? popup.screen.height : GooseMetrics.px(900)
                    width: Math.min(center.popoverWidth, screenWidth - 2 * GooseMetrics.gap)
                    height: Math.min(GooseMetrics.px(560), screenHeight - GooseMetrics.px(120))
                    fill: Theme.overlay
                    elevation: 2
                    padding: Theme.s4
                    spacing: 0
                    // Header (GoosePopup anatomy): the title (with the reason while presenting or
                    // gaming) and the close icon. The list updates live, so there is no Refresh:
                    // the error notice has Try again, and a slow read shows the skeleton.
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.bottomMargin: Theme.s3
                        spacing: Theme.s2
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.alignment: Qt.AlignTop
                            spacing: Theme.space(0.5)
                            Text {
                                id: notificationsTitle
                                Layout.fillWidth: true
                                text: "Notifications"
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                color: Theme.text
                                font.family: Theme.font
                                font.pixelSize: Theme.fontTitle
                                font.weight: Theme.weightSemibold
                                font.letterSpacing: Theme.trackingTight
                            }
                            Text {
                                Layout.fillWidth: true
                                visible: text.length > 0
                                text: center.model.presentation || center.model.gaming ? center.model.reason : ""
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                color: Theme.textMuted
                                font.family: Theme.font
                                font.pixelSize: Theme.fontSmall
                            }
                        }
                        // On the title's line without growing it; the X's ink ends on the content edge.
                        Item {
                            Layout.alignment: Qt.AlignTop
                            Layout.preferredWidth: closeButton.implicitWidth
                            Layout.preferredHeight: notificationsTitle.implicitHeight
                            Layout.rightMargin: -Theme.space(1.5)
                            GooseIconButton {
                                id: closeButton
                                anchors.verticalCenter: parent.verticalCenter
                                size: "sm"
                                iconName: "x"
                                hint: "Close"
                                onClicked: center.closePopover(true)
                            }
                        }
                    }
                    ModelSwitch {
                        id: quietSwitch
                        objectName: "notificationQuietSwitch"
                        Layout.fillWidth: true
                        Layout.bottomMargin: Theme.s2
                        text: "Do not disturb"
                        description: "Silences banners. Critical alerts still show."
                        modelChecked: center.model.manualQuiet === true
                        onRequested: center.model.toggle()
                    }
                    // The setting lives in goose-notify; this only asks to flip it. It is about the fullscreen game, apart from Do not disturb.
                    ModelSwitch {
                        id: gameSwitch
                        objectName: "notificationGameSwitch"
                        Layout.fillWidth: true
                        Layout.bottomMargin: Theme.s4
                        text: "Show banners while gaming"
                        description: "Banners pop up over a fullscreen game. Do not disturb still silences them."
                        modelChecked: center.model.gameBanners === true
                        onRequested: center.model.toggleGameBanners()
                    }
                    // An error that keeps the surface usable: what happened, then Try again.
                    GooseNotice {
                        objectName: "notificationError"
                        Layout.fillWidth: true
                        Layout.bottomMargin: Theme.s4
                        visible: center.failed
                        tone: "danger"
                        heading: "Can't read notifications"
                        text: center.model.error || ""
                        maximumLines: 3
                        actionText: "Try again"
                        actionIconName: "refresh-cw"
                        onActionTriggered: center.model.refresh()
                    }
                    Item {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.leftMargin: -center.listInset
                        Layout.rightMargin: -center.listInset
                        Layout.bottomMargin: -Theme.s4
                        HoverHandler { id: listHover }
                        ListView {
                            id: list
                            anchors.fill: parent
                            clip: true
                            spacing: 0
                            boundsBehavior: Flickable.StopAtBounds
                            model: center.groups
                            bottomMargin: Theme.s4
                            ScrollBar.vertical: GooseScrollBar {}
                            delegate: appGroup
                        }
                        // More below: the list fades into the panel's bottom edge.
                        Rectangle {
                            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                            height: Theme.s6
                            visible: list.contentHeight > list.height && !list.atYEnd
                            gradient: Gradient {
                                GradientStop { position: 0; color: Theme.alpha(Theme.overlay, 0) }
                                GradientStop { position: 1; color: Theme.overlay }
                            }
                        }
                        // Loading: shaped like the list it stands in for (an app label, two lines).
                        Column {
                            anchors { left: parent.left; right: parent.right; top: parent.top }
                            anchors { leftMargin: center.listInset; rightMargin: center.listInset; topMargin: Theme.s1 }
                            visible: center.showSkeleton
                            spacing: Theme.s6
                            Repeater {
                                model: 2
                                Column {
                                    width: parent.width
                                    spacing: Theme.s3
                                    Row {
                                        spacing: Theme.s2
                                        GooseSkeleton { circle: true; width: Theme.iconXs; height: width }
                                        GooseSkeleton { width: GooseMetrics.px(88); height: Theme.s2; anchors.verticalCenter: parent.verticalCenter }
                                    }
                                    GooseSkeleton { width: parent.width * 0.55; height: Theme.s3 }
                                    GooseSkeleton { width: parent.width * 0.9; height: Theme.s3 }
                                }
                            }
                        }
                        GooseEmptyState {
                            objectName: "notificationEmptyState"
                            anchors.centerIn: parent
                            anchors.verticalCenterOffset: -Theme.s4
                            width: Math.min(parent.width, implicitWidth)
                            visible: list.count === 0 && !center.failed && !(center.model.loading === true && !center.model.presentation)
                            compact: true
                            iconName: center.model.presentation ? "presentation" : center.model.quiet ? "bell-off" : "bell"
                            title: center.model.presentation ? "Hidden while you present" : "No notifications"
                            body: center.model.presentation ? "They come back when presentation mode ends."
                                : center.model.manualQuiet ? "Silenced notifications still land here."
                                : "New notifications land here."
                        }
                    }
                }
            }
        }
    }

    // One app: its label (icon, name, a count from two up), then its notifications.
    Component {
        id: appGroup
        ColumnLayout {
            id: group
            required property var modelData
            required property int index
            width: ListView.view ? ListView.view.width : 0
            spacing: 0
            Accessible.role: Accessible.Grouping
            Accessible.name: modelData.app
            GooseSectionHeader {
                Layout.fillWidth: true
                style: "label"
                first: group.index === 0
                title: group.modelData.app
                count: group.modelData.items.length > 1 ? group.modelData.items.length : -1
                countLabel: group.modelData.items.length + " notifications"
                // The agent's notices (desktop entry goose-agent) wear its glyph, as its dock
                // button does; a sender without an icon gets the neutral bell, never the agent's.
                leading: AppIcon {
                    Layout.preferredWidth: Theme.iconXs
                    Layout.preferredHeight: Theme.iconXs
                    size: Theme.iconXs
                    appId: group.modelData.icon
                    iconName: group.modelData.icon === "goose-agent" ? "message-square" : ""
                    fallback: "bell"
                    fallbackColor: Theme.textMuted
                }
            }
            Repeater {
                model: group.modelData.items
                NotificationRow {
                    required property var modelData
                    Layout.fillWidth: true
                    entry: modelData
                    now: center.now
                    canAct: center.actionable[modelData.id] === true
                    pendingAction: center.pendingActions[modelData.id] || ""
                    failure: center.actionErrors[modelData.id] || ""
                    onActivated: action => center.act(modelData.id, action)
                    onDismissed: center.model.dismiss(modelData.id)
                }
            }
        }
    }

    // A notification as an inset row: its title (the summary; the body when there is no summary;
    // the app as a last resort), an Urgent badge for a critical one and the age on the right
    // edge, the body, then its actions. While it can act (see the top): with a default action
    // the row is a button that runs it, other actions are sm outline buttons under the text
    // (always lighter than the row, hovered or not), and Dismiss takes the age's place on hover
    // or keyboard focus. History is text. A row that leaves the screen while the list holds keeps
    // its buttons, disabled, so nothing under the pointer moves.
    component NotificationRow: AbstractButton {
        id: row
        property var entry: ({})
        property double now: Date.now()         // the list's clock
        property bool canAct: false             // the latest snapshot says it can still act
        property string pendingAction: ""       // the action running now, if any
        property string failure: ""             // "" | "expired" | "failed": an action that didn't run
        signal activated(string action)         // "default" for the row itself
        signal dismissed()
        // An action that takes a while (the service slow to answer) shows a spinner in its button; a
        // quick one never flashes it.
        property bool slow: false
        onPendingActionChanged: {
            slow = false;
            if (pendingAction.length > 0) slowTimer.restart();
            else slowTimer.stop();
        }
        Timer { id: slowTimer; interval: 400; onTriggered: row.slow = true }
        // Layout follows the shown snapshot, so a held row keeps its height; acting needs both.
        readonly property bool shownActive: entry.active === true
        readonly property bool onScreen: shownActive && canAct
        readonly property string summaryText: typeof entry.summary === "string" ? entry.summary.trim() : ""
        readonly property string bodySource: typeof entry.body === "string" ? entry.body.trim() : ""
        readonly property string titleText: summaryText || bodySource || String(entry.app || "")
        readonly property string bodyText: summaryText.length > 0 ? bodySource : ""
        // A plain array of {id, label}, whatever list type the model hands over.
        readonly property var actionList: {
            const out = [];
            const list = entry.actions;
            const count = list && typeof list.length === "number" ? Math.min(list.length, 8) : 0;
            for (let i = 0; i < count; ++i)
                if (list[i] && typeof list[i].id === "string")
                    out.push({id: list[i].id, label: typeof list[i].label === "string" ? list[i].label : ""});
            return out;
        }
        readonly property var defaultAction: onScreen ? actionList.find(action => action.id === "default") || null : null
        readonly property var buttons: shownActive ? actionList.filter(action => action.id !== "default" && action.label) : []
        // The row opens its sender (window or app) even when the notification itself can no longer act.
        readonly property bool opens: entry.opens === true
        readonly property bool clickable: defaultAction !== null || opens
        // A Tab stop by the shown snapshot, so a held row that leaves the screen keeps its focus.
        readonly property bool focusable: clickable
        readonly property string age: GooseStyle.relativeTime(entry.time, now)
        // Dismiss shows on hover or keyboard focus, in the age's place, so every age keeps the
        // same right edge.
        readonly property bool showDismiss: onScreen && (rowHover.hovered || dismiss.activeFocus || previewState === "hover")
        readonly property bool showHover: clickable && (hovered || previewState === "hover")
        readonly property bool showPressed: clickable && (down || previewState === "pressed")
        property string previewState: ""          // "" | "hover" | "pressed" | "focus" (fixtures)
        objectName: "notificationRow-" + entry.id
        implicitHeight: topPadding + body.implicitHeight + bottomPadding
        leftPadding: Theme.s3
        rightPadding: Theme.s3
        topPadding: Theme.s2
        bottomPadding: Theme.s2
        hoverEnabled: clickable
        focusPolicy: focusable ? Qt.StrongFocus : Qt.NoFocus
        Accessible.role: clickable ? Accessible.Button : Accessible.ListItem
        Accessible.name: titleText
        // Sentences: "Urgent. The body. 5 min ago. Open chat."
        Accessible.description: [entry.critical ? "Urgent" : "", bodyText,
                                 GooseStyle.relativeTime(entry.time, now, {ago: true}),
                                 defaultAction ? defaultAction.label : opens ? "Open " + String(entry.app || "the app") : ""]
            .map(part => part.trim()).filter(part => part.length > 0)
            .map(part => /[.!?…]$/.test(part) ? part : part + ".").join(" ")
        Accessible.onPressAction: if (row.clickable) row.clicked()
        onClicked: if (clickable) activated("default")
        Keys.onReturnPressed: event => { event.accepted = row.clickable; if (row.clickable) row.clicked(); }
        Keys.onEnterPressed: event => { event.accepted = row.clickable; if (row.clickable) row.clicked(); }
        HoverHandler {
            id: rowHover
            cursorShape: row.clickable ? Qt.PointingHandCursor : Qt.ArrowCursor
        }

        background: Item {
            Rectangle {
                id: tint
                x: Theme.s1
                width: parent.width - 2 * x
                height: parent.height
                radius: Theme.radiusMd
                color: row.showPressed ? Theme.pressTint : row.showHover ? Theme.hoverTint : Theme.clear
                Behavior on color {
                    enabled: Theme.motion
                    ColorAnimation { duration: Theme.durFast }
                }
            }
            // Inset, like list rows: an outer ring would collide with the rows around it.
            GooseFocusRing {
                target: tint
                radius: Theme.radiusMd
                offset: -2 * Theme.focusWidth
                shown: row.visualFocus || row.previewState === "focus"
            }
        }

        contentItem: ColumnLayout {
            id: body
            spacing: Theme.space(0.5)
            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.s2
                Text {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignTop
                    text: row.titleText
                    textFormat: Text.PlainText
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontBody
                    font.weight: Theme.weightMedium
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }
                GooseBadge {
                    visible: row.entry.critical === true
                    Layout.alignment: Qt.AlignTop
                    size: "sm"
                    tone: "danger"
                    iconName: "circle-alert"
                    text: "Urgent"
                }
                // The trailing column: the age, or Dismiss in its place.
                Item {
                    Layout.alignment: Qt.AlignTop
                    Layout.preferredWidth: Math.max(row.age.length > 0 ? ageText.implicitWidth : 0,
                                                    row.shownActive ? Theme.controlSm - Theme.space(1.5) : 0)
                    Layout.preferredHeight: Theme.space(5)
                    visible: Layout.preferredWidth > 0
                    Text {
                        id: ageText
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        visible: row.age.length > 0 && !row.showDismiss
                        text: row.age
                        textFormat: Text.PlainText
                        color: Theme.textSubtle
                        font.family: Theme.font
                        font.pixelSize: Theme.fontCaption
                        font.features: { "tnum": 1 }
                    }
                    // Only a notification that can still act can be dismissed; history stays.
                    GooseIconButton {
                        id: dismiss
                        anchors.right: parent.right
                        anchors.rightMargin: -Theme.space(1.5)
                        anchors.verticalCenter: parent.verticalCenter
                        visible: row.onScreen
                        opacity: row.showDismiss ? 1 : 0
                        size: "sm"
                        iconName: "x"
                        hint: "Dismiss · keeps it in history"
                        onClicked: row.dismissed()
                    }
                }
            }
            Text {
                Layout.fillWidth: true
                visible: text.length > 0
                text: row.bodyText
                textFormat: Text.PlainText
                color: Theme.textMuted
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
                wrapMode: Text.Wrap
                maximumLineCount: 4
                elide: Text.ElideRight
                lineHeight: 1.1
            }
            Flow {
                id: actionsFlow
                Layout.fillWidth: true
                Layout.topMargin: Theme.s2
                visible: row.buttons.length > 0
                spacing: Theme.s2
                Repeater {
                    model: row.buttons
                    GooseButton {
                        required property var modelData
                        objectName: "notificationAction-" + row.entry.id + "-" + modelData.id
                        // Apps name their actions freely: a long label elides inside the row,
                        // and its tooltip then has all of it.
                        width: Math.min(implicitWidth, actionsFlow.width)
                        size: "sm"
                        variant: "outline"
                        text: modelData.label
                        hint: implicitWidth > width ? modelData.label : ""
                        enabled: row.onScreen
                        busy: row.slow && row.pendingAction === modelData.id
                        onClicked: row.activated(modelData.id)
                    }
                }
            }
            // An action that didn't run: a notification acts only until it expires or is dismissed.
            GooseNotice {
                Layout.fillWidth: true
                Layout.topMargin: Theme.s2
                visible: row.failure.length > 0
                style: "inline"
                size: "sm"
                tone: row.failure === "expired" || row.failure === "unresolved" ? "warning" : "danger"
                iconName: row.failure === "expired" ? "timer" : "circle-alert"
                text: row.failure === "expired" ? "This notification expired. Open the app to act on it."
                    : row.failure === "unresolved" ? "Couldn't find a window or an app to open for this notification."
                    : "Couldn't run this action. Try again in a moment."
            }
        }
    }
}
