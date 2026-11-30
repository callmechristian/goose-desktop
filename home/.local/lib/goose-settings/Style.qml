pragma Singleton
import QtQuick
import "style"

// Legacy Settings token names, forwarded to the GoOSe Theme (style/Theme.qml).
// Settings files read Theme directly; this stays for anything older.
QtObject {
 readonly property color background: Theme.bg
 readonly property color sidebar: Theme.surface
 readonly property color surface: Theme.surface
 readonly property color raised: Theme.raised
 readonly property color pressed: Theme.controlPressed
 readonly property color line: Theme.line
 readonly property color text: Theme.text
 readonly property color muted: Theme.textMuted
 readonly property color accent: Theme.accent
 readonly property string font: Theme.font
 readonly property int menuRadius: Theme.radiusLg
 readonly property int controlRadius: Theme.radiusMd
 readonly property int cardRadius: Theme.radiusLg
 readonly property int rowHeight: Theme.rowHeight
 readonly property int compactRow: Theme.controlSm
 readonly property int controlSize: Theme.controlLg
 readonly property int menuPadding: Theme.s3
 readonly property int windowPadding: Theme.s4
 readonly property int controlPadding: Theme.s2
 readonly property int sectionGap: Theme.s6
 readonly property int itemGap: Theme.s1
 readonly property int border: Theme.hairline
}
