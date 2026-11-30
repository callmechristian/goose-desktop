import "."
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell.Io
import "style"

// Settings > Launcher: which apps the launcher (Super+D) and the command menu
// (Super+Space) list. desktop-launcher-apps lists every app and hides one
// behind a user shadow entry, or shows it again; a hidden app stays installed.
// A switch shows its new state at once and follows the next list. Changes made
// while the helper is busy queue up (the latest per app), then the list is read
// again. Rows live in a ListModel that is updated in place, so a refresh never
// rebuilds them and keyboard focus stays on its row. A list that fails shows
// here with Try again; a change that fails goes to Settings' toast (problem).
ColumnLayout {
 id: page
 property bool active: false
 property bool testing: false
 property int version: 0
 property var apps: []
 property string message: ""
 property bool failed: false
 property bool replied: false
 property string operation: ""
 property string operationId: ""          // the app a running hide or unhide is for
 property string listError: ""            // why the last list failed; "" once one works
 property var queue: []                   // changes asked for while the helper was busy, one per app
 property bool relist: false              // a list asked for while the helper was busy
 property bool refreshing: false          // Refresh was clicked: its button spins until the list is in
 property bool slow: false                // the first list is taking a while: skeleton rows
 readonly property bool busy: bridge.running
 readonly property bool ready: version === 1
 readonly property string needle: filter.text.trim().toLowerCase()
 readonly property var visibleApps: apps.filter(app => matches(app.name, app.id, app.comment))
 readonly property int shownCount: apps.filter(app => !app.hidden).length
 signal testRequest(var args)
 signal problem(string text)              // a change that didn't apply, for Settings' toast
 signal changeFailed(string appId)        // that app's switch shows the confirmed state again
 spacing: Theme.s5

 function matches(name, ident, comment) {
  if (!needle.length) return true
  return [name, ident, comment].some(part => String(part || "").toLowerCase().indexOf(needle) >= 0)
 }
 // Descriptions read like the rest of Settings: no trailing period.
 function tidy(text) { return String(text || "").trim().replace(/([^.])\.$/, "$1") }
 function row(app) {
  return {ident: String(app.id), appName: String(app.name || app.id), appIcon: String(app.icon || ""),
          appComment: tidy(app.comment), appHidden: !!app.hidden, appLocked: !!app.protected}
 }
 // The same apps in the same order update their rows in place; anything else rebuilds them.
 function sync(next) {
  const same = next.length === appModel.count && next.every((app, i) => appModel.get(i).ident === String(app.id))
  if (!same) {
   appModel.clear()
   for (const app of next) appModel.append(row(app))
   return
  }
  for (let i = 0; i < next.length; i++) {
   const want = row(next[i]), have = appModel.get(i)
   for (const key in want)
    if (have[key] !== want[key]) appModel.setProperty(i, key, want[key])
  }
 }
 function request(args) {
  if (bridge.running && !testing) {
   if (args[0] === "list") relist = true
   else queue = queue.filter(queued => queued[1] !== args[1]).concat([args])
   return
  }
  if (args[0] !== "list") { message = ""; failed = false }
  operation = args[0]
  operationId = args[0] === "list" ? "" : String(args[1] || "")
  replied = false
  if (testing) { testRequest(args); return }
  bridge.command = ["/home/xhr1s/.local/bin/desktop-launcher-apps"].concat(args)
  bridge.running = true
 }
 function fail(text) {
  failed = true
  message = text
  if (operation === "list") { listError = text; refreshing = false; return }
  // The toast names the app and the change; the helper's reason follows.
  const app = apps.find(entry => entry.id === operationId)
  changeFailed(operationId)
  problem((operation === "hide" ? "Couldn’t hide " : "Couldn’t show ") + (app ? app.name : operationId) + ". " + text)
 }
 function accept(value) {
  replied = true
  if (!value || value.ok === false) {
   fail(value && value.error ? String(value.error)
        : operation === "list" ? "The app list didn’t load." : "That change didn’t apply.")
   return
  }
  if (Object.prototype.hasOwnProperty.call(value, "apps")) {
   version = Number(value.version) || 0
   if (!ready) { fail("The app list came back in a form Settings can’t read."); return }
   const next = Array.isArray(value.apps) ? value.apps.filter(app => app && typeof app.id === "string") : []
   if (JSON.stringify(next) !== JSON.stringify(apps)) { apps = next; sync(next) }
   listError = ""
   refreshing = false
   if (operation === "list") { failed = false; message = "" }
  }
  else if (value.message) message = String(value.message)
 }
 onActiveChanged: if (active) request(["list"])
 Component.onCompleted: if (active) request(["list"])

 Process {
  id: bridge
  stdout: StdioCollector {
   onStreamFinished: {
    let value = null
    try { value = JSON.parse(text) } catch (e) {}
    if (value && typeof value === "object") page.accept(value)
    else { page.replied = true; page.fail("The app list helper sent an unreadable reply.") }
   }
  }
  onExited: (code, status) => Qt.callLater(() => {
   if (!page.replied) page.fail(page.operation === "list" ? "The app list helper didn’t answer." : "That change didn’t apply.")
   if (page.queue.length) { const next = page.queue[0]; page.queue = page.queue.slice(1); page.request(next); return }
   if (page.operation !== "list" || page.relist) { page.relist = false; page.request(["list"]) }
  })
 }
 ListModel { id: appModel }
 // Skeletons only when the first list is slow, so a quick one never flashes them.
 Timer { interval: 300; running: page.active && !page.ready && page.listError.length === 0; onTriggered: page.slow = true }

 // Shown while the list loads and once it has apps; not over an error or an empty list.
 GooseSearchField {
  id: filter
  objectName: "appsFilter"
  visible: text.length > 0 || (page.ready ? page.apps.length > 0 : page.listError.length === 0)
  Layout.fillWidth: true
  placeholderText: "Filter apps"
  Accessible.name: "Filter apps"
 }

 GooseNotice {
  objectName: "appsError"
  visible: page.listError.length > 0
  tone: "danger"
  heading: page.ready ? "Can’t refresh your apps" : "Can’t load your apps"
  text: page.listError
  maximumLines: 3
  actions: GooseButton {
   objectName: "appsRetry"
   size: "sm"
   text: "Try again"
   iconName: "refresh-cw"
   busy: page.busy && page.operation === "list"
   onClicked: page.request(["list"])
  }
 }

 GooseRowGroup {
  visible: page.ready && page.visibleApps.length > 0
  Layout.fillWidth: true
  title: "Apps"
  description: "Switch an app off to hide it from Super+D and Super+Space. It stays installed."
  headerTrailing: [
   Text {
    text: page.shownCount + " of " + page.apps.length + " shown"
    textFormat: Text.PlainText
    color: Theme.textMuted
    font.family: Theme.font
    font.pixelSize: Theme.fontSmall
    font.features: { "tnum": 1 }
   },
   GooseIconButton {
    size: "sm"
    iconName: "refresh-cw"
    hint: "Refresh apps"
    busy: page.refreshing
    onClicked: {
     page.refreshing = !page.testing
     page.request(["list"])
    }
   }
  ]

  Repeater {
   model: appModel
   delegate: GooseRow {
    id: appRow
    required property string ident
    required property string appName
    required property string appIcon
    required property string appComment
    required property bool appHidden
    required property bool appLocked
    objectName: "app-" + ident
    visible: page.matches(appName, ident, appComment)
    iconName: appIcon || "app-window"
    title: appName
    subtitle: appComment
    subtitleLines: 1
    // Settings itself never hides, so there is always a way back here.
    value: appLocked ? "Always shown" : ""
    clickable: !appLocked && page.ready
    chevron: false
    Accessible.checkable: !appLocked
    Accessible.checked: appToggle.checked
    onClicked: appToggle.flip()
    trailing: Toggle {
     id: appToggle
     objectName: "appToggle-" + appRow.ident
     visible: !appRow.appLocked
     enabled: page.ready
     focusPolicy: Qt.NoFocus
     value: !appRow.appHidden
     Accessible.name: appRow.appName
     onRequested: on => page.request([on ? "unhide" : "hide", appRow.ident])
    }
    Connections {
     target: page
     function onChangeFailed(appId) { if (appId === appRow.ident) appToggle.pendingState = -1 }
    }
   }
  }
 }

 // The first list, when it is slow.
 GooseRowGroup {
  visible: !page.ready && page.listError.length === 0 && page.slow
  Layout.fillWidth: true
  title: "Apps"
  Repeater {
   model: 5
   delegate: SkeletonRow {
    required property int index
    line: index
    trailingWidth: GooseMetrics.px(36)
   }
  }
 }

 GooseEmptyState {
  visible: page.ready && page.apps.length === 0 && page.listError.length === 0
  Layout.fillWidth: true
  iconName: "app-window"
  title: "No apps found"
  body: "Apps with a desktop entry show up here once they’re installed."
  actionText: "Refresh"
  actionIconName: "refresh-cw"
  onActionTriggered: page.request(["list"])
 }
 GooseEmptyState {
  visible: page.ready && page.apps.length > 0 && page.visibleApps.length === 0
  Layout.fillWidth: true
  iconName: "search"
  title: "No matching apps"
  body: "Try another name, or clear the filter."
  actionText: "Clear filter"
  onActionTriggered: filter.clearSearch()
 }
}
