pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "Model.js" as Model
import "style"

// Performance > CPU: total utilization as a graph, the facts (speed, processes, threads, up time,
// load, temperature, pressure, fans) and a borderless equalizer with one bar per logical CPU,
// grouped under Performance cores and Efficiency cores (side by side) when the sampler names them.
ColumnLayout {
    id: view

    required property var tm
    property real viewportHeight: 0         // the page's visible height (set by PerformancePage)

    readonly property var sys: tm.sys
    readonly property var hello: tm.hello
    readonly property int ncpu: hello && hello.ncpu ? hello.ncpu : (sys && sys.cores ? sys.cores.length : 0)
    readonly property var coreGroups: {
        const cores = hello && hello.cores;
        if (cores && cores.p && cores.e && cores.p.length + cores.e.length > 0)
            return [{label: "Performance cores", short: "Performance", cpus: cores.p}, {label: "Efficiency cores", short: "Efficiency", cpus: cores.e}];
        const all = [];
        for (let i = 0; i < view.ncpu; ++i)
            all.push(i);
        return all.length > 0 ? [{label: "Cores", cpus: all}] : [];
    }

    spacing: Theme.s4

    PerfCard {
        Layout.fillWidth: true
        valueText: view.sys && typeof view.sys.cpu === "number" ? GooseStyle.percent(view.sys.cpu) : ""
        caption: "Utilization"
        series: [{values: view.tm.series("cpu", view.tm.rangeSeconds, view.tm.histRev), label: "CPU", tone: "accent"}]
        capacity: view.tm.rangeSeconds
        maxValue: 100
        formatValue: v => GooseStyle.percent(v)
        graphLabel: "CPU utilization"
        facts: Model.cpuFacts(view.sys, view.hello, view.tm.fmt)
        visible: view.sys !== null

        // One bar per logical CPU: a borderless equalizer. The groups sit side by side and the bars
        // flex to the card's width.
        Item {
            id: eq
            Layout.fillWidth: true
            visible: view.coreGroups.length > 0 && view.sys && view.sys.cores && view.sys.cores.length > 0
            implicitHeight: eqRow.implicitHeight

            readonly property int total: view.coreGroups.reduce((n, g) => n + g.cpus.length, 0)
            // One bar width for every group, so P and E bars match: the card's width less the gaps.
            // (Measured on this wrapper, not the row, whose own width follows its children.)
            readonly property real barWidth: total > 0
                ? Math.max(1, (width - (total - view.coreGroups.length) * Theme.s1
                               - (view.coreGroups.length - 1) * Theme.s6) / total) : 0

            RowLayout {
                id: eqRow
                width: parent.width
                spacing: Theme.s6

                Repeater {
                    model: view.coreGroups.length
                    delegate: ColumnLayout {
                        id: group
                        required property int index
                        readonly property var info: view.coreGroups[index]
                        Layout.fillWidth: false
                        Layout.preferredWidth: info.cpus.length * eq.barWidth + Math.max(0, info.cpus.length - 1) * Theme.s1
                        Layout.minimumWidth: 0
                        Layout.alignment: Qt.AlignTop
                        spacing: Theme.s2

                        // "Performance cores", or just "Performance" over a group too narrow to say it all.
                        TextMetrics {
                            id: fullLabel
                            text: group.info.label
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                        }
                        Text {
                            Layout.fillWidth: true
                            text: fullLabel.width <= group.width ? group.info.label : group.info.short
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: Theme.textMuted
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                        }
                        Row {
                            id: bars
                            Layout.fillWidth: true
                            spacing: Theme.s1
                            readonly property int count: group.info.cpus.length
                            readonly property real barWidth: eq.barWidth

                            Repeater {
                                model: bars.count
                                delegate: Rectangle {
                                    id: bar
                                    required property int index
                                    readonly property int cpu: group.info.cpus[index]
                                    readonly property real pct: view.sys && view.sys.cores && view.sys.cores[cpu] !== undefined
                                                                ? view.sys.cores[cpu] : 0
                                    width: bars.barWidth
                                    height: GooseMetrics.px(28)
                                    radius: Theme.radiusXs
                                    color: Theme.hoverTint
                                    clip: true
                                    Accessible.role: Accessible.Indicator
                                    Accessible.name: "Core " + cpu
                                    Accessible.description: GooseStyle.percent(pct)

                                    // The level: a neutral fill from the bottom of the track, never a status colour.
                                    Item {
                                        width: parent.width
                                        height: Math.round(parent.height * Math.max(0, Math.min(100, bar.pct)) / 100)
                                        anchors.bottom: parent.bottom
                                        clip: true
                                        Rectangle {
                                            width: parent.width
                                            height: bar.height
                                            anchors.bottom: parent.bottom
                                            radius: Theme.radiusXs
                                            color: Theme.textMuted
                                        }
                                    }
                                    HoverHandler { id: hover }
                                    GooseToolTip {
                                        visible: hover.hovered
                                        text: "Core " + bar.cpu + " · " + GooseStyle.percent(bar.pct)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
