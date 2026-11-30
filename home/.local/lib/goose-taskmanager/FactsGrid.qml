pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "style"

// Label and value pairs under a performance graph: labels fontSmall textMuted, values fontBody text
// with tabular figures. 4 columns from px(640) wide, 2 from px(300), else 1 (the default window's 808 px card gets 4). A fact with a `tone`
// shows its value as a GooseBadge (the pressure word), never colour alone: the badge carries an icon
// and the word.
//     FactsGrid { facts: [{label: "Speed", text: "2.1 GHz", tone: "", icon: "", elide: ""}] }
// A fact with `elide: "middle"` (a path, a chain of names) keeps both ends when it is too long; whenever a
// value is cut, hovering it shows the whole value in a tooltip and a screen reader hears it all. In the
// grid such a fact spans every column, so a path gets the whole row.
// `compact` is the docked Details panel's layout: one line per fact, the label on the left (a fixed width),
// the value after it, so a panel of facts reads like a list instead of a column of two-line cells.
// The facts array is replaced every tick; the cells follow its length, so they stay built.
Item {
    id: grid

    property var facts: []                  // [{label, text, tone, icon, elide}] from Model.*Facts
    property bool compact: false            // one line per fact: label, value

    readonly property int columns: compact ? 1 : width >= GooseMetrics.px(640) ? 4 : width >= GooseMetrics.px(300) ? 2 : 1
    readonly property real labelWidth: GooseMetrics.px(104)

    implicitWidth: layout.implicitWidth
    implicitHeight: layout.implicitHeight

    GridLayout {
        id: layout
        width: parent.width
        columns: grid.columns
        columnSpacing: grid.compact ? Theme.s2 : Theme.s6
        rowSpacing: grid.compact ? Theme.s2 : Theme.s3
        uniformCellWidths: !grid.compact

        Repeater {
            model: grid.facts ? grid.facts.length : 0
            delegate: GridLayout {
                id: cell
                required property int index
                readonly property var fact: grid.facts[index] || ({label: "", text: "", tone: "", icon: "", elide: ""})
                readonly property bool middle: fact.elide === "middle"
                readonly property bool cut: valueText.truncated
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignTop
                Layout.columnSpan: !grid.compact && cell.middle ? Math.min(grid.columns, layout.columns) : 1
                // Compact: label and value on one line. Roomy: the label over the value.
                columns: grid.compact ? 2 : 1
                columnSpacing: Theme.s2
                rowSpacing: Theme.space(0.5)
                Accessible.role: Accessible.StaticText
                Accessible.name: fact.label + ": " + fact.text
                Accessible.description: cell.cut ? fact.text : ""

                Text {
                    id: labelText
                    Layout.fillWidth: !grid.compact
                    Layout.preferredWidth: grid.compact ? grid.labelWidth : -1
                    Layout.alignment: grid.compact ? Qt.AlignBaseline : Qt.AlignTop
                    text: cell.fact.label
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Theme.textMuted
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                    // A long label (a graphics device's name) is cut in the dock: hovering gives it whole.
                    HoverHandler { id: labelHover }
                    GooseToolTip {
                        visible: labelHover.hovered && labelText.truncated
                        text: cell.fact.label
                    }
                }
                Text {
                    id: valueText
                    Layout.fillWidth: true
                    Layout.alignment: grid.compact ? Qt.AlignBaseline : Qt.AlignTop
                    visible: cell.fact.tone === ""
                    text: cell.fact.text
                    textFormat: Text.PlainText
                    elide: cell.middle ? Text.ElideMiddle : Text.ElideRight
                    color: Theme.text
                    font.family: Theme.font
                    font.pixelSize: Theme.fontBody
                    font.features: { "tnum": 1 }
                    HoverHandler { id: valueHover }
                    GooseToolTip {
                        visible: valueHover.hovered && valueText.truncated
                        text: cell.fact.text
                    }
                }
                GooseBadge {
                    Layout.alignment: Qt.AlignTop
                    visible: cell.fact.tone !== ""
                    text: cell.fact.text
                    tone: cell.fact.tone === "" ? "neutral" : cell.fact.tone
                    iconName: cell.fact.icon
                }
            }
        }
    }
}
