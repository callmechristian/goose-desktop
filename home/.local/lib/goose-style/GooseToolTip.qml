import QtQuick
import QtQuick.Controls
import "GooseStyle.js" as Style

// Hover hint: small text on the overlay surface with a hairline edge. A native
// popup window by default (it can leave the panel); text wraps past 360px.
// This file is symlinked into the desktop shell directory, which has no Theme
// singleton: it may only use GooseStyle.js (Theme-identical values) and
// GooseMetrics. No transition: the shell cannot read the motion preference here.
ToolTip {
    id: tip
    popupType: Popup.Window
    delay: 600
    timeout: -1
    padding: GooseMetrics.px(6)
    leftPadding: GooseMetrics.px(10)
    rightPadding: GooseMetrics.px(10)
    implicitWidth: Math.min(GooseMetrics.px(360), label.implicitWidth + leftPadding + rightPadding)
    implicitHeight: label.implicitHeight + topPadding + bottomPadding
    contentItem: Text {
        id: label
        text: tip.text
        textFormat: Text.PlainText
        color: Style.text
        font.family: Style.font
        font.pixelSize: GooseMetrics.px(13)
        wrapMode: Text.Wrap
        lineHeight: 1.15
    }
    background: Rectangle {
        color: Style.overlay
        radius: GooseMetrics.controlRadius
        border.color: Style.lineStrong
        border.width: GooseMetrics.border
    }
}
