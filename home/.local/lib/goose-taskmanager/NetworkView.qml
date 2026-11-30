pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import "Model.js" as Model
import "style"

// Performance > Network: one card per interface that is up (download in accent, upload in
// neutral), then "Top apps": who is using the link now, ending in an "Unattributed" row for what the
// sampler could not tie to an app. Interfaces come from the sampler's hello and stay built; one that is
// down hides. While the helper only counts TCP (hello.netacct is not "ebpf") a "TCP only" badge says
// so, and UDP (QUIC, games, voice) shows up as Unattributed. Loopback is never counted.
ColumnLayout {
    id: view

    required property var tm
    property real viewportHeight: 0         // the page's visible height (set by PerformancePage)

    readonly property var sys: tm.sys
    readonly property var hello: tm.hello
    readonly property var nets: hello && hello.nets ? hello.nets : []
    readonly property bool anyUp: {
        const list = view.sys && view.sys.net ? view.sys.net : [];
        for (let i = 0; i < list.length; ++i)
            if (list[i].up)
                return true;
        return false;
    }

    readonly property var topNet: sys && Model.isList(sys.top_net) ? Model.listOf(sys.top_net) : null
    readonly property var attribution: sys && sys.net_attr ? sys.net_attr : null
    readonly property bool tcpOnly: !!hello && hello.netacct !== "ebpf"
    readonly property var topRows: {
        const out = [];
        const list = view.topNet || [];
        for (let i = 0; i < list.length && out.length < 8; ++i) {
            const app = list[i];
            const rx = Number(app.rx) || 0, tx = Number(app.tx) || 0;
            // A row with no figure to show (both under 1 KB/s) says nothing.
            if (rx < 1024 && tx < 1024)
                continue;
            out.push({iconName: String(app.icon || "app-window"), title: Model.clean(app.name, 80), subtitle: "",
                      cells: [{text: view.rateText(rx)}, {text: view.rateText(tx)}],
                      tip: "Received " + GooseStyle.rate(rx) + ", sent " + GooseStyle.rate(tx)});
        }
        // The remainder: traffic no app could be named for (other users, the system, and while counting
        // only TCP, all UDP). Shown once there is attribution to compare with.
        const a = view.attribution;
        if (a) {
            const urx = Number(a.unattr_rx) || 0, utx = Number(a.unattr_tx) || 0;
            out.push({iconName: "circle-question-mark", title: "Unattributed", subtitle: "", muted: true,
                      cells: [{text: view.rateText(urx)}, {text: view.rateText(utx)}],
                      tip: view.tcpOnly ? "Traffic that isn't an app's TCP connection: UDP, QUIC, games and voice, the system, other users"
                                        : "Traffic no app could be named for: the system and other users"});
        }
        return out;
    }

    function rateText(v) { return v >= 1024 ? GooseStyle.rate(v) : ""; }

    spacing: Theme.s4

    Repeater {
        model: view.nets.length
        delegate: PerfCard {
            id: card
            required property int index
            readonly property var info: view.nets[index]
            readonly property var reading: view.sys ? Model.findById(view.sys.net, info.id) : null

            Layout.fillWidth: true
            visible: reading !== null && !!reading.up
            title: info.kind === "wifi" ? "Wi-Fi" : info.kind === "ethernet" ? "Ethernet" : info.id
            subtitle: info.id
            series: [{values: view.tm.series("net:" + info.id + ":rx", view.tm.rangeSeconds, view.tm.histRev),
                      label: "Download", tone: "accent", valueText: reading ? GooseStyle.rate(reading.rx || 0) : ""},
                     {values: view.tm.series("net:" + info.id + ":tx", view.tm.rangeSeconds, view.tm.histRev),
                      label: "Upload", tone: "neutral", valueText: reading ? GooseStyle.rate(reading.tx || 0) : ""}]
            capacity: view.tm.rangeSeconds
            binaryScale: true
            formatValue: v => GooseStyle.rate(v)
            graphLabel: info.id + " download and upload"
            facts: Model.netFacts(reading, info, view.tm.fmt)
        }
    }

    TopAppsCard {
        Layout.fillWidth: true
        visible: view.topNet !== null && view.anyUp
        title: "Top apps"
        subtitle: view.tcpOnly ? "Counting TCP traffic. UDP, QUIC and games show as Unattributed." : "Sending and receiving now"
        badgeText: view.tcpOnly ? "TCP only" : ""
        badgeHint: "Apps are counted by their TCP connections. Counting the rest (UDP, QUIC, games) needs the network helper."
        columns: [{label: "Download", width: GooseMetrics.px(112)}, {label: "Upload", width: GooseMetrics.px(112)}]
        rows: view.topRows
        emptyText: "No app is using the network right now"
        emptyIcon: "network"
    }

    // No link up: the empty state sits in the middle of the visible page. The Flickable adds Theme.s4
    // below the content, so the item is that much shorter and the page doesn't scroll.
    Item {
        Layout.fillWidth: true
        visible: view.sys !== null && !view.anyUp
        Layout.preferredHeight: Math.max(empty.implicitHeight, view.viewportHeight - Theme.s4)

        GooseEmptyState {
            id: empty
            anchors.centerIn: parent
            width: Math.min(parent.width, GooseMetrics.px(420))
            iconName: "network"
            title: "No network connection"
            body: "Connect to Wi-Fi or plug in a cable."
        }
    }
}
