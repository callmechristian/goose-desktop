pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import "Model.js" as Model
import "style"

// GoOSe Task Manager, host-agnostic: main.qml puts it in a FloatingWindow, a fixture in a plain
// window. A sidebar (Apps, Processes, Startup, Services and the five Performance resources) and a page.
//
// Data comes as JSON lines from sampler.py through SamplerBridge, into receive(). With
// testMode (a fixture or a test) nothing is started: `sample` ({hello, tick}, {hello, ticks}, or a
// list of messages or lines) goes through the same receive(). Everything that decides what to show
// is in Model.js; this file wires it: the two row lists (one ListModel each, kept by a keyed diff so
// delegates persist), the cursor, search, sorting, history buffers, the context menu and the
// actions (EndTaskFlow), and the keyboard.
//
// Order changes are rationed: values update every tick, but rows re-sort at most every 2 s, and not
// while the pointer is over the list, Ctrl is held (the list is "frozen"), a menu or dialog is open,
// or a key moved the cursor in the last 3 s (holdOrder). While a list is held, a row that closes stays
// as a "Closed" placeholder and a new one waits at the end (Model.holdRows; holdPlaceholders). The two
// differ in one thing: a pointer that has rested over the list for 30 s lets the placeholders go and the
// newcomers in, but never re-sorts the rows under it; only the pointer leaving (or a sort, a search) does.
//
// Details: the panel for the cursor's row (Alt+Enter, or the menu's Details) is docked at px(1000)
// wide or more, else a popup on the row; it asks the sampler (op "details") on a cursor change and every
// 3 s, apart from the view. Startup and Services are pages of their own (StartupPage, ServicesPage); this
// file keeps their latest messages (startupData, servicesData, journalData) and sends their requests
// (request(op)); results that are not the end flow's come out as resultReceived. The header carries the
// Services search, the Mine | System scope and the filter, bound to the page (searchText, scope, filter).
// A page the sampler does not offer (hello.features) is skipped by go() and shows a message.
//
// Fixture hooks (all optional, all work in testMode): page, currentKey, expandedKeys, searchText, errorOverride,
// mineOnly, showKernel, treeMode, rangeSeconds, collapsedSections, sortApps/sortProcs, freezeOverride;
// functions openContextMenuFor(key), showForceQuit(key), showStopAgent(key), showRestartService(key),
// showToast(text, tone), showEndingNotice(key), markEnding(key), setSearch(text), expand(key, open),
// showDetails(key, reply).
Item {
    id: tm

    // ---- Host and test hooks
    property bool testMode: false
    property var sample: null               // {hello, tick} | {hello, ticks: []} | [message or line, ...]
    property string page: "apps"            // apps | processes | startup | services | perf:cpu | perf:memory | perf:gpu | perf:disk | perf:network
    property string user: Quickshell.env("USER") || ""   // whose processes can be ended
    // The sampler to run: sampler.py beside this file unless a host (a fixture) names another.
    property string samplerScript: decodeURIComponent(String(Qt.resolvedUrl("sampler.py")).replace(/^file:\/\//, ""))
    property bool freezeOverride: false     // show the frozen state without Ctrl (fixtures)
    signal closeRequested()

    // ---- View state
    property string currentKey: ""          // the cursor's row key (Model rkey)
    property var expandedKeys: ({})         // {groupKey: true}
    property var searchCollapsed: ({})      // {groupKey: true}: groups closed during a search (they open by themselves)
    property var collapsedSections: ({system: true})
    property var sortApps: ({column: "cpu", descending: true})
    property var sortProcs: ({column: "cpu", descending: true})
    property string searchText: ""
    property bool mineOnly: true
    property bool showKernel: false
    property bool treeMode: false           // Processes as a tree of parents and children (Flat | Tree)
    property var treeExpanded: ({})         // {Model.treeKey: true | false}: a node opened or closed by hand
    property int rangeSeconds: 60           // the graphs' window: 60, 300 or 3600
    property string servicesScope: "user"   // the Services page: user | system (the sampler is told)

    // ---- Data (what the sampler last said)
    property var hello: null
    property var sys: null
    property var tickGroups: []
    property var tickProcs: []
    property bool loaded: false             // a tick with `sys` has arrived
    property bool groupsSeen: false
    property bool procsSeen: false
    property int seq: 0
    property double tickAt: 0
    property var hist: ({})                 // series name -> ring buffer (3600 samples, one hour)
    property int histRev: 0                 // bumped when the graphs should redraw
    property var entries: []                // the sidebar's five resources, with sparkline values
    property var startupData: null          // the latest {t: "startup"} message (Startup page)
    property var servicesData: null         // the latest {t: "services"} message (Services page)
    property var journalData: null          // the latest {t: "journal"} reply (the Services journal dialog)
    property int requestsSent: 0            // ids for request()
    signal resultReceived(var msg)          // a {t: "result"} that is not the end flow's: the pages' own requests

    // ---- Rows: the JS mirror and the ListModel of each table
    property var appsRows: []
    property var procRows: []
    property int runningCount: 0
    property int runningTotal: 0            // all running apps, whatever the search
    property int processCount: 0
    property int processTotal: 0            // processes before the search (and, with Mine, all users')
    property int processesAll: 0            // the sampler's count of every non-kernel process (all users)
    property var currentRow: null
    property bool cursorEnded: false        // the cursor's row was ended: no neighbour takes the cursor

    readonly property bool isList: page === "apps" || page === "processes"
    readonly property bool isPerf: page.indexOf("perf:") === 0
    readonly property bool isSystemPage: page === "startup" || page === "services"
    // The Startup or Services page that is showing (its Loader's item), else null.
    readonly property var systemItem: page === "startup" ? startupLoader.item : page === "services" ? servicesLoader.item : null
    readonly property bool narrow: width > 0 && width < GooseMetrics.px(760)
    // The Services filter: the page's own model (filterModel) when it has one, else the four it always had.
    readonly property var servicesFilterModel: systemItem && Model.isList(systemItem.filterModel) && systemItem.filterModel.length > 0
        ? Model.listOf(systemItem.filterModel)
        : [{id: "all", label: "All"}, {id: "running", label: "Running"}, {id: "failed", label: "Failed"},
           {id: "enabled", label: "Starts automatically"}]
    readonly property int filterIndex: {
        const current = systemItem ? String(systemItem.filter || "all") : "all";
        for (let i = 0; i < servicesFilterModel.length; ++i)
            if (servicesFilterModel[i].id === current)
                return i;
        return 0;
    }
    // The sampler's backends (hello.features). While hello is unknown the pages are assumed there (they
    // show their loading state); a sampler that names its features and leaves one out has no such page.
    readonly property bool featuresKnown: hello !== null && Model.isList(hello.features)
    readonly property bool startupAvailable: !featuresKnown || Model.listOf(hello.features).indexOf("startup") >= 0
    readonly property bool servicesAvailable: !featuresKnown || Model.listOf(hello.features).indexOf("services") >= 0
    readonly property bool systemUnavailable: (page === "startup" && !startupAvailable) || (page === "services" && !servicesAvailable)
    // The network figures count TCP only until the eBPF helper is in.
    readonly property bool tcpOnly: hello !== null && hello.netacct !== "ebpf"
    readonly property bool treeShown: treeMode && page === "processes"
    readonly property real memTotal: hello && hello.mem_total > 0 ? hello.mem_total : 0
    property string errorOverride: ""       // fixtures: show the error state
    readonly property string errorText: errorOverride !== "" ? errorOverride : (bridge.failed ? bridge.error : "")
    readonly property var activeRows: page === "apps" ? appsRows : page === "processes" ? procRows : []
    readonly property bool searching: Model.parseTerms(searchText).length > 0
    readonly property var fmt: ({bytes: GooseStyle.bytes, rate: GooseStyle.rate, percent: GooseStyle.percent,
                                 frequency: GooseStyle.frequency, duration: GooseStyle.duration,
                                 relativeTime: GooseStyle.relativeTime})
    readonly property bool shown: Window.window ? Window.window.visible : true
    // The table that is showing has rows (not loading, not an error, not empty).
    readonly property bool listShown: page === "apps" ? appsPage.table.listShown
                                    : page === "processes" ? procsPage.table.listShown : false

    // Ctrl held (the list is "frozen", not paused: Pause is the SIGSTOP action): the lists stop moving and updating, so a click can be aimed.
    property bool ctrlHeld: false
    property bool ctrlFrozen: false
    readonly property bool frozen: freezeOverride || ctrlFrozen
    readonly property bool pointerHeld: page === "apps" ? appsPage.pointerInside : page === "processes" ? procsPage.pointerInside : false
    property bool keyHold: false            // a key moved the cursor lately: rows stay where they are
    // The pointer rested over the list for 30 s without a move, a scroll or a key: the placeholders go
    // and the newcomers settle (holdPlaceholders). The order is another matter (holdOrder).
    property bool restExpired: false
    // Rows keep their order: nothing re-sorts while the pointer is over the list, however long it rests.
    readonly property bool holdOrder: frozen || pointerHeld || keyHold || ctxMenu.visible || flow.dialogOpen
    // Closed rows stay as placeholders and newcomers wait: the same, but a rested pointer lets go.
    readonly property bool holdPlaceholders: frozen || (pointerHeld && !restExpired) || keyHold || ctxMenu.visible || flow.dialogOpen
    property bool resortDue: false
    property var appsRank: null
    property var procRank: null
    property var pending: null              // the latest tick, kept while frozen
    property string sentSignature: ""
    property var fedSample: null

    readonly property var pageTitles: ({"apps": "Apps", "processes": "Processes", "startup": "Startup", "services": "Services",
                                        "perf:cpu": "CPU", "perf:memory": "Memory",
                                        "perf:gpu": "GPU", "perf:disk": "Disk", "perf:network": "Network"})
    readonly property string pageTitle: pageTitles[page] || "Apps"
    // The longest caption the list page can show ("148 of 148 processes"): the header keeps the title
    // cell this wide, so a search that changes the caption never moves or resizes the search field.
    readonly property string captionReserve: {
        const d = n => String(n).replace(/\d/g, "8");
        if (page === "apps") return d(runningTotal) + " of " + d(runningTotal) + " running";
        if (page === "processes") return d(Math.max(processTotal, 100)) + " of " + d(Math.max(processTotal, 100)) + " processes";
        return "";
    }
    readonly property string pageCaption: {
        if (isSystemPage)
            return systemItem ? systemItem.caption : "";    // Startup and Services say their own summary
        if (page === "apps")
            return loaded || groupsSeen ? Model.appsCaption(runningCount, runningTotal, searching) : "";
        if (page === "processes")
            return procsSeen ? Model.processesCaption(processCount, processTotal, searching) : "";
        return Model.pageCaption(page, hello, fmt);
    }

    // ---- Public functions

    // Sampler messages enter here: a line, or an object (a sample).
    function receive(input) {
        const m = Model.parseMessage(input);
        if (!m)
            return;
        if (m.t === "hello")
            applyHello(m);
        else if (m.t === "tick")
            applyTick(m);
        else if (m.t === "result") {
            if (flow.requests[m.id] !== undefined)
                flow.handleResult(m);
            else
                resultReceived(m);
        } else if (m.t === "details")
            applyDetails(m);
        else if (m.t === "startup")
            startupData = m;
        else if (m.t === "services")
            servicesData = m;
        else if (m.t === "journal")
            journalData = m;
    }

    // A request of a page (Startup, Services) to the sampler: the command with a fresh id added.
    // Returns the id, or "" when the sampler is not there (the page says so). The answer is a
    // {t: "result", id, ok, error, alive} on resultReceived, or the page's own message (journal).
    function request(command) {
        requestsSent += 1;
        const id = "u" + requestsSent;
        const sent = {};
        for (const key in command)
            sent[key] = command[key];
        sent.id = id;
        const ok = testMode ? true : bridge.send(sent);
        return ok ? id : "";
    }

    // The latest history window of a series for a graph. Pass histRev, so the binding refreshes.
    // With `bins` the window is reduced to that many points (Model.downsample; mode "max" keeps
    // spikes, "mean" averages): an hour of samples is 3600, a graph needs a few hundred.
    function series(name, count, rev, bins, mode) {
        return bins > 0 ? Model.windowOf(hist, name, count, bins, mode || "max") : Model.tail(hist, name, count);
    }

    // Is this page one the sampler offers? Startup and Services need its backend (hello.features).
    function pageAvailable(target) {
        if (target === "startup") return startupAvailable;
        if (target === "services") return servicesAvailable;
        return true;
    }

    // To a page. One the sampler does not offer is skipped: the page stays where it is.
    function go(target) {
        if (!pageAvailable(target))
            return;
        if (page !== target)
            page = target;
        canvas.forceActiveFocus();
    }

    // The pointer moved over the list, the list was scrolled or a key was pressed: the placeholders stay
    // for another 30 s.
    function noteActivity() {
        restExpired = false;
        restTimer.restart();
    }

    // A key move says where the cursor is to a screen reader (the focus stays on the canvas).
    function setCurrent(key, fromPointer) {
        currentKey = key;
        currentRow = rowFor(key);
        cursorEnded = false;
        if (fromPointer)
            canvas.forceActiveFocus();
        else if (currentRow && typeof Accessible.announce === "function")
            Accessible.announce(Model.describeRow(currentRow, fmt));
    }

    function rowFor(key) {
        const rows = activeRows;
        const index = Model.indexOfKey(rows, key);
        return index >= 0 ? rows[index] : null;
    }

    function holdForKeys() {
        keyHold = true;
        keyHoldTimer.restart();
    }

    function moveCursor(move) {
        holdForKeys();
        const table = activeTable();
        const next = Model.moveCursor(activeRows, currentKey, move, table ? table.visibleRows - 1 : 8);
        if (next !== currentKey)
            setCurrent(next, false);
        if (table)
            table.reveal(currentKey);
    }

    function activeTable() {
        return page === "apps" ? appsPage.table : page === "processes" ? procsPage.table : null;
    }

    function toggleExpand(key) {
        const row = rowFor(key);
        if (!row)
            return;
        if (row.kind === "header") {
            if (row.collapsible)
                toggleSection(row.section);
            return;
        }
        if (row.kind === "group" && row.expandable)
            expand(row.gkey, !row.expanded);
        else if (row.kind === "proc" && treeShown && row.expandable)
            expandTree([Model.treeKey(row)], !row.expanded);
    }

    // Opens or closes tree nodes (Model.treeKey keys), as the user asked: no held rows for this one
    // (a placeholder must not keep a row open that the user closed).
    function expandTree(keys, open) {
        const next = {};
        for (const key in treeExpanded)
            next[key] = treeExpanded[key];
        for (let i = 0; i < keys.length; ++i)
            next[keys[i]] = open;
        const table = activeTable();
        const anchor = table ? table.viewAnchor() : null;
        treeExpanded = next;
        // During a search the tree opens by itself: a node closed by hand stays closed for the search.
        if (searchingNow()) {
            const closed = {};
            for (const key in searchCollapsed)
                closed[key] = true;
            for (let i = 0; i < keys.length; ++i) {
                if (open)
                    delete closed[keys[i]];
                else
                    closed[keys[i]] = true;
            }
            searchCollapsed = closed;
        }
        refreshRows(false, true);
        if (anchor)
            table.restoreAnchor(anchor);
        reveal(currentKey);
    }

    // `*` and Shift+Right on a tree row: every node under it opens (the sampler's list knows the
    // nodes that are closed and not in the rows yet).
    function expandSubtree() {
        const row = currentRow;
        if (!row || row.kind !== "proc" || !treeShown)
            return;
        holdForKeys();
        expandTree(Model.treeSubtreeKeys(tickProcs, row.pid), true);
    }

    // During a search a group may open by itself (a process in it matches): closing it is then
    // remembered for the search, and opening it forgets that.
    function expand(groupKey, open) {
        const next = {};
        for (const key in expandedKeys)
            next[key] = true;
        if (open)
            next[groupKey] = true;
        else
            delete next[groupKey];
        const table = activeTable();
        const anchor = table ? table.viewAnchor() : null;
        expandedKeys = next;
        if (searchingNow()) {
            const closed = {};
            for (const key in searchCollapsed)
                closed[key] = true;
            if (open)
                delete closed[groupKey];
            else
                closed[groupKey] = true;
            searchCollapsed = closed;
        }
        sendView();
        refreshRows(false, true);
        if (anchor)
            table.restoreAnchor(anchor);
        reveal(currentKey);
    }

    function toggleSection(section) {
        const next = {};
        for (const key in collapsedSections)
            next[key] = collapsedSections[key];
        next[section] = !next[section];
        const table = activeTable();
        const anchor = table ? table.viewAnchor() : null;
        collapsedSections = next;
        refreshRows(false, true);
        if (anchor)
            table.restoreAnchor(anchor);
        reveal(currentKey);
    }

    // Right and Left on the cursor: open, or close, or step to the parent group (or, in the tree,
    // the parent process).
    function arrow(direction) {
        const row = currentRow;
        if (!row || !(page === "apps" || treeShown))
            return;
        holdForKeys();
        if (row.kind === "header") {
            if (row.collapsible && (direction > 0) === row.collapsed)
                toggleSection(row.section);
        } else if (treeShown) {
            if (direction > 0 && row.expandable && !row.expanded)
                expandTree([Model.treeKey(row)], true);
            else if (direction < 0 && row.expanded)
                expandTree([Model.treeKey(row)], false);
            else if (direction < 0)
                stepToParent(row);
        } else if (direction > 0) {
            if (row.kind === "group" && row.expandable && !row.expanded)
                expand(row.gkey, true);
        } else if (row.kind === "group" && row.expanded) {
            expand(row.gkey, false);
        } else if (row.kind === "member") {
            setCurrent("g:" + row.gkey, false);
            const table = activeTable();
            if (table)
                table.reveal(currentKey);
        }
    }

    // The cursor goes to the row's parent in the tree: the nearest row above with less indent.
    function stepToParent(row) {
        const rows = activeRows;
        for (let i = Model.indexOfKey(rows, row.rkey) - 1; i >= 0; --i) {
            if (rows[i].kind === "proc" && rows[i].indent < row.indent && !rows[i].gone) {
                setCurrent(rows[i].rkey, false);
                const table = activeTable();
                if (table)
                    table.reveal(currentKey);
                return;
            }
        }
    }

    function sortBy(id) {
        const list = page === "apps";
        const now = list ? sortApps : sortProcs;
        const next = now.column === id ? {column: id, descending: !now.descending}
                                       : {column: id, descending: Model.defaultDescending(id)};
        if (list)
            sortApps = next;
        else
            sortProcs = next;
        refreshRows(true);
    }

    function setSearch(text) { searchText = text; }
    function clearSearch() {
        searchText = "";
        canvas.forceActiveFocus();
    }
    // The header's search: the lists' (searchText) and Services' (the page's own searchText).
    readonly property bool servicesShown: page === "services" && servicesAvailable
    readonly property bool hasSearch: isList || servicesShown
    readonly property string fieldText: servicesShown ? (systemItem ? String(systemItem.searchText || "") : "") : searchText
    function focusSearch() {
        if (!hasSearch)
            return;
        searchField.forceActiveFocus(Qt.ShortcutFocusReason);
        searchField.selectAll();
    }
    // Clears the search that is showing (the list's, or Services') and hands the keyboard back.
    function clearShownSearch() {
        if (servicesShown) {
            if (systemItem)
                systemItem.searchText = "";
            canvas.forceActiveFocus();
        } else {
            clearSearch();
        }
    }

    function retry() { bridge.retry(); }

    function showToast(text, tone) { toast.show(text, tone); }

    // Keys and the header button.
    function endCurrent() { flow.endTask(currentRow); }
    function forceCurrent() { flow.forceQuit(currentRow); }

    function openMenu(key, source, x, y) {
        setCurrent(key, false);
        const row = rowFor(key);
        // A header has no menu, nor has a placeholder (the row closed while the list was held).
        if (!row || row.kind === "header" || row.gone)
            return;
        menuRow = row;
        menuInfo = Model.menuState(row, {tree: treeShown});
        // The menu belongs to the window, not to the row it opened on: when that row goes away
        // the menu (and the focus it hands back) must not go with it.
        const at = (source || tm).mapToItem(tm, x, y);
        ctxMenu.popup(tm, at.x, at.y);
    }

    function openMenuForCurrent() {
        const table = activeTable();
        const item = table ? table.rowItemForKey(currentKey) : null;
        if (item)
            openMenu(currentKey, item, Math.round(item.width / 2), item.height);
        else if (currentRow)
            openMenu(currentKey, tm, Math.round(width / 2), Math.round(height / 3));
    }

    // Fixtures: the menu on a row, the dialogs, the notice, a toast.
    function openContextMenuFor(key) {
        const table = activeTable();
        if (table)
            table.reveal(key);
        const item = table ? table.rowItemForKey(key) : null;
        if (item)
            openMenu(key, item, Math.round(item.width / 2), item.height);
        else
            openMenu(key, tm, Math.round(width / 2), Math.round(height / 3));
    }
    function reveal(key) {
        const table = activeTable();
        if (table)
            table.reveal(key);
    }
    function showForceQuit(key) { flow.forceQuit(rowFor(key)); }
    function showStopAgent(key) { flow.endTask(rowFor(key)); }
    function showRestartService(key) { flow.restartService(rowFor(key)); }
    function markEnding(key) { flow.markEnding(rowFor(key), false); }
    function showEndingNotice(key) { flow.markEnding(rowFor(key), true); }

    // Ctrl stopped being held (or can't be told any more): the lists move again.
    function releaseCtrl() {
        ctrlHeld = false;
        ctrlFrozen = false;
        freezeTimer.stop();
    }

    // The Performance pages scroll with the keys: Up and Down a step, PageUp and PageDown a page,
    // Home and End to the ends.
    function scrollPerf(key) {
        if (typeof perfPage.scrollBy !== "function")
            return false;
        if (key === Qt.Key_Up) perfPage.scrollBy(-Theme.s8);
        else if (key === Qt.Key_Down) perfPage.scrollBy(Theme.s8);
        else if (key === Qt.Key_PageUp) perfPage.scrollBy(-(perfPage.height - Theme.s8));
        else if (key === Qt.Key_PageDown) perfPage.scrollBy(perfPage.height - Theme.s8);
        else if (key === Qt.Key_Home) perfPage.scrollToEdge(false);
        else if (key === Qt.Key_End) perfPage.scrollToEdge(true);
        else return false;
        return true;
    }

    // A key at the window level: true when it was used. `inSearch` is whether the search field has the
    // focus (it keeps bare letters, Delete, Home, End and the arrows that move its cursor). What a key
    // means is Model.keyAction's; this does it.
    function handleKey(key, modifiers, text, inSearch) {
        if (key === Qt.Key_Control) {
            if (!ctrlHeld) {
                ctrlHeld = true;
                // Ctrl+A, Ctrl+Backspace and the like in the search field are not a freeze.
                if (!inSearch)
                    freezeTimer.restart();
            }
            return false;
        }
        if (ctrlHeld && !ctrlFrozen)
            freezeTimer.stop();
        // Startup and Services keep their own cursor and switches. The Services search is the header's:
        // "/" and a typed letter go to it from here, and the page gets every other key.
        if (isSystemPage) {
            const inField = !!inSearch || searchField.activeFocus;
            if (page === "services" && !inField && !(modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) {
                const typed = text || "";
                if (typed === "/") {
                    focusSearch();
                    return true;
                }
                if (typed.length === 1 && typed > " ") {
                    searchField.forceActiveFocus(Qt.ShortcutFocusReason);
                    searchField.insert(searchField.cursorPosition, typed);
                    return true;
                }
            }
            return systemItem ? !!systemItem.handleKey(key, modifiers, text || "", inField) : false;
        }
        const act = Model.keyAction({isList: isList, isPerf: isPerf, inSearch: !!inSearch, page: page,
                                     tree: treeShown, hasCurrent: currentRow !== null && currentRow.kind !== "header"},
                                    key, modifiers, text || "");
        if (isList && act.action !== "none")
            noteActivity();
        switch (act.action) {
        case "scroll":
            return scrollPerf(act.key);
        case "menu":
            openMenuForCurrent();
            return true;
        case "details":
            toggleDetails();
            return true;
        case "cursor":
            moveCursor(act.dir);
            // Moving onto a match ends the typing: Delete and the other row keys then act on the row.
            if (act.leaveSearch)
                canvas.forceActiveFocus();
            return true;
        case "arrow":
            arrow(act.dir);
            return true;
        case "expandAll":
            expandSubtree();
            return true;
        case "toggle":
            toggleExpand(currentKey);
            return true;
        case "consume":
            return true;
        case "force":
            forceCurrent();
            return true;
        case "end":
            endCurrent();
            return true;
        case "search":
            focusSearch();
            return true;
        case "type":
            // Type to search: a printable key that nothing took.
            searchField.forceActiveFocus(Qt.ShortcutFocusReason);
            searchField.insert(searchField.cursorPosition, act.text);
            return true;
        }
        return false;
    }

    // ---- Details

    property bool detailsOpen: false        // the panel (docked or popup) is wanted
    property var detailsData: null          // the sampler's reply for the cursor's row, or null while it loads
    property double detailsAt: 0            // when it arrived (epoch seconds)
    property var detailsWait: null          // {id, key}: the request in flight
    property int detailsSent: 0
    readonly property bool detailsDocked: detailsOpen && isList && width >= GooseMetrics.px(1000)
    readonly property bool detailsPopupWanted: detailsOpen && isList && !detailsDocked
    // The row the panel is about: the cursor's, unless it is on a header.
    readonly property var detailsRow: currentRow !== null && currentRow.kind !== "header" ? currentRow : null
    // What the actions of that row allow (the panel's own copy of this is its `menu`), for the popup's footer.
    readonly property var detailsMenu: Model.menuState(detailsRow, {tree: treeShown})
    // Its task is over (a "Closed" placeholder, or the sampler says it is gone): no actions.
    readonly property bool detailsClosed: detailsRow !== null && (detailsRow.gone === true
        || (detailsData !== null && detailsData.ok === false && detailsData.error === "gone"))

    function toggleDetails() {
        if (detailsOpen)
            closeDetails();
        else
            openDetails();
    }

    function openDetails() {
        if (!isList)
            return;
        detailsOpen = true;
        detailsData = null;
        requestDetails();
    }

    function closeDetails() {
        detailsOpen = false;
        detailsWait = null;
        detailsPoll.stop();
        detailsDebounce.stop();
    }

    // Asks the sampler about the cursor's row. This is a request of its own, not a view change: the
    // tick is neither restarted nor skipped.
    function requestDetails() {
        const row = detailsRow;
        detailsSent += 1;
        const command = Model.detailsRequest(row, "d" + detailsSent);
        if (!command) {
            detailsWait = null;
            detailsData = null;
            return;
        }
        detailsWait = {id: command.id, key: row.rkey};
        if (!testMode)
            bridge.send(command);
    }

    function applyDetails(m) {
        // An answer to a request the cursor has left behind is dropped.
        if (!detailsWait || m.id !== detailsWait.id || !detailsRow || detailsRow.rkey !== detailsWait.key)
            return;
        detailsData = m;
        detailsAt = Date.now() / 1000;
    }

    // Fixtures: the cursor on a row with its details panel open and the reply it shows.
    function showDetails(key, reply) {
        const table = activeTable();
        if (table)
            table.reveal(key);
        setCurrent(key, false);
        detailsOpen = true;
        detailsData = reply || null;
        detailsAt = Date.now() / 1000;
        if (detailsPopupWanted)
            openDetailsPopup();
    }

    function openDetailsPopup() {
        const table = activeTable();
        const item = table ? table.rowItemForKey(currentKey) : null;
        detailsPopup.anchorItem = item || canvas;
        detailsPopup.open();
    }

    readonly property string toastText: toast.text
    readonly property string toastTone: toast.tone
    readonly property bool toastShown: toast.shown
    readonly property bool dialogOpen: flow.dialogOpen
    readonly property var noticeInfo: flow.notice

    readonly property bool detailsPopupShown: detailsPopup.visible

    function statusSnapshot() {
        return {page: page, connected: bridge.connected, failed: bridge.failed, error: errorText, loaded: loaded,
                seq: seq, rows: activeRows.length, groups: tickGroups.length, procs: tickProcs.length,
                ageMs: tickAt > 0 ? Date.now() - tickAt : -1, frozen: frozen, current: currentKey,
                search: searchText, visible: shown, placeholders: activeRows.filter(r => r.gone).length,
                tree: treeMode, details: detailsOpen, detailsDocked: detailsDocked, detailsPopup: detailsPopupShown};
    }

    // ---- Receiving

    function applyHello(m) {
        hello = m;
        sendView();
        refreshEntries();
    }

    function applyTick(m) {
        // The graphs keep every sample, even while the lists are frozen.
        if (m.sys) {
            const refined = Model.refineHello(hello, m.sys);
            if (refined !== hello)
                hello = refined;
            Model.recordHistory(hist, m, hello);
        }
        flow.checkTick(m);
        const held = pending || {};
        if (m.sys) held.sys = m.sys;
        if (m.groups) held.groups = m.groups;
        if (m.procs) {
            held.procs = m.procs;
            held.total = typeof m.total === "number" ? m.total : 0;
        }
        held.seq = m.seq || 0;
        held.ts = m.ts || 0;
        pending = held;
        // Freezing never hides what has not been shown yet (the first tick, a page just opened).
        const unseen = !loaded || (m.groups && !groupsSeen) || (m.procs && !procsSeen);
        if (!frozen || unseen)
            commit();
    }

    // Shows the latest tick: values, graphs, and the rows of the page being shown.
    function commit() {
        const t = pending;
        pending = null;
        if (!t)
            return;
        if (t.sys) {
            sys = t.sys;
            loaded = true;
        }
        if (t.groups) {
            tickGroups = t.groups;
            groupsSeen = true;
        }
        if (t.procs) {
            tickProcs = t.procs;
            processesAll = t.total || 0;
            procsSeen = true;
        }
        seq = t.seq;
        tickAt = Date.now();
        histRev += 1;
        refreshEntries();
        refreshRows(false);
        if (searchingNow() && page === "apps" && signature() !== sentSignature)
            viewTimer.restart();
    }

    function refreshEntries() {
        const list = Model.resourceEntries(sys, hello, fmt);
        for (let i = 0; i < list.length; ++i)
            list[i].values = list[i].series ? Model.tail(hist, list[i].series, 60) : [];
        entries = list;
    }

    // ---- Rows

    // Keyed ops keep delegates alive across ticks. Every change goes through them, however big:
    // no section label's height depends on its position (ProcessTable), so Qt's ListView keeps
    // no stale delegate after a big batch of removals and insertions.
    function applyRowOps(model, ops) {
        for (let i = 0; i < ops.length; ++i) {
            const op = ops[i];
            if (op.op === "remove")
                model.remove(op.index, 1);
            else if (op.op === "insert")
                model.insert(op.index, op.row);
            else if (op.op === "move")
                model.move(op.from, op.to, 1);
            else if (op.op === "set")
                model.set(op.index, op.fields);
        }
    }

    // `force`: a new order (a sort, a search, a filter, a page). `structural`: the user opened or closed
    // something (a group, a section, a tree node): the held rows' placeholders go with it.
    function refreshRows(force, structural) {
        if (page === "apps")
            buildApps(force, structural);
        else if (page === "processes")
            buildProcs(force, structural);
        else
            return;
        currentRow = rowFor(currentKey);
        // The row a menu was opened on is gone (or only a "Closed" placeholder of it, which the menu's
        // hold keeps on screen): close the menu, which hands the focus back.
        if (ctxMenu.visible && menuRow) {
            const there = rowFor(menuRow.rkey);
            if (!there || there.gone)
                ctxMenu.close();
        }
    }

    // The row the pointer is on (or else the cursor's): the placeholders nearest to it stay longest.
    function holdAnchor(rows) {
        const table = activeTable();
        const hovered = table && table.hoverKey !== "" ? Model.indexOfKey(rows, table.hoverKey) : -1;
        return hovered >= 0 ? hovered : Math.max(0, Model.indexOfKey(rows, currentKey));
    }

    // Is this update held (no sort, nothing the user asked for, something holding the placeholders)?
    function holding(force, structural, ranked) {
        return !force && !structural && ranked !== null && holdPlaceholders;
    }

    function buildApps(force, structural) {
        const reorder = force || appsRank === null || (resortDue && !holdOrder);
        const out = Model.flattenApps(tickGroups, {
            expanded: expandedKeys, terms: Model.parseTerms(searchText), sort: sortApps,
            rank: reorder ? null : appsRank, collapsed: collapsedSections, collapsedGroups: searchCollapsed,
            pending: flow.endingKeys, me: user});
        const before = Model.indexOfKey(appsRows, currentKey);
        const rows = holding(force, structural, appsRank)
            ? Model.holdRows(appsRows, out.rows, {mode: "apps", anchorIndex: holdAnchor(appsRows),
                                                  alive: Model.aliveAppKeys(tickGroups)}).rows : out.rows;
        applyRowOps(appsList, Model.diffOps(appsRows, rows));
        appsRows = rows;
        if (reorder) {
            appsRank = Model.rankMap(rows);
            resortDue = false;
        }
        runningCount = out.running;
        runningTotal = out.total;
        settle(rows, before);
        keepCursorInView(reorder, before, rows);
    }

    function buildProcs(force, structural) {
        const reorder = force || procRank === null || (resortDue && !holdOrder);
        const out = Model.flattenProcesses(tickProcs, {
            terms: Model.parseTerms(searchText), sort: sortProcs, rank: reorder ? null : procRank,
            pending: flow.endingKeys, me: user, mine: mineOnly, kernel: showKernel,
            tree: treeMode, expanded: treeExpanded, searchClosed: searchCollapsed});
        const before = Model.indexOfKey(procRows, currentKey);
        const rows = holding(force, structural, procRank)
            ? Model.holdRows(procRows, out.rows, {mode: "processes", anchorIndex: holdAnchor(procRows),
                                                  alive: Model.aliveProcessKeys(tickProcs), tree: treeMode}).rows : out.rows;
        applyRowOps(procList, Model.diffOps(procRows, rows));
        procRows = rows;
        if (reorder) {
            procRank = Model.rankMap(rows);
            resortDue = false;
        }
        processCount = out.count;
        // Searching counts against the list as filtered; otherwise Mine shows how many there are in all.
        processTotal = searchingNow() ? out.total : Math.max(out.count, mineOnly && !showKernel ? processesAll : 0);
        settle(rows, before);
        keepCursorInView(reorder, before, rows);
    }

    // A re-sort moved the cursor's row: keep it on screen.
    function keepCursorInView(reordered, before, rows) {
        if (reordered && before >= 0 && currentKey !== "" && Model.indexOfKey(rows, currentKey) !== before)
            reveal(currentKey);
    }

    // Whether a search is on, read from the text itself (a handler of searchText may run before
    // `searching` has caught up).
    function searchingNow() { return Model.parseTerms(searchText).length > 0; }

    // Is the cursor's row one that was ended (being ended, or ended a moment ago)?
    function cursorRowEnded() {
        if (!currentRow)
            return false;
        const key = Model.pendingKey(currentRow);
        return !!flow.pending[key] || flow.endedRecently(key, currentRow.roots || "");
    }

    // The cursor stays on its row. If that row was ended, nothing takes its place (a repeated
    // Delete must not end the next row unasked). Otherwise, during a search the first match
    // takes it, else the nearest row.
    function settle(rows, oldIndex) {
        const gone = currentKey !== "" && Model.indexOfKey(rows, currentKey) < 0;
        // currentRow is still the row the cursor was on (refreshRows reassigns it after this): a "Closed"
        // placeholder that is let go ends the cursor too, whatever the end flow still remembers.
        const ended = Model.cursorLeft(gone, gone && cursorRowEnded(), currentRow);
        if (ended)
            cursorEnded = true;
        const key = Model.settleKey(rows, currentKey, oldIndex, {ended: ended, searching: searchingNow(), cursorEnded: cursorEnded});
        if (key !== currentKey) {
            currentKey = key;
            if (key === "")
                currentRow = null;
        }
    }

    // ---- The sampler's view

    function groupKeys() {
        const keys = {};
        for (const key in expandedKeys)
            keys[key] = true;
        for (let i = 0; i < tickGroups.length; ++i)
            keys[tickGroups[i].key] = true;
        return Object.keys(keys).sort();
    }

    // While searching, every group sends its members so a process can be found inside it. Sorted,
    // so the signature does not change when the sampler re-sorts its groups.
    function expandedForSampler() {
        return searchingNow() && page === "apps" ? groupKeys() : Object.keys(expandedKeys).sort();
    }

    // The device columns the table shows (net, gpu, vram): the sampler measures only what is on screen.
    function deviceColumns() {
        const table = activeTable();
        return table ? table.deviceColumns : [];
    }

    function signature() {
        return page + "|" + expandedForSampler().join(",") + "|" + showKernel + "|" + mineOnly + "|"
               + servicesScope + "|" + deviceColumns().join(",");
    }

    // The sampler's page ids: apps, processes, performance (with `sub`), startup, services (with `scope`).
    // This runs from onPageChanged, before isPerf and isList follow the new page: Model.viewCommand
    // reads `page` itself, so the view always describes the page being opened.
    function sendView() {
        sentSignature = signature();
        bridge.send(Model.viewCommand(page, {expanded: expandedForSampler(), kernel: showKernel, mine: mineOnly,
                                             interval: 1000, scope: servicesScope, cols: deviceColumns()}));
    }

    // ---- Sample feeding for fixtures and tests

    function feedSample() {
        const s = sample;
        if (!s || s === fedSample)
            return;
        fedSample = s;
        let list = [];
        if (Model.isList(s))
            list = Model.listOf(s);
        else {
            if (s.hello) list.push(s.hello);
            if (s.ticks) list = list.concat(s.ticks);
            if (s.tick) list.push(s.tick);
        }
        for (let i = 0; i < list.length; ++i)
            receive(list[i]);
    }

    onSampleChanged: feedSample()
    onPageChanged: {
        currentKey = "";
        currentRow = null;
        cursorEnded = false;
        sendView();
        resortDue = true;
        refreshRows(true);
    }
    onSearchTextChanged: {
        // A new search starts with nothing closed by hand and a cursor that may land on a match.
        const now = searchingNow();
        if (now !== searchWas) {
            searchWas = now;
            searchCollapsed = ({});
        }
        cursorEnded = false;
        refreshRows(true);
        viewTimer.restart();
    }
    property bool searchWas: false
    onMineOnlyChanged: {
        sendView();
        refreshRows(true);
    }
    onTreeModeChanged: {
        // A new shape: the cursor keeps its row (the keys are the same), the order starts afresh.
        resortDue = true;
        refreshRows(true);
    }
    onServicesScopeChanged: sendView()
    // The device columns come and go with the table's width: the sampler is told (once things settle).
    readonly property string columnsKey: deviceColumns().join(",")
    onColumnsKeyChanged: if (signature() !== sentSignature) viewTimer.restart()
    onPointerHeldChanged: if (pointerHeld) noteActivity()
    onCurrentKeyChanged: {
        if (!detailsOpen)
            return;
        if (detailsPopupWanted) {
            // A popup is a peek at one row: the cursor leaving it closes it.
            closeDetails();
        } else {
            detailsData = null;
            detailsDebounce.restart();
        }
    }
    onDetailsPopupWantedChanged: {
        if (detailsPopupWanted)
            openDetailsPopup();
        else
            detailsPopup.close();
    }
    onShowKernelChanged: {
        sendView();
        refreshRows(true);
    }
    onFrozenChanged: if (!frozen) commit()
    onHoldOrderChanged: if (!holdOrder) resortDue = true
    // Ctrl can't be seen released inside a menu or a dialog (they hold the keyboard): a freeze
    // that was on stops there.
    onMenuOpenChanged: if (menuOpen) releaseCtrl()
    onDialogOpenChanged: if (dialogOpen) releaseCtrl()
    onShownChanged: {
        bridge.send({op: shown ? "resume" : "pause"});
        if (shown)
            sendView();
    }
    Component.onCompleted: {
        canvas.forceActiveFocus();
        refreshEntries();
        feedSample();
    }

    // ---- Pieces

    ListModel { id: appsList }
    ListModel { id: procList }
    readonly property alias appsModel: appsList
    readonly property alias procModel: procList

    property var menuRow: null
    readonly property bool menuOpen: ctxMenu.visible
    property var menuInfo: Model.menuState(null)

    SamplerBridge {
        id: bridge
        testMode: tm.testMode
        enabled: !tm.testMode
        script: tm.samplerScript
        onStarted: tm.sendView()
        onMessage: m => tm.receive(m)
    }

    EndTaskFlow {
        id: flow
        bridge: bridge
        testMode: tm.testMode
        onToast: (text, tone) => toast.show(text, tone)
        onEndingChanged: tm.refreshRows(false)
    }

    Timer { id: viewTimer; interval: 120; onTriggered: tm.sendView() }
    // Positions may change at most every 2 s.
    Timer { interval: 2000; repeat: true; running: tm.shown; onTriggered: tm.resortDue = true }
    // Ctrl held for a moment, and nothing else pressed with it: freeze.
    Timer { id: freezeTimer; interval: 450; onTriggered: if (tm.ctrlHeld) tm.ctrlFrozen = true }
    // A key moved the cursor: rows stay put for a moment, so the cursor does not run away.
    Timer { id: keyHoldTimer; interval: 3000; onTriggered: tm.keyHold = false }
    // A pointer that has not moved, and no key, for 30 s: the held rows let go (placeholders go,
    // the rows that waited take their place). Any move or key holds again.
    Timer { id: restTimer; interval: 30000; onTriggered: tm.restExpired = true }
    // The Details panel asks again every 3 s, and 150 ms after the cursor settles on a row.
    Timer { id: detailsPoll; interval: 3000; repeat: true; running: tm.detailsOpen && tm.shown && tm.isList && !tm.testMode
            onTriggered: tm.requestDetails() }
    Timer { id: detailsDebounce; interval: 150; onTriggered: tm.requestDetails() }

    Connections {
        target: tm.Window.window
        ignoreUnknownSignals: true
        // Ctrl's release goes to another window when focus leaves: don't stay frozen.
        function onActiveChanged() {
            if (tm.Window.window && !tm.Window.window.active)
                tm.releaseCtrl();
        }
    }
    Connections {
        target: moreMenu
        function onVisibleChanged() {
            if (moreMenu.visible)
                tm.releaseCtrl();
        }
    }

    Shortcut { sequence: "Alt+1"; onActivated: tm.go("apps") }
    Shortcut { sequence: "Alt+2"; onActivated: tm.go("processes") }
    Shortcut { sequence: "Alt+3"; onActivated: tm.go("startup") }
    Shortcut { sequence: "Alt+4"; onActivated: tm.go("services") }
    Shortcut { sequence: "Alt+5"; onActivated: tm.go("perf:cpu") }
    Shortcut { sequences: [StandardKey.Find]; enabled: tm.hasSearch; onActivated: tm.focusSearch() }
    Shortcut { sequence: "Ctrl+W"; onActivated: tm.closeRequested() }
    Shortcut { sequence: "Ctrl+Q"; onActivated: tm.closeRequested() }
    // Escape closes a menu or dialog (they take it themselves), else clears the search, else closes.
    Shortcut {
        sequence: "Escape"
        enabled: !flow.dialogOpen && !ctxMenu.visible && !moreMenu.visible && !canvas.overlayBusy
        onActivated: {
            // Escape clears the search that is showing (Apps' and Processes' share one, Services has its own),
            // then closes the docked Details, then the window. A search on a page that is hidden is not cleared.
            if (tm.hasSearch && searchField.text.length > 0)
                tm.clearShownSearch();
            else if (tm.detailsDocked)
                tm.closeDetails();
            else
                tm.closeRequested();
        }
    }

    // ---- The window

    Rectangle {
        id: canvas
        anchors.fill: parent
        color: Theme.bg
        focus: true
        readonly property bool overlayBusy: Overlay.overlay ? Overlay.overlay.visibleChildren.length > 0 : false

        // The list keys live here, so they work wherever the focus is (the table's rows take none).
        // A bare letter or Delete in the search field belongs to the field.
        Keys.onPressed: event => event.accepted = tm.handleKey(event.key, event.modifiers, event.text, searchField.activeFocus)
        Keys.onReleased: event => {
            if (event.key === Qt.Key_Control)
                tm.releaseCtrl();
        }
        Accessible.role: Accessible.Pane
        Accessible.name: tm.pageTitle

        Sidebar {
            id: sidebar
            height: parent.height
            page: tm.page
            rail: tm.narrow
            frozen: tm.frozen
            loading: !tm.loaded
            startupPage: tm.startupAvailable
            servicesPage: tm.servicesAvailable
            entries: tm.entries
            onNavigate: target => tm.go(target)
        }

        Item {
            id: contentArea
            x: sidebar.width
            width: parent.width - x
            height: parent.height

            readonly property int pad: tm.narrow ? Theme.s4 : Theme.s6
            // The Processes and Services headers carry one more control, so they need more width before they stop being compact.
            readonly property bool compactHeader: width < GooseMetrics.px(tm.page === "processes" || tm.servicesShown ? 800 : 720)
            // Too narrow for Mine | All and Flat | Tree beside the title: Tree view moves into the More menu.
            readonly property bool narrowHeader: width < GooseMetrics.px(480)

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: contentArea.pad
                anchors.bottomMargin: Theme.s3
                spacing: Theme.s3

                // ---- Header: title and caption, search, actions, End task (on Services: the filter).
                // Wide: one row of four cells. Compact: the title and the actions, then the search
                // beside End task (or the filter).
                GridLayout {
                    id: head
                    Layout.fillWidth: true
                    columns: contentArea.compactHeader ? 3 : 4
                    columnSpacing: Theme.s2
                    rowSpacing: Theme.s3

                    GooseSectionHeader {
                        Layout.row: 0
                        Layout.column: 0
                        Layout.fillWidth: true
                        // The caption never wraps: the search field gives way first.
                        Layout.minimumWidth: Math.max(GooseMetrics.px(96), implicitWidth, Math.ceil(captionReserve.advanceWidth))
                        TextMetrics {
                            id: captionReserve
                            font.family: Theme.font
                            font.pixelSize: Theme.fontBody
                            text: tm.captionReserve
                        }
                        Layout.alignment: Qt.AlignVCenter
                        style: "page"
                        title: tm.pageTitle
                        // A no-break space keeps the caption line (and so the header height) while loading.
                        description: tm.pageCaption.length > 0 ? tm.pageCaption : "\u00A0"
                    }
                    GooseSearchField {
                        id: searchField
                        visible: tm.hasSearch
                        Layout.row: contentArea.compactHeader ? 1 : 0
                        Layout.column: contentArea.compactHeader ? 0 : 1
                        Layout.columnSpan: contentArea.compactHeader ? 2 : 1
                        Layout.fillWidth: true
                        Layout.preferredWidth: GooseMetrics.px(260)
                        Layout.minimumWidth: GooseMetrics.px(140)
                        Layout.maximumWidth: contentArea.compactHeader ? Number.POSITIVE_INFINITY : GooseMetrics.px(260)
                        placeholderText: tm.page === "apps" ? "Search apps" : tm.page === "services" ? "Search services" : "Search processes"
                        Accessible.name: "Search"
                        onTextChanged: {
                            // The lists share one search; Services' belongs to its page.
                            if (tm.servicesShown) {
                                if (tm.systemItem)
                                    tm.systemItem.searchText = text;
                            } else {
                                tm.searchText = text;
                            }
                        }
                        onCleared: canvas.forceActiveFocus()
                        Binding { target: searchField; property: "text"; value: tm.fieldText }
                        Keys.onReturnPressed: canvas.forceActiveFocus()
                    }
                    RowLayout {
                        id: actions
                        // Only when it has something to show, so Apps gets no stray column gap.
                        visible: tm.page === "processes" || tm.servicesShown || tm.isPerf
                        Layout.row: 0
                        Layout.column: contentArea.compactHeader ? 1 : 2
                        Layout.columnSpan: contentArea.compactHeader ? 2 : 1
                        Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                        spacing: Theme.s2

                        GooseSegmented {
                            id: scopeSegmented
                            visible: tm.servicesShown
                            model: [{id: "user", label: "Mine"}, {id: "system", label: "System"}]
                            Accessible.name: "Which services"
                            onActivated: id => tm.servicesScope = id
                            Binding { target: scopeSegmented; property: "currentId"; value: tm.servicesScope }
                        }
                        GooseSegmented {
                            id: mineSegmented
                            visible: tm.page === "processes"
                            model: [{id: "mine", label: "Mine"}, {id: "all", label: "All"}]
                            Accessible.name: "Show processes"
                            onActivated: id => tm.mineOnly = id === "mine"
                            Binding { target: mineSegmented; property: "currentId"; value: tm.mineOnly ? "mine" : "all" }
                        }
                        GooseSegmented {
                            id: treeSegmented
                            visible: tm.page === "processes" && !contentArea.narrowHeader
                            model: [{id: "flat", label: "Flat"}, {id: "tree", label: "Tree"}]
                            Accessible.name: "Process list layout"
                            onActivated: id => tm.treeMode = id === "tree"
                            Binding { target: treeSegmented; property: "currentId"; value: tm.treeMode ? "tree" : "flat" }
                        }
                        GooseIconButton {
                            visible: tm.page === "processes"
                            iconName: "ellipsis"
                            hint: "More options"
                            onClicked: moreMenu.popup(this, 0, height + Theme.s1)
                        }
                        GooseSegmented {
                            id: rangeSegmented
                            visible: tm.isPerf
                            model: [{id: "60", label: "1 min"}, {id: "300", label: "5 min"}, {id: "3600", label: "1 h"}]
                            Accessible.name: "Graph range"
                            onActivated: id => tm.rangeSeconds = Number(id)
                            Binding { target: rangeSegmented; property: "currentId"; value: String(tm.rangeSeconds) }
                        }
                    }
                    // Services: the filter, in the cell End task has on the list pages.
                    GooseSelect {
                        id: filterSelect
                        visible: tm.servicesShown
                        Layout.row: contentArea.compactHeader ? 1 : 0
                        Layout.column: contentArea.compactHeader ? 2 : 3
                        Layout.alignment: Qt.AlignVCenter
                        iconName: "list-filter"
                        // Compact: the ghost select hugs its label (the secondary one keeps the width of
                        // "Starts automatically"), and on the narrowest windows it elides.
                        variant: contentArea.compactHeader ? "ghost" : "secondary"
                        Layout.maximumWidth: contentArea.narrowHeader ? GooseMetrics.px(128) : Number.POSITIVE_INFINITY
                        textRole: "label"
                        valueRole: "id"
                        model: tm.servicesFilterModel
                        Accessible.name: "Filter services"
                        onActivated: index => {
                            if (tm.systemItem && index >= 0 && index < tm.servicesFilterModel.length)
                                tm.systemItem.filter = tm.servicesFilterModel[index].id;
                        }
                        Binding {
                            target: filterSelect
                            property: "currentIndex"
                            value: tm.filterIndex
                        }
                    }
                    // Its own cell: next to the search it reads as an action, never as a window Close.
                    GooseButton {
                        id: endButton
                        visible: tm.isList
                        Layout.row: contentArea.compactHeader ? 1 : 0
                        Layout.column: contentArea.compactHeader ? 2 : 3
                        Layout.alignment: Qt.AlignVCenter
                        variant: "secondary"
                        iconName: "circle-x"
                        text: "End task"
                        display: contentArea.width < GooseMetrics.px(360) ? AbstractButton.IconOnly : AbstractButton.TextBesideIcon
                        hint: "End the selected task"
                        enabled: tm.currentRow !== null && tm.currentRow.canEnd && !tm.currentRow.ending
                        onClicked: tm.endCurrent()
                    }
                }

                // A task that would not close: the way to force it.
                GooseNotice {
                    Layout.fillWidth: true
                    visible: tm.isList && flow.notice !== null
                    tone: "warning"
                    size: "sm"
                    text: (flow.notice ? flow.notice.name : "") + " didn't close."
                    actionText: "Force quit"
                    actionIconName: "circle-stop"
                    onActionTriggered: flow.forceQuitNoticed()
                    actions: GooseIconButton {
                        size: "sm"
                        iconName: "x"
                        hint: "Dismiss"
                        onClicked: flow.dismissNotice()
                    }
                }

                // ---- Pages
                Item {
                    Layout.fillWidth: true
                    Layout.fillHeight: true

                    // Apps and Processes, with the Details panel docked at their right edge.
                    Item {
                        id: listArea
                        visible: tm.isList
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: parent.width - (tm.detailsDocked ? detailsDock.width + Theme.s3 : 0)

                        AppsPage {
                            id: appsPage
                            anchors.fill: parent
                            visible: tm.page === "apps"
                            tm: tm
                        }
                        ProcessesPage {
                            id: procsPage
                            anchors.fill: parent
                            visible: tm.page === "processes"
                            tm: tm
                        }
                    }
                    GooseCard {
                        id: detailsDock
                        visible: tm.detailsDocked
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: GooseMetrics.px(320)
                        padding: Theme.s3
                        DetailsPanel {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            row: tm.detailsRow
                            details: tm.detailsData
                            fmt: tm.fmt
                            nowSec: tm.detailsAt
                            tree: tm.treeShown
                            tcpOnly: tm.tcpOnly
                            compact: true
                            onCloseRequested: tm.closeDetails()
                            onEndRequested: flow.endTask(tm.detailsRow)
                            onForceRequested: flow.forceQuit(tm.detailsRow)
                            onCopyRequested: text => tm.copyText(text)
                        }
                    }
                    PerformancePage {
                        id: perfPage
                        anchors.fill: parent
                        visible: tm.isPerf
                        tm: tm
                    }
                    Loader {
                        id: startupLoader
                        anchors.fill: parent
                        active: tm.page === "startup" && tm.startupAvailable
                        visible: active
                        sourceComponent: Component { StartupPage { tm: tm } }
                    }
                    Loader {
                        id: servicesLoader
                        anchors.fill: parent
                        active: tm.page === "services" && tm.servicesAvailable
                        visible: active
                        sourceComponent: Component { ServicesPage { tm: tm } }
                    }
                    // The pages ask the header's search field for the keyboard (their own Find / "/" / typing),
                    // and are told when it has it.
                    Connections {
                        target: tm.servicesShown ? tm.systemItem : null
                        function onSearchRequested(typed) {
                            if (typed.length === 0) {
                                tm.focusSearch();
                            } else {
                                searchField.forceActiveFocus(Qt.ShortcutFocusReason);
                                searchField.insert(searchField.cursorPosition, typed);
                            }
                        }
                    }
                    Binding {
                        target: tm.servicesShown ? tm.systemItem : null
                        property: "searchFocused"
                        value: searchField.activeFocus
                    }
                    // The sampler has no such backend: say so, instead of rows that never load.
                    GooseEmptyState {
                        visible: tm.systemUnavailable && tm.errorText.length === 0
                        anchors.centerIn: parent
                        width: Math.min(parent.width - 2 * Theme.s4, GooseMetrics.px(420))
                        iconName: tm.page === "services" ? "wrench" : "power"
                        title: (tm.page === "services" ? "Services" : "Startup") + " isn't available right now"
                        body: "Task Manager's background reader doesn't list them. Closing and opening Task Manager tries again."
                    }
                }

                // ---- The key legend: all of it, or none (a half legend teaches the wrong keys). It
                // goes when it does not fit, and while there are no rows to use the keys on. Each page
                // has its own keys; the hints marked optional (* Expand all) join only when there is room.
                Item {
                    id: legend
                    Layout.fillWidth: true
                    Layout.preferredHeight: Theme.controlSm - Theme.s2
                    // Laid out while hidden, so fullWidth stays current (a hint measures by its
                    // text, not by whether it shows).
                    visible: tm.isList || tm.isSystemPage
                    readonly property bool onList: tm.isList
                    readonly property var hints: [
                        {keys: "Up+Down", label: "Navigate", show: true},
                        {keys: "Enter", label: "Expand", show: tm.page === "apps" || tm.treeShown},
                        {keys: "Space", label: "Turn on or off", show: tm.isSystemPage && !(tm.page === "services" && tm.servicesScope === "system")},
                        {keys: "Menu", label: "More actions", show: tm.isSystemPage},
                        {keys: "Delete", label: "End task", show: legend.onList},
                        {keys: "/", label: "Search", show: legend.onList || tm.page === "services"},
                        {keys: "Alt+Enter", label: "Details", show: legend.onList},
                        {keys: "*", label: "Expand all", show: tm.treeShown, optional: true},
                        {keys: "Ctrl", label: "Freeze", show: legend.onList}
                    ]
                    // The list has rows to use the keys on; a system page has loaded.
                    readonly property bool usable: legend.onList ? tm.listShown : (!!tm.systemItem && tm.systemItem.loaded === true)
                    property int measured: 0            // bumped when a hint is built, so widths are read again
                    // What the hints that always show take.
                    readonly property real baseWidth: {
                        legend.measured;
                        const list = legend.hints;
                        let total = 0, count = 0;
                        for (let i = 0; i < hintRepeater.count && i < list.length; ++i) {
                            const item = hintRepeater.itemAt(i);
                            if (item && list[i].show && list[i].optional !== true) {
                                total += item.implicitWidth;
                                count++;
                            }
                        }
                        return total + Math.max(0, count - 1) * legendRow.spacing;
                    }
                    readonly property real fullWidth: legendRow.implicitWidth
                    Row {
                        id: legendRow
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Theme.s4
                        visible: legend.usable && legend.fullWidth <= legend.width
                        Repeater {
                            id: hintRepeater
                            model: legend.hints.length
                            onItemAdded: legend.measured += 1
                            delegate: GooseKeyHint {
                                id: hint
                                required property int index
                                readonly property var spec: legend.hints[index]
                                keys: spec.keys
                                label: spec.label
                                visible: spec.show && (spec.optional !== true
                                                       || legend.baseWidth + implicitWidth + legendRow.spacing <= legend.width)
                            }
                        }
                    }
                }
            }
        }
    }

    // ---- Menus and overlays

    GooseMenu {
        id: moreMenu
        GooseMenuItem {
            id: kernelItem
            text: "Show kernel threads"
            iconName: ""
            checkable: true
            onTriggered: tm.showKernel = checked
            Binding { target: kernelItem; property: "checked"; value: tm.showKernel }
        }
        GooseMenuItem {
            id: treeItem
            visible: contentArea.narrowHeader && tm.page === "processes"
            text: "Tree view"
            iconName: ""
            checkable: true
            onTriggered: tm.treeMode = checked
            Binding { target: treeItem; property: "checked"; value: tm.treeMode }
        }
    }

    // The row's context menu. It acts on the snapshot taken when it opened (menuRow).
    GooseMenu {
        id: ctxMenu
        // Why End task is not available: first, readable, so it explains the items below it.
        GooseMenuItem {
            visible: tm.menuInfo.reason !== undefined && tm.menuInfo.reason !== ""
            note: true
            text: tm.menuInfo.reason || ""
            iconName: "shield"
        }
        GooseMenuSeparator { visible: tm.menuInfo.reason !== undefined && tm.menuInfo.reason !== "" }
        GooseMenuItem {
            text: "Details"
            iconName: "panel-right"
            shortcutText: "Alt+Enter"
            enabled: tm.menuInfo.details === true
            onTriggered: {
                tm.setCurrent(tm.menuRow.rkey, false);
                tm.openDetails();
            }
        }
        GooseMenuSeparator {}
        GooseMenuItem {
            text: "End task"
            iconName: "circle-x"
            shortcutText: "Del"
            enabled: tm.menuInfo.canEnd
            onTriggered: flow.endTask(tm.menuRow)
        }
        // In the tree, ending a process leaves the ones under it running: say so.
        GooseMenuItem {
            visible: tm.menuInfo.note !== undefined && tm.menuInfo.note !== ""
            note: true
            text: tm.menuInfo.note || ""
            iconName: "info"
        }
        GooseMenuItem {
            text: "Force quit"
            iconName: "circle-stop"
            shortcutText: "Shift+Del"
            destructive: true
            enabled: tm.menuInfo.canForce
            onTriggered: flow.forceQuit(tm.menuRow)
        }
        GooseMenuSeparator {}
        GooseMenuItem {
            text: tm.menuInfo.paused ? "Resume" : "Pause"
            iconName: tm.menuInfo.paused ? "play" : "pause"
            enabled: tm.menuInfo.canPause
            onTriggered: flow.togglePause(tm.menuRow)
        }
        GooseMenuItem {
            visible: tm.menuInfo.restart === true
            text: "Restart service"
            iconName: "refresh-cw"
            onTriggered: flow.restartService(tm.menuRow)
        }
        GooseMenuSeparator { visible: tm.menuInfo.copyIds === true || tm.menuInfo.copyCmd === true }
        GooseMenuItem {
            visible: tm.menuInfo.copyIds === true
            text: tm.menuInfo.copyIdsLabel || "Copy process ID"
            iconName: "copy"
            onTriggered: tm.copyText(Model.pidList(tm.menuRow).join(" "))
        }
        GooseMenuItem {
            visible: tm.menuInfo.copyCmd === true
            text: "Copy command line"
            iconName: "copy"
            onTriggered: tm.copyText(tm.menuRow.cmd)
        }
    }

    // Narrower than px(1000) the Details are a popup on the row: a peek that closes when the cursor
    // moves or Escape is pressed.
    GoosePopup {
        id: detailsPopup
        title: tm.detailsRow ? Model.displayName(tm.detailsRow) : "Details"
        subtitle: tm.detailsRow ? tm.detailsRow.sub : ""
        iconName: tm.detailsRow ? tm.detailsRow.iconName : ""
        placement: "below"
        align: "start"
        preferredWidth: GooseMetrics.px(380)
        maxHeight: GooseMetrics.px(520)
        onClosed: if (tm.detailsOpen && !tm.detailsDocked) tm.closeDetails()
        // The actions live in the footer, under the scrolling body: they never slide out of sight.
        footerVisible: tm.detailsRow !== null && !tm.detailsClosed
        footerLeadingComponent: Component {
            GooseButton {
                visible: tm.detailsMenu.copyCmd === true
                size: "sm"
                variant: "ghost"
                iconName: "copy"
                text: "Copy command line"
                display: AbstractButton.IconOnly      // the footer is 380 px: Force quit and End task keep the words
                onClicked: tm.copyText(tm.detailsRow.cmd)
            }
        }
        footerComponent: Component {
            RowLayout {
                spacing: Theme.s2
                GooseButton {
                    size: "sm"
                    variant: "ghost"
                    iconName: "circle-stop"
                    text: "Force quit"
                    enabled: tm.detailsMenu.canForce === true
                    onClicked: flow.forceQuit(tm.detailsRow)
                }
                GooseButton {
                    size: "sm"
                    iconName: "circle-x"
                    text: "End task"
                    enabled: tm.detailsMenu.canEnd === true
                    onClicked: flow.endTask(tm.detailsRow)
                }
            }
        }
        bodyComponent: Component {
            DetailsPanel {
                Layout.fillWidth: true
                showHeader: false
                showActions: false
                row: tm.detailsRow
                details: tm.detailsData
                fmt: tm.fmt
                nowSec: tm.detailsAt
                tree: tm.treeShown
                tcpOnly: tm.tcpOnly
                onCopyRequested: text => tm.copyText(text)
            }
        }
    }

    function copyText(text) {
        if (!testMode)
            Quickshell.clipboardText = text;
    }

    // Centred on the content, not on the window (the sidebar takes the left).
    GooseToast {
        id: toast
        anchors.horizontalCenterOffset: sidebar.width / 2
        anchors.bottomMargin: tm.isList ? GooseMetrics.px(56) : Theme.s5
    }
}
