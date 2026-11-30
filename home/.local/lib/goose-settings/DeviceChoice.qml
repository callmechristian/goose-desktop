import QtQuick
import "style"

// Settings' choices are the kit's GooseChoice (a GooseSegmented, or a GooseSelect
// when narrow, that shows a pick at once and follows the confirmed value) under
// their Settings names: devices = model ({id, label}), selectedId = currentId,
// segmented = !compact, chosen(id) = activated(id). The size is sm.
//     DeviceChoice { devices: sinks; selectedId: sink.id; Accessible.name: "Output device"
//                    onChosen: id => request(["default", "sink", id]) }
GooseChoice {
 property var devices: []
 property string selectedId: ""
 property bool segmented: false
 readonly property var items: options
 signal chosen(string deviceId)

 model: (devices || []).map(entry => ({id: String(entry.id), label: String(entry.label || entry.id)}))
 currentId: selectedId
 compact: !segmented
 size: "sm"
 emptyText: "No device available"
 onActivated: id => chosen(id)
}
