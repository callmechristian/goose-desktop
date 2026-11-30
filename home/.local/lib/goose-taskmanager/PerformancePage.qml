pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import "style"

// The Performance pages: CPU, Memory, GPU, Disk and Network, one at a time, in a scrolling column
// of cards. Only the page being shown is built, so the graphs of the others cost nothing.
Item {
    id: page

    required property var tm

    // Keyboard scrolling, called by TaskManager.handleKey on Performance pages (Up/Down, PageUp/
    // PageDown, Home/End): perfPage.scrollBy(dy) and perfPage.scrollToEdge(end).
    function scrollBy(dy) {
        const max = Math.max(0, flick.contentHeight - flick.height);
        flick.contentY = Math.max(0, Math.min(max, flick.contentY + dy));
    }
    function scrollToEdge(end) {
        flick.contentY = end ? Math.max(0, flick.contentHeight - flick.height) : 0;
    }

    Flickable {
        id: flick
        anchors.fill: parent
        visible: page.tm.errorText.length === 0 && page.tm.loaded
        contentWidth: width
        contentHeight: loader.height + Theme.s4
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: GooseScrollBar {}
        // A page change starts at the top.
        onVisibleChanged: contentY = 0

        Loader {
            id: loader
            width: flick.width
            height: loader.implicitHeight
            active: page.tm.isPerf
            sourceComponent: page.tm.page === "perf:memory" ? memory
                           : page.tm.page === "perf:gpu" ? gpu
                           : page.tm.page === "perf:disk" ? disk
                           : page.tm.page === "perf:network" ? network : cpu
            onSourceComponentChanged: flick.contentY = 0
        }
    }

    Component { id: cpu; CpuView { tm: page.tm; viewportHeight: flick.height } }
    Component { id: memory; MemoryView { tm: page.tm; viewportHeight: flick.height } }
    Component { id: gpu; GpuView { tm: page.tm; viewportHeight: flick.height } }
    Component { id: disk; DiskView { tm: page.tm; viewportHeight: flick.height } }
    Component { id: network; NetworkView { tm: page.tm; viewportHeight: flick.height } }

    // Before the first tick: the shape of a card.
    Column {
        visible: !page.tm.loaded && page.tm.errorText.length === 0
        width: parent.width
        spacing: Theme.s4
        GooseSkeleton { width: GooseMetrics.px(120); height: Theme.fontDisplay }
        GooseSkeleton { width: parent.width; height: GooseMetrics.px(220) }
        GooseSkeleton { width: parent.width * 0.6; height: Theme.s3 }
    }

    GooseEmptyState {
        visible: page.tm.errorText.length > 0
        anchors.centerIn: parent
        width: Math.min(parent.width - 2 * Theme.s4, GooseMetrics.px(420))
        tone: "danger"
        iconName: "circle-alert"
        title: "Can't read system activity"
        body: page.tm.errorText
        actionText: "Try again"
        actionIconName: "refresh-cw"
        onActionTriggered: page.tm.retry()
    }
}
