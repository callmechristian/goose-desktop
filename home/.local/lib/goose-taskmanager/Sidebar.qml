pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "style"

// The Task Manager's sidebar (an icon rail when narrow, like Settings): the brand, the Apps and
// Processes pages, a "System" label over Startup and Services (each hidden while the sampler does not
// offer it: startupPage and servicesPage, TaskManager binds them to hello.features), a "Performance"
// label over the five resources (each with
// its live reading and a sparkline of the last minute), and at the bottom the "Frozen" chip (the Ctrl
// hold on the list, not the Pause action) and the shortcut that opens the app. It holds no data:
// `entries` comes from Model.resourceEntries plus a `values` array. Its height needs about px(560)
// (the window's minimum is px(600)); in the rail the labels give way to a gap.
Rectangle {
    id: side

    property string page: "apps"
    property bool rail: false
    property bool frozen: false
    property bool loading: false            // before the first tick: entries keep their two-line height
    property bool startupPage: true         // the sampler has the startup backend (hello.features)
    property bool servicesPage: true        // and the services one
    readonly property bool systemPages: startupPage || servicesPage
    property var entries: []                // [{id, page, title, icon, subtitle, values, max, floor}]

    signal navigate(string page)

    readonly property int railWidth: Theme.controlMd + 2 * Theme.s2
    readonly property int fullWidth: GooseMetrics.px(232)

    width: rail ? railWidth : fullWidth
    color: Theme.surface
    Accessible.role: Accessible.Pane
    Accessible.name: "Task Manager navigation"

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: side.rail ? Theme.s2 : Theme.s3
        spacing: Theme.space(0.5)

        // The goose mark and the name, on the navigation's icon and label lines.
        Item {
            id: brand
            readonly property real navIconCenter: Theme.s3 - GooseMetrics.px(2) + Theme.iconSm / 2
            readonly property real navLabelX: Theme.s3 - GooseMetrics.px(2) + Theme.iconSm + Theme.s2 + Theme.space(0.5)
            Layout.fillWidth: true
            Layout.preferredHeight: Theme.controlMd
            Layout.bottomMargin: Theme.s2
            GooseIcon {
                x: side.rail ? Math.round((parent.width - width) / 2) : Math.round(brand.navIconCenter - width / 2)
                anchors.verticalCenter: parent.verticalCenter
                name: "goose"
                size: Theme.iconMd
                stroke: Theme.iconStroke
                color: Theme.text
            }
            Text {
                visible: !side.rail
                x: brand.navLabelX
                width: parent.width - x
                anchors.verticalCenter: parent.verticalCenter
                text: "Task Manager"
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontHeading
                font.weight: Theme.weightSemibold
                font.letterSpacing: Theme.trackingTight
            }
        }

        GooseNavItem {
            objectName: "nav-apps"
            Layout.fillWidth: true
            compact: side.rail
            iconName: "app-window"
            text: "Apps"
            selected: side.page === "apps"
            onClicked: side.navigate("apps")
        }
        GooseNavItem {
            objectName: "nav-processes"
            Layout.fillWidth: true
            compact: side.rail
            iconName: "list"
            text: "Processes"
            selected: side.page === "processes"
            onClicked: side.navigate("processes")
        }

        GooseSectionHeader {
            visible: !side.rail && side.systemPages
            Layout.fillWidth: true
            style: "label"
            title: "System"
        }
        Item {
            visible: side.rail && side.systemPages
            Layout.preferredHeight: Theme.s3
        }
        GooseNavItem {
            objectName: "nav-startup"
            visible: side.startupPage
            Layout.fillWidth: true
            compact: side.rail
            iconName: "power"
            text: "Startup"
            selected: side.page === "startup"
            onClicked: side.navigate("startup")
        }
        GooseNavItem {
            objectName: "nav-services"
            visible: side.servicesPage
            Layout.fillWidth: true
            compact: side.rail
            iconName: "wrench"
            text: "Services"
            selected: side.page === "services"
            onClicked: side.navigate("services")
        }

        GooseSectionHeader {
            visible: !side.rail
            Layout.fillWidth: true
            style: "label"
            title: "Performance"
        }
        Item {
            visible: side.rail
            Layout.preferredHeight: Theme.s3
        }

        Repeater {
            model: 5
            delegate: GooseNavItem {
                id: nav
                required property int index
                readonly property var entry: side.entries[index] || ({id: "", page: "", title: "", icon: "activity", subtitle: "", values: [], max: 0, floor: 0})
                objectName: "nav-" + entry.id
                Layout.fillWidth: true
                compact: side.rail
                iconName: entry.icon
                text: entry.title
                // A no-break space keeps the entry two lines tall until the first reading arrives.
                subtitle: side.loading ? "\u00a0" : entry.subtitle
                selected: side.page === entry.page
                onClicked: side.navigate(entry.page)
                trailing: GooseSparkline {
                    width: GooseMetrics.px(56)
                    height: Theme.iconLg
                    values: nav.entry.values
                    maxValue: nav.entry.max
                    minCeiling: nav.entry.floor || 0
                    capacity: 60
                    tone: nav.selected ? "accent" : "neutral"
                    label: nav.entry.title + ", last minute"
                }
            }
        }

        Item { Layout.fillHeight: true }

        GooseBadge {
            visible: side.frozen
            Layout.alignment: side.rail ? Qt.AlignHCenter : Qt.AlignLeft
            Layout.leftMargin: side.rail ? 0 : Theme.s3 - GooseMetrics.px(2)
            text: side.rail ? "" : "Frozen"
            iconName: "pin"
            tone: "neutral"
            Accessible.name: "List frozen"
        }
        RowLayout {
            visible: !side.rail
            Layout.leftMargin: Theme.s3 - GooseMetrics.px(2)
            Layout.topMargin: Theme.s1
            spacing: Theme.s2
            Text {
                text: "Open with"
                textFormat: Text.PlainText
                color: Theme.textSubtle
                font.family: Theme.font
                font.pixelSize: Theme.fontCaption
            }
            GooseKbd { text: "Ctrl+Shift+Esc"; size: "sm" }
        }
    }
}
