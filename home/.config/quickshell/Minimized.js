.pragma library

// Minimized windows as the shell sees them, with no Quickshell in it, so tests/qml/tst_minimized.qml
// runs it as it is. window-minimize.lua (Super+H) moves a minimized window to a hidden special
// workspace and keeps what it needs to bring it back in a tag on the window:
//   goose-minimized:<seq>:<home>:<monitor>:<x>:<y>:<w>:<h>:<fs>:<fsc>:<handler>:<pinned>
// The shell reads the order and the home workspace (w3, nNAME or x for unknown) and nothing else.
//
//   address   Quickshell and Hyprland's events write a window's address as bare hex, Lua and
//             hyprctl with 0x; compare them with sameAddress()
//   home      the workspace a minimized window belongs to, also before the shell has its tag
//   dock      the dock's windows: the workspace's own and the ones minimized from it; what a
//             button shows for them (summary) and what a click on one does (dockAction)
//   slot      the dock's minimized-windows slot: which windows it lists, newest first, how many
//             buttons it gets and which windows the "+N" button holds (minimizedSlot, splitSlot), keeping the
//             same split while its windows do not change (keepSplit), and the tooltips (minimizedHint,
//             overflowHint)
//   luaCall   what shell.qml dispatches to minimize or restore a window through the Lua module
//   switcher  an Alt+Tab tile: a minimized window carries its home workspace

var SPECIAL = "special:goose-minimized";
var TAG = /^goose-minimized:(\d+):(w\d+|n[A-Za-z0-9_.-]+|x):/;
var NAME = /^[A-Za-z0-9_.-]{1,64}$/;
var ADDRESS = /^(?:0x)?([0-9a-fA-F]{1,16})$/;

// ---- Addresses

// "5566e29ecc10" for "5566e29ecc10" or "0x5566E29ECC10"; "" for anything else.
function bare(address) {
    const match = ADDRESS.exec(typeof address === "string" ? address.trim() : "");
    return match ? match[1].toLowerCase() : "";
}
// The 0x form the Lua module and Hyprland's selectors take; "" without an address.
function hex(address) {
    const plain = bare(address);
    return plain ? "0x" + plain : "";
}
function sameAddress(a, b) {
    const plain = bare(a);
    return plain !== "" && plain === bare(b);
}

// ---- Home

function isMinimized(window) {
    return !!(window && window.workspace && window.workspace.name === SPECIAL);
}

// {seq, home} from the window's tag (home as written: "w3", "nNAME" or "x"), or null. Quickshell
// lists the tags as a QML sequence, not an Array.
function record(window) {
    const ipc = window ? window.lastIpcObject : null;
    const tags = ipc ? ipc.tags : null;
    if (!tags || typeof tags === "string" || typeof tags.length !== "number")
        return null;
    let found = null;
    for (let i = 0; i < tags.length; i++) {
        const match = typeof tags[i] === "string" ? TAG.exec(tags[i]) : null;
        if (match && (!found || Number(match[1]) > found.seq))
            found = {seq: Number(match[1]), home: match[2]};
    }
    return found;
}

// Where a minimized window goes back to: {id} for a numbered workspace, {name} for a named one
// (Show Desktop's), neither when that is unknown. Window details are fetched again 80 ms after the
// move, so for a moment the window has no tag yet; its details then still name the workspace it left.
function homeOf(window) {
    const found = record(window);
    if (found) {
        if (found.home[0] === "w")
            return {id: Number(found.home.slice(1)), name: ""};
        return {id: 0, name: found.home[0] === "n" ? found.home.slice(1) : ""};
    }
    const ipc = window ? window.lastIpcObject : null;
    const workspace = ipc ? ipc.workspace : null;
    if (!workspace)
        return {id: 0, name: ""};
    const id = Number(workspace.id);
    if (Number.isSafeInteger(id) && id > 0)
        return {id: id, name: ""};
    // A special workspace's name has a colon, so it never reads as a home.
    const name = String(workspace.name || "");
    return {id: 0, name: NAME.test(name) ? name : ""};
}
function homeId(window) {
    return homeOf(window).id;
}
// Whether `window` is minimized from `workspace`, by id or name: a workspace left empty is
// destroyed, and the one that later takes its number is a new object.
function minimizedFrom(window, workspace) {
    if (!workspace || !isMinimized(window))
        return false;
    const home = homeOf(window);
    return home.id > 0 ? home.id === workspace.id : home.name !== "" && home.name === workspace.name;
}

// ---- The dock

// The dock's windows for `workspace` in Quickshell's order (one pass, so buttons don't move when a
// window is minimized): the windows on it, compared as objects as shell.qml's appsOn() does, and
// the windows minimized from it.
function dockWindows(windows, workspace) {
    if (!workspace)
        return [];
    const list = windows || [];
    const out = [];
    for (let i = 0; i < list.length; i++) {
        const window = list[i];
        if (window && (window.workspace === workspace || minimizedFrom(window, workspace)))
            out.push(window);
    }
    return out;
}

function title(window) {
    return (window && window.title) || "Untitled window";
}

// What a dock button shows for `windows` (an app's, or a pin's): how many there are and how many
// of them are minimized, whether one of the others has the focus (the Ember bar never marks a
// minimized window), and the tooltip:
//   one window   "Title" or "Title · Minimized"
//   several      "Name · 3 windows · 1 minimized · Click to choose" ("Name · 3 windows · Click to
//                choose" with none minimized)
// `detail` is the tooltip without the name, for a pin, whose own hint comes first.
function summary(windows, name, focus) {
    const list = windows || [];
    let minimized = 0;
    let active = false;
    for (let i = 0; i < list.length; i++) {
        if (isMinimized(list[i]))
            minimized++;
        else if (list[i] && sameAddress(list[i].address, focus))
            active = true;
    }
    const count = list.length;
    const detail = count === 1 ? title(list[0]) + (minimized > 0 ? " · Minimized" : "")
        : count > 1 ? count + " windows" + (minimized > 0 ? " · " + minimized + " minimized" : "") + " · Click to choose"
        : "";
    return {count: count, minimized: minimized, active: active, allMinimized: count > 0 && minimized === count,
            detail: detail, hint: count > 1 ? name + " · " + detail : detail || name};
}

// What a click on a window in the dock does: a minimized window comes back ("restore"), the focused
// one is minimized ("minimize"), any other gets the focus ("focus"). `focus` is the focused window's
// address as it was when the click began.
function dockAction(window, focus) {
    if (isMinimized(window))
        return "restore";
    return window && sameAddress(window.address, focus) ? "minimize" : "focus";
}
// The window chooser's Enter verb for that action.
function verb(action) {
    return action === "restore" ? "Restore" : action === "minimize" ? "Minimize" : "Focus";
}

// The Lua that minimizes or restores the window at `address` through window-minimize.lua (its global
// desktop_minimize), for Hyprland.dispatch; "" for any other op or no address. Hyprland runs a dispatch
// as `return hl.dispatch(<it>)`, so it hands back a dispatcher: the module's no_op, or one of its own
// while the module isn't loaded (Hyprland reads it on its next reload).
function luaCall(op, address) {
    const target = hex(address);
    if ((op !== "minimize" && op !== "restore") || target === "")
        return "";
    return '(function() local m = rawget(_G, "desktop_minimize"); '
        + 'if type(m) == "table" and type(m.dsp) == "function" then return m.dsp("' + op + '", "' + target + '") end; '
        + 'return hl.dsp.no_op() end)()';
}

// ---- The minimized slot

// Most buttons the slot ever shows (the "+N" one counts), however much room the dock has.
var SLOT_MAX = 4;

// The windows minimized from `workspace`, the most recently minimized first: the tag's seq counts up
// with every minimize, and a window whose tag has not arrived yet (it is fetched 80 ms after the move)
// was minimized just now.
function minimizedHere(windows, workspace) {
    const list = windows || [];
    const found = [];
    for (let i = 0; i < list.length; i++) {
        if (!minimizedFrom(list[i], workspace))
            continue;
        const tag = record(list[i]);
        found.push({window: list[i], seq: tag ? tag.seq : Infinity, index: i});
    }
    found.sort(function (a, b) { return a.seq !== b.seq ? (a.seq > b.seq ? -1 : 1) : a.index - b.index; });
    return found.map(function (entry) { return entry.window; });
}

// How many whole buttons (of `button` px, `gap` apart) fit in `room` px, for `total` windows: none
// when not even one fits, never more than `limit`.
function fitSlots(total, room, button, gap, limit) {
    const fit = Math.floor((room + gap) / (button + gap));
    return Math.max(0, Math.min(limit === undefined ? SLOT_MAX : limit, total, isFinite(fit) ? fit : 0));
}

// What the slot shows of `all` (minimizedHere's list) with `capacity` buttons: every window when they
// fit, otherwise the first capacity - 1 and a "+N" button for the rest (the whole slot being that button
// at capacity 1).
//   {shown: [windows], hidden: [windows], total, overflowing, buttons}
function splitSlot(all, capacity) {
    const room = Math.max(0, Number.isFinite(capacity) ? Math.floor(capacity) : SLOT_MAX);
    const overflowing = room > 0 && all.length > room;
    const shown = room === 0 ? [] : overflowing ? all.slice(0, room - 1) : all;
    const hidden = room === 0 ? [] : overflowing ? all.slice(room - 1) : [];
    return {shown: shown, hidden: hidden, total: all.length, overflowing: overflowing,
            buttons: shown.length + (overflowing ? 1 : 0)};
}
function minimizedSlot(windows, workspace, capacity) {
    return splitSlot(minimizedHere(windows, workspace), capacity);
}

// A minimized window's button: "Title · Minimized · Click to restore".
function minimizedHint(window) {
    return title(window) + " · Minimized · Click to restore";
}
// The "+N" button's: how many are behind it and the first few titles. `alone` is for a slot with no
// window button before it (all of them are behind "+N"), where "more" would have nothing to follow.
function overflowHint(hidden, alone) {
    const list = hidden || [];
    const names = list.slice(0, 3).map(title).join(", ") + (list.length > 3 ? ", …" : "");
    return list.length + (alone ? " minimized · " : " more minimized · ") + names + " · Click to choose";
}

// Whether two lists hold the same windows in the same order.
function sameWindows(a, b) {
    const left = a || [];
    const right = b || [];
    if (left.length !== right.length)
        return false;
    for (let i = 0; i < left.length; i++) {
        if (left[i] !== right[i])
            return false;
    }
    return true;
}
// `next` (a splitSlot) unless it shows and holds the very windows `previous` does, in which case
// `previous` itself: the shell refreshes its windows on every title change, and a slot that
// swaps in an equal split would have its buttons torn down and rebuilt, closing a tooltip and dropping a press.
function keepSplit(previous, next) {
    return previous && next && sameWindows(previous.shown, next.shown) && sameWindows(previous.hidden, next.hidden)
        && previous.total === next.total ? previous : next;
}

// ---- Alt+Tab

// One tile of the window switcher for `address` (desktop-switcher.lua lists the minimized windows
// after the others) and its window, if the shell knows it. A minimized window carries its home
// workspace, so its tile's workspace badge says where it goes back to.
function switcherRow(address, window) {
    const minimized = isMinimized(window);
    return {address: address, title: window ? window.title : "Window",
            app: window && window.lastIpcObject ? window.lastIpcObject.class : "", minimized: minimized,
            workspace: minimized ? homeId(window) : window && window.workspace ? window.workspace.id : 0};
}
