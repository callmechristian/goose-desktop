import "."
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell.Io
import "style"

// Settings > Capture & voice: local voices, read-aloud and playback, through
// desktop-speech (preferences are polled every 2 s while the page is active).
ColumnLayout {
 id: page
 property bool active: false
 property bool testing: false
 property var settings: ({})
 property var voices: []
 property var speechStatus: ({phase:"idle",queue_count:0})
 property string message: ""
 property bool failed: false
 property bool readFailed: false          // the current error came from reading preferences
 property bool replied: false
 property string operation: ""
 property var queue: []                   // changes asked for while the helper was busy, one per setting
 // Layout, from Settings: the shared width of trailing controls, and narrow rows.
 property real controlWidth: GooseMetrics.px(300)
 property bool compact: false
 readonly property bool busy: bridge.running
 readonly property bool ready: settings.version === 2
 readonly property bool speaking: ["queued","synthesizing","speaking"].includes(speechStatus.phase)
 readonly property bool unavailable: !ready && failed
 signal testRequest(var args)
 spacing: Theme.s6
 // Queued changes coalesce per setting (the English and Spanish voices are two);
 // the latest sample wins.
 function queueKey(args) {
  if (args[0]==="voice") {const voice=voices.find(v=>v.id===args[1]);return "voice "+(voice?voice.language:args[1]);}
  return args[0];
 }
 function request(args) {
  if (testing) { testRequest(args); return; }
  // Stop must remain usable while a preference read or sample submission returns.
  if (args[0]==="stop") {if(!stopBridge.running){message="";failed=false;readFailed=false;stopBridge.running=true;}return;}
  if (bridge.running) {
   if (args[0]!=="preferences") {const key=queueKey(args);queue=queue.filter(queued=>queueKey(queued)!==key).concat([args]);}
   return;
  }
  if (args[0]!=="preferences") {message="";failed=false;readFailed=false;}
  operation=args[0];replied=false;
  bridge.command=["/home/xhr1s/.local/bin/desktop-speech"].concat(args);
  bridge.running=true;
 }
 function accept(value, trackReply=true, kind=operation) {
  if(trackReply)replied=true;
  if (value.ok === false) {failed=true;readFailed=kind==="preferences";message=value.message||"Speech settings are unavailable.";return;}
  if (value.settings) {
   // Unchanged polls keep their objects, so open lists and bindings stay put.
   if (JSON.stringify(value.settings)!==JSON.stringify(settings)) settings=value.settings;
   const nextVoices=value.voices||[];
   if (JSON.stringify(nextVoices)!==JSON.stringify(voices)) voices=nextVoices;
   const nextStatus=value.status||{phase:"idle",queue_count:0};
   if (JSON.stringify(nextStatus)!==JSON.stringify(speechStatus)) speechStatus=nextStatus;
   // A read that works again clears a failed read (not a failed change).
   if (kind==="preferences"&&readFailed) {failed=false;readFailed=false;message="";}
  }
  else if(value.message) message=value.message;
  if(value.skipped) message=value.message||"The sample wasn’t played.";
 }
 function availableVoices(language) {return voices.filter(v=>v.language===language&&v.available).map(v=>({id:v.id,label:v.label}));}
 onActiveChanged: if(active) request(["preferences"])
 Component.onCompleted: if(active) request(["preferences"])
 Process {
  id: bridge
  stdout: StdioCollector {onStreamFinished:{try{page.accept(JSON.parse(text));}catch(e){page.replied=true;page.failed=true;page.readFailed=page.operation==="preferences";page.message="Speech sent an unreadable reply.";}}}
  onExited: (code,status)=>Qt.callLater(()=>{
   if(!page.replied){page.failed=true;page.readFailed=page.operation==="preferences";page.message="The speech helper didn’t answer.";}
   if(page.queue.length){const next=page.queue[0];page.queue=page.queue.slice(1);page.request(next);return;}
   if(page.operation!=="preferences")page.request(["preferences"]);
  })
 }
 Process {
  id:stopBridge
  property bool replied:false
  onRunningChanged:if(running)replied=false
  command:["/home/xhr1s/.local/bin/desktop-speech","stop"]
  stdout:StdioCollector {onStreamFinished:{stopBridge.replied=true;try{page.accept(JSON.parse(text),false,"stop");}catch(e){page.failed=true;page.message="Speech couldn’t be stopped. Try Super+Ctrl+Esc.";}}}
  onExited:(code,status)=>Qt.callLater(()=>{if(!stopBridge.replied){page.failed=true;page.message="Speech couldn’t be stopped. Try Super+Ctrl+Esc.";}page.request(["preferences"]);})
 }
 Timer {interval:2000;running:page.active&&!page.testing;repeat:true;onTriggered:page.request(["preferences"])}

 // A control's place while the preferences are on their way.
 component Placeholder: GooseSkeleton {
  visible: !page.ready
  Layout.preferredWidth: page.controlWidth
  Layout.preferredHeight: Theme.controlSm
 }
 component SwitchPlaceholder: GooseSkeleton {
  visible: !page.ready
  Layout.preferredWidth: GooseMetrics.px(36)
  Layout.preferredHeight: GooseMetrics.px(20)
  radius: height / 2
 }

 // The danger banner every surface uses, in place of the voice and playback groups.
 GooseNotice {
  objectName: "speechUnavailable"
  visible: page.unavailable
  Layout.fillWidth: true
  tone: "danger"
  heading: "Can’t load speech settings"
  text: page.message
  maximumLines: 3
  // No spinner: the page reads the preferences every 2 s anyway.
  actionText: "Try again"
  actionIconName: "refresh-cw"
  onActionTriggered: page.request(["preferences"])
 }

 GooseRowGroup {
  visible: !page.unavailable
  Layout.fillWidth: true
  title: "Voices"
  description: "Local voices for Super+A and read-aloud. Changes are silent, so play a sample to hear a voice."

  SettingRow {
   objectName: "setting-voice-en"
   iconName: "speech"
   title: "English"
   detail: "For English text"
   DeviceChoice {
    id: englishChoice
    objectName: "englishVoiceChoice"
    visible: page.ready
    Layout.preferredWidth: page.controlWidth - Theme.controlSm - Theme.s2
    devices: page.availableVoices("en").map(v => ({id: v.id, label: page.compact ? v.label.split(" · ")[0] : v.label}))
    selectedId: page.settings.voice_en || ""
    emptyText: "No voices installed"
    Accessible.name: "English voice"
    onChosen: deviceId => page.request(["voice", deviceId])
   }
   // Plays the voice shown, even before the change is confirmed.
   GooseIconButton {
    objectName: "englishVoiceListen"
    visible: page.ready
    size: "sm"
    iconName: "play"
    hint: "Play a sample"
    enabled: !!englishChoice.shownId
    Accessible.name: "Listen to English voice sample"
    onClicked: page.request(["sample", englishChoice.shownId])
   }
   Placeholder {}
  }
  SettingRow {
   objectName: "setting-voice-es"
   iconName: "speech"
   title: "Spanish"
   detail: "For Spanish text"
   DeviceChoice {
    id: spanishChoice
    objectName: "spanishVoiceChoice"
    visible: page.ready
    Layout.preferredWidth: page.controlWidth - Theme.controlSm - Theme.s2
    devices: page.availableVoices("es").map(v => ({id: v.id, label: page.compact ? v.label.split(" · ")[0] : v.label}))
    selectedId: page.settings.voice_es || ""
    emptyText: "No voices installed"
    Accessible.name: "Spanish voice"
    onChosen: deviceId => page.request(["voice", deviceId])
   }
   GooseIconButton {
    objectName: "spanishVoiceListen"
    visible: page.ready
    size: "sm"
    iconName: "play"
    hint: "Play a sample"
    enabled: !!spanishChoice.shownId
    Accessible.name: "Listen to Spanish voice sample"
    onClicked: page.request(["sample", spanishChoice.shownId])
   }
   Placeholder {}
  }
  SettingRow {
   objectName: "setting-language"
   iconName: "globe"
   title: "Language"
   detail: "Automatic recognizes English and Spanish"
   DeviceChoice {
    objectName: "speechLanguage"
    visible: page.ready
    Layout.preferredWidth: page.controlWidth
    segmented: !page.compact
    devices: [{id:"auto",label:"Automatic"},{id:"en",label:"English"},{id:"es",label:"Spanish"}]
    selectedId: page.settings.language || "auto"
    Accessible.name: "Speech language"
    onChosen: deviceId => page.request(["language", deviceId])
   }
   Placeholder {}
  }
  SettingRow {
   objectName: "setting-speed"
   iconName: "gauge"
   title: "Speed"
   detail: "Applies to both voices and samples"
   // The same steps and format as GoOSe's Voice & personality (0.95×).
   LevelControl {
    objectName: "speechRate"
    visible: page.ready
    Layout.preferredWidth: page.controlWidth
    minimum: 0.6
    maximum: 1.8
    step: 0.05
    level: Number(page.settings.rate || 1)
    formatValue: value => Number(value).toFixed(2) + "×"
    Accessible.name: "Speech speed"
    onCommitted: value => page.request(["rate", String(value)])
   }
   Placeholder {}
  }
 }

 GooseRowGroup {
  visible: !page.unavailable
  Layout.fillWidth: true
  title: "Read aloud"

  SettingRow {
   objectName: "setting-voice-replies"
   iconName: "message-circle"
   title: "Spoken voice replies"
   detail: "Read answers to your voice questions"
   clickable: page.ready
   chevron: false
   onClicked: voiceReplies.flip()
   Toggle {
    id: voiceReplies
    objectName: "voiceRepliesToggle"
    visible: page.ready
    focusPolicy: Qt.NoFocus
    value: !!page.settings.voice_replies
    Accessible.name: "Spoken voice replies"
    onRequested: on => page.request(["voice-replies", on ? "on" : "off"])
   }
   SwitchPlaceholder {}
  }
  SettingRow {
   objectName: "setting-agent-replies"
   iconName: "message-square"
   title: "Automatic agent replies"
   detail: "Also read typed agent and Codex replies"
   clickable: page.ready
   chevron: false
   onClicked: agentReplies.flip()
   Toggle {
    id: agentReplies
    visible: page.ready
    focusPolicy: Qt.NoFocus
    value: !!page.settings.agent_replies
    Accessible.name: "Automatic agent replies"
    onRequested: on => page.request(["agent-replies", on ? "on" : "off"])
   }
   SwitchPlaceholder {}
  }
 }

 GooseRowGroup {
  visible: !page.unavailable
  Layout.fillWidth: true
  title: "Playback"
  description: "Speech that is already queued keeps its voice and speed."

  SettingRow {
   visible: page.ready
   iconName: "speech"
   iconTone: page.speaking ? "accent" : "neutral"
   title: page.speaking ? (page.speechStatus.phase === "speaking" ? "Speaking" : "Preparing voice") : "Nothing playing"
   detail: page.speaking ? (page.speechStatus.queue_count || 0) + " queued"
                         : "Samples respect mute, recording and presentation controls"
   // Always present (disabled while idle), so the row never reflows when speech starts.
   GooseButton {
    objectName: "speechStop"
    enabled: page.speaking
    size: "sm"
    text: "Stop"
    iconName: "square"
    onClicked: page.request(["stop"])
   }
  }
  SettingRow {
   objectName: "setting-mute-speech"
   iconName: "volume-x"
   title: "Mute speech"
   detail: "Silence every voice until you unmute"
   clickable: page.ready
   chevron: false
   onClicked: muteSwitch.flip()
   Toggle {
    id: muteSwitch
    objectName: "speechMute"
    visible: page.ready
    focusPolicy: Qt.NoFocus
    value: !!page.settings.muted
    Accessible.name: "Mute speech"
    onRequested: on => page.request(["mute", on ? "on" : "off"])
   }
   SwitchPlaceholder {}
  }
 }

 // The last change's outcome, under the groups: a failure (an alert) or a note.
 GooseNotice {
  objectName: "speechMessage"
  visible: page.message.length > 0 && !page.unavailable
  Layout.topMargin: -Theme.s3
  style: "inline"
  tone: page.failed ? "danger" : "neutral"
  text: page.message
 }
}
