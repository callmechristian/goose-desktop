pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "Model.js" as Model
import "style"

// The Startup and Services table: a sticky sortable header over a ListView of dense rows, with the
// section labels inline, and a bare GooseSwitch in a fixed trailing column ("At login"). It owns the
// look and the pointer; its page owns the data (a ListModel kept by a keyed diff, so delegates
// persist), the cursor (`currentKey`) and every action. Rows never take focus: the cursor is
// `currentKey`, driven by the keys the page handles, as in the Apps table.
//
// Columns follow the table's width, the least important first to go. Startup (CPU and Memory are the
// columns every other page has; Started and Idle cost are this page's own, so they stay longest):
// CPU below px(860), Memory below px(780), the Status column below px(700), Idle cost below px(600),
// Started below px(520). Services: PID below px(700), Memory below px(600), CPU below px(520), and its
// Status column below px(700). Without the Status column a badge (an exception: Failed, Broken,
// Restarting) sits at the end of the name, icon only below px(440); a routine state shows as plain muted
// text there from px(440) up. The name fills and elides.
//
// A row with a switch shows it checked or not as the page says (`enabled`, which a toggle in flight
// overrides), and asks the page (toggleRequested) instead of flipping itself: the switch snaps back
// until the page's state changes. The area around the switch is its target too. A row the sampler
// locked shows a lock and its reason in a tooltip, never a dead switch ("On demand" instead of a lock
// for a unit something else starts when needed); a broken one shows Repair. On the System scope of
// Services nothing can be changed here: each row shows a lock, then whether it starts at boot.
//
// Heat is the share of the machine for CPU and memory (CPU is an average since the item started, as a
// share of the whole machine). The Idle cost tier is text weight, never a block or a colour: Low is
// textSubtle, Medium textMuted, High text in the medium weight (the cell's `strong`). A figure that
// isn't known is empty, never a dash.
Item {
    id: table

    property var rows: []                   // JS mirror of the model: StartupModel rows
    property var model: null                // ListModel with the same rows
    property string mode: "startup"         // startup | services
    property string scope: "user"           // services: user | system
    property string currentKey: ""
    property string sortColumn: "name"
    property bool sortDescending: false
    property bool loading: false            // before the first message: skeleton rows
    property string errorText: ""           // the sampler is gone: an error state with Try again
    property string emptyTitle: "Nothing here"
    property string emptyBody: ""
    property string emptyIcon: "power"
    property string emptyActionText: ""     // e.g. "Clear search"
    property bool frozen: false

    Accessible.role: Accessible.Table
    Accessible.name: services ? "Services" : "Startup apps"

    readonly property bool services: mode === "services"
    readonly property bool systemScope: services && scope === "system"
    readonly property bool pointerInside: hover.hovered
    readonly property bool showStatus: width >= GooseMetrics.px(700)
    readonly property bool badgeIconOnly: width < GooseMetrics.px(440)
    readonly property bool showCost: !services && width >= GooseMetrics.px(600)
    readonly property bool showStarted: !services && width >= GooseMetrics.px(520)
    readonly property bool showPid: services && width >= GooseMetrics.px(700)
    readonly property bool showMem: width >= (services ? GooseMetrics.px(600) : GooseMetrics.px(780))
    readonly property bool showCpu: width >= (services ? GooseMetrics.px(520) : GooseMetrics.px(860))
    readonly property int statusWidth: GooseMetrics.px(120)
    readonly property int startedWidth: GooseMetrics.px(84)
    readonly property int cpuWidth: GooseMetrics.px(72)
    readonly property int memWidth: GooseMetrics.px(88)
    readonly property int costWidth: GooseMetrics.px(92)
    readonly property int pidWidth: GooseMetrics.px(72)
    readonly property int trailingWidth: GooseMetrics.px(116)
    readonly property int visibleRows: Math.max(1, Math.floor(list.height / Theme.rowDense))
    readonly property bool empty: rows.length === 0
    readonly property bool listShown: !loading && errorText.length === 0 && !empty
    readonly property int count: list.count
    property string hoverKey: ""            // the row under a pointer that really moved
    property real hoverX: 0
    property real hoverY: 0

    signal sortRequested(string id)
    signal currentRequested(string key)     // a click: the cursor goes there
    signal toggleRequested(string key, bool on)
    signal actionRequested(string key, string action)   // the Repair button
    signal menuRequested(string key, Item source, real x, real y)
    signal retry()
    signal emptyAction()

    function columnsFor() {
        const list = [{id: "name", label: "Name", width: 0, align: "left", sortable: true}];
        if (table.showStatus)
            list.push({id: "status", label: "Status", width: table.statusWidth, align: "left", sortable: true});
        if (table.showStarted)
            list.push({id: "started", label: "Started", width: table.startedWidth, align: "right", sortable: true});
        if (table.showCpu)
            list.push({id: "cpu", label: "Avg CPU", width: table.cpuWidth, align: "right", sortable: true});
        if (table.showMem)
            list.push({id: "mem", label: "Memory", width: table.memWidth, align: "right", sortable: true});
        if (table.showPid)
            list.push({id: "pid", label: "PID", width: table.pidWidth, align: "right", sortable: false});
        if (table.showCost)
            list.push({id: "cost", label: "Idle cost", width: table.costWidth, align: "right", sortable: true});
        list.push({id: "enabled", label: table.systemScope ? "At boot" : "At login", width: table.trailingWidth, align: "left", sortable: false});
        return list;
    }

    // The cells after the name and status: the same widths and order as the header's.
    function cellsFor(m) {
        const cells = [];
        if (table.showStarted)
            cells.push({text: m.startText, width: table.startedWidth, align: "right", muted: true});
        if (table.showCpu)
            cells.push({text: m.cpuText, width: table.cpuWidth, align: "right", heat: m.cpuHeat, muted: m.cpuHeat < 0.01});
        if (table.showMem)
            cells.push({text: m.memText, width: table.memWidth, align: "right", heat: m.memHeat});
        if (table.showPid)
            cells.push({text: m.pidText, width: table.pidWidth, align: "right", muted: true});
        if (table.showCost)
            cells.push({text: m.costText, width: table.costWidth, align: "right", muted: m.costText === "Low", strong: m.costText === "High"});
        return cells;
    }

    // What a column heading means (a tooltip over the header): CPU and Memory are not the Processes
    // page's figures, and say so.
    readonly property var columnTips: ({
        cpu: "Average since it started, as a share of the whole machine",
        mem: "The whole service, including file cache",
        cost: "Our own rating from average CPU and memory since it started, not a measure of startup time"
    })

    // The column under a point of the header (x in the header's coordinates): the fixed columns are laid
    // out from the right, the name takes the rest.
    function columnAt(x) {
        const cols = table.columnsFor();
        let right = header.width - header.edge;
        for (let i = cols.length - 1; i > 0; --i) {
            const left = right - cols[i].width;
            if (x >= left && x < right)
                return cols[i].id;
            right = left;
        }
        return "";
    }

    function indexOfKey(key) { return Model.indexOfKey(table.rows, key); }

    function itemForKey(key) {
        const index = indexOfKey(key);
        return index >= 0 ? list.itemAtIndex(index) : null;
    }

    // The ListView's own row item (the GooseTableRow) for a key, for a menu to open on.
    function rowItemForKey(key) {
        const entry = itemForKey(key);
        return entry ? entry.rowItem : null;
    }

    // Scrolls the cursor's row into view; a section label just above it comes too.
    function reveal(key) {
        const index = indexOfKey(key);
        if (index < 0)
            return;
        if (index > 0 && table.rows[index - 1].kind === "header")
            list.positionViewAtIndex(index - 1, ListView.Contain);
        list.positionViewAtIndex(index, ListView.Contain);
    }

    function viewAnchor() {
        const index = list.indexAt(Theme.s4, list.contentY + 2);
        const item = index >= 0 ? list.itemAtIndex(index) : null;
        return {key: index >= 0 && index < table.rows.length ? table.rows[index].rkey : "",
                offset: item ? item.y - list.contentY : 0};
    }

    function restoreAnchor(anchor) {
        list.forceLayout();
        const index = anchor.key !== "" ? indexOfKey(anchor.key) : -1;
        if (index >= 0) {
            let item = list.itemAtIndex(index);
            if (!item) {
                list.positionViewAtIndex(index, ListView.Beginning);
                item = list.itemAtIndex(index);
            }
            if (item && Math.abs(item.y - list.contentY - anchor.offset) > 1)
                list.contentY = item.y - anchor.offset;
        }
    }

    function keyAtPoint(x, y) {
        const point = list.mapFromItem(table, x, y);
        const index = list.indexAt(point.x, point.y + list.contentY);
        return index >= 0 && index < table.rows.length ? table.rows[index].rkey : "";
    }

    // The hover hint: over the trailing column it says what the switch or lock means; elsewhere the
    // row's own tip (what it is, where it comes from, what it has cost).
    function tipFor(key, x) {
        const index = indexOfKey(key);
        if (index < 0)
            return "";
        const row = table.rows[index];
        if (row.kind === "header")
            return "";
        const point = list.mapFromItem(table, x, 0);
        if (list.width - point.x <= table.trailingWidth) {
            if (table.systemScope)
                return "Needs administrator";
            if (row.canRepair)
                return "Fixes the entry so it starts again";
            if (row.locked)
                return row.lockReason;
            return row.takesEffect === "next_login" ? "Takes effect at next login" : "";
        }
        return row.tip;
    }

    // Rows that come, go or move under a resting pointer clear the hover tint.
    Connections {
        target: table.model
        ignoreUnknownSignals: true
        function onRowsInserted() { table.hoverKey = ""; }
        function onRowsRemoved() { table.hoverKey = ""; }
        function onRowsMoved() { table.hoverKey = ""; }
        function onModelReset() { table.hoverKey = ""; }
    }

    GooseTableHeader {
        id: header
        visible: table.errorText.length === 0 && (table.listShown || table.loading)
        width: parent.width
        columns: table.columnsFor()
        sortColumn: table.sortColumn
        sortDescending: table.sortDescending
        onSortRequested: id => table.sortRequested(id)

        HoverHandler {
            id: headerHover
            readonly property string column: hovered ? table.columnAt(point.position.x) : ""
        }
        GooseToolTip {
            readonly property string wanted: table.columnTips[headerHover.column] || ""
            text: wanted
            visible: wanted.length > 0 && headerHover.hovered && !table.frozen
            x: Math.min(headerHover.point.position.x, Math.max(0, header.width - implicitWidth))
            y: header.height
        }
    }

    Item {
        id: body
        anchors.top: header.bottom
        anchors.bottom: parent.bottom
        width: parent.width

        ListView {
            id: list
            anchors.fill: parent
            visible: table.listShown
            model: table.model
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            keyNavigationEnabled: false
            interactive: contentHeight > height
            footer: Item { width: 1; height: Theme.s2 }
            // Every section label is the same height wherever it sits (see ProcessTable): the first
            // label's extra room above is cut off here.
            topMargin: Theme.s1 - Theme.s4
            ScrollBar.vertical: GooseScrollBar {}
            onContentYChanged: table.hoverKey = ""

            delegate: Item {
                id: entry
                required property int index
                required property var model

                readonly property bool isHeader: model.kind === "header"
                readonly property bool current: table.currentKey === model.rkey
                readonly property Item rowItem: row
                readonly property bool statusShown: model.statusText !== ""
                readonly property int labelHeight: isHeader ? Math.ceil(headerLoader.implicitHeight) : 0

                width: ListView.view ? ListView.view.width : 0
                height: isHeader ? labelHeight : row.height

                Loader {
                    id: headerLoader
                    active: entry.isHeader
                    width: parent.width
                    sourceComponent: sectionLabel
                }
                Component {
                    id: sectionLabel
                    GooseSectionHeader {
                        style: "label"
                        title: entry.model.title
                        count: entry.model.hcount
                        countInline: true
                        countLabel: entry.model.hcount + (entry.model.hcount === 1 ? " item" : " items")
                    }
                }

                GooseTableRow {
                    id: row
                    visible: !entry.isHeader
                    hoverEnabled: false
                    iconName: entry.model.iconName
                    title: entry.model.title
                    subtitle: entry.model.sub
                    reserveDisclosure: false
                    current: entry.current
                    previewState: table.hoverKey === entry.model.rkey ? "hover" : ""
                    statusWidth: table.showStatus ? table.statusWidth : 0
                    statusText: entry.model.statusText
                    trailingWidth: table.trailingWidth
                    cells: table.cellsFor(entry.model)
                    onClicked: table.currentRequested(entry.model.rkey)
                    onContextMenuRequested: (x, y) => table.menuRequested(entry.model.rkey, row, x, y)

                    // The status: a badge for an exception (Failed, Broken, Restarting), plain muted text for
                    // a routine state. In its own column when there is room, else at the end of the name
                    // (a badge is icon only when the table is narrow; its words are the tooltip).
                    status: Loader {
                        active: entry.statusShown && (entry.model.statusBadge || !table.badgeIconOnly || table.showStatus)
                        sourceComponent: entry.model.statusBadge ? statusBadge : statusText
                    }

                    // The trailing column: the control (the switch, Repair, a lock, or "On demand"), a
                    // filler, then the row's menu at the far end, so none of them overlap.
                    trailing: RowLayout {
                        id: trailingCell
                        Layout.fillWidth: true
                        spacing: Theme.s2

                        // The switch, with the room around it as its target.
                        Item {
                            id: switchCell
                            visible: !entry.model.locked && !entry.model.canRepair && !table.systemScope
                            Layout.preferredWidth: GooseMetrics.px(44)
                            Layout.preferredHeight: row.height
                            TapHandler {
                                enabled: !entry.model.busy
                                onTapped: {
                                    table.currentRequested(entry.model.rkey);
                                    table.toggleRequested(entry.model.rkey, !entry.model.enabled);
                                }
                            }
                            GooseSwitch {
                                id: sw
                                anchors.verticalCenter: parent.verticalCenter
                                focusPolicy: Qt.NoFocus
                                enabled: !entry.model.busy
                                checked: entry.model.enabled
                                Accessible.name: entry.model.switchLabel
                                onToggled: {
                                    const on = sw.checked;
                                    // The switch shows what the sampler says: it snaps back until the state changes.
                                    sw.checked = Qt.binding(() => entry.model.enabled);
                                    table.currentRequested(entry.model.rkey);
                                    table.toggleRequested(entry.model.rkey, on);
                                }
                            }
                        }
                        GooseButton {
                            visible: entry.model.canRepair && !table.systemScope
                            size: "sm"
                            variant: "secondary"
                            text: "Repair"
                            focusPolicy: Qt.NoFocus
                            enabled: !entry.model.busy
                            onClicked: {
                                table.currentRequested(entry.model.rkey);
                                table.actionRequested(entry.model.rkey, "repair");
                            }
                        }
                        // A unit something else starts when needed (a socket, a timer): words, not a lock.
                        Text {
                            visible: entry.model.locked && !table.systemScope && entry.model.onDemand
                            text: "On demand"
                            textFormat: Text.PlainText
                            color: Theme.textSubtle
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                        }
                        // A locked row: the lock first, at a fixed place; on System, "On" after it.
                        GooseIcon {
                            visible: (entry.model.locked && !entry.model.canRepair && !entry.model.onDemand) || table.systemScope
                            name: "lock-keyhole"
                            size: Theme.iconSm
                            stroke: Theme.iconStroke
                            color: Theme.textSubtle
                            Accessible.role: Accessible.StaticText
                            Accessible.name: table.systemScope ? "Needs administrator" : entry.model.lockReason
                        }
                        Text {
                            visible: table.systemScope && entry.model.atBootText !== ""
                            text: entry.model.atBootText
                            textFormat: Text.PlainText
                            color: Theme.textMuted
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                        }
                        Item {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 1
                        }
                        // The row's menu, for whoever doesn't right-click: on the row under the pointer and
                        // on the cursor's row. (Start, Stop, Restart, the log and the file path live in it.)
                        GooseIconButton {
                            visible: !table.systemScope && (table.hoverKey === entry.model.rkey || entry.current)
                            size: "sm"
                            iconName: "ellipsis"
                            hint: "More actions"
                            focusPolicy: Qt.NoFocus
                            onClicked: {
                                table.currentRequested(entry.model.rkey);
                                table.menuRequested(entry.model.rkey, row, row.width - Theme.s6, row.height);
                            }
                        }
                    }
                }

                Component {
                    id: statusBadge
                    GooseBadge {
                        id: badge
                        size: "sm"
                        text: table.badgeIconOnly && (entry.model.statusIcon !== "" || entry.model.statusDot) ? "" : entry.model.statusText
                        tone: entry.model.statusTone
                        dot: entry.model.statusDot
                        iconName: entry.model.statusIcon
                        Accessible.name: entry.model.statusText
                        HoverHandler { id: badgeHover; enabled: badge.text === "" }
                        GooseToolTip {
                            text: entry.model.statusText
                            visible: badge.text === "" && badgeHover.hovered
                        }
                    }
                }
                Component {
                    id: statusText
                    Text {
                        text: entry.model.statusText
                        textFormat: Text.PlainText
                        leftPadding: table.showStatus ? 0 : Theme.s2
                        rightPadding: table.showStatus ? 0 : Theme.s4
                        color: Theme.textMuted
                        font.family: Theme.font
                        font.pixelSize: Theme.fontSmall
                        elide: Text.ElideRight
                    }
                }
            }
        }

        // Real pointer movement only (a scroll or a re-sort under a resting pointer clears the tint).
        HoverHandler {
            id: hover
            enabled: table.listShown
            onPointChanged: {
                const x = point.position.x, y = point.position.y;
                if (Math.abs(x - table.hoverX) < 1 && Math.abs(y - table.hoverY) < 1)
                    return;
                table.hoverX = x;
                table.hoverY = y;
                table.hoverKey = table.keyAtPoint(x, y + header.height);
            }
            onHoveredChanged: if (!hovered) table.hoverKey = ""
        }

        GooseToolTip {
            id: tip
            parent: body
            readonly property string wanted: table.hoverKey.length > 0 ? table.tipFor(table.hoverKey, table.hoverX) : ""
            text: wanted
            visible: wanted.length > 0 && !table.frozen
            x: Math.min(table.hoverX + Theme.s4, Math.max(0, body.width - implicitWidth))
            y: table.hoverY + Theme.s5
        }
    }

    // Before the first message: rows' shapes (an icon, a name, short figures, a switch).
    Column {
        visible: table.loading && table.errorText.length === 0
        anchors.top: header.bottom
        anchors.topMargin: Theme.s2
        width: parent.width
        Repeater {
            model: 8
            delegate: Item {
                id: placeholder
                required property int index
                width: table.width
                height: Theme.rowDense
                GooseSkeleton {
                    x: Theme.s3
                    anchors.verticalCenter: parent.verticalCenter
                    circle: false
                    width: Theme.iconMd
                    height: Theme.iconMd
                }
                GooseSkeleton {
                    x: Theme.s3 + Theme.iconMd + Theme.s3
                    anchors.verticalCenter: parent.verticalCenter
                    width: GooseMetrics.px(120 + (placeholder.index * 37) % 90)
                    height: Theme.s3
                }
                GooseSkeleton {
                    x: placeholder.width - table.trailingWidth + Theme.s2
                    anchors.verticalCenter: parent.verticalCenter
                    width: GooseMetrics.px(36)
                    height: GooseMetrics.px(20)
                    radius: height / 2
                }
            }
        }
    }

    // The sampler is gone: the reason and a way back.
    GooseEmptyState {
        visible: table.errorText.length > 0
        anchors.centerIn: parent
        width: Math.min(parent.width - 2 * Theme.s4, GooseMetrics.px(420))
        tone: "danger"
        iconName: "circle-alert"
        title: "Can't read system activity"
        body: table.errorText
        actionText: "Try again"
        actionIconName: "refresh-cw"
        onActionTriggered: table.retry()
    }

    // Nothing to list (a search, a filter, or an empty machine).
    GooseEmptyState {
        visible: !table.loading && table.errorText.length === 0 && table.empty
        anchors.centerIn: parent
        width: Math.min(parent.width - 2 * Theme.s4, GooseMetrics.px(420))
        compact: true
        iconName: table.emptyIcon
        title: table.emptyTitle
        body: table.emptyBody
        actionText: table.emptyActionText
        onActionTriggered: table.emptyAction()
    }
}
