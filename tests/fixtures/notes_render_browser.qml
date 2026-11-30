import QtQuick
import QtQuick.Controls
import Quickshell
import "goose-style"

// A uishot fixture (tests/test_notes_ui.py renders it; see DESIGN.md section 9): the Notes browser's card on a
// dock at workspace 2, with five notes in every state: one on screen here, one on workspace 5, one
// minimized (its workspace 3), and two closed. The render test also renders it with a search typed, at 125% interface
// size, with no notes, with the notes unreadable and while they load (it replaces the scene, the search and the scale
// below).
ApplicationWindow {
    id: win
    readonly property real interfaceScale: 1.0
    readonly property string scene: "notes"      // notes | empty | error | loading
    readonly property string typed: ""
    visible: true
    width: Math.ceil(panel.width + 2 * GooseMetrics.px(40))
    height: Math.ceil(panel.height + 2 * GooseMetrics.px(40))
    color: Theme.bg

    readonly property var workspace: ({id: 2, name: "2"})
    readonly property var minimizedSpace: ({id: -98, name: "special:goose-minimized"})
    readonly property double stamp: Math.floor(Date.now() / 1000)
    function window(address, title, workspace, tags) {
        return {address: address, title: title, workspace: workspace,
                lastIpcObject: {class: "goose-notes", initialClass: "goose-notes", tags: tags || [], workspace: workspace}};
    }
    function note(key, title, preview, ago) {
        return {name: "2026-10-22-100000-" + key + ".md", key: key, title: title, preview: preview, edited: win.stamp - ago,
                open: false, workspace: 0};
    }

    NotesModel {
        id: feed
        testMode: true
        windows: [
            win.window("a1", "Shopping list · aaaaaa", win.workspace),
            win.window("b2", "Plan for Monday · bbbbbb", {id: 5, name: "5"}),
            win.window("c3", "Recipe: lemon cake · cccccc", win.minimizedSpace,
                       ["goose-minimized:4:w3:HDMI-A-1:-1748:377:924:624:0:0:d:0"]),
            win.window("f6", "Terminal", {id: 2, name: "2"}),
            win.window("g7", "GoOSe Notes", {id: 2, name: "2"})     // the All notes library: not a note
        ]
        Component.onCompleted: {
            if (win.scene === "empty") {
                receive(JSON.stringify({version: 1, notes: []}));
            } else if (win.scene === "error") {
                receive("not json");
            } else if (win.scene === "notes") {
                receive(JSON.stringify({version: 1, notes: [
                    win.note("aaaaaa", "Shopping list", "milk · eggs · bread", 120),
                    win.note("bbbbbb", "Plan for Monday", "call the shop · book the room", 3 * 3600),
                    win.note("cccccc", "Recipe: lemon cake", "3 eggs · 200 g sugar · a pinch of salt", 26 * 3600),
                    win.note("dddddd", "Ideas for the garden", "☐ tomatoes • beans • a new fence for the north side", 3 * 86400),
                    win.note("eeeeee", "Old packing list", "passport · charger", 20 * 86400)
                ]}));
            }
        }
    }
    // The kit reads the interface size from its settings after start-up: set it again once that is done.
    Timer { interval: 50; running: true; onTriggered: GooseMetrics.scale = win.interfaceScale }
    Item {
        id: stage
        anchors.fill: parent
        NotesPanel {
            id: panel
            x: GooseMetrics.px(40)
            y: GooseMetrics.px(40)
            feed: feed
            workspace: win.workspace
            shown: true
            screenWidth: 1920
            // Typed as a person does: the field has the keyboard and the caret ends the text.
            Component.onCompleted: Qt.callLater(() => {
                if (win.typed.length === 0)
                    return;
                searchField.forceActiveFocus();
                searchField.text = win.typed;
                searchField.cursorPosition = searchField.text.length;
            })
        }
    }
    ShotHelper { target: stage; scanRoot: stage; dest: DEST; delay: 1400 }
}
