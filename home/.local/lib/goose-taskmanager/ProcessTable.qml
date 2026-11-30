pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import "Model.js" as Model
import "style"

// The Apps and Processes table: a sticky sortable header over a ListView of dense rows, with the
// section headers (Agents, Apps, Background, System) inline. It owns the look and the pointer;
// TaskManager owns the data (a ListModel kept by a keyed diff, so delegates persist), the cursor
// (`currentKey`) and every action. Rows never take focus: the cursor is `currentKey`, driven by the
// keys TaskManager handles, as in the launcher.
//
// Columns follow the table's width: Apps drops Disk below px(640) and the Status column below
// px(700) (the status then shows as a badge at the end of the name, icon only below px(440));
// Processes drops Disk below px(640), User below px(760) (and under Mine, where it would repeat
// one name) and PID below px(480). Network shows from px(760), GPU from px(820) and GPU memory
// from px(900); the table's own width counts, so a docked Details panel narrows it. Positions are
// held by TaskManager while the pointer is over the list (`pointerInside`).
//
// A row that closed while the list was held stays as a placeholder (`gone`): the same row, the
// same height, inert (faded, its "Closed" badge at full strength), no figures, no tint, no tooltip, no menu.
// Processes can be a tree (`treeMode`): the rows' indent and chevron show the parents.
//
// Heat is the share of the machine, never of the busiest row: CPU against 100%, memory against the
// installed total (GooseTableRow draws the neutral tint; an idle machine shows none).
//
// Hover tints a row only while the pointer really moves: content that moves under a resting pointer
// (a scroll, a re-sort, rows coming or going) clears the tint instead of lighting the row that arrived.
Item {
    id: table

    property var rows: []                   // JS mirror of the model: Model.js flat rows
    property var model: null                // ListModel with the same rows
    property string mode: "apps"            // apps | processes
    property string currentKey: ""
    property string sortColumn: "cpu"
    property bool sortDescending: true
    property real memTotal: 0               // bytes; the memory heat's whole
    property bool loading: false            // before the first tick: skeleton rows
    property string errorText: ""           // the sampler is gone: an error state with Try again
    property string query: ""               // the search text, for the empty state
    property bool frozen: false
    property bool mineOnly: false           // Processes: only the user's (the User column would repeat one name)
    property bool treeMode: false           // Processes as a tree: every row keeps the disclosure's room
    property bool tcpOnly: false            // the network figures count TCP only (the Network column's tooltips say so)

    Accessible.role: Accessible.Table
    Accessible.name: mode === "apps" ? "Apps" : "Processes"

    readonly property bool pointerInside: hover.hovered
    readonly property bool showStatus: mode === "apps" && width >= GooseMetrics.px(700)
    readonly property bool showDisk: width >= GooseMetrics.px(640)
    readonly property bool showPid: width >= GooseMetrics.px(480)
    readonly property bool showUser: mode === "processes" && !mineOnly && width >= GooseMetrics.px(760)
    readonly property bool showNet: width >= GooseMetrics.px(760)
    readonly property bool showGpu: width >= GooseMetrics.px(820)
    readonly property bool showVram: width >= GooseMetrics.px(900)
    // The device columns on screen: the sampler only measures what is shown (TaskManager sends it).
    readonly property var deviceColumns: {
        const out = [];
        if (showNet) out.push("net");
        if (showGpu) out.push("gpu");
        if (showVram) out.push("vram");
        return out;
    }
    readonly property bool badgeIconOnly: width < GooseMetrics.px(440)
    readonly property int statusWidth: GooseMetrics.px(128)
    readonly property int cpuWidth: GooseMetrics.px(72)
    readonly property int memWidth: GooseMetrics.px(88)
    readonly property int diskWidth: GooseMetrics.px(88)
    readonly property int netWidth: GooseMetrics.px(88)
    readonly property int gpuWidth: GooseMetrics.px(72)
    readonly property int vramWidth: GooseMetrics.px(96)
    // What the columns after Memory take (the section label's trailing figures leave this room).
    readonly property real afterMemWidth: (showDisk ? diskWidth : 0) + (showNet ? netWidth : 0)
                                          + (showGpu ? gpuWidth : 0) + (showVram ? vramWidth : 0)
    readonly property int pidWidth: GooseMetrics.px(80)
    readonly property int userWidth: GooseMetrics.px(84)
    readonly property int visibleRows: Math.max(1, Math.floor(list.height / Theme.rowDense))
    readonly property bool empty: rows.length === 0
    readonly property bool listShown: !loading && errorText.length === 0 && !empty
    readonly property int count: list.count
    property string hoverKey: ""            // the row under a pointer that really moved
    property real hoverX: 0
    property real hoverY: 0

    signal sortRequested(string id)
    signal currentRequested(string key)     // a click: the cursor goes there
    signal toggleRequested(string key)      // a group's chevron or double click
    signal sectionToggled(string section)   // System's header
    signal menuRequested(string key, Item source, real x, real y)
    signal pointerMoved()                   // the pointer really moved over the list (rows hold still while it rests)
    signal retry()
    signal clearSearch()
    signal searchAllRequested()             // Processes with Mine on found nothing: look at everyone's

    function columnsFor() {
        const list = [{id: "name", label: "Name", width: 0, align: "left", sortable: true}];
        if (table.showStatus)
            list.push({id: "status", label: "Status", width: table.statusWidth, align: "left", sortable: false});
        if (table.mode === "processes") {
            if (table.showPid)
                list.push({id: "pid", label: "PID", width: table.pidWidth, align: "right", sortable: true});
            if (table.showUser)
                list.push({id: "user", label: "User", width: table.userWidth, align: "left", sortable: true});
        }
        list.push({id: "cpu", label: "CPU", width: table.cpuWidth, align: "right", sortable: true});
        list.push({id: "mem", label: "Memory", width: table.memWidth, align: "right", sortable: true});
        if (table.showDisk)
            list.push({id: "disk", label: "Disk", width: table.diskWidth, align: "right", sortable: true});
        if (table.showNet)
            list.push({id: "net", label: "Network", width: table.netWidth, align: "right", sortable: true});
        if (table.showGpu)
            list.push({id: "gpu", label: "GPU", width: table.gpuWidth, align: "right", sortable: true});
        if (table.showVram)
            list.push({id: "vram", label: "GPU memory", width: table.vramWidth, align: "right", sortable: true});
        return list;
    }

    // The cells after the name (and status): the same widths and order as the header's. A placeholder
    // (gone) has none of its figures; a figure the sampler did not give (-1) shows nothing, never a dash.
    function cellsFor(cpu, mem, disk, pid, user, net, gpu, vram, gone) {
        const cells = [];
        if (table.mode === "processes") {
            if (table.showPid)
                cells.push({text: String(pid), width: table.pidWidth, align: "right", muted: true});
            if (table.showUser)
                cells.push({text: user, width: table.userWidth, align: "left", muted: true});
        }
        // Heat: the share of the machine. Idle CPU figures recede.
        cells.push({text: gone ? "" : GooseStyle.percent(cpu), width: table.cpuWidth, align: "right",
                    heat: gone ? 0 : Math.max(0, Math.min(1, cpu / 100)), muted: cpu < 0.05});
        cells.push({text: gone ? "" : GooseStyle.bytes(mem), width: table.memWidth, align: "right",
                    heat: !gone && table.memTotal > 0 ? Math.max(0, Math.min(1, mem / table.memTotal)) : 0});
        if (table.showDisk)
            cells.push({text: disk >= 1024 ? GooseStyle.rate(disk) : "", width: table.diskWidth, align: "right", muted: true});
        if (table.showNet)
            cells.push({text: net >= 1024 ? GooseStyle.rate(net) : "", width: table.netWidth, align: "right", muted: true});
        if (table.showGpu)
            cells.push({text: gpu >= 0.05 ? GooseStyle.percent(gpu) : "", width: table.gpuWidth, align: "right",
                        heat: gpu > 0 ? Math.min(1, gpu / 100) : 0});
        if (table.showVram)
            cells.push({text: vram > 0 ? GooseStyle.bytes(vram) : "", width: table.vramWidth, align: "right", muted: true});
        return cells;
    }

    function indexOfKey(key) { return Model.indexOfKey(table.rows, key); }

    // The delegate for a key, or null when it is not built (scrolled far away).
    function itemForKey(key) {
        const index = indexOfKey(key);
        return index >= 0 ? list.itemAtIndex(index) : null;
    }

    // The ListView's own row item (the GooseTableRow) for a key, for a menu to open on.
    function rowItemForKey(key) {
        const entry = itemForKey(key);
        return entry ? entry.rowItem : null;
    }

    // Scrolls the cursor's row into view; a section header just above it comes too.
    function reveal(key) {
        const index = indexOfKey(key);
        if (index < 0)
            return;
        if (index > 0 && table.rows[index - 1].kind === "header")
            list.positionViewAtIndex(index - 1, ListView.Contain);
        list.positionViewAtIndex(index, ListView.Contain);
    }

    // Where the view stands, for a change of the list the user asked for (a section or group opens
    // or closes): the first row on screen and how far it sits below the top, and whether the view is
    // at the bottom. Qt's ListView jumps to the top when every row on screen goes away.
    function viewAnchor() {
        const index = list.indexAt(Theme.s4, list.contentY + 2);
        const item = index >= 0 ? list.itemAtIndex(index) : null;
        return {key: index >= 0 && index < table.rows.length ? table.rows[index].rkey : "",
                offset: item ? item.y - list.contentY : 0,
                atEnd: list.contentHeight > list.height && list.contentY + list.height >= list.originY + list.contentHeight - Theme.s2, contentHeight: list.contentHeight};
    }

    // Puts the view back: the same first row at the same place; a list that shrank under a view at
    // the bottom stays at the bottom.
    function restoreAnchor(anchor) {
        list.forceLayout();
        const index = anchor.key !== "" ? indexOfKey(anchor.key) : -1;
        if (anchor.atEnd && list.contentHeight < anchor.contentHeight) {
            list.positionViewAtEnd();
        } else if (index >= 0) {
            let item = list.itemAtIndex(index);
            if (!item) {
                list.positionViewAtIndex(index, ListView.Beginning);
                item = list.itemAtIndex(index);
            }
            if (item && Math.abs(item.y - list.contentY - anchor.offset) > 1) {
                list.contentY = item.y - anchor.offset;
                if (list.contentHeight > list.height && list.contentY + list.height > list.originY + list.contentHeight)
                    list.positionViewAtEnd();
            }
        }
    }

    function keyAtPoint(x, y) {
        const point = list.mapFromItem(table, x, y);
        const index = list.indexAt(point.x, point.y + list.contentY);
        return index >= 0 && index < table.rows.length ? table.rows[index].rkey : "";
    }

    // The columns after Memory, from the right edge in, as {id, width}.
    function zonesFromRight() {
        const zones = [];
        if (table.showVram) zones.push({id: "vram", width: table.vramWidth});
        if (table.showGpu) zones.push({id: "gpu", width: table.gpuWidth});
        if (table.showNet) zones.push({id: "net", width: table.netWidth});
        if (table.showDisk) zones.push({id: "disk", width: table.diskWidth});
        zones.push({id: "mem", width: table.memWidth});
        return zones;
    }

    function tipFor(key, x) {
        const index = indexOfKey(key);
        if (index < 0)
            return "";
        const row = table.rows[index];
        if (row.kind === "header" || row.gone)
            return "";
        const point = list.mapFromItem(table, x, 0);
        const fromRight = list.width - point.x;
        const fmt = {rate: GooseStyle.rate, percent: GooseStyle.percent};
        let edge = 0;
        const zones = table.zonesFromRight();
        for (let i = 0; i < zones.length; ++i) {
            edge += zones[i].width;
            if (fromRight > edge - zones[i].width && fromRight <= edge) {
                // The Memory column's figure is private memory: say so.
                const text = zones[i].id === "mem" ? "Private memory"
                           : zones[i].id === "net" ? Model.netTip(row, fmt, table.tcpOnly)
                           : zones[i].id === "gpu" ? Model.gpuTip(row, fmt)
                           : zones[i].id === "vram" ? Model.vramTip(row) : "";
                return text.length > 0 ? text : row.cmd;
            }
        }
        return row.cmd;
    }

    // Rows that come, go or move under a resting pointer clear the hover tint (as a scroll does):
    // the row now under the pointer was not chosen by it.
    // A change below the hovered row leaves it under the pointer: only a change at or above it clears.
    function hoverIndexNow() {
        if (table.hoverKey === "" || !table.model)
            return -1;
        for (let i = 0; i < table.model.count; ++i)
            if (table.model.get(i).rkey === table.hoverKey)
                return i;
        return -1;
    }
    Connections {
        target: table.model
        ignoreUnknownSignals: true
        // Inserted at `first`: the hovered row moved down when it now sits after it.
        function onRowsInserted(index, first, last) {
            if (table.hoverKey !== "" && first < table.hoverIndexNow())
                table.hoverKey = "";
        }
        // Removed from `first`: the hovered row itself went, or it sat after the removed rows.
        function onRowsRemoved(index, first, last) {
            if (table.hoverKey === "")
                return;
            const at = table.hoverIndexNow();
            if (at < 0 || at >= first)
                table.hoverKey = "";
        }
        // Moved: everything from the first row touched may have changed places.
        function onRowsMoved(source, start, end, destination, row) {
            if (table.hoverKey !== "" && table.hoverIndexNow() >= Math.min(start, row))
                table.hoverKey = "";
        }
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

        // The Network heading says what is counted while the helper only sees TCP.
        HoverHandler { id: headerHover; enabled: table.showNet && table.tcpOnly }
        GooseToolTip {
            readonly property real netEnd: header.width - (table.showVram ? table.vramWidth : 0) - (table.showGpu ? table.gpuWidth : 0)
            readonly property bool overNet: headerHover.hovered && headerHover.point.position.x > netEnd - table.netWidth
                                            && headerHover.point.position.x <= netEnd
            visible: overNet
            text: Model.TCP_ONLY_TEXT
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
            // The pointer picks nothing by itself; the cursor moves only by click or key.
            interactive: contentHeight > height
            footer: Item { width: 1; height: Theme.s2 }
            // Every section label is the same height wherever it sits (a label whose height depends on
            // its index leaves stale delegates drawn over live rows when rows go). So the first label's
            // extra top room is cut off here instead.
            topMargin: table.mode === "apps" ? Theme.s1 - Theme.s4 : 0
            ScrollBar.vertical: GooseScrollBar {}
            onContentYChanged: table.hoverKey = ""
            // Scrolling is activity too: the rows hold still for another 30 s after it.
            onMovementStarted: table.pointerMoved()

            delegate: Item {
                id: entry
                required property int index
                required property string rkey
                required property string kind
                required property string section
                required property int indent
                required property string title
                required property string sub
                required property string iconName
                required property real cpu
                required property real mem
                required property real disk
                required property real net
                required property real gpu
                required property real vram
                required property bool gone
                required property bool contextOnly
                required property int pid
                required property string user
                required property string statusKind
                required property string statusText
                required property bool expandable
                required property bool expanded
                required property bool ending
                required property int hcount
                required property bool collapsible
                required property bool collapsed

                readonly property bool isHeader: kind === "header"
                readonly property bool current: table.currentKey === rkey
                readonly property Item rowItem: row
                readonly property bool showsState: statusKind !== "" && statusKind !== "ending"
                // Whole pixels, so the rows under a label stay crisp.
                readonly property int labelHeight: isHeader ? Math.ceil(headerLoader.implicitHeight) : 0

                width: ListView.view ? ListView.view.width : 0
                height: isHeader ? labelHeight : row.height

                // A section label: "Apps  12". System's opens and closes, and while closed it shows
                // what the section uses (a culprit may hide in it).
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
                        title: entry.title
                        count: entry.hcount
                        countInline: true
                        countLabel: entry.hcount + (entry.hcount === 1 ? " item" : " items")
                        clickable: entry.collapsible
                        expanded: !entry.collapsed
                        current: entry.current
                        onClicked: {
                            table.currentRequested(entry.rkey);
                            table.sectionToggled(entry.section);
                        }
                        trailing: Row {
                            visible: entry.collapsible && entry.collapsed
                            Text {
                                width: table.cpuWidth
                                horizontalAlignment: Text.AlignRight
                                text: GooseStyle.percent(entry.cpu)
                                textFormat: Text.PlainText
                                color: Theme.textMuted
                                font.family: Theme.font
                                font.pixelSize: Theme.fontSmall
                                font.features: { "tnum": 1 }
                            }
                            Text {
                                width: table.memWidth
                                horizontalAlignment: Text.AlignRight
                                text: GooseStyle.bytes(entry.mem)
                                textFormat: Text.PlainText
                                color: Theme.textMuted
                                font.family: Theme.font
                                font.pixelSize: Theme.fontSmall
                                font.features: { "tnum": 1 }
                            }
                            Item {
                                visible: table.afterMemWidth > 0
                                width: table.afterMemWidth
                                height: 1
                            }
                        }
                    }
                }

                GooseTableRow {
                    id: row
                    visible: !entry.isHeader
                    hoverEnabled: false
                    // A placeholder takes no click, no hover and no menu; it fades but keeps its status at full strength.
                    inert: entry.gone
                    iconName: entry.iconName
                    title: entry.title
                    // A closed app has nothing live to say (its window count, its window title).
                    subtitle: entry.gone ? "" : entry.sub
                    indent: entry.indent
                    expandable: entry.expandable
                    expanded: entry.expanded
                    reserveDisclosure: table.mode === "apps" || table.treeMode
                    current: entry.current
                    dimmed: entry.ending
                    subtleTitle: entry.contextOnly
                    previewState: !entry.gone && table.hoverKey === entry.rkey ? "hover" : ""
                    statusWidth: table.showStatus ? table.statusWidth : 0
                    statusText: entry.statusText
                    cells: table.cellsFor(entry.cpu, entry.mem, entry.disk, entry.pid, entry.user,
                                          entry.net, entry.gpu, entry.vram, entry.gone)
                    onClicked: table.currentRequested(entry.rkey)
                    onDoubleClicked: if (entry.expandable) table.toggleRequested(entry.rkey)
                    onToggled: {
                        table.currentRequested(entry.rkey);
                        table.toggleRequested(entry.rkey);
                    }
                    onContextMenuRequested: (x, y) => table.menuRequested(entry.rkey, row, x, y)

                    // The status: a badge (a column, or at the end of the name when there is no
                    // column; icon only when the table is narrow), or a spinner while the row is being ended.
                    status: Loader {
                        active: entry.statusKind !== ""
                        sourceComponent: Row {
                            spacing: Theme.s2
                            GooseBadge {
                                id: badge
                                readonly property string glyph: entry.statusKind === "waiting" ? "user-round"
                                                              : entry.statusKind === "paused" ? "pause"
                                                              : entry.statusKind === "zombie" ? "triangle-alert"
                                                              : entry.statusKind === "diskwait" ? "hourglass"
                                                              : entry.statusKind === "gone" ? "x" : ""
                                readonly property bool working: entry.statusKind === "working"
                                // A narrow table keeps only what has a mark; Idle (no mark) goes.
                                visible: entry.showsState && (!table.badgeIconOnly || glyph !== "" || working)
                                anchors.verticalCenter: parent.verticalCenter
                                size: "sm"
                                text: table.badgeIconOnly ? "" : entry.statusText
                                tone: working ? "accent"
                                    : entry.statusKind === "waiting" || entry.statusKind === "zombie" ? "warning" : "neutral"
                                dot: working
                                iconName: glyph
                                Accessible.name: entry.statusText
                                HoverHandler { id: badgeHover; enabled: table.badgeIconOnly }
                                GooseToolTip {
                                    text: entry.statusText
                                    visible: table.badgeIconOnly && badgeHover.hovered
                                }
                            }
                            GooseSpinner {
                                visible: entry.statusKind === "ending"
                                anchors.verticalCenter: parent.verticalCenter
                                size: Theme.iconXs
                            }
                            Text {
                                visible: entry.statusKind === "ending"
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Ending"
                                textFormat: Text.PlainText
                                color: Theme.textMuted
                                font.family: Theme.font
                                font.pixelSize: Theme.fontSmall
                            }
                        }
                    }
                }
            }
        }

        // Real pointer movement only (a scroll or a re-sort under a resting pointer clears the
        // tint, see onContentYChanged).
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
                table.pointerMoved();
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

    // Before the first tick: rows' shapes, where the rows' parts will be (the icon after the
    // disclosure room, the name, and short figures ending on the CPU and Memory columns).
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
                readonly property real disclosure: table.mode === "apps" ? Theme.iconSm + Theme.s2 : 0
                readonly property real figuresEnd: table.width - Theme.s3 - table.afterMemWidth
                width: table.width
                height: Theme.rowDense
                GooseSkeleton {
                    x: Theme.s3 + placeholder.disclosure
                    anchors.verticalCenter: parent.verticalCenter
                    circle: false
                    width: Theme.iconMd
                    height: Theme.iconMd
                }
                GooseSkeleton {
                    x: Theme.s3 + placeholder.disclosure + Theme.iconMd + Theme.s3
                    anchors.verticalCenter: parent.verticalCenter
                    width: GooseMetrics.px(120 + (placeholder.index * 37) % 90)
                    height: Theme.s3
                }
                GooseSkeleton {
                    x: placeholder.figuresEnd - table.memWidth - width
                    anchors.verticalCenter: parent.verticalCenter
                    width: GooseMetrics.px(24)
                    height: Theme.s3
                }
                GooseSkeleton {
                    x: placeholder.figuresEnd - width
                    anchors.verticalCenter: parent.verticalCenter
                    width: GooseMetrics.px(36)
                    height: Theme.s3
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

    // A search that finds nothing. With Mine on, the match may be someone else's process: say so,
    // and offer to look at everyone's.
    GooseEmptyState {
        id: nothingFound
        readonly property bool mineOnly: table.mode === "processes" && table.mineOnly
        readonly property string quoted: "\u201c" + (table.query.length > 40 ? table.query.slice(0, 40) + "\u2026" : table.query) + "\u201d"
        visible: !table.loading && table.errorText.length === 0 && table.empty && table.query.length > 0
        anchors.centerIn: parent
        width: Math.min(parent.width - 2 * Theme.s4, GooseMetrics.px(420))
        compact: true
        iconName: "search"
        title: "No matches"
        body: mineOnly ? "None of your processes match " + quoted + "." : "Nothing running matches " + quoted + "."
        actionText: mineOnly ? "Search all processes" : "Clear search"
        onActionTriggered: mineOnly ? table.searchAllRequested() : table.clearSearch()
    }
}
