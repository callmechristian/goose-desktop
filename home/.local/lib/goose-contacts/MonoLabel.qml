import QtQuick
import "GooseStyle.js" as Style

// The tools' micro-label (Signal look): mono, 10 px, upper case, wide tracking, quiet.
Text {
    color: Style.subtle
    font.family: Style.mono
    font.pixelSize: GooseMetrics.px(10)
    font.weight: Font.DemiBold
    font.letterSpacing: 0.9
    font.capitalization: Font.AllUppercase
}
