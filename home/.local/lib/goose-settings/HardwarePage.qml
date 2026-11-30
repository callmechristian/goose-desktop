import "."
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell.Io
import Quickshell.Services.UPower
import "style"

// Settings > Hardware: sound devices and levels, laptop brightness, power and
// network. hardware.py reads and changes them (enumerated targets, measured
// readback); `pactl subscribe` keeps sound live while the page is active. Every
// row has an icon tile; mute buttons sit at the start of their level's controls.
// Settings places its catalog actions (the mixer, Restart audio, the power
// menu, ASUS hardware, Network) in the groups they belong to (`placed`, drawn
// with `actionRow`). A failure shows in its group's notice slot, between the
// group's header and its rows, as the danger banner: Try again, and an x for a
// change that didn't apply.
ColumnLayout {
 id: root
 property bool active: false
 property bool testing: false
 property var hardwareState: ({audio:null,system:null})
 property string error: ""
 property string errorKind: ""            // sound | display | power | status: the group that shows `error`
 property string lastKind: ""
 property var lastArgs: []                // the request that is running
 property var failedArgs: []              // the request that failed: Try again sends it again
 property bool pending: false
 property bool replied: false
 property var queue: []                   // changes asked for while the helper was busy, one per setting
 property bool refreshing: false
 property int brightness: hardwareState.system&&hardwareState.system.brightness?hardwareState.system.brightness.percent:0
 property string profile: hardwareState.system?hardwareState.system.profile:""
 // Layout, from Settings: the shared width of trailing controls, and narrow rows.
 property real controlWidth: GooseMetrics.px(300)
 property bool compact: false
 // Catalog actions by group (sound, laptop, power, network) and the row that draws one.
 property var placed: ({})
 property Component actionRow: null
 readonly property bool busy: worker.running
 readonly property bool loaded: hardwareState.ok === true
 readonly property bool dragging: outputSlider.dragging||inputSlider.dragging||brightnessSlider.dragging
 onDraggingChanged:if(!dragging&&pending&&active)refresh.restart()
 readonly property var output: hardwareState.audio?hardwareState.audio.sink:null
 readonly property var input: hardwareState.audio?hardwareState.audio.source:null
 readonly property bool audioReady: !!hardwareState.audio
 readonly property var backlight: hardwareState.system&&hardwareState.system.brightness?hardwareState.system.brightness:null
 readonly property var profiles: hardwareState.system&&hardwareState.system.profiles?hardwareState.system.profiles:[]
 readonly property bool hasBattery: testing||(!!UPower.displayDevice&&UPower.displayDevice.ready&&UPower.displayDevice.isPresent)
 spacing: Theme.s6

 function accept(value) {
  replied=true;
  if(!value.ok){error=value.error||"The setting couldn’t be applied.";errorKind=lastKind;failedArgs=lastArgs;pending=true;return;}
  // A status read that works again clears a failed one.
  if(lastKind==="status"&&errorKind==="status"){error="";failedArgs=[];}
  // Unchanged snapshots keep their objects, so open lists and bindings stay put.
  if(JSON.stringify(value)!==JSON.stringify(hardwareState))hardwareState=value;
  brightness=hardwareState.system&&hardwareState.system.brightness?hardwareState.system.brightness.percent:0;
  profile=hardwareState.system?hardwareState.system.profile:"";
 }
 // Queued changes coalesce per setting: the latest volume of one device, the
 // latest default sink, brightness or profile. Different settings all run, in order.
 function queueKey(args) {
  if(args[0]==="volume"||args[0]==="mute")return args.slice(0,3).join(" ");
  if(args[0]==="default")return args.slice(0,2).join(" ");
  return args[0];
 }
 function request(args) {
  if(testing)return;
  if(args[0]==="status"&&dragging){pending=true;return;}
  if(worker.running){
   if(args[0]==="status"){pending=true;return;}
   const key=queueKey(args);
   queue=queue.filter(queued=>queueKey(queued)!==key).concat([args]);
   return;
  }
  replied=false;
  lastKind=({volume:"sound",mute:"sound","default":"sound",brightness:"display",profile:"power"})[args[0]]||"status";
  lastArgs=args;
  if(args[0]!=="status")error="";
  worker.command=["/usr/bin/python3","-I","/home/xhr1s/.local/lib/goose-settings/hardware.py"].concat(args);
  worker.running=true;
 }
 // Try again: the failed change once more, or a fresh read.
 function retry() {
  const args=failedArgs.length?failedArgs:["status"];
  error="";failedArgs=[];
  request(args);
 }
 // After Restart audio: read the devices again once the sound service is back.
 function refreshSoon() { settleRefresh.restart() }
 onActiveChanged:if(active)request(["status"])
 Component.onCompleted:if(active)request(["status"])
 Process {
  id:worker
  stdout:StdioCollector { onStreamFinished:{try{root.accept(JSON.parse(text));}catch(e){root.replied=true;root.error="Hardware sent an unreadable reply.";root.errorKind=root.lastKind;root.failedArgs=root.lastArgs;}} }
  onExited:Qt.callLater(()=>{
   if(!root.replied){root.error="The hardware helper didn’t answer.";root.errorKind=root.lastKind;root.failedArgs=root.lastArgs;}
   root.refreshing=false;
   if(root.queue.length){const next=root.queue[0];root.queue=root.queue.slice(1);root.request(next);return;}
   if(root.pending&&root.active){root.pending=false;refresh.restart();}
  })
 }
 Process {
  id:events;command:["pactl","subscribe"];running:root.active&&!root.testing
  stdout:SplitParser { onRead:line=>{if(/ on (sink|source|server) #/.test(line))refresh.restart();} }
 }
 Timer { id:refresh;interval:180;onTriggered:if(root.active)root.request(["status"]) }
 Timer { id:settleRefresh;interval:1500;onTriggered:if(root.active)root.request(["status"]) }
 Timer { interval:5000;repeat:true;running:root.active&&!root.testing&&!events.running;onTriggered:{events.running=true;root.request(["status"]);} }
 FileView {
  id:backlightFile;path:!root.testing&&root.hardwareState.system&&root.hardwareState.system.brightness?root.hardwareState.system.brightness.path:"";printErrors:false
  onLoaded:{const v=Number(text().trim());if(Number.isFinite(v)&&root.hardwareState.system&&root.hardwareState.system.brightness)root.brightness=Math.round(v/root.hardwareState.system.brightness.max*100);}
 }
 FileView {
  id:profileFile;path:!root.testing&&root.hardwareState.system&&root.hardwareState.system.profiles.length?"/sys/firmware/acpi/platform_profile":"";printErrors:false
  onLoaded:root.profile=text().trim()
 }
 // Two tiny sysfs reads only while this foreground page is visible; no subprocess polling.
 Timer { interval:3000;repeat:true;running:root.active&&!root.testing;onTriggered:{if(!root.dragging&&backlightFile.path)backlightFile.reload();if(profileFile.path)profileFile.reload();} }

 // A control's place while the first reading is on its way.
 component Placeholder: GooseSkeleton {
  visible: !root.loaded
  Layout.preferredWidth: root.controlWidth
  Layout.preferredHeight: Theme.controlSm
 }
 // A change that didn't apply (or a status read that failed), in its group's
 // notice slot: the danger banner every surface uses. Try again sends the change
 // once more (or reads again); the x dismisses it.
 component ErrorNotice: GooseNotice {
  property string kind: "sound"
  objectName: "hardwareError-" + kind
  visible: root.error.length > 0 && (kind === "sound" ? ["sound", "status", ""].includes(root.errorKind) : root.errorKind === kind)
  tone: "danger"
  heading: root.errorKind === "status" || root.errorKind === "" ? "Can’t read hardware status" : "That change didn’t apply"
  text: root.error
  maximumLines: 3
  actionText: "Try again"
  actionIconName: "refresh-cw"
  onActionTriggered: root.retry()
  actions: GooseIconButton {
   size: "sm"
   iconName: "x"
   hint: "Dismiss"
   onClicked: root.error = ""
  }
 }

 GooseRowGroup {
  Layout.fillWidth: true
  title: "Sound"
  description: "Choosing a device makes it the default. Apps that are already playing may keep theirs."
  headerTrailing: GooseIconButton {
   size: "sm"
   iconName: "refresh-cw"
   hint: "Refresh devices"
   busy: root.refreshing
   onClicked: {
    root.error = ""
    root.refreshing = !root.testing
    root.request(["status"])
   }
  }

  notice: [
   // No sound service: the devices can't be read, so their rows leave.
   GooseNotice {
    objectName: "soundUnavailable"
    visible: root.loaded && !root.audioReady
    tone: "danger"
    heading: "Can’t read your sound devices"
    text: root.hardwareState.audio_error || "The audio service didn’t answer."
    maximumLines: 3
    actionText: "Try again"
    actionIconName: "refresh-cw"
    onActionTriggered: {
     root.error = ""
     root.request(["status"])
    }
   },
   ErrorNotice { kind: "sound" }
  ]
  SettingRow {
   objectName: "setting-output"
   visible: !root.loaded || root.audioReady
   iconName: "headphones"
   title: "Output"
   DeviceChoice {
    visible: root.loaded
    Layout.preferredWidth: root.controlWidth
    devices: root.hardwareState.audio ? root.hardwareState.audio.sinks : []
    selectedId: root.output ? root.output.id : ""
    Accessible.name: "Output device"
    onChosen: id => root.request(["default", "sink", id])
   }
   Placeholder {}
  }
  SettingRow {
   objectName: "setting-volume"
   visible: !root.loaded || root.audioReady
   iconName: "volume-2"
   title: "Volume"
   LevelControl {
    id: outputSlider
    visible: root.loaded
    Layout.preferredWidth: root.controlWidth
    muteable: true
    iconName: shownLevel < 1 ? "volume" : shownLevel < 50 ? "volume-1" : "volume-2"
    mutedIconName: "volume-x"
    targetId: root.output ? root.output.id : ""
    level: root.output ? root.output.volume : 0
    available: root.output !== null
    muted: !!(root.output && root.output.muted)
    Accessible.name: "Output volume"
    onCommitted: (value, id) => { if (id) root.request(["volume", "sink", id, String(value)]) }
    onMuteToggled: mute => { if (root.output) root.request(["mute", "sink", root.output.id, mute ? "1" : "0"]) }
   }
   Placeholder {}
  }
  SettingRow {
   objectName: "setting-input"
   visible: !root.loaded || root.audioReady
   iconName: "mic"
   title: "Input"
   DeviceChoice {
    visible: root.loaded
    Layout.preferredWidth: root.controlWidth
    devices: root.hardwareState.audio ? root.hardwareState.audio.sources : []
    selectedId: root.input ? root.input.id : ""
    Accessible.name: "Input device"
    onChosen: id => root.request(["default", "source", id])
   }
   Placeholder {}
  }
  SettingRow {
   objectName: "setting-input-level"
   visible: !root.loaded || root.audioReady
   iconName: "audio-lines"
   title: "Input level"
   LevelControl {
    id: inputSlider
    visible: root.loaded
    Layout.preferredWidth: root.controlWidth
    muteable: true
    iconName: "mic"
    mutedIconName: "mic-off"
    targetId: root.input ? root.input.id : ""
    level: root.input ? root.input.volume : 0
    available: root.input !== null
    muted: !!(root.input && root.input.muted)
    Accessible.name: "Microphone level"
    onCommitted: (value, id) => { if (id) root.request(["volume", "source", id, String(value)]) }
    onMuteToggled: mute => { if (root.input) root.request(["mute", "source", root.input.id, mute ? "1" : "0"]) }
   }
   Placeholder {}
  }
  // The mixer, then Restart audio.
  Repeater {
   model: root.actionRow ? (root.placed.sound || []) : []
   delegate: root.actionRow
  }
 }

 GooseRowGroup {
  Layout.fillWidth: true
  title: "Laptop"
  notice: ErrorNotice { kind: "display" }
  // No backlight (an external display only, or a MUX switch): the row says so, no slider.
  // One line: a note that wraps while the placeholder leaves would loop the row's height.
  SettingRow {
   objectName: "setting-brightness"
   iconName: "sun"
   title: "Brightness"
   detail: root.loaded && !root.backlight ? "Not available on this device" : ""
   subtitleLines: 1
   LevelControl {
    id: brightnessSlider
    visible: root.loaded && !!root.backlight
    Layout.preferredWidth: root.controlWidth
    level: root.brightness
    minimum: 2
    available: !!root.backlight
    Accessible.name: "Laptop brightness"
    onCommitted: value => root.request(["brightness", String(value)])
   }
   Placeholder {}
  }
  Repeater {
   model: root.actionRow ? (root.placed.laptop || []) : []
   delegate: root.actionRow
  }
 }

 GooseRowGroup {
  Layout.fillWidth: true
  title: "Power"
  notice: ErrorNotice { kind: "power" }
  SettingRow {
   objectName: "setting-battery"
   readonly property int percent: root.testing ? 78 : UPower.displayDevice && UPower.displayDevice.ready ? Math.round(UPower.displayDevice.percentage * 100) : -1
   readonly property bool plugged: root.testing || !UPower.onBattery
   visible: root.hasBattery
   iconName: plugged ? "battery-charging" : percent >= 80 ? "battery-full" : percent >= 35 ? "battery-medium" : "battery-low"
   title: "Battery"
   detail: plugged ? "Plugged in" : "On battery"
   value: percent >= 0 ? percent + "%" : ""
  }
  // No power profiles (no platform_profile support): the row says so, no choice.
  SettingRow {
   objectName: "setting-power-mode"
   iconName: "gauge"
   title: "Power mode"
   detail: root.loaded && root.profiles.length === 0 ? "Not available on this device" : "Automatic power policies may change it"
   DeviceChoice {
    visible: root.loaded && root.profiles.length > 0
    Layout.preferredWidth: root.controlWidth
    segmented: !root.compact
    devices: root.profiles.map(id => ({id: id, label: ({quiet: "Quiet", balanced: "Balanced", performance: "Performance"})[id] || id}))
    selectedId: root.profile
    Accessible.name: "Power mode"
    onChosen: id => root.request(["profile", id])
   }
   Placeholder {}
  }
  Repeater {
   model: root.actionRow ? (root.placed.power || []) : []
   delegate: root.actionRow
  }
 }

 GooseRowGroup {
  visible: !!root.actionRow && (root.placed.network || []).length > 0
  Layout.fillWidth: true
  title: "Network"
  Repeater {
   model: root.actionRow ? (root.placed.network || []) : []
   delegate: root.actionRow
  }
 }
}
