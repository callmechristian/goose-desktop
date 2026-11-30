pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "style"

// A short "who is using this" list on a Performance page (Network and GPU: Top apps):
// a card with a title, a line that says what is counted, an optional badge (Network's "TCP only"), and up
// to eight rows of an icon, a name and two figures, in the data table's own look (GooseTableHeader over
// GooseTableRows, no sorting: the order is the sampler's, the biggest first).
//     TopAppsCard {
//         title: "Top apps"; subtitle: "Sending and receiving now"
//         badgeText: "TCP only"; badgeHint: "Only TCP traffic is counted per app."
//         columns: [{label: "Download", width: GooseMetrics.px(104)}, {label: "Upload", width: GooseMetrics.px(104)}]
//         rows: [{iconName: "globe", title: "Firefox", subtitle: "", cells: [{text: "1.4 MB/s"}, {text: "210 KB/s"}], tip: ""}]
//         emptyText: "No app is using the network right now"; emptyIcon: "network"
//     }
// A row's cells are GooseTableRow's ({text, heat, muted}); a cell with no text shows nothing, never a dash.
// `tip` is the row's hover hint (what the figures are). The card keeps the rows it is given: assign a fresh
// array per tick, and the delegates stay built while the count holds. Names are drawn as plain text. A row
// with `muted: true` (Network's "Unattributed", the remainder that is not an app) has its name and figures
// quieter. The rows are a readout: they take no press and show no hover tint (a hint shows on hover).
// The title, the table header and the rows share one left edge, the card's own padding (the table parts
// reach out by their inner padding to meet it).
GooseCard {
    id: card

    property string badgeText: ""           // a neutral badge in the header ("TCP only")
    property string badgeHint: ""           // its tooltip
    property var columns: []                // [{label, width}] after the name column: two of them
    property var rows: []                   // [{iconName, title, subtitle, cells: [{text, heat, muted}], tip, muted}]
    property string emptyText: ""           // shown while there are no rows
    property string emptyIcon: "activity"   // its icon
    readonly property int count: rows ? rows.length : 0
    readonly property var headerColumns: [{id: "name", label: "Name", width: 0, sortable: false}].concat(
        (columns || []).map((c, i) => ({id: "c" + i, label: c.label, width: c.width, align: "right", sortable: false})))

    level: 0
    spacing: Theme.s1
    Accessible.name: title

    trailing: GooseBadge {
        id: badge
        visible: card.badgeText.length > 0
        text: card.badgeText
        iconName: "info"
        tone: "neutral"
        size: "sm"
        HoverHandler { id: badgeHover }
        GooseToolTip {
            visible: badgeHover.hovered && card.badgeHint.length > 0
            text: card.badgeHint
        }
    }

    GooseTableHeader {
        Layout.fillWidth: true
        Layout.leftMargin: -Theme.s3
        Layout.rightMargin: -Theme.s3
        Layout.topMargin: Theme.s2
        visible: card.count > 0
        columns: card.headerColumns
    }

    Repeater {
        model: card.count
        delegate: GooseTableRow {
            id: row
            required property int index
            readonly property var spec: card.rows[index] || ({iconName: "", title: "", subtitle: "", cells: [], tip: "", muted: false})
            Layout.fillWidth: true
            Layout.leftMargin: -Theme.s3
            Layout.rightMargin: -Theme.s3
            iconName: spec.iconName
            title: spec.title
            subtitle: spec.subtitle
            focusPolicy: Qt.NoFocus
            // A readout: no hover tint and no press (the hint comes from the handler below).
            hoverEnabled: false
            dimmed: spec.muted === true
            cells: (spec.cells || []).map((cell, i) => ({text: cell.text || "", heat: cell.heat || 0, muted: cell.muted === true || spec.muted === true,
                                                          width: card.columns[i] ? card.columns[i].width : 0, align: "right"}))
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton
                onPressed: mouse => mouse.accepted = true
            }
            HoverHandler { id: rowHover }
            GooseToolTip {
                visible: rowHover.hovered && row.spec.tip !== ""
                text: row.spec.tip
            }
        }
    }

    GooseEmptyState {
        Layout.fillWidth: true
        visible: card.count === 0 && card.emptyText.length > 0
        compact: true
        iconName: card.emptyIcon
        title: card.emptyText
    }
}
