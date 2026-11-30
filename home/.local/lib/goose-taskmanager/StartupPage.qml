pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell
import "Model.js" as Model
import "StartupModel.js" as SM
import "style"

// The Startup page: what starts when you log in, in four sections (the desktop session's own lines,
// apps and helpers from autostart files, background services, and timers), with honest cost columns
// ("Idle cost", never "Startup impact": nothing records boot-time cost), a boot-timing line, and a
// switch per row that the sampler allows. ServicesPage is this page in `mode: "services"`.
//
// TaskManager hosts it as `StartupPage { tm: tm }` (a Loader, while the page shows) and the page wires
// itself to it: the latest message is tm.startupData (ServicesPage: tm.servicesData); a command goes out
// through tm.request(command), which adds the request's id and returns it ("" when the sampler is not
// there); results come back on tm.resultReceived and the journal's reply in tm.journalData; toasts go
// through tm.showToast and the clipboard through tm.copyText; and the Services scope is tm.servicesScope
// (TaskManager tells the sampler). What the host still does for it:
//   - the controls: the page has none of its own. Services' search, scope and filter are TaskManager's
//     page header (as on Processes) and bind to this page: `searchText` (read and write), `scope`
//     (tm.servicesScope: the header sets it), `filter` (read and write: all | running | failed | enabled),
//     and the option lists `scopeModel` and `filterModel` ([{id, label}]; one label, "Starts
//     automatically", for both scopes). The header's search field tells the page it has the focus through
//     `searchFocused` (bind it) and takes the focus when the page emits searchRequested(typed): `typed`
//     is "" for "/" or the first letter of a type-to-search word, which goes into the field;
//   - keys: handleKey(key, modifiers, text, inSearch) when the page shows (Up, Down, PageUp, PageDown,
//     Home and End move the cursor, Space flips the row's switch, Menu or Shift+F10 opens its menu, and
//     on Services "/" or a letter goes to the header's search);
//   - dialogOpen and menuOpen say a dialog or menu has the keyboard (Escape belongs to it), and
//     searching, searchFocused (pass it as `inSearch`) and clearSearch() are Services' own search (Escape
//     clears it before it closes the window); focusSearch() is Find (Ctrl+F);
//   - caption is the line under the page title.
//
// Rows are StartupModel's; they sit in a ListModel kept by a keyed diff so delegates persist. Order
// changes are rationed like the other tables: positions hold while the pointer is over the list, a
// key moved the cursor in the last 3 s, a menu or dialog is open, or the window is frozen.
Item {
    id: page

    required property var tm
    property string mode: "startup"         // startup | services
    property var message: page.tm ? (page.services ? page.tm.servicesData : page.tm.startupData) : null
    property string scope: page.services && page.tm && page.tm.servicesScope ? page.tm.servicesScope : "user"
    property string filter: "all"           // services: all | running | failed | enabled
    property string searchText: ""          // services (TaskManager's header field writes it)
    property bool searchFocused: false      // the header's search field has the keyboard (the host binds it)
    readonly property var scopeModel: SM.SCOPE_OPTIONS
    readonly property var filterModel: SM.FILTER_OPTIONS
    property var sort: ({column: "name", descending: false})
    property string currentKey: ""

    readonly property bool services: mode === "services"
    readonly property bool systemScope: services && scope === "system"
    readonly property var live: message && !(services && (message.scope || "user") !== scope) ? message : null
    readonly property var items: live ? ((services ? live.units : live.items) || []) : []
    readonly property bool loaded: live !== null
    readonly property string errorText: page.tm ? page.tm.errorText : ""
    readonly property bool narrowed: searching || filter !== "all"
    readonly property int shownCount: {
        let n = 0;
        for (let i = 0; i < rows.length; ++i)
            if (rows[i].kind !== "header")
                n++;
        return n;
    }
    readonly property string caption: services ? SM.servicesCaption(live, scope, narrowed ? shownCount : -1) : SM.startupCaption(live)
    readonly property bool searching: SM.parseTerms(searchText).length > 0
    readonly property bool pointerInside: table.pointerInside
    readonly property bool dialogOpen: flow.dialogOpen
    readonly property bool menuOpen: flow.menuOpen
    property bool keyHold: false            // a key moved the cursor lately: rows stay where they are
    readonly property bool holdPositions: pointerInside || keyHold || dialogOpen || menuOpen || (page.tm ? page.tm.frozen : false)
    property var rows: []
    property var rank: null
    property alias table: table
    property alias flow: flow
    readonly property var currentRow: {
        const index = SM.indexOfKey(rows, currentKey);
        return index >= 0 ? rows[index] : null;
    }
    readonly property bool loading: !loaded && errorText.length === 0
    signal searchRequested(string typed)    // Services: the header's search field takes the keyboard (and `typed`)
    readonly property var boot: !services && live ? SM.bootSummary(live.boot) : SM.bootSummary(null)

    // ---- Rows

    function applyOps(model, ops) {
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

    function options(reorder) {
        const t = page.tm;
        const ncpu = t && t.hello && t.hello.ncpu > 0 ? t.hello.ncpu : 1;
        return {fmt: t ? t.fmt : undefined, memTotal: t ? t.memTotal : 0, ncpu: ncpu, now: Date.now() / 1000,
                home: Quickshell.env("HOME") || "", sort: page.sort, rank: reorder ? null : page.rank,
                terms: SM.parseTerms(page.searchText), filter: page.filter, scope: page.scope,
                optimistic: flow.optimistic, pending: flow.pending};
    }

    function rebuild(force) {
        const reorder = force || page.rank === null || !page.holdPositions;
        const o = options(reorder);
        const out = page.services ? SM.servicesRows(page.live, o) : SM.startupRows(page.live, o);
        const before = SM.stopIndexOfKey(page.rows, page.currentKey);
        const table = page.table;
        const anchor = reorder && table.listShown ? table.viewAnchor() : null;
        applyOps(model, Model.diffOps(page.rows, out));
        page.rows = out;
        if (reorder)
            page.rank = SM.rankMap(out);
        const key = SM.settleKey(out, page.currentKey, before);
        if (key !== page.currentKey)
            page.currentKey = key;
        if (anchor)
            table.restoreAnchor(anchor);
        // From the message itself: `items` (a binding) may not have caught up with `live` yet.
        flow.reconcile(page.live ? ((page.services ? page.live.units : page.live.items) || []) : []);
    }

    onLiveChanged: rebuild(false)
    onSortChanged: rebuild(true)
    onFilterChanged: rebuild(true)
    onSearchTextChanged: rebuild(true)
    onScopeChanged: {
        page.rank = null;
        rebuild(true);
    }
    onHoldPositionsChanged: if (!holdPositions && page.rank !== null) rebuild(false)
    Component.onCompleted: rebuild(true)

    ListModel { id: model }

    // ---- Cursor and keys

    function setCurrent(key, fromPointer) {
        page.currentKey = key;
        if (!fromPointer && page.currentRow && typeof Accessible.announce === "function")
            Accessible.announce(SM.describeRow(page.currentRow));
    }

    function holdForKeys() {
        page.keyHold = true;
        keyHoldTimer.restart();
    }

    function moveCursor(move) {
        holdForKeys();
        const next = SM.moveCursor(page.rows, page.currentKey, move, table.visibleRows - 1);
        if (next !== page.currentKey)
            setCurrent(next, false);
        table.reveal(page.currentKey);
    }

    function toggleCurrent() {
        const row = page.currentRow;
        if (!row)
            return;
        flow.toggle(row, !row.enabled);
    }

    function openMenuForCurrent() {
        const row = page.currentRow;
        if (!row)
            return;
        const item = table.rowItemForKey(row.rkey);
        if (item)
            flow.openMenu(row, item, Math.round(item.width / 2), item.height);
        else
            flow.openMenu(row, page, Math.round(page.width / 2), Math.round(page.height / 3));
    }

    // Fixtures: the menu on a row.
    function openContextMenuFor(key) {
        const index = SM.indexOfKey(page.rows, key);
        if (index < 0)
            return;
        setCurrent(key, true);
        table.reveal(key);
        const item = table.rowItemForKey(key);
        flow.openMenu(page.rows[index], item || page, item ? Math.round(item.width / 2) : 40, item ? item.height : 40);
    }

    // Find: the header's search field takes the keyboard.
    function focusSearch() {
        if (page.services)
            page.searchRequested("");
    }

    function clearSearch() {
        page.searchText = "";
        canvasFocus();
    }

    // A key at the window level: true when it was used. `inSearch` is whether a search field has the
    // focus (it keeps bare letters, Home, End and Space).
    function handleKey(key, modifiers, text, inSearch) {
        if (key === Qt.Key_Menu || (key === Qt.Key_F10 && (modifiers & Qt.ShiftModifier))) {
            openMenuForCurrent();
            return true;
        }
        if (modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))
            return false;
        if (key === Qt.Key_Up || key === Qt.Key_Down || key === Qt.Key_PageUp || key === Qt.Key_PageDown) {
            moveCursor(key === Qt.Key_Up ? "up" : key === Qt.Key_Down ? "down" : key === Qt.Key_PageUp ? "pageup" : "pagedown");
            if (inSearch)
                canvasFocus();
            return true;
        }
        if (inSearch)
            return false;
        if (key === Qt.Key_Home) moveCursor("home");
        else if (key === Qt.Key_End) moveCursor("end");
        else if (key === Qt.Key_Space) toggleCurrent();
        else if (text === "/" && page.services) focusSearch();
        else if (page.services && text.length === 1 && text > " ") page.searchRequested(text);
        else return false;
        return true;
    }

    // Hands the keyboard back to the window's key handler (the page keeps no focus of its own): TaskManager.go
    // to the page it is on ends with the canvas taking the focus.
    function canvasFocus() {
        if (page.tm && typeof page.tm.go === "function")
            page.tm.go(page.tm.page);
    }

    Timer { id: keyHoldTimer; interval: 3000; onTriggered: page.keyHold = false }

    // ---- Sorting

    function sortBy(id) {
        const now = page.sort;
        page.sort = now.column === id ? {column: id, descending: !now.descending}
                                      : {column: id, descending: SM.defaultDescending(id)};
    }

    // ---- Actions

    StartupFlow {
        id: flow
        services: page.services
        systemScope: page.systemScope
        testMode: page.tm ? page.tm.testMode : false
        sender: command => page.tm ? page.tm.request(command) : ""
        onToast: (text, tone) => page.tm.showToast(text, tone)
        onChanged: page.rebuild(false)
        onCopyRequested: (text, what) => {
            page.tm.copyText(text);
            page.tm.showToast("Copied " + what, "neutral");
        }
    }

    // The answers: results that are not the end flow's, and the journal's reply.
    Connections {
        target: page.tm
        ignoreUnknownSignals: true
        function onResultReceived(msg) { flow.handleResult(msg); }
        function onJournalDataChanged() {
            if (page.tm.journalData)
                flow.handleJournal(page.tm.journalData);
        }
    }

    // ---- Layout

    ColumnLayout {
        anchors.fill: parent
        spacing: Theme.s3

        // The boot-timing line (Startup only): the last startup's total and where it went. It starts on
        // the caption's edge; a wrapped line starts under the text, not under the icon. While the first
        // message is out a skeleton holds its place, so the table doesn't jump when it arrives. Below
        // px(560) the phases move into a tooltip.
        Item {
            id: bootStrip
            visible: !page.services && (page.boot.hasData || page.loading)
            Layout.fillWidth: true
            // While loading, a wide strip reserves two lines (the loaded line usually wraps to two), so the table does not jump.
            Layout.preferredHeight: page.loading ? (bootStrip.wide ? 2 * bootSkeleton.height + Theme.s1 + Theme.s1 : bootSkeleton.height + Theme.s1)
                                                 : bootFlow.height + Theme.s1
            readonly property bool wide: width >= GooseMetrics.px(560)
            readonly property var parts: page.boot.phases.concat(page.boot.login)
            Accessible.role: Accessible.StaticText
            Accessible.name: page.boot.headline + (parts.length > 0 ? ": "
                             + parts.map(p => p.label + " " + p.text).join(", ") : "")

            GooseSkeleton {
                id: bootSkeleton
                visible: page.loading
                width: GooseMetrics.px(320)
                height: Math.ceil(Theme.fontSmall * 1.4)
            }
            GooseIcon {
                visible: !page.loading
                name: "timer"
                size: Theme.iconSm
                stroke: Theme.iconStroke
                color: Theme.textMuted
            }
            Flow {
                id: bootFlow
                visible: !page.loading
                x: Theme.iconSm + Theme.s2
                width: parent.width - x
                spacing: 0
                Text {
                    text: page.boot.headline !== "" ? page.boot.headline : "Last startup"
                    textFormat: Text.PlainText
                    // A narrow window wraps the headline at a word; it never runs past the edge.
                    width: Math.min(implicitWidth, bootFlow.width)
                    wrapMode: Text.WordWrap
                    rightPadding: Theme.s5
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                    font.weight: Theme.weightMedium
                    font.features: { "tnum": 1 }
                }
                Repeater {
                    model: bootStrip.wide ? bootStrip.parts : []
                    delegate: Row {
                        id: phase
                        required property var modelData
                        spacing: Theme.s1 + Theme.space(0.5)
                        rightPadding: Theme.s5
                        Text {
                            text: phase.modelData.label
                            textFormat: Text.PlainText
                            color: Theme.textSubtle
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                        }
                        Text {
                            text: phase.modelData.text
                            textFormat: Text.PlainText
                            color: Theme.textMuted
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                            font.features: { "tnum": 1 }
                        }
                    }
                }
            }
            HoverHandler { id: bootHover; enabled: !bootStrip.wide && bootStrip.parts.length > 0 }
            GooseToolTip {
                text: bootStrip.parts.map(p => p.label + " " + p.text).join("\n")
                visible: bootHover.hovered && !bootStrip.wide && bootStrip.parts.length > 0
            }
        }

        GooseNotice {
            visible: page.systemScope
            Layout.fillWidth: true
            size: "sm"
            tone: "neutral"
            iconName: "lock-keyhole"
            text: "System services are read-only here. Changing one needs administrator access."
        }

        StartupTable {
            id: table
            Layout.fillWidth: true
            Layout.fillHeight: true
            mode: page.mode
            scope: page.scope
            rows: page.rows
            model: model
            currentKey: page.currentKey
            sortColumn: page.sort.column
            sortDescending: page.sort.descending
            loading: page.loading
            errorText: page.errorText
            frozen: page.tm ? page.tm.frozen : false
            emptyIcon: page.searching ? "search" : page.filter === "failed" ? "circle-check" : page.services ? "wrench" : "power"
            emptyTitle: {
                const q = page.searchText.trim();
                if (page.searching) return "No matches";
                if (page.filter === "failed") return "Nothing has failed";
                if (page.filter === "running") return "Nothing is running";
                if (page.filter === "enabled") return "Nothing starts automatically";
                return page.services ? "No services found" : "Nothing starts at login";
            }
            emptyBody: {
                const q = page.searchText.trim();
                if (page.searching)
                    return "No service matches “" + (q.length > 40 ? q.slice(0, 40) + "…" : q) + "”.";
                return page.services ? "" : "Apps and services you turn on will show up here.";
            }
            emptyActionText: page.searching ? "Clear search" : page.filter !== "all" ? "Show all" : ""
            onEmptyAction: {
                if (page.searching)
                    page.clearSearch();
                else
                    page.filter = "all";
            }
            onSortRequested: id => page.sortBy(id)
            onCurrentRequested: key => page.setCurrent(key, true)
            onToggleRequested: (key, on) => {
                const index = SM.indexOfKey(page.rows, key);
                if (index >= 0)
                    flow.toggle(page.rows[index], on);
            }
            onActionRequested: (key, action) => {
                const index = SM.indexOfKey(page.rows, key);
                if (index >= 0 && action === "repair")
                    flow.repair(page.rows[index]);
            }
            onMenuRequested: (key, source, x, y) => {
                page.setCurrent(key, true);
                const index = SM.indexOfKey(page.rows, key);
                if (index >= 0)
                    flow.openMenu(page.rows[index], source, x, y);
            }
            onRetry: page.tm.retry()
        }
    }
}
