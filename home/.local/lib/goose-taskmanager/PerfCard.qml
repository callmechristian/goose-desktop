pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "Model.js" as Model
import "style"

// One resource on a Performance page: a hairline card with the current value as a display number
// and a caption, a big history graph (accent for the one live series), an optional slot between
// the graph and the facts (the memory composition bar), and the facts grid. Extra content declared
// inside goes after the facts (the per-core strip, a state notice).
//     PerfCard {
//         title: "NVIDIA GeForce RTX 4060"; valueText: "8%"; caption: "Utilization"
//         series: [{values: busy, label: "GPU", tone: "accent"}]; maxValue: 100
//         formatValue: v => GooseStyle.percent(v); facts: [...]
//     }
// With two series (Disk read and write, Network download and upload) each series carries its own
// `valueText` and the card shows two hero values, each led by a GooseChartKey; `valueText` and
// `caption` are then unused:
//     series: [{values: r, label: "Read", tone: "accent", valueText: "1.2 MB/s"},
//              {values: w, label: "Write", tone: "neutral", valueText: "340 KB/s"}]
// The graph's height is px(220). showGraph: false hides graph and value (an asleep GPU shows a
// notice instead).
// capacity is the window in seconds (60, 300 or 3600) and every series passes that many samples at 1 Hz. A
// window of more than 600 samples is reduced to 300 bins before it is drawn (Model.downsample: the maximum of
// each bin, so a one-second spike survives an hour, or the mean for a level such as memory: poolMode "mean"),
// and the bins are aligned to the newest sample, so a young history fills from the right in whole bins. A
// small "1 h ago ... Now" line under the graph says what it spans.
GooseCard {
    id: card

    property string valueText: ""           // the display number: "12%", "1.2 MB/s"
    property string caption: ""
    property var series: []                 // GooseHistoryGraph.series
    property int capacity: 60
    property real maxValue: 0
    property bool binaryScale: false
    property var formatValue: function (v) { return String(v) }
    property string graphLabel: ""          // the graph's accessible name
    property var facts: []                  // FactsGrid.facts
    property bool showGraph: true
    property string poolMode: "max"         // a long window: "max" (rates, utilization) | "mean" (a level: memory)
    readonly property bool dual: series.length > 1
    readonly property int maxBins: 300
    readonly property bool pooled: capacity > 2 * maxBins
    readonly property int bins: pooled ? maxBins : capacity
    readonly property real binSize: capacity / bins
    // What the graph draws: the series as given, or each one reduced to whole bins ending on its newest sample.
    readonly property var plotted: pooled ? series.map(s => ({values: card.pool(s.values), label: s.label, tone: s.tone})) : series
    // The graph's left edge, in the time words the rest of the app uses ("1 min ago", "5 min ago", "1 h ago").
    readonly property string spanText: capacity >= 3600 ? Math.round(capacity / 3600) + " h ago"
                                     : capacity >= 120 ? Math.round(capacity / 60) + " min ago" : "1 min ago"

    function pool(values) {
        const list = values || [];
        const lead = list.length % card.binSize;
        const whole = (list.length - lead) / card.binSize;
        return whole > 0 ? Model.downsample(lead > 0 ? list.slice(lead) : list, whole, card.poolMode) : [];
    }
    property alias between: betweenColumn.data

    // The value block. One series: a display number over its caption. Two series: two display
    // numbers side by side, each led by a GooseChartKey that draws its line the way the graph does
    // (solid Ember for the live series, dashed neutral for the other) with the series' label under it.
    RowLayout {
        Layout.fillWidth: true
        visible: card.showGraph && (card.dual || card.valueText.length > 0)
        spacing: Theme.s8

        ColumnLayout {
            Layout.fillWidth: true
            visible: !card.dual
            spacing: 0
            Text {
                Layout.fillWidth: true
                text: card.valueText
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.text
                font.family: Theme.font
                font.pixelSize: Theme.fontDisplay
                font.weight: Theme.weightSemibold
                font.letterSpacing: Theme.trackingTight
                font.features: { "tnum": 1 }
            }
            Text {
                Layout.fillWidth: true
                visible: card.caption.length > 0
                text: card.caption
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: Theme.textSubtle
                font.family: Theme.font
                font.pixelSize: Theme.fontSmall
            }
        }

        Repeater {
            // The delegates stay built while the series array is replaced every tick.
            model: card.dual ? 2 : 0
            delegate: ColumnLayout {
                id: hero
                required property int index
                readonly property var entry: card.series[index] || ({label: "", tone: "neutral", valueText: ""})
                Layout.alignment: Qt.AlignTop
                spacing: 0
                Accessible.role: Accessible.StaticText
                Accessible.name: (entry.label || "") + ": " + (entry.valueText || "")

                RowLayout {
                    spacing: Theme.s2
                    GooseChartKey {
                        Layout.alignment: Qt.AlignVCenter
                        tone: hero.entry.tone === "accent" ? "accent" : "neutral"
                        dashed: hero.entry.tone !== "accent"
                    }
                    Text {
                        text: hero.entry.valueText || ""
                        textFormat: Text.PlainText
                        color: Theme.text
                        font.family: Theme.font
                        font.pixelSize: Theme.fontDisplay
                        font.weight: Theme.weightSemibold
                        font.letterSpacing: Theme.trackingTight
                        font.features: { "tnum": 1 }
                    }
                }
                Text {
                    text: hero.entry.label || ""
                    textFormat: Text.PlainText
                    color: Theme.textSubtle
                    font.family: Theme.font
                    font.pixelSize: Theme.fontSmall
                }
            }
        }

        // With two series the values sit at the start, so nothing is pushed to the far edge.
        Item { Layout.fillWidth: true; visible: card.dual }
    }

    GooseHistoryGraph {
        Layout.fillWidth: true
        Layout.preferredHeight: GooseMetrics.px(220)
        visible: card.showGraph
        series: card.plotted
        capacity: card.bins
        maxValue: card.maxValue
        binaryScale: card.binaryScale
        formatValue: card.formatValue
        label: card.graphLabel
    }

    // What the graph spans: its left edge and its right.
    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: -Theme.s1
        visible: card.showGraph
        Accessible.ignored: true
        Text {
            Layout.fillWidth: true
            leftPadding: Theme.s3
            text: card.spanText
            textFormat: Text.PlainText
            color: Theme.textSubtle
            font.family: Theme.font
            font.pixelSize: Theme.fontMicro
        }
        Text {
            rightPadding: Theme.s3
            text: "Now"
            textFormat: Text.PlainText
            color: Theme.textSubtle
            font.family: Theme.font
            font.pixelSize: Theme.fontMicro
        }
    }

    ColumnLayout {
        id: betweenColumn
        Layout.fillWidth: true
        visible: children.length > 0
        spacing: Theme.s2
    }

    FactsGrid {
        Layout.fillWidth: true
        visible: card.facts && card.facts.length > 0
        facts: card.facts
    }
}
