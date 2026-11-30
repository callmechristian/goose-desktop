import QtQuick
import QtQuick.Layouts
import "style"

// A settings line: a GooseRow whose children are its trailing controls (on the
// right edge), with the legacy `detail` name for the subtitle (up to 3 lines, so
// narrow rows keep their meaning). Put it in a GooseRowGroup.
//     SettingRow { iconName: "gauge"; title: "Speed"; detail: "Applies to both voices"
//                  GooseSelect { size: "sm"; model: ["0.8×", "1×", "1.2×"] } }
GooseRow {
 id: row
 property alias detail: row.subtitle
 subtitleLines: 3
 default property alias controls: row.trailing
}
