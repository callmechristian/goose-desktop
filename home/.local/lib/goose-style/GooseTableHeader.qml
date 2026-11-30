pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// The column headings of a data table: a quiet row of sortable labels over a lineStrong hairline.
//     GooseTableHeader {
//         width: parent.width
//         sortColumn: table.sortId; sortDescending: table.descending
//         columns: [{id: "name", label: "Name"},
//                   {id: "cpu", label: "CPU", width: GooseMetrics.px(72), align: "right"},
//                   {id: "pid", label: "PID", width: GooseMetrics.px(64), align: "right", sortable: false}]
//         onSortRequested: id => table.sortBy(id)
//     }
// columns: [{id, label, width, align, sortable}]. width is in px (0 or left out: the column fills,
//   so exactly one column fills, the name); align "left" (default) or "right" (numbers); sortable
//   defaults to true. Give GooseTableRow the same widths (its `cells`, and `statusWidth` for a
//   status column), and the labels line up with the numbers under them.
// sortColumn is the id of the sorted column, sortDescending its direction (the arrow). Nothing
//   sorts by itself: the header only asks (sortRequested(id)); the view decides the direction.
// Place it above the list, not inside it, so it stays put while the rows scroll.
// Labels are fontCaption medium in textMuted (text while sorted, hovered or focused); the sorted
//   column adds an arrow beside its label. Each sortable heading is one tab stop: Left and Right
//   move between headings, Enter and Space sort (Space is the button's own). Its height is controlSm and its labels start on
//   the rows' content edge (Theme.s3).
Item {
    id: header

    property var columns: []                // [{id, label, width, align, sortable}]
    property string sortColumn              // id of the sorted column
    property bool sortDescending: false
    property string previewState: ""        // "" | "hover" | "pressed" | "focus" (galleries): on the first unsorted heading
    signal sortRequested(string id)

    // Where the labels start: the row's content edge (Theme.s3) minus a heading's own inset.
    readonly property int edge: Theme.s1
    readonly property int labelInset: Theme.s2
    readonly property int previewIndex: {
        const list = columns || []
        for (let i = 0; i < list.length; ++i)
            if (list[i].sortable !== false && list[i].id !== sortColumn)
                return i
        for (let j = 0; j < list.length; ++j)
            if (list[j].sortable !== false)
                return j
        return -1
    }

    // Moves the keyboard focus from heading `from` by `step` to the next sortable one.
    function focusFrom(from, step) {
        const list = columns || []
        for (let i = from + step; i >= 0 && i < list.length; i += step) {
            const cell = list[i].sortable !== false ? cells.itemAt(i) : null
            if (cell) {
                cell.forceActiveFocus(Qt.TabFocusReason)
                return
            }
        }
    }

    implicitWidth: row.implicitWidth + 2 * edge
    implicitHeight: Theme.controlSm
    opacity: enabled ? 1 : Theme.disabledOpacity
    Accessible.role: Accessible.Row
    Accessible.name: "Columns"

    RowLayout {
        id: row
        x: header.edge
        width: parent.width - 2 * header.edge
        height: parent.height - Theme.hairline
        spacing: 0

        Repeater {
            id: cells
            model: header.columns ? header.columns.length : 0
            delegate: AbstractButton {
                id: cell
                required property int index
                // A column removed while the strip is re-measured leaves a delegate that reads past the end for a moment.
                readonly property var spec: (header.columns && header.columns[index]) || ({id: "", label: ""})
                readonly property bool sortable: spec.sortable !== false
                readonly property bool alignRight: spec.align === "right"
                readonly property bool sorted: spec.id === header.sortColumn
                readonly property string preview: index === header.previewIndex ? header.previewState : ""
                readonly property bool hoverActive: sortable && enabled && (hovered || preview === "hover")
                readonly property bool pressActive: sortable && enabled && (down || preview === "pressed")
                readonly property bool focusActive: sortable && (visualFocus || preview === "focus")

                Layout.fillWidth: !(spec.width > 0)
                Layout.preferredWidth: spec.width > 0 ? spec.width : 0
                Layout.minimumWidth: spec.width > 0 ? spec.width : 0
                Layout.fillHeight: true
                padding: 0
                leftPadding: header.labelInset
                rightPadding: header.labelInset
                hoverEnabled: sortable
                focusPolicy: sortable ? Qt.StrongFocus : Qt.NoFocus

                Accessible.role: Accessible.ColumnHeader
                Accessible.name: sortable ? "Sort by " + spec.label : spec.label
                Accessible.description: sortable && sorted ? (header.sortDescending ? "Sorted high to low" : "Sorted low to high") : ""

                Keys.onReturnPressed: if (sortable) cell.clicked()
                Keys.onEnterPressed: if (sortable) cell.clicked()
                Keys.onLeftPressed: header.focusFrom(index, -1)
                Keys.onRightPressed: header.focusFrom(index, 1)
                onClicked: if (sortable) header.sortRequested(spec.id)

                background: Rectangle {
                    radius: Theme.radiusSm
                    color: cell.pressActive ? Theme.pressTint : cell.hoverActive ? Theme.hoverTint : Theme.clear
                    Behavior on color {
                        enabled: Theme.motion
                        ColorAnimation { duration: Theme.durFast }
                    }
                }
                contentItem: Item {
                    implicitWidth: label.implicitWidth + (arrow.visible ? Theme.s1 + arrow.width : 0)
                    implicitHeight: label.implicitHeight

                    Text {
                        id: label
                        // Right-aligned columns keep the label on the numbers' right edge and put the arrow before it.
                        x: cell.alignRight ? parent.width - width : 0
                        width: Math.min(implicitWidth, Math.max(0, parent.width - (arrow.visible ? Theme.s1 + arrow.width : 0)))
                        anchors.verticalCenter: parent.verticalCenter
                        text: cell.spec.label
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: cell.sorted || cell.hoverActive || cell.focusActive ? Theme.text : Theme.textMuted
                        font.family: Theme.font
                        font.pixelSize: Theme.fontCaption
                        font.weight: Theme.weightMedium
                        Behavior on color {
                            enabled: Theme.motion
                            ColorAnimation { duration: Theme.durFast }
                        }
                    }
                    GooseIcon {
                        id: arrow
                        visible: cell.sortable && cell.sorted
                        anchors.verticalCenter: parent.verticalCenter
                        x: cell.alignRight ? label.x - Theme.s1 - width : label.x + label.width + Theme.s1
                        name: header.sortDescending ? "arrow-down" : "arrow-up"
                        size: Theme.iconXs
                        stroke: Theme.iconStroke
                        color: Theme.text
                    }
                }

                GooseFocusRing {
                    target: cell
                    radius: Theme.radiusSm
                    offset: -Theme.focusWidth
                    shown: cell.focusActive
                }
            }
        }
    }

    Rectangle {
        anchors.bottom: parent.bottom
        width: parent.width
        height: Theme.hairline
        color: Theme.lineStrong
    }
}
