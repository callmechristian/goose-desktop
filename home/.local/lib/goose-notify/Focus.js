.pragma library

// The pure half of "a click on a notification brings its app forward": which of the shell's windows
// belongs to a notification, and what to do with it. No state, no QML, no Quickshell, no logging, so
// qmltestrunner checks it directly (tests/qml/tst_notify_focus.qml); notify.qml does the focusing.
//
// A window here is a Quickshell HyprlandToplevel (or any object shaped like one): `address`,
// `wayland.appId`, `workspace.name`, `activated` and `lastIpcObject` with `class`, `initialClass`,
// `mapped` and `hidden`.
//
// An app that is asked to open a conversation (Messenger's ui.open) calls set_focus on its own window,
// which Hyprland ignores without an xdg-activation token, and the click happened on the shell's layer
// surface, not on the app. So the shell moves the focus itself, the way the dock does.

var SPECIAL = "special:goose-minimized"   // where window-minimize.lua keeps a minimized window
var WATCH_MS = 5000                       // how long a click waits for the app's window to appear
var WATCH_STEP_MS = 250
var REFRESH_MS = 100                      // how long a refresh of the window details gets to land (shell.qml coalesces at 80)
var ADDRESS = /^(?:0x)?([0-9a-fA-F]{1,16})$/

// An app id or a desktop entry as it is compared: trimmed, lower case, no ".desktop".
function normalize(id) {
    var text = typeof id === "string" ? id.trim().toLowerCase() : ""
    if (text.length > ".desktop".length && text.slice(-8) === ".desktop")
        text = text.slice(0, -8)
    return text
}

// What a notification names its app by: the desktop-entry hint first, the app name as the fallback.
function target(desktopEntry, appName) {
    return {entry: normalize(desktopEntry), name: normalize(appName)}
}

// The ids a window answers to: the app id the compositor reports, the class and the class it started with.
function ids(window) {
    var ipc = window && window.lastIpcObject ? window.lastIpcObject : {}
    var wayland = window && window.wayland ? window.wayland : {}
    var out = []
    var all = [wayland.appId, ipc.class, ipc.initialClass]
    for (var i = 0; i < all.length; i++) {
        var id = normalize(all[i])
        if (id !== "" && out.indexOf(id) < 0)
            out.push(id)
    }
    return out
}

// 2 when the window is the notification's app by desktop entry, 1 by app name (an exact match, nothing
// looser), 0 when it is not.
function level(window, wanted) {
    var have = ids(window)
    if (wanted.entry !== "" && have.indexOf(wanted.entry) >= 0)
        return 2
    if (wanted.name !== "" && have.indexOf(wanted.name) >= 0)
        return 1
    return 0
}

// A window that can be brought forward: mapped and not hidden (a minimized one is both; it sits on the
// special workspace).
function usable(window) {
    var ipc = window && window.lastIpcObject ? window.lastIpcObject : {}
    return !!window && ipc.mapped !== false && ipc.hidden !== true
}

// A Messenger pop-out is mapped with the title "gaggle-popout:<person|chat>:<id>" (Messenger's popout.rs) and gets its friendly title
// a moment later. Hyprland keeps the first title as `initialTitle`, so it names the conversation exactly (two people can share a
// display name) whatever the title says later. Quickshell's toplevel shows it in `lastIpcObject.initialTitle`.
var POPOUT_TITLE = /^gaggle-popout:((?:person|chat):[1-9][0-9]*)$/
var CONVERSATION = /^gaggle:((?:person|chat):[1-9][0-9]*)$/

// "gaggle:person:12" (a notification's x-goose-conversation) -> "person:12"; "" for anything else, a bead's "person:12" included.
function conversationKey(conversation) {
    var match = CONVERSATION.exec(typeof conversation === "string" ? conversation : "")
    return match ? match[1] : ""
}

// The conversation key a pop-out window stands for ("person:12"), "" for any other window.
function popoutKey(window) {
    var ipc = window && window.lastIpcObject ? window.lastIpcObject : {}
    var match = POPOUT_TITLE.exec(typeof ipc.initialTitle === "string" ? ipc.initialTitle : "")
    return match ? match[1] : ""
}

// The window of the notification's app, or null: windows that match by desktop entry win over windows
// that match only by name; of those, the first listed. Quickshell lists toplevels in creation order and an
// app's main window comes before its secondary ones (Messenger's pop-out player has the same app id), so the
// first is the main window; recency would pick a player that has the focus.
//
// `key` ("person:12", optional) prefers that conversation's own pop-out when the app has one that can be brought forward. Without
// it, or without such a pop-out, a conversation pop-out is never the answer: the main window is, so a main window sitting in the
// tray is waited for rather than swapped for whichever pop-out is open.
function pick(windows, wanted, key) {
    if (!wanted || (wanted.entry === "" && wanted.name === ""))
        return null
    var best = null
    var bestLevel = 0
    var own = null
    var list = windows || []
    for (var i = 0; i < list.length; i++) {
        var window = list[i]
        if (!usable(window))
            continue
        var found = level(window, wanted)
        if (found === 0)
            continue
        var popout = popoutKey(window)
        if (popout !== "") {
            if (key && popout === key && own === null)
                own = window
            continue
        }
        if (best === null || found > bestLevel) {
            best = window
            bestLevel = found
        }
    }
    return own !== null ? own : best
}

function isMinimized(window) {
    return !!(window && window.workspace && window.workspace.name === SPECIAL)
}

// "restore" for a window window-minimize.lua put away (focusing it would show the hidden special
// workspace), "focus" for any other.
function action(window) {
    return isMinimized(window) ? "restore" : "focus"
}

// "0x5566e29ecc10" for "5566e29ecc10" or "0x5566E29ECC10", "" for anything else.
function hex(address) {
    var match = ADDRESS.exec(typeof address === "string" ? address.trim() : "")
    return match ? "0x" + match[1].toLowerCase() : ""
}

// The Lua that restores the window at `address` through window-minimize.lua (its global
// desktop_minimize), for Hyprland.dispatch: the same text the dock sends (Minimized.luaCall in
// ~/.config/quickshell/Minimized.js; tests/qml/tst_notify_focus.qml holds the two together). Hyprland
// runs a dispatch as `return hl.dispatch(<it>)`, so it hands back a dispatcher: the module's no_op, or
// one of its own while the module is not loaded. "" without an address.
function restoreCall(address) {
    var target = hex(address)
    if (target === "")
        return ""
    return '(function() local m = rawget(_G, "desktop_minimize"); '
        + 'if type(m) == "table" and type(m.dsp) == "function" then return m.dsp("restore", "' + target + '") end; '
        + 'return hl.dsp.no_op() end)()'
}

// The dispatch that focuses the window at `address` when it has no foreign-toplevel handle; "" without
// an address.
function focusCall(address, lua) {
    var target = hex(address)
    if (target === "")
        return ""
    return lua ? 'hl.dsp.focus({window="address:' + target + '"})' : "focuswindow address:" + target
}
