import QtQuick

// Thin progress bar on a hairline track. value is 0..1; indeterminate shows a
// travelling segment (rich motion, while visible and its window is shown) or a
// quiet full bar when loops are off.
//     GooseProgress { Layout.fillWidth: true; value: 0.4 }
Item {
    id: bar

    property real value: 0
    property bool indeterminate: false
    property string tone: "accent"          // Theme.tone() name
    property real thickness: Theme.space(1)
    property string label: "Progress"

    readonly property real clamped: Math.max(0, Math.min(1, value))
    readonly property color ink: tone === "neutral" ? Theme.textMuted : Theme.tone(tone)
    property real previewPhase: -1          // 0..1 freezes the travelling segment there (galleries)
    readonly property bool frozen: previewPhase >= 0
    // A hidden Quickshell window keeps its items visible: the loop also waits for the window.
    readonly property bool windowShown: bar.Window.window ? bar.Window.window.visible : false
    readonly property bool travelling: indeterminate && (frozen || (Theme.richMotion && visible && windowShown && width > 0))
    property real phase: frozen ? previewPhase : 0      // 0..1 position of the travelling segment

    implicitWidth: GooseMetrics.px(160)
    implicitHeight: thickness
    Accessible.role: Accessible.ProgressBar
    Accessible.name: label
    Accessible.description: indeterminate ? "Working" : Math.round(clamped * 100) + "%"

    Rectangle {
        id: track
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width
        height: bar.thickness
        radius: height / 2
        color: Theme.lineStrong
    }

    Rectangle {
        visible: !bar.indeterminate && bar.clamped > 0
        anchors.verticalCenter: parent.verticalCenter
        width: Math.max(height, Math.round(bar.width * bar.clamped))
        height: bar.thickness
        radius: height / 2
        color: bar.ink
        Behavior on width {
            enabled: Theme.motion
            NumberAnimation { duration: Theme.durSlow; easing.type: Theme.easeStandard }
        }
    }

    // Indeterminate: a segment that slides across, trimmed to the track (no clipping
    // needed, so the rounded ends stay round).
    Rectangle {
        readonly property real span: bar.width * 0.32
        readonly property real start: -span + (bar.width + span) * bar.phase
        visible: bar.indeterminate
        anchors.verticalCenter: parent.verticalCenter
        x: bar.travelling ? Math.max(0, start) : 0
        width: bar.travelling ? Math.max(0, Math.min(bar.width, start + span) - x) : bar.width
        height: bar.thickness
        radius: height / 2
        color: bar.ink
        opacity: bar.travelling ? 1 : 0.45
    }

    NumberAnimation on phase {
        running: bar.travelling && !bar.frozen
        from: 0
        to: 1
        duration: 1400                      // loop length (ms)
        loops: Animation.Infinite
        easing.type: Easing.InOutCubic
    }
}
