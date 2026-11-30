import QtQuick

// A Signal panel: a hairline-edged card that is a little lighter at the top.
Rectangle {
    radius: GooseMetrics.px(10)
    border.width: GooseMetrics.border
    border.color: Qt.rgba(0.933, 0.918, 0.894, 0.13)
    gradient: Gradient {
        GradientStop { position: 0; color: "#14181A" }
        GradientStop { position: 1; color: "#101315" }
    }
}
