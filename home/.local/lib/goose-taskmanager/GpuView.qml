pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "Model.js" as Model
import "style"

// Performance > GPU: one card per GPU with its own utilization graph, then "Top apps": the apps
// using a GPU now, with the GPU's share and its memory, and which GPU. An NVIDIA GPU that is asleep shows
// "NVIDIA GPU is asleep" and no graph (reading it would wake it); the sampler reports that state.
ColumnLayout {
    id: view

    required property var tm
    property real viewportHeight: 0         // the page's visible height (set by PerformancePage)

    readonly property var sys: tm.sys
    readonly property var hello: tm.hello
    readonly property var gpus: hello && hello.gpus ? hello.gpus : []

    readonly property var topGpu: sys && Model.isList(sys.top_gpu) ? Model.listOf(sys.top_gpu) : null
    readonly property var topRows: {
        const out = [];
        const list = view.topGpu || [];
        // Which processor, by its maker's name, only when the listed apps use more than one to tell apart
        // (two processors in the machine, one of them idle, is no reason to label every row).
        const used = {};
        let devices = 0;
        for (let i = 0; i < list.length; ++i) {
            const dev = String(list[i].dev || "");
            if ((Number(list[i].gpu) >= 0.05 || Number(list[i].vram) > 0) && !used[dev]) {
                used[dev] = true;
                devices += 1;
            }
        }
        for (let i = 0; i < list.length && out.length < 8; ++i) {
            const app = list[i];
            const busy = Number(app.gpu), vram = Number(app.vram);
            // A row with no figure to show says nothing.
            if (!(busy >= 0.05) && !(vram > 0))
                continue;
            const device = devices > 1 ? Model.vendorName({name: Model.clean(app.dev || "", 60)}) : "";
            out.push({iconName: String(app.icon || "app-window"), title: Model.clean(app.name, 80),
                      subtitle: device,
                      cells: [{text: busy >= 0 ? GooseStyle.percent(busy) : "", heat: busy >= 0 ? Math.max(0, Math.min(1, busy / 100)) : 0,
                               muted: !(busy >= 0.05)},
                              {text: vram > 0 ? GooseStyle.bytes(vram) : ""}],
                      tip: (app.dev ? Model.clean(app.dev, 60) + ": " : "") + (busy >= 0 ? GooseStyle.percent(busy) + " of its busiest engine" : "")
                           + (vram > 0 ? ", " + GooseStyle.bytes(vram) + " of GPU memory" : "")});
        }
        return out;
    }

    spacing: Theme.s4

    Repeater {
        model: view.gpus.length
        delegate: PerfCard {
            id: card
            required property int index
            readonly property var info: view.gpus[index]
            readonly property var reading: view.sys ? Model.findById(view.sys.gpu, info.id) : null
            readonly property bool asleep: reading !== null && reading.state === "asleep"
            readonly property bool unavailable: reading !== null && reading.state === "unavailable"
            readonly property string vendor: Model.vendorName(info)

            Layout.fillWidth: true
            title: info.name
            subtitle: info.kind === "dgpu" ? "Discrete graphics" : "Integrated graphics"
            showGraph: reading !== null && !asleep && !unavailable
            valueText: showGraph && typeof reading.busy === "number" ? GooseStyle.percent(reading.busy) : ""
            caption: "Utilization"
            series: [{values: view.tm.series("gpu:" + info.id, view.tm.rangeSeconds, view.tm.histRev),
                      label: info.name, tone: "accent"}]
            capacity: view.tm.rangeSeconds
            maxValue: 100
            formatValue: v => GooseStyle.percent(v)
            graphLabel: info.name + " utilization"
            facts: showGraph ? Model.gpuFacts(reading, info, view.tm.fmt) : []

            GooseEmptyState {
                Layout.fillWidth: true
                visible: card.asleep
                compact: true
                iconName: "moon"
                title: card.vendor + " GPU is asleep"
                body: "It wakes when an app needs it."
            }
            GooseEmptyState {
                Layout.fillWidth: true
                visible: card.unavailable
                compact: true
                iconName: "gpu"
                title: card.vendor + " GPU isn't available"
                body: "Its readings can't be read right now."
            }
        }
    }

    TopAppsCard {
        Layout.fillWidth: true
        visible: view.topGpu !== null && view.gpus.length > 0
        title: "Top apps"
        subtitle: "Using a graphics processor or its memory now"
        columns: [{label: "GPU", width: GooseMetrics.px(88)}, {label: "GPU memory", width: GooseMetrics.px(112)}]
        rows: view.topRows
        emptyText: "No app is using a graphics processor right now"
        emptyIcon: "gpu"
    }

    GooseEmptyState {
        Layout.fillWidth: true
        visible: view.gpus.length === 0 && view.sys !== null
        compact: true
        iconName: "gpu"
        title: "No graphics card found"
    }
}
