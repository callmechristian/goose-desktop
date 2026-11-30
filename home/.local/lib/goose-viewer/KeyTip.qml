import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "style"

// A hover hint with the action's key as chips: "Copy image  [Ctrl] [C]". GooseToolTip only carries
// text; this is the same tooltip (a native popup window, 600 ms delay, overlay fill, strong edge)
// with a GooseKbd after the text. Candidate for the kit when a second surface needs it.
ToolTip {
    id: tip

    property string keys: ""

    popupType: Popup.Window
    delay: 600
    timeout: -1
    padding: Theme.s2 - Theme.hairline
    leftPadding: Theme.s3 - Theme.hairline
    rightPadding: Theme.s3 - Theme.hairline

    contentItem: RowLayout {
        spacing: Theme.s2
        Text {
            text: tip.text
            textFormat: Text.PlainText
            color: Theme.text
            font.family: Theme.font
            font.pixelSize: Theme.fontSmall
        }
        GooseKbd {
            visible: tip.keys.length > 0
            text: tip.keys
            size: "sm"
        }
    }
    background: Rectangle {
        color: Theme.overlay
        radius: Theme.radiusMd
        border.color: Theme.lineStrong
        border.width: Theme.hairline
    }
}
