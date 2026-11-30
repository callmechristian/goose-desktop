pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "GooseStyle.js" as Style
import "PStyle.js" as P

// A panel of the profile (Signal look): a mono micro-label header with an icon, an optional action ("+ Chip"), the known
// pips and the body. In the narrow layout (`compact`) the panel is a one-line row with a live preview and a chevron; a tap
// expands the same body underneath. The body goes in as children; `preview` is what the row shows when collapsed.
Rectangle {
    id: panel
    property string panelKey: ""
    property string label: ""
    property string compactLabel: ""
    property string iconName: "info"
    property string actionText: ""
    property string actionIcon: "plus"
    property int known: 0
    property int total: 0
    property bool compact: false
    property bool expanded: false
    property bool bodyVisible: true
    property bool ready: true            // false: the panel is not shown at all (a stage that is not built yet)
    property Component preview: null
    property int bodyPadding: GooseMetrics.px(14)
    default property alias content: body.data
    property alias headerContent: headExtras.data     // extra controls in the header, left of the pips (the timeline's zoom buttons)
    signal actionClicked()
    signal toggled()

    property real flashLevel: 0
    function flash(): void { if (compact) expanded = true; flashAnim.restart(); }
    SequentialAnimation {
        id: flashAnim
        NumberAnimation { target: panel; property: "flashLevel"; to: 1; duration: 140 }
        PauseAnimation { duration: 500 }
        NumberAnimation { target: panel; property: "flashLevel"; to: 0; duration: 900 }
    }
    readonly property bool open: !compact || expanded
    radius: GooseMetrics.px(compact ? 14 : 16)
    color: "#121517"
    border.width: GooseMetrics.border
    border.color: flashLevel > 0 ? Qt.rgba(0.851, 0.545, 0.373, 0.15 + 0.7 * flashLevel) : P.line
    visible: ready
    Layout.fillWidth: true
    implicitHeight: column.implicitHeight
    objectName: "panel_" + panelKey

    ColumnLayout {
        id: column
        anchors { left: parent.left; right: parent.right; top: parent.top }
        spacing: 0
        Item {
            id: head
            Layout.fillWidth: true
            Layout.preferredHeight: GooseMetrics.px(panel.compact ? 56 : 38)
            Rectangle {
                visible: panel.open && !panel.compact
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                height: GooseMetrics.border
                color: P.line
            }
            RowLayout {
                anchors { fill: parent; leftMargin: GooseMetrics.px(panel.compact ? 12 : 14); rightMargin: GooseMetrics.px(panel.compact ? 12 : 12) }
                spacing: GooseMetrics.px(panel.compact ? 10 : 8)
                PIcon { name: panel.iconName; size: GooseMetrics.px(panel.compact ? 15 : 14); stroke: 1.9; color: P.accentText }
                Text {
                    Layout.preferredWidth: panel.compact ? GooseMetrics.px(86) : -1
                    text: panel.compact && panel.compactLabel.length ? panel.compactLabel : panel.label
                    color: P.muted
                    font.family: Style.mono
                    font.pixelSize: GooseMetrics.px(10.5)
                    font.weight: Font.DemiBold
                    font.letterSpacing: 1.3
                    font.capitalization: Font.AllUppercase
                }
                Loader {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    active: panel.compact && panel.preview !== null && !panel.expanded
                    sourceComponent: panel.preview
                    clip: true
                }
                Item { Layout.fillWidth: true; visible: !(panel.compact && !panel.expanded && panel.preview !== null) }
                Rectangle {
                    visible: !panel.compact && panel.actionText.length > 0
                    objectName: "panelAction"
                    implicitHeight: GooseMetrics.px(24)
                    implicitWidth: actionRow.implicitWidth + GooseMetrics.px(18)
                    radius: GooseMetrics.px(7)
                    color: actionArea.containsMouse ? P.controlHover : P.control
                    border.width: GooseMetrics.border
                    border.color: P.line
                    Row {
                        id: actionRow
                        anchors.centerIn: parent
                        spacing: GooseMetrics.px(5)
                        PIcon { anchors.verticalCenter: parent.verticalCenter; name: panel.actionIcon; size: GooseMetrics.px(12); stroke: 2.2; color: P.muted }
                        Text { anchors.verticalCenter: parent.verticalCenter; text: panel.actionText; color: P.muted; font.family: Style.font; font.pixelSize: GooseMetrics.px(11); font.weight: Font.DemiBold }
                    }
                    MouseArea { id: actionArea; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: panel.actionClicked() }
                }
                Row { id: headExtras; visible: !panel.compact && children.length > 0; Layout.alignment: Qt.AlignVCenter; spacing: GooseMetrics.px(6) }
                Pips { known: panel.known; total: panel.total; showCount: !panel.compact || panel.expanded }
                PIcon {
                    visible: panel.compact
                    name: panel.expanded ? "chevron-up" : "chevron-down"
                    size: GooseMetrics.px(16); stroke: 2; color: P.subtle
                }
            }
            MouseArea {
                anchors.fill: parent
                enabled: panel.compact
                cursorShape: Qt.PointingHandCursor
                onClicked: { panel.expanded = !panel.expanded; panel.toggled(); }
            }
        }
        Item {
            visible: panel.open && panel.bodyVisible
            Layout.fillWidth: true
            Layout.preferredHeight: body.implicitHeight + 2 * panel.bodyPadding
            ColumnLayout {
                id: body
                anchors { left: parent.left; right: parent.right; top: parent.top; margins: panel.bodyPadding }
                spacing: GooseMetrics.px(10)
            }
        }
    }
}
