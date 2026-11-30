import QtQuick

// The Processes page: every process of the current filter as one sortable table, flat or as a tree
// of parents and children (`tm.treeMode`, the "Flat | Tree" choice in TaskManager's header beside
// "Mine | All" and the kernel-thread switch). While the list is held under the pointer, a closed
// process stays as a "Closed" row and new ones are appended (Model.holdRows).
Item {
    id: page

    required property var tm
    readonly property bool pointerInside: table.pointerInside
    property alias table: table

    ProcessTable {
        id: table
        anchors.fill: parent
        mode: "processes"
        rows: page.tm.procRows
        model: page.tm.procModel
        currentKey: page.tm.currentKey
        sortColumn: page.tm.sortProcs.column
        sortDescending: page.tm.sortProcs.descending
        memTotal: page.tm.memTotal
        loading: !page.tm.procsSeen && page.tm.errorText.length === 0
        errorText: page.tm.errorText
        query: page.tm.searchText.trim()
        frozen: page.tm.frozen
        tcpOnly: page.tm.tcpOnly
        mineOnly: page.tm.mineOnly
        treeMode: page.tm.treeMode
        onSortRequested: id => page.tm.sortBy(id)
        onCurrentRequested: key => page.tm.setCurrent(key, true)
        onToggleRequested: key => page.tm.toggleExpand(key)
        onSectionToggled: section => page.tm.toggleSection(section)
        onMenuRequested: (key, source, x, y) => page.tm.openMenu(key, source, x, y)
        onPointerMoved: page.tm.noteActivity()
        onRetry: page.tm.retry()
        onClearSearch: page.tm.clearSearch()
        onSearchAllRequested: page.tm.mineOnly = false
    }
}
