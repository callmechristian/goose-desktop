import QtQuick
import "GooseStyle.js" as Style

// The GoOSe wordmark: "OS" in Ember. Set font.pixelSize at the call site.
// Symlinked into the desktop shell directory (no Theme there): GooseStyle.js only.
Text {
    text: "Go<font color=\"" + Style.accent + "\">OS</font>e"
    textFormat: Text.RichText
    color: Style.text
    font.family: Style.font
    font.weight: Font.Medium
    Accessible.name: "GoOSe"
}
