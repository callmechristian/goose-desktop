pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "Model.js" as Model
import "style"

// Performance > Disk: one card per physical disk (read in accent, write in neutral, two hero values),
// then the filesystems with how full each is. A filesystem at 90% or more says "Almost full" in a
// warning badge; its bar stays neutral.
ColumnLayout {
    id: view

    required property var tm
    property real viewportHeight: 0         // the page's visible height (set by PerformancePage)

    readonly property var sys: tm.sys
    readonly property var hello: tm.hello
    readonly property var disks: hello && hello.disks ? hello.disks : []
    readonly property var filesystems: sys && sys.fs ? sys.fs : []

    spacing: Theme.s4

    Repeater {
        model: view.disks.length
        delegate: PerfCard {
            id: card
            required property int index
            readonly property var info: view.disks[index]
            readonly property var reading: view.sys ? Model.findById(view.sys.disk, info.id) : null

            Layout.fillWidth: true
            title: Model.diskTitle(info)
            subtitle: Model.diskSubtitle(info)
            series: [{values: view.tm.series("disk:" + info.id + ":r", view.tm.rangeSeconds, view.tm.histRev),
                      label: "Read", tone: "accent", valueText: reading ? GooseStyle.rate(reading.read || 0) : ""},
                     {values: view.tm.series("disk:" + info.id + ":w", view.tm.rangeSeconds, view.tm.histRev),
                      label: "Write", tone: "neutral", valueText: reading ? GooseStyle.rate(reading.write || 0) : ""}]
            capacity: view.tm.rangeSeconds
            binaryScale: true
            formatValue: v => GooseStyle.rate(v)
            graphLabel: Model.diskTitle(info) + " throughput, read and write"
            facts: Model.diskFacts(reading, info, view.tm.fmt, view.sys ? view.sys.psi : null)
        }
    }

    GooseCard {
        Layout.fillWidth: true
        visible: view.filesystems.length > 0
        title: "Storage"

        Repeater {
            model: view.filesystems.length
            delegate: ColumnLayout {
                id: fs
                required property int index
                readonly property var entry: view.filesystems[index]
                readonly property string mount: Model.clean(entry.mount, 160)
                readonly property bool almostFull: entry.size > 0 && entry.used / entry.size >= 0.9
                Layout.fillWidth: true
                spacing: Theme.s1
                Accessible.role: Accessible.StaticText
                Accessible.name: mount + ": " + GooseStyle.bytes(entry.used) + " of " + GooseStyle.bytes(entry.size)

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.s2
                    Text {
                        Layout.minimumWidth: 0
                        Layout.preferredWidth: implicitWidth
                        text: fs.mount
                        textFormat: Text.PlainText
                        elide: Text.ElideMiddle
                        color: Theme.text
                        font.family: Theme.font
                        font.pixelSize: Theme.fontBody
                    }
                    GooseBadge {
                        visible: fs.almostFull
                        text: "Almost full"
                        tone: "warning"
                        iconName: "triangle-alert"
                        size: "sm"
                    }
                    Item { Layout.fillWidth: true }
                    Text {
                        text: GooseStyle.bytes(fs.entry.used) + " of " + GooseStyle.bytes(fs.entry.size)
                        textFormat: Text.PlainText
                        color: Theme.textMuted
                        font.family: Theme.font
                        font.pixelSize: Theme.fontSmall
                        font.features: { "tnum": 1 }
                    }
                }
                GooseProgress {
                    Layout.fillWidth: true
                    tone: "neutral"
                    value: fs.entry.size > 0 ? fs.entry.used / fs.entry.size : 0
                    label: "Space used on " + fs.mount
                }
            }
        }
    }
}
