import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "style"

// A level on a slider (volume, microphone, brightness, speech speed): an
// optional leading mute button or icon, a GooseSlider and its value. The
// slider shows `level`; a drag commits on release and keyboard steps 180 ms
// after the last one (committed(value, deviceId)). Until the next `level` (or
// `muted`) arrives, or 4 s pass, it keeps showing what was chosen, so it never
// jumps back mid-change. It keeps the width its row gives it (no filling).
// With `muteable`, the leading slot is a mute button (the level's own icon, the
// muted icon while muted); muted shows "Muted" as the value and draws the fill
// in textSubtle (GooseSlider.muted), and the slider stays usable at full
// opacity, so it never reads as disabled. Muted is neutral, never Ember.
//     LevelControl { level: sink.volume; targetId: sink.id; muteable: true; iconName: "volume-2"
//                    Accessible.name: "Output volume"; onCommitted: (value, id) => ...
//                    onMuteToggled: mute => ... }
RowLayout {
 id: root
 property real level: 0
 property real minimum: 0
 property real maximum: 100
 property real step: 1
 property var formatValue: value => Math.round(value) + "%"
 property bool available: true
 property string targetId: ""
 property string dragTarget: ""
 property string iconName: ""             // leading icon; with muteable, the mute button's icon
 property bool muteable: false            // the leading slot is a mute toggle
 property bool muted: false
 property string mutedIconName: "volume-x"
 property real pendingLevel: NaN
 property int pendingMute: -1             // -1: none; 0/1: requested, shown until confirmed
 // Every level in Settings reserves the same room for its value, so tracks end on one edge.
 property int valueWidth: GooseMetrics.px(44)
 readonly property real shownLevel: isNaN(pendingLevel) ? level : pendingLevel
 readonly property bool shownMuted: muteable && (pendingMute >= 0 ? pendingMute === 1 : muted)
 readonly property bool dragging: slider.pressed
 readonly property string valueText: shownMuted ? "Muted" : formatValue(slider.value)
 signal committed(real value, string deviceId)
 signal muteToggled(bool mute)

 Layout.fillWidth: false
 spacing: Theme.s2
 onLevelChanged: pendingLevel = NaN
 onMutedChanged: pendingMute = -1

 function snapped(value) {
  return Number((minimum + Math.round((value - minimum) / step) * step).toFixed(4))
 }
 function commit(deviceId) {
  const value = snapped(slider.value)
  pendingLevel = value
  settle.restart()
  slider.value = Qt.binding(() => root.shownLevel)
  root.committed(value, deviceId)
 }
 function toggleMute() {
  const mute = !shownMuted
  pendingMute = mute ? 1 : 0
  settle.restart()
  root.muteToggled(mute)
 }

 Item {
  visible: root.muteable || root.iconName.length > 0
  Layout.preferredWidth: Theme.controlSm
  Layout.preferredHeight: Theme.controlSm
  Layout.alignment: Qt.AlignVCenter

  GooseIconButton {
   anchors.fill: parent
   visible: root.muteable
   size: "sm"
   iconName: root.shownMuted ? root.mutedIconName : root.iconName
   enabled: root.available
   hint: root.shownMuted ? "Unmute" : "Mute"
   Accessible.name: "Mute " + root.Accessible.name.toLowerCase()
   Accessible.checkable: true
   Accessible.checked: root.shownMuted
   onClicked: root.toggleMute()
  }
  GooseIcon {
   anchors.centerIn: parent
   visible: !root.muteable
   name: root.iconName
   size: Theme.iconSm
   stroke: Theme.iconStroke
   color: Theme.textMuted
   opacity: root.available ? 1 : Theme.disabledOpacity
  }
 }

 GooseSlider {
  id: slider
  objectName: "levelSlider"
  Accessible.name: root.Accessible.name
  Accessible.description: root.valueText
  Layout.fillWidth: true
  Layout.preferredHeight: Theme.controlSm
  from: root.minimum
  to: root.maximum
  stepSize: root.step
  value: root.shownLevel
  enabled: root.available
  // Muted: a grey fill, but still a slider you can set before unmuting.
  muted: root.shownMuted
  onPressedChanged: {
   if (pressed) {
    root.dragTarget = root.targetId
   } else {
    keyboardCommit.stop()
    root.commit(root.dragTarget)
   }
  }
  onMoved: if (!pressed) keyboardCommit.restart()

  Timer {
   id: keyboardCommit
   interval: 180
   onTriggered: root.commit(root.targetId)
  }
 }

 // The value, outside the slider: every level reserves the same room for it.
 Text {
  Layout.preferredWidth: root.valueWidth
  Layout.leftMargin: Theme.s3 - root.spacing      // = GooseSlider's own track-to-value gap
  Layout.alignment: Qt.AlignVCenter
  text: root.valueText
  textFormat: Text.PlainText
  elide: Text.ElideRight
  horizontalAlignment: Text.AlignRight
  color: Theme.textMuted
  opacity: root.available ? 1 : Theme.disabledOpacity
  font.family: Theme.font
  font.pixelSize: Theme.fontSmall
  font.features: { "tnum": 1 }
  Accessible.ignored: true
 }

 Timer {
  id: settle
  interval: 4000
  onTriggered: {
   root.pendingLevel = NaN
   root.pendingMute = -1
  }
 }
}
