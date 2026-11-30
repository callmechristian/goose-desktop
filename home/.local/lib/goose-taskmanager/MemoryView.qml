pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "Model.js" as Model
import "style"

// Performance > Memory: used memory as a graph, a stacked composition bar in five neutral shades
// (Apps, Shared, System, Cache, Free) with its legend, and the facts (available, swap, pressure).
ColumnLayout {
    id: view

    required property var tm
    property real viewportHeight: 0         // the page's visible height (set by PerformancePage)

    readonly property var sys: tm.sys
    readonly property var hello: tm.hello
    // [{id: apps|shared|system|cache|free, label, bytes}]; Model.memoryParts returns null without a reading.
    readonly property var parts: {
        const raw = Model.memoryParts(sys, hello);
        return Array.isArray(raw) ? raw : raw && raw.parts ? raw.parts : [];
    }
    readonly property real partsTotal: parts.reduce((sum, p) => sum + p.bytes, 0)
    // Five neutral shades from the lightest (Apps) to the track (Free).
    readonly property var shades: [Theme.alpha(Theme.textMuted, 0.9), Theme.alpha(Theme.textMuted, 0.68),
                                   Theme.alpha(Theme.textMuted, 0.48), Theme.alpha(Theme.textMuted, 0.28), Theme.sunken]
    readonly property var shadeIndex: ({apps: 0, shared: 1, system: 2, cache: 3, free: 4})
    function shadeOf(part) { return view.shades[part && view.shadeIndex[part.id] !== undefined ? view.shadeIndex[part.id] : 4] }

    spacing: Theme.s4

    PerfCard {
        Layout.fillWidth: true
        visible: view.parts.length > 0
        valueText: view.sys && view.sys.mem ? GooseStyle.bytes(view.sys.mem.used) : ""
        caption: view.hello && view.hello.mem_total ? "In use of " + GooseStyle.bytes(view.hello.mem_total) : "In use"
        series: [{values: view.tm.series("mem", view.tm.rangeSeconds, view.tm.histRev), label: "Memory", tone: "accent"}]
        capacity: view.tm.rangeSeconds
        poolMode: "mean"
        maxValue: 100
        formatValue: v => GooseStyle.percent(v)
        graphLabel: "Memory in use"
        facts: Model.memoryFacts(view.sys, view.hello, view.tm.fmt)

        between: [
            // The composition: one bar, five neutral shades. The first and last visible segments
            // round their outer ends so the bar follows the pill track.
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: Theme.s3
                Accessible.role: Accessible.Graphic
                Accessible.name: "Memory composition"
                Accessible.description: view.parts.map(p => p.label + " " + GooseStyle.bytes(p.bytes)).join(", ")

                Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: Theme.sunken
                    border.width: Theme.hairline
                    border.color: Theme.line
                }
                Item {
                    id: strip
                    anchors.fill: parent
                    anchors.margins: Theme.hairline
                    // Whole-pixel widths that add up to the strip: the last visible segment takes the rest.
                    readonly property var widths: {
                        const out = [];
                        const total = view.partsTotal;
                        let last = -1;
                        for (let i = 0; i < view.parts.length; ++i) {
                            const w = total > 0 ? Math.round(strip.width * view.parts[i].bytes / total) : 0;
                            out.push(w);
                            if (w > 0) last = i;
                        }
                        if (last >= 0) {
                            let before = 0;
                            for (let j = 0; j < last; ++j)
                                before += out[j];
                            out[last] = Math.max(0, strip.width - before);
                        }
                        return out;
                    }
                    readonly property int first: widths.findIndex(w => w > 0)
                    readonly property int lastShown: widths.length - 1 - widths.slice().reverse().findIndex(w => w > 0)

                    Repeater {
                        model: view.parts.length
                        delegate: Rectangle {
                            id: seg
                            required property int index
                            x: {
                                let sum = 0;
                                for (let i = 0; i < index; ++i)
                                    sum += strip.widths[i];
                                return sum;
                            }
                            width: strip.widths[index] || 0
                            height: strip.height
                            color: view.shadeOf(view.parts[index])
                            topLeftRadius: index === strip.first ? height / 2 : 0
                            bottomLeftRadius: topLeftRadius
                            topRightRadius: index === strip.lastShown ? height / 2 : 0
                            bottomRightRadius: topRightRadius
                        }
                    }
                }
            },
            Flow {
                Layout.fillWidth: true
                spacing: Theme.s4
                Repeater {
                    model: view.parts.length
                    delegate: Row {
                        id: key
                        required property int index
                        readonly property var part: view.parts[index]
                        spacing: Theme.s2
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: Theme.s3
                            height: Theme.s3
                            radius: Theme.radiusXs
                            color: view.shadeOf(key.part)
                            border.width: Theme.hairline
                            border.color: Theme.line
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: key.part ? key.part.label : ""
                            textFormat: Text.PlainText
                            color: Theme.textMuted
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: key.part ? GooseStyle.bytes(key.part.bytes) : ""
                            textFormat: Text.PlainText
                            color: Theme.text
                            font.family: Theme.font
                            font.pixelSize: Theme.fontSmall
                            font.features: { "tnum": 1 }
                        }
                    }
                }
            }
        ]
    }
}
