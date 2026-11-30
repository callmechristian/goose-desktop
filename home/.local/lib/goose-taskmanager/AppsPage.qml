import QtQuick

// The Apps page: agents, apps, background and system tasks as expandable groups in one table.
// All state lives in TaskManager (`tm`); this wires the shared ProcessTable to it. While the list is
// held under the pointer, a closed app stays as a "Closed" row and a new one waits under a trailing
// "Just started" label (Model.holdRows) until the pointer has rested for 30 s or left.
Item {
    id: page

    required property var tm
    readonly property bool pointerInside: table.pointerInside
    property alias table: table

    ProcessTable {
        id: table
        anchors.fill: parent
        mode: "apps"
        rows: page.tm.appsRows
        model: page.tm.appsModel
        currentKey: page.tm.currentKey
        sortColumn: page.tm.sortApps.column
        sortDescending: page.tm.sortApps.descending
        memTotal: page.tm.memTotal
        loading: !page.tm.groupsSeen && page.tm.errorText.length === 0
        errorText: page.tm.errorText
        query: page.tm.searchText.trim()
        frozen: page.tm.frozen
        tcpOnly: page.tm.tcpOnly
        onSortRequested: id => page.tm.sortBy(id)
        onCurrentRequested: key => page.tm.setCurrent(key, true)
        onToggleRequested: key => page.tm.toggleExpand(key)
        onSectionToggled: section => page.tm.toggleSection(section)
        onMenuRequested: (key, source, x, y) => page.tm.openMenu(key, source, x, y)
        onPointerMoved: page.tm.noteActivity()
        onRetry: page.tm.retry()
        onClearSearch: page.tm.clearSearch()
    }
}
