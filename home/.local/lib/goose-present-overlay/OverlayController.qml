import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import "style"
import "Ink.js" as Ink
import "KeyNames.js" as KeyNames

// The presenting overlay's state and what links it to the desktop: the commands (from the helper over IPC, the
// goose-ink keys, the toolbar), the drawing, the screen it draws on, the compositor's side and the status file.
// - Commands go through Ink.command. Ending drawing clears it (the strokes and their undo), as a presenter's
//   pen does when it is put down.
// - The screen is chosen when the overlay starts showing: while presenting with a mirror, the screen being
//   mirrored (so the projector shows the ink); otherwise the focused one. If that screen goes, the drawing
//   does too and the overlay moves to another. A screen picked before Hyprland said which monitor has focus
//   (a new overlay's first moments) moves there once that is known, while nothing is drawn yet.
// - The compositor (presenter-ink.lua, presenter-keys.lua) is told this process's pid, whether it draws (the
//   goose-ink submap), whether the laser or the spotlight needs the pointer feed, the laser's screen (the arrow
//   hides there while the laser draws its dot) and whether keys show. A
//   command from the helper always says so again (the submap may have been left behind), a key or a click only
//   when it changes something. After a config reload the compositor's side starts afresh, so it is told again;
//   so it is when Quickshell first learns that Hyprland runs a Lua config (calls before that are dropped).
// - $XDG_RUNTIME_DIR/desktop-present-overlay/status.json is rewritten (atomically; the helper creates it 0600,
//   and an atomic write keeps the mode) whenever the state changes.
// - Idle (nothing shown) and not presenting for 10 minutes, it asks the helper to end it (`quit --if-idle`).
// testMode (fixtures and checks): no compositor at all and no idle exit; the status file is still written.
Scope {
    id: ctl

    property bool testMode: false
    readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || ""
    readonly property string statusPath: runtimeDir.length ? runtimeDir + "/desktop-present-overlay/status.json" : ""
    readonly property string presentPath: runtimeDir.length ? runtimeDir + "/desktop-presentation/status.json" : ""
    readonly property string helper: "/home/xhr1s/.local/bin/desktop-present-overlay"
    readonly property int pid: Quickshell.processId
    readonly property int idleExitMs: 10 * 60 * 1000

    property var state: Ink.initialState()
    readonly property bool ink: state.ink
    readonly property string tool: state.tool
    readonly property string color: state.color
    readonly property bool keys: state.keys
    readonly property bool pointerTool: Ink.pointerTool(tool)
    readonly property bool drawing: ink && !pointerTool
    readonly property bool feeding: ink && pointerTool
    readonly property bool shown: ink || keys
    readonly property real spotlightRadius: GooseMetrics.px(Ink.sizeValue(state.sizes, "spotlight"))
    readonly property real eraserRadius: GooseMetrics.px(Ink.ERASER_RADIUS)

    property var doc: Ink.newDocument()
    property var live: null
    property bool erasedThisDrag: false

    // The screen it draws on (a ShellScreen), chosen when it starts showing; null while nothing shows.
    property var screen: null
    readonly property string screenName: screen ? screen.name : ""
    // Whether that screen was only a guess (neither a mirror nor a known focused monitor decided it).
    property bool screenGuessed: false
    property point pointer: Qt.point(-10000, -10000)
    property bool pointerInside: false
    // The presentation's "present" object (desktop-presentation status.json), or null.
    property var present: null
    // Checks only: the focused monitor's name, in place of Hyprland's.
    property string focusedOverride: ""

    signal keyPressed(var combo)
    signal published(string json)
    signal compositorCalled(string code)
    signal sizeStepped(real width)

    // The listed screen that is `target` (itself, or one of the same name: an output that came back), or null.
    function sameScreen(target): var {
        if (!target)
            return null;
        const screens = Quickshell.screens;
        for (let i = 0; i < screens.length; ++i)
            if (screens[i] === target || (target.name.length && screens[i].name === target.name))
                return screens[i];
        return null;
    }
    function widthFor(toolId): real {
        const family = Ink.sizeFamily(toolId);
        return family.length ? GooseMetrics.px(Ink.sizeValue(state.sizes, family)) : 0;
    }

    // ---- Commands

    // From the helper (IPC): the state afterwards as JSON, with "error" when the command was refused.
    function apply(name, arg): string {
        const result = Ink.command(state, name, arg || "");
        if (result.error.length)
            return JSON.stringify(Object.assign(statusObject(), {error: result.error}));
        commit(result, name === "keys" ? "keys" : name === "quit" ? "all" : "ink");
        return JSON.stringify(statusObject());
    }
    // A goose-ink key, or the toolbar.
    function shortcut(name): void {
        commit(Ink.shortcut(state, name), "");
    }
    // The helper's remembered tool and colour, for a new instance; nothing turns on.
    function restore(toolId, colorId): string {
        state = Ink.restore(state, toolId, colorId);
        publishLater.restart();
        return JSON.stringify(statusObject());
    }
    function wheel(direction): void {
        commit(Ink.command(state, "size", direction > 0 ? "bigger" : "smaller"), "");
    }
    function commit(result, force): void {
        if (result.error.length)
            return;
        const before = state;
        state = result.state;
        if (result.effect === "reset") {
            doc = Ink.newDocument();
            live = null;
        } else if (result.effect === "undo") {
            doc = Ink.undo(doc);
        } else if (result.effect === "clear") {
            doc = Ink.clearDocument(doc);
        }
        const family = Ink.sizeFamily(state.tool);
        if (family === "line" || family === "highlighter")
            if (before.sizes[family] !== state.sizes[family])
                sizeStepped(widthFor(state.tool));
        place(before);
        tellCompositor(before, force);
        publishLater.restart();
    }

    // ---- The screen

    function focusedName(): string {
        if (focusedOverride.length)
            return focusedOverride;
        return !testMode && Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : "";
    }
    function choose(): var {
        const screens = Quickshell.screens;
        const names = [];
        for (let i = 0; i < screens.length; ++i)
            names.push(screens[i].name);
        if (names.length === 0) {
            screenGuessed = false;
            return null;
        }
        const focused = focusedName();
        screenGuessed = Ink.screenGuessed(names, focused, present);
        const at = names.indexOf(Ink.chooseScreen(names, focused, present));
        return screens[at >= 0 ? at : 0];
    }
    function moveTo(target): void {
        screen = target;
        pointer = target ? Qt.point(Math.round(target.width / 2), Math.round(target.height / 2)) : Qt.point(-10000, -10000);
        pointerInside = false;
    }
    function place(before): void {
        const was = before.ink || before.keys;
        if (shown && (!was || screen === null)) {
            moveTo(choose());
        } else if (!shown) {
            screen = null;
            screenGuessed = false;
            pointerInside = false;
        }
    }
    // Hyprland said which monitor has focus: a screen that was only a guess moves there while nothing is drawn on
    // it yet, and the compositor hears the laser's new screen.
    function focusKnown(): void {
        if (!screenGuessed || !shown || live !== null || doc.strokes.length > 0)
            return;
        const target = choose();
        if (!target || target === screen)
            return;
        moveTo(target);
        if (ink && tool === "laser")
            call(Ink.inkCall(pid, ink, feeding, laserScreen()));
        publishLater.restart();
    }

    // ---- The compositor

    function call(code): void {
        compositorCalled(code);
        if (!testMode && Hyprland.usingLua)
            Hyprland.dispatch(code);
    }
    // The laser's screen while it is on (the compositor hides the arrow there), else "".
    function laserScreen(): string {
        return ink && tool === "laser" && screen ? screen.name : "";
    }
    function tellCompositor(before, force): void {
        const fedBefore = before.ink && Ink.pointerTool(before.tool);
        const laserBefore = before.ink && before.tool === "laser";
        if (force === "ink" || force === "all" || before.ink !== ink || fedBefore !== feeding
                || laserBefore !== (ink && tool === "laser"))
            call(Ink.inkCall(pid, ink, feeding, laserScreen()));
        if (force === "keys" || force === "all" || before.keys !== keys)
            call(Ink.keysCall(pid, keys));
    }
    // After a config reload the compositor's side starts with nothing on.
    function resync(): void {
        if (ink)
            call(Ink.inkCall(pid, ink, feeding, laserScreen()));
        if (keys)
            call(Ink.keysCall(pid, keys));
    }
    function feedPointer(data): void {
        if (!feeding || !screen)
            return;
        const p = Ink.parsePointer(data);
        if (!p)
            return;
        const local = Ink.localPoint(p.x, p.y, {x: screen.x, y: screen.y, width: screen.width, height: screen.height});
        pointerInside = local.inside;
        if (local.inside)
            pointer = Qt.point(local.x, local.y);
    }
    function feedKey(data): void {
        if (!keys)
            return;
        const combo = KeyNames.parse(data);
        if (combo)
            keyPressed(combo);
    }

    // ---- Drawing (from the scene, in screen coordinates)

    function hover(x, y, inside): void {
        pointer = Qt.point(x, y);
        pointerInside = inside;
    }
    function strokeBegin(x, y): void {
        if (!drawing)
            return;
        hover(x, y, true);
        if (tool === "eraser") {
            erasedThisDrag = false;
            eraseAt(x, y);
            return;
        }
        live = Ink.beginStroke(tool, color, widthFor(tool), x, y);
    }
    function strokeMove(x, y): void {
        if (tool === "eraser") {
            eraseAt(x, y);
            return;
        }
        if (!live)
            return;
        const next = Ink.extendStroke(live, x, y);
        if (next !== live)
            live = next;
    }
    function strokeEnd(x, y): void {
        if (tool === "eraser" || !live) {
            erasedThisDrag = false;
            return;
        }
        const done = Ink.finishStroke(Ink.extendStroke(live, x, y));
        live = null;
        if (done)
            doc = Ink.addStroke(doc, done);
    }
    function strokeCancel(): void {
        live = null;
        erasedThisDrag = false;
    }
    function eraseAt(x, y): void {
        const result = Ink.eraseAt(doc, x, y, eraserRadius, !erasedThisDrag);
        if (result.removed > 0) {
            doc = result.document;
            erasedThisDrag = true;
        }
    }

    // ---- Status

    function statusObject(): var {
        return Ink.statusObject(state, {pid: pid, screen: screenName, now: Date.now() / 1000});
    }
    function publish(): void {
        const text = JSON.stringify(statusObject()) + "\n";
        published(text);
        if (statusPath.length)
            statusFile.setText(text);
    }
    Timer {
        id: publishLater
        interval: 40
        onTriggered: ctl.publish()
    }
    FileView {
        id: statusFile
        path: ctl.statusPath
        preload: false
        atomicWrites: true
        printErrors: false
    }
    Component.onCompleted: publish()

    FileView {
        path: ctl.presentPath
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: ctl.present = Ink.parsePresent(text())
        onLoadFailed: ctl.present = null
    }

    Connections {
        target: ctl.testMode ? null : Hyprland
        function onRawEvent(event) {
            if (event.name === "custom") {
                const data = event.data;
                if (data.startsWith(Ink.POINTER_EVENT))
                    ctl.feedPointer(data);
                else if (data.startsWith(KeyNames.EVENT))
                    ctl.feedKey(data);
            } else if (event.name === "configreloaded") {
                ctl.resync();
            }
        }
        // Quickshell learns both from Hyprland's first replies, which a new overlay's first command can beat:
        // whether it runs a Lua config (call() drops what comes before) and which monitor has focus.
        function onUsingLuaChanged() {
            if (Hyprland.usingLua)
                ctl.resync();
        }
        function onFocusedMonitorChanged() {
            ctl.focusKnown();
        }
    }

    // A screen that went away takes its drawing with it; the overlay moves on.
    Connections {
        target: Quickshell
        function onScreensChanged() {
            if (!ctl.shown)
                return;
            const same = ctl.sameScreen(ctl.screen);
            if (same) {
                if (same !== ctl.screen)
                    ctl.screen = same;
                return;
            }
            ctl.doc = Ink.newDocument();
            ctl.live = null;
            ctl.place({ink: false, keys: false});
            publishLater.restart();
        }
    }

    Timer {
        interval: ctl.idleExitMs
        running: !ctl.testMode && !ctl.shown && !(ctl.present && ctl.present.active)
        onTriggered: Quickshell.execDetached([ctl.helper, "quit", "--if-idle"])
    }
}
