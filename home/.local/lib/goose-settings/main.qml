import "."
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import "style"

// GoOSe Settings: a sidebar of pages (an icon rail when narrow) with search,
// and a centred page of GooseRowGroups. backend.py supplies the page catalog
// and runs the fixed actions (in-place ones through its waiting `run` verb);
// Hardware, Displays, Capture & voice and Launcher have their own pages with
// live controls.
ApplicationWindow {
 id: win
 // Opens at 1000 × 760 at 100% interface size, scaled with it and kept on the screen.
 readonly property size baseSize: Qt.size(1000, 760)
 width: fitted(baseSize.width, Screen.width)
 height: fitted(baseSize.height, Screen.height)
 minimumWidth: Math.min(GooseMetrics.px(420), Screen.desktopAvailableWidth); minimumHeight: Math.min(GooseMetrics.px(480), Screen.desktopAvailableHeight)
 visible: true; title: "GoOSe Settings"; color: Theme.bg
 font.family: Theme.font
 font.pixelSize: Theme.fontBody
 property int page: 0
 onPageChanged: { Qt.callLater(()=>{if(scroll.contentItem)scroll.contentItem.contentY=0;}); if(Theme.motion)pageEnter.restart(); }
 property var groups: []
 property string dockMode: ""
 property string message: ""
 property bool failed: false
 property string failedKind: ""            // the request that failed: "status" shows on the page, others as a toast
 property string toastText: ""             // the last failed action, until dismissed, timed out or replaced
 property string catalogError: ""          // why the page catalog didn't load (only status requests set it)
 property bool leaving: false
 property bool replied: false
 property bool testMode: false
 property string capturePath: ""
 property var displays: []
 property var displayPending: null
 property string requestKind: ""
 property string requestAction: ""         // the in-place action ("run") in progress: Clear, Restart, Lock
 property string doneAction: ""            // an in-place action that just finished: its button says so briefly
 property bool displayRefreshNeeded: false
 property var queue: []                    // requests asked for while the helper was busy: [{args, stay}]
 property int serial: 0                    // counts requests, so a late exit never blames the next one
 property bool slowLoad: false
 property string query: ""
 property var voiceProfile: ({})           // GoOSe's voice and character (read only)
 property bool sized: false                // the opening size settled; later scale changes go through rescaled()
 property real scaleSeen: 1
 readonly property bool busy: bridge.running
 readonly property var pages: groups.length ? groups : fallbackPages
 readonly property var current: pages.length > page ? pages[page] : ({title:"Settings",description:"",actions:[]})
 readonly property string pageTitle: current.title
 readonly property bool searching: query.trim().length > 0
 readonly property var results: searching ? search(query) : []
 readonly property var resultCounts: { const counts = {}; for (const group of results) counts[group.index] = group.items.length; return counts; }
 readonly property int resultTotal: results.reduce((sum, group) => sum + group.items.length, 0)
 readonly property var pageSections: sectionsFor(page)
 readonly property var hardwarePlaced: placedOn("Hardware")
 readonly property bool catalogLoading: groups.length === 0 && catalogError.length === 0
 readonly property bool catalogFailed: groups.length === 0 && catalogError.length > 0
 readonly property var personality: voiceProfile.personality || ({})
 readonly property var character: Characters.get(personality.preset || "balanced")
 readonly property var roleplay: Characters.roleplayLevels().find(level => level.id === personality.roleplay) || null

 // ---- Layout: a 232 px sidebar, or an icon rail below 736 px (the sidebar,
 // 2 × 32 padding and a 440 px page); a centred page up to 760 px wide.
 // Narrow pages swap segmented choices for selects.
 readonly property int railWidth: 736
 readonly property bool rail: width < GooseMetrics.px(railWidth)
 readonly property int contentPad: rail ? Theme.s4 : Theme.s8
 readonly property real contentWidth: Math.max(0, Math.min(GooseMetrics.px(760), contentArea.width - 2 * contentPad))
 readonly property bool compact: contentWidth < GooseMetrics.px(440)
 // Trailing controls share one width, so selects, sliders and segmented choices line up.
 readonly property real controlWidth: Math.round(Math.min(GooseMetrics.px(320), contentWidth * (compact ? 0.42 : 0.5)))

 readonly property var fallbackPages: [
  {title: "Desktop", description: "Appearance, the dock and your workspaces", actions: []},
  {title: "Hardware", description: "Sound, brightness, power and network", actions: []},
  {title: "Displays", description: "Arrange screens and align pointer crossings", actions: []},
  {title: "Capture & voice", description: "Voices, read-aloud, recording and dictation", actions: []},
  {title: "Launcher", description: "Choose which apps appear in the launcher and the command menu", actions: []},
  {title: "Apps & files", description: "Search, projects and the clipboard", actions: []},
  {title: "Agent", description: "Your desktop agent, its character and shortcuts", actions: []},
  {title: "Help", description: "Shortcuts, guides, diagnostics and upgrades", actions: []},
  {title: "Session", description: "Lock this session or sign out", actions: []}
 ]
 readonly property var pageIcons: ({"Desktop": "grid-2x2", "Hardware": "sliders-horizontal", "Displays": "monitor",
                                    "Capture & voice": "mic", "Apps & files": "folder", "Agent": "message-square",
                                    "Help": "circle-question-mark", "Session": "lock-keyhole", "Launcher": "goose"})
 // How each backend action shows: icon, shortcut, a shorter title, its section
 // (else the page's default), a verb for actions that run in place (others open
 // an app: a whole clickable row), or a placement elsewhere on the page (Hardware
 // takes sound, laptop, power and network).
 readonly property var actionMeta: ({
  "Backgrounds": {icon: "image", placement: "appearance", keywords: "wallpaper background picture animated"},
  "Workspaces": {icon: "layers", keys: "Super+W", keywords: "desktops switch"},
  "Rename workspace": {icon: "pencil", keys: "Super+Shift+W", keywords: "name label"},
  "Clear workspace name": {icon: "rotate-ccw", verb: "Clear", doneVerb: "Cleared", keywords: "reset default name"},
  "Window layout": {icon: "columns-2", keys: "Super+Z", keywords: "tile arrange snap windows"},
  "Saved layouts": {icon: "save", keywords: "restore undo arrangement windows"},
  "Audio": {icon: "sliders-horizontal", title: "Per-app volume", placement: "sound", keywords: "audio mixer pavucontrol sound volume apps"},
  "Restart audio": {icon: "refresh-cw", title: "Sound stuck?", verb: "Restart", doneVerb: "Restarted", placement: "sound", keywords: "restart audio pipewire wireplumber sound fix broken"},
  "Network": {icon: "wifi", title: "Network connections", placement: "network", keywords: "network wi-fi wifi internet ethernet connection nmtui"},
  "Power": {icon: "power", title: "More power options", placement: "power", keywords: "power menu battery keep awake sleep profile"},
  "ASUS hardware": {icon: "cpu", placement: "laptop", keywords: "keyboard lighting fans cooling firmware rog"},
  "Recording controls": {icon: "video", keys: "Super+Alt+Print", keywords: "record screen capture video"},
  "Presentation mode": {icon: "presentation", keywords: "share screen privacy notifications"},
  "Dictation": {icon: "mic", keywords: "speech to text typing transcription microphone"},
  "Speech": {placement: "hidden"},
  "Apps, files and actions": {icon: "command", keys: "Super+Space", section: "Search", keywords: "launcher run commands"},
  "Find files": {icon: "search", keys: "Super+Shift+F", section: "Search", keywords: "filename locate"},
  "File search": {icon: "folder-search", keys: "Super+Ctrl+F", section: "Search", keywords: "files window"},
  "Clipboard history": {icon: "clipboard", keys: "Super+Shift+V", section: "Clipboard", keywords: "copy paste"},
  "Agent workspace": {icon: "message-square", keys: "Super+A", placement: "agent", keywords: "goose chat assistant"},
  "Character": {icon: "drama", title: "Change character", placement: "agent", keywords: "character personality cast roleplay persona voice"},
  "Keyboard shortcuts": {icon: "keyboard", keys: "Super+/", section: "Guides", keywords: "shortcuts keys bindings"},
  "Task manager": {icon: "activity", keys: "Ctrl+Shift+Esc", section: "Maintenance", keywords: "processes kill end task force quit frozen stuck not responding cpu memory gpu performance activity monitor startup services"},
  "System upgrade": {icon: "download", section: "Maintenance", keywords: "update pacman packages"},
  "Lock screen": {icon: "lock-keyhole", keys: "Super+L", verb: "Lock", doneVerb: "Locked", keywords: "away lock screen"},
  "Log out": {icon: "log-out", verb: "Log out…", danger: true, keywords: "sign out logout end session exit"}
 })
 readonly property var defaultSections: ({"Desktop": "Workspaces and windows", "Hardware": "More controls",
                                          "Capture & voice": "Recording and dictation", "Apps & files": "Apps and files",
                                          "Help": "Help"})
 // Settings that live on the pages themselves, for search (by page title). anchor
 // is the row's objectName: a result scrolls to it and flashes it.
 readonly property var settingsIndex: [
  {page: "Desktop", anchor: "setting-theme", title: "Theme", subtitle: "Ember: graphite, warm white and one accent", icon: "palette", keywords: "appearance colors colour dark mode"},
  {page: "Desktop", anchor: "setting-interface-size", title: "Interface size", subtitle: "Scales text, icons and controls", icon: "zoom-in", keywords: "scale zoom text font bigger smaller"},
  {page: "Desktop", anchor: "setting-animations", title: "Animations", subtitle: "Subtle, reduced or off", icon: "sparkles", keywords: "motion reduce transitions effects"},
  {page: "Desktop", anchor: "setting-dock", title: "Dock visibility", subtitle: "Smart hide or always visible", icon: "eye", keywords: "bottom bar taskbar panel auto hide"},
  {page: "Hardware", anchor: "setting-output", title: "Output device", subtitle: "Speakers or headphones", icon: "headphones", keywords: "sound audio speaker default"},
  {page: "Hardware", anchor: "setting-volume", title: "Volume", subtitle: "Output level and mute", icon: "volume-2", keywords: "sound loud quiet mute"},
  {page: "Hardware", anchor: "setting-input", title: "Input device", subtitle: "The microphone apps use", icon: "mic", keywords: "microphone default"},
  {page: "Hardware", anchor: "setting-input-level", title: "Input level", subtitle: "Microphone level and mute", icon: "audio-lines", keywords: "microphone gain mute"},
  {page: "Hardware", anchor: "setting-brightness", title: "Brightness", subtitle: "Laptop display", icon: "sun", keywords: "screen backlight dim"},
  {page: "Hardware", anchor: "setting-power-mode", title: "Power mode", subtitle: "Quiet, balanced or performance", icon: "gauge", keywords: "profile fans battery asus"},
  {page: "Hardware", anchor: "setting-battery", title: "Battery", subtitle: "Charge and power source", icon: "battery-medium", keywords: "charge charging plugged"},
  {page: "Displays", anchor: "setting-arrange", title: "Arrange displays", subtitle: "Drag screens into place", icon: "monitor", keywords: "monitor screen position layout"},
  {page: "Displays", anchor: "setting-align", title: "Align displays", subtitle: "Top, center or bottom", icon: "monitor", keywords: "vertical height pointer crossing"},
  {page: "Capture & voice", anchor: "setting-voice-en", title: "English voice", subtitle: "The voice for English text", icon: "speech", keywords: "tts read aloud speech"},
  {page: "Capture & voice", anchor: "setting-voice-es", title: "Spanish voice", subtitle: "The voice for Spanish text", icon: "speech", keywords: "tts read aloud speech"},
  {page: "Capture & voice", anchor: "setting-language", title: "Speech language", subtitle: "Automatic, English or Spanish", icon: "globe", keywords: "detect"},
  {page: "Capture & voice", anchor: "setting-speed", title: "Speech speed", subtitle: "How fast voices talk", icon: "gauge", keywords: "rate slow fast"},
  {page: "Capture & voice", anchor: "setting-voice-replies", title: "Spoken voice replies", subtitle: "Read answers to your voice questions", icon: "message-circle", keywords: "read aloud speak"},
  {page: "Capture & voice", anchor: "setting-agent-replies", title: "Automatic agent replies", subtitle: "Also read typed agent replies", icon: "message-square", keywords: "read aloud codex"},
  {page: "Capture & voice", anchor: "setting-mute-speech", title: "Mute speech", subtitle: "Silence every voice", icon: "volume-x", keywords: "stop quiet silence"},
  {page: "Launcher", anchor: "appsFilter", title: "Apps in the launcher", subtitle: "Show or hide apps in Super+D and Super+Space", icon: "goose", keywords: "applications hide show visible menu command programs"},
  {page: "Agent", anchor: "setting-character", title: "Character", subtitle: "Who GoOSe speaks as", icon: "drama", keywords: "personality cast roleplay persona"},
  {page: "Agent", anchor: "setting-ask-by-voice", title: "Ask by voice", subtitle: "Super+Shift+A", icon: "mic", keywords: "voice question talk shortcut"},
  {page: "Agent", anchor: "setting-live-talk", title: "Live talk", subtitle: "Super+Ctrl+A", icon: "audio-lines", keywords: "conversation voice shortcut"}
 ]
 readonly property var scaleChoices: [{id: "0.9", label: "90%"}, {id: "1.0", label: "100%"}, {id: "1.1", label: "110%"},
                                      {id: "1.25", label: "125%"}, {id: "1.5", label: "150%"}]
 readonly property string scaleId: (scaleChoices.find(choice => Math.abs(GooseMetrics.scale - Number(choice.id)) < 0.001) || {id: ""}).id

 function fitted(base, room) {
  const want = GooseMetrics.px(base);
  return testMode || !(room > 0) ? want : Math.min(want, room - 2 * Theme.s8);
 }
 // A new interface size keeps the sidebar the window had: grow it (never shrink) if the screen allows.
 function rescaled() {
  if (!sized) return;
  const before = scaleSeen;
  scaleSeen = GooseMetrics.scale;
  const need = GooseMetrics.px(railWidth);
  if (width >= railWidth * before && width < need)
   width = Math.max(width, testMode ? need : Math.min(need, Screen.width - 2 * Theme.s8));
 }
 function pageIcon(title) { return pageIcons[title] || "settings-2" }
 function meta(id) { return actionMeta[id] || ({}) }
 function actionTitle(action) { return meta(action.id).title || action.title }
 function findAction(id) {
  for (const group of pages)
   for (const action of (group.actions || []))
    if (action.id === id) return action;
  return null;
 }
 function sectionsFor(index) {
  const group = pages[index];
  if (!group) return [];
  const out = [], byTitle = {};
  for (const action of (group.actions || [])) {
   const info = meta(action.id);
   if (info.placement) continue;
   const title = info.section || defaultSections[group.title] || "";
   if (!(title in byTitle)) { byTitle[title] = {title: title, actions: []}; out.push(byTitle[title]); }
   byTitle[title].actions.push(action);
  }
  return out;
 }
 // A page's actions that have a place of their own, by placement.
 function placedOn(title) {
  const group = pages.find(entry => entry.title === title), out = {};
  for (const action of (group ? group.actions || [] : [])) {
   const placement = meta(action.id).placement;
   if (!placement || placement === "hidden") continue;
   (out[placement] = out[placement] || []).push(action);
  }
  return out;
 }
 function search(text) {
  const words = String(text).toLowerCase().split(/\s+/).filter(word => word.length > 0);
  const out = [];
  for (let index = 0; index < pages.length; index++) {
   const group = pages[index];
   const entries = settingsIndex.filter(entry => entry.page === group.title)
                                .map(entry => Object.assign({}, entry, {kind: "setting", id: "", page: index}));
   for (const action of (group.actions || [])) {
    const info = meta(action.id);
    if (info.placement === "hidden") continue;
    entries.push({page: index, kind: info.verb ? "action" : "open", id: action.id, title: actionTitle(action),
                  anchor: "action-" + action.id, subtitle: action.detail || "", icon: info.icon || "app-window",
                  keywords: [action.title, info.keywords || ""].join(" ")});
   }
   const items = entries.filter(entry => {
    const haystack = [entry.title, entry.subtitle, entry.keywords, group.title].join(" ").toLowerCase();
    return words.every(word => haystack.indexOf(word) >= 0);
   });
   if (items.length) out.push({index: index, title: group.title, items: items});
  }
  return out;
 }
 function go(index) {
  page = index;
  searchField.clearSearch();
 }
 // A setting result opens its page and points at the row; an app result opens the app.
 function activateResult(item) {
  if (!item) return;
  if (item.kind === "open") { run(item.id); return; }
  go(item.page);
  reveal(item.anchor || "");
 }
 function run(id) {
  if (id === "Log out") { logout.open(); return; }
  // Verbs (Clear, Restart, Lock) run in place: the helper waits for them and
  // Settings stays open, so "Restarted" means done. The rest open an app.
  const info = meta(id);
  if (info.verb && !info.danger) request(["run", id], true);
  else request(["open", id]);
 }
 function requestKey(args) { return args[0] === "open" || args[0] === "run" ? args[0] + " " + args[1] : args[0] }
 function showToast(text) {
  toastText = text; toast.dismissed = false; toastTimer.restart();
 }
 function isLeaving(args, stay) { return !stay && (args[0] === "open" || args[0] === "backgrounds" || args[0] === "logout") }
 function request(args, stay) {
  if (testMode) return;
  if (bridge.running) {
   if (leaving) return;
   // A second click on the in-place action that is running now (before its spinner shows) is dropped.
   if (args[0] === "run" && requestKind === "run" && requestAction === args[1]) return;
   // One queued request per setting (the latest wins); different settings all run, in order.
   const key = requestKey(args);
   queue = queue.filter(entry => requestKey(entry.args) !== key).concat([{args: args, stay: !!stay}]);
   return;
  }
  message = ""; failed = false; replied = false;
  requestKind = args[0];
  requestAction = args[0] === "run" || (args[0] === "open" && stay) ? args[1] : "";
  leaving = isLeaving(args, stay);
  if (requestKind === "status") catalogError = "";
  if (leaving) win.hide();
  serial++;
  bridge.command = ["/usr/bin/python3", "-I", "/home/xhr1s/.local/lib/goose-settings/backend.py"].concat(args);
  bridge.running = true;
 }
 // Runs once the helper's last request is settled: queued changes first (anything
 // that closes Settings last), then a display refresh.
 function drain() {
  if (bridge.running) return;
  if (queue.length) {
   let index = queue.findIndex(entry => !isLeaving(entry.args, entry.stay));
   if (index < 0) index = 0;
   const next = queue[index];
   queue = queue.filter((entry, i) => i !== index);
   request(next.args, next.stay);
   return;
  }
  if (displayRefreshNeeded && page === 2) { displayRefreshNeeded = false; request(["display-status"]); }
 }
 function fail(text) {
  failed = true; failedKind = requestKind; message = text;
  if (requestKind === "status") catalogError = text;
  else showToast(text);
  if (leaving) { leaving = false; win.show(); win.requestActivate(); }
 }
 function accept(value) {
  replied=true;
  if (!value.ok) { fail(value.error || "Settings couldn’t complete this action."); return; }
  failed=false;
  if(leaving){Qt.quit();return;}
  if (requestKind === "status") catalogError = "";
  if (requestAction) { doneAction = requestAction; doneTimer.restart(); if (requestAction === "Restart audio") hardware.refreshSoon(); }
  if (value.groups && JSON.stringify(value.groups)!==JSON.stringify(groups)) groups=value.groups;
  if (value.dock) dockMode=value.dock;
  if (Object.prototype.hasOwnProperty.call(value,"displays")) displays=value.displays;
  if (Object.prototype.hasOwnProperty.call(value,"display_pending")) displayPending=value.display_pending;
  if (requestKind.indexOf("display-")===0 || Object.prototype.hasOwnProperty.call(value,"displays")) displayPage.accept(value,requestKind);
  if (value.message) message=value.message;
 }
 // Scroll a row of the current page into view (a third of the way down) and flash it.
 function reveal(anchor) {
  if (!anchor) return;
  flash.anchor = anchor;
  revealTimer.restart();
 }
 function findNamed(item, name) {
  if (!item || !item.visible) return null;
  if (item.objectName === name) return item;
  for (let i = 0; i < item.children.length; i++) {
   const found = findNamed(item.children[i], name);
   if (found) return found;
  }
  return null;
 }
 // Keyboard focus never hides below the fold.
 function revealFocus() {
  const item = win.activeFocusItem, flick = scroll.contentItem, content = flick ? flick.contentItem : null;
  if (!item || !content || (item.focusReason !== undefined && ![Qt.TabFocusReason, Qt.BacktabFocusReason].includes(item.focusReason))) return;
  let parent = item.parent;
  while (parent && parent !== content) parent = parent.parent;
  if (!parent) return;
  const top = item.mapToItem(content, 0, 0).y, margin = Theme.s4;
  if (top < flick.contentY + margin) flick.contentY = Math.max(0, top - margin);
  else if (top + item.height > flick.contentY + flick.height - margin)
   flick.contentY = Math.min(Math.max(0, flick.contentHeight - flick.height), top + item.height - flick.height + margin);
 }
 Component.onCompleted: request(["status"])
 onActiveFocusItemChanged: revealFocus()

 onClosing: Qt.quit()
 IpcHandler {
  target: "settings"
  function showHardware(): void { win.go(1);win.show();win.requestActivate(); }
  function hardwareStatus(): string { return JSON.stringify({audio:hardware.hardwareState.audio!==null,brightness:hardware.brightness,profile:hardware.profile,busy:hardware.busy,error:hardware.error}); }
  function status(): string { return JSON.stringify({groups:win.groups.length,dock:win.dockMode,busy:win.busy,failed:win.failed,visible:win.visible}); }
 }
 Process {
  id: bridge
  stdout: StdioCollector { onStreamFinished: { try { win.accept(JSON.parse(text)); } catch(e) { win.replied=true;win.fail("The settings helper sent an unreadable reply."); } } }
  onExited: (code,status) => { const mine=win.serial; Qt.callLater(()=>{if(mine===win.serial&&!win.replied)win.fail(win.requestKind==="status"?"The settings helper didn’t answer.":"Settings couldn’t complete this action.");win.drain();}); }
 }
 FileView {
  path: win.testMode ? "" : "/home/xhr1s/.config/xhr1s-desktop/dock.json"; watchChanges: !win.testMode; printErrors: false
  onFileChanged: reload()
  onLoaded: { try { const mode=JSON.parse(text()).mode; if (["smart","always"].includes(mode)) win.dockMode=mode; } catch(e) {} }
 }
 // GoOSe's character, from its voice profile (Settings only reads it).
 FileView {
  path: win.testMode ? "" : "/home/xhr1s/.config/xhr1s-desktop/goose-voice.json"; watchChanges: !win.testMode; printErrors: false
  onFileChanged: reload()
  onLoaded: { try { const value=JSON.parse(text()); if (value && typeof value === "object") win.voiceProfile=value; } catch(e) {} }
 }
 // Skeletons only when the catalog is slow, so a quick start never flashes them.
 Timer { interval: 300; running: win.catalogLoading && !win.testMode; onTriggered: win.slowLoad = true }
 Timer { id: doneTimer; interval: 2000; onTriggered: win.doneAction = "" }
 // The opening size follows the interface size until it settles (it loads from a file).
 Timer { interval: 1500; running: win.visible && !win.sized; onTriggered: { win.width = win.width; win.height = win.height; win.scaleSeen = GooseMetrics.scale; win.sized = true; } }
 Connections {
  target: GooseMetrics
  function onScaleChanged() { win.rescaled() }
 }
 // After a page change and layout, scroll to the result's row and flash it.
 Timer {
  id: revealTimer
  interval: 50
  onTriggered: {
   const target = win.findNamed(pageColumn, flash.anchor);
   if (!target) return;
   const flick = scroll.contentItem, content = flick.contentItem;
   const top = target.mapToItem(content, 0, 0).y;
   flick.contentY = Math.max(0, Math.min(Math.max(0, flick.contentHeight - flick.height), Math.round(top - flick.height / 3)));
   flash.show(target);
  }
 }

 // ---- Pieces of the pages

 // A backend action: opens another app (the whole row, with an external-link
 // mark) or runs in place (a verb button that shows its progress and result).
 // Shortcut chips when there is room.
 component ActionRow: GooseRow {
  id: actionRow
  property var entry: ({})
  readonly property var info: win.meta(entry.id)
  readonly property bool opens: !info.verb
  readonly property bool done: win.doneAction === entry.id
  objectName: "action-" + (entry.id || "")
  title: entry.id ? win.actionTitle(entry) : ""
  subtitle: entry.detail || ""
  subtitleLines: 3
  iconName: info.icon || "app-window"
  clickable: opens
  external: opens
  onClicked: if (opens) win.run(entry.id)
  trailing: [
   GooseKbd {
    visible: !!actionRow.info.keys && !win.compact
    text: actionRow.info.keys || ""
    size: "sm"
   },
   GooseButton {
    visible: !actionRow.opens
    size: "sm"
    text: actionRow.done ? (actionRow.info.doneVerb || actionRow.info.verb || "") : actionRow.info.verb || ""
    iconName: actionRow.done ? "check" : ""
    variant: actionRow.info.danger ? "danger" : "secondary"
    busy: (win.busy && win.requestAction === actionRow.entry.id)
          || win.queue.some(queued => queued.args[0] === "run" && queued.args[1] === actionRow.entry.id)
    Accessible.name: actionRow.entry.title || text
    Accessible.description: actionRow.done ? "Done" : ""
    onClicked: win.run(actionRow.entry.id)
   }
  ]
 }
 Component {
  id: placedActionRow
  ActionRow {
   required property var modelData
   entry: modelData
  }
 }
 // A miniature of the GoOSe desktop in Ember: a window, the talk indicator and the dock.
 component DesktopPreview: Rectangle {
  id: preview
  readonly property real u: width / GooseMetrics.px(176)
  function s(n) { return Math.round(GooseMetrics.px(n) * u) }
  radius: Theme.radiusMd
  color: Theme.bg
  border.width: Theme.hairline
  border.color: Theme.lineStrong
  clip: true
  Accessible.role: Accessible.Graphic
  Accessible.name: "Preview of the Ember desktop"

  // Warm light on the wallpaper, falling from the top right.
  Shape {
   anchors.fill: parent
   ShapePath {
    strokeWidth: -1
    fillGradient: RadialGradient {
     centerX: preview.width * 0.88
     centerY: preview.height * 0.04
     centerRadius: preview.width * 0.72
     focalX: centerX
     focalY: centerY
     GradientStop { position: 0; color: Theme.alpha(Theme.accent, 0.17) }
     GradientStop { position: 0.45; color: Theme.alpha(Theme.accent, 0.06) }
     GradientStop { position: 1; color: Theme.alpha(Theme.accent, 0) }
    }
    startX: 0; startY: 0
    PathLine { x: preview.width; y: 0 }
    PathLine { x: preview.width; y: preview.height }
    PathLine { x: 0; y: preview.height }
    PathLine { x: 0; y: 0 }
   }
  }
  // A Settings-like window: sidebar with the current page marked, a page of rows.
  Rectangle {
   id: miniWindow
   x: preview.s(14)
   y: preview.s(14)
   width: preview.s(104)
   height: preview.s(64)
   radius: preview.s(5)
   color: Theme.surface
   border.width: Theme.hairline
   border.color: Theme.lineStrong
   Rectangle {
    x: Theme.hairline
    y: Theme.hairline
    width: preview.s(30)
    height: parent.height - 2 * Theme.hairline
    topLeftRadius: parent.radius - Theme.hairline
    bottomLeftRadius: parent.radius - Theme.hairline
    color: Theme.raised
    Column {
     x: preview.s(5)
     y: preview.s(8)
     spacing: preview.s(5)
     Repeater {
      model: 4
      Rectangle {
       required property int index
       width: preview.s(index === 1 ? 18 : 14)
       height: preview.s(3)
       radius: height / 2
       color: index === 1 ? Theme.textMuted : Theme.pressTint
       Rectangle {
        visible: parent.index === 1
        x: -preview.s(4)
        width: preview.s(2)
        height: parent.height
        radius: width / 2
        color: Theme.accent
       }
      }
     }
    }
   }
   Column {
    x: preview.s(38)
    y: preview.s(9)
    spacing: preview.s(5)
    Rectangle { width: preview.s(34); height: preview.s(4); radius: height / 2; color: Theme.textMuted }
    Rectangle {
     width: preview.s(56)
     height: preview.s(34)
     radius: preview.s(3)
     color: Theme.raised
     Column {
      x: preview.s(5)
      y: preview.s(6)
      spacing: preview.s(5)
      Repeater {
       model: 3
       Rectangle {
        required property int index
        width: preview.s(index === 0 ? 30 : index === 1 ? 38 : 24)
        height: preview.s(3)
        radius: height / 2
        color: Theme.pressTint
       }
      }
     }
     Rectangle {
      x: parent.width - width - preview.s(5)
      y: preview.s(5)
      width: preview.s(9)
      height: preview.s(5)
      radius: height / 2
      color: Theme.accent
     }
    }
   }
  }
  // The talk indicator: an Ember orb over its capsule.
  Item {
   x: preview.s(124)
   y: preview.s(50)
   width: preview.s(44)
   height: preview.s(18)
   Rectangle {
    x: preview.s(8)
    y: preview.s(3)
    width: parent.width - preview.s(8)
    height: preview.s(12)
    radius: height / 2
    color: Theme.overlay
    border.width: Theme.hairline
    border.color: Theme.line
    Rectangle { x: preview.s(13); y: preview.s(4); width: preview.s(16); height: preview.s(2); radius: height / 2; color: Theme.textMuted }
    Rectangle { x: preview.s(13); y: preview.s(7); width: preview.s(10); height: preview.s(1.5); radius: height / 2; color: Theme.pressTint }
   }
   Rectangle {
    width: preview.s(18)
    height: width
    radius: width / 2
    color: Theme.accentSoft
    Rectangle {
     anchors.centerIn: parent
     width: preview.s(12)
     height: width
     radius: width / 2
     gradient: Gradient {
      GradientStop { position: 0; color: Theme.accentText }
      GradientStop { position: 1; color: Theme.accentPressed }
     }
    }
   }
  }
  // The dock: three islands along the bottom edge.
  Row {
   anchors.horizontalCenter: parent.horizontalCenter
   y: parent.height - height - preview.s(8)
   spacing: preview.s(4)
   Rectangle {
    width: preview.s(18)
    height: preview.s(12)
    radius: height / 2
    color: Theme.overlay
    border.width: Theme.hairline
    border.color: Theme.line
    Rectangle { anchors.centerIn: parent; width: preview.s(5); height: width; radius: width / 2; color: Theme.accentText }
   }
   Rectangle {
    width: preview.s(58)
    height: preview.s(12)
    radius: height / 2
    color: Theme.overlay
    border.width: Theme.hairline
    border.color: Theme.line
    Row {
     anchors.centerIn: parent
     spacing: preview.s(5)
     Repeater {
      model: 5
      Rectangle {
       required property int index
       width: preview.s(5)
       height: width
       radius: preview.s(1.5)
       color: index === 1 ? Theme.text : Theme.textSubtle
       Rectangle {
        visible: parent.index === 1
        anchors.horizontalCenter: parent.horizontalCenter
        y: parent.height + preview.s(1.5)
        width: preview.s(3)
        height: preview.s(1)
        radius: height / 2
        color: Theme.accent
       }
      }
     }
    }
   }
   Rectangle {
    width: preview.s(24)
    height: preview.s(12)
    radius: height / 2
    color: Theme.overlay
    border.width: Theme.hairline
    border.color: Theme.line
    Rectangle { anchors.centerIn: parent; width: preview.s(12); height: preview.s(2); radius: height / 2; color: Theme.textMuted }
   }
  }
 }
 // The theme, at the top of Appearance: the preview (which shows the palette) and its name.
 component ThemeHero: Item {
  id: hero
  // The rows' text edge in this group (16 + a 28 px tile + 12), where their separators start.
  readonly property real rowTextStart: Theme.s4 + Theme.controlSm + Theme.s3
  implicitWidth: heroGrid.implicitWidth + 2 * Theme.s4
  implicitHeight: heroGrid.implicitHeight + 2 * Theme.s4
  GridLayout {
   id: heroGrid
   x: Theme.s4
   y: Theme.s4
   width: parent.width - 2 * Theme.s4
   columns: win.compact ? 1 : 2
   columnSpacing: Theme.s5
   rowSpacing: Theme.s4
   DesktopPreview {
    Layout.preferredWidth: win.compact ? Math.min(heroGrid.width, GooseMetrics.px(200)) : GooseMetrics.px(176)
    Layout.preferredHeight: Math.round(Layout.preferredWidth * 0.625)
   }
   ColumnLayout {
    Layout.fillWidth: true
    Layout.alignment: Qt.AlignVCenter
    spacing: Theme.s1
    Text {
     Layout.fillWidth: true
     text: "Ember"
     textFormat: Text.PlainText
     elide: Text.ElideRight
     color: Theme.text
     font.family: Theme.font
     font.pixelSize: Theme.fontBody
     font.weight: Theme.weightMedium
    }
    Text {
     Layout.fillWidth: true
     text: "Graphite surfaces, warm type and one Ember accent"
     textFormat: Text.PlainText
     wrapMode: Text.Wrap
     color: Theme.textMuted
     font.family: Theme.font
     font.pixelSize: Theme.fontSmall
    }
   }
  }
  // The edge to the rows below, from the rows' text edge like their own separators.
  Rectangle {
   x: hero.rowTextStart
   y: parent.height - height
   width: parent.width - x
   height: Theme.hairline
   color: Theme.line
  }
 }

 Rectangle {
  id: canvas; anchors.fill: parent; color: Theme.bg
  readonly property bool overlayBusy: Overlay.overlay ? Overlay.overlay.visibleChildren.length > 0 : false
  // Type to search: a printable key that no control takes starts a search.
  focus: true
  Keys.onPressed: event => {
   if (event.text.length === 1 && event.text > " " && !searchField.activeFocus
       && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) {
    searchField.forceActiveFocus(Qt.ShortcutFocusReason);
    searchField.insert(searchField.cursorPosition, event.text);
    event.accepted = true;
   }
  }

  // ---- Sidebar
  Rectangle {
   id: sidebar
   width: win.rail ? Theme.controlMd + 2 * Theme.s2 : GooseMetrics.px(232)
   height: parent.height
   color: Theme.surface

   ColumnLayout {
    anchors.fill: parent
    anchors.margins: win.rail ? Theme.s2 : Theme.s3
    spacing: Theme.space(0.5)

    // The goose mark and "Settings", on the navigation's icon and label lines.
    Item {
     id: brand
     readonly property real navIconCenter: Theme.s3 - GooseMetrics.px(2) + Theme.iconSm / 2
     readonly property real navLabelX: Theme.s3 - GooseMetrics.px(2) + Theme.iconSm + Theme.s2 + Theme.space(0.5)
     Layout.fillWidth: true
     Layout.preferredHeight: Theme.controlMd
     Layout.bottomMargin: Theme.s2
     GooseIcon {
      x: win.rail ? Math.round((parent.width - width) / 2) : Math.round(brand.navIconCenter - width / 2)
      anchors.verticalCenter: parent.verticalCenter
      name: "goose"
      size: Theme.iconMd
      stroke: Theme.iconStroke
      color: Theme.text
     }
     Text {
      visible: !win.rail
      x: brand.navLabelX
      width: parent.width - x
      anchors.verticalCenter: parent.verticalCenter
      text: "Settings"
      textFormat: Text.PlainText
      elide: Text.ElideRight
      color: Theme.text
      font.family: Theme.font
      font.pixelSize: Theme.fontHeading
      font.weight: Theme.weightSemibold
      font.letterSpacing: Theme.trackingTight
     }
    }
    // The search field sits here when wide and above the page in the rail.
    Item {
     id: sideSearchSlot
     visible: !win.rail
     Layout.fillWidth: true
     Layout.preferredHeight: Theme.controlMd
     Layout.bottomMargin: Theme.s3
    }
    // One item per page. Items stay put while the catalog loads (looked up by
    // index); a search hides the pages without matches, or dims them all when
    // nothing matches.
    Repeater {
     model: win.pages.length
     delegate: GooseNavItem {
      required property int index
      readonly property var group: win.pages[index] || ({title: ""})
      readonly property bool matches: win.resultCounts[index] !== undefined
      visible: !win.searching || win.resultTotal === 0 || matches
      opacity: win.searching && win.resultTotal === 0 ? Theme.disabledOpacity : 1
      Layout.fillWidth: true
      // In the rail the label becomes the item's tooltip.
      compact: win.rail
      iconName: win.pageIcon(group.title)
      text: group.title
      selected: !win.searching && win.page === index
      badge: win.searching && matches ? String(win.resultCounts[index]) : ""
      onClicked: win.go(index)
     }
    }
    Item { Layout.fillHeight: true }
    RowLayout {
     visible: !win.rail
     Layout.leftMargin: Theme.s3 - GooseMetrics.px(2)
     spacing: Theme.s2
     Text {
      text: "Open with"
      textFormat: Text.PlainText
      color: Theme.textSubtle
      font.family: Theme.font
      font.pixelSize: Theme.fontCaption
     }
     GooseKbd { text: "Super+,"; size: "sm" }
    }
   }
  }

  // ---- Page
  Item {
   id: contentArea
   x: sidebar.width
   width: parent.width - x
   height: parent.height

   Item {
    id: topSearchSlot
    visible: win.rail
    x: win.contentPad
    y: Theme.s2
    width: parent.width - 2 * win.contentPad
    height: Theme.controlMd
   }

   GooseSearchField {
    id: searchField
    parent: win.rail ? topSearchSlot : sideSearchSlot
    anchors.fill: parent
    placeholderText: "Search settings"
    Accessible.name: "Search settings"
    onTextChanged: win.query = text
    onAccepted: if (win.results.length) win.activateResult(win.results[0].items[0])
   }

   ScrollView {
    id: scroll
    anchors.fill: parent
    anchors.topMargin: win.rail ? topSearchSlot.y + topSearchSlot.height : 0
    contentWidth: availableWidth
    ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
    ScrollBar.vertical: GooseScrollBar {
     parent: scroll
     x: scroll.width - width
     y: scroll.topPadding
     height: scroll.availableHeight
    }

    Item {
     id: pageContent
     width: scroll.availableWidth
     // Room for the toast while it shows, so it never covers the last row.
     implicitHeight: pageColumn.y + pageColumn.implicitHeight + Theme.s10
                     + (toast.wanted ? toast.height + toast.anchors.bottomMargin : 0)

     ColumnLayout {
      id: pageColumn
      x: Math.round((parent.width - width) / 2)
      y: win.rail ? Theme.s5 : Theme.s8
      width: win.contentWidth
      spacing: Theme.s6
      transform: Translate { id: pageShift }

      GooseSectionHeader {
       Layout.fillWidth: true
       style: "page"
       title: win.searching ? "Search" : win.current.title
       description: win.searching
                    ? (win.resultTotal ? win.resultTotal + (win.resultTotal === 1 ? " result" : " results") + " for “" + win.query.trim() + "”" : "")
                    : win.current.description || ""
      }

      // ---- Search results
      Repeater {
       model: win.searching ? win.results : []
       delegate: GooseRowGroup {
        id: resultGroup
        required property var modelData
        Layout.fillWidth: true
        title: modelData.title
        Repeater {
         model: resultGroup.modelData.items
         delegate: GooseRow {
          required property var modelData
          iconName: modelData.icon
          title: modelData.title
          subtitle: modelData.subtitle
          subtitleLines: 1
          clickable: true
          external: modelData.kind === "open"
          onClicked: win.activateResult(modelData)
         }
        }
       }
      }
      GooseEmptyState {
       visible: win.searching && win.results.length === 0
       Layout.fillWidth: true
       iconName: "search"
       title: "No matching settings"
       body: "Try a broader word, like sound, display or voice."
       actionText: "Clear search"
       onActionTriggered: searchField.clearSearch()
      }

      // ---- Desktop
      ColumnLayout {
       visible: !win.searching && win.pageTitle === "Desktop"
       Layout.fillWidth: true
       spacing: Theme.s6

       GooseRowGroup {
        Layout.fillWidth: true
        title: "Appearance"
        ThemeHero { objectName: "setting-theme"; width: parent.width }
        GooseRow {
         objectName: "setting-interface-size"
         first: false
         separator: false
         iconName: "zoom-in"
         title: "Interface size"
         subtitle: "Scales text, icons and controls"
         subtitleLines: 3
         trailing: DeviceChoice {
          Layout.preferredWidth: win.controlWidth
          segmented: !win.compact
          devices: win.scaleChoices
          selectedId: win.scaleId
          Accessible.name: "Interface size"
          onChosen: id => win.request(["ui-scale", id])
         }
        }
        GooseRow {
         objectName: "setting-animations"
         first: false
         iconName: "sparkles"
         title: "Animations"
         subtitle: ({subtle: "Quick, calm transitions", reduced: "Shorter transitions, no looping effects",
                     off: "Changes happen instantly"})[motionChoice.shownId] || ""
         subtitleLines: 3
         trailing: DeviceChoice {
          id: motionChoice
          Layout.preferredWidth: win.controlWidth
          segmented: !win.compact
          devices: [{id: "subtle", label: "Subtle"}, {id: "reduced", label: "Reduced"}, {id: "off", label: "Off"}]
          selectedId: Theme.motionMode
          Accessible.name: "Animations"
          onChosen: id => win.request(["motion", id])
         }
        }
       }

       // Each workspace's wallpaper; a row opens Backgrounds on that workspace.
       BackgroundsGroup {
        objectName: "setting-backgrounds"
        Layout.fillWidth: true
        testing: win.testMode
        onOpen: args => win.request(["backgrounds"].concat(args))
       }

       GooseRowGroup {
        Layout.fillWidth: true
        title: "Dock"
        description: "Fullscreen games always keep the dock hidden."
        GooseRow {
         objectName: "setting-dock"
         iconName: dockChoice.shownId === "always" ? "eye" : "eye-off"
         title: "Visibility"
         subtitle: dockChoice.shownId === "always" ? "Reserves space below maximized windows"
                                                   : "Hides until the pointer reaches the bottom"
         subtitleLines: 3
         trailing: DeviceChoice {
          id: dockChoice
          Layout.preferredWidth: win.controlWidth
          segmented: !win.compact
          enabled: win.dockMode !== ""
          devices: [{id: "smart", label: "Smart hide"}, {id: "always", label: "Always visible"}]
          selectedId: win.dockMode
          Accessible.name: "Dock visibility"
          onChosen: id => win.request(["dock", id])
         }
        }
       }
      }

      // ---- Hardware, Displays, Capture & voice
      HardwarePage { id:hardware;visible:!win.searching&&win.page===1;Layout.fillWidth:true;active:win.page===1&&!win.searching&&win.active&&win.visible;testing:win.testMode;controlWidth:win.controlWidth;compact:win.compact;placed:win.hardwarePlaced;actionRow:placedActionRow }
      DisplayPage { id:displayPage;visible:!win.searching&&win.page===2;Layout.fillWidth:true;active:win.page===2&&!win.searching&&win.visible;testing:win.testMode;displays:win.displays;pending:win.displayPending;busy:win.busy;controlWidth:win.controlWidth;compact:win.compact;onRequest:args=>win.request(args);onRefreshNeeded:{win.displayRefreshNeeded=true;if(!win.busy){win.displayRefreshNeeded=false;win.request(["display-status"]);}} }
      SpeechPage { id:speech;visible:!win.searching&&win.page===3;Layout.fillWidth:true;active:win.page===3&&!win.searching&&win.active&&win.visible;testing:win.testMode;controlWidth:win.controlWidth;compact:win.compact }

      // ---- Launcher: which apps Super+D and Super+Space list (a failed change shows as a toast)
      AppsPage {
       id: appsPage
       visible: !win.searching && win.pageTitle === "Launcher"
       Layout.fillWidth: true
       active: win.pageTitle === "Launcher" && !win.searching && win.active && win.visible
       testing: win.testMode
       onProblem: text => win.showToast(text)
      }

      // ---- Agent
      ColumnLayout {
       visible: !win.searching && win.pageTitle === "Agent"
       Layout.fillWidth: true
       spacing: Theme.s6

       // GoOSe and the character it speaks as.
       GooseCard {
        objectName: "setting-character"
        Layout.fillWidth: true
        padding: Theme.s4
        GridLayout {
         Layout.fillWidth: true
         columns: win.compact ? 2 : 3
         columnSpacing: Theme.s4
         rowSpacing: Theme.s4
         // It breathes while Settings is the active window, a still portrait otherwise.
         GooseAvatar {
          Layout.alignment: Qt.AlignVCenter
          characterId: win.character.id
          size: GooseMetrics.px(56)
          live: win.active
         }
         ColumnLayout {
          Layout.fillWidth: true
          Layout.alignment: Qt.AlignVCenter
          spacing: Theme.s1
          GooseWordmark {
           font.pixelSize: Theme.fontHeading
           font.weight: Theme.weightSemibold
          }
          Text {
           Layout.fillWidth: true
           // "Speaking as GLaDOS, the overseer · Playful roleplay"
           text: "Speaking as " + win.character.name + ", " + win.character.title.charAt(0).toLowerCase()
                 + win.character.title.slice(1) + (win.roleplay ? " · " + win.roleplay.label + " roleplay" : "")
           textFormat: Text.PlainText
           wrapMode: Text.Wrap
           color: Theme.textMuted
           font.family: Theme.font
           font.pixelSize: Theme.fontSmall
          }
          Text {
           Layout.fillWidth: true
           text: win.character.tagline
           textFormat: Text.PlainText
           wrapMode: Text.Wrap
           color: Theme.textSubtle
           font.family: Theme.font
           font.pixelSize: Theme.fontSmall
          }
         }
         RowLayout {
          Layout.columnSpan: win.compact ? 2 : 1
          Layout.alignment: Qt.AlignVCenter | (win.compact ? Qt.AlignLeft : Qt.AlignRight)
          spacing: Theme.s2
          // Opens GoOSe's character picker, once the catalog offers it.
          GooseButton {
           visible: win.findAction("Character") !== null
           text: "Change character"
           onClicked: win.run("Character")
          }
          GooseButton {
           visible: win.findAction("Agent workspace") !== null
           text: "Open GoOSe"
           variant: "primary"
           onClicked: win.run("Agent workspace")
          }
         }
        }
       }

       GooseRowGroup {
        Layout.fillWidth: true
        title: "Shortcuts"
        description: "They work from any app."
        GooseRow {
         iconName: "message-square"
         title: "Show or hide GoOSe"
         trailing: GooseKbd { text: "Super+A"; size: "sm" }
        }
        GooseRow {
         objectName: "setting-ask-by-voice"
         iconName: "mic"
         title: "Ask by voice"
         subtitle: "Speak a question and GoOSe answers aloud"
         trailing: GooseKbd { text: "Super+Shift+A"; size: "sm" }
        }
        GooseRow {
         objectName: "setting-live-talk"
         iconName: "audio-lines"
         title: "Live talk"
         subtitle: "Talk back and forth until you turn it off"
         trailing: GooseKbd { text: "Super+Ctrl+A"; size: "sm" }
        }
       }
      }

      // ---- The page's actions from the catalog, by section
      Repeater {
       model: win.searching ? [] : win.pageSections
       delegate: GooseRowGroup {
        id: section
        required property var modelData
        Layout.fillWidth: true
        title: modelData.title
        Repeater {
         model: section.modelData.actions
         delegate: ActionRow {
          required property var modelData
          entry: modelData
         }
        }
       }
      }

      // ---- The catalog is slow or failed (the page's own controls still work)
      GooseRowGroup {
       visible: !win.searching && win.catalogLoading && win.slowLoad && win.pageTitle !== "Displays"
       Layout.fillWidth: true
       Repeater {
        model: 3
        delegate: SkeletonRow {
         required property int index
         line: index
        }
       }
      }
      // The danger banner every surface uses, where the page's catalog rows would be.
      GooseNotice {
       objectName: "catalogError"
       visible: !win.searching && win.catalogFailed && win.pageTitle !== "Displays"
       Layout.fillWidth: true
       tone: "danger"
       heading: "Can’t load these settings"
       text: win.catalogError
       maximumLines: 3
       actions: GooseButton {
        objectName: "catalogRetry"
        size: "sm"
        text: "Try again"
        iconName: "refresh-cw"
        busy: win.busy && win.requestKind === "status"
        onClicked: win.request(["status"])
       }
      }
     }

     // A search result's row, flashed once it is in view: an accentSoft wash that
     // fades, or (motion off) an accentLine outline for a moment.
     Rectangle {
      id: flash
      property string anchor: ""
      property Item target: null
      // Corners follow the target's place in its group: round only on the group's own corners.
      readonly property var corners: {
       if (!target) return [Theme.radiusLg, Theme.radiusLg];
       if (target.isGooseRow === true) return [target.first ? target.groupRadius : 0, target.last ? target.groupRadius : 0];
       if (typeof target.cornerRadius === "number") return [target.cornerRadius, target.cornerRadius];   // a kit control (the apps filter)
       const column = target.parent;
       if (!column || column.gooseGroupRadius === undefined) return [Theme.radiusLg, Theme.radiusLg];
       const shown = [];
       for (let i = 0; i < column.visibleChildren.length; i++)
        if (column.visibleChildren[i].height > 0) shown.push(column.visibleChildren[i]);
       return [shown[0] === target ? column.gooseGroupRadius : 0, shown[shown.length - 1] === target ? column.gooseGroupRadius : 0];
      }
      readonly property real topRadius: corners[0]
      readonly property real bottomRadius: corners[1]
      function show(item) {
       flashAnimation.stop();
       target = item;
       parent = item;
       opacity = 1;
       visible = true;
       if (Theme.motion) flashAnimation.restart(); else flashHold.restart();
      }
      // Back home when done, so a row that search or a new catalog replaces never takes it along.
      function done() {
       visible = false;
       target = null;
       parent = pageContent;
      }
      visible: false
      anchors.fill: parent
      z: 10
      topLeftRadius: topRadius
      topRightRadius: topRadius
      bottomLeftRadius: bottomRadius
      bottomRightRadius: bottomRadius
      color: Theme.motion ? Theme.accentSoft : Theme.clear
      border.width: Theme.motion ? 0 : GooseMetrics.px(2)
      border.color: Theme.accentLine
      SequentialAnimation {
       id: flashAnimation
       PauseAnimation { duration: 2 * Theme.durEmphasis }
       NumberAnimation { target: flash; property: "opacity"; to: 0; duration: Theme.durEmphasis; easing.type: Theme.easeStandard }
       ScriptAction { script: flash.done() }
      }
      Timer { id: flashHold; interval: 1600; onTriggered: flash.done() }
     }
    }
   }

   // A failed action: a toast at the bottom of the page. It leaves after a few
   // seconds (not while the pointer is on it), when dismissed, or for the next failure.
   Item {
    id: toast
    property bool dismissed: false
    readonly property bool wanted: win.toastText.length > 0 && !dismissed
    anchors.horizontalCenter: parent.horizontalCenter
    anchors.bottom: parent.bottom
    anchors.bottomMargin: Theme.s5
    width: Math.min(GooseMetrics.px(480), parent.width - 2 * Theme.s4)
    height: toastRow.implicitHeight + 2 * Theme.s3
    opacity: wanted ? 1 : 0
    visible: opacity > 0
    Behavior on opacity {
     enabled: Theme.motion
     NumberAnimation { duration: Theme.durBase; easing.type: Theme.easeStandard }
    }
    HoverHandler { id: toastHover }
    Timer {
     id: toastTimer
     interval: 6000
     running: toast.wanted && !toastHover.hovered && !win.testMode
     onTriggered: toast.dismissed = true
    }
    GooseShadow {
     anchors.fill: toastPanel
     radius: toastPanel.radius
     level: 2
    }
    Rectangle {
     id: toastPanel
     anchors.fill: parent
     radius: Theme.radiusLg
     color: Theme.overlay
     border.width: Theme.hairline
     border.color: Theme.line
    }
    RowLayout {
     id: toastRow
     anchors.fill: parent
     anchors.leftMargin: Theme.s4
     anchors.rightMargin: Theme.s2
     anchors.topMargin: Theme.s3
     anchors.bottomMargin: Theme.s3
     spacing: Theme.s3
     GooseIcon {
      Layout.alignment: Qt.AlignVCenter
      name: "circle-alert"
      size: Theme.iconSm
      stroke: Theme.iconStroke
      color: Theme.danger
     }
     Text {
      Layout.fillWidth: true
      Layout.alignment: Qt.AlignVCenter
      text: win.toastText
      textFormat: Text.PlainText
      wrapMode: Text.Wrap
      color: Theme.text
      font.family: Theme.font
      font.pixelSize: Theme.fontSmall
     }
     GooseIconButton {
      Layout.alignment: Qt.AlignVCenter
      size: "sm"
      iconName: "x"
      hint: "Dismiss"
      onClicked: toast.dismissed = true
     }
    }
   }
  }
 }

 ParallelAnimation {
  id: pageEnter
  NumberAnimation { target: pageColumn; property: "opacity"; from: 0; to: 1; duration: Theme.durSlow; easing.type: Theme.easeStandard }
  NumberAnimation { target: pageShift; property: "y"; from: Theme.space(1.5); to: 0; duration: Theme.durSlow; easing.type: Theme.easeStandard }
 }

 GooseDialog {
  id: logout
  title: "Log out?"
  iconName: "log-out"
  text: "Apps close and this session ends. Save your work first."
  acceptText: "Log out"
  tone: "destructive"
  onAccepted: win.request(["logout","confirmed"])
 }
 // Escape clears a search first, then closes Settings (open popups and dialogs take it themselves).
 Shortcut { sequence:"Escape";enabled:!logout.visible&&!canvas.overlayBusy;onActivated:{if(searchField.text.length>0)searchField.clearSearch();else win.close();} }
 Shortcut { sequences: [StandardKey.Find]; onActivated: { searchField.forceActiveFocus(Qt.ShortcutFocusReason); searchField.selectAll(); } }
 Timer { interval:600;running:win.capturePath.length>0;onTriggered:canvas.grabToImage(result=>{result.saveToFile(win.capturePath);Qt.quit();}) }
}
