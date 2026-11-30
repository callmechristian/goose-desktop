import QtQuick
import QtQuick.Controls
import "style"

// A bare GooseSwitch for a setting that a helper applies.
// With `value` (the confirmed state), a click (or flip() from a clickable row)
// shows the new state at once and emits requested(on); the switch follows
// `value` again as soon as it changes, or after settleTime if the helper never
// confirms, so a failed change never leaves it showing the wrong state.
//     Toggle { value: settings.muted; Accessible.name: "Mute speech"
//              onRequested: on => helper.set("muted", on) }
// Without `value` it is a plain switch: bind `checked` and handle clicked().
GooseSwitch {
 id: control
 property var value: undefined
 property int settleTime: 4000
 property int pendingState: -1           // -1: none; 0/1: requested off/on, shown until confirmed
 readonly property bool confirming: value !== undefined
 signal requested(bool on)

 function shown() { return pendingState >= 0 ? pendingState === 1 : !!value }
 function apply(on) {
  pendingState = on ? 1 : 0
  checked = Qt.binding(control.shown)
  settle.restart()
  requested(on)
 }
 function flip() {
  if (!enabled)
   return
  if (confirming)
   apply(!checked)
  else
   click()
 }

 checked: shown()
 onValueChanged: pendingState = -1
 onToggled: if (confirming) apply(checked)

 Timer {
  id: settle
  interval: control.settleTime
  onTriggered: control.pendingState = -1
 }
}
